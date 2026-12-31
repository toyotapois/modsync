import 'package:material_ui/material_ui.dart';

import '../models/send_mod_prefill.dart';
import '../services/cloud_service.dart';
import '../services/profile_store.dart';
import 'send_mod_form.dart';

/// Android "Send Mod" dialog: the same form as the Windows screen, without
/// drag & drop. Resolves to `true` when the batch finished with at least one
/// mod sent successfully.
Future<bool?> showSendModDialog(
  BuildContext context, {
  required CloudService cloud,
  ProfileStore? profiles,
  String? initialGroupId,
  SendModPrefill? prefill,
}) {
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final theme = Theme.of(dialogContext);
      return Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 8, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Send Mod',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('send-dialog-close'),
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(dialogContext).pop(false),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                  child: SendModForm(
                    cloud: cloud,
                    profiles: profiles,
                    initialGroupId: initialGroupId,
                    prefill: prefill,
                    onSent: (_) => Navigator.of(dialogContext).pop(true),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}
