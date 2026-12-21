import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../models/resort.dart';
import '../services/gps_track_matcher.dart';
import '../services/native_bridge.dart';
import '../services/offline_map_cache_service.dart';
import '../services/osm_map_service.dart';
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
  WebViewController? _webCtrl;
  bool _webReady = false;
  OsmResortMapData? _osmData;
  String? _tileProxyBase;

  String _mapMode = 'satellite'; // 'satellite' | 'topo'
  String _openFilter = 'all'; // 'all' | 'open' | 'closed'
  bool _showLifts = true;
  final Set<String> _visiblePois = {'wc', 'cafe', 'rental', 'school', 'parking', 'medical'};

  OsmPiste? _selectedPiste;
  OsmPoi? _selectedPoi;

  // Live GPS state
  bool _gpsEnabled = false;
  GpsPosition? _userPos;
  GpsTrackMatch? _gpsMatch;
  double? _smoothedAltitudeM;
  double? _altitudeDeltaM;
  String? _lastSentGpsFeatureKey;
  String? _gpsError;
  bool _recenterNextFix = false;
  StreamSubscription<GpsPosition>? _gpsSub;
  StreamSubscription<String>? _gpsErrSub;

  // Offline tile cache state
  ResortOfflineCacheInfo? _offlineInfo;
  OfflineDownloadPlan? _offlinePlan;
  bool _isDownloadingOffline = false;
  bool _cancelOfflineDownload = false;
  int _offlineDone = 0;
  int _offlineTotal = 0;

  bool get _webViewSupported => WebViewPlatform.instance != null;

  @override
  void initState() {
    super.initState();
    _initMapData();
  }

  @override
  void dispose() {
    _cancelOfflineDownload = true;
    _gpsSub?.cancel();
    _gpsErrSub?.cancel();
    if (_gpsEnabled) {
      NativeBridge.stopLocationUpdates();
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant SkiMap3D oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resort.id != widget.resort.id ||
        oldWidget.resort.pistesOpen != widget.resort.pistesOpen ||
        oldWidget.resort.hasRealBreakdown != widget.resort.hasRealBreakdown) {
      _loadOsmForResort();
    }
  }

  Future<void> _initMapData() async {
    await _loadOsmForResort();
    if (!_webViewSupported || !mounted) return;

    _tileProxyBase = await OfflineMapCacheService.instance.ensureProxyUrl();
    if (!mounted) return;

    final ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFF09090B))
      ..addJavaScriptChannel(
        'CotaMapBridge',
        onMessageReceived: (msg) => _onJsMessage(msg.message),
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) {
            _webReady = true;
            _pushResortToWebView();
            if (_gpsEnabled && _userPos != null) {
              _pushGpsToWebView(_userPos!, recenter: false);
              _pushActiveGpsFeatureToWebView(_gpsMatch, force: true);
            }
          },
        ),
      );
    await ctrl.loadFlutterAsset('assets/map3d/map3d.html');
    if (mounted) {
      setState(() => _webCtrl = ctrl);
    }
  }

  Future<void> _loadOsmForResort() async {
    final data = await OsmMapService.loadForResort(widget.resort);
    final plan = OfflineMapCacheService.planTilesForResort(widget.resort, data);
    final info = await OfflineMapCacheService.instance.getCacheInfo(widget.resort.id);
    if (!mounted) return;
    GpsTrackMatch? recomputedMatch;
    if (_gpsEnabled && _userPos != null) {
      recomputedMatch = GpsTrackMatcher.match(
        lat: _userPos!.lat,
        lon: _userPos!.lon,
        resort: widget.resort,
        osmData: data,
        altitudeDeltaM: _altitudeDeltaM,
      );
    }
    setState(() {
      _osmData = data;
      _offlinePlan = plan;
      _offlineInfo = info;
      _selectedPiste = null;
      _selectedPoi = null;
      _gpsMatch = recomputedMatch;
      _lastSentGpsFeatureKey = null;
    });
    if (_webReady) {
      _pushResortToWebView();
      if (_gpsEnabled) {
        _pushActiveGpsFeatureToWebView(recomputedMatch, force: true);
      }
    }
  }

  Future<void> _toggleGps() async {
    widget.onTapHaptic?.call();
    if (_gpsEnabled) {
      await _gpsSub?.cancel();
      await _gpsErrSub?.cancel();
      _gpsSub = null;
      _gpsErrSub = null;
      await NativeBridge.stopLocationUpdates();
      _webCtrl?.runJavaScript('window.clearUserLocation && window.clearUserLocation();');
      if (mounted) {
        setState(() {
          _gpsEnabled = false;
          _userPos = null;
          _gpsMatch = null;
          _smoothedAltitudeM = null;
          _altitudeDeltaM = null;
          _lastSentGpsFeatureKey = null;
          _gpsError = null;
        });
      }
      return;
    }

    setState(() {
      _gpsEnabled = true;
      _gpsError = null;
      _gpsMatch = null;
      _smoothedAltitudeM = null;
      _altitudeDeltaM = null;
      _lastSentGpsFeatureKey = null;
      _recenterNextFix = true;
    });

    await _gpsSub?.cancel();
    await _gpsErrSub?.cancel();
    _gpsSub = NativeBridge.locationStream.listen((pos) {
      if (!mounted) return;
      final recenter = _recenterNextFix;
      _recenterNextFix = false;

      if (pos.altitudeM != null) {
        if (_smoothedAltitudeM == null) {
          _smoothedAltitudeM = pos.altitudeM;
          _altitudeDeltaM = 0.0;
        } else {
          final rawDelta = pos.altitudeM! - _smoothedAltitudeM!;
          _altitudeDeltaM = ((_altitudeDeltaM ?? 0.0) * 0.45) + (rawDelta * 0.55);
          _smoothedAltitudeM = (_smoothedAltitudeM! * 0.65) + (pos.altitudeM! * 0.35);
        }
      }

      final match = GpsTrackMatcher.match(
        lat: pos.lat,
        lon: pos.lon,
        resort: widget.resort,
        osmData: _osmData,
        previousMatch: _gpsMatch,
        altitudeDeltaM: _altitudeDeltaM,
      );

      setState(() {
        _userPos = pos;
        _gpsMatch = match;
        _gpsError = null;
      });
      _pushGpsToWebView(pos, recenter: recenter);
      _pushActiveGpsFeatureToWebView(match);
    });
    _gpsErrSub = NativeBridge.locationErrorStream.listen((code) {
      if (!mounted) return;
      setState(() {
        if (code == 'PERMISSION_DENIED') {
          _gpsError = 'Permiso GPS denegado';
          _gpsEnabled = false;
        } else if (code == 'GPS_DISABLED') {
          _gpsError = 'Activa el GPS del móvil';
          _gpsEnabled = false;
        } else {
          _gpsError = 'Sin señal GPS ahora';
        }
      });
    });

    final ok = await NativeBridge.startLocationUpdates();
    if (!ok && mounted && _gpsError == null) {
      setState(() {
        _gpsError = 'GPS no disponible en este dispositivo';
        _gpsEnabled = false;
      });
    }
  }

  void _pushGpsToWebView(GpsPosition pos, {required bool recenter}) {
    final ctrl = _webCtrl;
    if (ctrl == null || !_webReady) return;
    final altArg = pos.altitudeM != null ? pos.altitudeM!.toStringAsFixed(1) : 'null';
    ctrl.runJavaScript(
      'window.setUserLocation && window.setUserLocation('
      '${pos.lat}, ${pos.lon}, $altArg, ${pos.accuracyM.toStringAsFixed(1)}, $recenter);',
    );
  }

  void _pushActiveGpsFeatureToWebView(GpsTrackMatch? match, {bool force = false}) {
    final ctrl = _webCtrl;
    if (ctrl == null || !_webReady) return;
    final kind = match?.activeFeatureKind;
    final id = match?.activeFeatureId;
    final key = (kind != null && id != null) ? '$kind:$id' : null;
    if (!force && key == _lastSentGpsFeatureKey) return;
    _lastSentGpsFeatureKey = key;
    final kindArg = kind != null ? jsonEncode(kind) : 'null';
    final idArg = id != null ? jsonEncode(id) : 'null';
    ctrl.runJavaScript(
      'window.setActiveGpsFeature && window.setActiveGpsFeature($kindArg, $idArg);',
    );
  }

  String _formatAltitudeM(double? altM) {
    if (altM == null) return '';
    return '${altM.round()} m';
  }

  (String primary, String? secondary) _gpsBannerLines() {
    if (_gpsError != null) return (_gpsError!, null);
    final pos = _userPos;
    if (pos == null) return ('Buscando señal GPS…', null);

    final match = _gpsMatch ??
        GpsTrackMatcher.match(
          lat: pos.lat,
          lon: pos.lon,
          resort: widget.resort,
          osmData: _osmData,
          altitudeDeltaM: _altitudeDeltaM,
        );
    final altText = pos.altitudeM != null ? 'Cota ${_formatAltitudeM(pos.altitudeM)}' : null;

    switch (match.kind) {
      case GpsMatchKind.piste:
        final piste = match.piste!;
        final closedSuffix = piste.open ? '' : ' (cerrada)';
        final title = '${piste.name}$closedSuffix';
        return (
          altText != null ? '$title · $altText' : 'En pista · $title',
          null,
        );
      case GpsMatchKind.lift:
        final liftName = GpsTrackMatcher.formatLiftName(match.lift!);
        return (
          altText != null ? '$liftName · $altText' : 'En remonte · $liftName',
          null,
        );
      case GpsMatchKind.resortArea:
        if (!match.hasVectorTracks) {
          final rangeLabel =
              'Base ${widget.resort.elevationMin}–Cima ${widget.resort.elevationMax} m';
          final topLine = altText != null
              ? 'En estación · $altText ($rangeLabel)'
              : 'En estación · $rangeLabel';
          return (topLine, 'Sin pistas vectoriales OSM para este dominio');
        }
        return (
          altText != null ? 'En la estación · $altText' : 'GPS activo en estación',
          null,
        );
      case GpsMatchKind.outside:
        final distKm = match.distanceToResortKm;
        final distLabel =
            distKm >= 100 ? '${distKm.round()} km' : '${distKm.toStringAsFixed(1)} km';
        return (
          altText != null ? 'A $distLabel · $altText' : 'A $distLabel de la estación',
          null,
        );
    }
  }

  Future<void> _downloadOfflineMap() async {
    if (_isDownloadingOffline) return;
    widget.onTapHaptic?.call();
    _cancelOfflineDownload = false;
    final total = _offlinePlan?.tiles.length ?? 0;
    setState(() {
      _isDownloadingOffline = true;
      _offlineDone = 0;
      _offlineTotal = total;
    });

    final info = await OfflineMapCacheService.instance.downloadResort(
      widget.resort,
      _osmData,
      onProgress: (done, tot) {
        if (!mounted) return;
        setState(() {
          _offlineDone = done;
          _offlineTotal = tot;
        });
      },
      isCancelled: () => _cancelOfflineDownload,
    );

    if (!mounted) return;
    setState(() {
      _isDownloadingOffline = false;
      if (info != null) _offlineInfo = info;
    });

    if (info != null && _webReady) {
      _webCtrl?.runJavaScript('window.reloadTiles && window.reloadTiles();');
    }
  }

  Future<void> _deleteOfflineMap() async {
    widget.onTapHaptic?.call();
    await OfflineMapCacheService.instance.deleteResortCache(widget.resort.id);
    if (!mounted) return;
    setState(() => _offlineInfo = null);
  }

  void _pushResortToWebView() {
    final ctrl = _webCtrl;
    final data = _osmData;
    if (ctrl == null || data == null || !mounted) return;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final payload = {
      'id': widget.resort.id,
      'name': widget.resort.name,
      'lat': widget.resort.lat,
      'lon': widget.resort.lon,
      'isDark': isDark,
      'mode': _mapMode,
      'openFilter': _openFilter,
      'showLifts': _showLifts,
      'visiblePois': _visiblePois.toList(),
      'tileProxyBase': _tileProxyBase,
      'pistes': data.pistes
          .map((p) => {
                'id': p.id,
                'n': p.name,
                'd': p.difficulty,
                'l': p.lengthKm,
                'open': p.open,
                'c': p.coords,
              })
          .toList(),
      'lifts': data.lifts
          .map((l) => {'id': l.id, 'n': l.name, 't': l.type, 'c': l.coords})
          .toList(),
      'pois': data.pois
          .map((po) => {'id': po.id, 't': po.type, 'n': po.name, 'x': po.lon, 'y': po.lat})
          .toList(),
    };
    final encoded = jsonEncode(jsonEncode(payload));
    ctrl.runJavaScript('window.initResort3D && window.initResort3D($encoded);');
  }

  void _pushFiltersToWebView() {
    final ctrl = _webCtrl;
    if (ctrl == null || !_webReady) return;
    final cfg = {
      'openFilter': _openFilter,
      'showLifts': _showLifts,
      'visiblePois': _visiblePois.toList(),
      'selectedPisteId': _selectedPiste?.id,
      'selectedPoiId': _selectedPoi?.id,
    };
    final encoded = jsonEncode(jsonEncode(cfg));
    ctrl.runJavaScript('window.updateFilters && window.updateFilters($encoded);');
  }

  void _onJsMessage(String raw) {
    if (!mounted) return;
    try {
      final msg = jsonDecode(raw) as Map<String, dynamic>;
      final type = msg['type'] as String?;
      if (type == 'piste') {
        final pm = msg['piste'] as Map<String, dynamic>;
        final id = pm['id']?.toString() ?? '';
        final found = _osmData?.pistes.where((e) => e.id == id).firstOrNull;
        widget.onTapHaptic?.call();
        setState(() {
          _selectedPiste = found ??
              OsmPiste(
                id: id,
                name: (pm['n'] as String?) ?? 'Pista',
                difficulty: (pm['d'] as String?) ?? 'blue',
                lengthKm: (pm['l'] as num?)?.toDouble() ?? 0.5,
                coords: const [],
                open: pm['open'] == true,
              );
          _selectedPoi = null;
        });
      } else if (type == 'poi') {
        final pm = msg['poi'] as Map<String, dynamic>;
        widget.onTapHaptic?.call();
        setState(() {
          _selectedPoi = OsmPoi(
            id: (pm['id'] ?? '').toString(),
            type: (pm['t'] as String?) ?? 'cafe',
            name: (pm['n'] as String?) ?? 'Servicio',
            lon: (pm['x'] as num?)?.toDouble() ?? widget.resort.lon,
            lat: (pm['y'] as num?)?.toDouble() ?? widget.resort.lat,
          );
          _selectedPiste = null;
        });
      } else if (type == 'clear') {
        setState(() {
          _selectedPiste = null;
          _selectedPoi = null;
        });
      }
    } catch (_) {}
  }

  void _toggleMapMode() {
    widget.onTapHaptic?.call();
    setState(() {
      _mapMode = _mapMode == 'satellite' ? 'topo' : 'satellite';
    });
    _webCtrl?.runJavaScript('window.setMapStyleMode && window.setMapStyleMode("$_mapMode");');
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
                  '${widget.resort.pistesOpen}/${widget.resort.pistesTotal} pistas abiertas · Relieve 3D real',
                  style: monoStyle(context, size: 10, color: context.cota.textMuted),
                ),
              ],
            ),
          ),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(10),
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
    final allPistes = _osmData?.pistes ?? const <OsmPiste>[];
    final allPois = _osmData?.pois ?? const <OsmPoi>[];
    final openCount = allPistes.where((e) => e.open).length;
    final closedCount = allPistes.length - openCount;

    final filteredPistes = allPistes.where((e) {
      if (_openFilter == 'open') return e.open;
      if (_openFilter == 'closed') return !e.open;
      return true;
    }).toList();

    final mapViewport = ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Container(
        color: const Color(0xFF09090B),
        child: Stack(
          children: [
            if (_webCtrl != null && _webViewSupported)
              WebViewWidget(
                controller: _webCtrl!,
                // Eagerly claim touch inside the 3D viewport so orbiting/panning NEVER fights page scroll
                gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
                  Factory<OneSequenceGestureRecognizer>(() => EagerGestureRecognizer()),
                },
              )
            else
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.terrain_rounded, size: 32, color: Colors.white54),
                      const SizedBox(height: 8),
                      Text(
                        'Mapa 3D Real · ${widget.resort.name}',
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${allPistes.length} pistas · ${allPois.length} servicios',
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11,
                          color: Colors.white60,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            // Top-left style toggle pill (Satélite 3D / Relieve 3D)
            Positioned(
              top: 10,
              left: 10,
              child: GestureDetector(
                onTap: _toggleMapMode,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  decoration: BoxDecoration(
                    color: p.bg.withValues(alpha: 0.86),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: p.borderStrong),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _mapMode == 'satellite' ? Icons.satellite_alt_rounded : Icons.terrain_rounded,
                        size: 12,
                        color: p.textPrimary,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        _mapMode == 'satellite' ? 'SATÉLITE 3D' : 'RELIEVE 3D',
                        style: monoStyle(context, size: 8.5, weight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // Top-right 1-thumb 3D camera controls (2 compact rows to prevent overlap on 360dp phones)
            Positioned(
              top: 10,
              right: 10,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _camCtrlBtn(
                        _gpsEnabled ? Icons.gps_fixed_rounded : Icons.gps_not_fixed_rounded,
                        _toggleGps,
                        highlighted: _gpsEnabled,
                      ),
                      const SizedBox(width: 5),
                      _camCtrlBtn(Icons.threed_rotation_rounded, () {
                        widget.onTapHaptic?.call();
                        _webCtrl?.runJavaScript('window.toggleTilt && window.toggleTilt();');
                      }),
                      const SizedBox(width: 5),
                      _camCtrlBtn(Icons.center_focus_strong_rounded, () {
                        widget.onTapHaptic?.call();
                        _webCtrl?.runJavaScript('window.resetCamera && window.resetCamera();');
                      }),
                      if (!widget.fullscreen) ...[
                        const SizedBox(width: 5),
                        _camCtrlBtn(Icons.fullscreen_rounded, _openFullscreen),
                      ],
                    ],
                  ),
                  const SizedBox(height: 5),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _camCtrlBtn(Icons.remove_rounded, () {
                        widget.onTapHaptic?.call();
                        _webCtrl?.runJavaScript('window.stepZoom && window.stepZoom(-0.8);');
                      }),
                      const SizedBox(width: 5),
                      _camCtrlBtn(Icons.add_rounded, () {
                        widget.onTapHaptic?.call();
                        _webCtrl?.runJavaScript('window.stepZoom && window.stepZoom(0.8);');
                      }),
                      const SizedBox(width: 5),
                      _camCtrlBtn(Icons.rotate_right_rounded, () {
                        widget.onTapHaptic?.call();
                        _webCtrl?.runJavaScript('window.rotateBy && window.rotateBy(60);');
                      }),
                    ],
                  ),
                ],
              ),
            ),
            // Live GPS altitude & detected piste/lift pill (placed above legend bar for full width & zero button overlap)
            if (_gpsEnabled || _gpsError != null)
              Positioned(
                bottom: 38,
                left: 10,
                right: 10,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _buildGpsPill(p),
                ),
              ),
            // Bottom legend bar
            Positioned(
              bottom: 8,
              left: 10,
              right: 10,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: p.bg.withValues(alpha: 0.86),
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
                        '— Abierta  -- Cerrada · 2 dedos: rotar/inclinar',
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
            Expanded(child: mapViewport)
          else
            SizedBox(height: 285, width: double.infinity, child: mapViewport),
          const SizedBox(height: 9),
          _buildOfflineBar(p),
          const SizedBox(height: 9),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _statusFilterChip('Todas (${allPistes.length})', 'all'),
                _statusFilterChip('Abiertas ($openCount)', 'open'),
                _statusFilterChip('Cerradas ($closedCount)', 'closed'),
                const SizedBox(width: 4),
                _toggleLayerChip('Remontes (${_osmData?.lifts.length ?? 0})', Icons.cable_rounded, _showLifts, () {
                  widget.onTapHaptic?.call();
                  setState(() => _showLifts = !_showLifts);
                  _pushFiltersToWebView();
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
                final count = allPois.where((e) => e.type == type).length;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: _toggleLayerChip(
                    count > 0 ? '${poiShortLabel(type)} ($count)' : poiShortLabel(type),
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
                      _pushFiltersToWebView();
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
          if (filteredPistes.isNotEmpty) ...[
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
                      if (!selected) {
                        _webCtrl?.runJavaScript(
                          'window.focusPiste && window.focusPiste(${jsonEncode(piste.id)});',
                        );
                      } else {
                        _pushFiltersToWebView();
                      }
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
        ],
      ),
    );
  }

  Widget _buildGpsPill(CotaPalette p) {
    final (primary, secondary) = _gpsBannerLines();
    final match = _gpsMatch;
    final hasError = _gpsError != null;

    Widget leadingIcon;
    if (hasError) {
      leadingIcon = Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(color: p.textMuted, shape: BoxShape.circle),
      );
    } else if (match?.kind == GpsMatchKind.piste && match?.piste != null) {
      final piste = match!.piste!;
      final diffCol = difficultyColor(piste.difficulty, p.isDark);
      leadingIcon = Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(
          color: piste.open ? diffCol : Colors.transparent,
          shape: BoxShape.circle,
          border: Border.all(
            color: piste.open
                ? (piste.difficulty == 'black' ? const Color(0xFF3B82F6) : Colors.white)
                : diffCol,
            width: 1.5,
          ),
        ),
      );
    } else if (match?.kind == GpsMatchKind.lift) {
      leadingIcon = const Icon(
        Icons.cable_rounded,
        size: 13,
        color: Color(0xFF3B82F6),
      );
    } else {
      leadingIcon = Container(
        width: 7,
        height: 7,
        decoration: const BoxDecoration(
          color: Color(0xFF3B82F6),
          shape: BoxShape.circle,
        ),
      );
    }

    return GestureDetector(
      onTap: () {
        if (_userPos != null) {
          widget.onTapHaptic?.call();
          _pushGpsToWebView(_userPos!, recenter: true);
        } else if (_gpsError != null) {
          setState(() => _gpsError = null);
        }
      },
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: 9,
          vertical: secondary != null ? 5 : 4.5,
        ),
        decoration: BoxDecoration(
          color: p.bg.withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(secondary != null ? 10 : 999),
          border: Border.all(
            color: hasError ? p.borderStrong : const Color(0xFF3B82F6),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            leadingIcon,
            const SizedBox(width: 6),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    primary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: monoStyle(context, size: 9.5, weight: FontWeight.w600),
                  ),
                  if (secondary != null)
                    Text(
                      secondary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: monoStyle(context, size: 8.5, color: p.textSecondary),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOfflineBar(CotaPalette p) {
    final info = _offlineInfo;
    final estMb = (_offlinePlan?.estimatedMb ?? 2.4).toStringAsFixed(1);

    if (_isDownloadingOffline) {
      final frac = _offlineTotal > 0 ? (_offlineDone / _offlineTotal).clamp(0.0, 1.0) : 0.0;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: p.bg,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: p.borderStrong),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Descargando mapa 3D offline · ${(frac * 100).round()}% ($_offlineDone/$_offlineTotal)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: monoStyle(context, size: 10, weight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 6),
                GestureDetector(
                  onTap: () => setState(() => _cancelOfflineDownload = true),
                  child: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: frac > 0 ? frac : null,
                minHeight: 4,
                backgroundColor: p.surface3,
                valueColor: AlwaysStoppedAnimation(p.accent),
              ),
            ),
          ],
        ),
      );
    }

    if (info != null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: p.bg,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: p.borderStrong),
        ),
        child: Row(
          children: [
            Icon(Icons.offline_pin_rounded, size: 15, color: p.textPrimary),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                'Mapa offline listo · ${info.formattedSize} (${info.tileCount} tiles)',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: monoStyle(context, size: 10, weight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 6),
            GestureDetector(
              onTap: _downloadOfflineMap,
              child: Tooltip(
                message: 'Actualizar caché offline',
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(Icons.refresh_rounded, size: 15, color: p.textSecondary),
                ),
              ),
            ),
            const SizedBox(width: 2),
            GestureDetector(
              onTap: _deleteOfflineMap,
              child: Tooltip(
                message: 'Eliminar mapa offline',
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(Icons.delete_outline_rounded, size: 15, color: p.textMuted),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Material(
      color: p.bg,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        onTap: _downloadOfflineMap,
        borderRadius: BorderRadius.circular(11),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: p.border),
          ),
          child: Row(
            children: [
              Icon(Icons.download_for_offline_outlined, size: 15, color: p.textSecondary),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  'Guardar mapa 3D offline (~$estMb MB · sin cobertura en pista)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: p.textSecondary, fontWeight: FontWeight.w500),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                'Descargar',
                style: monoStyle(context, size: 10, weight: FontWeight.w700),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _camCtrlBtn(IconData icon, VoidCallback onTap, {bool highlighted = false}) {
    final p = context.cota;
    return Material(
      color: highlighted ? const Color(0xFF3B82F6) : p.bg.withValues(alpha: 0.86),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: highlighted ? const Color(0xFF60A5FA) : p.borderStrong,
            ),
          ),
          child: Icon(
            icon,
            size: 15,
            color: highlighted ? Colors.white : p.textPrimary,
          ),
        ),
      ),
    );
  }

  Widget _legendDot(Color c, String letter) {
    return Padding(
      padding: const EdgeInsets.only(right: 5),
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
          _pushFiltersToWebView();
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

  Widget _buildPisteInspector(OsmPiste piste, CotaPalette p) {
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
                  '${difficultyLabel(piste.difficulty)} · ${piste.lengthKm.toStringAsFixed(2)} km · Traza GPS real (OSM)',
                  style: monoStyle(context, size: 10, color: p.textSecondary),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () {
              setState(() => _selectedPiste = null);
              _pushFiltersToWebView();
            },
            icon: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _buildPoiInspector(OsmPoi poi, CotaPalette p) {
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
                  '${poiShortLabel(poi.type)} · Ubicación GPS real en pistas',
                  style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () {
              setState(() => _selectedPoi = null);
              _pushFiltersToWebView();
            },
            icon: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
          ),
        ],
      ),
    );
  }
}
