import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:modsync/models/lan_session.dart';
import 'package:modsync/services/lan_tunnel_service.dart';
import 'package:modsync/utils/lan_address.dart';
import 'package:path/path.dart' as p;

class _FakeProcess implements Process {
  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final StreamController<List<int>> _stderr = StreamController<List<int>>();
  final Completer<int> _exit = Completer<int>();
  int killCalls = 0;
  ProcessSignal? lastSignal;

  @override
  int get pid => 4242;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  Future<int> get exitCode => _exit.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killCalls++;
    lastSignal = signal;
    if (!_exit.isCompleted) _exit.complete(-1);
    return true;
  }

  void emitStdout(String line) => _stdout.add(utf8.encode('$line\n'));

  void emitStderr(String line) => _stderr.add(utf8.encode('$line\n'));

  Future<void> finish() async {
    if (!_exit.isCompleted) _exit.complete(0);
    await _stdout.close();
    await _stderr.close();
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
      );
      final json = session.toJson();
      expect(json, <String, dynamic>{
        'group_id': 'g1',
        'host_id': 'u-alice',
        'address': 'bore.pub:34812',
        'note': '1.20.1 Fabric',
        'is_active': true,
        'updated_at': updated.toIso8601String(),
      });
      final decoded = LanSession.fromJson(json);
      expect(decoded.groupId, 'g1');
      expect(decoded.hostId, 'u-alice');
      expect(decoded.address, 'bore.pub:34812');
      expect(decoded.note, '1.20.1 Fabric');
      expect(decoded.isActive, isTrue);
      expect(decoded.updatedAt, updated);
    });

    test('fromJson tolerates missing note/updated_at and defaults active', () {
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
    });

    test('copyWith updates fields and can clear the note', () {
      final base = LanSession(
        groupId: 'g1',
        hostId: 'u-alice',
        address: 'bore.pub:1000',
        note: 'old',
        isActive: true,
      );
      final changed = base.copyWith(
        address: 'bore.pub:2000',
        note: 'new',
        isActive: false,
      );
      expect(changed.address, 'bore.pub:2000');
      expect(changed.note, 'new');
      expect(changed.isActive, isFalse);
      final cleared = changed.copyWith(clearNote: true);
      expect(cleared.note, isNull);
      expect(cleared.groupId, 'g1');
      expect(cleared.hostId, 'u-alice');
    });

    test('normalizeLanNote trims and treats blank notes as null', () {
      expect(normalizeLanNote(null), isNull);
      expect(normalizeLanNote('   '), isNull);
      expect(normalizeLanNote('  1.20.1 Fabric '), '1.20.1 Fabric');
    });
  });

  group('LanTunnelService', () {
    test('finds bore.exe next to modsync.exe before PATH', () async {
      final root = Directory.systemTemp.createTempSync('modsync_bore_');
      addTearDown(() {
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      final appDir = Directory(p.join(root.path, 'app'))..createSync();
      final binDir = Directory(p.join(root.path, 'bin'))..createSync();
      final localBore = File(p.join(appDir.path, 'bore.exe'))
        ..writeAsStringSync('fake');
      final pathBore = File(p.join(binDir.path, 'bore.exe'))
        ..writeAsStringSync('fake');

      final service = LanTunnelService(
        isWindows: true,
        resolvedExecutable: p.join(appDir.path, 'modsync.exe'),
        environment: <String, String>{'PATH': binDir.path},
      );
      expect(await service.findBoreExecutable(), localBore.path);

      // Without the local copy, the system PATH is used.
      localBore.deleteSync();
      expect(await service.findBoreExecutable(), pathBore.path);

      // Neither location: null.
      pathBore.deleteSync();
      expect(await service.findBoreExecutable(), isNull);
    });

    test(
      'never spawns on non-Windows and explains the manual fallback',
      () async {
        var starterCalls = 0;
        final service = LanTunnelService(
          isWindows: false,
          processStarter: (executable, arguments) async {
            starterCalls++;
            throw StateError('must not be called');
          },
        );
        expect(service.isWindows, isFalse);
        expect(await service.findBoreExecutable(), isNull);
        await expectLater(
          service.start(port: 25565),
          throwsA(
            isA<LanTunnelException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('only available on Windows'),
                contains('playit.gg'),
              ),
            ),
          ),
        );
        expect(starterCalls, 0);
        expect(service.isRunning, isFalse);
      },
    );

    test('fails cleanly when bore.exe is missing on Windows', () async {
      final root = Directory.systemTemp.createTempSync('modsync_bore_missing_');
      addTearDown(() {
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      final service = LanTunnelService(
        isWindows: true,
        resolvedExecutable: p.join(root.path, 'modsync.exe'),
        environment: const <String, String>{'PATH': ''},
      );
      await expectLater(
        service.start(port: 25565),
        throwsA(
          isA<LanTunnelException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('bore.exe was not found'),
              contains('next to modsync.exe'),
              contains('playit.gg'),
            ),
          ),
        ),
      );
    });

    test(
      'runs bore local <port> --to bore.pub, parses address and stops',
      () async {
        final fake = _FakeProcess();
        String? startedExe;
        List<String>? startedArgs;
        final service = LanTunnelService(
          isWindows: true,
          boreExecutableResolver: () async => r'C:\ModSync\bore.exe',
          processStarter: (executable, arguments) async {
            startedExe = executable;
            startedArgs = arguments;
            return fake;
          },
        );

        final future = service.start(port: 54321);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        fake.emitStdout('\x1b[32mINFO listening at bore.pub:34812\x1b[0m');
        final address = await future;

        expect(startedExe, r'C:\ModSync\bore.exe');
        expect(startedArgs, <String>['local', '54321', '--to', 'bore.pub']);
        expect(address, 'bore.pub:34812');
        expect(service.address, 'bore.pub:34812');
        expect(service.isRunning, isTrue);

        await service.stop();
        expect(fake.killCalls, 1);
        expect(service.isRunning, isFalse);
        expect(service.address, isNull);
        await fake.finish();
      },
    );

    test(
      'times out after the deadline, kills bore and includes stderr',
      () async {
        final fake = _FakeProcess();
        final service = LanTunnelService(
          isWindows: true,
          timeout: const Duration(milliseconds: 120),
          boreExecutableResolver: () async => r'C:\ModSync\bore.exe',
          processStarter: (executable, arguments) async => fake,
        );

        final future = service.start(port: 25565);
        unawaited(
          Future<void>.delayed(const Duration(milliseconds: 10), () {
            fake.emitStderr('relay said: something went wrong');
          }),
        );

        await expectLater(
          future,
          throwsA(
            isA<LanTunnelException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('Timed out after 120ms'),
                contains('bore.pub:<port>'),
                contains('relay said: something went wrong'),
              ),
            ),
          ),
        );
        expect(fake.killCalls, 1);
        expect(service.isRunning, isFalse);
        await fake.finish();
      },
    );

    test('reports an early exit with its code and stderr excerpt', () async {
      final fake = _FakeProcess();
      final service = LanTunnelService(
        isWindows: true,
        timeout: const Duration(seconds: 2),
        boreExecutableResolver: () async => r'C:\ModSync\bore.exe',
        processStarter: (executable, arguments) async => fake,
      );

      final future = service.start(port: 25565);
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 10), () {
          fake.emitStderr('could not connect to relay');
          fake.kill();
        }),
      );

      await expectLater(
        future,
        throwsA(
          isA<LanTunnelException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('exited before sharing an address'),
              contains('bore said: could not connect to relay'),
            ),
          ),
        ),
      );
      expect(service.isRunning, isFalse);
      await fake.finish();
    });

    test('rejects ports outside 1..65535 before spawning', () async {
      var starterCalls = 0;
      final service = LanTunnelService(
        isWindows: true,
        boreExecutableResolver: () async => r'C:\ModSync\bore.exe',
        processStarter: (executable, arguments) async {
          starterCalls++;
          return _FakeProcess();
        },
      );
      await expectLater(
        service.start(port: 0),
        throwsA(
          isA<LanTunnelException>().having(
            (error) => error.message,
            'message',
            contains('between 1 and 65535'),
          ),
        ),
      );
      await expectLater(
        service.start(port: 70000),
        throwsA(isA<LanTunnelException>()),
      );
      expect(starterCalls, 0);
    });
  });
}
