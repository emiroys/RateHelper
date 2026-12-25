import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import 'earnings_models.dart';

/// SharedPreferences key holding the corrupt blob quarantined before the one
/// in [kEarningsCorruptBackupKey], so a second corruption does not overwrite
/// the only copy of the first.
const String kEarningsCorruptBackupPrevKey =
    'earnings_history_corrupt_backup_prev';

/// The one way to read the earnings history from SharedPreferences.
abstract final class EarningsStore {
  /// Decodes the stored history. Anything that could not be read — a broken
  /// document or single unreadable weeks — is quarantined first, because the
  /// caller's next save writes back only what decoded.
  static List<WeekEarning> decode(SharedPreferences prefs) => decodeEarnings(
    prefs.getString(kEarningsHistoryKey),
    onCorrupt: (raw) => unawaited(quarantine(prefs, raw)),
  );

  /// Keeps [raw] for manual recovery, rotating the previous quarantined copy
  /// into [kEarningsCorruptBackupPrevKey] instead of overwriting it.
  static Future<void> quarantine(SharedPreferences prefs, String raw) async {
    final existing = prefs.getString(kEarningsCorruptBackupKey);
    if (existing == raw) return;
    if (existing != null && existing.isNotEmpty) {
      await prefs.setString(kEarningsCorruptBackupPrevKey, existing);
    }
    await prefs.setString(kEarningsCorruptBackupKey, raw);
  }

  /// Folds into [current] the fuel receipts another writer (the Fuel screen's
  /// `FuelReceiptStore`) added to [stored] after this screen last saw the
  /// history as [known]. A screen that saved its in-memory list as-is would
  /// silently delete them.
  ///
  /// Receipts already in [known] are not resurrected — the user may have
  /// deleted them here — and a week the user deleted here stays deleted.
  static List<WeekEarning> mergeExternalReceipts({
    required List<WeekEarning> current,
    required List<WeekEarning> known,
    required List<WeekEarning> stored,
  }) {
    final knownIds = {
      for (final w in known)
        for (final r in w.fuelReceipts) r.id,
    };
    final knownWeeks = [for (final w in known) w.weekStart];
    final merged = [...current];
    for (final storedWeek in stored) {
      final fresh = [
        for (final r in storedWeek.fuelReceipts)
          if (!knownIds.contains(r.id)) r,
      ];
      if (fresh.isEmpty) continue;
      final index = merged.indexWhere(
        (w) => isSameDate(w.weekStart, storedWeek.weekStart),
      );
      if (index >= 0) {
        final week = merged[index];
        final have = {for (final r in week.fuelReceipts) r.id};
        merged[index] = week.copyWith(
          fuelReceipts: capFuelReceipts([
            ...week.fuelReceipts,
            for (final r in fresh)
              if (!have.contains(r.id)) r,
          ]),
        );
      } else if (!knownWeeks.any((d) => isSameDate(d, storedWeek.weekStart))) {
        // A week the other writer created from scratch.
        merged.add(storedWeek);
      }
    }
    return merged;
  }
}
