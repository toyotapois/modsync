/// Plain data models for the Supabase-backed part of ModSync.
library;

/// A pending (or recently answered) row from `mod_recipients` joined with its
/// `mod_transfers` row and the sender's username.
class InboxItem {
  const InboxItem({
    required this.recipientRowId,
    required this.transferId,
    required this.senderId,
    required this.senderUsername,
    required this.fileName,
    required this.fileSize,
    required this.loader,
    required this.mcVersion,
    required this.storagePath,
    required this.createdAt,
  });

  /// `mod_recipients.id` of this user's row.
  final String recipientRowId;

  /// `mod_transfers.id`.
  final String transferId;
  final String senderId;
  final String senderUsername;
  final String fileName;

  /// Size in bytes when known (`mod_transfers.file_size` may be null).
  final int? fileSize;
  final String loader;
  final String mcVersion;

  /// Object path inside the private `mods` bucket.
  final String storagePath;
  final DateTime? createdAt;
}

/// A group as shown in the groups list.
class GroupInfo {
  const GroupInfo({
    required this.id,
    required this.name,
    required this.inviteCode,
    required this.createdBy,
    this.memberCount = 0,
    this.createdAt,
  });

  final String id;
  final String name;
  final String inviteCode;
  final String createdBy;
  final int memberCount;
  final DateTime? createdAt;

  bool isOwner(String? userId) => userId != null && createdBy == userId;
}

/// A member of a group.
class GroupMember {
  const GroupMember({required this.id, required this.username});

  final String id;
  final String username;
}

/// Delivery state of one `mod_recipients` row.
enum RecipientStatus {
  pending,
  accepted,
  rejected;

  static RecipientStatus parse(Object? raw) {
    switch (raw?.toString().toLowerCase()) {
      case 'accepted':
        return RecipientStatus.accepted;
      case 'rejected':
        return RecipientStatus.rejected;
      default:
        return RecipientStatus.pending;
    }
  }

  String get label => switch (this) {
    RecipientStatus.pending => 'Pending',
    RecipientStatus.accepted => 'Accepted',
    RecipientStatus.rejected => 'Rejected',
  };
}

/// Per-member status inside a group transfer.
class RecipientStatusRow {
  const RecipientStatusRow({
    required this.userId,
    required this.username,
    required this.status,
    this.respondedAt,
  });

  final String userId;
  final String username;
  final RecipientStatus status;
  final DateTime? respondedAt;
}

/// A mod sent to a group, with every recipient's status.
class GroupTransfer {
  const GroupTransfer({
    required this.id,
    required this.senderId,
    required this.senderUsername,
    required this.fileName,
    required this.fileSize,
    required this.loader,
    required this.mcVersion,
    required this.storagePath,
    required this.storageDeleted,
    required this.createdAt,
    required this.recipients,
  });

  final String id;
  final String senderId;
  final String senderUsername;
  final String fileName;
  final int? fileSize;
  final String loader;
  final String mcVersion;
  final String storagePath;
  final bool storageDeleted;
  final DateTime? createdAt;
  final List<RecipientStatusRow> recipients;
}

/// Everything the group detail screen needs.
class GroupDetail {
  const GroupDetail({
    required this.group,
    required this.members,
    required this.transfers,
  });

  final GroupInfo group;
  final List<GroupMember> members;

  /// Newest first.
  final List<GroupTransfer> transfers;
}

/// Whether a history entry was sent by the current user or received by them.
enum TransferDirection {
  sent,
  received;

  String get label => switch (this) {
    TransferDirection.sent => 'Sent',
    TransferDirection.received => 'Received',
  };
}

/// One row in the transfer history: a mod the current user sent to one
/// recipient or received from one sender, together with its answer status.
///
/// A group transfer produces one entry per recipient (each with its own
/// Accepted / Rejected / Pending badge and [groupName] set).
class TransferHistoryEntry {
  const TransferHistoryEntry({
    required this.transferId,
    this.recipientRowId,
    required this.direction,
    required this.fileName,
    required this.fileSize,
    required this.loader,
    required this.mcVersion,
    required this.counterpartUsername,
    required this.status,
    this.groupName,
    this.createdAt,
    this.respondedAt,
  });

  /// `mod_transfers.id`.
  final String transferId;

  /// `mod_recipients.id` for received entries; `null` for sent entries.
  final String? recipientRowId;
  final TransferDirection direction;
  final String fileName;
  final int? fileSize;
  final String loader;
  final String mcVersion;

  /// Sender username for received entries, recipient username for sent ones.
  final String counterpartUsername;
  final RecipientStatus status;

  /// Group name when the transfer was sent to a group.
  final String? groupName;
  final DateTime? createdAt;
  final DateTime? respondedAt;

  bool get isSent => direction == TransferDirection.sent;
}

/// Result of a successful "Send Mod".
class SendModResult {
  const SendModResult({
    required this.transferId,
    required this.fileName,
    required this.recipientUsernames,
    this.groupName,
  });

  final String transferId;
  final String fileName;
  final List<String> recipientUsernames;
  final String? groupName;
}
