# RateHelper v5.1.1

*(25 December 2026)*

## Highlights

This release focuses on **data safety, counter accuracy and Android stability** — with no layout overhaul and no Cloudflare Worker changes required.

- **Safer counter sync (pill ↔ home):** Added cross-isolate file locking for shift counters, tap history and crash logs so simultaneous taps from the pill, home screen, steering wheel or notification shade cannot overwrite one another.
- **Automatic Monday 04:00 (Europe/Warsaw) shift-week rollover:** Ended shift weeks roll over and get archived even when working solely from the pill or leaving Home open across the boundary. **Earnings and fuel receipts intentionally stay on Monday 00:00 (midnight).**
- **Tap-preserving Undo:** Undo now subtracts only the last Home edit delta instead of snapping back to an old snapshot, preserving pill taps made in between.
- **Hardened backup restore & rollback:** Restores stamp the current shift week and clear stale pending ended weeks atomically, and mid-restore rollback preserves the full pre-restore file state (`weekStartMs` and ended weeks). GitHub consent flags are no longer overwritten on restore.
- **Accurate earnings rounding & corrupt-row quarantine:** Fixed grosz half-away-from-zero rounding (recalculated historical weeks may differ by ±1 grosz) and quarantined malformed rows on decode. Improved form upper bounds and fuel-receipt undo handling.
- **More reliable pill & steering-wheel controls:** Fixed `onStartCommand` destroying a newly attached overlay view on re-show, added null-safe IPC argument checks, monochrome notification icon and `FLAG_IMMUTABLE` launcher intent. Added late-ACK compensation for external taps and fixed an accessibility-service listener leak.
- **Smoother Android & Android 8/9 compatibility:** Moved blocking backup, screenshot and APK inspection work off the main thread (`BackgroundIo`). Fixed the Android 8 `longVersionCode` crash, added Android 9 legacy APK signature fallback, fixed per-provider location `CancellationSignal` cancellation and hardened battery-optimization settings launch.
- **Per-ABI OTA updates:** The updater selects the APK matching the device's primary ABI (`arm64-v8a` / `armeabi-v7a` / `x86_64` → `universal`) and distinguishes `abi_mismatch`. `apk_sha256` remains optional. Removed the unused `url_launcher` dependency.

## Driver notes

- **No backend changes required:** Existing v5.1.0 deployments continue working with ORLEN prices, bug reporting and the survey unchanged.
- **Your data stays intact:** Counters, weekly archive, earnings, receipts and settings are preserved across the upgrade.
- **Backups are unencrypted:** Treat exported JSON backup files as sensitive data.
