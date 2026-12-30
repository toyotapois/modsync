import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../utils/lan_address.dart';

/// A user-facing failure from [LanTunnelService].
class LanTunnelException implements Exception {
  const LanTunnelException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Starts the built-in `bore` TCP tunnel on Windows:
///
///     bore local <port> --to bore.pub
///
/// Only Windows ever spawns a process. On Android (and other platforms) this
/// service refuses to spawn anything; manual address sharing still works.
///
/// Binary lookup order on Windows:
/// 1. `bore.exe` next to `modsync.exe` (`Platform.resolvedExecutable` dir).
/// 2. `bore.exe` / `bore` on the system `PATH`.
class LanTunnelService {
  LanTunnelService({
    Duration timeout = const Duration(seconds: 15),
    Future<Process> Function(String executable, List<String> arguments)?
    processStarter,
    Future<String?> Function()? boreExecutableResolver,
    bool? isWindows,
    String? resolvedExecutable,
    Map<String, String>? environment,
  }) : _timeout = timeout,
       _processStarter = processStarter ?? _defaultProcessStarter,
       _boreExecutableResolver = boreExecutableResolver,
       _isWindowsOverride = isWindows,
       _resolvedExecutable = resolvedExecutable,
       _environment = environment;

  final Duration _timeout;
  final Future<Process> Function(String executable, List<String> arguments)
  _processStarter;
  final Future<String?> Function()? _boreExecutableResolver;
  final bool? _isWindowsOverride;
  final String? _resolvedExecutable;
  final Map<String, String>? _environment;

  Process? _process;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  String? _address;

  static Future<Process> _defaultProcessStarter(
    String executable,
    List<String> arguments,
  ) {
    return Process.start(executable, arguments, runInShell: false);
  }

  /// True only on Windows (or when overridden in tests). Android never spawns.
  bool get isWindows => _isWindowsOverride ?? Platform.isWindows;

  /// True while a `bore.exe` child process is owned by this service.
  bool get isRunning => _process != null;

  /// The live `bore.pub:<port>` address once [start] succeeded.
  String? get address => _address;

  /// Directory containing the running executable (`modsync.exe`).
  String get _executableDirectory =>
      p.dirname(_resolvedExecutable ?? Platform.resolvedExecutable);

  Map<String, String> get _env => _environment ?? Platform.environment;

  /// Finds `bore.exe` next to the app first, then checks `PATH` for
  /// `bore.exe` / `bore`. Returns `null` when nothing is found or on a
  /// non-Windows platform.
  Future<String?> findBoreExecutable() async {
    if (!isWindows) return null;
    final resolver = _boreExecutableResolver;
    if (resolver != null) return resolver();

    final local = File(p.join(_executableDirectory, 'bore.exe'));
    try {
      if (await local.exists()) return local.path;
    } catch (_) {
      // Fall through to PATH lookup.
    }

    final rawPath = _env['PATH'] ?? _env['Path'] ?? '';
    if (rawPath.isEmpty) return null;
    final separator = isWindows ? ';' : ':';
    for (final entry in rawPath.split(separator)) {
      final dir = entry.trim().replaceAll('"', '');
      if (dir.isEmpty) continue;
      for (final name in const <String>['bore.exe', 'bore']) {
        final candidate = File(p.join(dir, name));
        try {
          if (await candidate.exists()) return candidate.path;
        } catch (_) {
          // Ignore unreadable PATH entries.
        }
      }
    }
    return null;
  }

  /// Starts `bore local <port> --to bore.pub` and waits for it to print a
  /// `bore.pub:<port>` address (max [_timeout], default 15 seconds).
  ///
  /// On timeout, early exit or any failure the child process is killed before
  /// throwing [LanTunnelException].
  Future<String> start({required int port}) async {
    if (!isWindows) {
      throw const LanTunnelException(
        'Built-in bore tunneling is only available on Windows. On this device '
        'share a manual address from playit.gg, e4mc or ZeroTier instead.',
      );
    }
    if (port < 1 || port > 65535) {
      throw const LanTunnelException('The port must be between 1 and 65535.');
    }
    await stop();

    final executable = await findBoreExecutable();
    if (executable == null) {
      throw const LanTunnelException(
        'bore.exe was not found. Place bore.exe next to modsync.exe (or on '
        'your PATH) and try again. You can also share a manual address from '
        'playit.gg, e4mc or ZeroTier instead.',
      );
    }

    Process process;
    try {
      process = await _processStarter(executable, <String>[
        'local',
        '$port',
        '--to',
        'bore.pub',
      ]);
    } catch (error) {
      throw LanTunnelException('Could not start bore.exe: $error');
    }
    _process = process;

    final completer = Completer<String>();
    final stderrLines = <String>[];

    void handleLine(String line, {required bool isError}) {
      if (isError && stderrLines.length < 20) stderrLines.add(line.trim());
      final parsed = parseBoreAddress(line);
      if (parsed != null && !completer.isCompleted) {
        completer.complete(parsed);
      }
    }

    _stdoutSub = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) => handleLine(line, isError: false), onError: (_) {});
    _stderrSub = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) => handleLine(line, isError: true), onError: (_) {});

    String excerpt() {
      final text = stderrLines
          .where((line) => line.isNotEmpty)
          .join(' | ')
          .trim();
      if (text.length <= 300) return text;
      return '${text.substring(0, 300)}...';
    }

    unawaited(
      process.exitCode.then(
        (code) {
          if (!completer.isCompleted) {
            final detail = excerpt();
            completer.completeError(
              LanTunnelException(
                'bore exited before sharing an address (exit code $code).'
                '${detail.isEmpty ? '' : ' bore said: $detail'}',
              ),
            );
          }
        },
        onError: (_) {
          if (!completer.isCompleted) {
            completer.completeError(
              const LanTunnelException(
                'bore exited before sharing an address.',
              ),
            );
          }
        },
      ),
    );

    final timeoutLabel = _timeout.inSeconds > 0
        ? '${_timeout.inSeconds}s'
        : '${_timeout.inMilliseconds}ms';
    final timer = Timer(_timeout, () {
      if (!completer.isCompleted) {
        final detail = excerpt();
        completer.completeError(
          LanTunnelException(
            'Timed out after $timeoutLabel waiting for bore to share a '
            'bore.pub:<port> address.'
            '${detail.isEmpty ? '' : ' bore said: $detail'}',
          ),
        );
      }
    });

    try {
      final address = await completer.future;
      timer.cancel();
      _address = address;
      return address;
    } catch (_) {
      timer.cancel();
      await stop();
      rethrow;
    }
  }

  /// Kills the child process (if any) and resets state. Safe to call at any
  /// time, including when nothing is running.
  Future<void> stop() async {
    final process = _process;
    _process = null;
    _address = null;
    final outSub = _stdoutSub;
    final errSub = _stderrSub;
    _stdoutSub = null;
    _stderrSub = null;
    try {
      await outSub?.cancel();
    } catch (_) {
      // Ignore stream teardown errors.
    }
    try {
      await errSub?.cancel();
    } catch (_) {
      // Ignore stream teardown errors.
    }
    if (process != null) {
      try {
        process.kill();
      } catch (_) {
        // The process may already have exited.
      }
    }
  }

  /// Alias for [stop], used when the owning screen is disposed.
  Future<void> dispose() => stop();
}
