/// Pure helpers for bore relay endpoints (`host:port`), relay lists and
/// relay resolution order.
library;

/// Default public bore relay used when neither a custom nor a remote relay is
/// configured. Only `bore.pub:7835` is built in: ModSync never hardcodes
/// unverified third-party relays.
const BoreRelay defaultBoreRelay = BoreRelay(host: 'bore.pub', port: 7835);

/// `app_config` key holding the optional comma/newline-separated relay list.
const String boreRelaysConfigKey = 'bore_relays';

/// A bore relay control endpoint.
class BoreRelay {
  const BoreRelay({required this.host, this.port = 7835});

  /// Relay hostname or IP address (without IPv6 brackets).
  final String host;

  /// Relay control/proxy port (1..65535).
  final int port;

  /// Canonical `host:port` endpoint, bracketing IPv6 hosts.
  String get endpoint => formatBoreHostPort(host, port);

  @override
  bool operator ==(Object other) =>
      other is BoreRelay &&
      other.port == port &&
      other.host.toLowerCase() == host.toLowerCase();

  @override
  int get hashCode => Object.hash(host.toLowerCase(), port);

  @override
  String toString() => endpoint;
}

/// Formats [host] and [port] as `host:port`, adding brackets around IPv6
/// hosts so the result is unambiguous.
String formatBoreHostPort(String host, int port) {
  final trimmed = host.trim();
  final needsBrackets = trimmed.contains(':') && !trimmed.startsWith('[');
  return needsBrackets ? '[$trimmed]:$port' : '$trimmed:$port';
}

final RegExp _digitsOnly = RegExp(r'^[0-9]+$');
final RegExp _whitespace = RegExp(r'\s');
final RegExp _ipv4Like = RegExp(r'^[0-9.]+$');
final RegExp _ipv6Chars = RegExp(r'^[0-9A-Fa-f:.]+$');
final RegExp _ipv6Group = RegExp(r'^[0-9A-Fa-f]{1,4}$');
final RegExp _domainLabel = RegExp(
  r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$',
);

({BoreRelay? relay, String? error}) _parseBoreRelay(String raw) {
  if (raw.contains('\n') || raw.contains('\r')) {
    return (
      relay: null,
      error: 'The relay must be a single host:port without line breaks.',
    );
  }
  var text = raw.trim();
  if (text.isEmpty) {
    return (relay: null, error: 'Enter a relay address (host:port).');
  }
  final lower = text.toLowerCase();
  if (lower.startsWith('tcp://')) {
    text = text.substring('tcp://'.length).trim();
    if (text.isEmpty) {
      return (relay: null, error: 'Enter a relay address (host:port).');
    }
  }
  if (text.contains('://')) {
    return (
      relay: null,
      error: 'Enter only host:port (tcp:// is the only accepted prefix).',
    );
  }
  if (_whitespace.hasMatch(text)) {
    return (
      relay: null,
      error: 'The relay must not contain spaces or line breaks.',
    );
  }

  String host;
  int port = defaultBoreRelay.port;
  var isIpv6 = false;
  if (text.startsWith('[')) {
    isIpv6 = true;
    final end = text.indexOf(']');
    if (end <= 1) {
      return (relay: null, error: 'Enter a valid IPv6 relay, e.g. [::1]:7835.');
    }
    host = text.substring(1, end);
    final rest = text.substring(end + 1);
    if (rest.isNotEmpty) {
      if (!rest.startsWith(':')) {
        return (
          relay: null,
          error: 'Enter a valid IPv6 relay, e.g. [::1]:7835.',
        );
      }
      final portPart = rest.substring(1);
      if (!_digitsOnly.hasMatch(portPart)) {
        return (
          relay: null,
          error: 'The relay port must be a whole number between 1 and 65535.',
        );
      }
      final parsed = int.tryParse(portPart);
      if (parsed == null || parsed < 1 || parsed > 65535) {
        return (
          relay: null,
          error: 'The relay port must be between 1 and 65535.',
        );
      }
      port = parsed;
    }
    if (!_isValidIpv6(host)) {
      return (relay: null, error: 'Enter a valid IPv6 relay, e.g. [::1]:7835.');
    }
  } else {
    final colonCount = ':'.allMatches(text).length;
    if (colonCount > 1) {
      return (
        relay: null,
        error: 'Put IPv6 relay addresses in brackets, e.g. [::1]:7835.',
      );
    }
    if (colonCount == 1) {
      final colon = text.indexOf(':');
      host = text.substring(0, colon);
      final portPart = text.substring(colon + 1);
      if (!_digitsOnly.hasMatch(portPart)) {
        return (
          relay: null,
          error: 'The relay port must be a whole number between 1 and 65535.',
        );
      }
      final parsed = int.tryParse(portPart);
      if (parsed == null || parsed < 1 || parsed > 65535) {
        return (
          relay: null,
          error: 'The relay port must be between 1 and 65535.',
        );
      }
      port = parsed;
    } else {
      host = text;
    }
    if (!_isValidHost(host)) {
      return (relay: null, error: 'Enter a valid relay host or IP address.');
    }
  }
  if (!isIpv6 && host.length > 253) {
    return (relay: null, error: 'Enter a valid relay host or IP address.');
  }
  return (relay: BoreRelay(host: host.toLowerCase(), port: port), error: null);
}

bool _isValidIpv6(String host) {
  if (!host.contains(':') || !_ipv6Chars.hasMatch(host)) return false;
  if (host.contains(':::')) return false;
  if ('::'.allMatches(host).length > 1) return false;
  final groups = host.split(':');
  if (groups.length < 3) return false;
  return groups.every((group) => group.isEmpty || _ipv6Group.hasMatch(group));
}

bool _isValidHost(String host) {
  if (host.isEmpty) return false;
  if (_ipv4Like.hasMatch(host)) {
    final octets = host.split('.');
    return octets.length == 4 &&
        octets.every((octet) {
          if (octet.isEmpty || octet.length > 3) return false;
          final value = int.tryParse(octet);
          return value != null && value >= 0 && value <= 255;
        });
  }
  if (host.length > 253) return false;
  if (host.startsWith('.') || host.endsWith('.') || host.contains('..')) {
    return false;
  }
  return host.split('.').every(_domainLabel.hasMatch);
}

/// Parses one bore relay endpoint.
///
/// Accepts `host:port`, a bare `host` (defaulting to port 7835) and bracketed
/// IPv6 (`[::1]:7835`, or bare `[::1]` defaulting to 7835). Trims surrounding
/// whitespace and strips an accidental `tcp://` prefix. Rejects other schemes
/// (`http://`), internal spaces, line breaks, malformed hosts and ports outside
/// 1..65535. Returns `null` for invalid input.
BoreRelay? parseBoreRelay(String raw) => _parseBoreRelay(raw).relay;

/// Returns a user-facing validation message for [raw], or `null` when it is a
/// valid relay endpoint accepted by [parseBoreRelay].
String? validateBoreRelay(String raw) => _parseBoreRelay(raw).error;

/// Parses a comma- or newline-separated list of bore relay endpoints,
/// deduplicating case-insensitively and silently skipping invalid entries.
List<BoreRelay> parseBoreRelayList(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const <BoreRelay>[];
  final result = <BoreRelay>[];
  final seen = <String>{};
  for (final part in raw.split(RegExp(r'[,\r\n]+'))) {
    final relay = parseBoreRelay(part);
    if (relay == null) continue;
    if (seen.add(relay.endpoint.toLowerCase())) {
      result.add(relay);
    }
  }
  return List<BoreRelay>.unmodifiable(result);
}

/// Resolves the relay list to try, in priority order:
/// 1. the user's valid custom relay (overrides remote/default),
/// 2. the remote `app_config.bore_relays` list when non-empty,
/// 3. [defaultBoreRelay] (`bore.pub:7835`).
List<BoreRelay> resolveBoreRelays({
  BoreRelay? customRelay,
  Iterable<BoreRelay> remoteRelays = const <BoreRelay>[],
  BoreRelay fallback = defaultBoreRelay,
}) {
  if (customRelay != null) {
    return List<BoreRelay>.unmodifiable(<BoreRelay>[customRelay]);
  }
  final unique = <BoreRelay>[];
  final seen = <String>{};
  for (final relay in remoteRelays) {
    if (seen.add(relay.endpoint.toLowerCase())) unique.add(relay);
  }
  if (unique.isNotEmpty) return List<BoreRelay>.unmodifiable(unique);
  return List<BoreRelay>.unmodifiable(<BoreRelay>[fallback]);
}
