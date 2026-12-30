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

  Future<void> _editProfile(ModProfile profile) async {
    final saved = await showProfileFormDialog(
      context,
      store: widget.store,
      existing: profile,
    );
    if (saved == true && mounted) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('Profile updated.'),
            duration: Duration(seconds: 3),
          ),
        );
    }
  }

  Future<void> _deleteProfile(ModProfile profile) async {
    final confirmed = await confirmDeleteProfile(context, profile);
    if (!confirmed || !mounted) return;
    await widget.store.remove(profile.id);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            'Deleted profile "${profile.name}". Its mods folder was not '
            'changed.',
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    Navigator.of(context).pop();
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
                tooltip: 'Rename / Edit profile',
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => _editProfile(profile),
              ),
              PopupMenuButton<String>(
                key: const ValueKey('profile-more-menu'),
                tooltip: 'More options',
                onSelected: (value) {
                  if (value == 'delete') _deleteProfile(profile);
                },
                itemBuilder: (_) => const [
                  PopupMenuItem<String>(
                    value: 'delete',
                    child: Row(
                      children: [
                        Icon(Icons.delete_outline, size: 18),
                        SizedBox(width: 8),
                        Text('Delete profile'),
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
