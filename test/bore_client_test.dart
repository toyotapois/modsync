import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:modsync/services/bore_client.dart';
import 'package:modsync/services/lan_tunnel_service.dart';
import 'package:modsync/utils/bore_relay.dart';

/// Buffers raw bytes from a socket and lets tests await null-delimited frames
/// or raw text without losing data that arrived before the expectation.
class _SocketInbox {
  _SocketInbox(this.socket) {
    _subscription = socket.listen(
      (chunk) {
        bytes.addAll(chunk);
        _changed();
      },
      onError: (Object _) {
        done = true;
        _changed();
      },
      onDone: () {
        done = true;
        _changed();
      },
    );
  }

  final Socket socket;
  late final StreamSubscription<Uint8List> _subscription;
  final List<int> bytes = <int>[];
  bool done = false;
  final List<Completer<void>> _waiters = <Completer<void>>[];

  void _changed() {
    final waiters = List<Completer<void>>.of(_waiters);
    _waiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  Future<void> _waitChange(Duration timeout) {
    if (done) return Future<void>.value();
    final waiter = Completer<void>();
    _waiters.add(waiter);
    return waiter.future.timeout(
      timeout,
      onTimeout: () {
        _waiters.remove(waiter);
      },
    );
  }

  Future<String> readFrame({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      final end = bytes.indexOf(0);
      if (end >= 0) {
        final frame = utf8.decode(List<int>.of(bytes.sublist(0, end)));
        bytes.removeRange(0, end + 1);
        return frame;
      }
      if (done) {
        throw StateError(
          'Socket closed before a null-delimited frame arrived.',
        );
      }
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException('Timed out waiting for a null-delimited frame.');
      }
      await _waitChange(remaining);
    }
  }

  Future<void> waitForText(
    String text, {
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!utf8.decode(bytes, allowMalformed: true).contains(text)) {
      if (done) break;
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) break;
      await _waitChange(remaining);
    }
    final current = utf8.decode(bytes, allowMalformed: true);
    if (!current.contains(text)) {
      throw StateError(
        'Expected "$text" but socket had "$current" (done=$done).',
      );
    }
  }

  Future<void> waitDone({Duration timeout = const Duration(seconds: 2)}) async {
    final deadline = DateTime.now().add(timeout);
    while (!done) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) break;
      await _waitChange(remaining);
    }
  }

  Future<void> cancel() async {
    try {
      await _subscription.cancel();
    } catch (_) {}
  }
}

/// Local mock of the bore server control port: the first connection is the
/// control socket; every later connection is a proxy socket waiting for
/// `{"Accept":"uuid"}\0` followed by raw bytes.
class _MockBoreServer {
  _MockBoreServer._(this._server) {
    _server.listen(_onSocket);
  }

  final ServerSocket _server;
  final Completer<void> controlConnected = Completer<void>();
  Socket? controlSocket;
  _SocketInbox? controlInbox;
  final List<({Socket socket, _SocketInbox inbox})> _proxyQueue =
      <({Socket socket, _SocketInbox inbox})>[];
  final List<Completer<({Socket socket, _SocketInbox inbox})>> _proxyWaiters =
      <Completer<({Socket socket, _SocketInbox inbox})>>[];
  final List<Socket> _allSockets = <Socket>[];
  final List<_SocketInbox> _inboxes = <_SocketInbox>[];
  bool _closed = false;

  int get port => _server.port;

  static Future<_MockBoreServer> start() async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    return _MockBoreServer._(server);
  }

  void _onSocket(Socket socket) {
    _allSockets.add(socket);
    final inbox = _SocketInbox(socket);
    _inboxes.add(inbox);
    if (controlSocket == null) {
      controlSocket = socket;
      controlInbox = inbox;
      if (!controlConnected.isCompleted) controlConnected.complete();
      return;
    }
    final entry = (socket: socket, inbox: inbox);
    if (_proxyWaiters.isNotEmpty) {
      _proxyWaiters.removeAt(0).complete(entry);
    } else {
      _proxyQueue.add(entry);
    }
  }

  Future<({Socket socket, _SocketInbox inbox})> nextProxy({
    Duration timeout = const Duration(seconds: 3),
  }) {
    if (_proxyQueue.isNotEmpty) return Future.value(_proxyQueue.removeAt(0));
    final completer = Completer<({Socket socket, _SocketInbox inbox})>();
    _proxyWaiters.add(completer);
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _proxyWaiters.remove(completer);
        throw TimeoutException('No proxy socket connected.');
      },
    );
  }

  Future<void> sendControl(Object message) async {
    final socket = controlSocket;
    if (socket == null) throw StateError('No control socket yet.');
    socket.add(<int>[...utf8.encode(jsonEncode(message)), 0]);
    await socket.flush();
  }

  Future<void> sendControlRaw(List<int> data) async {
    final socket = controlSocket;
    if (socket == null) throw StateError('No control socket yet.');
    socket.add(data);
    await socket.flush();
  }

  Future<void> closeControl() async {
    final socket = controlSocket;
    if (socket == null) return;
    try {
      socket.destroy();
    } catch (_) {}
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _server.close();
    } catch (_) {}
    for (final inbox in List<_SocketInbox>.of(_inboxes)) {
      await inbox.cancel();
    }
    for (final socket in List<Socket>.of(_allSockets)) {
      try {
        socket.destroy();
      } catch (_) {}
    }
  }
}

/// Tiny mock Minecraft LAN server: sends a greeting then echoes raw bytes.
class _EchoGameServer {
  _EchoGameServer._(this._server) {
    _server.listen((socket) {
      sockets.add(socket);
      try {
        socket.setOption(SocketOption.tcpNoDelay, true);
      } catch (_) {}
      try {
        socket.add(utf8.encode('HELLO-FROM-GAME'));
      } catch (_) {}
      socket.listen(
        (chunk) {
          try {
            socket.add(chunk);
          } catch (_) {}
        },
        onError: (Object _) {
          try {
            socket.destroy();
          } catch (_) {}
        },
        onDone: () {
          try {
            socket.destroy();
          } catch (_) {}
        },
        cancelOnError: false,
      );
    });
  }

  final ServerSocket _server;
  final List<Socket> sockets = <Socket>[];
  bool _closed = false;

  int get port => _server.port;

  static Future<_EchoGameServer> start({int port = 0}) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    return _EchoGameServer._(server);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _server.close();
    } catch (_) {}
    for (final socket in List<Socket>.of(sockets)) {
      try {
        socket.destroy();
      } catch (_) {}
    }
  }
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not met within $timeout.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  group('BoreClient handshake', () {
    test(
      'sends Hello 0 and handles fragmented + batched null-delimited frames',
      () async {
        final server = await _MockBoreServer.start();
        addTearDown(server.close);
        final game = await _EchoGameServer.start();
        addTearDown(game.close);
        final client = BoreClient(
          localPort: game.port,
          host: '127.0.0.1',
          controlPort: server.port,
          handshakeTimeout: const Duration(seconds: 2),
        );
        addTearDown(client.stop);

        final startFuture = client.start();
        await server.controlConnected.future.timeout(
          const Duration(seconds: 2),
        );
        final hello = await server.controlInbox!.readFrame();
        expect(jsonDecode(hello), <String, dynamic>{'Hello': 0});

        // Fragmented Hello, followed in the same batch by "Heartbeat" string
        // and object heartbeats (all ignored).
        await server.sendControlRaw(utf8.encode('{"Hel'));
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await server.sendControlRaw(
          utf8.encode(
            'lo":41234}\u0000"Heartbeat"\u0000{"Heartbeat":true}\u0000',
          ),
        );

        expect(await startFuture, '127.0.0.1:41234');
        expect(client.isRunning, isTrue);
        expect(client.address, '127.0.0.1:41234');

        // Heartbeats after the handshake are ignored without error.
        await server.sendControl('"Heartbeat"');
        await server.sendControl(<String, dynamic>{'Heartbeat': 1});
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(client.isRunning, isTrue);

        await client.stop();
        expect(client.isRunning, isFalse);
        expect(client.address, isNull);
      },
    );

    test('Error frame rejects the handshake with the server message', () async {
      final server = await _MockBoreServer.start();
      addTearDown(server.close);
      final game = await _EchoGameServer.start();
      addTearDown(game.close);
      final client = BoreClient(
        localPort: game.port,
        host: '127.0.0.1',
        controlPort: server.port,
        handshakeTimeout: const Duration(seconds: 2),
      );

      final startFuture = client.start();
      final expectation = expectLater(
        startFuture,
        throwsA(
          isA<BoreException>().having(
            (error) => error.message,
            'message',
            contains('relay at capacity'),
          ),
        ),
      );
      await server.controlConnected.future;
      await server.controlInbox!.readFrame();
      await server.sendControl(<String, dynamic>{'Error': 'relay at capacity'});
      await expectation;
      expect(client.isRunning, isFalse);
      expect(client.address, isNull);
    });

    test(
      'Challenge frame explains auth is unsupported and suggests manual',
      () async {
        final server = await _MockBoreServer.start();
        addTearDown(server.close);
        final game = await _EchoGameServer.start();
        addTearDown(game.close);
        final client = BoreClient(
          localPort: game.port,
          host: '127.0.0.1',
          controlPort: server.port,
          handshakeTimeout: const Duration(seconds: 2),
        );

        final startFuture = client.start();
        final expectation = expectLater(
          startFuture,
          throwsA(
            isA<BoreException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('authentication'),
                contains('does not support'),
                contains('playit.gg'),
              ),
            ),
          ),
        );
        await server.controlConnected.future;
        await server.controlInbox!.readFrame();
        await server.sendControl(<String, dynamic>{'Challenge': 'abc123'});
        await expectation;
        expect(client.isRunning, isFalse);
      },
    );

    test(
      'stop() during the handshake cancels cleanly without a session',
      () async {
        final server = await _MockBoreServer.start();
        addTearDown(server.close);
        final game = await _EchoGameServer.start();
        addTearDown(game.close);
        final client = BoreClient(
          localPort: game.port,
          host: '127.0.0.1',
          controlPort: server.port,
          handshakeTimeout: const Duration(seconds: 5),
        );

        final startFuture = client.start();
        final expectation = expectLater(
          startFuture,
          throwsA(
            isA<BoreException>().having(
              (error) => error.message,
              'message',
              contains('stopped'),
            ),
          ),
        );
        await server.controlConnected.future;
        await server.controlInbox!.readFrame(); // Hello
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await client.stop();
        await expectation;

        expect(client.isRunning, isFalse);
        expect(client.address, isNull);
        await client.stop(); // Idempotent duplicate stop.
        await server.controlInbox!.waitDone();
        expect(server.controlInbox!.done, isTrue);
      },
    );
  });

  group('BoreClient control loop and piping', () {
    Future<BoreClient> connectClient(
      _MockBoreServer server,
      _EchoGameServer game, {
      int assignedPort = 40123,
    }) async {
      final client = BoreClient(
        localPort: game.port,
        host: '127.0.0.1',
        controlPort: server.port,
        handshakeTimeout: const Duration(seconds: 2),
      );
      final startFuture = client.start();
      await server.controlConnected.future;
      await server.controlInbox!.readFrame();
      await server.sendControl(<String, dynamic>{'Hello': assignedPort});
      expect(await startFuture, '127.0.0.1:$assignedPort');
      return client;
    }

    test(
      'Connection pipes raw bytes both ways and one player disconnecting isolates the tunnel',
      () async {
        final server = await _MockBoreServer.start();
        addTearDown(server.close);
        final game = await _EchoGameServer.start();
        addTearDown(game.close);
        final client = await connectClient(server, game);
        addTearDown(client.stop);

        // --- Player 1 ---
        await server.sendControl(<String, dynamic>{'Connection': 'uuid-1'});
        final proxy1 = await server.nextProxy();
        final accept1 = await proxy1.inbox.readFrame();
        expect(jsonDecode(accept1), <String, dynamic>{'Accept': 'uuid-1'});

        // Local game -> proxy (raw greeting, no framing) and
        // proxy -> local game -> proxy echo.
        await proxy1.inbox.waitForText('HELLO-FROM-GAME');
        proxy1.socket.add(utf8.encode('PING-ONE'));
        await proxy1.socket.flush();
        await proxy1.inbox.waitForText('PING-ONE');

        // Player 1 disconnects: the control tunnel must stay alive.
        proxy1.socket.destroy();
        await proxy1.inbox.waitDone();
        expect(proxy1.inbox.done, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(client.isRunning, isTrue);

        // --- Player 2 on the same tunnel ---
        await server.sendControl(<String, dynamic>{'Connection': 'uuid-2'});
        final proxy2 = await server.nextProxy();
        final accept2 = await proxy2.inbox.readFrame();
        expect(jsonDecode(accept2), <String, dynamic>{'Accept': 'uuid-2'});
        await proxy2.inbox.waitForText('HELLO-FROM-GAME');
        proxy2.socket.add(utf8.encode('PING-TWO'));
        await proxy2.socket.flush();
        await proxy2.inbox.waitForText('PING-TWO');
        expect(client.isRunning, isTrue);
        expect(client.address, '127.0.0.1:40123');

        // stop() destroys the remaining proxy + local game sockets.
        await client.stop();
        await proxy2.inbox.waitDone();
        expect(proxy2.inbox.done, isTrue);
        expect(client.isRunning, isFalse);
        expect(client.address, isNull);
        // Duplicate stop is safe.
        await client.stop();
      },
    );

    test(
      'a player failing to connect locally never kills the control tunnel',
      () async {
        // Reserve a local port, then close it so the first local connect fails.
        final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final gamePort = probe.port;
        await probe.close();

        final server = await _MockBoreServer.start();
        addTearDown(server.close);
        final client = BoreClient(
          localPort: gamePort,
          host: '127.0.0.1',
          controlPort: server.port,
          handshakeTimeout: const Duration(seconds: 2),
        );
        addTearDown(client.stop);
        final startFuture = client.start();
        await server.controlConnected.future;
        await server.controlInbox!.readFrame();
        await server.sendControl(<String, dynamic>{'Hello': 40222});
        expect(await startFuture, '127.0.0.1:40222');

        // First player: local game is not listening yet -> proxy is closed, but
        // the control tunnel remains alive.
        await server.sendControl(<String, dynamic>{'Connection': 'fail-1'});
        final failedProxy = await server.nextProxy();
        final failedAccept = await failedProxy.inbox.readFrame();
        expect(jsonDecode(failedAccept), <String, dynamic>{'Accept': 'fail-1'});
        await failedProxy.inbox.waitDone(timeout: const Duration(seconds: 3));
        expect(failedProxy.inbox.done, isTrue);
        expect(client.isRunning, isTrue);

        // Now start the game server on that port and accept a second player.
        final game = await _EchoGameServer.start(port: gamePort);
        addTearDown(game.close);
        await server.sendControl(<String, dynamic>{'Connection': 'ok-2'});
        final proxy2 = await server.nextProxy();
        final accept2 = await proxy2.inbox.readFrame();
        expect(jsonDecode(accept2), <String, dynamic>{'Accept': 'ok-2'});
        await proxy2.inbox.waitForText('HELLO-FROM-GAME');
        proxy2.socket.add(utf8.encode('AFTER-FAIL'));
        await proxy2.socket.flush();
        await proxy2.inbox.waitForText('AFTER-FAIL');
        expect(client.isRunning, isTrue);
      },
    );

    test(
      'unexpected control disconnect calls onUnexpectedDisconnect once and cleans sockets',
      () async {
        final server = await _MockBoreServer.start();
        addTearDown(server.close);
        final game = await _EchoGameServer.start();
        addTearDown(game.close);
        final client = BoreClient(
          localPort: game.port,
          host: '127.0.0.1',
          controlPort: server.port,
          handshakeTimeout: const Duration(seconds: 2),
        );
        addTearDown(client.stop);

        final reasons = <String>[];
        final startFuture = client.start(onUnexpectedDisconnect: reasons.add);
        await server.controlConnected.future;
        await server.controlInbox!.readFrame();
        await server.sendControl(<String, dynamic>{'Hello': 40333});
        expect(await startFuture, '127.0.0.1:40333');

        // Open an active player pair first; it must be torn down too.
        await server.sendControl(<String, dynamic>{'Connection': 'uuid-live'});
        final proxy = await server.nextProxy();
        await proxy.inbox.readFrame(); // Accept
        await proxy.inbox.waitForText('HELLO-FROM-GAME');

        // Server drops the control connection unexpectedly.
        await server.closeControl();
        await _waitFor(() => reasons.isNotEmpty);
        expect(reasons, hasLength(1));
        expect(reasons.single, contains('closed'));
        expect(client.isRunning, isFalse);
        expect(client.address, isNull);
        await proxy.inbox.waitDone();
        expect(proxy.inbox.done, isTrue);

        // An explicit stop afterwards is idempotent and does not re-notify.
        await client.stop();
        expect(reasons, hasLength(1));
      },
    );
  });

  group('Relay probe and multi-relay fallback', () {
    test('probeRelay reports a reachable local relay with latency', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final sub = server.listen((socket) {
        socket.destroy();
      });
      addTearDown(() async {
        await sub.cancel();
        await server.close();
      });
      final relay = BoreRelay(host: '127.0.0.1', port: server.port);

      final result = await probeRelay(
        relay,
        timeout: const Duration(milliseconds: 500),
      );
      expect(result.relay, relay);
      expect(result.isReachable, isTrue);
      expect(result.latencyMs, isNotNull);
      expect(result.latencyMs!, greaterThanOrEqualTo(0));
      expect(result.error, isNull);
    });

    test('probeRelay reports a closed port as unreachable', () async {
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final closedPort = probe.port;
      await probe.close();
      final relay = BoreRelay(host: '127.0.0.1', port: closedPort);

      final result = await probeRelay(
        relay,
        timeout: const Duration(milliseconds: 500),
      );
      expect(result.relay, relay);
      expect(result.isReachable, isFalse);
      expect(result.latencyMs, isNull);
      expect(result.error, isNotNull);
    });

    test(
      'LanTunnelService falls back from a closed first relay to the next mock relay',
      () async {
        final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final closedPort = probe.port;
        await probe.close();

        final server = await _MockBoreServer.start();
        addTearDown(server.close);
        final firstClosed = BoreRelay(host: '127.0.0.1', port: closedPort);
        final second = BoreRelay(host: '127.0.0.1', port: server.port);

        final service = LanTunnelService(
          handshakeTimeout: const Duration(seconds: 3),
          foregroundServiceStart: (_) async => true,
          foregroundServiceStop: () async {},
        );
        addTearDown(service.stop);

        final startFuture = service.start(
          25565,
          relays: <BoreRelay>[firstClosed, second],
        );
        await server.controlConnected.future.timeout(
          const Duration(seconds: 3),
        );
        await server.controlInbox!.readFrame(); // Hello
        await server.sendControl(<String, dynamic>{'Hello': 45678});

        expect(await startFuture, '127.0.0.1:45678');
        expect(service.isRunning, isTrue);
        expect(service.address, '127.0.0.1:45678');
        expect(service.activeRelay, second);
        await service.stop();
        expect(service.activeRelay, isNull);
      },
    );
  });
}
