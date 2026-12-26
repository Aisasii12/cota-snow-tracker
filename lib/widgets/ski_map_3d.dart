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
import '../services/friend_group_service.dart';
import '../services/gps_track_matcher.dart';
import '../services/native_bridge.dart';
import '../services/offline_map_cache_service.dart';
import '../services/osm_map_service.dart';
import '../theme/app_theme.dart';

class SkiMap3D extends StatefulWidget {
  final Resort resort;
  final AppController? controller;
  final bool fullscreen;
  final bool initialFocusFriends;
  final VoidCallback? onTapHaptic;

  const SkiMap3D({
    super.key,
    required this.resort,
    this.controller,
    this.fullscreen = false,
    this.initialFocusFriends = false,
    this.onTapHaptic,
  });

  @override
  State<SkiMap3D> createState() => SkiMap3DState();
}

class SkiMap3DState extends State<SkiMap3D> {
  static const List<String> _allPoiTypes = [
    'wc',
    'cafe',
    'rental',
    'school',
    'parking',
    'medical',
  ];

  WebViewController? _webCtrl;
  bool _webReady = false;
  OsmResortMapData? _osmData;
  ResortMapBounds? _resortBounds;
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
  final Set<String> _visiblePois = Set<String>.from(_allPoiTypes);

  // Compact single-row drawer tab below map: null | 'pistes' | 'lifts' | 'friends'
  String? _activeBrowseTab;

  OsmPiste? _selectedPiste;
  OsmLift? _selectedLift;
  OsmPoi? _selectedPoi;
  FriendMemberLocation? _selectedFriend;

  // Automatic in-resort GPS marker (shown continuously ONLY when physically inside this resort's 3D map)
  bool _mapOwnGpsActive = false;
  bool _hasCenteredOnUserOnce = false;
  GpsPosition? _userPos;
  GpsTrackMatch? _gpsMatch;
  double? _smoothedAltitudeM;
  double? _altitudeDeltaM;
  String? _lastSentGpsFeatureKey;
  StreamSubscription<GpsPosition>? _gpsSub;
  final Map<String, int> _demFriendAltitudesM = {};

  // Offline tile cache state
  ResortOfflineCacheInfo? _offlineInfo;
  OfflineDownloadPlan? _offlinePlan;
  bool _isDownloadingOffline = false;
  bool _cancelOfflineDownload = false;
  int _offlineDone = 0;
  int _offlineTotal = 0;
  StateSetter? _layersSheetSetState;

  bool get _webViewSupported => WebViewPlatform.instance != null;

  bool get _hasCustomLayerFilters =>
      !_showPistes ||
      _openFilter != 'all' ||
      !_showLifts ||
      _liftFilter != 'all' ||
      _visiblePois.length != _allPoiTypes.length;

  @override
  void initState() {
    super.initState();
    if (widget.initialFocusFriends &&
        widget.controller?.friendGroupService.activeGroup != null) {
      _activeBrowseTab = 'friends';
    }
    widget.controller?.friendGroupService.addListener(_onFriendsChanged);
    _initMapData();
  }

  @override
  void dispose() {
    widget.controller?.friendGroupService.removeListener(_onFriendsChanged);
    _layersSheetSetState = null;
    _cancelOfflineDownload = true;
    _gpsSub?.cancel();
    if (_mapOwnGpsActive) {
      _mapOwnGpsActive = false;
      NativeBridge.releaseLocationUpdates('map3d');
    }
    super.dispose();
  }

  void _applyUserPositionInResort(GpsPosition? pos, {bool allowInitialRecenter = false}) {
    if (pos == null) {
      if (_userPos != null) {
        _userPos = null;
        _gpsMatch = null;
        _lastSentGpsFeatureKey = null;
        _webCtrl?.runJavaScript('window.clearUserLocation && window.clearUserLocation();');
      }
      return;
    }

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

    final shouldRecenter = allowInitialRecenter && !_hasCenteredOnUserOnce;
    if (shouldRecenter) _hasCenteredOnUserOnce = true;

    _userPos = pos;
    _gpsMatch = match;
    _pushGpsToWebView(pos, recenter: shouldRecenter);
    _pushActiveGpsFeatureToWebView(match);
  }

  void _syncAutoUserPositionFromService({bool allowInitialRecenter = false}) {
    final fg = widget.controller?.friendGroupService;
    if (fg == null) return;
    final pos = fg.userPositionInResortMap(widget.resort);
    if (pos != null) {
      _applyUserPositionInResort(pos, allowInitialRecenter: allowInitialRecenter);
    } else if (!_mapOwnGpsActive) {
      _applyUserPositionInResort(null);
    }
  }

  /// Comprueba de forma respetuosa con la batería si estás dentro del mapa 3D de esta
  /// estación (incluso sin grupo de amigos). Solo si estás dentro activa el marcador
  /// azul en directo todo el rato.
  Future<void> _initAutoInResortMarker() async {
    final fg = widget.controller?.friendGroupService;
    if (fg != null) {
      final existing = fg.userPositionInResortMap(widget.resort);
      if (existing != null) {
        if (mounted) {
          setState(() => _applyUserPositionInResort(
                existing,
                allowInitialRecenter: widget.initialFocusFriends,
              ));
        }
        return;
      }
      // Si el servicio de grupo ya está activo en pistas en esta estación, ya nos llegará su stream
      if (fg.isInsideResortMode && fg.currentResortId == widget.resort.id) {
        return;
      }
      final inside = await fg.checkIfInsideResortForMap(widget.resort);
      if (!mounted || !inside) return;
      final pos = fg.userPositionInResortMap(widget.resort);
      if (pos != null) {
        setState(() => _applyUserPositionInResort(
              pos,
              allowInitialRecenter: widget.initialFocusFriends,
            ));
      }
      await _startMapOwnGps();
      return;
    }

    // Fallback sin AppController (p. ej. vista embebida aislada)
    final hasPerm = await NativeBridge.hasLocationPermission();
    if (!hasPerm || !mounted) return;
    final coarse = await NativeBridge.getSingleCoarseLocation(requestPermissionIfNeeded: false);
    if (coarse == null || !mounted) return;
    final bounds = _resortBounds ?? await OsmMapService.boundsForResort(widget.resort);
    if (bounds.contains(coarse.lat, coarse.lon, extraMarginKm: FriendGroupService.exitMapMarginKm)) {
      setState(() => _applyUserPositionInResort(coarse, allowInitialRecenter: false));
      await _startMapOwnGps();
    }
  }

  Future<void> _startMapOwnGps() async {
    if (_mapOwnGpsActive) return;
    _mapOwnGpsActive = true;
    await _gpsSub?.cancel();
    _gpsSub = NativeBridge.locationStream.listen((pos) {
      if (!mounted) return;
      final bounds = _resortBounds;
      final inside = bounds == null ||
          bounds.contains(pos.lat, pos.lon, extraMarginKm: FriendGroupService.exitMapMarginKm);
      if (!inside) {
        setState(() => _applyUserPositionInResort(null));
        unawaited(_stopMapOwnGps());
        return;
      }
      setState(() => _applyUserPositionInResort(pos));
    });

    final ok = await NativeBridge.acquireLocationUpdates('map3d');
    if (!ok) {
      await _stopMapOwnGps();
    }
  }

  Future<void> _stopMapOwnGps() async {
    await _gpsSub?.cancel();
    _gpsSub = null;
    if (_mapOwnGpsActive) {
      _mapOwnGpsActive = false;
      await NativeBridge.releaseLocationUpdates('map3d');
    }
  }

  void _onFriendsChanged() {
    if (!mounted) return;
    final fg = widget.controller?.friendGroupService;
    if (_selectedFriend != null) {
      _selectedFriend = fg?.activeGroup?.members[_selectedFriend!.memberId];
    }
    if (fg?.activeGroup == null && _activeBrowseTab == 'friends') {
      _activeBrowseTab = null;
    }
    _syncAutoUserPositionFromService(allowInitialRecenter: false);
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
    if (!mounted) return;
    unawaited(_initAutoInResortMarker());
    if (!_webViewSupported) return;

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
              setState(() => _syncAutoUserPositionFromService(
                    allowInitialRecenter: widget.initialFocusFriends,
                  ));
            }
            if (_userPos != null) {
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
    final bounds = await OsmMapService.boundsForResort(r);
    final plan = OfflineMapCacheService.planTilesForResort(widget.resort, data);
    final info = await OfflineMapCacheService.instance.getCacheInfo(
      widget.resort.id,
      fallbackBounds: plan.bounds,
    );
    if (!mounted) return;
    GpsTrackMatch? recomputedMatch;
    if (_userPos != null) {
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
      _resortBounds = bounds;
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
      _syncAutoUserPositionFromService(allowInitialRecenter: false);
      if (_userPos != null) {
        _pushActiveGpsFeatureToWebView(recomputedMatch, force: true);
      }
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

  void _refreshLayersSheet() {
    try {
      _layersSheetSetState?.call(() {});
    } catch (_) {
      _layersSheetSetState = null;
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
    _refreshLayersSheet();

    final info = await OfflineMapCacheService.instance.downloadResort(
      widget.resort,
      _osmData,
      onProgress: (done, tot) {
        if (!mounted) return;
        setState(() {
          _offlineDone = done;
          _offlineTotal = tot;
        });
        _refreshLayersSheet();
      },
      isCancelled: () => _cancelOfflineDownload,
    );

    if (!mounted) return;
    setState(() {
      _isDownloadingOffline = false;
      if (info != null) _offlineInfo = info;
    });
    _refreshLayersSheet();

    if (info != null && _webReady) {
      _pushResortToWebView();
      _webCtrl?.runJavaScript('window.reloadTiles && window.reloadTiles();');
    }
  }

  Future<void> _deleteOfflineMap() async {
    widget.onTapHaptic?.call();
    await OfflineMapCacheService.instance.deleteResortCache(widget.resort.id);
    if (!mounted) return;
    setState(() => _offlineInfo = null);
    _refreshLayersSheet();
    if (_webReady) {
      _pushResortToWebView();
      _webCtrl?.runJavaScript('window.reloadTiles && window.reloadTiles();');
    }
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
      'offlinePack': _offlineInfo?.toMapConfig(),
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
      } else if (type == 'demAltitudes') {
        final friendsRaw = msg['friends'];
        if (friendsRaw is Map) {
          bool changed = false;
          friendsRaw.forEach((k, v) {
            final id = k.toString();
            final alt = (v as num?)?.round();
            if (alt != null && alt > 0 && _demFriendAltitudesM[id] != alt) {
              _demFriendAltitudesM[id] = alt;
              changed = true;
            }
          });
          if (changed && _selectedFriend != null) {
            setState(() {});
          }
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
                      initialFocusFriends: _activeBrowseTab == 'friends',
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

  void _openLayersSheet({
    required int totalPistes,
    required int openCount,
    required int closedCount,
    required int totalLifts,
    required int openLiftsCount,
    required int closedLiftsCount,
    required List<OsmPoi> allPois,
  }) {
    widget.onTapHaptic?.call();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            _layersSheetSetState = setSheetState;
            final p = ctx.cota;
            final allPoisVisible = _visiblePois.length == _allPoiTypes.length;
            final anyPoisVisible = _visiblePois.isNotEmpty;

            void applyUpdate(VoidCallback fn) {
              setState(fn);
              setSheetState(() {});
              _pushFiltersToWebView();
            }

            return Container(
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
                border: Border.all(color: p.borderStrong),
              ),
              padding: EdgeInsets.fromLTRB(
                16,
                10,
                16,
                MediaQuery.of(ctx).padding.bottom + 18,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: p.borderStrong,
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Icon(Icons.layers_rounded, size: 18, color: p.textPrimary),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Capas y filtros del mapa',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: p.textPrimary,
                            ),
                          ),
                        ),
                        if (_hasCustomLayerFilters)
                          TextButton(
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () {
                              widget.onTapHaptic?.call();
                              applyUpdate(() {
                                _showPistes = true;
                                _openFilter = 'all';
                                _showLifts = true;
                                _liftFilter = 'all';
                                _visiblePois
                                  ..clear()
                                  ..addAll(_allPoiTypes);
                              });
                            },
                            child: Text(
                              'Restablecer',
                              style: monoStyle(
                                ctx,
                                size: 10.5,
                                weight: FontWeight.w700,
                                color: p.textSecondary,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // 1. PISTAS
                    _sheetLayerCard(
                      p,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.downhill_skiing_rounded, size: 16, color: p.textPrimary),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Pistas ($openCount/$totalPistes abiertas)',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: p.textPrimary,
                                  ),
                                ),
                              ),
                              Switch.adaptive(
                                value: _showPistes,
                                activeTrackColor: p.accent,
                                activeThumbColor: p.accentInk,
                                onChanged: (v) {
                                  widget.onTapHaptic?.call();
                                  applyUpdate(() {
                                    _showPistes = v;
                                    if (!v) _selectedPiste = null;
                                  });
                                },
                              ),
                            ],
                          ),
                          if (_showPistes) ...[
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                _sheetSegmentBtn(
                                  ctx,
                                  label: 'Todas ($totalPistes)',
                                  active: _openFilter == 'all',
                                  onTap: () => applyUpdate(() => _openFilter = 'all'),
                                ),
                                const SizedBox(width: 6),
                                _sheetSegmentBtn(
                                  ctx,
                                  label: 'Abiertas ($openCount)',
                                  active: _openFilter == 'open',
                                  onTap: () => applyUpdate(() {
                                    _openFilter = 'open';
                                    if (_selectedPiste != null && !_selectedPiste!.open) {
                                      _selectedPiste = null;
                                    }
                                  }),
                                ),
                                const SizedBox(width: 6),
                                _sheetSegmentBtn(
                                  ctx,
                                  label: 'Cerradas ($closedCount)',
                                  active: _openFilter == 'closed',
                                  onTap: () => applyUpdate(() {
                                    _openFilter = 'closed';
                                    if (_selectedPiste != null && _selectedPiste!.open) {
                                      _selectedPiste = null;
                                    }
                                  }),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),

                    // 2. REMONTES
                    if (totalLifts > 0) ...[
                      const SizedBox(height: 10),
                      _sheetLayerCard(
                        p,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(Icons.cable_rounded, size: 16, color: p.textPrimary),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Remontes ($openLiftsCount/$totalLifts abiertos)',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: p.textPrimary,
                                    ),
                                  ),
                                ),
                                Switch.adaptive(
                                  value: _showLifts,
                                  activeTrackColor: p.accent,
                                  activeThumbColor: p.accentInk,
                                  onChanged: (v) {
                                    widget.onTapHaptic?.call();
                                    applyUpdate(() {
                                      _showLifts = v;
                                      if (!v) _selectedLift = null;
                                    });
                                  },
                                ),
                              ],
                            ),
                            if (_showLifts) ...[
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  _sheetSegmentBtn(
                                    ctx,
                                    label: 'Todos ($totalLifts)',
                                    active: _liftFilter == 'all',
                                    onTap: () => applyUpdate(() => _liftFilter = 'all'),
                                  ),
                                  const SizedBox(width: 6),
                                  _sheetSegmentBtn(
                                    ctx,
                                    label: 'Abiertos ($openLiftsCount)',
                                    active: _liftFilter == 'open',
                                    onTap: () => applyUpdate(() {
                                      _liftFilter = 'open';
                                      if (_selectedLift != null && !_selectedLift!.open) {
                                        _selectedLift = null;
                                      }
                                    }),
                                  ),
                                  const SizedBox(width: 6),
                                  _sheetSegmentBtn(
                                    ctx,
                                    label: 'Cerrados ($closedLiftsCount)',
                                    active: _liftFilter == 'closed',
                                    onTap: () => applyUpdate(() {
                                      _liftFilter = 'closed';
                                      if (_selectedLift != null && _selectedLift!.open) {
                                        _selectedLift = null;
                                      }
                                    }),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],

                    // 3. SERVICIOS (POIs) CON BOTÓN MAESTRO TODOS / NINGUNO
                    const SizedBox(height: 10),
                    _sheetLayerCard(
                      p,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.place_outlined, size: 16, color: p.textPrimary),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Servicios (${_visiblePois.length}/${_allPoiTypes.length})',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: p.textPrimary,
                                  ),
                                ),
                              ),
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  foregroundColor: p.textPrimary,
                                  backgroundColor: p.surface2,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                  minimumSize: Size.zero,
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(999),
                                    side: BorderSide(color: p.borderStrong),
                                  ),
                                ),
                                onPressed: () {
                                  widget.onTapHaptic?.call();
                                  applyUpdate(() {
                                    if (anyPoisVisible) {
                                      _visiblePois.clear();
                                      _selectedPoi = null;
                                    } else {
                                      _visiblePois.addAll(_allPoiTypes);
                                    }
                                  });
                                },
                                icon: Icon(
                                  anyPoisVisible
                                      ? Icons.visibility_off_outlined
                                      : Icons.visibility_outlined,
                                  size: 13,
                                ),
                                label: Text(
                                  anyPoisVisible
                                      ? (allPoisVisible ? 'Ocultar todos' : 'Quitar todos')
                                      : 'Mostrar todos',
                                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: _allPoiTypes.map((type) {
                              final active = _visiblePois.contains(type);
                              final count = allPois.where((e) => e.type == type).length;
                              return _toggleLayerChip(
                                count > 0
                                    ? '${poiShortLabel(type)} ($count)'
                                    : poiShortLabel(type),
                                poiIcon(type),
                                active,
                                () {
                                  widget.onTapHaptic?.call();
                                  applyUpdate(() {
                                    if (active) {
                                      _visiblePois.remove(type);
                                      if (_selectedPoi?.type == type) _selectedPoi = null;
                                    } else {
                                      _visiblePois.add(type);
                                    }
                                  });
                                },
                              );
                            }).toList(),
                          ),
                        ],
                      ),
                    ),

                    // 4. MAPA OFFLINE
                    const SizedBox(height: 10),
                    _buildOfflineBar(p),
                  ],
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(() => _layersSheetSetState = null);
  }

  Widget _sheetLayerCard(CotaPalette p, {required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: p.bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.border),
      ),
      child: child,
    );
  }

  Widget _sheetSegmentBtn(
    BuildContext context, {
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    final p = context.cota;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          widget.onTapHaptic?.call();
          onTap();
        },
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? p.accent : p.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: active ? p.accent : p.border),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active ? p.accentInk : p.textSecondary,
            ),
          ),
        ),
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

    final fg = widget.controller?.friendGroupService;
    final hasActiveGroup = fg?.activeGroup != null;
    final friendsHere = hasActiveGroup
        ? fg!.membersForResort(widget.resort, includeSelf: false)
        : const <FriendMemberLocation>[];

    final filteredPistes = listedPistes.where((e) {
      if (_openFilter == 'open') return e.open;
      if (_openFilter == 'closed') return !e.open;
      return true;
    }).toList()
      ..sort((a, b) {
        final diffCmp = _difficultyOrder(a.difficulty).compareTo(_difficultyOrder(b.difficulty));
        if (diffCmp != 0) return diffCmp;
        if (a.open != b.open) return a.open ? -1 : 1;
        return _alphaKey(a.name).compareTo(_alphaKey(b.name));
      });

    final filteredLifts = allLifts.where((e) {
      if (_liftFilter == 'open') return e.open;
      if (_liftFilter == 'closed') return !e.open;
      return true;
    }).toList()
      ..sort((a, b) {
        if (a.open != b.open) return a.open ? -1 : 1;
        return _alphaKey(a.name).compareTo(_alphaKey(b.name));
      });

    void openLayers() => _openLayersSheet(
          totalPistes: totalPistes,
          openCount: openCount,
          closedCount: closedCount,
          totalLifts: totalLifts,
          openLiftsCount: openLiftsCount,
          closedLiftsCount: closedLiftsCount,
          allPois: allPois,
        );

    final mapViewport = ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Container(
        color: const Color(0xFF09090B),
        child: Stack(
          children: [
            if (_webCtrl != null && _webViewSupported)
              WebViewWidget(
                controller: _webCtrl!,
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
            // Controles mínimos arriba a la derecha: 3D/2D, Capas y Pantalla completa
            Positioned(
              top: 10,
              right: 10,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _mode2d3dBtn(),
                  const SizedBox(width: 6),
                  _layersCtrlBtn(
                    onTap: openLayers,
                    hasActiveFilters: _hasCustomLayerFilters,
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
            // Leyenda compacta inferior (sin barra GPS superpuesta; el marcador azul sale directo en pistas)
            Positioned(
              bottom: 8,
              left: 10,
              right: 10,
              child: IgnorePointer(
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
            SizedBox(height: 295, width: double.infinity, child: mapViewport),
          if (_isDownloadingOffline) ...[
            const SizedBox(height: 8),
            _buildOfflineBar(p),
          ],
          const SizedBox(height: 8),
          // 1 sola fila compacta debajo del mapa para explorar Pistas, Remontes o Amigos
          Row(
            children: [
              Expanded(
                child: _compactBrowseTabBtn(
                  p,
                  icon: Icons.downhill_skiing_rounded,
                  label: 'Pistas $openCount/$totalPistes',
                  active: _activeBrowseTab == 'pistes',
                  onTap: () {
                    widget.onTapHaptic?.call();
                    setState(() {
                      _activeBrowseTab = _activeBrowseTab == 'pistes' ? null : 'pistes';
                    });
                  },
                ),
              ),
              if (totalLifts > 0) ...[
                const SizedBox(width: 6),
                Expanded(
                  child: _compactBrowseTabBtn(
                    p,
                    icon: Icons.cable_rounded,
                    label: 'Remontes $openLiftsCount/$totalLifts',
                    active: _activeBrowseTab == 'lifts',
                    onTap: () {
                      widget.onTapHaptic?.call();
                      setState(() {
                        _activeBrowseTab = _activeBrowseTab == 'lifts' ? null : 'lifts';
                      });
                    },
                  ),
                ),
              ],
              if (widget.controller != null) ...[
                const SizedBox(width: 6),
                Expanded(
                  child: _compactBrowseTabBtn(
                    p,
                    icon: Icons.groups_rounded,
                    label: hasActiveGroup
                        ? 'Amigos${friendsHere.isNotEmpty ? ' (${friendsHere.length})' : ''}'
                        : 'Amigos',
                    active: _activeBrowseTab == 'friends',
                    dotColor: hasActiveGroup
                        ? (fg!.isOfflineFallback
                            ? const Color(0xFFF59E0B)
                            : const Color(0xFF22C55E))
                        : null,
                    onTap: () {
                      widget.onTapHaptic?.call();
                      if (!hasActiveGroup) {
                        _openFriendsScreen();
                        return;
                      }
                      setState(() {
                        _activeBrowseTab = _activeBrowseTab == 'friends' ? null : 'friends';
                      });
                    },
                  ),
                ),
              ],
            ],
          ),
          if (_activeBrowseTab == 'friends' && hasActiveGroup) ...[
            const SizedBox(height: 8),
            _buildFriendsBar(p),
          ] else if (_activeBrowseTab == 'pistes') ...[
            const SizedBox(height: 8),
            _buildPistesBrowserRow(p, filteredPistes, openLayers),
          ] else if (_activeBrowseTab == 'lifts' && totalLifts > 0) ...[
            const SizedBox(height: 8),
            _buildLiftsBrowserRow(p, filteredLifts, openLayers),
          ],
          if (_selectedFriend != null) ...[
            const SizedBox(height: 8),
            _buildFriendInspector(_selectedFriend!, p),
          ] else if (_selectedPiste != null) ...[
            const SizedBox(height: 8),
            _buildPisteInspector(_selectedPiste!, p),
          ] else if (_selectedLift != null) ...[
            const SizedBox(height: 8),
            _buildLiftInspector(_selectedLift!, p),
          ] else if (_selectedPoi != null) ...[
            const SizedBox(height: 8),
            _buildPoiInspector(_selectedPoi!, p),
          ],
        ],
      ),
    );
  }

  Widget _compactBrowseTabBtn(
    CotaPalette p, {
    required IconData icon,
    required String label,
    required bool active,
    Color? dotColor,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: active ? p.accent : p.bg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: active ? p.accent : p.border),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 13, color: active ? p.accentInk : p.textSecondary),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                  color: active ? p.accentInk : p.textPrimary,
                ),
              ),
            ),
            if (dotColor != null) ...[
              const SizedBox(width: 4),
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
              ),
            ],
            const SizedBox(width: 2),
            Icon(
              active ? Icons.expand_less_rounded : Icons.expand_more_rounded,
              size: 14,
              color: active ? p.accentInk : p.textMuted,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPistesBrowserRow(
    CotaPalette p,
    List<OsmPiste> filteredPistes,
    VoidCallback openLayers,
  ) {
    if (!_showPistes || filteredPistes.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: p.bg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: p.border),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                !_showPistes
                    ? 'Capa de pistas oculta en Capas.'
                    : 'No hay pistas para el filtro actual.',
                style: TextStyle(fontSize: 11.5, color: p.textMuted),
              ),
            ),
            GestureDetector(
              onTap: openLayers,
              child: Text(
                'Capas',
                style: monoStyle(context, size: 10.5, weight: FontWeight.w700, color: p.textPrimary),
              ),
            ),
          ],
        ),
      );
    }

    return SizedBox(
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
                _selectedFriend = null;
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
    );
  }

  Widget _buildLiftsBrowserRow(
    CotaPalette p,
    List<OsmLift> filteredLifts,
    VoidCallback openLayers,
  ) {
    if (!_showLifts || filteredLifts.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: p.bg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: p.border),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                !_showLifts
                    ? 'Capa de remontes oculta en Capas.'
                    : 'No hay remontes para el filtro actual.',
                style: TextStyle(fontSize: 11.5, color: p.textMuted),
              ),
            ),
            GestureDetector(
              onTap: openLayers,
              child: Text(
                'Capas',
                style: monoStyle(context, size: 10.5, weight: FontWeight.w700, color: p.textPrimary),
              ),
            ),
          ],
        ),
      );
    }

    return SizedBox(
      height: 32,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: filteredLifts.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, idx) {
          final lift = filteredLifts[idx];
          final selected = _selectedLift?.id == lift.id;
          final statusCol = lift.open ? const Color(0xFF22C55E) : const Color(0xFFEF4444);
          return GestureDetector(
            onTap: () {
              widget.onTapHaptic?.call();
              setState(() {
                _selectedLift = selected ? null : lift;
                _selectedPiste = null;
                _selectedPoi = null;
                _selectedFriend = null;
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
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: p.bg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: p.borderStrong),
        ),
        child: Row(
          children: [
            Icon(Icons.offline_pin_rounded, size: 16, color: p.textPrimary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Mapa offline listo · ${info.formattedSize} (${info.tileCount} tiles)',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: monoStyle(context, size: 10.5, weight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 6),
            GestureDetector(
              onTap: _downloadOfflineMap,
              child: Tooltip(
                message: 'Actualizar caché offline',
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(Icons.refresh_rounded, size: 16, color: p.textSecondary),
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
                  child: Icon(Icons.delete_outline_rounded, size: 16, color: p.textMuted),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Material(
      color: p.bg,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: _downloadOfflineMap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: p.border),
          ),
          child: Row(
            children: [
              Icon(Icons.download_for_offline_outlined, size: 16, color: p.textSecondary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Guardar mapa 3D offline (~$estMb MB)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: p.textSecondary, fontWeight: FontWeight.w500),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                'Descargar',
                style: monoStyle(context, size: 10.5, weight: FontWeight.w700),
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

  Widget _layersCtrlBtn({
    required VoidCallback onTap,
    required bool hasActiveFilters,
  }) {
    final p = context.cota;
    return Tooltip(
      message: 'Capas, servicios y mapa offline',
      child: Material(
        color: hasActiveFilters ? const Color(0xFF3B82F6) : p.bg.withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(9),
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              border: Border.all(
                color: hasActiveFilters ? const Color(0xFF60A5FA) : p.borderStrong,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.layers_rounded,
                  size: 15,
                  color: hasActiveFilters ? Colors.white : p.textPrimary,
                ),
                const SizedBox(width: 4),
                Text(
                  'Capas',
                  style: monoStyle(
                    context,
                    size: 10.5,
                    weight: FontWeight.w700,
                    color: hasActiveFilters ? Colors.white : p.textPrimary,
                  ),
                ),
              ],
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

  Widget _toggleLayerChip(String label, IconData icon, bool active, VoidCallback onTap) {
    final p = context.cota;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        decoration: BoxDecoration(
          color: active ? p.surface2 : p.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: active ? p.borderStrong : p.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12.5, color: active ? p.textPrimary : p.textMuted),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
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
            : (fg.trackingMode == FriendTrackingMode.restingInResort
                ? 'Descanso / cafetería · ahorro batería'
                : (fg.trackingMode == FriendTrackingMode.sleepingAfterSki
                    ? 'Modo descanso · fin de jornada'
                    : (fg.trackingMode == FriendTrackingMode.sleepingOutsideResorts
                        ? 'GPS en reposo fuera de pistas'
                        : 'Grupo activo'))));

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

    // Prioriza la cota real del terreno DEM del mapa 3D (±3 m) sobre la altitud GPS ruidosa
    final exactAltM = _demFriendAltitudesM[friend.memberId] ?? friend.altitudeM?.round();

    final details = <String>[
      friend.freshnessLabel(),
      if (friend.pisteOrLift != null && friend.pisteOrLift!.isNotEmpty) friend.pisteOrLift!,
      if (exactAltM != null) 'Cota $exactAltM m',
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
