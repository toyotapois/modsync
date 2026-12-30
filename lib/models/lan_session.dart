/// A live LAN session shared with a group: one row per group in
/// `public.lan_sessions`, keyed by `group_id`.
class LanSession {
  const LanSession({
    required this.groupId,
    required this.hostId,
    required this.address,
    this.note,
    required this.isActive,
    this.updatedAt,
  });

  /// `public.groups.id` (also the primary key of `lan_sessions`).
  final String groupId;

  /// `auth.users.id` of the member hosting the session.
  final String hostId;

  /// Public `host:port` address, e.g. `bore.pub:34812`.
  final String address;

  /// Optional hint such as `1.20.1 Fabric`.
  final String? note;

  /// False means the row is no longer offered as a live session.
  final bool isActive;

  /// Last time the host started/updated the session (UTC).
  final DateTime? updatedAt;

  factory LanSession.fromJson(Map<String, dynamic> json) {
    final rawNote = json['note'];
    final note = rawNote is String && rawNote.trim().isNotEmpty
        ? rawNote.trim()
        : null;
    final rawUpdated = json['updated_at'];
    final updatedAt = rawUpdated is String && rawUpdated.isNotEmpty
        ? DateTime.tryParse(rawUpdated)
        : null;
    return LanSession(
      groupId: json['group_id'] as String,
      hostId: json['host_id'] as String,
      address: (json['address'] as String).trim(),
      note: note,
      isActive: (json['is_active'] as bool?) ?? true,
      updatedAt: updatedAt,
    );
  }

  /// JSON with the exact `public.lan_sessions` column names.
  Map<String, dynamic> toJson() => <String, dynamic>{
    'group_id': groupId,
    'host_id': hostId,
    'address': address,
    'note': note,
    'is_active': isActive,
    'updated_at': updatedAt?.toUtc().toIso8601String(),
  };

  LanSession copyWith({
    String? groupId,
    String? hostId,
    String? address,
    String? note,
    bool clearNote = false,
    bool? isActive,
    DateTime? updatedAt,
  }) {
    return LanSession(
      groupId: groupId ?? this.groupId,
      hostId: hostId ?? this.hostId,
      address: address ?? this.address,
      note: clearNote ? null : (note ?? this.note),
      isActive: isActive ?? this.isActive,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  String toString() =>
      'LanSession(group: $groupId, host: $hostId, address: $address, '
      'note: $note, active: $isActive)';
}
