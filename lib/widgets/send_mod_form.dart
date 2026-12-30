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
import '../services/cloud_service.dart';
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

/// The Send Mod form shared by the Windows screen and the mobile dialog.
///
/// Pick / drop a `.jar` (max 50 MB), choose Loader + MC version, then a
/// recipient: either a group (every other member receives it) or a single
/// username. [enableDrop] turns on the desktop drag-and-drop zone.
class SendModForm extends StatefulWidget {
  const SendModForm({
    super.key,
    required this.cloud,
    this.initialGroupId,
    this.onSent,
    this.enableDrop = false,
    this.pickFileOverride,
  });

  final CloudService cloud;

  /// Pre-selects this group as the recipient (used by "Send Mod" inside a
  /// group).
  final String? initialGroupId;
  final ValueChanged<SendModResult>? onSent;
  final bool enableDrop;

  /// Test hook: replaces the platform file picker. Return `null` when the user
  /// cancels.
  final Future<({String name, Uint8List bytes})?> Function()? pickFileOverride;

  @override
  State<SendModForm> createState() => _SendModFormState();
}

class _SendModFormState extends State<SendModForm> {
  final TextEditingController _mcVersion = TextEditingController();
  final TextEditingController _username = TextEditingController();

  _PickedFile? _file;
  String? _fileError;
  String? _submitError;
  String? _loader;
  _RecipientMode _mode = _RecipientMode.group;
  String? _groupId;

  List<GroupInfo> _groups = const <GroupInfo>[];
  bool _groupsLoading = true;
  String? _groupsError;

  bool _busy = false;
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    _groupId = widget.initialGroupId;
    _loadGroups();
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

  // --- File selection -------------------------------------------------------

  void _applyPickedFile({
    required String rawName,
    required int size,
    required Future<Uint8List> Function() read,
  }) {
    final name = p.basename(rawName.replaceAll('\\', '/'));
    final lower = name.toLowerCase();
    String? error;
    if (!lower.endsWith('.jar') || lower == '.jar') {
      error = 'Only .jar files can be sent ("$name" was not added).';
    } else if (size == 0) {
      error = '"$name" is empty (0 bytes).';
    } else if (size > AppConfig.maxModFileBytes) {
      error =
          '"$name" is ${formatFileSize(size)}. The limit is 50 MB, so it was '
          'not added.';
    }
    if (!mounted) return;
    setState(() {
      _submitError = null;
      _fileError = error;
      if (error == null) {
        _file = (name: name, size: size, read: read);
      }
    });
  }

  Future<void> _acceptXFile(XFile file) async {
    final rawName = file.name.isNotEmpty ? file.name : file.path;
    var size = -1;
    try {
      size = await file.length();
    } catch (_) {
      size = -1;
    }
    _applyPickedFile(rawName: rawName, size: size, read: file.readAsBytes);
  }

  Future<void> _pickFile() async {
    if (_busy) return;
    try {
      final override = widget.pickFileOverride;
      if (override != null) {
        final picked = await override();
        if (picked == null || !mounted) return;
        final bytes = picked.bytes;
        _applyPickedFile(
          rawName: picked.name,
          size: bytes.length,
          read: () async => bytes,
        );
        return;
      }
      if (Platform.isAndroid) {
        // The system document picker with "*/*" so .jar files are never
        // greyed out by providers that report an unusual MIME type.
        final picked = await Saf().pickFile(mimeTypes: const <String>['*/*']);
        if (picked == null || !mounted) return;
        if (picked.isDir) {
          setState(() => _fileError = 'Folders cannot be sent. Pick a .jar.');
          return;
        }
        final saf = Saf();
        _applyPickedFile(
          rawName: picked.name,
          size: picked.length,
          read: () => saf.readFileBytes(picked.uri),
        );
        return;
      }

      final picked = await openFile(
        acceptedTypeGroups: const <XTypeGroup>[
          XTypeGroup(label: 'Java mod (.jar)', extensions: <String>['jar']),
        ],
        confirmButtonText: 'Select .jar',
      );
      if (picked == null || !mounted) return;
      await _acceptXFile(picked);
    } catch (error) {
      if (!mounted) return;
      setState(() => _fileError = friendlyCloudError(error));
    }
  }

  Future<void> _onDrop(DropDoneDetails details) async {
    if (_busy || details.files.isEmpty) return;
    if (details.files.length > 1) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'Only one mod can be sent at a time. Using the first file.',
            ),
            duration: Duration(seconds: 3),
          ),
        );
    }
    await _acceptXFile(details.files.first);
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

  Future<void> _send() async {
    if (_busy) return;
    final file = _file;
    String? problem;
    if (file == null) {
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
    });
    try {
      final bytes = await file!.read();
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
      if (!mounted) return;
      setState(() {
        _busy = false;
        _file = null;
        _fileError = null;
        _submitError = null;
      });
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(_successMessage(result)),
            duration: const Duration(seconds: 4),
          ),
        );
      widget.onSent?.call(result);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _submitError = friendlyCloudError(error);
      });
    }
  }

  // --- UI -------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, '1 · MOD FILE'),
        const SizedBox(height: 8),
        _buildFilePicker(theme),
        if (_file != null) ...[
          const SizedBox(height: 10),
          _buildSelectedFile(theme, _file!),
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
            final loaderField = DropdownButtonFormField<String>(
              key: const ValueKey('send-loader'),
              initialValue: _loader,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Loader'),
              hint: const Text('Select loader'),
              items: [
                for (final loader in ModProfile.loaders)
                  DropdownMenuItem<String>(value: loader, child: Text(loader)),
              ],
              onChanged: _busy
                  ? null
                  : (value) {
                      if (value != null) setState(() => _loader = value);
                    },
            );
            final versionField = TextFormField(
              key: const ValueKey('send-mc-version'),
              controller: _mcVersion,
              enabled: !_busy,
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
                onPressed: _busy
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
          onSelectionChanged: _busy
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
          onPressed: _busy ? null : _send,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          icon: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.send_outlined),
          label: Text(_busy ? 'Uploading...' : 'Send Mod'),
        ),
        if (_busy) ...[
          const SizedBox(height: 10),
          const LinearProgressIndicator(minHeight: 3),
          const SizedBox(height: 6),
          Text(
            'Uploading ${_file?.name ?? 'mod'} (up to 50 MB)...',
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

  Widget _buildFilePicker(ThemeData theme) {
    if (!widget.enableDrop) {
      return OutlinedButton.icon(
        key: const ValueKey('send-pick-file'),
        onPressed: _busy ? null : _pickFile,
        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: const Icon(Icons.attach_file),
        label: Text(
          _file == null ? 'Choose .jar file' : 'Choose a different .jar file',
        ),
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
            'Maximum size: 50 MB',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            key: const ValueKey('send-pick-file'),
            onPressed: _busy ? null : _pickFile,
            icon: const Icon(Icons.folder_open_outlined),
            label: const Text('Choose .jar'),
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

  Widget _buildSelectedFile(ThemeData theme, _PickedFile file) {
    final colors = theme.colorScheme;
    return Container(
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
                  file.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSecondaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  file.size < 0 ? 'Size unknown' : formatFileSize(file.size),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSecondaryContainer,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            key: const ValueKey('send-remove-file'),
            tooltip: 'Remove file',
            onPressed: _busy
                ? null
                : () => setState(() {
                    _file = null;
                    _fileError = null;
                  }),
            icon: Icon(Icons.close, color: colors.onSecondaryContainer),
          ),
        ],
      ),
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
              onPressed: _busy ? null : _loadGroups,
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
          onChanged: _busy ? null : (value) => setState(() => _groupId = value),
        ),
        const SizedBox(height: 6),
        Text(
          'Every other member of the group receives this mod.',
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
      enabled: !_busy,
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
