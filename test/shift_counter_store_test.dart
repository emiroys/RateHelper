import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rate_helper/shift_counter_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory tmp;
  late File file;
  late ShiftCounterStore store;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('shift_counters_');
    file = File('${tmp.path}${Platform.pathSeparator}shift_counters.json');
    store = ShiftCounterStore(file: file);
    ShiftCounterStore.resetInstanceForTest(file: file);
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() async {
    ShiftCounterStore.resetInstanceForTest();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('write then read returns the same four counters', () async {
    await store.write(
      const ShiftCounters(
        accepted: 12,
        rejected: 3,
        completed: 8,
        canceled: 1,
      ),
    );
    expect(
      await store.read(),
      const ShiftCounters(
        accepted: 12,
        rejected: 3,
        completed: 8,
        canceled: 1,
      ),
    );
  });

  test('home and overlay applyDelta on separate stores keep all taps', () async {
    await store.write(
      const ShiftCounters(
        accepted: 10,
        rejected: 2,
        completed: 7,
        canceled: 4,
      ),
    );
    // Two isolates ⇒ two store instances, one shared file. Absolute merges
    // from either side used to erase the other's in-flight taps; deltas
    // compose. (True concurrent RMW across isolates still needs the OS
    // rename atomicity — queues are per-isolate.)
    final home = ShiftCounterStore(file: file);
    final overlay = ShiftCounterStore(file: file);

    await home.applyDelta(acceptedDelta: 1, completedDelta: 1);
    await overlay.applyDelta(rejectedDelta: 1, canceledDelta: 1);

    expect(
      await store.read(),
      const ShiftCounters(
        accepted: 11,
        rejected: 3,
        completed: 8,
        canceled: 5,
      ),
    );
    final leftovers = tmp
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.tmp'));
    expect(leftovers, isEmpty);
  });

  test('applyDelta adds signed deltas to what is on disk', () async {
    await store.write(
      const ShiftCounters(accepted: 10, rejected: 2, completed: 7, canceled: 4),
    );

    final next = await store.applyDelta(
      acceptedDelta: 3,
      rejectedDelta: -1,
      canceledDelta: 1,
    );

    expect(next.accepted, 13);
    expect(next.rejected, 1);
    expect(next.completed, 7);
    expect(next.canceled, 5);
    expect(await store.read(), next);
  });

  test('applyDelta clamps at zero and at the cap', () async {
    await store.write(const ShiftCounters(accepted: 2));

    expect((await store.applyDelta(acceptedDelta: -10)).accepted, 0);
    expect((await store.applyDelta(acceptedDelta: 5, max: 3)).accepted, 3);
  });

  test('concurrent applyDelta calls do not lose increments', () async {
    await store.write(const ShiftCounters());

    // Interleaved read-modify-write is exactly the overlay-vs-home race:
    // each call must see the previous one's result, never a stale snapshot.
    await Future.wait([
      for (var i = 0; i < 20; i++) store.applyDelta(acceptedDelta: 1),
    ]);

    expect((await store.read()).accepted, 20);
  });

  test('migrates legacy prefs ints then removes the keys', () async {
    SharedPreferences.setMockInitialValues({
      ShiftCounterStore.prefsKeyAccepted: 20,
      ShiftCounterStore.prefsKeyRejected: 5,
      ShiftCounterStore.prefsKeyCompleted: 14,
      ShiftCounterStore.prefsKeyCanceled: 2,
    });
    final prefs = await SharedPreferences.getInstance();

    await store.migrateFromPrefs(prefs);

    for (final key in ShiftCounterStore.prefsKeys) {
      expect(prefs.containsKey(key), isFalse);
    }
    expect(
      await store.read(),
      const ShiftCounters(
        accepted: 20,
        rejected: 5,
        completed: 14,
        canceled: 2,
      ),
    );
  });

  test('migrate is a no-op when the file already exists', () async {
    await store.write(
      const ShiftCounters(accepted: 9, rejected: 1, completed: 6, canceled: 0),
    );
    SharedPreferences.setMockInitialValues({
      ShiftCounterStore.prefsKeyAccepted: 99,
    });
    final prefs = await SharedPreferences.getInstance();

    await store.migrateFromPrefs(prefs);

    expect(prefs.containsKey(ShiftCounterStore.prefsKeyAccepted), isFalse);
    expect((await store.read()).accepted, 9);
  });

  test('a failed write does not kill subsequent queued writes', () async {
    await store.write(
      const ShiftCounters(accepted: 1, rejected: 0, completed: 0, canceled: 0),
    );

    await file.delete();
    await Directory(file.path).create();
    try {
      await store.write(
        const ShiftCounters(
          accepted: 2,
          rejected: 0,
          completed: 0,
          canceled: 0,
        ),
      );
    } catch (_) {}
    await Directory(file.path).delete(recursive: true);

    await store.write(
      const ShiftCounters(accepted: 3, rejected: 0, completed: 0, canceled: 0),
    );
    expect((await store.read()).accepted, 3);
  });

  group('week roll', () {
    const week1 = 1000;
    const week2 = 2000;

    test('an unstamped legacy file is stamped without rolling', () async {
      await store.write(const ShiftCounters(accepted: 4));
      final roll = await store.rollWeek(weekStartMs: week1);
      expect(roll.current, const ShiftCounters(accepted: 4));
      expect(roll.endedWeeks, isEmpty);
    });

    test('an unstamped file rolls when the legacy reset is due', () async {
      await store.write(const ShiftCounters(accepted: 4, rejected: 1));
      final roll = await store.rollWeek(weekStartMs: week1, legacyStale: true);
      expect(roll.current, const ShiftCounters());
      expect(roll.endedWeeks, hasLength(1));
      expect(roll.endedWeeks.single.weekStartMs, isNull);
      expect(
        roll.endedWeeks.single.counters,
        const ShiftCounters(accepted: 4, rejected: 1),
      );
    });

    test('a tap in a new week moves the old week aside first', () async {
      await store.rollWeek(weekStartMs: week1);
      await store.applyDelta(acceptedDelta: 5, weekStartMs: week1);
      // The pill's first Monday tap, with Home not running.
      final overlay = ShiftCounterStore(file: file);
      final saved = await overlay.applyDelta(
        acceptedDelta: 1,
        weekStartMs: week2,
      );
      expect(saved, const ShiftCounters(accepted: 1));

      final roll = await store.rollWeek(weekStartMs: week2);
      expect(roll.current, const ShiftCounters(accepted: 1));
      expect(roll.endedWeeks, hasLength(1));
      expect(roll.endedWeeks.single.weekStartMs, week1);
      expect(roll.endedWeeks.single.counters, const ShiftCounters(accepted: 5));

      await store.clearEndedWeeks(1);
      final again = await store.rollWeek(weekStartMs: week2);
      expect(again.endedWeeks, isEmpty);
      expect(again.current, const ShiftCounters(accepted: 1));
    });

    test('the overlay never stamps an unstamped file', () async {
      await store.write(const ShiftCounters(accepted: 7));
      final overlay = ShiftCounterStore(file: file);
      await overlay.applyDelta(acceptedDelta: 1, weekStartMs: week2);
      // Home still decides through the legacy reset flag.
      final roll = await store.rollWeek(weekStartMs: week2, legacyStale: true);
      expect(roll.endedWeeks.single.counters, const ShiftCounters(accepted: 8));
      expect(roll.current, const ShiftCounters());
    });

    test('older builds still read the counters from a stamped file', () async {
      await store.rollWeek(weekStartMs: week1);
      await store.applyDelta(rejectedDelta: 2, weekStartMs: week1);
      final raw = await file.readAsString();
      expect(ShiftCounters.decode(raw), const ShiftCounters(rejected: 2));
    });

    test('writeVerifiedForRestore stamps week and clears ended weeks', () async {
      await store.rollWeek(weekStartMs: week1);
      await store.applyDelta(acceptedDelta: 9, weekStartMs: week1);
      // Cross into week2 so week1 sits in `ended`.
      await store.applyDelta(acceptedDelta: 1, weekStartMs: week2);
      final before = await store.readFileState();
      expect(before.ended, hasLength(1));

      // Restoring week2 backup clears pre-restore `ended` and keeps week2 stamp.
      await store.writeVerifiedForRestore(
        const ShiftCounters(accepted: 25, rejected: 5),
        weekStartMs: week2,
      );
      final after = await store.readFileState();
      expect(after.counters, const ShiftCounters(accepted: 25, rejected: 5));
      expect(after.weekStartMs, week2);
      expect(after.ended, isEmpty);

      // Post-restore rollWeek keeps freshly restored counters untouched.
      final roll = await store.rollWeek(weekStartMs: week2);
      expect(roll.current, const ShiftCounters(accepted: 25, rejected: 5));
      expect(roll.endedWeeks, isEmpty);
    });
  });

  test('concurrent deltas from two stores on one file lose nothing', () async {
    final home = ShiftCounterStore(file: file);
    final overlay = ShiftCounterStore(file: file);
    await Future.wait([
      for (var i = 0; i < 20; i++) home.applyDelta(acceptedDelta: 1),
      for (var i = 0; i < 20; i++) overlay.applyDelta(rejectedDelta: 1),
    ]);
    final result = await ShiftCounterStore(file: file).read();
    expect(result.accepted, 20);
    expect(result.rejected, 20);
  });

  test('concurrent applyDeltaVerified and applyDelta never falsely fail', () async {
    final home = ShiftCounterStore(file: file);
    final overlay = ShiftCounterStore(file: file);
    for (var i = 0; i < 10; i++) {
      await Future.wait([
        home.applyDeltaVerified(acceptedDelta: 1),
        overlay.applyDelta(rejectedDelta: 1),
        overlay.applyDelta(rejectedDelta: 1),
      ]);
    }
    final result = await ShiftCounterStore(file: file).read();
    expect(result.accepted, 10);
    expect(result.rejected, 20);
  });

  test('readFileState and writeFileStateVerified round-trip full state', () async {
    final state = ShiftFileState(
      const ShiftCounters(accepted: 11, rejected: 2, completed: 9, canceled: 1),
      5000,
      const [
        EndedShiftWeek(
          counters: ShiftCounters(accepted: 40, rejected: 10),
          weekStartMs: 4000,
        ),
      ],
    );
    await store.writeFileStateVerified(state);
    final loaded = await ShiftCounterStore(file: file).readFileState();
    expect(loaded.counters, state.counters);
    expect(loaded.weekStartMs, 5000);
    expect(loaded.ended, hasLength(1));
    expect(loaded.ended.single.weekStartMs, 4000);
    expect(
      loaded.ended.single.counters,
      const ShiftCounters(accepted: 40, rejected: 10),
    );
  });
}
