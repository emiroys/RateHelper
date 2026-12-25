import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:rate_helper/home_screen.dart';
import 'package:rate_helper/l10n.dart';
import 'package:rate_helper/overlay_sync.dart';
import 'package:rate_helper/services/backup_service.dart';
import 'package:rate_helper/services/github_access.dart';
import 'package:rate_helper/shift_counter_store.dart';
import 'package:rate_helper/tap_history_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_10y.dart' as tzdata;

/// Verifies Phase 2 HomeScreen counter behaviors in-place:
/// - delta-based undo preserves a pill tap that landed after the Home edit
/// - two-phase pending tap reconcile rolls back on ack failure and commits on ack success
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(tzdata.initializeTimeZones);

  const systemChannel = MethodChannel('com.ratehelper.app/system');
  const overlayChannel = MethodChannel('x-slayer/overlay_channel');
  const overlayMessenger = 'x-slayer/overlay_messenger';

  late _MemoryShiftStore store;
  late int pendingAcc;
  late int pendingRej;
  late bool ackSucceeds;

  setUp(() {
    S.setLang(AppLang.tr);
    GithubAccess.resetPromptGate();
    TapHistoryStore.resetInstanceForTest();
    BackupService.resetForTest();
    store = _MemoryShiftStore();
    ShiftCounterStore.resetInstanceForTest(store: store);

    pendingAcc = 0;
    pendingRej = 0;
    ackSucceeds = true;

    SharedPreferences.setMockInitialValues({
      'appLanguage': 'en',
      'driver_mode_asked': true,
      GithubAccess.promptAnsweredKey: true,
      GithubAccess.autoUpdateKey: false,
      GithubAccess.autoEventsKey: false,
      'lastResetTimestamp': DateTime.now().millisecondsSinceEpoch,
    });
    PackageInfo.setMockInitialValues(
      appName: 'RateHelper',
      packageName: 'com.ratehelper.app',
      version: '9.9.9',
      buildNumber: '1',
      buildSignature: '',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(systemChannel, (call) async {
      switch (call.method) {
        case 'isAccessibilityServiceEnabled':
          return false;
        case 'peekPendingTaps':
          return <String, int>{'accepted': pendingAcc, 'rejected': pendingRej};
        case 'ackPendingTaps':
          if (!ackSucceeds) return false;
          final args = call.arguments as Map<dynamic, dynamic>?;
          final acc = args?['accepted'] as int? ?? 0;
          final rej = args?['rejected'] as int? ?? 0;
          pendingAcc = (pendingAcc - acc).clamp(0, 99999);
          pendingRej = (pendingRej - rej).clamp(0, 99999);
          return true;
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(overlayChannel, (call) async {
      if (call.method == 'isOverlayActive') return false;
      if (call.method == 'closeOverlay') return true;
      return null;
    });
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(systemChannel, null);
    messenger.setMockMethodCallHandler(overlayChannel, null);
    S.setLang(AppLang.tr);
    GithubAccess.resetPromptGate();
    BackupService.resetForTest();
    TapHistoryStore.resetInstanceForTest();
    ShiftCounterStore.resetInstanceForTest();
  });

  Finder rowButton(String label, IconData icon) => find.descendant(
    of: find.ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_CounterRow',
      ),
    ),
    matching: find.byIcon(icon),
  );

  testWidgets('delta-based undo preserves a pill tap made after a Home edit', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(384, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    store.data = const ShiftCounters(accepted: 4, rejected: 1);

    await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
    await tester.pump();
    await tester.pump();

    expect(find.text('4'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);

    // 1. User taps Accepted +1 on Home (4 -> 5). Undo delta = +1 accepted.
    await tester.tap(rowButton(S.accepted, Icons.add_rounded));
    await tester.pump();
    expect(find.text('5'), findsOneWidget);

    // Let the 300ms save debounce persist Home's edit to the store.
    await tester.pump(const Duration(milliseconds: 350));
    expect(store.data.accepted, 5);

    // 2. While Undo is still available, a pill tap adds Accepted +1 in store
    //    and pings Home (5 -> 6).
    await store.applyDelta(acceptedDelta: 1);
    const codec = JSONMessageCodec();
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      overlayMessenger,
      codec.encodeMessage(<String, Object>{
        'action': OverlaySync.actionReloadCounters,
        OverlaySync.keyAccepted: 6,
        OverlaySync.keyRejected: 1,
        OverlaySync.keyCompleted: 0,
      }),
      (_) {},
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('6'), findsOneWidget);

    // 3. Tapping Undo subtracts only Home's +1 delta -> 5 (preserving the pill
    //    tap!). Old snapshot Undo would have snapped back to 4.
    await tester.tap(find.byIcon(Icons.undo_rounded));
    await tester.pump();
    expect(find.text('5'), findsOneWidget);
    expect(find.text('4'), findsNothing);

    await tester.pump(const Duration(milliseconds: 350));
    expect(store.data.accepted, 5);
    expect(store.data.rejected, 1);
  });

  testWidgets(
    'two-phase pending tap reconcile rolls back on ack failure and commits on ack success',
    (tester) async {
      tester.view.physicalSize = const Size(384, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      store.data = const ShiftCounters(accepted: 4, rejected: 1);
      pendingAcc = 2;
      pendingRej = 1;
      ackSucceeds = false;

      await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
      await tester.pump();
      await tester.pump();

      // Cold-start reconcile peeked (2, 1), failed ack, and rolled back.
      expect(store.data, const ShiftCounters(accepted: 4, rejected: 1));
      expect(find.text('4'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);

      // Next media-key signal triggers reconcile again; ack now succeeds.
      ackSucceeds = true;
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        systemChannel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onMediaKeyIncrement'),
        ),
        (_) {},
      );
      await tester.pump();
      await tester.pump();

      expect(store.data, const ShiftCounters(accepted: 6, rejected: 2));
      expect(pendingAcc, 0);
      expect(pendingRej, 0);
      expect(find.text('6'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
    },
  );
}

/// Widget tests cannot finish real file IO under the fake async zone, and
/// home stays on its skeletons until the shift store answers.
class _MemoryShiftStore extends ShiftCounterStore {
  ShiftCounters data = const ShiftCounters();

  @override
  Future<void> migrateFromPrefs(SharedPreferences prefs) async {}

  @override
  Future<ShiftCounters> read() async => data;

  @override
  Future<ShiftWeekRoll> rollWeek({
    required int weekStartMs,
    bool legacyStale = false,
  }) async {
    if (!legacyStale || data.isEmpty) {
      return ShiftWeekRoll(current: data, endedWeeks: const []);
    }
    final ended = EndedShiftWeek(counters: data);
    data = const ShiftCounters();
    return ShiftWeekRoll(current: data, endedWeeks: [ended]);
  }

  @override
  Future<void> clearEndedWeeks(int count) async {}

  @override
  Future<void> write(ShiftCounters counters) async {
    data = counters;
  }

  @override
  Future<ShiftCounters> applyDelta({
    int acceptedDelta = 0,
    int rejectedDelta = 0,
    int completedDelta = 0,
    int canceledDelta = 0,
    int max = 99999,
    int? weekStartMs,
  }) async {
    data = ShiftCounters(
      accepted: (data.accepted + acceptedDelta).clamp(0, max),
      rejected: (data.rejected + rejectedDelta).clamp(0, max),
      completed: (data.completed + completedDelta).clamp(0, max),
      canceled: (data.canceled + canceledDelta).clamp(0, max),
    );
    return data;
  }
}
