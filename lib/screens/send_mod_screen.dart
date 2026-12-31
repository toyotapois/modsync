import 'package:material_ui/material_ui.dart';

import '../models/send_mod_prefill.dart';
import '../services/cloud_service.dart';
import '../services/profile_store.dart';
import '../widgets/send_mod_form.dart';

/// Windows "Send Mod" tab: drag & drop `.jar` files onto the form (or browse
/// for several), or send every enabled mod of a local profile as one batch.
class SendModScreen extends StatelessWidget {
  const SendModScreen({
    super.key,
    required this.cloud,
    this.profiles,
    this.initialGroupId,
    this.prefill,
  });

  final CloudService cloud;

  /// Local profiles offered as a batch source.
  final ProfileStore? profiles;

  /// Optional prefill from the host's "Send Missing Mods" action.
  final SendModPrefill? prefill;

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
              'Drop one or more .jar files (max 50 MB each), pick several at '
              'once, or send all enabled mods of a local profile. Choose the '
              'loader and Minecraft version, then send the batch to a group or '
              'a single username. Files are uploaded one by one to private '
              'storage and removed automatically once every recipient has '
              'answered.',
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
                  profiles: profiles,
                  initialGroupId: initialGroupId,
                  prefill: prefill,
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
