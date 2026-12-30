import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/cloud_models.dart';
import '../services/cloud_service.dart';
import '../services/inbox_actions.dart';
import '../services/inbox_controller.dart';
import '../services/profile_store.dart';
import '../utils/format.dart';
import '../widgets/common.dart';

export '../services/inbox_actions.dart' show FolderPicker;

/// The Inbox tab: pending mods sent to the signed-in user.
///
/// * Accept installs the mod into a local profile with the same loader + MC
///   version (or offers to create one), then answers the transfer.
/// * Reject answers the transfer without installing anything.
/// * Both answers trigger the Storage auto-cleanup once every recipient of the
///   transfer has answered.
///
/// The actual Accept/Reject workflow lives in [InboxActions] and is shared
/// with the live incoming-mod popup.
class InboxScreen extends StatefulWidget {
  const InboxScreen({
    super.key,
    required this.cloud,
    required this.inbox,
    required this.profiles,
    this.pickFolder,
  });

  final CloudService cloud;
  final InboxController inbox;
  final ProfileStore profiles;

  /// Folder picker used by "Create & Install". Defaults to the real platform
  /// folder picker ([FolderService.fixed] with no folder yet).
  final FolderPicker? pickFolder;

  @override
  State<InboxScreen> createState() => _InboxScreenState();
}

class _InboxScreenState extends State<InboxScreen> {
  final Set<String> _busyRowIds = <String>{};
  late final InboxActions _actions;

  @override
  void initState() {
    super.initState();
    _actions = InboxActions(
      cloud: widget.cloud,
      inbox: widget.inbox,
      profiles: widget.profiles,
      pickFolder: widget.pickFolder,
      onMessage: _showSnack,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(widget.inbox.refresh());
    });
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

  void _setBusy(InboxItem item, bool busy) {
    if (!mounted) return;
    setState(() {
      if (busy) {
        _busyRowIds.add(item.recipientRowId);
      } else {
        _busyRowIds.remove(item.recipientRowId);
      }
    });
  }

  Future<void> _accept(InboxItem item) async {
    if (_busyRowIds.contains(item.recipientRowId)) return;
    await _actions.accept(
      context: context,
      item: item,
      setBusy: (busy) => _setBusy(item, busy),
    );
  }

  Future<void> _reject(InboxItem item) async {
    if (_busyRowIds.contains(item.recipientRowId)) return;
    await _actions.reject(
      context: context,
      item: item,
      setBusy: (busy) => _setBusy(item, busy),
    );
  }

  // --- UI -------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ListenableBuilder(
      listenable: widget.inbox,
      builder: (context, _) {
        final inbox = widget.inbox;
        final items = inbox.items;
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: RefreshIndicator(
              onRefresh: inbox.refresh,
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
                        constraints: const BoxConstraints(maxWidth: 540),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Inbox',
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Mods friends sent you. Accept installs the '
                              '.jar into a matching profile; Reject declines '
                              'it.',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colors.onSurfaceVariant,
                                height: 1.35,
                              ),
                            ),
                          ],
                        ),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('inbox-refresh'),
                        onPressed: inbox.loading ? null : inbox.refresh,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Refresh'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (inbox.error != null && items.isNotEmpty) ...[
                    InlineMessage(
                      message: inbox.error!,
                      isError: true,
                      icon: Icons.error_outline,
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (inbox.loading && items.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 40),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (inbox.error != null && items.isEmpty)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            InlineMessage(
                              message: inbox.error!,
                              isError: true,
                              icon: Icons.error_outline,
                            ),
                            const SizedBox(height: 10),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: FilledButton.tonalIcon(
                                onPressed: inbox.refresh,
                                icon: const Icon(Icons.refresh),
                                label: const Text('Try Again'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else if (items.isEmpty)
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(20),
                        child: EmptyState(
                          icon: Icons.inbox_outlined,
                          message:
                              'No pending mods.\n'
                              'When a friend sends you a mod it shows up '
                              'here. Pull down or tap Refresh to check again.',
                        ),
                      ),
                    )
                  else ...[
                    Text(
                      '${items.length} pending '
                      '${items.length == 1 ? 'mod' : 'mods'}',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final item in items) ...[
                      _InboxCard(
                        item: item,
                        busy: _busyRowIds.contains(item.recipientRowId),
                        onAccept: () => _accept(item),
                        onReject: () => _reject(item),
                      ),
                      const SizedBox(height: 10),
                    ],
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _InboxCard extends StatelessWidget {
  const _InboxCard({
    required this.item,
    required this.busy,
    required this.onAccept,
    required this.onReject,
  });

  final InboxItem item;
  final bool busy;
  final VoidCallback onAccept;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final details = <String>[
      if (formatShortDateTime(item.createdAt).isNotEmpty)
        formatShortDateTime(item.createdAt),
      if (item.fileSize != null) formatFileSize(item.fileSize!),
    ];

    return Card(
      key: ValueKey('inbox-item-${item.recipientRowId}'),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: colors.secondaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.inventory_2_outlined,
                    color: colors.onSecondaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.fileName,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'From @${item.senderUsername}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (details.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          details.join(' · '),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                Tag(
                  item.loader.isEmpty ? 'Unknown loader' : item.loader,
                  icon: Icons.memory_outlined,
                  background: colors.primaryContainer,
                  foreground: colors.onPrimaryContainer,
                ),
                Tag(
                  item.mcVersion.isEmpty
                      ? 'Unknown version'
                      : 'Minecraft ${item.mcVersion}',
                  icon: Icons.videogame_asset_outlined,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Accepting installs the file into a local profile with this '
              'loader and Minecraft version.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: ValueKey('inbox-reject-${item.recipientRowId}'),
                    onPressed: busy ? null : onReject,
                    icon: const Icon(Icons.close, size: 18),
                    label: const Text('Reject'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    key: ValueKey('inbox-accept-${item.recipientRowId}'),
                    onPressed: busy ? null : onAccept,
                    icon: Icon(
                      busy
                          ? Icons.hourglass_top_outlined
                          : Icons.download_outlined,
                      size: 18,
                    ),
                    label: Text(busy ? 'Working...' : 'Accept'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
