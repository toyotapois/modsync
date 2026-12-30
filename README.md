# ModSync — Phase 3

A lightweight, cross-platform Flutter app (**Android + Windows, one codebase**)
for sharing Minecraft mod `.jar` files with friends through Supabase. The UI is
entirely in English, flat Material 3, with no blurs, custom animations or
third-party state-management packages.

Phase 3 adds polish, **Supabase Realtime** (live Inbox badge, live group lists
and statuses), a **live incoming-mod popup**, owner-only **Delete Group**, a
**smart auto-update checker** (`app_config` + per-ABI / Windows download URLs),
a **custom app icon**, optional safe **R8/resource shrinking**, a non-destructive
schema update (Realtime publication, update config seeds, cleanup function +
guarded `pg_cron`), and a GitHub Actions release workflow for all three build
targets.

## What the app does

| Area | What the user gets |
| --- | --- |
| **Auth** | Sign Up with **Name** (3–20 chars: letters, digits, `_`), **4-digit PIN** and a **Server Invite Code**; Sign In with Name + PIN. `alice` maps to `alice@modsync.local` / `1234_modsync` in Supabase Auth. Sessions persist automatically across restarts. |
| **Header** | Signed-in home shows `@username`, a **Check for updates** button and **Sign Out** (signing out keeps local profiles on the device). |
| **Update banner** | On startup (silent, offline-safe) and on demand, the app reads `app_config` (`latest_version`, `update_notes`, `update_url_*`) and compares versions numerically. If a newer version exists for this platform/ABI, a compact banner **`Update Available: vX.Y.Z`** appears at the top with **Details** (release notes + **Download Update** that opens the URL in the external browser) and **Dismiss**. |
| **Responsive layout** | Android: bottom `NavigationBar` with **Profiles**, **Inbox**, **Groups**. Windows/desktop: left `NavigationRail` with **Profiles**, **Inbox**, **Groups**, **Send Mod**. The Inbox icon carries a pending-count badge that updates live. |
| **Profiles** | Local profiles stored in `shared_preferences` as a JSON list: `id`, `name`, `loader` (`Forge` / `Fabric` / `NeoForge` / `Quilt`), `mcVersion`, `folderUriOrPath`. Profile detail lists `.jar` / `.jar.disabled` files, adds importable `.jar` files, toggles enable/disable and deletes — all through `FolderService` (SAF on Android, `dart:io` on Windows). |
| **Inbox** | Pending `mod_recipients` rows joined in the app with `mod_transfers` and the sender's username. Each card shows the file, sender, loader, MC version, size and date, with **Accept** and **Reject**. Pull-to-refresh, tab-switch and app-resume catch-up refresh in addition to Realtime. |
| **Live popup** | A new `pending` `mod_recipients` row for the signed-in user triggers a Material 3 dialog with sender `@username`, file name, size, `Loader` + MC Version and **Accept** / **Reject**. It reuses the exact same `InboxActions` install / profile-picker / create-profile / reject / cleanup logic as the Inbox. Popups are deduped and shown one at a time (never stacked); buttons disable while working; rows already answered on another device are handled gracefully and close the popup. |
| **Accept / Install** | Matches local profiles by `loader` + `mc_version`. **1 match:** downloads from the private `mods` bucket and saves into that profile's folder. **0 matches:** *No profile for `<loader> <version>`* dialog with **Create & Install** (pick a folder, create profile named `<Loader> <mcVersion>`, install). **2+ matches:** picker dialog. After a successful install the recipient row is set to `accepted` with `responded_at`. |
| **Reject** | Sets the recipient row to `rejected` with `responded_at`; nothing is downloaded. If the row was already answered elsewhere, the UI says so instead of overwriting it. |
| **Auto-cleanup** | After every accept/reject: if no `mod_recipients` row for that `transfer_id` is still `pending`, the file is deleted from Storage (`storage_path`) and `mod_transfers.storage_deleted` is set to `true`. Cleanup failures are a non-fatal warning. A SQL backstop `cleanup_old_mods()` (optional `pg_cron`, every night at 03:15) removes leftovers older than 7 days. |
| **Groups** | Create a group (5-character invite code, unambiguous alphabet), join by invite code, add an existing user by username. Group list and member/status lists refresh live via Realtime. Group detail shows the invite code (tap to copy), members, and every sent mod with each member's **Accepted** / **Rejected** / **Pending** status. |
| **Delete Group** | Only the owner (`created_by == current user`) sees **Delete Group**. A confirmation explains that the group and its memberships are permanently deleted, and that shared mod history stays in the database but is no longer linked to any group (`on delete set null`). On confirm the group is deleted (memberships cascade), Realtime is detached first, the app pops back to Groups, refreshes and shows `Deleted group "<name>".`. |
| **Send Mod** | `.jar` only, non-empty, max **50 MB** (checked before any upload). Manual **Loader**, **Minecraft version**, and recipient: a **Group** (every other member receives it; never the sender) or a single **username**. Uploads to `mods/<transfer_id>/<file_name>`, inserts `mod_transfers` and one `pending` `mod_recipients` row per recipient. Windows: drag-and-drop screen. Android: dialog, also opened from inside a group. |

> **Backend:** apply `supabase/schema.sql` in the Supabase SQL Editor. It is
> **non-destructive and idempotent**: the drop-table block at the top stays
> commented out; `app_config` seeds use `on conflict (key) do nothing`, so
> existing values (invite code, URLs) are preserved.

## Project structure

```
lib/
  main.dart                  # Supabase.initialize + ModSyncApp (AuthScreen <-> HomeShell)
  config.dart                # Supabase URL / publishable key, bucket, 50 MB limit, invite key
  theme.dart                 # Flat Material 3 light/dark themes
  models/
    mod_profile.dart         # ModProfile, loaders, versions, JSON encode/decode, matches()
    cloud_models.dart        # InboxItem, GroupInfo, GroupMember, GroupTransfer, statuses
  services/
    folder_service.dart      # Phase 1 engine (untouched in Phase 3): SAF vs dart:io
    profile_store.dart       # Local profiles (ChangeNotifier + shared_preferences)
    cloud_service.dart       # Auth / tables / Storage / Realtime subscriptions / deleteGroup / app_config
    inbox_controller.dart    # Shared Inbox list + pending badge count (+ Realtime debounce refresh)
    inbox_actions.dart       # Shared Accept/Reject install, create-profile, picker and cleanup logic
    live_popup_queue.dart    # Dedupe (seen recipient row ids) + serial non-stacking popup queue
    realtime_events.dart     # Realtime event model + RealtimeSubscription handle
    update_service.dart      # package_info_plus / device_info_plus / url_launcher wrapper
  utils/
    app_update.dart          # Pure semver compare, URL validation, ABI selection, update resolution
  screens/
    auth_screen.dart         # Sign In / Sign Up (invite code only on Sign Up)
    home_shell.dart          # Header, nav, update banner/dialog, Inbox Realtime + live popup host
    profiles_screen.dart     # Profile list, create / edit / delete
    profile_detail_screen.dart  # Mod files for one profile
    inbox_screen.dart        # Pending mods, Accept / Reject (uses InboxActions)
    groups_screen.dart       # Groups list, create, join by code, live refresh
    group_detail_screen.dart # Invite code, members, sent mods, live refresh, Delete Group (owner)
    send_mod_screen.dart     # Desktop Send Mod page (drag & drop)
  widgets/
    common.dart              # FolderStatusBadge, Tag, InlineMessage, EmptyState
    mod_files_panel.dart     # Shared .jar list (refresh, toggle, delete, import)
    profile_form_dialog.dart # Create / edit profile dialog
    text_prompt_dialog.dart  # Generic single-field dialog (group name, code, username)
    send_mod_form.dart       # Shared Send Mod form (file pick, loader, version, recipient)
    send_mod_dialog.dart     # Mobile Send Mod dialog wrapper
    live_mod_popup_dialog.dart # Live incoming-mod popup (Accept / Reject via InboxActions)
tools/
  generate_icons.py          # Build-time icon prep: watermark check, 1024 PNGs, 7-size .ico
assets/
  icon/                      # Build-time only (NOT in runtime `flutter: assets:`)
    app_icon_source.jpg      # Provided source artwork (1024x1024)
    app_icon.png             # 1024x1024 legacy / Windows icon
    app_icon_foreground.png  # 1024x1024 transparent adaptive foreground (safe zone ~70%)
supabase/
  schema.sql                 # Non-destructive schema: tables, RLS, Realtime, cleanup, seeds
test/
  folder_service_test.dart   # Phase 1 helpers + Windows file-system backend (17 tests)
  models_and_utils_test.dart # IDs, auth identity, formatting, profiles, error mapping
  app_test.dart              # Phase 2 + Phase 3 widget flows against an in-memory fake cloud
  app_update_test.dart       # Semver, ABI URL selection, resolveAppUpdate, popup queue
.github/
  workflows/release.yml      # Builds + publishes the 3 release artifacts
android/, windows/           # Platform runners (app title/branding: ModSync)
```

## Packages used

| Package | Version | Why |
| --- | --- | --- |
| [`supabase_flutter`](https://pub.dev/packages/supabase_flutter) | `^2.18.6` | Auth (session persistence built in), PostgREST queries, Realtime and private Storage. |
| [`desktop_drop`](https://pub.dev/packages/desktop_drop) | `^0.8.4` | Drag & drop of `.jar` files onto the Windows Send Mod screen. |
| [`saf`](https://pub.dev/packages/saf) | `^2.1.2` | Android SAF wrapper: persistent folder picker, list, rename, delete, write, copy. |
| [`file_selector`](https://pub.dev/packages/file_selector) | `^1.1.0` | Native Windows directory picker and `.jar` file picker. |
| [`shared_preferences`](https://pub.dev/packages/shared_preferences) | `^2.5.6` | Local profiles JSON list. |
| [`path`](https://pub.dev/packages/path) | `^1.9.1` | Cross-platform path helpers. |
| [`package_info_plus`](https://pub.dev/packages/package_info_plus) | `^10.2.2` | Reads the installed app version (`1.0.0+1`) for the update checker. |
| [`device_info_plus`](https://pub.dev/packages/device_info_plus) | `^13.3.0` | Reads `supportedAbis` on Android to pick arm64 vs armv7 download URL. |
| [`url_launcher`](https://pub.dev/packages/url_launcher) | `^6.3.3` | Opens the matched release download URL with `LaunchMode.externalApplication`. |
| [`material_ui`](https://pub.dev/packages/material_ui) | `^1.1.0` | Official Material 3 widgets/theme package; Flutter 3.47+ deprecated `package:flutter/material.dart` in favour of `package:material_ui/material_ui.dart`. |
| `flutter_launcher_icons` (dev) | `^0.14.4` | Build-time only: generates Android mipmaps/adaptive icons + Windows `.ico`. |

No storage permission plugin is needed: SAF grants replace storage permissions
on Android and Windows paths need none. `assets/icon/*` is build-time only and
is intentionally **not** listed under `flutter: assets:` (zero runtime bloat).

## App icon (build-time pipeline)

Source artwork: `assets/icon/app_icon_source.jpg` (1024×1024). The generator
`tools/generate_icons.py` (Python + Pillow):

1. Checks the bottom-right corner for a generator watermark and paints/blends
   it out with the surrounding dark background if one is present. **Result for
   this artwork: no watermark detected**, so the pixels were left untouched.
2. Samples the dark background edge color (median `#0a1c22`; adaptive
   background configured as `#0a1b22`, matching the edge samples
   `#0a1a1f`–`#0a1b22`).
3. Writes a crisp 1024×1024 `assets/icon/app_icon.png` and a 1024×1024
   transparent `assets/icon/app_icon_foreground.png` where the cube + arrows
   are scaled to **70%** (`SAFE_FILL = 0.70`), centered inside the Android
   adaptive-icon safe zone.
4. `--ico-only` rebuilds `windows/runner/resources/app_icon.ico` with 7 sizes:
   16, 24, 32, 48, 64, 128, 256.

Regenerate icons (only needed if the source artwork changes):

```powershell
python tools/generate_icons.py          # watermark check + PNGs + .ico
dart run flutter_launcher_icons         # Android mipmaps/adaptive + Windows .ico
python tools/generate_icons.py --ico-only   # restore the 7-size multi-res .ico
```

`flutter_launcher_icons` config lives in `pubspec.yaml`: Android legacy +
adaptive (`min_sdk_android: 24`, foreground inset 16), Windows `.ico`. It writes
`mipmap-*/ic_launcher.png`, `drawable-*/ic_launcher_foreground.png`,
`mipmap-anydpi-v26/ic_launcher.xml` and `values/colors.xml`
(`ic_launcher_background = #0a1b22`).

## Backend setup (Supabase)

The client credentials live in `lib/config.dart`: the project URL
`https://nloltuekekedrydmfral.supabase.co` and the **publishable** key only
(never put a `service_role`/secret key in the app).

1. **Run `supabase/schema.sql`** in the Supabase Dashboard → **SQL Editor**
   (or `psql "<connection string>" -f supabase/schema.sql`). It is safe to
   re-run: tables, RLS, helper functions, the private `mods` bucket (50 MB) and
   its policies are created only when missing.
2. **Phase 3 additions included in the script** (also safe to re-run):
   - Seeds `app_config` keys (only if missing):
     `latest_version = 1.0.0`, `update_notes = Initial release.`,
     `update_url_android_arm64`,
     `update_url_android_armv7`,
     `update_url_windows` pointing at
     `https://github.com/toyotapois/modsync/releases/latest/download/...`
     (`app-arm64-v8a-release.apk`, `app-armeabi-v7a-release.apk`,
     `modsync-windows-x64.zip`). **Change the GitHub repo/URLs if yours differs.**
   - `mod_transfers_select_participant` now uses
     `sender_id = auth.uid() or public.can_view_transfer(id)`.
   - Adds `mod_recipients`, `mod_transfers`, `groups`, `group_members` to the
     `supabase_realtime` publication (idempotent) and sets
     `replica identity full` on them so UPDATE/DELETE events carry the columns
     RLS needs.
   - `cleanup_old_mods(p_older_than interval default interval '7 days')`:
     removes Storage objects of answered transfers older than the cutoff and
     marks `storage_deleted = true`. Revoked from `public`/`anon`/`authenticated`
     (run as postgres / from cron). The app's per-answer cleanup remains the
     primary path; this is a backstop.
   - Guarded `pg_cron` block: only if the `pg_cron` extension already exists,
     schedules `modsync-cleanup-old-mods` at `15 3 * * *`; otherwise raises a
     notice and never fails. Enable cron in the dashboard (Database →
     Extensions → `pg_cron`) and re-run the script to activate it.
3. **Verify Realtime is active** in the SQL Editor:
   ```sql
   select schemaname, tablename
   from pg_publication_tables
   where pubname = 'supabase_realtime'
   order by tablename;
   -- expect: group_members, groups, mod_recipients, mod_transfers
   ```
   Also check Database → Replication/Realtime shows these tables enabled.
4. **Change the server invite code** (recommended):
   ```sql
   update public.app_config set value = 'YOUR-SECRET-CODE' where key = 'invite_code';
   ```
5. **Publishing an update:** push a `v1.1.0` tag (the release workflow builds
   the 3 artifacts and publishes them), then in SQL:
   ```sql
   insert into public.app_config (key, value) values
     ('latest_version', '1.1.0'),
     ('update_notes', 'What changed in this release.'),
     ('update_url_android_arm64', 'https://github.com/<you>/<repo>/releases/latest/download/app-arm64-v8a-release.apk'),
     ('update_url_android_armv7', 'https://github.com/<you>/<repo>/releases/latest/download/app-armeabi-v7a-release.apk'),
     ('update_url_windows', 'https://github.com/<you>/<repo>/releases/latest/download/modsync-windows-x64.zip')
   on conflict (key) do update set value = excluded.value;
   ```
   Users on older builds see `Update Available: v1.1.0` on next launch. Bump
   `version:` in `pubspec.yaml` too.
6. **Email provider:** synthetic addresses look like `name@modsync.local` and
   cannot receive mail, so **Confirm email** must be off. Keep Email enabled.
7. **Probe user:** a throwaway auth user (`modsync_probe_a1@modsync.local`,
   PIN `0000`) was created while checking the backend earlier. It owns no app
   data and can be deleted under Authentication → Users.

### Tables

| Table | Columns |
| --- | --- |
| `app_config` | `key` (PK), `value`, `created_at` — `invite_code` + update checker keys |
| `users_profile` | `id` (PK, = `auth.uid()`), `username` (unique, case-insensitive), `created_at` |
| `groups` | `id`, `name`, `invite_code` (unique 5 chars), `created_by` (`on delete set null` references), `created_at` |
| `group_members` | `group_id` (`on delete cascade`), `user_id`, `created_at`, PK `(group_id, user_id)` |
| `mod_transfers` | `id`, `sender_id`, `group_id` (nullable, `on delete set null`), `file_name`, `file_size`, `loader`, `mc_version`, `storage_path`, `storage_deleted` (default `false`), `created_at` |
| `mod_recipients` | `id`, `transfer_id` (`on delete cascade`), `recipient_id`, `status` (`pending` / `accepted` / `rejected`), `responded_at`, `created_at`, unique `(transfer_id, recipient_id)` |

### Security model (`supabase/schema.sql`)

- RLS is enabled on every table. `app_config` is read-only for `anon` +
  `authenticated`. `users_profile` is readable by signed-in users and writable
  only for the own row. `groups` are visible only to members/owner.
- `SECURITY DEFINER` helpers (`is_group_member`, `is_group_owner`,
  `is_transfer_sender`, `can_view_transfer`, `join_group_by_code`) keep
  policies non-recursive. `join_group_by_code(text)` is the only way the app
  joins a group.
- `mod_transfers` / `mod_recipients` are visible only to transfer participants
  (sender, recipients, or the destination group's members). Only the sender
  creates recipient rows; recipients update only `status` + `responded_at` on
  their own pending row; participants flip `storage_deleted` and delete the
  Storage object for cleanup.
- Only `groups.created_by` can delete a group (RLS delete policy); the app
  hides the button from everyone else.
- Storage bucket `mods` is **private**; object keys are
  `<transfer_id>/<file_name>`. Upload requires a session; read/delete require
  being a participant of the owning transfer.
- Realtime respects the same RLS policies. The Inbox listens to
  `mod_recipients` filtered by `recipient_id = current user`; Groups listens to
  `groups` + `group_members`; Group Detail listens to `mod_transfers` for that
  group + `mod_recipients`. All channels are unsubscribed on screen dispose,
  sign-out (`onAuthStateChange`) and `CloudService.dispose()`.
- The client uses separate queries and joins in Dart (no embedded PostgREST
  selects).

## How the flows work

### Realtime, live popup and catch-up refresh

- INSERT payloads from `mod_recipients` contain only raw row columns, so on a
  new INSERT for the current user the app first claims the row id in an
  in-memory seen set (`LivePopupQueue.claimRecipient`), then fetches the
  matching `mod_transfers` row + sender `@username` via
  `fetchPendingInboxItem(rowId)` (verifying `status == 'pending'`). If the row
  is no longer pending it is skipped silently.
- `LivePopupQueue` dedupes `mod_recipients.id` values (Realtime + refresh
  overlap), queues items and hands out **one** dialog at a time. Before each
  dialog opens the item is re-verified; if it was answered meanwhile it is
  dropped. The popup uses `LiveModPopupDialog` (`barrierDismissible: false`) and
  `InboxActions`, the same code used by the Inbox cards.
- While the popup is open, a Realtime UPDATE/DELETE for that row or its
  transfer closes the dialog; an answer that loses the race (row no longer
  `pending`) shows `This mod was already answered on another device.` If it
  was an accept, the already-downloaded copy is still saved and reported.
- Pull-to-refresh, tab switches and `AppLifecycleState.resumed` catch-up
  refreshes complement Realtime (Android may drop WebSockets in background).
  Realtime refresh failures never interrupt an already-visible screen; manual
  refresh/resume failures show a snackbar or inline error.

### Update checker

- `UpdateService` loads the installed version (`package_info_plus`) and, on
  Android, `supportedAbis` (`device_info_plus`). `app_update.dart` holds the
  pure logic: strip a leading `v`, ignore `+build`, compare integer segments
  (`1.10.0 > 1.2.0`, `1.0.1 > 1.0.0`); malformed versions/config fail safely.
- Android ABI selection: `arm64-v8a` is checked **first**, then
  `armeabi-v7a`; unknown ABIs fall back to the arm64 URL. Windows uses
  `update_url_windows`. The matched URL must be a non-empty `http`/`https` URL
  with a host, otherwise no banner is shown.
- Download uses `url_launcher` with `LaunchMode.externalApplication`.
  `AndroidManifest.xml` declares `<queries>` for `VIEW` intents with `https`
  and `http` schemes (plus `INTERNET` in the main manifest).
- Startup check is silent (offline / missing keys / invalid config). The AppBar
  button reports "You're on the latest version", missing config, or an invalid
  link in a snackbar.

### Auth

- `Name` → normalized lowercase; `PIN` → 4 digits. Email = `<name>@modsync.local`,
  password = `<pin>_modsync` (`lib/utils/auth_identity.dart`).
- Sign Up: read `app_config` (`invite_code`) and compare → `auth.signUp` →
  `auth.signInWithPassword` if needed → insert `users_profile`. Duplicate names
  show *"That name is already taken"*. A failed profile insert signs the fresh
  session out again.
- `supabase_flutter` persists the session; Sign Out clears it even when offline
  and cancels all Realtime channels.

### Inbox → install

1. Accept looks for local profiles whose `loader` + `mcVersion` equal the
   transfer's (case-insensitive, trimmed).
2. **0 matches** → dialog `No profile for <Loader> <version>` → **Create &
   Install** → folder picker → profile named `<Loader> <mcVersion>` is created
   → install continues. **1 match** → install directly. **2+** → profile picker.
3. Install checks folder access (`FolderService.fixed(folder).checkAccess()`),
   downloads the bytes from `mods`, saves them via `saveBytes` (auto-renames
   clashes), then sets the recipient row to `accepted` + `responded_at` with a
   pending guard. If the server write reports the row already answered, the
   outcome is "handled elsewhere" (saved copy reported, no overwrite).
4. Cleanup reads the recipient rows; if none is `pending`, it removes the
   Storage object and sets `storage_deleted = true`. Only the final recipient
   triggers this; a cleanup failure is appended to the snackbar and never
   undoes the answer.

### Groups, Delete Group, Send Mod and rollback

- Creating a group generates a 5-char code from an unambiguous alphabet (no
  `0/O/1/I`), retries on collision, and adds the creator as first member
  (deleting the group again if that insert fails).
- Joining uses `rpc('join_group_by_code', p_code: ...)`.
- **Delete Group** is shown only when `created_by == currentUser.id`. The
  confirmation explains that the group, its memberships and invites are
  permanently removed, while shared mod history (`mod_transfers`) stays in the
  database with `group_id` set to `null` (`on delete set null`). On confirm the
  screen detaches Realtime first, deletes the group, pops back to Groups with
  the deleted name, the list refreshes and shows `Deleted group "<name>".`.
  Failures re-subscribe and show `Could not delete group: …`.
- Send Mod validates `.jar`, non-empty, ≤ 50 MB (form and `CloudService`),
  resolves recipients (group members minus sender, or one username; self-send
  rejected), uploads to `mods/<transfer_id>/<file_name>`, inserts the transfer
  and pending rows. On a DB insert failure the uploaded object and transfer row
  are removed again. On Windows the form is the Send Mod rail tab; on Android
  it is a dialog (also opened from Group Detail).

## Phase 1 folder engine (kept and reused)

- **Android (SAF):** `Saf.pickDirectory(writePermission: true,
  persistablePermission: true)` persists the URI grant. Every profile folder is
  stored as that tree URI; `checkAccess()` stats the URI and verifies write
  permission; file operations go through `saf`. Picking a new folder releases
  the previous persisted grant.
- **Windows:** normal paths from `getDirectoryPath()`; `checkAccess()` checks
  the folder and probes read + write; clashes get ` (1)`, ` (2)`, … suffixes.
- The Phase 1 on-device "Folder test bench" screen and the AppBar flask icon
  were **removed** in Phase 3 (the engine in `folder_service.dart` is
  unchanged).
- **Android 11+ limitation:** the system picker blocks `Android/data` and
  `Android/obb`; pick a grantable folder such as `Download/Mods` or under
  `Android/media/…`. No storage permissions are declared.

## Build and run

Prerequisites: Flutter 3.50+ (Dart 3.14+), Android SDK with API 36 and JDK 17
for Android, and — for Windows — Visual Studio 2022 with **Desktop development
with C++**.

Android toolchain (kept in sync with Flutter's app template):

| Tool | Version | Where |
| --- | --- | --- |
| Gradle | 9.5.0 (`-all` distribution) | `android/gradle/wrapper/gradle-wrapper.properties` |
| Android Gradle Plugin | 9.3.1 | `android/settings.gradle.kts` |
| Kotlin (KGP) | 2.4.20 | `android/settings.gradle.kts` |
| Java / `jvmTarget` | 17 | `android/app/build.gradle.kts` |

`android/gradle.properties` keeps `android.newDsl=false` and
`android.builtInKotlin=false` (the same flags Flutter 3.50 writes into new
projects) so Flutter's Gradle plugin applies KGP and the plugins still on the
classic AGP DSL keep configuring cleanly.

```powershell
# Install / refresh dependencies
flutter pub get

# Static analysis (must report: No issues found!)
flutter analyze

# Unit + widget tests
flutter test

# --- Android ---
flutter devices                       # find your device/emulator id
flutter run -d <device-id>            # debug run on device
flutter build apk --release --split-per-abi
#   build\app\outputs\flutter-apk\app-arm64-v8a-release.apk
#   build\app\outputs\flutter-apk\app-armeabi-v7a-release.apk
adb install -r build\app\outputs\flutter-apk\app-arm64-v8a-release.apk

# --- Windows ---
flutter run -d windows
flutter build windows --release       # build\windows\x64\runner\Release\modsync.exe
# ship the whole folder as a zip: build\modsync-windows-x64.zip
```

Notes:

- **Release optimization:** `android/app/build.gradle.kts` enables
  `isMinifyEnabled = true` (R8) and `isShrinkResources = true` for release,
  guarded by `android/app/proguard-rules.pro` (Flutter embedding, Android SAF
  `com.jvoltci.saf`, `url_launcher`, `device_info_plus`, `package_info_plus`,
  `shared_preferences`, `file_selector`, `desktop_drop`, plus harmless keep
  rules for Supabase/Gson/OkHttp). The Dart code (including Supabase) is
  AOT-compiled by Flutter and unaffected by R8.
- The release APK is currently signed with the debug key so it installs
  directly; configure a real signing keystore before distributing.
- The Windows release folder (`build\windows\x64\runner\Release\`) must be
  shipped as a whole (`modsync.exe` + DLLs + `data\`).
- If `flutter build windows` fails with *"Unable to find suitable Visual
  Studio toolchain"*, install VS 2022 Build Tools with **Desktop development
  with C++**, or use the CI workflow below.
- **GitHub Actions:** `.github/workflows/release.yml` runs on `v*` tag pushes
  and `workflow_dispatch`. The `android` job on `ubuntu-latest` builds the two
  split APKs; the `windows` job on `windows-latest` builds `Release\` and zips
  the entire folder to `modsync-windows-x64.zip`; both upload artifacts via
  `actions/upload-artifact@v7`; the `release` job (tag pushes only) downloads
  them with `actions/download-artifact@v8` and publishes all three files to the
  GitHub Release with `softprops/action-gh-release@v3`
  (`permissions: contents: write`). Actions use the Node 24 generations
  (`actions/checkout@v7`, `actions/setup-java@v6`). These asset names match the
  seeded `app_config` URLs. The Android command is a plain
  `flutter build apk --release --split-per-abi` — Flutter 3.50 enforces its own
  minimum Gradle/AGP/Kotlin versions, so no validation-bypass flag is passed.

## Tests

`flutter test` runs 81 tests without touching Supabase, the network or real
plugins:

- `test/folder_service_test.dart` — Phase 1 helpers, test-JAR builder and the
  Windows file-system backend against a temp directory.
- `test/models_and_utils_test.dart` — UUID v4 + invite-code helpers, auth
  identity mapping/validation, formatting, `ModProfile` JSON round-trip /
  matching / tolerant decoding, `ProfileStore` persistence, and
  `friendlyCloudError` mappings.
- `test/app_update_test.dart` — semver parsing/comparison (`1.0.1 > 1.0.0`,
  `1.10.0 > 1.2.0`, `v` prefix, `+build`, malformed input), update URL
  validation, ABI selection (arm64 preferred, armv7 fallback, unknown → arm64,
  Windows → windows URL), `resolveAppUpdate`, and `LivePopupQueue` dedupe /
  serial non-stacking / clear behavior.
- `test/app_test.dart` — Phase 2 flows (auth, Sign Out, mobile 3-tab nav +
  badge, Accept 1/0/many profiles with real temp files, reject + cleanup
  warning, Inbox errors, groups, Send Mod validation, desktop rail) plus Phase
  3 flows: Realtime INSERT popup dedupe/non-stacking, Accept/Reject through
  shared `InboxActions` + cleanup, already-answered-on-another-device cases,
  popup closing on Realtime update, fetch failures, resume catch-up, Groups
  and Group Detail live refresh + quiet Realtime errors, owner-only Delete
  Group confirm/cancel/failure/unsubscribe, sign-out channel cleanup, update
  banner/dialog/download on Windows and Android, silent startup failure,
  manual check messages, and launch failure.

Not covered by automated tests (needs a real device / backend): SAF folder
pick on Android, drag-and-drop events on Windows, live Supabase Realtime over
WebSocket, and the update download browser launch.

## Troubleshooting

| Symptom | Cause / fix |
| --- | --- |
| `permission denied for table …` (`42501`) or `relation "public.…" does not exist` (`42P01`) | `supabase/schema.sql` has not been applied. Run it in the SQL Editor. |
| Realtime updates do not arrive / popup never shows | Re-run the Realtime section of `supabase/schema.sql` and verify `pg_publication_tables` lists `mod_recipients`, `mod_transfers`, `groups`, `group_members` (see query above). |
| Update banner never appears but a newer version exists | Check `app_config.latest_version` is numeric (`1.2.0`), the URL for *this* platform/ABI is a full `https://…` URL, and the installed version is older. Manual check (AppBar button) shows a reason. |
| *"Could not find the function public.join_group_by_code"* | Run `supabase/schema.sql`. |
| *"No invite code is configured on the server"* / *"Invalid invite code."* | Check `app_config.invite_code`; comparison is case-sensitive and trimmed. |
| *"That name is taken"* / *"That name is already registered"* | `users_profile.username` is unique (case-insensitive). Pick another name or sign in with the PIN. |
| *"Account created, but this Supabase project requires email confirmation"* | Turn off **Confirm email** in Authentication → Providers → Email. |
| Accept says the file is *"no longer in Storage"* | All recipients already answered and auto-cleanup removed it, or Storage policies are missing — rerun `supabase/schema.sql`. |
| `pg_cron` block prints a notice | The extension is not enabled; enable it under Database → Extensions and re-run the script (optional — per-answer cleanup still works). |
| Windows build: *"Unable to find suitable Visual Studio toolchain"* | Install VS 2022 (or Build Tools) with **Desktop development with C++**, or use the release workflow. |
| Android picker will not select `Android/data/…` | Android 11+ SAF restriction; pick `Download/Mods`, `Android/media/…`, etc. |
| `pumpAndSettle timed out` in a new widget test | Real `dart:io` work inside the fake-async test clock needs `tester.runAsync` (see `_settleIo` in `test/app_test.dart`). |

## Out of scope

- iOS / macOS / Linux / Web targets (the app is built and tested for Android
  and Windows).
- Recursive folder browsing, mod metadata parsing, version dependency checks.
- In-app APK download/install (updates open the download URL in the browser).
- Syncing local profiles between devices; profiles stay in `shared_preferences`.
- Real file transfer progress indicators or resumable uploads (50 MB cap).
