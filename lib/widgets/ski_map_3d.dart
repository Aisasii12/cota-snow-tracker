import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../models/friend_group.dart';
import '../models/resort.dart';
import '../screens/friend_groups_screen.dart';
import '../services/app_controller.dart';
import '../services/gps_track_matcher.dart';
import '../services/native_bridge.dart';
import '../services/offline_map_cache_service.dart';
import '../services/osm_map_service.dart';
import '../theme/app_theme.dart';

class SkiMap3D extends StatefulWidget {
  final Resort resort;
  final AppController? controller;
  final bool fullscreen;
  final bool initialEnableGps;
  final VoidCallback? onTapHaptic;

  const SkiMap3D({
    super.key,
    required this.resort,
    this.controller,
    this.fullscreen = false,
    this.initialEnableGps = false,
    this.onTapHaptic,
  });

  @override
  State<SkiMap3D> createState() => SkiMap3DState();
}

class SkiMap3DState extends State<SkiMap3D> {
  WebViewController? _webCtrl;
  bool _webReady = false;
  OsmResortMapData? _osmData;
  String? _tileProxyBase;

  // Snapshot of the last resort state applied to _osmData (Resort is mutated in-place).
  String? _loadedResortId;
  int _loadedPistesOpen = -1;
  int _loadedLiftsOpen = -1;
  String _loadedStatus = '';
  bool _loadedHasRealBreakdown = false;
  int _loadedLiveStatusVersion = -1;

  bool _is3D = true;
  bool _showPistes = true;
  String _openFilter = 'all'; // 'all' | 'open' | 'closed'
  bool _showLifts = true;
  String _liftFilter = 'all'; // 'all' | 'open' | 'closed'
  final Set<String> _visiblePois = {'wc', 'cafe', 'rental', 'school', 'parking', 'medical'};

  OsmPiste? _selectedPiste;
  OsmLift? _selectedLift;
  OsmPoi? _selectedPoi;
  FriendMemberLocation? _selectedFriend;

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
    widget.controller?.friendGroupService.addListener(_onFriendsChanged);
    _initMapData();
    if (widget.initialEnableGps) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_gpsEnabled) {
          _centerOnUserLocation();
        }
      });
    }
  }

  @override
  void dispose() {
    widget.controller?.friendGroupService.removeListener(_onFriendsChanged);
    _cancelOfflineDownload = true;
    _gpsSub?.cancel();
    _gpsErrSub?.cancel();
    if (_gpsEnabled) {
      NativeBridge.stopLocationUpdates();
    }
    super.dispose();
  }

  void _syncSimulatedUserPosIfNeeded({bool recenter = false}) {
    final fg = widget.controller?.friendGroupService;
    if (fg == null) return;
    if (fg.isSimulating &&
        fg.simulatedResortId == widget.resort.id &&
        fg.simulatedUserPosition != null) {
      final pos = fg.simulatedUserPosition!;
      final match = GpsTrackMatcher.match(
        lat: pos.lat,
        lon: pos.lon,
        resort: widget.resort,
        osmData: _osmData,
      );
      _gpsEnabled = true;
      _gpsError = null;
      _userPos = pos;
      _gpsMatch = match;
      _pushGpsToWebView(pos, recenter: recenter);
      _pushActiveGpsFeatureToWebView(match, force: true);
    }
  }

  void _onFriendsChanged() {
    if (!mounted) return;
    if (_selectedFriend != null) {
      final fg = widget.controller?.friendGroupService;
      final refreshed = fg?.activeGroup?.members[_selectedFriend!.memberId];
      _selectedFriend = refreshed;
    }
    _syncSimulatedUserPosIfNeeded(recenter: false);
    setState(() {});
    _pushFriendsToWebView();
  }

  @override
  void didUpdateWidget(covariant SkiMap3D oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.friendGroupService.removeListener(_onFriendsChanged);
      widget.controller?.friendGroupService.addListener(_onFriendsChanged);
    }
    final r = widget.resort;
    if (_loadedResortId != r.id ||
        _loadedPistesOpen != r.pistesOpen ||
        _loadedLiftsOpen != r.liftsOpen ||
        _loadedStatus != r.status ||
        _loadedHasRealBreakdown != r.hasRealBreakdown ||
        _loadedLiveStatusVersion != r.livePisteStatusVersion) {
      _loadOsmForResort();
    }
  }

  /// Activa y filtra tanto las pistas como los remontes en "Abiertos".
  void filterOpenPistesAndLifts() {
    setState(() {
      _showPistes = true;
      _openFilter = 'open';
      _showLifts = true;
      _liftFilter = 'open';
      if (_selectedPiste != null && !_selectedPiste!.open) {
        _selectedPiste = null;
      }
      if (_selectedLift != null && !_selectedLift!.open) {
        _selectedLift = null;
      }
    });
    _pushFiltersToWebView();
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
            _pushFriendsToWebView();
            if (mounted) {
              setState(() => _syncSimulatedUserPosIfNeeded(recenter: false));
            }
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
    final r = widget.resort;
    _loadedResortId = r.id;
    _loadedPistesOpen = r.pistesOpen;
    _loadedLiftsOpen = r.liftsOpen;
    _loadedStatus = r.status;
    _loadedHasRealBreakdown = r.hasRealBreakdown;
    _loadedLiveStatusVersion = r.livePisteStatusVersion;

    final data = await OsmMapService.loadForResort(r);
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
      _selectedLift = null;
      _selectedPoi = null;
      _gpsMatch = recomputedMatch;
      _lastSentGpsFeatureKey = null;
    });
    if (_webReady) {
      _pushResortToWebView();
      _pushFriendsToWebView();
      _syncSimulatedUserPosIfNeeded(recenter: false);
      if (_gpsEnabled) {
        _pushActiveGpsFeatureToWebView(recomputedMatch, force: true);
      }
    }
  }

  Future<void> _disableGps() async {
    widget.onTapHaptic?.call();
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
  }

  Future<void> _centerOnUserLocation() async {
    if (_gpsEnabled || _gpsError != null) {
      await _disableGps();
      return;
    }
    widget.onTapHaptic?.call();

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

  void _toggle2d3d() {
    widget.onTapHaptic?.call();
    setState(() => _is3D = !_is3D);
    _webCtrl?.runJavaScript('window.set3DMode && window.set3DMode($_is3D);');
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
      'is3D': _is3D,
      'openFilter': _openFilter,
      'showPistes': _showPistes,
      'showLifts': _showLifts,
      'liftFilter': _liftFilter,
      'visiblePois': _visiblePois.toList(),
      'tileProxyBase': _tileProxyBase,
      'pistes': data.pistes
          .map((p) => {
                'id': p.id,
                'n': p.name,
                'd': p.difficulty,
                'l': p.lengthKm,
                'open': p.open,
                's': p.segments,
              })
          .toList(),
      'lifts': data.lifts
          .map((l) => {
                'id': l.id,
                'n': l.name,
                't': l.type,
                'open': l.open,
                'len': l.lengthKm,
                'close': l.closingTime,
                'c': l.coords,
              })
          .toList(),
      'pois': data.pois
          .map((po) => {'id': po.id, 't': po.type, 'n': po.name, 'x': po.lon, 'y': po.lat})
          .toList(),
    };
    final encoded = jsonEncode(jsonEncode(payload));
    ctrl.runJavaScript('window.initResort3D && window.initResort3D($encoded);');
  }

  void _pushFriendsToWebView() {
    final ctrl = _webCtrl;
    final fg = widget.controller?.friendGroupService;
    if (ctrl == null || !_webReady || fg == null) return;
    final now = DateTime.now();
    final friends = fg.membersForResort(widget.resort, includeSelf: false);
    final payload = friends
        .map((m) => {
              'id': m.memberId,
              'name': m.name,
              'initials': m.initials,
              'color': m.colorHex,
              'lat': m.lat,
              'lon': m.lon,
              'live': m.isLiveAt(now) && !fg.isOfflineFallback,
            })
        .toList();
    final encoded = jsonEncode(jsonEncode(payload));
    ctrl.runJavaScript('window.setFriendsLocations && window.setFriendsLocations($encoded);');
  }

  void _openFriendsScreen() {
    final c = widget.controller;
    if (c == null) return;
    widget.onTapHaptic?.call();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => FriendGroupsScreen(controller: c),
      ),
    );
  }

  void _pushFiltersToWebView() {
    final ctrl = _webCtrl;
    if (ctrl == null || !_webReady) return;
    final cfg = {
      'openFilter': _openFilter,
      'showPistes': _showPistes,
      'showLifts': _showLifts,
      'liftFilter': _liftFilter,
      'visiblePois': _visiblePois.toList(),
      'selectedPisteId': _selectedPiste?.id,
      'selectedLiftId': _selectedLift?.id,
      'selectedPoiId': _selectedPoi?.id,
      'selectedFriendId': _selectedFriend?.memberId,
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
          _selectedLift = null;
          _selectedPoi = null;
          _selectedFriend = null;
        });
      } else if (type == 'lift') {
        final lm = msg['lift'] as Map<String, dynamic>;
        final id = lm['id']?.toString() ?? '';
        final found = _osmData?.lifts.where((e) => e.id == id).firstOrNull;
        final liftType = (lm['t'] as String?) ?? 'chair';
        widget.onTapHaptic?.call();
        setState(() {
          _selectedLift = found ??
              OsmLift(
                id: id,
                name: (lm['n'] as String?) ?? 'Remonte',
                type: liftType,
                coords: const [],
                lengthKm: (lm['len'] as num?)?.toDouble() ?? 0.0,
                closingTime: (lm['close'] as String?) ??
                    OsmMapService.closingTimeForLift(widget.resort, liftType),
                open: lm['open'] != false,
              );
          _selectedPiste = null;
          _selectedPoi = null;
          _selectedFriend = null;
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
          _selectedLift = null;
          _selectedFriend = null;
        });
      } else if (type == 'friend') {
        final memberId = msg['memberId']?.toString() ?? '';
        final found = widget.controller?.friendGroupService.activeGroup?.members[memberId];
        if (found != null) {
          widget.onTapHaptic?.call();
          setState(() {
            _selectedFriend = found;
            _selectedPiste = null;
            _selectedLift = null;
            _selectedPoi = null;
          });
        }
      } else if (type == 'clear') {
        setState(() {
          _selectedPiste = null;
          _selectedLift = null;
          _selectedPoi = null;
          _selectedFriend = null;
        });
      }
    } catch (_) {}
  }

  void _openFullscreen() {
    widget.onTapHaptic?.call();
    final ctrl = widget.controller;
    final resortId = widget.resort.id;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) {
          Widget buildPage(BuildContext ctx, Resort r) => Scaffold(
                appBar: AppBar(
                  titleSpacing: 0,
                  title: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Mapa 3D · ${r.name}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                      ),
                      Text(
                        '${r.pistesOpen}/${r.pistesTotal} pistas abiertas · Satélite 3D',
                        style: monoStyle(ctx, size: 10, color: ctx.cota.textMuted),
                      ),
                    ],
                  ),
                ),
                body: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: SkiMap3D(
                      resort: r,
                      controller: ctrl,
                      fullscreen: true,
                      onTapHaptic: widget.onTapHaptic,
                    ),
                  ),
                ),
              );

          if (ctrl != null) {
            return ListenableBuilder(
              listenable: ctrl,
              builder: (ctx, _) => buildPage(ctx, ctrl.resortById(resortId) ?? widget.resort),
            );
          }
          return Builder(builder: (ctx) => buildPage(ctx, widget.resort));
        },
      ),
    );
  }

  static String liftTypeLabel(String type) {
    switch (type) {
      case 'gondola':
      case 'cable_car':
        return 'TELECABINA';
      case 'chair':
        return 'TELESILLA';
      case 'drag':
        return 'TELESQUÍ';
      case 'carpet':
        return 'CINTA';
      default:
        return 'REMONTE';
    }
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
        return const Color(0xFF09090B);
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

  static int _difficultyOrder(String diff) {
    switch (diff) {
      case 'green':
        return 0;
      case 'blue':
        return 1;
      case 'red':
        return 2;
      case 'black':
      default:
        return 3;
    }
  }

  static String _alphaKey(String raw) {
    final s = raw.trim().toLowerCase();
    const accents = {
      'á': 'a', 'à': 'a', 'ä': 'a', 'â': 'a',
      'é': 'e', 'è': 'e', 'ë': 'e', 'ê': 'e',
      'í': 'i', 'ì': 'i', 'ï': 'i', 'î': 'i',
      'ó': 'o', 'ò': 'o', 'ö': 'o', 'ô': 'o',
      'ú': 'u', 'ù': 'u', 'ü': 'u', 'û': 'u',
      'ñ': 'n', 'ç': 'c',
    };
    final buf = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      final ch = s[i];
      buf.write(accents[ch] ?? ch);
    }
    return buf.toString();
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
    final listedPistes = allPistes.where((e) => !e.isConnector).toList();
    final allLifts = _osmData?.lifts ?? const <OsmLift>[];
    final allPois = _osmData?.pois ?? const <OsmPoi>[];

    // Contadores unificados con el parte oficial de las tarjetas (abiertas + cerradas == total)
    final osmOpenPistes = listedPistes.where((e) => e.open).length;
    final totalPistes =
        widget.resort.pistesTotal > 0 ? widget.resort.pistesTotal : listedPistes.length;
    final openCount = widget.resort.pistesTotal > 0
        ? (widget.resort.isOpenStatus ? widget.resort.pistesOpen.clamp(0, totalPistes) : 0)
        : osmOpenPistes;
    final closedCount = (totalPistes - openCount).clamp(0, totalPistes);

    final osmOpenLifts = allLifts.where((e) => e.open).length;
    final totalLifts =
        widget.resort.liftsTotal > 0 ? widget.resort.liftsTotal : allLifts.length;
    final openLiftsCount = widget.resort.liftsTotal > 0
        ? (widget.resort.isOpenStatus ? widget.resort.liftsOpen.clamp(0, totalLifts) : 0)
        : osmOpenLifts;
    final closedLiftsCount = (totalLifts - openLiftsCount).clamp(0, totalLifts);

    final filteredPistes = listedPistes.where((e) {
      if (_openFilter == 'open') return e.open;
      if (_openFilter == 'closed') return !e.open;
      return true;
    }).toList()
      ..sort((a, b) {
        // 1) Verde -> Azul -> Roja -> Negra
        final diffCmp = _difficultyOrder(a.difficulty).compareTo(_difficultyOrder(b.difficulty));
        if (diffCmp != 0) return diffCmp;
        // 2) Abiertas primero, cerradas después
        if (a.open != b.open) return a.open ? -1 : 1;
        // 3) Orden alfabético A -> Z (sin tildes)
        return _alphaKey(a.name).compareTo(_alphaKey(b.name));
      });

    final filteredLifts = allLifts.where((e) {
      if (_liftFilter == 'open') return e.open;
      if (_liftFilter == 'closed') return !e.open;
      return true;
    }).toList()
      ..sort((a, b) {
        // 1) Abiertos primero, cerrados después
        if (a.open != b.open) return a.open ? -1 : 1;
        // 2) Orden alfabético A -> Z (sin tildes)
        return _alphaKey(a.name).compareTo(_alphaKey(b.name));
      });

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
                        '${listedPistes.length} pistas · ${allPois.length} servicios',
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
            // Top-right minimal map controls: 2D/3D, center on location, and fullscreen
            Positioned(
              top: 10,
              right: 10,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _mode2d3dBtn(),
                  if (widget.controller != null) ...[
                    const SizedBox(width: 6),
                    _camCtrlBtn(
                      Icons.groups_rounded,
                      _openFriendsScreen,
                      tooltip: 'Grupo de amigos',
                      highlighted: widget.controller!.friendGroupService.activeGroup != null,
                    ),
                  ],
                  const SizedBox(width: 6),
                  _camCtrlBtn(
                    _gpsEnabled ? Icons.gps_fixed_rounded : Icons.my_location_rounded,
                    _centerOnUserLocation,
                    tooltip: _gpsEnabled ? 'Ocultar mi ubicación' : 'Mostrar mi ubicación',
                    highlighted: _gpsEnabled,
                  ),
                  if (!widget.fullscreen) ...[
                    const SizedBox(width: 6),
                    _camCtrlBtn(
                      Icons.fullscreen_rounded,
                      _openFullscreen,
                      tooltip: 'Pantalla completa',
                    ),
                  ],
                ],
              ),
            ),
            // Live GPS altitude & detected piste/lift pill (placed above legend bar for full width & zero button overlap)
              // Aviso GPS + leyenda en una misma columna inferior para que jamás se solapen
            Positioned(
              bottom: 8,
              left: 10,
              right: 10,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_gpsEnabled || _gpsError != null) ...[
                    _buildGpsPill(p),
                    const SizedBox(height: 6),
                  ],
                  IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: p.bg.withValues(alpha: 0.88),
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
                          _legendDot(difficultyColor('black', p.isDark), 'N', isBlack: true),
                          const SizedBox(width: 4),
                          Text(
                            '— Abierta  -- Cerrada · 2 dedos: rotar/inclinar',
                            style: monoStyle(context, size: 8.5, color: p.textSecondary),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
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
          if (widget.controller != null &&
              widget.controller!.friendGroupService.activeGroup != null) ...[
            const SizedBox(height: 8),
            _buildFriendsBar(p),
          ],
          const SizedBox(height: 9),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _toggleLayerChip(
                  'Pistas ($totalPistes)',
                  Icons.downhill_skiing_rounded,
                  _showPistes,
                  () {
                    widget.onTapHaptic?.call();
                    setState(() {
                      _showPistes = !_showPistes;
                      if (!_showPistes) _selectedPiste = null;
                    });
                    _pushFiltersToWebView();
                  },
                ),
                const SizedBox(width: 6),
                _statusFilterChip('Todas ($totalPistes)', 'all'),
                _statusFilterChip('Abiertas ($openCount)', 'open'),
                _statusFilterChip('Cerradas ($closedCount)', 'closed'),
              ],
            ),
          ),
          if (totalLifts > 0) ...[
            const SizedBox(height: 7),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _toggleLayerChip('Remontes ($totalLifts)', Icons.cable_rounded, _showLifts, () {
                    widget.onTapHaptic?.call();
                    setState(() {
                      _showLifts = !_showLifts;
                      if (!_showLifts) _selectedLift = null;
                    });
                    _pushFiltersToWebView();
                  }),
                  const SizedBox(width: 6),
                  _liftFilterChip('Todos ($totalLifts)', 'all'),
                  _liftFilterChip('Abiertos ($openLiftsCount)', 'open'),
                  _liftFilterChip('Cerrados ($closedLiftsCount)', 'closed'),
                ],
              ),
            ),
          ],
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
          if (_selectedFriend != null) ...[
            const SizedBox(height: 10),
            _buildFriendInspector(_selectedFriend!, p),
          ] else if (_selectedPiste != null) ...[
            const SizedBox(height: 10),
            _buildPisteInspector(_selectedPiste!, p),
          ] else if (_selectedLift != null) ...[
            const SizedBox(height: 10),
            _buildLiftInspector(_selectedLift!, p),
          ] else if (_selectedPoi != null) ...[
            const SizedBox(height: 10),
            _buildPoiInspector(_selectedPoi!, p),
          ],
          if (_showPistes && filteredPistes.isNotEmpty) ...[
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
                  final isBlack = piste.difficulty == 'black';
                  final col = difficultyColor(piste.difficulty, p.isDark);
                  final dotBorder = isBlack
                      ? (selected
                          ? (p.isDark ? const Color(0xFF09090B) : Colors.white.withValues(alpha: 0.85))
                          : (p.isDark ? Colors.white.withValues(alpha: 0.82) : const Color(0xFF09090B)))
                      : col;
                  return GestureDetector(
                    onTap: () {
                      widget.onTapHaptic?.call();
                      setState(() {
                        _selectedPiste = selected ? null : piste;
                        _selectedLift = null;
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
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: piste.open ? col : Colors.transparent,
                              border: Border.all(color: dotBorder, width: 1.4),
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
          if (_showLifts && filteredLifts.isNotEmpty) ...[
            const SizedBox(height: 7),
            SizedBox(
              height: 32,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: filteredLifts.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (context, idx) {
                  final lift = filteredLifts[idx];
                  final selected = _selectedLift?.id == lift.id;
                  final statusCol = lift.open
                      ? const Color(0xFF22C55E)
                      : const Color(0xFFEF4444);
                  return GestureDetector(
                    onTap: () {
                      widget.onTapHaptic?.call();
                      setState(() {
                        _selectedLift = selected ? null : lift;
                        _selectedPiste = null;
                        _selectedPoi = null;
                      });
                      if (!selected) {
                        _webCtrl?.runJavaScript(
                          'window.focusLift && window.focusLift(${jsonEncode(lift.id)});',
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
                          Icon(
                            Icons.cable_rounded,
                            size: 12,
                            color: selected ? p.accentInk : statusCol,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            GpsTrackMatcher.formatLiftName(lift),
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                              color: selected
                                  ? p.accentInk
                                  : (lift.open ? p.textPrimary : p.textMuted),
                              decoration: lift.open ? null : TextDecoration.lineThrough,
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
        width: 9.5,
        height: 9.5,
        decoration: BoxDecoration(
          color: piste.open ? diffCol : Colors.transparent,
          shape: BoxShape.circle,
          border: Border.all(
            color: piste.open
                ? Colors.white.withValues(alpha: 0.9)
                : (piste.difficulty == 'black' && p.isDark
                    ? Colors.white.withValues(alpha: 0.8)
                    : diffCol),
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

  Widget _mode2d3dBtn() {
    final p = context.cota;
    return Tooltip(
      message: _is3D ? 'Cambiar a vista 2D' : 'Cambiar a vista 3D',
      child: Material(
        color: p.bg.withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          onTap: _toggle2d3d,
          borderRadius: BorderRadius.circular(9),
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: p.borderStrong),
            ),
            child: Text(
              _is3D ? '3D' : '2D',
              style: monoStyle(context, size: 11, weight: FontWeight.w700, color: p.textPrimary),
            ),
          ),
        ),
      ),
    );
  }

  Widget _camCtrlBtn(
    IconData icon,
    VoidCallback onTap, {
    String? tooltip,
    bool highlighted = false,
  }) {
    final p = context.cota;
    final btn = Material(
      color: highlighted ? const Color(0xFF3B82F6) : p.bg.withValues(alpha: 0.88),
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: highlighted ? const Color(0xFF60A5FA) : p.borderStrong,
            ),
          ),
          child: Icon(
            icon,
            size: 16,
            color: highlighted ? Colors.white : p.textPrimary,
          ),
        ),
      ),
    );
    if (tooltip != null) {
      return Tooltip(message: tooltip, child: btn);
    }
    return btn;
  }

  Widget _legendDot(Color c, String letter, {bool isBlack = false}) {
    final p = context.cota;
    return Padding(
      padding: const EdgeInsets.only(right: 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: c,
              shape: BoxShape.circle,
              border: isBlack && p.isDark
                  ? Border.all(color: Colors.white.withValues(alpha: 0.82), width: 1.2)
                  : null,
            ),
          ),
          const SizedBox(width: 3),
          Text(letter, style: monoStyle(context, size: 8.5, weight: FontWeight.w700)),
        ],
      ),
    );
  }

  Widget _statusFilterChip(String label, String key) {
    final p = context.cota;
    final active = _showPistes && _openFilter == key;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: GestureDetector(
        onTap: () {
          widget.onTapHaptic?.call();
          setState(() {
            _showPistes = true;
            _openFilter = key;
            if (_selectedPiste != null &&
                ((key == 'open' && !_selectedPiste!.open) ||
                    (key == 'closed' && _selectedPiste!.open))) {
              _selectedPiste = null;
            }
          });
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

  Widget _liftFilterChip(String label, String key) {
    final p = context.cota;
    final active = _showLifts && _liftFilter == key;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: GestureDetector(
        onTap: () {
          widget.onTapHaptic?.call();
          setState(() {
            _showLifts = true;
            _liftFilter = key;
            if (_selectedLift != null &&
                ((key == 'open' && !_selectedLift!.open) ||
                    (key == 'closed' && _selectedLift!.open))) {
              _selectedLift = null;
            }
          });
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
    final isBlack = piste.difficulty == 'black';
    final openGreen = p.isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D);
    final closedRed = p.isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626);
    final statusColor = piste.open ? openGreen : closedRed;
    final statusBase = piste.open ? const Color(0xFF22C55E) : const Color(0xFFEF4444);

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
              border: Border.all(
                color: isBlack && p.isDark ? Colors.white.withValues(alpha: 0.82) : diffCol,
                width: isBlack ? 1.4 : 1.0,
              ),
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
                        color: statusBase.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: statusBase.withValues(alpha: 0.45)),
                      ),
                      child: Text(
                        piste.open ? 'ABIERTA' : 'CERRADA',
                        style: monoStyle(
                          context,
                          size: 9,
                          weight: FontWeight.w700,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '${difficultyLabel(piste.difficulty)} · ${piste.lengthKm.toStringAsFixed(2)} km · ${piste.isConnector ? 'Enlace / conexión (OSM)' : 'Traza GPS real (OSM)'}',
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

  Widget _buildLiftInspector(OsmLift lift, CotaPalette p) {
    final openGreen = p.isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D);
    final closedRed = p.isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626);
    final statusColor = lift.open ? openGreen : closedRed;
    final statusBase = lift.open ? const Color(0xFF22C55E) : const Color(0xFFEF4444);
    final lenLabel = lift.lengthKm >= 1.0
        ? ' · ${lift.lengthKm.toStringAsFixed(2)} km'
        : (lift.lengthKm > 0 ? ' · ${(lift.lengthKm * 1000).round()} m' : '');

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
              color: p.surface2,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: p.borderStrong),
            ),
            child: Icon(
              Icons.cable_rounded,
              size: 18,
              color: lift.open ? p.textPrimary : p.textMuted,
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
                        GpsTrackMatcher.formatLiftName(lift),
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
                        color: statusBase.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: statusBase.withValues(alpha: 0.45)),
                      ),
                      child: Text(
                        lift.open ? 'ABIERTO' : 'CERRADO',
                        style: monoStyle(
                          context,
                          size: 9,
                          weight: FontWeight.w700,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 3,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${liftTypeLabel(lift.type)}$lenLabel',
                      style: monoStyle(context, size: 10, color: p.textSecondary),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.schedule_rounded, size: 12, color: p.textSecondary),
                        const SizedBox(width: 3),
                        Text(
                          'Cierre ${lift.closingTime}',
                          style: monoStyle(
                            context,
                            size: 10,
                            weight: FontWeight.w700,
                            color: p.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () {
              setState(() => _selectedLift = null);
              _pushFiltersToWebView();
            },
            icon: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _buildFriendsBar(CotaPalette p) {
    final fg = widget.controller!.friendGroupService;
    final group = fg.activeGroup!;
    final friends = fg.membersForResort(widget.resort, includeSelf: false);
    final now = DateTime.now();

    final statusLabel = fg.isOfflineFallback
        ? 'Sin conexión · última ubicación'
        : (fg.trackingMode == FriendTrackingMode.activeInResort
            ? 'En directo en pistas'
            : (fg.trackingMode == FriendTrackingMode.sleepingOutsideResorts
                ? 'GPS en reposo fuera de pistas'
                : 'Grupo activo'));

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: p.bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.groups_rounded, size: 15, color: p.textPrimary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${group.name} · $statusLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle(context, size: 10, weight: FontWeight.w600, color: p.textPrimary),
                ),
              ),
              const SizedBox(width: 6),
              GestureDetector(
                onTap: _openFriendsScreen,
                child: Text(
                  'Gestionar',
                  style: monoStyle(
                    context,
                    size: 10,
                    weight: FontWeight.w700,
                    color: p.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          if (friends.isNotEmpty) ...[
            const SizedBox(height: 7),
            SizedBox(
              height: 30,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: friends.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (context, idx) {
                  final f = friends[idx];
                  final selected = _selectedFriend?.memberId == f.memberId;
                  final isLive = f.isLiveAt(now) && !fg.isOfflineFallback;
                  final col = FriendGroupsScreen.parseHexColor(f.colorHex);
                  return GestureDetector(
                    onTap: () {
                      widget.onTapHaptic?.call();
                      setState(() {
                        _selectedFriend = selected ? null : f;
                        _selectedPiste = null;
                        _selectedLift = null;
                        _selectedPoi = null;
                      });
                      if (!selected) {
                        _webCtrl?.runJavaScript(
                          'window.focusFriend && window.focusFriend(${jsonEncode(f.memberId)});',
                        );
                      } else {
                        _pushFiltersToWebView();
                      }
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      decoration: BoxDecoration(
                        color: selected ? p.accent : p.surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: selected ? p.accent : p.borderStrong),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 16,
                            height: 16,
                            decoration: BoxDecoration(color: col, shape: BoxShape.circle),
                            alignment: Alignment.center,
                            child: Text(
                              f.initials,
                              style: const TextStyle(
                                fontSize: 7.5,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            f.name,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                              color: selected ? p.accentInk : p.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: isLive ? const Color(0xFF22C55E) : const Color(0xFFF59E0B),
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ] else ...[
            const SizedBox(height: 3),
            Text(
              'Ningún amigo del grupo con ubicación en ${widget.resort.name} todavía.',
              style: TextStyle(fontSize: 11, color: p.textMuted),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFriendInspector(FriendMemberLocation friend, CotaPalette p) {
    final fg = widget.controller?.friendGroupService;
    final isLive = friend.isLiveAt() && fg?.isOfflineFallback != true;
    final col = FriendGroupsScreen.parseHexColor(friend.colorHex);
    final statusBase = isLive ? const Color(0xFF22C55E) : const Color(0xFFF59E0B);
    final statusColor = isLive
        ? (p.isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D))
        : (p.isDark ? const Color(0xFFFBBF24) : const Color(0xFFB45309));

    String? distLabel;
    if (_userPos != null && friend.hasCoordinates) {
      final km = GpsTrackMatcher.haversineKm(
        _userPos!.lat,
        _userPos!.lon,
        friend.lat!,
        friend.lon!,
      );
      distLabel = km < 1.0 ? 'a ${(km * 1000).round()} m' : 'a ${km.toStringAsFixed(1)} km';
    }

    final details = <String>[
      friend.freshnessLabel(),
      if (friend.pisteOrLift != null && friend.pisteOrLift!.isNotEmpty) friend.pisteOrLift!,
      if (friend.altitudeM != null) '${friend.altitudeM!.round()} m',
      ?distLabel,
    ];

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
              color: col,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white.withValues(alpha: 0.9), width: 1.8),
            ),
            alignment: Alignment.center,
            child: Text(
              friend.initials,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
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
                        friend.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: p.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: statusBase.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: statusBase.withValues(alpha: 0.45)),
                      ),
                      child: Text(
                        isLive ? 'EN DIRECTO' : 'ÚLTIMA UBICACIÓN',
                        style: monoStyle(
                          context,
                          size: 8.5,
                          weight: FontWeight.w700,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  details.join(' · '),
                  style: monoStyle(context, size: 10, color: p.textSecondary),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () {
              setState(() => _selectedFriend = null);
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
