import 'package:shared_preferences/shared_preferences.dart';

import '../utils/zerotier_helper.dart';

/// Locally persisted last-used LAN hosting values.
class LanDefaults {
  const LanDefaults({this.port, this.networkId});

  /// Last used Minecraft LAN port (`1..65535`), or `null`.
  final int? port;

  /// Last used ZeroTier Network ID (16-char hex), or `null`.
  final String? networkId;
}

/// Local, device-only store for the last-used LAN port and ZeroTier Network ID
/// so re-hosting is faster.
class LanDefaultsStore {
  LanDefaultsStore({SharedPreferencesAsync? preferences})
    : _preferences = preferences;

  /// shared_preferences keys for the remembered values.
  static const String portKey = 'modsync.lan_last_port';
  static const String networkIdKey = 'modsync.lan_last_network_id';

  final SharedPreferencesAsync? _preferences;

  late final SharedPreferencesAsync _defaultPreferences =
      SharedPreferencesAsync();

  SharedPreferencesAsync get _prefs => _preferences ?? _defaultPreferences;

  /// Loads the saved values; invalid/unreadable entries are ignored.
  Future<LanDefaults> load() async {
    int? port;
    String? networkId;
    try {
      final rawPort = await _prefs.getString(portKey);
      final parsedPort = int.tryParse((rawPort ?? '').trim());
      if (parsedPort != null && parsedPort >= 1 && parsedPort <= 65535) {
        port = parsedPort;
      }
    } catch (_) {
      port = null;
    }
    try {
      final rawNetworkId = await _prefs.getString(networkIdKey);
      final cleanId = (rawNetworkId ?? '').trim();
      if (isValidZeroTierNetworkId(cleanId)) {
        networkId = cleanId;
      }
    } catch (_) {
      networkId = null;
    }
    return LanDefaults(port: port, networkId: networkId);
  }

  /// Persists [port] and optionally updates the saved Network ID.
  Future<void> save({int? port, String? networkId}) async {
    if (port != null && port >= 1 && port <= 65535) {
      await _prefs.setString(portKey, '$port');
    }
    if (networkId != null) {
      final cleanId = networkId.trim();
      if (cleanId.isEmpty) {
        await _prefs.remove(networkIdKey);
      } else if (isValidZeroTierNetworkId(cleanId)) {
        await _prefs.setString(networkIdKey, cleanId);
      }
    }
  }

  /// Removes both remembered values.
  Future<void> clear() async {
    await _prefs.remove(portKey);
    await _prefs.remove(networkIdKey);
  }
}
