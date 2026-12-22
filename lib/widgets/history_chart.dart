import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import '../models/resort.dart';
import '../theme/app_theme.dart';

enum _ChartMetric { snowDepth, kmOpen, pistesOpen }

class HistoryChart extends StatefulWidget {
  final Resort resort;
  final VoidCallback? onTapHaptic;

  const HistoryChart({
    super.key,
    required this.resort,
    this.onTapHaptic,
  });

  @override
  State<HistoryChart> createState() => _HistoryChartState();
}

class _HistoryChartState extends State<HistoryChart> {
  _ChartMetric _metric = _ChartMetric.snowDepth;
  int? _selectedIndex;

  double _valueFor(HistoryPoint pt) {
    switch (_metric) {
      case _ChartMetric.snowDepth:
        return pt.snowDepthCm.toDouble();
      case _ChartMetric.kmOpen:
        return pt.kmOpen;
      case _ChartMetric.pistesOpen:
        return pt.pistesOpen.toDouble();
    }
  }

  String _unit() {
    switch (_metric) {
      case _ChartMetric.snowDepth:
        return 'cm';
      case _ChartMetric.kmOpen:
        return 'km';
      case _ChartMetric.pistesOpen:
        return 'pistas';
    }
  }

  String _formatDate(int daysAgo) {
    if (daysAgo == 0) return 'Hoy';
    if (daysAgo == 1) return 'Ayer';
    final d = DateTime.now().subtract(Duration(days: daysAgo));
    const months = ['Ene', 'Feb', 'Mar', 'Abr', 'May', 'Jun', 'Jul', 'Ago', 'Sep', 'Oct', 'Nov', 'Dic'];
    return '${d.day} ${months[d.month - 1]}';
  }

  String _formatVal(double v) {
    if (_metric == _ChartMetric.kmOpen) {
      return v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);
    }
    return v.round().toString();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    final data = widget.resort.history30d;
    if (data.isEmpty) return const SizedBox.shrink();

    final idx = (_selectedIndex ?? (data.length - 1)).clamp(0, data.length - 1);
    final activePt = data[idx];
    final firstVal = _valueFor(data.first);
    final lastVal = _valueFor(data.last);
    final delta = lastVal - firstVal;
    final deltaStr = '${delta >= 0 ? '+' : ''}${_formatVal(delta)} ${_unit()}';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _metricTab('Espesor (cm)', _ChartMetric.snowDepth),
              const SizedBox(width: 6),
              _metricTab('Km abiertos', _ChartMetric.kmOpen),
              const SizedBox(width: 6),
              _metricTab('Pistas', _ChartMetric.pistesOpen),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${_formatDate(activePt.daysAgo)}${activePt.snowfallCm > 0 ? ' · Nevada +${activePt.snowfallCm} cm' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: monoStyle(context, size: 10.5, color: p.textMuted),
                    ),
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(
                            _formatVal(_valueFor(activePt)),
                            style: monoStyle(context, size: 24, weight: FontWeight.w700),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _unit(),
                            style: monoStyle(context, size: 12, color: p.textSecondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    'Últimos 30 días',
                    style: TextStyle(fontSize: 10, color: p.textMuted),
                  ),
                  const SizedBox(height: 2),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: p.surface2,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: p.borderStrong),
                    ),
                    child: Text(
                      deltaStr,
                      style: monoStyle(context, size: 10.5, weight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              void updateTouch(Offset pos) {
                final norm = (pos.dx / constraints.maxWidth).clamp(0.0, 1.0);
                final nextIdx = (norm * (data.length - 1)).round();
                if (nextIdx != _selectedIndex) {
                  setState(() => _selectedIndex = nextIdx);
                }
              }

              return GestureDetector(
                onTapDown: (d) {
                  widget.onTapHaptic?.call();
                  updateTouch(d.localPosition);
                },
                onHorizontalDragUpdate: (d) => updateTouch(d.localPosition),
                child: SizedBox(
                  height: 148,
                  width: double.infinity,
                  child: CustomPaint(
                    painter: _HistoryChartPainter(
                      data: data,
                      values: data.map(_valueFor).toList(),
                      selectedIndex: idx,
                      palette: p,
                    ),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Espesor: ${activePt.snowDepthCm} cm · Km: ${activePt.kmOpen == activePt.kmOpen.roundToDouble() ? activePt.kmOpen.toInt() : activePt.kmOpen.toStringAsFixed(1)} · Pistas: ${activePt.pistesOpen}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle(context, size: 10, color: p.textSecondary),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _metric == _ChartMetric.snowDepth
                    ? (!activePt.isEstimated
                        ? 'Oficial'
                        : (widget.resort.hasRealHistory30d ? 'Meteo 30d' : 'Desliza'))
                    : _metric == _ChartMetric.kmOpen
                        ? ((activePt.isEstimated || activePt.kmEstimated) ? 'Estimado' : 'Oficial')
                        : (activePt.isEstimated ? 'Estimado' : 'Oficial'),
                style: TextStyle(fontSize: 10, color: p.textMuted),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _metricTab(String label, _ChartMetric m) {
    final p = context.cota;
    final active = _metric == m;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          widget.onTapHaptic?.call();
          setState(() => _metric = m);
        },
        child: Container(
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? p.accent : p.bg,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? p.accent : p.border),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active ? p.accentInk : p.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _HistoryChartPainter extends CustomPainter {
  final List<HistoryPoint> data;
  final List<double> values;
  final int selectedIndex;
  final CotaPalette palette;

  _HistoryChartPainter({
    required this.data,
    required this.values,
    required this.selectedIndex,
    required this.palette,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;

    const topPad = 14.0;
    const botPad = 20.0;
    final chartH = size.height - topPad - botPad;

    final minV = values.reduce(math.min);
    final maxV = values.reduce(math.max);
    final span = math.max(1.0, maxV - minV);
    final padMin = math.max(0.0, minV - span * 0.12);
    final padMax = maxV + span * 0.12;
    final effSpan = math.max(1.0, padMax - padMin);

    final gridPaint = Paint()
      ..color = palette.border
      ..strokeWidth = 0.8;
    for (int g = 0; g <= 3; g++) {
      final y = topPad + (g / 3) * chartH;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final maxSnow = data.map((e) => e.snowfallCm).reduce(math.max);
    if (maxSnow > 0) {
      final barPaint = Paint()
        ..color = palette.textSecondary.withValues(alpha: 0.28)
        ..strokeWidth = 3.0
        ..strokeCap = StrokeCap.round;
      for (int i = 0; i < data.length; i++) {
        if (data[i].snowfallCm <= 0) continue;
        final x = (i / (data.length - 1)) * size.width;
        final bh = (data[i].snowfallCm / maxSnow) * (chartH * 0.28);
        canvas.drawLine(
          Offset(x, topPad + chartH),
          Offset(x, topPad + chartH - bh),
          barPaint,
        );
      }
    }

    final points = <Offset>[];
    for (int i = 0; i < values.length; i++) {
      final x = (i / (values.length - 1)) * size.width;
      final norm = (values[i] - padMin) / effSpan;
      final y = topPad + chartH - norm * chartH;
      points.add(Offset(x, y));
    }

    final linePath = Path()..moveTo(points.first.dx, points.first.dy);
    for (int i = 1; i < points.length; i++) {
      final prev = points[i - 1];
      final cur = points[i];
      final midX = (prev.dx + cur.dx) / 2;
      linePath.cubicTo(midX, prev.dy, midX, cur.dy, cur.dx, cur.dy);
    }

    final fillPath = Path.from(linePath)
      ..lineTo(size.width, topPad + chartH)
      ..lineTo(0, topPad + chartH)
      ..close();

    canvas.drawPath(
      fillPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            palette.accent.withValues(alpha: palette.isDark ? 0.20 : 0.14),
            palette.accent.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromLTWH(0, topPad, size.width, chartH)),
    );

    canvas.drawPath(
      linePath,
      Paint()
        ..color = palette.accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round,
    );

    final sel = points[selectedIndex];
    canvas.drawLine(
      Offset(sel.dx, topPad),
      Offset(sel.dx, topPad + chartH),
      Paint()
        ..color = palette.borderStrong
        ..strokeWidth = 1.0,
    );
    canvas.drawCircle(sel, 5.5, Paint()..color = palette.accent);
    canvas.drawCircle(sel, 2.5, Paint()..color = palette.accentInk);

    _drawAxisLabel(canvas, '-30 d', Offset(0, size.height - 13), TextAlign.left);
    _drawAxisLabel(canvas, '-15 d', Offset(size.width * 0.5 - 16, size.height - 13), TextAlign.center);
    _drawAxisLabel(canvas, 'Hoy', Offset(size.width - 24, size.height - 13), TextAlign.right);
  }

  void _drawAxisLabel(Canvas canvas, String text, Offset pos, TextAlign align) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 9.5,
          color: palette.textMuted,
        ),
      ),
      textDirection: TextDirection.ltr,
      textAlign: align,
    )..layout();
    tp.paint(canvas, pos);
  }

  @override
  bool shouldRepaint(covariant _HistoryChartPainter oldDelegate) =>
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.values != values ||
      oldDelegate.palette != palette;
}
