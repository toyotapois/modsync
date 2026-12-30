/// Mapping between the friendly ModSync credentials and Supabase Auth.
///
/// * username `alice` -> email `alice@modsync.local`
/// * 4-digit PIN `1234` -> password `1234_modsync`
///
/// The mapping is deterministic so the same name + PIN always signs in to the
/// same Supabase account.
library;

const String modsyncEmailDomain = '@modsync.local';
const String modsyncPasswordSuffix = '_modsync';

final RegExp _usernamePattern = RegExp(r'^[a-z0-9_]{3,20}$');
final RegExp _pinPattern = RegExp(r'^\d{4}$');

/// Trims and lower-cases a username. Usernames are always stored lower-case.
String normalizeUsername(String input) => input.trim().toLowerCase();

/// Maps a username to the synthetic email used with Supabase Auth.
String authEmailFor(String username) =>
    '${normalizeUsername(username)}$modsyncEmailDomain';

/// Maps a 4-digit PIN to the password used with Supabase Auth.
String authPasswordFor(String pin) => '${pin.trim()}$modsyncPasswordSuffix';

/// Whether [username] is 3-20 characters of `a-z`, `0-9` or `_`.
bool isValidUsername(String username) =>
    _usernamePattern.hasMatch(normalizeUsername(username));

/// Returns a human-readable problem with [username], or `null` when valid.
String? usernameValidationMessage(String username) {
  final name = normalizeUsername(username);
  if (name.isEmpty) return 'Enter a name.';
  if (!_usernamePattern.hasMatch(name)) {
    return 'Use 3-20 characters: letters, numbers or underscore (no spaces).';
  }
  return null;
}

/// Whether [pin] is exactly four digits.
bool isValidPin(String pin) => _pinPattern.hasMatch(pin.trim());

/// Returns a human-readable problem with [pin], or `null` when valid.
String? pinValidationMessage(String pin) {
  if (pin.trim().isEmpty) return 'Enter your 4-digit PIN.';
  if (!isValidPin(pin)) return 'The PIN must be exactly 4 digits.';
  return null;
}

/// Best-effort username recovered from a synthetic (or any) auth email.
String usernameFromEmail(String? email) {
  final value = (email ?? '').trim().toLowerCase();
  if (value.isEmpty) return 'user';
  final at = value.indexOf('@');
  final name = at < 0 ? value : value.substring(0, at);
  return name.isEmpty ? 'user' : name;
}
