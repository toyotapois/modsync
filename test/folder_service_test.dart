import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:modsync/services/folder_service.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('mod file name helpers', () {
    test('recognises .jar and .jar.disabled names, case-insensitively', () {
      expect(isModFileName('example.jar'), isTrue);
      expect(isModFileName('example.JAR'), isTrue);
      expect(isModFileName('example.jar.disabled'), isTrue);
      expect(isModFileName('example.JAR.DISABLED'), isTrue);

      expect(isModFileName('example.txt'), isFalse);
      expect(isModFileName('example.jar.bak'), isFalse);
      expect(isModFileName('example.jar.old'), isFalse);
      expect(isModFileName('.jar'), isFalse);
      expect(isModFileName('.jar.disabled'), isFalse);
      expect(isModFileName(''), isFalse);
    });

    test('enabled state follows the suffix', () {
      expect(isEnabledModName('example.jar'), isTrue);
      expect(isEnabledModName('example.jar.disabled'), isFalse);
    });

    test('toggle names rename .jar <-> .jar.disabled', () {
      expect(disabledNameFor('example.jar'), 'example.jar.disabled');
      expect(enabledNameFor('example.jar.disabled'), 'example.jar');
      expect(enabledNameFor('example.JAR.DISABLED'), 'example.JAR');
      expect(enabledNameFor('example.jar'), 'example.jar');
    });
  });

  group('buildTestJarBytes', () {
    test('produces a valid empty ZIP archive with a unique comment', () {
      final first = buildTestJarBytes(DateTime.utc(2026, 1, 2, 3, 4, 5));
      final second = buildTestJarBytes(DateTime.utc(2026, 1, 2, 3, 4, 6));

      // Local file header / EOCD signature "PK\x05\x06" at offset 0 means an
      // empty archive, which every ZIP/JAR reader accepts.
      expect(first.sublist(0, 4), [0x50, 0x4b, 0x05, 0x06]);
      expect(first.length, greaterThan(22));
      // Comment length is stored little-endian at offset 20.
      expect(first[20] | (first[21] << 8), first.length - 22);
      expect(first, isNot(equals(second)));
    });
  });

  group('describeError', () {
    test('includes OS error details for file system failures', () {
      const error = FileSystemException(
        'Cannot open file',
        r'C:\mods\a.jar',
        OSError('Access is denied.', 5),
      );
      final text = describeError(error);
      expect(text, contains('Cannot open file'));
      expect(text, contains(r'C:\mods\a.jar'));
      expect(text, contains('Access is denied.'));
      expect(text, contains('5'));
    });
  });

  group('Windows file system backend', () {
    late Directory tempDir;
    late SharedPreferencesAsync prefs;
    late FolderService service;
    late List<String> logLines;

    setUp(() async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      prefs = SharedPreferencesAsync();
      tempDir = await Directory.systemTemp.createTemp('modsync_test_');
      logLines = <String>[];
      service = FolderService(
        preferences: prefs,
        log: (message, {isError = false}) {
          logLines.add('${isError ? 'E' : 'I'}: $message');
        },
      );
    });

    tearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    Future<void> saveTempFolder() =>
        prefs.setString(FolderService.savedFolderKey, tempDir.path);

    test('reports notSet when no folder has been saved', () async {
      expect(await service.readSavedFolder(), isNull);
      expect(await service.checkAccess(), FolderAccessStatus.notSet);
      expect(await service.listModFiles(), isEmpty);
    });

    test('reports accessible for a saved writable folder without leaving a '
        'probe file behind', () async {
      await saveTempFolder();

      expect(await service.checkAccess(), FolderAccessStatus.accessible);
      expect(tempDir.listSync(), isEmpty);
      expect(logLines.last, startsWith('I:'));
    });

    test(
      'reports permissionLost when the saved folder no longer exists',
      () async {
        await prefs.setString(
          FolderService.savedFolderKey,
          p.join(tempDir.path, 'missing_folder'),
        );

        expect(await service.checkAccess(), FolderAccessStatus.permissionLost);
        expect(logLines.last, startsWith('E:'));
      },
    );

    test(
      'addTestJar writes a dummy .jar that is listed with its size',
      () async {
        await saveTempFolder();

        final name = await service.addTestJar();
        expect(name, matches(RegExp(r'^test_mod_\d+\.jar$')));

        final files = await service.listModFiles();
        expect(files, hasLength(1));
        expect(files.single.name, name);
        expect(files.single.isEnabled, isTrue);
        expect(files.single.sizeBytes, greaterThan(22));
        expect(files.single.id, p.join(tempDir.path, name));

        final bytes = await File(files.single.id).readAsBytes();
        expect(bytes.sublist(0, 4), [0x50, 0x4b, 0x05, 0x06]);
      },
    );

    test(
      'listModFiles lists only .jar/.jar.disabled files, enabled first',
      () async {
        await File(
          p.join(tempDir.path, 'zeta.jar'),
        ).writeAsBytes(List<int>.filled(2048, 1));
        await File(
          p.join(tempDir.path, 'alpha.jar'),
        ).writeAsBytes(List<int>.filled(100, 2));
        await File(
          p.join(tempDir.path, 'alpha.jar.disabled'),
        ).writeAsBytes(List<int>.filled(512, 3));
        await File(p.join(tempDir.path, 'readme.txt')).writeAsString('ignore');
        await File(p.join(tempDir.path, 'mod.jar.bak')).writeAsString('ignore');
        await Directory(p.join(tempDir.path, 'folder.jar')).create();
        await saveTempFolder();

        final files = await service.listModFiles();
        expect(files.map((file) => file.name).toList(), [
          'alpha.jar',
          'zeta.jar',
          'alpha.jar.disabled',
        ]);
        expect(files[0].isEnabled, isTrue);
        expect(files[1].isEnabled, isTrue);
        expect(files[2].isEnabled, isFalse);
        expect(files[0].sizeBytes, 100);
        expect(files[1].sizeBytes, 2048);
        expect(files[2].sizeBytes, 512);
      },
    );

    test('toggleEnabled renames .jar <-> .jar.disabled on disk', () async {
      await File(p.join(tempDir.path, 'cool_mod.jar')).writeAsBytes([1, 2, 3]);
      await saveTempFolder();

      final mod = (await service.listModFiles()).single;
      expect(mod.isEnabled, isTrue);

      final disabledName = await service.toggleEnabled(mod);
      expect(disabledName, 'cool_mod.jar.disabled');
      expect(
        await File(p.join(tempDir.path, 'cool_mod.jar')).exists(),
        isFalse,
      );
      expect(
        await File(p.join(tempDir.path, 'cool_mod.jar.disabled')).exists(),
        isTrue,
      );

      final disabled = (await service.listModFiles()).single;
      expect(disabled.isEnabled, isFalse);
      expect(disabled.name, 'cool_mod.jar.disabled');

      final enabledName = await service.toggleEnabled(disabled);
      expect(enabledName, 'cool_mod.jar');
      expect(await File(p.join(tempDir.path, 'cool_mod.jar')).exists(), isTrue);
      expect(
        await File(p.join(tempDir.path, 'cool_mod.jar.disabled')).exists(),
        isFalse,
      );
    });

    test('toggleEnabled refuses to overwrite an existing file', () async {
      await File(p.join(tempDir.path, 'mod.jar')).writeAsBytes([1]);
      await File(p.join(tempDir.path, 'mod.jar.disabled')).writeAsBytes([2]);
      await saveTempFolder();

      final mod = (await service.listModFiles()).firstWhere(
        (file) => file.name == 'mod.jar',
      );
      await expectLater(
        service.toggleEnabled(mod),
        throwsA(isA<FolderOperationException>()),
      );
      expect(logLines.last, startsWith('E:'));
      // Both files are untouched.
      expect(
        await File(p.join(tempDir.path, 'mod.jar.disabled')).readAsBytes(),
        [2],
      );
    });

    test('deleteFile removes the file from disk', () async {
      await File(p.join(tempDir.path, 'remove_me.jar')).writeAsBytes([1, 2]);
      await saveTempFolder();

      final mod = (await service.listModFiles()).single;
      await service.deleteFile(mod);

      expect(await File(mod.id).exists(), isFalse);
      expect(logLines, contains('I: Deleted: ${mod.id}'));
      expect(await service.listModFiles(), isEmpty);
    });

    test('deleteFile reports a missing file without crashing', () async {
      final ghost = ModFile(
        id: p.join(tempDir.path, 'ghost.jar'),
        name: 'ghost.jar',
        sizeBytes: 10,
      );
      await saveTempFolder();

      await expectLater(
        service.deleteFile(ghost),
        throwsA(isA<FolderOperationException>()),
      );
      expect(logLines.last, startsWith('E:'));
    });

    test('importLocalJar copies a .jar and resolves name clashes', () async {
      await saveTempFolder();
      final sourceDir = await Directory.systemTemp.createTemp('modsync_src_');
      addTearDown(() async {
        if (await sourceDir.exists()) await sourceDir.delete(recursive: true);
      });
      final source = File(p.join(sourceDir.path, 'picked.jar'));
      await source.writeAsBytes(List<int>.filled(3000, 7));

      expect(await service.importLocalJar(source.path), 'picked.jar');
      expect(await service.importLocalJar(source.path), 'picked (1).jar');

      final files = await service.listModFiles();
      expect(files.map((file) => file.name).toSet(), {
        'picked.jar',
        'picked (1).jar',
      });
      final copy = File(p.join(tempDir.path, 'picked.jar'));
      expect(await copy.length(), 3000);
      expect(await copy.readAsBytes(), await source.readAsBytes());
    });

    test('importLocalJar rejects files that are not .jar', () async {
      await saveTempFolder();
      final source = File(p.join(tempDir.path, 'notes.txt'));
      await source.writeAsString('not a mod');

      await expectLater(
        service.importLocalJar(source.path),
        throwsA(isA<FolderOperationException>()),
      );
      expect(logLines.last, startsWith('E:'));
    });

    test('addTestJar fails cleanly when no folder is saved', () async {
      await expectLater(
        service.addTestJar(),
        throwsA(isA<FolderOperationException>()),
      );
      expect(logLines.last, startsWith('E:'));
    });
  });
}
