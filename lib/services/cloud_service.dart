import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';
import '../models/cloud_models.dart';
import '../models/lan_mod_request.dart';
import '../models/lan_session.dart';
import '../models/mod_profile.dart';
import '../utils/app_update.dart';
import '../utils/auth_identity.dart';
import '../utils/bore_relay.dart';
import '../utils/cloud_errors.dart';
import '../utils/format.dart';
import '../utils/history.dart';
import '../utils/ids.dart';
import '../utils/lan_address.dart';
import 'realtime_events.dart';

/// Everything ModSync talks to in Supabase: Auth, Postgres tables and the
/// private `mods` Storage bucket.
///
/// It is also a [ChangeNotifier] for the signed-in identity only; screens own
/// their own loading/busy state. Auth sessions are persisted automatically by
/// `supabase_flutter`, so a signed-in user stays signed in across restarts.
class CloudService extends ChangeNotifier {
  CloudService(SupabaseClient client) : _client = client {
    _init();
  }

  /// Test double hook: no client, no auth listener. Override the getters and
  /// methods that a test needs; nothing here touches the network.
  CloudService.test() : _client = null;

  final SupabaseClient? _client;

  /// The underlying Supabase client (throws for a [CloudService.test] stub).
  SupabaseClient get client =>
      _client ?? (throw StateError('This CloudService has no SupabaseClient.'));

  User? _user;
  String? _username;
  bool _disposed = false;
  StreamSubscription<AuthState>? _authSub;
  int _channelSeq = 0;
  final Set<RealtimeSubscription> _activeRealtime = <RealtimeSubscription>{};

  User? get user => _user;
  String? get userId => _user?.id;

  /// Display name without the `@`, e.g. `alice`.
  String? get username => _username;

  bool get isSignedIn => _user != null;

  // --- Auth state -----------------------------------------------------------

  void _init() {
    final c = _client;
    if (c == null) return;

    final current = c.auth.currentUser;
    _user = current;
    if (current != null) {
      _username = usernameFromEmail(current.email);
      unawaited(_loadProfileRowQuietly(current));
    }

    _authSub = c.auth.onAuthStateChange.listen(
      (state) {
        if (state.event == AuthChangeEvent.signedOut) {
          _user = null;
          _username = null;
          _cancelRealtime();
          _safeNotify();
          return;
        }
        final next = state.session?.user;
        if (next == null) return;
        final changedUser = _user?.id != next.id;
        _user = next;
        if (changedUser || _username == null) {
          _username = usernameFromEmail(next.email);
        }
        _safeNotify();
        if (changedUser) unawaited(_loadProfileRowQuietly(next));
      },
      onError: (Object _) {
        // Network hiccups while refreshing a token must never crash the app.
      },
    );
  }

  /// Reads `users_profile.username` for [user] and applies it when present.
  Future<void> _loadProfileRowQuietly(User user) async {
    final c = _client;
    if (c == null) return;
    try {
      final row = await c
          .from('users_profile')
          .select('username')
          .eq('id', user.id)
          .maybeSingle();
      final stored = row?['username'];
      if (stored is String && stored.isNotEmpty && _user?.id == user.id) {
        _username = stored;
        _safeNotify();
      }
    } catch (_) {
      // Keep the email-derived username (offline, or schema not applied yet).
    }
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  String _requireUserId() {
    final id = _user?.id;
    if (id == null) {
      throw const CloudException('You are signed out. Sign in again.');
    }
    return id;
  }

  // --- Authentication -------------------------------------------------------

  /// Creates an account after checking [inviteCode] against `app_config`
  /// (`key = 'invite_code'`), then inserts the matching `users_profile` row.
  ///
  /// Username `alice` + PIN `1234` become `alice@modsync.local` /
  /// `1234_modsync` in Supabase Auth.
  Future<void> signUp({
    required String username,
    required String pin,
    required String inviteCode,
  }) async {
    final c = client;
    final name = normalizeUsername(username);
    final usernameProblem = usernameValidationMessage(name);
    if (usernameProblem != null) throw CloudException(usernameProblem);
    final pinProblem = pinValidationMessage(pin);
    if (pinProblem != null) throw CloudException(pinProblem);
    final enteredCode = inviteCode.trim();
    if (enteredCode.isEmpty) {
      throw const CloudException('Enter the server invite code.');
    }

    // 1) Verify the invite code against app_config.
    final configRow = await c
        .from('app_config')
        .select('value')
        .eq('key', AppConfig.inviteCodeKey)
        .maybeSingle();
    final expectedCode = configRow?['value']?.toString().trim() ?? '';
    if (expectedCode.isEmpty) {
      throw const CloudException(
        'No invite code is configured on the server (app_config.invite_code).',
      );
    }
    if (enteredCode != expectedCode) {
      throw const CloudException('Invalid invite code.');
    }

    // 2) Create the Supabase Auth account.
    final email = authEmailFor(name);
    final password = authPasswordFor(pin);
    final response = await c.auth.signUp(email: email, password: password);
    var user = response.user;

    if (response.session == null) {
      if (user != null && (user.identities?.isEmpty ?? false)) {
        // Supabase hides existing accounts behind an empty identities list.
        throw const CloudException(
          'That name is already registered. Try signing in instead.',
        );
      }
      // "Confirm email" is enabled on the project: try to sign in right away.
      try {
        final signedIn = await c.auth.signInWithPassword(
          email: email,
          password: password,
        );
        user = signedIn.user;
      } on AuthException catch (error) {
        final lower = error.message.toLowerCase();
        if (error.code == 'email_not_confirmed' ||
            lower.contains('not confirmed')) {
          throw const CloudException(
            'Account created, but this Supabase project requires email '
            'confirmation. Turn off "Confirm email" in Authentication > '
            'Providers > Email (or disable "Allow new users to sign up" '
            'restrictions) and then sign in.',
          );
        }
        rethrow;
      }
    }

    if (user == null) {
      throw const CloudException('Sign up failed: no user was returned.');
    }

    // 3) Create the public profile row. The `on_auth_user_created` trigger
    //    (see supabase/schema.sql) may already have inserted it from the auth
    //    email as `<username>@modsync.local`, so a duplicate on our own id is
    //    treated as success instead of a taken name.
    try {
      await c.from('users_profile').insert(<String, dynamic>{
        'id': user.id,
        'username': name,
      });
    } on PostgrestException catch (error) {
      if (error.code == '23505') {
        Map<String, dynamic>? existing;
        try {
          existing = await c
              .from('users_profile')
              .select('id, username')
              .eq('id', user.id)
              .maybeSingle();
        } catch (_) {
          existing = null;
        }
        final existingName = existing?['username']?.toString().trim();
        if (existingName != null &&
            existingName.toLowerCase() == name.toLowerCase()) {
          // The auth trigger already created the same profile row.
        } else {
          await _signOutQuietly(c);
          throw const CloudException(
            'That name is already taken. Pick another name.',
          );
        }
      } else {
        await _signOutQuietly(c);
        rethrow;
      }
    }

    _user = user;
    _username = name;
    _safeNotify();
  }

  /// Signs in with username + PIN.
  Future<void> signIn({required String username, required String pin}) async {
    final c = client;
    final name = normalizeUsername(username);
    final usernameProblem = usernameValidationMessage(name);
    if (usernameProblem != null) throw CloudException(usernameProblem);
    final pinProblem = pinValidationMessage(pin);
    if (pinProblem != null) throw CloudException(pinProblem);

    final response = await c.auth.signInWithPassword(
      email: authEmailFor(name),
      password: authPasswordFor(pin),
    );
    final user = response.user;
    if (user == null) {
      throw const CloudException('Sign in failed: no user was returned.');
    }
    _user = user;
    _username = name;
    _safeNotify();
    await _loadProfileRowQuietly(user);
  }

  /// Signs out on this device. Local profiles stay on the device.
  ///
  /// Signing out always succeeds locally: the persisted session is removed
  /// before the network revoke call, so being offline cannot trap the user in
  /// the signed-in shell.
  Future<void> signOut() async {
    final c = _client;
    try {
      await c?.auth.signOut();
    } catch (_) {
      // Local session is already cleared; ignore offline revoke failures.
    } finally {
      _user = null;
      _username = null;
      _cancelRealtime();
      _safeNotify();
    }
  }

  Future<void> _signOutQuietly(SupabaseClient c) async {
    try {
      await c.auth.signOut();
    } catch (_) {
      // Best effort only.
    }
  }

  // --- Inbox ----------------------------------------------------------------

  /// Number of `mod_recipients` rows with `status = 'pending'` for this user.
  Future<int> pendingCount() async {
    final uid = _requireUserId();
    final response = await client
        .from('mod_recipients')
        .select('id')
        .eq('recipient_id', uid)
        .eq('status', 'pending')
        .count(CountOption.exact);
    return response.count;
  }

  /// Pending inbox entries: `mod_recipients` (pending, mine) joined in Dart
  /// with `mod_transfers` and the sender's `users_profile.username`.
  Future<List<InboxItem>> fetchPendingInbox() async {
    final uid = _requireUserId();
    final c = client;

    final recipientRows = await c
        .from('mod_recipients')
        .select('id, transfer_id, status, created_at')
        .eq('recipient_id', uid)
        .eq('status', 'pending')
        .order('created_at', ascending: false);
    if (recipientRows.isEmpty) return const <InboxItem>[];

    final transferIds = <String>{
      for (final row in recipientRows)
        if (row['transfer_id'] is String) row['transfer_id'] as String,
    }.toList();
    final transferRows = await c
        .from('mod_transfers')
        .select(
          'id, sender_id, group_id, file_name, file_size, loader, '
          'mc_version, storage_path, storage_deleted, created_at',
        )
        .inFilter('id', transferIds);
    final transfers = <String, Map<String, dynamic>>{
      for (final row in transferRows)
        if (row['id'] is String) row['id'] as String: row,
    };

    final senderIds = <String>{
      for (final transfer in transfers.values)
        if (transfer['sender_id'] is String) transfer['sender_id'] as String,
    }.toList();
    final senderNames = await _usernamesFor(senderIds);

    final items = <InboxItem>[];
    for (final row in recipientRows) {
      final transferId = row['transfer_id'];
      if (transferId is! String) continue;
      final transfer = transfers[transferId];
      if (transfer == null) continue;
      items.add(_inboxItemFromRow(row, transfer, senderNames));
    }
    return items;
  }

  /// Fetches one recipient row for the live popup, only when it still belongs
  /// to this user and is still `pending`, together with its transfer and the
  /// sender's `@username`. Returns `null` when it was already answered or
  /// removed on another device (the caller just refreshes the inbox).
  Future<InboxItem?> fetchPendingInboxItem(String recipientRowId) async {
    final uid = _requireUserId();
    final c = client;
    final row = await c
        .from('mod_recipients')
        .select('id, transfer_id, status, created_at')
        .eq('id', recipientRowId)
        .eq('recipient_id', uid)
        .eq('status', 'pending')
        .maybeSingle();
    if (row == null) return null;
    final transferId = row['transfer_id'];
    if (transferId is! String) return null;

    final transfer = await c
        .from('mod_transfers')
        .select(
          'id, sender_id, group_id, file_name, file_size, loader, '
          'mc_version, storage_path, storage_deleted, created_at',
        )
        .eq('id', transferId)
        .maybeSingle();
    if (transfer == null) return null;

    final senderId = (transfer['sender_id'] as String?) ?? '';
    final senderNames = await _usernamesFor(
      senderId.isEmpty ? const <String>[] : <String>[senderId],
    );
    return _inboxItemFromRow(row, transfer, senderNames);
  }

  InboxItem _inboxItemFromRow(
    Map<String, dynamic> row,
    Map<String, dynamic> transfer,
    Map<String, String> senderNames,
  ) {
    final senderId = (transfer['sender_id'] as String?) ?? '';
    return InboxItem(
      recipientRowId: row['id'] as String,
      transferId: row['transfer_id'] as String,
      senderId: senderId,
      senderUsername: senderNames[senderId] ?? 'unknown',
      fileName: (transfer['file_name'] as String?) ?? 'mod.jar',
      fileSize: _asInt(transfer['file_size']),
      loader: (transfer['loader'] as String?) ?? '',
      mcVersion: (transfer['mc_version'] as String?) ?? '',
      storagePath: (transfer['storage_path'] as String?) ?? '',
      createdAt: _asDate(row['created_at']) ?? _asDate(transfer['created_at']),
    );
  }

  /// Downloads a mod file from the private `mods` bucket.
  Future<Uint8List> downloadMod(String storagePath) {
    if (storagePath.isEmpty) {
      throw const CloudException('This transfer has no stored file path.');
    }
    return client.storage.from(AppConfig.modsBucket).download(storagePath);
  }

  /// Sets one still-pending `mod_recipients` row to accepted or rejected with
  /// `responded_at`. Returns `false` when the row was already answered or
  /// removed on another device, so the caller can handle it gracefully.
  Future<bool> respondToTransfer({
    required String recipientRowId,
    required bool accept,
  }) async {
    final rows = await client
        .from('mod_recipients')
        .update(<String, dynamic>{
          'status': accept ? 'accepted' : 'rejected',
          'responded_at': DateTime.now().toUtc().toIso8601String(),
        })
        .eq('id', recipientRowId)
        .eq('status', 'pending')
        .select('id');
    return rows.isNotEmpty;
  }

  /// Auto-cleanup: when no `mod_recipients` row of [transferId] is pending any
  /// more, removes the file from Storage and sets `storage_deleted = true`.
  ///
  /// Returns `true` when the file was cleaned up by this call, `false` while
  /// other recipients still have to answer.
  Future<bool> cleanupTransferIfDone({
    required String transferId,
    required String storagePath,
  }) async {
    final c = client;
    final rows = await c
        .from('mod_recipients')
        .select('id, status')
        .eq('transfer_id', transferId);
    for (final row in rows) {
      if (row['status'] == 'pending') return false;
    }

    if (storagePath.isNotEmpty) {
      await c.storage.from(AppConfig.modsBucket).remove(<String>[storagePath]);
    }
    await c
        .from('mod_transfers')
        .update(<String, dynamic>{'storage_deleted': true})
        .eq('id', transferId);
    return true;
  }

  // --- Transfer history -----------------------------------------------------

  static const String _transferColumns =
      'id, sender_id, group_id, file_name, file_size, loader, '
      'mc_version, storage_path, storage_deleted, created_at';

  /// Recent sent + received transfers for the signed-in user, newest first.
  ///
  /// Received rows come from the user's `mod_recipients` rows; sent rows come
  /// from `mod_transfers` created by the user, one entry per recipient so
  /// every recipient's Accepted / Rejected / Pending badge is visible.
  Future<List<TransferHistoryEntry>> fetchTransferHistory({
    int limit = 60,
  }) async {
    final uid = _requireUserId();
    final c = client;
    final fetchLimit = limit < 1 ? 60 : limit;

    final receivedRows = await c
        .from('mod_recipients')
        .select(
          'id, transfer_id, recipient_id, status, responded_at, created_at',
        )
        .eq('recipient_id', uid)
        .order('created_at', ascending: false)
        .limit(fetchLimit);
    final sentTransferRows = await c
        .from('mod_transfers')
        .select(_transferColumns)
        .eq('sender_id', uid)
        .order('created_at', ascending: false)
        .limit(fetchLimit);

    final receivedTransferIds = <String>{
      for (final row in receivedRows)
        if (row['transfer_id'] is String) row['transfer_id'] as String,
    }.toList();
    final receivedTransfers = <String, Map<String, dynamic>>{};
    if (receivedTransferIds.isNotEmpty) {
      final rows = await c
          .from('mod_transfers')
          .select(_transferColumns)
          .inFilter('id', receivedTransferIds);
      for (final row in rows) {
        final id = row['id'];
        if (id is String) receivedTransfers[id] = row;
      }
    }

    final sentTransferIds = <String>[
      for (final row in sentTransferRows)
        if (row['id'] is String) row['id'] as String,
    ];
    var sentRecipientRows = <Map<String, dynamic>>[];
    if (sentTransferIds.isNotEmpty) {
      sentRecipientRows = await c
          .from('mod_recipients')
          .select(
            'id, transfer_id, recipient_id, status, responded_at, created_at',
          )
          .inFilter('transfer_id', sentTransferIds)
          .order('created_at', ascending: true);
    }
    final recipientsByTransfer = <String, List<Map<String, dynamic>>>{};
    for (final row in sentRecipientRows) {
      final transferId = row['transfer_id'];
      if (transferId is String) {
        recipientsByTransfer.putIfAbsent(transferId, () => []).add(row);
      }
    }

    final groupIds = <String>{
      for (final row in sentTransferRows)
        if (row['group_id'] is String) row['group_id'] as String,
    }.toList();
    final groupNames = <String, String>{};
    if (groupIds.isNotEmpty) {
      try {
        final rows = await c
            .from('groups')
            .select('id, name')
            .inFilter('id', groupIds);
        for (final row in rows) {
          final id = row['id'];
          if (id is String) {
            groupNames[id] = (row['name'] as String?) ?? 'Group';
          }
        }
      } catch (_) {
        // Group names are optional decoration; history still loads without.
      }
    }

    final userIds = <String>{
      for (final transfer in receivedTransfers.values)
        if (transfer['sender_id'] is String) transfer['sender_id'] as String,
      for (final row in sentRecipientRows)
        if (row['recipient_id'] is String) row['recipient_id'] as String,
    }.toList();
    final usernames = await _usernamesFor(userIds);

    final entries = <TransferHistoryEntry>[];
    for (final row in receivedRows) {
      final transferId = row['transfer_id'];
      if (transferId is! String) continue;
      final transfer = receivedTransfers[transferId];
      if (transfer == null) continue;
      final senderId = (transfer['sender_id'] as String?) ?? '';
      entries.add(
        TransferHistoryEntry(
          transferId: transferId,
          recipientRowId: row['id'] is String ? row['id'] as String : null,
          direction: TransferDirection.received,
          fileName: (transfer['file_name'] as String?) ?? 'mod.jar',
          fileSize: _asInt(transfer['file_size']),
          loader: (transfer['loader'] as String?) ?? '',
          mcVersion: (transfer['mc_version'] as String?) ?? '',
          counterpartUsername: usernames[senderId] ?? 'unknown',
          status: RecipientStatus.parse(row['status']),
          createdAt:
              _asDate(row['created_at']) ?? _asDate(transfer['created_at']),
          respondedAt: _asDate(row['responded_at']),
        ),
      );
    }
    for (final transfer in sentTransferRows) {
      final transferId = transfer['id'];
      if (transferId is! String) continue;
      final groupId = transfer['group_id'];
      final groupName = groupId is String ? groupNames[groupId] : null;
      final recipients =
          recipientsByTransfer[transferId] ?? const <Map<String, dynamic>>[];
      for (final row in recipients) {
        final recipientId = (row['recipient_id'] as String?) ?? '';
        entries.add(
          TransferHistoryEntry(
            transferId: transferId,
            recipientRowId: null,
            direction: TransferDirection.sent,
            fileName: (transfer['file_name'] as String?) ?? 'mod.jar',
            fileSize: _asInt(transfer['file_size']),
            loader: (transfer['loader'] as String?) ?? '',
            mcVersion: (transfer['mc_version'] as String?) ?? '',
            counterpartUsername: usernames[recipientId] ?? 'unknown',
            status: RecipientStatus.parse(row['status']),
            groupName: groupName,
            createdAt:
                _asDate(transfer['created_at']) ?? _asDate(row['created_at']),
            respondedAt: _asDate(row['responded_at']),
          ),
        );
      }
    }
    return sortHistoryNewestFirst(entries, limit: fetchLimit);
  }

  /// "Clear Old History": removes completed/old records older than [maxAge]
  /// (default 7 days) that belong to the signed-in user.
  ///
  /// * Received history: deletes the user's own answered `mod_recipients` rows
  ///   (allowed by the `mod_recipients_delete_own_history` RLS policy).
  /// * Sent history: deletes old transfers created by the user once none of
  ///   their `mod_recipients` rows is pending, removing the Storage object
  ///   first (same order as the per-answer cleanup so the Storage delete
  ///   policy still sees the transfer row).
  ///
  /// Returns the number of deleted records. Partial failures still remove
  /// what they can and only throw when nothing was cleared and an error hit.
  Future<int> clearOldHistory({Duration maxAge = historyRetention}) async {
    final uid = _requireUserId();
    final c = client;
    final cutoffIso = historyCutoff(
      DateTime.now(),
      maxAge: maxAge,
    ).toIso8601String();
    var cleared = 0;
    Object? firstError;

    // 1) Received: my own completed recipient rows older than the cutoff.
    try {
      final rows = await c
          .from('mod_recipients')
          .select('id')
          .eq('recipient_id', uid)
          .neq('status', 'pending')
          .lt('created_at', cutoffIso);
      final ids = <String>[
        for (final row in rows)
          if (row['id'] is String) row['id'] as String,
      ];
      for (var i = 0; i < ids.length; i += 100) {
        final end = i + 100 > ids.length ? ids.length : i + 100;
        final batch = ids.sublist(i, end);
        final deleted = await c
            .from('mod_recipients')
            .delete()
            .inFilter('id', batch)
            .eq('recipient_id', uid)
            .neq('status', 'pending')
            .select('id');
        cleared += deleted.length;
      }
    } catch (error) {
      firstError ??= error;
    }

    // 2) Sent: old transfers of mine with no pending recipient rows.
    try {
      final transfers = await c
          .from('mod_transfers')
          .select('id, storage_path, storage_deleted')
          .eq('sender_id', uid)
          .lt('created_at', cutoffIso);
      final ids = <String>[
        for (final row in transfers)
          if (row['id'] is String) row['id'] as String,
      ];
      if (ids.isNotEmpty) {
        final recipientRows = await c
            .from('mod_recipients')
            .select('transfer_id, status')
            .inFilter('transfer_id', ids);
        final blocked = <String>{
          for (final row in recipientRows)
            if (row['status'] == 'pending' && row['transfer_id'] is String)
              row['transfer_id'] as String,
        };
        final storage = c.storage.from(AppConfig.modsBucket);
        for (final transfer in transfers) {
          final id = transfer['id'];
          if (id is! String || blocked.contains(id)) continue;
          final path = (transfer['storage_path'] as String?) ?? '';
          final alreadyDeleted = transfer['storage_deleted'] == true;
          if (!alreadyDeleted && path.isNotEmpty) {
            try {
              await storage.remove(<String>[path]);
            } catch (_) {
              // Leave the row for the server-side cleanup_old_mods backstop.
              continue;
            }
          }
          try {
            final deleted = await c
                .from('mod_transfers')
                .delete()
                .eq('id', id)
                .eq('sender_id', uid)
                .select('id');
            cleared += deleted.length;
          } catch (_) {
            // Skip this transfer and keep clearing the rest.
          }
        }
      }
    } catch (error) {
      firstError ??= error;
    }

    if (cleared == 0 && firstError != null) throw firstError;
    return cleared;
  }

  // --- LAN session sharing --------------------------------------------------

  static const String _lanSessionColumns =
      'group_id, host_id, address, note, is_active, updated_at, '
      'mc_version, loader, required_mods';

  /// The current LAN session row for [groupId], or `null` when nobody shares
  /// one. RLS only returns rows to members of the group.
  Future<LanSession?> fetchLanSession(String groupId) async {
    _requireUserId();
    final row = await client
        .from('lan_sessions')
        .select(_lanSessionColumns)
        .eq('group_id', groupId)
        .maybeSingle();
    return row == null ? null : LanSession.fromJson(row);
  }

  /// Creates or replaces the group's LAN session as the signed-in host.
  ///
  /// The address is validated with [validateManualLanAddress], the optional
  /// note is trimmed/limited to [lanNoteMaxLength], `mcVersion`/`loader` are
  /// trimmed/capped with [normalizeLanMeta], and `requiredMods` are sanitized
  /// with [sanitizeRequiredMods]. RLS only allows group members to upsert a row
  /// whose `host_id` is themselves.
  Future<LanSession> startLanSession({
    required String groupId,
    required String address,
    String? note,
    String? mcVersion,
    String? loader,
    List<String>? requiredMods,
  }) async {
    final uid = _requireUserId();
    final cleanAddress = address.trim();
    final addressProblem = validateManualLanAddress(cleanAddress);
    if (addressProblem != null) throw CloudException(addressProblem);
    final cleanNote = normalizeLanNote(note);
    if (cleanNote != null && cleanNote.length > lanNoteMaxLength) {
      throw CloudException(
        'The note can be at most $lanNoteMaxLength characters.',
      );
    }
    final cleanMcVersion = normalizeLanMeta(mcVersion);
    final cleanLoader = normalizeLanMeta(loader);
    final cleanRequiredMods = sanitizeRequiredMods(requiredMods ?? const []);
    final row = await client
        .from('lan_sessions')
        .upsert(<String, dynamic>{
          'group_id': groupId,
          'host_id': uid,
          'address': cleanAddress,
          'note': cleanNote,
          'is_active': true,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
          'mc_version': cleanMcVersion,
          'loader': cleanLoader,
          'required_mods': cleanRequiredMods,
        }, onConflict: 'group_id')
        .select(_lanSessionColumns)
        .single();
    return LanSession.fromJson(row);
  }

  /// Removes the group's LAN session. Allowed by RLS for the session host or
  /// the group's owner; deleting an already removed session is a no-op.
  Future<void> stopLanSession(String groupId) async {
    _requireUserId();
    await client.from('lan_sessions').delete().eq('group_id', groupId);
  }

  /// Sends a lightweight Realtime broadcast request to the host of this
  /// group's LAN session. No database table is involved: the event name is
  /// `lan_mod_request` on the group-scoped broadcast channel
  /// `modsync:lan_requests:<group_id>` with `requester_id`, `requester_name`
  /// and `missing_mods` in the payload.
  Future<void> sendLanModRequest({
    required String groupId,
    required List<String> missingMods,
  }) async {
    final uid = _requireUserId();
    final cleanMods = sanitizeRequiredMods(missingMods);
    if (cleanMods.isEmpty) {
      throw const CloudException('There are no missing mods to request.');
    }
    final request = LanModRequest(
      requesterId: uid,
      requesterName: (_username ?? 'unknown').trim().isEmpty
          ? 'unknown'
          : _username!.trim(),
      missingMods: cleanMods,
    );
    final channel = client.channel('modsync:lan_requests:$groupId');
    try {
      final response = await channel.sendBroadcastMessage(
        event: 'lan_mod_request',
        payload: request.toJson(),
      );
      if (response != ChannelResponse.ok) {
        throw const CloudException(
          'Could not send the missing-mod request. Check your connection and '
          'try again.',
        );
      }
    } finally {
      try {
        await client.removeChannel(channel);
      } catch (_) {
        // Channel may never have joined (REST fallback); nothing to clean up.
      }
    }
  }

  /// Resolves a user's `users_profile.username`, falling back to `unknown`
  /// when the profile row is missing or the lookup fails.
  Future<String> fetchUsername(String userId) async {
    if (userId.isEmpty) return 'unknown';
    try {
      final names = await _usernamesFor(<String>[userId]);
      return names[userId] ?? 'unknown';
    } catch (_) {
      return 'unknown';
    }
  }

  // --- Groups ---------------------------------------------------------------

  /// Groups the current user belongs to, newest first.
  Future<List<GroupInfo>> fetchMyGroups() async {
    final uid = _requireUserId();
    final c = client;

    final memberships = await c
        .from('group_members')
        .select('group_id')
        .eq('user_id', uid);
    final ids = <String>{
      for (final row in memberships)
        if (row['group_id'] is String) row['group_id'] as String,
    }.toList();
    if (ids.isEmpty) return const <GroupInfo>[];

    final groupRows = await c
        .from('groups')
        .select('id, name, invite_code, created_by, created_at')
        .inFilter('id', ids)
        .order('created_at', ascending: false);
    final allMembers = await c
        .from('group_members')
        .select('group_id')
        .inFilter('group_id', ids);
    final counts = <String, int>{};
    for (final row in allMembers) {
      final groupId = row['group_id'];
      if (groupId is String) counts[groupId] = (counts[groupId] ?? 0) + 1;
    }
    return <GroupInfo>[
      for (final row in groupRows)
        _groupFromRow(row, memberCount: counts[row['id']] ?? 0),
    ];
  }

  /// Creates a group with a freshly generated 5-character invite code and
  /// adds the creator as its first member.
  Future<GroupInfo> createGroup(String name) async {
    final uid = _requireUserId();
    final c = client;
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw const CloudException('Enter a group name.');
    if (trimmed.length > 60) {
      throw const CloudException('Group names can be at most 60 characters.');
    }

    for (var attempt = 0; attempt < 6; attempt++) {
      final code = generateInviteCode();
      try {
        final row = await c
            .from('groups')
            .insert(<String, dynamic>{
              'name': trimmed,
              'invite_code': code,
              'created_by': uid,
            })
            .select('id, name, invite_code, created_by, created_at')
            .single();
        final groupId = row['id'] as String;
        try {
          await c.from('group_members').insert(<String, dynamic>{
            'group_id': groupId,
            'user_id': uid,
          });
        } catch (_) {
          // Do not leave an empty group behind if adding the owner failed.
          try {
            await c.from('groups').delete().eq('id', groupId);
          } catch (_) {
            // Best effort rollback.
          }
          rethrow;
        }
        return _groupFromRow(row, memberCount: 1);
      } on PostgrestException catch (error) {
        if (error.code == '23505') continue; // invite code collision: retry
        rethrow;
      }
    }
    throw const CloudException(
      'Could not generate a unique invite code. Please try again.',
    );
  }

  /// Joins the group with invite code [rawCode] through the
  /// `join_group_by_code` database function (see `supabase/schema.sql`).
  ///
  /// The function looks the code up server-side, so the `groups` table itself
  /// never has to expose invite codes to non-members. Joining twice is
  /// harmless and returns the same group.
  Future<GroupInfo> joinGroupByCode(String rawCode) async {
    _requireUserId();
    final problem = inviteCodeValidationMessage(rawCode);
    if (problem != null) throw CloudException(problem);
    final code = normalizeInviteCode(rawCode);
    final response = await client.rpc(
      'join_group_by_code',
      params: <String, dynamic>{'p_code': code},
    );
    if (response is! Map) {
      throw CloudException('No group found with invite code $code.');
    }
    final row = Map<String, dynamic>.from(response);
    final groupId = row['id'] as String;
    return _groupFromRow(row, memberCount: await _memberCount(groupId));
  }

  /// Replaces a group's invite code with a freshly generated 5-character code.
  /// Only the owner can rotate it: the RLS update policy plus the explicit
  /// `created_by` filter make the update touch zero rows for anyone else.
  Future<GroupInfo> regenerateInviteCode(String groupId) async {
    final uid = _requireUserId();
    final c = client;
    for (var attempt = 0; attempt < 6; attempt++) {
      final code = generateInviteCode();
      try {
        final rows = await c
            .from('groups')
            .update(<String, dynamic>{'invite_code': code})
            .eq('id', groupId)
            .eq('created_by', uid)
            .select('id, name, invite_code, created_by, created_at');
        if (rows.isEmpty) {
          throw const CloudException(
            'Only the group owner can regenerate the invite code, or the '
            'group was deleted.',
          );
        }
        final row = rows.first;
        final id = row['id'] as String;
        return _groupFromRow(row, memberCount: await _memberCount(id));
      } on PostgrestException catch (error) {
        if (error.code == '23505') continue; // Random code collision: retry.
        rethrow;
      }
    }
    throw const CloudException(
      'Could not generate a unique invite code. Please try again.',
    );
  }

  /// Loads a group, its members and every mod sent to it with per-member
  /// delivery statuses.
  Future<GroupDetail> fetchGroupDetail(String groupId) async {
    final c = client;

    final groupRow = await c
        .from('groups')
        .select('id, name, invite_code, created_by, created_at')
        .eq('id', groupId)
        .maybeSingle();
    if (groupRow == null) {
      throw const CloudException('Group not found. It may have been deleted.');
    }

    final memberRows = await c
        .from('group_members')
        .select('user_id, created_at')
        .eq('group_id', groupId)
        .order('created_at', ascending: true);
    final transferRows = await c
        .from('mod_transfers')
        .select(
          'id, sender_id, group_id, file_name, file_size, loader, '
          'mc_version, storage_path, storage_deleted, created_at',
        )
        .eq('group_id', groupId)
        .order('created_at', ascending: false);

    final transferIds = <String>[
      for (final row in transferRows)
        if (row['id'] is String) row['id'] as String,
    ];
    var recipientRows = <Map<String, dynamic>>[];
    if (transferIds.isNotEmpty) {
      recipientRows = await c
          .from('mod_recipients')
          .select('id, transfer_id, recipient_id, status, responded_at')
          .inFilter('transfer_id', transferIds)
          .order('created_at', ascending: true);
    }

    final userIds = <String>{
      for (final row in memberRows)
        if (row['user_id'] is String) row['user_id'] as String,
      for (final row in transferRows)
        if (row['sender_id'] is String) row['sender_id'] as String,
      for (final row in recipientRows)
        if (row['recipient_id'] is String) row['recipient_id'] as String,
    }.toList();
    final usernames = await _usernamesFor(userIds);

    final members = <GroupMember>[
      for (final row in memberRows)
        if (row['user_id'] is String)
          GroupMember(
            id: row['user_id'] as String,
            username: usernames[row['user_id']] ?? 'unknown',
          ),
    ];

    final recipientsByTransfer = <String, List<RecipientStatusRow>>{};
    for (final row in recipientRows) {
      final transferId = row['transfer_id'];
      final recipientId = row['recipient_id'];
      if (transferId is! String || recipientId is! String) continue;
      recipientsByTransfer
          .putIfAbsent(transferId, () => [])
          .add(
            RecipientStatusRow(
              userId: recipientId,
              username: usernames[recipientId] ?? 'unknown',
              status: RecipientStatus.parse(row['status']),
              respondedAt: _asDate(row['responded_at']),
            ),
          );
    }

    final transfers = <GroupTransfer>[
      for (final row in transferRows)
        if (row['id'] is String)
          GroupTransfer(
            id: row['id'] as String,
            senderId: (row['sender_id'] as String?) ?? '',
            senderUsername: usernames[row['sender_id']] ?? 'unknown',
            fileName: (row['file_name'] as String?) ?? 'mod.jar',
            fileSize: _asInt(row['file_size']),
            loader: (row['loader'] as String?) ?? '',
            mcVersion: (row['mc_version'] as String?) ?? '',
            storagePath: (row['storage_path'] as String?) ?? '',
            storageDeleted: row['storage_deleted'] == true,
            createdAt: _asDate(row['created_at']),
            recipients:
                recipientsByTransfer[row['id'] as String] ??
                const <RecipientStatusRow>[],
          ),
    ];

    return GroupDetail(
      group: _groupFromRow(groupRow, memberCount: members.length),
      members: members,
      transfers: transfers,
    );
  }

  /// Deletes a group owned by the signed-in user. `group_members` rows are
  /// removed by `on delete cascade`; `mod_transfers.group_id` becomes null
  /// (`on delete set null`) so shared mod history stays as private transfers.
  Future<void> deleteGroup(String groupId) async {
    _requireUserId();
    final rows = await client
        .from('groups')
        .delete()
        .eq('id', groupId)
        .select('id');
    if (rows.isEmpty) {
      throw const CloudException(
        'Only the group owner can delete this group, or it was already '
        'deleted.',
      );
    }
  }

  /// Adds an existing ModSync user (looked up by username) to a group.
  Future<String> addMemberByUsername(String groupId, String rawUsername) async {
    final c = client;
    final name = normalizeUsername(rawUsername);
    if (name.isEmpty) throw const CloudException('Enter a username.');
    if (!isValidUsername(name)) {
      throw const CloudException(
        'Usernames are 3-20 characters: letters, numbers or underscore.',
      );
    }
    final row = await c
        .from('users_profile')
        .select('id, username')
        .eq('username', name)
        .maybeSingle();
    if (row == null) {
      throw CloudException('No ModSync user found with @$name.');
    }
    final memberId = row['id'] as String;
    if (memberId == userId) {
      throw const CloudException('You are already a member of this group.');
    }
    try {
      await c.from('group_members').insert(<String, dynamic>{
        'group_id': groupId,
        'user_id': memberId,
      });
    } on PostgrestException catch (error) {
      if (error.code == '23505') {
        throw CloudException('@$name is already a member of this group.');
      }
      rethrow;
    }
    return (row['username'] as String?) ?? name;
  }

  // --- Send mod -------------------------------------------------------------

  /// Uploads [bytes] as `mods/<transfer_id>/<fileName>`, inserts the
  /// `mod_transfers` row and one pending `mod_recipients` row per recipient
  /// (never the sender).
  ///
  /// Recipient is either [groupId] (every other group member) or
  /// [recipientUsername] (one user).
  Future<SendModResult> sendMod({
    required String fileName,
    required Uint8List bytes,
    required String loader,
    required String mcVersion,
    String? groupId,
    String? recipientUsername,
  }) async {
    final uid = _requireUserId();
    final c = client;

    final safeName = p.basename(fileName.replaceAll('\\', '/'));
    if (!safeName.toLowerCase().endsWith('.jar') ||
        safeName.toLowerCase() == '.jar') {
      throw const CloudException('Only .jar files can be sent.');
    }
    if (bytes.isEmpty) {
      throw const CloudException('The selected file is empty.');
    }
    if (bytes.length > AppConfig.maxModFileBytes) {
      throw CloudException(
        '"$safeName" is ${formatFileSize(bytes.length)}. The limit is 50 MB.',
      );
    }
    final version = mcVersion.trim();
    if (version.isEmpty) {
      throw const CloudException('Enter the Minecraft version.');
    }
    String? canonicalLoader;
    for (final candidate in ModProfile.loaders) {
      if (candidate.toLowerCase() == loader.trim().toLowerCase()) {
        canonicalLoader = candidate;
        break;
      }
    }
    if (canonicalLoader == null) {
      throw const CloudException('Pick a mod loader.');
    }

    final selectedGroupId = (groupId ?? '').trim();
    final targetUsername = normalizeUsername(recipientUsername ?? '');
    final toGroup = selectedGroupId.isNotEmpty;
    if (toGroup == targetUsername.isNotEmpty) {
      throw const CloudException(
        'Choose either a group or a single username as the recipient.',
      );
    }

    // Resolve recipients.
    final recipients = <({String id, String username})>[];
    String? groupName;
    String? transferGroupId;
    if (toGroup) {
      final groupRow = await c
          .from('groups')
          .select('id, name')
          .eq('id', selectedGroupId)
          .maybeSingle();
      if (groupRow == null) {
        throw const CloudException(
          'Group not found. It may have been deleted.',
        );
      }
      groupName = (groupRow['name'] as String?) ?? 'Group';
      transferGroupId = selectedGroupId;
      final memberRows = await c
          .from('group_members')
          .select('user_id')
          .eq('group_id', selectedGroupId);
      final ids = <String>{
        for (final row in memberRows)
          if (row['user_id'] is String && row['user_id'] != uid)
            row['user_id'] as String,
      }.toList();
      if (ids.isEmpty) {
        throw CloudException(
          '"$groupName" has no other members yet. Add a member first.',
        );
      }
      final names = await _usernamesFor(ids);
      recipients.addAll(<({String id, String username})>[
        for (final id in ids) (id: id, username: names[id] ?? 'unknown'),
      ]);
    } else {
      if (targetUsername.isEmpty) {
        throw const CloudException("Enter the recipient's username.");
      }
      final row = await c
          .from('users_profile')
          .select('id, username')
          .eq('username', targetUsername)
          .maybeSingle();
      if (row == null) {
        throw CloudException('No ModSync user found with @$targetUsername.');
      }
      final recipientId = row['id'] as String;
      if (recipientId == uid) {
        throw const CloudException('You cannot send a mod to yourself.');
      }
      recipients.add((
        id: recipientId,
        username: (row['username'] as String?) ?? targetUsername,
      ));
    }

    // Upload the file, then create the transfer and recipient rows.
    final transferId = generateUuidV4();
    final storagePath = '$transferId/$safeName';
    final storage = c.storage.from(AppConfig.modsBucket);
    await storage.uploadBinary(
      storagePath,
      bytes,
      fileOptions: const FileOptions(
        cacheControl: '3600',
        upsert: false,
        contentType: 'application/java-archive',
      ),
    );

    try {
      await c
          .from('mod_transfers')
          .insert(<String, dynamic>{
            'id': transferId,
            'sender_id': uid,
            'group_id': transferGroupId,
            'file_name': safeName,
            'file_size': bytes.length,
            'loader': canonicalLoader,
            'mc_version': version,
            'storage_path': storagePath,
            'storage_deleted': false,
          })
          .select('id')
          .single();
      await c.from('mod_recipients').insert(<Map<String, dynamic>>[
        for (final recipient in recipients)
          <String, dynamic>{
            'transfer_id': transferId,
            'recipient_id': recipient.id,
            'status': 'pending',
          },
      ]);
    } catch (_) {
      // Roll back so a failed send leaves no orphaned file or transfer row.
      // Remove the object first: the Storage delete policy checks that the
      // transfer row still exists and belongs to a participant.
      try {
        await storage.remove(<String>[storagePath]);
      } catch (_) {
        // Best effort rollback.
      }
      try {
        await c.from('mod_transfers').delete().eq('id', transferId);
      } catch (_) {
        // Best effort rollback.
      }
      rethrow;
    }

    return SendModResult(
      transferId: transferId,
      fileName: safeName,
      recipientUsernames: <String>[
        for (final recipient in recipients) recipient.username,
      ],
      groupName: groupName,
    );
  }

  // --- Update config & Realtime --------------------------------------------

  /// Reads the update-check keys from `app_config` (public read policy).
  /// Missing rows simply produce an empty/partial map.
  Future<Map<String, String>> fetchAppConfig() async {
    final rows = await client
        .from('app_config')
        .select('key, value')
        .inFilter('key', updateConfigKeys);
    return <String, String>{
      for (final row in rows)
        if (row['key'] is String)
          row['key'] as String: row['value']?.toString() ?? '',
    };
  }

  /// Reads the optional `app_config.bore_relays` list (comma- or
  /// newline-separated `host:port` endpoints). Missing rows, invalid entries or
  /// network/config errors gracefully return an empty list so hosting can
  /// still fall back to the built-in default relay or a custom relay.
  Future<List<BoreRelay>> fetchConfiguredBoreRelays() async {
    try {
      final rows = await client
          .from('app_config')
          .select('key, value')
          .eq('key', boreRelaysConfigKey)
          .limit(1);
      if (rows.isEmpty) return const <BoreRelay>[];
      final raw = rows.first['value'];
      return parseBoreRelayList(raw?.toString());
    } catch (_) {
      return const <BoreRelay>[];
    }
  }

  /// Listens for INSERT/UPDATE/DELETE on `mod_recipients` filtered to this
  /// user's rows. The stream powers the Inbox list, pending badge and live
  /// popup.
  RealtimeSubscription subscribeToInbox({
    required void Function(RecipientRealtimeEvent event) onEvent,
  }) {
    final c = _client;
    final uid = _user?.id;
    if (c == null || uid == null) return RealtimeSubscription.noop();
    try {
      final channel = c.channel('modsync:inbox:$uid:${++_channelSeq}');
      channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'mod_recipients',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'recipient_id',
          value: uid,
        ),
        callback: (payload) {
          try {
            final source = payload.eventType == PostgresChangeEvent.delete
                ? payload.oldRecord
                : payload.newRecord;
            onEvent(
              RecipientRealtimeEvent(
                type: _mapRealtimeChange(payload.eventType),
                recipientRowId: source['id']?.toString(),
                transferId: source['transfer_id']?.toString(),
                status: source['status']?.toString(),
              ),
            );
          } catch (_) {
            // A malformed payload must never crash the Realtime callback.
          }
        },
      );
      return _subscribeChannel(channel);
    } catch (_) {
      // Offline / Realtime unavailable: pull-to-refresh and resume still work.
      return RealtimeSubscription.noop();
    }
  }

  /// Listens for changes to `groups` and `group_members`. RLS limits the
  /// events sent to rows this user is allowed to see.
  RealtimeSubscription subscribeToGroups({required void Function() onChange}) {
    final c = _client;
    final uid = _user?.id;
    if (c == null || uid == null) return RealtimeSubscription.noop();
    try {
      final channel = c.channel('modsync:groups:$uid:${++_channelSeq}');
      void callback(PostgresChangePayload _) {
        try {
          onChange();
        } catch (_) {
          // Listener errors are contained so the socket stays healthy.
        }
      }

      channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'groups',
        callback: callback,
      );
      channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'group_members',
        callback: callback,
      );
      return _subscribeChannel(channel);
    } catch (_) {
      return RealtimeSubscription.noop();
    }
  }

  /// Listens for INSERT/UPDATE/DELETE on `lan_sessions` for one group.
  ///
  /// [onSession] receives the active [LanSession] on insert/update, or `null`
  /// on delete or when a row is updated to `is_active = false`.
  RealtimeSubscription subscribeToLanSession({
    required String groupId,
    required void Function(LanSession? session) onSession,
  }) {
    final c = _client;
    final uid = _user?.id;
    if (c == null || uid == null || groupId.isEmpty) {
      return RealtimeSubscription.noop();
    }
    try {
      final channel = c.channel('modsync:lan:$groupId:${++_channelSeq}');
      channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'lan_sessions',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'group_id',
          value: groupId,
        ),
        callback: (payload) {
          try {
            if (payload.eventType == PostgresChangeEvent.delete) {
              onSession(null);
              return;
            }
            final record = payload.newRecord;
            if (record['group_id'] == null || record['address'] == null) {
              onSession(null);
              return;
            }
            final session = LanSession.fromJson(
              Map<String, dynamic>.from(record),
            );
            onSession(session.isActive ? session : null);
          } catch (_) {
            // A malformed payload must never crash the Realtime callback.
          }
        },
      );
      return _subscribeChannel(channel);
    } catch (_) {
      return RealtimeSubscription.noop();
    }
  }

  /// Listens for broadcast `lan_mod_request` events on this group's channel.
  ///
  /// The broadcast channel topic is `modsync:lan_requests:<group_id>`; no
  /// database table is needed because requests are transient notifications.
  RealtimeSubscription subscribeToLanModRequests({
    required String groupId,
    required void Function(LanModRequest request) onRequest,
  }) {
    final c = _client;
    final uid = _user?.id;
    if (c == null || uid == null || groupId.isEmpty) {
      return RealtimeSubscription.noop();
    }
    try {
      final channel = c.channel('modsync:lan_requests:$groupId');
      channel.onBroadcast(
        event: 'lan_mod_request',
        callback: (payload) {
          try {
            final request = LanModRequest.fromJson(
              Map<String, dynamic>.from(payload),
            );
            if (request.requesterId.isEmpty || request.missingMods.isEmpty) {
              return;
            }
            onRequest(request);
          } catch (_) {
            // A malformed broadcast payload must never crash the callback.
          }
        },
      );
      return _subscribeChannel(channel);
    } catch (_) {
      return RealtimeSubscription.noop();
    }
  }

  /// Listens for changes to one group's transfers and recipient statuses.
  /// `mod_transfers` is filtered by `group_id`; `mod_recipients` has no
  /// group column, so RLS limits rows and the detail screen refreshes.
  RealtimeSubscription subscribeToGroupDetail({
    required String groupId,
    required void Function() onChange,
  }) {
    final c = _client;
    final uid = _user?.id;
    if (c == null || uid == null || groupId.isEmpty) {
      return RealtimeSubscription.noop();
    }
    try {
      final channel = c.channel('modsync:group:$groupId:${++_channelSeq}');
      void callback(PostgresChangePayload _) {
        try {
          onChange();
        } catch (_) {
          // Listener errors are contained so the socket stays healthy.
        }
      }

      channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'mod_transfers',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'group_id',
          value: groupId,
        ),
        callback: callback,
      );
      channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'mod_recipients',
        callback: callback,
      );
      return _subscribeChannel(channel);
    } catch (_) {
      return RealtimeSubscription.noop();
    }
  }

  RealtimeSubscription _subscribeChannel(RealtimeChannel channel) {
    final c = _client;
    channel.subscribe();
    late final RealtimeSubscription sub;
    sub = RealtimeSubscription(() async {
      _activeRealtime.remove(sub);
      try {
        if (c != null) {
          await c.removeChannel(channel);
        } else {
          await channel.unsubscribe();
        }
      } catch (_) {
        // Channel may already be gone (socket closed / signed out).
      }
    });
    _activeRealtime.add(sub);
    return sub;
  }

  void _cancelRealtime() {
    if (_activeRealtime.isEmpty) return;
    final subs = List<RealtimeSubscription>.of(_activeRealtime);
    _activeRealtime.clear();
    for (final sub in subs) {
      unawaited(sub.cancel());
    }
  }

  static RealtimeChangeType _mapRealtimeChange(PostgresChangeEvent event) {
    return switch (event) {
      PostgresChangeEvent.insert => RealtimeChangeType.insert,
      PostgresChangeEvent.update => RealtimeChangeType.update,
      PostgresChangeEvent.delete => RealtimeChangeType.delete,
      PostgresChangeEvent.all => RealtimeChangeType.update,
    };
  }

  // --- Internal helpers -----------------------------------------------------

  Future<Map<String, String>> _usernamesFor(List<String> userIds) async {
    final ids = userIds.toSet().toList();
    if (ids.isEmpty) return const <String, String>{};
    final rows = await client
        .from('users_profile')
        .select('id, username')
        .inFilter('id', ids);
    return <String, String>{
      for (final row in rows)
        if (row['id'] is String && row['username'] is String)
          row['id'] as String: row['username'] as String,
    };
  }

  Future<int> _memberCount(String groupId) async {
    final response = await client
        .from('group_members')
        .select('user_id')
        .eq('group_id', groupId)
        .count(CountOption.exact);
    return response.count;
  }

  GroupInfo _groupFromRow(Map<String, dynamic> row, {int memberCount = 0}) {
    return GroupInfo(
      id: row['id'] as String,
      name: (row['name'] as String?) ?? 'Group',
      inviteCode: (row['invite_code'] as String?) ?? '',
      createdBy: (row['created_by'] as String?) ?? '',
      memberCount: memberCount,
      createdAt: _asDate(row['created_at']),
    );
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static DateTime? _asDate(Object? value) {
    if (value is String && value.isNotEmpty) return DateTime.tryParse(value);
    return null;
  }

  @override
  void dispose() {
    _disposed = true;
    _authSub?.cancel();
    _cancelRealtime();
    super.dispose();
  }
}
