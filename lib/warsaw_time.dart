/// Europe/Warsaw week boundaries without the timezone database.
///
/// The overlay isolate never loads `package:timezone` (it is kept lean), yet
/// it has to notice that a new shift week started while the driver works
/// from the pill. Poland follows the EU rule unchanged since 1996: CEST
/// (UTC+2) from the last Sunday of March 01:00 UTC to the last Sunday of
/// October 01:00 UTC, CET (UTC+1) otherwise.
library;

/// Warsaw's UTC offset in hours at [instant].
int warsawOffsetHours(DateTime instant) {
  final utc = instant.toUtc();
  final start = _lastSundayUtc(utc.year, 3).add(const Duration(hours: 1));
  final end = _lastSundayUtc(utc.year, 10).add(const Duration(hours: 1));
  return (!utc.isBefore(start) && utc.isBefore(end)) ? 2 : 1;
}

DateTime _lastSundayUtc(int year, int month) {
  // Day 0 of the next month is the last day of [month].
  final last = DateTime.utc(year, month + 1, 0);
  return DateTime.utc(year, month, last.day - (last.weekday % 7));
}

/// Epoch milliseconds of the most recent Monday 04:00 Warsaw time at or
/// before [instant] — the shift-week boundary.
int lastMonday4amWarsawMs(DateTime instant) {
  final utc = instant.toUtc();
  // Warsaw wall clock, carried in a UTC DateTime so no device zone leaks in.
  final wall = utc.add(Duration(hours: warsawOffsetHours(utc)));
  var monday = DateTime.utc(wall.year, wall.month, wall.day - (wall.weekday - 1), 4);
  if (wall.isBefore(monday)) {
    monday = DateTime.utc(monday.year, monday.month, monday.day - 7, 4);
  }
  // DST switches on Sunday at 02:00/03:00 local, a day before any Monday
  // 04:00, so the offset two hours before the wall time is unambiguous.
  final offset = warsawOffsetHours(monday.subtract(const Duration(hours: 2)));
  return monday.subtract(Duration(hours: offset)).millisecondsSinceEpoch;
}

/// Epoch milliseconds of the next Monday 04:00 Warsaw time after [instant].
int nextMonday4amWarsawMs(DateTime instant) {
  final current = DateTime.fromMillisecondsSinceEpoch(
    lastMonday4amWarsawMs(instant),
    isUtc: true,
  );
  // Eight days ahead always lands inside the following week, whatever the
  // DST shift; normalising from there gives that week's exact boundary.
  return lastMonday4amWarsawMs(current.add(const Duration(days: 8)));
}

final RegExp _explicitZone = RegExp(r'(?:z|[+-]\d{2}:?\d{2})$', caseSensitive: false);

/// Parses an ISO-8601 timestamp. One without a zone designator is read as
/// Warsaw wall-clock time — what the Kraków events file means — rather than
/// as the phone's own zone. Returns the instant as a local [DateTime], or
/// null when [raw] is not a timestamp.
DateTime? parseWarsawDateTime(String raw) {
  final text = raw.trim();
  final parsed = DateTime.tryParse(text);
  if (parsed == null) return null;
  if (_explicitZone.hasMatch(text)) return parsed.toLocal();
  final wall = DateTime.utc(
    parsed.year,
    parsed.month,
    parsed.day,
    parsed.hour,
    parsed.minute,
    parsed.second,
    parsed.millisecond,
  );
  // Pick the offset that is actually in force at the resulting instant. In
  // the repeated autumn hour both match and the earlier (CEST) one wins; the
  // skipped spring hour matches neither and falls through to CET.
  for (final offset in const [2, 1]) {
    final instant = wall.subtract(Duration(hours: offset));
    if (warsawOffsetHours(instant) == offset) return instant.toLocal();
  }
  return wall.subtract(const Duration(hours: 1)).toLocal();
}

/// Warsaw wall-clock fields of [instant], carried in a UTC [DateTime] so the
/// phone's own zone never leaks into date arithmetic on them.
DateTime warsawWallClock(DateTime instant) {
  final utc = instant.toUtc();
  return utc.add(Duration(hours: warsawOffsetHours(utc)));
}
