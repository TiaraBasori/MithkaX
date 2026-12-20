import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';
import '../l10n/app_localizations.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import 'app_dialog.dart';
import 'app_icons.dart';
import 'app_interactive_surface.dart';

/// Project-owned calendar for picking a day — the search bar's "jump to date"
/// sheet. The framework's Material/Cupertino pickers are deliberately not used;
/// the grid, chrome and gestures here are app-owned like every other surface.
///
/// Resolves the picked day (local midnight) or null when dismissed. Days
/// before [firstDate] or after [lastDate] render dimmed and inert.
///
/// [selectableDatePredicate] optionally narrows which in-range days can be
/// picked (the search date-jump disables days proven to hold no messages). It
/// is evaluated lazily per visible day and never blocks the sheet: a day stays
/// tappable until the predicate proves it unselectable, then renders dimmed and
/// inert like an out-of-range day. Confirming re-validates the picked day
/// against the predicate, so a fast tap on a not-yet-probed empty day can never
/// be confirmed. Omitting it keeps every in-range day live.
Future<DateTime?> showAppDatePicker(
  BuildContext context, {
  required String title,
  DateTime? initialDate,
  DateTime? firstDate,
  DateTime? lastDate,
  Future<bool> Function(DateTime date)? selectableDatePredicate,
}) {
  final now = DateTime.now();
  return showGeneralDialog<DateTime>(
    context: context,
    barrierDismissible: true,
    barrierLabel: AppStrings.t(AppStringKeys.confirmCancel),
    barrierColor: const Color(0xFF000000).withValues(alpha: 0.52),
    transitionDuration: AppMotion.duration(context, AppMotion.responsive),
    transitionBuilder: AppMotion.dialogTransition,
    pageBuilder: (dialogContext, _, _) => _AppDatePickerDialog(
      title: title,
      initialDate: initialDate ?? now,
      firstDate: firstDate ?? DateTime(2009, 8),
      lastDate: lastDate ?? now,
      selectableDatePredicate: selectableDatePredicate,
    ),
  );
}

class _AppDatePickerDialog extends StatefulWidget {
  const _AppDatePickerDialog({
    required this.title,
    required this.initialDate,
    required this.firstDate,
    required this.lastDate,
    this.selectableDatePredicate,
  });

  final String title;
  final DateTime initialDate;
  final DateTime firstDate;
  final DateTime lastDate;
  final Future<bool> Function(DateTime date)? selectableDatePredicate;

  @override
  State<_AppDatePickerDialog> createState() => _AppDatePickerDialogState();
}

class _AppDatePickerDialogState extends State<_AppDatePickerDialog> {
  late DateTime _shownMonth;
  DateTime? _selectedDate;

  /// Per-day predicate answers, cached so a month is only ever probed once.
  /// A day absent from the map is still tappable (optimistic) until proven
  /// unselectable; the sheet never waits on the network to render. In-flight
  /// probes are shared so confirming a pending day awaits the same query
  /// instead of issuing a second one.
  final Map<DateTime, bool> _daySelectable = {};
  final Map<DateTime, Future<bool>> _pendingProbes = {};
  bool _confirming = false;

  static DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  @override
  void initState() {
    super.initState();
    final first = _dateOnly(widget.firstDate);
    final last = _dateOnly(widget.lastDate);
    var seed = _dateOnly(widget.initialDate);
    if (seed.isBefore(first)) seed = first;
    if (seed.isAfter(last)) seed = last;
    _shownMonth = DateTime(seed.year, seed.month);
    _selectedDate = _inRange(seed) ? seed : null;
    _evaluateMonth();
  }

  /// Probes every in-range day of the shown month through the predicate, once
  /// per day. Answers arrive asynchronously and disable a day only when it is
  /// proven unselectable; a failed probe leaves the day tappable.
  void _evaluateMonth() {
    if (widget.selectableDatePredicate == null) return;
    final dayCount = DateTime(_shownMonth.year, _shownMonth.month + 1, 0).day;
    for (var day = 1; day <= dayCount; day++) {
      final date = DateTime(_shownMonth.year, _shownMonth.month, day);
      if (!_inRange(date)) continue;
      unawaited(_probeDay(_dateOnly(date)));
    }
  }

  /// The cached answer for [normalized], the in-flight probe, or a fresh one.
  /// A failed probe answers true (optimistic), matching the render contract.
  Future<bool> _probeDay(DateTime normalized) {
    final cached = _daySelectable[normalized];
    if (cached != null) return Future.value(cached);
    final pending = _pendingProbes[normalized];
    if (pending != null) return pending;
    final probe =
        Future<bool>.sync(() => widget.selectableDatePredicate!(normalized))
            .then((selectable) {
              if (mounted) {
                setState(() {
                  _pendingProbes.remove(normalized);
                  _daySelectable[normalized] = selectable;
                });
              }
              return selectable;
            })
            .catchError((Object _) {
              if (mounted) {
                setState(() {
                  _pendingProbes.remove(normalized);
                  _daySelectable[normalized] = true;
                });
              }
              return true;
            });
    _pendingProbes[normalized] = probe;
    return probe;
  }

  bool _inRange(DateTime day) {
    final normalized = _dateOnly(day);
    final first = _dateOnly(widget.firstDate);
    final last = _dateOnly(widget.lastDate);
    return !normalized.isBefore(first) && !normalized.isAfter(last);
  }

  /// A day is pickable only when it is in range and the predicate has not
  /// proven it unselectable. Unknown days stay pickable.
  bool _isDayEnabled(DateTime day) =>
      _inRange(day) && (_daySelectable[_dateOnly(day)] ?? true);

  DateTime? get _validSelectedDate {
    final selected = _selectedDate;
    if (selected == null) return null;
    final normalized = _dateOnly(selected);
    if (normalized.year != _shownMonth.year ||
        normalized.month != _shownMonth.month) {
      return null;
    }
    return _isDayEnabled(normalized) ? normalized : null;
  }

  void _shift(int months) {
    setState(() {
      final nextMonth = DateTime(_shownMonth.year, _shownMonth.month + months);
      _shownMonth = nextMonth;
      final selected = _selectedDate;
      if (selected != null) {
        final daysInNext = DateTime(nextMonth.year, nextMonth.month + 1, 0).day;
        final clampedDay = selected.day <= daysInNext
            ? selected.day
            : daysInNext;
        final candidate = DateTime(nextMonth.year, nextMonth.month, clampedDay);
        _selectedDate = _inRange(candidate) ? candidate : null;
      }
    });
    _evaluateMonth();
  }

  Future<void> _confirm() async {
    if (_confirming) return;
    final target = _validSelectedDate;
    if (target == null) return;
    // An unproven day may still be empty: never confirm it on optimism alone.
    // Await the shared probe (no second query) and drop the confirm when the
    // day turns out unselectable or the selection moved while it was in flight.
    if (widget.selectableDatePredicate != null &&
        _daySelectable[target] != true) {
      _confirming = true;
      final selectable = await _probeDay(target);
      _confirming = false;
      if (!mounted || !selectable || _validSelectedDate != target) return;
    }
    if (!mounted) return;
    Navigator.of(context).pop(target);
  }

  List<String> _weekdayLabels(BuildContext context) {
    final appLocale = Localizations.maybeLocaleOf(context);
    final locale = appLocale == null
        ? null
        : AppLocalizations.intlLocaleFor(appLocale);
    try {
      final formatter = DateFormat.E(locale);
      final monday = DateTime.utc(2024); // 2024-01-01 is a Monday.
      return [
        for (var day = 0; day < 7; day++)
          formatter.format(monday.add(Duration(days: day))),
      ];
    } catch (_) {
      return [
        AppStrings.t(AppStringKeys.businessSettingsMonday),
        AppStrings.t(AppStringKeys.businessSettingsTuesday),
        AppStrings.t(AppStringKeys.businessSettingsWednesday),
        AppStrings.t(AppStringKeys.businessSettingsThursday),
        AppStrings.t(AppStringKeys.businessSettingsFriday),
        AppStrings.t(AppStringKeys.businessSettingsSaturday),
        AppStrings.t(AppStringKeys.businessSettingsSunday),
      ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final cancel = AppStrings.t(AppStringKeys.confirmCancel);
    final ok = AppStrings.t(AppStringKeys.confirmOk);
    final weekdays = _weekdayLabels(context);
    return AppDialogSurface(
      title: widget.title,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _MonthChevron(
                key: const ValueKey('appDatePickerPrevMonth'),
                icon: HeroAppIcons.chevronLeft,
                onTap: () => _shift(-1),
              ),
              Expanded(
                child: Text(
                  '${_shownMonth.year} · ${_shownMonth.month}',
                  textAlign: TextAlign.center,
                  style: AppTextStyle.bodyLarge(
                    c.dialogText,
                    weight: AppTextWeight.semibold,
                  ),
                ),
              ),
              _MonthChevron(
                key: const ValueKey('appDatePickerNextMonth'),
                icon: HeroAppIcons.chevronRight,
                onTap: () => _shift(1),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              for (final label in weekdays)
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    textAlign: TextAlign.center,
                    style: AppTextStyle.caption(c.textTertiary),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          _buildGrid(c),
        ],
      ),
      actions: [
        AppDialogAction(
          label: cancel,
          onTap: () => Navigator.of(context).pop(),
        ),
        AppDialogAction(
          key: const ValueKey('appDatePickerConfirm'),
          label: ok,
          primary: true,
          onTap: () => unawaited(_confirm()),
        ),
      ],
    );
  }

  Widget _buildGrid(AppColors c) {
    final first = DateTime(_shownMonth.year, _shownMonth.month);
    final leadingBlanks = first.weekday - 1; // Monday-first grid.
    final dayCount = DateTime(_shownMonth.year, _shownMonth.month + 1, 0).day;
    final validSelected = _validSelectedDate;
    final rows = <Widget>[];
    var cells = <Widget>[];
    for (var i = 0; i < leadingBlanks; i++) {
      cells.add(const Expanded(child: SizedBox.shrink()));
    }
    for (var day = 1; day <= dayCount; day++) {
      final date = DateTime(_shownMonth.year, _shownMonth.month, day);
      final enabled = _isDayEnabled(date);
      final selected =
          enabled && validSelected != null && validSelected.day == day;
      cells.add(
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: enabled ? () => setState(() => _selectedDate = date) : null,
            child: SizedBox.square(
              dimension: 34,
              child: Center(
                child: Container(
                  width: 30,
                  height: 30,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected ? AppTheme.brand : null,
                  ),
                  child: Text(
                    '$day',
                    style: AppTextStyle.bodyLarge(
                      selected
                          ? const Color(0xFFFFFFFF)
                          : enabled
                          ? c.dialogText
                          : c.textTertiary.withValues(alpha: 0.4),
                      weight: selected ? AppTextWeight.semibold : null,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      if (cells.length == 7) {
        rows.add(Row(children: cells));
        cells = <Widget>[];
      }
    }
    if (cells.isNotEmpty) {
      while (cells.length < 7) {
        cells.add(const Expanded(child: SizedBox.shrink()));
      }
      rows.add(Row(children: cells));
    }
    return Column(children: rows);
  }
}

class _MonthChevron extends StatelessWidget {
  const _MonthChevron({super.key, required this.icon, required this.onTap});

  final AppIconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AppInteractiveSurface(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: SizedBox.square(
        dimension: 30,
        child: Center(
          child: AppIcon(icon, size: AppIconSize.xs, color: c.textSecondary),
        ),
      ),
    );
  }
}
