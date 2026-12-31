import 'dart:async';
import 'dart:io' show Platform;

import 'android_tunnel_foreground_service.dart';
import 'bore_client.dart';

/// Builds a [BoreClient] for a local port (injectable for tests).
typedef BoreClientFactory =
    BoreClient Function({
      required int localPort,
      String? host,
      int? controlPort,
    });

/// Starts the Android foreground tunnel notification for [address].
typedef TunnelForegroundServiceStart = Future<bool> Function(String address);

/// Stops the Android foreground tunnel notification.
typedef TunnelForegroundServiceStop = Future<void> Function();

/// A user-facing failure from [LanTunnelService].
class LanTunnelException implements Exception {
  const LanTunnelException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Hosts a Minecraft LAN port through the pure-Dart `bore` TCP client on BOTH
/// Android and Windows (no `bore.exe` process is spawned).
///
/// * `start(port)` connects to `bore.pub:7835`, gets `<host>:<assignedPort>`
///   and keeps forwarding player connections to `127.0.0.1:<port>`.
/// * On Android it starts a lightweight foreground service notification so the
///   OS keeps the tunnel alive while the user switches to Minecraft. If
///   notification permission is denied the tunnel still runs and
///   [foregroundServiceGranted] is `false`.
/// * Static [stopAllActive] / before-exit hooks are kept so the Windows
///   self-updater can stop tunnels cleanly before `exit(0)`.
class LanTunnelService {
  LanTunnelService({
    this.host = 'bore.pub',
    this.controlPort = 7835,
    this.handshakeTimeout = const Duration(seconds: 15),
    BoreClientFactory? boreClientFactory,
    TunnelForegroundServiceStart? foregroundServiceStart,
    TunnelForegroundServiceStop? foregroundServiceStop,
  }) : _boreClientFactory = boreClientFactory,
       _foregroundServiceStart = foregroundServiceStart,
       _foregroundServiceStop = foregroundServiceStop;

  final String host;
  final int controlPort;
  final Duration handshakeTimeout;
  final BoreClientFactory? _boreClientFactory;
  final TunnelForegroundServiceStart? _foregroundServiceStart;
  final TunnelForegroundServiceStop? _foregroundServiceStop;

  BoreClient? _client;
  String? _address;
  bool _starting = false;
  bool _running = false;
  int _generation = 0;
  bool? _foregroundServiceGranted;

  /// Invoked when the control connection drops unexpectedly while hosting.
  /// The service has already been stopped/cleaned up before this runs.
  void Function(String reason)? onUnexpectedDisconnect;

  static final Set<LanTunnelService> _runningServices = <LanTunnelService>{};
  static final Set<Future<void> Function()> _beforeExitHooks =
      <Future<void> Function()>{};

  /// Registers a best-effort cleanup hook (for example removing an active
  /// hosted LAN session row) that runs before the app exits for an update.
  static void registerBeforeExitHook(Future<void> Function() hook) {
    _beforeExitHooks.add(hook);
  }

  static void unregisterBeforeExitHook(Future<void> Function() hook) {
    _beforeExitHooks.remove(hook);
  }

  /// Stops every active pure-Dart tunnel and runs registered exit hooks.
  /// Used before the Windows self-updater restarts ModSync.
  static Future<void> stopAllActive() async {
    for (final service in List<LanTunnelService>.of(_runningServices)) {
      try {
        await service.stop();
      } catch (_) {
        // Best effort; exit is imminent.
      }
    }
    for (final hook in List<Future<void> Function()>.of(_beforeExitHooks)) {
      try {
        await hook();
      } catch (_) {
        // Best effort; exit is imminent.
      }
    }
  }

  /// True while any [LanTunnelService] owns an active tunnel.
  static bool get hasActiveTunnels => _runningServices.isNotEmpty;

  /// True once the bore handshake succeeded and the control loop is running.
  bool get isRunning => _running;

  /// True while a handshake / tunnel start is in progress.
  bool get isStarting => _starting;

  /// The live `<host>:<port>` address once [start] succeeded.
  String? get address => _address;

  /// Whether the Android foreground notification is visible after [start]:
  /// `true` granted, `false` denied/unavailable, `null` on non-Android or
  /// before starting.
  bool? get foregroundServiceGranted => _foregroundServiceGranted;

  BoreClient _createClient(int localPort) {
    final factory = _boreClientFactory;
    if (factory != null) {
      return factory(
        localPort: localPort,
        host: host,
        controlPort: controlPort,
      );
    }
    return BoreClient(
      localPort: localPort,
      host: host,
      controlPort: controlPort,
      handshakeTimeout: handshakeTimeout,
    );
  }

  /// Starts the pure-Dart bore tunnel for [port] (1..65535) and returns the
  /// assigned public address (`<host>:<assignedPort>`).
  ///
  /// Guards against concurrent starts; throws [LanTunnelException] with a
  /// friendly message when the server is unreachable, rejects the handshake or
  /// the tunnel is stopped mid-start.
  Future<String> start({required int port}) async {
    if (port < 1 || port > 65535) {
      throw const LanTunnelException('The port must be between 1 and 65535.');
    }
    if (_starting || _running || _client != null) {
      throw const LanTunnelException(
        'A tunnel is already starting or running. Stop it before starting '
        'another.',
      );
    }
    _starting = true;
    final generation = ++_generation;
    _foregroundServiceGranted = null;
    final client = _createClient(port);
    _client = client;
    _runningServices.add(this);

    try {
      final assigned = await client.start(
        onUnexpectedDisconnect: (reason) {
          _handleClientUnexpectedDisconnect(client, generation, reason);
        },
      );
      if (generation != _generation || !_starting || _client != client) {
        try {
          await client.stop();
        } catch (_) {}
        await _stopForegroundService();
        throw const LanTunnelException('Tunnel stopped.');
      }
      _address = assigned;
      _running = true;
      _starting = false;

      bool? granted;
      final startHook = _foregroundServiceStart;
      if (startHook != null) {
        try {
          granted = await startHook(assigned);
        } catch (_) {
          granted = false;
        }
      } else if (Platform.isAndroid) {
        granted = await AndroidTunnelForegroundService.start(assigned);
      }
      if (generation != _generation || _client != client) {
        try {
          await client.stop();
        } catch (_) {}
        await _stopForegroundService();
        throw const LanTunnelException('Tunnel stopped.');
      }
      _foregroundServiceGranted = granted;
      return assigned;
    } catch (error) {
      if (_client == client) {
        _client = null;
        _running = false;
        _starting = false;
        _address = null;
        _foregroundServiceGranted = null;
        _runningServices.remove(this);
      }
      try {
        await client.stop();
      } catch (_) {}
      await _stopForegroundService();
      if (error is LanTunnelException) rethrow;
      if (error is BoreException) throw LanTunnelException(error.message);
      throw LanTunnelException('Could not start the bore tunnel: $error');
    }
  }

  void _handleClientUnexpectedDisconnect(
    BoreClient client,
    int generation,
    String reason,
  ) {
    if (generation != _generation || _client != client) return;
    _generation++;
    _client = null;
    _running = false;
    _starting = false;
    _address = null;
    _foregroundServiceGranted = null;
    _runningServices.remove(this);
    unawaited(_cleanupAfterUnexpectedDisconnect(client, reason));
  }

  Future<void> _cleanupAfterUnexpectedDisconnect(
    BoreClient client,
    String reason,
  ) async {
    try {
      await client.stop();
    } catch (_) {}
    await _stopForegroundService();
    final callback = onUnexpectedDisconnect;
    if (callback != null) {
      try {
        callback(reason);
      } catch (_) {
        // Listener errors must not escape into socket callbacks.
      }
    }
  }

  Future<void> _stopForegroundService() async {
    try {
      final hook = _foregroundServiceStop;
      if (hook != null) {
        await hook();
      } else {
        await AndroidTunnelForegroundService.stop();
      }
    } catch (_) {
      // Best effort only.
    }
  }

  /// Stops the tunnel, any in-flight start and the Android foreground service.
  /// Idempotent and safe to call repeatedly.
  Future<void> stop() async {
    _generation++;
    final client = _client;
    _client = null;
    _running = false;
    _starting = false;
    _address = null;
    _foregroundServiceGranted = null;
    _runningServices.remove(this);
    if (client != null) {
      try {
        await client.stop();
      } catch (_) {}
    }
    await _stopForegroundService();
  }

  /// Alias for [stop], used when the owning screen is disposed.
  Future<void> dispose() => stop();
}
