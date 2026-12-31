import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../utils/app_update.dart';

/// A user-facing failure from [WindowsUpdaterService].
class WindowsUpdaterException implements Exception {
  const WindowsUpdaterException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Stages reported while preparing a Windows self-update.
enum WindowsUpdateStage { downloading, extracting, restarting }

/// Progress/status update emitted by [WindowsUpdaterService.prepareAndLaunch].
class WindowsUpdateProgress {
  const WindowsUpdateProgress(this.stage, [this.fraction = 0]);

  final WindowsUpdateStage stage;

  /// Download progress in `0.0..1.0` (only meaningful while downloading).
  final double fraction;

  /// Text shown in the Update dialog, e.g. `Downloading update... 45%`.
  String get statusText => switch (stage) {
    WindowsUpdateStage.downloading =>
      'Downloading update... ${(fraction.clamp(0.0, 1.0) * 100).round()}%',
    WindowsUpdateStage.extracting => 'Extracting...',
    WindowsUpdateStage.restarting => 'Restarting...',
  };
}

/// Downloads [uri] into [destination], reporting progress in `0.0..1.0`.
typedef WindowsUpdateDownloader =
    Future<void> Function(
      Uri uri,
      File destination,
      void Function(double progress) onProgress,
    );

/// Runs a command to completion (used for PowerShell `Expand-Archive`).
typedef WindowsCommandRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);

/// Starts a detached child process (used for the PowerShell apply script).
typedef WindowsDetachedProcessStarter =
    Future<Process> Function(
      String executable,
      List<String> arguments,
      ProcessStartMode mode,
    );

/// Lightweight Windows self-updater.
///
/// Pipeline:
/// 1. Download `update_url_windows` to `%TEMP%\modsync_update\modsync.zip`.
/// 2. Extract it with PowerShell `Expand-Archive -Force` into
///    `%TEMP%\modsync_update\extracted`.
/// 3. Locate the extracted folder that contains `modsync.exe` (flat or nested).
/// 4. Write `apply_update.ps1` that waits for this PID to exit, copies the
///    extracted files over the install folder without deleting unrelated files
///    (e.g. `bore.exe`), relaunches `modsync.exe` and cleans up the temp dir.
/// 5. Start the script detached through `powershell.exe`.
///
/// Strictly guarded by [isWindows] (`Platform.isWindows` by default): Android
/// and other platforms never touch this path.
class WindowsUpdaterService {
  WindowsUpdaterService({
    bool? isWindows,
    String? updateRootPath,
    String? executablePath,
    int? currentPid,
    WindowsUpdateDownloader? downloader,
    WindowsCommandRunner? commandRunner,
    WindowsDetachedProcessStarter? processStarter,
  }) : _isWindowsOverride = isWindows,
       _updateRootPath = updateRootPath,
       _executablePath = executablePath,
       _currentPid = currentPid,
       _downloader = downloader ?? _defaultDownload,
       _commandRunner = commandRunner ?? _defaultCommandRunner,
       _processStarter = processStarter ?? _defaultProcessStarter;

  final bool? _isWindowsOverride;
  final String? _updateRootPath;
  final String? _executablePath;
  final int? _currentPid;
  final WindowsUpdateDownloader _downloader;
  final WindowsCommandRunner _commandRunner;
  final WindowsDetachedProcessStarter _processStarter;

  static Future<ProcessResult> _defaultCommandRunner(
    String executable,
    List<String> arguments,
  ) {
    return Process.run(executable, arguments, runInShell: false);
  }

  static Future<Process> _defaultProcessStarter(
    String executable,
    List<String> arguments,
    ProcessStartMode mode,
  ) {
    return Process.start(executable, arguments, mode: mode);
  }

  /// True only on Windows (or when overridden in tests).
  bool get isWindows => _isWindowsOverride ?? Platform.isWindows;

  /// `%TEMP%\modsync_update` (or the injected test directory).
  String get updateRootPath =>
      _updateRootPath ?? p.join(Directory.systemTemp.path, 'modsync_update');

  String get zipPath => p.join(updateRootPath, 'modsync.zip');

  String get extractedPath => p.join(updateRootPath, 'extracted');

  String get scriptPath => p.join(updateRootPath, 'apply_update.ps1');

  /// Directory containing the running `modsync.exe`.
  String get targetDirectory =>
      File(_executablePath ?? Platform.resolvedExecutable).parent.path;

  int get _pid => _currentPid ?? pid;

  /// Escapes [value] as a PowerShell single-quoted literal.
  ///
  /// Single-quoted PowerShell strings treat everything literally; only an
  /// embedded `'` has to be doubled. This safely handles spaces, `$`, `&`,
  /// parentheses and other shell metacharacters in paths.
  static String quotePowerShellLiteral(String value) =>
      "'${value.replaceAll("'", "''")}'";

  /// Builds the non-interactive PowerShell command that extracts [zipPath]
  /// into [destinationPath] with `Expand-Archive -Force`.
  static String buildExpandArchiveCommand({
    required String zipPath,
    required String destinationPath,
  }) {
    return 'Expand-Archive -LiteralPath '
        '${quotePowerShellLiteral(zipPath)} '
        '-DestinationPath ${quotePowerShellLiteral(destinationPath)} -Force';
  }

  /// Finds the extracted directory that contains `modsync.exe`.
  ///
  /// Flat archives return [extractedDirectory] itself. Zip files that wrap
  /// everything in a top-level folder (or nested folders) are searched
  /// breadth-first (shallowest match wins, deterministic order).
  static Directory? detectExtractedRoot(Directory extractedDirectory) {
    try {
      if (!extractedDirectory.existsSync()) return null;
      final queue = <Directory>[extractedDirectory];
      var depth = 0;
      while (queue.isNotEmpty && depth <= 5) {
        final next = <Directory>[];
        for (final dir in queue) {
          if (File(p.join(dir.path, 'modsync.exe')).existsSync()) {
            return dir;
          }
          final children =
              dir.listSync(followLinks: false).whereType<Directory>().toList()
                ..sort(
                  (a, b) =>
                      a.path.toLowerCase().compareTo(b.path.toLowerCase()),
                );
          next.addAll(children);
        }
        queue
          ..clear()
          ..addAll(next);
        depth++;
      }
    } on FileSystemException {
      return null;
    }
    return null;
  }

  /// Generates the detached PowerShell script that applies the update.
  ///
  /// The script:
  /// 1. waits (up to [waitTimeoutSeconds]) for [pid] to exit;
  /// 2. copies every file from [sourceDirectory] over [targetDirectory],
  ///    overwriting matching files only (never deleting `bore.exe` or other
  ///    unrelated files);
  /// 3. relaunches `modsync.exe` from [targetDirectory];
  /// 4. removes [updateRootPath].
  static String buildApplyScript({
    required int pid,
    required String sourceDirectory,
    required String targetDirectory,
    required String updateRootPath,
    int waitTimeoutSeconds = 60,
  }) {
    final source = quotePowerShellLiteral(sourceDirectory);
    final target = quotePowerShellLiteral(targetDirectory);
    final root = quotePowerShellLiteral(updateRootPath);
    final maxAttempts = (waitTimeoutSeconds * 4).clamp(1, 100000);
    return '''
# ModSync self-update script (generated).
# Waits for the running app to exit, copies the extracted release over the
# install folder, relaunches modsync.exe and cleans up the temp directory.
\$ErrorActionPreference = 'Stop'
\$targetPid = $pid
\$source = $source
\$target = $target
\$updateRoot = $root
\$exePath = Join-Path \$target 'modsync.exe'

# 1) Wait for the current ModSync process to exit (up to ${waitTimeoutSeconds}s).
\$attempts = 0
while (\$attempts -lt $maxAttempts) {
  if (-not (Get-Process -Id \$targetPid -ErrorAction SilentlyContinue)) { break }
  Start-Sleep -Milliseconds 250
  \$attempts++
}

try {
  # 2) Copy every extracted file over the install folder. Existing files with
  #    the same relative path are overwritten; nothing is deleted, so bore.exe
  #    and unrelated user files in the install folder stay untouched.
  Get-ChildItem -LiteralPath \$source -Recurse -Force -File | ForEach-Object {
    \$relative = \$_.FullName.Substring(\$source.Length).TrimStart('\\')
    \$destination = Join-Path \$target \$relative
    \$parent = Split-Path -Parent \$destination
    if (-not (Test-Path -LiteralPath \$parent)) {
      New-Item -ItemType Directory -Path \$parent -Force | Out-Null
    }
    Copy-Item -LiteralPath \$_.FullName -Destination \$destination -Force
  }

  # 3) Relaunch the updated modsync.exe.
  if (Test-Path -LiteralPath \$exePath) {
    Start-Process -FilePath \$exePath
  }
} finally {
  # 4) Clean up the temporary update folder (retry briefly while handles close).
  Start-Sleep -Milliseconds 400
  for (\$i = 0; \$i -lt 5; \$i++) {
    try {
      Remove-Item -LiteralPath \$updateRoot -Recurse -Force -ErrorAction Stop
      break
    } catch {
      Start-Sleep -Milliseconds 300
    }
  }
}
''';
  }

  static Future<void> _defaultDownload(
    Uri uri,
    File destination,
    void Function(double progress) onProgress,
  ) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(uri);
      request.followRedirects = true;
      request.maxRedirects = 10;
      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>();
        throw WindowsUpdaterException(
          'The update server returned HTTP ${response.statusCode}.',
        );
      }
      final total = response.contentLength;
      var received = 0;
      final sink = destination.openWrite();
      try {
        await for (final chunk in response) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) {
            onProgress((received / total).clamp(0.0, 1.0).toDouble());
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (received == 0) {
        throw const WindowsUpdaterException(
          'The downloaded update file is empty.',
        );
      }
      onProgress(1.0);
    } finally {
      client.close(force: true);
    }
  }

  /// Downloads and extracts the update, writes the detached apply script and
  /// starts it with `powershell.exe`.
  ///
  /// Throws [WindowsUpdaterException] on any failure (and cleans the temp
  /// folder). On success the detached script waits for this process to exit,
  /// so the caller must stop active tunnels and call `exit(0)` afterwards.
  Future<void> prepareAndLaunch({
    required String downloadUrl,
    required void Function(WindowsUpdateProgress progress) onProgress,
  }) async {
    if (!isWindows) {
      throw const WindowsUpdaterException(
        'Self-update is only available on Windows.',
      );
    }
    final cleanedUrl = downloadUrl.trim();
    if (!isValidUpdateUrl(cleanedUrl)) {
      throw const WindowsUpdaterException(
        'The update download link is missing or not valid.',
      );
    }
    final uri = Uri.parse(cleanedUrl);
    final root = Directory(updateRootPath);

    try {
      // Clean any leftovers from an earlier attempt.
      if (await root.exists()) await root.delete(recursive: true);
      await root.create(recursive: true);

      // 1) Download.
      onProgress(const WindowsUpdateProgress(WindowsUpdateStage.downloading));
      final zip = File(zipPath);
      try {
        await _downloader(uri, zip, (progress) {
          final value = progress.isFinite
              ? progress.clamp(0.0, 1.0).toDouble()
              : 0.0;
          onProgress(
            WindowsUpdateProgress(WindowsUpdateStage.downloading, value),
          );
        });
      } catch (error) {
        if (error is WindowsUpdaterException) rethrow;
        throw WindowsUpdaterException('Could not download the update: $error');
      }
      if (!await zip.exists() || await zip.length() == 0) {
        throw const WindowsUpdaterException(
          'The downloaded update file is empty.',
        );
      }

      // 2) Extract with PowerShell Expand-Archive -Force.
      onProgress(const WindowsUpdateProgress(WindowsUpdateStage.extracting));
      final extracted = Directory(extractedPath);
      await extracted.create(recursive: true);
      ProcessResult result;
      try {
        result = await _commandRunner('powershell.exe', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-Command',
          buildExpandArchiveCommand(
            zipPath: zip.path,
            destinationPath: extracted.path,
          ),
        ]);
      } catch (error) {
        throw WindowsUpdaterException(
          'Could not run PowerShell to extract the update: $error',
        );
      }
      if (result.exitCode != 0) {
        final detail = '${result.stderr ?? ''}'.trim();
        final excerpt = detail.length > 300
            ? '${detail.substring(0, 300)}...'
            : detail;
        throw WindowsUpdaterException(
          'Could not extract the update archive.'
          '${excerpt.isEmpty ? '' : ' $excerpt'}',
        );
      }

      final sourceRoot = detectExtractedRoot(extracted);
      if (sourceRoot == null) {
        throw const WindowsUpdaterException(
          'The update archive does not contain modsync.exe.',
        );
      }

      // 3) Write the detached apply/relaunch/cleanup script (UTF-8 BOM so
      //    Windows PowerShell 5.1 reads non-ASCII paths correctly).
      onProgress(const WindowsUpdateProgress(WindowsUpdateStage.restarting));
      final script = buildApplyScript(
        pid: _pid,
        sourceDirectory: sourceRoot.path,
        targetDirectory: targetDirectory,
        updateRootPath: root.path,
      );
      final scriptFile = File(scriptPath);
      await scriptFile.writeAsString(
        '\uFEFF$script',
        encoding: utf8,
        flush: true,
      );

      // 4) Start the script detached and hidden.
      try {
        await _processStarter('powershell.exe', <String>[
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-WindowStyle',
          'Hidden',
          '-File',
          scriptFile.path,
        ], ProcessStartMode.detached);
      } catch (error) {
        throw WindowsUpdaterException(
          'Could not start the update script: $error',
        );
      }
    } catch (_) {
      await cleanupTemp();
      rethrow;
    }
  }

  /// Removes the temporary update directory (best effort).
  Future<void> cleanupTemp() async {
    try {
      final root = Directory(updateRootPath);
      if (await root.exists()) await root.delete(recursive: true);
    } catch (_) {
      // Best effort only.
    }
  }
}
