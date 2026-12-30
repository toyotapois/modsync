/// Update checking helpers: semantic-version comparison, ABI-aware download
/// URL selection and `app_config` parsing. Pure Dart so they are easy to test.
library;

/// `app_config` keys read by the update checker.
const List<String> updateConfigKeys = <String>[
  'latest_version',
  'update_notes',
  'update_url_android_arm64',
  'update_url_android_armv7',
  'update_url_windows',
];

const String _arm64Abi = 'arm64-v8a';
const String _armv7Abi = 'armeabi-v7a';

/// Parses a version such as `v1.10.0`, `1.0.0+1` or ` 2.3 ` into integer
/// segments. Returns `null` for malformed input (empty, letters, `-beta`, ...).
List<int>? parseAppVersion(String raw) {
  var value = raw.trim();
  if (value.isEmpty) return null;
  if (value.startsWith('v') || value.startsWith('V')) {
    value = value.substring(1).trim();
  }
  final buildIndex = value.indexOf('+');
  if (buildIndex >= 0) {
    final build = value.substring(buildIndex + 1);
    // Build metadata is ignored for ordering, but it must be present and
    // well-formed (no second `+`, no spaces).
    if (build.isEmpty || build.contains('+') || build.contains(' ')) {
      return null;
    }
    value = value.substring(0, buildIndex).trim();
  }
  if (value.isEmpty) return null;

  final segments = <int>[];
  for (final part in value.split('.')) {
    if (part.isEmpty || !RegExp(r'^\d+$').hasMatch(part)) return null;
    final parsed = int.tryParse(part);
    if (parsed == null) return null;
    segments.add(parsed);
  }
  return segments;
}

/// Compares two versions numerically, segment by segment.
///
/// Missing trailing segments count as zero (`1.2 == 1.2.0`). Returns a
/// negative value when [a] is older, zero when equal, positive when newer,
/// or `null` when either version is malformed.
int? compareAppVersions(String a, String b) {
  final left = parseAppVersion(a);
  final right = parseAppVersion(b);
  if (left == null || right == null) return null;
  final length = left.length > right.length ? left.length : right.length;
  for (var i = 0; i < length; i++) {
    final l = i < left.length ? left[i] : 0;
    final r = i < right.length ? right[i] : 0;
    if (l != r) return l.compareTo(r);
  }
  return 0;
}

/// True when [latest] is a valid version strictly newer than [current].
bool isNewerVersion(String latest, String current) {
  final result = compareAppVersions(latest, current);
  return result != null && result > 0;
}

/// `v1.2.3+4` / `1.2.3` -> `1.2.3` for display in the banner/dialog.
String displayVersion(String raw) {
  var value = raw.trim();
  if (value.startsWith('v') || value.startsWith('V')) {
    value = value.substring(1).trim();
  }
  final buildIndex = value.indexOf('+');
  if (buildIndex >= 0) value = value.substring(0, buildIndex).trim();
  return value;
}

/// Valid non-empty `http`/`https` URL with a host.
bool isValidUpdateUrl(String? raw) {
  final value = raw?.trim() ?? '';
  if (value.isEmpty) return false;
  final uri = Uri.tryParse(value);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
  return (uri.scheme == 'http' || uri.scheme == 'https') &&
      !value.contains(' ');
}

/// Android download URL selection.
///
/// Priority: `arm64-v8a` -> arm64 APK, then `armeabi-v7a` -> armv7 APK;
/// unknown ABIs (for example x86 emulators) fall back to the arm64 APK.
String? selectAndroidUpdateUrl({
  required Iterable<String> supportedAbis,
  required String? arm64Url,
  required String? armv7Url,
}) {
  final abis = supportedAbis
      .map((abi) => abi.trim().toLowerCase())
      .where((abi) => abi.isNotEmpty)
      .toSet();
  if (abis.contains(_arm64Abi)) return arm64Url;
  if (abis.contains(_armv7Abi)) return armv7Url;
  return arm64Url;
}

/// Runtime facts about the installed app needed to pick an update.
class AppRuntimeInfo {
  const AppRuntimeInfo({
    required this.version,
    this.isAndroid = false,
    this.isWindows = false,
    this.supportedAbis = const <String>[],
  });

  final String version;
  final bool isAndroid;
  final bool isWindows;
  final List<String> supportedAbis;
}

/// A newer version with a verified HTTP(S) download URL.
class AppUpdate {
  const AppUpdate({
    required this.latestVersion,
    required this.notes,
    required this.downloadUrl,
  });

  /// Normalized version without a leading `v` or `+build`, e.g. `1.2.0`.
  final String latestVersion;
  final String notes;
  final String downloadUrl;

  String get bannerText => 'Update Available: v$latestVersion';
}

/// Builds an [AppUpdate] from `app_config` rows + the installed app info.
///
/// Returns `null` when there is no newer version, the platform is unsupported,
/// the version is malformed, or the matched download URL is missing/invalid.
AppUpdate? resolveAppUpdate({
  required Map<String, String> config,
  required AppRuntimeInfo runtime,
}) {
  final latest = config['latest_version']?.trim() ?? '';
  if (latest.isEmpty || !isNewerVersion(latest, runtime.version)) return null;

  String? rawUrl;
  if (runtime.isWindows) {
    rawUrl = config['update_url_windows'];
  } else if (runtime.isAndroid) {
    rawUrl = selectAndroidUpdateUrl(
      supportedAbis: runtime.supportedAbis,
      arm64Url: config['update_url_android_arm64'],
      armv7Url: config['update_url_android_armv7'],
    );
  } else {
    return null;
  }

  if (!isValidUpdateUrl(rawUrl)) return null;
  return AppUpdate(
    latestVersion: displayVersion(latest),
    notes: config['update_notes']?.trim() ?? '',
    downloadUrl: rawUrl!.trim(),
  );
}
