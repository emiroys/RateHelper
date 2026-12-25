import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'log.dart';
import 'services/file_lock.dart';

/// In-memory snapshot of the shift counters.
class ShiftCounters {
  const ShiftCounters({
    this.accepted = 0,
    this.rejected = 0,
    this.completed = 0,
    this.canceled = 0,
  });

  final int accepted;
  final int rejected;
  final int completed;
  final int canceled;

  bool get isEmpty =>
      accepted == 0 && rejected == 0 && completed == 0 && canceled == 0;

  ShiftCounters copyWith({
    int? accepted,
    int? rejected,
    int? completed,
    int? canceled,
  }) {
    return ShiftCounters(
      accepted: accepted ?? this.accepted,
      rejected: rejected ?? this.rejected,
      completed: completed ?? this.completed,
      canceled: canceled ?? this.canceled,
    );
  }

  String encode() => jsonEncode(<String, int>{
    'a': accepted,
    'r': rejected,
    'c': completed,
    'k': canceled,
  });

  static ShiftCounters decode(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return const ShiftCounters();
    return fromMap(decoded);
  }

  static ShiftCounters fromMap(Map<dynamic, dynamic> map) {
    return ShiftCounters(
      accepted: _asInt(map['a']),
      rejected: _asInt(map['r']),
      completed: _asInt(map['c']),
      canceled: _asInt(map['k']),
    );
  }

  static int _asInt(Object? value) {
    if (value is int) return value;
    if (value is String) return int.tryParse(value) ?? 0;
    return 0;
  }

  @override
  bool operator ==(Object other) {
    return other is ShiftCounters &&
        other.accepted == accepted &&
        other.rejected == rejected &&
        other.completed == completed &&
        other.canceled == canceled;
  }

  @override
  int get hashCode => Object.hash(accepted, rejected, completed, canceled);
}

/// A shift week that ended (its counters zeroed for the new week) but that
/// Home has not written to the weekly archive yet.
class EndedShiftWeek {
  const EndedShiftWeek({required this.counters, this.weekStartMs});

  final ShiftCounters counters;

  /// Start of the week these counters belong to; null for files written
  /// before week stamping existed.
  final int? weekStartMs;

  Map<String, Object?> toJson() => <String, Object?>{
    'w': weekStartMs,
    'a': counters.accepted,
    'r': counters.rejected,
    'c': counters.completed,
    'k': counters.canceled,
  };

  static EndedShiftWeek? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final w = raw['w'];
    return EndedShiftWeek(
      weekStartMs: w is int ? w : null,
      counters: ShiftCounters.fromMap(raw),
    );
  }
}

/// Result of [ShiftCounterStore.rollWeek].
class ShiftWeekRoll {
  const ShiftWeekRoll({required this.current, required this.endedWeeks});

  /// Counters of the week that is running now.
  final ShiftCounters current;

  /// Oldest first. Archive them, then call [ShiftCounterStore.clearEndedWeeks].
  final List<EndedShiftWeek> endedWeeks;
}

/// Everything in the counters file: the running week plus ended weeks
/// waiting to be archived. Older builds read only `a/r/c/k` and ignore the
/// rest, so the format stays backward compatible.
class ShiftFileState {
  ShiftFileState(this.counters, this.weekStartMs, this.ended);

  ShiftFileState.empty() : this(const ShiftCounters(), null, []);

  ShiftCounters counters;
  int? weekStartMs;
  List<EndedShiftWeek> ended;

  static ShiftFileState decode(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return ShiftFileState.empty();
    final w = decoded['w'];
    final e = decoded['e'];
    final ended = <EndedShiftWeek>[];
    if (e is List) {
      for (final item in e) {
        final week = EndedShiftWeek.fromJson(item);
        if (week != null) ended.add(week);
      }
    }
    return ShiftFileState(
      ShiftCounters.fromMap(decoded),
      w is int ? w : null,
      ended,
    );
  }

  String encode() => jsonEncode(<String, Object?>{
    'a': counters.accepted,
    'r': counters.rejected,
    'c': counters.completed,
    'k': counters.canceled,
    if (weekStartMs != null) 'w': weekStartMs,
    if (ended.isNotEmpty) 'e': [for (final week in ended) week.toJson()],
  });

  /// Moves the running counters into [ended] when [weekStart] is later than
  /// the week they were stamped with.
  ///
  /// An unstamped file (written by an older build) is rolled only when
  /// [legacyStale] says the old prefs-based reset is due, and is stamped only
  /// when [stamp] is true. The overlay passes `stamp: false`: it cannot tell
  /// whether an unstamped file belongs to a week that already ended, and
  /// stamping it would relabel last week's taps as this week's.
  void roll(int weekStart, {bool legacyStale = false, bool stamp = true}) {
    final stamped = weekStartMs;
    if (stamped == null && !stamp) return;
    final due = stamped == null ? legacyStale : stamped < weekStart;
    if (due) {
      if (!counters.isEmpty) {
        ended = [
          ...ended,
          EndedShiftWeek(counters: counters, weekStartMs: stamped),
        ];
        if (ended.length > ShiftCounterStore.maxEndedWeeks) {
          ended = ended.sublist(ended.length - ShiftCounterStore.maxEndedWeeks);
        }
      }
      counters = const ShiftCounters();
    }
    if (stamped == null || stamped < weekStart) weekStartMs = weekStart;
  }
}

/// Tiny dedicated file for the four shift counters.
///
/// One write replaces 3–4 `SharedPreferences.setInt` calls (each of which
/// `apply()`/`fsync`s the whole prefs XML). Both isolates read this file
/// directly, so the main isolate never needs `prefs.reload()` to see overlay
/// taps.
///
/// Every read-modify-write runs under [withFileLock]: Home and the overlay
/// each have their own instance and queue, and the in-isolate queue alone
/// let two simultaneous taps read the same value and lose an increment.
class ShiftCounterStore {
  ShiftCounterStore({File? file}) : _fileOverride = file;

  static ShiftCounterStore instance = ShiftCounterStore();

  static const String fileName = 'shift_counters.json';
  static const String prefsKeyAccepted = 'acceptedRequests';
  static const String prefsKeyRejected = 'rejectedRequests';
  static const String prefsKeyCompleted = 'completedTrips';
  static const String prefsKeyCanceled = 'canceledTrips';

  /// Ended weeks kept while Home is not around to archive them.
  static const int maxEndedWeeks = 8;

  static const List<String> prefsKeys = [
    prefsKeyAccepted,
    prefsKeyRejected,
    prefsKeyCompleted,
    prefsKeyCanceled,
  ];

  final File? _fileOverride;
  File? _file;
  Future<void>? _queue;
  ShiftCounters _last = const ShiftCounters();

  /// Chains [job] onto the store queue. A thrown job never poisons later
  /// writes: [_queue] recovers via [Future.catchError] at every link.
  Future<void> _enqueue(Future<void> Function() job) {
    final prev = _queue;
    final run = prev == null ? Future<void>.sync(job) : prev.then((_) => job());
    late final Future<void> guarded;
    guarded = run
        .catchError((Object e, StackTrace s) {
          loge(
            'shift counter queue failed',
            name: 'shift_store',
            error: e,
            stack: s,
          );
        })
        .whenComplete(() {
          if (identical(_queue, guarded)) {
            _queue = null;
          }
        });
    _queue = guarded;
    return run;
  }

  /// Queued, cross-isolate locked read-modify-write of the whole file.
  Future<void> _mutate(
    void Function(ShiftFileState state) change, {
    bool flush = false,
  }) {
    return _enqueue(() async {
      final file = await _resolve();
      await withFileLock(file, () async {
        final state = await _readState(file);
        change(state);
        await _writeState(file, state, flush: flush);
      });
    });
  }

  @visibleForTesting
  static void resetInstanceForTest({File? file, ShiftCounterStore? store}) {
    instance = store ?? ShiftCounterStore(file: file);
  }

  Future<File> _resolve() async {
    final override = _fileOverride;
    if (override != null) return override;
    if (_file != null) return _file!;
    final dir = await getApplicationDocumentsDirectory();
    _file = File('${dir.path}${Platform.pathSeparator}$fileName');
    return _file!;
  }

  Future<ShiftCounters> read() {
    return _enqueue(_readNow).then((_) => _last);
  }

  Future<void> _readNow() async {
    _last = await _readFile(await _resolve()) ?? const ShiftCounters();
  }

  /// Reads the full file state (`counters`, `weekStartMs`, `ended`) under
  /// the cross-isolate file lock. Used by BackupService rollback snapshots.
  Future<ShiftFileState> readFileState() async {
    if (runtimeType != ShiftCounterStore) {
      return ShiftFileState(await read(), null, <EndedShiftWeek>[]);
    }
    late ShiftFileState snapshot;
    await _enqueue(() async {
      final file = await _resolve();
      await withFileLock(file, () async {
        snapshot = await _readState(file);
        _last = snapshot.counters;
      });
    });
    return snapshot;
  }

  /// Absolute write of the running week's counters. The week stamp and any
  /// ended weeks waiting for the archive are kept.
  Future<void> write(ShiftCounters counters) {
    return _mutate((state) => state.counters = counters);
  }

  /// Writes [counters] with `flush: true` and verifies the on-disk content
  /// matches **before releasing the file lock**. Throws [FileSystemException]
  /// if verification fails.
  Future<void> writeVerified(ShiftCounters counters) async {
    if (runtimeType != ShiftCounterStore) {
      await write(counters);
      final actual = await read();
      if (actual != counters) {
        throw const FileSystemException(
          'Shift counter write verification failed',
        );
      }
      return;
    }
    await _enqueue(() async {
      final file = await _resolve();
      await withFileLock(file, () async {
        final state = await _readState(file);
        state.counters = counters;
        await _writeState(file, state, flush: true);
        final actual = await _readFile(file);
        if (actual == null) {
          throw const FileSystemException(
            'Shift counter file missing after write',
          );
        }
        if (actual != counters) {
          throw const FileSystemException(
            'Shift counter write verification failed',
          );
        }
      });
    });
  }

  /// Atomically replaces counters, stamps [weekStartMs], clears any pending
  /// ended weeks, and verifies read-back **inside the file lock**.
  ///
  /// Used by `BackupService.restoreBackup`: leaving an old pre-restore `w` or
  /// `e` on disk let the post-restore `rollWeek()` zero out freshly restored
  /// current-week counters or fold pre-restore weeks into the restored archive.
  Future<void> writeVerifiedForRestore(
    ShiftCounters counters, {
    required int weekStartMs,
  }) async {
    if (runtimeType != ShiftCounterStore) {
      await writeVerified(counters);
      return;
    }
    await writeFileStateVerified(
      ShiftFileState(counters, weekStartMs, <EndedShiftWeek>[]),
    );
  }

  /// Atomically writes [state] (counters, week stamp, and ended weeks) with
  /// `flush: true` and verifies read-back **inside the file lock**.
  Future<void> writeFileStateVerified(ShiftFileState state) async {
    if (runtimeType != ShiftCounterStore) {
      await writeVerified(state.counters);
      return;
    }
    await _enqueue(() async {
      final file = await _resolve();
      await withFileLock(file, () async {
        await _writeState(file, state, flush: true);
        final raw = await file.exists() ? await file.readAsString() : '';
        if (raw.trim().isEmpty) {
          throw const FileSystemException(
            'Shift counter file missing after write',
          );
        }
        final onDisk = ShiftFileState.decode(raw);
        if (onDisk.counters != state.counters ||
            onDisk.weekStartMs != state.weekStartMs ||
            onDisk.ended.length != state.ended.length) {
          throw const FileSystemException(
            'Shift counter state verification failed',
          );
        }
      });
    });
  }

  static ShiftCounters _plus(
    ShiftCounters current, {
    required int acceptedDelta,
    required int rejectedDelta,
    required int completedDelta,
    required int canceledDelta,
    required int max,
  }) {
    return ShiftCounters(
      accepted: (current.accepted + acceptedDelta).clamp(0, max),
      rejected: (current.rejected + rejectedDelta).clamp(0, max),
      completed: (current.completed + completedDelta).clamp(0, max),
      canceled: (current.canceled + canceledDelta).clamp(0, max),
    );
  }

  /// Adds signed deltas to whatever is currently on disk, as a single locked
  /// read-modify-write. Both isolates write counters only through here: an
  /// absolute write computed from an isolate's in-memory view would erase
  /// whatever the other isolate added since that view was taken.
  ///
  /// With [weekStartMs] (the current Monday 04:00 Warsaw boundary) a tap that
  /// lands in a new week first moves last week's counters aside, so taps made
  /// from the pill on Monday never land in the week that already ended.
  Future<ShiftCounters> applyDelta({
    int acceptedDelta = 0,
    int rejectedDelta = 0,
    int completedDelta = 0,
    int canceledDelta = 0,
    int max = 99999,
    int? weekStartMs,
  }) {
    return _mutate((state) {
      if (weekStartMs != null) state.roll(weekStartMs, stamp: false);
      state.counters = _plus(
        state.counters,
        acceptedDelta: acceptedDelta,
        rejectedDelta: rejectedDelta,
        completedDelta: completedDelta,
        canceledDelta: canceledDelta,
        max: max,
      );
    }).then((_) => _last);
  }

  /// Same as [applyDelta], but flushes the write to disk and verifies by
  /// reading back from disk **inside the file lock** before returning.
  /// Used when reconciling pending taps so taps are never acknowledged unless
  /// durable, and a concurrent overlay tap can never race into read-back.
  Future<ShiftCounters> applyDeltaVerified({
    int acceptedDelta = 0,
    int rejectedDelta = 0,
    int completedDelta = 0,
    int canceledDelta = 0,
    int max = 99999,
    int? weekStartMs,
  }) async {
    if (runtimeType != ShiftCounterStore) {
      final saved = await applyDelta(
        acceptedDelta: acceptedDelta,
        rejectedDelta: rejectedDelta,
        completedDelta: completedDelta,
        canceledDelta: canceledDelta,
        max: max,
        weekStartMs: weekStartMs,
      );
      final actual = await read();
      if (actual != saved) {
        throw const FileSystemException(
          'Shift counter delta verification failed',
        );
      }
      return actual;
    }
    late ShiftCounters actual;
    await _enqueue(() async {
      final file = await _resolve();
      await withFileLock(file, () async {
        final state = await _readState(file);
        if (weekStartMs != null) state.roll(weekStartMs, stamp: false);
        final expected = _plus(
          state.counters,
          acceptedDelta: acceptedDelta,
          rejectedDelta: rejectedDelta,
          completedDelta: completedDelta,
          canceledDelta: canceledDelta,
          max: max,
        );
        state.counters = expected;
        await _writeState(file, state, flush: true);
        final onDisk = await _readFile(file);
        if (onDisk == null) {
          throw const FileSystemException(
            'Shift counter file missing after write',
          );
        }
        if (onDisk != expected) {
          throw const FileSystemException(
            'Shift counter delta verification failed',
          );
        }
        actual = onDisk;
      });
    });
    return actual;
  }

  /// Brings the file into the week starting at [weekStartMs] and returns the
  /// running counters plus every ended week not archived yet. Only Home calls
  /// this: it is the one place that knows, through [legacyStale], whether an
  /// unstamped file from an older build belongs to a week that already ended.
  Future<ShiftWeekRoll> rollWeek({
    required int weekStartMs,
    bool legacyStale = false,
  }) async {
    late ShiftWeekRoll result;
    await _mutate((state) {
      state.roll(weekStartMs, legacyStale: legacyStale);
      result = ShiftWeekRoll(
        current: state.counters,
        endedWeeks: List.unmodifiable(state.ended),
      );
    });
    return result;
  }

  /// Drops the oldest [count] ended weeks once they are in the archive.
  Future<void> clearEndedWeeks(int count) {
    if (count <= 0) return Future<void>.value();
    return _mutate((state) {
      state.ended = count >= state.ended.length
          ? <EndedShiftWeek>[]
          : state.ended.sublist(count);
    });
  }

  /// Per-isolate tag for temp file names. Home and the overlay each hold
  /// their own store (and queue), so a shared `.tmp` name let one isolate's
  /// rename publish or delete the other's half-written file.
  static final String _tmpTag =
      Random().nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
  static int _tmpSeq = 0;

  Future<void> _writeState(
    File file,
    ShiftFileState state, {
    bool flush = false,
  }) async {
    await file.parent.create(recursive: true);
    final content = state.encode();
    final tmp = File('${file.path}.$_tmpTag.${_tmpSeq++}.tmp');
    await tmp.writeAsString(content, flush: flush);
    // rename(2) replaces the target atomically on Android, so the counters
    // file is never absent. Deleting first would open a window where a
    // process kill (Samsung battery manager is aggressive here) leaves no
    // file at all and the whole shift reads back as zero.
    try {
      await tmp.rename(file.path);
    } catch (_) {
      // Windows (test host) refuses rename onto an existing file.
      try {
        if (await file.exists()) await file.delete();
        await tmp.rename(file.path);
      } catch (_) {
        await file.writeAsString(content, flush: flush);
        try {
          await tmp.delete();
        } catch (_) {}
      }
    }
    _last = state.counters;
  }

  Future<ShiftFileState> _readState(File file) async {
    if (!await file.exists()) return ShiftFileState.empty();
    try {
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return ShiftFileState.empty();
      return ShiftFileState.decode(raw);
    } catch (_) {
      return ShiftFileState.empty();
    }
  }

  Future<ShiftCounters?> _readFile(File file) async {
    if (!await file.exists()) return null;
    try {
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return null;
      return ShiftCounters.decode(raw);
    } catch (_) {
      return null;
    }
  }

  /// One-time move of the four prefs ints onto the dedicated file.
  Future<void> migrateFromPrefs(SharedPreferences prefs) {
    return _enqueue(() => _migrateNow(prefs));
  }

  Future<void> _migrateNow(SharedPreferences prefs) async {
    final hasPrefs = prefsKeys.any(prefs.containsKey);
    final file = await _resolve();
    final existing = await _readFile(file);

    if (existing != null) {
      if (hasPrefs) await _removePrefsKeys(prefs);
      _last = existing;
      return;
    }

    if (!hasPrefs) {
      _last = const ShiftCounters();
      return;
    }

    final migrated = ShiftCounters(
      accepted: prefs.getInt(prefsKeyAccepted) ?? 0,
      rejected: prefs.getInt(prefsKeyRejected) ?? 0,
      completed: prefs.getInt(prefsKeyCompleted) ?? 0,
      canceled: prefs.getInt(prefsKeyCanceled) ?? 0,
    );
    await withFileLock(file, () async {
      final state = await _readState(file);
      state.counters = migrated;
      await _writeState(file, state);
    });
    await _removePrefsKeys(prefs);
  }

  Future<void> _removePrefsKeys(SharedPreferences prefs) async {
    for (final key in prefsKeys) {
      if (prefs.containsKey(key)) await prefs.remove(key);
    }
  }
}
