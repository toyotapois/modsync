import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:modsync/services/bore_client.dart';
import 'package:modsync/services/lan_tunnel_service.dart';
import 'package:modsync/services/windows_updater_service.dart';
import 'package:path/path.dart' as p;

class _FakeProcess implements Process {
  @override
  int get pid => 4242;

  @override
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  Future<int> get exitCode => Future<int>.value(0);

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
}

void main() {
  group('detectExtractedRoot', () {
    test('finds modsync.exe in a flat extracted root', () {
      final root = Directory.systemTemp.createTempSync('modsync_flat_');
      addTearDown(() {
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      File(p.join(root.path, 'modsync.exe')).writeAsBytesSync(<int>[1]);
      File(p.join(root.path, 'flutter_windows.dll')).writeAsBytesSync(<int>[2]);

      final found = WindowsUpdaterService.detectExtractedRoot(root);
      expect(found, isNotNull);
      expect(p.equals(found!.path, root.path), isTrue);
    });

    test('finds modsync.exe inside a nested wrapper folder', () {
      final root = Directory.systemTemp.createTempSync('modsync_nested_');
      addTearDown(() {
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      final nested = Directory(
        p.join(root.path, 'modsync-windows-x64', 'Release'),
      )..createSync(recursive: true);
      File(p.join(nested.path, 'modsync.exe')).writeAsBytesSync(<int>[1]);
      Directory(p.join(nested.path, 'data')).createSync();
      // A decoy folder is searched deterministically and skipped.
      Directory(p.join(root.path, 'aaa_other')).createSync();

      final found = WindowsUpdaterService.detectExtractedRoot(root);
      expect(found, isNotNull);
      expect(p.equals(found!.path, nested.path), isTrue);
    });

    test('returns null when modsync.exe is missing or the dir is gone', () {
      final root = Directory.systemTemp.createTempSync('modsync_noroot_');
      addTearDown(() {
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      Directory(p.join(root.path, 'data')).createSync();
      File(p.join(root.path, 'README.txt')).writeAsStringSync('hi');

      expect(WindowsUpdaterService.detectExtractedRoot(root), isNull);
      expect(
        WindowsUpdaterService.detectExtractedRoot(
          Directory(p.join(root.path, 'does_not_exist')),
        ),
        isNull,
      );
    });
  });

  group('PowerShell script generation', () {
    test('quotes PowerShell single-quoted literals safely', () {
      expect(
        WindowsUpdaterService.quotePowerShellLiteral(
          r'C:\Program Files\ModSync',
        ),
        r"'C:\Program Files\ModSync'",
      );
      expect(
        WindowsUpdaterService.quotePowerShellLiteral(
          r"C:\Users\O'Brien\ModSync",
        ),
        r"'C:\Users\O''Brien\ModSync'",
      );
      expect(
        WindowsUpdaterService.quotePowerShellLiteral(r'C:\A $b & (c)\d'),
        r"'C:\A $b & (c)\d'",
      );
    });

    test('builds a quoted Expand-Archive command for paths with spaces', () {
      final command = WindowsUpdaterService.buildExpandArchiveCommand(
        zipPath:
            r'C:\Users\Jane Doe\AppData\Local\Temp\modsync update\modsync.zip',
        destinationPath:
            r'C:\Users\Jane Doe\AppData\Local\Temp\modsync update\extracted',
      );
      expect(
        command,
        "Expand-Archive -LiteralPath "
        r"'C:\Users\Jane Doe\AppData\Local\Temp\modsync update\modsync.zip' "
        "-DestinationPath "
        r"'C:\Users\Jane Doe\AppData\Local\Temp\modsync update\extracted' "
        "-Force",
      );
    });

    test(
      'apply script waits for the PID, preserves bore.exe, relaunches and cleans up',
      () {
        final script = WindowsUpdaterService.buildApplyScript(
          pid: 9876,
          sourceDirectory:
              r'C:\Users\Jane Doe\AppData\Local\Temp\modsync_update\extracted\modsync-windows-x64',
          targetDirectory: r'C:\Program Files\ModSync Test',
          updateRootPath:
              r'C:\Users\Jane Doe\AppData\Local\Temp\modsync_update',
        );

        // PID wait loop with timeout (60 s -> 240 * 250 ms).
        expect(script, contains(r'$targetPid = 9876'));
        expect(script, contains(r'Get-Process -Id $targetPid'));
        expect(script, contains(r'while ($attempts -lt 240)'));
        expect(script, contains(r'Start-Sleep -Milliseconds 250'));
        expect(script, contains('ErrorActionPreference'));

        // Paths with spaces stay inside single-quoted literals.
        expect(script, contains(r"$target = 'C:\Program Files\ModSync Test'"));
        expect(
          script,
          contains(
            r"$source = 'C:\Users\Jane Doe\AppData\Local\Temp\modsync_update\extracted\modsync-windows-x64'",
          ),
        );
        expect(
          script,
          contains(
            r"$updateRoot = 'C:\Users\Jane Doe\AppData\Local\Temp\modsync_update'",
          ),
        );

        // Recursive copy overwrites matching files only; no target deletions.
        expect(
          script,
          contains(r'Get-ChildItem -LiteralPath $source -Recurse -Force -File'),
        );
        expect(script, contains(r'Copy-Item -LiteralPath $_.FullName'));
        expect(script, contains(r'-Destination $destination -Force'));
        expect(script, contains('bore.exe'));
        expect(script, contains('nothing is deleted'));
        expect(script, isNot(contains(r'Remove-Item -LiteralPath $target')));
        expect(script, isNot(contains(r'Remove-Item -Recurse -Force $target')));

        // Relaunch modsync.exe and clean up only the temp update folder.
        expect(script, contains(r"Join-Path $target 'modsync.exe'"));
        expect(script, contains(r'Start-Process -FilePath $exePath'));
        expect(
          script,
          contains(r'Remove-Item -LiteralPath $updateRoot -Recurse -Force'),
        );
      },
    );

    test('escapes single quotes in paths with apostrophes', () {
      final script = WindowsUpdaterService.buildApplyScript(
        pid: 1,
        sourceDirectory: r"C:\Users\O'Brien\Temp\extracted",
        targetDirectory: r"C:\Users\O'Brien\ModSync",
        updateRootPath: r"C:\Users\O'Brien\Temp\modsync_update",
        waitTimeoutSeconds: 10,
      );
      expect(script, contains(r"$target = 'C:\Users\O''Brien\ModSync'"));
      expect(script, contains(r"$source = 'C:\Users\O''Brien\Temp\extracted'"));
      expect(script, contains(r'while ($attempts -lt 40)'));
    });
  });

  group('WindowsUpdaterService platform guard', () {
    test('non-Windows never touches files, network or processes', () async {
      final tempRoot = Directory.systemTemp.createTempSync('modsync_guard_');
      addTearDown(() {
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      });
      final rootPath = p.join(tempRoot.path, 'modsync_update');
      var downloaderCalls = 0;
      var commandRunnerCalls = 0;
      var processStarterCalls = 0;
      var progressCalls = 0;
      final service = WindowsUpdaterService(
        isWindows: false,
        updateRootPath: rootPath,
        downloader: (uri, destination, onProgress) async {
          downloaderCalls++;
        },
        commandRunner: (executable, arguments) async {
          commandRunnerCalls++;
          return ProcessResult(0, 0, '', '');
        },
        processStarter: (executable, arguments, mode) async {
          processStarterCalls++;
          return _FakeProcess();
        },
      );

      expect(service.isWindows, isFalse);
      await expectLater(
        service.prepareAndLaunch(
          downloadUrl: 'https://example.com/modsync-windows-x64.zip',
          onProgress: (_) => progressCalls++,
        ),
        throwsA(
          isA<WindowsUpdaterException>().having(
            (error) => error.message,
            'message',
            contains('only available on Windows'),
          ),
        ),
      );
      expect(downloaderCalls, 0);
      expect(commandRunnerCalls, 0);
      expect(processStarterCalls, 0);
      expect(progressCalls, 0);
      expect(Directory(rootPath).existsSync(), isFalse);
    });
  });

  group('WindowsUpdaterService pipeline', () {
    test(
      'downloads with progress, extracts, writes the script and starts it detached',
      () async {
        final tempRoot = Directory.systemTemp.createTempSync(
          'modsync updater pipeline ',
        );
        addTearDown(() {
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        });
        final rootPath = p.join(tempRoot.path, 'modsync_update');
        final progress = <WindowsUpdateProgress>[];
        Uri? downloadedUri;
        List<String>? extractArgs;
        String? launchedExe;
        List<String>? launchedArgs;
        ProcessStartMode? launchedMode;
        final service = WindowsUpdaterService(
          isWindows: true,
          updateRootPath: rootPath,
          executablePath: r'C:\Program Files\ModSync Test\modsync.exe',
          currentPid: 4242,
          downloader: (uri, destination, onProgress) async {
            downloadedUri = uri;
            await destination.writeAsBytes(<int>[1, 2, 3, 4, 5]);
            onProgress(0.25);
            onProgress(0.5);
            onProgress(1.0);
          },
          commandRunner: (executable, arguments) async {
            expect(executable, 'powershell.exe');
            extractArgs = arguments;
            // Simulate Expand-Archive producing a nested release folder.
            final nested = Directory(
              p.join(rootPath, 'extracted', 'modsync-windows-x64'),
            )..createSync(recursive: true);
            File(p.join(nested.path, 'modsync.exe')).writeAsBytesSync(<int>[9]);
            File(
              p.join(nested.path, 'flutter_windows.dll'),
            ).writeAsBytesSync(<int>[8]);
            return ProcessResult(1, 0, '', '');
          },
          processStarter: (executable, arguments, mode) async {
            launchedExe = executable;
            launchedArgs = arguments;
            launchedMode = mode;
            return _FakeProcess();
          },
        );

        await service.prepareAndLaunch(
          downloadUrl: '  https://example.com/modsync-windows-x64.zip  ',
          onProgress: progress.add,
        );

        expect(
          downloadedUri.toString(),
          'https://example.com/modsync-windows-x64.zip',
        );
        expect(File(service.zipPath).readAsBytesSync(), <int>[1, 2, 3, 4, 5]);
        expect(
          progress.map((item) => item.statusText).toList(),
          containsAllInOrder(<String>[
            'Downloading update... 0%',
            'Downloading update... 25%',
            'Downloading update... 50%',
            'Downloading update... 100%',
            'Extracting...',
            'Restarting...',
          ]),
        );

        expect(extractArgs, isNotNull);
        expect(extractArgs!.take(5).toList(), <String>[
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-Command',
        ]);
        final expand = extractArgs!.last;
        expect(
          expand,
          contains(
            "Expand-Archive -LiteralPath "
            "${WindowsUpdaterService.quotePowerShellLiteral(service.zipPath)}",
          ),
        );
        expect(
          expand,
          contains(
            "-DestinationPath "
            "${WindowsUpdaterService.quotePowerShellLiteral(service.extractedPath)} -Force",
          ),
        );

        final scriptFile = File(service.scriptPath);
        expect(scriptFile.existsSync(), isTrue);
        // UTF-8 BOM so Windows PowerShell 5.1 reads non-ASCII paths correctly.
        expect(scriptFile.readAsBytesSync().take(3).toList(), <int>[
          0xEF,
          0xBB,
          0xBF,
        ]);
        final script = scriptFile.readAsStringSync();
        expect(script, contains(r'$targetPid = 4242'));
        expect(script, contains(r"$target = 'C:\Program Files\ModSync Test'"));
        expect(script, contains(r'$source = '));

        expect(launchedExe, 'powershell.exe');
        expect(launchedArgs, <String>[
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-WindowStyle',
          'Hidden',
          '-File',
          service.scriptPath,
        ]);
        expect(launchedMode, ProcessStartMode.detached);
      },
    );

    test(
      'download failures are friendly and clean up the temp folder',
      () async {
        final tempRoot = Directory.systemTemp.createTempSync(
          'modsync updater error ',
        );
        addTearDown(() {
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        });
        final rootPath = p.join(tempRoot.path, 'modsync_update');
        final progress = <WindowsUpdateProgress>[];
        final service = WindowsUpdaterService(
          isWindows: true,
          updateRootPath: rootPath,
          executablePath: r'C:\Program Files\ModSync\modsync.exe',
          currentPid: 4242,
          downloader: (uri, destination, onProgress) async {
            await destination.writeAsBytes(<int>[1]);
            throw const SocketException('connection reset');
          },
        );

        await expectLater(
          service.prepareAndLaunch(
            downloadUrl: 'https://example.com/modsync-windows-x64.zip',
            onProgress: progress.add,
          ),
          throwsA(
            isA<WindowsUpdaterException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('Could not download the update'),
                contains('connection reset'),
              ),
            ),
          ),
        );
        expect(Directory(rootPath).existsSync(), isFalse);
      },
    );

    test('rejects non-http(s) download URLs before touching disk', () async {
      final tempRoot = Directory.systemTemp.createTempSync(
        'modsync updater url ',
      );
      addTearDown(() {
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      });
      final rootPath = p.join(tempRoot.path, 'modsync_update');
      final service = WindowsUpdaterService(
        isWindows: true,
        updateRootPath: rootPath,
        executablePath: r'C:\Program Files\ModSync\modsync.exe',
        currentPid: 1,
      );

      await expectLater(
        service.prepareAndLaunch(
          downloadUrl: 'ftp://example.com/app.zip',
          onProgress: (_) {},
        ),
        throwsA(
          isA<WindowsUpdaterException>().having(
            (error) => error.message,
            'message',
            contains('download link is missing or not valid'),
          ),
        ),
      );
      expect(Directory(rootPath).existsSync(), isFalse);
    });
  });

  group('LanTunnelService exit cleanup', () {
    test(
      'stopAllActive stops a running pure-Dart tunnel and runs exit hooks',
      () async {
        final fakeClient = _FakePureDartBoreClient(localPort: 25565);
        final service = LanTunnelService(
          boreClientFactory:
              ({required int localPort, String? host, int? controlPort}) =>
                  fakeClient,
          foregroundServiceStart: (_) async => true,
          foregroundServiceStop: () async {},
        );
        expect(await service.start(port: 25565), 'bore.pub:34567');
        expect(LanTunnelService.hasActiveTunnels, isTrue);

        var hookCalls = 0;
        Future<void> hook() async {
          hookCalls++;
        }

        LanTunnelService.registerBeforeExitHook(hook);
        addTearDown(() => LanTunnelService.unregisterBeforeExitHook(hook));

        await LanTunnelService.stopAllActive();
        expect(fakeClient.stopCalls, greaterThanOrEqualTo(1));
        expect(LanTunnelService.hasActiveTunnels, isFalse);
        expect(service.isRunning, isFalse);
        expect(hookCalls, 1);
      },
    );
  });
}

class _FakePureDartBoreClient extends BoreClient {
  _FakePureDartBoreClient({required super.localPort});

  int stopCalls = 0;

  @override
  Future<String> start({
    void Function(String reason)? onUnexpectedDisconnect,
  }) async {
    return 'bore.pub:34567';
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }
}
