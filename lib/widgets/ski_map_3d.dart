import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import '../models/resort.dart';
import '../theme/app_theme.dart';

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
  double _yaw = -0.32;
  double _pitch = 0.72;
  double _zoom = 1.08;
  double _baseZoom = 1.08;
  Offset? _lastFocal;

  String _openFilter = 'all';
  bool _showLifts = true;
  final Set<String> _visiblePois = {'wc', 'cafe', 'rental', 'school', 'parking', 'medical'};

  Piste3d? _selectedPiste;
  Poi3d? _selectedPoi;

  final List<_ProjectedPoiHit> _poiHits = [];
  final List<_ProjectedPisteHit> _pisteHits = [];

  static double terrainHeight(double x, double z, Map3dData map) {
    double baseSlope = (1.0 - z) * 0.34;
    final s = map.terrainSeed * 0.13;
    double ridge = math.sin(x * 2.8 + s) * 0.085 + math.cos(z * 2.4 - s) * 0.065;
    double fine = math.sin((x + z) * 5.2 + s) * 0.025;

    if (map.terrainStyle == 'bowl') {
      baseSlope += (x * x) * 0.16;
    } else if (map.terrainStyle == 'peaks') {
      final peak1 =
          math.exp(-((x + 0.35) * (x + 0.35) + (z + 0.65) * (z + 0.65)) * 4.5) * 0.28;
      final peak2 =
          math.exp(-((x - 0.42) * (x - 0.42) + (z + 0.55) * (z + 0.55)) * 5.0) * 0.24;
      baseSlope += peak1 + peak2;
    } else if (map.terrainStyle == 'valley') {
      baseSlope += (x * x) * 0.12 - math.exp(-(x * x) * 5.0) * 0.06;
    } else {
      baseSlope += math.exp(-((z + 0.55) * (z + 0.55)) * 4.0) * 0.16;
    }
    return (baseSlope + ridge + fine).clamp(0.0, 1.05);
  }

  void _resetCamera() {
    widget.onTapHaptic?.call();
    setState(() {
      _yaw = -0.32;
      _pitch = 0.72;
      _zoom = 1.08;
    });
  }

  void _handleTap(Offset localPos) {
    _ProjectedPoiHit? bestPoi;
    double bestPoiDist = 24.0;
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
    double bestPisteDist = 18.0;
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
        return const Color(0xFF34D399);
      case 'blue':
        return const Color(0xFF60A5FA);
      case 'red':
        return const Color(0xFFF87171);
      case 'black':
      default:
        return isDark ? const Color(0xFFFAFAFA) : const Color(0xFF09090B);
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
        color: p.isDark ? const Color(0xFF060608) : const Color(0xFFECEEF2),
        child: Stack(
          children: [
            GestureDetector(
              onScaleStart: (details) {
                _baseZoom = _zoom;
                _lastFocal = details.localFocalPoint;
              },
              onScaleUpdate: (details) {
                setState(() {
                  if (details.pointerCount >= 2) {
                    _zoom = (_baseZoom * details.scale).clamp(0.75, 2.5);
                  } else if (_lastFocal != null) {
                    final delta = details.localFocalPoint - _lastFocal!;
                    _yaw += delta.dx * 0.0085;
                    _pitch = (_pitch + delta.dy * 0.0065).clamp(0.35, 1.28);
                  }
                  _lastFocal = details.localFocalPoint;
                });
              },
              onTapUp: (details) => _handleTap(details.localPosition),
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
                      '3D · ARRASTRA Y TOCA PISTAS',
                      style: monoStyle(context, size: 9, weight: FontWeight.w600),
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
                    setState(() => _zoom = (_zoom - 0.18).clamp(0.75, 2.5));
                  }),
                  const SizedBox(width: 5),
                  _camCtrlBtn(Icons.add_rounded, () {
                    widget.onTapHaptic?.call();
                    setState(() => _zoom = (_zoom + 0.18).clamp(0.75, 2.5));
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
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: p.bg.withValues(alpha: 0.82),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: p.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _legendDot(difficultyColor('green', p.isDark), 'V'),
                    _legendDot(difficultyColor('blue', p.isDark), 'A'),
                    _legendDot(difficultyColor('red', p.isDark), 'R'),
                    _legendDot(difficultyColor('black', p.isDark), 'N'),
                    const SizedBox(width: 6),
                    Text(
                      '— Abierta  -- Cerrada',
                      style: monoStyle(context, size: 9, color: p.textSecondary),
                    ),
                  ],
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
            SizedBox(height: 295, width: double.infinity, child: canvasWidget),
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
          Text(letter, style: monoStyle(context, size: 9, weight: FontWeight.w700)),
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
                  style: monoStyle(context, size: 10.5, color: p.textSecondary),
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

class _QuadFace {
  final List<Offset> pts;
  final double depth;
  final Color fill;
  const _QuadFace(this.pts, this.depth, this.fill);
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

  _ProjectedPoint _project(_Vec3 v, Size size) {
    final cy = math.cos(yaw);
    final sy = math.sin(yaw);
    final cp = math.cos(pitch);
    final sp = math.sin(pitch);

    final x1 = v.x * cy - v.z * sy;
    final z1 = v.x * sy + v.z * cy;
    final y1 = v.y - 0.25;

    final y2 = y1 * cp - z1 * sp;
    final z2 = y1 * sp + z1 * cp;

    const camDist = 3.4;
    final denom = (camDist - z2).clamp(0.6, 10.0);
    final persp = (math.min(size.width, size.height) * 0.92 * zoom) / denom;

    return _ProjectedPoint(
      Offset(size.width * 0.5 + x1 * persp, size.height * 0.54 - y2 * persp),
      z2,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    poiHitsOut.clear();
    pisteHitsOut.clear();

    final map = resort.map3d;
    const grid = 20;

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

    const lx = -0.45, ly = 0.78, lz = 0.42;

    final faces = <_QuadFace>[];
    for (int iz = 0; iz < grid; iz++) {
      for (int ix = 0; ix < grid; ix++) {
        final v00 = verts[iz][ix];
        final v10 = verts[iz][ix + 1];
        final v01 = verts[iz + 1][ix];

        final ax = v10.x - v00.x, ay = v10.y - v00.y, az = v10.z - v00.z;
        final bx = v01.x - v00.x, by = v01.y - v00.y, bz = v01.z - v00.z;
        var nx = by * az - bz * ay;
        var ny = bz * ax - bx * az;
        var nz = bx * ay - by * ax;
        final nlen = math.sqrt(nx * nx + ny * ny + nz * nz);
        if (nlen > 1e-6) {
          nx /= nlen;
          ny /= nlen;
          nz /= nlen;
        }
        if (ny < 0) {
          nx = -nx;
          ny = -ny;
          nz = -nz;
        }

        final dot = (nx * lx + ny * ly + nz * lz).clamp(0.0, 1.0);
        final avgH = (v00.y + v10.y + v01.y) / 3.0;
        final depth = (projVerts[iz][ix].depth +
                projVerts[iz][ix + 1].depth +
                projVerts[iz + 1][ix + 1].depth +
                projVerts[iz + 1][ix].depth) *
            0.25;

        final int shade;
        if (palette.isDark) {
          shade = (22 + dot * 54 + avgH * 46).round().clamp(16, 130);
        } else {
          shade = (165 + dot * 56 + avgH * 30).round().clamp(155, 250);
        }

        faces.add(_QuadFace(
          [
            projVerts[iz][ix].screen,
            projVerts[iz][ix + 1].screen,
            projVerts[iz + 1][ix + 1].screen,
            projVerts[iz + 1][ix].screen,
          ],
          depth,
          Color.fromARGB(255, shade, shade, (shade + 3).clamp(0, 255)),
        ));
      }
    }

    faces.sort((a, b) => a.depth.compareTo(b.depth));

    final wirePaint = Paint()
      ..color = (palette.isDark ? Colors.white : Colors.black).withValues(alpha: 0.06)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6;

    for (final f in faces) {
      final path = Path()
        ..moveTo(f.pts[0].dx, f.pts[0].dy)
        ..lineTo(f.pts[1].dx, f.pts[1].dy)
        ..lineTo(f.pts[2].dx, f.pts[2].dy)
        ..lineTo(f.pts[3].dx, f.pts[3].dy)
        ..close();
      canvas.drawPath(path, Paint()..color = f.fill);
      canvas.drawPath(path, wirePaint);
    }

    for (final piste in pistes) {
      if (piste.points.length < 2) continue;
      final screenPts = <Offset>[];
      for (final pt in piste.points) {
        final h = _SkiMap3DState.terrainHeight(pt[0], pt[1], map) + 0.018;
        screenPts.add(_project(_Vec3(pt[0], h, pt[1]), size).screen);
      }
      pisteHitsOut.add(_ProjectedPisteHit(piste, screenPts));

      final isSelected = piste.id == selectedPisteId;
      final baseColor = _SkiMap3DState.difficultyColor(piste.difficulty, palette.isDark);

      if (piste.open) {
        if (isSelected) {
          _drawPolyline(
            canvas,
            screenPts,
            Paint()
              ..color = baseColor.withValues(alpha: 0.35)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 9.0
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
            ..strokeWidth = isSelected ? 4.0 : 2.5
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      } else {
        _drawDashedPolyline(
          canvas,
          screenPts,
          Paint()
            ..color = isSelected ? baseColor : palette.textMuted.withValues(alpha: 0.72)
            ..style = PaintingStyle.stroke
            ..strokeWidth = isSelected ? 3.2 : 1.7
            ..strokeCap = StrokeCap.round,
        );
      }
    }

    if (showLifts) {
      for (final lift in map.lifts) {
        final x1 = lift.start[0], z1 = lift.start[1];
        final x2 = lift.end[0], z2 = lift.end[1];
        final liftColor = lift.open
            ? (palette.isDark
                ? Colors.white.withValues(alpha: 0.85)
                : Colors.black.withValues(alpha: 0.8))
            : palette.textMuted.withValues(alpha: 0.4);

        final cablePts = <Offset>[];
        const segs = 5;
        for (int i = 0; i <= segs; i++) {
          final t = i / segs;
          final x = x1 + (x2 - x1) * t;
          final z = z1 + (z2 - z1) * t;
          final hGround = _SkiMap3DState.terrainHeight(x, z, map);
          final pGround = _project(_Vec3(x, hGround, z), size).screen;
          final pTop = _project(_Vec3(x, hGround + 0.065, z), size).screen;
          cablePts.add(pTop);

          canvas.drawLine(
            pGround,
            pTop,
            Paint()
              ..color = liftColor.withValues(alpha: 0.65)
              ..strokeWidth = 1.4,
          );
        }
        _drawPolyline(
          canvas,
          cablePts,
          Paint()
            ..color = liftColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = lift.type == 'gondola' ? 1.8 : 1.2,
        );
      }
    }

    for (final sec in map.sectors) {
      final h = _SkiMap3DState.terrainHeight(sec.x, sec.z, map) + 0.11;
      final pt = _project(_Vec3(sec.x, h, sec.z), size).screen;
      final tp = TextPainter(
        text: TextSpan(
          text: '${sec.name} · ${sec.elevation}m',
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 8.5,
            fontWeight: FontWeight.w600,
            color: palette.textSecondary.withValues(alpha: 0.9),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final bgRect = RRect.fromRectAndRadius(
        Rect.fromCenter(center: pt, width: tp.width + 8, height: tp.height + 4),
        const Radius.circular(4),
      );
      canvas.drawRRect(bgRect, Paint()..color = palette.bg.withValues(alpha: 0.72));
      tp.paint(canvas, Offset(pt.dx - tp.width / 2, pt.dy - tp.height / 2));
    }

    final projectedPois = <_ProjectedPoiHit>[];
    for (final poi in map.pois) {
      if (!visiblePois.contains(poi.type)) continue;
      final h = _SkiMap3DState.terrainHeight(poi.x, poi.z, map) + 0.055;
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

      canvas.drawCircle(hit.screen, r, Paint()..color = fill);
      canvas.drawCircle(
        hit.screen,
        r,
        Paint()
          ..color = isSel ? palette.accent : palette.borderStrong
          ..style = PaintingStyle.stroke
          ..strokeWidth = isSel ? 2.0 : 1.2,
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
