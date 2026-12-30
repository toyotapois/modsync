import 'dart:collection';

import '../models/cloud_models.dart';

/// In-memory dedupe + FIFO queue for live "new mod" popups.
///
/// * [claimRecipient] records a `mod_recipients.id` as soon as its Realtime
///   INSERT arrives, so duplicate events (or a refresh overlap) never fetch or
///   show the same row twice.
/// * [enqueue] ignores rows that are already queued or currently on screen.
/// * Only one item is handed out at a time via [next]; call [finishShowing]
///   after its dialog closes so the next queued item can be shown.
class LivePopupQueue {
  final Set<String> _seen = <String>{};
  final Set<String> _queuedOrShown = <String>{};
  final ListQueue<InboxItem> _pending = ListQueue<InboxItem>();
  InboxItem? _showing;

  /// Returns `true` the first time [recipientRowId] is seen.
  bool claimRecipient(String recipientRowId) => _seen.add(recipientRowId);

  bool hasSeen(String recipientRowId) => _seen.contains(recipientRowId);

  /// Adds [item] unless its recipient row is already queued/showing.
  bool enqueue(InboxItem item) {
    final id = item.recipientRowId;
    _seen.add(id);
    if (!_queuedOrShown.add(id)) return false;
    _pending.addLast(item);
    return true;
  }

  /// Takes the next item to show, or `null` when the queue is empty or a
  /// dialog is already on screen ([finishShowing] must be called first).
  InboxItem? next() {
    if (_showing != null || _pending.isEmpty) return null;
    final item = _pending.removeFirst();
    _showing = item;
    return item;
  }

  /// Marks the currently shown dialog as closed.
  void finishShowing() {
    _showing = null;
  }

  InboxItem? get showing => _showing;
  bool get isShowing => _showing != null;
  int get pendingCount => _pending.length;

  /// Drops queued items and the showing slot (used when signing out). The
  /// seen-id set is kept so late duplicates cannot revive an old popup.
  void clearQueue() {
    _pending.clear();
    _showing = null;
  }
}
