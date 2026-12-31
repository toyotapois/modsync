import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../utils/bore_relay.dart';

/// Result of a lightweight TCP reachability probe against a bore relay.
class RelayProbeResult {
  const RelayProbeResult({
    required this.relay,
    required this.isReachable,
    this.latencyMs,
    this.error,
  });

  final BoreRelay relay;
  final bool isReachable;
  final int? latencyMs;
  final String? error;
}

/// Injectable probe used by the Host LAN dialog.
typedef RelayProbe = Future<RelayProbeResult> Function(BoreRelay relay);

/// Checks whether [relay] accepts TCP connections with a short timeout.
///
/// Opens a socket, immediately closes it and reports reachability plus the
/// connect latency in milliseconds. Never throws: failures are returned in
/// [RelayProbeResult.error].
Future<RelayProbeResult> probeRelay(
  BoreRelay relay, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final stopwatch = Stopwatch()..start();
  Socket? socket;
  try {
    socket = await Socket.connect(relay.host, relay.port, timeout: timeout);
    stopwatch.stop();
    return RelayProbeResult(
      relay: relay,
      isReachable: true,
      latencyMs: stopwatch.elapsedMilliseconds,
    );
  } on TimeoutException {
    stopwatch.stop();
    return RelayProbeResult(
      relay: relay,
      isReachable: false,
      error: 'connection timed out',
    );
  } on SocketException catch (error) {
    stopwatch.stop();
    final message = error.message.trim();
    return RelayProbeResult(
      relay: relay,
      isReachable: false,
      error: message.isEmpty ? error.toString() : message,
    );
  } catch (error) {
    stopwatch.stop();
    return RelayProbeResult(
      relay: relay,
      isReachable: false,
      error: error.toString(),
    );
  } finally {
    try {
      socket?.destroy();
    } catch (_) {
      // Best effort only.
    }
  }
}

/// A user-facing failure from the built-in [BoreClient].
class BoreException implements Exception {
  const BoreException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Pure Dart implementation of the `bore` TCP tunnel client protocol.
///
/// Connects to a public bore server (default `bore.pub:7835`), requests a
/// random remote port with `{"Hello":0}\0`, and forwards every incoming
/// `{"Connection":"<uuid>"}` by opening a proxy socket (sending
/// `{"Accept":"<uuid>"}\0` and switching to raw byte piping) and a local TCP
/// socket to `127.0.0.1:<localPort>`.
///
/// Control messages are UTF-8 JSON separated by a single null byte (`0x00`).
/// Works on both Android and Windows using only `dart:io` sockets.
class BoreClient {
  BoreClient({
    required this.localPort,
    this.host = 'bore.pub',
    this.controlPort = 7835,
    this.gameHost = '127.0.0.1',
    this.handshakeTimeout = const Duration(seconds: 15),
  });

  /// Local Minecraft LAN port on `127.0.0.1` to forward connections to.
  final int localPort;

  /// Bore server host, e.g. `bore.pub` (configurable for local tests).
  final String host;

  /// Bore server control/proxy port (default `7835`).
  final int controlPort;

  /// Local game host to connect to (default loopback).
  final String gameHost;

  /// Maximum time to connect and to wait for the assigned port / player
  /// sockets. Defaults to 15 seconds.
  final Duration handshakeTimeout;

  Socket? _control;
  StreamSubscription<Uint8List>? _controlSubscription;
  final List<int> _rx = <int>[];
  final Set<Socket> _activeSockets = <Socket>{};
  final Set<StreamSubscription<Uint8List>> _activeSubscriptions =
      <StreamSubscription<Uint8List>>{};

  Completer<String>? _handshakeCompleter;
  void Function(String reason)? _onUnexpectedDisconnect;
  bool _starting = false;
  bool _running = false;
  bool _tearingDown = false;
  String? _address;

  /// True once the handshake succeeded and the control loop is active.
  bool get isRunning => _running;

  /// The assigned public address (`<host>:<port>`) while running.
  String? get address => _address;

  /// Starts the tunnel and returns `<host>:<assignedPort>`.
  ///
  /// [onUnexpectedDisconnect] is called once if the control connection closes
  /// or errors while running (never for an intentional [stop]).
  Future<String> start({
    void Function(String reason)? onUnexpectedDisconnect,
  }) async {
    if (localPort < 1 || localPort > 65535) {
      throw const BoreException('The local port must be between 1 and 65535.');
    }
    if (_starting || _running || _control != null) {
      throw const BoreException('The bore tunnel is already running.');
    }
    _starting = true;
    _tearingDown = false;
    _onUnexpectedDisconnect = onUnexpectedDisconnect;

    Socket socket;
    try {
      socket = await Socket.connect(
        host,
        controlPort,
        timeout: handshakeTimeout,
      );
    } on SocketException catch (error) {
      _starting = false;
      throw BoreException(_unreachableMessage(error.message));
    } on TimeoutException {
      _starting = false;
      throw BoreException(_unreachableMessage('connection timed out'));
    } catch (error) {
      _starting = false;
      throw BoreException(_unreachableMessage('$error'));
    }
    if (_tearingDown) {
      _starting = false;
      _destroySocket(socket);
      throw const BoreException('Tunnel stopped.');
    }

    _control = socket;
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {
      // Best effort; not fatal on platforms that ignore it.
    }
    if (_tearingDown) {
      _starting = false;
      await _teardown();
      throw const BoreException('Tunnel stopped.');
    }

    final completer = Completer<String>();
    // Keep the error handled even if stop() completes the handshake before
    // start() resumes from an async gap; the awaiting start() still receives it.
    unawaited(completer.future.then<void>((_) {}, onError: (Object _) {}));
    _handshakeCompleter = completer;
    _rx.clear();
    _controlSubscription = socket.listen(
      _onControlData,
      onError: _onControlError,
      onDone: _onControlDone,
      cancelOnError: false,
    );

    unawaited(_writeControl(<String, dynamic>{'Hello': 0}));

    final timeoutLabel = handshakeTimeout.inSeconds > 0
        ? '${handshakeTimeout.inSeconds}s'
        : '${handshakeTimeout.inMilliseconds}ms';
    final timer = Timer(handshakeTimeout, () {
      if (!completer.isCompleted) {
        completer.completeError(
          BoreException(
            'Timed out after $timeoutLabel waiting for $host:$controlPort to '
            'assign a public port. Check your internet connection or firewall, '
            'or share a manual address (playit.gg / e4mc / ZeroTier) instead.',
          ),
        );
      }
    });

    try {
      final assigned = await completer.future;
      timer.cancel();
      _starting = false;
      if (_tearingDown) {
        await stop();
        throw const BoreException('Tunnel stopped.');
      }
      return assigned;
    } catch (error) {
      timer.cancel();
      _starting = false;
      await _teardown();
      if (error is BoreException) rethrow;
      throw BoreException('Could not start the bore tunnel: $error');
    }
  }

  /// Stops the tunnel, cancels the handshake if pending, and destroys the
  /// control socket plus every active proxy/local player socket. Idempotent.
  Future<void> stop() async {
    _tearingDown = true;
    _starting = false;
    _running = false;
    _address = null;
    _onUnexpectedDisconnect = null;
    final handshake = _handshakeCompleter;
    _handshakeCompleter = null;
    if (handshake != null && !handshake.isCompleted) {
      handshake.completeError(const BoreException('Tunnel stopped.'));
    }
    await _teardown();
  }

  Future<void> _teardown() async {
    final controlSub = _controlSubscription;
    _controlSubscription = null;
    final control = _control;
    _control = null;
    final subs = List<StreamSubscription<Uint8List>>.of(_activeSubscriptions);
    _activeSubscriptions.clear();
    final sockets = List<Socket>.of(_activeSockets);
    _activeSockets.clear();

    for (final sub in subs) {
      try {
        await sub.cancel();
      } catch (_) {
        // Already cancelled.
      }
    }
    if (controlSub != null) {
      try {
        await controlSub.cancel();
      } catch (_) {
        // Already cancelled.
      }
    }
    for (final socket in sockets) {
      _destroySocket(socket);
    }
    _destroySocket(control);
    _rx.clear();
    _handshakeCompleter = null;
  }

  void _handleUnexpectedDisconnect(String reason) {
    if (_tearingDown) return;
    _tearingDown = true;
    _starting = false;
    _running = false;
    _address = null;
    _handshakeCompleter = null;
    final callback = _onUnexpectedDisconnect;
    _onUnexpectedDisconnect = null;
    // Tear down sockets/subscriptions first; the callback may call stop() too.
    unawaited(_teardown());
    if (callback != null) {
      try {
        callback(reason);
      } catch (_) {
        // Listener errors must never escape into socket callbacks.
      }
    }
  }

  Future<void> _writeControl(Object message) async {
    final socket = _control;
    if (socket == null) return;
    try {
      final bytes = utf8.encode(jsonEncode(message));
      socket.add(<int>[...bytes, 0]);
      await socket.flush();
    } catch (_) {
      // The control socket onError/onDone handlers surface the failure.
    }
  }

  void _onControlData(Uint8List chunk) {
    if (_tearingDown) return;
    _rx.addAll(chunk);
    while (true) {
      final end = _rx.indexOf(0);
      if (end < 0) break;
      final frameBytes = List<int>.of(_rx.sublist(0, end));
      _rx.removeRange(0, end + 1);
      final frame = utf8.decode(frameBytes, allowMalformed: true);
      try {
        _handleControlFrame(frame);
      } catch (_) {
        // A malformed frame must not kill the control loop.
      }
    }
  }

  void _handleControlFrame(String frame) {
    final text = frame.trim();
    if (text.isEmpty || _tearingDown) return;
    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return; // Ignore malformed/unknown frames.
    }
    // Heartbeats arrive as the JSON string "Heartbeat".
    if (decoded is String) return;
    if (decoded is! Map) return;
    final message = Map<String, dynamic>.from(decoded);

    if (message.containsKey('Hello')) {
      _handleHello(message['Hello']);
    } else if (message.containsKey('Error')) {
      _handleServerError(message['Error']);
    } else if (message.containsKey('Challenge')) {
      _handleChallenge();
    } else if (message.containsKey('Heartbeat')) {
      // Object form {"Heartbeat":...} is ignored just in case.
    } else if (message.containsKey('Connection')) {
      final id = message['Connection'];
      if (id is String && id.isNotEmpty && _running && !_tearingDown) {
        unawaited(_handleConnection(id));
      }
    }
  }

  void _handleHello(Object? value) {
    if (_running || _tearingDown) return;
    int? assignedPort;
    if (value is int) {
      assignedPort = value;
    } else if (value is num && value == value.roundToDouble()) {
      assignedPort = value.toInt();
    }
    if (assignedPort == null || assignedPort < 1 || assignedPort > 65535) {
      final handshake = _handshakeCompleter;
      if (handshake != null && !handshake.isCompleted) {
        handshake.completeError(
          BoreException('The bore server returned an invalid port ($value).'),
        );
      }
      return;
    }
    final assigned = formatBoreHostPort(host, assignedPort);
    _address = assigned;
    _running = true;
    final handshake = _handshakeCompleter;
    _handshakeCompleter = null;
    if (handshake != null && !handshake.isCompleted) {
      handshake.complete(assigned);
    }
  }

  void _handleServerError(Object? value) {
    final detail = value?.toString().trim() ?? '';
    final message = detail.isEmpty
        ? 'The bore server reported an error.'
        : 'The bore server reported an error: $detail';
    if (_running) {
      _handleUnexpectedDisconnect(message);
      return;
    }
    final handshake = _handshakeCompleter;
    if (handshake != null && !handshake.isCompleted) {
      handshake.completeError(BoreException(message));
    }
  }

  void _handleChallenge() {
    const message =
        'This bore server requires authentication (challenge), which ModSync '
        'does not support. Share a manual address from playit.gg, e4mc or '
        'ZeroTier instead.';
    if (_running) {
      _handleUnexpectedDisconnect(message);
      return;
    }
    final handshake = _handshakeCompleter;
    if (handshake != null && !handshake.isCompleted) {
      handshake.completeError(const BoreException(message));
    }
  }

  void _onControlDone() {
    if (_tearingDown) return;
    if (_running) {
      _handleUnexpectedDisconnect(
        'The bore server closed the tunnel connection unexpectedly.',
      );
      return;
    }
    final handshake = _handshakeCompleter;
    if (handshake != null && !handshake.isCompleted) {
      handshake.completeError(
        const BoreException(
          'The bore server closed the connection before assigning a port.',
        ),
      );
    }
  }

  void _onControlError(Object error) {
    if (_tearingDown) return;
    final detail = _describeError(error);
    if (_running) {
      _handleUnexpectedDisconnect('The bore tunnel connection failed: $detail');
      return;
    }
    final handshake = _handshakeCompleter;
    if (handshake != null && !handshake.isCompleted) {
      handshake.completeError(
        BoreException('The bore server connection failed: $detail'),
      );
    }
  }

  Future<void> _handleConnection(String connectionId) async {
    if (_tearingDown || !_running) return;
    Socket? proxy;
    Socket? local;
    try {
      // 1) Proxy socket to the bore server; send Accept and switch to raw.
      proxy = await Socket.connect(
        host,
        controlPort,
        timeout: handshakeTimeout,
      );
      if (_tearingDown) {
        _destroySocket(proxy);
        return;
      }
      _activeSockets.add(proxy);
      try {
        proxy.setOption(SocketOption.tcpNoDelay, true);
      } catch (_) {}
      if (_tearingDown) {
        _releaseSocket(proxy);
        _destroySocket(proxy);
        return;
      }
      final accept = <int>[
        ...utf8.encode(jsonEncode(<String, dynamic>{'Accept': connectionId})),
        0,
      ];
      proxy.add(accept);
      await proxy.flush();
      if (_tearingDown) {
        _releaseSocket(proxy);
        _destroySocket(proxy);
        return;
      }

      // 2) Local game socket to 127.0.0.1:<localPort>.
      local = await Socket.connect(
        gameHost,
        localPort,
        timeout: handshakeTimeout,
      );
      if (_tearingDown) {
        _releaseSocket(proxy);
        _destroySocket(proxy);
        _destroySocket(local);
        return;
      }
      _activeSockets.add(local);
      try {
        local.setOption(SocketOption.tcpNoDelay, true);
      } catch (_) {}
      if (_tearingDown) {
        _releaseSocket(proxy);
        _releaseSocket(local);
        _destroySocket(proxy);
        _destroySocket(local);
        return;
      }

      // 3) Raw bidirectional piping; failures only close this player pair.
      _pipePair(proxy, local);
    } catch (_) {
      // A single player failing to connect must never kill the control tunnel.
      if (proxy != null) {
        _releaseSocket(proxy);
        _destroySocket(proxy);
      }
      if (local != null) {
        _releaseSocket(local);
        _destroySocket(local);
      }
    }
  }

  void _pipePair(Socket proxy, Socket local) {
    var closed = false;
    StreamSubscription<Uint8List>? proxySub;
    StreamSubscription<Uint8List>? localSub;

    void closePair() {
      if (closed) return;
      closed = true;
      _releaseSocket(proxy);
      _releaseSocket(local);
      if (proxySub != null) _activeSubscriptions.remove(proxySub);
      if (localSub != null) _activeSubscriptions.remove(localSub);
      try {
        proxySub?.cancel();
      } catch (_) {}
      try {
        localSub?.cancel();
      } catch (_) {}
      _destroySocket(proxy);
      _destroySocket(local);
    }

    proxySub = proxy.listen(
      (chunk) {
        if (closed) return;
        try {
          local.add(chunk);
        } catch (_) {
          closePair();
        }
      },
      onError: (Object _) => closePair(),
      onDone: closePair,
      cancelOnError: false,
    );
    localSub = local.listen(
      (chunk) {
        if (closed) return;
        try {
          proxy.add(chunk);
        } catch (_) {
          closePair();
        }
      },
      onError: (Object _) => closePair(),
      onDone: closePair,
      cancelOnError: false,
    );
    _activeSubscriptions.add(proxySub);
    _activeSubscriptions.add(localSub);
    if (_tearingDown) closePair();
  }

  void _releaseSocket(Socket socket) {
    _activeSockets.remove(socket);
  }

  void _destroySocket(Socket? socket) {
    if (socket == null) return;
    try {
      socket.destroy();
    } catch (_) {
      // Already closed.
    }
  }

  String _unreachableMessage(String detail) {
    final suffix = detail.trim().isEmpty ? '' : ' ($detail)';
    return 'Could not reach $host:$controlPort$suffix. Check your internet '
        'connection or firewall, or share a manual address (playit.gg / e4mc '
        '/ ZeroTier) instead.';
  }

  static String _describeError(Object error) {
    if (error is SocketException) return error.message;
    return error.toString();
  }
}
