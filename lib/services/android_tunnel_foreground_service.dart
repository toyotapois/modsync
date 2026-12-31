import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// Thin Dart wrapper around the native Android `TunnelForegroundService`
/// (`MethodChannel("modsync/tunnel_service")`).
///
/// Strictly guarded with [Platform.isAndroid]: Windows / tests on other
/// platforms never invoke the channel. Missing-plugin and platform errors are
/// swallowed so tests and unsupported devices degrade gracefully.
class AndroidTunnelForegroundService {
  const AndroidTunnelForegroundService._();

  static const MethodChannel _channel = MethodChannel('modsync/tunnel_service');

  /// Starts/updates the ongoing tunnel notification with [address].
  ///
  /// Returns whether the notification permission is granted / the notification
  /// is visible. On Android 13+ the native side requests `POST_NOTIFICATIONS`
  /// when needed; a denial still starts the service and returns `false` so the
  /// tunnel keeps running while the UI shows a battery-optimization note.
  static Future<bool> start(String address) async {
    if (!Platform.isAndroid) return false;
    try {
      final result = await _channel.invokeMethod<bool>(
        'startService',
        <String, dynamic>{'address': address},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Stops the foreground service and removes the notification. Safe to call
  /// repeatedly and on non-Android platforms (no-op).
  static Future<void> stop() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stopService');
    } on MissingPluginException {
      // Tests / non-Android embedding: nothing to stop.
    } on PlatformException {
      // Best effort only.
    } catch (_) {
      // Best effort only.
    }
  }

  /// Whether `POST_NOTIFICATIONS` is granted (Android 13+); older Android
  /// versions and non-Android platforms return `false`.
  static Future<bool> isNotificationPermissionGranted() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'isNotificationPermissionGranted',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }
}
