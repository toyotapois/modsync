import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/cloud_models.dart';
import '../models/lan_mod_request.dart';
import '../models/lan_session.dart';
import '../models/mod_profile.dart';
import '../models/send_mod_prefill.dart';
import '../services/android_tunnel_foreground_service.dart';
import '../services/bore_client.dart';
import '../services/bore_relay_store.dart';
import '../services/cloud_service.dart';
import '../services/folder_service.dart';
import '../services/ignored_mods_store.dart';
import '../services/lan_defaults_store.dart';
import '../services/lan_tunnel_service.dart';
import '../services/profile_store.dart';
import '../services/realtime_events.dart';
import '../services/update_service.dart';
import '../utils/auth_identity.dart';
import '../utils/bore_relay.dart';
import '../utils/cloud_errors.dart';
import '../utils/format.dart';
import '../utils/lan_address.dart';
import '../utils/optional_mods_helper.dart';
import '../utils/zerotier_helper.dart';
import '../widgets/common.dart';
import '../widgets/text_prompt_dialog.dart';

/// Called when the user taps "Send Mod" inside a group. The home shell decides
/// how to present the form: a dialog on Android, the Send Mod tab on Windows.
/// [prefill] is used by the host's "Send Missing Mods" action.
typedef GroupSendModCallback =
    Future<void> Function(String groupId, {SendModPrefill? prefill});

/// Group detail: LAN session sharing, invite code, members, an "Add Member"
/// button, and every mod sent to the group with each recipient's status.
class GroupDetailScreen extends StatefulWidget {
  const GroupDetailScreen({
    super.key,
    required this.cloud,
    required this.groupId,
    required this.onSendMod,
    this.profiles,
    this.ignoredMods,
    this.tunnelService,
    this.boreRelayStore,
    this.relayProbe,
    this.detectZeroTierIp,
    this.testLanPort,
    this.openUrl,
    this.lanDefaultsStore,
  });

  final CloudService cloud;
  final String groupId;
  final GroupSendModCallback onSendMod;

  /// Local profiles, used for Required Mods prefill and comparison.
  final ProfileStore? profiles;

  /// Local Client-side ignored mod names shared with the app shell.
  final IgnoredModsStore? ignoredMods;

  /// Test hook: replaces the built-in `bore` tunnel service.
  final LanTunnelService? tunnelService;

  /// Test hook: replaces custom relay persistence.
  final BoreRelayStore? boreRelayStore;

  /// Test hook: replaces the TCP relay reachability probe.
  final RelayProbe? relayProbe;

  /// Test hook: replaces local ZeroTier IP detection.
  final Future<String?> Function()? detectZeroTierIp;

  /// Test hook: replaces the local Minecraft LAN port connectivity check.
  final Future<bool> Function(int port)? testLanPort;

  /// Test hook: replaces external URL launch for ZeroTier install prompts.
  final ExternalUrlOpener? openUrl;

  /// Test hook: replaces local last-used LAN port / Network ID persistence.
  final LanDefaultsStore? lanDefaultsStore;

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
  bool _hostingWithTunnel = false;
  int _lanUsernameSeq = 0;
  late final LanTunnelService _tunnel;
  RealtimeSubscription? _lanRealtimeSub;
  AppLifecycleListener? _lifecycleListener;
  late final Future<void> Function() _exitHook;

  // Required Mods comparison against a local profile.
  String? _compareProfileId;
  RequiredModsComparison? _compareResult;
  bool _compareLoading = false;
  String? _compareError;
  int _compareSeq = 0;
  String? _compareSignature;
  final Set<String> _selectedExtras = <String>{};
  bool _modActionBusy = false;
  bool _requestingMissing = false;

  // Missing-mod Realtime requests received while hosting this LAN session.
  final List<LanModRequest> _lanModRequests = <LanModRequest>[];
  RealtimeSubscription? _lanRequestSub;

  late final IgnoredModsStore _ignoredMods;
  late final bool _ownsIgnoredMods;

  RealtimeSubscription? _realtimeSub;
  Timer? _realtimeDebounce;
  bool _disposed = false;

  bool get _isAndroidPlatform =>
      defaultTargetPlatform == TargetPlatform.android;

  bool get _isWindowsPlatform =>
      defaultTargetPlatform == TargetPlatform.windows;

  Future<String?> _detectZeroTierIp() {
    final detector = widget.detectZeroTierIp;
    if (detector != null) return detector();
    return detectLocalZeroTierIp();
  }

  Future<void> _showZeroTierInstallPrompt() {
    return showZeroTierInstallPrompt(
      context,
      isAndroid: _isAndroidPlatform,
      isWindows: _isWindowsPlatform,
      openUrl: widget.openUrl,
    );
  }

  bool _isZeroTierSession(LanSession session) {
    if (parseZeroTierNote(session.note).networkId != null) return true;
    return isZeroTierLanAddress(session.address);
  }

  @override
  void initState() {
    super.initState();
    _tunnel = widget.tunnelService ?? LanTunnelService();
    _tunnel.onUnexpectedDisconnect = _onTunnelUnexpectedDisconnect;
    _ignoredMods = widget.ignoredMods ?? IgnoredModsStore();
    _ownsIgnoredMods = widget.ignoredMods == null;
    _ignoredMods.addListener(_onIgnoredModsChanged);
    unawaited(_ignoredMods.load());
    _exitHook = _cleanupForExit;
    LanTunnelService.registerBeforeExitHook(_exitHook);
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
    _tunnel.onUnexpectedDisconnect = null;
    LanTunnelService.unregisterBeforeExitHook(_exitHook);
    _lifecycleListener?.dispose();
    _lifecycleListener = null;
    WidgetsBinding.instance.removeObserver(this);
    _ignoredMods.removeListener(_onIgnoredModsChanged);
    if (_ownsIgnoredMods) _ignoredMods.dispose();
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
    _lanRequestSub ??= widget.cloud.subscribeToLanModRequests(
      groupId: widget.groupId,
      onRequest: _onLanModRequest,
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
    final requestSub = _lanRequestSub;
    _lanRequestSub = null;
    if (requestSub != null) unawaited(requestSub.cancel());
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
    if (active == null) _resetCompareState();
    if (active == null || active.hostId != previousHostId) {
      _lanModRequests.clear();
    }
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
      // never keep a local tunnel running for a session nobody can see.
      if (_hostingWithTunnel) await _cleanupForExit();
      return;
    }
    await _resolveHostUsername(active);
    await _refreshCompareMods();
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

  // --- Required mods comparison --------------------------------------------

  void _resetCompareState() {
    _compareSeq++;
    _compareProfileId = null;
    _compareResult = null;
    _compareLoading = false;
    _compareError = null;
    _compareSignature = null;
    _selectedExtras.clear();
  }

  void _onIgnoredModsChanged() {
    if (_disposed || !mounted) return;
    final session = _lanSession;
    if (session == null || session.requiredMods.isEmpty) return;
    unawaited(_refreshCompareMods(keepSelectedProfile: true));
  }

  /// Stores [result] and drops checkbox selections for extras that are no
  /// longer present (for example after disabling or ignoring them).
  void _setCompareResult(RequiredModsComparison result) {
    final extraKeys = result.extras.map((name) => name.toLowerCase()).toSet();
    _selectedExtras.removeWhere((key) => !extraKeys.contains(key));
    _compareResult = result;
  }

  ModProfile? _currentCompareProfile() {
    final id = _compareProfileId;
    if (id == null) return null;
    return widget.profiles?.profileById(id);
  }

  String _sessionCompareSignature(LanSession session) {
    return <String>[
      session.hostId,
      session.address,
      session.mcVersion ?? '',
      session.loader ?? '',
      session.requiredMods.join('\u0001'),
    ].join('\u0002');
  }

  String _defaultCompareProfileId(
    LanSession session,
    List<ModProfile> profiles,
  ) {
    final mc = session.mcVersion?.trim().toLowerCase() ?? '';
    final loader = session.loader?.trim().toLowerCase() ?? '';
    if (mc.isNotEmpty && loader.isNotEmpty) {
      for (final profile in profiles) {
        if (profile.matches(loader, mc)) return profile.id;
      }
    } else if (mc.isNotEmpty) {
      for (final profile in profiles) {
        if (profile.mcVersion.trim().toLowerCase() == mc) return profile.id;
      }
    } else if (loader.isNotEmpty) {
      for (final profile in profiles) {
        if (profile.loader.trim().toLowerCase() == loader) return profile.id;
      }
    }
    return profiles.first.id;
  }

  Future<void> _refreshCompareMods({bool keepSelectedProfile = false}) async {
    final session = _lanSession;
    if (_disposed || !mounted) return;
    if (session == null || session.requiredMods.isEmpty) {
      if (_compareResult != null ||
          _compareLoading ||
          _compareProfileId != null ||
          _compareError != null) {
        setState(_resetCompareState);
      }
      return;
    }
    final signature = _sessionCompareSignature(session);
    final sessionChanged = _compareSignature != signature;
    if (sessionChanged) keepSelectedProfile = false;
    final seq = ++_compareSeq;
    setState(() {
      _compareLoading = true;
      _compareError = null;
      if (sessionChanged) {
        _compareResult = null;
        _compareProfileId = null;
      }
    });

    final store = widget.profiles;
    if (store == null) {
      if (_disposed || !mounted || seq != _compareSeq) return;
      setState(() {
        _compareSignature = signature;
        _compareProfileId = null;
        _setCompareResult(
          compareRequiredMods(
            session.requiredMods,
            const <ModFile>[],
            ignoredMods: _ignoredMods.ignoredMods,
          ),
        );
        _compareLoading = false;
      });
      return;
    }
    try {
      await _ignoredMods.load();
    } catch (_) {
      // Unreadable ignored-mods storage behaves like an empty set.
    }
    if (_disposed || !mounted || seq != _compareSeq) return;
    try {
      await store.load();
    } catch (_) {
      // Fall through with whatever profiles are available.
    }
    if (_disposed || !mounted || seq != _compareSeq) return;
    final profiles = store.profiles;
    if (profiles.isEmpty) {
      setState(() {
        _compareSignature = signature;
        _compareProfileId = null;
        _setCompareResult(
          compareRequiredMods(
            session.requiredMods,
            const <ModFile>[],
            ignoredMods: _ignoredMods.ignoredMods,
          ),
        );
        _compareLoading = false;
      });
      return;
    }

    String? selectedId = keepSelectedProfile ? _compareProfileId : null;
    if (selectedId == null ||
        !profiles.any((profile) => profile.id == selectedId)) {
      selectedId = _defaultCompareProfileId(session, profiles);
    }
    final profile = profiles.firstWhere((item) => item.id == selectedId);

    var localMods = const <ModFile>[];
    String? error;
    try {
      final service = FolderService.fixed(profile.folderUriOrPath);
      final status = await service.checkAccess();
      if (status == FolderAccessStatus.accessible) {
        localMods = await service.listModFiles();
      } else if (status == FolderAccessStatus.notSet) {
        error = 'Profile "${profile.name}" has no mods folder yet.';
      } else {
        error =
            'The mods folder for "${profile.name}" is not accessible right '
            'now.';
      }
    } catch (folderError) {
      error = folderErrorText(folderError);
    }
    if (_disposed || !mounted || seq != _compareSeq) return;
    final current = _lanSession;
    if (current == null || _sessionCompareSignature(current) != signature) {
      return;
    }
    setState(() {
      _compareSignature = signature;
      _compareProfileId = profile.id;
      _setCompareResult(
        compareRequiredMods(
          session.requiredMods,
          localMods,
          ignoredMods: _ignoredMods.ignoredMods,
        ),
      );
      _compareLoading = false;
      _compareError = error;
    });
  }

  void _onSelectCompareProfile(String? profileId) {
    if (profileId == null || profileId == _compareProfileId) return;
    setState(() => _compareProfileId = profileId);
    unawaited(_refreshCompareMods(keepSelectedProfile: true));
  }

  Future<void> _copyMissingMods(List<String> names) async {
    if (names.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: names.join('\n')));
    _showSnack(
      'Copied ${names.length} missing/disabled mod '
      '${names.length == 1 ? 'name' : 'names'}.',
    );
  }

  Future<({FolderService service, List<ModFile> files})> _loadActionFolder(
    ModProfile profile,
  ) async {
    final service = FolderService.fixed(profile.folderUriOrPath);
    final status = await service.checkAccess();
    if (status == FolderAccessStatus.notSet) {
      throw FolderOperationException(
        'Profile "${profile.name}" has no mods folder yet.',
      );
    }
    if (status != FolderAccessStatus.accessible) {
      throw FolderOperationException(
        'The mods folder for "${profile.name}" is not accessible right now.',
      );
    }
    return (service: service, files: await service.listModFiles());
  }

  Future<void> _enableDisabledMods() async {
    final result = _compareResult;
    if (_modActionBusy || result == null || result.disabled.isEmpty) return;
    final profile = _currentCompareProfile();
    if (profile == null) {
      _showSnack('Choose a profile to compare first.', isError: true);
      return;
    }
    final targets = List<String>.of(result.disabled);
    setState(() => _modActionBusy = true);
    var enabled = 0;
    final failed = <String>[];
    try {
      final folder = await _loadActionFolder(profile);
      for (final name in targets) {
        final disabledName = disabledNameFor(name).toLowerCase();
        ModFile? match;
        for (final file in folder.files) {
          if (!file.isEnabled && file.name.toLowerCase() == disabledName) {
            match = file;
            break;
          }
        }
        if (match == null) {
          failed.add(name);
          continue;
        }
        try {
          await folder.service.toggleEnabled(match);
          enabled++;
        } catch (_) {
          failed.add(name);
        }
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _modActionBusy = false);
      _showSnack(
        'Could not enable disabled mods: ${friendlyCloudError(error)}',
        isError: true,
      );
      return;
    }
    if (!mounted) return;
    setState(() => _modActionBusy = false);
    await _refreshCompareMods(keepSelectedProfile: true);
    if (!mounted) return;
    if (failed.isEmpty) {
      _showSnack('Enabled $enabled disabled ${enabled == 1 ? 'mod' : 'mods'}.');
    } else if (enabled > 0) {
      _showSnack(
        'Enabled $enabled disabled '
        '${enabled == 1 ? 'mod' : 'mods'}; could not enable '
        '${failed.join(', ')}.',
        isError: true,
      );
    } else {
      _showSnack('Could not enable: ${failed.join(', ')}.', isError: true);
    }
  }

  void _onToggleExtraSelection(String name, bool? selected) {
    final key = name.toLowerCase();
    setState(() {
      if (selected == true) {
        _selectedExtras.add(key);
      } else {
        _selectedExtras.remove(key);
      }
    });
  }

  Future<void> _ignoreExtraAlways(String name) async {
    try {
      await _ignoredMods.add(name);
    } catch (error) {
      if (!mounted) return;
      _showSnack(
        'Could not save the ignored mod: ${friendlyCloudError(error)}',
        isError: true,
      );
      return;
    }
    if (!mounted) return;
    _showSnack('$name will be ignored for LAN checks on this device.');
  }

  Future<void> _ignoreOptionalMods(List<String> names) async {
    if (names.isEmpty) return;
    int added;
    try {
      added = await _ignoredMods.addAll(names);
    } catch (error) {
      if (!mounted) return;
      _showSnack(
        'Could not save the optional mods: ${friendlyCloudError(error)}',
        isError: true,
      );
      return;
    }
    if (!mounted) return;
    _showSnack(
      added == 0
          ? 'Those optional mods are already ignored.'
          : 'Ignored $added optional client-side '
                '${added == 1 ? 'mod' : 'mods'} on this device.',
    );
  }

  Future<void> _disableSelectedExtras() async {
    final result = _compareResult;
    if (_modActionBusy || result == null) return;
    final selected = <String>[
      for (final name in result.extras)
        if (_selectedExtras.contains(name.toLowerCase())) name,
    ];
    if (selected.isEmpty) return;
    final profile = _currentCompareProfile();
    if (profile == null) {
      _showSnack('Choose a profile to compare first.', isError: true);
      return;
    }
    final wanted = selected.map((name) => name.toLowerCase()).toSet();
    setState(() => _modActionBusy = true);
    var disabled = 0;
    final failed = <String>[];
    try {
      final folder = await _loadActionFolder(profile);
      for (final file in folder.files) {
        if (!file.isEnabled) continue;
        final key = file.name.toLowerCase();
        if (!wanted.contains(key)) continue;
        try {
          await folder.service.toggleEnabled(file);
          disabled++;
          wanted.remove(key);
        } catch (_) {
          failed.add(file.name);
        }
      }
      for (final name in selected) {
        if (wanted.contains(name.toLowerCase()) &&
            !failed.any((item) => item.toLowerCase() == name.toLowerCase())) {
          failed.add(name);
        }
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _modActionBusy = false);
      _showSnack(
        'Could not disable selected mods: ${friendlyCloudError(error)}',
        isError: true,
      );
      return;
    }
    if (!mounted) return;
    setState(() {
      _modActionBusy = false;
      _selectedExtras.clear();
    });
    await _refreshCompareMods(keepSelectedProfile: true);
    if (!mounted) return;
    if (failed.isEmpty) {
      _showSnack(
        'Temporarily disabled $disabled extra ${disabled == 1 ? 'mod' : 'mods'}.',
      );
    } else if (disabled > 0) {
      _showSnack(
        'Temporarily disabled $disabled extra '
        '${disabled == 1 ? 'mod' : 'mods'}; could not disable '
        '${failed.join(', ')}.',
        isError: true,
      );
    } else {
      _showSnack('Could not disable: ${failed.join(', ')}.', isError: true);
    }
  }

  Future<void> _openIgnoredModsDialog() async {
    try {
      await _ignoredMods.load();
    } catch (_) {
      // The store falls back to an empty set on unreadable storage.
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final names = _ignoredMods.ignoredModNames;
            return AlertDialog(
              key: const ValueKey('lan-ignored-dialog'),
              title: const Text('Client-side ignored mods'),
              content: SizedBox(
                width: 420,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'These mods are hidden from LAN Extras warnings on this '
                      'device only.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    if (names.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          'No Client-side ignored mods.',
                          key: ValueKey('lan-ignored-empty'),
                        ),
                      )
                    else
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 280),
                        child: ListView(
                          shrinkWrap: true,
                          children: [
                            for (final name in names)
                              ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                title: Text(name),
                                trailing: TextButton(
                                  key: ValueKey('lan-unignore-$name'),
                                  onPressed: () async {
                                    try {
                                      await _ignoredMods.remove(name);
                                    } catch (error) {
                                      if (mounted) {
                                        _showSnack(
                                          'Could not unignore $name: '
                                          '${friendlyCloudError(error)}',
                                          isError: true,
                                        );
                                      }
                                    }
                                    if (dialogContext.mounted) {
                                      setDialogState(() {});
                                    }
                                  },
                                  child: const Text('Unignore'),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  key: const ValueKey('lan-ignored-close'),
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Close'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _requestMissingMods(List<String> names) async {
    if (_requestingMissing || names.isEmpty) return;
    setState(() => _requestingMissing = true);
    try {
      await widget.cloud.sendLanModRequest(
        groupId: widget.groupId,
        missingMods: names,
      );
      if (!mounted) return;
      _showSnack(
        'Requested ${names.length} missing '
        '${names.length == 1 ? 'mod' : 'mods'} from the host.',
      );
    } catch (error) {
      if (!mounted) return;
      _showSnack(
        'Could not request missing mods: ${friendlyCloudError(error)}',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _requestingMissing = false);
    }
  }

  void _onLanModRequest(LanModRequest request) {
    if (_disposed || !mounted) return;
    final session = _lanSession;
    if (session == null || session.hostId != widget.cloud.userId) return;
    if (request.requesterId.isEmpty ||
        request.requesterId == widget.cloud.userId ||
        request.missingMods.isEmpty) {
      return;
    }
    setState(() {
      _lanModRequests.removeWhere(
        (item) => item.requesterId == request.requesterId,
      );
      _lanModRequests.add(request);
    });
  }

  Future<void> _sendMissingMods(LanModRequest request) async {
    if (_startingSend) return;
    final session = _lanSession;
    String? profileId = _compareProfileId;
    final store = widget.profiles;
    if (profileId == null && store != null) {
      try {
        await store.load();
      } catch (_) {
        // Fall through with whatever profiles are already loaded.
      }
      if (!mounted) return;
      final profiles = store.profiles;
      if (profiles.isNotEmpty && session != null) {
        profileId = _defaultCompareProfileId(session, profiles);
      }
    }
    final prefill = SendModPrefill(
      recipientUsername: request.requesterName,
      profileId: profileId,
      onlyFileNames: List<String>.of(request.missingMods),
      loader: session?.loader,
      mcVersion: session?.mcVersion,
    );
    setState(() => _startingSend = true);
    try {
      await widget.onSendMod(widget.groupId, prefill: prefill);
    } finally {
      if (mounted) setState(() => _startingSend = false);
    }
    if (!mounted) return;
    // On desktop the shell pops this screen and switches to the Send Mod tab.
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    setState(() {
      _lanModRequests.removeWhere(
        (item) => item.requesterId == request.requesterId,
      );
    });
    await _load(showSpinner: false);
  }

  void _onTunnelUnexpectedDisconnect(String reason) {
    if (_disposed || !mounted) return;
    final wasHosting = _hostingWithTunnel || _lanStarting;
    _hostingWithTunnel = false;
    _resetCompareState();
    setState(() {
      _lanStarting = false;
      _lanStartingLabel = null;
      _lanStopping = false;
      _lanSession = null;
      _lanHostUsername = null;
      _lanLoading = false;
      _lanModRequests.clear();
    });
    if (wasHosting) {
      // Best-effort cleanup of the hosted lan_sessions row.
      unawaited(_stopLanSessionRowQuietly());
    }
    _showSnack('LAN tunnel disconnected: $reason', isError: true);
  }

  Future<void> _stopLanSessionRowQuietly() async {
    try {
      await widget.cloud.stopLanSession(widget.groupId);
    } catch (_) {
      // Best effort only.
    }
  }

  /// Stops any local tunnel and, when this screen started it, removes the DB
  /// row. Best effort and safe to call more than once.
  Future<void> _cleanupForExit() async {
    final removeRow = _hostingWithTunnel || _lanStarting;
    _hostingWithTunnel = false;
    await _tunnel.stop();
    if (removeRow) {
      await _stopLanSessionRowQuietly();
    }
  }

  Future<void> _openHostLanDialog(GroupInfo group) async {
    if (_lanStarting || _lanStopping) return;
    final request = await showDialog<_LanStartRequest>(
      context: context,
      builder: (_) => _LanHostDialog(
        isAndroid: _isAndroidPlatform,
        isWindows: _isWindowsPlatform,
        profiles: widget.profiles,
        cloud: widget.cloud,
        relayStore: widget.boreRelayStore,
        relayProbe: widget.relayProbe,
        detectZeroTierIp: _detectZeroTierIp,
        testLanPort: widget.testLanPort,
        openUrl: widget.openUrl,
        lanDefaultsStore: widget.lanDefaultsStore,
      ),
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
        address = await _tunnel.start(
          request.borePort!,
          relays: request.relays,
        );
        startedBore = true;
        _hostingWithTunnel = true;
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
        mcVersion: request.mcVersion,
        loader: request.loader,
        requiredMods: request.requiredMods,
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
        _hostingWithTunnel = false;
        await _tunnel.stop();
      }
      var message = 'LAN session is live at ${session.address}.';
      if (_isAndroidPlatform &&
          usedBore &&
          _tunnel.foregroundServiceGranted == false) {
        message =
            '$message Tip: exclude ModSync from battery optimization so '
            'Android keeps the tunnel alive while you play.';
      }
      _showSnack(message);
      if (_lanSession != null) {
        unawaited(_resolveHostUsername(session));
        unawaited(_refreshCompareMods());
      }
    } catch (error) {
      if (startedBore || _hostingWithTunnel) {
        _hostingWithTunnel = false;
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
      if (_hostingWithTunnel) {
        _hostingWithTunnel = false;
        await _tunnel.stop();
      }
      if (_disposed || !mounted) return;
      _resetCompareState();
      setState(() {
        _lanStopping = false;
        _lanSession = null;
        _lanHostUsername = null;
        _lanModRequests.clear();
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

  Future<void> _copyNetworkId(String networkId) async {
    await Clipboard.setData(ClipboardData(text: networkId));
    _showSnack('Network ID $networkId copied.');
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
            if (session != null &&
                session.hostId == widget.cloud.userId &&
                _lanModRequests.isNotEmpty) ...[
              for (final request in _lanModRequests) ...[
                _buildLanModRequestBanner(theme, request),
                const SizedBox(height: 10),
              ],
            ],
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
              if (_isZeroTierSession(session)) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Tag(
                    'ZeroTier',
                    key: const ValueKey('lan-zerotier-badge'),
                    icon: Icons.hub_outlined,
                    background: colors.secondaryContainer,
                    foreground: colors.onSecondaryContainer,
                  ),
                ),
              ],
              if (parseZeroTierNote(session.note).networkId != null) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(
                      Icons.fingerprint_outlined,
                      size: 15,
                      color: colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: SelectableText(
                        'Network ID: ${parseZeroTierNote(session.note).networkId}',
                        key: const ValueKey('lan-network-id-text'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      key: const ValueKey('lan-copy-network-id'),
                      onPressed: busy
                          ? null
                          : () => _copyNetworkId(
                              parseZeroTierNote(session.note).networkId!,
                            ),
                      icon: const Icon(Icons.copy_outlined, size: 16),
                      label: const Text('Copy Network ID'),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Text(
                'Hosted by @${_lanHostUsername ?? '…'}',
                key: const ValueKey('lan-host-username'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if ((session.loader ?? '').isNotEmpty ||
                  (session.mcVersion ?? '').isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if ((session.loader ?? '').isNotEmpty)
                      Tag(
                        session.loader!,
                        icon: Icons.memory_outlined,
                        background: colors.primaryContainer,
                        foreground: colors.onPrimaryContainer,
                      ),
                    if ((session.mcVersion ?? '').isNotEmpty)
                      Tag(
                        'Minecraft ${session.mcVersion}',
                        icon: Icons.videogame_asset_outlined,
                      ),
                  ],
                ),
              ],
              if (_isAndroidPlatform &&
                  _hostingWithTunnel &&
                  _tunnel.foregroundServiceGranted == false) ...[
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.notifications_off_outlined,
                        size: 15,
                        color: colors.error,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        'Notifications are off: exclude ModSync from battery '
                        'optimization so Android keeps the tunnel alive while '
                        'you play.',
                        key: const ValueKey('lan-battery-hint'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.error,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (session.requiredMods.isNotEmpty)
                _buildRequiredModsSection(theme, session),
              if (parseZeroTierNote(session.note).note != null) ...[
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
                        parseZeroTierNote(session.note).note!,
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
                  OutlinedButton.icon(
                    key: const ValueKey('lan-need-zerotier'),
                    onPressed: busy
                        ? null
                        : () => unawaited(_showZeroTierInstallPrompt()),
                    icon: const Icon(Icons.help_outline, size: 18),
                    label: const Text('Need ZeroTier?'),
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
                'Host a Minecraft LAN world for this group: use ZeroTier for '
                'the easiest hosting across Wi-Fi and 4G on all Minecraft Java '
                'versions, or fall back to a bore tunnel / manual address.',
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

  Widget _buildLanModRequestBanner(ThemeData theme, LanModRequest request) {
    final colors = theme.colorScheme;
    final count = request.missingMods.length;
    final text =
        '@${request.requesterName} needs $count '
        '${count == 1 ? 'mod' : 'mods'} to join LAN: '
        '${request.missingMods.join(', ')}';
    return Container(
      key: ValueKey('lan-mod-request-${request.requesterId}'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  Icons.help_outline,
                  size: 18,
                  color: colors.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  key: ValueKey('lan-mod-request-text-${request.requesterId}'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSecondaryContainer,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.tonalIcon(
              key: ValueKey('lan-send-missing-${request.requesterId}'),
              onPressed: _startingSend ? null : () => _sendMissingMods(request),
              icon: const Icon(Icons.send_outlined, size: 16),
              label: const Text('Send Missing Mods'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRequiredModsSection(ThemeData theme, LanSession session) {
    final colors = theme.colorScheme;
    final result = _compareResult;
    final profiles = widget.profiles?.profiles ?? const <ModProfile>[];
    final isHost = session.hostId == widget.cloud.userId;
    final ready = result?.isReady ?? false;
    final missing = result?.missing.length ?? session.requiredMods.length;
    final disabled = result?.disabled.length ?? 0;
    final actionBusy = _modActionBusy || _compareLoading;
    final ignoredCount = _ignoredMods.ignoredModNames.length;
    final optionalBlockers = <String>[
      if (result != null)
        ...[...result.missing, ...result.disabled].where(isKnownOptionalMod),
    ];
    final selectedExtrasCount =
        result?.extras
            .where((name) => _selectedExtras.contains(name.toLowerCase()))
            .length ??
        0;
    final selectedId =
        _compareProfileId != null &&
            profiles.any((profile) => profile.id == _compareProfileId)
        ? _compareProfileId
        : null;
    final Tag statusTag = _compareLoading && result == null
        ? const Tag('Checking...', icon: Icons.hourglass_top_outlined)
        : ready && result != null
        ? Tag(
            'Ready',
            key: const ValueKey('lan-mods-ready'),
            icon: Icons.check_circle_outline,
            background: colors.tertiaryContainer,
            foreground: colors.onTertiaryContainer,
          )
        : Tag(
            'Missing $missing / Disabled $disabled',
            key: const ValueKey('lan-mods-status'),
            icon: Icons.error_outline,
            background: colors.errorContainer,
            foreground: colors.onErrorContainer,
          );

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Material(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: Theme(
          data: theme.copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            key: const ValueKey('lan-required-mods-expansion'),
            initiallyExpanded: true,
            tilePadding: const EdgeInsets.symmetric(horizontal: 10),
            childrenPadding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            title: Row(
              children: [
                Expanded(
                  child: Text(
                    'Required Mods (${session.requiredMods.length})',
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                statusTag,
              ],
            ),
            children: [
              if (profiles.isNotEmpty)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Compare with profile',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: DropdownButton<String>(
                        key: const ValueKey('lan-compare-profile'),
                        value: selectedId,
                        hint: const Text('Profile'),
                        isDense: true,
                        isExpanded: true,
                        items: [
                          for (final profile in profiles)
                            DropdownMenuItem<String>(
                              value: profile.id,
                              child: Text(
                                profile.name,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: _compareLoading
                            ? null
                            : _onSelectCompareProfile,
                      ),
                    ),
                  ],
                )
              else
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Add a local profile to compare required mods '
                    'automatically.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              if (_compareLoading)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Checking your profile...',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              if (_compareError != null) ...[
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _compareError!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.error,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
              ],
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final name in session.requiredMods)
                    _RequiredModBadge(
                      name: name,
                      status: _requiredModStatus(name, result),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (result != null && result.disabled.isNotEmpty)
                    FilledButton.tonalIcon(
                      key: const ValueKey('lan-enable-disabled'),
                      onPressed: actionBusy ? null : _enableDisabledMods,
                      icon: const Icon(
                        Icons.playlist_add_check_outlined,
                        size: 18,
                      ),
                      label: Text(
                        'Enable Disabled (${result.disabled.length})',
                      ),
                    ),
                  OutlinedButton.icon(
                    key: const ValueKey('lan-copy-missing'),
                    onPressed:
                        result != null && result.missingOrDisabled.isNotEmpty
                        ? () => _copyMissingMods(result.missingOrDisabled)
                        : null,
                    icon: const Icon(Icons.copy_outlined, size: 18),
                    label: const Text('Copy Missing'),
                  ),
                  if (!isHost && result != null && result.missing.isNotEmpty)
                    FilledButton.icon(
                      key: const ValueKey('lan-request-missing'),
                      onPressed: _requestingMissing
                          ? null
                          : () => _requestMissingMods(result.missing),
                      icon: _requestingMissing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.outbox_outlined, size: 18),
                      label: Text(
                        _requestingMissing
                            ? 'Requesting...'
                            : 'Request Missing',
                      ),
                    ),
                  if (optionalBlockers.isNotEmpty)
                    OutlinedButton.icon(
                      key: const ValueKey('lan-ignore-optional'),
                      onPressed: actionBusy
                          ? null
                          : () => _ignoreOptionalMods(optionalBlockers),
                      icon: const Icon(Icons.visibility_off_outlined, size: 18),
                      label: const Text('Ignore Optional'),
                    ),
                ],
              ),
              if (result != null && result.ignoredRequired.isNotEmpty) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '${result.ignoredRequired.length} optional '
                    '${result.ignoredRequired.length == 1 ? 'mod is' : 'mods are'} '
                    'hidden as Client-side ignored.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
              if (result != null && result.extras.isNotEmpty) ...[
                const Divider(height: 22),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Extras (${result.extras.length})',
                        key: const ValueKey('lan-extras-header'),
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      key: const ValueKey('lan-disable-selected'),
                      onPressed: actionBusy || selectedExtrasCount == 0
                          ? null
                          : _disableSelectedExtras,
                      child: const Text('Disable Selected'),
                    ),
                  ],
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Optional enabled mods not listed as required. They may be '
                    'disabled temporarily before joining.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      height: 1.3,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                for (final name in result.extras)
                  Container(
                    margin: const EdgeInsets.only(bottom: 4),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surface,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Checkbox(
                          key: ValueKey('lan-extra-checkbox-$name'),
                          value: _selectedExtras.contains(name.toLowerCase()),
                          visualDensity: VisualDensity.compact,
                          onChanged: actionBusy
                              ? null
                              : (value) => _onToggleExtraSelection(name, value),
                        ),
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  name,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                              if (isKnownOptionalMod(name)) ...[
                                const SizedBox(width: 6),
                                Container(
                                  key: ValueKey(
                                    'lan-optional-badge-extra-$name',
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    'Optional / Client',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: colors.onSurfaceVariant,
                                      fontSize: 10,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        Tooltip(
                          message: 'Ignore always (Client-side)',
                          child: TextButton(
                            key: ValueKey('lan-ignore-extra-$name'),
                            onPressed: actionBusy
                                ? null
                                : () => _ignoreExtraAlways(name),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                            ),
                            child: const Text('Ignore always (Client-side)'),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
              if (result != null && result.ignoredExtras.isNotEmpty) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '${result.ignoredExtras.length} extra '
                    '${result.ignoredExtras.length == 1 ? 'mod is' : 'mods are'} '
                    'hidden as Client-side ignored.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton.icon(
                    key: const ValueKey('lan-manage-ignored'),
                    onPressed: actionBusy ? null : _openIgnoredModsDialog,
                    icon: const Icon(Icons.visibility_off_outlined, size: 16),
                    label: Text('Client-side ignored ($ignoredCount)'),
                  ),
                  Text(
                    'Enable disabled mods, disable extras, or request missing '
                    'mods from the host.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ],
          ),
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

enum _RequiredModStatus { matched, disabled, missing }

_RequiredModStatus _requiredModStatus(
  String name,
  RequiredModsComparison? result,
) {
  if (result == null) return _RequiredModStatus.missing;
  final key = name.toLowerCase();
  if (result.matched.any((item) => item.toLowerCase() == key)) {
    return _RequiredModStatus.matched;
  }
  if (result.disabled.any((item) => item.toLowerCase() == key)) {
    return _RequiredModStatus.disabled;
  }
  if (result.ignoredRequired.any((item) => item.toLowerCase() == key)) {
    return _RequiredModStatus.matched;
  }
  return _RequiredModStatus.missing;
}

class _RequiredModBadge extends StatelessWidget {
  const _RequiredModBadge({required this.name, required this.status});

  final String name;
  final _RequiredModStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (
      Color background,
      Color foreground,
      IconData icon,
    ) = switch (status) {
      _RequiredModStatus.matched => (
        colors.tertiaryContainer,
        colors.onTertiaryContainer,
        Icons.check_circle_outline,
      ),
      _RequiredModStatus.disabled => (
        colors.secondaryContainer,
        colors.onSecondaryContainer,
        Icons.toggle_off_outlined,
      ),
      _RequiredModStatus.missing => (
        colors.errorContainer,
        colors.onErrorContainer,
        Icons.cancel_outlined,
      ),
    };
    return Container(
      key: ValueKey('lan-mod-badge-${status.name}-$name'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(6),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 260),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: foreground),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: foreground,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (isKnownOptionalMod(name)) ...[
              const SizedBox(width: 4),
              Container(
                key: ValueKey('lan-optional-badge-$name'),
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  'Optional / Client',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontSize: 9,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Shows the device-aware ZeroTier install confirmation dialog and opens the
/// matching download URL via `url_launcher` when the user confirms.
Future<void> showZeroTierInstallPrompt(
  BuildContext context, {
  required bool isAndroid,
  required bool isWindows,
  ExternalUrlOpener? openUrl,
}) async {
  final target = detectZeroTierDownloadTarget(
    isAndroid: isAndroid,
    isWindows: isWindows,
  );
  final message = target.url == zeroTierAndroidUrl
      ? 'ZeroTier is required for the easiest LAN hosting across Wi-Fi & 4G. '
            'Do you want to open Google Play to download it?'
      : target.url == zeroTierWindowsUrl
      ? 'ZeroTier is required for the easiest LAN hosting across Wi-Fi & 4G. '
            'Do you want to open the official ZeroTier download page for '
            '${target.label} to download it?'
      : 'ZeroTier is required for the easiest LAN hosting across Wi-Fi & 4G. '
            'Do you want to open the official ZeroTier download page to '
            'download it?';
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        key: const ValueKey('zerotier-install-dialog'),
        icon: const Icon(Icons.hub_outlined),
        title: Text('Install ZeroTier (${target.label})'),
        content: Text(message),
        actions: [
          TextButton(
            key: const ValueKey('zerotier-install-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('zerotier-install-download'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Download Now'),
          ),
        ],
      );
    },
  );
  if (confirmed != true || !context.mounted) return;
  var launched = false;
  try {
    launched = await UpdateService(openUrl: openUrl).openExternal(target.url);
  } catch (_) {
    launched = false;
  }
  if (!launched && context.mounted) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          'Could not open ${target.url}. Open it manually in your browser.',
        ),
      ),
    );
  }
}

/// What the Host LAN dialog asks the screen to start.
class _LanStartRequest {
  const _LanStartRequest({
    this.borePort,
    this.manualAddress,
    this.note,
    this.mcVersion,
    this.loader,
    this.requiredMods = const <String>[],
    this.relays = const <BoreRelay>[],
  });

  /// Local Minecraft LAN port for the built-in pure-Dart bore client.
  final int? borePort;

  /// Relays to try in order for the built-in bore tunnel.
  final List<BoreRelay> relays;

  /// Public `host:port` address for manual sharing
  /// (playit.gg / Tailscale / custom).
  final String? manualAddress;

  final String? note;
  final String? mcVersion;
  final String? loader;
  final List<String> requiredMods;
}

/// Host LAN dialog: ZeroTier-first hosting (auto-detected IP, install helper,
/// Network ID, live address preview, local port test and Share LAN Session),
/// optional metadata/Required Mods from a local profile, plus a collapsed
/// Alternative Methods section with the existing bore relay probe/tunnel and
/// manual address fallback.
class _LanHostDialog extends StatefulWidget {
  const _LanHostDialog({
    required this.isAndroid,
    required this.isWindows,
    required this.cloud,
    this.profiles,
    this.relayStore,
    this.relayProbe,
    this.detectZeroTierIp,
    this.testLanPort,
    this.openUrl,
    this.lanDefaultsStore,
  });

  final bool isAndroid;
  final bool isWindows;
  final CloudService cloud;
  final ProfileStore? profiles;
  final BoreRelayStore? relayStore;
  final RelayProbe? relayProbe;
  final Future<String?> Function()? detectZeroTierIp;
  final Future<bool> Function(int port)? testLanPort;
  final ExternalUrlOpener? openUrl;
  final LanDefaultsStore? lanDefaultsStore;

  @override
  State<_LanHostDialog> createState() => _LanHostDialogState();
}

class _LanHostDialogState extends State<_LanHostDialog> {
  final TextEditingController _zeroTierIp = TextEditingController();
  final TextEditingController _networkId = TextEditingController();
  final TextEditingController _port = TextEditingController();
  final TextEditingController _manual = TextEditingController();
  final TextEditingController _note = TextEditingController();
  final TextEditingController _mcVersion = TextEditingController();
  final TextEditingController _loader = TextEditingController();
  final TextEditingController _relay = TextEditingController();

  String? _error;
  bool _loadingProfile = false;
  String? _selectedProfileId;
  List<String> _profileMods = const <String>[];
  final Set<String> _selectedMods = <String>{};
  bool? _notificationGranted;
  String? _profileMessage;

  // ZeroTier primary section.
  String? _detectedZeroTierIp;
  bool _detectingZeroTier = true;
  bool _testingPort = false;
  bool? _portTestReachable;
  int? _portTestedPort;
  final _defaultsStore = LanDefaultsStore();
  late final LanDefaultsStore _lanDefaults;

  // Relay Server section.
  late final BoreRelayStore _relayStore;
  late final RelayProbe _relayProbe;
  BoreRelay _activeRelay = defaultBoreRelay;
  List<BoreRelay> _resolvedRelays = const <BoreRelay>[defaultBoreRelay];
  List<BoreRelay> _remoteRelays = const <BoreRelay>[];
  bool _relayLoading = true;
  bool _relayChecking = true;
  bool _savingRelay = false;
  RelayProbeResult? _relayResult;
  int _probeSeq = 0;
  String? _relayError;

  @override
  void initState() {
    super.initState();
    _lanDefaults = widget.lanDefaultsStore ?? _defaultsStore;
    _relayStore = widget.relayStore ?? BoreRelayStore();
    _relayProbe = widget.relayProbe ?? ((relay) => probeRelay(relay));
    unawaited(_initRelay());
    unawaited(_loadLastUsedDefaults());
    unawaited(_refreshZeroTierIp(initial: true));
    if (widget.isAndroid) {
      unawaited(_checkNotificationPermission());
    }
    final store = widget.profiles;
    if (store != null) {
      unawaited(
        store.load().then((_) {
          if (mounted) setState(() {});
        }),
      );
    }
  }

  @override
  void dispose() {
    _zeroTierIp.dispose();
    _networkId.dispose();
    _port.dispose();
    _manual.dispose();
    _note.dispose();
    _mcVersion.dispose();
    _loader.dispose();
    _relay.dispose();
    super.dispose();
  }

  Future<void> _loadLastUsedDefaults() async {
    LanDefaults defaults;
    try {
      defaults = await _lanDefaults.load();
    } catch (_) {
      defaults = const LanDefaults();
    }
    if (!mounted) return;
    setState(() {
      if (_port.text.trim().isEmpty && defaults.port != null) {
        _port.text = '${defaults.port}';
      }
      if (_networkId.text.trim().isEmpty && defaults.networkId != null) {
        _networkId.text = defaults.networkId!;
      }
    });
  }

  Future<void> _persistDefaults({
    int? port,
    String? networkId,
    bool saveNetworkId = false,
  }) async {
    try {
      await _lanDefaults.save(
        port: port,
        networkId: saveNetworkId ? (networkId ?? '') : null,
      );
    } catch (_) {
      // Persistence is a convenience; sharing must never fail because of it.
    }
  }

  Future<void> _refreshZeroTierIp({bool initial = false}) async {
    if (!initial && mounted) {
      setState(() => _detectingZeroTier = true);
    }
    String? ip;
    try {
      final detector = widget.detectZeroTierIp;
      ip = await (detector != null ? detector() : detectLocalZeroTierIp());
    } catch (_) {
      ip = null;
    }
    if (!mounted) return;
    final cleanIp = ip?.trim();
    setState(() {
      _detectingZeroTier = false;
      _detectedZeroTierIp = (cleanIp != null && cleanIp.isNotEmpty)
          ? cleanIp
          : null;
      if (_detectedZeroTierIp != null) {
        _zeroTierIp.text = _detectedZeroTierIp!;
      }
    });
  }

  Future<void> _runPortTest() async {
    if (_testingPort) return;
    final ip = _zeroTierIp.text.trim();
    if (ip.isEmpty) {
      setState(() {
        _error = 'Enter your ZeroTier IP (e.g. 10.147.20.5).';
        _portTestReachable = null;
      });
      return;
    }
    if (!isValidIpv4(ip)) {
      setState(() {
        _error = 'Enter a valid IPv4 address (e.g. 10.147.20.5).';
        _portTestReachable = null;
      });
      return;
    }
    final problem = validateLanPort(_port.text);
    if (problem != null) {
      setState(() {
        _error = problem;
        _portTestReachable = null;
      });
      return;
    }
    final port = int.parse(_port.text.trim());
    setState(() {
      _error = null;
      _testingPort = true;
      _portTestReachable = null;
      _portTestedPort = port;
    });
    bool reachable;
    try {
      final checker = widget.testLanPort;
      reachable = await (checker != null
          ? checker(port)
          : testLocalLanPort(port));
    } catch (_) {
      reachable = false;
    }
    if (!mounted) return;
    setState(() {
      _testingPort = false;
      _portTestReachable = reachable;
      _portTestedPort = port;
    });
  }

  Future<void> _copyFirewallFix() async {
    await Clipboard.setData(ClipboardData(text: zeroTierFirewallFixCommand));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text('Firewall fix command copied.')),
    );
  }

  Future<void> _initRelay() async {
    BoreRelay? custom;
    List<BoreRelay> remote = const <BoreRelay>[];
    try {
      custom = await _relayStore.load();
    } catch (_) {
      custom = null;
    }
    try {
      remote = await widget.cloud.fetchConfiguredBoreRelays();
    } catch (_) {
      remote = const <BoreRelay>[];
    }
    if (!mounted) return;
    final relays = resolveBoreRelays(customRelay: custom, remoteRelays: remote);
    setState(() {
      _remoteRelays = remote;
      _resolvedRelays = relays;
      _activeRelay = relays.first;
      _relay.text = custom?.endpoint ?? '';
      _relayLoading = false;
    });
    unawaited(_probeActiveRelay(relays.first));
  }

  Future<void> _probeActiveRelay(BoreRelay relay) async {
    final seq = ++_probeSeq;
    if (mounted) {
      setState(() {
        _relayChecking = true;
        _relayResult = null;
      });
    }
    RelayProbeResult result;
    try {
      result = await _relayProbe(relay);
    } catch (error) {
      result = RelayProbeResult(
        relay: relay,
        isReachable: false,
        error: error.toString(),
      );
    }
    if (!mounted || seq != _probeSeq) return;
    setState(() {
      _relayChecking = false;
      _relayResult = result;
    });
  }

  Future<void> _saveCustomRelay() async {
    if (_savingRelay) return;
    final raw = _relay.text;
    final problem = validateBoreRelay(raw);
    if (problem != null) {
      setState(() => _relayError = problem);
      return;
    }
    setState(() {
      _savingRelay = true;
      _relayError = null;
    });
    try {
      final relay = await _relayStore.save(raw);
      if (!mounted) return;
      final relays = resolveBoreRelays(
        customRelay: relay,
        remoteRelays: _remoteRelays,
      );
      setState(() {
        _savingRelay = false;
        _resolvedRelays = relays;
        _activeRelay = relays.first;
        _relay.text = relay.endpoint;
      });
      unawaited(_probeActiveRelay(relays.first));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _savingRelay = false;
        _relayError = 'Could not save the custom relay. Try again.';
      });
    }
  }

  Future<void> _resetRelayToDefault() async {
    if (_savingRelay) return;
    setState(() {
      _savingRelay = true;
      _relayError = null;
    });
    try {
      await _relayStore.clear();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _savingRelay = false;
        _relayError = 'Could not reset the relay. Try again.';
      });
      return;
    }
    if (!mounted) return;
    final relays = resolveBoreRelays(remoteRelays: _remoteRelays);
    setState(() {
      _savingRelay = false;
      _resolvedRelays = relays;
      _activeRelay = relays.first;
      _relay.clear();
    });
    unawaited(_probeActiveRelay(relays.first));
  }

  Future<void> _checkNotificationPermission() async {
    final granted =
        await AndroidTunnelForegroundService.isNotificationPermissionGranted();
    if (!mounted) return;
    setState(() => _notificationGranted = granted);
  }

  Future<void> _loadProfileMods(String? profileId) async {
    final store = widget.profiles;
    if (store == null || profileId == null || _loadingProfile) return;
    final ModProfile? found = store.profileById(profileId);
    if (found == null) return;
    final profile = found;
    setState(() {
      _selectedProfileId = profileId;
      _loadingProfile = true;
      _error = null;
      _profileMessage = null;
      _profileMods = const <String>[];
      _selectedMods.clear();
    });
    try {
      final service = FolderService.fixed(profile.folderUriOrPath);
      final status = await service.checkAccess();
      if (!mounted) return;
      if (status == FolderAccessStatus.notSet) {
        setState(() {
          _loadingProfile = false;
          _profileMessage = 'Profile "${profile.name}" has no mods folder yet.';
        });
        return;
      }
      if (status == FolderAccessStatus.permissionLost) {
        setState(() {
          _loadingProfile = false;
          _profileMessage =
              'The mods folder for "${profile.name}" is not accessible '
              'right now.';
        });
        return;
      }
      final files = await service.listModFiles();
      final enabled = sanitizeRequiredMods(<String>[
        for (final file in files)
          if (file.isEnabled) file.name,
      ]);
      if (!mounted) return;
      setState(() {
        _loadingProfile = false;
        _profileMods = enabled;
        _selectedMods
          ..clear()
          ..addAll(enabled);
        _mcVersion.text = profile.mcVersion;
        _loader.text = profile.loader;
        _profileMessage = enabled.isEmpty
            ? 'Profile "${profile.name}" has no enabled .jar mods to require.'
            : null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingProfile = false;
        _profileMessage = folderErrorText(error);
      });
    }
  }

  void _toggleMod(String name, bool selected) {
    setState(() {
      if (selected) {
        _selectedMods.add(name);
      } else {
        _selectedMods.remove(name);
      }
    });
  }

  void _selectAllMods() {
    setState(() {
      _selectedMods
        ..clear()
        ..addAll(_profileMods);
    });
  }

  void _clearMods() {
    setState(_selectedMods.clear);
  }

  _LanStartRequest _buildRequest({
    int? borePort,
    String? manualAddress,
    String? networkId,
  }) {
    final rawNote = normalizeLanNote(_note.text);
    final note = networkId == null
        ? rawNote
        : encodeZeroTierNote(rawNote, networkId);
    return _LanStartRequest(
      borePort: borePort,
      manualAddress: manualAddress,
      note: note,
      mcVersion: normalizeLanMeta(_mcVersion.text),
      loader: normalizeLanMeta(_loader.text),
      requiredMods: sanitizeRequiredMods(<String>[
        for (final mod in _profileMods)
          if (_selectedMods.contains(mod)) mod,
      ]),
      relays: _resolvedRelays,
    );
  }

  void _clearPortTest() {
    _portTestReachable = null;
    _portTestedPort = null;
  }

  Future<void> _submitZeroTier() async {
    final ip = _zeroTierIp.text.trim();
    if (ip.isEmpty) {
      setState(() => _error = 'Enter your ZeroTier IP (e.g. 10.147.20.5).');
      return;
    }
    if (!isValidIpv4(ip)) {
      setState(() => _error = 'Enter a valid IPv4 address (e.g. 10.147.20.5).');
      return;
    }
    final cleanNetworkId = _networkId.text.trim();
    if (cleanNetworkId.isNotEmpty &&
        !isValidZeroTierNetworkId(cleanNetworkId)) {
      setState(
        () => _error =
            'Enter a valid 16-character ZeroTier Network ID (hex) or leave it '
            'empty.',
      );
      return;
    }
    final problem = validateLanPort(_port.text);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    final port = int.parse(_port.text.trim());
    String address;
    try {
      address = buildLanAddress(ip, port);
    } catch (_) {
      setState(() => _error = 'Enter a valid IPv4 address (e.g. 10.147.20.5).');
      return;
    }
    setState(() => _error = null);
    await _persistDefaults(
      port: port,
      networkId: cleanNetworkId,
      saveNetworkId: true,
    );
    if (!mounted) return;
    Navigator.of(context).pop(
      _buildRequest(
        manualAddress: address,
        networkId: cleanNetworkId.isEmpty ? null : cleanNetworkId,
      ),
    );
  }

  Future<void> _submitTunnel() async {
    final problem = validateLanPort(_port.text);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    final port = int.parse(_port.text.trim());
    setState(() => _error = null);
    await _persistDefaults(port: port);
    if (!mounted) return;
    Navigator.of(context).pop(_buildRequest(borePort: port));
  }

  String get _zeroTierPreview {
    final ip = _zeroTierIp.text.trim();
    final host = ip.isEmpty ? '10.x.x.x' : ip;
    final rawPort = _port.text.trim();
    final port = int.tryParse(rawPort);
    if (port != null && port >= 1 && port <= 65535) {
      return buildLanAddress(host, port);
    }
    final shownPort = rawPort.isEmpty ? '54321' : rawPort;
    return '$host:$shownPort';
  }

  Widget _buildZeroTierSection(ThemeData theme) {
    final colors = theme.colorScheme;
    final connected = _detectedZeroTierIp != null;
    final statusLabel = _detectingZeroTier
        ? 'Checking ZeroTier...'
        : connected
        ? 'ZeroTier Connected'
        : 'ZeroTier Not Detected';
    final statusBg = connected
        ? colors.tertiaryContainer
        : colors.surfaceContainerHigh;
    final statusFg = connected
        ? colors.onTertiaryContainer
        : colors.onSurfaceVariant;
    final installButton = FilledButton.tonalIcon(
      key: const ValueKey('lan-zerotier-install'),
      onPressed: () => unawaited(
        showZeroTierInstallPrompt(
          context,
          isAndroid: widget.isAndroid,
          isWindows: widget.isWindows,
          openUrl: widget.openUrl,
        ),
      ),
      icon: const Icon(Icons.download_outlined, size: 18),
      label: const Text('Install ZeroTier'),
    );

    return Container(
      key: const ValueKey('lan-zerotier-section'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.hub_outlined, size: 18, color: colors.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'ZeroTier',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Container(
                key: const ValueKey('lan-zerotier-status'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  statusLabel,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: statusFg,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('lan-zerotier-refresh'),
                tooltip: 'Refresh IP',
                visualDensity: VisualDensity.compact,
                onPressed: _detectingZeroTier
                    ? null
                    : () => unawaited(_refreshZeroTierIp()),
                icon: const Icon(Icons.refresh, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (connected) ...[
            Row(
              children: [
                Icon(
                  Icons.check_circle_outline,
                  size: 16,
                  color: colors.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: SelectableText(
                    _detectedZeroTierIp!,
                    key: const ValueKey('lan-zerotier-detected-ip'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ] else
            Text(
              'ZeroTier is free (no credit card), works on Wi-Fi & 4G, supports '
              'all Minecraft Java versions (1.12.2, 1.16.4, etc.), and supports '
              'Layer 2 LAN discovery.',
              key: const ValueKey('lan-zerotier-hint'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
                height: 1.3,
              ),
            ),
          const SizedBox(height: 8),
          Align(alignment: Alignment.centerLeft, child: installButton),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('lan-zerotier-ip-field'),
            controller: _zeroTierIp,
            keyboardType: TextInputType.text,
            textInputAction: TextInputAction.next,
            onChanged: (_) => setState(_clearPortTest),
            decoration: const InputDecoration(
              labelText: 'ZeroTier IP',
              hintText: '10.x.x.x',
              helperText: 'Auto-filled when ZeroTier is running; editable.',
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          KeyedSubtree(
            key: const ValueKey('lan-zerotier-network-field'),
            child: TextField(
              key: const ValueKey('lan-zerotier-network-id-field'),
              controller: _networkId,
              maxLength: 16,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'ZeroTier Network ID',
                hintText: '16-character hex (optional)',
                helperText:
                    'Shared with this group so friends can join the same '
                    'network.',
                helperMaxLines: 2,
                counterText: '',
                isDense: true,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGuideStep(ThemeData theme, String number, String text) {
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 18,
            height: 18,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.primaryContainer,
              shape: BoxShape.circle,
            ),
            child: Text(
              number,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onPrimaryContainer,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildZeroTierGuide(ThemeData theme) {
    return Container(
      key: const ValueKey('lan-zerotier-guide'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'HOW TO HOST WITH ZEROTIER',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              letterSpacing: 0.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          _buildGuideStep(
            theme,
            '1',
            'Open ZeroTier & join the same Network ID (authorize devices in '
                'ZeroTier Central if private).',
          ),
          _buildGuideStep(
            theme,
            '2',
            'In Minecraft, click Open to LAN and note the port.',
          ),
          _buildGuideStep(
            theme,
            '3',
            'Enter the port above, optionally test it, and tap Share LAN '
                'Session.',
          ),
        ],
      ),
    );
  }

  Widget _buildFirewallHelp(ThemeData theme) {
    final colors = theme.colorScheme;
    return Theme(
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        key: const ValueKey('lan-firewall-help'),
        initiallyExpanded: false,
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 4),
        title: Text(
          'Connection timed out? / Firewall help',
          style: theme.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        children: [
          Container(
            key: const ValueKey('lan-firewall-content'),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'On Windows, allow javaw.exe (Private & Public) in Windows '
                  'Firewall (open firewall.cpl) and make sure the ZeroTier '
                  'adapter is a Private network. Otherwise Windows may drop '
                  'Minecraft LAN connections with "Connection timed out".',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
                if (widget.isWindows) ...[
                  const SizedBox(height: 8),
                  Text(
                    'PowerShell fix (sets the ZeroTier adapter to Private):',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    zeroTierFirewallFixCommand,
                    key: const ValueKey('lan-firewall-command'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      key: const ValueKey('lan-copy-firewall-fix'),
                      onPressed: () => unawaited(_copyFirewallFix()),
                      icon: const Icon(Icons.copy_outlined, size: 16),
                      label: const Text('Copy PowerShell Fix'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _relayStatusLabel() {
    if (_relayLoading || _relayChecking) return 'Checking...';
    final result = _relayResult;
    if (result != null && result.isReachable) {
      return 'Online (${result.latencyMs ?? 0} ms)';
    }
    return 'Offline / Unreachable';
  }

  Widget _buildRelaySection(ThemeData theme) {
    final colors = theme.colorScheme;
    final relayOffline =
        !_relayLoading &&
        !_relayChecking &&
        _relayResult != null &&
        !_relayResult!.isReachable;
    final statusLabel = _relayStatusLabel();
    final statusBg = _relayChecking || _relayLoading
        ? colors.surfaceContainerHigh
        : relayOffline
        ? colors.errorContainer
        : colors.tertiaryContainer;
    final statusFg = _relayChecking || _relayLoading
        ? colors.onSurfaceVariant
        : relayOffline
        ? colors.onErrorContainer
        : colors.onTertiaryContainer;
    final fallbacks = _resolvedRelays.skip(1).map((r) => r.endpoint).toList();
    return Container(
      key: const ValueKey('lan-relay-section'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.dns_outlined,
                size: 16,
                color: colors.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Relay Server',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        letterSpacing: 0.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      _activeRelay.endpoint,
                      key: const ValueKey('lan-relay-active'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Container(
                key: const ValueKey('lan-relay-status'),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: statusBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  statusLabel,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: statusFg,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('lan-relay-recheck'),
                tooltip: 'Recheck relay',
                visualDensity: VisualDensity.compact,
                onPressed: _relayLoading || _relayChecking || _savingRelay
                    ? null
                    : () => unawaited(_probeActiveRelay(_activeRelay)),
                icon: const Icon(Icons.refresh, size: 18),
              ),
            ],
          ),
          if (relayOffline) ...[
            const SizedBox(height: 6),
            Container(
              key: const ValueKey('lan-relay-offline-hint'),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: colors.errorContainer,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                'Relay looks offline. Try a custom relay below, or use "Or '
                'share address manually" — playit.gg and Tailscale work on '
                'all Minecraft Java versions (including 1.12.2 / 1.16.4).',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onErrorContainer,
                  height: 1.3,
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('lan-relay-field'),
                  controller: _relay,
                  enabled: !_savingRelay,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => unawaited(_saveCustomRelay()),
                  decoration: InputDecoration(
                    labelText: 'Edit / Custom Relay',
                    hintText: 'host:port',
                    helperText:
                        'Saved on this device; default is '
                        '${defaultBoreRelay.endpoint}',
                    helperMaxLines: 2,
                    errorText: _relayError,
                    errorMaxLines: 2,
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: FilledButton(
                  key: const ValueKey('lan-relay-save'),
                  onPressed: _savingRelay
                      ? null
                      : () => unawaited(_saveCustomRelay()),
                  child: const Text('Save'),
                ),
              ),
            ],
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const ValueKey('lan-relay-reset'),
              onPressed: _savingRelay
                  ? null
                  : () => unawaited(_resetRelayToDefault()),
              child: const Text('Reset to default'),
            ),
          ),
          if (fallbacks.isNotEmpty)
            Text(
              'Fallback relays: ${fallbacks.join(', ')}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }

  void _submitManual() {
    final raw = _manual.text;
    final problem = validateManualLanAddress(raw);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    Navigator.of(context).pop(_buildRequest(manualAddress: raw.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final profiles = widget.profiles?.profiles ?? const <ModProfile>[];
    final selectedProfileValid =
        _selectedProfileId != null &&
            profiles.any((profile) => profile.id == _selectedProfileId)
        ? _selectedProfileId
        : null;
    final permissionsDenied = _notificationGranted == false;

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
            Text(
              'Share your Minecraft LAN world with this group. ZeroTier is '
              'the easiest way to host across Wi-Fi and 4G on every Minecraft '
              'Java version; bore tunnel and manual address options are under '
              'Alternative Methods below.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 10),
            _buildZeroTierSection(theme),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('lan-port-field'),
              controller: _port,
              autofocus: true,
              keyboardType: TextInputType.number,
              maxLength: 5,
              textInputAction: TextInputAction.next,
              onChanged: (_) => setState(_clearPortTest),
              decoration: const InputDecoration(
                labelText: 'Minecraft LAN Port',
                hintText: '54321',
                helperText:
                    'Minecraft chat shows this port after "Open to LAN".',
                counterText: '',
              ),
            ),
            const SizedBox(height: 8),
            Container(
              key: const ValueKey('lan-zerotier-preview'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.link_outlined,
                    size: 16,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: SelectableText(
                      _zeroTierPreview,
                      key: const ValueKey('lan-zerotier-preview-text'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('lan-test-port'),
                  onPressed: _testingPort
                      ? null
                      : () => unawaited(_runPortTest()),
                  icon: _testingPort
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.network_check, size: 18),
                  label: Text(_testingPort ? 'Testing...' : 'Test Port'),
                ),
                if (_portTestReachable != null)
                  Container(
                    key: const ValueKey('lan-port-test-status'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: _portTestReachable!
                          ? colors.tertiaryContainer
                          : colors.errorContainer,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      _portTestReachable!
                          ? 'Port $_portTestedPort is reachable on 127.0.0.1'
                          : 'Nothing is listening on port $_portTestedPort',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: _portTestReachable!
                            ? colors.onTertiaryContainer
                            : colors.onErrorContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              key: const ValueKey('lan-share-zerotier'),
              onPressed: _loadingProfile ? null : _submitZeroTier,
              icon: const Icon(Icons.share_outlined, size: 18),
              label: const Text('Share LAN Session'),
            ),
            const SizedBox(height: 10),
            _buildZeroTierGuide(theme),
            const SizedBox(height: 4),
            _buildFirewallHelp(theme),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('lan-note-field'),
              controller: _note,
              maxLength: lanNoteMaxLength,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(
                labelText: 'Note (optional)',
                hintText: 'e.g. 1.20.1 Fabric',
                counterText: '',
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'REQUIRED MODS (optional)',
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant,
                letterSpacing: 0.6,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            if (widget.profiles != null && profiles.isNotEmpty)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Load from profile',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: DropdownButton<String>(
                      key: const ValueKey('lan-profile-picker'),
                      value: selectedProfileValid,
                      hint: const Text('Select profile'),
                      isDense: true,
                      isExpanded: true,
                      items: [
                        for (final profile in profiles)
                          DropdownMenuItem<String>(
                            value: profile.id,
                            child: Text(
                              profile.name,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: _loadingProfile
                          ? null
                          : (id) => unawaited(_loadProfileMods(id)),
                    ),
                  ),
                ],
              )
            else
              Text(
                'Create a local profile on the Profiles tab to prefill '
                'required mods.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            const SizedBox(height: 4),
            if (_loadingProfile)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Reading profile mods...',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            if (_profileMessage != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  _profileMessage!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    height: 1.3,
                  ),
                ),
              ),
            if (_profileMods.isNotEmpty) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${_selectedMods.length} of ${_profileMods.length} '
                      'selected',
                      key: const ValueKey('lan-mods-count'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('lan-mods-select-all'),
                    onPressed: _loadingProfile ? null : _selectAllMods,
                    child: const Text('Select All'),
                  ),
                  TextButton(
                    key: const ValueKey('lan-mods-clear'),
                    onPressed: _loadingProfile ? null : _clearMods,
                    child: const Text('Clear'),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final mod in _profileMods)
                    FilterChip(
                      key: ValueKey('lan-mod-chip-$mod'),
                      label: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 200),
                        child: Text(mod, overflow: TextOverflow.ellipsis),
                      ),
                      selected: _selectedMods.contains(mod),
                      visualDensity: VisualDensity.compact,
                      onSelected: _loadingProfile
                          ? null
                          : (selected) => _toggleMod(mod, selected),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('lan-mc-version-field'),
                    controller: _mcVersion,
                    maxLength: lanMetaMaxLength,
                    decoration: const InputDecoration(
                      labelText: 'Minecraft version',
                      hintText: 'e.g. 1.20.1',
                      counterText: '',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    key: const ValueKey('lan-loader-field'),
                    controller: _loader,
                    maxLength: lanMetaMaxLength,
                    decoration: const InputDecoration(
                      labelText: 'Loader',
                      hintText: 'e.g. Fabric',
                      counterText: '',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Theme(
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                key: const ValueKey('lan-alternative-methods'),
                initiallyExpanded: false,
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(top: 4, bottom: 4),
                title: Text(
                  'Alternative Methods (playit.gg / Custom bore relay)',
                  style: theme.textTheme.labelLarge,
                ),
                children: [
                  if (widget.isAndroid) ...[
                    Container(
                      key: const ValueKey('lan-battery-note'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: permissionsDenied
                            ? colors.errorContainer
                            : colors.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(
                              permissionsDenied
                                  ? Icons.notifications_off_outlined
                                  : Icons.battery_saver_outlined,
                              size: 16,
                              color: permissionsDenied
                                  ? colors.onErrorContainer
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              permissionsDenied
                                  ? 'Notifications are off: the tunnel still '
                                        'works, but Android may stop it in the '
                                        'background. Exclude ModSync from '
                                        'battery optimization while hosting.'
                                  : 'Tip: keep ModSync unrestricted in Android '
                                        'battery settings while using the bore '
                                        'tunnel so it stays alive when you '
                                        'switch to Minecraft.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: permissionsDenied
                                    ? colors.onErrorContainer
                                    : colors.onSurfaceVariant,
                                height: 1.3,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  _buildRelaySection(theme),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.tonalIcon(
                      key: const ValueKey('lan-start-tunnel'),
                      onPressed: _loadingProfile ? null : _submitTunnel,
                      icon: const Icon(Icons.lan_outlined, size: 18),
                      label: const Text('Start Tunnel'),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Uses the Minecraft LAN Port above with the pure-Dart '
                    'bore client (Java Edition / TCP).',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      height: 1.3,
                    ),
                  ),
                  const Divider(height: 24),
                  Text(
                    'Or share address manually',
                    style: theme.textTheme.labelLarge,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'playit.gg / Tailscale / custom IP',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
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
                      onPressed: _loadingProfile ? null : _submitManual,
                      icon: const Icon(Icons.share_outlined, size: 18),
                      label: const Text('Share Manual Address'),
                    ),
                  ),
                ],
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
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
      ],
    );
  }
}
