/// Pure helpers for LAN address parsing, validation and required-mod
/// sanitization/comparison.
library;

import '../services/folder_service.dart';
import 'optional_mods_helper.dart';

/// Maximum length of the optional LAN session note.
const int lanNoteMaxLength = 80;

/// Maximum length of the optional `mc_version` / `loader` session metadata.
const int lanMetaMaxLength = 32;

/// Maximum number of required mods stored on a LAN session.
const int lanRequiredModsMaxCount = 200;

/// Maximum length of one sanitized required-mod file name.
const int lanRequiredModsMaxNameLength = 120;

final RegExp _ansiEscape = RegExp(
  // CSI sequences (colors, cursor movement...), OSC sequences and simple
  // two-character escapes.
  r'\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07]*(?:\x07|\x1B\\)|[@-Z\\-_])',
);
final RegExp _boreAddressPattern = RegExp(
  r'(?<![0-9A-Za-z./:-])bore\.pub:([0-9]{1,5})(?![0-9A-Za-z])',
  caseSensitive: false,
);
final RegExp _digitsOnly = RegExp(r'^[0-9]+$');
final RegExp _whitespace = RegExp(r'\s');
final RegExp _ipv4Like = RegExp(r'^[0-9.]+$');
final RegExp _domainLabel = RegExp(
  r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$',
);
final RegExp _ipv6Chars = RegExp(r'^[0-9A-Fa-f:.]+$');

/// Removes ANSI escape/color codes from [input].
String stripAnsiCodes(String input) => input.replaceAll(_ansiEscape, '');

/// Extracts the public `bore.pub:<port>` address printed by `bore`, or
/// returns `null` when the line does not contain a valid address.
///
/// Case-insensitive, strips ANSI color codes, accepts the address on stdout or
/// stderr and ignores ports outside 1..65535.
String? parseBoreAddress(String line) {
  final clean = stripAnsiCodes(line);
  for (final match in _boreAddressPattern.allMatches(clean)) {
    final port = int.tryParse(match.group(1)!);
    if (port == null || port < 1 || port > 65535) continue;
    return 'bore.pub:$port';
  }
  return null;
}

/// Returns a user-facing error message when [raw] is not an integer port in
/// 1..65535, or `null` when it is valid.
String? validateLanPort(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return 'Enter the Minecraft LAN port.';
  if (!_digitsOnly.hasMatch(text)) return 'The port must be a whole number.';
  final port = int.tryParse(text);
  if (port == null || port < 1 || port > 65535) {
    return 'The port must be between 1 and 65535.';
  }
  return null;
}

/// Returns a user-facing error message when [raw] is not a clean `host:port`
/// address (domain, IPv4 or bracketed IPv6 plus a port 1..65535), or `null`
/// when it is valid.
///
/// Leading/trailing whitespace is trimmed; empty input, internal spaces,
/// newlines and other whitespace are rejected.
String? validateManualLanAddress(String raw) {
  if (raw.contains('\n') || raw.contains('\r')) {
    return 'The address must not contain spaces or line breaks.';
  }
  final text = raw.trim();
  if (text.isEmpty) return 'Enter the public address (host:port).';
  if (_whitespace.hasMatch(text)) {
    return 'The address must not contain spaces or line breaks.';
  }

  String host;
  String portPart;
  var isIpv6 = false;
  if (text.startsWith('[')) {
    // Bracketed IPv6: [2001:db8::1]:25565
    isIpv6 = true;
    final end = text.indexOf(']');
    if (end <= 1) return 'Enter a valid address, e.g. host:port.';
    if (end + 1 >= text.length || text[end + 1] != ':') {
      return 'Enter a valid address, e.g. host:port.';
    }
    host = text.substring(1, end);
    portPart = text.substring(end + 2);
    if (!host.contains(':') || !_ipv6Chars.hasMatch(host)) {
      return 'Enter a valid IPv6 address, e.g. [2001:db8::1]:25565.';
    }
    final groups = host.split(':');
    final doubleColons = '::'.allMatches(host).length;
    if (host.contains(':::')) {
      return 'Enter a valid IPv6 address, e.g. [2001:db8::1]:25565.';
    }
    final validGroups = groups.every(
      (group) => group.isEmpty || RegExp(r'^[0-9A-Fa-f]{1,4}$').hasMatch(group),
    );
    if (!validGroups || doubleColons > 1 || groups.length < 3) {
      return 'Enter a valid IPv6 address, e.g. [2001:db8::1]:25565.';
    }
  } else {
    final colon = text.lastIndexOf(':');
    if (colon <= 0 || colon == text.length - 1) {
      return 'Enter an address with a port, e.g. play.example.net:25565.';
    }
    host = text.substring(0, colon);
    portPart = text.substring(colon + 1);
    if (host.contains(':')) {
      return 'Put IPv6 addresses in brackets, e.g. [2001:db8::1]:25565.';
    }
  }

  if (!_digitsOnly.hasMatch(portPart)) {
    return 'The port must be a whole number between 1 and 65535.';
  }
  final port = int.tryParse(portPart);
  if (port == null || port < 1 || port > 65535) {
    return 'The port must be between 1 and 65535.';
  }
  if (isIpv6) return null;

  if (_ipv4Like.hasMatch(host)) {
    final octets = host.split('.');
    final validIpv4 =
        octets.length == 4 &&
        octets.every((octet) {
          if (octet.isEmpty || octet.length > 3) return false;
          final value = int.tryParse(octet);
          return value != null && value >= 0 && value <= 255;
        });
    if (!validIpv4) {
      return 'Enter a valid IP address or domain name.';
    }
    return null;
  }

  if (host.isEmpty || host.length > 253) {
    return 'Enter a valid IP address or domain name.';
  }
  if (host.startsWith('.') || host.endsWith('.') || host.contains('..')) {
    return 'Enter a valid IP address or domain name.';
  }
  final labels = host.split('.');
  if (!labels.every(_domainLabel.hasMatch)) {
    return 'Enter a valid IP address or domain name.';
  }
  return null;
}

/// Trims [raw] and returns `null` for an empty note, otherwise the note text.
String? normalizeLanNote(String? raw) {
  final text = raw?.trim();
  if (text == null || text.isEmpty) return null;
  return text;
}

/// Normalizes optional session metadata (`mc_version` / `loader`): trims,
/// returns `null` when blank and caps the value at [lanMetaMaxLength] chars.
String? normalizeLanMeta(String? raw) {
  final text = raw?.trim();
  if (text == null || text.isEmpty) return null;
  if (text.length <= lanMetaMaxLength) return text;
  return text.substring(0, lanMetaMaxLength).trim();
}

/// Sanitizes required-mod file names:
/// - keeps only the basename (strips `/` and `\` paths),
/// - trims whitespace and ignores empty entries,
/// - strips a trailing `.disabled`,
/// - truncates names to [lanRequiredModsMaxNameLength] characters,
/// - deduplicates case-insensitively (first spelling wins),
/// - caps the result at [lanRequiredModsMaxCount] entries.
List<String> sanitizeRequiredMods(Iterable<String> rawMods) {
  final result = <String>[];
  final seen = <String>{};
  for (final raw in rawMods) {
    var name = raw.replaceAll('\\', '/');
    final slash = name.lastIndexOf('/');
    if (slash >= 0) name = name.substring(slash + 1);
    name = name.trim();
    if (name.toLowerCase().endsWith('.disabled')) {
      name = name.substring(0, name.length - '.disabled'.length).trim();
    }
    if (name.isEmpty) continue;
    if (name.length > lanRequiredModsMaxNameLength) {
      name = name.substring(0, lanRequiredModsMaxNameLength);
    }
    final key = name.toLowerCase();
    if (!seen.add(key)) continue;
    result.add(name);
    if (result.length >= lanRequiredModsMaxCount) break;
  }
  return result;
}

/// Result of comparing a session's required mods with a local mods folder.
class RequiredModsComparison {
  const RequiredModsComparison({
    required this.matched,
    required this.disabled,
    required this.missing,
    this.extras = const <String>[],
    this.ignoredExtras = const <String>[],
    this.ignoredRequired = const <String>[],
  });

  /// Required mods present as enabled `.jar` files locally.
  final List<String> matched;

  /// Required mods present only as `.jar.disabled` locally.
  final List<String> disabled;

  /// Required mods not present locally at all.
  final List<String> missing;

  /// Enabled local mods that are not required and not Client-side ignored.
  final List<String> extras;

  /// Enabled local mods that are not required but are marked Client-side
  /// ignored on this device.
  final List<String> ignoredExtras;

  /// Optional / client-side required mods that are missing or disabled but
  /// ignored on this device, so they no longer block joining.
  final List<String> ignoredRequired;

  /// True when every required mod is present and enabled.
  bool get isReady => missing.isEmpty && disabled.isEmpty;

  /// Total number of required mods compared.
  int get total => matched.length + disabled.length + missing.length;

  /// Names to copy/share for the host: missing first, then disabled.
  List<String> get missingOrDisabled => <String>[...missing, ...disabled];
}

/// Compares [requiredMods] against [localMods] case-insensitively.
///
/// A local enabled `.jar` counts as matched even if a stale `.jar.disabled`
/// copy also exists; a required mod that is only present as `.jar.disabled`
/// is reported under `disabled`; anything else is `missing`.
///
/// Enabled local mods that are not required are split into [extras] and
/// [ignoredExtras]: any name present in [ignoredMods] (case-insensitive,
/// sanitized like required names) goes to `ignoredExtras` and is hidden from
/// future extras warnings.
RequiredModsComparison compareRequiredMods(
  Iterable<String> requiredMods,
  Iterable<ModFile> localMods, {
  Set<String> ignoredMods = const <String>{},
}) {
  final required = sanitizeRequiredMods(requiredMods);
  final requiredKeys = required.map((name) => name.toLowerCase()).toSet();
  final ignoredKeys = sanitizeRequiredMods(
    ignoredMods,
  ).map((name) => name.toLowerCase()).toSet();
  final enabled = <String>{};
  final disabled = <String>{};
  final extras = <String>[];
  final ignoredExtras = <String>[];
  final seenExtras = <String>{};
  for (final mod in localMods) {
    final lower = mod.name.toLowerCase();
    if (mod.isEnabled) {
      enabled.add(lower);
      if (!requiredKeys.contains(lower) && seenExtras.add(lower)) {
        if (ignoredKeys.contains(lower)) {
          ignoredExtras.add(mod.name);
        } else {
          extras.add(mod.name);
        }
      }
    } else if (lower.endsWith('.disabled')) {
      disabled.add(lower.substring(0, lower.length - '.disabled'.length));
    }
  }
  final matched = <String>[];
  final disabledList = <String>[];
  final missing = <String>[];
  final ignoredRequired = <String>[];
  for (final name in required) {
    final key = name.toLowerCase();
    if (enabled.contains(key)) {
      matched.add(name);
    } else if (ignoredKeys.contains(key) && isKnownOptionalMod(name)) {
      ignoredRequired.add(name);
    } else if (disabled.contains(key)) {
      disabledList.add(name);
    } else {
      missing.add(name);
    }
  }
  return RequiredModsComparison(
    matched: List<String>.unmodifiable(matched),
    disabled: List<String>.unmodifiable(disabledList),
    missing: List<String>.unmodifiable(missing),
    extras: List<String>.unmodifiable(extras),
    ignoredExtras: List<String>.unmodifiable(ignoredExtras),
    ignoredRequired: List<String>.unmodifiable(ignoredRequired),
  );
}
