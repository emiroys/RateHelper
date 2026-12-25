import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:rate_helper/fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_colors.dart';
import 'app_spacing.dart';
import 'app_text_styles.dart';
import 'app_widgets.dart';
import 'earnings_models.dart';
import 'earnings_pdf_export.dart';
import 'earnings_store.dart';
import 'l10n.dart';
import 'log.dart';
import 'services/backup_service.dart';

const kDriverNameKey = 'driver_name';

const _cardColor = AppColors.card;
const _emerald = AppColors.emerald;
const _crimson = AppColors.crimson;
const _amber = AppColors.amber;
const _recordGold = AppColors.recordGold;
const _actionAccent = AppColors.actionAccent;
const _gold = _recordGold;
final _cardBorder = Border.all(color: AppColors.cardBorderColor, width: 1);
final _cardRadius = AppRadius.mdBorder;

/// Minimum tap area for controls used while driving.
const double _kMinTouchTarget = kMinTouchTarget;

/// Chart / summary granularity selectable from the segmented control.
enum _ViewMode { weekly, monthly, yearly }

/// Max number of weeks shown in the weekly trend chart. Fixed so the chart's
/// width/layout never grows as more history accumulates — older weeks stay
/// reachable via the history list below instead.
const int _trendWeekWindow = 8;

Future<void> showDriverModeDialog(
  BuildContext context,
  SharedPreferences prefs,
  VoidCallback onModeChanged,
) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      return AlertDialog(
        backgroundColor: AppColors.dialog,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          S.driverModeDialogTitle,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            fontSize: 18,
            fontWeight: FontWeight.w800,
            color: Colors.white,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              minTileHeight: 64,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              tileColor: activeDriverMode == DriverMode.solo
                  ? AppColors.selected
                  : Colors.transparent,
              leading: Icon(
                Icons.person_rounded,
                color: activeDriverMode == DriverMode.solo
                    ? _amber
                    : AppColors.mutedText,
              ),
              title: Text(
                S.driverModeSolo,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
              onTap: () async {
                activeDriverMode = DriverMode.solo;
                await prefs.setString(DriverMode.key, 'solo');
                await prefs.setBool(DriverMode.askedKey, true);
                if (!ctx.mounted) return;
                Navigator.of(ctx).pop();
                onModeChanged();
              },
            ),
            const SizedBox(height: 8),
            ListTile(
              minTileHeight: 64,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              tileColor: activeDriverMode == DriverMode.paired
                  ? AppColors.selected
                  : Colors.transparent,
              leading: Icon(
                Icons.people_rounded,
                color: activeDriverMode == DriverMode.paired
                    ? _amber
                    : AppColors.mutedText,
              ),
              title: Text(
                S.driverModePaired,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
              onTap: () async {
                activeDriverMode = DriverMode.paired;
                await prefs.setString(DriverMode.key, 'paired');
                await prefs.setBool(DriverMode.askedKey, true);
                if (!ctx.mounted) return;
                Navigator.of(ctx).pop();
                onModeChanged();
              },
            ),
            const SizedBox(height: 8),
            ListTile(
              minTileHeight: 64,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              tileColor: activeDriverMode == DriverMode.trio
                  ? AppColors.selected
                  : Colors.transparent,
              leading: Icon(
                Icons.groups_rounded,
                color: activeDriverMode == DriverMode.trio
                    ? _amber
                    : AppColors.mutedText,
              ),
              title: Text(
                S.driverModeTrio,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
              onTap: () async {
                activeDriverMode = DriverMode.trio;
                await prefs.setString(DriverMode.key, 'trio');
                await prefs.setBool(DriverMode.askedKey, true);
                if (!ctx.mounted) return;
                Navigator.of(ctx).pop();
                onModeChanged();
              },
            ),
          ],
        ),
      );
    },
  );
}

String _monthTitle(DateTime month) =>
    '${S.monthsFull[month.month]} ${month.year}';

String _weekRangeLabel(DateTime start, DateTime end) {
  final months = S.months;
  if (start.month == end.month) {
    return '${start.day}-${end.day} ${months[end.month]}';
  }
  return '${start.day} ${months[start.month]} - ${end.day} ${months[end.month]}';
}

const double _goodHourlyThreshold = 30.0;

Color _hourlyColor(double rate) =>
    rate >= _goodHourlyThreshold ? _emerald : (rate > 0 ? _amber : _crimson);

/// The accept-rate card's `hasGlow` recipe, applied to the two earnings heroes
/// (PLN/h and net profit) so those numbers carry the same visual weight as the
/// home-screen rate they already share a colour language with.
BoxDecoration _heroGlowDecoration(Color color) {
  return BoxDecoration(
    color: _cardColor,
    border: Border.all(color: color.withValues(alpha: 0.4), width: 1.2),
    borderRadius: _cardRadius,
    boxShadow: [
      BoxShadow(
        color: color.withValues(alpha: 0.2),
        blurRadius: 20,
        spreadRadius: 1,
      ),
    ],
  );
}

/// Localized text for an informational cross-check warning.
String _warningText(EarningsWarning w) {
  switch (w) {
    case EarningsWarning.hourlyRate:
      return S.warnHourlyRate;
  }
}

String _formatPolishCurrency(double value) {
  if (value <= 0) return '';
  final isRound = value == value.roundToDouble();
  final fixed = value.toStringAsFixed(isRound ? 0 : 2);
  final parts = fixed.split('.');
  final intPart = parts[0];
  final decPart = parts.length > 1 ? parts[1] : '';

  final sb = StringBuffer();
  for (int i = 0; i < intPart.length; i++) {
    if (i > 0 && (intPart.length - i) % 3 == 0) {
      sb.write(' ');
    }
    sb.write(intPart[i]);
  }
  if (decPart.isNotEmpty) {
    sb.write(',$decPart');
  }
  return sb.toString();
}

/// Integer digits the money formatter lets through: matches the 999 999 PLN
/// validator cap, so a typed 7th digit is refused at the keyboard instead of
/// failing validation with a generic error.
const int _kMaxMoneyIntegerDigits = 6;

class PolishCurrencyInputFormatter extends LengthLimitingTextInputFormatter {
  PolishCurrencyInputFormatter() : super(7);

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (newValue.text.isEmpty) {
      return newValue;
    }

    // A pasted amount can carry a grouping separator *and* a decimal mark
    // (`1.234,56`, `1,234.56`); the decimal mark is always the last of the
    // two. Normalizing '.' to ',' before locating it read that as `1,23`.
    // With a single separator this is the same position as before, so typing
    // behaves identically.
    final String text = newValue.text;
    final int lastDot = text.lastIndexOf('.');
    final int lastComma = text.lastIndexOf(',');
    final int sepIndex = lastDot > lastComma ? lastDot : lastComma;
    String intPart = sepIndex == -1 ? text : text.substring(0, sepIndex);
    String decPart = sepIndex == -1 ? '' : text.substring(sepIndex + 1);

    intPart = intPart.replaceAll(RegExp(r'\D'), '');
    decPart = decPart.replaceAll(RegExp(r'\D'), '');

    if (decPart.length > 2) {
      decPart = decPart.substring(0, 2);
    }
    if (intPart.length > _kMaxMoneyIntegerDigits) {
      intPart = intPart.substring(0, _kMaxMoneyIntegerDigits);
    }

    if (intPart.isEmpty && sepIndex != -1) {
      intPart = '0';
    }

    if (intPart.isEmpty && decPart.isEmpty && sepIndex == -1) {
      return const TextEditingValue(
        text: '',
        selection: TextSelection.collapsed(offset: 0),
      );
    }

    final sb = StringBuffer();
    for (int i = 0; i < intPart.length; i++) {
      if (i > 0 && (intPart.length - i) % 3 == 0) {
        sb.write(' ');
      }
      sb.write(intPart[i]);
    }

    String formatted = sb.toString();
    if (sepIndex != -1) {
      formatted += ',$decPart';
    }

    int nonSpacesBefore = 0;
    for (int i = 0; i < newValue.selection.end && i < newValue.text.length; i++) {
      if (newValue.text[i] != ' ') {
        nonSpacesBefore++;
      }
    }

    int newCursor = 0;
    int countedNonSpaces = 0;
    while (newCursor < formatted.length && countedNonSpaces < nonSpacesBefore) {
      if (formatted[newCursor] != ' ') {
        countedNonSpaces++;
      }
      newCursor++;
    }

    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: newCursor),
    );
  }
}

/// Parses a hand-typed money field in Polish notation — space thousands
/// separators and a comma decimal mark, the shape
/// [PolishCurrencyInputFormatter] produces. Returns null for anything that
/// isn't a number so callers can surface an error instead of doing nothing.
double? parsePlnAmount(String raw) {
  final t = raw
      .trim()
      .replaceAll(' ', '')
      .replaceAll('\u00A0', '')
      .replaceAll(',', '.');
  if (t.isEmpty) return null;
  return double.tryParse(t);
}

/// Shared-receipt split is only offered for a real pair or a small group.
const int kFuelSplitMinPeople = 2;
const int kFuelSplitMaxPeople = 6;

/// Driver's own share of a shared fuel receipt: [total] ÷ [people], rounded
/// half away from zero to the nearest grosz (2 decimal places).
///
/// Returns null when [total] is not a positive finite amount, [people] is
/// outside [kFuelSplitMinPeople]–[kFuelSplitMaxPeople], or the share rounds
/// to zero. Nothing here is persisted — the caller stores only the share it
/// decides to keep, on the existing [FuelReceipt.amountPaid].
double? fuelSplitShare(double total, int people) {
  if (people < kFuelSplitMinPeople || people > kFuelSplitMaxPeople) {
    return null;
  }
  if (!total.isFinite || total <= 0) return null;
  final fixed = total.toStringAsFixed(2);
  final dot = fixed.indexOf('.');
  final grosz = int.parse(fixed.substring(0, dot)) * 100 +
      int.parse(fixed.substring(dot + 1));
  if (grosz <= 0) return null;
  final shareGrosz = (grosz / people).round();
  if (shareGrosz <= 0) return null;
  return shareGrosz / 100.0;
}

/// The quick-fuel amount prompt, shared by the earnings screen's bottom-bar
/// action and the entry form's inline receipt list. Returns the amount in
/// PLN, or null when the driver cancelled.
///
/// The optional split helper divides a full shared receipt. The value
/// returned — and later stored as [FuelReceipt.amountPaid] — is only the
/// driver's own share.
Future<double?> showFuelAmountDialog(BuildContext context) {
  return showDialog<double>(
    context: context,
    builder: (_) => const _FuelAmountDialog(),
  );
}

/// Amount prompt with an optional local split calculator. The calculator is
/// UI-only: confirming writes the per-person share into the amount field,
/// which is the only number this dialog returns.
class _FuelAmountDialog extends StatefulWidget {
  const _FuelAmountDialog();

  @override
  State<_FuelAmountDialog> createState() => _FuelAmountDialogState();
}

class _FuelAmountDialogState extends State<_FuelAmountDialog> {
  final TextEditingController _ctrl = TextEditingController();
  bool _splitOn = false;
  int _people = kFuelSplitMinPeople;
  String? _errorText;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  double? get _typedTotal => parsePlnAmount(_ctrl.text);

  double? _shareFor(int people) {
    final total = _typedTotal;
    if (total == null) return null;
    return fuelSplitShare(total, people);
  }

  /// What Add commits. With the helper open this is the per-person share, so
  /// a full receipt total can never land in [FuelReceipt.amountPaid].
  double? _amountToCommit() {
    final total = _typedTotal;
    if (total == null || total <= 0) return null;
    if (!_splitOn) return total;
    return fuelSplitShare(total, _people);
  }

  void _submit() {
    final val = _amountToCommit();
    if (val != null && val > 0) {
      Navigator.of(context).pop(val);
      return;
    }
    setState(() => _errorText = S.enterValidAmount);
  }

  void _useShare() {
    final share = _shareFor(_people);
    if (share == null || share <= 0) {
      setState(() => _errorText = S.enterValidAmount);
      return;
    }
    final formatted = _formatPolishCurrency(share);
    _ctrl.value = TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
    setState(() {
      _splitOn = false;
      _errorText = null;
    });
  }

  void _setPeople(int next) {
    if (next < kFuelSplitMinPeople || next > kFuelSplitMaxPeople) return;
    setState(() => _people = next);
  }

  @override
  Widget build(BuildContext context) {
    final share = _splitOn ? _shareFor(_people) : null;
    return AlertDialog(
      backgroundColor: AppColors.elevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
      ),
      title: Text(
        S.quickAddFuelTitle,
        style: const TextStyle(
          fontFamily: AppFonts.dmSans,
          color: Colors.white,
          fontWeight: FontWeight.w700,
        ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _amountField()),
                const SizedBox(width: AppSpacing.sm),
                _splitToggle(),
              ],
            ),
            if (_splitOn) ...[
              const SizedBox(height: AppSpacing.md),
              _splitPanel(share),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(
            S.cancel,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              color: AppColors.mutedText,
            ),
          ),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: _actionAccent,
            foregroundColor: Colors.black,
            minimumSize: const Size(0, _kMinTouchTarget),
          ),
          onPressed: _submit,
          child: Text(
            S.add,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }

  Widget _amountField() {
    return TextField(
      controller: _ctrl,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [PolishCurrencyInputFormatter()],
      style: const TextStyle(
        fontFamily: AppFonts.dmSans,
        color: Colors.white,
        fontSize: 18,
      ),
      autofocus: true,
      decoration: InputDecoration(
        label: Text(
          S.amountPaidLabel,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: AppColors.mutedText,
          ),
        ),
        errorText: _errorText,
        errorStyle: const TextStyle(
          fontFamily: AppFonts.dmSans,
          color: AppColors.crimson,
        ),
        suffixText: 'PLN',
        suffixStyle: const TextStyle(
          fontFamily: AppFonts.dmSans,
          color: _actionAccent,
        ),
        enabledBorder: const UnderlineInputBorder(
          borderSide: BorderSide(color: Colors.white24),
        ),
        focusedBorder: const UnderlineInputBorder(
          borderSide: BorderSide(color: _actionAccent),
        ),
      ),
      onChanged: (_) {
        if (!_splitOn && _errorText == null) return;
        setState(() => _errorText = null);
      },
      onSubmitted: (_) => _submit(),
    );
  }

  Widget _splitToggle() {
    final on = _splitOn;
    final color = on ? _actionAccent : AppColors.mutedText;
    return Semantics(
      button: true,
      toggled: on,
      label: S.fuelSplitToggle,
      child: Material(
        color: on ? _actionAccent.withValues(alpha: 0.18) : Colors.transparent,
        borderRadius: AppRadius.smBorder,
        child: InkWell(
          onTap: () => setState(() => _splitOn = !_splitOn),
          borderRadius: AppRadius.smBorder,
          child: Container(
            constraints: const BoxConstraints(
              minWidth: _kMinTouchTarget,
              minHeight: _kMinTouchTarget,
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              borderRadius: AppRadius.smBorder,
              border: Border.all(color: on ? _actionAccent : Colors.white24),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.groups_rounded, size: 20, color: color),
                const SizedBox(height: 2),
                Text(
                  S.fuelSplitToggle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AppFonts.dmSans,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _splitPanel(double? share) {
    final canUse = share != null && share > 0;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: AppColors.inset,
        borderRadius: AppRadius.smBorder,
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            S.fuelSplitPeopleLabel,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.mutedText,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _peopleStep(
                icon: Icons.remove_rounded,
                enabled: _people > kFuelSplitMinPeople,
                onTap: () => _setPeople(_people - 1),
              ),
              const SizedBox(width: AppSpacing.sm),
              SizedBox(
                width: 40,
                child: Text(
                  '$_people',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: AppFonts.dmSans,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              _peopleStep(
                icon: Icons.add_rounded,
                enabled: _people < kFuelSplitMaxPeople,
                onTap: () => _setPeople(_people + 1),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            S.fuelSplitYourShare(canUse ? formatPln(share) : '—'),
            style: TextStyle(
              fontFamily: AppFonts.dmSans,
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: canUse ? _actionAccent : AppColors.mutedText,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          SizedBox(
            height: _kMinTouchTarget,
            child: OutlinedButton(
              onPressed: canUse ? _useShare : null,
              style: OutlinedButton.styleFrom(
                foregroundColor: _actionAccent,
                disabledForegroundColor: AppColors.disabledText,
                side: BorderSide(
                  color: canUse ? _actionAccent : Colors.white24,
                ),
                shape: const RoundedRectangleBorder(
                  borderRadius: AppRadius.smBorder,
                ),
              ),
              child: Text(
                S.fuelSplitUse,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _peopleStep({
    required IconData icon,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: Colors.white10,
        shape: BoxShape.circle,
      ),
      child: AppTapTarget(
        onTap: enabled ? onTap : null,
        child: Icon(
          icon,
          size: 22,
          color: enabled ? Colors.white : AppColors.disabledText,
        ),
      ),
    );
  }
}

class _DashedLinePainter extends CustomPainter {
  const _DashedLinePainter({required this.y, required this.color});

  final double y;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;

    const dashWidth = 5.0;
    const dashSpace = 4.0;
    double currentX = 0;

    while (currentX < size.width) {
      canvas.drawLine(
        Offset(currentX, y),
        Offset(math.min(currentX + dashWidth, size.width), y),
        paint,
      );
      currentX += dashWidth + dashSpace;
    }
  }

  @override
  bool shouldRepaint(covariant _DashedLinePainter oldDelegate) =>
      oldDelegate.y != y || oldDelegate.color != color;
}

class EarningsScreen extends StatefulWidget {
  const EarningsScreen({super.key, this.autoAddWeek = false});

  /// When true, the "add new week" form for the current week opens
  /// automatically after the first load.
  final bool autoAddWeek;

  @override
  State<EarningsScreen> createState() => _EarningsScreenState();
}

class _EarningsScreenState extends State<EarningsScreen> {
  SharedPreferences? _prefs;
  List<WeekEarning> _entries = [];

  /// Monthly / yearly rollups, memoized so [aggregateByMonth]/[aggregateByYear]
  /// (which walk up to 104 weeks) run once per data change instead of on every
  /// frame/rebuild. Recomputed only in [_setEntries].
  List<MonthSummary> _months = const [];
  List<YearSummary> _years = const [];

  bool _loading = true;

  /// True while a PDF report is being built and handed to the share sheet.
  bool _exporting = false;
  int _weekOffset = 0;
  String _driverName = '';

  _ViewMode _viewMode = _ViewMode.weekly;

  /// Chart / count-up identities that have already played their from-zero
  /// entrance. Those widgets are destroyed when [_viewMode] changes, so without
  /// this the bar cascade and the 0→value roll replay every time the driver
  /// returns to a view they already saw.
  final Set<String> _revealed = {};

  /// Whether [key] should play its entrance on this build. The key is recorded
  /// after the frame so a debug double-build still sees a first play.
  bool _takeReveal(String key) {
    if (_revealed.contains(key)) return false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealed.add(key);
    });
    return true;
  }

  /// First day of the month currently focused in the monthly view.
  DateTime? _selectedMonth;

  /// First day of the month selected in the weekly view history filter.
  DateTime? _historyFilterMonth;

  /// Year currently focused in the yearly view.
  int? _selectedYear;

  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _rowKeys = {};

  GlobalKey _keyForEntry(WeekEarning e) =>
      _rowKeys.putIfAbsent(e.id, () => GlobalKey());

  Future<SharedPreferences> _getPrefs() async {
    _prefs ??= await SharedPreferences.getInstance();
    return _prefs!;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  /// Selects [entry]'s week (highlighting its card + history row) and scrolls
  /// the matching history row into view. Used by both history taps and the
  /// trend chart bars.
  void _selectWeek(WeekEarning entry) {
    HapticFeedback.selectionClick();
    setState(() => _weekOffset = _offsetForEntry(entry));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _rowKeys[entry.id]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 400),
          curve: Curves.easeOut,
          alignment: 0.1,
        );
      }
    });
  }

  Future<void> _load() async {
    final prefs = await _getPrefs();
    await prefs.reload();
    await BackupService.recoverPendingRestoreIfNeeded(prefs: prefs);
    final entries = EarningsStore.decode(prefs)
      ..sort((a, b) => b.weekStart.compareTo(a.weekStart));
    _knownStoredRaw = prefs.getString(kEarningsHistoryKey);
    if (!mounted) return;
    if (entries.isNotEmpty) {
      final latest = entries.first.weekStart;
      _historyFilterMonth ??= DateTime(latest.year, latest.month, 1);
    }
    activeDriverMode = DriverMode.parse(prefs.getString(DriverMode.key));

    // --- Lifetime trip odometer migration & load ---
    // One-time backfill: seed the persisted counter from whatever history
    // currently exists. Weeks already evicted by FIFO before this update are
    // permanently uncounted — the same limitation as before, just frozen.
    if (prefs.getBool(kLifetimeTripsBackfilledKey) != true) {
      final backfill = calculateLifetimeTrips(entries);
      await prefs.setInt(kLifetimeTripsKey, backfill);
      await prefs.setBool(kLifetimeTripsBackfilledKey, true);
    }
    // Per-week bookkeeping arrived after the odometer: the weeks on screen
    // are already in the total, so seed the map with them as counted.
    if (!prefs.containsKey(kLifetimeTripsCountedKey)) {
      await prefs.setString(
        kLifetimeTripsCountedKey,
        encodeLifetimeCounted({
          for (final e in entries) lifetimeWeekKey(e.weekStart): e.driverTripCount,
        }),
      );
    }
    _cachedLifetimeTrips = prefs.getInt(kLifetimeTripsKey) ?? 0;

    setState(() {
      _setEntries(entries);
      _driverName = prefs.getString(kDriverNameKey) ?? '';
      _loading = false;
    });

    if (prefs.getBool(DriverMode.askedKey) != true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && prefs.getBool(DriverMode.askedKey) != true) {
          showDriverModeDialog(context, prefs, () {
            if (mounted) setState(() {});
          });
        }
      });
    }

    if (widget.autoAddWeek && !_autoAddTriggered) {
      _autoAddTriggered = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final start = weekStartForOffset(0);
        _openForm(
          existing: _entryForOffset(0),
          start: start,
          end: weekEndForStart(start),
        );
      });
    }
  }

  /// Guards against re-opening the auto-add form on every reload.
  bool _autoAddTriggered = false;

  int _cachedLifetimeTrips = 0;

  List<WeekEarning> _trend = const [];
  List<DateTime> _histMonths = const [];

  /// Replaces the entry list and refreshes the memoized monthly/yearly rollups.
  /// The only place [_entries] should be reassigned, so the caches never drift.
  /// Note: _cachedLifetimeTrips is NOT recomputed here — it is loaded from the
  /// persisted SharedPreferences odometer and updated only on new/edited saves.
  void _setEntries(List<WeekEarning> entries) {
    _entries = entries;
    final liveIds = {for (final e in entries) e.id};
    _rowKeys.removeWhere((id, _) => !liveIds.contains(id));
    _months = aggregateByMonth(entries);
    _years = aggregateByYear(entries);
    _trend = _computeTrendWeeks(entries);
    _histMonths = _computeHistoryMonths(entries);
  }

  /// Distinct calendar months present in [_entries], oldest → newest.
  List<DateTime> _computeHistoryMonths(List<WeekEarning> entries) {
    final seen = <String, DateTime>{};
    for (final e in entries) {
      final key = '${e.weekStart.year}-${e.weekStart.month}';
      seen.putIfAbsent(
        key,
        () => DateTime(e.weekStart.year, e.weekStart.month, 1),
      );
    }
    return seen.values.toList()..sort((a, b) => a.compareTo(b));
  }

  /// Resolves the active history month, defaulting to the latest record.
  DateTime? _activeHistoryMonth() {
    final months = _histMonths;
    if (months.isEmpty) return null;
    final selected = _historyFilterMonth;
    if (selected != null) {
      for (final m in months) {
        if (m.year == selected.year && m.month == selected.month) return m;
      }
    }
    return months.last;
  }

  /// Weekly records for the active history month filter.
  List<WeekEarning> _filteredHistoryEntries() {
    final month = _activeHistoryMonth();
    if (month == null) return [];
    return _entries
        .where(
          (e) =>
              e.weekStart.year == month.year &&
              e.weekStart.month == month.month,
        )
        .toList();
  }

  /// The history as this screen last read or wrote it, to tell whether
  /// another writer changed it since.
  String? _knownStoredRaw;

  Future<void> _persist() async {
    final prefs = await _getPrefs();
    await prefs.reload();
    final storedRaw = prefs.getString(kEarningsHistoryKey);
    // Also when the history was empty at load: the Fuel screen may have
    // created the first week since (decodeEarnings(null) is just []).
    if (storedRaw != _knownStoredRaw) {
      final merged = EarningsStore.mergeExternalReceipts(
        current: _entries,
        known: decodeEarnings(_knownStoredRaw),
        stored: decodeEarnings(storedRaw),
      )..sort((a, b) => b.weekStart.compareTo(a.weekStart));
      if (mounted) {
        setState(() => _setEntries(merged));
      } else {
        _entries = merged;
      }
    }
    final encoded = encodeEarnings(_entries);
    await prefs.setString(kEarningsHistoryKey, encoded);
    _knownStoredRaw = encoded;
  }

  /// Moves the persisted lifetime odometer by what saving [week] changed
  /// relative to what was already counted for that week. Edits can lower it;
  /// deleting a week does not, so re-adding it later is not counted twice.
  Future<void> _recordWeekTrips(WeekEarning week) async {
    final prefs = await _getPrefs();
    final counted = decodeLifetimeCounted(
      prefs.getString(kLifetimeTripsCountedKey),
    );
    final delta = lifetimeTripsDelta(
      counted,
      week.weekStart,
      week.driverTripCount,
    );
    await prefs.setString(
      kLifetimeTripsCountedKey,
      encodeLifetimeCounted(counted),
    );
    if (delta == 0) return;
    final current = prefs.getInt(kLifetimeTripsKey) ?? 0;
    final next = math.max(0, current + delta);
    await prefs.setInt(kLifetimeTripsKey, next);
    if (mounted) {
      setState(() => _cachedLifetimeTrips = next);
    }
  }

  Future<void> _resetLifetimeTrips() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.elevated,
        title: Text(
          S.resetLifetimeTripsTitle,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: Colors.white,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          S.resetLifetimeTripsConfirm,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: AppColors.mutedText,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(
              S.cancel,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                color: AppColors.mutedText,
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              S.resetLifetimeTrips,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                color: _crimson,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      final prefs = await _getPrefs();
      await prefs.setInt(kLifetimeTripsKey, 0);
      if (mounted) {
        setState(() => _cachedLifetimeTrips = 0);
      }
    }
  }

  Future<void> _editLifetimeTrips() async {
    final newCount = await showDialog<int>(
      context: context,
      builder: (context) => DialogTextControllerScope(
        initialText: _cachedLifetimeTrips.toString(),
        builder: (context, controller) => AlertDialog(
          backgroundColor: AppColors.elevated,
          title: Text(
            S.editLifetimeTripsTitle,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              color: Colors.white,
              fontWeight: FontWeight.bold,
            ),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  S.editLifetimeTripsDesc,
                  style: const TextStyle(
                    fontFamily: AppFonts.dmSans,
                    color: AppColors.mutedText,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  style: const TextStyle(
                    fontFamily: AppFonts.dmSans,
                    color: Colors.white,
                  ),
                  decoration: InputDecoration(
                    labelText: S.editLifetimeTripsLabel,
                    labelStyle: const TextStyle(
                      fontFamily: AppFonts.dmSans,
                      color: AppColors.mutedText,
                    ),
                    enabledBorder: const OutlineInputBorder(
                      borderSide: BorderSide(color: AppColors.disabledText),
                    ),
                    focusedBorder: const OutlineInputBorder(
                      borderSide: BorderSide(color: _gold),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(
                S.cancel,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  color: AppColors.mutedText,
                ),
              ),
            ),
            TextButton(
              onPressed: () {
                final parsed = int.tryParse(controller.text.trim());
                if (parsed != null && parsed >= 0) {
                  Navigator.pop(context, parsed);
                } else {
                  Navigator.pop(context);
                }
              },
              child: Text(
                S.save,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  color: _gold,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (newCount != null) {
      final prefs = await _getPrefs();
      await prefs.setInt(kLifetimeTripsKey, newCount);
      if (mounted) {
        setState(() => _cachedLifetimeTrips = newCount);
      }
    }
  }

  WeekEarning? _entryForOffset(int offset) {
    final start = weekStartForOffset(offset);
    for (final e in _entries) {
      if (isSameDate(e.weekStart, start)) return e;
    }
    return null;
  }

  int _offsetForEntry(WeekEarning entry) {
    final currentMonday = weekStartForOffset(0);
    final diff = entry.weekStart.difference(currentMonday).inDays;
    return (diff / 7).round();
  }

  /// Up to the last [_trendWeekWindow] recorded weeks, ordered oldest → newest
  /// for the chart. [_entries] is kept newest-first, so reverse it to
  /// chronological order first, then keep only the trailing (most recent)
  /// slice — this caps the chart to a fixed window so it never grows wider as
  /// more weeks accumulate, mirroring the 12-item cap on the monthly/yearly
  /// charts.
  List<WeekEarning> _computeTrendWeeks(List<WeekEarning> entries) {
    final weeks = entries.reversed.toList();
    return weeks.length > _trendWeekWindow
        ? weeks.sublist(weeks.length - _trendWeekWindow)
        : weeks;
  }

  Future<void> _openForm({
    WeekEarning? existing,
    required DateTime start,
    required DateTime end,
  }) async {
    final result = await Navigator.of(context).push<WeekEarning>(
      MaterialPageRoute<WeekEarning>(
        builder: (_) => _EarningsFormScreen(
          existing: existing,
          weekStart: start,
          weekEnd: end,
        ),
      ),
    );
    if (result == null) return;
    setState(() {
      final next = [..._entries]
        ..removeWhere(
          (e) => e.id == result.id || isSameDate(e.weekStart, result.weekStart),
        )
        ..add(result)
        ..sort((a, b) => b.weekStart.compareTo(a.weekStart));
      _setEntries(next);
    });
    await _persist();
    await _recordWeekTrips(result);
  }

  Future<void> _deleteEntry(WeekEarning entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          S.delete,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: Colors.white,
            fontWeight: FontWeight.w900,
          ),
        ),
        content: Text(
          S.deleteWeekConfirm,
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
              S.delete,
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
    if (confirmed != true) return;
    setState(() {
      _setEntries([..._entries]..removeWhere((e) => e.id == entry.id));
    });
    await _persist();
  }

  bool _fuelDialogActive = false;

  Future<void> _quickAddFuel() async {
    if (_fuelDialogActive) return;
    _fuelDialogActive = true;
    double? added;
    try {
      added = await showFuelAmountDialog(context);
    } finally {
      _fuelDialogActive = false;
    }

    if (added == null || added <= 0 || !mounted) return;

    final currentMonday = weekStartForOffset(0);
    final currentSunday = weekEndForStart(currentMonday);

    WeekEarning? currentEntry;
    for (final e in _entries) {
      if (isSameDate(e.weekStart, currentMonday)) {
        currentEntry = e;
        break;
      }
    }

    final newReceipt = FuelReceipt(
      timestamp: DateTime.now(),
      amountPaid: added,
    );

    WeekEarning nextEntry;
    if (currentEntry != null) {
      nextEntry = currentEntry.copyWith(
        fuelReceipts: capFuelReceipts([
          ...currentEntry.fuelReceipts,
          newReceipt,
        ]),
      );
    } else {
      nextEntry = WeekEarning(
        id: '${currentMonday.millisecondsSinceEpoch}_${currentSunday.millisecondsSinceEpoch}',
        weekStart: currentMonday,
        weekEnd: currentSunday,
        driverMode: activeDriverMode,
        netIncome: 0,
        cashReceived: 0,
        onlineHours: 0,
        driverTripCount: 0,
        hasRentalDiscount: true,
        fuelReceipts: [newReceipt],
      );
    }

    setState(() {
      final nextList = [..._entries]
        ..removeWhere(
          (e) =>
              e.id == nextEntry.id ||
              isSameDate(e.weekStart, nextEntry.weekStart),
        )
        ..add(nextEntry)
        ..sort((a, b) => b.weekStart.compareTo(a.weekStart));
      _setEntries(nextList);
    });
    await _persist();

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: AppColors.track,
        behavior: SnackBarBehavior.floating,
        content: Text(
          S.fuelAddedConfirmation(
            formatPln(added),
            nextEntry.fuelReceipts.length,
          ),
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: Colors.white,
          ),
        ),
      ),
    );
  }

  Future<void> _deleteReceiptFromEntry(
    WeekEarning entry,
    String receiptId,
  ) async {
    FuelReceipt? deletedReceipt;
    for (final r in entry.fuelReceipts) {
      if (r.id == receiptId) {
        deletedReceipt = r;
        break;
      }
    }
    final nextReceipts = entry.fuelReceipts
        .where((r) => r.id != receiptId)
        .toList();
    final nextEntry = entry.copyWith(fuelReceipts: nextReceipts);
    setState(() {
      final nextList = [..._entries]
        ..removeWhere(
          (e) =>
              e.id == nextEntry.id ||
              isSameDate(e.weekStart, nextEntry.weekStart),
        )
        ..add(nextEntry)
        ..sort((a, b) => b.weekStart.compareTo(a.weekStart));
      _setEntries(nextList);
    });
    await _persist();

    if (!mounted || deletedReceipt == null) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: AppColors.elevated,
        behavior: SnackBarBehavior.floating,
        content: Text(
          '${formatPln(deletedReceipt.amountPaid)} PLN ${S.receiptDeleted}',
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: Colors.white,
          ),
        ),
        duration: const Duration(seconds: 4),
        action: SnackBarAction(
          label: S.undo,
          textColor: _gold,
          onPressed: () async {
            // The SnackBar outlives the screen by up to four seconds.
            if (!mounted) return;
            final receipt = deletedReceipt!;
            // Put back only the receipt, into the week as it is *now*:
            // restoring the old snapshot of the whole week undid any edit
            // made to it while the SnackBar was up.
            final index = _entries.indexWhere(
              (e) =>
                  e.id == entry.id || isSameDate(e.weekStart, entry.weekStart),
            );
            final base = index >= 0 ? _entries[index] : nextEntry;
            if (base.fuelReceipts.any((r) => r.id == receipt.id)) return;
            final restored = base.copyWith(
              fuelReceipts: capFuelReceipts([...base.fuelReceipts, receipt]
                ..sort((a, b) => a.timestamp.compareTo(b.timestamp))),
            );
            final restoredList = [..._entries]
              ..removeWhere(
                (e) =>
                    e.id == restored.id ||
                    isSameDate(e.weekStart, restored.weekStart),
              )
              ..add(restored)
              ..sort((a, b) => b.weekStart.compareTo(a.weekStart));
            setState(() => _setEntries(restoredList));
            await _persist();
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _quickAddFuel,
        backgroundColor: _actionAccent,
        foregroundColor: Colors.black,
        icon: const Icon(Icons.local_gas_station_rounded),
        label: Text(
          S.quickAddFuel,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
      appBar: AppBar(
        backgroundColor: Colors.black,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          S.earningsTitle,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: Colors.white,
            letterSpacing: 0.3,
          ),
        ),
        actions: [
          IconButton(
            tooltip: S.exportPdf,
            icon: _exporting
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.4,
                      color: _emerald,
                    ),
                  )
                : const Icon(Icons.picture_as_pdf_rounded),
            onPressed: _entries.isEmpty || _exporting ? null : _exportPdf,
          ),
        ],
      ),
      body: Stack(
        children: [
          if (_loading)
            const Center(child: CircularProgressIndicator(color: _emerald))
          else
            SafeArea(
              top: false,
              child: CustomScrollView(
                controller: _scrollController,
                slivers: _buildSlivers(),
              ),
            ),
          // Building and sharing the PDF can take a couple of seconds (font
          // loading + rasterisation); block input and show progress so the
          // screen never looks frozen.
          if (_exporting)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: 0.7),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(color: _emerald),
                      const SizedBox(height: 18),
                      Text(
                        S.exportPdfInProgress,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontFamily: AppFonts.dmSans,
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Shows the "Ad Soyad" text-field dialog, saves the entered name to
  /// SharedPreferences, and returns it. Returns null if the user dismisses
  /// the dialog without saving (dismissed prompts never block PDF export —
  /// callers proceed with an empty name, which the PDF header renders as a
  /// generic placeholder).
  Future<String?> _editDriverName() async {
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => DialogTextControllerScope(
        initialText: _driverName,
        builder: (ctx, controller) => AlertDialog(
          backgroundColor: _cardColor,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            S.driverNamePrompt,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              color: Colors.white,
              fontWeight: FontWeight.w800,
              fontSize: 15,
            ),
          ),
          content: TextField(
            controller: controller,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              color: Colors.white,
              fontSize: 16,
            ),
            decoration: InputDecoration(
              labelText: S.driverNameLabel,
              labelStyle: const TextStyle(
                fontFamily: AppFonts.dmSans,
                color: AppColors.mutedText,
              ),
              enabledBorder: const UnderlineInputBorder(
                borderSide: BorderSide(color: AppColors.strongBorder),
              ),
              focusedBorder: const UnderlineInputBorder(
                borderSide: BorderSide(color: _emerald, width: 1.5),
              ),
            ),
            onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
              child: Text(
                S.driverNameContinue,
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
    if (result == null) return null;

    final prefs = await _getPrefs();
    await prefs.setString(kDriverNameKey, result);
    if (mounted) setState(() => _driverName = result);
    return result;
  }

  /// Prompts for a range (Bu Ay / Bu Yıl / Tüm Zamanlar), then builds and
  /// shares a plain PDF earnings report for the weeks in that range.
  Future<void> _exportPdf() async {
    final choice = await showModalBottomSheet<_ExportRange>(
      context: context,
      backgroundColor: AppColors.sheet,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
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
            const SizedBox(height: 18),
            Text(
              S.exportPdfRangeTitle,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                fontSize: 12,
                fontWeight: FontWeight.w800,
                letterSpacing: 2,
                color: AppColors.labelText,
              ),
            ),
            const SizedBox(height: 14),
            _RangeOption(
              label: S.rangeThisMonth,
              onTap: () => Navigator.of(ctx).pop(_ExportRange.thisMonth),
            ),
            const SizedBox(height: 10),
            _RangeOption(
              label: S.rangeSpecificMonth,
              onTap: () => Navigator.of(ctx).pop(_ExportRange.specificMonth),
            ),
            const SizedBox(height: 10),
            _RangeOption(
              label: S.rangeThisYear,
              onTap: () => Navigator.of(ctx).pop(_ExportRange.thisYear),
            ),
            const SizedBox(height: 10),
            _RangeOption(
              label: S.rangeAllTime,
              onTap: () => Navigator.of(ctx).pop(_ExportRange.allTime),
            ),
          ],
        ),
      ),
    );

    if (choice == null || !mounted) return;

    final now = DateTime.now();
    final List<WeekEarning> weeks;
    final String rangeLabel;
    switch (choice) {
      case _ExportRange.thisMonth:
        // Reuse aggregateByMonth's bucketing (via weeksForMonth) so "Bu Ay"
        // stays perfectly in sync with the monthly view and the week-belongs-
        // to-its-weekStart-month rule — no separate ad-hoc filter to drift.
        weeks = EarningsPdfExport.weeksForMonth(
          _entries,
          DateTime(now.year, now.month, 1),
        );
        rangeLabel = S.rangeThisMonth;
      case _ExportRange.specificMonth:
        final picked = await _pickExportMonth();
        if (picked == null || !mounted) return;
        weeks = EarningsPdfExport.weeksForMonth(_entries, picked);
        rangeLabel = _monthTitle(picked);
      case _ExportRange.thisYear:
        weeks = _entries.where((e) => e.weekStart.year == now.year).toList();
        rangeLabel = S.rangeThisYear;
      case _ExportRange.allTime:
        weeks = [..._entries];
        rangeLabel = S.rangeAllTime;
    }

    if (weeks.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.exportNoData), backgroundColor: _cardColor),
      );
      return;
    }

    var driverName = _driverName;
    if (driverName.trim().isEmpty) {
      driverName = await _editDriverName() ?? '';
      if (!mounted) return;
    }

    setState(() => _exporting = true);
    try {
      await EarningsPdfExport.generateAndShare(
        weeks,
        rangeLabel: rangeLabel,
        driverName: driverName,
      );
    } catch (e, s) {
      loge('pdf export failed', name: 'earnings', error: e, stack: s);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(S.exportFailed), backgroundColor: _cardColor),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// Bottom sheet listing every month that actually has recorded weeks (from the
  /// memoized [_months] rollup), newest first, e.g. "Haziran 2026". Returns the
  /// first-of-month [DateTime] the user picks, or null if dismissed.
  Future<DateTime?> _pickExportMonth() {
    final monthsNewestFirst = _months.reversed.toList();
    return showModalBottomSheet<DateTime>(
      context: context,
      backgroundColor: AppColors.sheet,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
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
              const SizedBox(height: 18),
              Text(
                S.exportPickMonthTitle,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 2,
                  color: AppColors.labelText,
                ),
              ),
              const SizedBox(height: 14),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final m in monthsNewestFirst) ...[
                        _RangeOption(
                          label: _monthTitle(m.month),
                          onTap: () => Navigator.of(ctx).pop(m.month),
                        ),
                        const SizedBox(height: 10),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildSlivers() {
    final slivers = <Widget>[
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: _DriverNameRow(
                  name: _driverName,
                  onTap: _editDriverName,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () async {
                    final prefs = await _getPrefs();
                    if (!mounted) return;
                    await showDriverModeDialog(context, prefs, () {
                      if (mounted) setState(() {});
                    });
                  },
                  child: SizedBox(
                    height: _kMinTouchTarget,
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.elevated,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: AppColors.disabledText),
                        ),
                        child: Text(
                          S.driverModeLabel(activeDriverMode),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontFamily: AppFonts.dmSans,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppColors.mutedText,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: _FreeWeekProgressCard(
            lifetimeTrips: _cachedLifetimeTrips,
            onReset: _resetLifetimeTrips,
            onEdit: _editLifetimeTrips,
          ),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: _ViewToggle(
            mode: _viewMode,
            onChanged: (m) => setState(() => _viewMode = m),
          ),
        ),
      ),
    ];

    switch (_viewMode) {
      case _ViewMode.weekly:
        slivers.addAll(_weeklySlivers());
      case _ViewMode.monthly:
        slivers.addAll(_monthlySlivers());
      case _ViewMode.yearly:
        slivers.addAll(_yearlySlivers());
    }
    return slivers;
  }

  /// Best-week records card, shown in the monthly view below the chart. Receives
  /// only the currently selected month's weeks so it re-filters with selection.
  Widget _recordsSliver(List<WeekEarning> weeks) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: _RecordsCard(weeks: weeks),
    ),
  );

  List<Widget> _weeklySlivers() {
    final start = weekStartForOffset(_weekOffset);
    final end = weekEndForStart(start);
    final entry = _entryForOffset(_weekOffset);
    final canGoForward = _weekOffset < 0;
    final filteredHistory = _filteredHistoryEntries();
    final activeHistoryMonth = _activeHistoryMonth();
    final trend = _trend;

    return [
      if (trend.length >= 2)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: _TrendChart(
              weeks: trend,
              selectedStart: start,
              animateEntrance: _takeReveal('chart_weekly'),
              onBarTap: _selectWeek,
            ),
          ),
        )
      // A single recorded week cannot form a trend line. Say so explicitly
      // instead of silently leaving a gap where the chart will appear.
      else if (_entries.isNotEmpty)
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: _TrendPlaceholder(),
          ),
        ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: _WeekSelector(
            label: _weekRangeLabel(start, end),
            canGoForward: canGoForward,
            onPrev: () => setState(() => _weekOffset -= 1),
            onNext: canGoForward
                ? () => setState(() => _weekOffset += 1)
                : null,
          ),
        ),
      ),
      if (entry != null) ...[
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
            child: _HeroCard(
              entry: entry,
              animateEntrance: _takeReveal('count_weekly'),
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: _BreakdownCard(
              entry: entry,
              onDeleteReceipt: (receiptId) =>
                  _deleteReceiptFromEntry(entry, receiptId),
              // Break-even uses THIS week's own fuel + rental, never a
              // historical average — consistent with the live entry-form
              // preview and every other fuel figure in the app.
              breakEven: calculateBreakEven(
                fixedCosts: entry.fuelAfterDiscount + entry.rentalFee,
              ),
            ),
          ),
        ),
        if (entry.warnings.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: _WarningList(warnings: entry.warnings),
            ),
          ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: Row(
              children: [
                Expanded(
                  child: _ActionButton(
                    label: S.edit,
                    icon: Icons.edit_rounded,
                    filled: false,
                    onTap: () =>
                        _openForm(existing: entry, start: start, end: end),
                  ),
                ),
                const SizedBox(width: 12),
                _IconOnlyButton(
                  icon: Icons.delete_outline_rounded,
                  color: _crimson,
                  onTap: () => _deleteEntry(entry),
                ),
              ],
            ),
          ),
        ),
      ] else
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
            child: _EmptyWeekCard(
              onAdd: () => _openForm(start: start, end: end),
            ),
          ),
        ),
      // With no saved weeks at all the empty week card above already tells the
      // whole story — an extra "HISTORY / no data" block would just repeat it.
      if (_entries.isNotEmpty) ...[
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
            child: Text(
              S.history,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                fontSize: 12,
                fontWeight: FontWeight.w800,
                letterSpacing: 2,
                color: AppColors.labelText,
              ),
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: _HistoryMonthSelector(
              months: _histMonths,
              selected: activeHistoryMonth!,
              onSelected: (m) {
                HapticFeedback.selectionClick();
                setState(() => _historyFilterMonth = m);
              },
            ),
          ),
        ),
        if (filteredHistory.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
              child: _EmptyPanel(
                icon: Icons.calendar_month_rounded,
                title: S.history,
                description: S.bestWeekEmpty,
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
            sliver: SliverList.builder(
              itemCount: filteredHistory.length,
              itemBuilder: (context, i) {
                final e = filteredHistory[i];
                return RepaintBoundary(
                  key: _keyForEntry(e),
                  child: _HistoryRow(
                    entry: e,
                    rangeLabel: _weekRangeLabel(e.weekStart, e.weekEnd),
                    selected: isSameDate(e.weekStart, start),
                    onTap: () => _selectWeek(e),
                  ),
                );
              },
            ),
          ),
      ],
    ];
  }

  List<Widget> _monthlySlivers() {
    final all = _months;
    if (all.isEmpty) return [_emptyStateSliver()];

    final recent = all.length > 12 ? all.sublist(all.length - 12) : all;
    // Search the full history, not just the charted window: the yearly view
    // drills down into any month of that year, and a month older than the
    // last 12 would otherwise silently fall back to the newest one.
    var selected = recent.last;
    if (_selectedMonth != null) {
      for (final m in all) {
        if (m.month.year == _selectedMonth!.year &&
            m.month.month == _selectedMonth!.month) {
          selected = m;
          break;
        }
      }
    }

    final maxRate = recent.fold<double>(
      0,
      (m, s) => math.max(m, s.avgHourlyRate),
    );

    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
          child: _SummaryCard(
            title: _monthTitle(selected.month),
            totalNetProfit: selected.totalNetProfit,
            avgHourlyRate: selected.avgHourlyRate,
            totalOnlineHours: selected.totalOnlineHours,
            weekCount: selected.weekCount,
            animateEntrance: _takeReveal('count_monthly'),
          ),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: _AggregateChart(
            title: S.monthlyTrendTitle,
            animateEntrance: _takeReveal('chart_monthly'),
            bars: [
              for (final m in recent)
                _BarDatum(
                  value: m.avgHourlyRate,
                  heightFactor: maxRate > 0
                      ? (m.avgHourlyRate / maxRate).clamp(0.0, 1.0)
                      : 0,
                  label: S.months[m.month.month],
                  selected:
                      m.month.year == selected.month.year &&
                      m.month.month == selected.month.month,
                  onTap: () => setState(() => _selectedMonth = m.month),
                ),
            ],
          ),
        ),
      ),
      _recordsSliver(selected.weeks),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
          child: Text(
            _monthTitle(selected.month).toUpperCase(),
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              fontSize: 12,
              fontWeight: FontWeight.w800,
              letterSpacing: 2,
              color: AppColors.labelText,
            ),
          ),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
        sliver: SliverList.builder(
          itemCount: selected.weeks.length,
          itemBuilder: (context, i) {
            final e = selected.weeks[selected.weeks.length - 1 - i];
            return _HistoryRow(
              entry: e,
              rangeLabel: _weekRangeLabel(e.weekStart, e.weekEnd),
              selected: false,
              onTap: () => _jumpToWeek(e),
            );
          },
        ),
      ),
    ];
  }

  List<Widget> _yearlySlivers() {
    final years = _years;
    if (years.isEmpty) return [_emptyStateSliver()];

    var selected = years.last;
    if (_selectedYear != null) {
      for (final y in years) {
        if (y.year == _selectedYear) {
          selected = y;
          break;
        }
      }
    }

    final maxRate = years.fold<double>(
      0,
      (m, s) => math.max(m, s.avgHourlyRate),
    );

    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
          child: _SummaryCard(
            title: '${selected.year}',
            totalNetProfit: selected.totalNetProfit,
            avgHourlyRate: selected.avgHourlyRate,
            totalOnlineHours: selected.totalOnlineHours,
            weekCount: selected.weekCount,
            animateEntrance: _takeReveal('count_yearly'),
          ),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: _AggregateChart(
            title: S.yearlyTrendTitle,
            animateEntrance: _takeReveal('chart_yearly'),
            bars: [
              for (final y in years)
                _BarDatum(
                  value: y.avgHourlyRate,
                  heightFactor: maxRate > 0
                      ? (y.avgHourlyRate / maxRate).clamp(0.0, 1.0)
                      : 0,
                  label: '${y.year}',
                  selected: y.year == selected.year,
                  onTap: () => setState(() => _selectedYear = y.year),
                ),
            ],
          ),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
        sliver: SliverList.builder(
          itemCount: selected.months.length,
          itemBuilder: (context, i) {
            final m = selected.months[selected.months.length - 1 - i];
            return _MonthRow(
              summary: m,
              onTap: () => setState(() {
                _viewMode = _ViewMode.monthly;
                _selectedMonth = m.month;
              }),
            );
          },
        ),
      ),
    ];
  }

  /// Switches to the weekly view focused on [entry]'s week.
  void _jumpToWeek(WeekEarning entry) {
    setState(() => _viewMode = _ViewMode.weekly);
    _selectWeek(entry);
  }

  Widget _emptyStateSliver() => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
      child: _EmptyWeekCard(
        onAdd: () {
          final start = weekStartForOffset(0);
          _openForm(start: start, end: weekEndForStart(start));
        },
      ),
    ),
  );
}

class _HistoryMonthSelector extends StatelessWidget {
  const _HistoryMonthSelector({
    required this.months,
    required this.selected,
    required this.onSelected,
  });

  final List<DateTime> months;
  final DateTime selected;
  final ValueChanged<DateTime> onSelected;

  @override
  Widget build(BuildContext context) {
    final showYear = months.map((m) => m.year).toSet().length > 1;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < months.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            _HistoryMonthChip(
              label: _label(months[i], showYear),
              selected:
                  months[i].year == selected.year &&
                  months[i].month == selected.month,
              onTap: () => onSelected(months[i]),
            ),
          ],
        ],
      ),
    );
  }

  String _label(DateTime month, bool showYear) {
    final name = S.months[month.month];
    return showYear ? '$name ${month.year}' : name;
  }
}

class _HistoryMonthChip extends StatelessWidget {
  const _HistoryMonthChip({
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
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        constraints: const BoxConstraints(minHeight: _kMinTouchTarget),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? _emerald.withValues(alpha: 0.12)
              : const Color(0x0AFFFFFF),
          border: Border.all(
            color: selected
                ? _emerald.withValues(alpha: 0.45)
                : AppColors.cardBorderColor,
            width: selected ? 1.5 : 1,
          ),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: AppFonts.dmSans,
            fontSize: 13,
            fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
            color: selected ? Colors.white : AppColors.labelText,
          ),
        ),
      ),
    );
  }
}

/// Small tappable row showing the driver's name for the PDF header, editable
/// anytime. Shows the localized default placeholder when no name is saved
/// yet, so it always reads as an inviting "set your name" affordance.
class _DriverNameRow extends StatelessWidget {
  const _DriverNameRow({required this.name, required this.onTap});

  final String name;
  final Future<void> Function() onTap;

  @override
  Widget build(BuildContext context) {
    final display = name.trim().isEmpty ? S.driverNameDefault : name.trim();
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        height: _kMinTouchTarget,
        child: Row(
          children: [
            Flexible(
              child: Text(
                '${S.driverNameLabel}: ',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.mutedText,
                ),
              ),
            ),
            Flexible(
              child: Text(
                display,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: AppColors.mutedText,
                ),
              ),
            ),
            const SizedBox(width: 6),
            const Icon(
              Icons.edit_rounded,
              size: 14,
              color: AppColors.mutedText,
            ),
          ],
        ),
      ),
    );
  }
}

class _WeekSelector extends StatelessWidget {
  const _WeekSelector({
    required this.label,
    required this.canGoForward,
    required this.onPrev,
    required this.onNext,
  });

  final String label;
  final bool canGoForward;
  final VoidCallback onPrev;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      decoration: BoxDecoration(
        color: _cardColor,
        border: _cardBorder,
        borderRadius: _cardRadius,
      ),
      child: Row(
        children: [
          _arrow(Icons.chevron_left_rounded, true, () {
            HapticFeedback.selectionClick();
            onPrev();
          }),
          Expanded(
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: Colors.white,
                letterSpacing: 0.3,
              ),
            ),
          ),
          _arrow(Icons.chevron_right_rounded, canGoForward, () {
            HapticFeedback.selectionClick();
            onNext?.call();
          }),
        ],
      ),
    );
  }

  Widget _arrow(IconData icon, bool enabled, VoidCallback onTap) {
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          color: const Color(0x0AFFFFFF),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(
          icon,
          size: 30,
          color: enabled ? Colors.white : const Color(0x26FFFFFF),
        ),
      ),
    );
  }
}

/// Animated count-up for hero numbers. On value change it lerps from the
/// previously shown value to the new one over 400ms, formatting each frame
/// with the app's PLN formatter — the single highest-impact "alive" touch.
class _CountUp extends StatelessWidget {
  const _CountUp({
    required this.value,
    required this.style,
    this.animateEntrance = true,
  });

  final double value;
  final TextStyle style;

  /// False when this identity has already played its from-zero roll, so a
  /// freshly recreated State (view-mode switch) does not look like a reload.
  final bool animateEntrance;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: animateEntrance ? 0 : value, end: value),
      duration: const Duration(milliseconds: 400),
      curve: Curves.easeOutCubic,
      builder: (context, v, _) => Text(formatPln(v), style: style),
    );
  }
}

class _HeroCard extends StatelessWidget {
  const _HeroCard({required this.entry, required this.animateEntrance});

  final WeekEarning entry;
  final bool animateEntrance;

  @override
  Widget build(BuildContext context) {
    final color = _hourlyColor(entry.hourlyRate);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 20),
      decoration: _heroGlowDecoration(color),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            S.hourlyRate,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 2,
              color: AppColors.labelText,
            ),
          ),
          const SizedBox(height: 10),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                _CountUp(
                  value: entry.hourlyRate,
                  animateEntrance: animateEntrance,
                  style: TextStyle(
                    fontFamily: AppFonts.dmSans,
                    fontSize: 56,
                    fontWeight: FontWeight.w900,
                    color: color,
                    height: 1,
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    S.perHour,
                    style: TextStyle(
                      fontFamily: AppFonts.dmSans,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: color.withValues(alpha: 0.7),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _WarningList extends StatelessWidget {
  const _WarningList({required this.warnings});

  final List<EarningsWarning> warnings;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final w in warnings)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _WarningChip(text: _warningText(w)),
          ),
      ],
    );
  }
}

class _WarningChip extends StatelessWidget {
  const _WarningChip({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    // Single-line pill; the full message expands in a tap-triggered tooltip so
    // long warnings never wrap or dominate the layout.
    return Tooltip(
      message: text,
      triggerMode: TooltipTriggerMode.tap,
      showDuration: const Duration(seconds: 5),
      preferBelow: false,
      margin: const EdgeInsets.symmetric(horizontal: 20),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      textStyle: const TextStyle(
        fontFamily: AppFonts.dmSans,
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        color: Colors.white,
        height: 1.35,
      ),
      decoration: BoxDecoration(
        color: _cardColor,
        border: Border.all(color: _amber.withValues(alpha: 0.4), width: 1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: _amber.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, size: 16, color: _amber),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: _amber,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TrendChart extends StatelessWidget {
  const _TrendChart({
    required this.weeks,
    required this.selectedStart,
    required this.onBarTap,
    required this.animateEntrance,
  });

  /// Oldest → newest, up to 12 weeks.
  final List<WeekEarning> weeks;
  final DateTime selectedStart;
  final void Function(WeekEarning) onBarTap;
  final bool animateEntrance;

  @override
  Widget build(BuildContext context) {
    final maxRate = weeks.fold<double>(0, (m, w) => math.max(m, w.hourlyRate));
    final safeMax = maxRate > 0 ? maxRate : 1.0;

    final n = weeks.length;
    final last4 = weeks.sublist(math.max(0, n - 4));
    final prev4 = n > 4
        ? weeks.sublist(math.max(0, n - 8), n - 4)
        : <WeekEarning>[];
    // Blended (profit/hours), matching the monthly and yearly cards. An
    // unweighted mean of weekly rates let a short high-rate week outweigh a
    // long low-rate one and overstated the headline figure.
    final last4Avg = blendedHourlyRate(last4);
    final prev4Avg = blendedHourlyRate(prev4);
    final hasTrend = prev4.isNotEmpty && prev4Avg > 0;
    final up = last4Avg >= prev4Avg;

    return Container(
      width: double.infinity,
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: _cardColor,
        border: _cardBorder,
        borderRadius: _cardRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            S.trendTitle,
            style: AppTextStyles.eyebrowStyle(AppColors.labelText),
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              Expanded(
                child: Text(
                  S.fourWeekAverage(formatPln(last4Avg)),
                  style: const TextStyle(
                    fontFamily: AppFonts.dmSans,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
              if (hasTrend) ...[
                const SizedBox(width: 8),
                Icon(
                  up ? Icons.trending_up_rounded : Icons.trending_down_rounded,
                  size: 20,
                  color: up ? _emerald : _crimson,
                ),
              ],
            ],
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 132,
            child: Stack(
              children: [
                if (last4Avg > 0)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 24,
                    bottom: 24,
                    child: IgnorePointer(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final lineFactor =
                              (last4Avg / safeMax).clamp(0.0, 1.0);
                          final y = constraints.maxHeight * (1.0 - lineFactor);
                          return CustomPaint(
                            painter: _DashedLinePainter(
                              y: y,
                              color: Colors.white.withValues(alpha: 0.25),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (var i = 0; i < weeks.length; i++)
                      Expanded(
                        child: _ChartBar(
                          index: i,
                          value: weeks[i].hourlyRate,
                          color: _hourlyColor(weeks[i].hourlyRate),
                          heightFactor: (weeks[i].hourlyRate / safeMax).clamp(
                            0.0,
                            1.0,
                          ),
                          label:
                              '${weeks[i].weekStart.day}.${weeks[i].weekStart.month}',
                          selected:
                              isSameDate(weeks[i].weekStart, selectedStart),
                          animateEntrance: animateEntrance,
                          onTap: () => onBarTap(weeks[i]),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Shared bar for both the weekly trend and the aggregate (monthly/yearly)
/// charts. Grows its height in with an [index]-staggered cascade (30ms per bar)
/// and paints a top→bottom performance gradient with rounded top corners.
class _ChartBar extends StatefulWidget {
  const _ChartBar({
    required this.index,
    required this.value,
    required this.heightFactor,
    required this.label,
    required this.selected,
    required this.onTap,
    required this.animateEntrance,
    this.color,
  });

  final int index;
  final double value;
  final double heightFactor;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool animateEntrance;
  final Color? color;

  @override
  State<_ChartBar> createState() => _ChartBarState();
}

class _ChartBarState extends State<_ChartBar> {
  double _target = 0;

  @override
  void initState() {
    super.initState();
    if (!widget.animateEntrance) {
      _target = widget.heightFactor;
      return;
    }
    Future.delayed(Duration(milliseconds: 30 * widget.index), () {
      if (mounted) setState(() => _target = widget.heightFactor);
    });
  }

  @override
  void didUpdateWidget(covariant _ChartBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.heightFactor != widget.heightFactor) {
      setState(() => _target = widget.heightFactor);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    final barColor = widget.color ??
        (widget.value > 0 ? _hourlyColor(widget.value) : _emerald);
    final topColor = selected ? barColor : barColor.withValues(alpha: 0.35);
    final bottomColor = selected
        ? Color.lerp(barColor, Colors.black, 0.32)!
        : barColor.withValues(alpha: 0.12);
    return GestureDetector(
      onTap: widget.onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Container(
              height: 20,
              alignment: Alignment.bottomCenter,
              child: selected
                  ? Text(
                      formatPln(widget.value).split(',').first,
                      style: TextStyle(
                        fontFamily: AppFonts.jetBrainsMono,
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: barColor,
                      ),
                    )
                  : null,
            ),
            const SizedBox(height: 4),
            Expanded(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(
                    begin: widget.animateEntrance ? 0 : widget.heightFactor,
                    end: _target,
                  ),
                  duration: const Duration(milliseconds: 400),
                  curve: Curves.easeOutCubic,
                  builder: (context, f, _) => FractionallySizedBox(
                    heightFactor: f <= 0 ? 0.015 : f,
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [topColor, bottomColor],
                        ),
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(4),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              widget.label,
              maxLines: 1,
              overflow: TextOverflow.clip,
              style: TextStyle(
                fontFamily: AppFonts.jetBrainsMono,
                fontSize: 8,
                fontWeight: FontWeight.w500,
                color: selected ? Colors.white : AppColors.mutedText,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ViewToggle extends StatelessWidget {
  const _ViewToggle({required this.mode, required this.onChanged});

  final _ViewMode mode;
  final ValueChanged<_ViewMode> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: _cardColor,
        border: _cardBorder,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          _segment(S.viewWeekly, _ViewMode.weekly),
          _segment(S.viewMonthly, _ViewMode.monthly),
          _segment(S.viewYearly, _ViewMode.yearly),
        ],
      ),
    );
  }

  Widget _segment(String label, _ViewMode value) {
    final selected = mode == value;
    return Expanded(
      child: GestureDetector(
        onTap: selected
            ? null
            : () {
                HapticFeedback.selectionClick();
                onChanged(value);
              },
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          height: _kMinTouchTarget,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? _emerald : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: _emerald.withValues(alpha: 0.35),
                      blurRadius: 12,
                      offset: const Offset(0, 3),
                    ),
                  ]
                : null,
          ),
          child: AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            style: TextStyle(
              fontFamily: AppFonts.dmSans,
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              color: selected ? Colors.white : AppColors.labelText,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label, maxLines: 1, softWrap: false),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One bar in the aggregate (monthly / yearly) chart.
class _BarDatum {
  const _BarDatum({
    required this.value,
    required this.heightFactor,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final double value;
  final double heightFactor;
  final String label;
  final bool selected;
  final VoidCallback onTap;
}

class _AggregateChart extends StatelessWidget {
  const _AggregateChart({
    required this.title,
    required this.bars,
    required this.animateEntrance,
  });

  final String title;
  final List<_BarDatum> bars;
  final bool animateEntrance;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: _cardColor,
        border: _cardBorder,
        borderRadius: _cardRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.eyebrowStyle(AppColors.labelText),
          ),
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            height: 132,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < bars.length; i++)
                  Expanded(
                    child: _ChartBar(
                      index: i,
                      value: bars[i].value,
                      color: _hourlyColor(bars[i].value),
                      heightFactor: bars[i].heightFactor,
                      label: bars[i].label,
                      selected: bars[i].selected,
                      animateEntrance: animateEntrance,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        bars[i].onTap();
                      },
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.title,
    required this.totalNetProfit,
    required this.avgHourlyRate,
    required this.totalOnlineHours,
    required this.weekCount,
    required this.animateEntrance,
  });

  final String title;
  final double totalNetProfit;
  final double avgHourlyRate;
  final double totalOnlineHours;
  final int weekCount;
  final bool animateEntrance;

  @override
  Widget build(BuildContext context) {
    final color = totalNetProfit >= 0 ? _emerald : _crimson;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 20),
      decoration: _heroGlowDecoration(color),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              fontSize: 15,
              fontWeight: FontWeight.w900,
              color: Colors.white,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            S.totalNetProfit,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 2,
              color: AppColors.labelText,
            ),
          ),
          const SizedBox(height: 10),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                _CountUp(
                  value: totalNetProfit,
                  animateEntrance: animateEntrance,
                  style: TextStyle(
                    fontFamily: AppFonts.dmSans,
                    fontSize: 46,
                    fontWeight: FontWeight.w900,
                    color: color,
                    height: 1,
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    'PLN',
                    style: TextStyle(
                      fontFamily: AppFonts.dmSans,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: (totalNetProfit >= 0 ? _emerald : _crimson)
                          .withValues(alpha: 0.7),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              _stat(
                '${formatPln(avgHourlyRate)} ${S.perHour}',
                S.avgHourlyRate,
              ),
              _stat(formatHoursHm(totalOnlineHours), S.totalOnlineHours),
              _stat('$weekCount', S.weekCountStat),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stat(String value, String label) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: const TextStyle(
              fontFamily: AppFonts.jetBrainsMono,
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: AppColors.labelText,
            ),
          ),
        ],
      ),
    );
  }
}

/// Single "best week" card: the week with the highest hourly rate within the
/// currently viewed period ([weeks]). Shows the week's date range plus its net
/// profit and hourly rate side by side.
class _RecordsCard extends StatelessWidget {
  const _RecordsCard({required this.weeks});

  final List<WeekEarning> weeks;

  @override
  Widget build(BuildContext context) {
    final best = bestHourlyRateWeek(weeks);

    return Container(
      width: double.infinity,
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: _cardColor,
        border: _cardBorder,
        borderRadius: _cardRadius,
        boxShadow: best != null
            ? [
                BoxShadow(
                  color: _recordGold.withValues(alpha: 0.14),
                  blurRadius: 20,
                  spreadRadius: -6,
                ),
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.emoji_events_rounded,
                size: 18,
                color: _recordGold,
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                S.bestWeek,
                style: AppTextStyles.eyebrowStyle(_recordGold),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm + 4),
          if (best == null)
            Text(
              S.bestWeekEmpty,
              style: AppTextStyles.captionStyle,
            )
          else ...[
            Text(
              _weekRangeLabel(best.weekStart, best.weekEnd),
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                fontSize: AppTextStyles.headline,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                _stat(
                  '${formatPln(best.netProfit)} PLN',
                  S.netProfit,
                  best.netProfit >= 0 ? _emerald : _crimson,
                ),
                _stat(
                  '${formatPln(best.hourlyRate)} ${S.perHour}',
                  S.hourlyRate,
                  _hourlyColor(best.hourlyRate),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _stat(String value, String label, Color color) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.tabularNumbers(
              fontSize: 18,
              fontWeight: FontWeight.w900,
              color: color,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            label,
            style: AppTextStyles.eyebrowStyle(AppColors.labelText),
          ),
        ],
      ),
    );
  }
}

class _MonthRow extends StatelessWidget {
  const _MonthRow({required this.summary, required this.onTap});

  final MonthSummary summary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = _hourlyColor(summary.avgHourlyRate);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Material(
        color: _cardColor,
        borderRadius: _cardRadius,
        child: InkWell(
          onTap: onTap,
          borderRadius: _cardRadius,
          child: Container(
            padding: AppSpacing.cardPadding,
            decoration: BoxDecoration(
              border: Border.all(color: AppColors.cardBorderColor, width: 1),
              borderRadius: _cardRadius,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _monthTitle(summary.month),
                        style: AppTextStyles.headlineStyle,
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        '${formatPln(summary.totalNetProfit)} PLN · ${S.weekCountLabel(summary.weekCount)}',
                        style: const TextStyle(
                          fontFamily: AppFonts.dmSans,
                          fontSize: AppTextStyles.caption,
                          fontFeatures: [FontFeature.tabularFigures()],
                          color: AppColors.mutedText,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      formatPln(summary.avgHourlyRate),
                      style: AppTextStyles.tabularNumbers(
                        fontSize: AppTextStyles.sectionTitle,
                        fontWeight: FontWeight.w900,
                        color: color,
                      ),
                    ),
                    Text(
                      S.perHour,
                      style: TextStyle(
                        fontFamily: AppFonts.dmSans,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: color.withValues(alpha: 0.7),
                        letterSpacing: 0.5,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyWeekCard extends StatelessWidget {
  const _EmptyWeekCard({required this.onAdd});

  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 20),
      decoration: BoxDecoration(
        color: _cardColor,
        border: _cardBorder,
        borderRadius: _cardRadius,
      ),
      child: Column(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: _emerald.withValues(alpha: 0.10),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.savings_rounded, size: 30, color: _emerald),
          ),
          const SizedBox(height: 16),
          Text(
            S.noEarnings,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              color: AppColors.mutedText,
              fontSize: 14,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 18),
          _ActionButton(
            label: S.addWeek,
            icon: Icons.add_rounded,
            filled: true,
            onTap: onAdd,
          ),
        ],
      ),
    );
  }
}

/// Card-shaped empty placeholder used where a list or chart would otherwise
/// leave a blank gap.
class _EmptyPanel extends StatelessWidget {
  const _EmptyPanel({
    required this.icon,
    required this.title,
    required this.description,
  });

  final IconData icon;
  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: _cardColor,
        border: _cardBorder,
        borderRadius: _cardRadius,
      ),
      child: AppEmptyState(
        compact: true,
        icon: icon,
        title: title,
        description: description,
      ),
    );
  }
}

/// Stands in for the weekly trend chart until at least two weeks exist.
class _TrendPlaceholder extends StatelessWidget {
  const _TrendPlaceholder();

  @override
  Widget build(BuildContext context) {
    return _EmptyPanel(
      icon: Icons.show_chart_rounded,
      title: S.trendTitle,
      description: S.trendNoData,
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.label,
    required this.icon,
    required this.filled,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool filled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    if (filled) {
      return AppPrimaryButton(
        label: label,
        icon: icon,
        onTap: () {
          HapticFeedback.lightImpact();
          onTap();
        },
      );
    }
    return AppSecondaryButton(
      label: label,
      icon: icon,
      accentColor: _emerald,
      onTap: () {
        HapticFeedback.lightImpact();
        onTap();
      },
    );
  }
}

class _IconOnlyButton extends StatelessWidget {
  const _IconOnlyButton({
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color.withValues(alpha: 0.12),
      shape: RoundedRectangleBorder(
        borderRadius: _cardRadius,
        side: BorderSide(color: color.withValues(alpha: 0.40), width: 1.5),
      ),
      child: InkWell(
        onTap: () {
          HapticFeedback.lightImpact();
          onTap();
        },
        borderRadius: _cardRadius,
        splashColor: color.withValues(alpha: 0.25),
        highlightColor: color.withValues(alpha: 0.10),
        child: SizedBox(
          width: 54,
          height: 54,
          child: Center(
            child: Icon(icon, color: color, size: 24),
          ),
        ),
      ),
    );
  }
}

/// Bounded, lazily built receipt rows. A shrink-wrapped [ListView] inside a
/// parent [Column]/[ListView] would still construct every child; a height cap
/// gives the builder a real viewport so off-screen tiles stay unbuilt.
class _LazyReceiptList extends StatelessWidget {
  const _LazyReceiptList({
    required this.itemCount,
    required this.estimatedItemExtent,
    required this.itemBuilder,
    this.separatorBuilder,
  });

  final int itemCount;
  final double estimatedItemExtent;
  final IndexedWidgetBuilder itemBuilder;
  final IndexedWidgetBuilder? separatorBuilder;

  static const double _maxHeight = 280;

  @override
  Widget build(BuildContext context) {
    if (itemCount <= 0) return const SizedBox.shrink();
    final height = math.min(itemCount * estimatedItemExtent, _maxHeight);
    return SizedBox(
      height: height,
      child: separatorBuilder == null
          ? ListView.builder(
              padding: EdgeInsets.zero,
              primary: false,
              itemCount: itemCount,
              itemBuilder: itemBuilder,
            )
          : ListView.separated(
              padding: EdgeInsets.zero,
              primary: false,
              itemCount: itemCount,
              itemBuilder: itemBuilder,
              separatorBuilder: separatorBuilder!,
            ),
    );
  }
}

class _BreakdownCard extends StatelessWidget {
  const _BreakdownCard({
    required this.entry,
    this.breakEven,
    this.onDeleteReceipt,
  });

  final WeekEarning entry;

  /// Break-even net-income threshold for this week. When [entry.netIncome] is
  /// below it, an informational (non-blocking) amber note is shown.
  final double? breakEven;
  final ValueChanged<String>? onDeleteReceipt;

  @override
  Widget build(BuildContext context) {
    final threshold = breakEven;
    final belowBreakEven = threshold != null && entry.netIncome < threshold;
    return Container(
      width: double.infinity,
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: _cardColor,
        border: _cardBorder,
        borderRadius: _cardRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            S.breakdown,
            style: AppTextStyles.eyebrowStyle(AppColors.labelText),
          ),
          const SizedBox(height: AppSpacing.md),
          _line(S.netIncome, entry.netIncome, income: true, bold: true),
          const SizedBox(height: 6),
          _line(S.rental, -entry.rentalFee),
          if (entry.driverMode.sharesCar)
            Padding(
              padding: const EdgeInsets.only(left: 12, bottom: 4),
              child: Text(
                S.sharedCarTotalSubtitle(
                  formatPln(entry.totalCarRentalFee),
                  entry.driverMode.driverCount,
                ),
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 11,
                  color: AppColors.labelText,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          if (entry.fuelReceipts.isNotEmpty)
            _buildFuelReceiptsBreakdown()
          // A bare "-0,00 PLN" fuel row reads as a bug; drop the line entirely
          // when no fuel was recorded for the week.
          else if (entry.fuelAfterDiscount > 0)
            _line(S.fuelDiscounted, -entry.fuelAfterDiscount),
          _line(S.vat, -entry.vat),
          _line(S.settlementFee, -entry.settlementFee),
          _divider(),
          Row(
            children: [
              Expanded(
                child: Text(
                  S.netProfit,
                  style: const TextStyle(
                    fontFamily: AppFonts.dmSans,
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                    color: Colors.white,
                  ),
                ),
              ),
              Text(
                '${formatPln(entry.netProfit)} PLN',
                style: TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  color: entry.netProfit >= 0 ? _emerald : _crimson,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm + 4),
          _line(
            S.bankDeposit,
            entry.bankDeposit,
            icon: Icons.account_balance_rounded,
            color: entry.bankDeposit >= 0 ? _emerald : _crimson,
            showSign: false,
          ),
          _line(
            S.cashInHand,
            entry.cashInHand,
            icon: Icons.payments_rounded,
            color: _amber,
            showSign: false,
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Expanded(
                child: Text(
                  S.hourlyRate,
                  style: AppTextStyles.captionStyle.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                '${formatPln(entry.hourlyRate)} ${S.perHour}',
                style: AppTextStyles.tabularNumbers(
                  fontSize: AppTextStyles.body,
                  fontWeight: FontWeight.w700,
                  color: _hourlyColor(entry.hourlyRate),
                ),
              ),
            ],
          ),
          if (belowBreakEven) ...[
            const SizedBox(height: 14),
            _WarningChip(text: S.belowBreakEven),
          ],
        ],
      ),
    );
  }

  Widget _buildFuelReceiptsBreakdown() {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.dialog,
        border: Border.all(color: Colors.white12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            S.fuelReceiptsTitle,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              color: AppColors.mutedText,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          _LazyReceiptList(
            itemCount: entry.fuelReceipts.length,
            estimatedItemExtent: 48,
            itemBuilder: (context, i) {
              final receipt = entry.fuelReceipts[i];
              return Dismissible(
                key: ValueKey(receipt.id),
                direction: DismissDirection.endToStart,
                background: Container(
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 8),
                  color: _crimson.withValues(alpha: 0.2),
                  child: const Icon(
                    Icons.delete_outline_rounded,
                    color: _crimson,
                    size: 18,
                  ),
                ),
                onDismissed: (_) {
                  onDeleteReceipt?.call(receipt.id);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Text(
                        '  ${i + 1}. ',
                        style: const TextStyle(
                          fontFamily: AppFonts.dmSans,
                          color: _actionAccent,
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          '${S.formatReceiptTimestamp(receipt.timestamp)} — ${formatPln(receipt.amountPaid)} PLN',
                          style: const TextStyle(
                            fontFamily: AppFonts.dmSans,
                            color: Colors.white,
                            fontSize: 13,
                          ),
                        ),
                      ),
                      if (onDeleteReceipt != null)
                        AppTapTarget(
                          onTap: () => onDeleteReceipt?.call(receipt.id),
                          tooltip: S.delete,
                          child: const Icon(
                            Icons.delete_outline_rounded,
                            color: AppColors.mutedText,
                            size: 20,
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Divider(color: Colors.white24, height: 1),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  S.totalPumpPaid,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: AppFonts.dmSans,
                    color: AppColors.mutedText,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${formatPln(entry.fuelPumpPaidTotal)} PLN',
                maxLines: 1,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  S.totalFuelDiscounted,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: AppFonts.dmSans,
                    color: AppColors.mutedText,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '-${formatPln(entry.fuelAfterDiscount)} PLN',
                maxLines: 1,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  color: _crimson,
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _divider() => const Padding(
    padding: EdgeInsets.symmetric(vertical: 8),
    child: Divider(color: Color(0x14FFFFFF), height: 1),
  );

  Widget _line(
    String label,
    double value, {
    IconData? icon,
    bool income = false,
    bool bold = false,
    bool showSign = true,
    Color? color,
  }) {
    final resolved = color ?? (income ? _emerald : AppColors.mutedText);
    final prefix = (showSign && value > 0) ? '+' : '';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 16, color: resolved),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontFamily: AppFonts.dmSans,
                fontSize: 14,
                fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
                color: bold ? Colors.white : AppColors.mutedText,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            '$prefix${formatPln(value)} PLN',
            textAlign: TextAlign.right,
            style: TextStyle(
              fontFamily: AppFonts.jetBrainsMono,
              fontSize: 13,
              fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
              color: bold ? Colors.white : resolved,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.entry,
    required this.rangeLabel,
    required this.selected,
    required this.onTap,
  });

  final WeekEarning entry;
  final String rangeLabel;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = _hourlyColor(entry.hourlyRate);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: _cardColor,
        borderRadius: _cardRadius,
        child: InkWell(
          onTap: onTap,
          borderRadius: _cardRadius,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              border: Border.all(
                color: selected ? _emerald : AppColors.cardBorderColor,
                width: selected ? 1.5 : 1,
              ),
              borderRadius: _cardRadius,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        rangeLabel,
                        style: const TextStyle(
                          fontFamily: AppFonts.dmSans,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${formatPln(entry.netProfit)} PLN · ${entry.driverTripCount} ${S.tripCount}',
                        style: const TextStyle(
                          fontFamily: AppFonts.jetBrainsMono,
                          fontSize: 11,
                          color: AppColors.mutedText,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      formatPln(entry.hourlyRate),
                      style: TextStyle(
                        fontFamily: AppFonts.dmSans,
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        color: color,
                        height: 1,
                      ),
                    ),
                    Text(
                      S.perHour,
                      style: TextStyle(
                        fontFamily: AppFonts.dmSans,
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        color: color.withValues(alpha: 0.6),
                        letterSpacing: 0.5,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

@visibleForTesting
WeekEarning buildSavedWeekEarning({
  required WeekEarning? existing,
  required String fallbackId,
  required DateTime weekStart,
  required DateTime weekEnd,
  required DriverMode driverMode,
  required double netIncome,
  required double cashReceived,
  required double onlineHours,
  required int driverTripCount,
  required int? carTripCountOverride,
  required bool hasRentalDiscount,
  required List<FuelReceipt> fuelReceipts,
}) {
  if (existing != null) {
    return existing.copyWith(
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
    );
  }
  return WeekEarning(
    id: fallbackId,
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
  );
}

class _EarningsFormScreen extends StatefulWidget {
  const _EarningsFormScreen({
    required this.existing,
    required this.weekStart,
    required this.weekEnd,
  });

  final WeekEarning? existing;
  final DateTime weekStart;
  final DateTime weekEnd;

  @override
  State<_EarningsFormScreen> createState() => _EarningsFormScreenState();
}

class _EarningsFormScreenState extends State<_EarningsFormScreen> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _netIncomeCtrl;
  late final TextEditingController _cashCtrl;
  late final TextEditingController _hoursCtrl;
  late final TextEditingController _minutesCtrl;
  late final TextEditingController _tripsCtrl;
  late final TextEditingController _carTripsOverrideCtrl;
  late bool _hasRentalDiscount;
  late final ValueNotifier<List<FuelReceipt>> _fuelReceiptsNotifier;
  List<FuelReceipt> get _fuelReceipts => _fuelReceiptsNotifier.value;
  DriverMode get _formDriverMode =>
      widget.existing?.driverMode ?? activeDriverMode;

  double get _fuelPumpTotal =>
      _fuelReceipts.fold(0.0, (sum, r) => sum + r.amountPaid);

  /// Set after a failed save when online time (hours + minutes) is missing;
  /// drives the inline "eksik veri" indicator under the online-time row.
  bool _onlineTimeMissing = false;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;

    _netIncomeCtrl = TextEditingController(
      text: e != null ? _formatPolishCurrency(e.netIncome) : '',
    );
    _cashCtrl = TextEditingController(
      text: e != null ? _formatPolishCurrency(e.cashReceived) : '',
    );
    final hours = e?.onlineHours ?? 0;
    _hoursCtrl = TextEditingController(
      text: e != null ? '${hours.truncate()}' : '',
    );
    _minutesCtrl = TextEditingController(
      text: e != null ? '${((hours - hours.truncate()) * 60).round()}' : '',
    );
    _tripsCtrl =
        TextEditingController(text: e != null ? '${e.driverTripCount}' : '');
    _carTripsOverrideCtrl = TextEditingController(
      text: (e != null && e.carTripCountOverride != null)
          ? '${e.carTripCountOverride}'
          : '',
    );
    _hasRentalDiscount = e?.hasRentalDiscount ?? true;
    final initialReceipts =
        capFuelReceipts(List<FuelReceipt>.from(e?.fuelReceipts ?? []));
    if (initialReceipts.isEmpty && e != null && e.fuelPumpPaidTotal > 0) {
      initialReceipts.add(
        FuelReceipt(timestamp: e.weekStart, amountPaid: e.fuelPumpPaidTotal),
      );
    }
    _fuelReceiptsNotifier = ValueNotifier<List<FuelReceipt>>(initialReceipts);

    // One merged listenable drives ONLY the preview widgets below;
    // typing no longer rebuilds the entire form.
    _previewListenable = Listenable.merge([
      _netIncomeCtrl,
      _hoursCtrl,
      _minutesCtrl,
      _tripsCtrl,
      _carTripsOverrideCtrl,
      _cashCtrl,
      _fuelReceiptsNotifier,
    ]);
    // Keep a single targeted listener for the error-flag state change.
    _hoursCtrl.addListener(_maybeClearTimeError);
    _minutesCtrl.addListener(_maybeClearTimeError);
  }

  late final Listenable _previewListenable;

  void _maybeClearTimeError() {
    if (_onlineTimeMissing &&
        onlineHoursFromHm(_parseInt(_hoursCtrl), _parseInt(_minutesCtrl)) > 0) {
      setState(
        () => _onlineTimeMissing = false,
      ); // rare, user-visible change only
    }
  }

  /// Parses a money/decimal field, clamping negatives to 0. The input
  /// formatters already block a typed minus sign; this is a defensive backstop
  /// so a negative can never reach the calculations.
  double _parse(TextEditingController c) {
    final v = parsePlnAmount(c.text) ?? 0;
    return v < 0 ? 0 : v;
  }

  /// Parses an integer field, clamping negatives to 0 (e.g. trip count).
  int _parseInt(TextEditingController c) {
    final v = int.tryParse(c.text.trim()) ?? 0;
    return v < 0 ? 0 : v;
  }

  @override
  void dispose() {
    _hoursCtrl.removeListener(_maybeClearTimeError);
    _minutesCtrl.removeListener(_maybeClearTimeError);
    _netIncomeCtrl.dispose();
    _cashCtrl.dispose();
    _hoursCtrl.dispose();
    _minutesCtrl.dispose();
    _tripsCtrl.dispose();
    _carTripsOverrideCtrl.dispose();
    _fuelReceiptsNotifier.dispose();
    super.dispose();
  }

  bool _saved = false;

  void _save() {
    // Re-entrancy guard: a second tap during the pop transition would
    // otherwise pop the EarningsScreen underneath this route.
    if (_saved || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final hours = onlineHoursFromHm(
      _parseInt(_hoursCtrl),
      _parseInt(_minutesCtrl),
    );
    // Guard the fields where 0 is never a real-world value: an incomplete
    // entry saved with netIncome/trips/hours == 0 would compute a plausible-
    // looking (but wrong) negative result instead of surfacing the mistake.
    final formOk = _formKey.currentState?.validate() ?? false;
    final timeOk = hours > 0;
    if (!formOk || !timeOk) {
      setState(() => _onlineTimeMissing = !timeOk);
      HapticFeedback.heavyImpact();
      return;
    }
    _saved = true;
    final entry = _buildCurrentEntry(
      fallbackId: DateTime.now().microsecondsSinceEpoch.toString(),
      hours: hours,
    );
    Navigator.of(context).pop(entry);
  }

  WeekEarning _buildCurrentEntry({
    required String fallbackId,
    required double hours,
  }) {
    return buildSavedWeekEarning(
      existing: widget.existing,
      fallbackId: fallbackId,
      weekStart: widget.weekStart,
      weekEnd: widget.weekEnd,
      driverMode: _formDriverMode,
      netIncome: _parse(_netIncomeCtrl),
      cashReceived: _parse(_cashCtrl),
      onlineHours: hours,
      driverTripCount: _parseInt(_tripsCtrl),
      carTripCountOverride: _formDriverMode.sharesCar
          ? _parseIntOrNull(_carTripsOverrideCtrl)
          : null,
      hasRentalDiscount: _hasRentalDiscount,
      fuelReceipts: _fuelReceipts,
    );
  }

  int? _parseIntOrNull(TextEditingController c) {
    final t = c.text.trim();
    if (t.isEmpty) return null;
    final v = int.tryParse(t);
    return v != null && v >= 0 ? v : null;
  }

  int get _currentCarTrips {
    final driverTrips = _parseInt(_tripsCtrl);
    if (_formDriverMode.sharesCar) {
      final override = _parseIntOrNull(_carTripsOverrideCtrl);
      return override ?? driverTrips;
    }
    return driverTrips;
  }

  /// Rental tier bracket for the currently entered car trip count and mode.
  RentalTier _rentalTier() =>
      expectedRentalTier(_currentCarTrips, _formDriverMode);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          widget.existing == null ? S.addWeek : S.editWeek,
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: Colors.white,
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: Form(
          key: _formKey,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
            children: [
              _lockedWeekBanner(),
              const SizedBox(height: 20),
              _numField(
                _netIncomeCtrl,
                S.netIncome,
                suffix: 'PLN',
                required: true,
                positive: true,
                helper: S.netIncomeHint,
              ),
              ListenableBuilder(
                listenable: _previewListenable,
                builder: (context, _) => _breakEvenReference(),
              ),
              _numField(
                _tripsCtrl,
                S.driverTripCountLabel,
                integer: true,
                required: true,
                positive: true,
              ),
              if (_formDriverMode.sharesCar)
                _numField(
                  _carTripsOverrideCtrl,
                  S.carTripCountOverrideLabel(_formDriverMode),
                  integer: true,
                  required: false,
                  helper: S.carTripCountOverrideHint,
                ),
              _rentalDiscountToggleRow(),
              ListenableBuilder(
                listenable: _previewListenable,
                builder: (context, _) => _computedRentalDisplay(),
              ),
              const SizedBox(height: 12),
              _buildFuelReceiptsSection(),
              _numField(_cashCtrl, S.cashReceived, suffix: 'PLN'),
              _label(S.onlineTime),
              Row(
                children: [
                  Expanded(
                    child: _numField(
                      _hoursCtrl,
                      S.hoursShort,
                      integer: true,
                      dense: true,
                      // A week has 168 hours.
                      maxVal: 168,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _numField(
                      _minutesCtrl,
                      S.minutesShort,
                      integer: true,
                      dense: true,
                      maxVal: 59,
                    ),
                  ),
                ],
              ),
              if (_onlineTimeMissing) _inlineError(S.onlineTimeMissing),
              ListenableBuilder(
                listenable: _previewListenable,
                builder: (context, _) {
                  final preview = _buildCurrentEntry(
                    fallbackId: 'preview',
                    hours: onlineHoursFromHm(
                      _parseInt(_hoursCtrl),
                      _parseInt(_minutesCtrl),
                    ),
                  );
                  final warnings = preview.warnings;
                  if (warnings.isEmpty) return const SizedBox.shrink();
                  return Column(
                    children: [
                      const SizedBox(height: 4),
                      _WarningList(warnings: warnings),
                    ],
                  );
                },
              ),
              const SizedBox(height: 20),
              _ActionButton(
                label: S.save,
                icon: Icons.check_rounded,
                filled: true,
                onTap: _save,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _lockedWeekBanner() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: _cardColor,
        border: _cardBorder,
        borderRadius: _cardRadius,
      ),
      child: Row(
        children: [
          const Icon(
            Icons.lock_outline_rounded,
            size: 16,
            color: AppColors.labelText,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _weekRangeLabel(widget.weekStart, widget.weekEnd),
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(left: 4, bottom: 8, top: 4),
    child: Text(
      text,
      style: const TextStyle(
        fontFamily: AppFonts.dmSans,
        fontSize: 12,
        fontWeight: FontWeight.w800,
        letterSpacing: 1.5,
        color: AppColors.labelText,
      ),
    ),
  );

  /// Same split-aware prompt as the bottom-bar quick-add. Only the driver's
  /// own share is appended to the receipt list.
  Future<void> _addReceiptInline() async {
    final added = await showFuelAmountDialog(context);

    if (added == null || added <= 0 || !mounted) return;
    _fuelReceiptsNotifier.value = capFuelReceipts([
      ..._fuelReceiptsNotifier.value,
      FuelReceipt(timestamp: DateTime.now(), amountPaid: added),
    ]);
  }

  void _deleteReceiptWithUndo(FuelReceipt item) {
    final current = List<FuelReceipt>.from(_fuelReceiptsNotifier.value);
    final index = current.indexWhere((r) => r.id == item.id);
    if (index == -1) return;

    final updated = List<FuelReceipt>.from(current)..removeAt(index);
    _fuelReceiptsNotifier.value = updated;

    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: AppColors.elevated,
        behavior: SnackBarBehavior.floating,
        content: Text(
          '${formatPln(item.amountPaid)} PLN ${S.receiptDeleted}',
          style: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: Colors.white,
          ),
        ),
        duration: const Duration(seconds: 4),
        action: SnackBarAction(
          label: S.undo,
          textColor: _actionAccent,
          onPressed: () {
            final restored = List<FuelReceipt>.from(_fuelReceiptsNotifier.value);
            final insertAt =
                (index <= restored.length) ? index : restored.length;
            restored.insert(insertAt, item);
            _fuelReceiptsNotifier.value = restored;
          },
        ),
      ),
    );
  }

  Widget _buildFuelReceiptsSection() {
    return ValueListenableBuilder<List<FuelReceipt>>(
      valueListenable: _fuelReceiptsNotifier,
      builder: (context, receipts, _) {
        final totalPaid = receipts.fold(0.0, (sum, r) => sum + r.amountPaid);
        final discounted = computeFuelAfterDiscount(totalPaid);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(child: _label(S.fuelReceiptsTitle)),
                const SizedBox(width: 8),
                Flexible(
                  child: TextButton.icon(
                    onPressed: _addReceiptInline,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, _kMinTouchTarget),
                    ),
                    icon: const Icon(Icons.add_rounded, size: 18, color: _actionAccent),
                    label: Text(
                      S.addReceipt,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: AppFonts.dmSans,
                        color: _actionAccent,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (receipts.isEmpty)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: AppColors.dialog,
                  border: Border.all(color: Colors.white12),
                  borderRadius: _cardRadius,
                ),
                child: AppEmptyState(
                  compact: true,
                  accent: _actionAccent,
                  icon: Icons.local_gas_station_rounded,
                  title: S.fuelReceiptsTitle,
                  description: S.noFuelReceipts,
                  actionLabel: S.addReceipt,
                  onAction: _addReceiptInline,
                ),
              )
            else ...[
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: AppColors.dialog,
                  border: Border.all(color: Colors.white12),
                  borderRadius: _cardRadius,
                ),
                child: Column(
                  children: [
                    _LazyReceiptList(
                      itemCount: receipts.length,
                      estimatedItemExtent: 72,
                      separatorBuilder: (_, _) =>
                          const Divider(color: Colors.white10, height: 1),
                      itemBuilder: (context, i) {
                        final item = receipts[i];
                        return Dismissible(
                          key: ValueKey(item.id),
                          direction: DismissDirection.endToStart,
                          background: Container(
                            alignment: Alignment.centerRight,
                            padding: const EdgeInsets.only(right: 16),
                            color: _crimson.withValues(alpha: 0.2),
                            child: const Icon(
                              Icons.delete_outline_rounded,
                              color: _crimson,
                            ),
                          ),
                          onDismissed: (_) => _deleteReceiptWithUndo(item),
                          child: ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 2,
                            ),
                            leading: CircleAvatar(
                              radius: 13,
                              backgroundColor: _actionAccent.withValues(alpha: 0.15),
                              child: Text(
                                '${i + 1}',
                                style: const TextStyle(
                                  fontFamily: AppFonts.dmSans,
                                  color: _actionAccent,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            title: Text(
                              '${formatPln(item.amountPaid)} PLN',
                              style: const TextStyle(
                                fontFamily: AppFonts.dmSans,
                                color: Colors.white,
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                              ),
                            ),
                            subtitle: Text(
                              S.formatReceiptTimestamp(item.timestamp),
                              style: const TextStyle(
                                fontFamily: AppFonts.dmSans,
                                color: AppColors.mutedText,
                                fontSize: 12,
                              ),
                            ),
                            trailing: IconButton(
                              tooltip: S.delete,
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                color: AppColors.mutedText,
                                size: 20,
                              ),
                              onPressed: () => _deleteReceiptWithUndo(item),
                            ),
                          ),
                        );
                      },
                    ),
                    const Divider(color: Colors.white24, height: 1),
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  S.totalPumpPaid,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontFamily: AppFonts.dmSans,
                                    color: AppColors.mutedText,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${formatPln(totalPaid)} PLN',
                                maxLines: 1,
                                style: const TextStyle(
                                  fontFamily: AppFonts.dmSans,
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  S.totalFuelDiscounted,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontFamily: AppFonts.dmSans,
                                    color: _emerald,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${formatPln(discounted)} PLN',
                                maxLines: 1,
                                style: const TextStyle(
                                  fontFamily: AppFonts.dmSans,
                                  color: _emerald,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 15,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  /// Current live rental fee for the entered trips and rates (mirrors
  /// [WeekEarning.rentalFee]).
  double _currentRentalFee() => _hasRentalDiscount
      ? _rentalTier().fee
      : _formDriverMode.undiscountedFeePerDriver;

  /// Real, post-discount fuel cost for the amount currently typed in the pump
  /// field. Empty/unparsed input reads as 0 (matching the other live previews),
  /// so the break-even simply reflects the fixed costs so far and rises the
  /// instant fuel is entered.
  double _currentFuelAfterDiscount() =>
      computeFuelAfterDiscount(_fuelPumpTotal);

  /// Subtle, live break-even reference under the Net Gelir field. Reads the LIVE
  /// pump-paid field (× 0.90 discount) plus the rental toggle / trip count, so
  /// the driver sees — updated on every keystroke — the turnover they have to
  /// clear this week before the week pays for itself.
  Widget _breakEvenReference() {
    final threshold = calculateBreakEven(
      fixedCosts: _currentFuelAfterDiscount() + _currentRentalFee(),
    );
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 12),
      child: Row(
        children: [
          const Icon(Icons.flag_outlined, size: 15, color: _amber),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              S.breakEvenLabel(formatPln(threshold)),
              style: const TextStyle(
                fontFamily: AppFonts.dmSans,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: _amber,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _rentalDiscountToggleRow() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      decoration: BoxDecoration(
        color: _cardColor,
        border: _cardBorder,
        borderRadius: _cardRadius,
      ),
      child: Material(
        color: Colors.transparent,
        child: SwitchListTile(
          contentPadding: EdgeInsets.zero,
          activeThumbColor: _emerald,
          title: Text(
            S.hasRentalDiscountToggle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
          value: _hasRentalDiscount,
          onChanged: (val) {
            setState(() => _hasRentalDiscount = val);
          },
        ),
      ),
    );
  }

  /// Read-only, formula-driven rental fee. Recomputes live from trip count
  /// and rental discount toggle.
  Widget _computedRentalDisplay() {
    final tier = _rentalTier();
    final noDiscountFee = _formDriverMode.undiscountedFeePerDriver;
    final label = _hasRentalDiscount
        ? S.rentalComputed(rentalTierRangeLabel(tier), formatPln(tier.fee))
        : S.rentalNoDiscount(formatPln(noDiscountFee));
    final carTotal = _hasRentalDiscount ? tier.totalCarFee : 900.0;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: _emerald.withValues(alpha: 0.08),
        border: Border.all(color: _emerald.withValues(alpha: 0.4), width: 1),
        borderRadius: _cardRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.directions_car_rounded,
                size: 18,
                color: _emerald,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(
                    fontFamily: AppFonts.dmSans,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
          if (_formDriverMode.sharesCar) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 28),
              child: Text(
                S.sharedCarTotalSubtitle(
                  formatPln(carTotal),
                  _formDriverMode.driverCount,
                ),
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 12,
                  color: AppColors.labelText,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Inline red "eksik veri" style message, used where a Form validator can't
  /// attach directly (the split hours/minutes online-time row).
  Widget _inlineError(String text) => Padding(
    padding: const EdgeInsets.only(left: 4, bottom: 12),
    child: Row(
      children: [
        const Icon(Icons.error_outline_rounded, size: 15, color: _crimson),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              fontFamily: AppFonts.dmSans,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: _crimson,
            ),
          ),
        ),
      ],
    ),
  );

  /// Shared validator for required / must-be-positive numeric fields. A blank
  /// entry fails as "zorunlu"; a 0 (or unparseable) entry on a positive field
  /// fails as "eksik veri" so silent-zero data can't be saved.
  String? _validateField(
    String? v, {
    required bool required,
    required bool positive,
    double maxVal = 999999.0,
  }) {
    final t = (v ?? '')
        .trim()
        .replaceAll(' ', '')
        .replaceAll(',', '.');
    if (t.isEmpty) return (required || positive) ? S.requiredField : null;
    final parsed = double.tryParse(t);
    if (positive) {
      if (parsed == null || parsed <= 0) return S.enterValidAmount;
    } else if (required) {
      if (parsed == null || parsed < 0) return S.enterValidAmount;
    }
    if (parsed != null && parsed > maxVal) {
      return S.enterValidAmount;
    }
    return null;
  }

  Widget _numField(
    TextEditingController controller,
    String label, {
    String? suffix,
    bool integer = false,
    bool isCurrency = false,
    bool required = false,
    bool positive = false,
    bool dense = false,
    String? helper,
    double maxVal = 999999.0,
  }) {
    final List<TextInputFormatter> formatters;
    if (integer) {
      formatters = [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(7),
      ];
    } else if (isCurrency || suffix == 'PLN') {
      formatters = [
        PolishCurrencyInputFormatter(),
      ];
    } else {
      formatters = [
        FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
        LengthLimitingTextInputFormatter(7),
      ];
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextFormField(
        controller: controller,
        keyboardType: integer
            ? TextInputType.number
            : const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: formatters,
        style: const TextStyle(
          fontFamily: AppFonts.jetBrainsMono,
          color: Colors.white,
          fontSize: 16,
          fontWeight: FontWeight.w700,
          fontFeatures: [FontFeature.tabularFigures()],
        ),
        validator: (v) => _validateField(
          v,
          required: required,
          positive: positive,
          maxVal: maxVal,
        ),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: AppColors.mutedText,
            fontSize: 14,
          ),
          helperText: helper,
          helperMaxLines: 3,
          helperStyle: const TextStyle(
            fontFamily: AppFonts.dmSans,
            color: AppColors.labelText,
            fontSize: 11,
            height: 1.3,
          ),
          suffixText: suffix,
          suffixStyle: const TextStyle(
            fontFamily: AppFonts.jetBrainsMono,
            color: AppColors.labelText,
            fontSize: 13,
          ),
          filled: true,
          fillColor: _cardColor,
          contentPadding: EdgeInsets.symmetric(
            horizontal: 16,
            vertical: dense ? 14 : 18,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: _cardRadius,
            borderSide: const BorderSide(color: AppColors.cardBorderColor, width: 1),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: _cardRadius,
            borderSide: const BorderSide(color: _emerald, width: 1.5),
          ),
          errorBorder: OutlineInputBorder(
            borderRadius: _cardRadius,
            borderSide: const BorderSide(color: _crimson, width: 1),
          ),
          focusedErrorBorder: OutlineInputBorder(
            borderRadius: _cardRadius,
            borderSide: const BorderSide(color: _crimson, width: 1.5),
          ),
        ),
      ),
    );
  }
}

/// PDF export date-range choices.
enum _ExportRange { thisMonth, specificMonth, thisYear, allTime }

/// Large tappable row used in the PDF range-selector sheet.
class _RangeOption extends StatelessWidget {
  const _RangeOption({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
        decoration: BoxDecoration(
          color: _cardColor,
          border: _cardBorder,
          borderRadius: _cardRadius,
        ),
        child: Row(
          children: [
            const Icon(Icons.calendar_month_rounded, size: 20, color: _emerald),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: const TextStyle(
                  fontFamily: AppFonts.dmSans,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
            ),
            const Icon(Icons.chevron_right_rounded, color: AppColors.labelText),
          ],
        ),
      ),
    );
  }
}

class _FreeWeekProgressCard extends StatelessWidget {
  const _FreeWeekProgressCard({
    required this.lifetimeTrips,
    required this.onReset,
    required this.onEdit,
  });

  final int lifetimeTrips;
  final VoidCallback onReset;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final progress = calculateCurrentFreeWeekProgress(lifetimeTrips);
    final earned = calculateFreeWeeksEarned(lifetimeTrips);
    final frac = (progress / kFreeWeekTripThreshold).clamp(0.0, 1.0);

    return Container(
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: _cardColor,
        border: _cardBorder,
        borderRadius: _cardRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.card_giftcard_rounded, size: 18, color: _recordGold),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  S.freeWeekProgress(progress, kFreeWeekTripThreshold),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: AppFonts.dmSans,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              AppTapTarget(
                onTap: onEdit,
                tooltip: S.editLifetimeTripsTitle,
                child: const Icon(Icons.edit_rounded, size: 20, color: _recordGold),
              ),
              AppTapTarget(
                onTap: onReset,
                tooltip: S.resetLifetimeTripsTitle,
                child: const Icon(Icons.restart_alt_rounded, size: 20, color: _recordGold),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: AppRadius.xsBorder,
            child: LinearProgressIndicator(
              value: frac,
              backgroundColor: AppColors.track,
              valueColor: const AlwaysStoppedAnimation<Color>(_recordGold),
              minHeight: 6,
            ),
          ),
          if (earned > 0) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: _recordGold.withValues(alpha: 0.15),
                border: Border.all(
                  color: _recordGold.withValues(alpha: 0.5),
                  width: 1,
                ),
                borderRadius: AppRadius.smBorder,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Expanded(
                    child: Text(
                      earned > 1
                          ? S.freeWeekRewardBadgeCount(earned)
                          : S.freeWeekRewardBadge,
                      style: const TextStyle(
                        fontFamily: AppFonts.dmSans,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: _recordGold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
