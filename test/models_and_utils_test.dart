import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:modsync/models/cloud_models.dart';
import 'package:modsync/models/mod_profile.dart';
import 'package:modsync/services/folder_service.dart';
import 'package:modsync/services/profile_store.dart';
import 'package:modsync/utils/auth_identity.dart';
import 'package:modsync/utils/cloud_errors.dart';
import 'package:modsync/utils/format.dart';
import 'package:modsync/utils/history.dart';
import 'package:modsync/utils/ids.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  group('ids', () {
    test('generateUuidV4 returns RFC 4122 version 4 UUIDs', () {
      final pattern = RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      );
      final seen = <String>{};
      for (var i = 0; i < 200; i++) {
        final id = generateUuidV4();
        expect(pattern.hasMatch(id), isTrue, reason: id);
        expect(seen.add(id), isTrue, reason: 'duplicate id $id');
      }
    });

    test('generateInviteCode returns 5 unambiguous characters', () {
      final code = generateInviteCode(Random(7));
      expect(code.length, 5);
      for (final rune in code.split('')) {
        expect(inviteCodeAlphabet.contains(rune), isTrue, reason: code);
      }
      // No confusing characters in the alphabet.
      expect(inviteCodeAlphabet.contains('0'), isFalse);
      expect(inviteCodeAlphabet.contains('O'), isFalse);
      expect(inviteCodeAlphabet.contains('1'), isFalse);
      expect(inviteCodeAlphabet.contains('I'), isFalse);
    });

    test('normalizeInviteCode trims and upper-cases', () {
      expect(normalizeInviteCode('  ab2cd '), 'AB2CD');
    });

    test('inviteCodeValidationMessage validates empty, length and shape', () {
      expect(inviteCodeValidationMessage(''), 'Enter the invite code.');
      expect(inviteCodeValidationMessage('   '), 'Enter the invite code.');
      expect(
        inviteCodeValidationMessage('ab'),
        'Invite codes are 5 characters long.',
      );
      expect(
        inviteCodeValidationMessage('abcdef'),
        'Invite codes are 5 characters long.',
      );
      expect(inviteCodeValidationMessage('  ab2cd '), isNull);
      expect(inviteCodeValidationMessage('ZZZZZ'), isNull);
    });
  });

  group('auth identity mapping', () {
    test('maps username -> <name>@modsync.local and pin -> <pin>_modsync', () {
      expect(normalizeUsername('  Alice_99 '), 'alice_99');
      expect(authEmailFor('Alice_99'), 'alice_99@modsync.local');
      expect(authPasswordFor(' 0420 '), '0420_modsync');
      expect(usernameFromEmail('bob@modsync.local'), 'bob');
      expect(usernameFromEmail(null), 'user');
      expect(usernameFromEmail('@modsync.local'), 'user');
    });

    test('validates usernames', () {
      expect(isValidUsername('alice'), isTrue);
      expect(isValidUsername('Alice_99'), isTrue);
      expect(isValidUsername('ab'), isFalse);
      expect(isValidUsername('a' * 21), isFalse);
      expect(isValidUsername('has space'), isFalse);
      expect(isValidUsername('bad-name'), isFalse);
      expect(usernameValidationMessage(''), 'Enter a name.');
      expect(usernameValidationMessage('ab'), contains('3-20 characters'));
      expect(usernameValidationMessage('Alice_99'), isNull);
    });

    test('validates 4-digit PINs', () {
      expect(isValidPin('1234'), isTrue);
      expect(isValidPin(' 0000 '), isTrue);
      expect(isValidPin('123'), isFalse);
      expect(isValidPin('12345'), isFalse);
      expect(isValidPin('12a4'), isFalse);
      expect(pinValidationMessage(''), 'Enter your 4-digit PIN.');
      expect(pinValidationMessage('12'), 'The PIN must be exactly 4 digits.');
      expect(pinValidationMessage('1234'), isNull);
    });
  });

  group('format helpers', () {
    test('formatFileSize', () {
      expect(formatFileSize(-1), 'Size unknown');
      expect(formatFileSize(0), '0.0 KB');
      expect(formatFileSize(1536), '1.5 KB');
      expect(formatFileSize(100 * 1024), '100 KB');
      expect(formatFileSize(2621440), '2.50 MB');
      expect(formatFileSize(50 * 1024 * 1024), '50.0 MB');
    });

    test('formatShortDateTime', () {
      expect(formatShortDateTime(null), '');
      expect(
        formatShortDateTime(DateTime(2026, 1, 2, 3, 4)),
        '2026-01-02 03:04',
      );
    });
  });

  group('ModProfile', () {
    const profile = ModProfile(
      id: 'p1',
      name: 'Main Forge',
      loader: 'Forge',
      mcVersion: '1.20.1',
      folderUriOrPath: r'C:\Mods\Forge1201',
    );

    test('JSON round-trips', () {
      final restored = ModProfile.fromJson(profile.toJson());
      expect(restored, isNotNull);
      expect(restored!.id, profile.id);
      expect(restored.name, profile.name);
      expect(restored.loader, profile.loader);
      expect(restored.mcVersion, profile.mcVersion);
      expect(restored.folderUriOrPath, profile.folderUriOrPath);
    });

    test('copyWith keeps the id and replaces only given fields', () {
      final changed = profile.copyWith(
        name: 'Renamed',
        folderUriOrPath: r'D:\Mods\New',
      );
      expect(changed.id, 'p1');
      expect(changed.name, 'Renamed');
      expect(changed.loader, 'Forge');
      expect(changed.mcVersion, '1.20.1');
      expect(changed.folderUriOrPath, r'D:\Mods\New');
    });

    test('matches loader + MC version case-insensitively and trimmed', () {
      expect(profile.matches('forge', ' 1.20.1 '), isTrue);
      expect(profile.matches('Fabric', '1.20.1'), isFalse);
      expect(profile.matches('Forge', '1.20.2'), isFalse);
    });

    test('fromJson canonicalises the loader and rejects malformed entries', () {
      final lowercase = ModProfile.fromJson(<String, dynamic>{
        ...profile.toJson(),
        'loader': 'fabric',
      });
      expect(lowercase?.loader, 'Fabric');
      expect(ModProfile.fromJson(null), isNull);
      expect(ModProfile.fromJson('nope'), isNull);
      expect(ModProfile.fromJson(<String, dynamic>{'id': 'x'}), isNull);
      expect(
        ModProfile.fromJson(<String, dynamic>{
          ...profile.toJson(),
          'loader': 'Rift',
        }),
        isNull,
      );
      expect(
        ModProfile.fromJson(<String, dynamic>{...profile.toJson(), 'name': ''}),
        isNull,
      );
    });

    test('decodeProfiles tolerates garbage and drops duplicates', () {
      expect(decodeProfiles(null), isEmpty);
      expect(decodeProfiles(''), isEmpty);
      expect(decodeProfiles('not json'), isEmpty);
      expect(decodeProfiles('{"a": 1}'), isEmpty);
      final raw =
          '[${jsonEncode(profile.toJson())}, '
          '${jsonEncode(profile.toJson())}, {"id": "bad"}, 42]';
      final decoded = decodeProfiles(raw);
      expect(decoded, hasLength(1));
      expect(decoded.single.id, 'p1');
      expect(
        decodeProfiles(encodeProfiles([profile])).single.name,
        'Main Forge',
      );
    });
  });

  group('ProfileStore', () {
    test('loads an empty list and marks itself loaded', () async {
      final store = ProfileStore(preferences: SharedPreferencesAsync());
      expect(store.loaded, isFalse);
      await store.load();
      expect(store.loaded, isTrue);
      expect(store.profiles, isEmpty);
    });

    test('persists add / update / remove as a JSON list', () async {
      final prefs = SharedPreferencesAsync();
      final store = ProfileStore(preferences: prefs);
      await store.load();

      const forge = ModProfile(
        id: 'a',
        name: 'Forge 1.20.1',
        loader: 'Forge',
        mcVersion: '1.20.1',
        folderUriOrPath: r'C:\Mods\A',
      );
      const forgeCopy = ModProfile(
        id: 'b',
        name: 'Forge copy',
        loader: 'Forge',
        mcVersion: '1.20.1',
        folderUriOrPath: r'C:\Mods\B',
      );
      const fabric = ModProfile(
        id: 'c',
        name: 'Fabric 1.20.1',
        loader: 'Fabric',
        mcVersion: '1.20.1',
        folderUriOrPath: r'C:\Mods\C',
      );
      await store.add(forge);
      await store.add(forgeCopy);
      await store.add(fabric);
      expect(store.profiles.map((p) => p.id), ['a', 'b', 'c']);
      expect(store.profileById('b')?.name, 'Forge copy');
      expect(store.profileById('missing'), isNull);
      expect(store.matching('Forge', '1.20.1').map((p) => p.id), ['a', 'b']);
      expect(store.matching('Forge', '1.19.2'), isEmpty);

      final raw = await prefs.getString(ProfileStore.storageKey);
      expect(raw, isNotNull);
      expect(decodeProfiles(raw).map((p) => p.id), ['a', 'b', 'c']);

      // A second store instance reads the persisted list.
      final other = ProfileStore(preferences: SharedPreferencesAsync());
      await other.load();
      expect(other.profiles.map((p) => p.id), ['a', 'b', 'c']);

      await store.update(
        forge.copyWith(name: 'Forge renamed', folderUriOrPath: r'D:\Mods\A2'),
      );
      expect(store.profileById('a')?.name, 'Forge renamed');
      expect(store.profileById('a')?.folderUriOrPath, r'D:\Mods\A2');

      await store.remove('b');
      expect(store.profiles.map((p) => p.id), ['a', 'c']);
      final afterRemove = ProfileStore(preferences: SharedPreferencesAsync());
      await afterRemove.load();
      expect(afterRemove.profiles.map((p) => p.id), ['a', 'c']);
    });

    test('notifies listeners on add and update', () async {
      final store = ProfileStore(preferences: SharedPreferencesAsync());
      await store.load();
      var notifications = 0;
      store.addListener(() => notifications++);
      const profile = ModProfile(
        id: 'a',
        name: 'A',
        loader: 'Quilt',
        mcVersion: '1.21',
        folderUriOrPath: r'C:\Mods\A',
      );
      await store.add(profile);
      await store.update(profile.copyWith(name: 'B'));
      expect(notifications, 2);
    });

    test('update throws StateError for an unknown id', () async {
      final store = ProfileStore(preferences: SharedPreferencesAsync());
      await store.load();
      expect(
        () => store.update(
          const ModProfile(
            id: 'missing',
            name: 'x',
            loader: 'Forge',
            mcVersion: '1.20.1',
            folderUriOrPath: 'somewhere',
          ),
        ),
        throwsStateError,
      );
    });
  });

  group('friendlyCloudError', () {
    test('CloudException and FolderOperationException keep their message', () {
      expect(
        friendlyCloudError(const CloudException('Invalid invite code.')),
        'Invalid invite code.',
      );
      expect(
        friendlyCloudError(const FolderOperationException('Pick a folder.')),
        'Pick a folder.',
      );
    });

    test('maps common auth errors', () {
      expect(
        friendlyCloudError(
          const AuthException(
            'Invalid login credentials',
            code: 'invalid_credentials',
          ),
        ),
        'Invalid name or PIN.',
      );
      expect(
        friendlyCloudError(
          const AuthException(
            'User already registered',
            code: 'user_already_exists',
          ),
        ),
        contains('already registered'),
      );
      expect(
        friendlyCloudError(
          const AuthException(
            'Email not confirmed',
            code: 'email_not_confirmed',
          ),
        ),
        contains('confirm'),
      );
    });

    test('maps missing table / permission / duplicate Postgres errors', () {
      expect(
        friendlyCloudError(
          const PostgrestException(
            message: 'permission denied for table app_config',
            code: '42501',
          ),
        ),
        contains('supabase/schema.sql'),
      );
      expect(
        friendlyCloudError(
          const PostgrestException(
            message: 'relation "public.groups" does not exist',
            code: '42P01',
          ),
        ),
        contains('supabase/schema.sql'),
      );
      expect(
        friendlyCloudError(
          const PostgrestException(message: 'duplicate key', code: '23505'),
        ),
        contains('already exists'),
      );
    });

    test('maps storage and folder errors', () {
      expect(
        friendlyCloudError(
          const StorageException('Object not found', statusCode: '404'),
        ),
        contains('no longer in Storage'),
      );
      expect(
        friendlyCloudError(
          const StorageException(
            'new row violates row-level security policy',
            statusCode: '403',
          ),
        ),
        contains('supabase/schema.sql'),
      );
      expect(
        friendlyCloudError(const FileSystemException('Cannot open file')),
        contains('FileSystemException'),
      );
    });
  });

  group('history helpers', () {
    TransferHistoryEntry entry({
      required String transferId,
      String? recipientRowId,
      required TransferDirection direction,
      required RecipientStatus status,
      DateTime? createdAt,
      String fileName = 'mod.jar',
      String counterpartUsername = 'bob',
    }) {
      return TransferHistoryEntry(
        transferId: transferId,
        recipientRowId: recipientRowId,
        direction: direction,
        fileName: fileName,
        fileSize: 1024,
        loader: 'Forge',
        mcVersion: '1.20.1',
        counterpartUsername: counterpartUsername,
        status: status,
        createdAt: createdAt,
      );
    }

    test('historyCutoff and isHistoryOlderThan use a strict 7-day window', () {
      final now = DateTime.utc(2026, 12, 30, 12);
      expect(historyRetention, const Duration(days: 7));
      expect(historyCutoff(now), DateTime.utc(2026, 12, 23, 12));
      expect(
        isHistoryOlderThan(DateTime.utc(2026, 12, 23, 11, 59), now),
        isTrue,
      );
      expect(isHistoryOlderThan(DateTime.utc(2026, 12, 23, 12), now), isFalse);
      expect(isHistoryOlderThan(DateTime.utc(2026, 12, 29), now), isFalse);
      expect(isHistoryOlderThan(null, now), isFalse);
    });

    test('sortHistoryNewestFirst orders newest first and respects limit', () {
      final older = entry(
        transferId: 't1',
        direction: TransferDirection.received,
        status: RecipientStatus.accepted,
        createdAt: DateTime.utc(2026, 12, 20),
      );
      final middle = entry(
        transferId: 't2',
        direction: TransferDirection.received,
        status: RecipientStatus.accepted,
        createdAt: DateTime.utc(2026, 12, 25),
      );
      final newest = entry(
        transferId: 't3',
        direction: TransferDirection.received,
        status: RecipientStatus.pending,
        createdAt: DateTime.utc(2026, 12, 29),
      );
      final unknown = entry(
        transferId: 't4',
        direction: TransferDirection.received,
        status: RecipientStatus.pending,
      );
      final sorted = sortHistoryNewestFirst([older, unknown, newest, middle]);
      expect(sorted.map((e) => e.transferId), ['t3', 't2', 't1', 't4']);
      expect(
        sortHistoryNewestFirst([
          older,
          newest,
          middle,
        ], limit: 2).map((e) => e.transferId),
        ['t3', 't2'],
      );
    });

    test(
      'oldHistoryEntries keeps pending, fresh and pending-transfer rows',
      () {
        final now = DateTime.utc(2026, 12, 30, 12);
        final old = DateTime.utc(2026, 12, 20);
        final fresh = DateTime.utc(2026, 12, 29);

        final oldReceivedDone = entry(
          transferId: 'r-done',
          recipientRowId: 'rr1',
          direction: TransferDirection.received,
          status: RecipientStatus.accepted,
          createdAt: old,
        );
        final oldReceivedPending = entry(
          transferId: 'r-pending',
          recipientRowId: 'rr2',
          direction: TransferDirection.received,
          status: RecipientStatus.pending,
          createdAt: old,
        );
        final freshReceived = entry(
          transferId: 'r-fresh',
          recipientRowId: 'rr3',
          direction: TransferDirection.received,
          status: RecipientStatus.accepted,
          createdAt: fresh,
        );
        final oldSentDoneA = entry(
          transferId: 's-done',
          direction: TransferDirection.sent,
          status: RecipientStatus.accepted,
          counterpartUsername: 'carol',
          createdAt: old,
        );
        final oldSentDoneB = entry(
          transferId: 's-done',
          direction: TransferDirection.sent,
          status: RecipientStatus.rejected,
          counterpartUsername: 'dave',
          createdAt: old,
        );
        final oldSentPendingA = entry(
          transferId: 's-pending',
          direction: TransferDirection.sent,
          status: RecipientStatus.accepted,
          counterpartUsername: 'carol',
          createdAt: old,
        );
        final oldSentPendingB = entry(
          transferId: 's-pending',
          direction: TransferDirection.sent,
          status: RecipientStatus.pending,
          counterpartUsername: 'dave',
          createdAt: old,
        );

        final eligible = oldHistoryEntries(<TransferHistoryEntry>[
          oldReceivedDone,
          oldReceivedPending,
          freshReceived,
          oldSentDoneA,
          oldSentDoneB,
          oldSentPendingA,
          oldSentPendingB,
        ], now);

        expect(eligible.map((e) => (e.transferId, e.status)).toList(), [
          ('r-done', RecipientStatus.accepted),
          ('s-done', RecipientStatus.accepted),
          ('s-done', RecipientStatus.rejected),
        ]);
        expect(isCompletedHistoryEntry(oldSentDoneA), isTrue);
        expect(isCompletedHistoryEntry(oldReceivedPending), isFalse);
      },
    );
  });
}
