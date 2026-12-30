import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/cloud_models.dart';
import '../utils/cloud_errors.dart';
import 'cloud_service.dart';

/// Shared inbox state: the pending list for the Inbox screen and the pending
/// badge count shown on the navigation bar / rail.
class InboxController extends ChangeNotifier {
  InboxController(this.cloud);

  final CloudService cloud;

  List<InboxItem> _items = const <InboxItem>[];
  int _pendingCount = 0;
  bool _loading = false;
  bool _loaded = false;
  String? _error;
  int _generation = 0;
  bool _disposed = false;
  Timer? _realtimeDebounce;

  List<InboxItem> get items => _items;

  /// Number shown on the Inbox badge (pending `mod_recipients` rows).
  int get pendingCount => _pendingCount;
  bool get loading => _loading;
  bool get loaded => _loaded;

  /// Last load error, already converted to a readable message.
  String? get error => _error;

  /// Refreshes only the badge count (cheap; used on tab changes / resume).
  Future<void> refreshCount() async {
    try {
      final count = await cloud.pendingCount();
      if (count == _pendingCount) return;
      _pendingCount = count;
      _notify();
    } catch (_) {
      // Keep the last known badge value; the Inbox screen surfaces errors.
    }
  }

  /// Called for Realtime changes on this user's `mod_recipients` rows.
  /// Debounced slightly so one transfer's INSERT burst causes one reload.
  void handleRealtimeChange() {
    if (_disposed) return;
    _realtimeDebounce?.cancel();
    _realtimeDebounce = Timer(const Duration(milliseconds: 150), () {
      _realtimeDebounce = null;
      if (!_disposed) unawaited(refresh());
    });
  }

  /// Reloads the pending inbox list and syncs the badge count with it.
  Future<void> refresh() async {
    final generation = ++_generation;
    _loading = true;
    _error = null;
    _notify();
    try {
      final items = await cloud.fetchPendingInbox();
      if (generation != _generation) return;
      _items = items;
      _pendingCount = items.length;
      _loaded = true;
    } catch (error) {
      if (generation != _generation) return;
      _error = friendlyCloudError(error);
      _loaded = true;
    } finally {
      if (generation == _generation) {
        _loading = false;
        _notify();
      }
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _realtimeDebounce?.cancel();
    _realtimeDebounce = null;
    super.dispose();
  }
}
