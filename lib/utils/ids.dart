import 'dart:math';

/// Short invite codes use an unambiguous alphabet (no 0/O, 1/I/L).
const String inviteCodeAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

/// Length of a group invite code.
const int inviteCodeLength = 5;

/// Generates a random (version 4) UUID string, e.g.
/// `3f2b8c1e-9a4d-4e6f-8b7a-1c2d3e4f5a6b`.
String generateUuidV4([Random? random]) {
  final rng = random ?? Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
  bytes[8] = (bytes[8] & 0x3f) | 0x80; // RFC 4122 variant
  String hex(int start, int end) => bytes
      .sublist(start, end)
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}

/// Generates a short (5 characters) group invite code.
String generateInviteCode([Random? random]) {
  final rng = random ?? Random.secure();
  return List<String>.generate(
    inviteCodeLength,
    (_) => inviteCodeAlphabet[rng.nextInt(inviteCodeAlphabet.length)],
  ).join();
}

/// Invite codes are stored and compared upper-case without surrounding spaces.
String normalizeInviteCode(String input) => input.trim().toUpperCase();

/// Returns a user-facing problem with a group invite code, or `null` when the
/// code has the expected shape (5 characters after normalizing).
String? inviteCodeValidationMessage(String rawCode) {
  final code = normalizeInviteCode(rawCode);
  if (code.isEmpty) return 'Enter the invite code.';
  if (code.length != inviteCodeLength) {
    return 'Invite codes are $inviteCodeLength characters long.';
  }
  return null;
}
