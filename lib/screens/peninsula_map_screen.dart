import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';
import '../models/resort.dart';
import '../services/app_controller.dart';
import '../theme/app_theme.dart';

enum _MapFilter { all, favorites, snowing, forecast3d, roads }

class PeninsulaMapScreen extends StatefulWidget {
  final AppController controller;
  final void Function(Resort resort) onOpenResort;

  const PeninsulaMapScreen({
    super.key,
    required this.controller,
    required this.onOpenResort,
  });

  @override
  State<PeninsulaMapScreen> createState() => _PeninsulaMapScreenState();
}

class _PeninsulaMapScreenState extends State<PeninsulaMapScreen> {
  final TransformationController _transform = TransformationController();
  _MapFilter _filter = _MapFilter.all;
  Resort? _selected;

  static const double _minLon = -9.6;
  static const double _maxLon = 3.8;
  static const double _minLat = 35.7;
  static const double _maxLat = 44.1;

  Offset _project(double lat, double lon, Size size) {
    final x = ((lon - _minLon) / (_maxLon - _minLon)) * size.width;
    final y = (1.0 - (lat - _minLat) / (_maxLat - _minLat)) * size.height;
    return Offset(x, y);
  }

  List<Resort> _filteredResorts() {
    final list = widget.controller.resorts;
    switch (_filter) {
      case _MapFilter.favorites:
        return list.where((r) => widget.controller.isFavorite(r.id)).toList();
      case _MapFilter.snowing:
        return list.where((r) => r.isSnowingNow).toList();
      case _MapFilter.forecast3d:
        return list.where((r) => r.forecastNext3dCm >= 10).toList();
      case _MapFilter.roads:
        return list.where((r) => r.worstRoadStatus != 'open').toList();
      case _MapFilter.all:
        return list;
    }
  }

  void _zoomToPyrenees(Size canvasSize) {
    widget.controller.triggerTapFeedback();
    final center = _project(42.55, 0.8, canvasSize);
    const scale = 2.6;
    final dx = canvasSize.width / 2 - center.dx * scale;
    final dy = canvasSize.height / 2 - center.dy * scale;
    _transform.value = Matrix4.identity()
      ..setTranslationRaw(dx, dy, 0)
      ..scaleByDouble(scale, scale, 1.0, 1.0);
  }

  void _resetZoom() {
    widget.controller.triggerTapFeedback();
    _transform.value = Matrix4.identity();
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final p = context.cota;
        final visibleResorts = _filteredResorts();
        final snowingCount = widget.controller.resorts.where((r) => r.isSnowingNow).length;

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 0,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Mapa España · Andorra',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.textPrimary),
                ),
                Text(
                  '${visibleResorts.length} estaciones · $snowingCount nevando ahora',
                  style: monoStyle(context, size: 10.5, color: p.textMuted),
                ),
              ],
            ),
            actions: [
              IconButton(
                tooltip: 'Centrar mapa',
                onPressed: _resetZoom,
                icon: Icon(Icons.my_location_rounded, size: 20, color: p.textSecondary),
              ),
            ],
          ),
          body: Column(
            children: [
              SizedBox(
                height: 44,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  children: [
                    _filterChip('Todas (${widget.controller.resorts.length})', _MapFilter.all),
                    _filterChip('Favoritos', _MapFilter.favorites),
                    _filterChip('Nevando ($snowingCount)', _MapFilter.snowing),
                    _filterChip('Prev. 3d ≥10cm', _MapFilter.forecast3d),
                    _filterChip('Carreteras', _MapFilter.roads),
                  ],
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final mapSize = Size(constraints.maxWidth, constraints.maxHeight);
                    return Stack(
                      children: [
                        Container(
                          color: p.bg,
                          child: InteractiveViewer(
                            transformationController: _transform,
                            minScale: 1.0,
                            maxScale: 5.5,
                            boundaryMargin: const EdgeInsets.all(60),
                            child: SizedBox(
                              width: mapSize.width,
                              height: mapSize.height,
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  CustomPaint(
                                    size: mapSize,
                                    painter: _IberiaMapPainter(
                                      palette: p,
                                      project: (lat, lon) => _project(lat, lon, mapSize),
                                    ),
                                  ),
                                  for (final r in visibleResorts) _buildPin(r, mapSize, p),
                                ],
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          top: 12,
                          right: 12,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              _mapFloatingPill(
                                label: 'Zoom Pirineos',
                                icon: Icons.zoom_in_map_rounded,
                                onTap: () => _zoomToPyrenees(mapSize),
                              ),
                              const SizedBox(height: 6),
                              _mapFloatingPill(
                                label: 'Península',
                                icon: Icons.public_rounded,
                                onTap: _resetZoom,
                              ),
                            ],
                          ),
                        ),
                        Positioned(
                          top: 12,
                          left: 12,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                            decoration: BoxDecoration(
                              color: p.surface.withValues(alpha: 0.9),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: p.border),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _filter == _MapFilter.forecast3d
                                      ? 'Etiqueta: +cm próximos 3 días'
                                      : _filter == _MapFilter.roads
                                          ? 'Etiqueta: estado carretera'
                                          : 'Etiqueta: espesor máx. (cm)',
                                  style: monoStyle(context, size: 9.5, color: p.textSecondary),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'Pellizca para zoom · Toca un pin',
                                  style: TextStyle(fontSize: 10, color: p.textMuted),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (_selected != null)
                          Positioned(
                            left: 14,
                            right: 14,
                            bottom: 14,
                            child: _buildSelectedCard(_selected!, p),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _filterChip(String label, _MapFilter f) {
    final p = context.cota;
    final active = _filter == f;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: GestureDetector(
        onTap: () {
          widget.controller.triggerTapFeedback();
          setState(() {
            _filter = f;
            _selected = null;
          });
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? p.accent : p.surface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? p.accent : p.border),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active ? p.accentInk : p.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _mapFloatingPill({
    required String label,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    final p = context.cota;
    return Material(
      color: p.surface.withValues(alpha: 0.92),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: p.borderStrong),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: p.textPrimary),
              const SizedBox(width: 5),
              Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: p.textPrimary)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPin(Resort r, Size mapSize, CotaPalette p) {
    final pos = _project(r.lat, r.lon, mapSize);
    final isSelected = _selected?.id == r.id;
    final isFav = widget.controller.isFavorite(r.id);

    String tag;
    if (_filter == _MapFilter.forecast3d) {
      tag = '+${r.forecastNext3dCm}';
    } else if (_filter == _MapFilter.roads) {
      tag = r.worstRoadStatus == 'closed'
          ? 'X'
          : r.worstRoadStatus == 'chains'
              ? 'CAD'
              : '!';
    } else {
      tag = '${r.snowDepthMax}';
    }

    final bool bright = isSelected || r.isSnowingNow || isFav;

    return Positioned(
      left: pos.dx - 18,
      top: pos.dy - 14,
      child: GestureDetector(
        onTap: () {
          widget.controller.triggerTapFeedback();
          setState(() => _selected = r);
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: EdgeInsets.symmetric(horizontal: isSelected ? 7 : 5, vertical: isSelected ? 4 : 2.5),
          decoration: BoxDecoration(
            color: bright ? p.accent : p.surface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: isSelected ? p.accent : (bright ? p.accent : p.borderStrong),
              width: isSelected ? 2 : 1,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: p.isDark ? 0.55 : 0.18),
                blurRadius: isSelected ? 10 : 4,
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (r.isSnowingNow)
                Padding(
                  padding: const EdgeInsets.only(right: 3),
                  child: Icon(
                    Icons.ac_unit_rounded,
                    size: 9,
                    color: bright ? p.accentInk : p.textPrimary,
                  ),
                ),
              Text(
                tag,
                style: monoStyle(
                  context,
                  size: isSelected ? 10 : 8.5,
                  weight: FontWeight.w700,
                  color: bright ? p.accentInk : p.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSelectedCard(Resort r, CotaPalette p) {
    final kmStr = r.kmOpen == r.kmOpen.roundToDouble()
        ? r.kmOpen.toInt().toString()
        : r.kmOpen.toStringAsFixed(1);
    final kmTotStr = r.kmTotal == r.kmTotal.roundToDouble()
        ? r.kmTotal.toInt().toString()
        : r.kmTotal.toStringAsFixed(1);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: p.borderStrong),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: p.isDark ? 0.65 : 0.14),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(11),
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: SvgPicture.asset(r.logo),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            r.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: p.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          r.country.toUpperCase(),
                          style: monoStyle(context, size: 9.5, color: p.textMuted),
                        ),
                      ],
                    ),
                    Text(
                      r.location,
                      style: TextStyle(fontSize: 12, color: p.textSecondary),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: () => setState(() => _selected = null),
                icon: Icon(Icons.close_rounded, size: 18, color: p.textMuted),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _miniStat('Espesor', '${r.snowDepthMax} cm'),
              _miniStat('Prev. 3d', '+${r.forecastNext3dCm} cm'),
              _miniStat('Km', '$kmStr/$kmTotStr'),
              _miniStat('Temp', '${r.temp.current}°C'),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 40,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: p.accent,
                foregroundColor: p.accentInk,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                elevation: 0,
              ),
              onPressed: () => widget.onOpenResort(r),
              child: const Text(
                'Abrir estación · Mapa 3D y Webcams',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniStat(String label, String val) {
    final p = context.cota;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 10, color: p.textMuted)),
        const SizedBox(height: 2),
        Text(val, style: monoStyle(context, size: 12.5, weight: FontWeight.w600)),
      ],
    );
  }
}

class _IberiaMapPainter extends CustomPainter {
  final CotaPalette palette;
  final Offset Function(double lat, double lon) project;

  _IberiaMapPainter({required this.palette, required this.project});

  static const List<List<double>> _iberiaOutline = [
    [43.40, -8.40], [43.78, -7.85], [43.55, -6.50], [43.55, -5.65],
    [43.46, -3.80], [43.35, -2.95], [43.36, -1.78], [43.00, -0.75],
    [42.72, 0.60], [42.55, 1.55], [42.43, 3.16], [41.80, 3.05],
    [41.38, 2.18], [41.10, 1.25], [40.70, 0.85], [39.95, 0.00],
    [39.45, -0.32], [38.75, 0.18], [38.35, -0.48], [37.60, -0.98],
    [37.40, -1.60], [36.82, -2.10], [36.72, -3.50], [36.50, -4.60],
    [36.01, -5.60], [36.52, -6.28], [37.20, -7.40], [37.05, -8.98],
    [38.70, -9.45], [40.20, -8.90], [41.85, -8.88], [42.85, -9.25],
    [43.40, -8.40],
  ];

  static const List<List<double>> _portugalBorder = [
    [41.85, -8.85], [41.98, -7.15], [41.55, -6.20], [40.25, -6.88],
    [39.00, -7.05], [38.15, -7.15], [37.20, -7.40],
  ];

  static const List<List<List<double>>> _mountainRanges = [
    [[43.05, -1.2], [42.82, -0.45], [42.68, 0.65], [42.55, 1.55], [42.42, 2.40]],
    [[43.05, -6.8], [43.06, -5.4], [43.10, -4.2], [43.16, -3.4]],
    [[42.25, -3.1], [41.85, -2.5], [40.50, -1.2], [40.10, -0.6]],
    [[40.35, -5.8], [40.78, -4.2], [41.15, -3.4]],
    [[37.05, -3.65], [37.12, -3.00], [37.15, -2.55]],
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = palette.border
      ..strokeWidth = 0.6;
    for (double lon = -8; lon <= 3; lon += 2) {
      canvas.drawLine(project(44.1, lon), project(35.7, lon), gridPaint);
    }
    for (double lat = 36; lat <= 44; lat += 2) {
      canvas.drawLine(project(lat, -9.6), project(lat, 3.8), gridPaint);
    }

    final landPath = Path();
    for (int i = 0; i < _iberiaOutline.length; i++) {
      final pt = project(_iberiaOutline[i][0], _iberiaOutline[i][1]);
      if (i == 0) {
        landPath.moveTo(pt.dx, pt.dy);
      } else {
        landPath.lineTo(pt.dx, pt.dy);
      }
    }
    landPath.close();

    canvas.drawPath(landPath, Paint()..color = palette.surface);
    canvas.drawPath(
      landPath,
      Paint()
        ..color = palette.borderStrong
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );

    final borderPath = Path();
    for (int i = 0; i < _portugalBorder.length; i++) {
      final pt = project(_portugalBorder[i][0], _portugalBorder[i][1]);
      if (i == 0) {
        borderPath.moveTo(pt.dx, pt.dy);
      } else {
        borderPath.lineTo(pt.dx, pt.dy);
      }
    }
    canvas.drawPath(
      borderPath,
      Paint()
        ..color = palette.border
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    final rangePaint = Paint()
      ..color = palette.textMuted.withValues(alpha: 0.28)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    for (final range in _mountainRanges) {
      final rp = Path();
      for (int i = 0; i < range.length; i++) {
        final pt = project(range[i][0], range[i][1]);
        if (i == 0) {
          rp.moveTo(pt.dx, pt.dy);
        } else {
          rp.lineTo(pt.dx, pt.dy);
        }
      }
      canvas.drawPath(rp, rangePaint);
    }

    _drawLabel(canvas, 'PIRINEOS · ANDORRA', project(43.22, 0.8));
    _drawLabel(canvas, 'CANTÁBRICA', project(43.45, -5.2));
    _drawLabel(canvas, 'SIST. CENTRAL', project(40.55, -4.6));
    _drawLabel(canvas, 'SIST. IBÉRICO', project(41.25, -1.6));
    _drawLabel(canvas, 'SIERRA NEVADA', project(36.68, -3.2));
  }

  void _drawLabel(Canvas canvas, String text, Offset pos) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 8,
          fontWeight: FontWeight.w600,
          letterSpacing: 1.0,
          color: palette.textMuted.withValues(alpha: 0.72),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(pos.dx - tp.width / 2, pos.dy - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _IberiaMapPainter oldDelegate) => oldDelegate.palette != palette;
}
