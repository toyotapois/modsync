import 'dart:io' show Platform;

import 'package:device_info_plus/device_info_plus.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../utils/app_update.dart';

/// Loads the installed version + platform/ABI facts. Injectable for tests.
typedef AppRuntimeInfoLoader = Future<AppRuntimeInfo> Function();

/// Opens an external URL. Injectable for tests; production always passes
/// [LaunchMode.externalApplication].
typedef ExternalUrlOpener = Future<bool> Function(Uri url, LaunchMode mode);

/// Thin wrapper around `package_info_plus`, `device_info_plus` and
/// `url_launcher`, isolated here so update UI stays testable without plugins.
class UpdateService {
  UpdateService({
    AppRuntimeInfoLoader? loadRuntimeInfo,
    ExternalUrlOpener? openUrl,
  }) : _loadRuntimeInfo = loadRuntimeInfo,
       _openUrl = openUrl;

  final AppRuntimeInfoLoader? _loadRuntimeInfo;
  final ExternalUrlOpener? _openUrl;

  Future<AppRuntimeInfo> runtimeInfo() async {
    final loader = _loadRuntimeInfo;
    if (loader != null) return loader();
    final packageInfo = await PackageInfo.fromPlatform();
    if (Platform.isAndroid) {
      final androidInfo = await DeviceInfoPlugin().androidInfo;
      return AppRuntimeInfo(
        version: packageInfo.version,
        isAndroid: true,
        supportedAbis: List<String>.unmodifiable(androidInfo.supportedAbis),
      );
    }
    if (Platform.isWindows) {
      return AppRuntimeInfo(version: packageInfo.version, isWindows: true);
    }
    return AppRuntimeInfo(version: packageInfo.version);
  }

  /// Launches [url] in the browser / download manager.
  Future<bool> openExternal(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !isValidUpdateUrl(url)) return false;
    final opener = _openUrl;
    if (opener != null) return opener(uri, LaunchMode.externalApplication);
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}
