/// Small platform-agnostic types for Supabase Realtime subscriptions so
/// screens can be tested with fake subscriptions.
library;

enum RealtimeChangeType { insert, update, delete }

/// A change on `mod_recipients` filtered to the signed-in recipient.
class RecipientRealtimeEvent {
  const RecipientRealtimeEvent({
    required this.type,
    this.recipientRowId,
    this.transferId,
    this.status,
  });

  final RealtimeChangeType type;
  final String? recipientRowId;
  final String? transferId;
  final String? status;

  bool get isInsert => type == RealtimeChangeType.insert;
}

/// Handle returned by a realtime subscription. [cancel] is idempotent and
/// never throws, so it is safe to call from `dispose()` and auth sign-out.
class RealtimeSubscription {
  RealtimeSubscription(this._onCancel);

  factory RealtimeSubscription.noop() => RealtimeSubscription(() async {});

  final Future<void> Function() _onCancel;
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  Future<void> cancel() async {
    if (_cancelled) return;
    _cancelled = true;
    try {
      await _onCancel();
    } catch (_) {
      // Unsubscribing must never crash a screen or sign-out.
    }
  }
}
