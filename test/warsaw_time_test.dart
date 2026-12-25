import 'package:flutter_test/flutter_test.dart';
import 'package:rate_helper/services/backup_service.dart';
import 'package:rate_helper/warsaw_time.dart';
import 'package:timezone/data/latest_10y.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

void main() {
  setUpAll(tzdata.initializeTimeZones);

  // The overlay isolate never loads the tz database, so the hand-written
  // EU rule must agree with it everywhere the app looks.
  test('warsawOffsetHours matches the tz database across years', () {
    final warsaw = tz.getLocation('Europe/Warsaw');
    var t = DateTime.utc(2022, 1, 1);
    final end = DateTime.utc(2030, 1, 1);
    while (t.isBefore(end)) {
      expect(
        warsawOffsetHours(t),
        tz.TZDateTime.from(t, warsaw).timeZoneOffset.inHours,
        reason: t.toIso8601String(),
      );
      t = t.add(const Duration(hours: 7, minutes: 13));
    }
  });

  test('DST switch instants are exact', () {
    // 2026: CEST from 29 March 01:00 UTC to 25 October 01:00 UTC.
    expect(warsawOffsetHours(DateTime.utc(2026, 3, 29, 0, 59)), 1);
    expect(warsawOffsetHours(DateTime.utc(2026, 3, 29, 1)), 2);
    expect(warsawOffsetHours(DateTime.utc(2026, 10, 25, 0, 59)), 2);
    expect(warsawOffsetHours(DateTime.utc(2026, 10, 25, 1)), 1);
  });

  test('lastMonday4amWarsawMs matches BackupService.lastMonday4amWarsaw', () {
    var t = DateTime.utc(2024, 1, 1);
    final end = DateTime.utc(2028, 1, 1);
    while (t.isBefore(end)) {
      expect(
        lastMonday4amWarsawMs(t),
        BackupService.lastMonday4amWarsaw(t).millisecondsSinceEpoch,
        reason: t.toIso8601String(),
      );
      t = t.add(const Duration(hours: 5, minutes: 41));
    }
  });

  test('the boundary itself belongs to the new week', () {
    final warsaw = tz.getLocation('Europe/Warsaw');
    final monday = tz.TZDateTime(warsaw, 2026, 10, 26, 4);
    expect(lastMonday4amWarsawMs(monday), monday.millisecondsSinceEpoch);
    expect(
      lastMonday4amWarsawMs(monday.subtract(const Duration(milliseconds: 1))),
      tz.TZDateTime(warsaw, 2026, 10, 19, 4).millisecondsSinceEpoch,
    );
  });

  test('nextMonday4amWarsawMs is the following boundary across DST', () {
    final warsaw = tz.getLocation('Europe/Warsaw');
    // Week containing the October switch.
    final inWeek = tz.TZDateTime(warsaw, 2026, 10, 24, 12);
    expect(
      nextMonday4amWarsawMs(inWeek),
      tz.TZDateTime(warsaw, 2026, 10, 26, 4).millisecondsSinceEpoch,
    );
  });

  group('parseWarsawDateTime', () {
    test('reads an offset-less time as Warsaw wall clock', () {
      final warsaw = tz.getLocation('Europe/Warsaw');
      final parsed = parseWarsawDateTime('2026-07-10T20:00:00')!;
      expect(
        parsed.isAtSameMomentAs(tz.TZDateTime(warsaw, 2026, 7, 10, 20)),
        isTrue,
      );
      final winter = parseWarsawDateTime('2026-12-10T20:00:00')!;
      expect(
        winter.isAtSameMomentAs(tz.TZDateTime(warsaw, 2026, 12, 10, 20)),
        isTrue,
      );
    });

    test('keeps an explicit offset or Z', () {
      expect(
        parseWarsawDateTime('2026-07-10T20:00:00Z')!.isAtSameMomentAs(
          DateTime.utc(2026, 7, 10, 20),
        ),
        isTrue,
      );
      expect(
        parseWarsawDateTime('2026-07-10T20:00:00+05:00')!.isAtSameMomentAs(
          DateTime.utc(2026, 7, 10, 15),
        ),
        isTrue,
      );
    });

    test('returns null for garbage', () {
      expect(parseWarsawDateTime('not a date'), isNull);
      expect(parseWarsawDateTime(''), isNull);
    });
  });
}
