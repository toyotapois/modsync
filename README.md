# ModSync — Phase 9 (v1.5.0)

A lightweight, cross-platform Flutter app (**Android + Windows, one codebase**)
for sharing Minecraft mod `.jar` files with friends through Supabase. The UI is
entirely in English, flat Material 3, with no blurs, custom animations or
third-party state-management packages.

Phase 9 (v1.5.0+7) makes **ZeroTier** the primary, recommended LAN hosting and
joining workflow on Android and Windows for **all Minecraft Java versions**:

- **ZeroTier-first Host LAN dialog** — auto-detects a local ZeroTier IPv4
  address (`NetworkInterface.list`, IPv4, no loopback, interface name matching
  `/zerotier|zt/i`), shows a **ZeroTier Connected** badge with the IP (or
  **ZeroTier Not Detected** with a concise note that ZeroTier is free with no
  credit card, works on Wi-Fi & 4G, supports all Minecraft Java versions
  (`1.12.2`, `1.16.4`, ...), and supports Layer 2 LAN discovery), and provides
  a prominent **Install ZeroTier** button.
- **Device-aware ZeroTier install prompt** — Android opens the Google Play
  listing (`Android (Google Play)` → **Open Google Play**), Windows opens the
  official ZeroTier download page (`Windows (PC)` → **Open Download Page**),
  with Cancel / **Download Now** confirmation and a URL fallback snackbar on
  launch failure. The same dialog is available from **Need ZeroTier?**.
- **Editable, persisted LAN inputs** — **ZeroTier IP** (auto-filled, editable),
  **Minecraft LAN Port** (`1..65535`, restored from the last used value), and
  an optional 16-character hex **ZeroTier Network ID** (restored locally and
  shared with the group session in the existing `note` field using a `ZT:` marker
  so no schema migration is required). A live `ip:port` preview and **Test Port**
  button check whether something is listening on `127.0.0.1:<port>` with a
  short TCP connect timeout.
- **Compact firewall help** — a collapsible **Connection timed out? / Firewall
  help** row explains allowing `javaw.exe` (Private & Public) via `firewall.cpl`
  and, on Windows, offers one-tap **Copy PowerShell Fix** for
  `Get-NetConnectionProfile | Where-Object {$_.InterfaceAlias -like "*ZeroTier*"} | Set-NetConnectionProfile -NetworkCategory Private`.
- **Known optional / client-side mod hints** — common client-side mod filenames
  (`AppleSkin`, `JEI`, `Jade`/`Waila`/`Hwyla`, `Mouse Tweaks`, `FullBright`,
  `OptiFine`, `Iris`, `Sodium`, `Rubidium`, `Embeddium`, `EntityCulling`,
  `FerriteCore`, `JourneyMap`, `Xaero`) get a subtle **Optional / Client** badge
  in Required Mods/extras, and a one-tap **Ignore Optional** action saves them
  into the existing `IgnoredModsStore`.
- **Alternative Methods stay available** — the pure-Dart `bore` relay
  status/probe, custom relay override, **Start Tunnel**, and manual
  `playit.gg` / `Tailscale` / custom `host:port` sharing remain collapsed under
  **Alternative Methods (playit.gg / Custom bore relay)**.
- **Batch Windows updater (kept from Phase 8)** — writes and launches a plain
  `apply_update.cmd` via `cmd.exe /c` (no PowerShell script), with bounded
  process-exit polling, `xcopy` retries, timestamped `update.log`, and `/D`
  relaunch.

Phase 8 (v1.4.0+6) introduced the device-aware install prompt, the
collapsed Alternative Methods section, the Tailscale badge/help flow (now
replaced by ZeroTier), and the batch `apply_update.cmd` Windows updater kept
above.

Phase 7 (v1.3.1+5) made built-in `bore` LAN hosting resilient when
`bore.pub:7835` is unavailable:

- **automatic multi-relay fallback** — the tunnel tries relays in order and
  skips unreachable/refused/timed-out relays (each tried at most once), with
  the active relay tracked so **Stop Hosting** and the Android foreground
  notification show the real `<relayHost>:<assignedPort>`;
- **server-configured relays** — optional `app_config.bore_relays` (comma- or
  newline-separated `host:port`), read gracefully via
  `CloudService.fetchConfiguredBoreRelays()` so a missing row or network error
  never breaks hosting; no unverified third-party relay is hardcoded (default
  stays `bore.pub:7835`);
- **custom relay override** — a **Relay Server** section in the Host LAN dialog
  with a live status badge (`Checking...` / `Online (120 ms)` /
  `Offline / Unreachable`), **Recheck**, inline-validated `host:port` input
  (**Save** / **Reset to default**), persisted locally under
  `modsync.custom_bore_relay` (`BoreRelayStore`). Resolution order is custom
  relay → remote `bore_relays` → `bore.pub:7835`;
- **reachability probe** — `probeRelay()` opens and immediately closes a TCP
  socket (3 s default timeout) and reports `RelayProbeResult(relay,
  isReachable, latencyMs, error)`;
- **clearer fallback guidance for older Minecraft Java versions** — when every
  relay fails or the relay status is offline, the UI and tunnel error point to a
  custom relay or **Or share address manually**: `playit.gg` and `Tailscale`
  work on all Minecraft Java versions (including `1.12.2` / `1.16.4`), while
  ZeroTier remains the primary workflow and manual address sharing is never
  blocked by relay status.

Phase 6 delivered the **pure Dart `bore` TCP tunnel client** (`lib/services/bore_client.dart`)
that hosts natively on **BOTH Android and Windows** — no `bore.exe`, no native
plugin, only `dart:io` sockets (`Socket`, `dart:convert`, `dart:async`); the
lightweight **Android Foreground Service** (`TunnelForegroundService.kt` +
`MethodChannel("modsync/tunnel_service")`) that keeps the tunnel alive while
Minecraft is open, with a graceful `POST_NOTIFICATIONS` request and a
battery-optimization note when notifications are denied; optional **Required
Mods** metadata on LAN sessions (`mc_version`, `loader`, `required_mods`) so
friends can compare against a local profile and immediately see **Ready** or
**Missing X / Disabled Y**, with **Copy Missing** and per-mod badges before
joining; **smart mod-prep actions** in the active card: **Enable Disabled (N)**
renames matching `.jar.disabled` files back to `.jar` through `FolderService`,
an **Extras (M)** list lets friends temporarily **Disable Selected** non-required
enabled mods, and **Ignore always (Client-side)** saves a mod locally
(`shared_preferences` key `modsync.client_side_ignored_mods`, case-insensitive)
so it is hidden from future Extras warnings with a manage/unignore dialog; and
**Request Missing** sends a lightweight `lan_mod_request` Realtime broadcast
(`requester_id`, `requester_name`, `missing_mods`) to the host's screen, which
shows `@<name> needs N mods to join LAN: a.jar, b.jar` with **Send Missing
Mods** opening the existing Batch Send form prefilled with matching jars from
the host's profile and targeting the requester (no extra database table).

The LAN Session card stays in Group Detail: hosts use **ZeroTier** as the
primary workflow (auto-detected IP + port + optional Network ID → **Share LAN
Session**) on Android or Windows, or expand **Alternative Methods (playit.gg /
Custom bore relay)** to start the built-in `bore` tunnel through the resolved
relay list or share a manual `playit.gg` / `Tailscale` / custom address
(`host:port`). Everyone in the group sees the live `host:port` address
instantly through Supabase Realtime, with prominent **Copy IP**, a **ZeroTier**
badge, **Copy Network ID** when one was shared, **Need ZeroTier?** help, and
host/owner-only **Stop Hosting**.
`public.lan_sessions` keeps its existing member/host/owner RLS policies,
`replica identity full` and Realtime publication.

Phase 5 delivered the original LAN Session Sharing card + `lan_sessions` table.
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
| **Update banner** | On startup (silent, offline-safe) and on demand, the app reads `app_config` (`latest_version`, `update_notes`, `update_url_*`) and compares versions numerically. If a newer version exists for this platform/ABI, a compact banner **`Update Available: vX.Y.Z`** appears at the top with **Details** and **Dismiss**. **Windows** shows **Update Now**: downloads the zip to `%TEMP%\modsync_update`, extracts it with PowerShell `Expand-Archive -Force`, stops active `bore` tunnels, launches a detached plain batch `apply_update.cmd` through `cmd.exe /c` that waits for ModSync to exit, copies files over the install folder with `xcopy` retries (keeping `bore.exe` and unrelated files), writes a timestamped `update.log`, relaunches `modsync.exe` with `/D` and cleans up only on success, then exits; progress is shown (`Downloading update... 45%`, `Extracting...`, `Restarting...`) and failures offer **Open Download Page** fallback. **Android** keeps **Download Update**, opening the APK URL in the external browser. |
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
| **LAN Session Sharing** | Top card of Group Detail. **No active session:** **Host LAN** opens a scrollable dialog with a primary **ZeroTier** section at the top (auto-detects the local ZeroTier IP on open with **Refresh IP**, **ZeroTier Connected** badge + IP or **ZeroTier Not Detected** badge with a free/no-credit-card, Wi-Fi & 4G, all-Java-versions, Layer 2 LAN discovery hint, **Install ZeroTier** button opening a device-aware Android/Windows confirmation, editable **ZeroTier IP**, optional 16-char hex **ZeroTier Network ID** (restored locally and shared with the group), **Minecraft LAN Port** 1..65535 (restores last-used port), live `ip:port` preview, **Test Port** badge, **Share LAN Session**, compact **Connection timed out? / Firewall help** with one-tap **Copy PowerShell Fix** on Windows, and a 3-step guide), optional note (max 80 chars), and optional **Required Mods** section (load enabled `.jar`s from a local profile, Select All / Clear, compact toggle chips). A collapsed **Alternative Methods (playit.gg / Custom bore relay)** section keeps the **Relay Server** status/probe/custom override, **Start Tunnel** using the pure-Dart `bore` client with automatic fallback, Android `POST_NOTIFICATIONS` + foreground service battery note, and manual `playit.gg` / `Tailscale` / custom address sharing; `playit.gg` and Tailscale work on all Minecraft Java versions including 1.12.2 / 1.16.4. **Active session:** live `host:port` in selectable monospace text, a **ZeroTier** badge, shared **Network ID** with one-tap **Copy Network ID**, `Hosted by @username`, optional note, `loader` / `Minecraft <version>` badges, prominent **Copy IP** (clipboard + snackbar), **Need ZeroTier?** device-aware install prompt, and **Stop Hosting** for the session host or group owner. If **Required Mods** are set, an expandable section shows the host's required mods, a local profile picker (defaulting to matching `mcVersion` + `loader`, else the first profile), a **Ready** badge (green) or **Missing X / Disabled Y** badge (red/amber) with per-mod badges, subtle **Optional / Client** labels for known client-side mods, **Ignore Optional** (saves matching optional mods to the ignored store in one tap), **Enable Disabled (N)** (renames matching `.jar.disabled` back to `.jar` via `FolderService` and refreshes), **Copy Missing** (missing + disabled names copied to the clipboard), **Request Missing** (sends `lan_mod_request` to the host over Realtime), and an **Extras (M)** list of optional non-required enabled mods with checkboxes + **Disable Selected** and per-mod **Ignore always (Client-side)** (persisted locally, hidden from future warnings, manageable/unignorable in a dialog). The host's active card shows `@<name> needs N mods to join LAN: …` with **Send Missing Mods** opening Batch Send prefilled with the matching jars from the host profile and the requester as username recipient. Realtime insert/update/delete events update or remove the card instantly for every member. Unexpected tunnel disconnects stop the foreground service, clear the local session, best-effort delete the host's `lan_sessions` row and show a snackbar. Works for **Minecraft Java Edition (TCP)** only; manual fallback is the only way to share UDP/other tunnels. |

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
    lan_session.dart         # LanSession (+ mcVersion, loader, requiredMods) fromJson/toJson/copyWith
    lan_mod_request.dart     # Realtime lan_mod_request payload model (requester + missing mods)
    send_mod_prefill.dart    # Host "Send Missing Mods" prefill (recipient, profile, only files)
  services/
    folder_service.dart      # Phase 1 engine (unchanged): SAF vs dart:io incl. toggleEnabled()
    profile_store.dart       # Local profiles (ChangeNotifier + shared_preferences)
    ignored_mods_store.dart  # Local case-insensitive Client-side ignored mods (ChangeNotifier + prefs)
    cloud_service.dart       # Auth / tables / Storage / Realtime / history / LAN sessions / mod requests / app_config + bore_relays
    bore_client.dart         # Pure Dart bore protocol client + probeRelay (TCP control + raw proxy piping, no bore.exe)
    bore_relay_store.dart    # Local custom relay persistence (modsync.custom_bore_relay)
    lan_defaults_store.dart  # Local last-used LAN port + ZeroTier Network ID persistence
    android_tunnel_foreground_service.dart # MethodChannel("modsync/tunnel_service") Dart wrapper
    lan_tunnel_service.dart  # Hosts pure-Dart tunnels on Android + Windows with relay fallback, activeRelay, FGS hook, static stopAllActive
    inbox_controller.dart    # Shared Inbox list + pending badge count (+ Realtime debounce refresh)
    inbox_actions.dart       # Shared Accept/Reject install, conflict dialog, create-profile, picker, cleanup
    live_popup_queue.dart    # Dedupe (seen recipient row ids) + serial non-stacking popup queue
    realtime_events.dart     # Realtime event model + RealtimeSubscription handle
    update_service.dart      # package_info_plus / device_info_plus / url_launcher wrapper
    windows_updater_service.dart # Windows one-click zip updater (dart:io HttpClient + Expand-Archive + batch apply_update.cmd via cmd.exe /c)
  utils/
    app_update.dart          # Pure semver compare, URL validation, ABI selection, update resolution
    history.dart             # Pure 7-day retention helpers (cutoff, sort, old completed entries)
    ids.dart                 # UUID v4, invite code generation/normalization/validation
    lan_address.dart         # parseBoreAddress, validateLanPort, validateManualLanAddress, Required Mods sanitize/compare
    bore_relay.dart          # BoreRelay model, parseBoreRelay/list, validateBoreRelay, resolveBoreRelays, defaultBoreRelay
    zerotier_helper.dart     # ZeroTier URLs/targets, Network ID/IP validation, interface detection, port test, note marker, buildLanAddress
    optional_mods_helper.dart # Known client-side / optional mod filename hints
  screens/
    auth_screen.dart         # Sign In / Sign Up (invite code only on Sign Up)
    home_shell.dart          # Header (history, updates, sign out), nav, update banner, popup host
    profiles_screen.dart     # Profile list, create / rename-edit / delete (metadata only)
    profile_detail_screen.dart  # One profile: edit/delete + mod files panel
    inbox_screen.dart        # Pending mods, Accept / Reject (uses InboxActions)
    groups_screen.dart       # Groups list, create, Join by Code, live refresh
    group_detail_screen.dart # LAN Session card + Host LAN dialog + Required Mods compare, invite code, mods, Delete Group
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
  app_test.dart              # Phase 2-8 widget flows against an in-memory fake cloud
  app_update_test.dart       # Semver, ABI URL selection, resolveAppUpdate, popup queue
  bore_client_test.dart      # Pure-Dart bore client + relay probe/fallback against local mock sockets (framing, piping, stop)
  lan_session_test.dart      # Validators, LanSession model, Required Mods sanitize/compare + extras, ignored store, relay parsing/store, LanTunnelService
  zerotier_helper_test.dart  # ZeroTier targets, Network ID/IP validation, buildLanAddress, note encoding + interface helpers
  optional_mods_helper_test.dart # Client-side/optional mod matching vs unrelated gameplay mods
  windows_updater_service_test.dart # Windows self-updater root/batch script/guard/pipeline + LAN exit hooks
  release_signing_test.dart  # Gradle signing/env fallback, .gitignore, CI JDK 21 + secrets, SQL + Android FGS
.github/
  workflows/release.yml      # Builds + publishes the 3 release artifacts (JDK 21, optional keystore secrets)
android/, windows/           # Platform runners (app title/branding: ModSync; Kotlin TunnelForegroundService)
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
| [`package_info_plus`](https://pub.dev/packages/package_info_plus) | `^10.2.2` | Reads the installed app version (`1.5.0+7`) for the update checker. |
| [`device_info_plus`](https://pub.dev/packages/device_info_plus) | `^13.3.0` | Reads `supportedAbis` on Android to pick arm64 vs armv7 download URL. |
| [`url_launcher`](https://pub.dev/packages/url_launcher) | `^6.3.3` | Opens the matched release download URL and the device-aware ZeroTier download URL with `LaunchMode.externalApplication`. |
| [`material_ui`](https://pub.dev/packages/material_ui) | `^1.1.0` | Official Material 3 widgets/theme package; Flutter 3.47+ deprecated `package:flutter/material.dart` in favour of `package:material_ui/material_ui.dart`. |
| `flutter_launcher_icons` (dev) | `^0.14.4` | Build-time only: generates Android mipmaps/adaptive icons + Windows `.ico`. |

No storage permission plugin is needed: SAF grants replace storage permissions
on Android and Windows paths need none. `assets/icon/*` is build-time only and
is intentionally **not** listed under `flutter: assets:` (zero runtime bloat).

LAN Session Sharing adds **no packages, native plugins, VPN drivers or admin
requirements**. The tunnel is implemented in pure Dart (`lib/services/bore_client.dart`)
using only `dart:io` sockets; **no `bore.exe` is needed** on Windows or Android,
and the repository/CI workflow do not download or bundle one. On Android, a
minimal native Kotlin foreground service (`TunnelForegroundService.kt`) is
registered directly in `MainActivity.kt` through the existing Flutter embedding
(`MethodChannel("modsync/tunnel_service")`), so there is no new dependency. The
pure Dart tunnel forwards **Minecraft Java Edition TCP** connections only;
relay fallback uses only `dart:io` sockets, `shared_preferences` and the
existing Supabase client. ZeroTier support likewise adds no packages or VPN
code: the app only detects a local ZeroTier IPv4 address via `dart:io`, tests a
local LAN port with a short TCP connect, and opens the official ZeroTier
download page / Google Play listing with the existing `url_launcher`. Manual
`playit.gg` / `Tailscale` / custom address and the `bore` tunnel remain
available under **Alternative Methods** on every platform (`playit.gg` and
Tailscale work on older Minecraft Java versions too, including 1.12.2 /
1.16.4). Optional client-side mod hints use only a small pure-Dart keyword list.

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
2. **Phase 5/6 LAN Session additions included in the script** (idempotent,
   non-destructive):
   - New `public.lan_sessions` table: `group_id uuid primary key references
     public.groups(id) on delete cascade`, `host_id uuid not null references
     auth.users(id) on delete cascade`, `address text not null`, `note text`,
     `is_active boolean not null default true`, `updated_at timestamptz not null
     default now()`. One live LAN session per group; deleting a group removes
     its session automatically.
   - Phase 6 columns (safe for existing Phase 5 tables via
     `alter table public.lan_sessions add column if not exists ...`):
     `mc_version text`, `loader text`, and
     `required_mods jsonb not null default '[]'::jsonb`. An idempotent
     `do $$` block adds check constraint
     `lan_sessions_required_mods_is_array` (`jsonb_typeof(required_mods) =
     'array'`). Existing rows default to `null` / `[]` and stay compatible.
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
   - Seeds `latest_version = 1.5.0` and Phase 9 update notes for fresh
     databases only. (Network IDs are shared inside the existing `note` column
     using a `ZT:<16-hex>` marker, so no schema migration is required.)
   - **Phase 7 (v1.3.1) optional `bore_relays` seed:** adds
     `('bore_relays', 'bore.pub:7835')` with `on conflict (key) do nothing`.
     The value is a comma- or newline-separated list of `host:port` relays
     tried in order by the built-in tunnel; the app skips invalid entries and
     never hardcodes unverified third-party relays. Edit the row to add your own
     relays, or delete/unset it to fall back to the built-in default. If the
     row is missing or unreachable, hosting still works with the custom relay
     or `bore.pub:7835`.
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
     nothing` (keeps existing values; the Phase 5/7/9 seed above sets `1.5.0`
     on a fresh database).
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
8. **Publishing an update:** push a `v1.5.0` tag (the release workflow builds
   the 3 artifacts and publishes them), then in SQL:
   ```sql
   insert into public.app_config (key, value) values
     ('latest_version', '1.5.0'),
     ('update_notes', 'Phase 9: ZeroTier is now the primary LAN hosting method across Android and Windows (Wi-Fi and 4G, all Minecraft Java versions), with optional Network ID sharing/persistence, local port test + Windows firewall helper, optional client-side mod hints with one-tap Ignore Optional, and bore relay/custom relay and manual playit.gg / Tailscale fallbacks under Alternative Methods.'),
     ('update_url_android_arm64', 'https://github.com/<you>/<repo>/releases/latest/download/app-arm64-v8a-release.apk'),
     ('update_url_android_armv7', 'https://github.com/<you>/<repo>/releases/latest/download/app-armeabi-v7a-release.apk'),
     ('update_url_windows', 'https://github.com/<you>/<repo>/releases/latest/download/modsync-windows-x64.zip')
   on conflict (key) do update set value = excluded.value;
   ```
   Users on older builds see `Update Available: v1.5.0` on next launch. Bump
   `version:` in `pubspec.yaml` too (`1.5.0+7`).
9. **Email provider:** synthetic addresses look like `name@modsync.local` and
   cannot receive mail, so **Confirm email** must be off. Keep Email enabled.
10. **Probe user:** a throwaway auth user (`modsync_probe_a1@modsync.local`,
    PIN `0000`) was created while checking the backend earlier. It owns no app
    data and can be deleted under Authentication → Users.

### Tables

| Table | Columns |
| --- | --- |
| `app_config` | `key` (PK), `value`, `created_at` — `invite_code`, update checker keys and optional `bore_relays` (`host:port` list; missing row falls back to `bore.pub:7835`) |
| `users_profile` | `id` (PK, = `auth.uid()`), `username` (unique, case-insensitive), `created_at` — auto-filled by the `on_auth_user_created` trigger |
| `groups` | `id`, `name`, `invite_code` (unique, uppercase, auto-generated 5 chars), `created_by` (`on delete cascade` references), `created_at` |
| `group_members` | `group_id` (`on delete cascade`), `user_id`, `created_at`, PK `(group_id, user_id)` |
| `mod_transfers` | `id`, `sender_id`, `group_id` (nullable, `on delete set null`), `file_name`, `file_size`, `loader`, `mc_version`, `storage_path`, `storage_deleted` (default `false`), `created_at` |
| `mod_recipients` | `id`, `transfer_id` (`on delete cascade`), `recipient_id`, `status` (`pending` / `accepted` / `rejected`), `responded_at`, `created_at`, unique `(transfer_id, recipient_id)` |
| `lan_sessions` | `group_id` (PK, `on delete cascade` → `groups`), `host_id` (`on delete cascade` → `auth.users`), `address` (public `host:port`), `note` (optional, max 80 chars in app), `is_active` (default `true`), `updated_at` (default `now()`), `mc_version` (optional, max 32 chars), `loader` (optional, max 32 chars), `required_mods` (`jsonb` array, default `[]`, array check constraint) — one live LAN session per group |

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
- **Android:** **Download Update** uses `url_launcher` with
  `LaunchMode.externalApplication` (unchanged). `AndroidManifest.xml` declares
  `<queries>` for `VIEW` intents with `https` and `http` schemes (plus `INTERNET`
  in the main manifest).
- **Windows self-updater (`WindowsUpdaterService`):** when runtime info says
  Windows, the dialog offers **Update Now** instead of an external link:
  1. Strictly guarded by `Platform.isWindows` (Android never touches this path);
     non-Windows calls fail with a clear message before creating files.
  2. Downloads `update_url_windows` with `dart:io` `HttpClient` (no extra
     dependency, follows redirects, reports `0.0..1.0` progress) to
     `%TEMP%\modsync_update\modsync.zip` after cleaning the temp folder.
  3. Verifies the zip is non-empty and extracts it to
     `%TEMP%\modsync_update\extracted` with PowerShell
     `Expand-Archive -LiteralPath '<zip>' -DestinationPath '<extracted>' -Force`
     (arguments passed directly, paths single-quoted with `'` doubled).
  4. Finds the extracted folder containing `modsync.exe` (flat or nested
     wrapper folder, breadth-first).
  5. Writes `%TEMP%\modsync_update\apply_update.cmd` (plain batch, no BOM) which:
     logs timestamped progress/errors to `%TEMP%\modsync_update\update.log`,
     polls `tasklist` with `timeout /t 2 /nobreak` for up to 60 s for the
     current PID to exit, copies every extracted file over the install folder
     with `xcopy /E /Y /I` (overwriting matching files only; never deleting
     `bore.exe` or unrelated user files) and retries up to 5 attempts,
     relaunches `start "" /D "%TARGET_DIR%" "%TARGET_DIR%\modsync.exe"`, and
     removes the temp folder only after a successful copy (keeping the folder
     and `update.log` on failure).
  6. Starts the batch script detached with `cmd.exe /c <apply_update.cmd>` (no
     PowerShell `apply_update.ps1` and no `-ExecutionPolicy Bypass`, reducing
     antivirus false positives), then stops all active `bore` tunnels / hosted
     LAN sessions (`LanTunnelService.stopAllActive()`) and calls `exit(0)`.
  - The dialog shows a progress bar and status text
    (`Downloading update... 45%`, `Extracting...`, `Restarting...`) and
    disables **Later** / blocks dismissal while working. Any download,
    extraction, script or launch error is shown inline with an **Open Download
    Page** fallback button (plus a friendly snackbar if the external launch
    fails) and the temp folder is cleaned up.
  - `home_shell.dart` never calls the updater on Android; Android keeps the
    existing browser flow.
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
  trigger/Edge Function; they are intentionally out of scope for v1.5.0.

### LAN Session Sharing (pure Dart `bore` + Required Mods)

- **Pure Dart `bore` client (`lib/services/bore_client.dart`):**
  - No `bore.exe`, no native plugin: connects with `dart:io` `Socket` to a
    configured `BoreRelay` (`host` / `controlPort`; default `bore.pub:7835`,
    configurable for relays and mock-server tests) and sets
    `SocketOption.tcpNoDelay = true` on control, proxy and game sockets to
    avoid Minecraft lag.
  - Control framing is UTF-8 JSON delimited by a single null byte (`0x00`); a
    byte buffer handles fragmented TCP chunks and multiple frames arriving in
    one chunk.
  - Handshake sends `{"Hello":0}\0` and waits up to 15 s for
    `{"Hello":<assignedPort>}` (validated `1..65535`) and returns
    `<host>:<assignedPort>`. `{"Error":"..."}` throws the server message;
    `{"Challenge":"..."}` explains that authenticated bore servers are
    unsupported and points to the manual fallback. `stop()` during the
    handshake closes the connecting/control socket, completes cleanly without
    leaving an active session, and repeated `stop()` is idempotent.
  - Heartbeats arrive as the JSON string `"Heartbeat"` and object form
    `{"Heartbeat":...}`; both are ignored safely. Unknown/malformed frames are
    ignored.
  - On `{"Connection":"<uuid>"}` it opens a new TCP proxy socket to
    `host:controlPort` (`tcpNoDelay`), writes `{"Accept":"<uuid>"}\0`, flushes,
    and immediately switches to **raw byte piping** (never JSON-parses the
    proxy socket or waits for an ack); it opens a local TCP socket to
    `127.0.0.1:<localPort>` (`tcpNoDelay`) and pipes both directions with
    isolated error/done handlers. Both sockets are tracked in a `Set<Socket>`
    and removed when closed; one player disconnecting or failing to connect
    locally only closes that player pair, never the control tunnel.
  - `stop()` destroys the control socket and every remaining proxy/local
    socket. Unexpected control close/error while running invokes
    `onUnexpectedDisconnect(reason)` exactly once (distinct from `stop()`).
  - Unreachable relay (offline / firewall / server down / handshake timeout)
    throws a friendly error reminding the user that they can pick a custom
    relay or paste a manual `playit.gg` / `Tailscale` / custom address instead.
  - IPv6 relay hosts are formatted with brackets (`[::1]:7835`) when building
    the assigned address.
- **Relay parsing, resolution, store and probe:**
  - `lib/utils/bore_relay.dart` defines `BoreRelay(host, port)` with canonical
    `endpoint` (`host:port`, bracketed IPv6), case-insensitive equality/hash,
    `parseBoreRelay` (`host:port` or bare host defaulting to `7835`, trims
    surrounding whitespace, strips `tcp://`, accepts bracketed IPv6, rejects
    other schemes/internal whitespace/line breaks/malformed hosts/ports outside
    1..65535), `validateBoreRelay` (user-facing validation message),
    `parseBoreRelayList` (comma/newline separated, case-insensitive dedupe,
    skips invalid entries), `resolveBoreRelays` and
    `defaultBoreRelay = bore.pub:7835`.
  - Resolution order for starting/testing the tunnel:
    **custom relay** (saved locally) → **remote `app_config.bore_relays`**
    (when non-empty) → **`defaultBoreRelay` (`bore.pub:7835`)**.
  - `BoreRelayStore` (`lib/services/bore_relay_store.dart`) persists the
    optional custom relay under `shared_preferences` key
    `modsync.custom_bore_relay` (`load`, `save`, `clear`); invalid stored
    values behave like no override.
  - `CloudService.fetchConfiguredBoreRelays()` reads `app_config` key
    `bore_relays` and gracefully returns `const []` on a missing row, invalid
    value or network error; it never breaks `Host LAN` or `fetchAppConfig()`.
  - `probeRelay(BoreRelay, {timeout = 3s})` in `bore_client.dart` connects with
    `Socket.connect`, immediately closes the socket and returns
    `RelayProbeResult(relay, isReachable, latencyMs, error)`; failures never
    throw and report `latencyMs == null`.
- **`LanTunnelService` (`lib/services/lan_tunnel_service.dart`):**
  - `start(localPort, {relays})` (e.g. `start(25565, relays: ...)`) tries the
    resolved relays in order, falling back automatically on
    network/refused/timeout/unreachable failures (including auth `Challenge`
    errors when another relay exists). Each relay is attempted at most once;
    `stop()` during a handshake cancels immediately without trying the next
    relay. When every relay fails, `LanTunnelException` lists the tried
    endpoints and notes that **Or share address manually** with `playit.gg` /
    `Tailscale` works on all Minecraft Java versions (including 1.12.2 /
    1.16.4).
  - Tracks `activeRelay` for the relay that accepted the tunnel; `stop()` and
    the Android foreground notification use the actual
    `<relayHost>:<assignedPort>` address.
  - Hosts on **both Android and Windows** by default (no platform guard, no
    `Process.start`, no `bore.exe` lookup); `bore` forwards **Minecraft Java
    Edition TCP** only.
  - Keeps the static active-service registry, `hasActiveTunnels`,
    `LanTunnelService.stopAllActive()` and `registerBeforeExitHook` /
    `unregisterBeforeExitHook` intact so `WindowsUpdaterService` still stops
    tunnels cleanly before `exit(0)`.
  - Guards concurrent `start()` calls (second start throws
    `A tunnel is already starting or running.`), and `stop()` is idempotent and
    always calls the foreground-service stop hook (safe on Windows/no-op).
  - Accepts injectable `boreClientFactory`, `foregroundServiceStart` and
    `foregroundServiceStop` hooks for unit/widget tests. After a successful
    handshake it starts the Android foreground service notification (only on
    Android by default) and exposes `foregroundServiceGranted` (`true`/`false`/
    `null` on non-Android); denial still lets the tunnel run and the UI shows a
    battery-optimization tip.
  - If every configured relay is unreachable, `start()` throws
    `LanTunnelException` listing the tried endpoints with the manual-address
    reminder.
  - Cleanup is wired to **Stop Hosting**, screen `dispose()`, group delete,
    `AppLifecycleState.detached` / `AppLifecycleListener` exit, before-exit
    hooks, Realtime session deletion (`lan_sessions` row removed), and an
    unexpected tunnel disconnect (service stops the client + foreground
    notification; the screen clears its state, best-effort deletes the host's
    `lan_sessions` row and shows `LAN tunnel disconnected: <reason>`).
- **Android Foreground Service (`TunnelForegroundService.kt` + `MainActivity.kt`):**
  - `MethodChannel("modsync/tunnel_service")` registered in `MainActivity` with
    `startService(address)` → `bool` (notification permission granted /
    notification visible), `stopService()`, and
    `isNotificationPermissionGranted()`. The Dart wrapper
    `AndroidTunnelForegroundService` guards strictly with `Platform.isAndroid`
    and swallows `MissingPluginException` / platform errors.
  - Manifest declares `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`,
    `POST_NOTIFICATIONS`, and `<service android:name=".TunnelForegroundService"
    android:exported="false" android:foregroundServiceType="dataSync" />`.
  - Service creates a low-importance `NotificationChannel` (`IMPORTANCE_LOW`)
    on API 26+, shows an ongoing notification titled `ModSync Tunnel active`
    with the live `<address>` text and a `PendingIntent` opening `MainActivity`
    (`FLAG_IMMUTABLE | FLAG_UPDATE_CURRENT`), calls `startForeground` with
    `FOREGROUND_SERVICE_TYPE_DATA_SYNC` on API 34+ (`UPSIDE_DOWN_CAKE`), returns
    `START_NOT_STICKY` (no orphaned notification after process death), and
    overrides `onTimeout(startId, fgsType)` (API 35+ / `VANILLA_ICE_CREAM`) to
    `stopSelf()` cleanly.
  - On Android 13+ (`TIRAMISU`) `MainActivity` requests `POST_NOTIFICATIONS`
    gracefully, tracks one in-flight request to avoid overlapping permission
    dialogs, handles `onRequestPermissionsResult`, and completes any stale
    pending result in `onDestroy`. A denial still starts the service/tunnel and
    returns `false`; on API < 33 fallback failures also return `false`.
  - Host LAN dialog shows a subtle battery note on Android (`keep ModSync
    unrestricted in Android battery settings while hosting`); when the
    foreground-service hook returns `false` it becomes a prominent error note,
    and the active card + success snackbar remind the user to exclude ModSync
    from battery optimization.
- **ZeroTier primary workflow (`lib/utils/zerotier_helper.dart`):**
  - `isValidZeroTierNetworkId` accepts 16-character hex IDs;
    `isValidIpv4` accepts general IPv4 (including private ranges);
    `buildLanAddress(host, port)` validates `1..65535` and brackets IPv6.
  - `detectZeroTierDownloadTarget()` returns `Android (Google Play)` /
    `Open Google Play` / Play Store URL on Android, `Windows (PC)` /
    `Open Download Page` / official Windows URL on Windows, and the general
    download page elsewhere.
  - `detectLocalZeroTierIp()` lists non-loopback IPv4 interfaces and returns
    the first address on an interface matching `/zerotier|zt/i` (or `null`).
    `testLocalLanPort(port)` tests `127.0.0.1:<port>` with a 2-second
    `Socket.connect` and returns whether something is listening.
  - **Host LAN dialog** auto-runs detection on open with a **Refresh IP** icon
    button. A detected address shows **ZeroTier Connected** and prefills the
    editable **ZeroTier IP** field; otherwise **ZeroTier Not Detected** shows
    the free/no-credit-card, Wi-Fi & 4G, all-Java-versions (`1.12.2`, `1.16.4`)
    and Layer 2 LAN discovery hint. **Install ZeroTier** opens a confirmation
    dialog with **Cancel** / **Download Now** and launches the matching URL
    with `url_launcher` (`LaunchMode.externalApplication`); a failed launch
    shows a snackbar containing the URL. Below are optional **ZeroTier Network
    ID** (16-char hex, shared via the existing `note` column with a `ZT:` marker
    and restored locally), **Minecraft LAN Port** (hint `54321`, restored
    locally), a live `ip:port` preview, **Test Port** with reachable /
    not-listening status, **Share LAN Session**, a compact **Connection timed
    out? / Firewall help** section (allow `javaw.exe` in Windows Firewall via
    `firewall.cpl`; Windows offers **Copy PowerShell Fix** for setting the
    ZeroTier adapter to Private), and the 3-step guide: open ZeroTier & join the
    same Network ID / **Open to LAN** and note the port / enter port, test it,
    and **Share LAN Session**.
  - **Active LAN session card:** shows a small **ZeroTier** badge, the shared
    **Network ID** with one-tap **Copy Network ID** when present, and a **Need
    ZeroTier?** button that triggers the same device-aware install dialog.
    Last-used LAN port and Network ID are persisted locally in
    `LanDefaultsStore` (`modsync.lan_last_port` / `modsync.lan_last_network_id`).
  - **Optional mod hints:** `lib/utils/optional_mods_helper.dart` matches
    `appleskin`, `jei`, `jade`, `waila`, `hwyla`, `mousetweaks`, `fullbright`,
    `optifine`, `iris`, `sodium`, `rubidium`, `embeddium`, `entityculling`,
    `ferritecore`, `journeymap`, `xaero` (case-insensitive substring) and shows
    an **Optional / Client** badge with one-tap **Ignore Optional** saving
    matching missing/disabled optional mods into `IgnoredModsStore`.
- **Alternative Methods (`group_detail_screen.dart`):** collapsed by default
  under **Alternative Methods (playit.gg / Custom bore relay)**. Contains the
  existing **Relay Server** section (active `host:port` with a **Checking...** /
  **Online (120 ms)** / **Offline / Unreachable** badge, async probe,
  **Recheck**, custom relay field with inline validation, **Save**, **Reset to
  default**, offline hint), the Android battery/notification note, **Start
  Tunnel** (uses the Minecraft LAN Port above with the pure-Dart `bore` client,
  both Android and Windows), and the **Or share address manually** subsection
  (`playit.gg` / `Tailscale` / custom IP) which is never blocked by relay status.
  Manual addresses are trimmed, reject empty input/internal spaces/newlines/bad
  ports/hosts and accept domain, IPv4 and bracketed IPv6 `host:port` forms. The
  optional **Required Mods** section has a local profile picker that prefills
  `Minecraft version`, `Loader` and all enabled `.jar` files (skipping
  `.jar.disabled`), Select All / Clear buttons, compact toggle chips and a
  selected count; the host can include/exclude individual mods before starting.
- **Required Mods model & comparison:**
  - `LanSession` (`lib/models/lan_session.dart`) adds optional `mcVersion`,
    `loader` and `requiredMods` (`List<String>`) with backward-compatible
    `fromJson`/`toJson`/`copyWith`. Missing/old rows/payloads default to
    `null` / `const []`; `toJson` uses `mc_version`, `loader`, `required_mods`.
  - Pure helpers in `lib/utils/lan_address.dart`: `sanitizeRequiredMods`
    (basename only, strips `.disabled`, trims, ignores empty, caps 120 chars per
    name, dedupes case-insensitively, caps 200 entries), `normalizeLanMeta`
    (trim, `null` if blank, cap 32 chars) and
    `compareRequiredMods(requiredMods, localMods, {ignoredMods})`
    (case-insensitive) returning
    `RequiredModsComparison(matched, disabled, missing, extras, ignoredExtras)`
    with `isReady`, `total` and `missingOrDisabled`. Enabled local mods that are
    not required are split into `extras` (not ignored) and `ignoredExtras`
    (matching `ignoredMods`, case-insensitively).
  - `IgnoredModsStore` (`lib/services/ignored_mods_store.dart`) persists the
    local, device-only **Client-side ignored** set as a JSON list in
    `shared_preferences` under `modsync.client_side_ignored_mods`; names are
    normalized (basename, trailing `.disabled` stripped, lower-case) so matching
    is case-insensitive. Helpers: `load`, `add`, `remove`, `contains`, `list`,
    `isIgnored`, `clear`, `ignoredMods`, `ignoredModNames`.
  - `CloudService.startLanSession` accepts optional `mcVersion`, `loader`,
    `requiredMods`, sanitizes them and upserts `mc_version`, `loader`,
    `required_mods`; `fetchLanSession` and Realtime payloads parse the new
    columns (missing columns degrade gracefully).
- **Active LAN Session card:**
  - Shows the selectable monospace `host:port`, a **ZeroTier** badge, shared
    **Network ID** with **Copy Network ID** when present, `Hosted by @username`
    (resolved via `users_profile`, fallback `unknown`), optional note (the
    `ZT:` marker is stripped for display), `loader` / `Minecraft <version>`
    badges when provided, **Copy IP** (clipboard + `LAN address <addr> copied.`
    snackbar), **Need ZeroTier?** (device-aware install prompt) and
    host/owner-only **Stop Hosting**.
  - When `requiredMods` is non-empty, a compact expandable **Required Mods (N)**
    section (initially expanded) shows a **Ready** badge (green, all matched) or
    **Missing X / Disabled Y** badge (red/amber), per-mod badges (matched green
    / disabled neutral / missing red), a local profile dropdown defaulting to a
    profile matching `mcVersion` + `loader` (else the first profile; shows
    `Checking your profile...` while reading the folder), **Copy Missing**
    (copies missing + disabled names, one per line, with snackbar feedback) and
    smart mod-prep actions. With no local profiles all required mods show as
    missing.
  - **Enable Disabled (N):** shown when required mods exist only as
    `.jar.disabled`; renames each matching file to `.jar` through
    `FolderService.toggleEnabled` and refreshes the comparison (partial failures
    are reported in the snackbar).
  - **Extras (M):** enabled local mods that are not required and not ignored.
    Each row has a checkbox and **Ignore always (Client-side)**; **Disable
    Selected** renames the chosen `.jar` files to `.jar.disabled` through
    `FolderService.toggleEnabled`. Ignored extras disappear from future Extras
    warnings and are listed under **Client-side ignored (N)** where a dialog
    lets the user **Unignore** them.
  - **Request Missing** (non-host friends, when mods are missing) sends a
    Realtime broadcast instead of only copying names; **Copy Missing** stays
    available. On the host's active card a request shows
    `@<name> needs N mods to join LAN: a.jar, b.jar` with **Send Missing Mods**,
    which opens the existing Send Mod/Batch Send form prefilled with the
    requester's username, the selected host profile, and only the matching
    enabled `.jar` files (plus loader/version). On Windows it opens the Send Mod
    tab pre-filled; on Android it opens the Send Mod dialog pre-filled.
  - Realtime INSERT/UPDATE (including `is_active = false`) and DELETE events
    update or remove the card instantly for every member without a refresh.
  - *Starting:* subtle spinner + `Starting bore tunnel...` (or `Sharing LAN
    address...` for manual), buttons disabled to prevent double-taps.
  - *Checking:* initial fetch shows `Checking for LAN session...`; a fetch error
    is shown inline without blocking manual sharing.
- **Cloud + Realtime (`cloud_service.dart`):** `fetchLanSession(groupId)`,
  `startLanSession({groupId, address, note, mcVersion, loader, requiredMods})`
  (validates input, upserts with `onConflict: 'group_id'`,
  `host_id = auth.uid()`, sets `is_active = true`, `updated_at = now()` and the
  optional Required Mods metadata), `stopLanSession(groupId)` (allowed for host
  or group owner by RLS) and `subscribeToLanSession(groupId, onSession)`
  (Realtime channel on `public.lan_sessions` filtered by
  `group_id = <group>`; INSERT/UPDATE pass the parsed session or `null` when
  `is_active = false`; DELETE passes `null`).
- **Missing-mod Realtime requests (no new table):**
  `sendLanModRequest({groupId, missingMods})` broadcasts event
  `lan_mod_request` on the group-scoped topic
  `modsync:lan_requests:<group_id>` with payload
  `{requester_id, requester_name, missing_mods}`;
  `subscribeToLanModRequests(groupId, onRequest)` listens on the same topic and
  parses `LanModRequest`. The host's Group Detail screen accepts requests only
  while it is the active session host (never its own), replaces a requester's
  older request, clears requests when the session stops/disconnects, and removes
  one after **Send Missing Mods**. Requests are transient broadcast events, so
  there is no SQL migration or RLS change for this phase.
- **ZeroTier primary method (Android + Windows, all Minecraft Java versions):**
  1. Install ZeroTier (free, no credit card) from the in-app **Install
     ZeroTier** prompt and join the same **Network ID** on each device
     (authorize devices in ZeroTier Central if the network is private).
  2. In Minecraft, click **Open to LAN** and note the port.
  3. In Group Detail → **Host LAN**, confirm the auto-detected **ZeroTier IP**
     (or tap **Refresh IP** / enter it manually), enter the **Minecraft LAN
     Port** (optionally tap **Test Port**), and tap **Share LAN Session**.
     Friends can copy the `ip:port` address from the live card and see the
     **ZeroTier** badge plus the shared Network ID.
  ZeroTier works over Wi-Fi and 4G, supports all Minecraft Java versions
  (including `1.12.2` and `1.16.4`), and supports Layer 2 LAN discovery.
  If connections time out, check the Windows Firewall helper (`javaw.exe` and
  the PowerShell fix that sets the ZeroTier adapter to Private).
- **Alternative methods / manual fallback (all platforms):** Group Detail →
  **Host LAN** → expand **Alternative Methods (playit.gg / Custom bore
  relay)**. Use the built-in `bore` **Start Tunnel** (relay list/custom relay/
  Reachability probe), or the **Or share address manually** subsection (always
  available, even if the relay badge is offline).
  - **playit.gg:** create a TCP tunnel to your local Minecraft LAN port, copy
    the public `host:port` it gives you, then share it in the manual field.
  - **Tailscale:** join the same tailnet, then share
    `<your-tailscale-IP>:<lan-port>` (e.g. `100.101.102.103:54321`) manually.
  - `playit.gg` and Tailscale work on **all Minecraft Java versions**,
    including `1.12.2` and `1.16.4`.
  - For all manual options, start Minecraft → **Open to LAN**, note the port in
    chat, start your tunnel app, then share the public address here.
- **Packaging / requirements:** no `bore.exe` or other binary and no VPN library
  is bundled on Windows or Android; ModSync only detects a ZeroTier IP and
  opens the official ZeroTier download page / Google Play listing, while users
  install and run ZeroTier separately. The pure Dart `bore` client (alternative
  method) only
  makes outbound TCP connections to the configured relay(s) (default
  `bore.pub:7835`; no unverified third-party relay is hardcoded) with no router
  port forwarding, admin privileges or native plugin. `WindowsUpdaterService`
  overwrites only files from the release zip and preserves existing files such
  as a leftover `bore.exe` or user data. **Minecraft Java Edition / TCP only**
  (no Bedrock, UDP or LAN broadcast discovery).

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
  shipped as a whole (`modsync.exe` + DLLs + `data\`). No `bore.exe` or other
  extra binary is needed: LAN hosting uses the pure Dart `bore` client on
  Windows and Android. A leftover `bore.exe` or user file in the folder is
  simply preserved by the Windows self-updater.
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
  The workflow is unchanged by LAN Session Sharing: no `bore.exe` download is
  needed anymore because the tunnel runs in pure Dart on both platforms.

## Tests

`flutter test` runs 190 tests without touching Supabase, the internet or real
plugins (bore client/relay tests use local loopback `ServerSocket` mocks):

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
  three artifacts/publishing, pubspec is `1.5.0+7`, `supabase/schema.sql` has
  the `users_profile` trigger, invite-code backfill/constraint/RPC, history
  delete policy, `lan_sessions` table/grants/RLS/Realtime plus the Phase 6
  `mc_version` / `loader` / `required_mods` columns + array constraint, the
  v1.5.0 `latest_version = '1.5.0'` and idempotent
  `('bore_relays', 'bore.pub:7835')` seed, and the Android foreground service
  manifest entries + Kotlin channel/service files contain the expected
  declarations.
- `test/bore_client_test.dart` — pure Dart `BoreClient` against a real local
  mock `ServerSocket`: `Hello: 0` handshake, fragmented + batched null-delimited
  frames, `"Heartbeat"` string + object heartbeats ignored, `Connection` UUID
  opens proxy → sends `Accept` → raw bidirectional piping with a mock game
  server, one player disconnecting while the tunnel stays alive, a failed local
  game connect not killing the control tunnel, `Error` and `Challenge`
  handling, mid-handshake `stop()`, unexpected disconnect callback once + socket
  teardown, clean `stop()` socket destruction, `probeRelay` reachable latency
  vs closed port, and `LanTunnelService` falling back from a closed first relay
  to a live second mock relay.
- `test/lan_session_test.dart` — `bore_relay.dart` parsing (`host:port`, bare
  host defaulting to 7835, `tcp://`, bracketed IPv6, whitespace/case),
  invalid schemes/spaces/line breaks/hosts/port ranges, list parsing with
  comma/newline separators and case-insensitive dedupe, `resolveBoreRelays`
  priority, `BoreRelayStore` persistence/save/clear and invalid stored value
  fallback, `parseBoreAddress`, `validateLanPort`,
  `validateManualLanAddress`, `LanSession` `toJson`/`fromJson` round-trip with
  `mcVersion`/`loader`/`requiredMods` + backward-compatible old rows +
  `copyWith`, `normalizeLanMeta`, `sanitizeRequiredMods` (basename, `.disabled`,
  dedupe, caps), `compareRequiredMods` (matched / disabled / missing plus
  `extras` / `ignoredExtras` separation, case-insensitive, required names never
  treated as extras), `IgnoredModsStore` (normalized add/remove/list/contains,
  case-insensitive dedupe, persistence across reload and unreadable JSON
  fallback), and `LanTunnelService` (Android + Windows hosting through
  an injected pure-Dart client, foreground-service hook true/false, concurrent
  start guard, stop during handshake cancelling without trying the next relay,
  multi-relay fallback tracking `activeRelay`, all relays failing lists tried
  endpoints + manual fallback for 1.12.2 / 1.16.4, unexpected disconnect
  resetting state + FGS stop + callback, unreachable server friendly
  manual-address error, `stopAllActive()` stopping a running pure-Dart tunnel +
  hooks, duplicate stop idempotent).
- `test/app_update_test.dart` — semver parsing/comparison (`1.0.1 > 1.0.0`,
  `1.10.0 > 1.2.0`, `v` prefix, `+build`, malformed input), update URL
  validation, ABI selection (arm64 preferred, armv7 fallback, unknown → arm64,
  Windows → windows URL), `resolveAppUpdate`, and `LivePopupQueue` dedupe /
  serial non-stacking / clear behavior.
- `test/zerotier_helper_test.dart` — 16-character hex Network ID validation,
  IPv4 validation (private/CGNAT accepted, malformed rejected),
  `buildLanAddress` (host:port, IPv6 brackets, port `1..65535` validation),
  interface-name matching (`zerotier`/`zt`), device-aware download targets
  (Android Play URL, Windows official URL, fallback URL) and `ZT:` note
  encoding/parsing.
- `test/optional_mods_helper_test.dart` — case-insensitive matching of known
  optional/client-side mods (`AppleSkin`, `JEI`, `Sodium`, `OptiFine`, ...)
  while unrelated gameplay mods stay unmatched.
- `test/windows_updater_service_test.dart` — `detectExtractedRoot` (flat vs
  nested wrapper folder vs missing `modsync.exe`), PowerShell literal quoting
  and `Expand-Archive` command generation, `buildApplyScript` plain batch script
  (no PowerShell/ExecutionPolicy, `tasklist` + `timeout` bounded PID wait,
  `xcopy /E /Y /I` with up to 5 retries, timestamped `update.log`, `%` escaping,
  `/D` relaunch, temp cleanup only on success, failure keeps log), strict
  non-Windows platform guard (no files/network/process), full
  download→extract→script→`cmd.exe /c` detached-launch pipeline with progress
  and no BOM, friendly download failures + temp cleanup, URL rejection, and
  `LanTunnelService.stopAllActive()` killing a running tunnel and running
  before-exit hooks.
- `test/app_test.dart` — Phase 2 flows (auth, Sign Out, mobile 3-tab nav +
  badge, Accept 1/0/many profiles with real temp files, reject + cleanup
  warning, Inbox errors, groups, Send Mod validation, desktop rail) plus Phase
  3 flows: Realtime INSERT popup dedupe/non-stacking, Accept/Reject through
  shared `InboxActions` + cleanup, already-answered-on-another-device cases,
  popup closing on Realtime update, fetch failures, resume catch-up, Groups
  and Group Detail live refresh + quiet Realtime errors, owner-only Delete
  Group confirm/cancel/failure/unsubscribe, sign-out channel cleanup, update
  banner/dialog/download on Android and Windows **Update Now** self-update with
  gated progress (`Downloading update... 45%`), extraction args, detached
  `cmd.exe /c apply_update.cmd` launch, `exitApp(0)` hook, and failure → **Open Download Page**
  fallback, silent startup failure, manual check messages, and launch failure.
  Phase 4 flows: overwrite conflict
  Cancel / Keep Existing / Overwrite with real temp files, multi-file batch send
  with `Uploading n/total...` gates and disabled controls, whole-profile batch
  (enabled only, loader/version prefilled), oversized-file snackbar, invite code
  owner Regenerate confirm/cancel + non-owner restriction, profile rename/delete
  (metadata only, real files kept), mod files search/filter + enable/disable
  toggle on disk + delete from detail, and Transfer History badges + Clear Old
  History removing only old completed records. Phase 5/6 LAN flows: empty LAN
  card → Host LAN dialog; both Android and Windows show LAN Port + Start Tunnel;
  manual address validation through the collapsible fallback; active card
  address/host/note + Copy IP clipboard + non-host hides Stop Hosting; session
  host and group owner both see Stop Hosting; Realtime insert/update/inactive
  updates the card without refetch; Host LAN profile picker prefills
  `mcVersion` / `loader` / Required Mods (enabled `.jar`s only), toggle chips +
  Select All / Clear, start with toggled selection; active Required Mods card
  shows Ready vs Missing X / Disabled Y, per-mod badges, default matching
  profile, Copy Missing clipboard content; **Enable Disabled** renames real
  `.jar.disabled` files and flips the card to Ready; **Disable Selected**
  renames only checked extras; **Ignore always (Client-side)** persists locally,
  hides the mod from Extras, and the manage dialog unignores it; **Request
  Missing** sends only missing names; the host's active card shows the
  `@friend needs N mods...` banner and **Send Missing Mods** passes the
  requester/profile/matching-file prefill (and the Send Mod form loads only
  those jars, targeting the username); FGS denial shows the battery hint +
  snackbar note; unexpected tunnel disconnect clears the session, stops the
  foreground service and best-effort removes the DB row; leaving the screen
  unsubscribes the LAN channel. Phase 7 relay flows: Host LAN dialog shows the
  active relay from remote `bore_relays` with an `Online (120 ms)` badge and
  async probe, rejects invalid custom relays inline without persisting, saves a
  normalized custom relay that overrides the remote list, **Recheck** reports
  `Offline / Unreachable` plus the custom-relay/manual hint (`playit.gg` and
  Tailscale including 1.12.2 / 1.16.4), **Reset to default** clears the override
  and falls back to the remote list, and manual address sharing still starts a
  session while the relay is offline. Phase 9 ZeroTier flows: Host LAN defaults
  to the ZeroTier section with **Alternative Methods** collapsed, no detected
  IP shows **Install ZeroTier** + free/Wi-Fi & 4G/all-Java-versions/Layer 2
  hint, **Test Port** reports reachable vs not listening, install dialog
  Cancel/Download opens the Android Play URL or Windows download page with
  `externalApplication`, failed launch shows the URL snackbar, invalid IPv4 /
  Network IDs are rejected inline, detected IP prefills the field and **Refresh
  IP** updates it, the last-used port + Network ID are restored and persisted,
  Windows firewall help shows/copies the PowerShell fix, live preview and
  **Share LAN Session** publish `ip:port` with the Network ID marker, the active
  card shows a **ZeroTier** badge, shared Network ID + **Copy Network ID**, and
  **Need ZeroTier?** opens the same prompt; optional client-side mods get
  **Optional / Client** badges and **Ignore Optional** saves them locally.

Not covered by automated tests (needs a real device / backend): SAF folder
pick / `pickFiles` on Android, drag-and-drop events on Windows, live Supabase
Realtime over WebSocket (including live delivery of the `lan_mod_request`
broadcast between two devices), the update download browser launch, real GitHub
Actions keystore decoding, running `supabase/schema.sql` against the live
database, the real Android `TunnelForegroundService` + permission dialog on a
device, a live connection to `bore.pub:7835`, end-to-end Minecraft Java LAN
connectivity through the tunnel, a real ZeroTier install/network join and live
ZeroTier IP detection on a device, real Windows Firewall changes, and actual
LAN port reachability against a running Minecraft world.

## Troubleshooting

| Symptom | Cause / fix |
| --- | --- |
| `permission denied for table …` (`42501`) or `relation "public.…" does not exist` (`42P01`) | `supabase/schema.sql` has not been applied. Run it in the SQL Editor. |
| Realtime updates do not arrive / popup never shows | Re-run the Realtime section of `supabase/schema.sql` and verify `pg_publication_tables` lists `mod_recipients`, `mod_transfers`, `groups`, `group_members` (see query above). |
| LAN card never updates live | Re-run `supabase/schema.sql`; confirm `supabase_realtime` lists `lan_sessions` (`select * from pg_publication_tables where tablename = 'lan_sessions';`) and RLS policy `lan_sessions_select_member` exists. |
| ZeroTier shows **Not Detected** | Install ZeroTier from **Host LAN → Install ZeroTier**, join the same Network ID on each device, authorize them in ZeroTier Central if the network is private, then tap **Refresh IP**. You can also enter the device's ZeroTier IPv4 address manually. ZeroTier is free (no credit card), works on Wi-Fi and 4G, supports all Minecraft Java versions including 1.12.2 / 1.16.4, and supports Layer 2 LAN discovery. |
| `Enter a valid IPv4 address (e.g. 10.147.20.5).` | Enter the IPv4 address ZeroTier assigned to the device (e.g. `10.147.20.5` or another private subnet). |
| `Enter a valid 16-character ZeroTier Network ID (hex) or leave it empty.` | Network IDs are exactly 16 hexadecimal characters. Copy it from ZeroTier Central, or leave the optional field blank. |
| ZeroTier friends time out joining | Allow `javaw.exe` (Private & Public) in Windows Firewall (`firewall.cpl`), then open **Host LAN → Connection timed out? / Firewall help** and on Windows tap **Copy PowerShell Fix** to set the ZeroTier adapter to Private. Also confirm every device joined and was authorized on the same Network ID, and that **Test Port** reports reachable on the host. |
| *"Could not reach bore.pub:7835…"* / *"Timed out after 15s…"* | The device is offline, a firewall blocks outbound TCP 7835, or every configured relay is down. The error lists the tried endpoints. Check internet access and retry, set a custom relay in **Host LAN → Alternative Methods → Relay Server**, or use **Or share address manually** with playit.gg / Tailscale. |
| Relay badge shows **Offline / Unreachable** | Open **Alternative Methods (playit.gg / Custom bore relay)** and tap **Recheck**; if still offline, save a custom relay (`host:port`) or use **Or share address manually**. `playit.gg` and Tailscale work on all Minecraft Java versions including 1.12.2 / 1.16.4. The dialog does not block manual sharing while the relay is offline. |
| App ignores `app_config.bore_relays` | Ensure the row exists in `app_config` (`insert into public.app_config (key, value) values ('bore_relays', 'bore.pub:7835') on conflict (key) do nothing;`), use comma/newline-separated `host:port` entries, and remember a saved custom relay overrides the remote list. Missing rows/network errors fall back to the custom relay then `bore.pub:7835`. |
| *"This bore server requires authentication (challenge)…"* | The relay requires auth, which ModSync's pure Dart client does not support; ModSync automatically tries the next configured relay if one exists, otherwise use a custom relay that supports bore or a manual address. |
| Android tunnel dies when switching to Minecraft | Keep the ongoing `ModSync Tunnel active` notification enabled and exclude ModSync from battery optimization (Settings → Apps → ModSync → Battery → Unrestricted). If notification permission was denied the tunnel still runs, but the system may kill it in the background. |
| Android 13+ never shows the tunnel notification | Grant the notification permission when prompted (Settings → Apps → ModSync → Notifications). Denial keeps the tunnel running and shows the battery-optimization note. |
| Required Mods shows everything as Missing | Pick your local profile in the card's **Compare with profile** dropdown; it loads that profile's mods folder. If the folder is Not Set / Permission Lost, open the profile and pick/restore the folder. |
| Required Mods shows Missing/Disabled but mods exist | The comparison is case-insensitive by file name: tap **Enable Disabled (N)** to rename `.jar.disabled` back to `.jar`, or use **Copy Missing** / **Request Missing** so the host can send them via Batch Send. |
| Extra mods keep warning | Select them under **Extras (M)** and tap **Disable Selected**, or tap **Ignore always (Client-side)**. Re-open **Client-side ignored (N)** to unignore saved mods (stored locally in `modsync.client_side_ignored_mods`). |
| Host never sees a friend's missing-mod request | Requests use the transient Supabase Realtime broadcast `lan_mod_request` on `modsync:lan_requests:<group_id>`; the host must have the group's detail screen open with the active LAN session and both devices online. No SQL change is required. |
| **Stop Hosting** missing | Only the current session host or the group owner can stop a LAN session. |
| *"Could not start LAN session: … another row violates row-level security"* | Apply the Phase 5/6 `lan_sessions` policies from `supabase/schema.sql`; only group members can insert/update as themselves. |
| Update banner never appears but a newer version exists | Check `app_config.latest_version` is numeric (`1.5.0`), the URL for *this* platform/ABI is a full `https://…` URL, and the installed version is older. Manual check (AppBar button) shows a reason. |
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
| Windows **Update Now** fails to download/extract | The dialog shows the reason inline (e.g. HTTP status, network error, invalid zip) and cleans `%TEMP%\modsync_update`; use **Open Download Page** and extract the zip manually, then retry later. |
| Windows Update Now does nothing after **Restarting...** | The detached batch `apply_update.cmd` (via `cmd.exe /c`) waits up to 60 s for ModSync to exit, copies files with `xcopy` retries, logs to `%TEMP%\modsync_update\update.log`, and relaunches `modsync.exe`. On failure the temp folder and `update.log` are kept for troubleshooting (auto-removed on success); run ModSync as a user who can write the install folder (avoid Program Files if not permitted). |
| Install folder update loses nothing | The apply script only overwrites files present in the new zip; `bore.exe` and unrelated user files are never deleted. |

## Out of scope

- iOS / macOS / Linux / Web targets (the app is built and tested for Android
  and Windows).
- Recursive folder browsing, mod metadata parsing, version dependency checks.
- In-app APK download/install (updates open the download URL in the browser).
- Syncing local profiles between devices; profiles stay in `shared_preferences`.
- True background / closed-app push notifications: no Firebase or FCM is
  integrated in v1.5.0. Realtime popups only work while the app is running;
  closed-app notifications require a future Firebase Cloud Messaging (FCM)
  phase with a server-side push sender.
- Real byte-level upload progress or resumable uploads (the batch UI reports
  `Uploading n/total...` per file, and each file is capped at 50 MB).
- Bundling or auto-updating `bore.exe` or ZeroTier in the repository/CI (no
  longer needed: the pure Dart `bore` client hosts on Android and Windows, and
  ZeroTier is a separate user-installed app opened via the official download
  URL / Google Play); built-in VPN drivers, admin privileges, native plugins,
  authenticated bore relays, and UDP/broadcast forwarding are intentionally out
  of scope — ModSync detects/helps install ZeroTier (and copies a firewall fix),
  runs a user-space `bore` TCP tunnel as an alternative (Minecraft Java
  Edition), or shares a manual address.
