/// Pure helpers and device-aware download targets for ZeroTier LAN hosting.
library;

import 'dart:io';

import 'lan_address.dart';

/// Google Play listing for the official ZeroTier Android app.
const String zeroTierAndroidUrl =
    'https://play.google.com/store/apps/details?id=com.zerotier.one';

/// Official ZeroTier download page for Windows (and other platforms).
const String zeroTierWindowsUrl = 'https://www.zerotier.com/download/';

/// General ZeroTier download page used on platforms without a store listing.
const String zeroTierDownloadUrl = 'https://www.zerotier.com/download/';

/// Convenience aliases with descriptive names.
const String zeroTierPlayStoreUrl = zeroTierAndroidUrl;
const String zeroTierWindowsDownloadUrl = zeroTierWindowsUrl;
const String zeroTierFallbackDownloadUrl = zeroTierDownloadUrl;

/// PowerShell one-liner that marks the Windows ZeroTier adapter as a Private
/// network so Windows Firewall allows Minecraft LAN traffic over it.
const String zeroTierFirewallFixCommand =
    r'Get-NetConnectionProfile | Where-Object {$_.InterfaceAlias -like "*ZeroTier*"} | Set-NetConnectionProfile -NetworkCategory Private';

/// The download target for the current device/platform.
class ZeroTierTarget {
  const ZeroTierTarget({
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
      other is ZeroTierTarget &&
      other.label == label &&
      other.actionLabel == actionLabel &&
      other.url == url;

  @override
  int get hashCode => Object.hash(label, actionLabel, url);

  @override
  String toString() => 'ZeroTierTarget($label, $actionLabel, $url)';
}

/// Detects the best ZeroTier download target for the current platform.
///
/// The optional [isAndroid] / [isWindows] overrides make the result
/// deterministic in tests and in the Host LAN dialog (which can receive an
/// explicit platform override).
ZeroTierTarget detectZeroTierDownloadTarget({
  bool? isAndroid,
  bool? isWindows,
}) {
  final android = isAndroid ?? Platform.isAndroid;
  final windows = isWindows ?? Platform.isWindows;
  if (android) {
    return const ZeroTierTarget(
      label: 'Android (Google Play)',
      actionLabel: 'Open Google Play',
      url: zeroTierAndroidUrl,
    );
  }
  if (windows) {
    return const ZeroTierTarget(
      label: 'Windows (PC)',
      actionLabel: 'Open Download Page',
      url: zeroTierWindowsUrl,
    );
  }
  return const ZeroTierTarget(
    label: 'ZeroTier',
    actionLabel: 'Open Download Page',
    url: zeroTierDownloadUrl,
  );
}

/// True when [name] looks like a ZeroTier virtual network interface
/// (`ZeroTier One [...]`, `zt0`, `ZT...`, ...). Case-insensitive.
bool isZeroTierInterfaceName(String name) {
  return RegExp(r'zerotier|zt', caseSensitive: false).hasMatch(name);
}

/// Finds the first non-loopback IPv4 address on a ZeroTier interface, or
/// returns `null` when no matching interface/address is found or the
/// interfaces cannot be read.
Future<String?> detectLocalZeroTierIp() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    for (final interface in interfaces) {
      if (!isZeroTierInterfaceName(interface.name)) continue;
      for (final address in interface.addresses) {
        if (address.type == InternetAddressType.IPv4) {
          return address.address;
        }
      }
    }
  } catch (_) {
    return null;
  }
  return null;
}

/// Validates a 16-character hexadecimal ZeroTier Network ID.
bool isValidZeroTierNetworkId(String id) {
  return RegExp(r'^[0-9a-fA-F]{16}$').hasMatch(id);
}

/// Validates an IPv4 address (any private/public range, not just CGNAT).
bool isValidIpv4(String ip) {
  final text = ip.trim();
  final parts = text.split('.');
  if (parts.length != 4) return false;
  for (final part in parts) {
    if (part.isEmpty || part.length > 3) return false;
    if (!RegExp(r'^[0-9]+$').hasMatch(part)) return false;
    final value = int.tryParse(part);
    if (value == null || value < 0 || value > 255) return false;
  }
  return true;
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

/// True when [address] is a `host:port` address whose host is an IPv4 address
/// (the form ZeroTier assigns to member devices).
bool isZeroTierLanAddress(String address) {
  final host = lanAddressHost(address);
  return host != null && isValidIpv4(host);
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

/// Checks whether something is listening on `127.0.0.1:[port]` (for example
/// Minecraft's "Open to LAN" server) with a short timeout.
Future<bool> testLocalLanPort(int port) async {
  if (port < 1 || port > 65535) return false;
  Socket? socket;
  try {
    socket = await Socket.connect(
      '127.0.0.1',
      port,
      timeout: const Duration(seconds: 2),
    );
    return true;
  } catch (_) {
    return false;
  } finally {
    socket?.destroy();
  }
}

/// Marker prefix used to share an optional ZeroTier Network ID through the
/// existing `lan_sessions.note` text column (no schema migration required).
const String zeroTierNoteMarker = 'ZT:';
const String _zeroTierNoteSeparator = ' | ';

/// Parsed `note`/Network ID pair from a LAN session's note column.
class ZeroTierNoteData {
  const ZeroTierNoteData({this.networkId, this.note});

  final String? networkId;
  final String? note;
}

/// Encodes [networkId] (when valid) into the existing note field, keeping the
/// optional human [note] while staying within [lanNoteMaxLength].
String? encodeZeroTierNote(String? note, String? networkId) {
  final cleanNote = normalizeLanNote(note);
  final cleanId = networkId?.trim() ?? '';
  if (!isValidZeroTierNetworkId(cleanId)) return cleanNote;
  final marker = '$zeroTierNoteMarker$cleanId';
  if (cleanNote == null) return marker;
  final maxNoteLength =
      lanNoteMaxLength - marker.length - _zeroTierNoteSeparator.length;
  if (maxNoteLength <= 0) return marker;
  final clipped = cleanNote.length > maxNoteLength
      ? cleanNote.substring(0, maxNoteLength).trim()
      : cleanNote;
  if (clipped.isEmpty) return marker;
  return '$marker$_zeroTierNoteSeparator$clipped';
}

/// Splits a stored LAN session note into its optional ZeroTier Network ID and
/// the remaining display note.
ZeroTierNoteData parseZeroTierNote(String? raw) {
  final text = raw?.trim();
  if (text == null || text.isEmpty) return const ZeroTierNoteData();
  if (!text.startsWith(zeroTierNoteMarker)) {
    return ZeroTierNoteData(note: text);
  }
  final rest = text.substring(zeroTierNoteMarker.length);
  final sepIndex = rest.indexOf(_zeroTierNoteSeparator);
  final idPart = sepIndex < 0 ? rest : rest.substring(0, sepIndex);
  if (!isValidZeroTierNetworkId(idPart)) {
    return ZeroTierNoteData(note: text);
  }
  final notePart = sepIndex < 0
      ? null
      : rest.substring(sepIndex + _zeroTierNoteSeparator.length).trim();
  return ZeroTierNoteData(
    networkId: idPart,
    note: notePart == null || notePart.isEmpty ? null : notePart,
  );
}
