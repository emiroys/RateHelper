import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:path_provider/path_provider.dart';
import 'package:rate_helper/fonts.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:wakelock_plus/wakelock_plus.dart';

import 'app_colors.dart';
import 'app_spacing.dart';
import 'app_text_styles.dart';
import 'app_widgets.dart';
import 'crash_logger.dart';
import 'earnings_models.dart';
import 'earnings_screen.dart';
import 'env.dart';
import 'fuel/fuel_screen.dart';
import 'models/weekly_archive_entry.dart';
import 'weekly_archive_card.dart';
import 'l10n.dart';
import 'log.dart';
import 'overlay_sync.dart';
import 'settings_screen.dart';
import 'services/backup_service.dart';
import 'services/event_service.dart';
import 'services/github_access.dart';
import 'services/update_service.dart';
import 'overlay_widget.dart';
import 'radar_screen.dart';
import 'shade_controls.dart';
import 'shift_counter_store.dart';
import 'startup_language.dart';
import 'tap_history_store.dart';
import 'update_dialog.dart';
import 'warsaw_time.dart';

enum TripGoal {
  tier0(
    soloMinTrips: 0,
    pairedMinTrips: 0,
    trioMinTrips: 0,
    requiredAcceptRate: null,
  ),
  tier1(
    soloMinTrips: 100,
    pairedMinTrips: 120,
    trioMinTrips: 140,
    requiredAcceptRate: 80,
  ),
  tier2(
    soloMinTrips: 150,
    pairedMinTrips: 170,
    trioMinTrips: 190,
    requiredAcceptRate: 70,
  ),
  tier3(
    soloMinTrips: 200,
    pairedMinTrips: 220,
    trioMinTrips: 240,
    requiredAcceptRate: 60,
  ),
  tier4(
    soloMinTrips: 250,
    pairedMinTrips: 270,
    trioMinTrips: 290,
    requiredAcceptRate: 50,
  );

  const TripGoal({
    required this.soloMinTrips,
    required this.pairedMinTrips,
    required this.trioMinTrips,
    required this.requiredAcceptRate,
  });

  final int soloMinTrips;
  final int pairedMinTrips;
  final int trioMinTrips;
  final double? requiredAcceptRate;

  int get minTrips => switch (activeDriverMode) {
    DriverMode.paired => pairedMinTrips,
    DriverMode.trio => trioMinTrips,
    DriverMode.solo => soloMinTrips,
  };
}

// ignore: constant_identifier_names
const double AMBER_BUFFER = 2.0;
const double kAmberBuffer = AMBER_BUFFER;

int? calculateNeededForRecovery({
  required int acceptedRequests,
  required int rejectedRequests,
  required double? requiredAcceptRate,
}) {
  if (requiredAcceptRate == null) return null;
  final total = acceptedRequests + rejectedRequests;
  final currentRate = total == 0 ? 100.0 : (acceptedRequests / total) * 100.0;
  if (currentRate > requiredAcceptRate) return null;

  final r = requiredAcceptRate / 100.0;
  final val = (r * rejectedRequests - (1 - r) * acceptedRequests) / (1 - r);
  int n = val.floor() + 1;
  while (((acceptedRequests + n) / (total + n)) * 100.0 <= requiredAcceptRate) {
    n++;
  }
  return math.max(1, n);
}

int? maxAdditionalCancellations({
  required int completedTrips,
  required int currentCancellations,
  double ceiling = kWeeklyCancelCeiling,
}) {
  // No trips means no data, not an exhausted budget. Returning 0 here made
  // every post-reset Monday open with a false amber "0 cancellations left"
  // card; the caller renders nothing for null.
  if (completedTrips == 0) return null;
  if ((currentCancellations / completedTrips) * 100 >= ceiling) return -1;
  if (ceiling >= 100) return 99999;

  bool fits(int extra) =>
      ((currentCancellations + extra) / (completedTrips + extra)) * 100 <
      ceiling;

  // Closed form of the old one-at-a-time loop (it ran on every rebuild):
  // (k + n) / (c + n) < p  ⇔  n < (p·c − k) / (1 − p). The two nudges below
  // keep the exact floating-point boundary the loop used.
  final p = ceiling / 100;
  var n = math.max(
    0,
    ((p * completedTrips - currentCancellations) / (1 - p)).ceil() - 1,
  );
  while (n > 0 && !fits(n)) {
    n--;
  }
  while (fits(n + 1)) {
    n++;
  }
  return n;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  /// Wired to the live [_HomeScreenState] and cleared on its disposal, the same
  /// way the static method-channel handler is.
  ///
  /// The wakelock idle timer lives on that state but has to be fed from above
  /// the Navigator: home's own `Listener` never saw the pushed earnings and
  /// radar routes, so "keep screen on" expired after 10 minutes of *active*
  /// use on either of them. See the root listener in `main.dart`.
  static void Function()? _interactionSink;

  static void reportUserInteraction() => _interactionSink?.call();

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  static const _keyAccepted = 'acceptedRequests';
  static const _keyRejected = 'rejectedRequests';
  static const _keyCompleted = 'completedTrips';
  static const _keyCanceled = 'canceledTrips';
  static const _keyAutoComplete = 'autoCompleteTrips';
  static const _keySteeringWheel = 'steeringWheelEnabled';
  static const _keyKeepScreenOn = 'keepScreenOn';
  static const _wakelockIdleTimeout = Duration(minutes: 10);
  static const _keyTripGoal = 'trip_goal_tier';
  static const _kSysChannel = MethodChannel('com.ratehelper.app/system');
  static const _keyLastReset = 'lastResetTimestamp';
  static const _keyArchive = 'weekly_archive';
  static const _keyLang = 'appLanguage';

  static tz.Location get _warsaw => BackupService.warsawLocation();

  static const _cardColor = AppColors.card;
  static const _emerald = AppColors.emerald;
  static const _crimson = AppColors.crimson;
  static const _amber = AppColors.amber;
  static const _designerGold = AppColors.designerGold;
  static final _cardBorder = Border.all(
    color: AppColors.cardBorderColor,
    width: 1,
  );
  static final _cardRadius = AppRadius.mdBorder;

  SharedPreferences? _prefs;
  AppLang _currentLang = AppLang.tr;

  /// Read from the installed APK, so the home version badge and the settings
  /// update tile can never disagree about which build is running.
  String? _appVersion;

  /// Settings UI reads this. Home remains the writer so a toggle still hits
  /// wakelock, the overlay, and the accept-path auto-complete flag at once.
  final ValueNotifier<SettingsSnapshot> _settings = ValueNotifier(
    SettingsSnapshot.initial,
  );
  bool _settingsClosed = false;
  late final SettingsBindings _settingsBindings = SettingsBindings(
    snapshot: _settings,
    versionLabel: () => _appVersion,
    setAutoComplete: _setAutoCompleteTrips,
    setSteeringWheel: _setSteeringWheelCounter,
    setKeepScreenOn: _setKeepScreenOn,
    setAutoUpdate: _setAutoUpdate,
    setAutoEvents: _setAutoEvents,
    setPillOrientation: _setPillOrientation,
    setOverlayCancel: _setOverlayShowCancelButton,
    setNotificationControls: _setNotificationControls,
    setHidePill: _setHidePill,
    setLanguage: _setLanguage,
    onDriverModeChanged: () {
      if (mounted) setState(() {});
    },
    onBackupData: _backupData,
    onRestoreData: _restoreData,
  );
  final _accepted = ValueNotifier<int>(0);
  final _rejected = ValueNotifier<int>(0);
  final _completed = ValueNotifier<int>(0);
  final _canceled = ValueNotifier<int>(0);
  final _undoAvailable = ValueNotifier<bool>(false);
  late final Listenable _ratesListenable = Listenable.merge([
    _accepted,
    _rejected,
    _completed,
    _canceled,
  ]);

  int get acceptedRequests => _accepted.value;
  set acceptedRequests(int v) => _accepted.value = v;
  int get rejectedRequests => _rejected.value;
  set rejectedRequests(int v) => _rejected.value = v;
  int get completedTrips => _completed.value;
  set completedTrips(int v) => _completed.value = v;
  int get canceledTrips => _canceled.value;
  set canceledTrips(int v) => _canceled.value = v;
  bool _autoCompleteTrips = false;
  bool _steeringWheelEnabled = false;
  bool _keepScreenOn = false;
  bool _autoUpdate = false;
  bool _autoEvents = false;
  PillOrientation _pillOrientation = PillOrientation.horizontal;
  bool _showOverlayCancelButton = false;
  bool _notificationControls = false;
  bool _hidePill = false;
  TripGoal _selectedGoal = TripGoal.tier1;

  /// What the last in-app edit changed, per counter. Undo subtracts this
  /// rather than restoring the old absolute numbers: the pill, the steering
  /// wheel and pending-tap drains keep moving the counters after the edit,
  /// and a snapshot restore would silently erase every one of those taps.
  ({int accepted, int rejected, int completed, int canceled})? _undoDelta;

  int _baselineAccepted = 0;
  int _baselineRejected = 0;
  int _baselineCompleted = 0;
  int _baselineCanceled = 0;

  void _syncBaseline() {
    _baselineAccepted = acceptedRequests;
    _baselineRejected = rejectedRequests;
    _baselineCompleted = completedTrips;
    _baselineCanceled = canceledTrips;
  }

  /// Replaces the in-memory counters with what is on disk, keeping any in-app
  /// taps still inside the save debounce on top. The baseline moves to disk
  /// ([saved]), not memory, so taps that landed during an in-flight write
  /// stay pending for the next save.
  void _adoptStoredCounters(ShiftCounters saved) {
    if (!mounted) return;
    acceptedRequests =
        (saved.accepted + (acceptedRequests - _baselineAccepted)).clamp(
          0,
          99999,
        );
    rejectedRequests =
        (saved.rejected + (rejectedRequests - _baselineRejected)).clamp(
          0,
          99999,
        );
    completedTrips = (saved.completed + (completedTrips - _baselineCompleted))
        .clamp(0, 99999);
    canceledTrips = (saved.canceled + (canceledTrips - _baselineCanceled))
        .clamp(0, 99999);
    _baselineAccepted = saved.accepted;
    _baselineRejected = saved.rejected;
    _baselineCompleted = saved.completed;
    _baselineCanceled = saved.canceled;
  }

  Timer? _saveDebounce;
  Timer? _weekBoundaryTimer;
  Future<void>? _drainInFlight;
  bool _drainAgain = false;
  Timer? _wakelockIdleTimer;

  /// Our view of whether the wakelock is currently acquired, so repeated
  /// interactions don't re-issue the same platform call.
  bool _wakelockHeld = false;

  /// Set when the user was sent to Settings to switch the accessibility
  /// service on. The toggle stays off until the service reports active.
  bool _pendingSteeringWheelEnable = false;

  bool _isLoadingOrResetting = false;
  bool _backupRestoreInFlight = false;

  /// False until the first [_loadAndCheckReset] settles. Until then the hero
  /// numbers are skeletons: `build` runs before the shift is read from disk, so
  /// the driver used to open every shift on four zeros and `%100,00` that then
  /// snapped to real values — the app looking momentarily like it lost a week.
  bool _initialLoadDone = false;
  bool _overlayActive = false;

  /// True while [_toggleOverlay] is round-tripping through the platform
  /// channel, so the toggle can show progress instead of looking unresponsive.
  bool _overlayToggleBusy = false;
  StreamSubscription<dynamic>? _overlayListenerSub;

  /// One apply per frame when the pill sends a burst of counter pings.
  final OverlayCounterBurst _overlayBurst = OverlayCounterBurst();

  bool get _canUndo => _undoDelta != null;

  int get totalRequests => acceptedRequests + rejectedRequests;
  double get acceptanceRate =>
      totalRequests == 0 ? 100.0 : (acceptedRequests / totalRequests) * 100;

  int get totalAcceptedTrips => completedTrips + canceledTrips;
  double get cancellationRate => totalAcceptedTrips == 0
      ? 0.0
      : (canceledTrips / totalAcceptedTrips) * 100;

  int? get neededForRecovery => calculateNeededForRecovery(
    acceptedRequests: acceptedRequests,
    rejectedRequests: rejectedRequests,
    requiredAcceptRate: _selectedGoal.requiredAcceptRate,
  );

  int? get maxCancellationsBudget => maxAdditionalCancellations(
    completedTrips: totalAcceptedTrips,
    currentCancellations: canceledTrips,
  );

  Color get _acceptRateColor {
    final req = _selectedGoal.requiredAcceptRate;
    if (req == null) return _emerald;
    if (acceptanceRate < req) return _crimson;
    if (acceptanceRate < req + AMBER_BUFFER) return _amber;
    return _emerald;
  }

  Future<SharedPreferences> _getPrefs() async {
    _prefs ??= await SharedPreferences.getInstance();
    return _prefs!;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bindOverlayListener();
    _kSysChannel.setMethodCallHandler((call) async {
      if (call.method == 'onMediaKeyIncrement') {
        if (!_backupRestoreInFlight) {
          _drainPendingTaps();
        }
      }
    });
    HomeScreen._interactionSink = _onUserInteraction;
    _init();
  }

  /// Cold-start sequence. Every stage is guarded on its own, because this used
  /// to be one unbroken await chain: a throw from any single platform call
  /// abandoned every stage after it, leaving the counters at zero, the wakelock
  /// policy unapplied, steering-wheel taps undrained and the overlay dot grey.
  /// To the driver that is indistinguishable from the week's data being wiped.
  Future<void> _init() async {
    final prefsFuture = _getPrefs();
    final infoFuture = PackageInfo.fromPlatform();

    try {
      final prefs = await prefsFuture;
      await BackupService.recoverPendingRestoreIfNeeded(prefs: prefs);
      final lang = await loadStartupLanguage(
        prefs: prefs,
        deviceLocale: WidgetsBinding.instance.platformDispatcher.locale,
      );
      if (mounted) setState(() => _currentLang = lang);
      _publishSettings();
    } catch (e, s) {
      loge('language init failed', name: 'home', error: e, stack: s);
    }

    // Signature verification is the one stage allowed to abort the rest: a
    // build that fails the check must not go on to load the shift. A *throw*
    // from PackageInfo is not a failed check though, so it only costs the
    // version badge.
    try {
      final info = await infoFuture;
      if (kReleaseMode && !await _verifySignature(info.buildSignature)) {
        return;
      }
      if (mounted) setState(() => _appVersion = info.version);
    } catch (e, s) {
      loge('package info failed', name: 'home', error: e, stack: s);
    }

    unawaited(_checkForUpdate());
    await _loadAndCheckReset();
    // A cold start never fires a lifecycle resume, so this is the only place
    // steering-wheel taps taken while the app was closed reach the counters.
    unawaited(_drainPendingTaps());
    unawaited(_syncSteeringWheelState());
    unawaited(_syncNotificationControlsState());
    unawaited(_refreshOverlayState());
  }

  String _normalizeSignature(String sig) =>
      sig.replaceAll(':', '').replaceAll(' ', '').toUpperCase();

  /// Release-only tamper check. Returns false when the app must exit.
  Future<bool> _verifySignature(String buildSignature) async {
    if (!kReleaseMode) return true;
    if (Env.appSignature.isEmpty || Env.appSignature == 'PLACEHOLDER') {
      return true;
    }

    final actual = _normalizeSignature(buildSignature);
    final expected = _normalizeSignature(Env.appSignature);
    if (actual.isNotEmpty && actual == expected) return true;

    await CrashLogger.appendError(
      'SIGNATURE',
      'APK signature mismatch',
      null,
      null,
    );

    if (!mounted) return false;

    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => PopScope(
          canPop: false,
          child: AlertDialog(
            backgroundColor: AppColors.card,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            title: Text(
              S.signatureWarningTitle,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                color: Colors.white,
                fontWeight: FontWeight.w900,
              ),
            ),
            content: Text(
              S.signatureWarningBody,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                color: AppColors.mutedText,
                height: 1.4,
              ),
            ),
          ),
        ),
      ),
    );

    await Future<void>.delayed(const Duration(seconds: 3));
    SystemNavigator.pop();
    return false;
  }

  /// Startup check: never blocks boot, never reports failures. It waits until
  /// the one-time GitHub question is answered, then does nothing unless
  /// automatic update check is on. The APK itself is downloaded only after
  /// the driver taps the update action in the dialog.
  Future<void> _checkForUpdate() async {
    try {
      await GithubAccess.promptSettled;
      if (!mounted) return;
      final prefs = await _getPrefs();
      final autoUpdate = GithubAccess.autoUpdate(prefs);
      final autoEvents = GithubAccess.autoEvents(prefs);
      if (autoUpdate != _autoUpdate || autoEvents != _autoEvents) {
        setState(() {
          _autoUpdate = autoUpdate;
          _autoEvents = autoEvents;
        });
        _publishSettings();
      }
      if (!autoUpdate) return;
      final result = await UpdateService.instance.checkOnStartup(
        languageCode: S.lang.name,
      );
      if (!mounted || result.status != UpdateStatus.available) return;
      await showUpdatePrompt(context, result);
    } catch (e, s) {
      loge('startup update check failed', name: 'home', error: e, stack: s);
    }
  }

  @override
  void dispose() {
    // Detach the media-key handler so the static channel cannot retain
    // this State or invoke setState() on it after disposal.
    _kSysChannel.setMethodCallHandler(null);
    if (HomeScreen._interactionSink == _onUserInteraction) {
      HomeScreen._interactionSink = null;
    }
    _settingsClosed = true;
    _settings.dispose();
    _overlayListenerSub?.cancel();
    _weekBoundaryTimer?.cancel();
    _wakelockIdleTimer?.cancel();
    // Cancels the debounce itself; cancelling it first would hide the
    // pending taps from the isActive check and drop them.
    _flushSave();
    unawaited(_setWakelock(false));
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _applyWakelockPolicy();
      _reloadAndSync();
    } else if (state == AppLifecycleState.paused) {
      // Kick the write before the OS freezes us. shared_preferences
      // updates its in-memory map synchronously and flushes to disk
      // async — starting it here (instead of behind a reload() round
      // trip) minimizes the kill-race window for the last taps.
      if (_saveDebounce?.isActive ?? false) {
        _saveDebounce!.cancel();
        unawaited(_saveDataNow());
      }
      _wakelockIdleTimer?.cancel();
      unawaited(_setWakelock(false));
    }
  }

  Future<void> _setWakelock(bool on) async {
    // Skip redundant round trips. This is now reached from every pointer-down
    // in the app, including each keystroke in the earnings form.
    if (_wakelockHeld == on) return;
    try {
      if (on) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
      _wakelockHeld = on;
    } catch (_) {
      /* leave _wakelockHeld alone so the next call retries */
    }
  }

  void _armWakelockIdleTimer() {
    _wakelockIdleTimer?.cancel();
    _wakelockIdleTimer = Timer(_wakelockIdleTimeout, () {
      unawaited(_setWakelock(false));
    });
  }

  void _applyWakelockPolicy() {
    _wakelockIdleTimer?.cancel();
    _wakelockIdleTimer = null;
    if (!_keepScreenOn) {
      unawaited(_setWakelock(false));
      return;
    }
    unawaited(_setWakelock(true));
    _armWakelockIdleTimer();
  }

  void _onUserInteraction() {
    if (!_keepScreenOn) return;
    // Push the idle deadline out on every interaction, but only re-acquire the
    // lock when it actually lapsed — this runs per pointer-down app-wide.
    _armWakelockIdleTimer();
    if (!_wakelockHeld) unawaited(_setWakelock(true));
  }

  /// Home listens for the pill's whole lifetime. The stream is broadcast, so
  /// calling this again after the pill is closed and reopened only reinstalls
  /// the channel handler — the existing subscription keeps receiving.
  void _bindOverlayListener() {
    try {
      final stream = FlutterOverlayWindow.overlayListener;
      assert(stream.isBroadcast);
      _overlayListenerSub ??= stream.listen(_onOverlayMessage);
    } catch (e, s) {
      loge(
        'overlayListener listen failed in home screen',
        name: 'home',
        error: e,
        stack: s,
      );
    }
  }

  void _onOverlayMessage(Object? event) {
    if (_backupRestoreInFlight) return;
    OverlaySync.deliver(
      event,
      onCounters: (counters) {
        _overlayBurst.add(counters, (latest) {
          unawaited(_applyOverlayCounters(latest));
        });
      },
      onCountersReloadFromStore: () {
        _overlayBurst.add(null, (latest) {
          unawaited(_applyOverlayCounters(latest));
        });
      },
    );
  }

  /// Applies a pill snapshot onto the counter notifiers. Those notifiers
  /// rebuild the rows, the two percentages, and the warning cards. The
  /// counters live in the shift file, not SharedPreferences, so this does
  /// not `prefs.reload()` — a reload on the tap path is the old freeze.
  Future<void> _applyOverlayCounters(OverlayCounters? counters) async {
    if (_saveDebounce?.isActive ?? false) {
      _saveDebounce!.cancel();
      await _saveDataNow();
      return;
    }
    if (counters == null) {
      await _applyStoredCounters();
      return;
    }
    if (!mounted) return;
    acceptedRequests = counters.accepted;
    rejectedRequests = counters.rejected;
    completedTrips = counters.completed;
    final canceled = counters.canceled;
    if (canceled != null) canceledTrips = canceled;
    _syncBaseline();
  }

  Future<void> _applyStoredCounters() async {
    final stored = await ShiftCounterStore.instance.read();
    if (!mounted) return;
    acceptedRequests = stored.accepted;
    rejectedRequests = stored.rejected;
    completedTrips = stored.completed;
    canceledTrips = stored.canceled;
    _syncBaseline();
  }

  @override
  void didHaveMemoryPressure() {
    // Drop every re-creatable cache so the OS keeps our process alive
    // instead of killing it (a cold start costs far more battery than
    // re-fetching events or re-decoding the logo).
    EventService.clearCache();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  Future<void> _reloadAndSync() async {
    try {
      // Settle any debounced in-app delta FIRST; otherwise the disk read
      // below overwrites memory+baseline and the pending taps evaporate.
      if (_saveDebounce?.isActive ?? false) {
        _saveDebounce!.cancel();
        await _saveDataNow(); // merges delta into disk before we re-read it
      }
      if (!mounted) return;
      // Must settle before draining: it reloads the counters from disk and
      // re-syncs the save baseline, so a tap applied while it was still in
      // flight used to be overwritten and lost.
      await _loadAndCheckReset();
      await _drainPendingTaps();
      unawaited(_syncSteeringWheelState());
      unawaited(_syncNotificationControlsState());
      unawaited(_refreshOverlayState());
    } catch (e, s) {
      loge('reload/sync failed', name: 'home', error: e, stack: s);
    }
  }

  /// Moves steering-wheel / shade taps parked natively into the counters.
  ///
  /// Two-phase, same as the backup path: peek, write the delta to disk
  /// (verified inside the file lock), and only then ack the native store.
  /// The old one-shot `drainPendingTaps` cleared natively before the delta
  /// was durable, so a kill in between lost the taps, and draining through
  /// [_change] made them "undoable".
  Future<void> _drainPendingTaps() {
    if (_drainInFlight != null) {
      _drainAgain = true;
      return _drainInFlight!;
    }
    final run = () async {
      do {
        _drainAgain = false;
        try {
          await _reconcilePendingTaps();
        } catch (e, s) {
          loge('Failed to drain pending taps', name: 'home', error: e, stack: s);
        }
      } while (_drainAgain && mounted && !_backupRestoreInFlight);
    }();
    _drainInFlight = run.whenComplete(() => _drainInFlight = null);
    return _drainInFlight!;
  }

  /// Returns false when native taps were peeked but could not be committed.
  Future<bool> _reconcilePendingTaps() async {
    Map<dynamic, dynamic>? peeked;
    try {
      peeked = await _kSysChannel.invokeMethod<Map<dynamic, dynamic>>(
        'peekPendingTaps',
      );
    } on MissingPluginException {
      peeked = null;
    }
    if (peeked == null) return true;
    final int pendingAcc = (peeked['accepted'] as int? ?? 0).clamp(0, 99999);
    final int pendingRej = (peeked['rejected'] as int? ?? 0).clamp(0, 99999);
    if (pendingAcc == 0 && pendingRej == 0) return true;

    // Settle in-app taps first so the fold-in below starts from disk.
    if (_saveDebounce?.isActive ?? false) {
      _saveDebounce!.cancel();
      await _saveDataNow();
    }
    final int pendingComp = (_autoCompleteTrips && pendingAcc > 0)
        ? pendingAcc
        : 0;
    final saved = await ShiftCounterStore.instance.applyDeltaVerified(
      acceptedDelta: pendingAcc,
      rejectedDelta: pendingRej,
      completedDelta: pendingComp,
      weekStartMs: _currentWeekStartMs(),
    );
    bool? acked;
    try {
      acked = await _kSysChannel.invokeMethod<bool>('ackPendingTaps', {
        'accepted': pendingAcc,
        'rejected': pendingRej,
      });
    } catch (_) {
      acked = false;
    }
    if (acked != true) {
      // Roll back the disk delta so the unacknowledged native taps are not
      // double-counted by the next reconcile.
      try {
        final reverted = await ShiftCounterStore.instance.applyDeltaVerified(
          acceptedDelta: -pendingAcc,
          rejectedDelta: -pendingRej,
          completedDelta: -pendingComp,
        );
        _adoptStoredCounters(reverted);
      } catch (_) {}
      return false;
    }
    _adoptStoredCounters(saved);
    unawaited(
      OverlaySync.notifyCountersChanged(
        accepted: saved.accepted,
        rejected: saved.rejected,
        completed: saved.completed,
      ),
    );
    return true;
  }

  Future<void> _refreshOverlayState() async {
    try {
      final active = await FlutterOverlayWindow.isActive();
      if (!mounted) return;
      // Pill close destroys its engine. Reopening needs the handler installed
      // again; the home subscription itself stays for the screen lifetime.
      if (active) _bindOverlayListener();
      if (active == _overlayActive) return;
      setState(() => _overlayActive = active);
    } catch (e, s) {
      // Called via unawaited(), so an unguarded channel error here would
      // surface as an unhandled zone error instead of a log line.
      loge('overlay state refresh failed', name: 'home', error: e, stack: s);
    }
  }

  void _flushSave() {
    if (_saveDebounce?.isActive ?? false) {
      _saveDebounce!.cancel();
      unawaited(
        _saveDataNow().catchError((Object e, StackTrace s) {
          loge('flush save failed', name: 'home', error: e, stack: s);
        }),
      );
    }
  }

  tz.TZDateTime _lastMonday4amWarsaw(tz.TZDateTime now) =>
      BackupService.lastMonday4amWarsaw(now);

  tz.TZDateTime _nowWarsaw() => tz.TZDateTime.now(_warsaw);

  int _currentWeekStartMs() =>
      _lastMonday4amWarsaw(_nowWarsaw()).millisecondsSinceEpoch;

  /// Re-runs the load at the next Monday 04:00 while Home stays open, so a
  /// driver keeping the screen on across the boundary still gets last week
  /// archived and the counters zeroed without leaving the app.
  void _armWeekBoundaryTimer() {
    _weekBoundaryTimer?.cancel();
    final now = DateTime.now();
    final nextMs = nextMonday4amWarsawMs(now);
    final wait = Duration(
      milliseconds: math.max(0, nextMs - now.millisecondsSinceEpoch) + 1000,
    );
    _weekBoundaryTimer = Timer(wait, () {
      if (!mounted || _backupRestoreInFlight) return;
      unawaited(_reloadAndSync());
    });
  }

  /// Writes the weeks the store rolled over into the weekly archive, then
  /// lets the store forget them. Re-archiving after a crash in between is
  /// harmless: [collapseWeeklyArchive] keeps one row per week.
  Future<void> _archiveEndedWeeks(
    SharedPreferences prefs,
    List<EndedShiftWeek> ended,
    tz.TZDateTime currentBoundary,
    TripGoal goal,
  ) async {
    final snaps = <String>[];
    for (final week in ended) {
      final stampedMs = week.weekStartMs;
      // An unstamped week (file from an older build) is the one before
      // [currentBoundary]. Built from the calendar date, not subtract(7
      // days), so a DST week still lands on Monday 04:00.
      final start = stampedMs != null
          ? tz.TZDateTime.fromMillisecondsSinceEpoch(_warsaw, stampedMs)
          : tz.TZDateTime(
              _warsaw,
              currentBoundary.year,
              currentBoundary.month,
              currentBoundary.day - 7,
              4,
            );
      final snap = _buildArchiveEntry(week.counters, start, goal);
      if (snap != null) snaps.add(snap);
    }
    if (snaps.isNotEmpty) {
      final archive = prefs.getStringList(_keyArchive) ?? [];
      var collapsed = collapseWeeklyArchive([...archive, ...snaps]);
      if (collapsed.length > _maxArchiveEntries) {
        collapsed = collapsed.sublist(collapsed.length - _maxArchiveEntries);
      }
      await prefs.setStringList(_keyArchive, collapsed);
    }
    await ShiftCounterStore.instance.clearEndedWeeks(ended.length);
    await prefs.setInt(_keyLastReset, _nowWarsaw().millisecondsSinceEpoch);
  }

  Future<void> _loadAndCheckReset() async {
    if (_isLoadingOrResetting) return;
    _isLoadingOrResetting = true;

    try {
      final prefs = await _getPrefs();
      if (!mounted) return;

      await BackupService.recoverPendingRestoreIfNeeded(prefs: prefs);
      if (!mounted) return;

      unawaited(TapHistoryStore.instance.migrateFromPrefs(prefs));
      await ShiftCounterStore.instance.migrateFromPrefs(prefs);

      final now = _nowWarsaw();
      final resetBoundary = _lastMonday4amWarsaw(now);
      final lastResetMs = prefs.getInt(_keyLastReset) ?? 0;
      final lastReset = tz.TZDateTime.fromMillisecondsSinceEpoch(
        _warsaw,
        lastResetMs,
      );

      // The store rolls the week itself: the overlay may already have moved
      // last week aside when the first Monday tap landed on the pill. Only an
      // unstamped file from an older build still relies on lastReset.
      final roll = await ShiftCounterStore.instance.rollWeek(
        weekStartMs: resetBoundary.millisecondsSinceEpoch,
        legacyStale: lastReset.isBefore(resetBoundary),
      );
      final stored = roll.current;
      if (!mounted) return;

      final goalStr = prefs.getString(_keyTripGoal);
      final loadedGoal = goalStr != null
          ? TripGoal.values.firstWhere(
              (g) => g.name == goalStr,
              orElse: () => TripGoal.tier1,
            )
          : TripGoal.tier1;

      activeDriverMode = DriverMode.parse(prefs.getString(DriverMode.key));

      _autoUpdate = GithubAccess.autoUpdate(prefs);
      _autoEvents = GithubAccess.autoEvents(prefs);
      GithubAccess.publishLastCheck(GithubAccess.readLastCheck(prefs));

      if (prefs.getBool(DriverMode.askedKey) != true) {
        unawaited(() async {
          await GithubAccess.promptSettled;
          if (!mounted || prefs.getBool(DriverMode.askedKey) == true) return;
          showDriverModeDialog(context, prefs, () {
            if (mounted) setState(() {});
          });
        }());
      }

      if (roll.endedWeeks.isNotEmpty || lastReset.isBefore(resetBoundary)) {
        // Pass the loaded tier: _selectedGoal is still the default until the
        // setState below, and the archived week must remember the real goal.
        await _archiveEndedWeeks(
          prefs,
          roll.endedWeeks,
          resetBoundary,
          loadedGoal,
        );
        if (!mounted) return;
        _clearUndo();
      }

      if (!mounted) return;
      setState(() {
        _selectedGoal = loadedGoal;
        acceptedRequests = stored.accepted;
        rejectedRequests = stored.rejected;
        completedTrips = stored.completed;
        canceledTrips = stored.canceled;
        _autoCompleteTrips = prefs.getBool(_keyAutoComplete) ?? false;
        _steeringWheelEnabled = prefs.getBool(_keySteeringWheel) ?? false;
        _keepScreenOn = prefs.getBool(_keyKeepScreenOn) ?? false;
        _pillOrientation = PillOrientation.fromPrefs(prefs);
        _showOverlayCancelButton =
            prefs.getBool(OverlayWidget.cancelButtonPrefsKey) ?? false;
        _notificationControls =
            prefs.getBool(ShadeControls.prefsKey) ?? false;
        _hidePill = ShadeControls.pillHidden(
          notificationControls: _notificationControls,
          hidePill: prefs.getBool(ShadeControls.hidePillPrefsKey) ?? false,
        );
        _syncBaseline();
      });
      _publishSettings();
      unawaited(
        OverlaySync.notifyCountersChanged(
          accepted: acceptedRequests,
          rejected: rejectedRequests,
          completed: completedTrips,
        ),
      );
      _armWeekBoundaryTimer();
      _applyWakelockPolicy();
    } catch (e, s) {
      // Logged rather than rethrown: _init's remaining stages (pending-tap
      // drain, steering-wheel sync, overlay dot) are independent of this one
      // and must still run.
      loge('load/reset failed', name: 'home', error: e, stack: s);
    } finally {
      _isLoadingOrResetting = false;
      if (mounted && !_initialLoadDone) {
        setState(() => _initialLoadDone = true);
      }
    }
  }

  void _publishSettings() {
    if (_settingsClosed) return;
    final next = SettingsSnapshot(
      autoComplete: _autoCompleteTrips,
      steeringWheel: _steeringWheelEnabled,
      keepScreenOn: _keepScreenOn,
      autoUpdate: _autoUpdate,
      autoEvents: _autoEvents,
      pillOrientation: _pillOrientation,
      showOverlayCancel: _showOverlayCancelButton,
      notificationControls: _notificationControls,
      hidePill: _hidePill,
      lang: _currentLang,
    );
    if (_settings.value == next) return;
    _settings.value = next;
  }

  /// Pushes the pill-relevant settings to a running overlay. The overlay
  /// isolate has its own prefs cache, so every write to one of these
  /// settings must be followed by this call or the pill keeps the old value
  /// until it is closed and reopened.
  void _notifyOverlaySettings() {
    unawaited(
      OverlaySync.notifySettingsChanged(
        lang: S.lang.name,
        goalTier: _selectedGoal.name,
        autoComplete: _autoCompleteTrips,
        notificationControls: _notificationControls,
        hidePill: _hidePill,
      ),
    );
  }

  Future<void> _setTripGoal(TripGoal goal) async {
    if (_selectedGoal == goal) return;
    setState(() {
      _selectedGoal = goal;
    });
    final prefs = await _getPrefs();
    await prefs.setString(_keyTripGoal, goal.name);
    _notifyOverlaySettings();
  }

  /// Keep 2 years of weekly snapshots, matching kMaxEarningEntries.
  static const int _maxArchiveEntries = 104;

  Future<void> _performReset(
    SharedPreferences prefs, [
    tz.TZDateTime? boundary,
    ShiftCounters? snapshot,
    TripGoal? goalTier,
  ]) async {
    // Settle debounced in-app taps first. Both the archive snapshot and the
    // zeroing below read from disk, so taps still inside the 300 ms window
    // would be archived as missing and then wiped with everything else.
    var counts = snapshot;
    if (_saveDebounce?.isActive ?? false) {
      _saveDebounce!.cancel();
      await _saveDataNow();
      counts = null; // the caller's snapshot predates the flush
    }
    counts ??= await ShiftCounterStore.instance.read();
    final snap = _buildArchiveEntry(
      counts,
      boundary,
      goalTier ?? _selectedGoal,
    );
    if (snap != null) {
      final archive = prefs.getStringList(_keyArchive) ?? [];
      // A second reset in the same Monday–Sunday week updates that row
      // instead of appending another card with the same date range.
      var collapsed = collapseWeeklyArchive([...archive, snap]);
      if (collapsed.length > _maxArchiveEntries) {
        collapsed = collapsed.sublist(collapsed.length - _maxArchiveEntries);
      }
      await prefs.setStringList(_keyArchive, collapsed);
    }

    // Subtract what was archived instead of writing zeros, so a pill tap
    // landing between the read above and this write stays counted.
    final remaining = await ShiftCounterStore.instance.applyDelta(
      acceptedDelta: -counts.accepted,
      rejectedDelta: -counts.rejected,
      completedDelta: -counts.completed,
      canceledDelta: -counts.canceled,
    );
    await prefs.setInt(_keyLastReset, _nowWarsaw().millisecondsSinceEpoch);

    if (!mounted) return;
    setState(() {
      acceptedRequests = remaining.accepted;
      rejectedRequests = remaining.rejected;
      completedTrips = remaining.completed;
      canceledTrips = remaining.canceled;
      _clearUndo();
      _syncBaseline();
    });
    unawaited(
      OverlaySync.notifyCountersChanged(
        accepted: remaining.accepted,
        rejected: remaining.rejected,
        completed: remaining.completed,
      ),
    );
  }

  String? _buildArchiveEntry(
    ShiftCounters counts,
    tz.TZDateTime? boundary,
    TripGoal goal,
  ) {
    final accepted = counts.accepted;
    final rejected = counts.rejected;
    final completed = counts.completed;
    final canceled = counts.canceled;

    final total = accepted + rejected;
    final totalTrips = completed + canceled;

    if (total == 0 && totalTrips == 0) return null;

    final aRate = total == 0 ? 100.0 : (accepted / total) * 100;
    final cRate = totalTrips == 0 ? 0.0 : (canceled / totalTrips) * 100;

    final weekStart = boundary ?? _lastMonday4amWarsaw(_nowWarsaw());
    final weekEnd = tz.TZDateTime(
      _warsaw,
      weekStart.year,
      weekStart.month,
      weekStart.day + 6,
      4,
      0,
      0,
    );

    final entry = WeeklyArchiveEntry(
      weekStart: weekStart,
      weekEnd: weekEnd,
      acceptRate: aRate,
      cancelRate: cRate,
      acceptedCount: accepted,
      rejectedCount: rejected,
      completedTrips: completed,
      canceledTrips: canceled,
      canceledTripsStored: true,
      goalTier: goal.name,
      targetAcceptRate: goal.requiredAcceptRate,
      targetAcceptRateStored: true,
      maxCancelRate: kWeeklyCancelCeiling,
    );
    return entry.encode();
  }

  void _scheduleSave() {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 300), _saveDataNow);
  }

  Future<void> _saveDataNow() async {
    // Claim the deltas before awaiting: taps that land while the write is in
    // flight then accumulate against the fresh baseline instead of being
    // replayed on the next save.
    final acceptedDelta = acceptedRequests - _baselineAccepted;
    final rejectedDelta = rejectedRequests - _baselineRejected;
    final completedDelta = completedTrips - _baselineCompleted;
    final canceledDelta = canceledTrips - _baselineCanceled;
    _syncBaseline();

    final saved = await ShiftCounterStore.instance.applyDelta(
      acceptedDelta: acceptedDelta,
      rejectedDelta: rejectedDelta,
      completedDelta: completedDelta,
      canceledDelta: canceledDelta,
      weekStartMs: _currentWeekStartMs(),
    );

    // Fold in anything tapped while the write was running, and keep it
    // pending: the baseline moves to what is on disk, not to memory, so the
    // next save still ships those taps. Syncing the baseline to memory here
    // used to mark them saved, and the following save snapped them away.
    _adoptStoredCounters(saved);

    unawaited(
      OverlaySync.notifyCountersChanged(
        accepted: saved.accepted,
        rejected: saved.rejected,
        completed: saved.completed,
      ),
    );
  }

  /// Runs [edit] and records exactly what it changed (after clamping) as the
  /// undo step.
  void _recordUndo(void Function() edit) {
    final a = acceptedRequests;
    final r = rejectedRequests;
    final c = completedTrips;
    final k = canceledTrips;
    edit();
    final delta = (
      accepted: acceptedRequests - a,
      rejected: rejectedRequests - r,
      completed: completedTrips - c,
      canceled: canceledTrips - k,
    );
    final changed =
        delta.accepted != 0 ||
        delta.rejected != 0 ||
        delta.completed != 0 ||
        delta.canceled != 0;
    _undoDelta = changed ? delta : null;
    _undoAvailable.value = changed;
  }

  void _clearUndo() {
    _undoDelta = null;
    _undoAvailable.value = false;
  }

  void _undo() {
    if (_backupRestoreInFlight || !_canUndo) return;
    final d = _undoDelta!;
    acceptedRequests = (acceptedRequests - d.accepted).clamp(0, 99999);
    rejectedRequests = (rejectedRequests - d.rejected).clamp(0, 99999);
    completedTrips = (completedTrips - d.completed).clamp(0, 99999);
    canceledTrips = (canceledTrips - d.canceled).clamp(0, 99999);
    _clearUndo();
    _scheduleSave();
  }

  void _change(String key, int delta) {
    if (_backupRestoreInFlight) return;
    _recordUndo(() {
      switch (key) {
        case _keyAccepted:
          acceptedRequests = (acceptedRequests + delta).clamp(0, 99999);
          if (delta > 0 && _autoCompleteTrips) {
            completedTrips = (completedTrips + delta).clamp(0, 99999);
          }
        case _keyRejected:
          rejectedRequests = (rejectedRequests + delta).clamp(0, 99999);
        case _keyCompleted:
          completedTrips = (completedTrips + delta).clamp(0, 99999);
        case _keyCanceled:
          canceledTrips = (canceledTrips + delta).clamp(0, 99999);
      }
    });
    _scheduleSave();
  }

  void _setCounter(String key, int value) {
    if (_backupRestoreInFlight) return;
    final clamped = value.clamp(0, 99999);
    _recordUndo(() {
      switch (key) {
        case _keyAccepted:
          acceptedRequests = clamped;
        case _keyRejected:
          rejectedRequests = clamped;
        case _keyCompleted:
          completedTrips = clamped;
        case _keyCanceled:
          canceledTrips = clamped;
      }
    });
    _scheduleSave();
  }

  Future<void> _setAutoCompleteTrips(bool enabled) async {
    setState(() => _autoCompleteTrips = enabled);
    _publishSettings();
    final prefs = await _getPrefs();
    await prefs.setBool(_keyAutoComplete, enabled);
    _notifyOverlaySettings();
  }

  Future<void> _setKeepScreenOn(bool enabled) async {
    setState(() => _keepScreenOn = enabled);
    _publishSettings();
    final prefs = await _getPrefs();
    await prefs.setBool(_keyKeepScreenOn, enabled);
    _applyWakelockPolicy();
  }

  Future<void> _setAutoUpdate(bool enabled) async {
    setState(() => _autoUpdate = enabled);
    _publishSettings();
    final prefs = await _getPrefs();
    await GithubAccess.setAutoUpdate(prefs, enabled);
  }

  Future<void> _setAutoEvents(bool enabled) async {
    setState(() => _autoEvents = enabled);
    _publishSettings();
    final prefs = await _getPrefs();
    await GithubAccess.setAutoEvents(prefs, enabled);
  }

  Future<void> _setPillOrientation(PillOrientation orientation) async {
    if (_pillOrientation == orientation) return;
    setState(() => _pillOrientation = orientation);
    _publishSettings();
    final prefs = await _getPrefs();
    await prefs.setString(PillOrientation.prefsKey, orientation.name);
    if (prefs.containsKey(PillOrientation.legacyBoolKey)) {
      await prefs.remove(PillOrientation.legacyBoolKey);
    }
    if (!_overlayActive || _overlayToggleBusy) return;
    await _reopenOverlayPreservingPosition();
  }

  /// Persists the optional cancellation button and, when the pill is already
  /// showing, closes and reopens it so the native window matches the new
  /// width or height. Live resize from this isolate is unreliable.
  Future<void> _setOverlayShowCancelButton(bool enabled) async {
    if (_showOverlayCancelButton == enabled) return;
    setState(() => _showOverlayCancelButton = enabled);
    _publishSettings();
    final prefs = await _getPrefs();
    await prefs.setBool(OverlayWidget.cancelButtonPrefsKey, enabled);
    if (!_overlayActive || _overlayToggleBusy) return;
    await _reopenOverlayPreservingPosition();
  }

  Future<void> _showEditCounterDialog({
    required String title,
    required int currentValue,
    required void Function(int value) onSave,
  }) async {
    final parsed = await showDialog<int>(
      context: context,
      builder: (ctx) => DialogTextControllerScope(
        initialText: '$currentValue',
        builder: (ctx, controller) => AlertDialog(
          backgroundColor: AppColors.card,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            title,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              color: Colors.white,
              fontWeight: FontWeight.w900,
            ),
          ),
          content: TextField(
            controller: controller,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            autofocus: true,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              color: Colors.white,
              fontSize: 24,
              fontWeight: FontWeight.w700,
            ),
            decoration: InputDecoration(
              filled: true,
              fillColor: const Color(0x0AFFFFFF),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(
                S.cancel,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  color: AppColors.mutedText,
                ),
              ),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.of(ctx).pop(int.tryParse(controller.text.trim())),
              child: Text(
                S.save,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  color: _emerald,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (parsed == null || !mounted) return;
    onSave(parsed);
  }

  Future<void> _setLanguage(AppLang lang) async {
    S.setLang(lang);
    if (!mounted) return;
    // Rebuild cached chrome (bottom bar + version footer) immediately so a
    // language switch cannot leave last-frame Turkish labels on screen.
    setState(() => _currentLang = lang);
    _publishSettings();
    final prefs = await _getPrefs();
    await prefs.setString(_keyLang, lang.name);
    _notifyOverlaySettings();
  }

  static const _defaultOverlayStart = OverlayPosition(0, 60);

  Future<void> _toggleOverlay() async {
    // Showing/closing the native overlay round-trips through the platform
    // channel and the permission screen; without this guard the button just
    // sits there looking dead and re-fires on every impatient tap.
    if (_overlayToggleBusy || _backupRestoreInFlight) return;
    setState(() => _overlayToggleBusy = true);
    try {
      final active = await FlutterOverlayWindow.isActive();

      if (active) {
        await FlutterOverlayWindow.closeOverlay();
        if (!mounted) return;
        setState(() => _overlayActive = false);
        return;
      }

      await _showOverlayWindow();
    } on PlatformException catch (e, s) {
      loge('overlay toggle failed', name: 'home', error: e, stack: s);
      if (!mounted) return;
      unawaited(_refreshOverlayState());
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(S.overlayToggleFailed),
          backgroundColor: AppColors.card,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _overlayToggleBusy = false);
      } else {
        _overlayToggleBusy = false;
      }
    }
  }

  Future<void> _showOverlayWindow({OverlayPosition? startPosition}) async {
    final granted = await FlutterOverlayWindow.isPermissionGranted();
    if (!granted) {
      await FlutterOverlayWindow.requestPermission();
      final check = await FlutterOverlayWindow.isPermissionGranted();
      if (!check) return;
    }
    if (!mounted) return;

    // Shade-only with notifications blocked would start a service with no
    // visible controls at all. Drop back to the pill instead.
    var hidden = ShadeControls.pillHidden(
      notificationControls: _notificationControls,
      hidePill: _hidePill,
    );
    if (hidden && await _notificationsAllowed() == false) {
      await _turnOffNotificationControls();
      hidden = false;
    }
    if (!mounted) return;

    // Native window sized to the pill (dp) so touches pass through elsewhere.
    // resizeOverlay from the main isolate is unreliable — orientation changes
    // close+reopen with these dimensions instead.
    await FlutterOverlayWindow.showOverlay(
      width: OverlayWidget.windowWidthDp(
        _pillOrientation,
        showCancel: _showOverlayCancelButton,
      ),
      height: OverlayWidget.windowHeightDp(
        _pillOrientation,
        showCancel: _showOverlayCancelButton,
      ),
      alignment: OverlayAlignment.topLeft,
      visibility: NotificationVisibility.visibilitySecret,
      flag: OverlayFlag.defaultFlag,
      enableDrag: true,
      positionGravity: PositionGravity.none,
      startPosition: startPosition ?? _defaultOverlayStart,
      overlayTitle: 'RateHelper',
      hidden: hidden,
    );

    await OverlaySync.notifyCountersChanged();

    if (!mounted) return;
    _bindOverlayListener();
    setState(() => _overlayActive = true);
  }

  Future<void> _reopenOverlayPreservingPosition() async {
    if (_overlayToggleBusy) return;
    setState(() => _overlayToggleBusy = true);
    OverlayPosition start = _defaultOverlayStart;
    try {
      if (await FlutterOverlayWindow.isActive()) {
        try {
          start = await FlutterOverlayWindow.getOverlayPosition();
        } catch (_) {
          start = _defaultOverlayStart;
        }
        await FlutterOverlayWindow.closeOverlay();
      }
      if (!mounted) return;
      await _showOverlayWindow(startPosition: start);
    } on PlatformException catch (e, s) {
      loge('overlay reopen failed', name: 'home', error: e, stack: s);
      if (!mounted) return;
      unawaited(_refreshOverlayState());
    } finally {
      if (mounted) {
        setState(() => _overlayToggleBusy = false);
      } else {
        _overlayToggleBusy = false;
      }
    }
  }

  String _formatTapDate(DateTime dt) {
    final months = S.months;
    return '${dt.day} ${months[dt.month]}';
  }

  Future<void> _showHistory() async {
    final prefs = await _getPrefs();
    await TapHistoryStore.instance.migrateFromPrefs(prefs);
    final stored = prefs.getStringList(_keyArchive) ?? [];
    final collapsed = collapseWeeklyArchive(stored);
    if (!listEquals(stored, collapsed)) {
      await prefs.setStringList(_keyArchive, collapsed);
    }
    final archive = collapsed.reversed.toList();
    final taps = await TapHistoryStore.instance.readNewestFirst();

    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.sheet,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => _HistorySheet(
        archive: archive,
        currentGoal: _selectedGoal,
        taps: taps,
        formatTapDate: _formatTapDate,
      ),
    );
  }

  Future<void> _showManualResetDialog() async {
    if (_backupRestoreInFlight) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          S.resetWeekTitle,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: Colors.white,
            fontWeight: FontWeight.w900,
          ),
        ),
        content: Text(
          S.resetConfirm,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: AppColors.mutedText,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(
              S.cancel,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                color: AppColors.mutedText,
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              S.reset,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                color: _crimson,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final prefs = await _getPrefs();
      await _performReset(prefs);
    }
  }

  void _showBackupSnackBar(ScaffoldMessengerState? messenger, String message) {
    final target =
        messenger ?? (mounted ? ScaffoldMessenger.maybeOf(context) : null);
    if (target == null) return;
    target.showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.card),
    );
  }

  /// Safely settles the overlay, debounced Home counter writes, and native
  /// pending steering-wheel taps before any backup or restore operation.
  ///
  /// Returns `false` if any component cannot be safely quiesced or persisted,
  /// so the caller aborts without risking data loss.
  Future<bool> _quiesceForBackupOrRestore() async {
    try {
      // 1. Flush any debounced or unpersisted Home counter delta to disk with
      //    read-back verification BEFORE reading back from disk or closing the
      //    overlay.
      final hadDebounce = _saveDebounce?.isActive ?? false;
      _saveDebounce?.cancel();
      final acceptedDelta = acceptedRequests - _baselineAccepted;
      final rejectedDelta = rejectedRequests - _baselineRejected;
      final completedDelta = completedTrips - _baselineCompleted;
      final canceledDelta = canceledTrips - _baselineCanceled;
      if (hadDebounce ||
          acceptedDelta != 0 ||
          rejectedDelta != 0 ||
          completedDelta != 0 ||
          canceledDelta != 0) {
        final saved = await ShiftCounterStore.instance.applyDeltaVerified(
          acceptedDelta: acceptedDelta,
          rejectedDelta: rejectedDelta,
          completedDelta: completedDelta,
          canceledDelta: canceledDelta,
        );
        if (mounted) {
          acceptedRequests = saved.accepted;
          rejectedRequests = saved.rejected;
          completedTrips = saved.completed;
          canceledTrips = saved.canceled;
          _syncBaseline();
        }
      }

      // 2. If the overlay is active, close it (which triggers the native
      //    flush-request handshake) and verify it is no longer active.
      bool overlayWasActive = false;
      try {
        overlayWasActive = await FlutterOverlayWindow.isActive();
      } on MissingPluginException {
        overlayWasActive = false;
      }
      if (overlayWasActive) {
        bool? closed;
        bool stillActive = false;
        try {
          closed = await FlutterOverlayWindow.closeOverlay();
          stillActive = await FlutterOverlayWindow.isActive();
        } on MissingPluginException {
          closed = true;
          stillActive = false;
        }
        if (closed == false || stillActive) {
          return false;
        }
        if (mounted) {
          setState(() => _overlayActive = false);
        } else {
          _overlayActive = false;
        }
      }

      // Reload stored counters so any final flush from the overlay is in memory.
      await _applyStoredCounters();

      // 3. Reconcile native pending steering-wheel taps using a two-phase
      //    peek -> verified disk write -> synchronous commit ack.
      Map<dynamic, dynamic>? peeked;
      try {
        peeked = await _kSysChannel.invokeMethod<Map<dynamic, dynamic>>(
          'peekPendingTaps',
        );
      } on MissingPluginException {
        peeked = null;
      }
      if (peeked != null) {
        final int pendingAcc = (peeked['accepted'] as int? ?? 0).clamp(
          0,
          99999,
        );
        final int pendingRej = (peeked['rejected'] as int? ?? 0).clamp(
          0,
          99999,
        );
        if (pendingAcc > 0 || pendingRej > 0) {
          final int pendingComp = (_autoCompleteTrips && pendingAcc > 0)
              ? pendingAcc
              : 0;
          final saved = await ShiftCounterStore.instance.applyDeltaVerified(
            acceptedDelta: pendingAcc,
            rejectedDelta: pendingRej,
            completedDelta: pendingComp,
          );
          bool? acked;
          try {
            acked = await _kSysChannel.invokeMethod<bool>('ackPendingTaps', {
              'accepted': pendingAcc,
              'rejected': pendingRej,
            });
          } catch (_) {
            acked = false;
          }
          if (acked != true) {
            // Roll back the disk delta so the unacknowledged native taps are
            // not double-counted later, then abort.
            try {
              final reverted = await ShiftCounterStore.instance
                  .applyDeltaVerified(
                    acceptedDelta: -pendingAcc,
                    rejectedDelta: -pendingRej,
                    completedDelta: -pendingComp,
                  );
              if (mounted) {
                acceptedRequests = reverted.accepted;
                rejectedRequests = reverted.rejected;
                completedTrips = reverted.completed;
                canceledTrips = reverted.canceled;
                _syncBaseline();
              }
            } catch (_) {}
            return false;
          }
          if (mounted) {
            acceptedRequests = saved.accepted;
            rejectedRequests = saved.rejected;
            completedTrips = saved.completed;
            canceledTrips = saved.canceled;
            _syncBaseline();
          }
        }
      }

      return true;
    } catch (e, s) {
      loge(
        'quiesce for backup/restore failed',
        name: 'home',
        error: e,
        stack: s,
      );
      return false;
    }
  }

  static String _formatBackupFileName(DateTime now) {
    String two(int n) => n.toString().padLeft(2, '0');
    return 'ratehelper_backup_${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}.json';
  }

  /// Version name for backup metadata. Prefers the already-loaded package info
  /// and falls back to the updater's installed version instead of a stale
  /// hardcoded release number. An empty result is written as "unknown" by
  /// [BackupService.createBackupJson].
  Future<String> _resolveVersionLabel() async {
    final loaded = _appVersion?.trim();
    if (loaded != null && loaded.isNotEmpty) return loaded;
    final installed = await UpdateService.instance.installedVersion();
    return installed == AppVersion.zero ? '' : installed.label;
  }

  Future<void> _backupData(BuildContext settingsContext) async {
    if (_backupRestoreInFlight) return;
    _backupRestoreInFlight = true;
    final messenger = settingsContext.mounted
        ? ScaffoldMessenger.maybeOf(settingsContext)
        : null;
    try {
      final ready = await _quiesceForBackupOrRestore();
      if (!ready) {
        _showBackupSnackBar(messenger, S.backupOverlayBusyError);
        return;
      }

      // Run overdue Monday 04:00 reset check before snapshotting so an ended
      // week's counters are archived cleanly before export.
      await _loadAndCheckReset();
      final prefs = await _getPrefs();
      final now = _nowWarsaw();
      final appVersion = await _resolveVersionLabel();
      final jsonContent = await BackupService.createBackupJson(
        prefs: prefs,
        appVersion: appVersion,
        now: now,
      );
      final fileName = _formatBackupFileName(now);

      String? saveStatus;
      try {
        saveStatus = await _kSysChannel.invokeMethod<String>('saveBackupFile', {
          'fileName': fileName,
          'content': jsonContent,
        });
      } on MissingPluginException {
        saveStatus = null;
      }

      if (saveStatus == 'saved') {
        _showBackupSnackBar(messenger, S.backupSuccess);
        return;
      }
      if (saveStatus == 'cancelled') {
        return;
      }

      // Fallback when DocumentsUI is unavailable on the device: share the
      // portable JSON file via the Android system share sheet.
      // The backup is unencrypted (earnings, driver name), so it lives in its
      // own cache folder that is wiped before and after every share.
      try {
        final tempDir = await getTemporaryDirectory();
        final shareDir = Directory(
          '${tempDir.path}${Platform.pathSeparator}backup_share',
        );
        if (await shareDir.exists()) {
          await shareDir.delete(recursive: true);
        }
        await shareDir.create(recursive: true);
        final file = File('${shareDir.path}${Platform.pathSeparator}$fileName');
        try {
          await file.writeAsString(jsonContent, flush: true);
          final res = await SharePlus.instance.share(
            ShareParams(
              files: [XFile(file.path, mimeType: 'application/json')],
              subject: fileName,
            ),
          );
          if (res.status == ShareResultStatus.success) {
            _showBackupSnackBar(messenger, S.backupSuccess);
          }
        } finally {
          try {
            if (await file.exists()) await file.delete();
          } catch (_) {}
        }
      } catch (e, s) {
        loge('backup share fallback failed', name: 'home', error: e, stack: s);
        _showBackupSnackBar(messenger, S.backupFailed);
      }
    } catch (e, s) {
      loge('backup failed', name: 'home', error: e, stack: s);
      _showBackupSnackBar(messenger, S.backupFailed);
    } finally {
      _backupRestoreInFlight = false;
    }
  }

  Future<void> _restoreData(BuildContext settingsContext) async {
    if (_backupRestoreInFlight) return;
    _backupRestoreInFlight = true;
    final messenger = settingsContext.mounted
        ? ScaffoldMessenger.maybeOf(settingsContext)
        : null;
    try {
      final ready = await _quiesceForBackupOrRestore();
      if (!ready) {
        _showBackupSnackBar(messenger, S.backupOverlayBusyError);
        return;
      }

      Map<dynamic, dynamic>? pickReply;
      try {
        pickReply = await _kSysChannel.invokeMethod<Map<dynamic, dynamic>>(
          'pickBackupFile',
        );
      } catch (e, s) {
        loge('pickBackupFile failed', name: 'home', error: e, stack: s);
        _showBackupSnackBar(messenger, S.restoreFailed);
        return;
      }

      if (pickReply == null) return;
      final status = pickReply['status'] as String?;
      if (status == 'cancelled') return;
      if (status == 'too_large') {
        _showBackupSnackBar(messenger, S.backupFileTooLarge);
        return;
      }
      final rawContent = pickReply['content'];
      if (status != 'ok' || rawContent is! String) {
        _showBackupSnackBar(messenger, S.backupInvalidFile);
        return;
      }

      final ValidatedBackup validated;
      try {
        validated = await BackupService.validateBackupJsonInBackground(
          rawContent,
          now: _nowWarsaw(),
        );
      } on BackupValidationException catch (e) {
        final msg = switch (e.code) {
          BackupErrorCode.unsupportedVersion => S.backupUnsupportedVersion,
          BackupErrorCode.tooLarge => S.backupFileTooLarge,
          _ => S.backupInvalidFile,
        };
        _showBackupSnackBar(messenger, msg);
        return;
      } catch (_) {
        _showBackupSnackBar(messenger, S.backupInvalidFile);
        return;
      }

      final bool confirmed;
      if (settingsContext.mounted) {
        confirmed = await showRestoreBackupPreviewDialog(
          settingsContext,
          validated.preview,
        );
      } else if (mounted) {
        confirmed = await showRestoreBackupPreviewDialog(
          context,
          validated.preview,
        );
      } else {
        return;
      }
      if (!confirmed) return;

      // Re-verify quiescence right before committing the restore in case an
      // external event occurred while the confirmation dialog was open.
      final stillReady = await _quiesceForBackupOrRestore();
      if (!stillReady) {
        _showBackupSnackBar(messenger, S.backupOverlayBusyError);
        return;
      }

      final prefs = await _getPrefs();
      await BackupService.restoreBackup(
        validated,
        prefs: prefs,
        now: _nowWarsaw(),
      );

      _clearUndo();
      final savedLangStr = prefs.getString(_keyLang);
      if (savedLangStr != null) {
        final lang = AppLang.values.firstWhere(
          (l) => l.name == savedLangStr,
          orElse: () => _currentLang,
        );
        S.setLang(lang);
        if (mounted) {
          setState(() => _currentLang = lang);
        } else {
          _currentLang = lang;
        }
      }
      activeDriverMode = DriverMode.parse(prefs.getString(DriverMode.key));
      GithubAccess.publishLastCheck(GithubAccess.readLastCheck(prefs));

      await _loadAndCheckReset();
      unawaited(_syncSteeringWheelState());
      unawaited(_syncNotificationControlsState());
      _showBackupSnackBar(messenger, S.restoreSuccess);
    } catch (e, s) {
      loge('restore failed', name: 'home', error: e, stack: s);
      await _loadAndCheckReset();
      _showBackupSnackBar(messenger, S.restoreFailed);
    } finally {
      _backupRestoreInFlight = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final logoCachePx = (28 * MediaQuery.devicePixelRatioOf(context)).round();
    // Covers home's own surface. The root listener in main.dart adds the
    // pushed routes this one cannot see; both feeds are idempotent, and
    // keeping this one means HomeScreen still manages its own wakelock when
    // pumped without that wrapper.
    return Listener(
      onPointerDown: (_) => _onUserInteraction(),
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          leading: ValueListenableBuilder<bool>(
            valueListenable: _undoAvailable,
            builder: (context, canUndo, _) => IconButton(
              icon: Icon(
                Icons.undo_rounded,
                color: canUndo ? Colors.white : const Color(0x26FFFFFF),
              ),
              onPressed: canUndo ? _undo : null,
            ),
          ),
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0x33FFFFFF), width: 1),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: Image.asset(
                    'assets/logo.png',
                    width: 28,
                    height: 28,
                    cacheWidth: logoCachePx,
                    cacheHeight: logoCachePx,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: _cardColor,
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: const Icon(
                        Icons.local_taxi_rounded,
                        color: Colors.white,
                        size: 18,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              const Text(
                'RateHelper',
                style: TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                  letterSpacing: 0.3,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _overlayActive ? _emerald : const Color(0x44FFFFFF),
                  boxShadow: _overlayActive
                      ? [
                          BoxShadow(
                            color: _emerald.withValues(alpha: 0.55),
                            blurRadius: 6,
                          ),
                        ]
                      : null,
                ),
              ),
            ],
          ),
          actions: [
            IconButton(
              tooltip: S.settingsTitle,
              onPressed: () => unawaited(_openSettings()),
              icon: const Icon(Icons.settings_outlined, color: Colors.white),
            ),
          ],
        ),
        body: Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            SafeArea(
              bottom: false,
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  20,
                  4,
                  20,
                  MediaQuery.paddingOf(context).bottom,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildTripGoalSelectorChip(),
                    const SizedBox(height: 12),
                    ListenableBuilder(
                      listenable: _ratesListenable,
                      builder: (context, _) {
                        if (!_initialLoadDone) {
                          return const SizedBox(
                            height: 110,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(child: _RateCardSkeleton()),
                                SizedBox(width: 12),
                                Expanded(child: _RateCardSkeleton()),
                              ],
                            ),
                          );
                        }
                        final cancelColor =
                            cancellationRate >= kWeeklyCancelCeiling
                            ? _crimson
                            : _emerald;
                        final recovery = neededForRecovery;
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(
                              height: 110,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(
                                    flex: 1,
                                    child: _buildRateCard(
                                      label: S.acceptRate,
                                      value: S.formatPercent(
                                        acceptanceRate.toStringAsFixed(2),
                                      ),
                                      color: _acceptRateColor,
                                      hasGlow: true,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    flex: 1,
                                    child: _buildRateCard(
                                      label: S.cancelRate,
                                      value: S.formatPercent(
                                        cancellationRate.toStringAsFixed(2),
                                      ),
                                      color: cancelColor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (recovery != null) ...[
                              const SizedBox(height: 12),
                              _buildWarningCard(
                                icon: Icons.trending_up_rounded,
                                color: _amber,
                                text: S.recovery(
                                  recovery,
                                  _selectedGoal.requiredAcceptRate!,
                                ),
                              ),
                            ] else if (_selectedGoal.requiredAcceptRate !=
                                    null &&
                                acceptanceRate >=
                                    _selectedGoal.requiredAcceptRate! &&
                                acceptanceRate <
                                    _selectedGoal.requiredAcceptRate! +
                                        AMBER_BUFFER) ...[
                              const SizedBox(height: AppSpacing.sm + 4),
                              _buildWarningCard(
                                icon: Icons.shield_rounded,
                                color: _amber,
                                text: S.safeButClose,
                              ),
                            ],
                            if (_selectedGoal != TripGoal.tier0)
                              Builder(
                                builder: (context) {
                                  final budget = maxCancellationsBudget;
                                  if (budget == null) {
                                    return const SizedBox.shrink();
                                  }

                                  final isOverLimit = budget < 0;
                                  final isZeroBudget = budget == 0;

                                  final textColor = isOverLimit
                                      ? _crimson
                                      : (isZeroBudget ? _amber : _emerald);

                                  final icon = isOverLimit
                                      ? Icons.warning_amber_rounded
                                      : (isZeroBudget
                                            ? Icons.shield_rounded
                                            : Icons.info_outline_rounded);

                                  final text = isOverLimit
                                      ? S.cancellationLimitExceeded
                                      : S.maxAdditionalCancellations(budget);

                                  return Column(
                                    children: [
                                      const SizedBox(height: 12),
                                      _buildWarningCard(
                                        icon: icon,
                                        color: textColor,
                                        text: text,
                                      ),
                                    ],
                                  );
                                },
                              ),
                          ],
                        );
                      },
                    ),

                    const SizedBox(height: 32),

                    _sectionHeader(S.requests),
                    const SizedBox(height: 12),
                    _CounterRow(
                      label: S.accepted,
                      valueListenable: _accepted,
                      loading: !_initialLoadDone,
                      onDelta: (d) => _change(_keyAccepted, d),
                      onEdit: () => _showEditCounterDialog(
                        title: S.editAcceptedTitle,
                        currentValue: acceptedRequests,
                        onSave: (v) => _setCounter(_keyAccepted, v),
                      ),
                    ),
                    const SizedBox(height: 10),
                    _CounterRow(
                      label: S.rejected,
                      valueListenable: _rejected,
                      loading: !_initialLoadDone,
                      onDelta: (d) => _change(_keyRejected, d),
                      onEdit: () => _showEditCounterDialog(
                        title: S.editRejectedTitle,
                        currentValue: rejectedRequests,
                        onSave: (v) => _setCounter(_keyRejected, v),
                      ),
                    ),

                    const SizedBox(height: 28),

                    _sectionHeader(S.trips),
                    const SizedBox(height: 12),
                    _CounterRow(
                      label: S.completed,
                      valueListenable: _completed,
                      loading: !_initialLoadDone,
                      onDelta: (d) => _change(_keyCompleted, d),
                      onEdit: () => _showEditCounterDialog(
                        title: S.editCompletedTitle,
                        currentValue: completedTrips,
                        onSave: (v) => _setCounter(_keyCompleted, v),
                      ),
                    ),
                    const SizedBox(height: 10),
                    _CounterRow(
                      label: S.cancelled,
                      valueListenable: _canceled,
                      loading: !_initialLoadDone,
                      onDelta: (d) => _change(_keyCanceled, d),
                      onEdit: () => _showEditCounterDialog(
                        title: S.editCancelledTitle,
                        currentValue: canceledTrips,
                        onSave: (v) => _setCounter(_keyCanceled, v),
                      ),
                    ),

                    const SizedBox(height: 28),

                    SizedBox(
                      width: double.infinity,
                      child: AppDangerButton(
                        label: S.resetWeek,
                        icon: Icons.refresh_rounded,
                        onTap: _showManualResetDialog,
                      ),
                    ),

                    const SizedBox(height: 20),
                    KeyedSubtree(
                      key: ValueKey('footer-$_currentLang'),
                      child: Column(
                        children: [
                          Center(child: _buildDesignerSignature()),
                          const SizedBox(height: 12),
                          Center(child: _buildReleaseInfoRow()),
                        ],
                      ),
                    ),
                    // Clears the floating dock (bar + its 24dp bottom margin).
                    const SizedBox(height: 110),
                  ],
                ),
              ),
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  16,
                  0,
                  16,
                  24 + MediaQuery.paddingOf(context).bottom,
                ),
                child: KeyedSubtree(
                  key: ValueKey('nav-$_currentLang'),
                  child: _buildBottomActionBar(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomActionBar() {
    return Material(
      color: AppColors.elevated,
      elevation: 12,
      shadowColor: Colors.black54,
      borderRadius: BorderRadius.circular(32),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(32),
          border: Border.all(color: AppColors.hairline),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: _BottomBarAction(
                icon: Icons.local_gas_station_rounded,
                label: S.quickFuelNavLabel,
                onTap: _openFuel,
              ),
            ),
            Expanded(
              child: _BottomBarWidgetToggle(
                active: _overlayActive,
                busy: _overlayToggleBusy,
                onTap: _toggleOverlay,
              ),
            ),
            Expanded(
              child: _BottomBarAction(
                icon: Icons.receipt_long_rounded,
                label: S.navLogs,
                onTap: _showHistory,
              ),
            ),
            Expanded(
              child: _BottomBarAction(
                icon: Icons.radar_rounded,
                label: 'Radar',
                onTap: _openRadar,
              ),
            ),
            Expanded(
              child: _BottomBarAction(
                icon: Icons.account_balance_wallet_rounded,
                label: S.navEarnings,
                onTap: _openEarnings,
              ),
            ),
          ],
        ),
      ),
    );
  }

  bool _navInFlight = false;

  Future<void> _pushGuarded(Widget Function() builder) async {
    if (_navInFlight) return; // swallow the accidental second tap
    _navInFlight = true;
    try {
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => builder()));
    } finally {
      _navInFlight = false;
    }
  }

  void _openRadar() => unawaited(_pushGuarded(() => const RadarScreen()));

  void _openFuel() => unawaited(_pushGuarded(FuelScreen.fromEnvironment));

  Future<void> _openSettings() async {
    _publishSettings();
    await _pushGuarded(() => SettingsScreen(bindings: _settingsBindings));
    if (mounted) setState(() {});
  }

  Future<void> _openEarnings() async {
    await _pushGuarded(() => const EarningsScreen());
    if (mounted) setState(() {});
  }

  Widget _buildDesignerSignature() {
    const gold = _designerGold;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: gold.withValues(alpha: 0.22), width: 1),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'KK383CT',
            style: TextStyle(
              fontFamily: AppFonts.jetBrainsMono,
              fontSize: 12,
              letterSpacing: 3.0,
              fontWeight: FontWeight.w600,
              color: gold.withValues(alpha: 0.82),
              height: 1.2,
            ),
          ),
          const SizedBox(height: 5),
          Container(width: 28, height: 1, color: gold.withValues(alpha: 0.18)),
          const SizedBox(height: 5),
          Text(
            S.designer.toUpperCase(),
            style: TextStyle(
              fontFamily: AppFonts.dmSans,
              fontSize: 8,
              fontWeight: FontWeight.w700,
              letterSpacing: 2.2,
              color: gold.withValues(alpha: 0.45),
              height: 1,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReleaseInfoRow() {
    final version = _appVersion;
    return Text(
      version == null ? 'RateHelper' : 'RateHelper v$version',
      textAlign: TextAlign.center,
      style: const TextStyle(
        fontFamily: AppFonts.dmSans,
        fontSize: 12,
        color: Colors.white38,
        letterSpacing: 1.5,
        fontWeight: FontWeight.w400,
        height: 1.2,
      ),
    );
  }

  Widget _buildTripGoalSelectorChip() {
    return GestureDetector(
      onTap: _showTripGoalSelector,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: _cardColor,
          border: _cardBorder,
          borderRadius: _cardRadius,
        ),
        child: Row(
          children: [
            const Icon(Icons.flag_rounded, color: _amber, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                S.tripGoalChip(
                  _selectedGoal.minTrips,
                  _selectedGoal.requiredAcceptRate,
                ),
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ),
            const Icon(
              Icons.expand_more_rounded,
              color: AppColors.mutedText,
              size: 20,
            ),
          ],
        ),
      ),
    );
  }

  void _showTripGoalSelector() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.dialog,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: Text(
                    S.tripGoalTitle,
                    style: const TextStyle(
                      fontFamily: AppFonts.dmSans,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                for (final goal in TripGoal.values) ...[
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    selected: _selectedGoal == goal,
                    selectedTileColor: AppColors.selected,
                    leading: Icon(
                      Icons.outlined_flag_rounded,
                      color: _selectedGoal == goal
                          ? _amber
                          : AppColors.mutedText,
                    ),
                    title: Text(
                      S.tripGoalOption(goal.minTrips, goal.requiredAcceptRate),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: AppFonts.dmSans,
                        fontSize: 14,
                        fontWeight: _selectedGoal == goal
                            ? FontWeight.w800
                            : FontWeight.w500,
                        color: _selectedGoal == goal
                            ? Colors.white
                            : AppColors.mutedText,
                      ),
                    ),
                    trailing: _selectedGoal == goal
                        ? const Icon(
                            Icons.check_circle_rounded,
                            color: _amber,
                            size: 20,
                          )
                        : null,
                    onTap: () {
                      Navigator.pop(ctx);
                      _setTripGoal(goal);
                    },
                  ),
                  const SizedBox(height: 4),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildRateCard({
    required String label,
    required String value,
    required Color color,
    bool hasGlow = false,
  }) {
    return Container(
      width: double.infinity,
      height: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: _cardColor,
        border: hasGlow
            ? Border.all(color: color.withValues(alpha: 0.4), width: 1.2)
            : _cardBorder,
        borderRadius: _cardRadius,
        boxShadow: hasGlow
            ? [
                BoxShadow(
                  color: color.withValues(alpha: 0.2),
                  blurRadius: 20,
                  spreadRadius: 1,
                ),
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.eyebrowStyle(AppColors.labelText),
          ),
          const SizedBox(height: AppSpacing.sm),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(value, style: T.rateFor(color)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWarningCard({
    required IconData icon,
    required Color color,
    required String text,
  }) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        border: Border.all(color: color.withValues(alpha: 0.25), width: 1),
        borderRadius: _cardRadius,
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(width: 5, color: color),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 14,
                ),
                child: Row(
                  children: [
                    Icon(icon, color: color, size: 20),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        text,
                        style: TextStyle(
                          fontFamily: AppFonts.dmSans,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: color,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: AppSpacing.xs),
      child: Text(
        title,
        style: AppTextStyles.eyebrowStyle(AppColors.labelText),
      ),
    );
  }

  /// The OS can switch the accessibility service off behind our back — OEM
  /// battery policies kill it, and the user can revoke it in system settings.
  /// Turn the toggle off rather than advertise a feature that is dead; one tap
  /// re-runs the permission flow. Left untouched when the check itself fails,
  /// so a channel error never disables a working counter.
  Future<void> _syncSteeringWheelState() async {
    if (!_steeringWheelEnabled && !_pendingSteeringWheelEnable) return;
    final bool? active;
    try {
      active = await _kSysChannel.invokeMethod<bool>(
        'isAccessibilityServiceEnabled',
      );
    } on PlatformException catch (e, s) {
      loge('Steering wheel sync failed', name: 'home', error: e, stack: s);
      return;
    }

    // The user was sent to Settings to switch the service on. Finish the
    // toggle for them once it actually reports active; anything less than a
    // definite `true` means keep waiting.
    if (_pendingSteeringWheelEnable) {
      if (active != true || !mounted) return;
      _pendingSteeringWheelEnable = false;
      setState(() => _steeringWheelEnabled = true);
      _publishSettings();
      final prefs = await _getPrefs();
      await prefs.setBool(_keySteeringWheel, true);
      return;
    }

    // Only a definite `false` turns the toggle back off — an unknown result
    // must not disable a working counter.
    if (active != false || !mounted) return;
    setState(() => _steeringWheelEnabled = false);
    _publishSettings();
    final prefs = await _getPrefs();
    await prefs.setBool(_keySteeringWheel, false);
  }

  Future<void> _setSteeringWheelCounter(bool enabled) async {
    if (enabled) {
      try {
        final bool isServiceActive =
            await _kSysChannel.invokeMethod('isAccessibilityServiceEnabled') ??
            false;
        if (!isServiceActive) {
          if (!mounted) return;
          final bool? open = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              backgroundColor: AppColors.dialogAlt,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              title: Text(
                S.steeringWheelDialogTitle,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
              // Longest body copy in the app (~180 chars in Polish) — must
              // stay scrollable on short screens.
              content: SingleChildScrollView(
                child: Text(
                  S.steeringWheelDialogDesc,
                  style: const TextStyle(
                    fontFamily: AppFonts.dmSans,
                    color: AppColors.mutedText,
                    height: 1.4,
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, kMinTouchTarget),
                  ),
                  child: Text(
                    S.cancel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: AppFonts.dmSans,
                      color: AppColors.mutedText,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, kMinTouchTarget),
                  ),
                  child: Text(
                    S.openSettings,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: AppFonts.dmSans,
                      color: _emerald,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          );
          if (open == true) {
            await _kSysChannel.invokeMethod('openAccessibilitySettings');
          }
          // The service is still off at this point either way: on cancel the
          // user declined, and on "open settings" the switch is flipped in
          // another app. Turning the toggle on here would claim the media
          // keys work when nothing is listening. _pendingSteeringWheelEnable
          // finishes the job on resume once the service reports active.
          _pendingSteeringWheelEnable = open == true;
          return;
        }
      } on PlatformException catch (e, s) {
        loge('Steering wheel check failed', name: 'home', error: e, stack: s);
        // Do not enable it if we couldn't check permissions.
        return;
      }
    }
    _pendingSteeringWheelEnable = false;
    setState(() => _steeringWheelEnabled = enabled);
    _publishSettings();
    final prefs = await _getPrefs();
    await prefs.setBool(_keySteeringWheel, enabled);
  }

  /// POST_NOTIFICATIONS is asked for here and nowhere else. The switch only
  /// turns on once Android confirms notifications are allowed; a denial
  /// leaves it off and says why.
  Future<void> _setNotificationControls(bool enabled) async {
    if (enabled == _notificationControls) return;
    if (enabled) {
      try {
        final allowed =
            await _kSysChannel.invokeMethod<bool>('areNotificationsAllowed') ??
            false;
        if (!allowed) {
          if (!mounted) return;
          final proceed = await _showNotificationControlsDialog(
            title: S.notificationControlsDialogTitle,
            body: S.notificationControlsDialogDesc,
            confirmLabel: S.notificationControlsContinue,
          );
          if (proceed != true) return;
          final granted =
              await _kSysChannel.invokeMethod<bool>(
                'requestNotificationPermission',
              ) ??
              false;
          if (!granted) {
            if (!mounted) return;
            final open = await _showNotificationControlsDialog(
              title: S.notificationControlsDeniedTitle,
              body: S.notificationControlsDeniedDesc,
              confirmLabel: S.openSettings,
            );
            if (open == true) {
              await _kSysChannel.invokeMethod<bool>('openNotificationSettings');
            }
            return;
          }
        }
      } on PlatformException catch (e, s) {
        loge(
          'Notification permission check failed',
          name: 'home',
          error: e,
          stack: s,
        );
        return;
      }
    }
    if (!mounted) return;
    if (!enabled) {
      await _turnOffNotificationControls();
      return;
    }
    setState(() => _notificationControls = true);
    _publishSettings();
    final prefs = await _getPrefs();
    await prefs.setBool(ShadeControls.prefsKey, true);
    _notifyOverlaySettings();
  }

  /// Turns the notification buttons off and, with them, shade-only mode, so
  /// the pill comes back instead of leaving a service with no controls. A
  /// running overlay shows the pill again on the settings push.
  Future<void> _turnOffNotificationControls() async {
    if (!mounted) return;
    setState(() {
      _notificationControls = false;
      _hidePill = false;
    });
    _publishSettings();
    final prefs = await _getPrefs();
    await prefs.setBool(ShadeControls.prefsKey, false);
    await prefs.setBool(ShadeControls.hidePillPrefsKey, false);
    _notifyOverlaySettings();
  }

  /// Shade-only mode. Only offered while the notification buttons are on,
  /// and re-checks the permission on the way in: a hidden pill plus a
  /// blocked notification would be a running service nobody can see.
  Future<void> _setHidePill(bool enabled) async {
    if (enabled == _hidePill) return;
    if (enabled) {
      if (!_notificationControls) return;
      final allowed = await _notificationsAllowed();
      if (!mounted || allowed == null) return;
      if (!allowed) {
        await _turnOffNotificationControls();
        if (!mounted) return;
        final open = await _showNotificationControlsDialog(
          title: S.notificationControlsDeniedTitle,
          body: S.notificationControlsDeniedDesc,
          confirmLabel: S.openSettings,
        );
        if (open == true) {
          await _kSysChannel.invokeMethod<bool>('openNotificationSettings');
        }
        return;
      }
    }
    if (!mounted) return;
    setState(() => _hidePill = enabled);
    _publishSettings();
    final prefs = await _getPrefs();
    await prefs.setBool(ShadeControls.hidePillPrefsKey, enabled);
    _notifyOverlaySettings();
  }

  /// Null when the platform call failed — callers treat that as "unknown"
  /// and change nothing.
  Future<bool?> _notificationsAllowed() async {
    try {
      return await _kSysChannel.invokeMethod<bool>('areNotificationsAllowed');
    } on PlatformException catch (e, s) {
      loge(
        'Notification permission check failed',
        name: 'home',
        error: e,
        stack: s,
      );
      return null;
    }
  }

  /// Notifications can be switched off in system settings behind our back.
  /// Same rule as the steering wheel: only a definite `false` turns the
  /// switch off, and quietly — one tap re-runs the permission flow. This
  /// also ends shade-only mode, so a running overlay shows the pill again.
  Future<void> _syncNotificationControlsState() async {
    if (!_notificationControls) return;
    final allowed = await _notificationsAllowed();
    if (allowed != false || !mounted || !_notificationControls) return;
    await _turnOffNotificationControls();
  }

  Future<bool?> _showNotificationControlsDialog({
    required String title,
    required String body,
    required String confirmLabel,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.dialogAlt,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          title,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: Colors.white,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: SingleChildScrollView(
          child: Text(
            body,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              color: AppColors.mutedText,
              height: 1.4,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, kMinTouchTarget),
            ),
            child: Text(
              S.cancel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                color: AppColors.mutedText,
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, kMinTouchTarget),
            ),
            child: Text(
              confirmLabel,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                color: _emerald,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Same chrome as [_HomeScreenState._buildRateCard], empty, pulsing — so the
/// first frame of a shift is a skeleton rather than `%100,00` / `0` that then
/// snap to the real week.
class _RateCardSkeleton extends StatelessWidget {
  const _RateCardSkeleton();

  @override
  Widget build(BuildContext context) {
    return AppShimmer(
      child: Container(
        width: double.infinity,
        height: double.infinity,
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: AppColors.card,
          border: Border.all(color: AppColors.cardBorderColor, width: 1),
          borderRadius: AppRadius.mdBorder,
        ),
        child: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppSkeletonBar(width: 72, height: 10),
            SizedBox(height: AppSpacing.sm),
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: AppSkeletonBar(width: 96, height: 36),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Isolated so a +/- tap rebuilds only this row, not the whole home screen.
class _CounterRow extends StatelessWidget {
  const _CounterRow({
    required this.label,
    required this.valueListenable,
    required this.onDelta,
    this.onEdit,
    this.loading = false,
  });

  final String label;
  final ValueNotifier<int> valueListenable;
  final void Function(int delta) onDelta;
  final VoidCallback? onEdit;
  final bool loading;

  static const _valueStyle = AppTextStyles.hero;

  static const _labelStyle = TextStyle(
    fontFamily: AppFonts.dmSans,
    fontSize: AppTextStyles.caption,
    fontWeight: FontWeight.w600,
    color: AppColors.mutedText,
  );

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.card,
          border: Border.all(color: AppColors.cardBorderColor, width: 1),
          borderRadius: AppRadius.mdBorder,
        ),
        padding: const EdgeInsets.only(
          left: AppSpacing.lg,
          top: AppSpacing.md,
          bottom: AppSpacing.md,
          right: AppSpacing.sm,
        ),
        child: ValueListenableBuilder<int>(
          valueListenable: valueListenable,
          builder: (context, value, _) {
            return Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: _labelStyle),
                      const SizedBox(height: AppSpacing.xs),
                      GestureDetector(
                        onTap: loading || onEdit == null
                            ? null
                            : () {
                                HapticFeedback.selectionClick();
                                onEdit!();
                              },
                        onLongPress: loading || onEdit == null
                            ? null
                            : () {
                                HapticFeedback.mediumImpact();
                                onEdit!();
                              },
                        behavior: HitTestBehavior.opaque,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (loading)
                              const AppShimmer(
                                child: AppSkeletonBar(width: 56, height: 32),
                              )
                            else
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text('$value', style: _valueStyle),
                              ),
                            if (onEdit != null) ...[
                              const SizedBox(width: AppSpacing.sm),
                              const Icon(
                                Icons.edit_rounded,
                                size: 20,
                                color: AppColors.labelText,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                AppIconActionButton(
                  icon: Icons.remove_rounded,
                  tintColor: AppColors.crimson,
                  onTap: loading
                      ? null
                      : () {
                          HapticFeedback.mediumImpact();
                          onDelta(-1);
                        },
                ),
                const SizedBox(width: AppSpacing.sm),
                AppIconActionButton(
                  icon: Icons.add_rounded,
                  tintColor: AppColors.emerald,
                  onTap: loading
                      ? null
                      : () {
                          HapticFeedback.lightImpact();
                          onDelta(1);
                        },
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _BottomBarAction extends StatelessWidget {
  const _BottomBarAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadius.mdBorder,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: const BoxDecoration(
                  color: Color(0x0AFFFFFF),
                  borderRadius: AppRadius.smBorder,
                ),
                child: Icon(icon, color: Colors.white, size: 22),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: AppTextStyles.eyebrow,
                  fontWeight: FontWeight.w700,
                  color: AppColors.mutedText,
                  letterSpacing: 0.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BottomBarWidgetToggle extends StatelessWidget {
  const _BottomBarWidgetToggle({
    required this.active,
    required this.busy,
    required this.onTap,
  });

  static const _emerald = AppColors.emerald;

  final bool active;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: busy ? null : onTap,
        borderRadius: AppRadius.mdBorder,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: active ? _emerald : Colors.transparent,
                  borderRadius: AppRadius.smBorder,
                  border: Border.all(
                    color: active ? _emerald : _emerald.withValues(alpha: 0.55),
                    width: 1.5,
                  ),
                ),
                child: busy
                    ? const Center(
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              Colors.white,
                            ),
                          ),
                        ),
                      )
                    : Icon(
                        active ? Icons.stop_rounded : Icons.play_arrow_rounded,
                        color: active ? Colors.white : _emerald,
                        size: 26,
                      ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                active ? S.widgetStop : S.widgetStart,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: active
                    ? const TextStyle(
                        fontFamily: AppFonts.dmSans,
                        fontSize: AppTextStyles.eyebrow,
                        fontWeight: FontWeight.w800,
                        color: AppColors.emerald,
                        letterSpacing: 0.2,
                      )
                    : const TextStyle(
                        fontFamily: AppFonts.dmSans,
                        fontSize: AppTextStyles.eyebrow,
                        fontWeight: FontWeight.w800,
                        color: AppColors.mutedText,
                        letterSpacing: 0.2,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HistorySheet extends StatefulWidget {
  const _HistorySheet({
    required this.archive,
    required this.currentGoal,
    required this.taps,
    required this.formatTapDate,
  });

  final List<String> archive;
  final TripGoal currentGoal;
  final List<Map<String, dynamic>> taps;
  final String Function(DateTime dt) formatTapDate;

  @override
  State<_HistorySheet> createState() => _HistorySheetState();
}

class _HistorySheetState extends State<_HistorySheet>
    with SingleTickerProviderStateMixin {
  static const _keyArchive = 'weekly_archive';
  static const _emerald = AppColors.emerald;
  static const _crimson = AppColors.crimson;

  late final TabController _tabController;
  late final List<({Map<String, dynamic> raw, DateTime? local})> _parsedTaps;

  /// Parsed once here rather than in [WeeklyArchiveCard.build], which would
  /// re-decode its JSON on every scroll frame and every sheet rebuild.
  late List<WeeklyArchiveEntry> _archive;
  int _lastTabIndex = 0;
  bool _todayOnly = true;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _parsedTaps = widget.taps
        .map(
          (e) => (
            raw: e,
            local: DateTime.tryParse(
              e['timestamp']?.toString() ?? '',
            )?.toLocal(),
          ),
        )
        .toList();
    _archive = widget.archive.map(WeeklyArchiveEntry.parse).toList();
    // TabController is an AnimationController: a bare listener fires on every
    // frame of a swipe, rebuilding the whole sheet ~60x per tab change. Only
    // the settled index matters here.
    _tabController.addListener(() {
      if (_tabController.index == _lastTabIndex) return;
      _lastTabIndex = _tabController.index;
      setState(() {});
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  List<({Map<String, dynamic> raw, DateTime? local})> get _filteredTaps {
    if (!_todayOnly) return _parsedTaps;
    final now = DateTime.now();
    return _parsedTaps.where((t) {
      if (t.local == null) return false;
      return t.local!.year == now.year &&
          t.local!.month == now.month &&
          t.local!.day == now.day;
    }).toList();
  }

  String _tapTimeLabel(({Map<String, dynamic> raw, DateTime? local}) t) {
    final localTime = t.raw['localTime']?.toString();
    if (localTime == null || localTime.length < 5) return '';
    final hhmm = localTime.substring(0, 5);

    if (t.local == null) return hhmm;

    final now = DateTime.now();
    final isToday =
        t.local!.year == now.year &&
        t.local!.month == now.month &&
        t.local!.day == now.day;
    if (isToday) return hhmm;
    return '$hhmm · ${widget.formatTapDate(t.local!)}';
  }

  Future<void> _confirmClearTapHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          S.tapLogTab,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: Colors.white,
            fontWeight: FontWeight.w900,
          ),
        ),
        content: Text(
          S.tapHistoryClearConfirm,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: AppColors.mutedText,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(
              S.cancel,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                color: AppColors.mutedText,
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              S.tapHistoryClear,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                color: _crimson,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    await TapHistoryStore.instance.clear();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(TapHistoryStore.prefsKey);
    setState(() => _parsedTaps.clear());
  }

  Future<void> _confirmClearWeeklyArchive() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          S.weeklyTab,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: Colors.white,
            fontWeight: FontWeight.w900,
          ),
        ),
        content: Text(
          S.weeklyArchiveClearConfirm,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: AppColors.mutedText,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(
              S.cancel,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                color: AppColors.mutedText,
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              S.weeklyArchiveClear,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                color: _crimson,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyArchive);
    setState(() => _archive = []);
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.of(context).size.height * 0.72;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: Text(
                    S.history,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: AppFonts.dmSans,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 2,
                      color: AppColors.labelText,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: TextButton.icon(
                    onPressed: _tabController.index == 0
                        ? (_parsedTaps.isEmpty ? null : _confirmClearTapHistory)
                        : (_archive.isEmpty
                              ? null
                              : _confirmClearWeeklyArchive),
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    label: Text(
                      _tabController.index == 0
                          ? S.tapHistoryClear
                          : S.weeklyArchiveClear,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: AppFonts.dmSans,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.5,
                      ),
                    ),
                    style: TextButton.styleFrom(
                      foregroundColor: _crimson,
                      disabledForegroundColor: AppColors.disabledText,
                      minimumSize: const Size(0, kMinTouchTarget),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            TabBar(
              controller: _tabController,
              indicatorColor: _emerald,
              labelColor: Colors.white,
              unselectedLabelColor: AppColors.labelText,
              labelPadding: const EdgeInsets.symmetric(horizontal: 8),
              labelStyle: const TextStyle(
                fontFamily: AppFonts.dmSans,
                fontSize: 11,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.5,
              ),
              unselectedLabelStyle: const TextStyle(
                fontFamily: AppFonts.dmSans,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.5,
              ),
              tabs: [
                _OverflowSafeTab(label: S.tapLogTab),
                _OverflowSafeTab(label: S.weeklyTab),
              ],
            ),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: TabBarView(
                controller: _tabController,
                children: [
                  _KeepAliveTabView(
                    key: const ValueKey('tab_tap_log'),
                    child: _buildTapLogTab(),
                  ),
                  _KeepAliveTabView(
                    key: const ValueKey('tab_weekly'),
                    child: _buildWeeklyTab(),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTapLogTab() {
    final entries = _filteredTaps;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _FilterChip(
                label: S.filterToday,
                selected: _todayOnly,
                onTap: () => setState(() => _todayOnly = true),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _FilterChip(
                label: S.filterAll,
                selected: !_todayOnly,
                onTap: () => setState(() => _todayOnly = false),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(
          child: entries.isEmpty
              ? AppEmptyState(
                  compact: true,
                  icon: Icons.touch_app_outlined,
                  title: S.noTapHistoryTitle,
                  description: _todayOnly ? S.noTapHistory : S.noTapHistoryDesc,
                )
              : ListView.separated(
                  itemCount: entries.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final entry = entries[i];
                    final accepted = entry.raw['type'] == 'accepted';
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                        vertical: AppSpacing.sm + 4,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.card,
                        borderRadius: AppRadius.mdBorder,
                        border: Border.all(
                          color: AppColors.cardBorderColor,
                          width: 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            accepted
                                ? Icons.check_circle_rounded
                                : Icons.cancel_rounded,
                            color: accepted ? _emerald : _crimson,
                            size: 18,
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Text(
                              accepted ? S.tapAcceptShort : S.tapRejectShort,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: AppFonts.dmSans,
                                color: accepted ? _emerald : _crimson,
                                fontSize: AppTextStyles.body,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Flexible(
                            child: Text(
                              _tapTimeLabel(entry),
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontFamily: AppFonts.dmSans,
                                color: AppColors.mutedText,
                                fontSize: AppTextStyles.caption,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildWeeklyTab() {
    if (_archive.isEmpty) {
      return AppEmptyState(
        compact: true,
        icon: Icons.inventory_2_rounded,
        title: S.noHistoryTitle,
        description: S.noHistoryDesc,
      );
    }

    final floors = [
      for (final goal in TripGoal.values)
        WeeklyGoalFloor(
          name: goal.name,
          minTrips: goal.minTrips,
          acceptRate: goal.requiredAcceptRate,
        ),
    ];
    return ListView.separated(
      itemCount: _archive.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (_, i) {
        final entry = _archive[i];
        return WeeklyArchiveCard(
          key: ValueKey('${weeklyArchiveKey(entry) ?? 'week'}-$i'),
          entry: entry,
          floors: floors,
          fallbackTier: widget.currentGoal.name,
          fallbackAcceptRate: widget.currentGoal.requiredAcceptRate,
        );
      },
    );
  }
}

/// Tab label that shrinks to fit rather than clipping — the Polish labels
/// ("DOTKNIĘCIA", "TYGODNIOWE") are much wider than the Turkish ones.
class _OverflowSafeTab extends StatelessWidget {
  const _OverflowSafeTab({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Tab(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(label, maxLines: 1, softWrap: false),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        constraints: const BoxConstraints(minHeight: kMinTouchTarget),
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected
              ? AppColors.emerald.withValues(alpha: 0.15)
              : AppColors.card,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? AppColors.emerald : AppColors.cardBorderColor,
            width: 1,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: selected
              ? const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: AppColors.emerald,
                  letterSpacing: 0.5,
                )
              : const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.labelText,
                  letterSpacing: 0.5,
                ),
        ),
      ),
    );
  }
}

class _KeepAliveTabView extends StatefulWidget {
  const _KeepAliveTabView({required this.child, super.key});

  final Widget child;

  @override
  State<_KeepAliveTabView> createState() => _KeepAliveTabViewState();
}

class _KeepAliveTabViewState extends State<_KeepAliveTabView>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
