import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import '../models/resort.dart';
import '../theme/app_theme.dart';

/// ScaleGestureRecognizer that eagerly claims gestures inside the 3D viewport
/// so vertical/diagonal drags never fight the parent ListView scroll.
class _EagerScaleGestureRecognizer extends ScaleGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

class SkiMap3D extends StatefulWidget {
  final Resort resort;
  final bool fullscreen;
  final VoidCallback? onTapHaptic;

  const SkiMap3D({
    super.key,
    required this.resort,
    this.fullscreen = false,
    this.onTapHaptic,
  });

  @override
  State<SkiMap3D> createState() => _SkiMap3DState();
}

class _SkiMap3DState extends State<SkiMap3D> {
  // Default view: dramatic front-quarter alpine view looking up the massif
  double _yaw = 0.34;
  double _pitch = 0.52;
  double _zoom = 1.06;
  double _baseZoom = 1.06;
  Offset? _lastFocal;
  Offset? _startFocal;
  double _totalDragDistance = 0.0;
  int _maxPointersInGesture = 1;

  String _openFilter = 'all';
  bool _showLifts = true;
  final Set<String> _visiblePois = {'wc', 'cafe', 'rental', 'school', 'parking', 'medical'};

  Piste3d? _selectedPiste;
  Poi3d? _selectedPoi;

  final List<_ProjectedPoiHit> _poiHits = [];
  final List<_ProjectedPisteHit> _pisteHits = [];

  /// Sculpted 3D alpine mountain massif elevation function (dramatic peaks, ridges & ski bowls).
  static double terrainHeight(double x, double z, Map3dData map) {
    final s = map.terrainSeed * 0.17;
    // Main alpine slope rising dramatically from base village (z = +1) toward high crest (z = -1)
    final zNorm = ((1.0 - z) * 0.5).clamp(0.0, 1.0); // 0 at base, 1 at back ridge
    double baseSlope = math.pow(zNorm, 1.18) * 0.72;

    // Gentle tapering near lateral edges so the mountain has sculpted shoulders
    final flankTaper = (1.0 - (x * x) * 0.24).clamp(0.55, 1.0);
    baseSlope *= flankTaper;

    // Main sculpted summit peaks along the upper massif
    final mainPeak =
        math.exp(-((x + 0.24) * (x + 0.24) * 3.8 + (z + 0.72) * (z + 0.72) * 4.5)) * 0.44;
    final secondaryPeak =
        math.exp(-((x - 0.38) * (x - 0.38) * 4.4 + (z + 0.58) * (z + 0.58) * 4.8)) * 0.36;
    final spurPeak =
        math.exp(-((x - 0.02) * (x - 0.02) * 6.0 + (z + 0.30) * (z + 0.30) * 5.2)) * 0.16;

    // Natural jagged alpine ridges & gullies
    final ridge1 = math.sin(x * 3.4 + s) * math.cos(z * 2.2 - s * 0.6) * 0.095 * (0.35 + zNorm * 0.65);
    final ridge2 = math.sin((x * 5.5 - z * 4.2) + s) * 0.032 * (0.3 + zNorm * 0.7);
    final crag = (math.cos(x * 8.0 + z * 6.5 + s).abs() - 0.5) * 0.025 * zNorm;

    double styleMod = 0.0;
    if (map.terrainStyle == 'bowl') {
      // Amphitheatre cirque enclosing a snowy bowl
      styleMod = (x * x) * 0.28 * zNorm + mainPeak * 0.75 + secondaryPeak * 0.85;
    } else if (map.terrainStyle == 'peaks') {
      // Dramatic twin jagged alpine summits
      styleMod = mainPeak * 1.15 + secondaryPeak * 1.10 + spurPeak * 0.6;
    } else if (map.terrainStyle == 'valley') {
      // Central carved glacial valley with twin flanking ridges
      final valleyCut = math.exp(-(x * x) * 5.5) * 0.18 * (1.0 - zNorm * 0.3);
      styleMod = (x * x) * 0.26 + mainPeak * 0.9 + secondaryPeak * 0.95 - valleyCut;
    } else {
      // High Pyrenean crest ridge
      styleMod = mainPeak * 0.95 +
          secondaryPeak * 0.9 +
          math.exp(-((z + 0.62) * (z + 0.62)) * 5.0) * 0.22;
    }

    return (baseSlope + styleMod + ridge1 + ridge2 + crag).clamp(0.02, 1.32);
  }

  void _resetCamera() {
    widget.onTapHaptic?.call();
    setState(() {
      _yaw = 0.34;
      _pitch = 0.52;
      _zoom = 1.06;
    });
  }

  void _handleTap(Offset localPos) {
    _ProjectedPoiHit? bestPoi;
    double bestPoiDist = 26.0;
    for (final hit in _poiHits) {
      final d = (hit.screen - localPos).distance;
      if (d < bestPoiDist) {
        bestPoiDist = d;
        bestPoi = hit;
      }
    }
    if (bestPoi != null) {
      widget.onTapHaptic?.call();
      setState(() {
        _selectedPoi = bestPoi!.poi;
        _selectedPiste = null;
      });
      return;
    }

    Piste3d? bestPiste;
    double bestPisteDist = 20.0;
    for (final hit in _pisteHits) {
      for (int i = 0; i < hit.screenPoints.length - 1; i++) {
        final d = _distPointToSegment(localPos, hit.screenPoints[i], hit.screenPoints[i + 1]);
        if (d < bestPisteDist) {
          bestPisteDist = d;
          bestPiste = hit.piste;
        }
      }
    }
    if (bestPiste != null) {
      widget.onTapHaptic?.call();
      setState(() {
        _selectedPiste = bestPiste;
        _selectedPoi = null;
      });
    } else {
      setState(() {
        _selectedPiste = null;
        _selectedPoi = null;
      });
    }
  }

  double _distPointToSegment(Offset p, Offset a, Offset b) {
    final dx = b.dx - a.dx;
    final dy = b.dy - a.dy;
    final len2 = dx * dx + dy * dy;
    if (len2 == 0) return (p - a).distance;
    final t = (((p.dx - a.dx) * dx + (p.dy - a.dy) * dy) / len2).clamp(0.0, 1.0);
    return (p - Offset(a.dx + t * dx, a.dy + t * dy)).distance;
  }

  void _openFullscreen() {
    widget.onTapHaptic?.call();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(
            titleSpacing: 0,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Mapa 3D · ${widget.resort.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                Text(
                  '${widget.resort.pistesOpen}/${widget.resort.pistesTotal} pistas abiertas · Arrastra para rotar',
                  style: monoStyle(context, size: 10, color: context.cota.textMuted),
                ),
              ],
            ),
          ),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: SkiMap3D(
                resort: widget.resort,
                fullscreen: true,
                onTapHaptic: widget.onTapHaptic,
              ),
            ),
          ),
        ),
      ),
    );
  }

  static Color difficultyColor(String diff, bool isDark) {
    switch (diff) {
      case 'green':
        return const Color(0xFF22C55E);
      case 'blue':
        return const Color(0xFF3B82F6);
      case 'red':
        return const Color(0xFFEF4444);
      case 'black':
      default:
        return isDark ? const Color(0xFFFAFAFA) : const Color(0xFF111114);
    }
  }

  static String difficultyLabel(String diff) {
    switch (diff) {
      case 'green':
        return 'VERDE · FÁCIL';
      case 'blue':
        return 'AZUL · MEDIA';
      case 'red':
        return 'ROJA · DIFÍCIL';
      default:
        return 'NEGRA · EXPERTA';
    }
  }

  static IconData poiIcon(String type) {
    switch (type) {
      case 'wc':
        return Icons.wc_rounded;
      case 'cafe':
        return Icons.local_cafe_rounded;
      case 'rental':
        return Icons.downhill_skiing_rounded;
      case 'school':
        return Icons.school_rounded;
      case 'parking':
        return Icons.local_parking_rounded;
      case 'medical':
      default:
        return Icons.medical_services_outlined;
    }
  }

  static String poiShortLabel(String type) {
    switch (type) {
      case 'wc':
        return 'Baños';
      case 'cafe':
        return 'Cafeterías';
      case 'rental':
        return 'Alquiler';
      case 'school':
        return 'Escuela';
      case 'parking':
        return 'Parking';
      case 'medical':
      default:
        return 'Enfermería';
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    final map = widget.resort.map3d;
    final openPistesCount = map.pistes.where((e) => e.open).length;
    final closedPistesCount = map.pistes.length - openPistesCount;

    final filteredPistes = map.pistes.where((e) {
      if (_openFilter == 'open') return e.open;
      if (_openFilter == 'closed') return !e.open;
      return true;
    }).toList();

    final canvasWidget = ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: p.isDark
                ? const [Color(0xFF0B0C10), Color(0xFF050507)]
                : const [Color(0xFFDCE2EC), Color(0xFFF1F3F7)],
          ),
        ),
        child: Stack(
          children: [
            RawGestureDetector(
              gestures: <Type, GestureRecognizerFactory>{
                _EagerScaleGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<_EagerScaleGestureRecognizer>(
                  () => _EagerScaleGestureRecognizer(),
                  (_EagerScaleGestureRecognizer instance) {
                    instance
                      ..onStart = (details) {
                        _baseZoom = _zoom;
                        _lastFocal = details.localFocalPoint;
                        _startFocal = details.localFocalPoint;
                        _totalDragDistance = 0.0;
                        _maxPointersInGesture = details.pointerCount;
                      }
                      ..onUpdate = (details) {
                        if (details.pointerCount > _maxPointersInGesture) {
                          _maxPointersInGesture = details.pointerCount;
                        }
                        setState(() {
                          if (details.pointerCount >= 2) {
                            _zoom = (_baseZoom * details.scale).clamp(0.72, 2.4);
                          }
                          if (_lastFocal != null) {
                            final delta = details.localFocalPoint - _lastFocal!;
                            _totalDragDistance += delta.distance;
                            if (details.pointerCount == 1) {
                              // Intuitive object-grab turntable controls:
                              // Drag RIGHT -> front of mountain rotates RIGHT
                              // Drag DOWN  -> tilts mountain top toward you (more top-down)
                              _yaw += delta.dx * 0.0085;
                              _pitch = (_pitch + delta.dy * 0.0068).clamp(0.24, 1.15);
                            }
                          }
                          _lastFocal = details.localFocalPoint;
                        });
                      }
                      ..onEnd = (_) {
                        if (_maxPointersInGesture == 1 &&
                            _totalDragDistance < 10.0 &&
                            _startFocal != null) {
                          _handleTap(_startFocal!);
                        }
                        _lastFocal = null;
                        _startFocal = null;
                      };
                  },
                ),
              },
              child: CustomPaint(
                size: Size.infinite,
                painter: _Mountain3DPainter(
                  resort: widget.resort,
                  palette: p,
                  yaw: _yaw,
                  pitch: _pitch,
                  zoom: _zoom,
                  pistes: filteredPistes,
                  showLifts: _showLifts,
                  visiblePois: _visiblePois,
                  selectedPisteId: _selectedPiste?.id,
                  selectedPoiId: _selectedPoi?.id,
                  poiHitsOut: _poiHits,
                  pisteHitsOut: _pisteHits,
                ),
              ),
            ),
            Positioned(
              top: 10,
              left: 10,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: p.bg.withValues(alpha: 0.82),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: p.borderStrong),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.view_in_ar_rounded, size: 12, color: p.textPrimary),
                    const SizedBox(width: 5),
                    Text(
                      '3D · GIRA Y PELLIZCA',
                      style: monoStyle(context, size: 8.5, weight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              top: 10,
              right: 10,
              child: Row(
                children: [
                  _camCtrlBtn(Icons.remove_rounded, () {
                    widget.onTapHaptic?.call();
                    setState(() => _zoom = (_zoom - 0.18).clamp(0.72, 2.4));
                  }),
                  const SizedBox(width: 5),
                  _camCtrlBtn(Icons.add_rounded, () {
                    widget.onTapHaptic?.call();
                    setState(() => _zoom = (_zoom + 0.18).clamp(0.72, 2.4));
                  }),
                  const SizedBox(width: 5),
                  _camCtrlBtn(Icons.refresh_rounded, _resetCamera),
                  if (!widget.fullscreen) ...[
                    const SizedBox(width: 5),
                    _camCtrlBtn(Icons.fullscreen_rounded, _openFullscreen),
                  ],
                ],
              ),
            ),
            Positioned(
              bottom: 8,
              left: 10,
              right: 10,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: p.bg.withValues(alpha: 0.84),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: p.border),
                  ),
                  child: Wrap(
                    spacing: 2,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _legendDot(difficultyColor('green', p.isDark), 'V'),
                      _legendDot(difficultyColor('blue', p.isDark), 'A'),
                      _legendDot(difficultyColor('red', p.isDark), 'R'),
                      _legendDot(difficultyColor('black', p.isDark), 'N'),
                      const SizedBox(width: 4),
                      Text(
                        '— Abierta  -- Cerrada',
                        style: monoStyle(context, size: 8.5, color: p.textSecondary),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: p.border),
      ),
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.fullscreen)
            Expanded(child: canvasWidget)
          else
            SizedBox(height: 315, width: double.infinity, child: canvasWidget),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _statusFilterChip('Todas (${map.pistes.length})', 'all'),
                _statusFilterChip('Abiertas ($openPistesCount)', 'open'),
                _statusFilterChip('Cerradas ($closedPistesCount)', 'closed'),
                const SizedBox(width: 4),
                _toggleLayerChip('Remontes', Icons.cable_rounded, _showLifts, () {
                  widget.onTapHaptic?.call();
                  setState(() => _showLifts = !_showLifts);
                }),
              ],
            ),
          ),
          const SizedBox(height: 7),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: ['wc', 'cafe', 'rental', 'school', 'parking', 'medical'].map((type) {
                final active = _visiblePois.contains(type);
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: _toggleLayerChip(
                    poiShortLabel(type),
                    poiIcon(type),
                    active,
                    () {
                      widget.onTapHaptic?.call();
                      setState(() {
                        if (active) {
                          _visiblePois.remove(type);
                          if (_selectedPoi?.type == type) _selectedPoi = null;
                        } else {
                          _visiblePois.add(type);
                        }
                      });
                    },
                  ),
                );
              }).toList(),
            ),
          ),
          if (_selectedPiste != null) ...[
            const SizedBox(height: 10),
            _buildPisteInspector(_selectedPiste!, p),
          ] else if (_selectedPoi != null) ...[
            const SizedBox(height: 10),
            _buildPoiInspector(_selectedPoi!, p),
          ],
          const SizedBox(height: 10),
          SizedBox(
            height: 32,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: filteredPistes.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, idx) {
                final piste = filteredPistes[idx];
                final selected = _selectedPiste?.id == piste.id;
                final col = difficultyColor(piste.difficulty, p.isDark);
                return GestureDetector(
                  onTap: () {
                    widget.onTapHaptic?.call();
                    setState(() {
                      _selectedPiste = selected ? null : piste;
                      _selectedPoi = null;
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9),
                    decoration: BoxDecoration(
                      color: selected ? p.accent : p.bg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: selected ? p.accent : p.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: piste.open ? col : Colors.transparent,
                            border: Border.all(color: col, width: 1.5),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          piste.name,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                            color: selected
                                ? p.accentInk
                                : (piste.open ? p.textPrimary : p.textMuted),
                            decoration: piste.open ? null : TextDecoration.lineThrough,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _camCtrlBtn(IconData icon, VoidCallback onTap) {
    final p = context.cota;
    return Material(
      color: p.bg.withValues(alpha: 0.84),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: p.borderStrong),
          ),
          child: Icon(icon, size: 16, color: p.textPrimary),
        ),
      ),
    );
  }

  Widget _legendDot(Color c, String letter) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: c, shape: BoxShape.circle),
          ),
          const SizedBox(width: 3),
          Text(letter, style: monoStyle(context, size: 8.5, weight: FontWeight.w700)),
        ],
      ),
    );
  }

  Widget _statusFilterChip(String label, String key) {
    final p = context.cota;
    final active = _openFilter == key;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: GestureDetector(
        onTap: () {
          widget.onTapHaptic?.call();
          setState(() => _openFilter = key);
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: active ? p.accent : p.bg,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? p.accent : p.border),
          ),
          child: Text(
            label,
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

  Widget _toggleLayerChip(String label, IconData icon, bool active, VoidCallback onTap) {
    final p = context.cota;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: active ? p.surface2 : p.bg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: active ? p.borderStrong : p.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: active ? p.textPrimary : p.textMuted),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: active ? p.textPrimary : p.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPisteInspector(Piste3d piste, CotaPalette p) {
    final diffCol = difficultyColor(piste.difficulty, p.isDark);
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: p.bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.borderStrong),
      ),
      child: Row(
        children: [
          Container(
            width: 10,
            height: 36,
            decoration: BoxDecoration(
              color: piste.open ? diffCol : p.surface3,
              borderRadius: BorderRadius.circular(99),
              border: Border.all(color: diffCol),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        piste.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: piste.open ? p.accent : p.surface2,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        piste.open ? 'ABIERTA' : 'CERRADA',
                        style: monoStyle(
                          context,
                          size: 9,
                          weight: FontWeight.w700,
                          color: piste.open ? p.accentInk : p.textMuted,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '${difficultyLabel(piste.difficulty)} · ${piste.sector} · ${piste.lengthKm} km · Desnivel ${piste.verticalM} m',
                  style: monoStyle(context, size: 10, color: p.textSecondary),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => setState(() => _selectedPiste = null),
            icon: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _buildPoiInspector(Poi3d poi, CotaPalette p) {
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: p.bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.borderStrong),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: p.accent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(poiIcon(poi.type), size: 18, color: p.accentInk),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  poi.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${poi.detail} · Cota ${poi.elevation} m',
                  style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => setState(() => _selectedPoi = null),
            icon: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
          ),
        ],
      ),
    );
  }
}

class _Vec3 {
  final double x, y, z;
  const _Vec3(this.x, this.y, this.z);
}

class _ProjectedPoint {
  final Offset screen;
  final double depth;
  const _ProjectedPoint(this.screen, this.depth);
}

class _PolyFace {
  final List<Offset> pts;
  final double depth;
  final Color fill;
  const _PolyFace(this.pts, this.depth, this.fill);
}

class _ProjectedPoiHit {
  final Poi3d poi;
  final Offset screen;
  final double depth;
  const _ProjectedPoiHit(this.poi, this.screen, this.depth);
}

class _ProjectedPisteHit {
  final Piste3d piste;
  final List<Offset> screenPoints;
  const _ProjectedPisteHit(this.piste, this.screenPoints);
}

class _Mountain3DPainter extends CustomPainter {
  final Resort resort;
  final CotaPalette palette;
  final double yaw;
  final double pitch;
  final double zoom;
  final List<Piste3d> pistes;
  final bool showLifts;
  final Set<String> visiblePois;
  final String? selectedPisteId;
  final String? selectedPoiId;
  final List<_ProjectedPoiHit> poiHitsOut;
  final List<_ProjectedPisteHit> pisteHitsOut;

  _Mountain3DPainter({
    required this.resort,
    required this.palette,
    required this.yaw,
    required this.pitch,
    required this.zoom,
    required this.pistes,
    required this.showLifts,
    required this.visiblePois,
    required this.selectedPisteId,
    required this.selectedPoiId,
    required this.poiHitsOut,
    required this.pisteHitsOut,
  });

  /// Right-handed intuitive turntable projection:
  /// Increasing yaw rotates the front (z > 0) to the RIGHT on screen.
  /// Increasing pitch tilts the top forward (more top-down view).
  _ProjectedPoint _project(_Vec3 v, Size size) {
    final cy = math.cos(yaw);
    final sy = math.sin(yaw);
    final cp = math.cos(pitch);
    final sp = math.sin(pitch);

    // Center vertically around mountain mid-height (~0.42)
    final x1 = v.x * cy + v.z * sy;
    final z1 = -v.x * sy + v.z * cy;
    final y1 = v.y - 0.40;

    final y2 = y1 * cp - z1 * sp;
    final z2 = y1 * sp + z1 * cp;

    const camDist = 3.55;
    final denom = (camDist - z2).clamp(0.7, 10.0);
    final persp = (math.min(size.width, size.height) * 0.94 * zoom) / denom;

    return _ProjectedPoint(
      Offset(size.width * 0.5 + x1 * persp, size.height * 0.56 - y2 * persp),
      z2,
    );
  }

  Color _shadeMountainTri(_Vec3 a, _Vec3 b, _Vec3 c) {
    final ux = b.x - a.x, uy = b.y - a.y, uz = b.z - a.z;
    final vx = c.x - a.x, vy = c.y - a.y, vz = c.z - a.z;
    var nx = vy * uz - vz * uy;
    var ny = vz * ux - vx * uz;
    var nz = vx * uy - vy * ux;
    final len = math.sqrt(nx * nx + ny * ny + nz * nz);
    if (len > 1e-6) {
      nx /= len;
      ny /= len;
      nz /= len;
    }
    if (ny < 0) {
      nx = -nx;
      ny = -ny;
      nz = -nz;
    }

    // Alpine directional sunlight from upper-left-front
    const lx = -0.52, ly = 0.72, lz = 0.46;
    final sun = (nx * lx + ny * ly + nz * lz).clamp(0.0, 1.0);
    // Subtle cool sky bounce on shaded slopes
    final skyFill = (ny * 0.5 + 0.5).clamp(0.0, 1.0);
    final avgH = (a.y + b.y + c.y) / 3.0;

    // Steep slopes expose rocky granite crags; gentle/high slopes carry crisp bright snowpack
    final snowMask = (((ny - 0.56) * 2.8) + (avgH - 0.20) * 0.95).clamp(0.0, 1.0);

    if (palette.isDark) {
      // Dark minimalist monochrome mountain: charcoal rock crags -> crisp silver-white snow peaks
      final rockL = 24.0 + sun * 34.0 + skyFill * 10.0;
      final snowL = 56.0 + sun * 124.0 + avgH * 42.0;
      final lum = (rockL * (1.0 - snowMask) + snowL * snowMask).round().clamp(18, 224);
      final blueTint = (lum + (snowMask * 8).round()).clamp(0, 236);
      return Color.fromARGB(255, lum, (lum + 2).clamp(0, 230), blueTint);
    } else {
      // Light "Modo Nieve" alpine relief: slate rock -> pure sunlit white snow
      final rockL = 102.0 + sun * 52.0;
      final snowL = 186.0 + sun * 58.0 + avgH * 14.0;
      final lum = (rockL * (1.0 - snowMask) + snowL * snowMask).round().clamp(96, 252);
      return Color.fromARGB(255, (lum - 2).clamp(0, 255), lum, (lum + 5).clamp(0, 255));
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    poiHitsOut.clear();
    pisteHitsOut.clear();

    final map = resort.map3d;
    const grid = 26;
    const baseY = -0.18;

    // 1. Soft drop shadow beneath the 3D massif pedestal
    final shadowCenter = _project(const _Vec3(0, baseY - 0.04, 0), size).screen;
    final shadowW = math.min(size.width, size.height) * 0.72 * zoom;
    canvas.drawOval(
      Rect.fromCenter(center: shadowCenter, width: shadowW, height: shadowW * 0.42),
      Paint()
        ..color = Colors.black.withValues(alpha: palette.isDark ? 0.55 : 0.14)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
    );

    // 2. Build sculpted mountain vertex grid + base skirt vertices
    final verts = List.generate(grid + 1, (iz) {
      final z = -1.0 + (iz / grid) * 2.0;
      return List.generate(grid + 1, (ix) {
        final x = -1.0 + (ix / grid) * 2.0;
        final h = _SkiMap3DState.terrainHeight(x, z, map);
        return _Vec3(x, h, z);
      });
    });

    final projVerts = List.generate(
      grid + 1,
      (iz) => List.generate(grid + 1, (ix) => _project(verts[iz][ix], size)),
    );

    final faces = <_PolyFace>[];

    // 3. Solid 3D geological cutaway base walls around all 4 edges of the massif
    void addWallQuad(_Vec3 topA, _Vec3 topB, _ProjectedPoint pTopA, _ProjectedPoint pTopB, double shadeFactor) {
      final pBotA = _project(_Vec3(topA.x, baseY, topA.z), size);
      final pBotB = _project(_Vec3(topB.x, baseY, topB.z), size);
      final depth = (pTopA.depth + pTopB.depth + pBotA.depth + pBotB.depth) * 0.25;
      final int lum = palette.isDark
          ? (16 + shadeFactor * 16).round()
          : (84 + shadeFactor * 36).round();
      faces.add(_PolyFace(
        [pTopA.screen, pTopB.screen, pBotB.screen, pBotA.screen],
        depth,
        Color.fromARGB(255, lum, lum, (lum + 4).clamp(0, 255)),
      ));
    }

    for (int i = 0; i < grid; i++) {
      // Front wall (z = +1)
      addWallQuad(verts[grid][i], verts[grid][i + 1], projVerts[grid][i], projVerts[grid][i + 1], 0.9);
      // Back wall (z = -1)
      addWallQuad(verts[0][i + 1], verts[0][i], projVerts[0][i + 1], projVerts[0][i], 0.35);
      // Left wall (x = -1)
      addWallQuad(verts[i][0], verts[i + 1][0], projVerts[i][0], projVerts[i + 1][0], 0.65);
      // Right wall (x = +1)
      addWallQuad(verts[i + 1][grid], verts[i][grid], projVerts[i + 1][grid], projVerts[i][grid], 0.45);
    }

    // 4. Triangulated sculpted mountain surface (2 shaded triangles per cell, ZERO wireframe grid!)
    for (int iz = 0; iz < grid; iz++) {
      for (int ix = 0; ix < grid; ix++) {
        final v00 = verts[iz][ix];
        final v10 = verts[iz][ix + 1];
        final v01 = verts[iz + 1][ix];
        final v11 = verts[iz + 1][ix + 1];

        final p00 = projVerts[iz][ix];
        final p10 = projVerts[iz][ix + 1];
        final p01 = projVerts[iz + 1][ix];
        final p11 = projVerts[iz + 1][ix + 1];

        // Triangle 1: (00, 10, 11)
        faces.add(_PolyFace(
          [p00.screen, p10.screen, p11.screen],
          (p00.depth + p10.depth + p11.depth) / 3.0,
          _shadeMountainTri(v00, v10, v11),
        ));

        // Triangle 2: (00, 11, 01)
        faces.add(_PolyFace(
          [p00.screen, p11.screen, p01.screen],
          (p00.depth + p11.depth + p01.depth) / 3.0,
          _shadeMountainTri(v00, v11, v01),
        ));
      }
    }

    // Painter's algorithm (back-to-front)
    faces.sort((a, b) => a.depth.compareTo(b.depth));

    for (final f in faces) {
      final path = Path()..moveTo(f.pts[0].dx, f.pts[0].dy);
      for (int i = 1; i < f.pts.length; i++) {
        path.lineTo(f.pts[i].dx, f.pts[i].dy);
      }
      path.close();
      // Draw fill + tiny matching stroke to prevent sub-pixel seam gaps between triangles
      final paint = Paint()..color = f.fill;
      canvas.drawPath(path, paint);
      canvas.drawPath(
        path,
        Paint()
          ..color = f.fill
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.6,
      );
    }

    // 5. Miniature alpine pine trees along lower treeline for instant mountain scale
    final treeRand = math.Random(map.terrainSeed + 77);
    final treeColor = palette.isDark
        ? const Color(0x9927272E)
        : const Color(0x993F3F46);
    final treePaint = Paint()..color = treeColor;
    for (int t = 0; t < 28; t++) {
      final tx = -0.88 + treeRand.nextDouble() * 1.76;
      final tz = 0.20 + treeRand.nextDouble() * 0.72;
      final th = _SkiMap3DState.terrainHeight(tx, tz, map);
      if (th > 0.45) continue;
      final base = _project(_Vec3(tx, th, tz), size).screen;
      final tip = _project(_Vec3(tx, th + 0.065, tz), size).screen;
      final wTree = 3.2 * zoom;
      final treePath = Path()
        ..moveTo(tip.dx, tip.dy)
        ..lineTo(base.dx - wTree, base.dy)
        ..lineTo(base.dx + wTree, base.dy)
        ..close();
      canvas.drawPath(treePath, treePaint);
    }

    // 6. Pistes draped cleanly over the sculpted mountain slopes
    for (final piste in pistes) {
      if (piste.points.length < 2) continue;
      final screenPts = <Offset>[];
      // Subdivide segments slightly so lines hug the curved 3D slope tightly
      for (int i = 0; i < piste.points.length; i++) {
        final pt = piste.points[i];
        if (i > 0) {
          final prev = piste.points[i - 1];
          final mx = (prev[0] + pt[0]) * 0.5;
          final mz = (prev[1] + pt[1]) * 0.5;
          final mh = _SkiMap3DState.terrainHeight(mx, mz, map) + 0.022;
          screenPts.add(_project(_Vec3(mx, mh, mz), size).screen);
        }
        final h = _SkiMap3DState.terrainHeight(pt[0], pt[1], map) + 0.022;
        screenPts.add(_project(_Vec3(pt[0], h, pt[1]), size).screen);
      }
      pisteHitsOut.add(_ProjectedPisteHit(piste, screenPts));

      final isSelected = piste.id == selectedPisteId;
      final baseColor = _SkiMap3DState.difficultyColor(piste.difficulty, palette.isDark);

      if (piste.open) {
        // Subtle contrast casing so colored pistes pop crisply against snow
        _drawPolyline(
          canvas,
          screenPts,
          Paint()
            ..color = (palette.isDark ? Colors.black : Colors.white).withValues(alpha: 0.6)
            ..style = PaintingStyle.stroke
            ..strokeWidth = isSelected ? 7.5 : 4.4
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
        if (isSelected) {
          _drawPolyline(
            canvas,
            screenPts,
            Paint()
              ..color = baseColor.withValues(alpha: 0.35)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 11.0
              ..strokeCap = StrokeCap.round
              ..strokeJoin = StrokeJoin.round,
          );
        }
        _drawPolyline(
          canvas,
          screenPts,
          Paint()
            ..color = baseColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = isSelected ? 4.2 : 2.6
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      } else {
        _drawDashedPolyline(
          canvas,
          screenPts,
          Paint()
            ..color = isSelected ? baseColor : palette.textMuted.withValues(alpha: 0.78)
            ..style = PaintingStyle.stroke
            ..strokeWidth = isSelected ? 3.2 : 1.8
            ..strokeCap = StrokeCap.round,
        );
      }
    }

    // 7. 3D Ski lifts (pylons + elevated cable)
    if (showLifts) {
      for (final lift in map.lifts) {
        final x1 = lift.start[0], z1 = lift.start[1];
        final x2 = lift.end[0], z2 = lift.end[1];
        final liftColor = lift.open
            ? (palette.isDark
                ? Colors.white.withValues(alpha: 0.9)
                : const Color(0xFF18181B).withValues(alpha: 0.85))
            : palette.textMuted.withValues(alpha: 0.45);

        final cablePts = <Offset>[];
        const segs = 5;
        for (int i = 0; i <= segs; i++) {
          final t = i / segs;
          final x = x1 + (x2 - x1) * t;
          final z = z1 + (z2 - z1) * t;
          final hGround = _SkiMap3DState.terrainHeight(x, z, map);
          final pGround = _project(_Vec3(x, hGround, z), size).screen;
          final pTop = _project(_Vec3(x, hGround + 0.075, z), size).screen;
          cablePts.add(pTop);

          canvas.drawLine(
            pGround,
            pTop,
            Paint()
              ..color = liftColor.withValues(alpha: 0.72)
              ..strokeWidth = 1.4,
          );
        }
        _drawPolyline(
          canvas,
          cablePts,
          Paint()
            ..color = liftColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = lift.type == 'gondola' ? 1.9 : 1.3,
        );
      }
    }

    // 8. Sector summit / elevation tags
    for (final sec in map.sectors) {
      final h = _SkiMap3DState.terrainHeight(sec.x, sec.z, map) + 0.14;
      final pt = _project(_Vec3(sec.x, h, sec.z), size).screen;
      final tp = TextPainter(
        text: TextSpan(
          text: '${sec.name} · ${sec.elevation}m',
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 8.5,
            fontWeight: FontWeight.w700,
            color: palette.textPrimary,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final bgRect = RRect.fromRectAndRadius(
        Rect.fromCenter(center: pt, width: tp.width + 10, height: tp.height + 5),
        const Radius.circular(5),
      );
      canvas.drawRRect(bgRect, Paint()..color = palette.bg.withValues(alpha: 0.82));
      canvas.drawRRect(
        bgRect,
        Paint()
          ..color = palette.borderStrong
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8,
      );
      tp.paint(canvas, Offset(pt.dx - tp.width / 2, pt.dy - tp.height / 2));
    }

    // 9. Tappable POI service markers (WC, Cafeterías, Alquiler, Escuela, Parking, Enfermería)
    final projectedPois = <_ProjectedPoiHit>[];
    for (final poi in map.pois) {
      if (!visiblePois.contains(poi.type)) continue;
      final h = _SkiMap3DState.terrainHeight(poi.x, poi.z, map) + 0.065;
      final pr = _project(_Vec3(poi.x, h, poi.z), size);
      projectedPois.add(_ProjectedPoiHit(poi, pr.screen, pr.depth));
    }
    projectedPois.sort((a, b) => a.depth.compareTo(b.depth));

    for (final hit in projectedPois) {
      poiHitsOut.add(hit);
      final isSel = hit.poi.id == selectedPoiId;
      final r = isSel ? 13.0 : 10.0;
      final fill = isSel ? palette.accent : palette.surface;
      final fg = isSel ? palette.accentInk : palette.textPrimary;

      canvas.drawCircle(
        hit.screen + const Offset(0, 1.5),
        r,
        Paint()..color = Colors.black.withValues(alpha: 0.3),
      );
      canvas.drawCircle(hit.screen, r, Paint()..color = fill);
      canvas.drawCircle(
        hit.screen,
        r,
        Paint()
          ..color = isSel ? palette.accent : palette.borderStrong
          ..style = PaintingStyle.stroke
          ..strokeWidth = isSel ? 2.0 : 1.3,
      );

      final code = _poiCode(hit.poi.type);
      final tp = TextPainter(
        text: TextSpan(
          text: code,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: isSel ? 8.5 : 7.5,
            fontWeight: FontWeight.w800,
            color: fg,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(hit.screen.dx - tp.width / 2, hit.screen.dy - tp.height / 2));
    }
  }

  String _poiCode(String type) {
    switch (type) {
      case 'wc':
        return 'WC';
      case 'cafe':
        return 'CF';
      case 'rental':
        return 'AL';
      case 'school':
        return 'ES';
      case 'parking':
        return 'P';
      case 'medical':
      default:
        return '+';
    }
  }

  void _drawPolyline(Canvas canvas, List<Offset> pts, Paint paint) {
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (int i = 1; i < pts.length; i++) {
      path.lineTo(pts[i].dx, pts[i].dy);
    }
    canvas.drawPath(path, paint);
  }

  void _drawDashedPolyline(Canvas canvas, List<Offset> pts, Paint paint) {
    const dashLen = 6.0;
    const gapLen = 4.5;
    for (int i = 0; i < pts.length - 1; i++) {
      final a = pts[i];
      final b = pts[i + 1];
      final dist = (b - a).distance;
      if (dist < 0.1) continue;
      final dir = (b - a) / dist;
      double cur = 0;
      while (cur < dist) {
        final end = math.min(dist, cur + dashLen);
        canvas.drawLine(a + dir * cur, a + dir * end, paint);
        cur += dashLen + gapLen;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _Mountain3DPainter oldDelegate) => true;
}
