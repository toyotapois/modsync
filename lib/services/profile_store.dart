import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/mod_profile.dart';

/// Local, device-only list of mod profiles persisted as a JSON list in
/// shared_preferences under [storageKey].
class ProfileStore extends ChangeNotifier {
  ProfileStore({SharedPreferencesAsync? preferences})
    : _preferences = preferences;

  /// shared_preferences key that holds the JSON array of profiles.
  static const String storageKey = 'modsync.profiles';

  final SharedPreferencesAsync? _preferences;

  late final SharedPreferencesAsync _defaultPreferences =
      SharedPreferencesAsync();

  SharedPreferencesAsync get _prefs => _preferences ?? _defaultPreferences;

  List<ModProfile> _profiles = const <ModProfile>[];
  bool _loaded = false;
  bool _disposed = false;
  Future<void>? _loading;

  /// Profiles in the order they were created. Unmodifiable view.
  List<ModProfile> get profiles => List<ModProfile>.unmodifiable(_profiles);

  /// True once [load] has finished (even when storage was empty).
  bool get loaded => _loaded;

  /// Reads profiles from shared_preferences. Safe to call more than once.
  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final raw = await _prefs.getString(storageKey);
      _profiles = List<ModProfile>.unmodifiable(decodeProfiles(raw));
    } catch (_) {
      // Unreadable storage behaves like an empty list instead of crashing.
      _profiles = const <ModProfile>[];
    }
    _loaded = true;
    _notify();
  }

  /// Returns the profile with [id], or `null` when it does not exist.
  ModProfile? profileById(String id) {
    for (final profile in _profiles) {
      if (profile.id == id) return profile;
    }
    return null;
  }

  /// Local profiles whose loader and MC version match a transfer.
  List<ModProfile> matching(String loader, String mcVersion) {
    return <ModProfile>[
      for (final profile in _profiles)
        if (profile.matches(loader, mcVersion)) profile,
    ];
  }

  /// Adds [profile] and persists the list.
  Future<void> add(ModProfile profile) async {
    if (!_loaded) await load();
    await _replaceAll(<ModProfile>[..._profiles, profile]);
  }

  /// Replaces the profile with the same id and persists the list.
  Future<void> update(ModProfile profile) async {
    if (!_loaded) await load();
    final index = _profiles.indexWhere((item) => item.id == profile.id);
    if (index < 0) {
      throw StateError('Profile ${profile.id} does not exist.');
    }
    final next = <ModProfile>[..._profiles];
    next[index] = profile;
    await _replaceAll(next);
  }

  /// Removes the profile with [id] from the list. Files in its folder are not
  /// touched.
  Future<void> remove(String id) async {
    if (!_loaded) await load();
    await _replaceAll(<ModProfile>[
      for (final profile in _profiles)
        if (profile.id != id) profile,
    ]);
  }

  Future<void> _replaceAll(List<ModProfile> next) async {
    final previous = _profiles;
    _profiles = List<ModProfile>.unmodifiable(next);
    try {
      await _prefs.setString(storageKey, encodeProfiles(_profiles));
    } catch (_) {
      _profiles = previous;
      rethrow;
    }
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
