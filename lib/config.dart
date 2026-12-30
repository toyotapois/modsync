/// Central place for every backend and limit used by ModSync.
///
/// Only the *publishable* Supabase key belongs in the app. Never ship a
/// secret / `service_role` key in a client binary.
class AppConfig {
  const AppConfig._();

  /// Supabase project URL.
  static const String supabaseUrl = 'https://nloltuekekedrydmfral.supabase.co';

  /// Publishable (client-safe) API key of the project above.
  static const String supabasePublishableKey =
      'sb_publishable_5CqgU1OKun8VyDMmqq2AqA_HY-uD2aD';

  /// Private Storage bucket that holds uploaded mod files.
  static const String modsBucket = 'mods';

  /// Maximum size of a `.jar` that can be sent (50 MB).
  static const int maxModFileBytes = 50 * 1024 * 1024;

  /// `app_config` row (key = 'invite_code') that holds the server invite code.
  static const String inviteCodeKey = 'invite_code';
}
