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

/// Starts a detached child process (used for the batch apply script).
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
/// 4. Write a plain batch `apply_update.cmd` that waits for this PID to exit,
///    copies the extracted files over the install folder (with retries and a
///    timestamped `update.log`), relaunches `modsync.exe` and removes the temp
///    folder only after a successful copy.
/// 5. Start the script detached through `cmd.exe /c` (no PowerShell script or
///    `-ExecutionPolicy Bypass`, which reduces antivirus false positives).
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

  String get scriptPath => p.join(updateRootPath, 'apply_update.cmd');

  String get logPath => p.join(updateRootPath, 'update.log');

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

  /// Doubles `%` so a literal path is not interpreted as a batch variable when
  /// it is expanded inside `apply_update.cmd`.
  static String _escapeBatchLiteral(String value) =>
      value.replaceAll('%', '%%');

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

  /// Generates the plain batch script that applies the update.
  ///
  /// The script:
  /// 1. waits (up to [waitTimeoutSeconds]) for [pid] to exit by polling
  ///    `tasklist` with `timeout /t 2 /nobreak`;
  /// 2. copies every file from [sourceDirectory] over [targetDirectory] with
  ///    `xcopy /E /Y /I` and up to [maxCopyAttempts] (default 5) retries,
  ///    overwriting matching files only and never deleting `bore.exe` or other
  ///    unrelated files;
  /// 3. logs timestamped progress/errors to `update.log` under
  ///    [updateRootPath];
  /// 4. relaunches `modsync.exe` from [targetDirectory] with
  ///    `start "" /D "%TARGET_DIR%" "%TARGET_DIR%\modsync.exe"`;
  /// 5. deletes [updateRootPath] only after a successful copy; on failure the
  ///    temp folder and `update.log` are kept for troubleshooting.
  static String buildApplyScript({
    required int pid,
    required String sourceDirectory,
    required String targetDirectory,
    required String updateRootPath,
    int waitTimeoutSeconds = 60,
    int maxCopyAttempts = 5,
  }) {
    final source = _escapeBatchLiteral(sourceDirectory);
    final target = _escapeBatchLiteral(targetDirectory);
    final root = _escapeBatchLiteral(updateRootPath);
    final waitAttempts = ((waitTimeoutSeconds + 1) ~/ 2).clamp(1, 100000);
    final copyAttempts = maxCopyAttempts.clamp(1, 100);
    final script =
        '''
@echo off
setlocal EnableExtensions DisableDelayedExpansion
rem ModSync self-update script (generated).
rem Waits for ModSync PID $pid to exit, copies the extracted release over the
rem install folder (up to $copyAttempts attempts), relaunches modsync.exe and
rem removes the temp folder only after a successful copy.
set "TARGET_PID=$pid"
set "SOURCE_DIR=$source"
set "TARGET_DIR=$target"
set "UPDATE_ROOT=$root"
set "LOG=%UPDATE_ROOT%\\update.log"

>>"%LOG%" echo [%DATE% %TIME%] ModSync update started for PID %TARGET_PID%.
>>"%LOG%" echo [%DATE% %TIME%] Waiting up to ${waitTimeoutSeconds}s for ModSync to exit.
set "WAIT_COUNT=0"
:wait_pid
tasklist /FI "PID eq %TARGET_PID%" /NH 2>nul | find "%TARGET_PID%" >nul
if errorlevel 1 goto pid_exited
set /a WAIT_COUNT+=1
if %WAIT_COUNT% GEQ $waitAttempts goto pid_timeout
timeout /t 2 /nobreak >nul
goto wait_pid

:pid_timeout
>>"%LOG%" echo [%DATE% %TIME%] WARNING: ModSync PID %TARGET_PID% is still running after ${waitTimeoutSeconds}s; trying copy anyway.
goto copy_start

:pid_exited
>>"%LOG%" echo [%DATE% %TIME%] ModSync process exited.

:copy_start
set "COPY_ATTEMPT=0"
:copy_retry
set /a COPY_ATTEMPT+=1
>>"%LOG%" echo [%DATE% %TIME%] Copy attempt %COPY_ATTEMPT% of $copyAttempts.
xcopy "%SOURCE_DIR%\\*" "%TARGET_DIR%\\" /E /Y /I /Q >>"%LOG%" 2>&1
if not errorlevel 1 goto copy_success
>>"%LOG%" echo [%DATE% %TIME%] Copy attempt %COPY_ATTEMPT% failed with code %ERRORLEVEL%.
if %COPY_ATTEMPT% GEQ $copyAttempts goto copy_failed
timeout /t 2 /nobreak >nul
goto copy_retry

:copy_failed
>>"%LOG%" echo [%DATE% %TIME%] ERROR: Could not copy update files after $copyAttempts attempts. Keeping update.log for details.
exit /b 1

:copy_success
>>"%LOG%" echo [%DATE% %TIME%] Update files copied successfully.
if not exist "%TARGET_DIR%\\modsync.exe" goto exe_missing
>>"%LOG%" echo [%DATE% %TIME%] Relaunching ModSync.
start "" /D "%TARGET_DIR%" "%TARGET_DIR%\\modsync.exe"
cd /d "%TEMP%"
>>"%LOG%" echo [%DATE% %TIME%] Update complete; removing temp folder.
rd /s /q "%UPDATE_ROOT%" >nul 2>&1
exit /b 0

:exe_missing
>>"%LOG%" echo [%DATE% %TIME%] ERROR: modsync.exe was not found in the target folder after copying.
exit /b 1
''';
    return script.replaceAll('\n', '\r\n');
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

  /// Downloads and extracts the update, writes the detached batch apply script
  /// and starts it with `cmd.exe /c`.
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
          'Could not extract the update archive: $error',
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

      // 3) Write the plain batch apply/relaunch/cleanup script (UTF-8 without
      //    BOM so cmd.exe reads `@echo off` as the first line).
      onProgress(const WindowsUpdateProgress(WindowsUpdateStage.restarting));
      final script = buildApplyScript(
        pid: _pid,
        sourceDirectory: sourceRoot.path,
        targetDirectory: targetDirectory,
        updateRootPath: root.path,
      );
      final scriptFile = File(scriptPath);
      await scriptFile.writeAsString(script, encoding: utf8, flush: true);

      // 4) Start the batch script detached through cmd.exe /c. No PowerShell
      //    script or -ExecutionPolicy Bypass is used here.
      try {
        await _processStarter('cmd.exe', <String>[
          '/c',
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
