/// Pure helpers and device-aware download targets for Tailscale LAN hosting.
library;

import 'dart:io';

/// Google Play listing for the official Tailscale Android app.
const String tailscaleAndroidUrl =
    'https://play.google.com/store/apps/details?id=com.tailscale.ipn';

/// Official Tailscale download page for Windows.
const String tailscaleWindowsUrl = 'https://tailscale.com/download/windows';

/// General Tailscale download page for other platforms.
const String tailscaleDownloadUrl = 'https://tailscale.com/download';

/// Convenience aliases with descriptive names.
const String tailscalePlayStoreUrl = tailscaleAndroidUrl;
const String tailscaleWindowsDownloadUrl = tailscaleWindowsUrl;
const String tailscaleFallbackDownloadUrl = tailscaleDownloadUrl;

/// The download target for the current device/platform.
class TailscaleTarget {
  const TailscaleTarget({
    required this.label,
    required this.actionLabel,
    required this.url,
  });

  /// Human-readable platform label, e.g. `Android (Google Play)`.
  final String label;

  /// Label for the target-specific action, e.g. `Open Google Play`.
  final String actionLabel;

  /// Download URL for this platform.
  final String url;

  /// Aliases kept for callers that prefer more explicit names.
  String get platformLabel => label;
  String get action => actionLabel;
  String get downloadUrl => url;
  Uri get uri => Uri.parse(url);

  @override
  bool operator ==(Object other) =>
      other is TailscaleTarget &&
      other.label == label &&
      other.actionLabel == actionLabel &&
      other.url == url;

  @override
  int get hashCode => Object.hash(label, actionLabel, url);

  @override
  String toString() => 'TailscaleTarget($label, $actionLabel, $url)';
}

/// Detects the best Tailscale download target for the current platform.
///
/// The optional [isAndroid] / [isWindows] overrides make the result
/// deterministic in tests and in the Host LAN dialog (which can receive an
/// explicit platform override).
TailscaleTarget detectTailscaleDownloadTarget({
  bool? isAndroid,
  bool? isWindows,
}) {
  final android = isAndroid ?? Platform.isAndroid;
  final windows = isWindows ?? Platform.isWindows;
  if (android) {
    return const TailscaleTarget(
      label: 'Android (Google Play)',
      actionLabel: 'Open Google Play',
      url: tailscaleAndroidUrl,
    );
  }
  if (windows) {
    return const TailscaleTarget(
      label: 'Windows (PC)',
      actionLabel: 'Open Download Page',
      url: tailscaleWindowsUrl,
    );
  }
  return const TailscaleTarget(
    label: 'Tailscale',
    actionLabel: 'Open Download Page',
    url: tailscaleDownloadUrl,
  );
}

/// Returns `true` when [ip] is a Tailscale CGNAT IPv4 address in
/// `100.64.0.0/10` (`100.64.0.0` through `100.127.255.255`).
bool isTailscaleIp(String ip) {
  final text = ip.trim();
  final parts = text.split('.');
  if (parts.length != 4) return false;
  final values = <int>[];
  for (final part in parts) {
    if (part.isEmpty || part.length > 3) return false;
    if (!RegExp(r'^[0-9]+$').hasMatch(part)) return false;
    final value = int.tryParse(part);
    if (value == null || value < 0 || value > 255) return false;
    values.add(value);
  }
  return values[0] == 100 && values[1] >= 64 && values[1] <= 127;
}

/// Extracts the host part from a `host:port` LAN address, or returns `null`
/// when no host can be parsed.
String? lanAddressHost(String address) {
  final text = address.trim();
  if (text.isEmpty) return null;
  if (text.startsWith('[')) {
    final end = text.indexOf(']');
    if (end <= 1) return null;
    return text.substring(1, end);
  }
  final colon = text.lastIndexOf(':');
  if (colon <= 0) return text;
  return text.substring(0, colon);
}

/// True when [address] is a `host:port` address whose host is a Tailscale IP.
bool isTailscaleLanAddress(String address) {
  final host = lanAddressHost(address);
  return host != null && isTailscaleIp(host);
}

/// Builds a `host:port` LAN address, validating that [port] is in 1..65535.
///
/// Throws [ArgumentError] when [port] is out of range or [host] is empty.
String buildLanAddress(String host, int port) {
  if (port < 1 || port > 65535) {
    throw ArgumentError.value(
      port,
      'port',
      'Port must be between 1 and 65535.',
    );
  }
  final cleanHost = host.trim();
  if (cleanHost.isEmpty) {
    throw ArgumentError.value(host, 'host', 'Host must not be empty.');
  }
  final formattedHost = cleanHost.contains(':') && !cleanHost.startsWith('[')
      ? '[$cleanHost]'
      : cleanHost;
  return '$formattedHost:$port';
}

/// Finds the first local non-loopback IPv4 Tailscale address (`100.64.0.0/10`),
/// or returns `null` when none is found or the interfaces cannot be read.
Future<String?> detectLocalTailscaleIp() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        if (isTailscaleIp(address.address)) {
          return address.address;
        }
      }
    }
  } catch (_) {
    return null;
  }
  return null;
}
