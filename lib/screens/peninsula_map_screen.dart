import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import '../models/resort.dart';
import '../services/app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/resort_logo.dart';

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
  double _currentScale = 1.0;

  static const double _minLon = -9.9;
  static const double _maxLon = 4.6;
  static const double _minLat = 35.4;
  static const double _maxLat = 44.3;
  static const double _cosMidLat = 0.766;
  static const double _maxMapScale = 18.0;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransformChanged);
  }

  void _onTransformChanged() {
    final s = _transform.value.getMaxScaleOnAxis();
    if ((s - _currentScale).abs() > 0.04) {
      setState(() => _currentScale = s);
    }
  }

  @override
  void dispose() {
    _transform.removeListener(_onTransformChanged);
    _transform.dispose();
    super.dispose();
  }

  Offset _project(double lat, double lon, Size size) {
    const geoW = (_maxLon - _minLon) * _cosMidLat;
    const geoH = _maxLat - _minLat;
    const pad = 16.0;
    final availW = math.max(1.0, size.width - pad * 2);
    final availH = math.max(1.0, size.height - pad * 2);
    final scale = math.min(availW / geoW, availH / geoH);

    final mapPxW = geoW * scale;
    final mapPxH = geoH * scale;
    final offsetX = (size.width - mapPxW) / 2.0;
    final offsetY = (size.height - mapPxH) / 2.0;

    final x = offsetX + (lon - _minLon) * _cosMidLat * scale;
    final y = offsetY + (_maxLat - lat) * scale;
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

  void _zoomToRegion(Size canvasSize, double lat, double lon, double scale) {
    widget.controller.triggerTapFeedback();
    final clamped = scale.clamp(1.0, _maxMapScale);
    final center = _project(lat, lon, canvasSize);
    final dx = canvasSize.width / 2 - center.dx * clamped;
    final dy = canvasSize.height / 2 - center.dy * clamped;
    _transform.value = Matrix4.identity()
      ..setTranslationRaw(dx, dy, 0)
      ..scaleByDouble(clamped, clamped, 1.0, 1.0);
  }

  void _stepZoom(Size canvasSize, double factor) {
    widget.controller.triggerTapFeedback();
    final cur = _transform.value;
    final oldScale = cur.getMaxScaleOnAxis();
    final newScale = (oldScale * factor).clamp(1.0, _maxMapScale);
    if ((newScale - oldScale).abs() < 0.01) return;

    final tx = cur.storage[12];
    final ty = cur.storage[13];
    // Preserve current screen center point in map space
    final mapCenterX = (canvasSize.width / 2 - tx) / oldScale;
    final mapCenterY = (canvasSize.height / 2 - ty) / oldScale;
    final newTx = canvasSize.width / 2 - mapCenterX * newScale;
    final newTy = canvasSize.height / 2 - mapCenterY * newScale;

    _transform.value = Matrix4.identity()
      ..setTranslationRaw(newTx, newTy, 0)
      ..scaleByDouble(newScale, newScale, 1.0, 1.0);
  }

  void _resetZoom() {
    widget.controller.triggerTapFeedback();
    _transform.value = Matrix4.identity();
  }

  String _shortLabel(Resort r) {
    return r.name
        .replaceAll('Aramón ', '')
        .replaceAll('Espacio Nórdico ', '')
        .replaceAll('Puerto de ', '')
        .replaceAll('Sierra de Béjar · ', '');
  }

  /// Greedy 2D screen-space collision avoidance so marker name labels NEVER overlap.
  Set<String> _computeNonOverlappingLabels(List<Resort> resorts, Size mapSize) {
    final visible = <String>{};
    if (_currentScale < 2.2 && _selected == null) return visible;

    final prioritized = List<Resort>.from(resorts)
      ..sort((a, b) {
        if (_selected?.id == a.id) return -1;
        if (_selected?.id == b.id) return 1;
        final aFav = widget.controller.isFavorite(a.id) ? 1 : 0;
        final bFav = widget.controller.isFavorite(b.id) ? 1 : 0;
        if (aFav != bFav) return bFav.compareTo(aFav);
        final aSn = a.isSnowingNow ? 1 : 0;
        final bSn = b.isSnowingNow ? 1 : 0;
        if (aSn != bSn) return bSn.compareTo(aSn);
        return b.kmTotal.compareTo(a.kmTotal);
      });

    // Reserve screen-pixel boxes for all visible pin badges first (with small margin)
    final occupied = <Rect>[];
    for (final r in prioritized) {
      final pos = _project(r.lat, r.lon, mapSize) * _currentScale;
      occupied.add(Rect.fromCenter(center: pos, width: 34, height: 18));
    }

    for (final r in prioritized) {
      final isSel = _selected?.id == r.id;
      if (!isSel && _currentScale < 2.2) continue;

      final pos = _project(r.lat, r.lon, mapSize) * _currentScale;
      final text = _shortLabel(r);
      final labelW = (text.length * 5.6 + 14.0).clamp(38.0, 140.0);
      const labelH = 15.0;
      // Label placed neatly below the pin badge
      final rect = Rect.fromCenter(
        center: Offset(pos.dx, pos.dy + 19.0),
        width: labelW + 4.0,
        height: labelH + 3.0,
      );

      if (isSel) {
        visible.add(r.id);
        occupied.add(rect);
        continue;
      }

      bool collides = false;
      for (final other in occupied) {
        if (rect.overlaps(other)) {
          collides = true;
          break;
        }
      }
      if (!collides) {
        visible.add(r.id);
        occupied.add(rect);
      }
    }
    return visible;
  }

  String _metricLegendLabel() {
    switch (_filter) {
      case _MapFilter.forecast3d:
        return 'Número = +cm previstos en 3 días';
      case _MapFilter.roads:
        return 'CAD = Cadenas · ! = Hielo · X = Cerrado';
      default:
        return 'Número = espesor máx. (cm)';
    }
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
                  '${visibleResorts.length} estaciones · $snowingCount nevando · Zoom ${_currentScale.toStringAsFixed(1)}×',
                  style: monoStyle(context, size: 10, color: p.textMuted),
                ),
              ],
            ),
            actions: [
              IconButton(
                tooltip: 'Centrar península',
                onPressed: _resetZoom,
                icon: Icon(Icons.my_location_rounded, size: 20, color: p.textSecondary),
              ),
            ],
          ),
          body: Column(
            children: [
              SizedBox(
                height: 42,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
                  children: [
                    _filterChip('Todas (${widget.controller.resorts.length})', _MapFilter.all),
                    _filterChip('Favoritos', _MapFilter.favorites),
                    _filterChip('Nevando ($snowingCount)', _MapFilter.snowing),
                    _filterChip('Prev. 3d ≥10cm', _MapFilter.forecast3d),
                    _filterChip('Carreteras', _MapFilter.roads),
                  ],
                ),
              ),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                decoration: BoxDecoration(
                  color: p.surface,
                  border: Border.symmetric(horizontal: BorderSide(color: p.border)),
                ),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _legendPill(
                      context,
                      filled: true,
                      icon: Icons.ac_unit_rounded,
                      label: 'Nevando / Fav.',
                    ),
                    _legendPill(
                      context,
                      filled: false,
                      icon: null,
                      label: 'Estación',
                    ),
                    Text(
                      _metricLegendLabel(),
                      style: monoStyle(context, size: 9.5, color: p.textSecondary),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final mapSize = Size(constraints.maxWidth, constraints.maxHeight);
                    final labelIds = _computeNonOverlappingLabels(visibleResorts, mapSize);
                    // Draw selected pin last so it's always on top
                    final orderedPins = List<Resort>.from(visibleResorts)
                      ..sort((a, b) {
                        if (_selected?.id == a.id) return 1;
                        if (_selected?.id == b.id) return -1;
                        return 0;
                      });

                    return Stack(
                      children: [
                        Container(
                          color: p.isDark ? const Color(0xFF07070A) : const Color(0xFFE9ECF2),
                          child: InteractiveViewer(
                            transformationController: _transform,
                            minScale: 1.0,
                            maxScale: _maxMapScale,
                            boundaryMargin: const EdgeInsets.all(24),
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
                                      zoomScale: _currentScale,
                                    ),
                                  ),
                                  for (final r in orderedPins)
                                    _buildPin(
                                      r,
                                      mapSize,
                                      p,
                                      showName: labelIds.contains(r.id),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        // Quick region zoom strip
                        Positioned(
                          top: 10,
                          left: 10,
                          right: 10,
                          child: SizedBox(
                            height: 30,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              children: [
                                _zoneZoomBtn('Península', _resetZoom),
                                _zoneZoomBtn(
                                  'Pirineo Catalán',
                                  () => _zoomToRegion(mapSize, 42.45, 1.55, 6.2),
                                ),
                                _zoneZoomBtn(
                                  'Andorra',
                                  () => _zoomToRegion(mapSize, 42.56, 1.58, 10.5),
                                ),
                                _zoneZoomBtn(
                                  'Pirineo Aragonés',
                                  () => _zoomToRegion(mapSize, 42.70, -0.15, 6.5),
                                ),
                                _zoneZoomBtn(
                                  'Cantábrica',
                                  () => _zoomToRegion(mapSize, 43.05, -5.20, 4.8),
                                ),
                                _zoneZoomBtn(
                                  'Sist. Central',
                                  () => _zoomToRegion(mapSize, 40.82, -4.15, 5.2),
                                ),
                                _zoneZoomBtn(
                                  'Sierra Nevada',
                                  () => _zoomToRegion(mapSize, 37.10, -3.35, 6.0),
                                ),
                              ],
                            ),
                          ),
                        ),
                        // Tactile +/- zoom controls
                        Positioned(
                          right: 12,
                          top: 52,
                          child: Column(
                            children: [
                              _zoomIconBtn(
                                Icons.add_rounded,
                                () => _stepZoom(mapSize, 1.65),
                              ),
                              const SizedBox(height: 6),
                              _zoomIconBtn(
                                Icons.remove_rounded,
                                () => _stepZoom(mapSize, 1 / 1.65),
                              ),
                            ],
                          ),
                        ),
                        if (_selected == null)
                          Positioned(
                            left: 14,
                            right: 14,
                            bottom: 12,
                            child: Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                decoration: BoxDecoration(
                                  color: p.surface.withValues(alpha: 0.92),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(color: p.borderStrong),
                                ),
                                child: Text(
                                  'Haz zoom hasta 18× para separar estaciones y ver todos los nombres',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 10.5, color: p.textSecondary),
                                ),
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

  Widget _zoomIconBtn(IconData icon, VoidCallback onTap) {
    final p = context.cota;
    return Material(
      color: p.surface.withValues(alpha: 0.92),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: p.borderStrong),
          ),
          child: Icon(icon, size: 18, color: p.textPrimary),
        ),
      ),
    );
  }

  Widget _legendPill(
    BuildContext context, {
    required bool filled,
    IconData? icon,
    required String label,
  }) {
    final p = context.cota;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 14,
          height: 14,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: filled ? p.accent : p.surface2,
            borderRadius: BorderRadius.circular(99),
            border: Border.all(color: filled ? p.accent : p.borderStrong),
          ),
          child: icon != null
              ? Icon(icon, size: 8, color: filled ? p.accentInk : p.textPrimary)
              : Container(
                  width: 4,
                  height: 4,
                  decoration: BoxDecoration(color: p.textSecondary, shape: BoxShape.circle),
                ),
        ),
        const SizedBox(width: 4),
        Text(label, style: TextStyle(fontSize: 10, color: p.textSecondary)),
      ],
    );
  }

  Widget _zoneZoomBtn(String label, VoidCallback onTap) {
    final p = context.cota;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Material(
        color: p.surface.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: p.borderStrong),
            ),
            child: Text(
              label,
              style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: p.textPrimary),
            ),
          ),
        ),
      ),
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

  Widget _buildPin(Resort r, Size mapSize, CotaPalette p, {required bool showName}) {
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
    // Exact inverse scale keeps pins and labels crisp & constant-sized on screen as you zoom up to 18x!
    final invScale = (1.0 / _currentScale).clamp(0.055, 1.0);

    return Positioned(
      left: pos.dx,
      top: pos.dy,
      child: FractionalTranslation(
        translation: const Offset(-0.5, -0.5),
        child: Transform.scale(
          scale: invScale,
          alignment: Alignment.center,
          child: GestureDetector(
            onTap: () {
              widget.controller.triggerTapFeedback();
              setState(() => _selected = r);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: isSelected ? 8 : 6,
                    vertical: isSelected ? 4 : 2.5,
                  ),
                  decoration: BoxDecoration(
                    color: bright ? p.accent : p.surface,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: isSelected ? p.accent : (bright ? p.accent : p.borderStrong),
                      width: isSelected ? 2 : 1.1,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: p.isDark ? 0.55 : 0.22),
                        blurRadius: isSelected ? 8 : 3,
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
                            size: 9.5,
                            color: bright ? p.accentInk : p.textPrimary,
                          ),
                        )
                      else if (isFav)
                        Padding(
                          padding: const EdgeInsets.only(right: 2.5),
                          child: Icon(
                            Icons.star_rounded,
                            size: 9.5,
                            color: bright ? p.accentInk : p.textPrimary,
                          ),
                        ),
                      Text(
                        tag,
                        style: monoStyle(
                          context,
                          size: isSelected ? 10.5 : 9,
                          weight: FontWeight.w700,
                          color: bright ? p.accentInk : p.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (showName)
                  Container(
                    margin: const EdgeInsets.only(top: 3),
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: p.bg.withValues(alpha: 0.90),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: p.border, width: 0.7),
                    ),
                    child: Text(
                      _shortLabel(r),
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                        color: p.textPrimary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSelectedCard(Resort r, CotaPalette p) {
    final kmStr = !r.kmOpenAvailable
        ? '—'
        : '${r.kmOpenEstimated ? '~' : ''}${r.kmOpen == r.kmOpen.roundToDouble() ? r.kmOpen.toInt().toString() : r.kmOpen.toStringAsFixed(1)}';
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
              ResortLogo(resort: r, size: 44, borderRadius: 11),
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
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
            children: [
              Expanded(child: _miniStat('Espesor', '${r.snowDepthMax} cm')),
              Expanded(child: _miniStat('Prev. 3d', '+${r.forecastNext3dCm} cm')),
              Expanded(child: _miniStat('Km', '$kmStr/$kmTotStr')),
              Expanded(child: _miniStat('Temp', '${r.temp.current}°C')),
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
        Text(
          val,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: monoStyle(context, size: 12, weight: FontWeight.w600),
        ),
      ],
    );
  }
}

class _IberiaMapPainter extends CustomPainter {
  final CotaPalette palette;
  final Offset Function(double lat, double lon) project;
  final double zoomScale;

  _IberiaMapPainter({
    required this.palette,
    required this.project,
    required this.zoomScale,
  });

  static const List<List<double>> _spainOutline = [
    [43.48, -8.38], [43.78, -7.88], [43.56, -7.05], [43.55, -6.10],
    [43.65, -5.85], [43.54, -5.66], [43.46, -4.75], [43.47, -3.80],
    [43.35, -3.02], [43.32, -1.98], [43.36, -1.78], [43.06, -1.25],
    [42.84, -0.45], [42.68, 0.70], [42.58, 1.45], [42.48, 1.75],
    [42.44, 2.35], [42.43, 3.16], [42.20, 3.28], [41.80, 3.06],
    [41.38, 2.18], [41.11, 1.25], [40.70, 0.85], [40.50, 0.52],
    [39.96, 0.02], [39.46, -0.32], [38.78, 0.22], [38.34, -0.48],
    [37.60, -0.98], [37.40, -1.62], [36.73, -2.18], [36.82, -2.46],
    [36.72, -3.52], [36.71, -4.42], [36.14, -5.35], [36.01, -5.60],
    [36.52, -6.29], [37.21, -7.40], [38.18, -7.12], [39.02, -7.02],
    [39.66, -7.52], [40.24, -6.88], [41.03, -6.82], [41.58, -6.19],
    [41.98, -7.15], [41.86, -8.87], [42.30, -8.90], [42.88, -9.28],
    [43.36, -8.40], [43.48, -8.38],
  ];

  static const List<List<double>> _portugalOutline = [
    [41.86, -8.87], [41.98, -7.15], [41.58, -6.19], [41.03, -6.82],
    [40.24, -6.88], [39.66, -7.52], [39.02, -7.02], [38.18, -7.12],
    [37.21, -7.40], [37.02, -7.95], [37.02, -8.99], [37.95, -8.85],
    [38.72, -9.49], [39.36, -9.40], [40.20, -8.90], [41.15, -8.68],
    [41.86, -8.87],
  ];

  static const List<List<double>> _mallorca = [
    [39.92, 3.12], [39.72, 3.46], [39.30, 3.12], [39.50, 2.48],
    [39.78, 2.68], [39.92, 3.12],
  ];
  static const List<List<double>> _menorca = [
    [40.08, 4.02], [39.95, 4.30], [39.82, 4.22], [39.95, 3.83],
    [40.08, 4.02],
  ];
  static const List<List<double>> _ibiza = [
    [39.10, 1.54], [38.90, 1.46], [38.86, 1.24], [39.02, 1.32],
    [39.10, 1.54],
  ];

  static const List<List<double>> _andorra = [
    [42.65, 1.44], [42.64, 1.74], [42.44, 1.72], [42.43, 1.44],
    [42.65, 1.44],
  ];

  static const List<List<List<double>>> _mountainRanges = [
    [[43.02, -1.2], [42.82, -0.45], [42.68, 0.65], [42.55, 1.55], [42.42, 2.40]],
    [[43.05, -6.7], [43.06, -5.4], [43.10, -4.2], [43.16, -3.4]],
    [[42.20, -3.0], [41.85, -2.5], [40.50, -1.2], [40.15, -0.6]],
    [[40.35, -5.7], [40.78, -4.2], [41.15, -3.4]],
    [[37.05, -3.65], [37.12, -3.00], [37.15, -2.55]],
  ];

  static const List<(String, double, double)> _cities = [
    ('Madrid', 40.4168, -3.7038),
    ('Barcelona', 41.3874, 2.1686),
    ('Bilbao', 43.2630, -2.9350),
    ('Granada', 37.1773, -3.5986),
  ];

  Path _poly(List<List<double>> coords) {
    final p = Path();
    for (int i = 0; i < coords.length; i++) {
      final pt = project(coords[i][0], coords[i][1]);
      if (i == 0) {
        p.moveTo(pt.dx, pt.dy);
      } else {
        p.lineTo(pt.dx, pt.dy);
      }
    }
    p.close();
    return p;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final inv = (1.0 / zoomScale).clamp(0.08, 1.0);
    final gridPaint = Paint()
      ..color = palette.border.withValues(alpha: 0.6)
      ..strokeWidth = 0.5 * inv;
    for (double lon = -8; lon <= 4; lon += 2) {
      canvas.drawLine(project(44.3, lon), project(35.4, lon), gridPaint);
    }
    for (double lat = 36; lat <= 44; lat += 2) {
      canvas.drawLine(project(lat, -9.9), project(lat, 4.6), gridPaint);
    }

    final ptPath = _poly(_portugalOutline);
    canvas.drawPath(
      ptPath,
      Paint()
        ..color = palette.isDark ? const Color(0xFF0E0E12) : const Color(0xFFDFE3EC),
    );
    canvas.drawPath(
      ptPath,
      Paint()
        ..color = palette.border
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9 * inv,
    );

    final esFill = Paint()
      ..color = palette.isDark ? const Color(0xFF17171C) : const Color(0xFFFFFFFF);
    final esStroke = Paint()
      ..color = palette.borderStrong
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25 * inv;

    for (final land in [_spainOutline, _mallorca, _menorca, _ibiza]) {
      final path = _poly(land);
      canvas.drawPath(path, esFill);
      canvas.drawPath(path, esStroke);
    }

    final andPath = _poly(_andorra);
    canvas.drawPath(andPath, Paint()..color = palette.accent.withValues(alpha: 0.22));
    canvas.drawPath(
      andPath,
      Paint()
        ..color = palette.accent.withValues(alpha: 0.7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1 * inv,
    );

    final rangePaint = Paint()
      ..color = palette.textMuted.withValues(alpha: palette.isDark ? 0.22 : 0.20)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.0 * inv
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

    for (final (name, lat, lon) in _cities) {
      final pt = project(lat, lon);
      canvas.drawCircle(pt, 2.0 * inv, Paint()..color = palette.textMuted.withValues(alpha: 0.65));
      _drawLabel(
        canvas,
        name,
        Offset(pt.dx, pt.dy + 8.0 * inv),
        size: 7.5 * inv,
        alpha: 0.58,
        letterSpacing: 0.2 * inv,
      );
    }

    if (zoomScale < 3.5) {
      _drawLabel(canvas, 'MAR CANTÁBRICO', project(43.92, -4.3), size: 7.0 * inv, alpha: 0.45);
      _drawLabel(canvas, 'MAR MEDITERRÁNEO', project(38.1, 2.3), size: 7.0 * inv, alpha: 0.45);
      _drawLabel(canvas, 'PORTUGAL', project(39.4, -8.3), size: 7.0 * inv, alpha: 0.42);
      _drawLabel(canvas, 'PIRINEOS · ANDORRA', project(43.25, 0.9), size: 7.5 * inv, alpha: 0.78);
      _drawLabel(canvas, 'CANTÁBRICA', project(42.55, -5.5), size: 7.2 * inv, alpha: 0.72);
      _drawLabel(canvas, 'SIST. CENTRAL', project(40.02, -4.6), size: 7.2 * inv, alpha: 0.72);
      _drawLabel(canvas, 'SIST. IBÉRICO', project(41.45, -1.6), size: 7.2 * inv, alpha: 0.72);
      _drawLabel(canvas, 'SIERRA NEVADA', project(36.50, -3.2), size: 7.2 * inv, alpha: 0.78);
    }
  }

  void _drawLabel(
    Canvas canvas,
    String text,
    Offset pos, {
    double size = 7.5,
    double alpha = 0.7,
    double letterSpacing = 0.9,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: size,
          fontWeight: FontWeight.w600,
          letterSpacing: letterSpacing,
          color: palette.textMuted.withValues(alpha: alpha),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(pos.dx - tp.width / 2, pos.dy - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _IberiaMapPainter oldDelegate) =>
      oldDelegate.palette != palette || (oldDelegate.zoomScale - zoomScale).abs() > 0.04;
}
