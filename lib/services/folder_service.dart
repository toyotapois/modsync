import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:saf/saf.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whether the app can currently use the saved mods folder.
enum FolderAccessStatus {
  /// No folder has been picked yet.
  notSet,

  /// The saved folder exists and read/write access is confirmed.
  accessible,

  /// A folder was saved earlier, but it can no longer be used (permission
  /// revoked, folder deleted or moved, removable storage removed, ...).
  permissionLost,
}

/// A `.jar` or `.jar.disabled` file inside the mods folder.
class ModFile {
  const ModFile({
    required this.id,
    required this.name,
    required this.sizeBytes,
  });

  /// SAF document URI on Android, absolute file path on Windows.
  final String id;

  /// File name as it appears in the folder, e.g. `example.jar.disabled`.
  final String name;

  /// Size in bytes, or `-1` when the storage provider does not report one.
  final int sizeBytes;

  /// Enabled mods end in `.jar`; disabled mods end in `.jar.disabled`.
  bool get isEnabled => isEnabledModName(name);
}

/// A failure whose technical details were already written to the debug log.
class FolderOperationException implements Exception {
  const FolderOperationException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Receives one log line at a time. [isError] is true for failures and denials.
typedef LogSink = void Function(String message, {bool isError});

// ---------------------------------------------------------------------------
// Pure helpers (also covered by unit tests)
// ---------------------------------------------------------------------------

const String _enabledSuffix = '.jar';
const String _disabledSuffix = '.jar.disabled';

/// True for `name.jar` and `name.jar.disabled` (case-insensitive suffix).
bool isModFileName(String name) {
  final lower = name.toLowerCase();
  return isEnabledModName(name) ||
      (lower.length > _disabledSuffix.length &&
          lower.endsWith(_disabledSuffix));
}

/// True when the file is currently enabled (`name.jar`).
bool isEnabledModName(String name) {
  final lower = name.toLowerCase();
  return lower.length > _enabledSuffix.length && lower.endsWith(_enabledSuffix);
}

/// `mod.jar` -> `mod.jar.disabled`
String disabledNameFor(String name) => '$name.disabled';

/// `mod.jar.disabled` -> `mod.jar` (unchanged when not disabled).
String enabledNameFor(String name) {
  if (!name.toLowerCase().endsWith(_disabledSuffix)) return name;
  return name.substring(0, name.length - '.disabled'.length);
}

/// Builds a tiny, valid (empty) ZIP archive, which is what a `.jar` file is.
///
/// A ZIP end-of-central-directory record with a comment is a complete archive;
/// the comment embeds the creation time so no two test files are identical.
Uint8List buildTestJarBytes(DateTime createdAt) {
  final comment = utf8.encode(
    'ModSync test mod created ${createdAt.toUtc().toIso8601String()} (UTC). '
    'Safe to delete.',
  );
  final builder = BytesBuilder(copy: false);
  final endOfCentralDirectory = ByteData(22);
  // Signature 0x06054b50, followed by zeroed disk numbers, entry counts,
  // central-directory size/offset, then the 2-byte comment length.
  endOfCentralDirectory.setUint32(0, 0x06054b50, Endian.little);
  endOfCentralDirectory.setUint16(20, comment.length, Endian.little);
  builder.add(endOfCentralDirectory.buffer.asUint8List());
  builder.add(comment);
  return builder.toBytes();
}

/// Human-readable, exact description of an error for the debug log.
String describeError(Object error) {
  if (error is SafException) {
    final uri = error.uri.isEmpty ? '' : ' [uri: ${error.uri}]';
    return '${error.runtimeType}: ${error.message}$uri';
  }
  if (error is PlatformException) {
    final details = error.details == null ? '' : ' | details: ${error.details}';
    return 'PlatformException(${error.code}): '
        '${error.message ?? 'no message'}$details';
  }
  if (error is FileSystemException) {
    final os = error.osError;
    return 'FileSystemException: ${error.message}'
        '${error.path == null ? '' : ' | path: ${error.path}'}'
        '${os == null ? '' : ' | OS error ${os.errorCode}: ${os.message}'}';
  }
  return error.toString();
}

/// Short, user-facing description of a folder failure. The full technical
/// details of the same failure are available through [describeError].
String folderErrorText(Object error) {
  if (error is FolderOperationException) return error.message;
  return describeError(error);
}

int _compareModFiles(ModFile a, ModFile b) {
  if (a.isEnabled != b.isEnabled) return a.isEnabled ? -1 : 1;
  return a.name.toLowerCase().compareTo(b.name.toLowerCase());
}

// ---------------------------------------------------------------------------
// Folder service
// ---------------------------------------------------------------------------

/// Platform-aware access to the mods folder.
///
/// * Android: Android Storage Access Framework (SAF) through the `saf` package.
///   The picked folder is addressed by its tree URI and the read/write grant is
///   persisted by the system, so no storage permission is ever requested.
/// * Windows: plain `dart:io` file system paths chosen with `file_selector`.
///
/// The chosen URI/path is stored with `shared_preferences` so it survives app
/// restarts. Every failure is written to [log] with its exact platform error
/// before being rethrown.
class FolderService {
  FolderService({SharedPreferencesAsync? preferences, Saf? saf, this.log})
    : _preferences = preferences,
      _saf = saf ?? Saf(),
      _fixedFolder = null;

  /// A service bound to one specific folder (a profile's `folderUriOrPath`)
  /// instead of the single folder saved in shared_preferences.
  ///
  /// Used for Phase 2 profiles: every operation targets [folder], and picking
  /// a new folder returns its location without touching shared_preferences or
  /// releasing grants that other profiles may still be using. Pass an empty
  /// string to pick a folder before a profile exists.
  FolderService.fixed(String folder, {Saf? saf, this.log})
    : _preferences = null,
      _saf = saf ?? Saf(),
      _fixedFolder = folder;

  /// Key under which the picked folder URI (Android) or path (Windows) is kept.
  static const String savedFolderKey = 'modsync.saved_folder';

  final SharedPreferencesAsync? _preferences;
  final Saf _saf;
  final String? _fixedFolder;

  late final SharedPreferencesAsync _defaultPreferences =
      SharedPreferencesAsync();

  SharedPreferencesAsync get _prefs => _preferences ?? _defaultPreferences;

  /// Optional sink for the on-screen debug log.
  LogSink? log;

  bool get isAndroid => Platform.isAndroid;
  bool get _isWindows => Platform.isWindows;

  /// Short name of the active backend, shown in the UI and log.
  String get platformLabel => isAndroid ? 'Android SAF' : 'Windows file system';

  void _info(String message) => log?.call(message, isError: false);
  void _error(String message) => log?.call(message, isError: true);

  void _ensureSupported() {
    if (!isAndroid && !_isWindows) {
      throw UnsupportedError(
        'ModSync Phase 1 supports Android and Windows only '
        '(current platform: ${Platform.operatingSystem}).',
      );
    }
  }

  // --- Saved folder ---------------------------------------------------------

  /// Reads the folder URI/path saved during an earlier session, if any.
  ///
  /// For a [FolderService.fixed] instance this is the bound folder.
  Future<String?> readSavedFolder() async {
    if (_fixedFolder != null) {
      return _fixedFolder.isEmpty ? null : _fixedFolder;
    }
    final value = await _prefs.getString(savedFolderKey);
    return (value == null || value.isEmpty) ? null : value;
  }

  Future<void> _saveFolder(String? location) async {
    // A fixed (profile-bound) service never writes to shared_preferences: the
    // profile itself owns the folder location.
    if (_fixedFolder != null) return;
    if (location == null) {
      await _prefs.remove(savedFolderKey);
    } else {
      await _prefs.setString(savedFolderKey, location);
    }
  }

  // --- Picking --------------------------------------------------------------

  /// Opens the native folder picker and saves the picked folder.
  ///
  /// Returns the saved URI (Android) or absolute path (Windows), or `null`
  /// when the user cancels.
  Future<String?> pickFolder() async {
    _ensureSupported();
    try {
      return isAndroid
          ? await _pickFolderAndroid()
          : await _pickFolderWindows();
    } catch (error) {
      _error('Pick folder failed: ${describeError(error)}');
      rethrow;
    }
  }

  Future<String?> _pickFolderAndroid() async {
    final previous = await readSavedFolder();
    String? initialUri;
    if (previous != null) {
      try {
        // Only hint the picker with a folder that is still reachable.
        if (await _saf.stat(previous) != null) initialUri = previous;
      } catch (_) {
        initialUri = null;
      }
    }

    _info('Opening the Android system folder picker (SAF)...');
    final dir = await _saf.pickDirectory(
      initialUri: initialUri,
      writePermission: true,
      persistablePermission: true,
    );
    if (dir == null) {
      _info('Folder picker cancelled.');
      return null;
    }

    await _saveFolder(dir.uri);
    _info('Picked folder "${dir.name}": ${dir.uri}');

    // The folder is saved; report grant problems without failing the pick.
    try {
      final grants = await _saf.persistedPermissions();
      final grant = _findGrant(grants, dir.uri);
      if (grant == null) {
        _error(
          'WARNING: Android did not persist a grant for ${dir.uri}. Access '
          'may be lost after restarting the app. If the folder is on '
          'removable storage, make sure it is mounted.',
        );
      } else if (!grant.write) {
        _error(
          'WARNING: Android persisted read-only access for ${grant.uri} '
          '(write=false). Rename, delete and add operations may be denied.',
        );
      } else {
        _info('Persisted read/write grant confirmed: ${grant.uri}');
      }
    } catch (error) {
      _error('Could not verify the persisted grant: ${describeError(error)}');
    }

    // Release the previous grant so stale folders do not pile up (Android
    // keeps at most 128 persisted URI permissions per app). Fixed
    // (profile-bound) services never release anything: the previous folder may
    // still be the mods folder of another profile.
    if (_fixedFolder == null && previous != null && previous != dir.uri) {
      try {
        await _saf.releasePersistedPermission(previous);
        _info('Released the previous folder grant: $previous');
      } catch (error) {
        _error('Could not release the previous grant: ${describeError(error)}');
      }
    }
    return dir.uri;
  }

  Future<String?> _pickFolderWindows() async {
    final previous = await readSavedFolder();
    final hasPrevious = previous != null && await Directory(previous).exists();
    _info('Opening the Windows folder picker...');
    final picked = await getDirectoryPath(
      initialDirectory: hasPrevious ? previous : null,
      confirmButtonText: 'Select Mods Folder',
    );
    if (picked == null) {
      _info('Folder picker cancelled.');
      return null;
    }
    final normalized = p.normalize(p.absolute(picked));
    await _saveFolder(normalized);
    _info('Picked folder: $normalized');
    return normalized;
  }

  // --- Access check ---------------------------------------------------------

  /// Checks whether the saved folder can be used right now and logs the result.
  ///
  /// [pickFolder] must have saved a folder first; otherwise [notSet] is
  /// returned.
  Future<FolderAccessStatus> checkAccess() async {
    _ensureSupported();
    final saved = await readSavedFolder();
    if (saved == null) {
      _info('No folder saved yet.');
      return FolderAccessStatus.notSet;
    }
    try {
      return isAndroid
          ? await _checkAccessAndroid(saved)
          : await _checkAccessWindows(saved);
    } catch (error) {
      _error('Access check failed for $saved: ${describeError(error)}');
      return FolderAccessStatus.permissionLost;
    }
  }

  Future<FolderAccessStatus> _checkAccessAndroid(String uri) async {
    // stat() queries the provider through the persisted tree grant. A revoked
    // grant surfaces as null or as SafPermissionException.
    final doc = await _saf.stat(uri);
    if (doc == null || !doc.isDir) {
      final grants = await _saf.persistedPermissions();
      final grantText = grants.isEmpty
          ? 'none'
          : grants
                .map((g) => '${g.uri} [read=${g.read}, write=${g.write}]')
                .join('; ');
      _error(
        'SAF access lost: stat("$uri") returned '
        '${doc == null ? 'null' : '"${doc.name}" (not a directory)'}. '
        'Persisted grants: $grantText. Re-pick the folder to restore access.',
      );
      return FolderAccessStatus.permissionLost;
    }

    final grants = await _saf.persistedPermissions();
    final grant = _findGrant(grants, uri);
    if (grant == null) {
      _error(
        'WARNING: "${doc.name}" is readable right now, but ModSync holds no '
        'persisted grant for it. Access will probably be lost after the app '
        'is fully restarted - re-pick the folder.',
      );
    } else if (!grant.write) {
      _error(
        '"${doc.name}" is reachable, but its persisted grant is read-only '
        '(write=false). Re-pick the folder and allow write access.',
      );
      return FolderAccessStatus.permissionLost;
    } else {
      _info(
        'Saved SAF folder is accessible: "${doc.name}" (${doc.uri}) with a '
        'persisted read/write grant.',
      );
    }
    return FolderAccessStatus.accessible;
  }

  Future<FolderAccessStatus> _checkAccessWindows(String path) async {
    final dir = Directory(path);
    if (!await dir.exists()) {
      _error('Saved folder no longer exists: $path');
      return FolderAccessStatus.permissionLost;
    }

    // Read probe: start a directory listing.
    try {
      await dir.list(followLinks: false).take(1).toList();
    } on FileSystemException catch (error) {
      _error('Windows denied READ access to $path: ${describeError(error)}');
      return FolderAccessStatus.permissionLost;
    }

    // Write probe: create and immediately remove a tiny probe file.
    final probe = File(p.join(path, '.modsync_write_test'));
    try {
      await probe.writeAsString('modsync write probe', flush: true);
      await probe.delete();
    } on FileSystemException catch (error) {
      _error('Windows denied WRITE access to $path: ${describeError(error)}');
      try {
        if (await probe.exists()) await probe.delete();
      } catch (_) {
        // Best effort cleanup only.
      }
      return FolderAccessStatus.permissionLost;
    }

    _info('Saved folder is accessible (read + write verified): $path');
    return FolderAccessStatus.accessible;
  }

  // --- Listing --------------------------------------------------------------

  /// Lists the `.jar` and `.jar.disabled` files in the saved folder.
  ///
  /// Enabled files come first, then disabled ones, each sorted by name.
  Future<List<ModFile>> listModFiles() async {
    _ensureSupported();
    final saved = await readSavedFolder();
    if (saved == null) {
      _info('Cannot list files: no folder saved yet.');
      return const <ModFile>[];
    }
    try {
      final files = isAndroid
          ? await _listAndroid(saved)
          : await _listWindows(saved);
      _info('Found ${files.length} mod file(s) in $saved.');
      return files;
    } catch (error) {
      _error('Listing "$saved" failed: ${describeError(error)}');
      rethrow;
    }
  }

  Future<List<ModFile>> _listAndroid(String dirUri) async {
    final children = await _saf.list(dirUri);
    final files = <ModFile>[
      for (final child in children)
        if (!child.isDir && isModFileName(child.name))
          ModFile(id: child.uri, name: child.name, sizeBytes: child.length),
    ];
    files.sort(_compareModFiles);
    return files;
  }

  Future<List<ModFile>> _listWindows(String dirPath) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) {
      throw FolderOperationException('Folder does not exist: $dirPath');
    }
    final files = <ModFile>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!isModFileName(name)) continue;
      var size = -1;
      try {
        size = await entity.length();
      } catch (error) {
        _error(
          'Could not read the size of ${entity.path}: ${describeError(error)}',
        );
      }
      files.add(ModFile(id: entity.path, name: name, sizeBytes: size));
    }
    files.sort(_compareModFiles);
    return files;
  }

  // --- Rename (enable / disable) ---------------------------------------------

  /// Renames `name.jar` to `name.jar.disabled` or back. Returns the new name.
  Future<String> toggleEnabled(ModFile file) async {
    _ensureSupported();
    final newName = file.isEnabled
        ? disabledNameFor(file.name)
        : enabledNameFor(file.name);
    try {
      if (isAndroid) {
        final renamed = await _saf.rename(file.id, newName);
        _info('Renamed via SAF: "${file.name}" -> "${renamed.name}"');
        return renamed.name;
      }

      final source = File(file.id);
      if (!await source.exists()) {
        throw FolderOperationException('File no longer exists: ${file.id}');
      }
      final target = File(p.join(p.dirname(file.id), newName));
      if (await target.exists()) {
        throw FolderOperationException(
          'Cannot rename "${file.name}" to "$newName": that name already '
          'exists in the folder.',
        );
      }
      final renamed = await source.rename(target.path);
      final resultName = p.basename(renamed.path);
      _info('Renamed: "${file.name}" -> "$resultName"');
      return resultName;
    } catch (error) {
      _error(
        'Rename failed ("${file.name}" -> "$newName"): ${describeError(error)}',
      );
      rethrow;
    }
  }

  // --- Delete ---------------------------------------------------------------

  /// Permanently deletes a mod file from the folder.
  Future<void> deleteFile(ModFile file) async {
    _ensureSupported();
    try {
      if (isAndroid) {
        await _saf.delete(file.id);
        _info('Deleted via SAF: "${file.name}"');
        return;
      }
      final target = File(file.id);
      if (!await target.exists()) {
        throw FolderOperationException('File no longer exists: ${file.id}');
      }
      await target.delete();
      _info('Deleted: ${file.id}');
    } catch (error) {
      _error('Delete failed ("${file.name}"): ${describeError(error)}');
      rethrow;
    }
  }

  // --- Add ------------------------------------------------------------------

  /// Writes a tiny dummy `test_mod_<timestamp>.jar` into the folder, proving
  /// that the app can create files there. Returns the created file's name.
  Future<String> addTestJar() async {
    _ensureSupported();
    final saved = await readSavedFolder();
    if (saved == null) {
      _error('Add test .jar failed: no mods folder selected.');
      throw const FolderOperationException('Pick a mods folder first.');
    }
    final now = DateTime.now();
    final name = 'test_mod_${now.millisecondsSinceEpoch}.jar';
    final bytes = buildTestJarBytes(now);
    try {
      if (isAndroid) {
        final doc = await _saf.writeFileBytes(
          saved,
          name,
          'application/java-archive',
          bytes,
        );
        _info(
          'Created via SAF: "${doc.name}" (${bytes.length} bytes) at ${doc.uri}',
        );
        return doc.name;
      }
      final target = File(p.join(saved, name));
      await target.writeAsBytes(bytes, flush: true);
      _info('Created: ${target.path} (${bytes.length} bytes)');
      return name;
    } catch (error) {
      _error('Writing "$name" failed: ${describeError(error)}');
      rethrow;
    }
  }

  /// Writes [bytes] as [fileName] into the folder (SAF on Android, file on
  /// Windows). Used when installing a mod downloaded from Supabase Storage.
  ///
  /// Never overwrites: if a file with the same name exists, the storage
  /// provider (Android) or this method (Windows) keeps both and adds a suffix.
  /// Returns the name the file was saved under.
  Future<String> saveBytes(
    String fileName,
    Uint8List bytes, {
    String mimeType = 'application/java-archive',
  }) async {
    _ensureSupported();
    final saved = await readSavedFolder();
    if (saved == null) {
      _error('Saving "$fileName" failed: no mods folder selected.');
      throw const FolderOperationException('Pick a mods folder first.');
    }
    final safeName = p.basename(fileName.replaceAll('\\', '/'));
    if (!isModFileName(safeName)) {
      throw FolderOperationException('"$safeName" is not a .jar file.');
    }
    try {
      if (isAndroid) {
        // writeFileBytes with overwrite=false never replaces an existing file:
        // SAF creates an auto-renamed copy such as "name (1).jar".
        final doc = await _saf.writeFileBytes(saved, safeName, mimeType, bytes);
        _info(
          'Saved via SAF: "${doc.name}" (${bytes.length} bytes) at ${doc.uri}',
        );
        return doc.name;
      }
      final destName = await _uniqueFileName(Directory(saved), safeName);
      final target = File(p.join(saved, destName));
      await target.writeAsBytes(bytes, flush: true);
      _info('Saved: ${target.path} (${bytes.length} bytes)');
      return destName;
    } catch (error) {
      _error('Saving "$safeName" failed: ${describeError(error)}');
      rethrow;
    }
  }

  /// Lets the user pick a `.jar` file and copies it into the mods folder.
  ///
  /// Returns the copied file's name, or `null` when the user cancels.
  Future<String?> importJarFile() async {
    _ensureSupported();
    final saved = await readSavedFolder();
    if (saved == null) {
      _error('Import failed: no mods folder selected.');
      throw const FolderOperationException('Pick a mods folder first.');
    }
    try {
      if (isAndroid) {
        // "*/*" because many providers report .jar files with differing MIME
        // types; the extension is validated below.
        final picked = await _saf.pickFile(mimeTypes: const ['*/*']);
        if (picked == null) {
          _info('Import cancelled.');
          return null;
        }
        if (picked.isDir || !picked.name.toLowerCase().endsWith('.jar')) {
          throw FolderOperationException(
            '"${picked.name}" is not a .jar file. Only .jar files can be '
            'imported.',
          );
        }
        _info('Importing "${picked.name}" (${picked.length} bytes) via SAF...');
        final copied = await _saf.copyTo(picked.uri, saved);
        _info(
          'Copied via SAF: "${picked.name}" -> "${copied.name}" '
          '(${copied.length} bytes) in $saved',
        );
        return copied.name;
      }

      final source = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(label: 'Java mod (.jar)', extensions: ['jar']),
        ],
        confirmButtonText: 'Import .jar',
      );
      if (source == null) {
        _info('Import cancelled.');
        return null;
      }
      return await importLocalJar(source.path);
    } catch (error) {
      _error('Import failed: ${describeError(error)}');
      rethrow;
    }
  }

  /// Copies a local `.jar` file into the saved folder (Windows backend).
  ///
  /// Name clashes are resolved by appending ` (1)`, ` (2)`, ... before the
  /// `.jar` extension. Returns the name of the copied file.
  Future<String> importLocalJar(String sourcePath) async {
    _ensureSupported();
    final saved = await readSavedFolder();
    if (saved == null) {
      _error('Import failed: no mods folder selected.');
      throw const FolderOperationException('Pick a mods folder first.');
    }
    try {
      final source = File(sourcePath);
      final sourceName = p.basename(sourcePath);
      if (!sourceName.toLowerCase().endsWith('.jar')) {
        throw FolderOperationException('"$sourceName" is not a .jar file.');
      }
      if (!await source.exists()) {
        throw FolderOperationException('Source file not found: $sourcePath');
      }
      final destName = await _uniqueFileName(Directory(saved), sourceName);
      final dest = File(p.join(saved, destName));
      await source.copy(dest.path);
      final size = await dest.length();
      _info(
        'Copied: $sourcePath -> ${dest.path} ($size bytes, saved as "$destName")',
      );
      return destName;
    } catch (error) {
      _error('Copying "$sourcePath" failed: ${describeError(error)}');
      rethrow;
    }
  }

  // --- Internal helpers -----------------------------------------------------

  /// Finds the persisted grant that covers [uri].
  ///
  /// `pickDirectory` returns the normalized `tree/<id>/document/<id>` URI,
  /// while Android persists the bare `tree/<id>` grant, so a prefix match on a
  /// path-segment boundary is required.
  SafPersistedPermission? _findGrant(
    List<SafPersistedPermission> grants,
    String uri,
  ) {
    final decoded = Uri.decodeFull(uri);
    for (final grant in grants) {
      if (_grantCovers(grant.uri, uri) ||
          _grantCovers(Uri.decodeFull(grant.uri), decoded)) {
        return grant;
      }
    }
    return null;
  }

  bool _grantCovers(String grantUri, String uri) {
    if (grantUri == uri) return true;
    return uri.startsWith('$grantUri/');
  }

  Future<String> _uniqueFileName(Directory dir, String name) async {
    if (!await File(p.join(dir.path, name)).exists()) return name;
    final ext = p.extension(name);
    final base = name.substring(0, name.length - ext.length);
    for (var i = 1; i < 1000; i++) {
      final candidate = '$base ($i)$ext';
      if (!await File(p.join(dir.path, candidate)).exists()) return candidate;
    }
    return '$base (${DateTime.now().millisecondsSinceEpoch})$ext';
  }
}
