import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  group('Phase 4 release signing and CI', () {
    final gradle = _read('android/app/build.gradle.kts');
    final workflow = _read('.github/workflows/release.yml');
    final gitignore = _read('.gitignore');
    final pubspec = _read('pubspec.yaml');
    final schema = _read('supabase/schema.sql');

    test(
      'Gradle reads signing env vars or key.properties with debug fallback',
      () {
        for (final envName in <String>[
          'ANDROID_KEYSTORE_PATH',
          'ANDROID_KEYSTORE_PASSWORD',
          'ANDROID_KEY_ALIAS',
          'ANDROID_KEY_PASSWORD',
        ]) {
          expect(gradle, contains(envName), reason: envName);
        }
        for (final property in <String>[
          'storeFile',
          'storePassword',
          'keyAlias',
          'keyPassword',
        ]) {
          expect(gradle, contains(property), reason: property);
        }
        expect(gradle, contains('rootProject.file("key.properties")'));
        expect(gradle, contains('create("release")'));
        expect(gradle, contains('signingConfigs.getByName("debug")'));
        expect(gradle, contains('signingConfigs.getByName("release")'));
        // Partial configuration must fail instead of silently using debug keys.
        expect(gradle, contains('Incomplete Android release signing'));
      },
    );

    test(
      'R8 shrinking, resource shrinking and proguard rules are preserved',
      () {
        expect(gradle, contains('isMinifyEnabled = true'));
        expect(gradle, contains('isShrinkResources = true'));
        expect(gradle, contains('"proguard-rules.pro"'));
        expect(gradle, contains('compileSdk = 36'));
        expect(gradle, contains('minSdk = 24'));
        expect(gradle, contains('targetSdk = 36'));
      },
    );

    test('keystores and key.properties are git-ignored', () {
      expect(gitignore, contains('*.jks'));
      expect(gitignore, contains('*.keystore'));
      expect(gitignore, contains('android/key.properties'));
    });

    test(
      'CI uses JDK 21, decodes the keystore and exports signing env vars',
      () {
        expect(workflow, contains('java-version: \'21\''));
        expect(workflow, contains('Set up JDK 21'));
        expect(workflow, contains('ANDROID_KEYSTORE_BASE64'));
        expect(workflow, contains('base64 --decode'));
        expect(workflow, contains('ANDROID_KEYSTORE_PATH'));
        expect(workflow, contains('ANDROID_KEYSTORE_PASSWORD'));
        expect(workflow, contains('ANDROID_KEY_ALIAS'));
        expect(workflow, contains('ANDROID_KEY_PASSWORD'));
        expect(workflow, contains(r'$GITHUB_ENV'));
        expect(workflow, contains(r'$RUNNER_TEMP'));
        // Release artifacts and publishing stay intact.
        expect(workflow, contains('app-arm64-v8a-release.apk'));
        expect(workflow, contains('app-armeabi-v7a-release.apk'));
        expect(workflow, contains('modsync-windows-x64.zip'));
        expect(workflow, contains('action-gh-release'));
      },
    );

    test('pubspec version is bumped to 1.4.0+6', () {
      expect(pubspec, contains('version: 1.4.0+6'));
    });

    test('schema hardens users_profile, triggers, invite codes and history', () {
      // The live public user table is users_profile, never public.profiles.
      expect(schema, isNot(contains('public.profiles')));
      expect(schema, isNot(contains('from profiles')));
      expect(schema, isNot(contains('into profiles')));
      expect(schema, contains('public.users_profile'));

      // Auth trigger inserted into public.users_profile.
      expect(schema, contains('on_auth_user_created'));
      expect(schema, contains('after insert on auth.users'));
      expect(schema, contains("split_part(new.email, '@', 1)"));
      expect(schema, contains('on conflict (id) do nothing'));
      expect(
        schema,
        contains('insert into public.users_profile (id, username)'),
      );

      // Invite code column / backfill / unique constraint / join RPC.
      expect(schema, contains('add column if not exists invite_code text'));
      expect(schema, contains('groups_invite_code_key'));
      expect(schema, contains('generate_group_invite_code'));
      expect(schema, contains('join_group_by_code(p_code text)'));
      expect(
        schema,
        contains(
          'grant execute on function public.join_group_by_code(text) to authenticated',
        ),
      );

      // Clear Old History support.
      expect(schema, contains('mod_recipients_delete_own_history'));
      expect(
        schema,
        contains('grant select, insert, delete on public.mod_recipients'),
      );

      // Documented operational notes.
      expect(schema, contains("key = 'invite_code'"));
      expect(schema, contains('file_size_limit'));
      expect(schema, contains('52428800'));

      // Phase 5: LAN Session Sharing table, grants, RLS and Realtime block.
      expect(
        schema,
        contains('create table if not exists public.lan_sessions'),
      );
      expect(
        schema,
        contains(
          'group_id uuid primary key references public.groups (id) on delete cascade',
        ),
      );
      expect(
        schema,
        contains(
          'host_id uuid not null references auth.users (id) on delete cascade',
        ),
      );
      expect(schema, contains('is_active boolean not null default true'));
      expect(schema, contains('updated_at timestamptz not null default now()'));
      expect(
        schema,
        contains('revoke all on public.lan_sessions from anon, authenticated'),
      );
      expect(
        schema,
        contains(
          'grant select, insert, update, delete on public.lan_sessions to authenticated',
        ),
      );
      expect(
        schema,
        contains('alter table public.lan_sessions enable row level security'),
      );
      expect(schema, contains('lan_sessions_select_member'));
      expect(schema, contains('lan_sessions_insert_host'));
      expect(schema, contains('lan_sessions_update_host'));
      expect(schema, contains('lan_sessions_delete_host_or_owner'));
      expect(schema, contains('public.is_group_owner(group_id)'));
      expect(
        schema,
        contains('alter table public.lan_sessions replica identity full'),
      );
      expect(schema, contains("tablename = 'lan_sessions'"));
      expect(
        schema,
        contains(
          'alter publication supabase_realtime add table public.lan_sessions',
        ),
      );

      // Phase 6 (v1.3.0): optional metadata + Required Mods columns/constraint.
      expect(schema, contains('add column if not exists mc_version text'));
      expect(schema, contains('add column if not exists loader text'));
      expect(
        schema,
        contains(
          "add column if not exists required_mods jsonb not null default '[]'::jsonb",
        ),
      );
      expect(schema, contains('lan_sessions_required_mods_is_array'));
      expect(schema, contains("jsonb_typeof(required_mods) = 'array'"));
      expect(schema, contains("('latest_version', '1.4.0')"));
      // Phase 7 (v1.3.1, kept in v1.4.0): optional bore_relays seed row.
      expect(schema, contains("('bore_relays', 'bore.pub:7835')"));
      expect(
        schema,
        contains(
          "values ('bore_relays', 'bore.pub:7835')\non conflict (key) do nothing;",
        ),
      );
    });

    test('Android foreground service manifest + Kotlin files are present', () {
      final manifest = _read('android/app/src/main/AndroidManifest.xml');
      expect(manifest, contains('android.permission.FOREGROUND_SERVICE'));
      expect(
        manifest,
        contains('android.permission.FOREGROUND_SERVICE_DATA_SYNC'),
      );
      expect(manifest, contains('android.permission.POST_NOTIFICATIONS'));
      expect(manifest, contains('android:name=".TunnelForegroundService"'));
      expect(manifest, contains('android:exported="false"'));
      expect(manifest, contains('android:foregroundServiceType="dataSync"'));

      final mainActivity = _read(
        'android/app/src/main/kotlin/com/modsync/app/MainActivity.kt',
      );
      expect(mainActivity, contains('modsync/tunnel_service'));
      expect(mainActivity, contains('"startService"'));
      expect(mainActivity, contains('"stopService"'));
      expect(mainActivity, contains('isNotificationPermissionGranted'));
      expect(mainActivity, contains('POST_NOTIFICATIONS'));
      expect(mainActivity, contains('onRequestPermissionsResult'));
      expect(mainActivity, contains('TIRAMISU'));

      final service = _read(
        'android/app/src/main/kotlin/com/modsync/app/TunnelForegroundService.kt',
      );
      expect(service, contains('class TunnelForegroundService : Service()'));
      expect(service, contains('ModSync Tunnel active'));
      expect(service, contains('NotificationChannel'));
      expect(service, contains('IMPORTANCE_LOW'));
      expect(service, contains('PendingIntent.FLAG_IMMUTABLE'));
      expect(service, contains('FOREGROUND_SERVICE_TYPE_DATA_SYNC'));
      expect(service, contains('UPSIDE_DOWN_CAKE'));
      expect(service, contains('START_NOT_STICKY'));
      expect(service, contains('override fun onTimeout('));
      expect(service, contains('stopSelf()'));
    });
  });
}
