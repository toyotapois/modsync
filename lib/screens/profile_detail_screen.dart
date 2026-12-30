import 'package:material_ui/material_ui.dart';

import '../models/mod_profile.dart';
import '../services/folder_service.dart';
import '../services/profile_store.dart';
import '../widgets/common.dart';
import '../widgets/mod_files_panel.dart';
import '../widgets/profile_form_dialog.dart';

/// One profile: its loader / MC version and the mods folder operations from
/// Phase 1 (list, add, import, enable/disable, delete).
class ProfileDetailScreen extends StatefulWidget {
  const ProfileDetailScreen({
    super.key,
    required this.store,
    required this.profileId,
  });

  final ProfileStore store;
  final String profileId;

  @override
  State<ProfileDetailScreen> createState() => _ProfileDetailScreenState();
}

class _ProfileDetailScreenState extends State<ProfileDetailScreen> {
  FolderService? _service;
  String? _serviceFolder;

  /// Keeps one [FolderService.fixed] per folder so the panel state stays
  /// stable; a folder change creates a new service (and a new panel key).
  FolderService _serviceFor(ModProfile profile) {
    if (_service == null || _serviceFolder != profile.folderUriOrPath) {
      _service = FolderService.fixed(profile.folderUriOrPath);
      _serviceFolder = profile.folderUriOrPath;
    }
    return _service!;
  }

  Future<void> _changeFolder(ModProfile profile) async {
    final picked = await FolderService.fixed(
      profile.folderUriOrPath,
    ).pickFolder();
    if (picked == null || !mounted) return;
    final current = widget.store.profileById(profile.id);
    if (current == null) return;
    await widget.store.update(current.copyWith(folderUriOrPath: picked));
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('Mods folder updated.'),
          duration: Duration(seconds: 3),
        ),
      );
  }

  Future<void> _confirmRemove(ModProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final colors = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          icon: Icon(Icons.delete_outline, color: colors.error),
          title: const Text('Remove profile?'),
          content: Text(
            'Remove "${profile.name}" from this device?\n\n'
            'Files in its mods folder are not deleted. Mods already installed '
            'there stay in the folder.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Remove'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    await widget.store.remove(profile.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final profile = widget.store.profileById(widget.profileId);
        if (profile == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('Profile')),
            body: const Center(child: Text('This profile no longer exists.')),
          );
        }
        final service = _serviceFor(profile);
        return Scaffold(
          appBar: AppBar(
            title: Text(profile.name, overflow: TextOverflow.ellipsis),
            actions: [
              IconButton(
                key: const ValueKey('edit-profile'),
                tooltip: 'Edit profile',
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => showProfileFormDialog(
                  context,
                  store: widget.store,
                  existing: profile,
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'More options',
                onSelected: (value) {
                  if (value == 'remove') _confirmRemove(profile);
                },
                itemBuilder: (_) => const [
                  PopupMenuItem<String>(
                    value: 'remove',
                    child: Row(
                      children: [
                        Icon(Icons.delete_outline, size: 18),
                        SizedBox(width: 8),
                        Text('Remove profile'),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                  children: [
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          children: [
                            Icon(
                              Icons.layers_outlined,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    profile.name,
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      Tag(
                                        profile.loader,
                                        icon: Icons.memory_outlined,
                                        background:
                                            theme.colorScheme.primaryContainer,
                                        foreground: theme
                                            .colorScheme
                                            .onPrimaryContainer,
                                      ),
                                      Tag(
                                        'Minecraft ${profile.mcVersion}',
                                        icon: Icons.videogame_asset_outlined,
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    ModFilesPanel(
                      key: ValueKey(
                        'mods-${profile.id}-${profile.folderUriOrPath}',
                      ),
                      service: service,
                      onPickFolder: () => _changeFolder(profile),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
