import 'package:material_ui/material_ui.dart';

import '../models/mod_profile.dart';
import '../services/folder_service.dart';
import '../services/profile_store.dart';
import '../utils/cloud_errors.dart';
import '../utils/ids.dart';
import 'common.dart';

/// Shows the create / edit profile dialog. Resolves to `true` when saved.
Future<bool?> showProfileFormDialog(
  BuildContext context, {
  required ProfileStore store,
  ModProfile? existing,
}) {
  return showDialog<bool>(
    context: context,
    builder: (_) => ProfileFormDialog(store: store, existing: existing),
  );
}

/// Confirmation dialog for deleting a local profile. Deleting only removes
/// the app metadata; the mods folder and its files are never touched.
Future<bool> confirmDeleteProfile(
  BuildContext context,
  ModProfile profile,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final colors = Theme.of(dialogContext).colorScheme;
      return AlertDialog(
        key: const ValueKey('delete-profile-dialog'),
        icon: Icon(Icons.delete_outline, color: colors.error),
        title: Text('Delete "${profile.name}"?'),
        content: const Text(
          'This removes the profile from ModSync on this device only.\n\n'
          'Files in its mods folder are never deleted - your .jar mods stay '
          'in the folder and can be added to another profile later.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('delete-profile-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('delete-profile-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: colors.error,
              foregroundColor: colors.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete Profile'),
          ),
        ],
      );
    },
  );
  return confirmed == true;
}

/// Form for a local profile: name, loader, MC version and mods folder.
class ProfileFormDialog extends StatefulWidget {
  const ProfileFormDialog({super.key, required this.store, this.existing});

  final ProfileStore store;
  final ModProfile? existing;

  @override
  State<ProfileFormDialog> createState() => _ProfileFormDialogState();
}

class _ProfileFormDialogState extends State<ProfileFormDialog> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late final TextEditingController _mcVersion = TextEditingController(
    text: widget.existing?.mcVersion ?? '',
  );
  late String _loader = widget.existing?.loader ?? ModProfile.loaders.first;
  String? _folder;
  bool _pickingFolder = false;
  bool _saving = false;
  String? _error;

  bool get _isEdit => widget.existing != null;
  bool get _busy => _pickingFolder || _saving;

  @override
  void initState() {
    super.initState();
    _folder = widget.existing?.folderUriOrPath;
  }

  @override
  void dispose() {
    _name.dispose();
    _mcVersion.dispose();
    super.dispose();
  }

  Future<void> _pickFolder() async {
    if (_busy) return;
    setState(() {
      _pickingFolder = true;
      _error = null;
    });
    try {
      // A fixed service with the current folder as the picker's starting hint.
      final picked = await FolderService.fixed(_folder ?? '').pickFolder();
      if (!mounted) return;
      if (picked != null) setState(() => _folder = picked);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = friendlyCloudError(error));
    } finally {
      if (mounted) setState(() => _pickingFolder = false);
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final folder = _folder;
    if (folder == null || folder.isEmpty) {
      setState(() => _error = 'Pick a mods folder for this profile.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final name = _name.text.trim();
      final mcVersion = _mcVersion.text.trim();
      final existing = widget.existing;
      if (existing == null) {
        await widget.store.add(
          ModProfile(
            id: generateUuidV4(),
            name: name,
            loader: _loader,
            mcVersion: mcVersion,
            folderUriOrPath: folder,
          ),
        );
      } else {
        await widget.store.update(
          existing.copyWith(
            name: name,
            loader: _loader,
            mcVersion: mcVersion,
            folderUriOrPath: folder,
          ),
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = friendlyCloudError(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final folder = _folder;
    return AlertDialog(
      scrollable: true,
      title: Text(_isEdit ? 'Edit Profile' : 'New Profile'),
      content: SizedBox(
        width: 420,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                key: const ValueKey('profile-name'),
                controller: _name,
                enabled: !_busy,
                maxLength: 40,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                validator: (value) => (value == null || value.trim().isEmpty)
                    ? 'Enter a profile name.'
                    : null,
                decoration: const InputDecoration(
                  labelText: 'Profile name',
                  hintText: 'e.g. Main Forge 1.20.1',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: const ValueKey('profile-loader'),
                initialValue: _loader,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Loader'),
                items: [
                  for (final loader in ModProfile.loaders)
                    DropdownMenuItem<String>(
                      value: loader,
                      child: Text(loader),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (value) {
                        if (value != null) setState(() => _loader = value);
                      },
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('profile-mc-version'),
                controller: _mcVersion,
                enabled: !_busy,
                maxLength: 20,
                textInputAction: TextInputAction.done,
                validator: (value) {
                  final text = (value ?? '').trim();
                  if (text.isEmpty) return 'Enter the Minecraft version.';
                  if (text.contains(' ')) return 'No spaces allowed.';
                  return null;
                },
                decoration: const InputDecoration(
                  labelText: 'Minecraft version',
                  hintText: 'e.g. 1.20.1',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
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
              const SizedBox(height: 14),
              Text(
                'MODS FOLDER',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  letterSpacing: 0.6,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  folder ?? 'No folder selected yet.',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    height: 1.35,
                    color: folder == null
                        ? colors.onSurfaceVariant
                        : colors.onSurface,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const ValueKey('profile-pick-folder'),
                  onPressed: _busy ? null : _pickFolder,
                  icon: _pickingFolder
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.create_new_folder_outlined),
                  label: Text(
                    _pickingFolder
                        ? 'Opening picker...'
                        : folder == null
                        ? 'Pick Folder'
                        : 'Change Folder',
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                InlineMessage(message: _error!, isError: true),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('profile-save'),
          onPressed: _busy ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(_isEdit ? 'Save Changes' : 'Create Profile'),
        ),
      ],
    );
  }
}
