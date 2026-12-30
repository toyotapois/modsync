import 'package:material_ui/material_ui.dart';

import '../models/cloud_models.dart';
import '../services/cloud_service.dart';
import '../utils/cloud_errors.dart';
import '../utils/format.dart';
import '../widgets/common.dart';

/// Transfer History: recent sent and received mods with their answer status
/// (Accepted / Rejected / Pending), counterpart, file name, size and date.
///
/// "Clear Old History" removes completed records older than 7 days for the
/// signed-in user through [CloudService.clearOldHistory].
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key, required this.cloud});

  final CloudService cloud;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  List<TransferHistoryEntry> _entries = const <TransferHistoryEntry>[];
  bool _loading = true;
  bool _refreshing = false;
  bool _clearing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _load({bool showSpinner = true}) async {
    if (!mounted) return;
    setState(() {
      if (showSpinner && _entries.isEmpty) {
        _loading = true;
      } else {
        _refreshing = true;
      }
      _error = null;
    });
    try {
      final entries = await widget.cloud.fetchTransferHistory();
      if (!mounted) return;
      setState(() => _entries = entries);
    } catch (error) {
      if (!mounted) return;
      final message = friendlyCloudError(error);
      if (_entries.isEmpty) {
        setState(() => _error = message);
      } else {
        _showSnack('Refresh failed: $message', isError: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _refreshing = false;
        });
      }
    }
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final colors = Theme.of(context).colorScheme;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            message,
            style: isError ? TextStyle(color: colors.onErrorContainer) : null,
          ),
          backgroundColor: isError ? colors.errorContainer : null,
          duration: Duration(seconds: isError ? 6 : 4),
        ),
      );
  }

  Future<void> _clearOldHistory() async {
    if (_clearing) return;
    final colors = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          key: const ValueKey('history-clear-dialog'),
          icon: Icon(Icons.auto_delete_outlined, color: colors.primary),
          title: const Text('Clear old history?'),
          content: const Text(
            'This removes your completed sent and received records older than '
            '7 days.\n\nPending transfers and anything newer stay. This cannot '
            'be undone.',
          ),
          actions: [
            TextButton(
              key: const ValueKey('history-clear-cancel'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('history-clear-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Clear Old History'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    setState(() => _clearing = true);
    try {
      final removed = await widget.cloud.clearOldHistory();
      if (!mounted) return;
      _showSnack(
        removed == 0
            ? 'No completed history older than 7 days to clear.'
            : 'Cleared $removed old history ${removed == 1 ? 'record' : 'records'}.',
      );
      await _load(showSpinner: false);
    } catch (error) {
      if (!mounted) return;
      _showSnack(
        'Could not clear old history: ${friendlyCloudError(error)}',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Transfer History'),
        actions: [
          IconButton(
            key: const ValueKey('history-refresh'),
            tooltip: 'Refresh history',
            onPressed: (_refreshing || _loading)
                ? null
                : () => _load(showSpinner: false),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: RefreshIndicator(
              onRefresh: () => _load(showSpinner: false),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 520),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'History',
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Recent mods you sent and received. Pending '
                              'transfers stay until answered; old completed '
                              'records can be cleared below.',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colors.onSurfaceVariant,
                                height: 1.35,
                              ),
                            ),
                          ],
                        ),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('history-clear-old'),
                        onPressed: (_clearing || _loading)
                            ? null
                            : _clearOldHistory,
                        icon: _clearing
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.auto_delete_outlined),
                        label: Text(
                          _clearing ? 'Clearing...' : 'Clear Old History',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (_refreshing) ...[
                    const LinearProgressIndicator(minHeight: 3),
                    const SizedBox(height: 10),
                  ],
                  if (_loading && _entries.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 40),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (_error != null && _entries.isEmpty)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            InlineMessage(
                              message: _error!,
                              isError: true,
                              icon: Icons.error_outline,
                            ),
                            const SizedBox(height: 10),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: FilledButton.tonalIcon(
                                onPressed: () => _load(),
                                icon: const Icon(Icons.refresh),
                                label: const Text('Try Again'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else if (_entries.isEmpty)
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(20),
                        child: EmptyState(
                          icon: Icons.history_toggle_off,
                          message:
                              'No transfer history yet.\n'
                              'Mods you send and receive show up here with '
                              'their Accepted / Rejected / Pending status.',
                        ),
                      ),
                    )
                  else ...[
                    Text(
                      '${_entries.length} recent '
                      '${_entries.length == 1 ? 'record' : 'records'}',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (var i = 0; i < _entries.length; i++) ...[
                      _HistoryCard(entry: _entries[i], index: i),
                      const SizedBox(height: 10),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HistoryCard extends StatelessWidget {
  const _HistoryCard({required this.entry, required this.index});

  final TransferHistoryEntry entry;
  final int index;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final meta = <String>[
      if (formatShortDateTime(entry.createdAt).isNotEmpty)
        formatShortDateTime(entry.createdAt),
      if (entry.fileSize != null) formatFileSize(entry.fileSize!),
    ];
    final directionText = entry.isSent
        ? 'Sent to @${entry.counterpartUsername}'
              '${entry.groupName != null ? ' · ${entry.groupName}' : ''}'
        : 'Received from @${entry.counterpartUsername}';
    return Card(
      key: ValueKey('history-entry-$index'),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                entry.isSent
                    ? Icons.call_made_rounded
                    : Icons.call_received_rounded,
                size: 20,
                color: colors.onSecondaryContainer,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          entry.fileName,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            height: 1.25,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _HistoryStatusTag(status: entry.status),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    directionText,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      meta.join(' · '),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      Tag(
                        entry.loader.isEmpty ? 'Unknown loader' : entry.loader,
                        icon: Icons.memory_outlined,
                        background: colors.primaryContainer,
                        foreground: colors.onPrimaryContainer,
                      ),
                      Tag(
                        entry.mcVersion.isEmpty
                            ? 'Unknown version'
                            : 'Minecraft ${entry.mcVersion}',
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
    );
  }
}

class _HistoryStatusTag extends StatelessWidget {
  const _HistoryStatusTag({required this.status});

  final RecipientStatus status;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (
      Color background,
      Color foreground,
      IconData icon,
    ) = switch (status) {
      RecipientStatus.accepted => (
        colors.tertiaryContainer,
        colors.onTertiaryContainer,
        Icons.check_circle_outline,
      ),
      RecipientStatus.rejected => (
        colors.errorContainer,
        colors.onErrorContainer,
        Icons.cancel_outlined,
      ),
      RecipientStatus.pending => (
        colors.surfaceContainerHighest,
        colors.onSurfaceVariant,
        Icons.schedule,
      ),
    };
    return Tag(
      status.label,
      icon: icon,
      background: background,
      foreground: foreground,
    );
  }
}
