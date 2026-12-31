import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'screens/auth_screen.dart';
import 'screens/home_shell.dart';
import 'screens/inbox_screen.dart' show FolderPicker;
import 'services/cloud_service.dart';
import 'services/ignored_mods_store.dart';
import 'services/inbox_controller.dart';
import 'services/profile_store.dart';
import 'services/update_service.dart';
import 'services/windows_updater_service.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(
    url: AppConfig.supabaseUrl,
    publishableKey: AppConfig.supabasePublishableKey,
  );
  runApp(ModSyncApp(cloud: CloudService(Supabase.instance.client)));
}

/// Root widget: owns the local [ProfileStore] and switches between
/// [AuthScreen] and [HomeShell] from the persisted Supabase session.
class ModSyncApp extends StatefulWidget {
  const ModSyncApp({
    super.key,
    required this.cloud,
    this.profiles,
    this.inbox,
    this.pickFolder,
    this.updateService,
    this.windowsUpdater,
    this.exitApp,
    this.ignoredMods,
    this.initialTab = 0,
  });

  final CloudService cloud;

  /// Test hooks. Production leaves these `null` so the app creates its own.
  final ProfileStore? profiles;
  final IgnoredModsStore? ignoredMods;
  final InboxController? inbox;
  final FolderPicker? pickFolder;
  final UpdateService? updateService;
  final WindowsUpdaterService? windowsUpdater;
  final void Function(int code)? exitApp;
  final int initialTab;

  @override
  State<ModSyncApp> createState() => _ModSyncAppState();
}

class _ModSyncAppState extends State<ModSyncApp> {
  late final ProfileStore _profiles = widget.profiles ?? ProfileStore();
  late final IgnoredModsStore _ignoredMods =
      widget.ignoredMods ?? IgnoredModsStore();
  bool get _ownsProfiles => widget.profiles == null;
  bool get _ownsIgnoredMods => widget.ignoredMods == null;

  @override
  void initState() {
    super.initState();
    unawaited(_profiles.load());
    unawaited(_ignoredMods.load());
  }

  @override
  void dispose() {
    if (_ownsProfiles) _profiles.dispose();
    if (_ownsIgnoredMods) _ignoredMods.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ModSync',
      debugShowCheckedModeBanner: false,
      theme: modSyncLightTheme(),
      darkTheme: modSyncDarkTheme(),
      themeMode: ThemeMode.system,
      home: ListenableBuilder(
        listenable: widget.cloud,
        builder: (context, _) {
          if (!widget.cloud.isSignedIn) {
            return AuthScreen(cloud: widget.cloud);
          }
          return HomeShell(
            cloud: widget.cloud,
            profiles: _profiles,
            ignoredMods: _ignoredMods,
            inbox: widget.inbox,
            pickFolder: widget.pickFolder,
            updateService: widget.updateService,
            windowsUpdater: widget.windowsUpdater,
            exitApp: widget.exitApp,
            initialIndex: widget.initialTab,
          );
        },
      ),
    );
  }
}
