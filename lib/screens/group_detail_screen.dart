import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/cloud_models.dart';
import '../models/lan_session.dart';
import '../services/cloud_service.dart';
import '../services/lan_tunnel_service.dart';
import '../services/realtime_events.dart';
import '../utils/auth_identity.dart';
import '../utils/cloud_errors.dart';
import '../utils/format.dart';
import '../utils/lan_address.dart';
import '../widgets/common.dart';
import '../widgets/text_prompt_dialog.dart';

/// Called when the user taps "Send Mod" inside a group. The home shell decides
/// how to present the form: a dialog on Android, the Send Mod tab on Windows.
typedef GroupSendModCallback = Future<void> Function(String groupId);

/// Group detail: LAN session sharing, invite code, members, an "Add Member"
/// button, and every mod sent to the group with each recipient's status.
class GroupDetailScreen extends StatefulWidget {
  const GroupDetailScreen({
    super.key,
    required this.cloud,
    required this.groupId,
    required this.onSendMod,
    this.tunnelService,
  });

  final CloudService cloud;
  final String groupId;
  final GroupSendModCallback onSendMod;

  /// Test hook: replaces the built-in `bore` tunnel service.
  final LanTunnelService? tunnelService;

  @override
  State<GroupDetailScreen> createState() => _GroupDetailScreenState();
}

class _GroupDetailScreenState extends State<GroupDetailScreen>
    with WidgetsBindingObserver {
  GroupDetail? _detail;
  bool _loading = true;
  bool _refreshing = false;
  bool _addingMember = false;
  bool _startingSend = false;
  bool _deletingGroup = false;
  bool _regeneratingCode = false;
  String? _error;

  // LAN session sharing.
  LanSession? _lanSession;
  String? _lanHostUsername;
  bool _lanLoading = true;
  bool _lanStarting = false;
  bool _lanStopping = false;
  String? _lanStartingLabel;
  String? _lanLoadError;
  bool _hostingWithBore = false;
  int _lanUsernameSeq = 0;
  late final LanTunnelService _tunnel;
  RealtimeSubscription? _lanRealtimeSub;
  AppLifecycleListener? _lifecycleListener;

  RealtimeSubscription? _realtimeSub;
  Timer? _realtimeDebounce;
  bool _disposed = false;

  bool get _isWindowsPlatform =>
      defaultTargetPlatform == TargetPlatform.windows;

  @override
  void initState() {
    super.initState();
    _tunnel = widget.tunnelService ?? LanTunnelService();
    WidgetsBinding.instance.addObserver(this);
    _lifecycleListener = AppLifecycleListener(
      onDetach: () => unawaited(_cleanupForExit()),
      onExitRequested: () async {
        await _cleanupForExit();
        return AppExitResponse.exit;
      },
    );
    _attachRealtime();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_load());
      unawaited(_loadLanSession());
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _lifecycleListener?.dispose();
    _lifecycleListener = null;
    WidgetsBinding.instance.removeObserver(this);
    _detachRealtime();
    unawaited(_cleanupForExit());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      // App is exiting: never leave a bore.exe child behind.
      unawaited(_cleanupForExit());
      return;
    }
    if (state != AppLifecycleState.resumed) return;
    if (!mounted || !widget.cloud.isSignedIn || _deletingGroup) return;
    unawaited(_load(showSpinner: false));
  }

  void _attachRealtime() {
    if (_deletingGroup || !widget.cloud.isSignedIn) return;
    _realtimeSub ??= widget.cloud.subscribeToGroupDetail(
      groupId: widget.groupId,
      onChange: _onRealtimeChange,
    );
    _lanRealtimeSub ??= widget.cloud.subscribeToLanSession(
      groupId: widget.groupId,
      onSession: _onLanSessionEvent,
    );
  }

  void _detachRealtime() {
    _realtimeDebounce?.cancel();
    _realtimeDebounce = null;
    final sub = _realtimeSub;
    _realtimeSub = null;
    if (sub != null) unawaited(sub.cancel());
    final lanSub = _lanRealtimeSub;
    _lanRealtimeSub = null;
    if (lanSub != null) unawaited(lanSub.cancel());
  }

  /// Live status updates for this group's transfers and recipient rows.
  void _onRealtimeChange() {
    if (_disposed || !mounted || _deletingGroup) return;
    _realtimeDebounce?.cancel();
    _realtimeDebounce = Timer(const Duration(milliseconds: 250), () {
      _realtimeDebounce = null;
      if (!_disposed && mounted && !_deletingGroup) {
        unawaited(_load(showSpinner: false, fromRealtime: true));
      }
    });
  }

  // --- LAN session sharing --------------------------------------------------

  void _onLanSessionEvent(LanSession? session) {
    if (_disposed || !mounted) return;
    unawaited(_applyLanSession(session));
  }

  Future<void> _loadLanSession() async {
    try {
      final session = await widget.cloud.fetchLanSession(widget.groupId);
      if (_disposed || !mounted) return;
      await _applyLanSession(session);
    } catch (error) {
      if (_disposed || !mounted) return;
      setState(() {
        _lanLoading = false;
        _lanLoadError = friendlyCloudError(error);
      });
    }
  }

  Future<void> _applyLanSession(LanSession? session) async {
    if (_disposed || !mounted) return;
    final active = (session != null && session.isActive) ? session : null;
    final previousHostId = _lanSession?.hostId;
    setState(() {
      _lanSession = active;
      _lanLoading = false;
      _lanLoadError = null;
      if (active == null) {
        _lanHostUsername = null;
      } else if (active.hostId != previousHostId || _lanHostUsername == null) {
        _lanHostUsername = active.hostId == widget.cloud.userId
            ? (widget.cloud.username ?? 'you')
            : null;
      }
    });
    if (active == null) {
      // The session vanished elsewhere (stopped by host/owner, group deleted):
      // never keep a local bore.exe running for a session nobody can see.
      if (_hostingWithBore) await _cleanupForExit();
      return;
    }
    await _resolveHostUsername(active);
  }

  Future<void> _resolveHostUsername(LanSession session) async {
    final seq = ++_lanUsernameSeq;
    String name;
    try {
      name = await widget.cloud.fetchUsername(session.hostId);
    } catch (_) {
      name = 'unknown';
    }
    if (_disposed || !mounted || seq != _lanUsernameSeq) return;
    if (_lanSession?.hostId != session.hostId) return;
    setState(() => _lanHostUsername = name);
  }

  /// Kills any local bore.exe and, when this screen started a bore session,
  /// removes the DB row. Best effort and safe to call more than once.
  Future<void> _cleanupForExit() async {
    final removeRow = _hostingWithBore || _lanStarting;
    _hostingWithBore = false;
    await _tunnel.stop();
    if (removeRow) {
      try {
        await widget.cloud.stopLanSession(widget.groupId);
      } catch (_) {
        // Best effort during dispose / app exit.
      }
    }
  }

  Future<void> _openHostLanDialog(GroupInfo group) async {
    if (_lanStarting || _lanStopping) return;
    final request = await showDialog<_LanStartRequest>(
      context: context,
      builder: (_) => _LanHostDialog(isWindows: _isWindowsPlatform),
    );
    if (request == null || _disposed || !mounted) return;
    await _startLanSession(request);
  }

  Future<void> _startLanSession(_LanStartRequest request) async {
    if (_lanStarting || _lanStopping) return;
    final usedBore = request.borePort != null;
    setState(() {
      _lanStarting = true;
      _lanStartingLabel = usedBore
          ? 'Starting bore tunnel...'
          : 'Sharing LAN address...';
      _lanLoadError = null;
    });
    var startedBore = false;
    try {
      String address;
      if (usedBore) {
        address = await _tunnel.start(port: request.borePort!);
        startedBore = true;
        _hostingWithBore = true;
        if (_disposed || !mounted) {
          await _cleanupForExit();
          return;
        }
      } else {
        address = request.manualAddress!;
      }
      final session = await widget.cloud.startLanSession(
        groupId: widget.groupId,
        address: address,
        note: request.note,
      );
      if (_disposed || !mounted) {
        if (startedBore) {
          await _cleanupForExit();
        } else {
          try {
            await widget.cloud.stopLanSession(widget.groupId);
          } catch (_) {
            // Best effort when the screen vanished mid-start.
          }
        }
        return;
      }
      setState(() {
        _lanStarting = false;
        _lanStartingLabel = null;
        _lanLoading = false;
        _lanLoadError = null;
        _lanSession = session.isActive ? session : null;
        _lanHostUsername = widget.cloud.username;
      });
      if (!session.isActive) {
        _hostingWithBore = false;
        await _tunnel.stop();
      }
      _showSnack('LAN session is live at ${session.address}.');
      if (_lanSession != null) unawaited(_resolveHostUsername(session));
    } catch (error) {
      if (startedBore || _hostingWithBore) {
        _hostingWithBore = false;
        await _tunnel.stop();
      }
      if (_disposed || !mounted) return;
      final message = error is LanTunnelException
          ? error.message
          : friendlyCloudError(error);
      setState(() {
        _lanStarting = false;
        _lanStartingLabel = null;
      });
      _showSnack('Could not start LAN session: $message', isError: true);
    }
  }

  Future<void> _stopLanSession(GroupInfo group) async {
    final session = _lanSession;
    if (session == null || _lanStopping || _lanStarting) return;
    final canStop =
        session.hostId == widget.cloud.userId ||
        group.isOwner(widget.cloud.userId);
    if (!canStop) return;
    setState(() {
      _lanStopping = true;
      _lanLoadError = null;
    });
    try {
      await widget.cloud.stopLanSession(widget.groupId);
      if (_hostingWithBore) {
        _hostingWithBore = false;
        await _tunnel.stop();
      }
      if (_disposed || !mounted) return;
      setState(() {
        _lanStopping = false;
        _lanSession = null;
        _lanHostUsername = null;
      });
      _showSnack('LAN session stopped.');
    } catch (error) {
      if (_disposed || !mounted) return;
      setState(() => _lanStopping = false);
      _showSnack(
        'Could not stop LAN session: ${friendlyCloudError(error)}',
        isError: true,
      );
    }
  }

  Future<void> _copyLanAddress(String address) async {
    await Clipboard.setData(ClipboardData(text: address));
    _showSnack('LAN address $address copied.');
  }

  Future<void> _load({
    bool showSpinner = true,
    bool fromRealtime = false,
  }) async {
    if (!mounted) return;
    setState(() {
      if (showSpinner && _detail == null) {
        _loading = true;
      } else {
        _refreshing = true;
      }
      _error = null;
    });
    try {
      final detail = await widget.cloud.fetchGroupDetail(widget.groupId);
      if (!mounted || _deletingGroup) return;
      setState(() => _detail = detail);
    } catch (error) {
      if (!mounted) return;
      final message = friendlyCloudError(error);
      final deletedElsewhere =
          error is CloudException && error.message.contains('Group not found');
      if (deletedElsewhere && _detail != null && !_deletingGroup) {
        // The owner deleted this group while we were viewing it: stop
        // listening and return to the Groups list instead of retrying.
        _detachRealtime();
        _showSnack('This group was deleted.');
        Navigator.of(context).pop();
        return;
      }
      if (_detail == null) {
        setState(() => _error = message);
      } else if (!fromRealtime && !_deletingGroup) {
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

  Future<void> _confirmDeleteGroup() async {
    final detail = _detail;
    if (detail == null || _deletingGroup) return;
    final group = detail.group;
    if (!group.isOwner(widget.cloud.userId)) return;
    final colors = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          key: const ValueKey('delete-group-dialog'),
          icon: Icon(Icons.delete_forever_outlined, color: colors.error),
          title: Text('Delete "${group.name}"?'),
          content: const Text(
            'This permanently deletes the group and removes all of its '
            'memberships.\n\nMods already sent in this group stay in ModSync '
            'as private transfers, but they are no longer linked to the '
            'group and will not appear here anymore.\n\nThis cannot be '
            'undone.',
          ),
          actions: [
            TextButton(
              key: const ValueKey('delete-group-cancel'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('delete-group-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Delete Group'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deletingGroup = true);
    // Kill any local bore.exe before removing the group/cascading its session.
    await _cleanupForExit();
    if (!mounted) return;
    // Stop listening before deleting so DELETE events / refreshes for the
    // vanishing group cannot raise transient errors.
    _detachRealtime();
    try {
      await widget.cloud.deleteGroup(widget.groupId);
      if (!mounted) return;
      Navigator.of(context).pop(group.name);
    } catch (error) {
      if (!mounted) return;
      setState(() => _deletingGroup = false);
      _attachRealtime();
      _showSnack(
        'Could not delete group: ${friendlyCloudError(error)}',
        isError: true,
      );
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

  Future<void> _copyInviteCode(String code) async {
    await Clipboard.setData(ClipboardData(text: code));
    _showSnack('Invite code $code copied.');
  }

  Future<void> _confirmRegenerateInviteCode(GroupInfo group) async {
    if (_regeneratingCode || _deletingGroup) return;
    if (!group.isOwner(widget.cloud.userId)) return;
    final colors = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          key: const ValueKey('regenerate-invite-dialog'),
          icon: Icon(Icons.autorenew, color: colors.primary),
          title: const Text('Regenerate invite code?'),
          content: Text(
            'The current code ${group.inviteCode} stops working immediately.\n\n'
            'Anyone who has not joined yet will need the new code. Existing '
            'members stay in the group.',
          ),
          actions: [
            TextButton(
              key: const ValueKey('regenerate-cancel'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('regenerate-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Regenerate'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    setState(() => _regeneratingCode = true);
    try {
      final updated = await widget.cloud.regenerateInviteCode(widget.groupId);
      if (!mounted) return;
      final current = _detail;
      setState(() {
        _regeneratingCode = false;
        if (current != null) {
          _detail = GroupDetail(
            group: updated,
            members: current.members,
            transfers: current.transfers,
          );
        }
      });
      _showSnack('Invite code changed to ${updated.inviteCode}.');
    } catch (error) {
      if (!mounted) return;
      setState(() => _regeneratingCode = false);
      _showSnack(
        'Could not regenerate the invite code: ${friendlyCloudError(error)}',
        isError: true,
      );
    }
  }

  Future<void> _addMember() async {
    if (_addingMember) return;
    setState(() => _addingMember = true);
    try {
      String? addedName;
      final result = await showDialog<bool>(
        context: context,
        builder: (_) => TextPromptDialog(
          title: 'Add Member',
          description:
              'Add an existing ModSync user to this group by their username.',
          label: 'Username',
          helperText: 'They must already have a ModSync account.',
          confirmLabel: 'Add Member',
          fieldKey: const ValueKey('add-member-field'),
          confirmKey: const ValueKey('add-member-confirm'),
          validator: (value) => usernameValidationMessage(value ?? ''),
          onSubmit: (value) async {
            addedName = await widget.cloud.addMemberByUsername(
              widget.groupId,
              value,
            );
          },
        ),
      );
      if (result != true || !mounted) return;
      _showSnack('@$addedName added to the group.');
      await _load(showSpinner: false);
    } finally {
      if (mounted) setState(() => _addingMember = false);
    }
  }

  Future<void> _openSendMod() async {
    if (_startingSend) return;
    setState(() => _startingSend = true);
    try {
      await widget.onSendMod(widget.groupId);
    } finally {
      if (mounted) setState(() => _startingSend = false);
    }
    if (!mounted) return;
    // On desktop the shell pops this screen and switches to the Send Mod tab.
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    await _load(showSpinner: false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final detail = _detail;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          detail?.group.name ?? 'Group',
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            key: const ValueKey('group-refresh'),
            tooltip: 'Refresh group',
            onPressed: _refreshing ? null : () => _load(showSpinner: false),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(top: false, child: _buildBody(theme, detail)),
    );
  }

  Widget _buildBody(ThemeData theme, GroupDetail? detail) {
    if (_loading && detail == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && detail == null) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(16),
            children: [
              InlineMessage(
                message: _error!,
                isError: true,
                icon: Icons.error_outline,
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonalIcon(
                  key: const ValueKey('group-retry'),
                  onPressed: () => _load(),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Try Again'),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (detail == null) {
      return const SizedBox.shrink();
    }

    final group = detail.group;
    final members = detail.members;
    final transfers = detail.transfers;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 860),
        child: RefreshIndicator(
          onRefresh: () => _load(showSpinner: false),
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
            children: [
              if (_refreshing) ...[
                const LinearProgressIndicator(minHeight: 3),
                const SizedBox(height: 8),
              ],
              _buildLanSessionCard(theme, group),
              const SizedBox(height: 12),
              _buildHeaderCard(theme, group, members.length),
              const SizedBox(height: 16),
              _sectionTitle(theme, 'MEMBERS (${members.length})'),
              const SizedBox(height: 8),
              _buildMembersCard(theme, group, members),
              const SizedBox(height: 16),
              _sectionTitle(theme, 'SENT MODS (${transfers.length})'),
              const SizedBox(height: 8),
              if (transfers.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(20),
                    child: EmptyState(
                      icon: Icons.send_outlined,
                      message:
                          'No mods sent to this group yet.\n'
                          'Tap "Send Mod" to share a .jar with every other '
                          'member. Their answers show up here.',
                    ),
                  ),
                )
              else
                for (final transfer in transfers) ...[
                  _buildTransferCard(theme, transfer),
                  const SizedBox(height: 10),
                ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLanSessionCard(ThemeData theme, GroupInfo group) {
    final colors = theme.colorScheme;
    final session = _lanSession;
    final busy = _lanStarting || _lanStopping;
    final canStop =
        session != null &&
        (session.hostId == widget.cloud.userId ||
            group.isOwner(widget.cloud.userId));
    final startingBore = _lanStartingLabel == 'Starting bore tunnel...';

    return Card(
      key: const ValueKey('lan-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.lan_outlined,
                    size: 20,
                    color: colors.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'LAN Session',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (session != null && !_lanStarting && !_lanStopping)
                  Tag(
                    'Live',
                    icon: Icons.sensors,
                    background: colors.tertiaryContainer,
                    foreground: colors.onTertiaryContainer,
                  ),
              ],
            ),
            const SizedBox(height: 10),
            if (_lanStarting) ...[
              Row(
                key: const ValueKey('lan-starting'),
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _lanStartingLabel ?? 'Starting bore tunnel...',
                      key: const ValueKey('lan-starting-status'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                startingBore
                    ? 'This can take up to 15 seconds. Keep this screen open '
                          'while bore looks for a public address.'
                    : 'Saving the address for your group...',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
            ] else if (session != null) ...[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(
                  session.address,
                  key: const ValueKey('lan-address'),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Hosted by @${_lanHostUsername ?? '…'}',
                key: const ValueKey('lan-host-username'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (session.note != null && session.note!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.notes_outlined,
                        size: 15,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        session.note!,
                        key: const ValueKey('lan-note-text'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Text(
                'Friends in this group can join with the address above. '
                'Minecraft shows the LAN port in chat after "Open to LAN".',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    key: const ValueKey('lan-copy-ip'),
                    onPressed: busy
                        ? null
                        : () => _copyLanAddress(session.address),
                    icon: const Icon(Icons.copy_outlined, size: 18),
                    label: const Text('Copy IP'),
                  ),
                  if (canStop)
                    OutlinedButton.icon(
                      key: const ValueKey('lan-stop-hosting'),
                      onPressed: busy ? null : () => _stopLanSession(group),
                      icon: _lanStopping
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.stop_circle_outlined, size: 18),
                      label: Text(
                        _lanStopping ? 'Stopping...' : 'Stop Hosting',
                      ),
                    ),
                ],
              ),
            ] else if (_lanLoading) ...[
              Row(
                key: const ValueKey('lan-checking'),
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Checking for LAN session...',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ] else ...[
              if (_lanLoadError != null) ...[
                InlineMessage(
                  message: _lanLoadError!,
                  isError: true,
                  icon: Icons.error_outline,
                ),
                const SizedBox(height: 8),
              ],
              Text(
                _isWindowsPlatform
                    ? 'Host a Minecraft LAN world for this group: ModSync can '
                          'tunnel your LAN port automatically with bore, or '
                          'share a manual playit.gg / e4mc / ZeroTier address.'
                    : 'Host a Minecraft LAN world for this group: paste a '
                          'public playit.gg / e4mc / ZeroTier address so '
                          'everyone can join.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonalIcon(
                  key: const ValueKey('lan-host-button'),
                  onPressed: busy ? null : () => _openHostLanDialog(group),
                  icon: const Icon(Icons.lan_outlined, size: 18),
                  label: const Text('Host LAN'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(ThemeData theme, String text) {
    return Text(
      text,
      style: theme.textTheme.labelMedium?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.5,
      ),
    );
  }

  Widget _buildHeaderCard(ThemeData theme, GroupInfo group, int memberCount) {
    final colors = theme.colorScheme;
    final isOwner = group.isOwner(widget.cloud.userId);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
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
                    color: colors.primaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.groups_outlined,
                    color: colors.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        group.name,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          Tag(
                            '$memberCount '
                            '${memberCount == 1 ? 'member' : 'members'}',
                            icon: Icons.people_outline,
                          ),
                          if (isOwner)
                            Tag(
                              'Owner',
                              icon: Icons.star_outline,
                              background: colors.secondaryContainer,
                              foreground: colors.onSecondaryContainer,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'INVITE CODE',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      letterSpacing: 0.6,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        group.inviteCode,
                        key: const ValueKey('invite-code-value'),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w700,
                          letterSpacing: 2,
                        ),
                      ),
                      Wrap(
                        spacing: 2,
                        children: [
                          TextButton.icon(
                            key: const ValueKey('copy-invite-code'),
                            onPressed: group.inviteCode.isEmpty
                                ? null
                                : () => _copyInviteCode(group.inviteCode),
                            icon: const Icon(Icons.copy_outlined, size: 18),
                            label: const Text('Copy'),
                          ),
                          if (isOwner)
                            TextButton.icon(
                              key: const ValueKey('regenerate-invite-code'),
                              onPressed: _regeneratingCode
                                  ? null
                                  : () => _confirmRegenerateInviteCode(group),
                              icon: _regeneratingCode
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.autorenew, size: 18),
                              label: Text(
                                _regeneratingCode
                                    ? 'Regenerating...'
                                    : 'Regenerate',
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Share this code so friends can join from Groups > Join by '
              'Code.${isOwner ? ' Regenerating stops the old code immediately.' : ''}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  key: const ValueKey('group-send-mod'),
                  onPressed:
                      (_startingSend || _deletingGroup || _regeneratingCode)
                      ? null
                      : _openSendMod,
                  icon: const Icon(Icons.send_outlined),
                  label: const Text('Send Mod'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('group-add-member'),
                  onPressed:
                      (_addingMember || _deletingGroup || _regeneratingCode)
                      ? null
                      : _addMember,
                  icon: const Icon(Icons.person_add_alt_1_outlined),
                  label: const Text('Add Member'),
                ),
                if (isOwner)
                  TextButton.icon(
                    key: const ValueKey('group-delete'),
                    onPressed: (_deletingGroup || _regeneratingCode)
                        ? null
                        : _confirmDeleteGroup,
                    style: TextButton.styleFrom(foregroundColor: colors.error),
                    icon: Icon(
                      _deletingGroup
                          ? Icons.hourglass_top_outlined
                          : Icons.delete_outline,
                    ),
                    label: Text(
                      _deletingGroup ? 'Deleting...' : 'Delete Group',
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMembersCard(
    ThemeData theme,
    GroupInfo group,
    List<GroupMember> members,
  ) {
    final colors = theme.colorScheme;
    if (members.isEmpty) {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: EmptyState(
            icon: Icons.person_off_outlined,
            message: 'No members yet.',
          ),
        ),
      );
    }
    return Card(
      child: Column(
        children: [
          for (var i = 0; i < members.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 15,
                    backgroundColor: colors.secondaryContainer,
                    child: Text(
                      members[i].username.isEmpty
                          ? '?'
                          : members[i].username[0].toUpperCase(),
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.onSecondaryContainer,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '@${members[i].username}'
                      '${members[i].id == widget.cloud.userId ? ' (you)' : ''}',
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (members[i].id == group.createdBy)
                    const Tag('Owner', icon: Icons.star_outline),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTransferCard(ThemeData theme, GroupTransfer transfer) {
    final colors = theme.colorScheme;
    final meta = <String>[
      'by @${transfer.senderUsername}',
      if (formatShortDateTime(transfer.createdAt).isNotEmpty)
        formatShortDateTime(transfer.createdAt),
      if (transfer.fileSize != null) formatFileSize(transfer.fileSize!),
    ];
    return Card(
      key: ValueKey('transfer-${transfer.id}'),
      child: Padding(
        padding: const EdgeInsets.all(14),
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
                    color: colors.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        transfer.fileName,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          height: 1.25,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        meta.join(' · '),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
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
                  transfer.loader.isEmpty ? 'Unknown loader' : transfer.loader,
                  icon: Icons.memory_outlined,
                  background: colors.primaryContainer,
                  foreground: colors.onPrimaryContainer,
                ),
                Tag(
                  transfer.mcVersion.isEmpty
                      ? 'Unknown version'
                      : 'Minecraft ${transfer.mcVersion}',
                  icon: Icons.videogame_asset_outlined,
                ),
                Tag(
                  transfer.storageDeleted
                      ? 'File removed from server'
                      : 'File on server',
                  icon: transfer.storageDeleted
                      ? Icons.cloud_off_outlined
                      : Icons.cloud_done_outlined,
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Divider(height: 1),
            const SizedBox(height: 8),
            if (transfer.recipients.isEmpty)
              Text(
                'No recipient statuses recorded.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              )
            else
              for (final recipient in transfer.recipients)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Icon(
                        Icons.person_outline,
                        size: 16,
                        color: colors.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '@${recipient.username}'
                          '${recipient.userId == widget.cloud.userId ? ' (you)' : ''}',
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _RecipientStatusTag(status: recipient.status),
                    ],
                  ),
                ),
          ],
        ),
      ),
    );
  }
}

class _RecipientStatusTag extends StatelessWidget {
  const _RecipientStatusTag({required this.status});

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

/// What the Host LAN dialog asks the screen to start.
class _LanStartRequest {
  const _LanStartRequest({this.borePort, this.manualAddress, this.note});

  /// Local Minecraft LAN port for the built-in bore tunnel (Windows only).
  final int? borePort;

  /// Public `host:port` address for manual sharing (playit.gg / e4mc / ZeroTier).
  final String? manualAddress;

  final String? note;
}

/// Host LAN dialog: Windows offers the bore tunnel plus a collapsible manual
/// address section; Android only offers manual address sharing.
class _LanHostDialog extends StatefulWidget {
  const _LanHostDialog({required this.isWindows});

  final bool isWindows;

  @override
  State<_LanHostDialog> createState() => _LanHostDialogState();
}

class _LanHostDialogState extends State<_LanHostDialog> {
  final TextEditingController _port = TextEditingController();
  final TextEditingController _manual = TextEditingController();
  final TextEditingController _note = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _port.dispose();
    _manual.dispose();
    _note.dispose();
    super.dispose();
  }

  String? _noteOrNull() => normalizeLanNote(_note.text);

  void _submitBore() {
    final problem = validateLanPort(_port.text);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    final port = int.parse(_port.text.trim());
    Navigator.of(
      context,
    ).pop(_LanStartRequest(borePort: port, note: _noteOrNull()));
  }

  void _submitManual() {
    final raw = _manual.text;
    final problem = validateManualLanAddress(raw);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    Navigator.of(
      context,
    ).pop(_LanStartRequest(manualAddress: raw.trim(), note: _noteOrNull()));
  }

  Widget _noteField() {
    return TextField(
      key: const ValueKey('lan-note-field'),
      controller: _note,
      maxLength: lanNoteMaxLength,
      textInputAction: TextInputAction.done,
      decoration: const InputDecoration(
        labelText: 'Note (optional)',
        hintText: 'e.g. 1.20.1 Fabric',
        counterText: '',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AlertDialog(
      key: const ValueKey('lan-session-dialog'),
      scrollable: true,
      title: const Text('Host LAN Session'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.isWindows) ...[
              Text(
                'Share your Minecraft LAN world with this group. bore opens a '
                'public TCP tunnel to your local LAN port - no router setup '
                'or admin rights needed.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('lan-port-field'),
                controller: _port,
                autofocus: true,
                keyboardType: TextInputType.number,
                maxLength: 5,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Minecraft LAN port',
                  hintText: 'e.g. 54321',
                  helperText:
                      'Minecraft chat shows this port after "Open to LAN".',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 8),
              _noteField(),
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const ValueKey('lan-start-bore'),
                onPressed: _submitBore,
                icon: const Icon(Icons.lan_outlined, size: 18),
                label: const Text('Start bore Tunnel'),
              ),
              const SizedBox(height: 8),
              ExpansionTile(
                key: const ValueKey('lan-manual-expansion'),
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(top: 4),
                title: Text(
                  'Or share address manually',
                  style: theme.textTheme.labelLarge,
                ),
                subtitle: Text(
                  'playit.gg / e4mc / ZeroTier',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                children: [
                  TextField(
                    key: const ValueKey('lan-manual-address-field'),
                    controller: _manual,
                    maxLength: 120,
                    decoration: const InputDecoration(
                      labelText: 'Public address',
                      hintText: 'host:port',
                      helperText: 'For example play.example.net:25565',
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      key: const ValueKey('lan-share-manual'),
                      onPressed: _submitManual,
                      icon: const Icon(Icons.share_outlined, size: 18),
                      label: const Text('Share Manual Address'),
                    ),
                  ),
                ],
              ),
            ] else ...[
              Text(
                'On Android, share a public address from playit.gg, e4mc or '
                'ZeroTier with your group. Start the tunnel in that app, then '
                'paste the host:port address here.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('lan-manual-address-field'),
                controller: _manual,
                autofocus: true,
                maxLength: 120,
                decoration: const InputDecoration(
                  labelText: 'Public address',
                  hintText: 'host:port',
                  helperText: 'For example play.example.net:25565',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 8),
              _noteField(),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              InlineMessage(message: _error!, isError: true),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('lan-dialog-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        if (!widget.isWindows)
          FilledButton.icon(
            key: const ValueKey('lan-share-manual'),
            onPressed: _submitManual,
            icon: const Icon(Icons.share_outlined, size: 18),
            label: const Text('Share Address'),
          ),
      ],
    );
  }
}
