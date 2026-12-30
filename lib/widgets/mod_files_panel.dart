import 'package:material_ui/material_ui.dart';

import '../services/folder_service.dart';
import '../utils/format.dart';
import 'common.dart';

/// Profile-scoped mods folder panel: access badge, folder location, refresh,
/// add test .jar, import .jar, enable/disable (rename) and delete.
///
/// All file operations go through the [FolderService] passed in (typically a
/// `FolderService.fixed(profile.folderUriOrPath)`), so the Android SAF and
/// Windows file system backends of Phase 1 are reused unchanged.
class ModFilesPanel extends StatefulWidget {
  const ModFilesPanel({
    super.key,
    required this.service,
    required this.onPickFolder,
  });

  final FolderService service;

  /// Picks a (new) folder for the profile. The parent persists it and rebuilds
  /// this panel with a new key/service.
  final Future<void> Function() onPickFolder;

  @override
  State<ModFilesPanel> createState() => _ModFilesPanelState();
}

enum _ModFilter { all, enabled, disabled }

class _ModFilesPanelState extends State<ModFilesPanel> {
  bool _busy = false;
  bool _bootstrapped = false;
  FolderAccessStatus _status = FolderAccessStatus.notSet;
  String? _folder;
  List<ModFile> _files = const <ModFile>[];
  final TextEditingController _search = TextEditingController();
  _ModFilter _filter = _ModFilter.all;

  @override
  void initState() {
    super.initState();
    _search.addListener(_onSearchChanged);
    _bootstrap();
  }

  @override
  void dispose() {
    _search.removeListener(_onSearchChanged);
    _search.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    if (mounted) setState(() {});
  }

  List<ModFile> get _visibleFiles {
    final query = _search.text.trim().toLowerCase();
    return <ModFile>[
      for (final file in _files)
        if ((query.isEmpty || file.name.toLowerCase().contains(query)) &&
            switch (_filter) {
              _ModFilter.all => true,
              _ModFilter.enabled => file.isEnabled,
              _ModFilter.disabled => !file.isEnabled,
            })
          file,
    ];
  }

  Future<void> _bootstrap() async {
    try {
      await _refresh();
    } catch (error) {
      _showSnack('Listing failed: ${folderErrorText(error)}');
    }
  }

  Future<void> _refresh() async {
    final folder = await widget.service.readSavedFolder();
    final status = await widget.service.checkAccess();
    var files = const <ModFile>[];
    Object? listError;
    if (status == FolderAccessStatus.accessible) {
      try {
        files = await widget.service.listModFiles();
      } catch (error) {
        listError = error;
      }
    }
    if (!mounted) return;
    setState(() {
      _bootstrapped = true;
      _folder = folder;
      _status = status;
      _files = files;
    });
    if (listError != null) throw listError;
  }

  Future<void> _reloadAfterMutation() async {
    try {
      await _refresh();
    } catch (_) {
      // The mutation itself succeeded; a listing hiccup is already shown.
    }
  }

  Future<void> _run(
    Future<void> Function() action, {
    required String failurePrefix,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      _showSnack('$failurePrefix: ${folderErrorText(error)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 4)),
      );
  }

  Future<void> _changeFolder() =>
      _run(widget.onPickFolder, failurePrefix: 'Could not pick a folder');

  Future<void> _refreshFiles() => _run(() async {
    await _refresh();
    _showSnack('File list refreshed.');
  }, failurePrefix: 'Refresh failed');

  Future<void> _addTestJar() => _run(() async {
    final name = await widget.service.addTestJar();
    await _reloadAfterMutation();
    _showSnack('Created $name (write access verified).');
  }, failurePrefix: 'Could not add a test .jar');

  Future<void> _importJar() => _run(() async {
    final name = await widget.service.importJarFile();
    if (name == null) return;
    await _reloadAfterMutation();
    _showSnack('Imported $name');
  }, failurePrefix: 'Import failed');

  Future<void> _toggle(ModFile file) {
    final action = file.isEnabled ? 'Disable' : 'Enable';
    return _run(() async {
      final newName = await widget.service.toggleEnabled(file);
      await _reloadAfterMutation();
      _showSnack('$action: renamed to $newName');
    }, failurePrefix: '$action failed for ${file.name}');
  }

  Future<void> _confirmDelete(ModFile file) async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final colors = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          icon: Icon(Icons.delete_outline, color: colors.error),
          title: const Text('Delete file?'),
          content: Text(
            'Permanently delete "${file.name}" from the mods folder?\n\n'
            'This cannot be undone.',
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
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    await _run(() async {
      await widget.service.deleteFile(file);
      await _reloadAfterMutation();
      _showSnack('Deleted ${file.name}');
    }, failurePrefix: 'Delete failed for ${file.name}');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildFolderCard(theme),
        const SizedBox(height: 12),
        _buildFilesCard(theme),
      ],
    );
  }

  Widget _buildFolderCard(ThemeData theme) {
    final colors = theme.colorScheme;
    final isAndroid = widget.service.isAndroid;
    final location = _folder;

    final String note;
    switch (_status) {
      case FolderAccessStatus.notSet:
        note =
            'This profile has no mods folder yet. Pick the folder that holds '
            'its mods (only .jar and .jar.disabled files are listed).';
      case FolderAccessStatus.accessible:
        note = isAndroid
            ? 'Read/write access confirmed. Android keeps this SAF grant across '
                  'restarts. On Android 11+ the picker blocks Android/data and '
                  'Android/obb - choose a folder such as Download/Mods or one '
                  'under Android/media.'
            : 'Read/write access confirmed. The folder path is stored in this '
                  'profile on this device.';
      case FolderAccessStatus.permissionLost:
        note =
            'This folder is not accessible right now (permission revoked, '
            'folder moved or deleted, or storage removed). Pick the folder '
            'again to restore access.';
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.folder_open_outlined,
                      size: 20,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Mods Folder',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                FolderStatusBadge(status: _status),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isAndroid ? 'ANDROID SAF TREE URI' : 'WINDOWS FOLDER PATH',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      letterSpacing: 0.6,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    location ??
                        (_bootstrapped
                            ? 'Not set - no folder picked yet.'
                            : 'Checking saved folder...'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      fontSize: 12.5,
                      height: 1.4,
                      color: location == null
                          ? colors.onSurfaceVariant
                          : colors.onSurface,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              note,
              style: theme.textTheme.bodySmall?.copyWith(
                color: _status == FolderAccessStatus.permissionLost
                    ? colors.error
                    : colors.onSurfaceVariant,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  key: const ValueKey('mods-pick-folder'),
                  onPressed: _busy ? null : _changeFolder,
                  icon: const Icon(Icons.create_new_folder_outlined),
                  label: Text(
                    location == null ? 'Pick Mods Folder' : 'Change Folder',
                  ),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('mods-refresh'),
                  onPressed: _busy || _status == FolderAccessStatus.notSet
                      ? null
                      : _refreshFiles,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Refresh Files'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilesCard(ThemeData theme) {
    final colors = theme.colorScheme;
    final canUseFolder = _status == FolderAccessStatus.accessible;
    final canMutate = canUseFolder && !_busy;
    final visibleFiles = _visibleFiles;
    final enabledCount = _files.where((file) => file.isEnabled).length;
    final disabledCount = _files.length - enabledCount;
    final filtering =
        _search.text.trim().isNotEmpty || _filter != _ModFilter.all;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.inventory_2_outlined,
                  size: 20,
                  color: colors.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Mod Files',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (_busy)
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Text(
                      'Working...',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                Tag(
                  filtering
                      ? '${visibleFiles.length}/${_files.length}'
                      : '${_files.length}',
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Only .jar and .jar.disabled files are shown. Disabling renames a '
              'file to .jar.disabled so launchers skip it.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
                height: 1.35,
              ),
            ),
            if (canUseFolder && _files.isNotEmpty) ...[
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('mods-search'),
                controller: _search,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: 'Search mods...',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          key: const ValueKey('mods-search-clear'),
                          tooltip: 'Clear search',
                          onPressed: _search.clear,
                          icon: const Icon(Icons.close, size: 18),
                        ),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    key: const ValueKey('mods-filter-all'),
                    label: Text('All (${_files.length})'),
                    visualDensity: VisualDensity.compact,
                    selected: _filter == _ModFilter.all,
                    onSelected: (_) => setState(() => _filter = _ModFilter.all),
                  ),
                  ChoiceChip(
                    key: const ValueKey('mods-filter-enabled'),
                    label: Text('Enabled ($enabledCount)'),
                    visualDensity: VisualDensity.compact,
                    selected: _filter == _ModFilter.enabled,
                    onSelected: (_) =>
                        setState(() => _filter = _ModFilter.enabled),
                  ),
                  ChoiceChip(
                    key: const ValueKey('mods-filter-disabled'),
                    label: Text('Disabled ($disabledCount)'),
                    visualDensity: VisualDensity.compact,
                    selected: _filter == _ModFilter.disabled,
                    onSelected: (_) =>
                        setState(() => _filter = _ModFilter.disabled),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: canMutate ? _addTestJar : null,
                  icon: const Icon(Icons.add),
                  label: const Text('Add Test .jar'),
                ),
                OutlinedButton.icon(
                  onPressed: canMutate ? _importJar : null,
                  icon: const Icon(Icons.file_upload_outlined),
                  label: const Text('Import .jar'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Divider(height: 20),
            if (!canUseFolder)
              EmptyState(
                icon: Icons.archive_outlined,
                message: _status == FolderAccessStatus.notSet
                    ? 'Pick a mods folder for this profile to see its .jar '
                          'files here.'
                    : 'Restore access to the saved folder to see its .jar '
                          'files.',
              )
            else if (_files.isEmpty)
              const EmptyState(
                icon: Icons.archive_outlined,
                message:
                    'No .jar or .jar.disabled files in this folder yet.\n'
                    'Use "Add Test .jar" or "Import .jar" to add one.',
              )
            else if (visibleFiles.isEmpty)
              const EmptyState(
                icon: Icons.search_off_outlined,
                message: 'No mods match the current search or filter.',
              )
            else
              ..._buildFileRows(theme, visibleFiles),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildFileRows(ThemeData theme, List<ModFile> files) {
    final rows = <Widget>[];
    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      if (i > 0) rows.add(const Divider(height: 1));
      rows.add(
        _ModFileTile(
          key: ValueKey('tile-${file.id}'),
          file: file,
          busy: _busy,
          onToggle: () => _toggle(file),
          onDelete: () => _confirmDelete(file),
        ),
      );
    }
    return rows;
  }
}

class _ModFileTile extends StatelessWidget {
  const _ModFileTile({
    super.key,
    required this.file,
    required this.busy,
    required this.onToggle,
    required this.onDelete,
  });

  final ModFile file;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final enabled = file.isEnabled;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  Icons.archive_outlined,
                  size: 20,
                  color: enabled ? colors.primary : colors.outline,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      file.name,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Tag(
                          enabled ? 'Enabled' : 'Disabled',
                          icon: enabled
                              ? Icons.toggle_on_outlined
                              : Icons.toggle_off_outlined,
                          background: enabled ? colors.primaryContainer : null,
                          foreground: enabled
                              ? colors.onPrimaryContainer
                              : null,
                        ),
                        Text(
                          formatFileSize(file.sizeBytes),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton.icon(
                key: ValueKey('toggle-${file.name}'),
                onPressed: busy ? null : onToggle,
                icon: Icon(
                  enabled
                      ? Icons.toggle_on_outlined
                      : Icons.toggle_off_outlined,
                  size: 20,
                ),
                label: Text(enabled ? 'Disable' : 'Enable'),
              ),
              const SizedBox(width: 4),
              TextButton.icon(
                key: ValueKey('delete-${file.name}'),
                onPressed: busy ? null : onDelete,
                style: TextButton.styleFrom(foregroundColor: colors.error),
                icon: const Icon(Icons.delete_outline, size: 20),
                label: const Text('Delete'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
