import '../models/cloud_models.dart';

/// Transfer history older than this window can be removed with "Clear Old
/// History".
const Duration historyRetention = Duration(days: 7);

/// Instant before which history counts as old: `now - maxAge` in UTC.
DateTime historyCutoff(DateTime now, {Duration maxAge = historyRetention}) =>
    now.toUtc().subtract(maxAge);

/// True when [createdAt] is present and strictly older than [maxAge].
bool isHistoryOlderThan(
  DateTime? createdAt,
  DateTime now, {
  Duration maxAge = historyRetention,
}) {
  if (createdAt == null) return false;
  return createdAt.toUtc().isBefore(historyCutoff(now, maxAge: maxAge));
}

/// True when the user already answered this recipient row.
bool isCompletedHistoryEntry(TransferHistoryEntry entry) =>
    entry.status != RecipientStatus.pending;

/// Newest first, optionally capped to [limit].
List<TransferHistoryEntry> sortHistoryNewestFirst(
  Iterable<TransferHistoryEntry> entries, {
  int? limit,
}) {
  final sorted = entries.toList()
    ..sort((a, b) {
      final aDate = a.createdAt;
      final bDate = b.createdAt;
      if (aDate == null && bDate == null) return 0;
      if (aDate == null) return 1;
      if (bDate == null) return -1;
      return bDate.compareTo(aDate);
    });
  if (limit != null && limit >= 0 && sorted.length > limit) {
    return sorted.sublist(0, limit);
  }
  return sorted;
}

/// Entries that "Clear Old History" may remove: older than [maxAge] and
/// already completed. Received history is cleared per recipient row; sent
/// history is cleared per transfer, so a sent entry is only eligible when
/// every recipient row of that transfer in [entries] is answered (no pending
/// row).
List<TransferHistoryEntry> oldHistoryEntries(
  Iterable<TransferHistoryEntry> entries,
  DateTime now, {
  Duration maxAge = historyRetention,
}) {
  final list = entries.toList();
  final pendingSentTransfers = <String>{
    for (final entry in list)
      if (entry.direction == TransferDirection.sent &&
          entry.status == RecipientStatus.pending)
        entry.transferId,
  };
  final cutoff = historyCutoff(now, maxAge: maxAge);
  return <TransferHistoryEntry>[
    for (final entry in list)
      if (entry.createdAt != null &&
          entry.createdAt!.toUtc().isBefore(cutoff) &&
          entry.status != RecipientStatus.pending &&
          !(entry.direction == TransferDirection.sent &&
              pendingSentTransfers.contains(entry.transferId)))
        entry,
  ];
}
