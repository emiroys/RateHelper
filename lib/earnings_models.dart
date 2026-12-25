import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'log.dart';

/// Flat VAT rate applied directly to [WeekEarning.netIncome]. This constant
/// 12% deduction approximates the operator's real bank deposits closely
/// without reconstructing any per-line tax logic.
// ignore: constant_identifier_names
const double FLAT_VAT_RATE = 0.12;

/// Flat settlement fee rate applied directly to [WeekEarning.netIncome] (4.3125%).
// ignore: constant_identifier_names
const double SETTLEMENT_FEE_RATE = 0.043125;

/// Partner fuel discount applied at the pump (10% off pump price).
// ignore: constant_identifier_names
const double FUEL_PARTNER_DISCOUNT = 0.10;


/// Rounds a PLN amount to 2 decimal places (whole grosz), half away from
/// zero. Applied at every intermediate monetary step so chained double math
/// (VAT + commission + fuel discount) never compounds floating-point drift
/// into the displayed totals. Non-finite input is passed through untouched.
///
/// The nudge matters: a true tie such as 24,00 × 4,3125% = 1,035 or
/// 4,35 × 0,9 = 3,915 lands a hair *below* the half in binary
/// (103.49999…), and plain `roundToDouble` then lost a grosz on about one
/// pump amount in two hundred. 1e-7 grosz is far below anything the app
/// stores, and far above the rounding error of amounts up to the
/// 1 000 000 PLN cap.
double round2(double value) {
  if (!value.isFinite) return value;
  final grosz = value * 100;
  return (grosz + (grosz >= 0 ? 1e-7 : -1e-7)).roundToDouble() / 100;
}

/// Real fuel cost after the partner discount on [fuelPumpPaid].
double computeFuelAfterDiscount(double fuelPumpPaid) =>
    round2(fuelPumpPaid * (1 - FUEL_PARTNER_DISCOUNT));

/// Lenient PLN amount parser for stored JSON values that may be strings.
///
/// Both `.` and `,` present: `.` groups thousands and `,` is the decimal
/// (`1.924,97`). Only `,`: decimal comma (`1924,97`). Only `.`: a decimal
/// point when a single `.` has 1–2 trailing digits (`1924.97`), otherwise
/// thousands grouping (`1.924`). Unparseable input reads as 0.
double parseStoredAmount(Object? v) {
  if (v is num) return v.toDouble();
  if (v == null) return 0;
  var s = v.toString().replaceAll(RegExp(r'[\s\u00A0]'), '');
  if (s.isEmpty) return 0;
  final hasDot = s.contains('.');
  final hasComma = s.contains(',');
  if (hasDot && hasComma) {
    s = s.replaceAll('.', '').replaceAll(',', '.');
  } else if (hasComma) {
    s = s.replaceAll(',', '.');
  } else if (hasDot && !RegExp(r'^[+-]?\d*\.\d{1,2}$').hasMatch(s)) {
    s = s.replaceAll('.', '');
  }
  return double.tryParse(s) ?? 0;
}

enum DriverMode {
  solo,
  paired,
  trio;

  static const key = 'driver_mode';
  static const askedKey = 'driver_mode_asked';

  /// Several drivers share one car, so the rental tier follows combined trips.
  bool get sharesCar => this != DriverMode.solo;

  int get driverCount => switch (this) {
        DriverMode.solo => 1,
        DriverMode.paired => 2,
        DriverMode.trio => 3,
      };

  /// Per-driver fee when the rental-discount toggle is off (base bracket).
  double get undiscountedFeePerDriver => switch (this) {
        DriverMode.solo => 900,
        DriverMode.paired => 450,
        DriverMode.trio => 300,
      };

  List<RentalTier> get rentalTiers => switch (this) {
        DriverMode.paired => RENTAL_TIERS_PAIRED,
        DriverMode.trio => RENTAL_TIERS_TRIO,
        DriverMode.solo => RENTAL_TIERS,
      };

  static DriverMode parse(String? raw) => switch (raw) {
        'paired' => DriverMode.paired,
        'trio' => DriverMode.trio,
        _ => DriverMode.solo,
      };
}

final ValueNotifier<DriverMode> driverModeNotifier =
    ValueNotifier<DriverMode>(DriverMode.solo);

DriverMode get activeDriverMode => driverModeNotifier.value;
set activeDriverMode(DriverMode m) => driverModeNotifier.value = m;

DriverMode get driverMode => activeDriverMode;

/// A rental-fee bracket keyed on weekly trip count.
class RentalTier {
  const RentalTier({
    required this.minTrips,
    required this.maxTrips,
    required this.feePerDriver,
    double? totalCarFee,
  }) : totalCarFee = totalCarFee ?? feePerDriver;

  /// Inclusive lower bound of the trip bracket.
  final int minTrips;

  /// Inclusive upper bound of the trip bracket.
  final int maxTrips;

  /// Expected weekly rental fee per driver (PLN) for this bracket.
  final double feePerDriver;

  /// Total weekly rental fee for the car (PLN) for this bracket.
  final double totalCarFee;

  /// For backward compatibility:
  double get fee => feePerDriver;

  bool contains(int trips) => trips >= minTrips && trips <= maxTrips;
}

/// New ERES rental fee schedule (PLN), keyed on trip count.
// ignore: constant_identifier_names
const List<RentalTier> RENTAL_TIERS = [
  RentalTier(minTrips: 0,   maxTrips: 99,  feePerDriver: 900),
  RentalTier(minTrips: 100, maxTrips: 149, feePerDriver: 700),
  RentalTier(minTrips: 150, maxTrips: 199, feePerDriver: 500),
  RentalTier(minTrips: 200, maxTrips: 249, feePerDriver: 300),
  RentalTier(minTrips: 250, maxTrips: 999999, feePerDriver: 100),
];

/// New ERES rental fee schedule (PLN) for paired drivers (2 drivers sharing a car).
// ignore: constant_identifier_names
const List<RentalTier> RENTAL_TIERS_PAIRED = [
  RentalTier(minTrips: 0,   maxTrips: 119, feePerDriver: 450, totalCarFee: 900),
  RentalTier(minTrips: 120, maxTrips: 169, feePerDriver: 350, totalCarFee: 700),
  RentalTier(minTrips: 170, maxTrips: 219, feePerDriver: 250, totalCarFee: 500),
  RentalTier(minTrips: 220, maxTrips: 269, feePerDriver: 150, totalCarFee: 300),
  RentalTier(minTrips: 270, maxTrips: 999999, feePerDriver: 50, totalCarFee: 100),
];

/// ERES rental fee schedule (PLN) for three drivers sharing one car.
/// [feePerDriver] is the fleet's flat per-person invoice (total / 3), not a
/// trip-weighted split. Acceptance-rate gates for these brackets are the
/// home-screen trip goals.
// ignore: constant_identifier_names
const List<RentalTier> RENTAL_TIERS_TRIO = [
  RentalTier(minTrips: 0, maxTrips: 139, feePerDriver: 300, totalCarFee: 900),
  RentalTier(minTrips: 140, maxTrips: 189, feePerDriver: 235, totalCarFee: 705),
  RentalTier(minTrips: 190, maxTrips: 239, feePerDriver: 167, totalCarFee: 501),
  RentalTier(minTrips: 240, maxTrips: 289, feePerDriver: 100, totalCarFee: 300),
  RentalTier(minTrips: 290, maxTrips: 999999, feePerDriver: 33, totalCarFee: 99),
];

/// Expected rental bracket for [tripCount] and [mode].
RentalTier expectedRentalTier(int tripCount, DriverMode mode) {
  final tiers = mode.rentalTiers;
  final trips = tripCount < 0 ? 0 : tripCount;
  return tiers.firstWhere(
    (t) => trips >= t.minTrips && trips <= t.maxTrips,
    orElse: () => tiers.last,
  );
}

/// Expected weekly rental fee (PLN) for [tripCount] and [mode].
double expectedRentalFee(int tripCount, DriverMode mode) =>
    expectedRentalTier(tripCount, mode).feePerDriver;

/// Human-readable trip bracket for [tier], e.g. `100-149` or `250+` for the
/// open-ended top tier.
String rentalTierRangeLabel(RentalTier tier) =>
    tier.maxTrips >= 999999 ? '${tier.minTrips}+' : '${tier.minTrips}-${tier.maxTrips}';

/// Kinds of informational cross-check warnings surfaced to the driver. None of
/// these ever block saving — a legitimate reason may exist (promo week, tiny
/// online time on a slow week, etc.).
enum EarningsWarning {
  /// Hourly rate is implausibly low or high — likely a data-entry error.
  hourlyRate,
}

/// True when [hourlyRate] is outside a plausible working range. A rate of `0`
/// (no online hours recorded yet) is never flagged.
bool hasUnusualHourlyRate(double hourlyRate, {double min = 10, double max = 200}) {
  if (hourlyRate <= 0) return false;
  return hourlyRate < min || hourlyRate > max;
}

/// Collects every applicable [EarningsWarning] for the given raw figures. Pure
/// so it can drive both the live entry form and the saved summary card.
List<EarningsWarning> crossCheckWarnings({required double hourlyRate}) {
  return [
    if (hasUnusualHourlyRate(hourlyRate)) EarningsWarning.hourlyRate,
  ];
}

/// Weekly net-income break-even point (PLN): the turnover at which
/// [WeekEarning.netProfit] is exactly 0.
///
/// Accounts for the flat [FLAT_VAT_RATE] VAT and [SETTLEMENT_FEE_RATE] settlement fee
/// that scale with turnover:
///
///   netIncome - fixedCosts - netIncome*VAT - netIncome*SETTLEMENT_FEE_RATE = 0
///   => netIncome * (1 - VAT - SETTLEMENT_FEE_RATE) = fixedCosts
///
/// [fixedCosts] is the turnover-independent portion: fuel + rental.
double calculateBreakEven({required double fixedCosts}) {
  final double denominator = 1 - FLAT_VAT_RATE - SETTLEMENT_FEE_RATE;
  return round2(fixedCosts / denominator);
}

/// Average hourly rate across [weeks], skipping weeks with no online time.
/// Returns `0` when there is nothing to average.
///
/// This is the unweighted mean of each week's rate — every week counts the
/// same regardless of how long it was. Use [blendedHourlyRate] for "what did
/// I actually earn per hour worked".
double averageHourlyRate(Iterable<WeekEarning> weeks) {
  var sum = 0.0;
  var count = 0;
  for (final w in weeks) {
    if (w.onlineHours > 0) {
      sum += w.hourlyRate;
      count++;
    }
  }
  return count > 0 ? sum / count : 0;
}

/// Real earnings per hour worked across [weeks]: total profit over total
/// hours. This is the same formula [MonthSummary.avgHourlyRate] and
/// [YearSummary.avgHourlyRate] use, so every "average PLN/h" in the app
/// agrees. Returns `0` when no online time is recorded.
///
/// Differs from [averageHourlyRate] whenever week lengths vary: a 10 h week
/// at 50 PLN/h and a 40 h week at 1,25 PLN/h average to 25,63 PLN/h
/// unweighted, but the driver really made 11,00 PLN/h over those 50 hours.
double blendedHourlyRate(Iterable<WeekEarning> weeks) {
  var profit = 0.0;
  var hours = 0.0;
  for (final w in weeks) {
    if (w.onlineHours <= 0) continue;
    profit += w.netProfit;
    hours += w.onlineHours;
  }
  return hours > 0 ? profit / hours : 0;
}

/// Aggregated earnings for a single calendar month.
class MonthSummary {
  MonthSummary({
    required this.month,
    required this.totalNetProfit,
    required this.totalOnlineHours,
    required this.avgHourlyRate,
    required this.totalBankDeposit,
    required this.totalCash,
    required this.weekCount,
    required this.weeks,
  });

  /// First day (00:00) of the month this summary covers.
  final DateTime month;
  final double totalNetProfit;
  final double totalOnlineHours;

  /// Blended hourly rate: [totalNetProfit] / [totalOnlineHours] (0 if no hours).
  final double avgHourlyRate;
  final double totalBankDeposit;
  final double totalCash;
  final int weekCount;

  /// Weeks that fall in this month, ordered oldest → newest.
  final List<WeekEarning> weeks;
}

/// Aggregated earnings for a single calendar year.
class YearSummary {
  YearSummary({
    required this.year,
    required this.totalNetProfit,
    required this.totalOnlineHours,
    required this.avgHourlyRate,
    required this.weekCount,
    required this.months,
  });

  final int year;
  final double totalNetProfit;
  final double totalOnlineHours;

  /// Blended hourly rate: [totalNetProfit] / [totalOnlineHours] (0 if no hours).
  final double avgHourlyRate;
  final int weekCount;

  /// Months with data in this year, ordered oldest → newest.
  final List<MonthSummary> months;
}

/// Groups [weeks] by the calendar month of their [WeekEarning.weekStart] and
/// returns one [MonthSummary] per month, ordered oldest → newest.
///
/// Week-boundary rule (intentional & consistent): a Monday-Sunday week that
/// straddles a month/year boundary counts entirely toward the month of its
/// [WeekEarning.weekStart] (the Monday). A week starting Mon Jun 29 and ending
/// Sun Jul 5 is a June week; [aggregateByYear] inherits the same rule.
List<MonthSummary> aggregateByMonth(List<WeekEarning> weeks) {
  final buckets = <String, List<WeekEarning>>{};
  for (final w in weeks) {
    final key = '${w.weekStart.year}-${w.weekStart.month}';
    buckets.putIfAbsent(key, () => <WeekEarning>[]).add(w);
  }

  final summaries = <MonthSummary>[];
  for (final entry in buckets.entries) {
    final list = [...entry.value]
      ..sort((a, b) => a.weekStart.compareTo(b.weekStart));
    var netProfit = 0.0;
    var hours = 0.0;
    var bank = 0.0;
    var cash = 0.0;
    for (final w in list) {
      netProfit += w.netProfit;
      hours += w.onlineHours;
      bank += w.bankDeposit;
      cash += w.cashInHand;
    }
    final first = list.first.weekStart;
    summaries.add(MonthSummary(
      month: DateTime(first.year, first.month, 1),
      totalNetProfit: netProfit,
      totalOnlineHours: hours,
      avgHourlyRate: hours > 0 ? netProfit / hours : 0,
      totalBankDeposit: bank,
      totalCash: cash,
      weekCount: list.length,
      weeks: list,
    ));
  }

  summaries.sort((a, b) => a.month.compareTo(b.month));
  return summaries;
}

/// Groups [weeks] by calendar year and returns one [YearSummary] per year,
/// ordered oldest → newest. Each year carries its [MonthSummary] breakdown.
List<YearSummary> aggregateByYear(List<WeekEarning> weeks) {
  final months = aggregateByMonth(weeks);
  final buckets = <int, List<MonthSummary>>{};
  for (final m in months) {
    buckets.putIfAbsent(m.month.year, () => <MonthSummary>[]).add(m);
  }

  final summaries = <YearSummary>[];
  for (final entry in buckets.entries) {
    final list = [...entry.value]
      ..sort((a, b) => a.month.compareTo(b.month));
    var netProfit = 0.0;
    var hours = 0.0;
    var weekCount = 0;
    for (final m in list) {
      netProfit += m.totalNetProfit;
      hours += m.totalOnlineHours;
      weekCount += m.weekCount;
    }
    summaries.add(YearSummary(
      year: entry.key,
      totalNetProfit: netProfit,
      totalOnlineHours: hours,
      avgHourlyRate: hours > 0 ? netProfit / hours : 0,
      weekCount: weekCount,
      months: list,
    ));
  }

  summaries.sort((a, b) => a.year.compareTo(b.year));
  return summaries;
}

/// Week with the highest [WeekEarning.hourlyRate], skipping weeks with no
/// online time. Returns `null` when no qualifying week exists.
WeekEarning? bestHourlyRateWeek(List<WeekEarning> weeks) {
  WeekEarning? best;
  for (final w in weeks) {
    if (w.onlineHours <= 0) continue;
    if (best == null || w.hourlyRate > best.hourlyRate) best = w;
  }
  return best;
}

/// Week with the lowest [WeekEarning.hourlyRate], excluding zero/incomplete
/// entries (no online time). Returns `null` when no qualifying week exists.
WeekEarning? worstHourlyRateWeek(List<WeekEarning> weeks) {
  WeekEarning? worst;
  for (final w in weeks) {
    if (w.onlineHours <= 0) continue;
    if (worst == null || w.hourlyRate < worst.hourlyRate) worst = w;
  }
  return worst;
}

/// Week with the highest single-week [WeekEarning.netProfit]. Returns `null`
/// for an empty list.
WeekEarning? highestNetProfitWeek(List<WeekEarning> weeks) {
  WeekEarning? best;
  for (final w in weeks) {
    if (best == null || w.netProfit > best.netProfit) best = w;
  }
  return best;
}

class FuelReceipt {
  FuelReceipt({
    String? id,
    required this.timestamp,
    required this.amountPaid,
  }) : id = id ?? '${timestamp.millisecondsSinceEpoch}_${amountPaid.hashCode}';

  String id;
  DateTime timestamp;
  double amountPaid;

  Map<String, dynamic> toJson() => {
        'id': id,
        'timestamp': timestamp.toIso8601String(),
        'amountPaid': amountPaid,
      };

  /// [fallbackTimestamp] (the week's start) stands in for an unreadable
  /// timestamp. Falling back to "now" used to move an old receipt into the
  /// current day.
  factory FuelReceipt.fromJson(
    Map<String, dynamic> json, {
    DateTime? fallbackTimestamp,
  }) =>
      FuelReceipt(
        id: json['id']?.toString(),
        timestamp: DateTime.tryParse(json['timestamp']?.toString() ?? '') ??
            fallbackTimestamp ??
            DateTime.now(),
        amountPaid: parseStoredAmount(json['amountPaid']),
      );
}

const Object _sentinel = Object();

/// A single archived week of earnings. One entry per Monday-Sunday week.
///
/// Every figure is read directly from the Uber Driver app earnings screen; the
/// single [netIncome] number at the top drives all calculations.
class WeekEarning {
  WeekEarning({
    required this.id,
    required this.weekStart,
    required this.weekEnd,
    required this.driverMode,
    required this.netIncome,
    required this.cashReceived,
    required this.onlineHours,
    int? driverTripCount,
    int? tripCount,
    this.carTripCountOverride,
    this.hasRentalDiscount = true,
    List<FuelReceipt>? fuelReceipts,
    double? fuelPumpPaid,
    this.vatRate = FLAT_VAT_RATE,
    this.settlementFeeRate = SETTLEMENT_FEE_RATE,
    this.fuelDiscountRate = FUEL_PARTNER_DISCOUNT,
    double? rentalFeeSnapshot,
    double? totalCarRentalFeeSnapshot,
  })  : _rentalFeeSnapshot = rentalFeeSnapshot,
        _totalCarRentalFeeSnapshot = totalCarRentalFeeSnapshot,
        assert(driverTripCount != null || tripCount != null,
            'driverTripCount or tripCount must be provided'),
        driverTripCount = driverTripCount ?? tripCount ?? 0,
        fuelReceipts = capFuelReceipts(
          fuelReceipts ??
              (fuelPumpPaid != null && fuelPumpPaid > 0
                  ? [FuelReceipt(timestamp: weekStart, amountPaid: fuelPumpPaid)]
                  : []),
        );

  /// Stable identifier so edits/deletes target the right entry.
  final String id;

  /// Always a Monday (auto-computed from the selected week offset).
  final DateTime weekStart;

  /// Always the following Sunday.
  final DateTime weekEnd;

  /// Driver mode captured at creation time (immutable).
  final DriverMode driverMode;

  /// "Net Gelir" — the single big number at the top of Uber's earnings screen.
  final double netIncome;

  /// "Alınan Nakit". Cash physically collected on the road; subtracted from the
  /// bank deposit.
  final double cashReceived;

  /// Online hours as a decimal (from "Çevrimiçi: X sa. Y dk.").
  final double onlineHours;

  /// The driver's personal ride count for the week. Always feeds personal stats
  /// and the lifetime odometer milestone counter.
  final int driverTripCount;

  /// Backward-compatibility alias for [driverTripCount].
  int get tripCount => driverTripCount;

  /// Optional combined ride count for the entire car.
  /// Only meaningful when [driverMode] shares the car (paired or trio).
  final int? carTripCountOverride;

  /// Effective car trip count used for rental tier lookup.
  /// When [driverMode] shares the car, uses [carTripCountOverride] if set,
  /// else falls back to [driverTripCount].
  /// In solo mode, always equals [driverTripCount].
  int get carTripCount => driverMode.sharesCar
      ? (carTripCountOverride ?? driverTripCount)
      : driverTripCount;

  /// Whether rental discount is active for this entry.
  final bool hasRentalDiscount;

  /// Rates in force when the week was recorded. Serialized with the entry so
  /// a later change to [FLAT_VAT_RATE], [SETTLEMENT_FEE_RATE] or
  /// [FUEL_PARTNER_DISCOUNT] does not rewrite archived weeks.
  final double vatRate;
  final double settlementFeeRate;
  final double fuelDiscountRate;

  /// Rental fees as charged when the week was saved. Null = derive from the
  /// current tier tables (new entries, and pre-snapshot history).
  final double? _rentalFeeSnapshot;
  final double? _totalCarRentalFeeSnapshot;

  /// List of fuel receipts recorded during this week.
  final List<FuelReceipt> fuelReceipts;

  /// Total pump fuel paid across all [fuelReceipts].
  double get fuelPumpPaidTotal => fuelReceipts.fold(0.0, (sum, r) => sum + r.amountPaid);

  /// For backward compatibility with legacy single-value references:
  double get fuelPumpPaid => fuelPumpPaidTotal;

  /// Real fuel cost after the 10% partner discount (not stored), rounded to
  /// whole cents.
  double get fuelAfterDiscount =>
      round2(fuelPumpPaidTotal * (1 - fuelDiscountRate));

  /// True when the week carries no reported activity at all — no income, no
  /// online time, no trips.
  ///
  /// The entry form refuses to save a week like this (zero is never a real
  /// value for those fields), so the only way one exists is the quick-add
  /// fuel placeholder: a receipt logged mid-week before Uber's figures are
  /// known. Charging a full week's rental against it would report a ~900 PLN
  /// loss for a week the driver has not finished, and drag the monthly and
  /// yearly totals down with it.
  bool get isUnreported =>
      netIncome == 0 && onlineHours == 0 && driverTripCount == 0;

  /// Rental deduction (PLN). Zero until the week has any reported activity —
  /// see [isUnreported].
  double get rentalFee {
    if (isUnreported) return 0;
    return _rentalFeeSnapshot ?? _currentRentalFee;
  }

  /// Total car rental fee (PLN). Shared modes split this flat across drivers.
  double get totalCarRentalFee {
    if (isUnreported) return 0;
    return _totalCarRentalFeeSnapshot ?? _currentTotalCarRentalFee;
  }

  double get _currentRentalFee => hasRentalDiscount
      ? expectedRentalFee(carTripCount, driverMode)
      : driverMode.undiscountedFeePerDriver;

  double get _currentTotalCarRentalFee => hasRentalDiscount
      ? expectedRentalTier(carTripCount, driverMode).totalCarFee
      : 900.0;

  WeekEarning copyWith({
    DateTime? weekStart,
    DateTime? weekEnd,
    DriverMode? driverMode,
    double? netIncome,
    double? cashReceived,
    double? onlineHours,
    int? driverTripCount,
    int? tripCount,
    Object? carTripCountOverride = _sentinel,
    bool? hasRentalDiscount,
    List<FuelReceipt>? fuelReceipts,
    double? fuelPumpPaid,
  }) {
    final next = WeekEarning(
      id: id,
      weekStart: weekStart ?? this.weekStart,
      weekEnd: weekEnd ?? this.weekEnd,
      driverMode: driverMode ?? this.driverMode,
      netIncome: netIncome ?? this.netIncome,
      cashReceived: cashReceived ?? this.cashReceived,
      onlineHours: onlineHours ?? this.onlineHours,
      driverTripCount: driverTripCount ?? tripCount ?? this.driverTripCount,
      carTripCountOverride: carTripCountOverride == _sentinel
          ? this.carTripCountOverride
          : carTripCountOverride as int?,
      hasRentalDiscount: hasRentalDiscount ?? this.hasRentalDiscount,
      fuelReceipts: fuelReceipts ?? (fuelPumpPaid != null ? null : this.fuelReceipts),
      fuelPumpPaid: fuelPumpPaid,
      vatRate: vatRate,
      settlementFeeRate: settlementFeeRate,
      fuelDiscountRate: fuelDiscountRate,
    );
    // The frozen rental only stands while the inputs it was charged on do.
    final rentalInputsSame = next.driverMode == this.driverMode &&
        next.carTripCount == carTripCount &&
        next.hasRentalDiscount == this.hasRentalDiscount &&
        next.isUnreported == isUnreported;
    if (!rentalInputsSame ||
        (_rentalFeeSnapshot == null && _totalCarRentalFeeSnapshot == null)) {
      return next;
    }
    return next._withRentalSnapshot(
      _rentalFeeSnapshot,
      _totalCarRentalFeeSnapshot,
    );
  }

  WeekEarning _withRentalSnapshot(double? rental, double? totalCar) {
    return WeekEarning(
      id: id,
      weekStart: weekStart,
      weekEnd: weekEnd,
      driverMode: driverMode,
      netIncome: netIncome,
      cashReceived: cashReceived,
      onlineHours: onlineHours,
      driverTripCount: driverTripCount,
      carTripCountOverride: carTripCountOverride,
      hasRentalDiscount: hasRentalDiscount,
      fuelReceipts: fuelReceipts,
      vatRate: vatRate,
      settlementFeeRate: settlementFeeRate,
      fuelDiscountRate: fuelDiscountRate,
      rentalFeeSnapshot: rental,
      totalCarRentalFeeSnapshot: totalCar,
    );
  }

  /// VAT charged on [netIncome] at [vatRate], rounded to whole cents.
  double get vat => round2(netIncome * vatRate);

  /// Settlement fee charged on [netIncome] at [settlementFeeRate], rounded
  /// to whole cents.
  double get settlementFee => round2(netIncome * settlementFeeRate);

  /// Real net profit after the fixed admin fee, VAT, rental, and settlement fee.
  /// Computed from the already-rounded components so the breakdown card lines
  /// always add up exactly to this figure (no off-by-a-cent display drift).
  double get netProfit => round2(
        netIncome -
            fuelAfterDiscount -
            vat -
            rentalFee -
            settlementFee,
      );

  /// What actually lands in the bank once the cash already collected on the
  /// road is accounted for. Can legitimately be negative on a bad/low week.
  double get bankDeposit => round2(netProfit - cashReceived);

  /// Cash physically held by the driver ("Elde Nakit").
  double get cashInHand => cashReceived;

  /// Real hourly profit. Zero when no online time is recorded (guards against
  /// division by zero producing NaN/Infinity). Not pre-rounded — [netProfit] is
  /// already clean to the cent and the display formatter rounds for the UI.
  double get hourlyRate => onlineHours > 0 ? netProfit / onlineHours : 0;

  /// Non-blocking, informational cross-check warnings for this week.
  List<EarningsWarning> get warnings =>
      crossCheckWarnings(hourlyRate: hourlyRate);

  Map<String, dynamic> toJson() => {
        'version': 1,
        'id': id,
        'weekStart': weekStart.toIso8601String(),
        'weekEnd': weekEnd.toIso8601String(),
        'driverMode': driverMode.name,
        'netIncome': netIncome,
        'cashReceived': cashReceived,
        'onlineHours': onlineHours,
        'driverTripCount': driverTripCount,
        if (carTripCountOverride != null)
          'carTripCountOverride': carTripCountOverride,
        'hasRentalDiscount': hasRentalDiscount,
        'fuelReceipts': fuelReceipts.map((r) => r.toJson()).toList(),
        'vatRate': vatRate,
        'settlementFeeRate': settlementFeeRate,
        'fuelDiscountRate': fuelDiscountRate,
        // An unreported placeholder is charged nothing yet; freezing that 0
        // would stick once the week's real figures arrive.
        if (!isUnreported) 'rentalFeeSnapshot': rentalFee,
        if (!isUnreported) 'totalCarRentalFeeSnapshot': totalCarRentalFee,
      };

  /// Rebuilds an entry from stored JSON. Reads only the keys it still needs, so
  /// OLD entries carrying now-removed keys (`administrativeCost`,
  /// `otherExpenses`, `notes`, `rentalDiscountEnabled`, `commission`,
  /// `rentalFee`) are ignored gracefully rather than throwing.
  static WeekEarning? fromJson(Map<String, dynamic> json) {
    // ignore: unused_local_variable
    final int version = _toInt(json['version'] ?? 0);
    final start = DateTime.tryParse(json['weekStart']?.toString() ?? '');
    final end = DateTime.tryParse(json['weekEnd']?.toString() ?? '');
    if (start == null || end == null) return null;

    final mode = DriverMode.parse(json['driverMode']?.toString());

    List<FuelReceipt> receipts = [];
    if (json.containsKey('fuelReceipts') && json['fuelReceipts'] is List) {
      final list = json['fuelReceipts'] as List<dynamic>;
      receipts = list
          .whereType<Map>()
          .map(
            (e) => FuelReceipt.fromJson(
              Map<String, dynamic>.from(e),
              fallbackTimestamp: start,
            ),
          )
          .toList();
    } else {
      final legacyPump = _fuelPumpPaidFromJson(json);
      if (legacyPump > 0) {
        receipts = [
          FuelReceipt(
            id: 'legacy_${start.millisecondsSinceEpoch}',
            timestamp: start,
            amountPaid: legacyPump,
          )
        ];
      }
    }

    final hasRentalDiscount = json.containsKey('hasRentalDiscount')
        ? _toBool(json['hasRentalDiscount'])
        : (json.containsKey('rentalDiscountEnabled')
            ? _toBool(json['rentalDiscountEnabled'])
            : true);

    // Migration: existing JSON with legacy 'tripCount' key -> map to driverTripCount,
    // set carTripCountOverride = null (defaults to matching personal - correct for solo history).
    // Note: old paired-mode entries predating this fix may have had inflated personal counts,
    // and this is a known, accepted limitation of the migration since the original data can't be un-mixed.
    final driverTrips = json.containsKey('driverTripCount')
        ? _toInt(json['driverTripCount'])
        : _toInt(json['tripCount']);
    final carTripsOverride = json.containsKey('carTripCountOverride') && json['carTripCountOverride'] != null
        ? _toInt(json['carTripCountOverride'])
        : null;

    return WeekEarning(
      id: json['id']?.toString() ??
          '${start.millisecondsSinceEpoch}_${end.millisecondsSinceEpoch}',
      weekStart: start,
      weekEnd: end,
      driverMode: mode,
      netIncome: _toDouble(json['netIncome']),
      cashReceived: _toDouble(json['cashReceived']),
      onlineHours: _toDouble(json['onlineHours']),
      driverTripCount: driverTrips,
      carTripCountOverride: carTripsOverride,
      hasRentalDiscount: hasRentalDiscount,
      fuelReceipts: receipts,
      vatRate: _toRateOrNull(json['vatRate']) ?? FLAT_VAT_RATE,
      settlementFeeRate:
          _toRateOrNull(json['settlementFeeRate']) ?? SETTLEMENT_FEE_RATE,
      fuelDiscountRate:
          _toRateOrNull(json['fuelDiscountRate']) ?? FUEL_PARTNER_DISCOUNT,
      rentalFeeSnapshot: _toDoubleOrNull(json['rentalFeeSnapshot']),
      totalCarRentalFeeSnapshot:
          _toDoubleOrNull(json['totalCarRentalFeeSnapshot']),
    );
  }

  /// Reads [fuelPumpPaid], falling back to legacy stored discounted/gross fuel.
  static double _fuelPumpPaidFromJson(Map<String, dynamic> json) {
    if (json.containsKey('fuelPumpPaid')) {
      return _toDouble(json['fuelPumpPaid']);
    }
    final legacyDiscounted = _toDouble(json['fuelAfterDiscount']);
    if (legacyDiscounted != 0) {
      return legacyDiscounted / (1 - FUEL_PARTNER_DISCOUNT);
    }
    return _toDouble(json['fuelGross']);
  }

  static double _toDouble(Object? v) => parseStoredAmount(v);

  static double? _toDoubleOrNull(Object? v) =>
      v == null ? null : parseStoredAmount(v);

  /// Rates carry more than 2 decimals (0.043125), so the amount parser's
  /// thousands rule does not apply to them.
  static double? _toRateOrNull(Object? v) {
    if (v is num) return v.toDouble();
    if (v == null) return null;
    return double.tryParse(v.toString().trim().replaceAll(',', '.'));
  }

  static bool _toBool(Object? v) {
    if (v is bool) return v;
    if (v == null) return true;
    final s = v.toString().trim().toLowerCase();
    return s == 'true' || s == '1';
  }

  static int _toInt(Object? v) {
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? 0;
  }
}

/// Maximum number of stored weeks (2 years). Oldest entries are dropped FIFO.
const int kMaxEarningEntries = 104;

/// Maximum fuel receipts stored per week. Oldest receipts are dropped FIFO.
const int kMaxFuelReceipts = 100;

/// Keeps the newest [kMaxFuelReceipts] items; a no-op when already within cap.
List<FuelReceipt> capFuelReceipts(List<FuelReceipt> receipts) {
  if (receipts.length <= kMaxFuelReceipts) return receipts;
  return receipts.sublist(receipts.length - kMaxFuelReceipts);
}

/// SharedPreferences key for the earnings history JSON list.
const String kEarningsHistoryKey = 'earnings_history';

/// SharedPreferences key for the persistent lifetime trip odometer.
/// This value is ONLY incremented — never decremented by FIFO eviction —
/// so the free-week milestone never regresses as old weeks are trimmed.
const String kLifetimeTripsKey = 'lifetime_trips_total';

/// SharedPreferences key (bool) guarding the one-time backfill migration.
/// Once set to `true`, the backfill from existing history is never re-run.
const String kLifetimeTripsBackfilledKey = 'lifetime_trips_backfilled';

/// SharedPreferences key (JSON object) recording how many personal trips of
/// each week (keyed by [lifetimeWeekKey]) the odometer already counted.
///
/// Without it only positive edits were added: changing a week 100 → 50 → 100
/// counted 150, and deleting then re-adding a week counted it twice.
const String kLifetimeTripsCountedKey = 'lifetime_trips_counted';

/// Most weeks remembered in [kLifetimeTripsCountedKey] (10 years).
const int kMaxLifetimeCountedWeeks = 520;

/// `yyyy-mm-dd` of the week's Monday.
String lifetimeWeekKey(DateTime weekStart) =>
    '${weekStart.year.toString().padLeft(4, '0')}-'
    '${weekStart.month.toString().padLeft(2, '0')}-'
    '${weekStart.day.toString().padLeft(2, '0')}';

Map<String, int> decodeLifetimeCounted(String? raw) {
  if (raw == null || raw.isEmpty) return <String, int>{};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return <String, int>{};
    return {
      for (final e in decoded.entries)
        if (e.value is num) e.key.toString(): (e.value as num).toInt(),
    };
  } catch (_) {
    return <String, int>{};
  }
}

String encodeLifetimeCounted(Map<String, int> counted) {
  var keys = counted.keys.toList()..sort();
  if (keys.length > kMaxLifetimeCountedWeeks) {
    keys = keys.sublist(keys.length - kMaxLifetimeCountedWeeks);
  }
  return jsonEncode({for (final k in keys) k: counted[k]});
}

/// How much the odometer moves when [week] is saved with [trips] personal
/// trips, given what [counted] already holds for it. Negative when an edit
/// lowered the week. [counted] is updated in place.
int lifetimeTripsDelta(Map<String, int> counted, DateTime week, int trips) {
  final key = lifetimeWeekKey(week);
  final before = counted[key] ?? 0;
  counted[key] = trips;
  return trips - before;
}

/// Monday (00:00, date-only) of the week identified by [offset] relative to
/// [now]. `0` == current week, `-1` == last week, `1` == next week.
DateTime weekStartForOffset(int offset, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final daysSinceMonday = (n.weekday - DateTime.monday) % 7;
  final base = DateTime(n.year, n.month, n.day - daysSinceMonday);
  return DateTime(base.year, base.month, base.day + (7 * offset));
}

/// Sunday of the week that starts on [monday].
DateTime weekEndForStart(DateTime monday) =>
    DateTime(monday.year, monday.month, monday.day + 6);

/// True when [a] and [b] fall on the same calendar day.
bool isSameDate(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// Formats a PLN amount using Polish/Turkish grouping: `1.924,97`.
///
/// Non-finite values (NaN / Infinity, e.g. from an unexpected divide-by-zero)
/// render as an em dash instead of leaking "NaN"/"Infinity" into the UI.
String formatPln(double value) {
  if (!value.isFinite) return '—';
  final negative = value < 0;
  final fixed = value.abs().toStringAsFixed(2);
  final dotIndex = fixed.indexOf('.');
  final intPart = fixed.substring(0, dotIndex);
  final decPart = fixed.substring(dotIndex + 1);

  final grouped = StringBuffer();
  for (var i = 0; i < intPart.length; i++) {
    if (i > 0 && (intPart.length - i) % 3 == 0) grouped.write('.');
    grouped.write(intPart[i]);
  }
  return '${negative ? '-' : ''}$grouped,$decPart';
}

/// Converts hours + minutes into a decimal hour value.
double onlineHoursFromHm(int hours, int minutes) => hours + (minutes / 60.0);

/// Formats decimal hours back into an "h:mm" style label (e.g. 25.98 -> 25:59).
String formatHoursHm(double hours) {
  final total = (hours * 60).round();
  final h = total ~/ 60;
  final m = total % 60;
  return '$h:${m.toString().padLeft(2, '0')}';
}

/// Decodes the stored JSON list into [WeekEarning] objects. Returns an empty
/// list on any parse failure.
/// Set when the last decode failed; the raw blob was preserved under
/// [kEarningsCorruptBackupKey] for manual recovery instead of being
/// silently overwritten by the next persist.
const String kEarningsCorruptBackupKey = 'earnings_history_corrupt_backup';

List<WeekEarning> decodeEarnings(String? raw, {void Function(String raw)? onCorrupt}) {
  if (raw == null || raw.isEmpty) return [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return [];
    final result = <WeekEarning>[];
    var dropped = 0;
    for (final item in decoded) {
      final entry = item is Map
          ? WeekEarning.fromJson(Map<String, dynamic>.from(item))
          : null;
      if (entry != null) {
        result.add(entry);
      } else {
        dropped++;
      }
    }
    if (dropped > 0) {
      // The next save writes back only what decoded, so a week with an
      // unreadable date would vanish for good. Keep the whole original.
      loge('earnings decode dropped $dropped unreadable week(s)',
          name: 'earnings');
      onCorrupt?.call(raw);
    }
    return result;
  } catch (e, s) {
    // loge() honors the release logging policy: crash-file only in release
    // (never logcat), mirrored to developer.log in debug. A FormatException
    // from jsonDecode embeds raw JSON excerpts — financial data that must
    // never reach the system log.
    loge('earnings decode failed — quarantining raw blob',
        name: 'earnings', error: e, stack: s);
    onCorrupt?.call(raw);
    return [];
  }
}

/// Encodes [entries] to a JSON string, trimming to [kMaxEarningEntries]
/// (FIFO, dropping the oldest by [WeekEarning.weekStart]).
String encodeEarnings(List<WeekEarning> entries) {
  final sorted = [...entries]..sort((a, b) => a.weekStart.compareTo(b.weekStart));
  final trimmed = sorted.length > kMaxEarningEntries
      ? sorted.sublist(sorted.length - kMaxEarningEntries)
      : sorted;
  return jsonEncode(trimmed.map((e) => e.toJson()).toList());
}

/// Threshold of lifetime trips required to earn one free week of rental.
const int kFreeWeekTripThreshold = 2000;

/// Sum of personal [WeekEarning.driverTripCount] across all stored [weeks].
/// Exclusively personal trips — never uses carTripCount.
int calculateLifetimeTrips(Iterable<WeekEarning> weeks) {
  var total = 0;
  for (final w in weeks) {
    total += w.driverTripCount;
  }
  return total;
}

/// Total number of free car rental weeks earned over the lifetime ([lifetimeTrips ~/ 2000]).
int calculateFreeWeeksEarned(int lifetimeTrips) =>
    lifetimeTrips ~/ kFreeWeekTripThreshold;

/// Progress (in trips) toward the next free car rental week (from 0 to 1999).
int calculateCurrentFreeWeekProgress(int lifetimeTrips) =>
    lifetimeTrips % kFreeWeekTripThreshold;

