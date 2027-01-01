import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modsync/config.dart';
import 'package:modsync/main.dart';
import 'package:modsync/models/cloud_models.dart';
import 'package:modsync/models/lan_mod_request.dart';
import 'package:modsync/models/lan_session.dart';
import 'package:modsync/models/mod_profile.dart';
import 'package:modsync/models/send_mod_prefill.dart';
import 'package:modsync/screens/group_detail_screen.dart';
import 'package:modsync/screens/inbox_screen.dart';
import 'package:modsync/services/bore_client.dart';
import 'package:modsync/services/bore_relay_store.dart';
import 'package:modsync/services/cloud_service.dart';
import 'package:modsync/services/ignored_mods_store.dart';
import 'package:modsync/services/lan_tunnel_service.dart';
import 'package:modsync/services/profile_store.dart';
import 'package:modsync/services/realtime_events.dart';
import 'package:modsync/services/update_service.dart';
import 'package:modsync/services/windows_updater_service.dart';
import 'package:modsync/theme.dart';
import 'package:modsync/utils/app_update.dart';
import 'package:modsync/utils/auth_identity.dart';
import 'package:modsync/utils/bore_relay.dart';
import 'package:modsync/utils/cloud_errors.dart';
import 'package:modsync/utils/history.dart';
import 'package:modsync/utils/ids.dart';
import 'package:modsync/utils/lan_address.dart';
import 'package:modsync/services/lan_defaults_store.dart';
import 'package:modsync/utils/zerotier_helper.dart';
import 'package:modsync/widgets/send_mod_form.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode;

/// In-memory stand-in for [CloudService]: no Supabase, no network. Every call
/// is recorded so the tests can assert on the exact writes.
class FakeCloudService extends CloudService {
  FakeCloudService({
    bool signedIn = true,
    String username = 'alice',
    String userId = 'u-alice',
  }) : _signedIn = signedIn,
       _username = username,
       _userId = userId,
       super.test();

  bool _signedIn;
  String _username;
  String _userId;

  @override
  bool get isSignedIn => _signedIn;
  @override
  String? get username => _signedIn ? _username : null;
  @override
  String? get userId => _signedIn ? _userId : null;

  // --- Auth ---
  final List<Map<String, String>> signInCalls = [];
  final List<Map<String, String>> signUpCalls = [];
  String? signInError;
  String? signUpError;
  int signOutCalls = 0;

  void becomeSignedIn({String username = 'alice', String userId = 'u-alice'}) {
    _signedIn = true;
    _username = username;
    _userId = userId;
    notifyListeners();
  }

  @override
  Future<void> signIn({required String username, required String pin}) async {
    signInCalls.add(<String, String>{'username': username, 'pin': pin});
    if (signInError != null) throw CloudException(signInError!);
    becomeSignedIn(username: normalizeUsername(username));
  }

  @override
  Future<void> signUp({
    required String username,
    required String pin,
    required String inviteCode,
  }) async {
    signUpCalls.add(<String, String>{
      'username': username,
      'pin': pin,
      'inviteCode': inviteCode,
    });
    if (signUpError != null) throw CloudException(signUpError!);
    becomeSignedIn(username: normalizeUsername(username), userId: 'u-new');
  }

  @override
  Future<void> signOut() async {
    signOutCalls++;
    _signedIn = false;
    notifyListeners();
  }

  // --- Inbox ---
  final List<InboxItem> inboxItems = [];
  int pendingCountValue = 0;
  int fetchInboxCalls = 0;
  String? fetchInboxError;
  int fetchPendingItemCalls = 0;
  String? fetchPendingItemError;
  final Set<String> answeredElsewhere = <String>{};
  final Map<String, Uint8List> downloads = {};
  final List<({String recipientRowId, bool accept})> responses = [];
  final List<({String transferId, String storagePath})> cleanups = [];
  bool cleanupShouldFail = false;

  @override
  Future<int> pendingCount() async => pendingCountValue;

  @override
  Future<List<InboxItem>> fetchPendingInbox() async {
    fetchInboxCalls++;
    if (fetchInboxError != null) throw CloudException(fetchInboxError!);
    final list = inboxItems
        .where((item) => !answeredElsewhere.contains(item.recipientRowId))
        .toList();
    pendingCountValue = list.length;
    return list;
  }

  @override
  Future<InboxItem?> fetchPendingInboxItem(String recipientRowId) async {
    fetchPendingItemCalls++;
    if (fetchPendingItemError != null) {
      throw CloudException(fetchPendingItemError!);
    }
    if (answeredElsewhere.contains(recipientRowId)) return null;
    for (final item in inboxItems) {
      if (item.recipientRowId == recipientRowId) return item;
    }
    return null;
  }

  @override
  Future<Uint8List> downloadMod(String storagePath) async {
    final bytes = downloads[storagePath];
    if (bytes == null) {
      throw const CloudException(
        'The file is no longer in Storage (it may have been cleaned up '
        'already).',
      );
    }
    return bytes;
  }

  @override
  Future<bool> respondToTransfer({
    required String recipientRowId,
    required bool accept,
  }) async {
    responses.add((recipientRowId: recipientRowId, accept: accept));
    if (answeredElsewhere.contains(recipientRowId)) return false;
    final before = inboxItems.length;
    inboxItems.removeWhere((item) => item.recipientRowId == recipientRowId);
    return inboxItems.length != before;
  }

  @override
  Future<bool> cleanupTransferIfDone({
    required String transferId,
    required String storagePath,
  }) async {
    cleanups.add((transferId: transferId, storagePath: storagePath));
    if (cleanupShouldFail) {
      throw const CloudException('cleanup failed');
    }
    return true;
  }

  // --- Groups ---
  final List<GroupInfo> groups = [];
  GroupDetail? groupDetail;
  int fetchGroupDetailCalls = 0;
  String? fetchGroupsError;
  String? fetchGroupDetailError;
  String? createGroupError;
  String? joinGroupError;
  String? addMemberError;
  final List<String> createdGroupNames = [];
  final List<String> joinedCodes = [];
  final List<String> deletedGroupIds = [];
  String? deleteGroupError;
  final List<({String groupId, String username})> addedMembers = [];
  final List<String> regeneratedGroupIds = [];
  String? regenerateInviteError;
  int _regenSeq = 0;

  @override
  Future<GroupInfo> regenerateInviteCode(String groupId) async {
    regeneratedGroupIds.add(groupId);
    if (regenerateInviteError != null) {
      throw CloudException(regenerateInviteError!);
    }
    final index = groups.indexWhere((group) => group.id == groupId);
    if (index < 0) {
      throw const CloudException(
        'Only the group owner can regenerate the invite code, or the group '
        'was deleted.',
      );
    }
    final old = groups[index];
    final updated = GroupInfo(
      id: old.id,
      name: old.name,
      inviteCode: 'RG${(++_regenSeq).toString().padLeft(3, '0')}',
      createdBy: old.createdBy,
      memberCount: old.memberCount,
      createdAt: old.createdAt,
    );
    groups[index] = updated;
    final detail = groupDetail;
    if (detail != null && detail.group.id == groupId) {
      groupDetail = GroupDetail(
        group: updated,
        members: detail.members,
        transfers: detail.transfers,
      );
    }
    return updated;
  }

  // --- History ---
  final List<TransferHistoryEntry> historyEntries = [];
  int fetchHistoryCalls = 0;
  int clearOldHistoryCalls = 0;
  String? fetchHistoryError;
  String? clearOldHistoryError;

  @override
  Future<List<TransferHistoryEntry>> fetchTransferHistory({
    int limit = 60,
  }) async {
    fetchHistoryCalls++;
    if (fetchHistoryError != null) throw CloudException(fetchHistoryError!);
    return sortHistoryNewestFirst(historyEntries, limit: limit);
  }

  @override
  Future<int> clearOldHistory({Duration maxAge = historyRetention}) async {
    clearOldHistoryCalls++;
    if (clearOldHistoryError != null) {
      throw CloudException(clearOldHistoryError!);
    }
    final eligible = oldHistoryEntries(
      historyEntries,
      DateTime.now(),
      maxAge: maxAge,
    );
    final ids = Set<TransferHistoryEntry>.identity()..addAll(eligible);
    historyEntries.removeWhere(ids.contains);
    return eligible.length;
  }

  // --- LAN sessions ---
  LanSession? lanSession;
  int fetchLanSessionCalls = 0;
  String? fetchLanSessionError;
  int startLanSessionCalls = 0;
  final List<
    ({
      String groupId,
      String address,
      String? note,
      String? mcVersion,
      String? loader,
      List<String> requiredMods,
    })
  >
  startedLanSessions = [];
  String? startLanSessionError;
  final List<String> stoppedLanSessions = [];
  String? stopLanSessionError;
  final Map<String, String> usernames = <String, String>{
    'u-alice': 'alice',
    'u-bob': 'bob',
    'u-carol': 'carol',
    'u-dave': 'dave',
  };
  final List<String> usernameRequests = [];
  final List<void Function(LanSession?)> lanSessionListeners = [];
  int lanSubscribeCalls = 0;
  int lanUnsubscribeCalls = 0;

  @override
  Future<LanSession?> fetchLanSession(String groupId) async {
    fetchLanSessionCalls++;
    if (fetchLanSessionError != null) {
      throw CloudException(fetchLanSessionError!);
    }
    final session = lanSession;
    if (session == null || session.groupId != groupId) return null;
    return session;
  }

  @override
  Future<LanSession> startLanSession({
    required String groupId,
    required String address,
    String? note,
    String? mcVersion,
    String? loader,
    List<String>? requiredMods,
  }) async {
    startLanSessionCalls++;
    final cleanNote = (note == null || note.trim().isEmpty)
        ? null
        : note.trim();
    final cleanMcVersion = normalizeLanMeta(mcVersion);
    final cleanLoader = normalizeLanMeta(loader);
    final cleanMods = sanitizeRequiredMods(requiredMods ?? const <String>[]);
    startedLanSessions.add((
      groupId: groupId,
      address: address.trim(),
      note: cleanNote,
      mcVersion: cleanMcVersion,
      loader: cleanLoader,
      requiredMods: cleanMods,
    ));
    if (startLanSessionError != null) {
      throw CloudException(startLanSessionError!);
    }
    final session = LanSession(
      groupId: groupId,
      hostId: _userId,
      address: address.trim(),
      note: cleanNote,
      isActive: true,
      updatedAt: DateTime.now().toUtc(),
      mcVersion: cleanMcVersion,
      loader: cleanLoader,
      requiredMods: cleanMods,
    );
    lanSession = session;
    emitLanSession(session);
    return session;
  }

  @override
  Future<void> stopLanSession(String groupId) async {
    stoppedLanSessions.add(groupId);
    if (stopLanSessionError != null) {
      throw CloudException(stopLanSessionError!);
    }
    if (lanSession?.groupId == groupId) {
      lanSession = null;
      emitLanSession(null);
    }
  }

  @override
  Future<String> fetchUsername(String userId) async {
    usernameRequests.add(userId);
    return usernames[userId] ?? (userId == _userId ? _username : 'unknown');
  }

  @override
  RealtimeSubscription subscribeToLanSession({
    required String groupId,
    required void Function(LanSession? session) onSession,
  }) {
    lanSubscribeCalls++;
    lanSessionListeners.add(onSession);
    return RealtimeSubscription(() async {
      if (lanSessionListeners.remove(onSession)) lanUnsubscribeCalls++;
    });
  }

  void emitLanSession(LanSession? session) {
    for (final listener in List.of(lanSessionListeners)) {
      listener(session);
    }
  }

  // --- Missing-mod Realtime requests ---
  final List<({String groupId, List<String> missingMods})> lanModRequestsSent =
      [];
  String? sendLanModRequestError;
  final List<void Function(LanModRequest)> lanModRequestListeners = [];
  int lanModRequestSubscribeCalls = 0;
  int lanModRequestUnsubscribeCalls = 0;

  @override
  Future<void> sendLanModRequest({
    required String groupId,
    required List<String> missingMods,
  }) async {
    lanModRequestsSent.add((
      groupId: groupId,
      missingMods: List<String>.of(missingMods),
    ));
    if (sendLanModRequestError != null) {
      throw CloudException(sendLanModRequestError!);
    }
  }

  @override
  RealtimeSubscription subscribeToLanModRequests({
    required String groupId,
    required void Function(LanModRequest request) onRequest,
  }) {
    lanModRequestSubscribeCalls++;
    lanModRequestListeners.add(onRequest);
    return RealtimeSubscription(() async {
      if (lanModRequestListeners.remove(onRequest)) {
        lanModRequestUnsubscribeCalls++;
      }
    });
  }

  void emitLanModRequest(LanModRequest request) {
    for (final listener in List.of(lanModRequestListeners)) {
      listener(request);
    }
  }

  // --- Updates / Realtime ---
  Map<String, String> appConfig = const <String, String>{};
  String? fetchAppConfigError;
  int fetchAppConfigCalls = 0;
  final List<void Function(RecipientRealtimeEvent)> inboxEventListeners = [];
  final List<void Function()> groupsChangeListeners = [];
  final List<void Function()> groupDetailChangeListeners = [];
  int inboxSubscribeCalls = 0;
  int inboxUnsubscribeCalls = 0;
  int groupsSubscribeCalls = 0;
  int groupsUnsubscribeCalls = 0;
  int groupDetailSubscribeCalls = 0;
  int groupDetailUnsubscribeCalls = 0;

  @override
  Future<Map<String, String>> fetchAppConfig() async {
    fetchAppConfigCalls++;
    if (fetchAppConfigError != null) {
      throw CloudException(fetchAppConfigError!);
    }
    return Map<String, String>.of(appConfig);
  }

  List<BoreRelay> configuredBoreRelays = const <BoreRelay>[];
  int fetchConfiguredBoreRelaysCalls = 0;

  @override
  Future<List<BoreRelay>> fetchConfiguredBoreRelays() async {
    fetchConfiguredBoreRelaysCalls++;
    return List<BoreRelay>.of(configuredBoreRelays);
  }

  @override
  RealtimeSubscription subscribeToInbox({
    required void Function(RecipientRealtimeEvent event) onEvent,
  }) {
    inboxSubscribeCalls++;
    inboxEventListeners.add(onEvent);
    return RealtimeSubscription(() async {
      if (inboxEventListeners.remove(onEvent)) inboxUnsubscribeCalls++;
    });
  }

  @override
  RealtimeSubscription subscribeToGroups({required void Function() onChange}) {
    groupsSubscribeCalls++;
    groupsChangeListeners.add(onChange);
    return RealtimeSubscription(() async {
      if (groupsChangeListeners.remove(onChange)) groupsUnsubscribeCalls++;
    });
  }

  @override
  RealtimeSubscription subscribeToGroupDetail({
    required String groupId,
    required void Function() onChange,
  }) {
    groupDetailSubscribeCalls++;
    groupDetailChangeListeners.add(onChange);
    return RealtimeSubscription(() async {
      if (groupDetailChangeListeners.remove(onChange)) {
        groupDetailUnsubscribeCalls++;
      }
    });
  }

  void emitInbox(RecipientRealtimeEvent event) {
    for (final listener in List.of(inboxEventListeners)) {
      listener(event);
    }
  }

  void emitGroupsChange() {
    for (final listener in List.of(groupsChangeListeners)) {
      listener();
    }
  }

  void emitGroupDetailChange() {
    for (final listener in List.of(groupDetailChangeListeners)) {
      listener();
    }
  }

  final List<
    ({
      String fileName,
      Uint8List bytes,
      String loader,
      String mcVersion,
      String? groupId,
      String? recipientUsername,
    })
  >
  sentMods = [];
  String? sendModError;

  /// Optional gate awaited inside [sendMod] so tests can observe batch
  /// progress between uploads.
  Future<void> Function(String fileName)? sendModHook;

  @override
  Future<List<GroupInfo>> fetchMyGroups() async {
    if (fetchGroupsError != null) throw CloudException(fetchGroupsError!);
    return List<GroupInfo>.of(groups);
  }

  @override
  Future<GroupInfo> createGroup(String name) async {
    createdGroupNames.add(name);
    if (createGroupError != null) throw CloudException(createGroupError!);
    final group = GroupInfo(
      id: 'g${groups.length + 10}',
      name: name.trim(),
      inviteCode: 'NEW42',
      createdBy: _userId,
      memberCount: 1,
    );
    groups.insert(0, group);
    return group;
  }

  @override
  Future<GroupInfo> joinGroupByCode(String rawCode) async {
    joinedCodes.add(rawCode);
    if (joinGroupError != null) throw CloudException(joinGroupError!);
    final group = GroupInfo(
      id: 'g-joined',
      name: 'Joined Group',
      inviteCode: normalizeInviteCode(rawCode),
      createdBy: 'u-bob',
      memberCount: 2,
    );
    groups.insert(0, group);
    return group;
  }

  @override
  Future<GroupDetail> fetchGroupDetail(String groupId) async {
    fetchGroupDetailCalls++;
    if (fetchGroupDetailError != null) {
      throw CloudException(fetchGroupDetailError!);
    }
    final detail = groupDetail;
    if (detail != null && detail.group.id == groupId) return detail;
    throw const CloudException('Group not found. It may have been deleted.');
  }

  @override
  Future<String> addMemberByUsername(String groupId, String rawUsername) async {
    final name = normalizeUsername(rawUsername);
    addedMembers.add((groupId: groupId, username: name));
    if (addMemberError != null) throw CloudException(addMemberError!);
    return name;
  }

  @override
  Future<void> deleteGroup(String groupId) async {
    if (deleteGroupError != null) throw CloudException(deleteGroupError!);
    deletedGroupIds.add(groupId);
    groups.removeWhere((group) => group.id == groupId);
    if (groupDetail?.group.id == groupId) groupDetail = null;
  }

  @override
  Future<SendModResult> sendMod({
    required String fileName,
    required Uint8List bytes,
    required String loader,
    required String mcVersion,
    String? groupId,
    String? recipientUsername,
  }) async {
    sentMods.add((
      fileName: fileName,
      bytes: bytes,
      loader: loader,
      mcVersion: mcVersion,
      groupId: groupId,
      recipientUsername: recipientUsername,
    ));
    final hook = sendModHook;
    if (hook != null) await hook(fileName);
    if (sendModError != null) throw CloudException(sendModError!);
    if (groupId != null) {
      final group = groups.firstWhere(
        (g) => g.id == groupId,
        orElse: () => const GroupInfo(
          id: 'g',
          name: 'Group',
          inviteCode: 'ABCDE',
          createdBy: 'u',
        ),
      );
      return SendModResult(
        transferId: 't-new',
        fileName: fileName,
        recipientUsernames: const <String>['bob', 'carol'],
        groupName: group.name,
      );
    }
    return SendModResult(
      transferId: 't-new',
      fileName: fileName,
      recipientUsernames: <String>[normalizeUsername(recipientUsername ?? '')],
    );
  }
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

Future<ProfileStore> _storeWith(List<ModProfile> profiles) async {
  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.empty();
  final store = ProfileStore(preferences: SharedPreferencesAsync());
  await store.load();
  for (final profile in profiles) {
    await store.add(profile);
  }
  return store;
}

Future<IgnoredModsStore> _ignoredStoreWith(List<String> names) async {
  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.empty();
  final store = IgnoredModsStore(preferences: SharedPreferencesAsync());
  await store.load();
  for (final name in names) {
    await store.add(name);
  }
  return store;
}

ModProfile _profile({
  required String id,
  String? name,
  String loader = 'Forge',
  String mcVersion = '1.20.1',
  required String folder,
}) {
  return ModProfile(
    id: id,
    name: name ?? '$loader $mcVersion',
    loader: loader,
    mcVersion: mcVersion,
    folderUriOrPath: folder,
  );
}

Directory _tempDir([String prefix = 'mods']) {
  final dir = Directory.systemTemp.createTempSync('modsync_test_${prefix}_');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

InboxItem _inboxItem({
  String recipientRowId = 'r1',
  String transferId = 't1',
  String fileName = 'cool_mod.jar',
  String loader = 'Forge',
  String mcVersion = '1.20.1',
  String senderUsername = 'bob',
  String senderId = 'u-bob',
  String? storagePath,
  int? fileSize = 2048,
}) {
  return InboxItem(
    recipientRowId: recipientRowId,
    transferId: transferId,
    senderId: senderId,
    senderUsername: senderUsername,
    fileName: fileName,
    fileSize: fileSize,
    loader: loader,
    mcVersion: mcVersion,
    storagePath: storagePath ?? '$transferId/$fileName',
    createdAt: DateTime(2026, 12, 29, 10, 30),
  );
}

const ModProfile _groupOwnerProfile = ModProfile(
  id: 'local-1',
  name: 'Main Forge',
  loader: 'Forge',
  mcVersion: '1.20.1',
  folderUriOrPath: r'C:\Mods\MainForge',
);

UpdateService _updateServiceFor(
  AppRuntimeInfo info, {
  List<({Uri url, LaunchMode mode})>? opened,
  bool openResult = true,
}) {
  return UpdateService(
    loadRuntimeInfo: () async => info,
    openUrl: (url, mode) async {
      opened?.add((url: url, mode: mode));
      return openResult;
    },
  );
}

/// Minimal [Process] stand-in for tests that only need the detached launch
/// call to succeed (the updater service never touches the returned process).
class _NoopProcess implements Process {
  @override
  int get pid => 1;

  @override
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  Future<int> get exitCode => Future<int>.value(0);

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
}

Future<void> _pumpApp(
  WidgetTester tester, {
  required FakeCloudService cloud,
  required ProfileStore store,
  FolderPicker? pickFolder,
  UpdateService? updateService,
  WindowsUpdaterService? windowsUpdater,
  void Function(int code)? exitApp,
  int initialTab = 0,
  Size size = const Size(1200, 2600),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ModSyncApp(
      cloud: cloud,
      profiles: store,
      pickFolder: pickFolder,
      updateService: updateService,
      windowsUpdater: windowsUpdater,
      exitApp: exitApp,
      initialTab: initialTab,
    ),
  );
  await tester.pumpAndSettle();
}

/// Lets real `dart:io` work (folder access check, writing the installed .jar)
/// finish outside the fake-async test clock, then settles the UI.
Future<void> _settleIo(WidgetTester tester) async {
  // Real dart:io file access/save runs outside the fake-async clock. Wait at
  // least ~0.4s of real time so the install, save and cleanup all complete
  // (busy buttons are disabled while working, without an animating spinner).
  bool stillBusy() {
    if (find.byType(CircularProgressIndicator).evaluate().isNotEmpty) {
      return true;
    }
    // The Accept workflow keeps its card busy while the 3-way conflict dialog
    // waits for the user, so stop settling once that dialog is on screen.
    if (find
        .byKey(const ValueKey('overwrite-conflict-dialog'))
        .evaluate()
        .isNotEmpty) {
      return false;
    }
    for (final label in <String>[
      'Working...',
      'Accepting...',
      'Rejecting...',
      'Uploading...',
      'Reading profile...',
    ]) {
      if (find.text(label).evaluate().isNotEmpty) return true;
    }
    return false;
  }

  for (var i = 0; i < 300; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    if (!stillBusy() && i >= 19) {
      break;
    }
  }
  await tester.pumpAndSettle();
}

/// Pumps a standalone [GroupDetailScreen] inside a MaterialApp.
Future<void> _pumpGroupDetail(
  WidgetTester tester, {
  required FakeCloudService cloud,
  String groupId = 'g1',
  ProfileStore? profiles,
  IgnoredModsStore? ignoredMods,
  LanTunnelService? tunnelService,
  BoreRelayStore? boreRelayStore,
  RelayProbe? relayProbe,
  Future<String?> Function()? detectZeroTierIp,
  Future<bool> Function(int port)? testLanPort,
  LanDefaultsStore? lanDefaultsStore,
  ExternalUrlOpener? openUrl,
  Future<void> Function(String groupId, {SendModPrefill? prefill})? onSendMod,
  bool settle = true,
}) async {
  tester.view.physicalSize = const Size(1100, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: modSyncLightTheme(),
      home: GroupDetailScreen(
        key: UniqueKey(),
        cloud: cloud,
        groupId: groupId,
        profiles: profiles,
        ignoredMods: ignoredMods,
        onSendMod: onSendMod ?? (_, {prefill}) async {},
        tunnelService: tunnelService,
        boreRelayStore: boreRelayStore,
        detectZeroTierIp: detectZeroTierIp ?? () async => null,
        testLanPort: testLanPort,
        openUrl: openUrl,
        lanDefaultsStore: lanDefaultsStore,
        relayProbe:
            relayProbe ??
            (relay) async => RelayProbeResult(
              relay: relay,
              isReachable: true,
              latencyMs: 42,
            ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Test double for the pure-Dart bore client used by LAN widget tests.
class _FakeLanBoreClient extends BoreClient {
  _FakeLanBoreClient({
    required super.localPort,
    this.addressToReturn = 'bore.pub:34812',
  });

  final String addressToReturn;
  int startCalls = 0;
  int stopCalls = 0;
  void Function(String reason)? unexpectedCallback;

  @override
  Future<String> start({
    void Function(String reason)? onUnexpectedDisconnect,
  }) async {
    startCalls++;
    unexpectedCallback = onUnexpectedDisconnect;
    return addressToReturn;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  void triggerDisconnect(String reason) {
    unexpectedCallback?.call(reason);
  }
}

/// Lets the current snackbar time out so the next one is not confused with it.
Future<void> _finishSnackBar(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 7));
  await tester.pumpAndSettle();
}

/// Advances fake time past the Realtime debounce timers and settles the UI.
Future<void> _pumpRealtime(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pumpAndSettle();
}

/// Pumps a standalone [SendModForm] inside a MaterialApp/Scaffold.
Future<void> _pumpSendForm(
  WidgetTester tester, {
  required FakeCloudService cloud,
  ProfileStore? profiles,
  String? initialGroupId,
  SendModPrefill? prefill,
  Future<({String name, Uint8List bytes})?> Function()? pickFileOverride,
  Future<List<({String name, Uint8List bytes})>?> Function()? pickFilesOverride,
  bool settle = true,
}) async {
  tester.view.physicalSize = const Size(1000, 3600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: modSyncLightTheme(),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: SendModForm(
            cloud: cloud,
            profiles: profiles,
            initialGroupId: initialGroupId,
            prefill: prefill,
            pickFileOverride: pickFileOverride,
            pickFilesOverride: pickFilesOverride,
          ),
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Iterable<Badge> _visibleBadges(WidgetTester tester) {
  return tester
      .widgetList<Badge>(find.byType(Badge))
      .where((badge) => badge.isLabelVisible);
}

void main() {
  group('Authentication', () {
    testWidgets('signed-out users see AuthScreen; validation and errors show', (
      tester,
    ) async {
      final cloud = FakeCloudService(signedIn: false);
      final store = await _storeWith(const <ModProfile>[]);
      await _pumpApp(tester, cloud: cloud, store: store);

      // No invitation field while signing in.
      expect(find.text('Sign In'), findsWidgets);
      expect(find.byKey(const ValueKey('auth-invite')), findsNothing);

      // Empty submit shows field validation.
      await tester.tap(find.byKey(const ValueKey('auth-submit')));
      await tester.pumpAndSettle();
      expect(find.text('Enter a name.'), findsOneWidget);
      expect(find.text('Enter your 4-digit PIN.'), findsOneWidget);
      expect(cloud.signInCalls, isEmpty);

      // Short PIN, then a server-side rejection.
      await tester.enterText(find.byKey(const ValueKey('auth-name')), 'Alice');
      await tester.enterText(find.byKey(const ValueKey('auth-pin')), '12');
      await tester.tap(find.byKey(const ValueKey('auth-submit')));
      await tester.pumpAndSettle();
      expect(find.text('The PIN must be exactly 4 digits.'), findsOneWidget);
      expect(cloud.signInCalls, isEmpty);

      cloud.signInError = 'Invalid name or PIN.';
      await tester.enterText(find.byKey(const ValueKey('auth-pin')), '1234');
      await tester.tap(find.byKey(const ValueKey('auth-submit')));
      await tester.pumpAndSettle();
      expect(cloud.signInCalls.single, {'username': 'Alice', 'pin': '1234'});
      expect(find.text('Invalid name or PIN.'), findsOneWidget);

      // Successful sign in enters the home shell.
      cloud.signInError = null;
      await tester.tap(find.byKey(const ValueKey('auth-submit')));
      await tester.pumpAndSettle();
      expect(find.text('@alice'), findsOneWidget);
      expect(find.text('Sign Out'), findsOneWidget);
      expect(find.byKey(const ValueKey('mobile-nav')), findsOneWidget);
      expect(find.text('Profiles'), findsWidgets);
    });

    testWidgets('sign up requires the server invite code', (tester) async {
      final cloud = FakeCloudService(signedIn: false);
      final store = await _storeWith(const <ModProfile>[]);
      await _pumpApp(tester, cloud: cloud, store: store);

      await tester.tap(find.text('Sign Up'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('auth-invite')), findsOneWidget);
      expect(find.text('Create Account'), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('auth-name')), 'Bob');
      await tester.enterText(find.byKey(const ValueKey('auth-pin')), '4321');
      await tester.tap(find.byKey(const ValueKey('auth-submit')));
      await tester.pumpAndSettle();
      expect(find.text('Enter the server invite code.'), findsOneWidget);
      expect(cloud.signUpCalls, isEmpty);

      cloud.signUpError = 'Invalid invite code.';
      await tester.enterText(
        find.byKey(const ValueKey('auth-invite')),
        'WRONG',
      );
      await tester.tap(find.byKey(const ValueKey('auth-submit')));
      await tester.pumpAndSettle();
      expect(cloud.signUpCalls.single, {
        'username': 'Bob',
        'pin': '4321',
        'inviteCode': 'WRONG',
      });
      expect(find.text('Invalid invite code.'), findsOneWidget);

      cloud.signUpError = null;
      await tester.enterText(
        find.byKey(const ValueKey('auth-invite')),
        'MODSYNC',
      );
      await tester.tap(find.byKey(const ValueKey('auth-submit')));
      await tester.pumpAndSettle();
      expect(cloud.signUpCalls.last['inviteCode'], 'MODSYNC');
      expect(find.text('@bob'), findsOneWidget);
    });

    testWidgets('Sign Out returns to AuthScreen', (tester) async {
      final cloud = FakeCloudService();
      final store = await _storeWith(const <ModProfile>[_groupOwnerProfile]);
      await _pumpApp(tester, cloud: cloud, store: store);

      expect(find.text('@alice'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('sign-out')));
      await tester.pumpAndSettle();
      expect(cloud.signOutCalls, 1);
      expect(find.byKey(const ValueKey('auth-submit')), findsOneWidget);
      expect(find.text('@alice'), findsNothing);
    });
  });

  group('Mobile shell + Inbox', () {
    testWidgets(
      'bottom navigation has 3 tabs and the Inbox tab shows a badge',
      (tester) async {
        final cloud = FakeCloudService();
        cloud.inboxItems.add(_inboxItem());
        final store = await _storeWith(const <ModProfile>[_groupOwnerProfile]);
        await _pumpApp(tester, cloud: cloud, store: store);

        final navBar = tester.widget<NavigationBar>(
          find.byKey(const ValueKey('mobile-nav')),
        );
        expect(
          navBar.destinations
              .cast<NavigationDestination>()
              .map((d) => d.label)
              .toList(),
          ['Profiles', 'Inbox', 'Groups'],
        );
        expect(navBar.selectedIndex, 0);
        expect(_visibleBadges(tester), isNotEmpty);
        expect(
          find.descendant(of: find.byType(Badge), matching: find.text('1')),
          findsWidgets,
        );
      },
    );

    testWidgets('Accept installs into the single matching profile', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      final bytes = Uint8List.fromList(<int>[1, 2, 3, 4, 5]);
      cloud.inboxItems.add(_inboxItem());
      cloud.downloads['t1/cool_mod.jar'] = bytes;
      final matchingDir = _tempDir('matching');
      final otherDir = _tempDir('other');
      final store = await _storeWith(<ModProfile>[
        _profile(id: 'p1', name: 'Forge Main', folder: matchingDir.path),
        _profile(
          id: 'p2',
          name: 'Fabric Main',
          loader: 'Fabric',
          folder: otherDir.path,
        ),
      ]);

      await _pumpApp(tester, cloud: cloud, store: store);
      await tester.tap(find.text('Inbox'));
      await tester.pumpAndSettle();

      expect(find.text('cool_mod.jar'), findsOneWidget);
      expect(find.text('From @bob'), findsOneWidget);
      expect(find.text('Minecraft 1.20.1'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('inbox-accept-r1')));
      await _settleIo(tester);

      // The file landed in the matching profile's folder with the exact bytes.
      final saved = File(
        '${matchingDir.path}${Platform.pathSeparator}cool_mod.jar',
      );
      expect(saved.existsSync(), isTrue);
      expect(saved.readAsBytesSync(), bytes);
      expect(
        File(
          '${otherDir.path}${Platform.pathSeparator}cool_mod.jar',
        ).existsSync(),
        isFalse,
      );

      // The recipient row was accepted and the auto-cleanup ran.
      expect(cloud.responses, [(recipientRowId: 'r1', accept: true)]);
      expect(cloud.cleanups, [
        (transferId: 't1', storagePath: 't1/cool_mod.jar'),
      ]);
      expect(
        find.textContaining('Installed "cool_mod.jar" into "Forge Main".'),
        findsOneWidget,
      );
      expect(cloud.responses.single.accept, isTrue);

      // The list refreshed: item is gone and the badge is hidden.
      expect(find.text('cool_mod.jar'), findsNothing);
      expect(find.textContaining('No pending mods.'), findsWidgets);
      expect(_visibleBadges(tester), isEmpty);
    });

    testWidgets('Accept with 0 matching profiles offers Create & Install', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      final bytes = Uint8List.fromList(<int>[9, 8, 7]);
      cloud.inboxItems.add(_inboxItem());
      cloud.downloads['t1/cool_mod.jar'] = bytes;
      final store = await _storeWith(const <ModProfile>[]);
      final pickedDir = _tempDir('picked');
      var pickerCalls = 0;

      await _pumpApp(
        tester,
        cloud: cloud,
        store: store,
        initialTab: 1,
        pickFolder: () async {
          pickerCalls++;
          return pickedDir.path;
        },
      );

      // Cancel first: nothing is created or installed.
      await tester.tap(find.byKey(const ValueKey('inbox-accept-r1')));
      await tester.pumpAndSettle();
      expect(find.text('No profile for Forge 1.20.1'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(store.profiles, isEmpty);
      expect(pickerCalls, 0);
      expect(cloud.responses, isEmpty);
      expect(find.text('cool_mod.jar'), findsOneWidget);

      // Now confirm "Create & Install".
      await tester.tap(find.byKey(const ValueKey('inbox-accept-r1')));
      await tester.pumpAndSettle();
      expect(find.text('Create & Install'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('inbox-create-install')));
      await _settleIo(tester);

      expect(pickerCalls, 1);
      expect(store.profiles, hasLength(1));
      final created = store.profiles.single;
      expect(created.name, 'Forge 1.20.1');
      expect(created.loader, 'Forge');
      expect(created.mcVersion, '1.20.1');
      expect(created.folderUriOrPath, pickedDir.path);

      final saved = File(
        '${pickedDir.path}${Platform.pathSeparator}cool_mod.jar',
      );
      expect(saved.existsSync(), isTrue);
      expect(saved.readAsBytesSync(), bytes);
      expect(cloud.responses.single.accept, isTrue);
      expect(cloud.cleanups.single.transferId, 't1');
      expect(find.textContaining('Installed "cool_mod.jar"'), findsOneWidget);
      expect(find.text('cool_mod.jar'), findsNothing);
      expect(find.textContaining('No pending mods.'), findsWidgets);
    });

    testWidgets('Accept with several matching profiles lets the user pick', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      final bytes = Uint8List.fromList(<int>[4, 4, 4, 4]);
      cloud.inboxItems.add(_inboxItem());
      cloud.downloads['t1/cool_mod.jar'] = bytes;
      final firstDir = _tempDir('first');
      final secondDir = _tempDir('second');
      final store = await _storeWith(<ModProfile>[
        _profile(id: 'p1', name: 'Forge A', folder: firstDir.path),
        _profile(id: 'p2', name: 'Forge B', folder: secondDir.path),
      ]);

      await _pumpApp(tester, cloud: cloud, store: store, initialTab: 1);
      await tester.tap(find.byKey(const ValueKey('inbox-accept-r1')));
      await tester.pumpAndSettle();

      expect(find.text('Choose a profile'), findsOneWidget);
      expect(
        find.textContaining('2 profiles match Forge 1.20.1'),
        findsOneWidget,
      );
      expect(find.text('Forge A'), findsOneWidget);
      expect(find.text('Forge B'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('pick-profile-p2')));
      await _settleIo(tester);

      final saved = File(
        '${secondDir.path}${Platform.pathSeparator}cool_mod.jar',
      );
      expect(saved.existsSync(), isTrue);
      expect(saved.readAsBytesSync(), bytes);
      expect(
        File(
          '${firstDir.path}${Platform.pathSeparator}cool_mod.jar',
        ).existsSync(),
        isFalse,
      );
      expect(cloud.responses.single.accept, isTrue);
      expect(store.profiles, hasLength(2));
      expect(
        find.textContaining('Installed "cool_mod.jar" into "Forge B".'),
        findsOneWidget,
      );
    });

    testWidgets('Reject answers the transfer and reports cleanup warnings', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      cloud.inboxItems.addAll(<InboxItem>[
        _inboxItem(),
        _inboxItem(
          recipientRowId: 'r2',
          transferId: 't2',
          fileName: 'other.jar',
        ),
      ]);
      final store = await _storeWith(const <ModProfile>[]);

      await _pumpApp(tester, cloud: cloud, store: store, initialTab: 1);
      expect(find.text('2 pending mods'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('inbox-reject-r1')));
      await tester.pumpAndSettle();
      expect(cloud.responses.single, (recipientRowId: 'r1', accept: false));
      expect(cloud.cleanups.single, (
        transferId: 't1',
        storagePath: 't1/cool_mod.jar',
      ));
      expect(find.text('Rejected "cool_mod.jar".'), findsOneWidget);
      expect(find.text('cool_mod.jar'), findsNothing);
      expect(find.text('other.jar'), findsOneWidget);
      await _finishSnackBar(tester);

      // A failed server cleanup must not fail the reject itself.
      cloud.cleanupShouldFail = true;
      await tester.tap(find.byKey(const ValueKey('inbox-reject-r2')));
      await tester.pumpAndSettle();
      expect(cloud.responses.last, (recipientRowId: 'r2', accept: false));
      expect(
        find.textContaining('Rejected "other.jar". Server file cleanup failed'),
        findsOneWidget,
      );
      expect(find.textContaining('No pending mods.'), findsWidgets);
    });

    testWidgets('Inbox load errors are shown with a retry button', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      cloud.fetchInboxError = 'Database permission denied: run schema.';
      final store = await _storeWith(const <ModProfile>[]);

      await _pumpApp(tester, cloud: cloud, store: store, initialTab: 1);
      expect(find.textContaining('Database permission denied'), findsWidgets);
      cloud.fetchInboxError = null;
      cloud.inboxItems.add(_inboxItem());
      await tester.tap(find.widgetWithText(FilledButton, 'Try Again'));
      await tester.pumpAndSettle();
      expect(find.text('cool_mod.jar'), findsOneWidget);
    });
  });

  group('Groups', () {
    testWidgets('create group, join by code, and show errors inline', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      cloud.groups.add(
        const GroupInfo(
          id: 'g1',
          name: 'Survival Crew',
          inviteCode: 'AB2CD',
          createdBy: 'u-alice',
          memberCount: 2,
        ),
      );
      final store = await _storeWith(const <ModProfile>[]);
      await _pumpApp(tester, cloud: cloud, store: store, initialTab: 2);

      expect(find.text('Survival Crew'), findsOneWidget);
      expect(find.text('Owner'), findsOneWidget);
      expect(find.text('2 members'), findsOneWidget);
      expect(find.text('Code AB2CD'), findsOneWidget);

      // --- New Group ---
      await tester.tap(find.byKey(const ValueKey('new-group')));
      await tester.pumpAndSettle();
      expect(find.text('New Group'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('new-group-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('Enter a group name.'), findsOneWidget);
      expect(cloud.createdGroupNames, isEmpty);

      await tester.enterText(
        find.byKey(const ValueKey('new-group-name')),
        'Builders',
      );
      await tester.tap(find.byKey(const ValueKey('new-group-confirm')));
      await tester.pumpAndSettle();
      expect(cloud.createdGroupNames, ['Builders']);
      expect(
        find.textContaining('Group "Builders" created. Invite code: NEW42'),
        findsOneWidget,
      );
      expect(find.text('Builders'), findsOneWidget);
      expect(find.text('Code NEW42'), findsOneWidget);
      await _finishSnackBar(tester);

      // --- Join with Code ---
      await tester.tap(find.byKey(const ValueKey('join-group')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('join-group-code')),
        'xy',
      );
      await tester.tap(find.byKey(const ValueKey('join-group-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('Invite codes are 5 characters long.'), findsOneWidget);
      expect(cloud.joinedCodes, isEmpty);

      await tester.enterText(
        find.byKey(const ValueKey('join-group-code')),
        'xy7pq',
      );
      await tester.tap(find.byKey(const ValueKey('join-group-confirm')));
      await tester.pumpAndSettle();
      expect(cloud.joinedCodes, ['xy7pq']);
      expect(find.text('Joined "Joined Group".'), findsOneWidget);
      expect(find.text('Joined Group'), findsOneWidget);
      expect(find.text('Code XY7PQ'), findsOneWidget);
      await _finishSnackBar(tester);

      // Unknown codes keep the dialog open with the error inline.
      cloud.joinGroupError = 'No group found with invite code ZZZZZ.';
      await tester.tap(find.byKey(const ValueKey('join-group')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('join-group-code')),
        'ZZZZZ',
      );
      await tester.tap(find.byKey(const ValueKey('join-group-confirm')));
      await tester.pumpAndSettle();
      expect(
        find.text('No group found with invite code ZZZZZ.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('join-group-confirm')), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
    });

    testWidgets(
      'group detail shows members, statuses, Add Member and Send Mod dialog',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = GroupDetail(
          group: const GroupInfo(
            id: 'g1',
            name: 'Survival Crew',
            inviteCode: 'AB2CD',
            createdBy: 'u-alice',
            memberCount: 3,
          ),
          members: const <GroupMember>[
            GroupMember(id: 'u-alice', username: 'alice'),
            GroupMember(id: 'u-bob', username: 'bob'),
            GroupMember(id: 'u-carol', username: 'carol'),
          ],
          transfers: <GroupTransfer>[
            GroupTransfer(
              id: 't1',
              senderId: 'u-alice',
              senderUsername: 'alice',
              fileName: 'jei.jar',
              fileSize: 2048,
              loader: 'Forge',
              mcVersion: '1.20.1',
              storagePath: 't1/jei.jar',
              storageDeleted: false,
              createdAt: DateTime(2026, 12, 29, 10, 30),
              recipients: const <RecipientStatusRow>[
                RecipientStatusRow(
                  userId: 'u-bob',
                  username: 'bob',
                  status: RecipientStatus.accepted,
                ),
                RecipientStatusRow(
                  userId: 'u-carol',
                  username: 'carol',
                  status: RecipientStatus.rejected,
                ),
              ],
            ),
            GroupTransfer(
              id: 't2',
              senderId: 'u-bob',
              senderUsername: 'bob',
              fileName: 'sodium.jar',
              fileSize: 1024,
              loader: 'Fabric',
              mcVersion: '1.20.1',
              storagePath: 't2/sodium.jar',
              storageDeleted: true,
              createdAt: DateTime(2026, 12, 28, 9, 15),
              recipients: const <RecipientStatusRow>[
                RecipientStatusRow(
                  userId: 'u-alice',
                  username: 'alice',
                  status: RecipientStatus.pending,
                ),
              ],
            ),
          ],
        );
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        final store = await _storeWith(const <ModProfile>[]);
        await _pumpApp(tester, cloud: cloud, store: store, initialTab: 2);

        await tester.tap(find.byKey(const ValueKey('group-g1')));
        await tester.pumpAndSettle();

        // Header + invite code + members.
        expect(find.text('INVITE CODE'), findsOneWidget);
        expect(find.text('AB2CD'), findsOneWidget);
        expect(find.text('@alice (you)'), findsNWidgets(2));
        expect(find.text('@bob'), findsNWidgets(2));
        expect(find.text('@carol'), findsNWidgets(2));
        expect(find.text('MEMBERS (3)'), findsOneWidget);
        expect(find.text('Owner'), findsNWidgets(2));

        // Transfers with per-member statuses.
        expect(find.text('SENT MODS (2)'), findsOneWidget);
        expect(find.text('jei.jar'), findsOneWidget);
        expect(find.text('sodium.jar'), findsOneWidget);
        expect(find.text('Accepted'), findsOneWidget);
        expect(find.text('Rejected'), findsOneWidget);
        expect(find.text('Pending'), findsOneWidget);
        expect(find.text('File on server'), findsOneWidget);
        expect(find.text('File removed from server'), findsOneWidget);
        expect(
          find.text('by @alice · 2026-12-29 10:30 · 2.0 KB'),
          findsOneWidget,
        );
        expect(find.text('Minecraft 1.20.1'), findsNWidgets(2));
        expect(find.text('Forge'), findsOneWidget);
        expect(find.text('Fabric'), findsOneWidget);

        // Copy the invite code.
        String? copied;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await tester.tap(find.byKey(const ValueKey('copy-invite-code')));
        await tester.pumpAndSettle();
        expect(copied, 'AB2CD');
        expect(find.text('Invite code AB2CD copied.'), findsOneWidget);
        await _finishSnackBar(tester);

        // --- Add Member ---
        final callsBefore = cloud.fetchGroupDetailCalls;
        await tester.tap(find.byKey(const ValueKey('group-add-member')));
        await tester.pumpAndSettle();
        expect(find.text('Add Member'), findsWidgets);
        await tester.enterText(
          find.byKey(const ValueKey('add-member-field')),
          'dave',
        );
        await tester.tap(find.byKey(const ValueKey('add-member-confirm')));
        await tester.pumpAndSettle();
        expect(cloud.addedMembers, [(groupId: 'g1', username: 'dave')]);
        expect(find.text('@dave added to the group.'), findsOneWidget);
        expect(cloud.fetchGroupDetailCalls, callsBefore + 1);
        await _finishSnackBar(tester);

        // Errors stay inline in the dialog.
        cloud.addMemberError = 'No ModSync user found with @ghost.';
        await tester.tap(find.byKey(const ValueKey('group-add-member')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('add-member-field')),
          'ghost',
        );
        await tester.tap(find.byKey(const ValueKey('add-member-confirm')));
        await tester.pumpAndSettle();
        expect(find.text('No ModSync user found with @ghost.'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('add-member-confirm')),
          findsOneWidget,
        );
        await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
        await tester.pumpAndSettle();

        // --- Send Mod opens the dialog with this group pre-selected ---
        await tester.tap(find.byKey(const ValueKey('group-send-mod')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('send-submit')), findsOneWidget);
        expect(find.text('Drag & drop a .jar file here'), findsNothing);
        expect(find.text('Survival Crew (3 members)'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('send-dialog-close')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('send-submit')), findsNothing);
        expect(find.text('Survival Crew'), findsNWidgets(2));
      },
    );
  });

  group('Desktop layout', () {
    testWidgets(
      'Windows uses a 4-item rail and group Send Mod opens the Send Mod tab',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          final cloud = FakeCloudService();
          final detail = GroupDetail(
            group: const GroupInfo(
              id: 'g1',
              name: 'Survival Crew',
              inviteCode: 'AB2CD',
              createdBy: 'u-alice',
              memberCount: 2,
            ),
            members: const <GroupMember>[
              GroupMember(id: 'u-alice', username: 'alice'),
              GroupMember(id: 'u-bob', username: 'bob'),
            ],
            transfers: const <GroupTransfer>[],
          );
          cloud.groups.add(detail.group);
          cloud.groupDetail = detail;
          final store = await _storeWith(const <ModProfile>[
            _groupOwnerProfile,
          ]);

          await _pumpApp(
            tester,
            cloud: cloud,
            store: store,
            size: const Size(1440, 1000),
          );

          expect(find.byKey(const ValueKey('mobile-nav')), findsNothing);
          final railFinder = find.byKey(const ValueKey('desktop-rail'));
          expect(railFinder, findsOneWidget);
          final rail = tester.widget<NavigationRail>(railFinder);
          expect(rail.destinations, hasLength(4));
          expect(rail.selectedIndex, 0);
          expect(find.text('Sign Out'), findsOneWidget);
          expect(find.text('@alice'), findsOneWidget);

          // Profiles tab content is shown on the rail.
          expect(find.text('Main Forge'), findsOneWidget);

          // Groups -> open group -> Send Mod switches to the Send Mod tab.
          await tester.tap(find.text('Groups').first);
          await tester.pumpAndSettle();
          expect(find.text('Survival Crew'), findsOneWidget);

          await tester.tap(find.byKey(const ValueKey('group-g1')));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('group-send-mod')), findsOneWidget);

          await tester.tap(find.byKey(const ValueKey('group-send-mod')));
          await tester.pumpAndSettle();

          final railAfter = tester.widget<NavigationRail>(railFinder);
          expect(railAfter.selectedIndex, 3);
          expect(find.text('Drag & drop a .jar file here'), findsOneWidget);
          // The form loaded the groups and pre-selected the group we came from.
          expect(find.text('Survival Crew (2 members)'), findsOneWidget);
          expect(find.byKey(const ValueKey('group-send-mod')), findsNothing);
        } finally {
          // Must be reset inside the test body: the framework checks debug
          // variables before tear-downs run.
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });

  group('Send Mod form', () {
    testWidgets('validates files, sends to a group and to a username', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      cloud.groups.add(
        const GroupInfo(
          id: 'g1',
          name: 'Survival Crew',
          inviteCode: 'AB2CD',
          createdBy: 'u-alice',
          memberCount: 3,
        ),
      );
      ({String name, Uint8List bytes})? nextPick;
      var pickCalls = 0;

      tester.view.physicalSize = const Size(1000, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: modSyncLightTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: SendModForm(
                cloud: cloud,
                initialGroupId: 'g1',
                pickFileOverride: () async {
                  pickCalls++;
                  return nextPick;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Group is pre-selected and listed in the dropdown.
      expect(find.text('Survival Crew (3 members)'), findsOneWidget);

      // Nothing chosen yet.
      await tester.tap(find.byKey(const ValueKey('send-submit')));
      await tester.pumpAndSettle();
      expect(find.text('Choose or drop a .jar file first.'), findsOneWidget);
      expect(cloud.sentMods, isEmpty);

      // Wrong extension is rejected.
      nextPick = (name: 'notes.txt', bytes: Uint8List.fromList(<int>[1, 2]));
      await tester.tap(find.byKey(const ValueKey('send-pick-file')));
      await tester.pumpAndSettle();
      expect(
        find.text('Only .jar files can be sent ("notes.txt" was not added).'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('send-remove-file')), findsNothing);

      // Files over 50 MB are rejected before any upload.
      nextPick = (
        name: 'huge.jar',
        bytes: Uint8List(AppConfig.maxModFileBytes + 1),
      );
      await tester.tap(find.byKey(const ValueKey('send-pick-file')));
      await tester.pumpAndSettle();
      expect(find.textContaining('The limit is 50 MB'), findsOneWidget);
      expect(find.byKey(const ValueKey('send-remove-file')), findsNothing);
      expect(cloud.sentMods, isEmpty);

      // Empty files are rejected.
      nextPick = (name: 'empty.jar', bytes: Uint8List(0));
      await tester.tap(find.byKey(const ValueKey('send-pick-file')));
      await tester.pumpAndSettle();
      expect(find.text('"empty.jar" is empty (0 bytes).'), findsOneWidget);

      // A valid file is selected and shown.
      final groupBytes = Uint8List.fromList(<int>[10, 20, 30, 40]);
      nextPick = (name: r'C:\downloads\cool_mod.jar', bytes: groupBytes);
      await tester.tap(find.byKey(const ValueKey('send-pick-file')));
      await tester.pumpAndSettle();
      expect(pickCalls, 4);
      expect(find.text('cool_mod.jar'), findsOneWidget);
      expect(find.byKey(const ValueKey('send-remove-file')), findsOneWidget);

      // Loader + Minecraft version are required.
      await tester.tap(find.byKey(const ValueKey('send-submit')));
      await tester.pumpAndSettle();
      expect(find.text('Select the mod loader.'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('send-loader')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fabric').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('send-submit')));
      await tester.pumpAndSettle();
      expect(find.text('Enter the Minecraft version.'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('send-mc-version')),
        '1.20.1',
      );
      await tester.tap(find.byKey(const ValueKey('send-submit')));
      await tester.pumpAndSettle();

      expect(cloud.sentMods, hasLength(1));
      final groupSend = cloud.sentMods.single;
      expect(groupSend.fileName, 'cool_mod.jar');
      expect(groupSend.bytes, groupBytes);
      expect(groupSend.loader, 'Fabric');
      expect(groupSend.mcVersion, '1.20.1');
      expect(groupSend.groupId, 'g1');
      expect(groupSend.recipientUsername, isNull);
      expect(find.text('Sent "cool_mod.jar" to @bob, @carol.'), findsOneWidget);
      // The file selection is cleared after a successful send.
      expect(find.byKey(const ValueKey('send-remove-file')), findsNothing);
      await _finishSnackBar(tester);

      // --- Send to a single username (with a server error first) ---
      await tester.tap(find.text('Username'));
      await tester.pumpAndSettle();
      final userBytes = Uint8List.fromList(<int>[7, 7, 7]);
      nextPick = (name: 'friend_mod.jar', bytes: userBytes);
      await tester.tap(find.byKey(const ValueKey('send-pick-file')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('send-submit')));
      await tester.pumpAndSettle();
      expect(find.text("Enter the recipient's username."), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('send-username')),
        'alice',
      );
      cloud.sendModError = 'You cannot send a mod to yourself.';
      await tester.tap(find.byKey(const ValueKey('send-submit')));
      await tester.pumpAndSettle();
      expect(find.text('You cannot send a mod to yourself.'), findsOneWidget);
      expect(cloud.sentMods, hasLength(2));
      // The selected file survives a failed send so the user can retry.
      expect(find.byKey(const ValueKey('send-remove-file')), findsOneWidget);

      cloud.sendModError = null;
      await tester.enterText(
        find.byKey(const ValueKey('send-username')),
        'bob',
      );
      await tester.tap(find.byKey(const ValueKey('send-submit')));
      await tester.pumpAndSettle();
      expect(cloud.sentMods, hasLength(3));
      final userSend = cloud.sentMods.last;
      expect(userSend.fileName, 'friend_mod.jar');
      expect(userSend.bytes, userBytes);
      expect(userSend.groupId, isNull);
      expect(userSend.recipientUsername, 'bob');
      expect(find.text('Sent "friend_mod.jar" to @bob.'), findsOneWidget);
    });
  });

  group('Phase 3 Realtime + live popup', () {
    testWidgets(
      'Realtime INSERT shows a deduped, non-stacking popup; Reject uses shared Inbox cleanup',
      (tester) async {
        final cloud = FakeCloudService();
        cloud.inboxItems.addAll(<InboxItem>[
          _inboxItem(),
          _inboxItem(
            recipientRowId: 'r2',
            transferId: 't2',
            fileName: 'second.jar',
          ),
        ]);
        final store = await _storeWith(const <ModProfile>[]);
        await _pumpApp(tester, cloud: cloud, store: store);

        expect(cloud.inboxSubscribeCalls, 1);
        expect(find.byKey(const ValueKey('live-mod-popup')), findsNothing);
        final fetchesBefore = cloud.fetchInboxCalls;

        const insertR1 = RecipientRealtimeEvent(
          type: RealtimeChangeType.insert,
          recipientRowId: 'r1',
          transferId: 't1',
          status: 'pending',
        );
        cloud.emitInbox(insertR1);
        cloud.emitInbox(insertR1); // duplicate INSERT / refresh overlap
        await _pumpRealtime(tester);

        // One fetch from the INSERT handler + one re-verification before the
        // dialog opens; the duplicate INSERT was deduped before fetching.
        expect(cloud.fetchPendingItemCalls, 2);
        expect(find.byKey(const ValueKey('live-mod-popup')), findsOneWidget);
        expect(find.text('New mod received'), findsOneWidget);
        expect(find.text('From @bob'), findsOneWidget);
        expect(find.text('cool_mod.jar'), findsOneWidget);
        expect(find.text('2.0 KB'), findsOneWidget);
        expect(find.text('Forge'), findsOneWidget);
        expect(find.text('Minecraft 1.20.1'), findsOneWidget);
        expect(cloud.fetchInboxCalls, greaterThan(fetchesBefore));
        expect(_visibleBadges(tester), isNotEmpty);

        // A second mod arrives while the first popup is open: it queues
        // behind it instead of stacking a second dialog.
        cloud.emitInbox(
          const RecipientRealtimeEvent(
            type: RealtimeChangeType.insert,
            recipientRowId: 'r2',
            transferId: 't2',
            status: 'pending',
          ),
        );
        await _pumpRealtime(tester);
        expect(find.byKey(const ValueKey('live-mod-popup')), findsOneWidget);
        expect(find.text('cool_mod.jar'), findsOneWidget);
        expect(find.text('second.jar'), findsNothing);
        // Only the INSERT handler fetched r2; it waits behind the open popup.
        expect(cloud.fetchPendingItemCalls, 3);

        // Reject the first popup: shared InboxActions logic runs cleanup and
        // the queued popup opens right after.
        await tester.tap(find.byKey(const ValueKey('live-popup-reject')));
        await tester.pumpAndSettle();
        expect(cloud.responses, [(recipientRowId: 'r1', accept: false)]);
        expect(cloud.cleanups.single, (
          transferId: 't1',
          storagePath: 't1/cool_mod.jar',
        ));
        expect(find.text('Rejected "cool_mod.jar".'), findsOneWidget);
        expect(find.byKey(const ValueKey('live-mod-popup')), findsOneWidget);
        expect(find.text('second.jar'), findsOneWidget);
        expect(find.text('cool_mod.jar'), findsNothing);
        await _finishSnackBar(tester);

        await tester.tap(find.byKey(const ValueKey('live-popup-reject')));
        await tester.pumpAndSettle();
        expect(cloud.responses.last, (recipientRowId: 'r2', accept: false));
        expect(cloud.cleanups, hasLength(2));
        expect(find.byKey(const ValueKey('live-mod-popup')), findsNothing);

        await tester.tap(find.text('Inbox'));
        await tester.pumpAndSettle();
        expect(find.textContaining('No pending mods.'), findsWidgets);
        expect(_visibleBadges(tester), isEmpty);
      },
    );

    testWidgets('Accept in the live popup installs into a matching profile', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      final bytes = Uint8List.fromList(<int>[5, 6, 7, 8]);
      cloud.inboxItems.add(_inboxItem());
      cloud.downloads['t1/cool_mod.jar'] = bytes;
      final modsDir = _tempDir('popup_accept');
      final store = await _storeWith(<ModProfile>[
        _profile(id: 'p1', name: 'Forge Main', folder: modsDir.path),
      ]);
      await _pumpApp(tester, cloud: cloud, store: store);

      cloud.emitInbox(
        const RecipientRealtimeEvent(
          type: RealtimeChangeType.insert,
          recipientRowId: 'r1',
          transferId: 't1',
          status: 'pending',
        ),
      );
      await _pumpRealtime(tester);
      expect(find.byKey(const ValueKey('live-mod-popup')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('live-popup-accept')));
      await _settleIo(tester);

      final saved = File(
        '${modsDir.path}${Platform.pathSeparator}cool_mod.jar',
      );
      expect(saved.existsSync(), isTrue);
      expect(saved.readAsBytesSync(), bytes);
      expect(cloud.responses.single, (recipientRowId: 'r1', accept: true));
      expect(cloud.cleanups.single, (
        transferId: 't1',
        storagePath: 't1/cool_mod.jar',
      ));
      expect(find.byKey(const ValueKey('live-mod-popup')), findsNothing);
      expect(
        find.textContaining('Installed "cool_mod.jar" into "Forge Main".'),
        findsOneWidget,
      );
    });

    testWidgets(
      'Rows already answered on another device are skipped or reported gracefully',
      (tester) async {
        // Case 1: already answered before the INSERT is fetched -> no popup.
        final cloud = FakeCloudService();
        cloud.inboxItems.add(_inboxItem());
        cloud.answeredElsewhere.add('r1');
        final store = await _storeWith(const <ModProfile>[]);
        await _pumpApp(tester, cloud: cloud, store: store);
        final fetchesBefore = cloud.fetchInboxCalls;
        cloud.emitInbox(
          const RecipientRealtimeEvent(
            type: RealtimeChangeType.insert,
            recipientRowId: 'r1',
            transferId: 't1',
            status: 'pending',
          ),
        );
        await _pumpRealtime(tester);
        expect(find.byKey(const ValueKey('live-mod-popup')), findsNothing);
        expect(cloud.responses, isEmpty);
        expect(cloud.fetchInboxCalls, greaterThan(fetchesBefore));
        expect(_visibleBadges(tester), isEmpty);
      },
    );

    testWidgets(
      'Accept race: answered while the popup is open saves a copy and reports it',
      (tester) async {
        final cloud = FakeCloudService();
        final bytes = Uint8List.fromList(<int>[1, 3, 5]);
        cloud.inboxItems.add(_inboxItem());
        cloud.downloads['t1/cool_mod.jar'] = bytes;
        final modsDir = _tempDir('popup_race');
        final store = await _storeWith(<ModProfile>[
          _profile(id: 'p1', name: 'Forge Main', folder: modsDir.path),
        ]);
        await _pumpApp(tester, cloud: cloud, store: store);
        cloud.emitInbox(
          const RecipientRealtimeEvent(
            type: RealtimeChangeType.insert,
            recipientRowId: 'r1',
            transferId: 't1',
            status: 'pending',
          ),
        );
        await _pumpRealtime(tester);
        expect(find.byKey(const ValueKey('live-mod-popup')), findsOneWidget);

        // Another device answers while this user is looking at the popup.
        cloud.answeredElsewhere.add('r1');
        await tester.tap(find.byKey(const ValueKey('live-popup-accept')));
        await _settleIo(tester);

        final saved = File(
          '${modsDir.path}${Platform.pathSeparator}cool_mod.jar',
        );
        expect(saved.existsSync(), isTrue);
        expect(cloud.responses.single, (recipientRowId: 'r1', accept: true));
        expect(cloud.cleanups, isEmpty);
        expect(find.byKey(const ValueKey('live-mod-popup')), findsNothing);
        expect(
          find.textContaining('already answered on another device'),
          findsOneWidget,
        );
        expect(
          find.textContaining('A copy of "cool_mod.jar" was saved'),
          findsOneWidget,
        );
      },
    );

    testWidgets('A Realtime status change closes the popup for that row', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      cloud.inboxItems.add(_inboxItem());
      final store = await _storeWith(const <ModProfile>[]);
      await _pumpApp(tester, cloud: cloud, store: store);
      cloud.emitInbox(
        const RecipientRealtimeEvent(
          type: RealtimeChangeType.insert,
          recipientRowId: 'r1',
          transferId: 't1',
          status: 'pending',
        ),
      );
      await _pumpRealtime(tester);
      expect(find.byKey(const ValueKey('live-mod-popup')), findsOneWidget);

      cloud.answeredElsewhere.add('r1');
      cloud.emitInbox(
        const RecipientRealtimeEvent(
          type: RealtimeChangeType.update,
          recipientRowId: 'r1',
          transferId: 't1',
          status: 'accepted',
        ),
      );
      await _pumpRealtime(tester);
      expect(find.byKey(const ValueKey('live-mod-popup')), findsNothing);
      expect(
        find.text('This mod was already answered on another device.'),
        findsOneWidget,
      );
    });

    testWidgets(
      'Popup fetch failures are ignored while the Inbox still refreshes',
      (tester) async {
        final cloud = FakeCloudService();
        cloud.inboxItems.add(_inboxItem());
        cloud.fetchPendingItemError = 'offline';
        final store = await _storeWith(const <ModProfile>[]);
        await _pumpApp(tester, cloud: cloud, store: store);
        final fetchesBefore = cloud.fetchInboxCalls;
        cloud.emitInbox(
          const RecipientRealtimeEvent(
            type: RealtimeChangeType.insert,
            recipientRowId: 'r1',
            transferId: 't1',
            status: 'pending',
          ),
        );
        await _pumpRealtime(tester);
        expect(find.byKey(const ValueKey('live-mod-popup')), findsNothing);
        expect(cloud.fetchInboxCalls, greaterThan(fetchesBefore));
        expect(find.textContaining('offline'), findsNothing);

        await tester.tap(find.text('Inbox'));
        await tester.pumpAndSettle();
        expect(find.text('cool_mod.jar'), findsOneWidget);
      },
    );

    testWidgets('Non-pending INSERT events are ignored by the popup', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      final store = await _storeWith(const <ModProfile>[]);
      await _pumpApp(tester, cloud: cloud, store: store);
      cloud.emitInbox(
        const RecipientRealtimeEvent(
          type: RealtimeChangeType.insert,
          recipientRowId: 'r1',
          transferId: 't1',
          status: 'accepted',
        ),
      );
      await _pumpRealtime(tester);
      expect(cloud.fetchPendingItemCalls, 0);
      expect(find.byKey(const ValueKey('live-mod-popup')), findsNothing);
    });

    testWidgets('Resuming the app refreshes the Inbox catch-up list', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      final store = await _storeWith(const <ModProfile>[]);
      await _pumpApp(tester, cloud: cloud, store: store, initialTab: 1);
      expect(find.textContaining('No pending mods.'), findsWidgets);

      // Arrives while the app was backgrounded (no Realtime event): the
      // resume catch-up refresh picks it up.
      cloud.inboxItems.add(_inboxItem());
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('cool_mod.jar'), findsOneWidget);
      expect(_visibleBadges(tester), isNotEmpty);
    });
  });

  group('Phase 3 Groups realtime + Delete Group', () {
    testWidgets(
      'Groups list refreshes live and reports manual refresh errors',
      (tester) async {
        final cloud = FakeCloudService();
        cloud.groups.add(
          const GroupInfo(
            id: 'g1',
            name: 'Survival Crew',
            inviteCode: 'AB2CD',
            createdBy: 'u-alice',
            memberCount: 2,
          ),
        );
        final store = await _storeWith(const <ModProfile>[]);
        await _pumpApp(tester, cloud: cloud, store: store, initialTab: 2);
        expect(cloud.groupsSubscribeCalls, 1);
        expect(find.text('Survival Crew'), findsOneWidget);

        cloud.groups.add(
          const GroupInfo(
            id: 'g2',
            name: 'Builders Hub',
            inviteCode: 'NEW42',
            createdBy: 'u-bob',
            memberCount: 1,
          ),
        );
        cloud.emitGroupsChange();
        await _pumpRealtime(tester);
        expect(find.text('Builders Hub'), findsOneWidget);

        // Realtime refresh errors stay quiet while a list is already visible.
        cloud.fetchGroupsError =
            'Cannot reach the server. Check your internet connection.';
        cloud.emitGroupsChange();
        await _pumpRealtime(tester);
        expect(find.text('Builders Hub'), findsOneWidget);
        expect(find.textContaining('Refresh failed'), findsNothing);

        // A lifecycle-resume refresh is not a Realtime refresh: errors surface.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Refresh failed:'), findsOneWidget);
        await _finishSnackBar(tester);
      },
    );

    testWidgets(
      'Group detail updates statuses live and on resume, quietly on errors',
      (tester) async {
        final cloud = FakeCloudService();
        final pendingDetail = GroupDetail(
          group: const GroupInfo(
            id: 'g1',
            name: 'Survival Crew',
            inviteCode: 'AB2CD',
            createdBy: 'u-alice',
            memberCount: 2,
          ),
          members: const <GroupMember>[
            GroupMember(id: 'u-alice', username: 'alice'),
            GroupMember(id: 'u-bob', username: 'bob'),
          ],
          transfers: <GroupTransfer>[
            GroupTransfer(
              id: 't1',
              senderId: 'u-alice',
              senderUsername: 'alice',
              fileName: 'jei.jar',
              fileSize: 2048,
              loader: 'Forge',
              mcVersion: '1.20.1',
              storagePath: 't1/jei.jar',
              storageDeleted: false,
              createdAt: DateTime(2026, 12, 29, 10, 30),
              recipients: const <RecipientStatusRow>[
                RecipientStatusRow(
                  userId: 'u-bob',
                  username: 'bob',
                  status: RecipientStatus.pending,
                ),
              ],
            ),
          ],
        );
        cloud.groups.add(pendingDetail.group);
        cloud.groupDetail = pendingDetail;
        final store = await _storeWith(const <ModProfile>[]);
        await _pumpApp(tester, cloud: cloud, store: store, initialTab: 2);

        await tester.tap(find.byKey(const ValueKey('group-g1')));
        await tester.pumpAndSettle();
        expect(cloud.groupDetailSubscribeCalls, 1);
        expect(find.text('Pending'), findsOneWidget);

        GroupDetail withStatus(RecipientStatus status) {
          return GroupDetail(
            group: pendingDetail.group,
            members: pendingDetail.members,
            transfers: <GroupTransfer>[
              GroupTransfer(
                id: 't1',
                senderId: 'u-alice',
                senderUsername: 'alice',
                fileName: 'jei.jar',
                fileSize: 2048,
                loader: 'Forge',
                mcVersion: '1.20.1',
                storagePath: 't1/jei.jar',
                storageDeleted: false,
                createdAt: DateTime(2026, 12, 29, 10, 30),
                recipients: <RecipientStatusRow>[
                  RecipientStatusRow(
                    userId: 'u-bob',
                    username: 'bob',
                    status: status,
                  ),
                ],
              ),
            ],
          );
        }

        cloud.groupDetail = withStatus(RecipientStatus.accepted);
        cloud.emitGroupDetailChange();
        await _pumpRealtime(tester);
        expect(find.text('Accepted'), findsOneWidget);
        expect(find.text('Pending'), findsNothing);

        // Realtime refresh failures with existing data stay silent.
        cloud.fetchGroupDetailError =
            'Cannot reach the server. Check your internet connection.';
        cloud.emitGroupDetailChange();
        await _pumpRealtime(tester);
        expect(find.text('Accepted'), findsOneWidget);
        expect(find.textContaining('Refresh failed'), findsNothing);

        // Resume catch-up refresh.
        cloud.fetchGroupDetailError = null;
        cloud.groupDetail = withStatus(RecipientStatus.rejected);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.text('Rejected'), findsOneWidget);
        expect(cloud.groupDetailUnsubscribeCalls, 0);

        // Leaving the screen unsubscribes.
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(cloud.groupDetailUnsubscribeCalls, 1);
        expect(cloud.groupDetailChangeListeners, isEmpty);
      },
    );

    testWidgets(
      'Owner delete: confirm dialog, unsubscribe first, pop, refresh and snackbar',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = GroupDetail(
          group: const GroupInfo(
            id: 'g1',
            name: 'Survival Crew',
            inviteCode: 'AB2CD',
            createdBy: 'u-alice',
            memberCount: 2,
          ),
          members: const <GroupMember>[
            GroupMember(id: 'u-alice', username: 'alice'),
            GroupMember(id: 'u-bob', username: 'bob'),
          ],
          transfers: const <GroupTransfer>[],
        );
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        final store = await _storeWith(const <ModProfile>[]);
        await _pumpApp(tester, cloud: cloud, store: store, initialTab: 2);

        await tester.tap(find.byKey(const ValueKey('group-g1')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('group-delete')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('group-delete')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('delete-group-dialog')),
          findsOneWidget,
        );
        expect(
          find.textContaining('permanently deletes the group'),
          findsOneWidget,
        );
        expect(find.textContaining('private transfers'), findsOneWidget);
        expect(
          find.textContaining('no longer linked to the group'),
          findsOneWidget,
        );

        // Cancel keeps the group and its live subscription.
        await tester.tap(find.byKey(const ValueKey('delete-group-cancel')));
        await tester.pumpAndSettle();
        expect(cloud.deletedGroupIds, isEmpty);
        expect(find.byKey(const ValueKey('delete-group-dialog')), findsNothing);
        expect(find.text('Survival Crew'), findsWidgets);
        expect(cloud.groupDetailUnsubscribeCalls, 0);

        // Confirm: unsubscribe, delete, pop back, refresh list, snackbar.
        await tester.tap(find.byKey(const ValueKey('group-delete')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('delete-group-confirm')));
        await tester.pumpAndSettle();
        expect(cloud.deletedGroupIds, ['g1']);
        expect(cloud.groupDetailUnsubscribeCalls, 1);
        expect(cloud.groupDetailChangeListeners, isEmpty);
        expect(find.byKey(const ValueKey('group-delete')), findsNothing);
        expect(find.textContaining('No groups yet.'), findsWidgets);
        expect(find.text('Deleted group "Survival Crew".'), findsOneWidget);
      },
    );

    testWidgets('Non-owners never see Delete Group', (tester) async {
      final cloud = FakeCloudService();
      final detail = GroupDetail(
        group: const GroupInfo(
          id: 'g1',
          name: 'Bobs Group',
          inviteCode: 'BOB22',
          createdBy: 'u-bob',
          memberCount: 2,
        ),
        members: const <GroupMember>[
          GroupMember(id: 'u-bob', username: 'bob'),
          GroupMember(id: 'u-alice', username: 'alice'),
        ],
        transfers: const <GroupTransfer>[],
      );
      cloud.groups.add(detail.group);
      cloud.groupDetail = detail;
      final store = await _storeWith(const <ModProfile>[]);
      await _pumpApp(tester, cloud: cloud, store: store, initialTab: 2);

      await tester.tap(find.byKey(const ValueKey('group-g1')));
      await tester.pumpAndSettle();
      expect(find.text('Bobs Group'), findsWidgets);
      expect(find.byKey(const ValueKey('group-delete')), findsNothing);
      expect(find.text('Delete Group'), findsNothing);
      expect(cloud.deletedGroupIds, isEmpty);
    });

    testWidgets(
      'Delete failure stays on the detail, re-subscribes and shows an error',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = GroupDetail(
          group: const GroupInfo(
            id: 'g1',
            name: 'My Group',
            inviteCode: 'MYGRP',
            createdBy: 'u-alice',
            memberCount: 1,
          ),
          members: const <GroupMember>[
            GroupMember(id: 'u-alice', username: 'alice'),
          ],
          transfers: const <GroupTransfer>[],
        );
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        cloud.deleteGroupError =
            'Only the group owner can delete this group, or it was already '
            'deleted.';
        final store = await _storeWith(const <ModProfile>[]);
        await _pumpApp(tester, cloud: cloud, store: store, initialTab: 2);

        await tester.tap(find.byKey(const ValueKey('group-g1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('group-delete')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('delete-group-confirm')));
        await tester.pumpAndSettle();

        expect(cloud.deletedGroupIds, isEmpty);
        expect(find.byKey(const ValueKey('delete-group-dialog')), findsNothing);
        expect(find.text('My Group'), findsWidgets);
        expect(find.byKey(const ValueKey('group-delete')), findsOneWidget);
        expect(
          find.textContaining(
            'Could not delete group: Only the group owner can delete',
          ),
          findsOneWidget,
        );
        // The live subscription was restored after the failed delete.
        expect(cloud.groupDetailSubscribeCalls, 2);
        expect(cloud.groupDetailChangeListeners, hasLength(1));
      },
    );

    testWidgets('Signing out unsubscribes Inbox and Groups Realtime channels', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      final store = await _storeWith(const <ModProfile>[]);
      await _pumpApp(tester, cloud: cloud, store: store);
      expect(cloud.inboxEventListeners, hasLength(1));
      expect(cloud.groupsChangeListeners, hasLength(1));

      await tester.tap(find.byKey(const ValueKey('sign-out')));
      await tester.pumpAndSettle();
      expect(cloud.inboxUnsubscribeCalls, 1);
      expect(cloud.groupsUnsubscribeCalls, 1);
      expect(cloud.inboxEventListeners, isEmpty);
      expect(cloud.groupsChangeListeners, isEmpty);
      expect(find.byKey(const ValueKey('auth-submit')), findsOneWidget);
    });
  });

  group('Phase 3 Update checker', () {
    testWidgets(
      'Windows shows the update banner, notes and self-updates in place with progress',
      (tester) async {
        final cloud = FakeCloudService();
        cloud.appConfig = const <String, String>{
          'latest_version': 'v1.2.0',
          'update_notes': 'Bug fixes and faster installs.',
          'update_url_windows': 'https://example.com/modsync-windows-x64.zip',
          'update_url_android_arm64': 'https://example.com/arm64.apk',
          'update_url_android_armv7': 'https://example.com/armv7.apk',
        };
        final opened = <({Uri url, LaunchMode mode})>[];
        final update = _updateServiceFor(
          const AppRuntimeInfo(version: '1.0.0', isWindows: true),
          opened: opened,
        );

        final tempRoot = Directory.systemTemp.createTempSync(
          'modsync updater ui ',
        );
        addTearDown(() {
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        });
        final downloadGate = Completer<void>();
        Uri? downloadedUri;
        String? extractionCommand;
        String? launchedExe;
        List<String>? launchedArgs;
        ProcessStartMode? launchedMode;
        final updater = WindowsUpdaterService(
          isWindows: true,
          updateRootPath: tempRoot.path,
          executablePath: 'C:\\Program Files\\ModSync\\modsync.exe',
          currentPid: 4242,
          downloader: (uri, destination, onProgress) async {
            downloadedUri = uri;
            await destination.writeAsBytes(<int>[1, 2, 3, 4]);
            onProgress(0.45);
            await downloadGate.future;
            onProgress(1.0);
          },
          commandRunner: (executable, arguments) async {
            extractionCommand = arguments.last;
            final nested = Directory(
              '${tempRoot.path}${Platform.pathSeparator}extracted'
              '${Platform.pathSeparator}modsync-windows-x64',
            )..createSync(recursive: true);
            File(
              '${nested.path}${Platform.pathSeparator}modsync.exe',
            ).writeAsBytesSync(<int>[1, 2, 3]);
            return ProcessResult(1, 0, '', '');
          },
          processStarter: (executable, arguments, mode) async {
            launchedExe = executable;
            launchedArgs = arguments;
            launchedMode = mode;
            return _NoopProcess();
          },
        );
        final exitCodes = <int>[];
        final store = await _storeWith(const <ModProfile>[]);
        await _pumpApp(
          tester,
          cloud: cloud,
          store: store,
          updateService: update,
          windowsUpdater: updater,
          exitApp: exitCodes.add,
        );

        expect(cloud.fetchAppConfigCalls, 1);
        expect(find.byKey(const ValueKey('update-banner')), findsOneWidget);
        expect(find.text('Update Available: v1.2.0'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('update-open')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('update-dialog')), findsOneWidget);
        expect(find.text('Bug fixes and faster installs.'), findsOneWidget);
        expect(find.byKey(const ValueKey('update-now')), findsOneWidget);
        expect(find.text('Update Now'), findsOneWidget);
        expect(find.byKey(const ValueKey('update-download')), findsNothing);

        await tester.tap(find.byKey(const ValueKey('update-now')));
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
          if (find.text('Downloading update... 45%').evaluate().isNotEmpty) {
            break;
          }
        }
        expect(find.text('Downloading update... 45%'), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(find.byKey(const ValueKey('update-now')))
              .onPressed,
          isNull,
        );
        expect(exitCodes, isEmpty);

        downloadGate.complete();
        for (var i = 0; i < 200 && exitCodes.isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pump();

        expect(
          downloadedUri.toString(),
          'https://example.com/modsync-windows-x64.zip',
        );
        expect(extractionCommand, contains("Expand-Archive -LiteralPath '"));
        expect(extractionCommand, contains(' -Force'));
        expect(launchedExe, 'cmd.exe');
        expect(launchedArgs, <String>['/c', updater.scriptPath]);
        expect(updater.scriptPath.endsWith('apply_update.cmd'), isTrue);
        expect(File(updater.scriptPath).existsSync(), isTrue);
        expect(launchedMode, ProcessStartMode.detached);
        expect(exitCodes, [0]);
        // No external browser was opened; the detached script took over.
        expect(opened, isEmpty);
        expect(find.text('Restarting...'), findsWidgets);
      },
    );

    testWidgets(
      'Android with only armeabi-v7a downloads the armv7 APK; arm64 wins when both exist',
      (tester) async {
        final cloud = FakeCloudService();
        cloud.appConfig = const <String, String>{
          'latest_version': '1.5.0',
          'update_notes': '',
          'update_url_android_arm64': 'https://example.com/app-arm64.apk',
          'update_url_android_armv7': 'https://example.com/app-armv7.apk',
          'update_url_windows': 'https://example.com/modsync-windows.zip',
        };
        final opened = <({Uri url, LaunchMode mode})>[];
        final update = _updateServiceFor(
          const AppRuntimeInfo(
            version: '1.0.0+1',
            isAndroid: true,
            supportedAbis: ['armeabi-v7a'],
          ),
          opened: opened,
        );
        final store = await _storeWith(const <ModProfile>[]);
        await _pumpApp(
          tester,
          cloud: cloud,
          store: store,
          updateService: update,
        );

        expect(find.text('Update Available: v1.5.0'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('update-details')));
        await tester.pumpAndSettle();
        expect(find.text('No release notes were provided.'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('update-download')));
        await tester.pumpAndSettle();
        expect(
          opened.single.url.toString(),
          'https://example.com/app-armv7.apk',
        );
        expect(opened.single.mode, LaunchMode.externalApplication);
      },
    );

    testWidgets(
      'Startup update check fails silently offline; manual checks explain errors',
      (tester) async {
        final cloud = FakeCloudService();
        cloud.fetchAppConfigError =
            'Cannot reach the server. Check your internet connection.';
        final update = _updateServiceFor(
          const AppRuntimeInfo(version: '1.0.0', isWindows: true),
        );
        final store = await _storeWith(const <ModProfile>[]);
        await _pumpApp(
          tester,
          cloud: cloud,
          store: store,
          updateService: update,
        );

        // Startup: silent failure, app still usable.
        expect(find.byKey(const ValueKey('update-banner')), findsNothing);
        expect(
          find.textContaining('Could not check for updates'),
          findsNothing,
        );
        expect(find.text('ModSync'), findsWidgets);

        // Manual check: friendly error snackbar.
        await tester.tap(find.byKey(const ValueKey('check-updates')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Could not check for updates right now'),
          findsOneWidget,
        );
        await _finishSnackBar(tester);

        // No app_config rows yet.
        cloud.fetchAppConfigError = null;
        cloud.appConfig = const <String, String>{};
        await tester.tap(find.byKey(const ValueKey('check-updates')));
        await tester.pumpAndSettle();
        expect(
          find.text('No update information is available right now.'),
          findsOneWidget,
        );
        await _finishSnackBar(tester);

        // Up to date.
        cloud.appConfig = const <String, String>{'latest_version': '1.0.0'};
        await tester.tap(find.byKey(const ValueKey('check-updates')));
        await tester.pumpAndSettle();
        expect(
          find.text("You're on the latest version (v1.0.0)."),
          findsOneWidget,
        );
        await _finishSnackBar(tester);

        // Newer version but invalid download URL: no banner, clear error.
        cloud.appConfig = const <String, String>{
          'latest_version': '2.0.0',
          'update_url_windows': 'ftp://example.com/app.zip',
        };
        await tester.tap(find.byKey(const ValueKey('check-updates')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('update-banner')), findsNothing);
        expect(
          find.textContaining('download link is missing or not valid'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Windows update failure shows an error and offers Open Download Page fallback',
      (tester) async {
        final cloud = FakeCloudService();
        cloud.appConfig = const <String, String>{
          'latest_version': '2.0.0',
          'update_url_windows': 'https://example.com/modsync.zip',
        };
        final opened = <({Uri url, LaunchMode mode})>[];
        var openResult = false;
        final update = UpdateService(
          loadRuntimeInfo: () async =>
              const AppRuntimeInfo(version: '1.0.0', isWindows: true),
          openUrl: (url, mode) async {
            opened.add((url: url, mode: mode));
            return openResult;
          },
        );
        final tempRoot = Directory.systemTemp.createTempSync(
          'modsync updater fail ',
        );
        addTearDown(() {
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        });
        var downloaderCalls = 0;
        var processStarterCalls = 0;
        final updater = WindowsUpdaterService(
          isWindows: true,
          updateRootPath: tempRoot.path,
          executablePath: 'C:\\Program Files\\ModSync\\modsync.exe',
          currentPid: 4242,
          downloader: (uri, destination, onProgress) async {
            downloaderCalls++;
            throw const SocketException('network down');
          },
          processStarter: (executable, arguments, mode) async {
            processStarterCalls++;
            return _NoopProcess();
          },
        );
        final exitCodes = <int>[];
        final store = await _storeWith(const <ModProfile>[]);
        await _pumpApp(
          tester,
          cloud: cloud,
          store: store,
          updateService: update,
          windowsUpdater: updater,
          exitApp: exitCodes.add,
        );

        expect(find.text('Update Available: v2.0.0'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('update-details')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('update-now')));
        await _settleIo(tester);

        expect(downloaderCalls, 1);
        expect(processStarterCalls, 0);
        expect(exitCodes, isEmpty);
        expect(
          find.textContaining('Could not download the update'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('update-now')), findsNothing);
        expect(
          find.byKey(const ValueKey('update-open-download')),
          findsOneWidget,
        );
        expect(find.text('Open Download Page'), findsOneWidget);
        // Failed attempts clean up the temp folder.
        expect(tempRoot.existsSync(), isFalse);

        // Fallback external launch failing shows a friendly snackbar and keeps
        // the dialog open.
        await tester.tap(find.byKey(const ValueKey('update-open-download')));
        await tester.pumpAndSettle();
        expect(opened, hasLength(1));
        expect(opened.single.url.toString(), 'https://example.com/modsync.zip');
        expect(
          find.textContaining('Could not open the download link'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('update-dialog')), findsOneWidget);
        await _finishSnackBar(tester);

        // Retry the fallback and let it succeed: dialog closes.
        openResult = true;
        await tester.tap(find.byKey(const ValueKey('update-open-download')));
        await tester.pumpAndSettle();
        expect(opened, hasLength(2));
        expect(find.byKey(const ValueKey('update-dialog')), findsNothing);
      },
    );
  });

  group('Phase 4 upload conflict dialog', () {
    testWidgets(
      'Cancel keeps the transfer pending; Keep Existing keeps the file and answers',
      (tester) async {
        final cloud = FakeCloudService();
        final newBytes = Uint8List.fromList(<int>[9, 9, 9]);
        cloud.inboxItems.add(_inboxItem());
        cloud.downloads['t1/cool_mod.jar'] = newBytes;
        final dir = _tempDir('conflict_keep');
        final existingFile = File(
          '${dir.path}${Platform.pathSeparator}cool_mod.jar',
        );
        existingFile.writeAsBytesSync(<int>[1, 1, 1]);
        final store = await _storeWith(<ModProfile>[
          _profile(id: 'p1', name: 'Forge Main', folder: dir.path),
        ]);

        await _pumpApp(tester, cloud: cloud, store: store, initialTab: 1);

        // First Accept opens the 3-way conflict dialog; Cancel leaves the item
        // pending, keeps the existing file and does not answer the transfer.
        await tester.tap(find.byKey(const ValueKey('inbox-accept-r1')));
        await _settleIo(tester);
        expect(
          find.byKey(const ValueKey('overwrite-conflict-dialog')),
          findsOneWidget,
        );
        expect(find.text('Mod already exists'), findsOneWidget);
        expect(find.text('Overwrite'), findsOneWidget);
        expect(find.text('Keep Existing'), findsOneWidget);
        expect(find.text('Cancel'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('conflict-cancel')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('overwrite-conflict-dialog')),
          findsNothing,
        );
        expect(existingFile.readAsBytesSync(), <int>[1, 1, 1]);
        expect(cloud.responses, isEmpty);
        expect(cloud.cleanups, isEmpty);
        expect(find.text('cool_mod.jar'), findsOneWidget);

        // Accept again and choose Keep Existing: old bytes stay, transfer is
        // accepted and cleaned up.
        await tester.tap(find.byKey(const ValueKey('inbox-accept-r1')));
        await _settleIo(tester);
        await tester.tap(find.byKey(const ValueKey('conflict-keep')));
        await _settleIo(tester);

        expect(existingFile.readAsBytesSync(), <int>[1, 1, 1]);
        expect(cloud.responses.single, (recipientRowId: 'r1', accept: true));
        expect(cloud.cleanups.single.transferId, 't1');
        expect(
          find.textContaining('Kept existing "cool_mod.jar" in "Forge Main"'),
          findsOneWidget,
        );
        expect(find.text('cool_mod.jar'), findsNothing);
        expect(find.textContaining('Installed "cool_mod.jar"'), findsNothing);
      },
    );

    testWidgets('Overwrite replaces the existing same-name file', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      final newBytes = Uint8List.fromList(<int>[7, 7, 7, 7]);
      cloud.inboxItems.add(_inboxItem());
      cloud.downloads['t1/cool_mod.jar'] = newBytes;
      final dir = _tempDir('conflict_overwrite');
      final existingFile = File(
        '${dir.path}${Platform.pathSeparator}cool_mod.jar',
      );
      existingFile.writeAsBytesSync(<int>[1, 1, 1]);
      final store = await _storeWith(<ModProfile>[
        _profile(id: 'p1', name: 'Forge Main', folder: dir.path),
      ]);

      await _pumpApp(tester, cloud: cloud, store: store, initialTab: 1);
      await tester.tap(find.byKey(const ValueKey('inbox-accept-r1')));
      await _settleIo(tester);
      await tester.tap(find.byKey(const ValueKey('conflict-overwrite')));
      await _settleIo(tester);

      expect(existingFile.readAsBytesSync(), newBytes);
      final files = dir
          .listSync()
          .whereType<File>()
          .map((file) => file.uri.pathSegments.last)
          .toList();
      expect(files, ['cool_mod.jar']);
      expect(cloud.responses.single, (recipientRowId: 'r1', accept: true));
      expect(
        find.textContaining('Installed "cool_mod.jar" into "Forge Main".'),
        findsOneWidget,
      );
      expect(find.text('cool_mod.jar'), findsNothing);
    });
  });

  group('Phase 4 batch and profile send', () {
    testWidgets(
      'multiple .jar files upload sequentially with Uploading n/total progress',
      (tester) async {
        final cloud = FakeCloudService();
        cloud.groups.add(
          const GroupInfo(
            id: 'g1',
            name: 'Survival Crew',
            inviteCode: 'AB2CD',
            createdBy: 'u-alice',
            memberCount: 3,
          ),
        );
        final gates = <String, Completer<void>>{
          'a.jar': Completer<void>(),
          'b.jar': Completer<void>(),
          'c.jar': Completer<void>(),
        };
        cloud.sendModHook = (fileName) => gates[fileName]!.future;
        final picked = <({String name, Uint8List bytes})>[
          (name: 'a.jar', bytes: Uint8List.fromList(<int>[1])),
          (name: 'b.jar', bytes: Uint8List.fromList(<int>[2, 2])),
          (name: 'c.jar', bytes: Uint8List.fromList(<int>[3, 3, 3])),
        ];

        await _pumpSendForm(
          tester,
          cloud: cloud,
          initialGroupId: 'g1',
          pickFilesOverride: () async => picked,
        );

        await tester.tap(find.byKey(const ValueKey('send-pick-file')));
        await tester.pumpAndSettle();
        expect(find.text('3 files selected'), findsOneWidget);
        expect(find.byKey(const ValueKey('send-remove-file')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('send-remove-file-1')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('send-loader')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Fabric').last);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('send-mc-version')),
          '1.20.1',
        );

        await tester.tap(find.byKey(const ValueKey('send-submit')));
        await tester.pump();
        await tester.pump();
        expect(cloud.sentMods, hasLength(1));
        expect(find.text('Uploading 1/3...'), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(find.byKey(const ValueKey('send-submit')))
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const ValueKey('send-pick-file')),
              )
              .onPressed,
          isNull,
        );

        gates['a.jar']!.complete();
        await tester.pump();
        await tester.pump();
        expect(cloud.sentMods, hasLength(2));
        expect(find.text('Uploading 2/3...'), findsOneWidget);

        gates['b.jar']!.complete();
        await tester.pump();
        await tester.pump();
        expect(cloud.sentMods, hasLength(3));
        expect(find.text('Uploading 3/3...'), findsOneWidget);

        gates['c.jar']!.complete();
        await tester.pumpAndSettle();

        expect(cloud.sentMods.map((mod) => mod.fileName).toList(), [
          'a.jar',
          'b.jar',
          'c.jar',
        ]);
        expect(cloud.sentMods.every((mod) => mod.loader == 'Fabric'), isTrue);
        expect(
          cloud.sentMods.every((mod) => mod.mcVersion == '1.20.1'),
          isTrue,
        );
        expect(cloud.sentMods.every((mod) => mod.groupId == 'g1'), isTrue);
        expect(find.text('Sent 3 mods to @bob, @carol.'), findsOneWidget);
        expect(find.byKey(const ValueKey('send-progress')), findsNothing);
        expect(find.byKey(const ValueKey('send-remove-file')), findsNothing);
        expect(find.text('0 files selected'), findsNothing);
      },
    );

    testWidgets(
      'a local profile loads all enabled .jar mods and prefills loader/version',
      (tester) async {
        final cloud = FakeCloudService();
        cloud.groups.add(
          const GroupInfo(
            id: 'g1',
            name: 'Survival Crew',
            inviteCode: 'AB2CD',
            createdBy: 'u-alice',
            memberCount: 3,
          ),
        );
        final dir = _tempDir('profile_batch');
        File(
          '${dir.path}${Platform.pathSeparator}alpha.jar',
        ).writeAsBytesSync(<int>[1, 2]);
        File(
          '${dir.path}${Platform.pathSeparator}beta.jar',
        ).writeAsBytesSync(<int>[3, 4, 5]);
        File(
          '${dir.path}${Platform.pathSeparator}gamma.jar.disabled',
        ).writeAsBytesSync(<int>[6]);
        final store = await _storeWith(<ModProfile>[
          _profile(id: 'p1', name: 'Main Forge', folder: dir.path),
        ]);

        await _pumpSendForm(
          tester,
          cloud: cloud,
          profiles: store,
          initialGroupId: 'g1',
        );

        await tester.tap(find.byKey(const ValueKey('send-use-profile')));
        await tester.pumpAndSettle();
        expect(find.text('Send a local profile'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('send-profile-p1')));
        await _settleIo(tester);

        expect(find.text('2 files selected'), findsOneWidget);
        expect(find.text('alpha.jar'), findsOneWidget);
        expect(find.text('beta.jar'), findsOneWidget);
        expect(find.text('gamma.jar.disabled'), findsNothing);
        expect(
          find.textContaining(
            'Added 2 mods from "Main Forge". Skipped 1 disabled.',
          ),
          findsOneWidget,
        );
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const ValueKey('send-mc-version')),
              )
              .controller
              ?.text,
          '1.20.1',
        );
        expect(
          tester
              .widget<DropdownButton<String>>(
                find.byKey(const ValueKey('send-loader')),
              )
              .value,
          'Forge',
        );

        await tester.tap(find.byKey(const ValueKey('send-submit')));
        await _settleIo(tester);

        expect(cloud.sentMods, hasLength(2));
        expect(cloud.sentMods.map((mod) => mod.fileName).toList(), [
          'alpha.jar',
          'beta.jar',
        ]);
        expect(cloud.sentMods.first.bytes, <int>[1, 2]);
        expect(cloud.sentMods.last.bytes, <int>[3, 4, 5]);
        expect(cloud.sentMods.every((mod) => mod.loader == 'Forge'), isTrue);
        expect(
          cloud.sentMods.every((mod) => mod.mcVersion == '1.20.1'),
          isTrue,
        );
        expect(cloud.sentMods.every((mod) => mod.groupId == 'g1'), isTrue);
        expect(find.text('Sent 2 mods to @bob, @carol.'), findsOneWidget);
      },
    );

    testWidgets('oversized files are rejected with a friendly snackbar', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      cloud.groups.add(
        const GroupInfo(
          id: 'g1',
          name: 'Survival Crew',
          inviteCode: 'AB2CD',
          createdBy: 'u-alice',
          memberCount: 3,
        ),
      );
      await _pumpSendForm(
        tester,
        cloud: cloud,
        initialGroupId: 'g1',
        pickFileOverride: () async =>
            (name: 'huge.jar', bytes: Uint8List(AppConfig.maxModFileBytes + 1)),
      );

      await tester.tap(find.byKey(const ValueKey('send-pick-file')));
      await tester.pumpAndSettle();
      expect(find.textContaining('The limit is 50 MB'), findsOneWidget);
      expect(
        find.text('Too large: each mod can be at most 50 MB.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('send-remove-file')), findsNothing);
      expect(find.text('0 files selected'), findsNothing);
      expect(cloud.sentMods, isEmpty);
    });
  });

  group('Phase 4 invite code UI', () {
    GroupDetail ownerDetail() => GroupDetail(
      group: const GroupInfo(
        id: 'g1',
        name: 'Survival Crew',
        inviteCode: 'AB2CD',
        createdBy: 'u-alice',
        memberCount: 2,
      ),
      members: const <GroupMember>[
        GroupMember(id: 'u-alice', username: 'alice'),
        GroupMember(id: 'u-bob', username: 'bob'),
      ],
      transfers: const <GroupTransfer>[],
    );

    testWidgets('owner can copy and regenerate the invite code', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      final detail = ownerDetail();
      cloud.groups.add(detail.group);
      cloud.groupDetail = detail;
      final store = await _storeWith(const <ModProfile>[]);
      await _pumpApp(tester, cloud: cloud, store: store, initialTab: 2);

      await tester.tap(find.byKey(const ValueKey('group-g1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('copy-invite-code')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('regenerate-invite-code')),
        findsOneWidget,
      );
      expect(find.text('AB2CD'), findsOneWidget);

      // Cancel keeps the old code and does not call the server.
      await tester.tap(find.byKey(const ValueKey('regenerate-invite-code')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('regenerate-invite-dialog')),
        findsOneWidget,
      );
      expect(find.textContaining('stops working immediately'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('regenerate-cancel')));
      await tester.pumpAndSettle();
      expect(cloud.regeneratedGroupIds, isEmpty);
      expect(find.text('AB2CD'), findsOneWidget);

      // Confirm rotates the code and updates the screen.
      await tester.tap(find.byKey(const ValueKey('regenerate-invite-code')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('regenerate-confirm')));
      await tester.pumpAndSettle();
      expect(cloud.regeneratedGroupIds, ['g1']);
      expect(find.text('RG001'), findsOneWidget);
      expect(find.text('AB2CD'), findsNothing);
      expect(find.text('Invite code changed to RG001.'), findsOneWidget);
    });

    testWidgets('non-owners see Copy but never Regenerate', (tester) async {
      final cloud = FakeCloudService();
      final detail = GroupDetail(
        group: const GroupInfo(
          id: 'g1',
          name: 'Bobs Group',
          inviteCode: 'BOB22',
          createdBy: 'u-bob',
          memberCount: 2,
        ),
        members: const <GroupMember>[
          GroupMember(id: 'u-bob', username: 'bob'),
          GroupMember(id: 'u-alice', username: 'alice'),
        ],
        transfers: const <GroupTransfer>[],
      );
      cloud.groups.add(detail.group);
      cloud.groupDetail = detail;
      final store = await _storeWith(const <ModProfile>[]);
      await _pumpApp(tester, cloud: cloud, store: store, initialTab: 2);

      await tester.tap(find.byKey(const ValueKey('group-g1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('copy-invite-code')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('regenerate-invite-code')),
        findsNothing,
      );
      expect(find.text('Regenerate'), findsNothing);
    });
  });

  group('Phase 4 profiles', () {
    testWidgets('rename and delete from the list (mods folder untouched)', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      final dir = _tempDir('profile_rename');
      final keepFile = File('${dir.path}${Platform.pathSeparator}keep.jar');
      keepFile.writeAsBytesSync(<int>[1, 2, 3]);
      final store = await _storeWith(<ModProfile>[
        _profile(id: 'p1', name: 'Old Name', folder: dir.path),
      ]);
      await _pumpApp(tester, cloud: cloud, store: store);

      expect(find.text('Old Name'), findsOneWidget);

      // Rename / Edit via the card menu.
      await tester.tap(find.byKey(const ValueKey('profile-menu-p1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename / Edit'));
      await tester.pumpAndSettle();
      expect(find.text('Edit Profile'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('profile-name')),
        'New Name',
      );
      await tester.tap(find.byKey(const ValueKey('profile-save')));
      await tester.pumpAndSettle();
      expect(store.profiles.single.name, 'New Name');
      expect(find.text('New Name'), findsOneWidget);
      expect(find.text('Profile updated.'), findsOneWidget);
      await _finishSnackBar(tester);

      // Delete asks for confirmation; Cancel keeps the profile.
      await tester.tap(find.byKey(const ValueKey('profile-menu-p1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('delete-profile-dialog')),
        findsOneWidget,
      );
      expect(find.textContaining('never deleted'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('delete-profile-cancel')));
      await tester.pumpAndSettle();
      expect(store.profiles, hasLength(1));

      // Confirm removes only the profile metadata.
      await tester.tap(find.byKey(const ValueKey('profile-menu-p1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('delete-profile-confirm')));
      await tester.pumpAndSettle();
      expect(store.profiles, isEmpty);
      expect(find.textContaining('No profiles yet.'), findsWidgets);
      expect(keepFile.existsSync(), isTrue);
      expect(keepFile.readAsBytesSync(), <int>[1, 2, 3]);
      expect(
        find.textContaining('mods folder was not changed'),
        findsOneWidget,
      );
    });

    testWidgets(
      'profile detail search/filter box and enable/disable toggle on disk',
      (tester) async {
        final cloud = FakeCloudService();
        final dir = _tempDir('profile_toggle');
        final alpha = File('${dir.path}${Platform.pathSeparator}alpha.jar');
        final beta = File(
          '${dir.path}${Platform.pathSeparator}beta.jar.disabled',
        );
        final gamma = File('${dir.path}${Platform.pathSeparator}gamma.jar');
        alpha.writeAsBytesSync(<int>[1]);
        beta.writeAsBytesSync(<int>[2]);
        gamma.writeAsBytesSync(<int>[3]);
        final store = await _storeWith(<ModProfile>[
          _profile(id: 'p1', name: 'Main Forge', folder: dir.path),
        ]);
        await _pumpApp(tester, cloud: cloud, store: store);

        await tester.tap(find.byKey(const ValueKey('profile-p1')));
        await tester.pumpAndSettle();
        await _settleIo(tester);

        expect(find.text('alpha.jar'), findsOneWidget);
        expect(find.text('beta.jar.disabled'), findsOneWidget);
        expect(find.text('gamma.jar'), findsOneWidget);

        // Case-insensitive search narrows the list.
        await tester.enterText(
          find.byKey(const ValueKey('mods-search')),
          'GAM',
        );
        await tester.pumpAndSettle();
        expect(find.text('alpha.jar'), findsNothing);
        expect(find.text('beta.jar.disabled'), findsNothing);
        expect(find.text('gamma.jar'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('mods-search-clear')));
        await tester.pumpAndSettle();
        expect(find.text('alpha.jar'), findsOneWidget);
        expect(find.text('beta.jar.disabled'), findsOneWidget);

        // Enabled / Disabled filter chips.
        await tester.tap(find.byKey(const ValueKey('mods-filter-enabled')));
        await tester.pumpAndSettle();
        expect(find.text('alpha.jar'), findsOneWidget);
        expect(find.text('gamma.jar'), findsOneWidget);
        expect(find.text('beta.jar.disabled'), findsNothing);

        await tester.tap(find.byKey(const ValueKey('mods-filter-disabled')));
        await tester.pumpAndSettle();
        expect(find.text('beta.jar.disabled'), findsOneWidget);
        expect(find.text('alpha.jar'), findsNothing);

        await tester.tap(find.byKey(const ValueKey('mods-filter-all')));
        await tester.pumpAndSettle();
        expect(find.text('alpha.jar'), findsOneWidget);

        // Enable the disabled beta mod: renamed .jar.disabled -> .jar on disk.
        await tester.tap(
          find.byKey(const ValueKey('toggle-beta.jar.disabled')),
        );
        await _settleIo(tester);
        expect(
          File('${dir.path}${Platform.pathSeparator}beta.jar').existsSync(),
          isTrue,
        );
        expect(
          File(
            '${dir.path}${Platform.pathSeparator}beta.jar.disabled',
          ).existsSync(),
          isFalse,
        );
        expect(find.text('beta.jar'), findsOneWidget);
        expect(find.text('beta.jar.disabled'), findsNothing);

        // Disable alpha: renamed .jar -> .jar.disabled on disk.
        await tester.tap(find.byKey(const ValueKey('toggle-alpha.jar')));
        await _settleIo(tester);
        expect(
          File('${dir.path}${Platform.pathSeparator}alpha.jar').existsSync(),
          isFalse,
        );
        expect(
          File(
            '${dir.path}${Platform.pathSeparator}alpha.jar.disabled',
          ).existsSync(),
          isTrue,
        );
        expect(find.text('alpha.jar.disabled'), findsOneWidget);
        expect(find.text('alpha.jar'), findsNothing);

        // The Disabled filter now matches both disabled files.
        await tester.tap(find.byKey(const ValueKey('mods-filter-disabled')));
        await tester.pumpAndSettle();
        expect(find.text('alpha.jar.disabled'), findsOneWidget);
        expect(find.text('beta.jar.disabled'), findsNothing);

        // Deleting the profile from detail keeps every mod file on disk.
        await tester.tap(find.byKey(const ValueKey('profile-more-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete profile'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('delete-profile-confirm')));
        await tester.pumpAndSettle();
        expect(store.profiles, isEmpty);
        expect(
          File(
            '${dir.path}${Platform.pathSeparator}alpha.jar.disabled',
          ).existsSync(),
          isTrue,
        );
        expect(
          File('${dir.path}${Platform.pathSeparator}beta.jar').existsSync(),
          isTrue,
        );
        expect(
          find.textContaining('mods folder was not changed'),
          findsOneWidget,
        );
      },
    );
  });

  group('Phase 4 history', () {
    testWidgets(
      'history shows sent/received statuses and clears only old completed records',
      (tester) async {
        final cloud = FakeCloudService();
        final now = DateTime.now().toUtc();
        final old = now.subtract(const Duration(days: 9));
        final fresh = now.subtract(const Duration(days: 1));

        TransferHistoryEntry received(
          String transferId,
          String rowId,
          String fileName,
          RecipientStatus status,
          DateTime createdAt,
        ) {
          return TransferHistoryEntry(
            transferId: transferId,
            recipientRowId: rowId,
            direction: TransferDirection.received,
            fileName: fileName,
            fileSize: 2048,
            loader: 'Forge',
            mcVersion: '1.20.1',
            counterpartUsername: 'bob',
            status: status,
            createdAt: createdAt,
          );
        }

        TransferHistoryEntry sent(
          String transferId,
          String fileName,
          String recipient,
          RecipientStatus status,
        ) {
          return TransferHistoryEntry(
            transferId: transferId,
            direction: TransferDirection.sent,
            fileName: fileName,
            fileSize: 2048,
            loader: 'Forge',
            mcVersion: '1.20.1',
            counterpartUsername: recipient,
            status: status,
            groupName: 'Survival Crew',
            createdAt: old,
          );
        }

        cloud.historyEntries.addAll(<TransferHistoryEntry>[
          received(
            't-old-done',
            'r-old-done',
            'old_done.jar',
            RecipientStatus.accepted,
            old,
          ),
          received(
            't-old-rejected',
            'r-old-rejected',
            'old_rejected.jar',
            RecipientStatus.rejected,
            old,
          ),
          received(
            't-old-pending',
            'r-old-pending',
            'old_pending.jar',
            RecipientStatus.pending,
            old,
          ),
          sent(
            't-sent-done',
            'old_sent_done.jar',
            'carol',
            RecipientStatus.accepted,
          ),
          sent(
            't-sent-done',
            'old_sent_done.jar',
            'dave',
            RecipientStatus.rejected,
          ),
          sent(
            't-sent-pending',
            'old_sent_pending.jar',
            'carol',
            RecipientStatus.accepted,
          ),
          sent(
            't-sent-pending',
            'old_sent_pending.jar',
            'dave',
            RecipientStatus.pending,
          ),
          received(
            't-fresh',
            'r-fresh',
            'fresh.jar',
            RecipientStatus.accepted,
            fresh,
          ),
        ]);

        final store = await _storeWith(const <ModProfile>[]);
        await _pumpApp(tester, cloud: cloud, store: store);

        await tester.tap(find.byKey(const ValueKey('open-history')));
        await tester.pumpAndSettle();
        expect(find.text('Transfer History'), findsOneWidget);
        expect(cloud.fetchHistoryCalls, 1);
        expect(find.text('old_done.jar'), findsOneWidget);
        expect(find.text('old_rejected.jar'), findsOneWidget);
        expect(find.text('old_pending.jar'), findsOneWidget);
        expect(find.text('old_sent_done.jar'), findsNWidgets(2));
        expect(find.text('old_sent_pending.jar'), findsNWidgets(2));
        expect(find.text('fresh.jar'), findsOneWidget);
        expect(find.text('Sent to @carol · Survival Crew'), findsNWidgets(2));
        expect(find.text('Sent to @dave · Survival Crew'), findsNWidgets(2));
        expect(find.text('Received from @bob'), findsNWidgets(4));
        expect(find.text('Accepted'), findsNWidgets(4));
        expect(find.text('Rejected'), findsNWidgets(2));
        expect(find.text('Pending'), findsNWidgets(2));
        expect(find.textContaining('2.0 KB'), findsNWidgets(8));

        // Cancel leaves everything in place.
        await tester.tap(find.byKey(const ValueKey('history-clear-old')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('history-clear-dialog')),
          findsOneWidget,
        );
        expect(find.textContaining('older than 7 days'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('history-clear-cancel')));
        await tester.pumpAndSettle();
        expect(cloud.clearOldHistoryCalls, 0);
        expect(find.text('old_done.jar'), findsOneWidget);

        // Confirm clears old accepted/rejected records only.
        await tester.tap(find.byKey(const ValueKey('history-clear-old')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('history-clear-confirm')));
        await tester.pumpAndSettle();

        expect(cloud.clearOldHistoryCalls, 1);
        expect(cloud.historyEntries, hasLength(4));
        expect(find.text('Cleared 4 old history records.'), findsOneWidget);
        expect(cloud.fetchHistoryCalls, greaterThanOrEqualTo(2));
        expect(find.text('old_done.jar'), findsNothing);
        expect(find.text('old_rejected.jar'), findsNothing);
        expect(find.text('old_sent_done.jar'), findsNothing);
        expect(find.text('old_pending.jar'), findsOneWidget);
        expect(find.text('old_sent_pending.jar'), findsNWidgets(2));
        expect(find.text('fresh.jar'), findsOneWidget);
      },
    );
  });

  group('Phase 5/6 LAN session sharing', () {
    GroupDetail makeDetail({String createdBy = 'u-alice'}) {
      return GroupDetail(
        group: GroupInfo(
          id: 'g1',
          name: 'Survival Crew',
          inviteCode: 'AB2CD',
          createdBy: createdBy,
          memberCount: 2,
        ),
        members: const <GroupMember>[
          GroupMember(id: 'u-alice', username: 'alice'),
          GroupMember(id: 'u-bob', username: 'bob'),
        ],
        transfers: const <GroupTransfer>[],
      );
    }

    LanSession session({
      String hostId = 'u-bob',
      String address = 'bore.pub:34812',
      String? note = '1.20.1 Fabric',
      bool isActive = true,
      String? mcVersion,
      String? loader,
      List<String> requiredMods = const <String>[],
    }) {
      return LanSession(
        groupId: 'g1',
        hostId: hostId,
        address: address,
        note: note,
        isActive: isActive,
        updatedAt: DateTime.utc(2026, 12, 30, 12),
        mcVersion: mcVersion,
        loader: loader,
        requiredMods: requiredMods,
      );
    }

    String addressText(WidgetTester tester) {
      return tester
          .widget<SelectableText>(find.byKey(const ValueKey('lan-address')))
          .data!;
    }

    LanTunnelService tunnelWith(
      _FakeLanBoreClient client, {
      bool foregroundGranted = true,
      void Function()? onForegroundStart,
      void Function()? onForegroundStop,
    }) {
      return LanTunnelService(
        boreClientFactory:
            ({required int localPort, String? host, int? controlPort}) =>
                client,
        foregroundServiceStart: (address) async {
          onForegroundStart?.call();
          return foregroundGranted;
        },
        foregroundServiceStop: () async {
          onForegroundStop?.call();
        },
      );
    }

    testWidgets(
      'empty card opens Host LAN; manual address sharing starts session',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = makeDetail();
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;

        await _pumpGroupDetail(tester, cloud: cloud);
        expect(find.byKey(const ValueKey('lan-card')), findsOneWidget);
        expect(find.text('LAN Session'), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-host-button')), findsOneWidget);
        expect(find.text('Host LAN'), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-address')), findsNothing);
        expect(find.byKey(const ValueKey('lan-stop-hosting')), findsNothing);
        expect(cloud.fetchLanSessionCalls, 1);
        expect(cloud.lanSubscribeCalls, 1);
        expect(cloud.lanSessionListeners, hasLength(1));

        await tester.tap(find.byKey(const ValueKey('lan-host-button')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('lan-session-dialog')),
          findsOneWidget,
        );
        expect(find.text('Host LAN Session'), findsOneWidget);
        // ZeroTier is the primary/default section; bore + manual are collapsed.
        expect(
          find.byKey(const ValueKey('lan-zerotier-section')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('lan-zerotier-ip-field')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('lan-port-field')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('lan-share-zerotier')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('lan-zerotier-network-id-field')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('lan-test-port')), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-note-field')), findsOneWidget);
        expect(
          find.text('Alternative Methods (playit.gg / Custom bore relay)'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('lan-start-tunnel')), findsNothing);
        expect(find.byKey(const ValueKey('lan-battery-note')), findsNothing);
        expect(
          find.byKey(const ValueKey('lan-manual-address-field')),
          findsNothing,
        );
        await tester.tap(
          find.text('Alternative Methods (playit.gg / Custom bore relay)'),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('lan-start-tunnel')), findsOneWidget);
        expect(find.text('Start Tunnel'), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-battery-note')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('lan-manual-address-field')),
          findsOneWidget,
        );
        expect(find.text('Or share address manually'), findsOneWidget);

        // Invalid manual address stays inline and never reaches the cloud.
        await tester.tap(find.byKey(const ValueKey('lan-share-manual')));
        await tester.pumpAndSettle();
        expect(
          find.text('Enter the public address (host:port).'),
          findsOneWidget,
        );
        expect(cloud.startLanSessionCalls, 0);

        await tester.enterText(
          find.byKey(const ValueKey('lan-manual-address-field')),
          '  play.example.net:25565  ',
        );
        await tester.enterText(
          find.byKey(const ValueKey('lan-note-field')),
          '  1.20.1 Fabric  ',
        );
        await tester.tap(find.byKey(const ValueKey('lan-share-manual')));
        await tester.pumpAndSettle();

        final started = cloud.startedLanSessions.single;
        expect(started.groupId, 'g1');
        expect(started.address, 'play.example.net:25565');
        expect(started.note, '1.20.1 Fabric');
        expect(started.mcVersion, isNull);
        expect(started.loader, isNull);
        expect(started.requiredMods, isEmpty);
        expect(find.byKey(const ValueKey('lan-session-dialog')), findsNothing);
        expect(addressText(tester), 'play.example.net:25565');
        expect(find.text('Hosted by @alice'), findsOneWidget);
        expect(find.text('1.20.1 Fabric'), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-copy-ip')), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-stop-hosting')), findsOneWidget);
        expect(
          find.text('LAN session is live at play.example.net:25565.'),
          findsOneWidget,
        );

        // The host can stop hosting: DB row deleted and card returns to empty.
        await tester.tap(find.byKey(const ValueKey('lan-stop-hosting')));
        await tester.pumpAndSettle();
        expect(cloud.stoppedLanSessions, ['g1']);
        expect(find.byKey(const ValueKey('lan-address')), findsNothing);
        expect(find.byKey(const ValueKey('lan-host-button')), findsOneWidget);
        expect(find.text('LAN session stopped.'), findsOneWidget);

        // Leaving the screen unsubscribes the LAN Realtime channel.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(cloud.lanUnsubscribeCalls, 1);
        expect(cloud.lanSessionListeners, isEmpty);
      },
    );

    testWidgets(
      'active card shows address, host, note and Copy IP; non-host sees no Stop Hosting',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = makeDetail(createdBy: 'u-bob');
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        cloud.lanSession = session();

        await _pumpGroupDetail(tester, cloud: cloud);
        expect(addressText(tester), 'bore.pub:34812');
        expect(find.text('Hosted by @bob'), findsOneWidget);
        expect(find.text('1.20.1 Fabric'), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-copy-ip')), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-host-button')), findsNothing);
        expect(find.byKey(const ValueKey('lan-stop-hosting')), findsNothing);

        String? copied;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );

        await tester.tap(find.byKey(const ValueKey('lan-copy-ip')));
        await tester.pumpAndSettle();
        expect(copied, 'bore.pub:34812');
        expect(find.text('LAN address bore.pub:34812 copied.'), findsOneWidget);
        await _finishSnackBar(tester);

        // A Realtime delete removes the card instantly without refetching.
        cloud.lanSession = null;
        cloud.emitLanSession(null);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('lan-address')), findsNothing);
        expect(find.byKey(const ValueKey('lan-stop-hosting')), findsNothing);
        expect(find.byKey(const ValueKey('lan-host-button')), findsOneWidget);
        expect(cloud.fetchLanSessionCalls, 1);
      },
    );

    testWidgets(
      'ZeroTier LAN session shows ZeroTier badge, Network ID copy and Help',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = makeDetail(createdBy: 'u-bob');
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        cloud.lanSession = session(
          address: '10.147.20.5:25565',
          hostId: 'u-bob',
          note: 'ZT:0123456789abcdef | 1.20.1 Fabric',
        );
        final opened = <({Uri url, LaunchMode mode})>[];
        Future<bool> openUrl(Uri url, LaunchMode mode) async {
          opened.add((url: url, mode: mode));
          return true;
        }

        await _pumpGroupDetail(tester, cloud: cloud, openUrl: openUrl);
        expect(addressText(tester), '10.147.20.5:25565');
        expect(
          find.byKey(const ValueKey('lan-zerotier-badge')),
          findsOneWidget,
        );
        expect(find.text('ZeroTier'), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-copy-ip')), findsOneWidget);
        expect(
          find.textContaining('Network ID: 0123456789abcdef'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('lan-copy-network-id')),
          findsOneWidget,
        );
        // The marker is stripped and the human note stays visible.
        expect(find.text('1.20.1 Fabric'), findsOneWidget);
        expect(find.textContaining('ZT:'), findsNothing);
        expect(find.byKey(const ValueKey('lan-need-zerotier')), findsOneWidget);

        String? copied;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await tester.tap(find.byKey(const ValueKey('lan-copy-network-id')));
        await tester.pumpAndSettle();
        expect(copied, '0123456789abcdef');
        expect(
          find.text('Network ID 0123456789abcdef copied.'),
          findsOneWidget,
        );
        await _finishSnackBar(tester);

        await tester.tap(find.byKey(const ValueKey('lan-need-zerotier')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('zerotier-install-dialog')),
          findsOneWidget,
        );
        expect(find.textContaining('Wi-Fi & 4G'), findsOneWidget);
        // Cancel never launches a URL.
        await tester.tap(find.byKey(const ValueKey('zerotier-install-cancel')));
        await tester.pumpAndSettle();
        expect(opened, isEmpty);

        await tester.tap(find.byKey(const ValueKey('lan-need-zerotier')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('zerotier-install-download')),
        );
        await tester.pumpAndSettle();
        expect(opened, hasLength(1));
        expect(opened.single.url.toString(), zeroTierAndroidUrl);
        expect(opened.single.mode, LaunchMode.externalApplication);
      },
    );

    testWidgets(
      'non-ZeroTier LAN session hides ZeroTier badge, keeps Need ZeroTier help',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = makeDetail(createdBy: 'u-bob');
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        cloud.lanSession = session(address: 'bore.pub:34812');

        await _pumpGroupDetail(tester, cloud: cloud);
        expect(find.byKey(const ValueKey('lan-zerotier-badge')), findsNothing);
        expect(find.byKey(const ValueKey('lan-need-zerotier')), findsOneWidget);
      },
    );

    testWidgets('session host and group owner both see Stop Hosting', (
      tester,
    ) async {
      // Alice hosts the session in Bob's group: host (not owner) can stop.
      final hostCloud = FakeCloudService();
      final hostedDetail = makeDetail(createdBy: 'u-bob');
      hostCloud.groups.add(hostedDetail.group);
      hostCloud.groupDetail = hostedDetail;
      hostCloud.lanSession = session(hostId: 'u-alice');
      await _pumpGroupDetail(tester, cloud: hostCloud);
      expect(find.byKey(const ValueKey('lan-stop-hosting')), findsOneWidget);
      expect(find.text('Stop Hosting'), findsOneWidget);
      expect(find.text('Hosted by @alice'), findsOneWidget);

      // Alice owns the group but Bob hosts: the owner can still stop it.
      final ownerCloud = FakeCloudService();
      final ownedDetail = makeDetail(createdBy: 'u-alice');
      ownerCloud.groups.add(ownedDetail.group);
      ownerCloud.groupDetail = ownedDetail;
      ownerCloud.lanSession = session(hostId: 'u-bob');
      await _pumpGroupDetail(tester, cloud: ownerCloud);
      expect(find.byKey(const ValueKey('lan-stop-hosting')), findsOneWidget);
      expect(find.text('Hosted by @bob'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('lan-stop-hosting')));
      await tester.pumpAndSettle();
      expect(ownerCloud.stoppedLanSessions, ['g1']);
      expect(find.byKey(const ValueKey('lan-host-button')), findsOneWidget);
    });

    testWidgets('Realtime insert, update and inactive events update the card', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      final detail = makeDetail(createdBy: 'u-bob');
      cloud.groups.add(detail.group);
      cloud.groupDetail = detail;

      await _pumpGroupDetail(tester, cloud: cloud);
      expect(find.byKey(const ValueKey('lan-host-button')), findsOneWidget);
      expect(cloud.fetchLanSessionCalls, 1);

      // INSERT
      final inserted = session();
      cloud.lanSession = inserted;
      cloud.emitLanSession(inserted);
      await tester.pumpAndSettle();
      expect(addressText(tester), 'bore.pub:34812');
      expect(find.text('Hosted by @bob'), findsOneWidget);
      expect(find.byKey(const ValueKey('lan-host-button')), findsNothing);

      // UPDATE: new address and note appear immediately.
      final updated = session(address: 'bore.pub:40000', note: '1.21 Fabric');
      cloud.lanSession = updated;
      cloud.emitLanSession(updated);
      await tester.pumpAndSettle();
      expect(addressText(tester), 'bore.pub:40000');
      expect(find.text('1.21 Fabric'), findsOneWidget);
      expect(find.text('1.20.1 Fabric'), findsNothing);

      // Inactive / DELETE: the session disappears, Host LAN returns.
      cloud.emitLanSession(session(isActive: false));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('lan-address')), findsNothing);
      expect(find.byKey(const ValueKey('lan-host-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('lan-stop-hosting')), findsNothing);
      expect(cloud.fetchLanSessionCalls, 1);
    });

    testWidgets(
      'Host LAN defaults to ZeroTier, shows install prompt, tests port and shares ZeroTier IP',
      (tester) async {
        SharedPreferencesAsyncPlatform.instance =
            InMemorySharedPreferencesAsync.empty();
        final defaultsStore = LanDefaultsStore(
          preferences: SharedPreferencesAsync(),
        );
        final cloud = FakeCloudService();
        final detail = makeDetail();
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        final opened = <({Uri url, LaunchMode mode})>[];
        var openResult = true;
        Future<bool> openUrl(Uri url, LaunchMode mode) async {
          opened.add((url: url, mode: mode));
          return openResult;
        }

        final testedPorts = <int>[];
        var reachable = true;
        Future<bool> testPort(int port) async {
          testedPorts.add(port);
          return reachable;
        }

        await _pumpGroupDetail(
          tester,
          cloud: cloud,
          detectZeroTierIp: () async => null,
          openUrl: openUrl,
          testLanPort: testPort,
          lanDefaultsStore: defaultsStore,
        );
        await tester.tap(find.byKey(const ValueKey('lan-host-button')));
        await tester.pumpAndSettle();

        // ZeroTier section is visible and primary; alternatives collapsed.
        expect(
          find.byKey(const ValueKey('lan-zerotier-section')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('lan-zerotier-status')),
          findsOneWidget,
        );
        expect(find.text('ZeroTier Not Detected'), findsOneWidget);
        expect(find.textContaining('free (no credit card)'), findsOneWidget);
        expect(find.textContaining('Wi-Fi & 4G'), findsOneWidget);
        expect(find.textContaining('1.12.2, 1.16.4'), findsOneWidget);
        expect(find.textContaining('Layer 2 LAN discovery'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('lan-zerotier-install')),
          findsOneWidget,
        );
        expect(find.text('Install ZeroTier'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('lan-zerotier-guide')),
          findsOneWidget,
        );
        expect(
          find.textContaining('Open ZeroTier & join the same Network ID'),
          findsOneWidget,
        );
        expect(
          find.text('In Minecraft, click Open to LAN and note the port.'),
          findsOneWidget,
        );
        expect(find.textContaining('Share LAN Session'), findsWidgets);
        expect(
          find.byKey(const ValueKey('lan-zerotier-network-id-field')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('lan-test-port')), findsOneWidget);
        expect(
          find.text('Connection timed out? / Firewall help'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('lan-alternative-methods')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('lan-start-tunnel')), findsNothing);
        expect(
          find.text('Alternative Methods (playit.gg / Custom bore relay)'),
          findsOneWidget,
        );
        expect(
          tester
              .widget<SelectableText>(
                find.byKey(const ValueKey('lan-zerotier-preview-text')),
              )
              .data,
          '10.x.x.x:54321',
        );

        // Install prompt targets Android (Google Play) with Cancel/Download.
        await tester.tap(find.byKey(const ValueKey('lan-zerotier-install')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('zerotier-install-dialog')),
          findsOneWidget,
        );
        expect(find.textContaining('Android (Google Play)'), findsOneWidget);
        expect(find.textContaining('open Google Play'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('zerotier-install-cancel')),
          findsOneWidget,
        );
        expect(find.text('Cancel'), findsWidgets);
        expect(find.text('Download Now'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('zerotier-install-cancel')));
        await tester.pumpAndSettle();
        expect(opened, isEmpty);

        // Failed launch falls back to a friendly snackbar containing the URL.
        openResult = false;
        await tester.tap(find.byKey(const ValueKey('lan-zerotier-install')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('zerotier-install-download')),
        );
        await tester.pumpAndSettle();
        expect(opened.single.url.toString(), zeroTierAndroidUrl);
        expect(opened.single.mode, LaunchMode.externalApplication);
        expect(find.textContaining(zeroTierAndroidUrl), findsOneWidget);
        await _finishSnackBar(tester);

        // Invalid IP is rejected inline.
        await tester.enterText(
          find.byKey(const ValueKey('lan-zerotier-ip-field')),
          'not-an-ip',
        );
        await tester.enterText(
          find.byKey(const ValueKey('lan-port-field')),
          '25565',
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('lan-share-zerotier')));
        await tester.pumpAndSettle();
        expect(
          find.text('Enter a valid IPv4 address (e.g. 10.147.20.5).'),
          findsOneWidget,
        );
        expect(cloud.startLanSessionCalls, 0);

        // Private subnet IPs are accepted and the port test reflects local
        // reachability.
        await tester.enterText(
          find.byKey(const ValueKey('lan-zerotier-ip-field')),
          '192.168.1.5',
        );
        await tester.pump();
        expect(
          tester
              .widget<SelectableText>(
                find.byKey(const ValueKey('lan-zerotier-preview-text')),
              )
              .data,
          '192.168.1.5:25565',
        );
        await tester.tap(find.byKey(const ValueKey('lan-test-port')));
        await tester.pumpAndSettle();
        expect(testedPorts, <int>[25565]);
        expect(
          find.text('Port 25565 is reachable on 127.0.0.1'),
          findsOneWidget,
        );
        reachable = false;
        await tester.tap(find.byKey(const ValueKey('lan-test-port')));
        await tester.pumpAndSettle();
        expect(testedPorts, <int>[25565, 25565]);
        expect(find.text('Nothing is listening on port 25565'), findsOneWidget);

        // Invalid Network ID is rejected inline.
        await tester.enterText(
          find.byKey(const ValueKey('lan-zerotier-network-id-field')),
          'nothex',
        );
        await tester.tap(find.byKey(const ValueKey('lan-share-zerotier')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Enter a valid 16-character ZeroTier Network ID'),
          findsOneWidget,
        );
        expect(cloud.startLanSessionCalls, 0);

        // Valid ZeroTier IP + Network ID + port shares via the existing LAN
        // session flow and persists the last-used values locally.
        await tester.enterText(
          find.byKey(const ValueKey('lan-zerotier-ip-field')),
          '10.147.20.5',
        );
        await tester.enterText(
          find.byKey(const ValueKey('lan-zerotier-network-id-field')),
          '0123456789abcdef',
        );
        await tester.pump();
        expect(
          tester
              .widget<SelectableText>(
                find.byKey(const ValueKey('lan-zerotier-preview-text')),
              )
              .data,
          '10.147.20.5:25565',
        );
        await tester.tap(find.byKey(const ValueKey('lan-share-zerotier')));
        await tester.pumpAndSettle();
        final started = cloud.startedLanSessions.single;
        expect(started.address, '10.147.20.5:25565');
        expect(started.note, 'ZT:0123456789abcdef');
        expect(started.groupId, 'g1');
        expect(addressText(tester), '10.147.20.5:25565');
        expect(
          find.byKey(const ValueKey('lan-zerotier-badge')),
          findsOneWidget,
        );
        expect(
          find.textContaining('Network ID: 0123456789abcdef'),
          findsOneWidget,
        );
        final saved = await defaultsStore.load();
        expect(saved.port, 25565);
        expect(saved.networkId, '0123456789abcdef');
      },
    );

    testWidgets('Host LAN dialog restores last-used port and Network ID', (
      tester,
    ) async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final defaultsStore = LanDefaultsStore(
        preferences: SharedPreferencesAsync(),
      );
      await defaultsStore.save(port: 45678, networkId: 'abcdef0123456789');
      final cloud = FakeCloudService();
      final detail = makeDetail();
      cloud.groups.add(detail.group);
      cloud.groupDetail = detail;

      await _pumpGroupDetail(
        tester,
        cloud: cloud,
        detectZeroTierIp: () async => null,
        lanDefaultsStore: defaultsStore,
      );
      await tester.tap(find.byKey(const ValueKey('lan-host-button')));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('lan-port-field')))
            .controller
            ?.text,
        '45678',
      );
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('lan-zerotier-network-id-field')),
            )
            .controller
            ?.text,
        'abcdef0123456789',
      );
      expect(
        tester
            .widget<SelectableText>(
              find.byKey(const ValueKey('lan-zerotier-preview-text')),
            )
            .data,
        '10.x.x.x:45678',
      );
    });

    testWidgets(
      'Host LAN detects local ZeroTier IP, refreshes it and opens Windows download page',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          final cloud = FakeCloudService();
          final detail = makeDetail();
          cloud.groups.add(detail.group);
          cloud.groupDetail = detail;
          var detectionCalls = 0;
          final opened = <({Uri url, LaunchMode mode})>[];
          await _pumpGroupDetail(
            tester,
            cloud: cloud,
            detectZeroTierIp: () async {
              detectionCalls++;
              return detectionCalls == 1 ? '10.147.20.5' : '10.147.20.9';
            },
            openUrl: (url, mode) async {
              opened.add((url: url, mode: mode));
              return true;
            },
          );
          await tester.tap(find.byKey(const ValueKey('lan-host-button')));
          await tester.pumpAndSettle();

          expect(find.text('ZeroTier Connected'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('lan-zerotier-detected-ip')),
            findsOneWidget,
          );
          expect(find.text('10.147.20.5'), findsWidgets);
          expect(
            tester
                .widget<TextField>(
                  find.byKey(const ValueKey('lan-zerotier-ip-field')),
                )
                .controller
                ?.text,
            '10.147.20.5',
          );
          expect(find.byKey(const ValueKey('lan-zerotier-hint')), findsNothing);
          expect(find.text('Install ZeroTier'), findsOneWidget);

          // Refresh button re-runs detection and updates the field.
          await tester.tap(find.byKey(const ValueKey('lan-zerotier-refresh')));
          await tester.pumpAndSettle();
          expect(detectionCalls, 2);
          expect(find.text('10.147.20.9'), findsWidgets);
          expect(
            tester
                .widget<TextField>(
                  find.byKey(const ValueKey('lan-zerotier-ip-field')),
                )
                .controller
                ?.text,
            '10.147.20.9',
          );

          // Windows target: official download page.
          await tester.tap(find.byKey(const ValueKey('lan-zerotier-install')));
          await tester.pumpAndSettle();
          expect(find.text('Install ZeroTier (Windows (PC))'), findsOneWidget);
          expect(
            find.textContaining('official ZeroTier download page'),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const ValueKey('zerotier-install-download')),
          );
          await tester.pumpAndSettle();
          expect(opened.single.url.toString(), zeroTierWindowsUrl);
          expect(opened.single.mode, LaunchMode.externalApplication);

          // Windows firewall help shows the PowerShell fix and copies it.
          await tester.tap(find.text('Connection timed out? / Firewall help'));
          await tester.pumpAndSettle();
          expect(find.textContaining('javaw.exe'), findsOneWidget);
          expect(find.textContaining('firewall.cpl'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('lan-firewall-command')),
            findsOneWidget,
          );
          String? copied;
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(SystemChannels.platform, (
            call,
          ) async {
            if (call.method == 'Clipboard.setData') {
              copied =
                  (call.arguments as Map<Object?, Object?>)['text'] as String?;
            }
            return null;
          });
          addTearDown(
            () => messenger.setMockMethodCallHandler(
              SystemChannels.platform,
              null,
            ),
          );
          await tester.tap(find.byKey(const ValueKey('lan-copy-firewall-fix')));
          await tester.pumpAndSettle();
          expect(copied, zeroTierFirewallFixCommand);
          expect(
            copied,
            'Get-NetConnectionProfile | Where-Object '
            '{\$_.InterfaceAlias -like "*ZeroTier*"} | '
            'Set-NetConnectionProfile -NetworkCategory Private',
          );
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'Host LAN dialog shows LAN Port + Start Tunnel on Android and Windows',
      (tester) async {
        // Isolate persisted LAN defaults from earlier dialog tests.
        SharedPreferencesAsyncPlatform.instance =
            InMemorySharedPreferencesAsync.empty();
        // Android (default test platform): dialog fields + battery note.
        final cloud = FakeCloudService();
        final detail = makeDetail();
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        await _pumpGroupDetail(tester, cloud: cloud);
        await tester.tap(find.byKey(const ValueKey('lan-host-button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('lan-port-field')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('lan-zerotier-section')),
          findsOneWidget,
        );
        await tester.tap(
          find.text('Alternative Methods (playit.gg / Custom bore relay)'),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('lan-start-tunnel')), findsOneWidget);
        expect(find.text('Start Tunnel'), findsOneWidget);
        expect(find.text('Or share address manually'), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-battery-note')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('lan-dialog-cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('lan-session-dialog')), findsNothing);

        // Windows: same port + Start Tunnel, no Android battery note; starting
        // a tunnel through the injected pure-Dart client works.
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          final winCloud = FakeCloudService();
          final winDetail = makeDetail();
          winCloud.groups.add(winDetail.group);
          winCloud.groupDetail = winDetail;
          final client = _FakeLanBoreClient(
            localPort: 25565,
            addressToReturn: 'bore.pub:51234',
          );
          await _pumpGroupDetail(
            tester,
            cloud: winCloud,
            tunnelService: tunnelWith(client),
          );
          await tester.tap(find.byKey(const ValueKey('lan-host-button')));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('lan-port-field')), findsOneWidget);
          await tester.tap(
            find.text('Alternative Methods (playit.gg / Custom bore relay)'),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('lan-start-tunnel')),
            findsOneWidget,
          );
          expect(find.text('Start Tunnel'), findsOneWidget);
          expect(find.byKey(const ValueKey('lan-battery-note')), findsNothing);

          await tester.tap(find.byKey(const ValueKey('lan-start-tunnel')));
          await tester.pumpAndSettle();
          expect(find.text('Enter the Minecraft LAN port.'), findsOneWidget);
          expect(winCloud.startLanSessionCalls, 0);

          await tester.enterText(
            find.byKey(const ValueKey('lan-port-field')),
            '25565',
          );
          await tester.tap(find.byKey(const ValueKey('lan-start-tunnel')));
          await tester.pumpAndSettle();
          expect(client.startCalls, 1);
          final started = winCloud.startedLanSessions.single;
          expect(started.groupId, 'g1');
          expect(started.address, 'bore.pub:51234');
          expect(started.requiredMods, isEmpty);
          expect(addressText(tester), 'bore.pub:51234');
          expect(find.text('Hosted by @alice'), findsOneWidget);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'Host LAN dialog shows relay status, saves/resets custom relay and keeps manual share usable offline',
      (tester) async {
        SharedPreferencesAsyncPlatform.instance =
            InMemorySharedPreferencesAsync.empty();
        final prefs = SharedPreferencesAsync();
        final relayStore = BoreRelayStore(preferences: prefs);
        final cloud = FakeCloudService();
        final detail = makeDetail();
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        cloud.configuredBoreRelays = const <BoreRelay>[
          BoreRelay(host: 'remote.example.com', port: 7000),
        ];
        var online = true;
        final probed = <BoreRelay>[];
        Future<RelayProbeResult> fakeProbe(BoreRelay relay) async {
          probed.add(relay);
          if (online) {
            return RelayProbeResult(
              relay: relay,
              isReachable: true,
              latencyMs: 120,
            );
          }
          return RelayProbeResult(
            relay: relay,
            isReachable: false,
            error: 'connection refused',
          );
        }

        await _pumpGroupDetail(
          tester,
          cloud: cloud,
          boreRelayStore: relayStore,
          relayProbe: fakeProbe,
        );
        await tester.tap(find.byKey(const ValueKey('lan-host-button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.text('Alternative Methods (playit.gg / Custom bore relay)'),
        );
        await tester.pumpAndSettle();

        expect(find.text('Relay Server'), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-relay-active')), findsOneWidget);
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('lan-relay-active')))
              .data,
          'remote.example.com:7000',
        );
        expect(find.text('Online (120 ms)'), findsOneWidget);
        expect(
          probed.last,
          const BoreRelay(host: 'remote.example.com', port: 7000),
        );

        // Invalid custom relay stays inline and is not persisted.
        await tester.enterText(
          find.byKey(const ValueKey('lan-relay-field')),
          'http://bad.example.com:7835',
        );
        await tester.tap(find.byKey(const ValueKey('lan-relay-save')));
        await tester.pumpAndSettle();
        expect(find.textContaining('Enter only host:port'), findsOneWidget);
        expect(await relayStore.load(), isNull);

        // Saving a valid custom relay overrides the remote list and persists.
        await tester.enterText(
          find.byKey(const ValueKey('lan-relay-field')),
          '  tcp://Relay.Example.com:9000 ',
        );
        await tester.tap(find.byKey(const ValueKey('lan-relay-save')));
        await _settleIo(tester);
        expect((await relayStore.load())?.endpoint, 'relay.example.com:9000');
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('lan-relay-active')))
              .data,
          'relay.example.com:9000',
        );
        expect(
          probed.last,
          const BoreRelay(host: 'relay.example.com', port: 9000),
        );

        // Recheck can report offline and shows the manual fallback hint without
        // blocking manual address entry.
        online = false;
        await tester.tap(find.byKey(const ValueKey('lan-relay-recheck')));
        await tester.pumpAndSettle();
        expect(find.text('Offline / Unreachable'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('lan-relay-offline-hint')),
          findsOneWidget,
        );
        expect(find.textContaining('playit.gg and Tailscale'), findsOneWidget);
        expect(find.textContaining('1.12.2 / 1.16.4'), findsOneWidget);

        // Reset to default clears the override and falls back to remote list.
        await tester.tap(find.byKey(const ValueKey('lan-relay-reset')));
        await _settleIo(tester);
        expect(await relayStore.load(), isNull);
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('lan-relay-active')))
              .data,
          'remote.example.com:7000',
        );

        await tester.ensureVisible(
          find.byKey(const ValueKey('lan-manual-address-field')),
        );
        await tester.enterText(
          find.byKey(const ValueKey('lan-manual-address-field')),
          'manual.example.net:25565',
        );
        await tester.tap(find.byKey(const ValueKey('lan-share-manual')));
        await tester.pumpAndSettle();
        expect(
          cloud.startedLanSessions.single.address,
          'manual.example.net:25565',
        );
        expect(find.byKey(const ValueKey('lan-address')), findsOneWidget);
      },
    );

    testWidgets(
      'Host LAN dialog loads profile mods into Required Mods and starts with toggled selection',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = makeDetail();
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        final dir = _tempDir('lan_profile_prefill');
        File(
          '${dir.path}${Platform.pathSeparator}alpha.jar',
        ).writeAsBytesSync(<int>[1]);
        File(
          '${dir.path}${Platform.pathSeparator}beta.jar',
        ).writeAsBytesSync(<int>[2]);
        File(
          '${dir.path}${Platform.pathSeparator}gamma.jar.disabled',
        ).writeAsBytesSync(<int>[3]);
        final store = await _storeWith(<ModProfile>[
          _profile(id: 'p1', name: 'Main Forge', folder: dir.path),
        ]);
        final client = _FakeLanBoreClient(
          localPort: 25565,
          addressToReturn: 'bore.pub:40001',
        );

        await _pumpGroupDetail(
          tester,
          cloud: cloud,
          profiles: store,
          tunnelService: tunnelWith(client),
        );
        await tester.tap(find.byKey(const ValueKey('lan-host-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('lan-profile-picker')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Main Forge').last);
        await tester.pump();
        await _settleIo(tester);

        expect(
          tester
              .widget<TextField>(
                find.byKey(const ValueKey('lan-mc-version-field')),
              )
              .controller
              ?.text,
          '1.20.1',
        );
        expect(
          tester
              .widget<TextField>(find.byKey(const ValueKey('lan-loader-field')))
              .controller
              ?.text,
          'Forge',
        );
        expect(
          find.byKey(const ValueKey('lan-mod-chip-alpha.jar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('lan-mod-chip-beta.jar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('lan-mod-chip-gamma.jar.disabled')),
          findsNothing,
        );
        expect(find.text('2 of 2 selected'), findsOneWidget);

        // Exclude one mod, then exercise Select All / Clear and re-select one.
        await tester.tap(find.byKey(const ValueKey('lan-mod-chip-beta.jar')));
        await tester.pumpAndSettle();
        expect(find.text('1 of 2 selected'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('lan-mods-select-all')));
        await tester.pumpAndSettle();
        expect(find.text('2 of 2 selected'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('lan-mods-clear')));
        await tester.pumpAndSettle();
        expect(find.text('0 of 2 selected'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('lan-mod-chip-alpha.jar')));
        await tester.pumpAndSettle();
        expect(find.text('1 of 2 selected'), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey('lan-port-field')),
          '25565',
        );
        await tester.tap(
          find.text('Alternative Methods (playit.gg / Custom bore relay)'),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const ValueKey('lan-start-tunnel')),
        );
        await tester.tap(find.byKey(const ValueKey('lan-start-tunnel')));
        await tester.pump();
        // The active card starts comparing Required Mods against the real
        // temp profile folder, so let real dart:io finish.
        await _settleIo(tester);

        expect(client.startCalls, 1);
        final started = cloud.startedLanSessions.single;
        expect(started.groupId, 'g1');
        expect(started.address, 'bore.pub:40001');
        expect(started.mcVersion, '1.20.1');
        expect(started.loader, 'Forge');
        expect(started.requiredMods, <String>['alpha.jar']);
        expect(addressText(tester), 'bore.pub:40001');
        expect(find.text('Required Mods (1)'), findsOneWidget);
        expect(find.text('Forge'), findsOneWidget);
        expect(find.text('Minecraft 1.20.1'), findsOneWidget);
      },
    );

    testWidgets(
      'active Required Mods card shows Ready vs Missing/Disabled and Copy Missing',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = makeDetail(createdBy: 'u-bob');
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        final dir = _tempDir('lan_required_compare');
        File(
          '${dir.path}${Platform.pathSeparator}alpha.jar',
        ).writeAsBytesSync(<int>[1]);
        File(
          '${dir.path}${Platform.pathSeparator}beta.jar.disabled',
        ).writeAsBytesSync(<int>[2]);
        final store = await _storeWith(<ModProfile>[
          _profile(id: 'p1', name: 'Main Forge', folder: dir.path),
        ]);
        cloud.lanSession = session(
          note: null,
          mcVersion: '1.20.1',
          loader: 'Forge',
          requiredMods: const <String>['alpha.jar', 'beta.jar', 'gamma.jar'],
        );

        await _pumpGroupDetail(
          tester,
          cloud: cloud,
          profiles: store,
          settle: false,
        );
        await _settleIo(tester);

        expect(find.text('Required Mods (3)'), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-mods-status')), findsOneWidget);
        expect(find.text('Missing 1 / Disabled 1'), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-mods-ready')), findsNothing);
        expect(
          find.byKey(const ValueKey('lan-mod-badge-matched-alpha.jar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('lan-mod-badge-disabled-beta.jar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('lan-mod-badge-missing-gamma.jar')),
          findsOneWidget,
        );
        final dropdown = tester.widget<DropdownButton<String>>(
          find.byKey(const ValueKey('lan-compare-profile')),
        );
        expect(dropdown.value, 'p1');

        String? copied;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );

        await tester.tap(find.byKey(const ValueKey('lan-copy-missing')));
        await tester.pumpAndSettle();
        expect(copied, 'gamma.jar\nbeta.jar');
        expect(
          find.text('Copied 2 missing/disabled mod names.'),
          findsOneWidget,
        );
        await _finishSnackBar(tester);

        // A Realtime update requiring only the installed mod flips to Ready.
        final updated = session(
          note: null,
          mcVersion: '1.20.1',
          loader: 'Forge',
          requiredMods: const <String>['alpha.jar'],
        );
        cloud.lanSession = updated;
        cloud.emitLanSession(updated);
        await tester.pump();
        await _settleIo(tester);

        expect(find.text('Required Mods (1)'), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-mods-ready')), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-mods-status')), findsNothing);
        expect(find.text('Ready'), findsOneWidget);
      },
    );

    testWidgets(
      'unexpected tunnel disconnect clears session, stops FGS and removes DB row',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = makeDetail();
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        final client = _FakeLanBoreClient(localPort: 25565);
        var fgsStops = 0;
        final tunnel = tunnelWith(
          client,
          foregroundGranted: false,
          onForegroundStop: () => fgsStops++,
        );

        await _pumpGroupDetail(tester, cloud: cloud, tunnelService: tunnel);
        await tester.tap(find.byKey(const ValueKey('lan-host-button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('lan-port-field')),
          '25565',
        );
        await tester.tap(
          find.text('Alternative Methods (playit.gg / Custom bore relay)'),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const ValueKey('lan-start-tunnel')),
        );
        await tester.tap(find.byKey(const ValueKey('lan-start-tunnel')));
        await tester.pumpAndSettle();

        expect(addressText(tester), 'bore.pub:34812');
        expect(client.startCalls, 1);
        // FGS hook returned false -> battery hint + snackbar note.
        expect(find.byKey(const ValueKey('lan-battery-hint')), findsOneWidget);
        expect(
          find.textContaining(
            'LAN session is live at bore.pub:34812. Tip: exclude ModSync',
          ),
          findsOneWidget,
        );
        await _finishSnackBar(tester);

        client.triggerDisconnect('control closed');
        await tester.pump();
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('lan-address')), findsNothing);
        expect(find.byKey(const ValueKey('lan-host-button')), findsOneWidget);
        expect(find.byKey(const ValueKey('lan-battery-hint')), findsNothing);
        expect(
          find.textContaining('LAN tunnel disconnected: control closed'),
          findsOneWidget,
        );
        expect(cloud.stoppedLanSessions, ['g1']);
        expect(fgsStops, greaterThanOrEqualTo(1));
        expect(client.stopCalls, greaterThanOrEqualTo(1));
      },
    );

    testWidgets(
      'Enable Disabled renames .jar.disabled files and refreshes comparison',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = makeDetail(createdBy: 'u-bob');
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        final dir = _tempDir('lan_enable_disabled');
        final sep = Platform.pathSeparator;
        File('${dir.path}${sep}alpha.jar').writeAsBytesSync(<int>[1]);
        final disabledBeta = File('${dir.path}${sep}beta.jar.disabled')
          ..writeAsBytesSync(<int>[2]);
        final store = await _storeWith(<ModProfile>[
          _profile(id: 'p1', name: 'Main Forge', folder: dir.path),
        ]);
        cloud.lanSession = session(
          note: null,
          mcVersion: '1.20.1',
          loader: 'Forge',
          requiredMods: const <String>['alpha.jar', 'beta.jar'],
        );

        await _pumpGroupDetail(
          tester,
          cloud: cloud,
          profiles: store,
          settle: false,
        );
        await _settleIo(tester);

        expect(find.text('Missing 0 / Disabled 1'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('lan-enable-disabled')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('lan-enable-disabled')));
        await tester.pump();
        await _settleIo(tester);

        expect(disabledBeta.existsSync(), isFalse);
        expect(File('${dir.path}${sep}beta.jar').existsSync(), isTrue);
        expect(find.byKey(const ValueKey('lan-enable-disabled')), findsNothing);
        expect(find.byKey(const ValueKey('lan-mods-ready')), findsOneWidget);
        expect(find.text('Enabled 1 disabled mod.'), findsOneWidget);
      },
    );

    testWidgets(
      'Disable Selected temporarily disables checkbox-selected extras',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = makeDetail(createdBy: 'u-bob');
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        final dir = _tempDir('lan_disable_selected');
        final sep = Platform.pathSeparator;
        File('${dir.path}${sep}alpha.jar').writeAsBytesSync(<int>[1]);
        File('${dir.path}${sep}extra1.jar').writeAsBytesSync(<int>[2]);
        File('${dir.path}${sep}extra2.jar').writeAsBytesSync(<int>[3]);
        final store = await _storeWith(<ModProfile>[
          _profile(id: 'p1', name: 'Main Forge', folder: dir.path),
        ]);
        cloud.lanSession = session(
          note: null,
          mcVersion: '1.20.1',
          loader: 'Forge',
          requiredMods: const <String>['alpha.jar'],
        );

        await _pumpGroupDetail(
          tester,
          cloud: cloud,
          profiles: store,
          settle: false,
        );
        await _settleIo(tester);

        expect(find.text('Extras (2)'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('lan-extra-checkbox-extra1.jar')),
        );
        await tester.pump();
        expect(
          tester
              .widget<TextButton>(
                find.byKey(const ValueKey('lan-disable-selected')),
              )
              .onPressed,
          isNotNull,
        );
        await tester.tap(find.byKey(const ValueKey('lan-disable-selected')));
        await tester.pump();
        final disabledExtra = File('${dir.path}${sep}extra1.jar.disabled');
        for (var i = 0; i < 300 && !disabledExtra.existsSync(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await _settleIo(tester);

        expect(
          File('${dir.path}${sep}extra1.jar.disabled').existsSync(),
          isTrue,
        );
        expect(File('${dir.path}${sep}extra1.jar').existsSync(), isFalse);
        expect(File('${dir.path}${sep}extra2.jar').existsSync(), isTrue);
        expect(find.text('Extras (1)'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('lan-extra-checkbox-extra2.jar')),
          findsOneWidget,
        );
        expect(find.text('Temporarily disabled 1 extra mod.'), findsOneWidget);
      },
    );

    testWidgets(
      'Ignore always saves locally, hides extras and manages unignore',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = makeDetail(createdBy: 'u-bob');
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        final dir = _tempDir('lan_ignore_extra');
        final sep = Platform.pathSeparator;
        File('${dir.path}${sep}alpha.jar').writeAsBytesSync(<int>[1]);
        File('${dir.path}${sep}extra1.jar').writeAsBytesSync(<int>[2]);
        File('${dir.path}${sep}extra2.jar').writeAsBytesSync(<int>[3]);
        final store = await _storeWith(<ModProfile>[
          _profile(id: 'p1', name: 'Main Forge', folder: dir.path),
        ]);
        final ignored = await _ignoredStoreWith(const <String>[]);
        cloud.lanSession = session(
          note: null,
          mcVersion: '1.20.1',
          loader: 'Forge',
          requiredMods: const <String>['alpha.jar'],
        );

        await _pumpGroupDetail(
          tester,
          cloud: cloud,
          profiles: store,
          ignoredMods: ignored,
          settle: false,
        );
        await _settleIo(tester);

        expect(find.text('Extras (2)'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('lan-ignore-extra-extra1.jar')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('lan-ignore-extra-extra1.jar')),
        );
        await tester.pump();
        await _settleIo(tester);

        expect(ignored.isIgnored('extra1.jar'), isTrue);
        expect(find.text('Extras (1)'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('lan-extra-checkbox-extra1.jar')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('lan-extra-checkbox-extra2.jar')),
          findsOneWidget,
        );
        expect(
          find.textContaining('1 extra mod is hidden as Client-side ignored'),
          findsOneWidget,
        );
        expect(find.text('Client-side ignored (1)'), findsOneWidget);
        await _finishSnackBar(tester);

        await tester.tap(find.byKey(const ValueKey('lan-manage-ignored')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('lan-ignored-dialog')),
          findsOneWidget,
        );
        expect(find.text('extra1.jar'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('lan-unignore-extra1.jar')));
        await tester.pump();
        await _settleIo(tester);

        expect(ignored.isIgnored('extra1.jar'), isFalse);
        expect(find.byKey(const ValueKey('lan-ignored-empty')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('lan-ignored-close')));
        await tester.pumpAndSettle();
        expect(find.text('Extras (2)'), findsOneWidget);
        expect(find.text('Client-side ignored (0)'), findsOneWidget);
      },
    );

    testWidgets(
      'Optional client-side mods get badges and Ignore Optional saves them',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = makeDetail(createdBy: 'u-bob');
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        final dir = _tempDir('lan_optional_mods');
        final sep = Platform.pathSeparator;
        File('${dir.path}${sep}alpha.jar').writeAsBytesSync(<int>[1]);
        File('${dir.path}${sep}sodium.jar').writeAsBytesSync(<int>[2]);
        final store = await _storeWith(<ModProfile>[
          _profile(id: 'p1', name: 'Main Forge', folder: dir.path),
        ]);
        final ignored = await _ignoredStoreWith(const <String>[]);
        cloud.lanSession = session(
          note: null,
          mcVersion: '1.20.1',
          loader: 'Forge',
          requiredMods: const <String>['alpha.jar', 'jei.jar', 'create.jar'],
        );

        await _pumpGroupDetail(
          tester,
          cloud: cloud,
          profiles: store,
          ignoredMods: ignored,
          settle: false,
        );
        await _settleIo(tester);

        // Optional required mod is labeled and surfaced as Ignore Optional.
        expect(
          find.byKey(const ValueKey('lan-optional-badge-jei.jar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('lan-optional-badge-create.jar')),
          findsNothing,
        );
        expect(find.text('Optional / Client'), findsWidgets);
        // Optional extra is labeled too.
        expect(
          find.byKey(const ValueKey('lan-optional-badge-extra-sodium.jar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('lan-ignore-optional')),
          findsOneWidget,
        );
        expect(find.text('Missing 2 / Disabled 0'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('lan-ignore-optional')));
        await tester.pump();
        await _settleIo(tester);

        expect(ignored.isIgnored('jei.jar'), isTrue);
        expect(ignored.isIgnored('create.jar'), isFalse);
        expect(find.text('Missing 1 / Disabled 0'), findsOneWidget);
        expect(
          find.textContaining(
            '1 optional mod is hidden as Client-side ignored',
          ),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('lan-ignore-optional')), findsNothing);
        expect(find.text('Client-side ignored (1)'), findsOneWidget);
      },
    );

    testWidgets('Request Missing sends a Realtime request for missing mods', (
      tester,
    ) async {
      final cloud = FakeCloudService();
      final detail = makeDetail(createdBy: 'u-bob');
      cloud.groups.add(detail.group);
      cloud.groupDetail = detail;
      final dir = _tempDir('lan_request_missing');
      final sep = Platform.pathSeparator;
      File('${dir.path}${sep}alpha.jar').writeAsBytesSync(<int>[1]);
      File('${dir.path}${sep}disabled.jar.disabled').writeAsBytesSync(<int>[2]);
      final store = await _storeWith(<ModProfile>[
        _profile(id: 'p1', name: 'Main Forge', folder: dir.path),
      ]);
      cloud.lanSession = session(
        note: null,
        mcVersion: '1.20.1',
        loader: 'Forge',
        requiredMods: const <String>[
          'alpha.jar',
          'disabled.jar',
          'missing.jar',
        ],
      );

      await _pumpGroupDetail(
        tester,
        cloud: cloud,
        profiles: store,
        settle: false,
      );
      await _settleIo(tester);

      expect(find.text('Missing 1 / Disabled 1'), findsOneWidget);
      expect(find.byKey(const ValueKey('lan-request-missing')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('lan-request-missing')));
      await tester.pumpAndSettle();

      expect(cloud.lanModRequestsSent, hasLength(1));
      expect(cloud.lanModRequestsSent.single.groupId, 'g1');
      expect(cloud.lanModRequestsSent.single.missingMods, <String>[
        'missing.jar',
      ]);
      expect(
        find.text('Requested 1 missing mod from the host.'),
        findsOneWidget,
      );
    });

    testWidgets(
      'host sees @friend missing-mod banner and Send Missing Mods prefill',
      (tester) async {
        final cloud = FakeCloudService(userId: 'u-bob', username: 'bob');
        final detail = makeDetail(createdBy: 'u-bob');
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        final dir = _tempDir('lan_host_request');
        final sep = Platform.pathSeparator;
        File('${dir.path}${sep}alpha.jar').writeAsBytesSync(<int>[1]);
        File('${dir.path}${sep}beta.jar').writeAsBytesSync(<int>[2]);
        final store = await _storeWith(<ModProfile>[
          _profile(id: 'p1', name: 'Host Forge', folder: dir.path),
        ]);
        cloud.lanSession = session(
          hostId: 'u-bob',
          note: null,
          mcVersion: '1.20.1',
          loader: 'Forge',
          requiredMods: const <String>['alpha.jar', 'beta.jar'],
        );
        String? sentGroup;
        SendModPrefill? sentPrefill;
        await _pumpGroupDetail(
          tester,
          cloud: cloud,
          profiles: store,
          settle: false,
          onSendMod: (groupId, {prefill}) async {
            sentGroup = groupId;
            sentPrefill = prefill;
          },
        );
        await _settleIo(tester);

        cloud.emitLanModRequest(
          const LanModRequest(
            requesterId: 'u-carol',
            requesterName: 'carol',
            missingMods: <String>['alpha.jar', 'beta.jar'],
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('lan-mod-request-u-carol')),
          findsOneWidget,
        );
        expect(
          find.text('@carol needs 2 mods to join LAN: alpha.jar, beta.jar'),
          findsOneWidget,
        );
        expect(find.text('Send Missing Mods'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('lan-send-missing-u-carol')),
        );
        await tester.pumpAndSettle();

        expect(sentGroup, 'g1');
        expect(sentPrefill, isNotNull);
        expect(sentPrefill!.recipientUsername, 'carol');
        expect(sentPrefill!.profileId, 'p1');
        expect(sentPrefill!.onlyFileNames, <String>['alpha.jar', 'beta.jar']);
        expect(sentPrefill!.loader, 'Forge');
        expect(sentPrefill!.mcVersion, '1.20.1');
        expect(
          find.byKey(const ValueKey('lan-mod-request-u-carol')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Send Missing Mods prefill targets requester and loads matching jars',
      (tester) async {
        final cloud = FakeCloudService();
        final detail = makeDetail();
        cloud.groups.add(detail.group);
        cloud.groupDetail = detail;
        final dir = _tempDir('send_missing_prefill');
        final sep = Platform.pathSeparator;
        File('${dir.path}${sep}alpha.jar').writeAsBytesSync(<int>[1, 2]);
        File('${dir.path}${sep}beta.jar').writeAsBytesSync(<int>[3, 4]);
        File('${dir.path}${sep}extra.jar').writeAsBytesSync(<int>[5, 6]);
        final store = await _storeWith(<ModProfile>[
          _profile(id: 'p1', name: 'Host Forge', folder: dir.path),
        ]);
        await _pumpSendForm(
          tester,
          cloud: cloud,
          profiles: store,
          initialGroupId: 'g1',
          prefill: const SendModPrefill(
            recipientUsername: 'carol',
            profileId: 'p1',
            onlyFileNames: <String>['alpha.jar', 'beta.jar'],
            loader: 'Forge',
            mcVersion: '1.20.1',
          ),
          settle: false,
        );
        await _settleIo(tester);

        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const ValueKey('send-username')),
              )
              .controller
              ?.text,
          'carol',
        );
        expect(find.text('2 files selected'), findsOneWidget);
        expect(find.text('alpha.jar'), findsOneWidget);
        expect(find.text('beta.jar'), findsOneWidget);
        expect(find.text('extra.jar'), findsNothing);
      },
    );
  });
}
