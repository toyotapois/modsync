import '../utils/lan_address.dart';

/// A lightweight Realtime broadcast request from a group member who is missing
/// mods needed to join the host's LAN session.
class LanModRequest {
  const LanModRequest({
    required this.requesterId,
    required this.requesterName,
    required this.missingMods,
  });

  /// `auth.users.id` of the friend requesting the mods.
  final String requesterId;

  /// Display username of the requester (without `@`).
  final String requesterName;

  /// Sanitized `.jar` names the requester is missing.
  final List<String> missingMods;

  factory LanModRequest.fromJson(Map<String, dynamic> json) {
    final raw = json['missing_mods'];
    final mods = raw is List
        ? sanitizeRequiredMods(
            raw.where((item) => item != null).map((item) => '$item'),
          )
        : const <String>[];
    final rawName = json['requester_name']?.toString().trim() ?? '';
    return LanModRequest(
      requesterId: json['requester_id']?.toString() ?? '',
      requesterName: rawName.isEmpty ? 'unknown' : rawName,
      missingMods: mods,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'requester_id': requesterId,
    'requester_name': requesterName,
    'missing_mods': sanitizeRequiredMods(missingMods),
  };

  @override
  String toString() =>
      'LanModRequest($requesterId / @$requesterName: $missingMods)';
}
