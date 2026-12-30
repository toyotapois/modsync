/// Pure helpers for LAN address parsing and validation.
library;

/// Maximum length of the optional LAN session note.
const int lanNoteMaxLength = 80;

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
