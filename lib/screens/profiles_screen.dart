import 'package:material_ui/material_ui.dart';

import '../models/mod_profile.dart';
import '../services/profile_store.dart';
import '../widgets/common.dart';
import '../widgets/profile_form_dialog.dart';
import 'profile_detail_screen.dart';

/// Lists the local profiles and lets the user create, rename/edit or delete
/// them. Deleting a profile removes only app metadata; the mods folder is
/// never touched.
class ProfilesScreen extends StatelessWidget {
  const ProfilesScreen({super.key, required this.store});

  final ProfileStore store;

  void _showSnack(BuildContext context, String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 3)),
      );
  }

  Future<void> _newProfile(BuildContext context) async {
    final saved = await showProfileFormDialog(context, store: store);
    if (saved == true && context.mounted) {
      _showSnack(context, 'Profile created.');
    }
  }

  Future<void> _editProfile(BuildContext context, ModProfile profile) async {
    final saved = await showProfileFormDialog(
      context,
      store: store,
      existing: profile,
    );
    if (saved == true && context.mounted) {
      _showSnack(context, 'Profile updated.');
    }
  }

  Future<void> _deleteProfile(BuildContext context, ModProfile profile) async {
    final confirmed = await confirmDeleteProfile(context, profile);
    if (!confirmed || !context.mounted) return;
    await store.remove(profile.id);
    if (!context.mounted) return;
    _showSnack(
      context,
      'Deleted profile "${profile.name}". Its mods folder was not changed.',
    );
  }

  void _openProfile(BuildContext context, ModProfile profile) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            ProfileDetailScreen(store: store, profileId: profile.id),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final profiles = store.profiles;
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 540),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Profiles',
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Local to this device. Each profile has its own '
                            'loader, Minecraft version and mods folder.',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                    FilledButton.icon(
                      key: const ValueKey('new-profile'),
                      onPressed: () => _newProfile(context),
                      icon: const Icon(Icons.add),
                      label: const Text('New Profile'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (!store.loaded)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 40),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (profiles.isEmpty)
                  const Card(
                    child: Padding(
                      padding: EdgeInsets.all(20),
                      child: EmptyState(
                        icon: Icons.style_outlined,
                        message:
                            'No profiles yet.\n'
                            'Create one for each mod loader + Minecraft '
                            'version you play - for example "Forge 1.20.1".\n'
                            'Accepted inbox mods are installed into the '
                            'profile with the matching loader and version.',
                      ),
                    ),
                  )
                else ...[
                  Text(
                    '${profiles.length} '
                    '${profiles.length == 1 ? 'profile' : 'profiles'}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final profile in profiles) ...[
                    _ProfileCard(
                      profile: profile,
                      onTap: () => _openProfile(context, profile),
                      onEdit: () => _editProfile(context, profile),
                      onDelete: () => _deleteProfile(context, profile),
                    ),
                    const SizedBox(height: 10),
                  ],
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.profile,
    required this.onTap,
    required this.onEdit,
    required this.onDelete,
  });

  final ModProfile profile;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('profile-${profile.id}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 4, 14),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.layers_outlined,
                  color: colors.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      profile.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        Tag(
                          profile.loader,
                          icon: Icons.memory_outlined,
                          background: colors.primaryContainer,
                          foreground: colors.onPrimaryContainer,
                        ),
                        Tag(
                          'Minecraft ${profile.mcVersion}',
                          icon: Icons.videogame_asset_outlined,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      profile.folderUriOrPath,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                        fontSize: 11.5,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                key: ValueKey('profile-menu-${profile.id}'),
                tooltip: 'Profile options',
                onSelected: (value) {
                  if (value == 'edit') onEdit();
                  if (value == 'delete') onDelete();
                },
                itemBuilder: (_) => const [
                  PopupMenuItem<String>(
                    value: 'edit',
                    child: Row(
                      children: [
                        Icon(Icons.edit_outlined, size: 18),
                        SizedBox(width: 8),
                        Text('Rename / Edit'),
                      ],
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'delete',
                    child: Row(
                      children: [
                        Icon(Icons.delete_outline, size: 18),
                        SizedBox(width: 8),
                        Text('Delete'),
                      ],
                    ),
                  ),
                ],
              ),
              Icon(Icons.chevron_right, color: colors.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}
