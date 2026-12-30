import 'package:material_ui/material_ui.dart';

import '../models/cloud_models.dart';
import '../services/inbox_actions.dart';
import '../utils/format.dart';
import 'common.dart';

/// Live incoming-mod popup shown when a Realtime INSERT arrives for the
/// signed-in user. Accept / Reject call the same [InboxActions] workflow as
/// the Inbox tab, and both buttons are disabled while work is in progress.
class LiveModPopupDialog extends StatefulWidget {
  const LiveModPopupDialog({
    super.key,
    required this.item,
    required this.actions,
  });

  final InboxItem item;
  final InboxActions actions;

  @override
  State<LiveModPopupDialog> createState() => _LiveModPopupDialogState();
}

class _LiveModPopupDialogState extends State<LiveModPopupDialog> {
  bool _processing = false;
  bool _accepting = true;

  void _setBusy(bool busy) {
    if (!mounted) return;
    setState(() => _processing = busy);
  }

  Future<void> _accept() async {
    if (_processing) return;
    setState(() {
      _processing = true;
      _accepting = true;
    });
    final outcome = await widget.actions.accept(
      context: context,
      item: widget.item,
      setBusy: _setBusy,
    );
    if (!mounted) return;
    if (outcome != InboxActionOutcome.cancelled) {
      Navigator.of(context).pop(outcome);
    }
  }

  Future<void> _reject() async {
    if (_processing) return;
    setState(() {
      _processing = true;
      _accepting = false;
    });
    final outcome = await widget.actions.reject(
      context: context,
      item: widget.item,
      setBusy: _setBusy,
    );
    if (!mounted) return;
    if (outcome != InboxActionOutcome.cancelled) {
      Navigator.of(context).pop(outcome);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final item = widget.item;
    final sizeLabel = item.fileSize == null
        ? 'Size unknown'
        : formatFileSize(item.fileSize!);
    return AlertDialog(
      key: const ValueKey('live-mod-popup'),
      icon: Icon(Icons.mark_email_unread_outlined, color: colors.primary),
      title: const Text('New mod received'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'From @${item.senderUsername}',
                key: const ValueKey('live-popup-sender'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                item.fileName,
                key: const ValueKey('live-popup-filename'),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  height: 1.25,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                sizeLabel,
                key: const ValueKey('live-popup-filesize'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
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
              const SizedBox(height: 12),
              Text(
                'Accept installs the .jar into a matching local profile. '
                'Reject declines it.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('live-popup-reject'),
          onPressed: _processing ? null : _reject,
          child: Text(_processing && !_accepting ? 'Rejecting...' : 'Reject'),
        ),
        FilledButton(
          key: const ValueKey('live-popup-accept'),
          onPressed: _processing ? null : _accept,
          child: Text(_processing && _accepting ? 'Accepting...' : 'Accept'),
        ),
      ],
    );
  }
}
