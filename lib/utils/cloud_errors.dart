import 'dart:async';
import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/folder_service.dart';

/// A user-presentable failure raised by ModSync's own validation or workflows.
class CloudException implements Exception {
  const CloudException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Converts any error from Supabase / Storage / folders into one readable line.
String friendlyCloudError(Object error) {
  if (error is CloudException) return error.message;
  if (error is AuthException) {
    final code = error.code;
    final message = error.message.toLowerCase();
    if (code == 'invalid_credentials' ||
        message.contains('invalid login credentials')) {
      return 'Invalid name or PIN.';
    }
    if (code == 'user_already_exists' ||
        message.contains('already registered') ||
        message.contains('already been registered')) {
      return 'That name is already registered. Try signing in instead.';
    }
    if (code == 'email_not_confirmed' || message.contains('not confirmed')) {
      return 'This account still needs email confirmation on the server.';
    }
    if (code == 'over_request_rate_limit' ||
        code == 'over_email_send_rate_limit' ||
        message.contains('rate limit')) {
      return 'Too many attempts. Wait a minute and try again.';
    }
    if (message.contains('failed host lookup') ||
        message.contains('socket') ||
        message.contains('connection')) {
      return 'Cannot reach the server. Check your internet connection.';
    }
    return 'Authentication error${code == null ? '' : ' ($code)'}: '
        '${error.message}';
  }
  if (error is PostgrestException) {
    final code = error.code;
    final message = error.message;
    final lower = message.toLowerCase();
    if (code == '42501' || lower.contains('permission denied')) {
      return 'Database permission denied: $message. Run supabase/schema.sql '
          'in the Supabase SQL editor to apply the required grants and policies.';
    }
    if (code == '42P01' || code == 'PGRST205') {
      return 'Database table missing: $message. Run supabase/schema.sql in '
          'the Supabase SQL editor.';
    }
    if (code == '42703' || code == 'PGRST204') {
      return 'Database column missing: $message. Run supabase/schema.sql in '
          'the Supabase SQL editor to update the tables.';
    }
    if (code == '23505') return 'That record already exists: $message';
    if (code == '23503') return 'Related record not found: $message';
    if (lower.contains('failed host lookup') ||
        lower.contains('socketexception')) {
      return 'Cannot reach the server. Check your internet connection.';
    }
    return 'Database error${code == null ? '' : ' ($code)'}: $message';
  }
  if (error is StorageException) {
    final status = error.statusCode;
    final lower = error.message.toLowerCase();
    if (status == '404' || lower.contains('not found')) {
      return 'The file is no longer in Storage (it may have been cleaned up '
          'already).';
    }
    if (status == '403' ||
        lower.contains('row-level security') ||
        lower.contains('not allowed')) {
      return 'Storage denied access: ${error.message}. Run supabase/schema.sql '
          'to apply the bucket policies.';
    }
    if (lower.contains('failed host lookup') ||
        lower.contains('socketexception')) {
      return 'Cannot reach Storage. Check your internet connection.';
    }
    return 'Storage error${status == null ? '' : ' (HTTP $status)'}: '
        '${error.message}';
  }
  if (error is FolderOperationException) return error.message;
  if (error is TimeoutException) {
    return 'The request timed out. Check your internet connection and retry.';
  }
  if (error is SocketException || error is HttpException) {
    return 'Network error: check your internet connection.';
  }
  // SAF / platform / file system / unknown errors: technical one-liner.
  return folderErrorText(error);
}
