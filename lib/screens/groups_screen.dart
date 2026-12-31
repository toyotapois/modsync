import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/cloud_models.dart';
import '../services/cloud_service.dart';
import '../services/ignored_mods_store.dart';
import '../services/profile_store.dart';
import '../services/realtime_events.dart';
import '../utils/cloud_errors.dart';
import '../utils/ids.dart';
import '../widgets/common.dart';
import '../widgets/text_prompt_dialog.dart';
import 'group_detail_screen.dart';

/// Groups tab: list of groups the user belongs to, plus "New Group" and
/// "Join by Code" (calls the `join_group_by_code` RPC).
class GroupsScreen extends StatefulWidget {
  const GroupsScreen({
    super.key,
    required this.cloud,
    required this.onSendMod,
    this.profiles,
    this.ignoredMods,
  });

  final CloudService cloud;
  final ProfileStore? profiles;
  final IgnoredModsStore? ignoredMods;
  final GroupSendModCallback onSendMod;

  @override
  State<GroupsScreen> createState() => GroupsScreenState();
}

class GroupsScreenState extends State<GroupsScreen>
    with WidgetsBindingObserver {
  List<GroupInfo> _groups = const <GroupInfo>[];
  bool _loading = true;
  bool _refreshing = false;
  bool _openingDialog = false;
  String? _error;

  RealtimeSubscription? _realtimeSub;
  Timer? _realtimeDebounce;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load());
    });
    _realtimeSub = widget.cloud.subscribeToGroups(onChange: _onRealtimeChange);
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _realtimeDebounce?.cancel();
    _realtimeDebounce = null;
    final sub = _realtimeSub;
    _realtimeSub = null;
    if (sub != null) unawaited(sub.cancel());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (!mounted || !widget.cloud.isSignedIn) return;
    unawaited(refreshFromTab());
  }

  /// Realtime changes on `groups` / `group_members` are debounced so a burst
  /// (for example join + first membership row) causes one refresh.
  void _onRealtimeChange() {
    if (_disposed || !mounted) return;
    _realtimeDebounce?.cancel();
    _realtimeDebounce = Timer(const Duration(milliseconds: 250), () {
      _realtimeDebounce = null;
      if (!_disposed && mounted) {
        unawaited(_load(showSpinner: false, fromRealtime: true));
      }
    });
  }

  /// Public refresh hook used when switching to the Groups tab or resuming.
  Future<void> refreshFromTab() => _load(showSpinner: false);

  Future<void> _load({
    bool showSpinner = true,
    bool fromRealtime = false,
  }) async {
    if (!mounted) return;
    setState(() {
      if (showSpinner && _groups.isEmpty) {
        _loading = true;
      } else {
        _refreshing = true;
      }
      _error = null;
    });
    try {
      final groups = await widget.cloud.fetchMyGroups();
      if (!mounted) return;
      setState(() => _groups = groups);
    } catch (error) {
      if (!mounted) return;
      final message = friendlyCloudError(error);
      if (_groups.isEmpty) {
        setState(() => _error = message);
      } else if (!fromRealtime) {
        // Realtime refreshes stay quiet when a list is already on screen;
        // manual refreshes still report failures.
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

  Future<void> _createGroup() async {
    if (_openingDialog) return;
    _openingDialog = true;
    try {
      GroupInfo? created;
      final result = await showDialog<bool>(
        context: context,
        builder: (_) => TextPromptDialog(
          title: 'New Group',
          description:
              'Create a group and share its 5-character invite code with '
              'friends so they can join.',
          label: 'Group name',
          helperText: 'For example: Survival Crew',
          confirmLabel: 'Create Group',
          maxLength: 60,
          fieldKey: const ValueKey('new-group-name'),
          confirmKey: const ValueKey('new-group-confirm'),
          validator: (value) {
            final text = (value ?? '').trim();
            if (text.isEmpty) return 'Enter a group name.';
            if (text.length > 60) {
              return 'Group names can be at most 60 characters.';
            }
            return null;
          },
          onSubmit: (value) async {
            created = await widget.cloud.createGroup(value);
          },
        ),
      );
      if (result != true || created == null || !mounted) return;
      _showSnack(
        'Group "${created!.name}" created. Invite code: '
        '${created!.inviteCode}',
      );
      await _load(showSpinner: false);
    } finally {
      _openingDialog = false;
    }
  }

  Future<void> _joinGroup() async {
    if (_openingDialog) return;
    _openingDialog = true;
    try {
      GroupInfo? joined;
      final result = await showDialog<bool>(
        context: context,
        builder: (_) => TextPromptDialog(
          title: 'Join Group',
          description:
              'Enter the 5-character invite code the group owner shared with '
              'you.',
          label: 'Invite code',
          helperText: 'Codes are 5 characters (letters and numbers).',
          confirmLabel: 'Join Group',
          maxLength: 5,
          textCapitalization: TextCapitalization.characters,
          fieldKey: const ValueKey('join-group-code'),
          confirmKey: const ValueKey('join-group-confirm'),
          validator: (value) => inviteCodeValidationMessage(value ?? ''),
          onSubmit: (value) async {
            joined = await widget.cloud.joinGroupByCode(value);
          },
        ),
      );
      if (result != true || joined == null || !mounted) return;
      _showSnack('Joined "${joined!.name}".');
      await _load(showSpinner: false);
    } finally {
      _openingDialog = false;
    }
  }

  Future<void> _openGroup(GroupInfo group) async {
    final deletedName = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        builder: (_) => GroupDetailScreen(
          cloud: widget.cloud,
          groupId: group.id,
          profiles: widget.profiles,
          ignoredMods: widget.ignoredMods,
          onSendMod: widget.onSendMod,
        ),
      ),
    );
    if (!mounted) return;
    if (deletedName != null && deletedName.isNotEmpty) {
      _showSnack('Deleted group "$deletedName".');
    }
    await _load(showSpinner: false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Center(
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
                          'Groups',
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Create a group or join one with a 5-character '
                          'invite code. Send mods to the whole group and see '
                          'who accepted.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        key: const ValueKey('new-group'),
                        onPressed: _openingDialog ? null : _createGroup,
                        icon: const Icon(Icons.group_add_outlined),
                        label: const Text('New Group'),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('join-group'),
                        onPressed: _openingDialog ? null : _joinGroup,
                        icon: const Icon(Icons.vpn_key_outlined),
                        label: const Text('Join by Code'),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (_refreshing) ...[
                const LinearProgressIndicator(minHeight: 3),
                const SizedBox(height: 10),
              ],
              if (_loading && _groups.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 40),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_error != null && _groups.isEmpty)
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
              else if (_groups.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(20),
                    child: EmptyState(
                      icon: Icons.groups_outlined,
                      message:
                          'No groups yet.\n'
                          'Tap "New Group" to start one and get an invite '
                          'code, or tap "Join by Code" to enter a friend\'s '
                          'code.',
                    ),
                  ),
                )
              else ...[
                Text(
                  '${_groups.length} '
                  '${_groups.length == 1 ? 'group' : 'groups'}',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                for (final group in _groups) ...[
                  _GroupCard(
                    group: group,
                    isOwner: group.isOwner(widget.cloud.userId),
                    onTap: () => _openGroup(group),
                  ),
                  const SizedBox(height: 10),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _GroupCard extends StatelessWidget {
  const _GroupCard({
    required this.group,
    required this.isOwner,
    required this.onTap,
  });

  final GroupInfo group;
  final bool isOwner;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('group-${group.id}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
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
                  Icons.groups_outlined,
                  color: colors.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            group.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (isOwner) ...[
                          const SizedBox(width: 6),
                          const Tag('Owner', icon: Icons.star_outline),
                        ],
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Tag(
                          '${group.memberCount} '
                          '${group.memberCount == 1 ? 'member' : 'members'}',
                          icon: Icons.people_outline,
                        ),
                        Tag(
                          'Code ${group.inviteCode}',
                          icon: Icons.vpn_key_outlined,
                          monospace: true,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(Icons.chevron_right, color: colors.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}
