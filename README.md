# ModSync — Phase 5 (v1.2.0)

A lightweight, cross-platform Flutter app (**Android + Windows, one codebase**)
for sharing Minecraft mod `.jar` files with friends through Supabase. The UI is
entirely in English, flat Material 3, with no blurs, custom animations or
third-party state-management packages.

Phase 5 (v1.2.0+3) adds **LAN Session Sharing**: a compact **LAN Session** card
inside Group Detail where a Windows host can open a Minecraft LAN world and
start a built-in **`bore` TCP tunnel** (`bore local <port> --to bore.pub`) with
one click, while everyone else in the group (Windows **and** Android) sees the
live `bore.pub:<port>` address instantly through **Supabase Realtime**, with a
prominent **Copy IP** button. Manual `playit.gg` / `e4mc` / ZeroTier addresses
can be shared on every platform (and are the only mode on Android; Android
never spawns a process). The feature is backed by the new
`public.lan_sessions` table with member/host/owner RLS policies and an
idempotent Realtime publication block.

Phase 4 delivered **release keystore signing** (env vars / `key.properties`
/ CI secrets with debug fallback), **database hardening** (`users_profile` auth
trigger, unique uppercase `invite_code` with nullable-safe backfill, secure
`join_group_by_code` RPC), **upload + overwrite conflict handling** (50 MB limit
with friendly messages and a 3-way Overwrite / Keep Existing / Cancel dialog),
**batch and whole-profile send** with `Uploading 2/5...` progress, **invite code
UI** (Copy + owner Regenerate, Join by Code), **profile tools**
(rename/edit/delete metadata only, search/filter box, enable/disable toggle),
a **Transfer History** screen with **Clear Old History**, and a README note on
why true closed-app push needs a future FCM/Firebase phase.

Earlier phases delivered Supabase Auth + tables + private Storage, profiles and
the Phase 1 folder engine (SAF / Windows), Supabase Realtime (live Inbox badge,
groups, group statuses), the live incoming-mod popup, owner-only Delete Group,
the smart update checker, custom app icon, R8/resource shrinking and the GitHub
Actions workflow that builds all three release artifacts.

## What the app does

| Area | What the user gets |
| --- | --- |
| **Auth** | Sign Up with **Name** (3–20 chars: letters, digits, `_`), **4-digit PIN** and a **Server Invite Code**; Sign In with Name + PIN. `alice` maps to `alice@modsync.local` / `1234_modsync` in Supabase Auth. Sessions persist automatically across restarts. An `on_auth_user_created` trigger inserts the matching `public.users_profile` row automatically. |
| **Header** | Signed-in home shows `@username`, a **Transfer History** button, a **Check for updates** button and **Sign Out** (signing out keeps local profiles on the device). |
| **Update banner** | On startup (silent, offline-safe) and on demand, the app reads `app_config` (`latest_version`, `update_notes`, `update_url_*`) and compares versions numerically. If a newer version exists for this platform/ABI, a compact banner **`Update Available: vX.Y.Z`** appears at the top with **Details** (release notes + **Download Update** that opens the URL in the external browser) and **Dismiss**. |
| **Responsive layout** | Android: bottom `NavigationBar` with **Profiles**, **Inbox**, **Groups**. Windows/desktop: left `NavigationRail` with **Profiles**, **Inbox**, **Groups**, **Send Mod**. The Inbox icon carries a pending-count badge that updates live. |
| **Profiles** | Local profiles stored in `shared_preferences` as a JSON list: `id`, `name`, `loader` (`Forge` / `Fabric` / `NeoForge` / `Quilt`), `mcVersion`, `folderUriOrPath`. Rename/Edit from the list card menu or the detail pencil, and Delete with confirmation from the list card menu or the detail overflow menu — deleting removes app metadata only and **never** touches the mods folder. Profile detail has a **search box + All/Enabled/Disabled filter chips**, lists `.jar` / `.jar.disabled` files, adds importable `.jar` files, toggles enable/disable (renames `.jar` ↔ `.jar.disabled`) and deletes — all through `FolderService` (SAF on Android, `dart:io` on Windows). |
| **Inbox** | Pending `mod_recipients` rows joined in the app with `mod_transfers` and the sender's username. Each card shows the file, sender, loader, MC version, size and date, with **Accept** and **Reject**. Pull-to-refresh, tab-switch and app-resume catch-up refresh in addition to Realtime. |
| **Overwrite conflict** | Before an Accept installs into the target profile, the app checks the profile's mods folder for a same-name file (case-insensitive, shared by Inbox and the live popup). When one exists, a Material 3 dialog offers **Overwrite** (replace with the incoming file), **Keep Existing** (keep your file and answer the transfer without installing) or **Cancel** (leave the transfer pending). |
| **Live popup** | A new `pending` `mod_recipients` row for the signed-in user triggers a Material 3 dialog with sender `@username`, file name, size, `Loader` + MC Version and **Accept** / **Reject**. It reuses the exact same `InboxActions` install / profile-picker / create-profile / reject / cleanup logic as the Inbox. Popups are deduped and shown one at a time (never stacked); buttons disable while working; rows already answered on another device are handled gracefully and close the popup. |
| **Accept / Install** | Matches local profiles by `loader` + `mc_version`. **1 match:** downloads from the private `mods` bucket and saves into that profile's folder. **0 matches:** *No profile for `<loader> <version>`* dialog with **Create & Install** (pick a folder, create profile named `<Loader> <mcVersion>`, install). **2+ matches:** picker dialog. After a successful install the recipient row is set to `accepted` with `responded_at`. |
| **Reject** | Sets the recipient row to `rejected` with `responded_at`; nothing is downloaded. If the row was already answered elsewhere, the UI says so instead of overwriting it. |
| **Auto-cleanup** | After every accept/reject: if no `mod_recipients` row for that `transfer_id` is still `pending`, the file is deleted from Storage (`storage_path`) and `mod_transfers.storage_deleted` is set to `true`. Cleanup failures are a non-fatal warning. A SQL backstop `cleanup_old_mods()` (optional `pg_cron`, every night at 03:15) removes leftovers older than 7 days. |
| **Groups** | Create a group (5-character uppercase invite code from the unambiguous alphabet), **Join by Code** (validates the 5-character code, calls the `join_group_by_code` RPC and refreshes the list), add an existing user by username. Group list and member/status lists refresh live via Realtime. Group detail shows the invite code with a **Copy** button and an owner-only **Regenerate** button (confirm dialog, rotates the code via a unique-code update), members, and every sent mod with each member's **Accepted** / **Rejected** / **Pending** status. |
| **Delete Group** | Only the owner (`created_by == current user`) sees **Delete Group**. A confirmation explains that the group and its memberships are permanently deleted, and that shared mod history stays in the database but is no longer linked to any group (`on delete set null`). On confirm the group is deleted (memberships cascade), Realtime is detached first, the app pops back to Groups, refreshes and shows `Deleted group "<name>".`. |
| **Send Mod** | `.jar` only, non-empty, max **50 MB per file** (checked when picking and again before upload; oversized files show a friendly snackbar + inline message and are never uploaded). Pick **multiple `.jar` files** at once (Android `pickFiles`, desktop multi-select, multi-file drag-and-drop) **or use a whole local Profile** (adds every enabled `.jar`, skips `.jar.disabled`, prefills loader + MC version). Files upload **sequentially** with `Uploading 2/5...` progress and disabled controls; failed files stay selected for retry and successful ones are removed. Manual **Loader**, **Minecraft version**, and recipient: a **Group** (every other member receives each mod; never the sender) or a single **username**. Each file uploads to `mods/<transfer_id>/<file_name>` with its own `mod_transfers` + `pending` `mod_recipients` rows (the same rows as a single send). Windows: drag-and-drop screen. Android: dialog, also opened from inside a group. |
| **History** | AppBar history button opens **Transfer History**: recent sent and received transfers with **Accepted** / **Rejected** / **Pending** badges, sender/recipient (`Sent to @carol · Group` / `Received from @bob`), file name, size, date, loader and MC version. **Clear Old History** (with confirmation) removes only completed records older than 7 days for the current user: own answered `mod_recipients` rows (RLS-protected) and old sent transfers with no pending recipients (Storage object removed first). Pending transfers and anything newer stay. |
| **LAN Session Sharing** | Top card of Group Detail. **No active session:** **Host LAN** opens a clean dialog. **Windows:** Minecraft LAN port (1..65535) + optional note (max 80 chars) + **Start bore Tunnel** (`bore local <port> --to bore.pub`), plus a collapsible **Or share address manually** section (`playit.gg` / `e4mc` / ZeroTier). **Android:** manual `host:port` address + optional note only — never spawns a process. While starting, the card shows a subtle spinner + `Starting bore tunnel...` and buttons are disabled. **Active session:** live `host:port` in selectable monospace text, `Hosted by @username`, optional note, prominent **Copy IP** (clipboard + snackbar), and **Stop Hosting** for the session host or group owner. Realtime insert/update/delete events update or remove the card instantly for every group member. On Windows, `bore.exe` is looked up next to `modsync.exe` first, then on `PATH`; a missing binary fails cleanly with instructions, and a 15 s timeout kills a hung process and shows any stderr excerpt. Stopping, leaving the screen, deleting the group or app exit kills the local `bore.exe`. |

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
    cloud_models.dart        # InboxItem, GroupInfo, GroupMember, GroupTransfer, statuses, TransferHistoryEntry
    lan_session.dart         # LanSession (lan_sessions row) fromJson/toJson/copyWith
  services/
    folder_service.dart      # Phase 1 engine (unchanged): SAF vs dart:io incl. toggleEnabled()
    profile_store.dart       # Local profiles (ChangeNotifier + shared_preferences)
    cloud_service.dart       # Auth / tables / Storage / Realtime / history / LAN sessions / app_config
    lan_tunnel_service.dart  # Windows-only bore.exe lookup, Process.start, 15 s timeout, kill/stop
    inbox_controller.dart    # Shared Inbox list + pending badge count (+ Realtime debounce refresh)
    inbox_actions.dart       # Shared Accept/Reject install, conflict dialog, create-profile, picker, cleanup
    live_popup_queue.dart    # Dedupe (seen recipient row ids) + serial non-stacking popup queue
    realtime_events.dart     # Realtime event model + RealtimeSubscription handle
    update_service.dart      # package_info_plus / device_info_plus / url_launcher wrapper
  utils/
    app_update.dart          # Pure semver compare, URL validation, ABI selection, update resolution
    history.dart             # Pure 7-day retention helpers (cutoff, sort, old completed entries)
    ids.dart                 # UUID v4, invite code generation/normalization/validation
    lan_address.dart         # parseBoreAddress (ANSI-safe), validateLanPort, validateManualLanAddress
  screens/
    auth_screen.dart         # Sign In / Sign Up (invite code only on Sign Up)
    home_shell.dart          # Header (history, updates, sign out), nav, update banner, popup host
    profiles_screen.dart     # Profile list, create / rename-edit / delete (metadata only)
    profile_detail_screen.dart  # One profile: edit/delete + mod files panel
    inbox_screen.dart        # Pending mods, Accept / Reject (uses InboxActions)
    groups_screen.dart       # Groups list, create, Join by Code, live refresh
    group_detail_screen.dart # LAN Session card + Host LAN dialog, invite code, members, mods, Delete Group
    history_screen.dart      # Transfer history + Clear Old History
    send_mod_screen.dart     # Desktop Send Mod page (drag & drop, batch, profile)
  widgets/
    common.dart              # FolderStatusBadge, Tag, InlineMessage, EmptyState
    mod_files_panel.dart     # Shared .jar list (search/filter, refresh, toggle, delete, import)
    profile_form_dialog.dart # Create / edit profile dialog + delete confirmation
    text_prompt_dialog.dart  # Generic single-field dialog (group name, code, username)
    send_mod_form.dart       # Shared Send Mod form (multi-file/profile, progress, recipient)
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
  models_and_utils_test.dart # IDs/invite validation, auth identity, formatting, profiles, history helpers, errors
  app_test.dart              # Phase 2-5 widget flows against an in-memory fake cloud
  app_update_test.dart       # Semver, ABI URL selection, resolveAppUpdate, popup queue
  lan_session_test.dart      # parseBoreAddress, port/address validators, LanSession model, LanTunnelService
  release_signing_test.dart  # Gradle signing/env fallback, .gitignore, CI JDK 21 + secrets, SQL hardening
.github/
  workflows/release.yml      # Builds + publishes the 3 release artifacts (JDK 21, optional keystore secrets)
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
| [`package_info_plus`](https://pub.dev/packages/package_info_plus) | `^10.2.2` | Reads the installed app version (`1.2.0+3`) for the update checker. |
| [`device_info_plus`](https://pub.dev/packages/device_info_plus) | `^13.3.0` | Reads `supportedAbis` on Android to pick arm64 vs armv7 download URL. |
| [`url_launcher`](https://pub.dev/packages/url_launcher) | `^6.3.3` | Opens the matched release download URL with `LaunchMode.externalApplication`. |
| [`material_ui`](https://pub.dev/packages/material_ui) | `^1.1.0` | Official Material 3 widgets/theme package; Flutter 3.47+ deprecated `package:flutter/material.dart` in favour of `package:material_ui/material_ui.dart`. |
| `flutter_launcher_icons` (dev) | `^0.14.4` | Build-time only: generates Android mipmaps/adaptive icons + Windows `.ico`. |

No storage permission plugin is needed: SAF grants replace storage permissions
on Android and Windows paths need none. `assets/icon/*` is build-time only and
is intentionally **not** listed under `flutter: assets:` (zero runtime bloat).

LAN Session Sharing adds **no packages, native plugins, VPN drivers or admin
requirements**: `LanTunnelService` only uses `dart:io` `Process.start()` on
Windows to run the official [`bore`](https://github.com/ekzhang/bore) CLI.
`bore.exe` is **not** bundled by the repository or CI workflow; see
[LAN Session Sharing & `bore.exe`](#lan-session-sharing--boreexe) below for how
to place it next to `modsync.exe` (or on `PATH`). Without it, Windows users get
a friendly message and everyone can still share a manual `playit.gg` / `e4mc` /
ZeroTier address.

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
   its policies are created/updated only when needed. The public user table is
   `public.users_profile` (never a separate `profiles` table).
2. **Phase 5 additions included in the script** (idempotent, non-destructive):
   - New `public.lan_sessions` table: `group_id uuid primary key references
     public.groups(id) on delete cascade`, `host_id uuid not null references
     auth.users(id) on delete cascade`, `address text not null`, `note text`,
     `is_active boolean not null default true`, `updated_at timestamptz not null
     default now()`. One live LAN session per group; deleting a group removes
     its session automatically.
   - Privileges + RLS: `select, insert, update, delete` granted to
     `authenticated` only (revoked from `anon`). Policies:
     - `lan_sessions_select_member`: select only when
       `public.is_group_member(group_id)`.
     - `lan_sessions_insert_host` / `lan_sessions_update_host`: insert/update
       only when `host_id = auth.uid()` **and** the user is a group member.
     - `lan_sessions_delete_host_or_owner`: delete when `host_id = auth.uid()`
       or `public.is_group_owner(group_id)` (the group owner can stop a
       member's session).
   - Realtime: `alter table public.lan_sessions replica identity full;` and a
     guarded `do $$` block that adds `public.lan_sessions` to the
     `supabase_realtime` publication only if it is not already a member
     (idempotent; duplicate-object errors are swallowed). The client
     subscribes with a `group_id = <group>` filter and handles INSERT, UPDATE
     (including `is_active = false`) and DELETE events.
   - Seeds `latest_version = 1.2.0` for fresh databases only.
3. **Phase 4 additions included in the script** (idempotent, non-destructive):
   - `on_auth_user_created` trigger (`public.handle_new_user()`) on
     `auth.users`: on every new auth user it inserts into
     `public.users_profile (id, username)` with
     `split_part(new.email, '@', 1)` and `on conflict (id) do nothing` (plus a
     one-time `on conflict do nothing` backfill for older auth users). The app's
     sign-up step treats a duplicate on its own id as success, so sign-up works
     whether the trigger or the app inserts first.
   - `groups.invite_code`: added with `add column if not exists invite_code text`
     (safe when the column is missing), null-safe backfill of short uppercase
     5-character codes for every existing group, unique constraint
     `groups_invite_code_key`, and a `BEFORE INSERT` trigger
     (`groups_set_invite_code`) that auto-generates a code when omitted and
     upper-cases supplied codes. `generate_group_invite_code()` uses the same
     unambiguous alphabet as the app.
   - `join_group_by_code(p_code text)`: `SECURITY DEFINER` RPC that trims /
     upper-cases the code, returns `null` for empty/unknown codes (never reveals
     which codes exist), inserts `group_members` with
     `on conflict do nothing`, and is executable only by `authenticated` (the
     `groups` RLS still hides invite codes from non-members).
   - `mod_recipients_delete_own_history` RLS policy + `delete` privilege on
     `mod_recipients`, limited to `recipient_id = auth.uid() and status <>
     'pending'`, which powers **Clear Old History** for received rows. Sent
     history uses the existing owner-only `mod_transfers` delete policy.
   - Commented operating notes in the script for **rotating
     `app_config.invite_code`** and **setting the Storage bucket file size
     limit** (the bucket upsert re-applies `file_size_limit = 52428800` = 50 MB
     on every run; Dashboard → Storage → mods → Settings also works).
   - Seeds `latest_version = 1.1.0` and Phase 4 notes with `on conflict (key) do
     nothing` (keeps existing values; the Phase 5 seed above sets `1.2.0` on a
     fresh database).
4. **Phase 3 additions still included** (also safe to re-run):
   - Seeds `app_config` keys (only if missing):
     `latest_version`, `update_notes`,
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
5. **Verify Realtime is active** in the SQL Editor:
   ```sql
   select schemaname, tablename
   from pg_publication_tables
   where pubname = 'supabase_realtime'
   order by tablename;
   -- expect: group_members, groups, lan_sessions, mod_recipients, mod_transfers
   ```
   Also check Database → Replication/Realtime shows these tables enabled.
6. **Rotate the server sign-up invite code** (recommended; the seeded value is
   `MODSYNC`):
   ```sql
   update public.app_config set value = 'YOUR-NEW-SECRET-CODE' where key = 'invite_code';
   ```
   Existing accounts keep signing in; only new Sign Ups compare against this
   row. Rotate it again whenever it leaks or after a batch of sign-ups. Group
   invite codes are separate (`groups.invite_code`, rotated from the group
   detail screen by the owner via **Regenerate**).
7. **Storage bucket file size limit:** the script sets the private `mods` bucket
   to `file_size_limit = 52428800` (50 MB) on every run. To change or re-apply
   it manually: Dashboard → Storage → mods → Settings, or
   `update storage.buckets set file_size_limit = 52428800 where id = 'mods';`.
   The app also rejects files over `AppConfig.maxModFileBytes` (50 MB) before
   uploading.
8. **Publishing an update:** push a `v1.2.0` tag (the release workflow builds
   the 3 artifacts and publishes them), then in SQL:
   ```sql
   insert into public.app_config (key, value) values
     ('latest_version', '1.2.0'),
     ('update_notes', 'Phase 5: LAN Session Sharing with bore tunnel and manual fallback.'),
     ('update_url_android_arm64', 'https://github.com/<you>/<repo>/releases/latest/download/app-arm64-v8a-release.apk'),
     ('update_url_android_armv7', 'https://github.com/<you>/<repo>/releases/latest/download/app-armeabi-v7a-release.apk'),
     ('update_url_windows', 'https://github.com/<you>/<repo>/releases/latest/download/modsync-windows-x64.zip')
   on conflict (key) do update set value = excluded.value;
   ```
   Users on older builds see `Update Available: v1.2.0` on next launch. Bump
   `version:` in `pubspec.yaml` too.
9. **Email provider:** synthetic addresses look like `name@modsync.local` and
   cannot receive mail, so **Confirm email** must be off. Keep Email enabled.
10. **Probe user:** a throwaway auth user (`modsync_probe_a1@modsync.local`,
    PIN `0000`) was created while checking the backend earlier. It owns no app
    data and can be deleted under Authentication → Users.

### Tables

| Table | Columns |
| --- | --- |
| `app_config` | `key` (PK), `value`, `created_at` — `invite_code` + update checker keys |
| `users_profile` | `id` (PK, = `auth.uid()`), `username` (unique, case-insensitive), `created_at` — auto-filled by the `on_auth_user_created` trigger |
| `groups` | `id`, `name`, `invite_code` (unique, uppercase, auto-generated 5 chars), `created_by` (`on delete cascade` references), `created_at` |
| `group_members` | `group_id` (`on delete cascade`), `user_id`, `created_at`, PK `(group_id, user_id)` |
| `mod_transfers` | `id`, `sender_id`, `group_id` (nullable, `on delete set null`), `file_name`, `file_size`, `loader`, `mc_version`, `storage_path`, `storage_deleted` (default `false`), `created_at` |
| `mod_recipients` | `id`, `transfer_id` (`on delete cascade`), `recipient_id`, `status` (`pending` / `accepted` / `rejected`), `responded_at`, `created_at`, unique `(transfer_id, recipient_id)` |
| `lan_sessions` | `group_id` (PK, `on delete cascade` → `groups`), `host_id` (`on delete cascade` → `auth.users`), `address` (public `host:port`), `note` (optional, max 80 chars in app), `is_active` (default `true`), `updated_at` (default `now()`) — one live LAN session per group |

### Security model (`supabase/schema.sql`)

- RLS is enabled on every table. `app_config` is read-only for `anon` +
  `authenticated`. `users_profile` is readable by signed-in users and writable
  only for the own row. `groups` are visible only to members/owner.
- `SECURITY DEFINER` helpers (`is_group_member`, `is_group_owner`,
  `is_transfer_sender`, `can_view_transfer`, `join_group_by_code`,
  `handle_new_user`, `cleanup_old_mods`) keep policies non-recursive or run
  privileged maintenance. `join_group_by_code(text)` is the only way the app
  joins a group; it is revoked from `public`/`anon` and granted to
  `authenticated`.
- `handle_new_user()` (bound to `on_auth_user_created` on `auth.users`) is
  `SECURITY DEFINER` with `set search_path = public` and inserts the matching
  `users_profile` row with `on conflict (id) do nothing`; execute is revoked
  from `public`/`anon`/`authenticated`.
- `mod_transfers` / `mod_recipients` are visible only to transfer participants
  (sender, recipients, or the destination group's members). Only the sender
  creates recipient rows; recipients update only `status` + `responded_at` on
  their own pending row; participants flip `storage_deleted` and delete the
  Storage object for cleanup. Recipients may delete only their own **answered**
  `mod_recipients` rows (`mod_recipients_delete_own_history`), which powers
  Clear Old History; pending rows can never be deleted that way.
- Only `groups.created_by` can update (including regenerating `invite_code`) or
  delete a group (RLS policies); the app hides Regenerate/Delete Group from
  everyone else.
- `lan_sessions` is visible only to group members (`is_group_member`). Insert
  and update require group membership **and** `host_id = auth.uid()`, so a
  member can never publish or edit a session as someone else. Delete is allowed
  for the session host or the group's owner (`is_group_owner`). `anon` has no
  access.
- Storage bucket `mods` is **private**; object keys are
  `<transfer_id>/<file_name>`. Upload requires a session; read/delete require
  being a participant of the owning transfer.
- Realtime respects the same RLS policies. The Inbox listens to
  `mod_recipients` filtered by `recipient_id = current user`; Groups listens to
  `groups` + `group_members`; Group Detail listens to `mod_transfers` for that
  group + `mod_recipients` + `lan_sessions` filtered by `group_id`. All channels are unsubscribed on screen dispose,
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
  `auth.signInWithPassword` if needed → insert `users_profile`. The
  `on_auth_user_created` trigger normally creates that row first from the auth
  email, so a `23505` duplicate on the user's **own id/name** is treated as
  success instead of a taken name. Duplicate names show *"That name is already
  taken"*. Any other failed profile insert signs the fresh session out again.
- `supabase_flutter` persists the session; Sign Out clears it even when offline
  and cancels all Realtime channels.

### Inbox → install

1. Accept looks for local profiles whose `loader` + `mcVersion` equal the
   transfer's (case-insensitive, trimmed).
2. **0 matches** → dialog `No profile for <Loader> <version>` → **Create &
   Install** → folder picker → profile named `<Loader> <mcVersion>` is created
   → install continues. **1 match** → install directly. **2+** → profile picker.
3. Install checks folder access (`FolderService.fixed(folder).checkAccess()`),
   then lists the folder for a same-name file (case-insensitive). If one
   exists, a Material 3 dialog offers **Overwrite / Keep Existing / Cancel**:
   - **Overwrite**: downloads the bytes, deletes the existing file (re-listing
     right before the delete) and saves the incoming file under the original
     name (no ` (1)` suffix).
   - **Keep Existing**: leaves the existing file untouched, does not download,
     answers the transfer as `accepted` and runs cleanup.
   - **Cancel**: nothing is changed and the transfer stays `pending`.
   With no conflict, the bytes are downloaded from `mods` and saved via
   `saveBytes`; then the recipient row is set to `accepted` + `responded_at`
   with a pending guard. If the server write reports the row already answered,
   the outcome is "handled elsewhere" (saved copy reported, no overwrite).
4. Cleanup reads the recipient rows; if none is `pending`, it removes the
   Storage object and sets `storage_deleted = true`. Only the final recipient
   triggers this; a cleanup failure is appended to the snackbar and never
   undoes the answer.

### Groups, Delete Group, Send Mod and rollback

- Creating a group generates a 5-char code from an unambiguous alphabet (no
  `0/O/1/I`), retries on collision, and adds the creator as first member
  (deleting the group again if that insert fails).
- Joining: **Join by Code** validates the trimmed/upper-cased code with
  `inviteCodeValidationMessage` (required, exactly 5 characters), then calls
  `rpc('join_group_by_code', p_code: ...)`; inline errors keep the dialog open,
  a successful join shows `Joined "<name>".` and refreshes the list.
- **Invite code UI**: group detail always shows the code with a **Copy** button
  (clipboard + `Invite code XXXXX copied.`). Owners additionally see
  **Regenerate**: a confirmation explains the old code stops working
  immediately, then `CloudService.regenerateInviteCode` updates `groups` with a
  fresh generated code (retrying on `23505` collisions) filtered by id + owner,
  updates the header immediately and shows `Invite code changed to XXXXX.`.
  Non-owners never see Regenerate.
- **Delete Group** is shown only when `created_by == currentUser.id`. The
  confirmation explains that the group, its memberships and invites are
  permanently removed, while shared mod history (`mod_transfers`) stays in the
  database with `group_id` set to `null` (`on delete set null`). On confirm the
  screen detaches Realtime first, deletes the group, pops back to Groups with
  the deleted name, the list refreshes and shows `Deleted group "<name>".`.
  Failures re-subscribe and show `Could not delete group: …`.
- Send Mod validates `.jar`, non-empty, ≤ 50 MB **per file** both when adding
  files (inline message + `Too large: each mod can be at most 50 MB.` snackbar,
  nothing added) and again after reading the bytes before upload. It resolves
  recipients (group members minus sender, or one username; self-send rejected),
  uploads to `mods/<transfer_id>/<file_name>`, inserts the transfer and pending
  rows. On a DB insert failure the uploaded object and transfer row are removed
  again. On Windows the form is the Send Mod rail tab; on Android it is a
  dialog (also opened from Group Detail).
- **Batch / profile send**: choose several `.jar` files at once
  (`Saf.pickFiles` on Android, `openFiles` on desktop, multi-file drag & drop)
  or pick **Use Profile** to load every enabled `.jar` of a local profile
  (`.jar.disabled` files are skipped, loader + MC version are prefilled, folder
  access is checked with `FolderService.fixed`). Each file uploads sequentially
  through the normal `sendMod` path, so every file gets its own clean
  `mod_transfers` + `mod_recipients` rows; the UI shows `Uploading 2/5...` with
  the current file name, a linear progress bar and disabled pick/remove/input
  controls. Successful files are removed from the selection, failed ones stay
  with their error inline, and the snackbar summarizes the batch
  (`Sent 3 mods to …`).

### Profiles, mod files and history (Phase 4)

- **Profiles**: create/edit uses `ProfileFormDialog` (name, loader, MC version,
  mods folder). Both the profile list card menu (**Rename / Edit**, **Delete**)
  and the detail screen (pencil + overflow **Delete profile**) share
  `confirmDeleteProfile`, whose copy explains that only ModSync metadata is
  removed and the mods folder is never touched. Deleting calls
  `ProfileStore.remove` only.
- **Mod files search/filter**: `ModFilesPanel` adds a search field (case-
  insensitive substring on the file name, with a clear button) and
  All / Enabled / Disabled filter chips; the header tag shows `visible/total`
  while filtering. Toggling Enabled/Disabled still uses
  `FolderService.toggleEnabled`, which renames `.jar` ↔ `.jar.disabled` through
  SAF on Android and `dart:io` `File.rename` on Windows (refusing to overwrite).
- **Transfer History**: AppBar history button → `HistoryScreen`, which loads
  `CloudService.fetchTransferHistory()` (my `mod_recipients` rows joined in
  Dart with `mod_transfers` + sender usernames; my `mod_transfers` joined with
  their recipients + recipient usernames + optional group name, one entry per
  recipient, sorted newest first, max 60). Cards show Sent to / Received from,
  group name when present, file name, size, date, loader, MC version and an
  Accepted / Rejected / Pending badge.
- **Clear Old History**: confirmation → `CloudService.clearOldHistory()`
  (default 7 days, `historyRetention` in `lib/utils/history.dart`):
  1. Received: selects my `mod_recipients` rows with `status <> 'pending'` and
     `created_at < cutoff`, then deletes them in batches of 100 by id (RLS
     policy `mod_recipients_delete_own_history` enforces own + answered).
  2. Sent: selects my old `mod_transfers`, checks their recipient rows
     server-side, skips any transfer that still has a pending row, otherwise
     removes the Storage object first (so the delete policy still sees the
     transfer) and deletes the transfer row (cascading its answered
     recipient rows). If Storage removal fails the row is left for the
     `cleanup_old_mods` backstop.
  Partial failures remove what they can and only throw when nothing was cleared
  and an error occurred. Pure helpers (`historyCutoff`, `isHistoryOlderThan`,
  `sortHistoryNewestFirst`, `oldHistoryEntries`) are unit-tested.
- **Background notifications (not included):** ModSync has **no
  Firebase/FCM** integration. Live popups and the Inbox badge come from
  Supabase Realtime and only work while the app process is running with a
  connection (Android may drop the socket in the background and catches up on
  resume). True closed-app push notifications require a future phase adding
  Firebase Cloud Messaging (or another push provider) plus a server-side send
  trigger/Edge Function; they are intentionally out of scope for v1.2.0.

### LAN Session Sharing & `bore.exe`

- **Card states (`group_detail_screen.dart`):** the LAN Session card is the
  first card on Group Detail.
  - *No active session:* **Host LAN** opens the Host LAN Session dialog.
  - *Starting:* subtle spinner + `Starting bore tunnel...` (or
    `Sharing LAN address...` for manual), buttons disabled to prevent
    double-taps.
  - *Active:* selectable monospace `host:port`, `Hosted by @username` (resolved
    via `users_profile`, falling back to `unknown` when unavailable), optional
    note, **Copy IP** (clipboard + `LAN address <addr> copied.` snackbar), and
    **Stop Hosting** shown only to the session host or the group owner.
  - *Checking:* initial fetch shows `Checking for LAN session...`; a fetch error
    is shown inline without blocking manual sharing.
- **Host dialog:** on **Windows** it shows the Minecraft LAN port (`e.g. 54321`,
  validated 1..65535), an optional note (max 80 chars) and **Start bore
  Tunnel**, plus a collapsible **Or share address manually** section
  (`playit.gg / e4mc / ZeroTier`). On **Android** it only shows the manual
  `host:port` address + optional note. Manual addresses are trimmed, reject
  empty input, internal spaces/newlines and bad ports/hosts, and accept domain,
  IPv4 and bracketed IPv6 `host:port` forms.
- **`LanTunnelService` (`lib/services/lan_tunnel_service.dart`):**
  - Windows only: Android / non-Windows never calls `Process.start()` and
    returns a friendly "only available on Windows" message.
  - Runs `bore local <port> --to bore.pub` using `dart:io` `Process.start()`
    (no VPN driver, no admin rights, no native plugin).
  - Binary lookup order on Windows: (1) `bore.exe` in the same directory as
    `Platform.resolvedExecutable` (`modsync.exe`), (2) `bore.exe` / `bore` on
    `PATH`. If missing it fails cleanly:
    `bore.exe was not found. Place bore.exe next to modsync.exe (or on your PATH)...`
    and reminds the user they can paste a manual `playit.gg` / `e4mc` /
    ZeroTier address instead.
  - Parses `bore.pub:<port>` from stdout **or** stderr with
    `parseBoreAddress` (case-insensitive, ANSI color/OSC codes stripped, port
    must be 1..65535).
  - 15-second timeout: kills the hung child and reports any stderr excerpt;
    early exits report the exit code + stderr excerpt.
  - Cleanup: `stop()` calls `process.kill()` and resets state. Cleanup is wired
    to **Stop Hosting**, navigating away (`dispose`), deleting the group,
    `AppLifecycleState.detached`, and when Realtime reports that the session
    disappeared. If the screen vanishes while a start is still in flight, the
    process/row are cleaned up as soon as the start resolves.
- **Cloud + Realtime (`cloud_service.dart`):** `fetchLanSession(groupId)`,
  `startLanSession({groupId, address, note})` (validates input, upserts with
  `onConflict: 'group_id'`, `host_id = auth.uid()`, sets `is_active = true` and
  `updated_at = now()`), `stopLanSession(groupId)` (deletes the row; allowed
  for host or group owner by RLS) and `subscribeToLanSession(groupId, onSession)`
  (Supabase Realtime channel on `public.lan_sessions` filtered by
  `group_id = <group>`; INSERT/UPDATE pass the parsed session or `null` when
  `is_active = false`; DELETE passes `null`). Cards appear/disappear instantly
  for all members without a manual refresh; pull-to-refresh/resume still
  re-fetches the row.
- **Manual fallback (all platforms):**
  - **playit.gg:** create a TCP tunnel to your local Minecraft LAN port, copy
    the public `host:port` it gives you, then Group Detail → **Host LAN** →
    manually share that address (on Windows expand *Or share address
    manually*; on Android it is the only mode).
  - **e4mc:** open your singleplayer world with the e4mc mod; it prints a
    public `host:port` in chat — paste it into the same manual field.
  - **ZeroTier:** join the same ZeroTier network, then share
    `<your-zeroTier-IP>:<lan-port>` (e.g. `10.147.20.5:54321`) manually.
  - For all manual options, start Minecraft → **Open to LAN**, note the port in
    chat, start your tunnel app, then share the public address here.

### Where to place `bore.exe` (Windows packaging)

```text
Windows release folder (unzip modsync-windows-x64.zip):
  modsync.exe
  bore.exe        <-- optional: place the official bore Windows binary here
  *.dll
  data\
```

- **`bore.exe` is not bundled** by the repository or the GitHub Actions
  workflow (`.github/workflows/release.yml` is intentionally unchanged: no
  fragile download URL and no build-breaking failure when the binary is
  missing). The Windows zip still builds and runs exactly as before; without
  `bore.exe`, Windows **Start bore Tunnel** shows the friendly missing-binary
  message and manual address sharing still works.
- To enable the built-in tunnel on Windows, download the official `bore`
  Windows release (`bore.exe`) from
  <https://github.com/ekzhang/bore/releases>, then either:
  1. place `bore.exe` next to `modsync.exe` inside the extracted Windows release
     folder (preferred), or
  2. put `bore.exe` somewhere on the system `PATH`.
- `bore` only makes an outbound TCP connection to `bore.pub`; no router port
  forwarding, firewall rule, admin privileges or VPN adapter is required.
- If Windows was force-killed (e.g. Task Manager) a `bore.exe` child could
  remain: end it in Task Manager or run `taskkill /IM bore.exe /F`. Normal
  **Stop Hosting**, leaving Group Detail, closing the app, or deleting the group
  kills it automatically.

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

Prerequisites: Flutter 3.50+ (Dart 3.14+), Android SDK with API 36 and JDK 17+
for local Android builds, and — for Windows — Visual Studio 2022 with **Desktop
development with C++**. CI builds Android with **JDK 21**.

Android toolchain (kept in sync with Flutter's app template):

| Tool | Version | Where |
| --- | --- | --- |
| Gradle | 9.5.0 (`-all` distribution) | `android/gradle/wrapper/gradle-wrapper.properties` |
| Android Gradle Plugin | 9.3.1 | `android/settings.gradle.kts` |
| Kotlin (KGP) | 2.4.20 | `android/settings.gradle.kts` |
| Java / `jvmTarget` (local compile) | 17 | `android/app/build.gradle.kts` |
| JDK (GitHub Actions) | 21 (Temurin) | `.github/workflows/release.yml` (`actions/setup-java@v6`) |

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
- **Release signing:** `android/app/build.gradle.kts` builds a `release`
  signing config from four values, read from environment variables first and
  then from `android/key.properties` (never committed; `*.jks`, `*.keystore` and
  `android/key.properties` are in `.gitignore`):

  | Env var | `key.properties` key |
  | --- | --- |
  | `ANDROID_KEYSTORE_PATH` | `storeFile` (absolute, or relative to `android/app`) |
  | `ANDROID_KEYSTORE_PASSWORD` | `storePassword` |
  | `ANDROID_KEY_ALIAS` | `keyAlias` |
  | `ANDROID_KEY_PASSWORD` | `keyPassword` |

  If none of the four values are present the release build falls back to the
  **debug** signing config, so local `flutter run --release` / `flutter build`
  keep working out of the box. If only some are set, Gradle fails fast with
  `Incomplete Android release signing configuration` instead of silently
  shipping a debug-signed APK. To sign locally, create `android/key.properties`
  (or set the env vars) and run the same build command. To sign in CI, add
  these repository secrets: `ANDROID_KEYSTORE_BASE64` (base64 of the `.jks`,
  e.g. `base64 -w0 upload-keystore.jks`), `ANDROID_KEYSTORE_PASSWORD`,
  `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`. The Android job decodes the
  keystore to `$RUNNER_TEMP/modsync-release.jks`, exports the four `ANDROID_*`
  variables via `$GITHUB_ENV` and builds; without `ANDROID_KEYSTORE_BASE64` it
  logs a notice and falls back to debug signing.
- `flutter build apk`/`flutter build windows` are intentionally not run locally
  during development on this machine; GitHub Actions produces all three release
  artifacts.
- The Windows release folder (`build\windows\x64\runner\Release\`) must be
  shipped as a whole (`modsync.exe` + DLLs + `data\`). Optionally place the
  official `bore.exe` next to `modsync.exe` before zipping to enable the
  built-in tunnel (see [Where to place `bore.exe`](#where-to-place-boerexe-windows-packaging)).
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
  (`actions/checkout@v7`, `actions/setup-java@v6`, JDK **21**). These asset
  names match the seeded `app_config` URLs. The Android job decodes
  `secrets.ANDROID_KEYSTORE_BASE64` for release signing (debug fallback when the
  secret is absent). The Android command is a plain
  `flutter build apk --release --split-per-abi` — Flutter 3.50 enforces its own
  minimum Gradle/AGP/Kotlin versions, so no validation-bypass flag is passed.
  The workflow is unchanged by LAN Session Sharing and does **not** download or
  bundle `bore.exe` (no fragile external URL; the Windows zip keeps working
  without it and users can drop `bore.exe` next to `modsync.exe`).

## Tests

`flutter test` runs 124 tests without touching Supabase, the network or real
plugins:

- `test/folder_service_test.dart` — Phase 1 helpers, test-JAR builder and the
  Windows file-system backend against a temp directory.
- `test/models_and_utils_test.dart` — UUID v4 + invite-code helpers **including
  `inviteCodeValidationMessage`**, auth identity mapping/validation,
  formatting, `ModProfile` JSON round-trip / matching / tolerant decoding,
  `ProfileStore` persistence, `friendlyCloudError` mappings, and Phase 4
  history helpers (`historyCutoff`, `isHistoryOlderThan`,
  `sortHistoryNewestFirst`, `oldHistoryEntries` filtering of pending/fresh/
  pending-transfer rows).
- `test/release_signing_test.dart` — static checks that Gradle reads all four
  `ANDROID_*` env vars or `android/key.properties`, creates a release signing
  config with debug fallback and fail-fast on partial config, keeps R8/resource
  shrinking + proguard, `.gitignore` ignores keystores/`key.properties`, CI uses
  JDK 21 + decodes `ANDROID_KEYSTORE_BASE64` + exports env vars and keeps all
  three artifacts/publishing, pubspec is `1.2.0+3`, and `supabase/schema.sql`
  has the `users_profile` trigger, invite-code backfill/constraint/RPC,
  history delete policy and `lan_sessions` table/grants/RLS/Realtime block.
- `test/lan_session_test.dart` — `parseBoreAddress` (normal stdout/stderr, ANSI
  color/OSC codes, case-insensitivity, invalid/out-of-range ports),
  `validateLanPort`, `validateManualLanAddress` (domain, IPv4, bracketed IPv6,
  newlines/spaces/bad ports/rejections), `LanSession` `toJson`/`fromJson`
  round-trip + tolerant defaults + `copyWith`, and `LanTunnelService` (binary
  lookup order next to `modsync.exe` then `PATH`, missing-binary message,
  non-Windows platform guard never spawning, `bore local <port> --to bore.pub`
  arguments + address parsing + `stop()` kill, 15 s-style timeout with stderr
  excerpt + kill, early exit, invalid port rejection).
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
  manual check messages, and launch failure. Phase 4 flows: overwrite conflict
  Cancel / Keep Existing / Overwrite with real temp files, multi-file batch send
  with `Uploading n/total...` gates and disabled controls, whole-profile batch
  (enabled only, loader/version prefilled), oversized-file snackbar, invite code
  owner Regenerate confirm/cancel + non-owner restriction, profile rename/delete
  (metadata only, real files kept), mod files search/filter + enable/disable
  toggle on disk + delete from detail, and Transfer History badges + Clear Old
  History removing only old completed records. Phase 5 LAN flows: empty LAN
  card → Host LAN dialog → manual address validation/sharing → active card →
  Stop Hosting; active card address/host/note + Copy IP clipboard + non-host
  hides Stop Hosting; session host and group owner both see Stop Hosting;
  Realtime insert/update/inactive updates the card without refetch; Windows
  dialog port validation, collapsible manual fallback and clean missing-`bore.exe`
  failure without spawning/saving; leaving the screen unsubscribes the LAN
  channel.

Not covered by automated tests (needs a real device / backend): SAF folder
pick / `pickFiles` on Android, drag-and-drop events on Windows, live Supabase
Realtime over WebSocket, the update download browser launch, real GitHub
Actions keystore decoding, running `supabase/schema.sql` against the live
database, spawning a real `bore.exe` against `bore.pub`, and end-to-end
Minecraft LAN connectivity through the tunnel.

## Troubleshooting

| Symptom | Cause / fix |
| --- | --- |
| `permission denied for table …` (`42501`) or `relation "public.…" does not exist` (`42P01`) | `supabase/schema.sql` has not been applied. Run it in the SQL Editor. |
| Realtime updates do not arrive / popup never shows | Re-run the Realtime section of `supabase/schema.sql` and verify `pg_publication_tables` lists `mod_recipients`, `mod_transfers`, `groups`, `group_members` (see query above). |
| LAN card never updates live | Re-run `supabase/schema.sql`; confirm `supabase_realtime` lists `lan_sessions` (`select * from pg_publication_tables where tablename = 'lan_sessions';`) and RLS policy `lan_sessions_select_member` exists. |
| *"bore.exe was not found…"* on Windows | Place the official `bore.exe` next to `modsync.exe` (or on `PATH`), or use **Or share address manually** with playit.gg / e4mc / ZeroTier. |
| *"Timed out after 15s waiting for bore…"* | `bore.pub` was unreachable or slow; the child process is killed automatically. Check internet access and retry, or use a manual address. |
| LAN Session button missing / cannot host on Android | Expected: Android never spawns `bore.exe`; only manual address sharing is offered. |
| **Stop Hosting** missing | Only the current session host or the group owner can stop a LAN session. |
| *"Could not start LAN session: … another row violates row-level security"* | Apply the Phase 5 `lan_sessions` policies from `supabase/schema.sql`; only group members can insert/update as themselves. |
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
| `Incomplete Android release signing configuration` | Set all four `ANDROID_*` env vars (or all four `key.properties` keys), or unset them all to use the debug fallback. |
| `Release keystore not found at …` | Fix `ANDROID_KEYSTORE_PATH` / `storeFile`; relative paths resolve against `android/app`. |
| **Regenerate** missing on a group | Only the group owner (`created_by`) can rotate the invite code. |
| Clear Old History says nothing was cleared | Only completed (accepted/rejected) records older than 7 days qualify; pending transfers and newer records stay. |
| Group join says *"No group found with invite code …"* | Codes are 5 characters, trimmed + upper-cased; the invite code may have been regenerated by the owner. |
| No notification when the app is closed | Expected: only Supabase Realtime while the app runs. Closed-app push needs a future FCM/Firebase phase. |

## Out of scope

- iOS / macOS / Linux / Web targets (the app is built and tested for Android
  and Windows).
- Recursive folder browsing, mod metadata parsing, version dependency checks.
- In-app APK download/install (updates open the download URL in the browser).
- Syncing local profiles between devices; profiles stay in `shared_preferences`.
- True background / closed-app push notifications: no Firebase or FCM is
  integrated in v1.2.0. Realtime popups only work while the app is running;
  closed-app notifications require a future Firebase Cloud Messaging (FCM)
  phase with a server-side push sender.
- Real byte-level upload progress or resumable uploads (the batch UI reports
  `Uploading n/total...` per file, and each file is capped at 50 MB).
- Bundling or auto-updating `bore.exe` in the repository/CI (place the official
  binary next to `modsync.exe` or use a manual tunnel); VPN drivers, admin
  privileges, native plugins and UDP/broadcast forwarding are intentionally out
  of scope — LAN Session Sharing only runs a user-space `bore` TCP tunnel or
  shares a manual address.
