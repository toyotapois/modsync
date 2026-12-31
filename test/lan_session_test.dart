import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:modsync/models/lan_session.dart';
import 'package:modsync/services/bore_client.dart';
import 'package:modsync/services/bore_relay_store.dart';
import 'package:modsync/services/folder_service.dart';
import 'package:modsync/services/ignored_mods_store.dart';
import 'package:modsync/services/lan_tunnel_service.dart';
import 'package:modsync/utils/bore_relay.dart';
import 'package:modsync/utils/lan_address.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// Test double for [BoreClient] used through [BoreClientFactory].
class _FakeBoreClient extends BoreClient {
  _FakeBoreClient({
    required super.localPort,
    this.addressToReturn = 'bore.pub:34812',
    this.startGate,
  });

  final String addressToReturn;
  final Completer<void>? startGate;

  int startCalls = 0;
  int stopCalls = 0;
  void Function(String reason)? unexpectedCallback;

  @override
  Future<String> start({
    void Function(String reason)? onUnexpectedDisconnect,
  }) async {
    startCalls++;
    unexpectedCallback = onUnexpectedDisconnect;
    if (startGate != null) await startGate!.future;
    return addressToReturn;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  void triggerUnexpectedDisconnect(String reason) {
    unexpectedCallback?.call(reason);
  }
}

/// Test double that fails every start with [error].
class _FailingBoreClient extends BoreClient {
  _FailingBoreClient({required super.localPort, required this.error});

  final Object error;
  int startCalls = 0;
  int stopCalls = 0;

  @override
  Future<String> start({
    void Function(String reason)? onUnexpectedDisconnect,
  }) async {
    startCalls++;
    throw error;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }
}

void main() {
  group('parseBoreAddress', () {
    test('extracts bore.pub:<port> from normal stdout/stderr lines', () {
      expect(
        parseBoreAddress(
          '2026-12-30T10:00:00Z  INFO listening at bore.pub:34812',
        ),
        'bore.pub:34812',
      );
      expect(parseBoreAddress('bore.pub:54321'), 'bore.pub:54321');
      expect(
        parseBoreAddress('INFO connection established: bore.pub:25565 ready'),
        'bore.pub:25565',
      );
      expect(parseBoreAddress('(bore.pub:1)'), 'bore.pub:1');
      expect(parseBoreAddress('bore.pub:65535.'), 'bore.pub:65535');
    });

    test('is case-insensitive and strips ANSI color/OSC codes', () {
      expect(parseBoreAddress('BORE.PUB:40000'), 'bore.pub:40000');
      expect(
        parseBoreAddress('\x1b[32mListening at bore.pub:34812\x1b[0m'),
        'bore.pub:34812',
      );
      expect(
        parseBoreAddress('\x1b[1;36mINFO\x1b[0m bore.pub:12345'),
        'bore.pub:12345',
      );
      expect(
        parseBoreAddress('\x1b]8;;https://example.com\x07bore.pub:23456'),
        'bore.pub:23456',
      );
      expect(stripAnsiCodes('\x1b[31mred\x1b[0m'), 'red');
    });

    test('rejects lines without a valid bore.pub port', () {
      expect(parseBoreAddress(''), isNull);
      expect(parseBoreAddress('no address here'), isNull);
      expect(parseBoreAddress('bore.pub:0'), isNull);
      expect(parseBoreAddress('bore.pub:65536'), isNull);
      expect(parseBoreAddress('bore.pub:123456'), isNull);
      expect(parseBoreAddress('bore.pub:abc'), isNull);
      expect(parseBoreAddress('bore.pub:'), isNull);
      expect(parseBoreAddress('evilbore.pub:1234'), isNull);
      expect(parseBoreAddress('https://bore.pub:1234'), isNull);
    });
  });

  group('validateLanPort', () {
    test('accepts integers in 1..65535', () {
      expect(validateLanPort('1'), isNull);
      expect(validateLanPort('25565'), isNull);
      expect(validateLanPort('54321'), isNull);
      expect(validateLanPort('65535'), isNull);
      expect(validateLanPort(' 54321 '), isNull);
    });

    test('rejects empty, non-numeric and out-of-range values', () {
      expect(validateLanPort(''), 'Enter the Minecraft LAN port.');
      expect(validateLanPort('   '), 'Enter the Minecraft LAN port.');
      expect(validateLanPort('0'), isNotNull);
      expect(validateLanPort('65536'), isNotNull);
      expect(validateLanPort('-1'), isNotNull);
      expect(validateLanPort('abc'), isNotNull);
      expect(validateLanPort('12.5'), isNotNull);
      expect(validateLanPort('12 34'), isNotNull);
      expect(validateLanPort('999999999999999999999'), isNotNull);
      expect(validateLanPort('0'), 'The port must be between 1 and 65535.');
    });
  });

  group('validateManualLanAddress', () {
    test('accepts host:port, domain and IP formats after trimming', () {
      expect(validateManualLanAddress('bore.pub:34812'), isNull);
      expect(validateManualLanAddress('  play.example.net:25565  '), isNull);
      expect(validateManualLanAddress('192.168.1.20:25565'), isNull);
      expect(validateManualLanAddress('0.0.0.0:1'), isNull);
      expect(validateManualLanAddress('localhost:25565'), isNull);
      expect(validateManualLanAddress('my-server.local:1024'), isNull);
      expect(validateManualLanAddress('[2001:db8::1]:25565'), isNull);
      expect(validateManualLanAddress('[::1]:25565'), isNull);
    });

    test('rejects empty, whitespace, newlines and malformed addresses', () {
      expect(
        validateManualLanAddress(''),
        'Enter the public address (host:port).',
      );
      expect(
        validateManualLanAddress('   '),
        'Enter the public address (host:port).',
      );
      expect(
        validateManualLanAddress('play.example.net'),
        contains('with a port'),
      );
      expect(validateManualLanAddress('host:'), isNotNull);
      expect(validateManualLanAddress(':25565'), isNotNull);
      expect(validateManualLanAddress('host:0'), isNotNull);
      expect(validateManualLanAddress('host:65536'), isNotNull);
      expect(validateManualLanAddress('host:abc'), isNotNull);
      expect(
        validateManualLanAddress('play example.net:25565'),
        contains('spaces'),
      );
      expect(
        validateManualLanAddress('play.example.net:25565\nnext'),
        contains('spaces'),
      );
      expect(validateManualLanAddress('play.example.net:25565\n'), isNotNull);
      expect(validateManualLanAddress('http://example.com:1234'), isNotNull);
      expect(validateManualLanAddress('999.1.1.1:25565'), isNotNull);
      expect(validateManualLanAddress('192.168.1:25565'), isNotNull);
      expect(validateManualLanAddress('host..example.com:25565'), isNotNull);
      expect(validateManualLanAddress('-bad.com:25565'), isNotNull);
      expect(validateManualLanAddress('bad_host.com:25565'), isNotNull);
      expect(validateManualLanAddress('host:1234:5678'), isNotNull);
      expect(validateManualLanAddress('2001:db8::1:25565'), isNotNull);
      expect(validateManualLanAddress('[gggg::1]:25565'), isNotNull);
      expect(validateManualLanAddress('[2001:db8::1]25565'), isNotNull);
    });
  });

  group('LanSession model', () {
    test('toJson uses the lan_sessions columns and fromJson round-trips', () {
      final updated = DateTime.utc(2026, 12, 30, 11, 22, 33);
      final session = LanSession(
        groupId: 'g1',
        hostId: 'u-alice',
        address: 'bore.pub:34812',
        note: '1.20.1 Fabric',
        isActive: true,
        updatedAt: updated,
        mcVersion: '1.20.1',
        loader: 'Fabric',
        requiredMods: const <String>['sodium.jar', 'lithium.jar'],
      );
      final json = session.toJson();
      expect(json, <String, dynamic>{
        'group_id': 'g1',
        'host_id': 'u-alice',
        'address': 'bore.pub:34812',
        'note': '1.20.1 Fabric',
        'is_active': true,
        'updated_at': updated.toIso8601String(),
        'mc_version': '1.20.1',
        'loader': 'Fabric',
        'required_mods': <String>['sodium.jar', 'lithium.jar'],
      });
      final decoded = LanSession.fromJson(json);
      expect(decoded.groupId, 'g1');
      expect(decoded.hostId, 'u-alice');
      expect(decoded.address, 'bore.pub:34812');
      expect(decoded.note, '1.20.1 Fabric');
      expect(decoded.isActive, isTrue);
      expect(decoded.updatedAt, updated);
      expect(decoded.mcVersion, '1.20.1');
      expect(decoded.loader, 'Fabric');
      expect(decoded.requiredMods, <String>['sodium.jar', 'lithium.jar']);
    });

    test('fromJson stays backward-compatible with old rows', () {
      final session = LanSession.fromJson(<String, dynamic>{
        'group_id': 'g2',
        'host_id': 'u-bob',
        'address': ' play.example.net:25565 ',
        'note': '   ',
        'updated_at': 'not-a-date',
      });
      expect(session.address, 'play.example.net:25565');
      expect(session.note, isNull);
      expect(session.isActive, isTrue);
      expect(session.updatedAt, isNull);
      expect(session.mcVersion, isNull);
      expect(session.loader, isNull);
      expect(session.requiredMods, isEmpty);

      final brokenMods = LanSession.fromJson(<String, dynamic>{
        'group_id': 'g3',
        'host_id': 'u-bob',
        'address': 'bore.pub:1234',
        'required_mods': <String>['  ', r'C:\mods\Sodium.jar', 'sodium.jar'],
        'mc_version': '  1.20.1  ',
        'loader': '  Fabric  ',
      });
      expect(brokenMods.requiredMods, <String>['Sodium.jar']);
      expect(brokenMods.mcVersion, '1.20.1');
      expect(brokenMods.loader, 'Fabric');

      final nonListMods = LanSession.fromJson(<String, dynamic>{
        'group_id': 'g4',
        'host_id': 'u-bob',
        'address': 'bore.pub:1234',
        'required_mods': 'oops',
      });
      expect(nonListMods.requiredMods, isEmpty);
    });

    test('copyWith updates fields and can clear optional fields', () {
      final base = LanSession(
        groupId: 'g1',
        hostId: 'u-alice',
        address: 'bore.pub:1000',
        note: 'old',
        isActive: true,
        mcVersion: '1.20.1',
        loader: 'Fabric',
        requiredMods: const <String>['a.jar'],
      );
      final changed = base.copyWith(
        address: 'bore.pub:2000',
        note: 'new',
        isActive: false,
        mcVersion: '1.21',
        loader: 'NeoForge',
        requiredMods: const <String>['b.jar', 'c.jar'],
      );
      expect(changed.address, 'bore.pub:2000');
      expect(changed.note, 'new');
      expect(changed.isActive, isFalse);
      expect(changed.mcVersion, '1.21');
      expect(changed.loader, 'NeoForge');
      expect(changed.requiredMods, <String>['b.jar', 'c.jar']);
      final cleared = changed.copyWith(
        clearNote: true,
        clearMcVersion: true,
        clearLoader: true,
      );
      expect(cleared.note, isNull);
      expect(cleared.mcVersion, isNull);
      expect(cleared.loader, isNull);
      expect(cleared.groupId, 'g1');
      expect(cleared.hostId, 'u-alice');
    });

    test('normalizeLanNote trims and treats blank notes as null', () {
      expect(normalizeLanNote(null), isNull);
      expect(normalizeLanNote('   '), isNull);
      expect(normalizeLanNote('  1.20.1 Fabric '), '1.20.1 Fabric');
    });
  });

  group('Required mods helpers', () {
    test('normalizeLanMeta trims, nulls blanks and caps at 32 chars', () {
      expect(normalizeLanMeta(null), isNull);
      expect(normalizeLanMeta('   '), isNull);
      expect(normalizeLanMeta('  1.20.1 '), '1.20.1');
      expect(normalizeLanMeta('Fabric'), 'Fabric');
      final long = 'x' * 50;
      final normalized = normalizeLanMeta(long);
      expect(normalized, isNotNull);
      expect(normalized!.length, lanMetaMaxLength);
      expect(normalized, 'x' * 32);
    });

    test('sanitizeRequiredMods strips paths/disabled, dedupes and caps', () {
      expect(
        sanitizeRequiredMods(<String>[
          '  ',
          r'C:\Users\me\mods\Sodium.jar',
          'sodium.jar',
          '/tmp/LITHIUM.JAR.DISABLED',
          'sodium.jar.disabled',
          '  Iris.jar  ',
          '.disabled',
        ]),
        <String>['Sodium.jar', 'LITHIUM.JAR', 'Iris.jar'],
      );

      final longName = '${'a' * 130}.jar';
      final sanitizedLong = sanitizeRequiredMods(<String>[longName]);
      expect(sanitizedLong.single.length, lanRequiredModsMaxNameLength);

      final many = List<String>.generate(250, (index) => 'mod_$index.jar');
      final capped = sanitizeRequiredMods(many);
      expect(capped.length, lanRequiredModsMaxCount);
      expect(capped.first, 'mod_0.jar');
      expect(capped.last, 'mod_199.jar');
    });

    test('compareRequiredMods separates matched, disabled and missing', () {
      const local = <ModFile>[
        ModFile(id: '1', name: 'Sodium.JAR', sizeBytes: 1),
        ModFile(id: '2', name: 'lithium.jar.disabled', sizeBytes: 1),
        ModFile(id: '3', name: 'other.jar', sizeBytes: 1),
        ModFile(id: '4', name: 'iris.jar', sizeBytes: 1),
        ModFile(id: '5', name: 'iris.jar.disabled', sizeBytes: 1),
      ];
      final result = compareRequiredMods(<String>[
        'sodium.jar',
        'LITHIUM.JAR',
        'Missing.jar',
        'iris.jar',
        r'C:\mods\extra.jar',
      ], local);
      expect(result.matched, <String>['sodium.jar', 'iris.jar']);
      expect(result.disabled, <String>['LITHIUM.JAR']);
      expect(result.missing, <String>['Missing.jar', 'extra.jar']);
      expect(result.isReady, isFalse);
      expect(result.total, 5);
      expect(result.missingOrDisabled, <String>[
        'Missing.jar',
        'extra.jar',
        'LITHIUM.JAR',
      ]);
    });

    test('compareRequiredMods reports ready when every mod is enabled', () {
      const local = <ModFile>[
        ModFile(id: '1', name: 'Sodium.jar', sizeBytes: 1),
        ModFile(id: '2', name: 'Lithium.jar', sizeBytes: 1),
      ];
      final result = compareRequiredMods(<String>[
        'sodium.jar',
        'LITHIUM.JAR',
      ], local);
      expect(result.matched, <String>['sodium.jar', 'LITHIUM.JAR']);
      expect(result.disabled, isEmpty);
      expect(result.missing, isEmpty);
      expect(result.isReady, isTrue);
      expect(result.missingOrDisabled, isEmpty);
      expect(result.extras, isEmpty);
      expect(result.ignoredExtras, isEmpty);
    });

    test('compareRequiredMods splits non-required enabled mods into extras '
        'and ignoredExtras', () {
      const local = <ModFile>[
        ModFile(id: '1', name: 'Sodium.jar', sizeBytes: 1),
        ModFile(id: '2', name: 'Extra.jar', sizeBytes: 1),
        ModFile(id: '3', name: 'xaerominimap.JAR', sizeBytes: 1),
        ModFile(id: '4', name: 'off.jar.disabled', sizeBytes: 1),
        ModFile(id: '5', name: 'LITHIUM.JAR', sizeBytes: 1),
      ];
      final result = compareRequiredMods(
        <String>['sodium.jar', 'lithium.jar'],
        local,
        ignoredMods: <String>{'  XAEROMINIMAP.jar.disabled '},
      );
      expect(result.matched, <String>['sodium.jar', 'lithium.jar']);
      expect(result.missing, isEmpty);
      expect(result.disabled, isEmpty);
      expect(result.extras, <String>['Extra.jar']);
      expect(result.ignoredExtras, <String>['xaerominimap.JAR']);
      expect(result.isReady, isTrue);
    });

    test('compareRequiredMods ignores a required mod name in ignoredMods', () {
      const local = <ModFile>[
        ModFile(id: '1', name: 'Sodium.jar', sizeBytes: 1),
        ModFile(id: '2', name: 'Extra.jar', sizeBytes: 1),
      ];
      final result = compareRequiredMods(
        <String>['sodium.jar'],
        local,
        ignoredMods: <String>{'sodium.jar'},
      );
      expect(result.matched, <String>['sodium.jar']);
      expect(result.extras, <String>['Extra.jar']);
      expect(result.ignoredExtras, isEmpty);
    });
  });

  group('IgnoredModsStore', () {
    test(
      'persists a case-insensitive normalized set with add/remove/list',
      () async {
        SharedPreferencesAsyncPlatform.instance =
            InMemorySharedPreferencesAsync.empty();
        final prefs = SharedPreferencesAsync();
        final store = IgnoredModsStore(preferences: prefs);
        await store.load();
        expect(store.ignoredModNames, isEmpty);
        expect(store.isIgnored('sodium.jar'), isFalse);

        expect(await store.add(r'C:\mods\Sodium.JAR.disabled'), isTrue);
        expect(await store.add('sodium.jar'), isFalse);
        expect(await store.add('   '), isFalse);
        expect(store.isIgnored('SODIUM.JAR'), isTrue);
        expect(await store.contains('SODIUM.JAR'), isTrue);

        expect(await store.add('xaerominimap.jar'), isTrue);
        expect(await store.list(), <String>['sodium.jar', 'xaerominimap.jar']);

        final reloaded = IgnoredModsStore(preferences: prefs);
        await reloaded.load();
        expect(reloaded.ignoredModNames, <String>[
          'sodium.jar',
          'xaerominimap.jar',
        ]);
        expect(reloaded.isIgnored('XaeroMinimap.jar'), isTrue);

        expect(await reloaded.remove('SODIUM.JAR'), isTrue);
        expect(await reloaded.remove('sodium.jar'), isFalse);
        expect(reloaded.isIgnored('sodium.jar'), isFalse);
        expect(await reloaded.list(), <String>['xaerominimap.jar']);

        await reloaded.clear();
        expect(await reloaded.list(), isEmpty);
        final afterClear = IgnoredModsStore(preferences: prefs);
        await afterClear.load();
        expect(afterClear.ignoredModNames, isEmpty);
      },
    );

    test('unreadable stored JSON behaves like an empty set', () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final prefs = SharedPreferencesAsync();
      await prefs.setString(IgnoredModsStore.storageKey, '{not a list');
      final store = IgnoredModsStore(preferences: prefs);
      await store.load();
      expect(store.loaded, isTrue);
      expect(store.ignoredModNames, isEmpty);
    });
  });

  group('bore relay parsing and resolution', () {
    test('parses host:port, bare hosts, tcp:// and bracketed IPv6', () {
      expect(
        parseBoreRelay('bore.pub:7835'),
        const BoreRelay(host: 'bore.pub', port: 7835),
      );
      expect(
        parseBoreRelay('  Relay.Example.COM:443  '),
        const BoreRelay(host: 'relay.example.com', port: 443),
      );
      expect(
        parseBoreRelay('relay.example.com'),
        const BoreRelay(host: 'relay.example.com', port: 7835),
      );
      expect(
        parseBoreRelay('tcp://relay.example.com:9000'),
        const BoreRelay(host: 'relay.example.com', port: 9000),
      );
      expect(
        parseBoreRelay(' TCP://127.0.0.1:1234 '),
        const BoreRelay(host: '127.0.0.1', port: 1234),
      );
      expect(
        parseBoreRelay('[::1]:7835'),
        const BoreRelay(host: '::1', port: 7835),
      );
      expect(
        parseBoreRelay('[2001:DB8::1]'),
        const BoreRelay(host: '2001:db8::1', port: 7835),
      );
      expect(defaultBoreRelay.endpoint, 'bore.pub:7835');
      expect(const BoreRelay(host: '::1', port: 7835).endpoint, '[::1]:7835');
      expect(
        const BoreRelay(host: 'bore.pub', port: 7835),
        const BoreRelay(host: 'BORE.PUB', port: 7835),
      );
    });

    test('rejects invalid relays, schemes, whitespace and bad ports', () {
      for (final raw in <String>[
        '',
        '   ',
        'http://bore.pub:7835',
        'https://relay.example.com:443',
        'bore.pub:0',
        'bore.pub:65536',
        'bore.pub:abc',
        'bore.pub:',
        ':7835',
        'bore.pub:12 34',
        'bad host:7835',
        'bore.pub:7835\nnext',
        '999.1.1.1:7835',
        '2001:db8::1:7835',
        '[::1',
        '[gggg::1]:7835',
        '[2001:db8::1]:0',
        '[2001:db8::1]25565',
      ]) {
        expect(parseBoreRelay(raw), isNull, reason: raw);
        expect(validateBoreRelay(raw), isNotNull, reason: raw);
      }
    });

    test(
      'parses relay lists, deduplicating case-insensitively and skipping bad entries',
      () {
        expect(parseBoreRelayList(null), isEmpty);
        expect(parseBoreRelayList('  \n '), isEmpty);
        final list = parseBoreRelayList(
          ' bore.pub:7835, RELAY.Example.com:443\n'
          'bore.pub:7835\nbad entry, http://x:1, 127.0.0.1:9999, '
          '127.0.0.1:9999, relay.example.com:443 ',
        );
        expect(list, const <BoreRelay>[
          BoreRelay(host: 'bore.pub', port: 7835),
          BoreRelay(host: 'relay.example.com', port: 443),
          BoreRelay(host: '127.0.0.1', port: 9999),
        ]);
        expect(
          resolveBoreRelays(
            customRelay: const BoreRelay(
              host: 'custom.example.com',
              port: 8080,
            ),
            remoteRelays: const <BoreRelay>[
              BoreRelay(host: 'remote.example.com', port: 7000),
            ],
          ),
          const <BoreRelay>[BoreRelay(host: 'custom.example.com', port: 8080)],
        );
        expect(
          resolveBoreRelays(
            remoteRelays: const <BoreRelay>[
              BoreRelay(host: 'remote.example.com', port: 7000),
            ],
          ),
          const <BoreRelay>[BoreRelay(host: 'remote.example.com', port: 7000)],
        );
        expect(
          resolveBoreRelays(remoteRelays: const <BoreRelay>[]),
          const <BoreRelay>[BoreRelay(host: 'bore.pub', port: 7835)],
        );
      },
    );
  });

  group('BoreRelayStore', () {
    test('persists, reloads and clears the custom relay', () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final prefs = SharedPreferencesAsync();
      final store = BoreRelayStore(preferences: prefs);
      expect(await store.load(), isNull);

      final saved = await store.save('  tcp://Relay.Example.com:9000 ');
      expect(saved, const BoreRelay(host: 'relay.example.com', port: 9000));
      expect(
        await prefs.getString(BoreRelayStore.storageKey),
        'relay.example.com:9000',
      );

      final reloaded = BoreRelayStore(preferences: prefs);
      expect(
        await reloaded.load(),
        const BoreRelay(host: 'relay.example.com', port: 9000),
      );

      await expectLater(
        store.save('http://bad.example.com:7835'),
        throwsArgumentError,
      );
      expect(
        await prefs.getString(BoreRelayStore.storageKey),
        'relay.example.com:9000',
      );

      await store.clear();
      expect(await store.load(), isNull);
      expect(await prefs.getString(BoreRelayStore.storageKey), isNull);
    });

    test('invalid stored relay behaves like no override', () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final prefs = SharedPreferencesAsync();
      await prefs.setString(BoreRelayStore.storageKey, 'not a relay');
      final store = BoreRelayStore(preferences: prefs);
      expect(await store.load(), isNull);
    });
  });

  group('LanTunnelService', () {
    BoreClientFactory factoryFor(_FakeBoreClient client) {
      return ({required int localPort, String? host, int? controlPort}) =>
          client;
    }

    test('hosts through the injected pure-Dart client and FGS hooks', () async {
      final client = _FakeBoreClient(localPort: 25565);
      final fgsStarted = <String>[];
      var fgsStops = 0;
      final service = LanTunnelService(
        boreClientFactory: factoryFor(client),
        foregroundServiceStart: (address) async {
          fgsStarted.add(address);
          return true;
        },
        foregroundServiceStop: () async {
          fgsStops++;
        },
      );
      addTearDown(service.stop);

      final address = await service.start(25565);
      expect(address, 'bore.pub:34812');
      expect(service.isRunning, isTrue);
      expect(service.address, 'bore.pub:34812');
      expect(service.foregroundServiceGranted, isTrue);
      expect(client.startCalls, 1);
      expect(fgsStarted, <String>['bore.pub:34812']);
      expect(LanTunnelService.hasActiveTunnels, isTrue);

      await service.stop();
      await service.stop(); // Idempotent duplicate stop.
      expect(client.stopCalls, greaterThanOrEqualTo(1));
      expect(fgsStops, greaterThanOrEqualTo(1));
      expect(service.isRunning, isFalse);
      expect(service.address, isNull);
      expect(LanTunnelService.hasActiveTunnels, isFalse);
    });

    test(
      'foreground service denial still runs the tunnel and reports false',
      () async {
        final client = _FakeBoreClient(
          localPort: 25565,
          addressToReturn: 'bore.pub:41000',
        );
        var fgsStops = 0;
        final service = LanTunnelService(
          boreClientFactory: factoryFor(client),
          foregroundServiceStart: (address) async => false,
          foregroundServiceStop: () async {
            fgsStops++;
          },
        );
        addTearDown(service.stop);

        expect(await service.start(25565), 'bore.pub:41000');
        expect(service.isRunning, isTrue);
        expect(service.foregroundServiceGranted, isFalse);
        await service.stop();
        expect(fgsStops, greaterThanOrEqualTo(1));
      },
    );

    test('guards concurrent start() calls', () async {
      final gate = Completer<void>();
      final client = _FakeBoreClient(localPort: 25565, startGate: gate);
      final service = LanTunnelService(
        boreClientFactory: factoryFor(client),
        foregroundServiceStart: (_) async => true,
        foregroundServiceStop: () async {},
      );
      addTearDown(service.stop);

      final first = service.start(25565);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await expectLater(
        service.start(25565),
        throwsA(
          isA<LanTunnelException>().having(
            (error) => error.message,
            'message',
            contains('already starting or running'),
          ),
        ),
      );
      gate.complete();
      expect(await first, 'bore.pub:34812');
      expect(client.startCalls, 1);
    });

    test('stop() during handshake cancels cleanly and resets state', () async {
      final gate = Completer<void>();
      final client = _FakeBoreClient(localPort: 25565, startGate: gate);
      var fgsStops = 0;
      final service = LanTunnelService(
        boreClientFactory: factoryFor(client),
        foregroundServiceStart: (_) async => true,
        foregroundServiceStop: () async {
          fgsStops++;
        },
      );
      addTearDown(service.stop);

      final startFuture = service.start(25565);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(service.isStarting, isTrue);
      await service.stop();
      gate.complete();
      await expectLater(
        startFuture,
        throwsA(
          isA<LanTunnelException>().having(
            (error) => error.message,
            'message',
            contains('stopped'),
          ),
        ),
      );
      expect(service.isRunning, isFalse);
      expect(service.address, isNull);
      expect(service.isStarting, isFalse);
      expect(client.stopCalls, greaterThanOrEqualTo(1));
      expect(fgsStops, greaterThanOrEqualTo(1));
      expect(LanTunnelService.hasActiveTunnels, isFalse);
    });

    test(
      'unexpected disconnect resets state, stops FGS and notifies UI',
      () async {
        final client = _FakeBoreClient(localPort: 25565);
        var fgsStops = 0;
        final service = LanTunnelService(
          boreClientFactory: factoryFor(client),
          foregroundServiceStart: (_) async => true,
          foregroundServiceStop: () async {
            fgsStops++;
          },
        );
        addTearDown(service.stop);
        final reasons = <String>[];
        service.onUnexpectedDisconnect = reasons.add;

        await service.start(25565);
        expect(service.isRunning, isTrue);
        client.triggerUnexpectedDisconnect(
          'The bore tunnel connection failed.',
        );
        for (var i = 0; i < 50 && reasons.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }

        expect(reasons, <String>['The bore tunnel connection failed.']);
        expect(service.isRunning, isFalse);
        expect(service.address, isNull);
        expect(service.foregroundServiceGranted, isNull);
        expect(client.stopCalls, greaterThanOrEqualTo(1));
        expect(fgsStops, greaterThanOrEqualTo(1));
        expect(LanTunnelService.hasActiveTunnels, isFalse);
      },
    );

    test(
      'unreachable bore server throws a friendly manual fallback error',
      () async {
        // Grab a free local port, then close it so the connect fails fast.
        final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final closedPort = probe.port;
        await probe.close();
        final service = LanTunnelService(
          host: '127.0.0.1',
          controlPort: closedPort,
          handshakeTimeout: const Duration(seconds: 1),
        );
        addTearDown(service.stop);

        await expectLater(
          service.start(25565),
          throwsA(
            isA<LanTunnelException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('Could not reach 127.0.0.1:$closedPort'),
                contains('playit.gg'),
                contains('e4mc'),
                contains('ZeroTier'),
              ),
            ),
          ),
        );
        expect(service.isRunning, isFalse);
        expect(LanTunnelService.hasActiveTunnels, isFalse);
      },
    );

    test('falls back to the next relay and tracks activeRelay', () async {
      final attempts = <String>[];
      const first = BoreRelay(host: 'relay-a.example', port: 1111);
      const second = BoreRelay(host: 'relay-b.example', port: 2222);
      final service = LanTunnelService(
        boreClientFactory:
            ({required int localPort, String? host, int? controlPort}) {
              attempts.add('$host:$controlPort');
              if (controlPort == 1111) {
                return _FailingBoreClient(
                  localPort: localPort,
                  error: const BoreException(
                    'This bore server requires authentication (challenge).',
                  ),
                );
              }
              return _FakeBoreClient(
                localPort: localPort,
                addressToReturn: 'relay-b.example:40000',
              );
            },
        foregroundServiceStart: (_) async => true,
        foregroundServiceStop: () async {},
      );
      addTearDown(service.stop);

      final address = await service.start(
        25565,
        relays: const <BoreRelay>[first, second],
      );
      expect(address, 'relay-b.example:40000');
      expect(service.activeRelay, second);
      expect(service.isRunning, isTrue);
      expect(attempts, <String>[
        'relay-a.example:1111',
        'relay-b.example:2222',
      ]);
      await service.stop();
      expect(service.activeRelay, isNull);
    });

    test(
      'all relays failing throws a friendly error listing tried endpoints',
      () async {
        final attempts = <String>[];
        final service = LanTunnelService(
          boreClientFactory:
              ({required int localPort, String? host, int? controlPort}) {
                attempts.add('$host:$controlPort');
                return _FailingBoreClient(
                  localPort: localPort,
                  error: BoreException('Could not reach $host:$controlPort'),
                );
              },
          foregroundServiceStart: (_) async => true,
          foregroundServiceStop: () async {},
        );
        addTearDown(service.stop);

        await expectLater(
          service.start(
            25565,
            relays: const <BoreRelay>[
              BoreRelay(host: 'relay-a.example', port: 1111),
              BoreRelay(host: 'relay-b.example', port: 2222),
            ],
          ),
          throwsA(
            isA<LanTunnelException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('relay-a.example:1111'),
                contains('relay-b.example:2222'),
                contains('Or share address manually'),
                contains('playit.gg'),
                contains('ZeroTier'),
                contains('1.12.2'),
                contains('1.16.4'),
              ),
            ),
          ),
        );
        expect(attempts, <String>[
          'relay-a.example:1111',
          'relay-b.example:2222',
        ]);
        expect(service.isRunning, isFalse);
        expect(service.isStarting, isFalse);
        expect(service.activeRelay, isNull);
        expect(LanTunnelService.hasActiveTunnels, isFalse);
      },
    );

    test(
      'stop() during first relay handshake cancels without trying the next relay',
      () async {
        final gate = Completer<void>();
        final attempts = <String>[];
        final service = LanTunnelService(
          boreClientFactory:
              ({required int localPort, String? host, int? controlPort}) {
                attempts.add('$host:$controlPort');
                return _FakeBoreClient(
                  localPort: localPort,
                  addressToReturn: '$host:1',
                  startGate: gate,
                );
              },
          foregroundServiceStart: (_) async => true,
          foregroundServiceStop: () async {},
        );
        addTearDown(service.stop);

        final future = service.start(
          25565,
          relays: const <BoreRelay>[
            BoreRelay(host: 'relay-a.example', port: 1111),
            BoreRelay(host: 'relay-b.example', port: 2222),
          ],
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(service.isStarting, isTrue);
        expect(attempts, <String>['relay-a.example:1111']);
        await service.stop();
        gate.complete();
        await expectLater(
          future,
          throwsA(
            isA<LanTunnelException>().having(
              (error) => error.message,
              'message',
              contains('stopped'),
            ),
          ),
        );
        expect(attempts, <String>['relay-a.example:1111']);
        expect(service.isStarting, isFalse);
        expect(service.isRunning, isFalse);
        expect(service.activeRelay, isNull);
      },
    );

    test(
      'stopAllActive stops active pure-Dart tunnel and runs hooks',
      () async {
        final client = _FakeBoreClient(localPort: 25565);
        var fgsStops = 0;
        final service = LanTunnelService(
          boreClientFactory: factoryFor(client),
          foregroundServiceStart: (_) async => true,
          foregroundServiceStop: () async {
            fgsStops++;
          },
        );
        await service.start(25565);
        expect(LanTunnelService.hasActiveTunnels, isTrue);

        var hookCalls = 0;
        Future<void> hook() async {
          hookCalls++;
        }

        LanTunnelService.registerBeforeExitHook(hook);
        addTearDown(() => LanTunnelService.unregisterBeforeExitHook(hook));

        await LanTunnelService.stopAllActive();
        expect(client.stopCalls, greaterThanOrEqualTo(1));
        expect(fgsStops, greaterThanOrEqualTo(1));
        expect(hookCalls, 1);
        expect(service.isRunning, isFalse);
        expect(LanTunnelService.hasActiveTunnels, isFalse);
      },
    );

    test('stop() always calls the foreground service stop hook', () async {
      var fgsStops = 0;
      final service = LanTunnelService(
        foregroundServiceStop: () async {
          fgsStops++;
        },
      );
      await service.stop();
      expect(fgsStops, 1);
    });
  });
}
