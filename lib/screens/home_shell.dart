import 'dart:async';
import 'dart:io' show exit;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../models/cloud_models.dart';
import '../models/send_mod_prefill.dart';
import '../services/cloud_service.dart';
import '../services/ignored_mods_store.dart';
import '../services/inbox_actions.dart';
import '../services/inbox_controller.dart';
import '../services/lan_tunnel_service.dart';
import '../services/live_popup_queue.dart';
import '../services/profile_store.dart';
import '../services/realtime_events.dart';
import '../services/update_service.dart';
import '../services/windows_updater_service.dart';
import '../utils/app_update.dart';
import '../widgets/common.dart';
import '../widgets/live_mod_popup_dialog.dart';
import '../widgets/send_mod_dialog.dart';
import 'groups_screen.dart';
import 'history_screen.dart';
import 'inbox_screen.dart';
import 'profiles_screen.dart';
import 'send_mod_screen.dart';

/// Signed-in home: top bar with the session (`@username` + Sign Out), the
/// Inbox badge, and responsive navigation.
///
/// * Android / iOS: bottom [NavigationBar] with Profiles, Inbox, Groups.
/// * Windows (desktop): left [NavigationRail] with Profiles, Inbox, Groups and
///   Send Mod.
///
/// Also owns the app-wide Realtime inbox subscription (pending badge + live
/// incoming-mod popup queue) and the startup update check / banner.
class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    required this.cloud,
    required this.profiles,
    this.ignoredMods,
    this.inbox,
    this.pickFolder,
    this.updateService,
    this.windowsUpdater,
    this.exitApp,
    this.initialIndex = 0,
  }) : assert(initialIndex >= 0 && initialIndex <= 3);

  final CloudService cloud;
  final ProfileStore profiles;

  /// Local Client-side ignored LAN mod names (created when omitted).
  final IgnoredModsStore? ignoredMods;

  /// Test hooks. Production leaves these `null`.
  final InboxController? inbox;
  final FolderPicker? pickFolder;
  final UpdateService? updateService;
  final WindowsUpdaterService? windowsUpdater;
  final void Function(int code)? exitApp;
  final int initialIndex;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  late final InboxController _inbox;
  late final bool _ownsInbox;
  late final IgnoredModsStore _ignoredMods;
  late final bool _ownsIgnoredMods;
  late final Listenable _merged;
  late final UpdateService _updates;
  late final WindowsUpdaterService _windowsUpdater;
  late final InboxActions _popupActions;

  final GlobalKey<GroupsScreenState> _groupsKey =
      GlobalKey<GroupsScreenState>();
  final LivePopupQueue _popupQueue = LivePopupQueue();
  RealtimeSubscription? _inboxRealtimeSub;

  DialogRoute<InboxActionOutcome>? _popupRoute;
  NavigatorState? _popupNavigator;
  bool _drainingPopups = false;
  bool _popupClosedExternally = false;

  AppUpdate? _availableUpdate;
  bool _availableUpdateIsWindows = false;
  bool _checkingUpdates = false;
  bool _dismissedUpdate = false;
  bool _disposed = false;

  late int _index;
  int _sendNonce = 0;
  String? _sendPresetGroupId;
  SendModPrefill? _sendPrefill;
  bool _signingOut = false;

  /// Windows (and other desktop platforms) get the navigation rail; Android
  /// gets the bottom navigation bar.
  bool get _isDesktop => switch (defaultTargetPlatform) {
    TargetPlatform.windows ||
    TargetPlatform.linux ||
    TargetPlatform.macOS => true,
    _ => false,
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _inbox = widget.inbox ?? InboxController(widget.cloud);
    _ownsInbox = widget.inbox == null;
    _ignoredMods = widget.ignoredMods ?? IgnoredModsStore();
    _ownsIgnoredMods = widget.ignoredMods == null;
    unawaited(_ignoredMods.load());
    _merged = Listenable.merge(<Listenable>[widget.cloud, _inbox]);
    _updates = widget.updateService ?? UpdateService();
    _windowsUpdater = widget.windowsUpdater ?? WindowsUpdaterService();
    _popupActions = InboxActions(
      cloud: widget.cloud,
      inbox: _inbox,
      profiles: widget.profiles,
      pickFolder: widget.pickFolder,
      onMessage: _showSnack,
    );
    final maxIndex = _isDesktop ? 3 : 2;
    _index = widget.initialIndex > maxIndex ? maxIndex : widget.initialIndex;
    unawaited(widget.profiles.load());
    unawaited(_inbox.refresh());
    _inboxRealtimeSub = widget.cloud.subscribeToInbox(
      onEvent: _onInboxRealtimeEvent,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_checkForUpdates());
    });
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    final sub = _inboxRealtimeSub;
    if (sub != null) unawaited(sub.cancel());
    if (_ownsInbox) _inbox.dispose();
    if (_ownsIgnoredMods) _ignoredMods.dispose();
    _popupQueue.clearQueue();
    final route = _popupRoute;
    final navigator = _popupNavigator;
    if (route != null && route.isActive && navigator != null) {
      // The user signed out / session ended while a popup was open: remove the
      // dialog route on the next frame instead of leaving it over AuthScreen.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) navigator.removeRoute(route);
      });
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (!mounted || !widget.cloud.isSignedIn) return;
    // Android drops WebSockets in the background: catch up when resumed.
    // (GroupsScreen and GroupDetailScreen observe resume themselves.)
    if (_index == 1) {
      unawaited(_inbox.refresh());
    } else {
      unawaited(_inbox.refreshCount());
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

  // --- Realtime inbox + live popup -----------------------------------------

  void _onInboxRealtimeEvent(RecipientRealtimeEvent event) {
    if (_disposed || !mounted || !widget.cloud.isSignedIn) return;
    _inbox.handleRealtimeChange();
    if (event.isInsert) {
      unawaited(_handleIncomingRecipient(event));
    } else {
      _handlePopupStatusChange(event);
    }
  }

  Future<void> _handleIncomingRecipient(RecipientRealtimeEvent event) async {
    final rowId = event.recipientRowId;
    if (rowId == null || rowId.isEmpty) return;
    final status = event.status;
    if (status != null && status.isNotEmpty && status != 'pending') return;
    // Claim before the network fetch so duplicate INSERTs (or a refresh
    // overlap delivering the same mod_recipients.id) never queue twice.
    if (!_popupQueue.claimRecipient(rowId)) return;
    try {
      final item = await widget.cloud.fetchPendingInboxItem(rowId);
      if (_disposed || !mounted || !widget.cloud.isSignedIn) return;
      if (item == null) {
        // Already answered or removed on another device.
        unawaited(_inbox.refresh());
        return;
      }
      _popupQueue.enqueue(item);
      unawaited(_drainPopupQueue());
    } catch (_) {
      // Offline / schema missing: Inbox refresh + pull-to-refresh still work.
    }
  }

  void _handlePopupStatusChange(RecipientRealtimeEvent event) {
    final showing = _popupQueue.showing;
    if (showing == null) return;
    final sameRow =
        event.recipientRowId != null &&
        event.recipientRowId == showing.recipientRowId;
    final sameTransfer =
        event.recipientRowId == null &&
        event.transferId != null &&
        event.transferId == showing.transferId;
    if (!sameRow && !sameTransfer) return;
    final answeredElsewhere =
        event.type == RealtimeChangeType.delete ||
        (event.status != null && event.status != 'pending');
    if (!answeredElsewhere) return;
    final route = _popupRoute;
    final navigator = _popupNavigator;
    // Only close when the popup itself is on top; if a nested profile dialog
    // is open, let the user finish and the guarded update handles the race.
    if (route != null &&
        route.isActive &&
        route.isCurrent &&
        navigator != null) {
      _popupClosedExternally = true;
      navigator.pop(InboxActionOutcome.handledElsewhere);
    }
  }

  Future<void> _drainPopupQueue() async {
    if (_drainingPopups) return;
    _drainingPopups = true;
    try {
      while (!_disposed && mounted && widget.cloud.isSignedIn) {
        final queued = _popupQueue.next();
        if (queued == null) break;

        // Re-verify right before showing: a queued row may have been answered
        // on another device while an earlier popup was open.
        InboxItem? fresh;
        try {
          fresh = await widget.cloud.fetchPendingInboxItem(
            queued.recipientRowId,
          );
        } catch (_) {
          fresh = null;
        }
        if (_disposed || !mounted || !widget.cloud.isSignedIn) {
          _popupQueue.finishShowing();
          break;
        }
        if (fresh == null) {
          _popupQueue.finishShowing();
          unawaited(_inbox.refresh());
          continue;
        }

        final navigator = Navigator.of(context, rootNavigator: true);
        final route = DialogRoute<InboxActionOutcome>(
          context: context,
          barrierDismissible: false,
          builder: (_) =>
              LiveModPopupDialog(item: fresh!, actions: _popupActions),
        );
        _popupRoute = route;
        _popupNavigator = navigator;
        _popupClosedExternally = false;
        InboxActionOutcome? outcome;
        try {
          outcome = await navigator.push(route);
        } catch (_) {
          outcome = null;
        }
        _popupRoute = null;
        _popupNavigator = null;
        _popupQueue.finishShowing();
        final closedExternally = _popupClosedExternally;
        _popupClosedExternally = false;
        if (_disposed || !mounted || !widget.cloud.isSignedIn) break;
        if (closedExternally) {
          _showSnack('This mod was already answered on another device.');
        }
        if (outcome != null) {
          unawaited(_inbox.refresh());
        } else if (!closedExternally) {
          break;
        }
      }
    } finally {
      _drainingPopups = false;
    }
  }

  // --- Update checker -------------------------------------------------------

  Future<void> _checkForUpdates({bool userInitiated = false}) async {
    if (_checkingUpdates) return;
    _checkingUpdates = true;
    if (userInitiated) _dismissedUpdate = false;
    try {
      final config = await widget.cloud.fetchAppConfig();
      if (!mounted) return;
      final latest = config['latest_version']?.trim() ?? '';
      if (latest.isEmpty) {
        if (userInitiated) {
          _showSnack('No update information is available right now.');
        }
        return;
      }
      final runtime = await _updates.runtimeInfo();
      if (!mounted) return;
      final update = resolveAppUpdate(config: config, runtime: runtime);
      if (update == null) {
        if (userInitiated) {
          if (isNewerVersion(latest, runtime.version)) {
            _showSnack(
              'An update is available, but its download link is missing or '
              'not valid right now.',
              isError: true,
            );
          } else {
            _showSnack(
              "You're on the latest version (v${displayVersion(runtime.version)}).",
            );
          }
        }
        return;
      }
      if (_dismissedUpdate) return;
      setState(() {
        _availableUpdate = update;
        _availableUpdateIsWindows = runtime.isWindows;
      });
      if (userInitiated) _showSnack(update.bannerText);
    } catch (_) {
      // Startup checks fail silently (offline / schema not applied yet).
      if (userInitiated && mounted) {
        _showSnack(
          'Could not check for updates right now. Check your connection and '
          'try again.',
          isError: true,
        );
      }
    } finally {
      _checkingUpdates = false;
    }
  }

  void _dismissUpdate() {
    setState(() {
      _dismissedUpdate = true;
      _availableUpdate = null;
      _availableUpdateIsWindows = false;
    });
  }

  Future<bool> _tryOpenExternal(String url) async {
    try {
      return await _updates.openExternal(url);
    } catch (_) {
      return false;
    }
  }

  Future<void> _showUpdateDialog() async {
    final update = _availableUpdate;
    if (update == null) return;
    if (_availableUpdateIsWindows) {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _WindowsUpdateDialog(
          update: update,
          updater: _windowsUpdater,
          onStopTunnels: () async {
            try {
              await LanTunnelService.stopAllActive();
            } catch (_) {
              // Best effort; exit is imminent.
            }
          },
          onExit: (code) => (widget.exitApp ?? exit)(code),
          onOpenDownloadPage: () async {
            final opened = await _tryOpenExternal(update.downloadUrl);
            if (mounted && !opened) {
              _showSnack(
                'Could not open the download link. Check your browser and try '
                'again.',
                isError: true,
              );
            }
            return opened;
          },
        ),
      );
      return;
    }

    final notes = update.notes.isEmpty
        ? 'No release notes were provided.'
        : update.notes;
    final shouldDownload = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        final colors = theme.colorScheme;
        return AlertDialog(
          key: const ValueKey('update-dialog'),
          icon: Icon(Icons.system_update_alt, color: colors.primary),
          title: Text('Update Available: v${update.latestVersion}'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'A newer version of ModSync is available.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    notes,
                    key: const ValueKey('update-notes'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              key: const ValueKey('update-later'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Later'),
            ),
            FilledButton.icon(
              key: const ValueKey('update-download'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              icon: const Icon(Icons.download_outlined, size: 18),
              label: const Text('Download Update'),
            ),
          ],
        );
      },
    );
    if (shouldDownload != true || !mounted) return;
    final opened = await _tryOpenExternal(update.downloadUrl);
    if (!mounted) return;
    if (!opened) {
      _showSnack(
        'Could not open the download link. Check your browser and try again.',
        isError: true,
      );
    }
  }

  Widget _buildUpdateBanner(ThemeData theme, AppUpdate update) {
    final colors = theme.colorScheme;
    return Material(
      key: const ValueKey('update-banner'),
      color: colors.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        child: Row(
          children: [
            Icon(
              Icons.system_update_alt,
              size: 18,
              color: colors.onSecondaryContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: InkWell(
                key: const ValueKey('update-open'),
                onTap: _showUpdateDialog,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    update.bannerText,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: colors.onSecondaryContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
            TextButton(
              key: const ValueKey('update-details'),
              onPressed: _showUpdateDialog,
              child: const Text('Details'),
            ),
            IconButton(
              key: const ValueKey('update-dismiss'),
              tooltip: 'Dismiss update banner',
              onPressed: _dismissUpdate,
              icon: Icon(
                Icons.close,
                size: 18,
                color: colors.onSecondaryContainer,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // --- Navigation -----------------------------------------------------------

  void _selectTab(int index) {
    if (index == _index) {
      if (index == 1) {
        unawaited(_inbox.refresh());
      } else if (index == 2) {
        unawaited(_groupsKey.currentState?.refreshFromTab());
      }
      return;
    }
    setState(() {
      _index = index;
      if (index == 3 && (_sendPresetGroupId != null || _sendPrefill != null)) {
        // Opened from the rail directly: show the normal form again.
        _sendPresetGroupId = null;
        _sendPrefill = null;
        _sendNonce++;
      }
    });
    if (index == 1) {
      unawaited(_inbox.refresh());
    } else if (index == 2) {
      unawaited(_inbox.refreshCount());
      unawaited(_groupsKey.currentState?.refreshFromTab());
    } else {
      unawaited(_inbox.refreshCount());
    }
  }

  Future<void> _openSendMod(String groupId, {SendModPrefill? prefill}) async {
    if (_isDesktop) {
      // Leave the pushed group detail screen and open the Send Mod tab with
      // this group pre-selected.
      Navigator.of(context).popUntil((route) => route.isFirst);
      if (!mounted) return;
      setState(() {
        _sendPresetGroupId = groupId;
        _sendPrefill = prefill;
        _sendNonce++;
        _index = 3;
      });
      return;
    }
    await showSendModDialog(
      context,
      cloud: widget.cloud,
      profiles: widget.profiles,
      initialGroupId: groupId,
      prefill: prefill,
    );
  }

  void _openHistory() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => HistoryScreen(cloud: widget.cloud),
      ),
    );
  }

  Future<void> _signOut() async {
    if (_signingOut) return;
    setState(() => _signingOut = true);
    try {
      await widget.cloud.signOut();
    } finally {
      if (mounted) setState(() => _signingOut = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ListenableBuilder(
      listenable: _merged,
      builder: (context, _) {
        final username = widget.cloud.username ?? 'user';
        final pending = _inbox.pendingCount;
        final pages = <Widget>[
          ProfilesScreen(store: widget.profiles),
          InboxScreen(
            cloud: widget.cloud,
            inbox: _inbox,
            profiles: widget.profiles,
            pickFolder: widget.pickFolder,
          ),
          GroupsScreen(
            key: _groupsKey,
            cloud: widget.cloud,
            profiles: widget.profiles,
            ignoredMods: _ignoredMods,
            onSendMod: _openSendMod,
          ),
          if (_isDesktop)
            SendModScreen(
              key: ValueKey('send-screen-$_sendNonce'),
              cloud: widget.cloud,
              profiles: widget.profiles,
              initialGroupId: _sendPresetGroupId,
              prefill: _sendPrefill,
            ),
        ];

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 16,
            title: _isDesktop
                ? Text(
                    'ModSync',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'ModSync',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                          height: 1.1,
                        ),
                      ),
                      Text(
                        '@$username',
                        key: const ValueKey('session-username'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
            actions: [
              IconButton(
                key: const ValueKey('open-history'),
                tooltip: 'Transfer History',
                onPressed: _openHistory,
                icon: const Icon(Icons.history),
              ),
              IconButton(
                key: const ValueKey('check-updates'),
                tooltip: 'Check for Updates',
                onPressed: _checkingUpdates
                    ? null
                    : () => _checkForUpdates(userInitiated: true),
                icon: const Icon(Icons.system_update_alt),
              ),
              if (_isDesktop)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Center(
                    child: Container(
                      key: const ValueKey('session-username'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: colors.secondaryContainer,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.person_outline,
                            size: 15,
                            color: colors.onSecondaryContainer,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '@$username',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colors.onSecondaryContainer,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: TextButton.icon(
                  key: const ValueKey('sign-out'),
                  onPressed: _signingOut ? null : _signOut,
                  icon: const Icon(Icons.logout, size: 18),
                  label: const Text('Sign Out'),
                ),
              ),
            ],
          ),
          body: Column(
            children: [
              if (_availableUpdate != null)
                _buildUpdateBanner(theme, _availableUpdate!),
              Expanded(
                child: _isDesktop
                    ? _buildDesktopBody(pages, pending, theme)
                    : IndexedStack(index: _index, children: pages),
              ),
            ],
          ),
          bottomNavigationBar: _isDesktop ? null : _buildMobileBar(pending),
        );
      },
    );
  }

  Widget _buildMobileBar(int pending) {
    return NavigationBar(
      key: const ValueKey('mobile-nav'),
      selectedIndex: _index,
      onDestinationSelected: _selectTab,
      destinations: [
        const NavigationDestination(
          icon: Icon(Icons.layers_outlined),
          selectedIcon: Icon(Icons.layers),
          label: 'Profiles',
        ),
        NavigationDestination(
          icon: Badge.count(
            count: pending,
            isLabelVisible: pending > 0,
            child: const Icon(Icons.inbox_outlined),
          ),
          selectedIcon: Badge.count(
            count: pending,
            isLabelVisible: pending > 0,
            child: const Icon(Icons.inbox),
          ),
          label: 'Inbox',
        ),
        const NavigationDestination(
          icon: Icon(Icons.groups_outlined),
          selectedIcon: Icon(Icons.groups),
          label: 'Groups',
        ),
      ],
    );
  }

  Widget _buildDesktopBody(List<Widget> pages, int pending, ThemeData theme) {
    final colors = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final extended = constraints.maxWidth >= 1080;
        Widget railIcon(IconData icon) => Badge.count(
          count: pending,
          isLabelVisible: pending > 0,
          child: Icon(icon),
        );
        return Row(
          children: [
            NavigationRail(
              key: const ValueKey('desktop-rail'),
              selectedIndex: _index,
              onDestinationSelected: _selectTab,
              extended: extended,
              minWidth: 72,
              labelType: extended
                  ? NavigationRailLabelType.none
                  : NavigationRailLabelType.all,
              leading: extended
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.swap_horiz_rounded, color: colors.primary),
                          const SizedBox(width: 8),
                          Text(
                            'ModSync',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.only(top: 12, bottom: 8),
                      child: Icon(
                        Icons.swap_horiz_rounded,
                        color: colors.primary,
                        size: 28,
                      ),
                    ),
              destinations: [
                const NavigationRailDestination(
                  icon: Icon(Icons.layers_outlined),
                  selectedIcon: Icon(Icons.layers),
                  label: Text('Profiles'),
                ),
                NavigationRailDestination(
                  icon: railIcon(Icons.inbox_outlined),
                  selectedIcon: railIcon(Icons.inbox),
                  label: const Text('Inbox'),
                ),
                const NavigationRailDestination(
                  icon: Icon(Icons.groups_outlined),
                  selectedIcon: Icon(Icons.groups),
                  label: Text('Groups'),
                ),
                const NavigationRailDestination(
                  icon: Icon(Icons.send_outlined),
                  selectedIcon: Icon(Icons.send),
                  label: Text('Send Mod'),
                ),
              ],
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: IndexedStack(
                index: _index < pages.length ? _index : 0,
                children: pages,
              ),
            ),
          ],
        );
      },
    );
  }
}

enum _UpdateDialogPhase { idle, working, failed }

/// Windows update dialog with in-place download progress, extraction and
/// restart. Calls [onExit] only after the detached batch `apply_update.cmd`
/// script was launched (via `cmd.exe /c`) and active bore tunnels were stopped.
class _WindowsUpdateDialog extends StatefulWidget {
  const _WindowsUpdateDialog({
    required this.update,
    required this.updater,
    required this.onStopTunnels,
    required this.onExit,
    required this.onOpenDownloadPage,
  });

  final AppUpdate update;
  final WindowsUpdaterService updater;
  final Future<void> Function() onStopTunnels;
  final void Function(int code) onExit;
  final Future<bool> Function() onOpenDownloadPage;

  @override
  State<_WindowsUpdateDialog> createState() => _WindowsUpdateDialogState();
}

class _WindowsUpdateDialogState extends State<_WindowsUpdateDialog> {
  _UpdateDialogPhase _phase = _UpdateDialogPhase.idle;
  bool _openingFallback = false;
  WindowsUpdateStage _stage = WindowsUpdateStage.downloading;
  double _progress = 0;
  String _statusText = '';
  String? _error;

  bool get _busy => _phase == _UpdateDialogPhase.working;

  Future<void> _startUpdate() async {
    if (_busy) return;
    setState(() {
      _phase = _UpdateDialogPhase.working;
      _error = null;
      _stage = WindowsUpdateStage.downloading;
      _progress = 0;
      _statusText = const WindowsUpdateProgress(
        WindowsUpdateStage.downloading,
      ).statusText;
    });
    try {
      await widget.updater.prepareAndLaunch(
        downloadUrl: widget.update.downloadUrl,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() {
            _stage = progress.stage;
            _progress = progress.fraction.clamp(0.0, 1.0);
            _statusText = progress.statusText;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _stage = WindowsUpdateStage.restarting;
        _statusText = const WindowsUpdateProgress(
          WindowsUpdateStage.restarting,
        ).statusText;
      });
      // Kill any local bore.exe and clean up a hosted LAN session first.
      await widget.onStopTunnels();
      if (!mounted) return;
      widget.onExit(0);
    } catch (error) {
      if (!mounted) return;
      final message = error is WindowsUpdaterException
          ? error.message
          : 'Update failed: $error';
      setState(() {
        _phase = _UpdateDialogPhase.failed;
        _error = message;
      });
    }
  }

  Future<void> _openDownloadPage() async {
    if (_openingFallback) return;
    setState(() => _openingFallback = true);
    final opened = await widget.onOpenDownloadPage();
    if (!mounted) return;
    setState(() => _openingFallback = false);
    if (opened) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final notes = widget.update.notes.isEmpty
        ? 'No release notes were provided.'
        : widget.update.notes;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        key: const ValueKey('update-dialog'),
        icon: Icon(Icons.system_update_alt, color: colors.primary),
        title: Text('Update Available: v${widget.update.latestVersion}'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'A newer version of ModSync is available.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  notes,
                  key: const ValueKey('update-notes'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
                if (_busy) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(
                    value: _stage == WindowsUpdateStage.downloading
                        ? _progress
                        : null,
                    minHeight: 5,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _statusText,
                    key: const ValueKey('update-progress-text'),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'ModSync will close, replace its files (keeping bore.exe '
                    'and your other files) and restart automatically.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ] else if (_phase == _UpdateDialogPhase.idle) ...[
                  const SizedBox(height: 14),
                  Text(
                    'Update Now downloads the Windows zip, extracts it in the '
                    'background and restarts ModSync automatically. bore.exe '
                    'and unrelated files stay untouched.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 14),
                  InlineMessage(
                    message: _error!,
                    isError: true,
                    icon: Icons.error_outline,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Open the download page to install the zip manually, or '
                    'close and reopen this dialog to try the automatic update '
                    'again.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('update-later'),
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('Later'),
          ),
          if (_phase == _UpdateDialogPhase.failed)
            FilledButton.icon(
              key: const ValueKey('update-open-download'),
              onPressed: _openingFallback ? null : _openDownloadPage,
              icon: const Icon(Icons.open_in_new, size: 18),
              label: const Text('Open Download Page'),
            )
          else if (_phase == _UpdateDialogPhase.idle)
            FilledButton.icon(
              key: const ValueKey('update-now'),
              onPressed: _startUpdate,
              icon: const Icon(Icons.system_update_alt, size: 18),
              label: const Text('Update Now'),
            )
          else
            FilledButton.icon(
              key: const ValueKey('update-now'),
              onPressed: null,
              icon: const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              label: Text(
                _stage == WindowsUpdateStage.restarting
                    ? 'Restarting...'
                    : 'Updating...',
              ),
            ),
        ],
      ),
    );
  }
}
