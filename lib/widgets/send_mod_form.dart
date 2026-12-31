import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:saf/saf.dart';

import '../config.dart';
import '../models/cloud_models.dart';
import '../models/mod_profile.dart';
import '../models/send_mod_prefill.dart';
import '../services/cloud_service.dart';
import '../services/folder_service.dart';
import '../services/profile_store.dart';
import '../utils/cloud_errors.dart';
import '../utils/format.dart';
import 'common.dart';

enum _RecipientMode { group, username }

/// Local file chosen for sending. [read] returns its bytes when uploading.
typedef _PickedFile = ({
  String name,
  int size,
  Future<Uint8List> Function() read,
});

/// A candidate file before validation/renaming. [rawName] may be a path.
typedef _PickedCandidate = ({
  String rawName,
  int size,
  Future<Uint8List> Function() read,
});

/// The Send Mod form shared by the Windows screen and the mobile dialog.
///
/// Pick / drop one or more `.jar` files (max 50 MB each) or load all enabled
/// mods of a local profile, choose Loader + MC version, then a recipient:
/// either a group (every other member receives it) or a single username.
/// Files upload sequentially with `Uploading 2/5...` progress.
/// [enableDrop] turns on the desktop drag-and-drop zone.
class SendModForm extends StatefulWidget {
  const SendModForm({
    super.key,
    required this.cloud,
    this.profiles,
    this.initialGroupId,
    this.prefill,
    this.onSent,
    this.enableDrop = false,
    this.pickFileOverride,
    this.pickFilesOverride,
  });

  final CloudService cloud;

  /// Local profiles offered as a batch source ("Use Profile").
  final ProfileStore? profiles;

  /// Optional prefill for the host's "Send Missing Mods" action (recipient
  /// username + matching files from a local profile).
  final SendModPrefill? prefill;

  /// Pre-selects this group as the recipient (used by "Send Mod" inside a
  /// group).
  final String? initialGroupId;
  final ValueChanged<SendModResult>? onSent;
  final bool enableDrop;

  /// Test hook: replaces the single-file picker. Return `null` when the user
  /// cancels.
  final Future<({String name, Uint8List bytes})?> Function()? pickFileOverride;

  /// Test hook: replaces the multi-file picker. Return `null`/empty when the
  /// user cancels.
  final Future<List<({String name, Uint8List bytes})>?> Function()?
  pickFilesOverride;

  @override
  State<SendModForm> createState() => _SendModFormState();
}

class _SendModFormState extends State<SendModForm> {
  final TextEditingController _mcVersion = TextEditingController();
  final TextEditingController _username = TextEditingController();

  final List<_PickedFile> _files = <_PickedFile>[];
  String? _fileError;
  String? _submitError;
  String? _loader;
  _RecipientMode _mode = _RecipientMode.group;
  String? _groupId;

  List<GroupInfo> _groups = const <GroupInfo>[];
  bool _groupsLoading = true;
  String? _groupsError;

  bool _busy = false;
  bool _loadingProfile = false;
  bool _dragging = false;
  String? _progressLabel;
  String? _progressFileName;

  bool get _interactionLocked => _busy || _loadingProfile;

  @override
  void initState() {
    super.initState();
    _groupId = widget.initialGroupId;
    final prefill = widget.prefill;
    if (prefill != null) {
      final recipient = prefill.recipientUsername?.trim() ?? '';
      if (recipient.isNotEmpty) {
        _mode = _RecipientMode.username;
        _username.text = recipient;
      }
      final wantedLoader = prefill.loader?.trim().toLowerCase() ?? '';
      if (wantedLoader.isNotEmpty) {
        for (final loader in ModProfile.loaders) {
          if (loader.toLowerCase() == wantedLoader) {
            _loader = loader;
            break;
          }
        }
      }
      final mc = prefill.mcVersion?.trim() ?? '';
      if (mc.isNotEmpty) _mcVersion.text = mc;
      if (prefill.profileId != null && widget.profiles != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_applyPrefill(prefill));
        });
      }
    }
    _loadGroups();
  }

  /// Loads the requested missing mods from the prefilled local profile into
  /// the selection (without requiring the user to pick them manually).
  Future<void> _applyPrefill(SendModPrefill prefill) async {
    final store = widget.profiles;
    final profileId = prefill.profileId;
    if (store == null || profileId == null) return;
    try {
      await store.load();
    } catch (_) {
      // Fall through with whatever profiles are loaded.
    }
    if (!mounted) return;
    final ModProfile? found = store.profileById(profileId);
    if (found == null) {
      _showSnack(
        'The local profile for these missing mods was not found. Pick files '
        'manually.',
      );
      return;
    }
    final profile = found;
    setState(() {
      _loadingProfile = true;
      _fileError = null;
      _submitError = null;
    });
    try {
      final service = FolderService.fixed(profile.folderUriOrPath);
      final status = await service.checkAccess();
      if (!mounted) return;
      if (status == FolderAccessStatus.notSet) {
        setState(() {
          _loadingProfile = false;
          _fileError = 'Profile "${profile.name}" has no mods folder yet.';
        });
        return;
      }
      if (status == FolderAccessStatus.permissionLost) {
        setState(() {
          _loadingProfile = false;
          _fileError =
              'The mods folder for "${profile.name}" is not accessible right '
              'now.';
        });
        return;
      }
      final onlyKeys = prefill.onlyFileNames
          .map((name) => name.trim().toLowerCase())
          .where((name) => name.isNotEmpty)
          .toSet();
      final files = await service.listModFiles();
      if (!mounted) return;
      final candidates = <_PickedCandidate>[
        for (final file in files)
          if (file.isEnabled &&
              (onlyKeys.isEmpty || onlyKeys.contains(file.name.toLowerCase())))
            (
              rawName: file.name,
              size: file.sizeBytes,
              read: () => _readFolderFile(file),
            ),
      ];
      setState(() {
        _loadingProfile = false;
        _files.clear();
        _loader ??= profile.loader;
        if (_mcVersion.text.trim().isEmpty) _mcVersion.text = profile.mcVersion;
      });
      final added = _addPickedFiles(candidates);
      if (!mounted) return;
      if (added == 0) {
        setState(() {
          _fileError =
              'No matching enabled .jar files for the requested mods were '
              'found in "${profile.name}".';
        });
      } else {
        _showSnack(
          'Prefilled $added missing ${added == 1 ? 'mod' : 'mods'} from '
          '"${profile.name}".',
        );
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingProfile = false;
        _fileError = friendlyCloudError(error);
      });
    }
  }

  @override
  void dispose() {
    _mcVersion.dispose();
    _username.dispose();
    super.dispose();
  }

  Future<void> _loadGroups() async {
    if (mounted) {
      setState(() {
        _groupsLoading = true;
        _groupsError = null;
      });
    }
    try {
      final groups = await widget.cloud.fetchMyGroups();
      if (!mounted) return;
      setState(() {
        _groups = groups;
        _groupsLoading = false;
        if (_groupId != null && !groups.any((group) => group.id == _groupId)) {
          _groupId = null;
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _groupsLoading = false;
        _groupsError = friendlyCloudError(error);
      });
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 4)),
      );
  }

  // --- File selection -------------------------------------------------------

  String? _validationErrorFor(String name, int size) {
    final lower = name.toLowerCase();
    if (!lower.endsWith('.jar') || lower == '.jar') {
      return 'Only .jar files can be sent ("$name" was not added).';
    }
    if (size == 0) {
      return '"$name" is empty (0 bytes).';
    }
    if (size > AppConfig.maxModFileBytes) {
      return '"$name" is ${formatFileSize(size)}. The limit is 50 MB, so it '
          'was not added.';
    }
    return null;
  }

  /// Validates [candidates], appends every valid `.jar` to the selection and
  /// returns how many were added. Invalid/duplicate files are reported in the
  /// inline [_fileError] box and with a short snackbar.
  int _addPickedFiles(List<_PickedCandidate> candidates) {
    if (!mounted || candidates.isEmpty) return 0;
    final added = <_PickedFile>[];
    final problems = <String>[];
    for (final candidate in candidates) {
      final name = p.basename(candidate.rawName.replaceAll('\\', '/'));
      final problem = _validationErrorFor(name, candidate.size);
      if (problem != null) {
        problems.add(problem);
        continue;
      }
      final duplicate = <_PickedFile>[..._files, ...added].any(
        (file) =>
            file.name.toLowerCase() == name.toLowerCase() &&
            file.size == candidate.size,
      );
      if (duplicate) {
        problems.add('"$name" is already in the list.');
        continue;
      }
      added.add((name: name, size: candidate.size, read: candidate.read));
    }
    setState(() {
      _submitError = null;
      if (added.isNotEmpty) _files.addAll(added);
      _fileError = problems.isEmpty ? null : problems.join('\n');
    });
    if (problems.isNotEmpty) {
      final tooLarge = problems.any(
        (problem) => problem.contains('The limit is 50 MB'),
      );
      if (tooLarge) {
        _showSnack(
          'Too large: each mod can be at most ${AppConfig.maxModFileBytes ~/ (1024 * 1024)} MB.',
        );
      } else {
        _showSnack(
          problems.length == 1
              ? 'File not added. See the message below the picker.'
              : '${problems.length} files were not added. See the message below '
                    'the picker.',
        );
      }
    }
    return added.length;
  }

  Future<void> _pickFiles() async {
    if (_interactionLocked) return;
    try {
      final singleOverride = widget.pickFileOverride;
      if (singleOverride != null) {
        final picked = await singleOverride();
        if (picked == null || !mounted) return;
        final bytes = picked.bytes;
        _addPickedFiles(<_PickedCandidate>[
          (rawName: picked.name, size: bytes.length, read: () async => bytes),
        ]);
        return;
      }
      final multiOverride = widget.pickFilesOverride;
      if (multiOverride != null) {
        final picked = await multiOverride();
        if (picked == null || picked.isEmpty || !mounted) return;
        _addPickedFiles(<_PickedCandidate>[
          for (final file in picked)
            (
              rawName: file.name,
              size: file.bytes.length,
              read: () async => file.bytes,
            ),
        ]);
        return;
      }
      if (Platform.isAndroid) {
        // The system document picker with "*/*" so .jar files are never
        // greyed out by providers that report an unusual MIME type. Multiple
        // selection lets the user batch several mods at once.
        final saf = Saf();
        final picked = await saf.pickFiles(mimeTypes: const <String>['*/*']);
        if (picked.isEmpty || !mounted) return;
        final candidates = <_PickedCandidate>[];
        var skippedFolders = 0;
        for (final doc in picked) {
          if (doc.isDir) {
            skippedFolders++;
            continue;
          }
          candidates.add((
            rawName: doc.name,
            size: doc.length,
            read: () => saf.readFileBytes(doc.uri),
          ));
        }
        if (candidates.isNotEmpty) _addPickedFiles(candidates);
        if (skippedFolders > 0 && mounted) {
          setState(
            () => _fileError = 'Folders cannot be sent. Pick .jar files.',
          );
        }
        return;
      }

      final picked = await openFiles(
        acceptedTypeGroups: const <XTypeGroup>[
          XTypeGroup(label: 'Java mod (.jar)', extensions: <String>['jar']),
        ],
        confirmButtonText: 'Select .jar files',
      );
      if (picked.isEmpty || !mounted) return;
      final candidates = <_PickedCandidate>[];
      for (final file in picked) {
        final rawName = file.name.isNotEmpty ? file.name : file.path;
        var size = -1;
        try {
          size = await file.length();
        } catch (_) {
          size = -1;
        }
        candidates.add((rawName: rawName, size: size, read: file.readAsBytes));
      }
      _addPickedFiles(candidates);
    } catch (error) {
      if (!mounted) return;
      setState(() => _fileError = friendlyCloudError(error));
    }
  }

  Future<void> _onDrop(DropDoneDetails details) async {
    if (_interactionLocked || details.files.isEmpty) return;
    final candidates = <_PickedCandidate>[];
    for (final file in details.files) {
      final rawName = file.name.isNotEmpty ? file.name : file.path;
      var size = -1;
      try {
        size = await file.length();
      } catch (_) {
        size = -1;
      }
      candidates.add((rawName: rawName, size: size, read: file.readAsBytes));
    }
    _addPickedFiles(candidates);
  }

  // --- Profile batch --------------------------------------------------------

  Future<void> _useProfile() async {
    final store = widget.profiles;
    if (store == null || _interactionLocked) return;
    await store.load();
    if (!mounted) return;
    if (store.profiles.isEmpty) {
      _showSnack(
        'No local profiles yet. Create one on the Profiles tab first.',
      );
      return;
    }
    final chosen = await showDialog<ModProfile>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        final colors = theme.colorScheme;
        return AlertDialog(
          key: const ValueKey('send-profile-dialog'),
          title: const Text('Send a local profile'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Pick a profile to send all of its enabled .jar mods in one '
                  'batch. Loader and Minecraft version are filled in from the '
                  'profile.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final profile in store.profiles)
                        Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            key: ValueKey('send-profile-${profile.id}'),
                            leading: Icon(
                              Icons.layers_outlined,
                              color: colors.primary,
                            ),
                            title: Text(
                              profile.name,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '${profile.loader} · Minecraft '
                              '${profile.mcVersion}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => Navigator.of(
                              dialogContext,
                            ).pop<ModProfile>(profile),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
          ],
        );
      },
    );
    if (chosen == null || !mounted) return;
    await _loadProfileMods(chosen);
  }

  Future<Uint8List> _readFolderFile(ModFile file) {
    if (Platform.isAndroid) return Saf().readFileBytes(file.id);
    return File(file.id).readAsBytes();
  }

  Future<void> _loadProfileMods(ModProfile profile) async {
    setState(() {
      _loadingProfile = true;
      _fileError = null;
      _submitError = null;
    });
    try {
      final service = FolderService.fixed(profile.folderUriOrPath);
      final status = await service.checkAccess();
      if (status == FolderAccessStatus.notSet) {
        throw CloudException(
          'Profile "${profile.name}" has no mods folder. Open the profile and '
          'pick a folder first.',
        );
      }
      if (status == FolderAccessStatus.permissionLost) {
        throw CloudException(
          'The mods folder for "${profile.name}" is not accessible right now. '
          'Open the profile and restore access, then try again.',
        );
      }
      final modFiles = await service.listModFiles();
      final enabled = <ModFile>[
        for (final file in modFiles)
          if (file.isEnabled) file,
      ];
      final skippedDisabled = modFiles.length - enabled.length;
      if (!mounted) return;
      if (enabled.isEmpty) {
        setState(() {
          _loadingProfile = false;
          _fileError =
              'Profile "${profile.name}" has no enabled .jar mods to send.'
              '${skippedDisabled > 0 ? ' ($skippedDisabled disabled skipped)' : ''}';
        });
        return;
      }
      setState(() {
        _loader = profile.loader;
        _mcVersion.text = profile.mcVersion;
        _files.clear();
        _loadingProfile = false;
        _fileError = null;
      });
      final added = _addPickedFiles(<_PickedCandidate>[
        for (final file in enabled)
          (
            rawName: file.name,
            size: file.sizeBytes,
            read: () => _readFolderFile(file),
          ),
      ]);
      if (!mounted) return;
      if (added > 0) {
        _showSnack(
          'Added $added ${added == 1 ? 'mod' : 'mods'} from "${profile.name}".'
          '${skippedDisabled > 0 ? ' Skipped $skippedDisabled disabled.' : ''}',
        );
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingProfile = false;
        _fileError = friendlyCloudError(error);
      });
    }
  }

  void _removeFileAt(int index) {
    if (_busy || index < 0 || index >= _files.length) return;
    setState(() {
      _files.removeAt(index);
      _fileError = null;
    });
  }

  // --- Sending --------------------------------------------------------------

  String _successMessage(SendModResult result) {
    final names = result.recipientUsernames.map((name) => '@$name').toList();
    if (result.groupName != null && names.length > 3) {
      return 'Sent "${result.fileName}" to ${names.length} members of '
          '"${result.groupName}".';
    }
    final target = names.length > 3
        ? '${names.length} recipients'
        : names.join(', ');
    return 'Sent "${result.fileName}" to $target.';
  }

  String _batchSuccessMessage(List<SendModResult> results) {
    final first = results.first;
    final names = first.recipientUsernames.map((name) => '@$name').toList();
    final String target;
    if (first.groupName != null && names.length > 3) {
      target = '${names.length} members of "${first.groupName}"';
    } else if (names.length > 3) {
      target = '${names.length} recipients';
    } else {
      target = names.join(', ');
    }
    return 'Sent ${results.length} mods to $target.';
  }

  Future<void> _send() async {
    if (_interactionLocked) return;
    final files = List<_PickedFile>.of(_files);
    String? problem;
    if (files.isEmpty) {
      problem = 'Choose or drop a .jar file first.';
    } else if (_loader == null) {
      problem = 'Select the mod loader.';
    } else if (_mcVersion.text.trim().isEmpty) {
      problem = 'Enter the Minecraft version.';
    } else if (_mcVersion.text.trim().contains(' ')) {
      problem = 'The Minecraft version must not contain spaces.';
    } else if (_mode == _RecipientMode.group) {
      if (_groupsLoading) {
        problem = 'Groups are still loading. Try again in a moment.';
      } else if (_groupId == null || _groupId!.isEmpty) {
        problem = _groups.isEmpty
            ? 'You are not in any group yet. Create or join a group, or send '
                  'to a username instead.'
            : 'Select a group.';
      }
    } else if (_username.text.trim().isEmpty) {
      problem = "Enter the recipient's username.";
    }
    if (problem != null) {
      setState(() => _submitError = problem);
      return;
    }

    setState(() {
      _busy = true;
      _submitError = null;
      _progressLabel = 'Uploading 1/${files.length}...';
      _progressFileName = files.first.name;
    });

    final results = <SendModResult>[];
    final failures = <String>[];
    final succeeded = <_PickedFile>[];
    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      if (mounted) {
        setState(() {
          _progressLabel = 'Uploading ${i + 1}/${files.length}...';
          _progressFileName = file.name;
        });
      }
      try {
        final bytes = await file.read();
        if (bytes.length > AppConfig.maxModFileBytes) {
          throw CloudException(
            '"${file.name}" is ${formatFileSize(bytes.length)}. The limit is '
            '50 MB, so it was not sent.',
          );
        }
        final result = await widget.cloud.sendMod(
          fileName: file.name,
          bytes: bytes,
          loader: _loader!,
          mcVersion: _mcVersion.text.trim(),
          groupId: _mode == _RecipientMode.group ? _groupId : null,
          recipientUsername: _mode == _RecipientMode.username
              ? _username.text
              : null,
        );
        results.add(result);
        succeeded.add(file);
      } catch (error) {
        final message = friendlyCloudError(error);
        failures.add(files.length == 1 ? message : '${file.name}: $message');
      }
      if (!mounted) return;
    }

    setState(() {
      _busy = false;
      _progressLabel = null;
      _progressFileName = null;
      _files.removeWhere(succeeded.contains);
      if (results.isNotEmpty) _fileError = null;
      _submitError = failures.isEmpty ? null : failures.join('\n');
    });

    if (results.isNotEmpty) {
      final message = results.length == 1
          ? _successMessage(results.single)
          : _batchSuccessMessage(results);
      _showSnack(message);
      widget.onSent?.call(results.last);
    }
  }

  // --- UI -------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, '1 · MOD FILES'),
        const SizedBox(height: 8),
        _buildFilePicker(theme),
        if (_files.isNotEmpty) ...[
          const SizedBox(height: 10),
          _buildSelectedFiles(theme),
        ],
        if (_fileError != null) ...[
          const SizedBox(height: 10),
          InlineMessage(
            message: _fileError!,
            isError: true,
            icon: Icons.error_outline,
          ),
        ],
        const SizedBox(height: 18),
        _sectionLabel(theme, '2 · MOD DETAILS'),
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 460;
            final loaderField = InputDecorator(
              decoration: const InputDecoration(labelText: 'Loader'),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  key: const ValueKey('send-loader'),
                  value: _loader,
                  isExpanded: true,
                  hint: const Text('Select loader'),
                  items: [
                    for (final loader in ModProfile.loaders)
                      DropdownMenuItem<String>(
                        value: loader,
                        child: Text(loader),
                      ),
                  ],
                  onChanged: _interactionLocked
                      ? null
                      : (value) {
                          if (value != null) setState(() => _loader = value);
                        },
                ),
              ),
            );
            final versionField = TextFormField(
              key: const ValueKey('send-mc-version'),
              controller: _mcVersion,
              enabled: !_interactionLocked,
              maxLength: 20,
              decoration: const InputDecoration(
                labelText: 'Minecraft version',
                hintText: 'e.g. 1.20.1',
                counterText: '',
              ),
            );
            if (wide) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: loaderField),
                  const SizedBox(width: 12),
                  Expanded(child: versionField),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [loaderField, const SizedBox(height: 12), versionField],
            );
          },
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'Quick pick:',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            for (final version in ModProfile.commonMcVersions)
              ActionChip(
                label: Text(version),
                visualDensity: VisualDensity.compact,
                onPressed: _interactionLocked
                    ? null
                    : () => setState(() => _mcVersion.text = version),
              ),
          ],
        ),
        const SizedBox(height: 18),
        _sectionLabel(theme, '3 · RECIPIENT'),
        const SizedBox(height: 8),
        SegmentedButton<_RecipientMode>(
          segments: const [
            ButtonSegment<_RecipientMode>(
              value: _RecipientMode.group,
              icon: Icon(Icons.group_outlined),
              label: Text('Group'),
            ),
            ButtonSegment<_RecipientMode>(
              value: _RecipientMode.username,
              icon: Icon(Icons.person_outline),
              label: Text('Username'),
            ),
          ],
          selected: {_mode},
          onSelectionChanged: _interactionLocked
              ? null
              : (selection) => setState(() => _mode = selection.first),
        ),
        const SizedBox(height: 12),
        if (_mode == _RecipientMode.group)
          _buildGroupRecipient(theme)
        else
          _buildUsernameRecipient(theme),
        if (_submitError != null) ...[
          const SizedBox(height: 14),
          InlineMessage(
            message: _submitError!,
            isError: true,
            icon: Icons.error_outline,
          ),
        ],
        const SizedBox(height: 18),
        FilledButton.icon(
          key: const ValueKey('send-submit'),
          onPressed: _interactionLocked ? null : _send,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          icon: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.send_outlined),
          label: Text(
            _busy
                ? 'Uploading...'
                : _files.length > 1
                ? 'Send ${_files.length} Mods'
                : 'Send Mod',
          ),
        ),
        if (_busy) ...[
          const SizedBox(height: 10),
          const LinearProgressIndicator(minHeight: 3),
          const SizedBox(height: 6),
          Text(
            _progressLabel ?? 'Uploading...',
            key: const ValueKey('send-progress'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (_progressFileName != null)
            Text(
              '${_progressFileName!} (up to 50 MB)',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ],
    );
  }

  Widget _sectionLabel(ThemeData theme, String text) {
    return Text(
      text,
      style: theme.textTheme.labelSmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
        letterSpacing: 0.7,
        fontWeight: FontWeight.w700,
      ),
    );
  }

  Widget _buildProfileButton({bool compact = false}) {
    if (widget.profiles == null) return const SizedBox.shrink();
    final icon = _loadingProfile
        ? const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.layers_outlined);
    const label = 'Use Profile';
    if (compact) {
      return TextButton.icon(
        key: const ValueKey('send-use-profile'),
        onPressed: _interactionLocked ? null : _useProfile,
        icon: icon,
        label: Text(_loadingProfile ? 'Reading profile...' : label),
      );
    }
    return OutlinedButton.icon(
      key: const ValueKey('send-use-profile'),
      onPressed: _interactionLocked ? null : _useProfile,
      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
      icon: icon,
      label: Text(_loadingProfile ? 'Reading profile...' : label),
    );
  }

  Widget _buildFilePicker(ThemeData theme) {
    if (!widget.enableDrop) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          OutlinedButton.icon(
            key: const ValueKey('send-pick-file'),
            onPressed: _interactionLocked ? null : _pickFiles,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
            icon: const Icon(Icons.attach_file),
            label: Text(
              _files.isEmpty ? 'Choose .jar files' : 'Add more .jar files',
            ),
          ),
          if (widget.profiles != null) ...[
            const SizedBox(height: 8),
            _buildProfileButton(),
          ],
        ],
      );
    }

    final colors = theme.colorScheme;
    final box = Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
      decoration: BoxDecoration(
        color: _dragging
            ? colors.primaryContainer
            : colors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _dragging ? colors.primary : colors.outlineVariant,
          width: _dragging ? 2 : 1,
        ),
      ),
      child: Column(
        children: [
          Icon(Icons.upload_file_outlined, size: 34, color: colors.primary),
          const SizedBox(height: 8),
          Text(
            'Drag & drop a .jar file here',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Maximum size: 50 MB per file',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('send-pick-file'),
                onPressed: _interactionLocked ? null : _pickFiles,
                icon: const Icon(Icons.folder_open_outlined),
                label: const Text('Choose .jar files'),
              ),
              _buildProfileButton(compact: true),
            ],
          ),
        ],
      ),
    );

    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (details) {
        setState(() => _dragging = false);
        _onDrop(details);
      },
      child: box,
    );
  }

  Widget _buildSelectedFiles(ThemeData theme) {
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '${_files.length} ${_files.length == 1 ? 'file' : 'files'} '
                'selected',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            TextButton.icon(
              key: const ValueKey('send-clear-files'),
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      _files.clear();
                      _fileError = null;
                    }),
              icon: const Icon(Icons.clear_all, size: 18),
              label: const Text('Clear all'),
            ),
          ],
        ),
        for (var i = 0; i < _files.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.archive_outlined,
                    size: 20,
                    color: colors.onSecondaryContainer,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _files[i].name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSecondaryContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          _files[i].size < 0
                              ? 'Size unknown'
                              : formatFileSize(_files[i].size),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSecondaryContainer,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: i == 0
                        ? const ValueKey('send-remove-file')
                        : ValueKey('send-remove-file-$i'),
                    tooltip: 'Remove ${_files[i].name}',
                    onPressed: _busy ? null : () => _removeFileAt(i),
                    icon: Icon(Icons.close, color: colors.onSecondaryContainer),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildGroupRecipient(ThemeData theme) {
    final colors = theme.colorScheme;
    if (_groupsLoading) {
      return Row(
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 10),
          Text('Loading your groups...', style: theme.textTheme.bodySmall),
        ],
      );
    }
    if (_groupsError != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InlineMessage(
            message: _groupsError!,
            isError: true,
            icon: Icons.error_outline,
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _interactionLocked ? null : _loadGroups,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Retry loading groups'),
            ),
          ),
        ],
      );
    }
    if (_groups.isEmpty) {
      return InlineMessage(
        message:
            'You are not in any group yet. Create or join a group on the '
            'Groups tab, or switch to Username to send to one friend.',
        icon: Icons.group_outlined,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          key: const ValueKey('send-group'),
          initialValue: _groupId,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Group'),
          hint: const Text('Select a group'),
          items: [
            for (final group in _groups)
              DropdownMenuItem<String>(
                value: group.id,
                child: Text(
                  '${group.name} (${group.memberCount} '
                  '${group.memberCount == 1 ? 'member' : 'members'})',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: _interactionLocked
              ? null
              : (value) => setState(() => _groupId = value),
        ),
        const SizedBox(height: 6),
        Text(
          'Every other member of the group receives each selected mod.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _buildUsernameRecipient(ThemeData theme) {
    return TextFormField(
      key: const ValueKey('send-username'),
      controller: _username,
      enabled: !_interactionLocked,
      autocorrect: false,
      textInputAction: TextInputAction.done,
      onFieldSubmitted: (_) => _send(),
      decoration: const InputDecoration(
        labelText: 'Recipient username',
        prefixText: '@',
        hintText: 'friendname',
        helperText: 'They must already have a ModSync account.',
      ),
    );
  }
}
