import 'dart:async';
import 'dart:io' show Platform;

import '../utils/bore_relay.dart';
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
/// * `start(port, relays: ...)` tries the configured relays in order
///   (default `bore.pub:7835`), falling back automatically when a relay is
///   unreachable, and returns `<relayHost>:<assignedPort>`.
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
  BoreRelay? _activeRelay;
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

  /// The relay that accepted the active tunnel, or `null` while stopped.
  BoreRelay? get activeRelay => _activeRelay;

  /// Whether the Android foreground notification is visible after [start]:
  /// `true` granted, `false` denied/unavailable, `null` on non-Android or
  /// before starting.
  bool? get foregroundServiceGranted => _foregroundServiceGranted;

  BoreClient _createClient(int localPort, BoreRelay relay) {
    final factory = _boreClientFactory;
    if (factory != null) {
      return factory(
        localPort: localPort,
        host: relay.host,
        controlPort: relay.port,
      );
    }
    return BoreClient(
      localPort: localPort,
      host: relay.host,
      controlPort: relay.port,
      handshakeTimeout: handshakeTimeout,
    );
  }

  List<BoreRelay> _resolveStartRelays(List<BoreRelay>? relays) {
    if (relays == null || relays.isEmpty) {
      return <BoreRelay>[BoreRelay(host: host, port: controlPort)];
    }
    final unique = <BoreRelay>[];
    final seen = <String>{};
    for (final relay in relays) {
      if (seen.add(relay.endpoint.toLowerCase())) unique.add(relay);
    }
    return unique;
  }

  /// Starts the pure-Dart bore tunnel for [localPort] (1..65535) and returns
  /// the assigned public address (`<relayHost>:<assignedPort>`).
  ///
  /// [relays] is tried in order; unreachable/refused/timed-out relays are
  /// skipped automatically (each relay is attempted at most once) until one
  /// succeeds. Calling [stop] mid-handshake cancels immediately without trying
  /// the remaining relays. When every relay fails, throws [LanTunnelException]
  /// listing the tried endpoints plus the manual fallback hint.
  Future<String> start(int localPort, {List<BoreRelay>? relays}) async {
    if (localPort < 1 || localPort > 65535) {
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
    _activeRelay = null;
    final candidates = _resolveStartRelays(relays);
    _runningServices.add(this);
    final tried = <String>[];
    String? lastError;

    for (final relay in candidates) {
      if (generation != _generation || !_starting) {
        _resetStateAfterStop(generation);
        throw const LanTunnelException('Tunnel stopped.');
      }
      final client = _createClient(localPort, relay);
      _client = client;
      tried.add(relay.endpoint);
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
          if (_client == client) {
            _client = null;
            _running = false;
            _starting = false;
            _address = null;
            _activeRelay = null;
            _foregroundServiceGranted = null;
            _runningServices.remove(this);
          }
          throw const LanTunnelException('Tunnel stopped.');
        }
        _activeRelay = relay;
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
          _address = null;
          _activeRelay = null;
          _foregroundServiceGranted = null;
        }
        try {
          await client.stop();
        } catch (_) {}
        await _stopForegroundService();

        final stopped = generation != _generation || !_starting;
        if (stopped) {
          _starting = false;
          _running = false;
          _address = null;
          _activeRelay = null;
          _foregroundServiceGranted = null;
          _runningServices.remove(this);
          throw const LanTunnelException('Tunnel stopped.');
        }
        if (error is LanTunnelException) {
          lastError = error.message;
        } else if (error is BoreException) {
          lastError = error.message;
        } else {
          lastError = 'Could not start the bore tunnel: $error';
        }
        // Fall through to the next configured relay (each tried once).
      }
    }

    _client = null;
    _running = false;
    _starting = false;
    _address = null;
    _activeRelay = null;
    _foregroundServiceGranted = null;
    _runningServices.remove(this);
    throw LanTunnelException(_allRelaysFailedMessage(tried, lastError));
  }

  void _resetStateAfterStop(int generation) {
    if (generation != _generation) return;
    _client = null;
    _running = false;
    _starting = false;
    _address = null;
    _activeRelay = null;
    _foregroundServiceGranted = null;
    _runningServices.remove(this);
  }

  String _allRelaysFailedMessage(List<String> tried, String? lastError) {
    final endpoints = tried.isEmpty
        ? defaultBoreRelay.endpoint
        : tried.join(', ');
    final buffer = StringBuffer('Could not reach $endpoints. ');
    final detail = lastError?.trim();
    if (detail != null && detail.isNotEmpty) {
      buffer.write('Last error: $detail. ');
    }
    buffer.write(
      'Check your internet connection or firewall, pick a custom relay, or use '
      'Or share address manually: playit.gg and ZeroTier work on all Minecraft '
      'Java versions (including 1.12.2 / 1.16.4); e4mc works on newer versions.',
    );
    return buffer.toString();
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
    _activeRelay = null;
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
    _activeRelay = null;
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
