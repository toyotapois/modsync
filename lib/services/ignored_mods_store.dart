import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/lan_address.dart';

/// Local, device-only set of **Client-side ignored** mod file names.
///
/// Names are stored normalized (basename, trailing `.disabled` stripped,
/// lower-case) as a JSON list in `shared_preferences` under [storageKey], so
/// matching is case-insensitive and survives restarts.
///
/// These mods are hidden from LAN Required Mods "extras" warnings for this
/// device only; they are never sent to Supabase or other users.
class IgnoredModsStore extends ChangeNotifier {
  IgnoredModsStore({SharedPreferencesAsync? preferences})
    : _preferences = preferences;

  /// shared_preferences key that holds the JSON array of ignored file names.
  static const String storageKey = 'modsync.client_side_ignored_mods';

  final SharedPreferencesAsync? _preferences;

  late final SharedPreferencesAsync _defaultPreferences =
      SharedPreferencesAsync();

  SharedPreferencesAsync get _prefs => _preferences ?? _defaultPreferences;

  Set<String> _ignored = <String>{};
  bool _loaded = false;
  bool _disposed = false;
  Future<void>? _loading;

  /// True once [load] has finished (even when storage was empty).
  bool get loaded => _loaded;

  /// Unmodifiable view of the normalized (lower-case) ignored names.
  Set<String> get ignoredMods => Set<String>.unmodifiable(_ignored);

  /// Sorted ignored file names (lower-case) for display.
  List<String> get ignoredModNames => _ignored.toList()..sort();

  /// Reads ignored names from shared_preferences. Safe to call more than once.
  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final raw = await _prefs.getString(storageKey);
      _ignored = _decode(raw);
    } catch (_) {
      // Unreadable storage behaves like an empty set instead of crashing.
      _ignored = <String>{};
    }
    _loaded = true;
    _notify();
  }

  static Set<String> _decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return <String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <String>{};
      final result = <String>{};
      for (final entry in decoded) {
        final key = _normalize(entry?.toString() ?? '');
        if (key != null) result.add(key);
      }
      return result;
    } catch (_) {
      return <String>{};
    }
  }

  static String? _normalize(String filename) {
    final cleaned = sanitizeRequiredMods(<String>[filename]);
    if (cleaned.isEmpty) return null;
    return cleaned.first.toLowerCase();
  }

  /// Synchronous check against the currently loaded set (does not load).
  bool isIgnored(String filename) {
    final key = _normalize(filename);
    return key != null && _ignored.contains(key);
  }

  /// Returns whether [filename] is ignored, loading storage first if needed.
  Future<bool> contains(String filename) async {
    if (!_loaded) await load();
    return isIgnored(filename);
  }

  /// Returns the sorted list of ignored file names, loading first if needed.
  Future<List<String>> list() async {
    if (!_loaded) await load();
    return ignoredModNames;
  }

  /// Adds [filename] (normalized, case-insensitive). Returns `false` when it
  /// was blank or already ignored.
  Future<bool> add(String filename) async {
    if (!_loaded) await load();
    final key = _normalize(filename);
    if (key == null || _ignored.contains(key)) return false;
    await _replace(<String>{..._ignored, key});
    return true;
  }

  /// Adds every non-empty name in [filenames] (normalized, case-insensitive)
  /// with a single storage write. Returns how many new names were added.
  Future<int> addAll(Iterable<String> filenames) async {
    if (!_loaded) await load();
    final next = <String>{..._ignored};
    var added = 0;
    for (final filename in filenames) {
      final key = _normalize(filename);
      if (key != null && next.add(key)) added++;
    }
    if (added == 0) return 0;
    await _replace(next);
    return added;
  }

  /// Removes [filename] (normalized, case-insensitive). Returns `false` when
  /// it was not ignored.
  Future<bool> remove(String filename) async {
    if (!_loaded) await load();
    final key = _normalize(filename);
    if (key == null || !_ignored.contains(key)) return false;
    final next = <String>{..._ignored}..remove(key);
    await _replace(next);
    return true;
  }

  /// Removes every ignored entry.
  Future<void> clear() async {
    if (!_loaded) await load();
    if (_ignored.isEmpty) return;
    await _replace(<String>{});
  }

  Future<void> _replace(Set<String> next) async {
    final previous = _ignored;
    _ignored = next;
    try {
      final sorted = next.toList()..sort();
      await _prefs.setString(storageKey, jsonEncode(sorted));
    } catch (_) {
      _ignored = previous;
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
