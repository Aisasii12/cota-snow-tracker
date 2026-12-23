import 'package:material_ui/material_ui.dart';
import '../services/forfait_service.dart';
import '../theme/app_theme.dart';

/// Selector de fecha de nacimiento en formato Día / Mes / Año (DD/MM/AAAA).
Future<DateTime?> showCotaBirthDatePicker(
  BuildContext context, {
  DateTime? initialDate,
}) {
  return showModalBottomSheet<DateTime>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _CotaBirthDateSheet(initialDate: initialDate),
  );
}

class _CotaBirthDateSheet extends StatefulWidget {
  final DateTime? initialDate;

  const _CotaBirthDateSheet({this.initialDate});

  @override
  State<_CotaBirthDateSheet> createState() => _CotaBirthDateSheetState();
}

class _CotaBirthDateSheetState extends State<_CotaBirthDateSheet> {
  static const int _minYear = 1930;
  static const List<String> _months = [
    'Ene', 'Feb', 'Mar', 'Abr', 'May', 'Jun',
    'Jul', 'Ago', 'Sep', 'Oct', 'Nov', 'Dic',
  ];

  late final int _maxYear;
  late int _day;
  late int _month;
  late int _year;

  late final FixedExtentScrollController _dayCtrl;
  late final FixedExtentScrollController _monthCtrl;
  late final FixedExtentScrollController _yearCtrl;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _maxYear = now.year;
    final init = widget.initialDate ?? DateTime(now.year - 25, 1, 1);
    _year = init.year.clamp(_minYear, _maxYear);
    _month = init.month.clamp(1, 12);
    _day = init.day.clamp(1, _daysInMonth(_year, _month));
    _clampToToday();

    _dayCtrl = FixedExtentScrollController(initialItem: _day - 1);
    _monthCtrl = FixedExtentScrollController(initialItem: _month - 1);
    _yearCtrl = FixedExtentScrollController(initialItem: _maxYear - _year);
  }

  @override
  void dispose() {
    _dayCtrl.dispose();
    _monthCtrl.dispose();
    _yearCtrl.dispose();
    super.dispose();
  }

  int _daysInMonth(int year, int month) => DateTime(year, month + 1, 0).day;

  void _clampToToday() {
    final now = DateTime.now();
    final maxD = _daysInMonth(_year, _month);
    if (_day > maxD) _day = maxD;
    if (_year == now.year) {
      if (_month > now.month) _month = now.month;
      if (_month == now.month && _day > now.day) _day = now.day;
    }
  }

  void _syncControllersIfClamped() {
    final prevDay = _day;
    final prevMonth = _month;
    _clampToToday();
    if (_month != prevMonth && _monthCtrl.hasClients) {
      _monthCtrl.jumpToItem(_month - 1);
    }
    if (_day != prevDay && _dayCtrl.hasClients) {
      _dayCtrl.jumpToItem(_day - 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    final selected = DateTime(_year, _month, _day);
    final age = ForfaitService.calculateAge(selected);
    final daysCount = _daysInMonth(_year, _month);
    final yearsCount = (_maxYear - _minYear) + 1;
    final preview =
        '${_day.toString().padLeft(2, '0')} / ${_month.toString().padLeft(2, '0')} / $_year';

    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: p.borderStrong),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: p.borderStrong,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Fecha de nacimiento',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          color: p.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$preview · $age años',
                        style: monoStyle(context, size: 11.5, color: p.textSecondary),
                      ),
                    ],
                  ),
                ),
                Text(
                  'DD / MM / AAAA',
                  style: monoStyle(context, size: 9.5, color: p.textMuted),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Center(
                    child: Text('DÍA', style: monoStyle(context, size: 9.5, color: p.textMuted)),
                  ),
                ),
                Expanded(
                  child: Center(
                    child: Text('MES', style: monoStyle(context, size: 9.5, color: p.textMuted)),
                  ),
                ),
                Expanded(
                  child: Center(
                    child: Text('AÑO', style: monoStyle(context, size: 9.5, color: p.textMuted)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 168,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  IgnorePointer(
                    child: Container(
                      height: 38,
                      decoration: BoxDecoration(
                        color: p.surface2,
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(color: p.borderStrong),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: _wheel(
                          controller: _dayCtrl,
                          itemCount: daysCount,
                          labelBuilder: (i) => (i + 1).toString().padLeft(2, '0'),
                          selectedIndex: _day - 1,
                          onChanged: (i) {
                            setState(() {
                              _day = i + 1;
                              _syncControllersIfClamped();
                            });
                          },
                        ),
                      ),
                      Expanded(
                        child: _wheel(
                          controller: _monthCtrl,
                          itemCount: 12,
                          labelBuilder: (i) => _months[i],
                          selectedIndex: _month - 1,
                          onChanged: (i) {
                            setState(() {
                              _month = i + 1;
                              _syncControllersIfClamped();
                            });
                          },
                        ),
                      ),
                      Expanded(
                        child: _wheel(
                          controller: _yearCtrl,
                          itemCount: yearsCount,
                          labelBuilder: (i) => '${_maxYear - i}',
                          selectedIndex: _maxYear - _year,
                          onChanged: (i) {
                            setState(() {
                              _year = _maxYear - i;
                              _syncControllersIfClamped();
                            });
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: p.textPrimary,
                      side: BorderSide(color: p.borderStrong),
                      minimumSize: const Size.fromHeight(42),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Cancelar'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: p.accent,
                      foregroundColor: p.accentInk,
                      elevation: 0,
                      minimumSize: const Size.fromHeight(42),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: () => Navigator.of(context).pop(DateTime(_year, _month, _day)),
                    child: const Text('Guardar', style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _wheel({
    required FixedExtentScrollController controller,
    required int itemCount,
    required String Function(int) labelBuilder,
    required int selectedIndex,
    required ValueChanged<int> onChanged,
  }) {
    final p = context.cota;
    return ListWheelScrollView.useDelegate(
      controller: controller,
      itemExtent: 38,
      perspective: 0.003,
      diameterRatio: 1.5,
      physics: const FixedExtentScrollPhysics(),
      onSelectedItemChanged: onChanged,
      childDelegate: ListWheelChildBuilderDelegate(
        childCount: itemCount,
        builder: (context, idx) {
          final active = idx == selectedIndex;
          return Center(
            child: Text(
              labelBuilder(idx),
              style: monoStyle(
                context,
                size: active ? 15.5 : 13,
                weight: active ? FontWeight.w700 : FontWeight.w500,
                color: active ? p.textPrimary : p.textMuted,
              ),
            ),
          );
        },
      ),
    );
  }
}