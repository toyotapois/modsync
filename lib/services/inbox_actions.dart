import 'package:material_ui/material_ui.dart';

import '../models/cloud_models.dart';
import '../models/mod_profile.dart';
import '../utils/cloud_errors.dart';
import '../utils/ids.dart';
import 'cloud_service.dart';
import 'folder_service.dart';
import 'inbox_controller.dart';
import 'profile_store.dart';

/// Picks a mods folder. Injectable so widget tests do not need a platform
/// file picker.
typedef FolderPicker = Future<String?> Function();

/// What to do when a mod with the same file name already exists in the target
/// profile's mods folder.
enum ModConflictChoice {
  /// Replace the existing file with the incoming mod.
  overwrite,

  /// Keep the existing file and answer the transfer without installing.
  keepExisting,

  /// Leave the transfer pending so it can be handled later.
  cancel,
}

/// What happened after the user tried to answer an inbox item.
enum InboxActionOutcome {
  /// The transfer was accepted/rejected and cleanup ran.
  answered,

  /// The user cancelled a picker/dialog, or an error was shown. Keep the
  /// item pending (and keep a live popup open) so it can be retried.
  cancelled,

  /// Another device already answered/removed this row. Refresh and close.
  handledElsewhere,
}

/// Shared Accept / Reject workflow used by both the Inbox screen and the live
/// incoming-mod popup, so both paths run the exact same folder checks,
/// profile picker / create-profile flow, Storage cleanup and messages.
class InboxActions {
  InboxActions({
    required this.cloud,
    required this.inbox,
    required this.profiles,
    this.pickFolder,
    this.onMessage,
  });

  final CloudService cloud;
  final InboxController inbox;
  final ProfileStore profiles;
  final FolderPicker? pickFolder;

  /// Shows a user-facing message (snackbar). Optional so tests can capture it.
  final void Function(String message, {bool isError})? onMessage;

  void _showMessage(String message, {bool isError = false}) {
    onMessage?.call(message, isError: isError);
  }

  // --- Accept ---------------------------------------------------------------

  /// Installs [item] into a matching local profile (offering to create one
  /// when none matches, or a picker when several match), then answers the
  /// transfer and runs Storage auto-cleanup.
  Future<InboxActionOutcome> accept({
    required BuildContext context,
    required InboxItem item,
    required ValueChanged<bool> setBusy,
    bool refreshInbox = true,
  }) async {
    setBusy(true);
    try {
      await profiles.load();
      if (!context.mounted) return InboxActionOutcome.cancelled;

      final matches = profiles.matching(item.loader, item.mcVersion);
      if (matches.isEmpty) {
        final wantsProfile = await _showNoProfileDialog(context, item);
        if (wantsProfile != true || !context.mounted) {
          return InboxActionOutcome.cancelled;
        }
        return await _createProfileAndInstall(context, item);
      }
      if (matches.length == 1) {
        return await _installInto(context, item, matches.first);
      }
      final chosen = await _showProfilePicker(context, item, matches);
      if (chosen == null || !context.mounted) {
        return InboxActionOutcome.cancelled;
      }
      return await _installInto(context, item, chosen);
    } finally {
      setBusy(false);
      if (refreshInbox) await inbox.refresh();
    }
  }

  /// 0 matching profiles: pick a folder, create the profile, then install.
  Future<InboxActionOutcome> _createProfileAndInstall(
    BuildContext context,
    InboxItem item,
  ) async {
    try {
      final picker = pickFolder ?? () => FolderService.fixed('').pickFolder();
      final folder = await picker();
      if (folder == null || folder.isEmpty) {
        return InboxActionOutcome.cancelled; // Picker cancelled.
      }
      if (!context.mounted) return InboxActionOutcome.cancelled;
      final profile = ModProfile(
        id: generateUuidV4(),
        name: _profileLabel(item),
        loader: _canonicalLoader(item.loader),
        mcVersion: item.mcVersion.trim(),
        folderUriOrPath: folder,
      );
      await profiles.add(profile);
      if (!context.mounted) return InboxActionOutcome.cancelled;
      return await _installInto(context, item, profile);
    } catch (error) {
      _showMessage(
        'Could not create the profile: ${friendlyCloudError(error)}',
        isError: true,
      );
      return InboxActionOutcome.cancelled;
    }
  }

  /// Check folder access -> same-name conflict dialog -> download -> (delete
  /// existing when overwriting) -> saveBytes -> respondToTransfer ->
  /// cleanupTransferIfDone. This is the one install path for both Inbox and
  /// the live popup.
  Future<InboxActionOutcome> _installInto(
    BuildContext context,
    InboxItem item,
    ModProfile profile,
  ) async {
    try {
      final folder = profile.folderUriOrPath;
      if (folder.isEmpty) {
        throw CloudException(
          'Profile "${profile.name}" has no mods folder. Open the profile and '
          'pick a folder first.',
        );
      }
      final service = FolderService.fixed(folder);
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
          'Open the profile and restore access to the folder, then accept '
          'again.',
        );
      }

      final targetName = _safeFileName(item.fileName);
      final existing = await _findExistingModFile(service, targetName);
      var overwrite = false;
      if (existing != null) {
        if (!context.mounted) return InboxActionOutcome.cancelled;
        final choice = await _showConflictDialog(
          context,
          item: item,
          targetName: targetName,
          existingName: existing.name,
          profileName: profile.name,
        );
        if (choice == null || choice == ModConflictChoice.cancel) {
          return InboxActionOutcome.cancelled;
        }
        if (choice == ModConflictChoice.keepExisting) {
          return await _answerKeepingExisting(
            item: item,
            profileName: profile.name,
            existingName: existing.name,
          );
        }
        overwrite = true;
      }

      final bytes = await cloud.downloadMod(item.storagePath);

      if (overwrite) {
        // Re-list right before replacing so the freshest SAF URI/path is
        // deleted, then saveBytes writes the exact original name again.
        final current = await _findExistingModFile(service, targetName);
        if (current != null) await service.deleteFile(current);
      }
      final savedAs = await service.saveBytes(targetName, bytes);

      bool updated;
      try {
        updated = await cloud.respondToTransfer(
          recipientRowId: item.recipientRowId,
          accept: true,
        );
      } catch (error) {
        throw CloudException(
          '"$savedAs" was saved into "${profile.name}", but the server could '
          'not be updated: ${friendlyCloudError(error)} Accept again to retry '
          '(a second copy may be saved).',
        );
      }

      if (!updated) {
        // Another device answered while the file was downloading/saving.
        _showMessage(
          'This mod was already answered on another device. A copy of '
          '"$savedAs" was saved into "${profile.name}".',
          isError: true,
        );
        return InboxActionOutcome.handledElsewhere;
      }

      var message = 'Installed "$savedAs" into "${profile.name}".';
      final warning = await _cleanup(item);
      if (warning != null) message = '$message $warning';
      _showMessage(message);
      return InboxActionOutcome.answered;
    } catch (error) {
      _showMessage(friendlyCloudError(error), isError: true);
      return InboxActionOutcome.cancelled;
    }
  }

  /// Answers the transfer without installing when the user chose to keep the
  /// existing same-name file.
  Future<InboxActionOutcome> _answerKeepingExisting({
    required InboxItem item,
    required String profileName,
    required String existingName,
  }) async {
    try {
      final updated = await cloud.respondToTransfer(
        recipientRowId: item.recipientRowId,
        accept: true,
      );
      if (!updated) {
        _showMessage(
          'This mod was already answered on another device.',
          isError: true,
        );
        return InboxActionOutcome.handledElsewhere;
      }
      var message =
          'Kept existing "$existingName" in "$profileName"; the new copy was '
          'not installed.';
      final warning = await _cleanup(item);
      if (warning != null) message = '$message $warning';
      _showMessage(message);
      return InboxActionOutcome.answered;
    } catch (error) {
      _showMessage(friendlyCloudError(error), isError: true);
      return InboxActionOutcome.cancelled;
    }
  }

  /// 3-way Material 3 dialog shown when the target profile already contains a
  /// file with the incoming mod's name.
  Future<ModConflictChoice?> _showConflictDialog(
    BuildContext context, {
    required InboxItem item,
    required String targetName,
    required String existingName,
    required String profileName,
  }) {
    return showDialog<ModConflictChoice>(
      context: context,
      builder: (dialogContext) {
        final colors = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          key: const ValueKey('overwrite-conflict-dialog'),
          icon: Icon(Icons.warning_amber_rounded, color: colors.tertiary),
          title: const Text('Mod already exists'),
          content: Text(
            '"$targetName" already exists in "$profileName"'
            '${existingName != targetName ? ' as "$existingName"' : ''}.\n\n'
            'Overwrite replaces the existing file with the incoming mod. '
            'Keep Existing leaves your file untouched and skips this copy. '
            'Cancel leaves the transfer pending.',
          ),
          actions: [
            TextButton(
              key: const ValueKey('conflict-cancel'),
              onPressed: () =>
                  Navigator.of(dialogContext).pop(ModConflictChoice.cancel),
              child: const Text('Cancel'),
            ),
            TextButton(
              key: const ValueKey('conflict-keep'),
              onPressed: () => Navigator.of(
                dialogContext,
              ).pop(ModConflictChoice.keepExisting),
              child: const Text('Keep Existing'),
            ),
            FilledButton(
              key: const ValueKey('conflict-overwrite'),
              onPressed: () =>
                  Navigator.of(dialogContext).pop(ModConflictChoice.overwrite),
              child: const Text('Overwrite'),
            ),
          ],
        );
      },
    );
  }

  Future<ModFile?> _findExistingModFile(
    FolderService service,
    String targetName,
  ) async {
    final wanted = targetName.toLowerCase();
    final files = await service.listModFiles();
    for (final file in files) {
      if (file.name.toLowerCase() == wanted) return file;
    }
    return null;
  }

  String _safeFileName(String raw) {
    final normalized = raw.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    final base = (slash < 0 ? normalized : normalized.substring(slash + 1))
        .trim();
    return base.isEmpty ? 'mod.jar' : base;
  }

  /// 2+ matching profiles: let the user pick the destination.
  Future<ModProfile?> _showProfilePicker(
    BuildContext context,
    InboxItem item,
    List<ModProfile> matches,
  ) {
    return showDialog<ModProfile>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        final colors = theme.colorScheme;
        return AlertDialog(
          title: const Text('Choose a profile'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${matches.length} profiles match ${_profileLabel(item)}. '
                  'Pick where to install "${item.fileName}".',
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
                      for (final profile in matches)
                        Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            key: ValueKey('pick-profile-${profile.id}'),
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
                              profile.folderUriOrPath,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontFamily: 'monospace',
                                fontSize: 11.5,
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
  }

  /// 0 matching profiles: explain, then offer "Create & Install".
  Future<bool?> _showNoProfileDialog(BuildContext context, InboxItem item) {
    final label = _profileLabel(item);
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final colors = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          icon: Icon(Icons.layers_clear_outlined, color: colors.primary),
          title: Text('No profile for $label'),
          content: Text(
            'You do not have a local profile for $label yet.\n\n'
            'Tap "Create & Install" to pick a mods folder now. A profile for '
            '$label is created and "${item.fileName}" is installed straight '
            'into that folder.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('inbox-create-install'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Create & Install'),
            ),
          ],
        );
      },
    );
  }

  // --- Reject ---------------------------------------------------------------

  Future<InboxActionOutcome> reject({
    required BuildContext context,
    required InboxItem item,
    required ValueChanged<bool> setBusy,
    bool refreshInbox = true,
  }) async {
    setBusy(true);
    try {
      final updated = await cloud.respondToTransfer(
        recipientRowId: item.recipientRowId,
        accept: false,
      );
      if (!updated) {
        _showMessage(
          'This mod was already answered on another device.',
          isError: true,
        );
        return InboxActionOutcome.handledElsewhere;
      }
      var message = 'Rejected "${item.fileName}".';
      final warning = await _cleanup(item);
      if (warning != null) message = '$message $warning';
      _showMessage(message);
      return InboxActionOutcome.answered;
    } catch (error) {
      _showMessage(friendlyCloudError(error), isError: true);
      return InboxActionOutcome.cancelled;
    } finally {
      setBusy(false);
      if (refreshInbox) await inbox.refresh();
    }
  }

  /// Auto-cleanup once every recipient has answered. Failures are returned as
  /// a non-fatal warning: the accept / reject itself already succeeded.
  Future<String?> _cleanup(InboxItem item) async {
    try {
      await cloud.cleanupTransferIfDone(
        transferId: item.transferId,
        storagePath: item.storagePath,
      );
      return null;
    } catch (error) {
      return 'Server file cleanup failed: ${friendlyCloudError(error)}';
    }
  }

  // --- Helpers --------------------------------------------------------------

  String _profileLabel(InboxItem item) {
    final label = '${item.loader} ${item.mcVersion}'.trim();
    return label.isEmpty ? 'this mod' : label;
  }

  String _canonicalLoader(String raw) {
    final wanted = raw.trim().toLowerCase();
    for (final loader in ModProfile.loaders) {
      if (loader.toLowerCase() == wanted) return loader;
    }
    return ModProfile.loaders.first;
  }
}
