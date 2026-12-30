import 'package:material_ui/material_ui.dart';

import '../services/cloud_service.dart';
import '../widgets/send_mod_form.dart';

/// Windows "Send Mod" tab: drag & drop a `.jar` onto the form (or browse for
/// one), pick loader / MC version / recipient and upload it.
class SendModScreen extends StatelessWidget {
  const SendModScreen({super.key, required this.cloud, this.initialGroupId});

  final CloudService cloud;

  /// Group pre-selected as the recipient (when opened from a group's
  /// "Send Mod" button).
  final String? initialGroupId;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          children: [
            Text(
              'Send Mod',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Drop a .jar file (max 50 MB), choose its loader and Minecraft '
              'version, then send it to a group or a single username. Files '
              'live in private storage and are removed automatically once '
              'every recipient has answered.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: SendModForm(
                  cloud: cloud,
                  initialGroupId: initialGroupId,
                  enableDrop: true,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
