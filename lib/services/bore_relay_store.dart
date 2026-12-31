import 'package:shared_preferences/shared_preferences.dart';

import '../utils/bore_relay.dart';

/// Local, device-only optional **custom bore relay** override.
///
/// Stored in `shared_preferences` under [storageKey] as canonical
/// `host:port`. When absent, the app resolves the relay from remote
/// `app_config.bore_relays` and finally falls back to `bore.pub:7835`.
class BoreRelayStore {
  BoreRelayStore({SharedPreferencesAsync? preferences})
    : _preferences = preferences;

  /// shared_preferences key that holds the custom relay endpoint.
  static const String storageKey = 'modsync.custom_bore_relay';

  final SharedPreferencesAsync? _preferences;

  late final SharedPreferencesAsync _defaultPreferences =
      SharedPreferencesAsync();

  SharedPreferencesAsync get _prefs => _preferences ?? _defaultPreferences;

  /// Loads the saved custom relay, or `null` when unset, invalid or unreadable.
  Future<BoreRelay?> load() async {
    try {
      final raw = await _prefs.getString(storageKey);
      if (raw == null) return null;
      return parseBoreRelay(raw);
    } catch (_) {
      // Missing plugin / unreadable storage behaves like no override.
      return null;
    }
  }

  /// Validates and persists [raw] as the custom relay, returning the parsed
  /// relay. Throws [ArgumentError] when [raw] is not a valid relay endpoint.
  Future<BoreRelay> save(String raw) async {
    final relay = parseBoreRelay(raw);
    if (relay == null) {
      throw ArgumentError.value(
        raw,
        'raw',
        validateBoreRelay(raw) ?? 'Enter a valid relay address (host:port).',
      );
    }
    await _prefs.setString(storageKey, relay.endpoint);
    return relay;
  }

  /// Removes the custom relay override.
  Future<void> clear() async {
    await _prefs.remove(storageKey);
  }
}
