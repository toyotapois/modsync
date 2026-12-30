import 'dart:convert';

/// A local ModSync profile: one mod loader + Minecraft version + mods folder.
///
/// Profiles live only on the device (shared_preferences JSON list); they are
/// not synced to Supabase.
class ModProfile {
  const ModProfile({
    required this.id,
    required this.name,
    required this.loader,
    required this.mcVersion,
    required this.folderUriOrPath,
  });

  /// Supported mod loaders, in the order shown in pickers.
  static const List<String> loaders = <String>[
    'Forge',
    'Fabric',
    'NeoForge',
    'Quilt',
  ];

  /// Common Minecraft versions offered as quick picks. Any version text works.
  static const List<String> commonMcVersions = <String>[
    '1.12.2',
    '1.16.4',
    '1.20.1',
  ];

  final String id;
  final String name;
  final String loader;
  final String mcVersion;

  /// Android SAF tree URI or Windows absolute folder path.
  final String folderUriOrPath;

  ModProfile copyWith({
    String? name,
    String? loader,
    String? mcVersion,
    String? folderUriOrPath,
  }) {
    return ModProfile(
      id: id,
      name: name ?? this.name,
      loader: loader ?? this.loader,
      mcVersion: mcVersion ?? this.mcVersion,
      folderUriOrPath: folderUriOrPath ?? this.folderUriOrPath,
    );
  }

  /// Whether this profile matches a transfer's loader + MC version.
  bool matches(String loader, String mcVersion) {
    return this.loader.trim().toLowerCase() == loader.trim().toLowerCase() &&
        this.mcVersion.trim().toLowerCase() == mcVersion.trim().toLowerCase();
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'loader': loader,
    'mcVersion': mcVersion,
    'folderUriOrPath': folderUriOrPath,
  };

  /// Parses one stored entry. Returns `null` for malformed entries so a single
  /// bad record never breaks the whole list.
  static ModProfile? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final id = map['id'];
    final name = map['name'];
    final loader = map['loader'];
    final mcVersion = map['mcVersion'];
    final folder = map['folderUriOrPath'];
    if (id is! String ||
        name is! String ||
        loader is! String ||
        mcVersion is! String ||
        folder is! String) {
      return null;
    }
    if (id.isEmpty || name.isEmpty) return null;
    String? canonicalLoader;
    for (final candidate in loaders) {
      if (candidate.toLowerCase() == loader.trim().toLowerCase()) {
        canonicalLoader = candidate;
        break;
      }
    }
    if (canonicalLoader == null) return null;
    return ModProfile(
      id: id,
      name: name,
      loader: canonicalLoader,
      mcVersion: mcVersion,
      folderUriOrPath: folder,
    );
  }

  @override
  String toString() =>
      'ModProfile($name, $loader $mcVersion, $folderUriOrPath)';
}

/// Decodes the JSON list stored in shared_preferences. Never throws.
List<ModProfile> decodeProfiles(String? raw) {
  if (raw == null || raw.trim().isEmpty) return <ModProfile>[];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return <ModProfile>[];
    final result = <ModProfile>[];
    final seenIds = <String>{};
    for (final entry in decoded) {
      final profile = ModProfile.fromJson(entry);
      if (profile != null && seenIds.add(profile.id)) result.add(profile);
    }
    return result;
  } catch (_) {
    return <ModProfile>[];
  }
}

/// Encodes profiles for shared_preferences.
String encodeProfiles(List<ModProfile> profiles) =>
    jsonEncode(<Map<String, dynamic>>[for (final p in profiles) p.toJson()]);
