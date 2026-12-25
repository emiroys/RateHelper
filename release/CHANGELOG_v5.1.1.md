# RateHelper v5.1.1 — maintainer changelog

**Version:** `5.1.1+11` (arm64 `versionCode` 2011)  
**Driver notes:** `release/RELEASE_NOTES_v5.1.1_{TR,PL,EN}.md`  
**OTA one-liners:** `release/update.json` → `notes_*`  
**Baseline:** `v5.1.0` (`94363ad`), selective integration from `oguzhan/audit-fixes` (`da28c2e`) across Phases 1–3 on `integrate/phase1-safe-fixes` (Phase 1 committed as `915537c`; Phases 2–3 + release prep ready to commit).

---

## Phase 1 — Safe bug fixes, financial rounding, backup hygiene & resilience (`915537c`)

- **Android 8 crash fix:** `MainActivity.kt` replaced direct `pkgInfo.longVersionCode` (API 28+) with `versionCodeOf(it)` (minSdk 26).
- **Monday reset prefs restore:** Restored `_autoCompleteTrips` and `_steeringWheelEnabled` on weekly reset.
- **Financial rounding (`round2`):** Half-away-from-zero grosz nudge (±1e-7); historical recalculated weeks may shift by ±1 grosz (accepted by maintainer).
- **Week-rollover invariant preserved:** Earnings / Fuel `weekStartForOffset` stays **Monday 00:00 (midnight)** so fuel receipts from Monday 00:00–04:00 land in the new week. Monday 04:00 `Europe/Warsaw` applies strictly to shift counters / overlay / Home.
- **Earnings & fuel robustness:** `FuelReceipt.fromJson(..., fallbackTimestamp: start)`, `decodeEarnings` dropped-row quarantine, `lib/earnings_store.dart` (2-slot quarantine + `mergeExternalReceipts`), `lib/fuel/fuel_receipts.dart`, receipt-undo fix + `mounted` check, form bounds (`168`h / `59`m / 6-digit money formatter).
- **Backup hygiene:** `_consentKeys` skipped on restore; `kLifetimeTripsCountedKey` tracked in `_managedPrefsKeys` only; `_clearJournal` ordering fix; `warsawLocation` retries `latest_10y.dart` initialization; `validateBackupJsonInBackground` for payloads ≥256 KB; temp backup share cleanup under `backup_share/`; sanitized crash-log copy.
- **OTA, Radar & network resilience:** `update_service.dart` prerelease reject, 30s idle timeout and cancel watcher; `update_dialog.dart` `_attemptFailed`/`_blocking`; `lib/warsaw_time.dart`; `event_model.dart` / `event_service.dart` / `radar_screen.dart` (Warsaw parse, `tryFromJson`, UTC `toJson`, 256 KB cap, `followRedirects = false`, stale error snackbar); `github_http.dart` cap 64; `lib/services/worker_http.dart` + `survey_api.dart` (`200 {"status":"duplicate"}`) / `fuel_api.dart` / `bug_report_api.dart`.
- **UI/perf & l10n:** `DialogTextControllerScope`, `onboarding_screen.dart` `_brandChosen`, perf memos (`bug_report_sheet.dart`, `fuel_add_tab.dart`, `fuel_screen.dart`, closed-form `maxAdditionalCancellations`), in-place `lib/l10n.dart` plurals/strings, Android `res/values*/strings.xml` (EN/TR/PL).

## Phase 2 — Cross-isolate file locking, shift-week rollover & delta-based Undo

- **New:** `lib/services/file_lock.dart` (`O_EXCL` sidecar lock, 2s timeout, 5s `staleAfter`, exponential backoff).
- **`lib/shift_counter_store.dart`:** `ShiftCounters.isEmpty` / `fromMap`, `EndedShiftWeek`, `ShiftWeekRoll`, `ShiftFileState` (`w` week stamp, `e` ended weeks, `maxEndedWeeks = 8`), `_mutate`, `rollWeek`, `clearEndedWeeks`, `weekStartMs` on `applyDelta` / `applyDeltaVerified`, locked `migrateFromPrefs`, and per-isolate `_tmpTag`.
- **`lib/tap_history_store.dart` & `lib/crash_logger.dart`:** Locked read-modify-write / append+trim / compact / clear / migrate under `withFileLock`, plus per-isolate `_tmpTag` in `tap_history_store.dart`.
- **`lib/home_screen.dart` (in-place, no controller split):** Delta-based Undo (`_undoDelta`, `_recordUndo`), `_adoptStoredCounters`, coalesced two-phase pending-tap reconcile (`peekPendingTaps` → `applyDeltaVerified` → `ackPendingTaps` → rollback on failure), `_weekBoundaryTimer` / `_archiveEndedWeeks` / `rollWeek` integration, manual `_performReset` delta subtraction, and `_warsaw => BackupService.warsawLocation()`.
- **`lib/overlay_widget.dart`:** `_runPersistStep()` passes `weekStartMs: lastMonday4amWarsawMs(DateTime.now())` and reconciles disk state while keeping `_unpersisted*` taps on top, then calls `_syncShade()`.
- **Two `oguzhan/audit-fixes` edge-case bugs caught & fixed during Phase 2:**
  1. `BackupService.restoreBackup()` / rollback used plain `writeVerified()`, leaving stale `w`/`e` on disk where a post-restore `rollWeek()` could zero restored current-week counters or archive pre-restore weeks. Fixed with `writeVerifiedForRestore()` and `writeFileStateVerified()` (preserving backward compatibility with v5.1.0 rollback journals).
  2. `applyDeltaVerified()` and `writeVerified()` verified read-back outside `withFileLock`, allowing a concurrent overlay tap to trigger a false `FileSystemException` and double-counted pending taps. Verification moved strictly inside `withFileLock`.

## Phase 3 — Native Android stability, vendored overlay fork & per-ABI OTA

- **Native Kotlin decomposition (`android/app/src/main/kotlin/com/ratehelper/app/`):**
  - `BackgroundIo.kt` (single-thread executor, reply-once main-thread guard, `shutdown()` drain).
  - `BackupFileHandler.kt` & `ScreenshotPicker.kt` (ContentResolver I/O off the main thread).
  - `LocationHandler.kt` (separate `CancellationSignal` per provider).
  - `SystemSettingsHandler.kt` (`openBatteryOptimizationSettings` uses direct `tryStart` without `<queries>`).
  - `UpdateInstaller.kt` (Android 9 `signingInfo == null` fallback via `GET_SIGNATURES`, `abi_mismatch` detection, `BackgroundIo` archive checks).
  - `MainActivity.kt`: dispatches to the handlers above, adds `supportedAbis`, removes legacy `drainPendingTaps`.
- **`MediaKeyAccessibilityService.kt`:** `@Volatile destroyed` and `flutterPrefs` race fix on teardown.
- **`ShadeControls.kt`:** Caches notification channel name and `PendingIntent`s across re-posts.
- **`TapDelivery.kt`:** `LATE_ACK_GRACE_MS` (1500 ms) + `unparkPendingTap` compensation for late overlay ACKs after timeout.
- **`AndroidManifest.xml`:** Removed unused `<queries>` entries (keeps `https` only).
- **Vendored `packages/flutter_overlay_window` (`0.5.1-ratehelper.1`):** Removed `stopSelf()` on re-`showOverlay` while attached, null-safe channel args (`bad_args`), immutable launcher `PendingIntent` + monochrome `notification_icon`, dead code cleanup (`WindowSetup.showWhenLocked`, duplicate `isOverlayActive`, `IsCloseWindow`), `compileSdk 36` / `Java 17` / `minSdk 26`.
- **OTA & deps:** `lib/services/update_service.dart` picks per-ABI APK via `supportedAbis` (`arm64-v8a` / `armeabi-v7a` / `x86_64` → `universal` → `app-release.apk`), logs `abi_mismatch`, and routes `launchDownload` through `ExternalUrl.open`. Removed unused `url_launcher` from `pubspec.yaml`. **`apk_sha256` intentionally kept optional** (no `requireManifestSha256: true`).

## Explicitly deferred / excluded

- `backend/orlen-worker/` (Cloudflare Worker changes deferred separately; live v5.1.0 Worker continues to serve v5.1.1 unchanged).
- Major UI file splits (`earnings_screen.dart` 7-part split, `home_screen.dart` 3-controller split, `AppTextStyles` sweep).
- `gen-l10n` / ARB localization migration (`l10n.yaml`, `lib/l10n/`, `intl`).
- `android/gradle.properties` (`-Xmx8G` kept), `android/app/proguard-rules.pro` (existing R8 rules kept), `AUDIT_RAPORU.md` (not added).
- `design-refresh` branch (abandoned experiment — excluded completely).

## Verification

- `flutter analyze --no-fatal-infos` → `No issues found!`
- `flutter test` → **567 passed** (includes new `warsaw_time_test.dart`, `home_screen_phase2_test.dart`, Phase 2 `shift_counter_store_test.dart` / `backup_service_test.dart` / `overlay_widget_test.dart` regressions, and Phase 3 `update_service_test.dart` ABI / `ExternalUrl` tests).
- Compile-only Gradle (`:flutter_overlay_window:compileDebugJavaWithJavac :app:compileDebugKotlin`) → `BUILD SUCCESSFUL`.
- Release R8 build check (run prior to v5.1.1 bump, on `5.1.0+10` code) → `BUILD SUCCESSFUL` (`app-arm64-v8a-release.apk` 20.61 MB, `app-armeabi-v7a-release.apk` 18.42 MB, `app-x86_64-release.apk` 22.08 MB). **Rebuild after the `5.1.1+11` bump before publishing.**

## Release alignment

`pubspec.yaml` (`5.1.1+11`) · `release/update.json` · GitHub `v5.1.1` · Gist — [`YAYIN_TR.md`](YAYIN_TR.md). Do not copy `release/update.json` to the live Gist before the signed `v5.1.1` APK exists and its URL returns HTTP 200.
