import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../config/app_config.dart';
import '../models/friend_group.dart';
import '../models/resort.dart';
import 'gps_track_matcher.dart';
import 'native_bridge.dart';
import 'osm_map_service.dart';

class FriendGroupActionResult {
  final bool ok;
  final String message;
  final FriendGroup? group;

  const FriendGroupActionResult({
    required this.ok,
    required this.message,
    this.group,
  });
}

/// Gestiona múltiples grupos de amigos mediante Firebase Realtime Database (REST + SSE),
/// con caché local de última ubicación sin conexión y activación GPS inteligente
/// únicamente cuando el usuario se encuentra dentro de una estación de esquí.
class FriendGroupService extends ChangeNotifier {
  static const List<String> paletteHex = [
    '#06B6D4', // Cian
    '#0284C7', // Azul glaciar
    '#2563EB', // Azul cobalto
    '#4F46E5', // Índigo
    '#8B5CF6', // Violeta
    '#A855F7', // Púrpura
    '#D946EF', // Fucsia
    '#EC4899', // Rosa
    '#F43F5E', // Frambuesa
    '#EF4444', // Rojo
    '#F97316', // Naranja
    '#D97706', // Ámbar
    '#65A30D', // Lima
    '#16A34A', // Verde
    '#10B981', // Esmeralda
    '#475569', // Pizarra
  ];

  static const String _codeAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  static const double enterResortRadiusKm = 12.0;
  static const double exitResortRadiusKm = 14.5;
  static const double exitMapMarginKm = 0.35;
  static const int _minMovingUploadIntervalMs = 3000;
  static const int _briefStopHeartbeatMs = 30000;
  static const int _cafeBreakHeartbeatMs = 90000;
  static const double _minUploadMoveM = 5.0;
  static const double _stationaryRadiusM = 20.0;
  static const double _togetherRadiusM = 45.0;
  static const int _cafeBreakStillMinutes = 4;
  static const int _afterSkiStationaryMinutes = 20;

  /// True si el usuario está dentro de una estación (esquiando activamente o descansando en cafetería).
  bool get isInsideResortMode =>
      trackingMode == FriendTrackingMode.activeInResort ||
      trackingMode == FriendTrackingMode.restingInResort;

  final http.Client _http;
  final bool _enableRealtimeSse;
  SharedPreferences? _prefs;
  List<Resort> _resorts = const [];
  Map<String, ResortMapBounds> _resortBounds = const {};
  String? _resortBoundsJson;

  String deviceId = '';
  String displayName = '';
  String avatarColorHex = paletteHex.first;
  String customDbUrl = '';
  bool sharingEnabled = true;
  bool hasBackgroundPermission = false;

  List<FriendGroup> groups = [];
  String? activeGroupCode;

  FriendTrackingMode trackingMode = FriendTrackingMode.idleNoGroups;
  bool isOfflineFallback = false;
  bool isBusy = false;
  String? currentResortId;
  String? currentResortName;
  String? currentPisteOrLift;
  String? nearestResortId;
  String? nearestResortName;
  double? nearestResortDistKm;
  DateTime? nextPresenceCheckAt;
  GpsPosition? lastKnownUserPosition;
  String? lastNotice;

  // Modo simulación local (Ajustes -> Probar ubicación y grupo en pistas).
  // No escribe en SharedPreferences ni en Firebase; restaura todo al detenerse.
  bool isSimulating = false;
  String? simulatedResortId;
  GpsPosition? simulatedUserPosition;
  int _simStep = 0;
  List<List<List<double>>> _simTrackCoords = const [];
  List<FriendGroup>? _savedRealGroups;
  String? _savedRealActiveCode;
  FriendTrackingMode? _savedRealMode;
  bool? _savedRealOffline;
  String? _savedRealResortId;
  String? _savedRealResortName;
  String? _savedRealPisteOrLift;
  String? _savedRealNearestId;
  String? _savedRealNearestName;
  double? _savedRealNearestDistKm;

  StreamSubscription<GpsPosition>? _gpsSub;
  StreamSubscription<String>? _gpsErrSub;
  Timer? _presenceTimer;
  Timer? _pollFallbackTimer;
  Timer? _sseReconnectTimer;
  http.Client? _sseClient;
  StreamSubscription<String>? _sseSub;
  bool _sseConnected = false;
  bool _isForeground = true;

  double? _lastUploadedLat;
  double? _lastUploadedLon;
  int _lastUploadedMs = 0;
  double? _filteredLat;
  double? _filteredLon;
  DateTime? _lastGoodFixAt;
  double? _stationaryAnchorLat;
  double? _stationaryAnchorLon;
  DateTime? _stationarySince;
  DateTime? _lastCoarseCheckAt;
  double? _lastCoarseDistKm;
  int _outsideResortStreak = 0;
  double? _smoothedAltitudeM;
  double? _altitudeDeltaM;
  GpsTrackMatch? _lastTrackMatch;

  FriendGroupService({http.Client? httpClient, bool? enableRealtimeSse})
      : _http = httpClient ?? http.Client(),
        _enableRealtimeSse = enableRealtimeSse ?? (httpClient == null);

  String get effectiveDbUrl => normalizeDbUrl(
        customDbUrl.trim().isNotEmpty ? customDbUrl : AppConfig.friendsDbUrl,
      );

  bool get isBackendConfigured => effectiveDbUrl.isNotEmpty;

  FriendGroup? get activeGroup {
    if (groups.isEmpty) return null;
    if (activeGroupCode != null) {
      for (final g in groups) {
        if (g.code == activeGroupCode) return g;
      }
    }
    return groups.first;
  }

  /// Miembros del grupo activo visibles en el mapa de [resortId] (o con coordenadas cerca).
  List<FriendMemberLocation> membersForResort(Resort resort, {bool includeSelf = false}) {
    final g = activeGroup;
    if (g == null) return const [];
    final out = <FriendMemberLocation>[];
    for (final m in g.members.values) {
      if (!includeSelf && m.memberId == deviceId) continue;
      if (!m.hasCoordinates) continue;
      final sameResort = m.resortId == resort.id;
      final nearResort =
          GpsTrackMatcher.haversineKm(m.lat!, m.lon!, resort.lat, resort.lon) <= 18.0;
      if (sameResort || nearResort) {
        out.add(m);
      }
    }
    out.sort((a, b) => (b.updatedAtMs ?? 0).compareTo(a.updatedAtMs ?? 0));
    return out;
  }

  static String normalizeDbUrl(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'https://$s';
    }
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    final uri = Uri.tryParse(s);
    if (uri == null || uri.host.isEmpty) return '';
    return s;
  }

  static String normalizeGroupCode(String raw) {
    return raw.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
  }

  static String generateGroupCode([math.Random? rng]) {
    final r = rng ?? math.Random.secure();
    return List.generate(6, (_) => _codeAlphabet[r.nextInt(_codeAlphabet.length)]).join();
  }

  static String _generateDeviceId([math.Random? rng]) {
    final r = rng ?? math.Random.secure();
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    return 'u_${List.generate(14, (_) => chars[r.nextInt(chars.length)]).join()}';
  }

  /// Devuelve la estación más cercana entre las 44 sin límite de distancia.
  static ({Resort? resort, double distanceKm}) findClosestResortAnyDistance(
    double lat,
    double lon,
    List<Resort> resorts,
  ) {
    Resort? best;
    double bestDist = double.infinity;
    for (final r in resorts) {
      final d = GpsTrackMatcher.haversineKm(lat, lon, r.lat, r.lon);
      if (d < bestDist) {
        bestDist = d;
        best = r;
      }
    }
    return (resort: best, distanceKm: bestDist);
  }

  /// Devuelve la estación más cercana si el punto está dentro de [maxDistanceKm], o `null`.
  static ({Resort? resort, double distanceKm}) findNearbyResort(
    double lat,
    double lon,
    List<Resort> resorts, {
    double maxDistanceKm = enterResortRadiusKm,
  }) {
    final closest = findClosestResortAnyDistance(lat, lon, resorts);
    if (closest.resort != null && closest.distanceKm <= maxDistanceKm) {
      return closest;
    }
    return (resort: null, distanceKm: closest.distanceKm);
  }

  /// Comprueba contra los perímetros reales del mapa 3D de todas las estaciones cuál
  /// contiene `(lat, lon)` (o la más cercana y su distancia exacta al borde del mapa 3D).
  static ({Resort? insideResort, Resort? nearestResort, double distanceToMapKm})
      evaluatePositionAgainstMapBounds({
    required double lat,
    required double lon,
    required List<Resort> resorts,
    required Map<String, ResortMapBounds> boundsMap,
    double extraMarginKm = 0.0,
  }) {
    Resort? inside;
    Resort? nearest;
    double bestDist = double.infinity;

    for (final r in resorts) {
      final b = boundsMap[r.id];
      final distKm = b != null
          ? b.distanceToPerimeterKm(lat, lon)
          : math.max(0.0, GpsTrackMatcher.haversineKm(lat, lon, r.lat, r.lon) - 1.5);
      if (distKm < bestDist) {
        bestDist = distKm;
        nearest = r;
      }
      if (distKm <= extraMarginKm && inside == null) {
        inside = r;
      }
    }
    return (
      insideResort: inside,
      nearestResort: nearest,
      distanceToMapKm: bestDist.isFinite ? bestDist : double.infinity,
    );
  }

  /// Calcula el intervalo óptimo de espera antes de volver a comprobar la ubicación
  /// según la distancia real al borde del mapa 3D y la hora del día (ahorro de batería):
  /// - Muy cerca (<= 300 m, ej. 100 m del remonte): 45 s
  /// - Pueblo/base (<= 1.5 km): 2 min
  /// - Entorno cercano (<= 5 km): 5 min
  /// - Valle (<= 15 km): 10 min
  /// - En carretera (> 15 km): tiempo realista a 120 km/h con margen de seguridad 0.65
  ///   (p. ej. 300 km -> ~98 min, tope 3 h)
  /// - Horario nocturno / apartamento (20:00–07:00) o parado tras cierre de pistas:
  ///   duerme hasta las 07:30 del día siguiente (sin gastar batería ni borrar grupos).
  static Duration computeAdaptiveCheckInterval({
    required double distanceToMapKm,
    DateTime? now,
    bool isStationaryAfterSki = false,
  }) {
    final t = now ?? DateTime.now();
    final isOvernight = t.hour >= 22 || t.hour < 7;

    Duration daytimeInterval(double dKm) {
      if (!dKm.isFinite) return const Duration(minutes: 60);
      if (dKm <= 0.3) return const Duration(seconds: 45);
      if (dKm <= 1.5) return const Duration(minutes: 2);
      if (dKm <= 5.0) return const Duration(minutes: 5);
      if (dKm <= 15.0) return const Duration(minutes: 10);
      // 120 km/h = 2 km/min -> ETA realista * 0.65 de seguridad, entre 10 min y 180 min
      final mins = ((dKm / 2.0) * 0.65).round().clamp(10, 180);
      return Duration(minutes: mins);
    }

    Duration timeUntilMorning0730(DateTime ref) {
      var target = DateTime(ref.year, ref.month, ref.day, 7, 30);
      if (!target.isAfter(ref)) {
        target = target.add(const Duration(days: 1));
      }
      final diff = target.difference(ref);
      // Mínimo 30 min, máximo 11 h
      if (diff.inMinutes < 30) return const Duration(minutes: 30);
      if (diff.inHours > 11) return const Duration(hours: 11);
      return diff;
    }

    if (isStationaryAfterSki) {
      if (isOvernight) {
        return timeUntilMorning0730(t);
      }
      // Parado en apartamento a pie de pistas entre 17:30 y 20:00 -> reposo de 30 min
      return const Duration(minutes: 30);
    }

    final dayDur = daytimeInterval(distanceToMapKm);
    if (isOvernight) {
      final untilMorning = timeUntilMorning0730(t);
      // Si estás en el apartamento cerca de pistas (<= 25 km), duerme hasta las 07:30
      if (distanceToMapKm <= 25.0) {
        return untilMorning;
      }
      // Si estás lejos de noche, no despiertes antes de tu ETA realista ni antes de 2 h
      final minNight = const Duration(hours: 2);
      final longer = dayDur > minNight ? dayDur : minNight;
      return longer < untilMorning ? longer : untilMorning;
    }

    return dayDur;
  }

  /// Determina el intervalo óptimo de subida en pistas (ms):
  /// - Esquiando / separados (>= 5 m de movimiento y no todos juntos parados): 3 s
  /// - Parada breve (< 4 min, cola de remonte): 30 s
  /// - En cafetería / descanso (>= 4 min quieto) o todos los amigos juntos (< 45 m): 90 s (ahorro batería)
  @visibleForTesting
  static int computeUploadIntervalMs({
    required double movedM,
    required int stillMinutes,
    required bool allFriendsTogether,
  }) {
    final isResting = stillMinutes >= _cafeBreakStillMinutes || allFriendsTogether;
    if (isResting) {
      // Si todos están juntos o llevando >= 4 min quietos, solo subimos si se mueven claramente (>= 20 m) o cada 90 s
      return movedM >= _stationaryRadiusM ? _minMovingUploadIntervalMs : _cafeBreakHeartbeatMs;
    }
    if (movedM >= _minUploadMoveM) {
      return _minMovingUploadIntervalMs;
    }
    return _briefStopHeartbeatMs;
  }

  /// True si hay al menos un amigo en directo en la misma estación y TODOS están junto a ti (< 45 m).
  bool _areAllLiveFriendsTogether(double myLat, double myLon, Resort resort, DateTime now) {
    final g = activeGroup;
    if (g == null) return false;
    int liveOthers = 0;
    for (final m in g.members.values) {
      if (m.memberId == deviceId) continue;
      if (!m.hasCoordinates || !m.isLiveAt(now)) continue;
      final inSameResort = m.resortId == resort.id ||
          GpsTrackMatcher.haversineKm(m.lat!, m.lon!, resort.lat, resort.lon) <= 18.0;
      if (!inSameResort) continue;
      liveOthers++;
      final distM = GpsTrackMatcher.haversineKm(myLat, myLon, m.lat!, m.lon!) * 1000.0;
      if (distM > _togetherRadiusM) return false;
    }
    return liveOthers > 0;
  }

  /// Formatea en español legible el tiempo restante hasta la próxima comprobación.
  String? nextCheckSummary([DateTime? now]) {
    final target = nextPresenceCheckAt;
    if (target == null) return null;
    final ref = now ?? DateTime.now();
    final diff = target.difference(ref);
    if (diff.inSeconds <= 0) return 'en breve';
    if (diff.inSeconds < 90) return 'en ${diff.inSeconds} s';
    if (diff.inMinutes < 60) return 'en ${diff.inMinutes} min';
    final h = diff.inHours;
    final m = diff.inMinutes % 60;
    if (m == 0) return 'en $h h';
    return 'en $h h $m min';
  }

  /// True si `(lat, lon)` está dentro del perímetro 3D de [resort].
  Future<bool> isPositionInsideResortMap(Resort resort, double lat, double lon) async {
    final bounds = _resortBounds[resort.id] ?? await OsmMapService.boundsForResort(resort);
    return bounds.contains(lat, lon);
  }

  /// Posición actual del usuario que debe pintarse en el mapa 3D de [resort] (solo si
  /// está dentro del perímetro 3D de esa estación, real o simulada).
  GpsPosition? userPositionInResortMap(Resort resort) {
    if (isSimulating && simulatedResortId == resort.id && simulatedUserPosition != null) {
      return simulatedUserPosition;
    }
    final pos = lastKnownUserPosition;
    if (pos == null) return null;
    final bounds = _resortBounds[resort.id];
    if (bounds != null) {
      return bounds.contains(pos.lat, pos.lon, extraMarginKm: exitMapMarginKm) ? pos : null;
    }
    if (currentResortId == resort.id) return pos;
    return null;
  }

  /// Comprobación puntual y respetuosa con la batería para usuarios que abren el mapa 3D
  /// (incluso sin grupo): respeta la ventana ETA si ya sabemos que estás lejos.
  Future<bool> checkIfInsideResortForMap(Resort resort) async {
    if (isSimulating) {
      return simulatedResortId == resort.id && simulatedUserPosition != null;
    }
    if (currentResortId == resort.id && lastKnownUserPosition != null) {
      return true;
    }

    // Si ya comprobamos hace poco y estábamos lejos (dentro de la ventana ETA), no molestamos al GPS
    final now = DateTime.now();
    if (_lastCoarseCheckAt != null &&
        _lastCoarseDistKm != null &&
        _lastCoarseDistKm! > 2.0 &&
        nextPresenceCheckAt != null &&
        now.isBefore(nextPresenceCheckAt!)) {
      return false;
    }

    final hasPerm = await NativeBridge.hasLocationPermission();
    if (!hasPerm) return false;

    final coarse = await NativeBridge.getSingleCoarseLocation(
      requestPermissionIfNeeded: false,
    );
    if (coarse == null) return false;

    await _ensureBoundsLoaded();
    lastKnownUserPosition = coarse;
    final eval = evaluatePositionAgainstMapBounds(
      lat: coarse.lat,
      lon: coarse.lon,
      resorts: _resorts,
      boundsMap: _resortBounds,
    );
    nearestResortId = eval.nearestResort?.id;
    nearestResortName = eval.nearestResort?.name;
    nearestResortDistKm = eval.distanceToMapKm.isFinite ? eval.distanceToMapKm : null;
    _lastCoarseCheckAt = now;
    _lastCoarseDistKm = eval.distanceToMapKm;

    final bounds = _resortBounds[resort.id] ?? await OsmMapService.boundsForResort(resort);
    final insideTarget = bounds.contains(coarse.lat, coarse.lon, extraMarginKm: exitMapMarginKm);
    if (!insideTarget) {
      final delay = computeAdaptiveCheckInterval(
        distanceToMapKm: eval.distanceToMapKm,
        now: now,
      );
      nextPresenceCheckAt = now.add(delay);
    }
    notifyListeners();
    return insideTarget;
  }

  Future<void> _ensureBoundsLoaded() async {
    if (_resortBounds.isNotEmpty || _resorts.isEmpty) return;
    _resortBounds = await OsmMapService.computeAllResortBounds(_resorts);
    _resortBoundsJson = jsonEncode(_resortBounds.values.map((b) => b.toJson()).toList());
  }

  Future<void> refreshBackgroundPermissionStatus() async {
    hasBackgroundPermission = await NativeBridge.hasBackgroundLocationPermission();
    notifyListeners();
  }

  Future<bool> requestBackgroundLocationAccess() async {
    final ok = await NativeBridge.requestBackgroundLocationPermission();
    hasBackgroundPermission = ok || await NativeBridge.hasBackgroundLocationPermission();
    notifyListeners();
    if (groups.isNotEmpty && sharingEnabled && isBackendConfigured) {
      await evaluateResortPresence(requestPermissionIfNeeded: false, forceCheck: true);
    }
    return hasBackgroundPermission;
  }

  /// Devuelve la mejor estación ya conocida para el botón rápido de mapa 3D en portada:
  /// 1) Estación actual en pistas, 2) Estación más cercana detectada por ubicación,
  /// 3) Estación donde esté algún amigo del grupo activo, 4) Primera favorita.
  Resort? preferredQuickMapResort(List<Resort> allResorts, Set<String> favoriteIds) {
    if (allResorts.isEmpty) return null;
    Resort? byId(String? id) {
      if (id == null || id.isEmpty) return null;
      for (final r in allResorts) {
        if (r.id == id) return r;
      }
      return null;
    }

    final inResort = byId(currentResortId);
    if (inResort != null) return inResort;

    final nearest = byId(nearestResortId);
    if (nearest != null) return nearest;

    final g = activeGroup;
    if (g != null) {
      final members = g.sortedMembers(deviceId);
      for (final m in members) {
        if (m.memberId != deviceId && m.resortId != null) {
          final friendRes = byId(m.resortId);
          if (friendRes != null) return friendRes;
        }
      }
    }

    for (final r in allResorts) {
      if (favoriteIds.contains(r.id)) return r;
    }
    return allResorts.first;
  }

  /// Resuelve la estación más cercana (usando lectura puntual de bajo consumo si aún no
  /// tenemos posición) para abrir directamente el mapa 3D desde la pantalla principal.
  Future<Resort?> resolveNearestResortForQuickMap({
    required List<Resort> allResorts,
    required Set<String> favoriteIds,
    bool requestPermissionIfNeeded = true,
  }) async {
    if (allResorts.isEmpty) return null;
    if (currentResortId != null) {
      for (final r in allResorts) {
        if (r.id == currentResortId) return r;
      }
    }

    final coarse = await NativeBridge.getSingleCoarseLocation(
      requestPermissionIfNeeded: requestPermissionIfNeeded,
    );
    if (coarse != null) {
      await _ensureBoundsLoaded();
      lastKnownUserPosition = coarse;
      final eval = evaluatePositionAgainstMapBounds(
        lat: coarse.lat,
        lon: coarse.lon,
        resorts: allResorts,
        boundsMap: _resortBounds,
      );
      if (eval.nearestResort != null) {
        nearestResortId = eval.nearestResort!.id;
        nearestResortName = eval.nearestResort!.name;
        nearestResortDistKm = eval.distanceToMapKm.isFinite ? eval.distanceToMapKm : null;
        if (eval.insideResort != null &&
            sharingEnabled &&
            isBackendConfigured &&
            !isInsideResortMode) {
          unawaited(_startActiveResortGps(eval.insideResort!, initialPos: coarse));
        } else {
          notifyListeners();
        }
        return eval.insideResort ?? eval.nearestResort;
      }
    }

    return preferredQuickMapResort(allResorts, favoriteIds);
  }

  Future<void> init({
    required SharedPreferences? prefs,
    required List<Resort> resorts,
  }) async {
    _prefs = prefs;
    _resorts = resorts;

    deviceId = prefs?.getString('cota_friend_device_id') ?? '';
    if (deviceId.isEmpty) {
      deviceId = _generateDeviceId();
      await prefs?.setString('cota_friend_device_id', deviceId);
    }

    displayName = prefs?.getString('cota_friend_display_name') ?? '';
    avatarColorHex = prefs?.getString('cota_friend_avatar_color') ?? paletteHex.first;
    customDbUrl = prefs?.getString('cota_friend_db_url_override') ?? '';
    sharingEnabled = prefs?.getBool('cota_friend_sharing_enabled') ?? true;
    activeGroupCode = prefs?.getString('cota_friend_active_group_code');

    final rawGroups = prefs?.getString('cota_friend_groups_v1');
    if (rawGroups != null && rawGroups.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawGroups);
        if (decoded is List) {
          final loaded = <FriendGroup>[];
          for (final item in decoded) {
            if (item is Map) {
              final code = item['code']?.toString() ?? '';
              final parsed = FriendGroup.fromRemoteJson(code, item);
              if (parsed != null) loaded.add(parsed);
            }
          }
          groups = loaded;
        }
      } catch (_) {}
    }

    if (groups.isNotEmpty && (activeGroupCode == null || !groups.any((g) => g.code == activeGroupCode))) {
      activeGroupCode = groups.first.code;
    }

    unawaited(_ensureBoundsLoaded());
    hasBackgroundPermission = await NativeBridge.hasBackgroundLocationPermission();

    _recomputeIdleMode();
    notifyListeners();

    if (groups.isNotEmpty && isBackendConfigured) {
      unawaited(refreshActiveGroupOnce());
      _startRealtimeListener();
      unawaited(evaluateResortPresence(requestPermissionIfNeeded: false, forceCheck: true));
    } else {
      unawaited(_syncNativeBackgroundTracking());
    }
  }

  Future<void> _persist() async {
    if (isSimulating) return;
    final p = _prefs;
    if (p == null) return;
    await p.setString('cota_friend_device_id', deviceId);
    await p.setString('cota_friend_display_name', displayName);
    await p.setString('cota_friend_avatar_color', avatarColorHex);
    await p.setString('cota_friend_db_url_override', customDbUrl);
    await p.setBool('cota_friend_sharing_enabled', sharingEnabled);
    if (activeGroupCode != null) {
      await p.setString('cota_friend_active_group_code', activeGroupCode!);
    } else {
      await p.remove('cota_friend_active_group_code');
    }
    await p.setString(
      'cota_friend_groups_v1',
      jsonEncode(groups.map((g) => g.toLocalJson()).toList()),
    );
  }

  void clearNotice() {
    if (lastNotice != null) {
      lastNotice = null;
      notifyListeners();
    }
  }

  Future<void> updateProfile({
    required String name,
    String? colorHex,
  }) async {
    final clean = name.trim();
    if (clean.isEmpty) return;
    displayName = clean;
    if (colorHex != null && colorHex.trim().isNotEmpty) {
      avatarColorHex = colorHex.trim();
    }
    await _persist();
    notifyListeners();

    // Actualiza nombre/color en todos los grupos guardados
    if (isBackendConfigured) {
      for (final g in groups) {
        unawaited(_patchMemberFields(g.code, {
          'name': displayName,
          'colorHex': avatarColorHex,
        }));
      }
      unawaited(_syncNativeBackgroundTracking());
    }
  }

  Future<void> setCustomDbUrl(String rawUrl) async {
    customDbUrl = normalizeDbUrl(rawUrl);
    await _persist();
    _recomputeIdleMode();
    notifyListeners();
    if (groups.isNotEmpty && isBackendConfigured) {
      await refreshActiveGroupOnce();
      _startRealtimeListener();
      unawaited(evaluateResortPresence(requestPermissionIfNeeded: false, forceCheck: true));
    } else {
      unawaited(_syncNativeBackgroundTracking());
    }
  }

  Future<void> setSharingEnabled(bool enabled) async {
    sharingEnabled = enabled;
    await _persist();
    if (!enabled) {
      await _stopActiveResortGps();
      _presenceTimer?.cancel();
      nextPresenceCheckAt = null;
      trackingMode = groups.isEmpty
          ? FriendTrackingMode.idleNoGroups
          : FriendTrackingMode.pausedByUser;
      notifyListeners();
      await _syncNativeBackgroundTracking();
      return;
    }

    _recomputeIdleMode();
    notifyListeners();
    if (groups.isNotEmpty && isBackendConfigured) {
      await evaluateResortPresence(requestPermissionIfNeeded: true, forceCheck: true);
    }
  }

  Future<void> selectActiveGroup(String code) async {
    final norm = normalizeGroupCode(code);
    if (!groups.any((g) => g.code == norm)) return;
    if (activeGroupCode == norm) return;
    activeGroupCode = norm;
    _lastUploadedMs = 0; // fuerza publicar posición al nuevo grupo activo si estamos en pistas
    await _persist();
    notifyListeners();
    if (isBackendConfigured) {
      _startRealtimeListener();
      unawaited(refreshActiveGroupOnce());
      unawaited(_syncNativeBackgroundTracking());
    }
  }

  Future<FriendGroupActionResult> createGroup({
    required String groupName,
    required String memberName,
    String? colorHex,
  }) async {
    final cleanGroup = groupName.trim();
    final cleanMember = memberName.trim();
    if (cleanGroup.isEmpty) {
      return const FriendGroupActionResult(ok: false, message: 'Escribe un nombre para el grupo.');
    }
    if (cleanMember.isEmpty) {
      return const FriendGroupActionResult(ok: false, message: 'Escribe tu nombre o apodo.');
    }
    if (!isBackendConfigured) {
      return const FriendGroupActionResult(
        ok: false,
        message: 'Configura primero la URL de Firebase Realtime Database.',
      );
    }

    isBusy = true;
    notifyListeners();
    try {
      displayName = cleanMember;
      if (colorHex != null && colorHex.isNotEmpty) {
        avatarColorHex = colorHex;
      }

      String? chosenCode;
      for (int attempt = 0; attempt < 4; attempt++) {
        final candidate = generateGroupCode();
        final checkResp = await _http
            .get(Uri.parse('$effectiveDbUrl/groups/$candidate/meta.json'))
            .timeout(const Duration(seconds: 8));
        if (checkResp.statusCode == 200 && checkResp.body.trim() == 'null') {
          chosenCode = candidate;
          break;
        }
        if (checkResp.statusCode == 401 || checkResp.statusCode == 403) {
          return const FriendGroupActionResult(
            ok: false,
            message: 'Permiso denegado en Firebase Realtime Database. Revisa las reglas de seguridad.',
          );
        }
      }
      if (chosenCode == null) {
        return const FriendGroupActionResult(
          ok: false,
          message: 'No se pudo generar un código libre ahora. Reintenta con conexión.',
        );
      }

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final me = FriendMemberLocation(
        memberId: deviceId,
        name: displayName,
        colorHex: avatarColorHex,
        joinedAtMs: nowMs,
      );
      final payload = {
        'meta': {
          'name': cleanGroup,
          'creatorId': deviceId,
          'createdAtMs': nowMs,
        },
        'members': {
          deviceId: me.toJson(),
        },
      };

      final putResp = await _http
          .put(
            Uri.parse('$effectiveDbUrl/groups/$chosenCode.json'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10));
      if (putResp.statusCode < 200 || putResp.statusCode >= 300) {
        return FriendGroupActionResult(
          ok: false,
          message: 'Error al crear el grupo (HTTP ${putResp.statusCode}).',
        );
      }

      final created = FriendGroup(
        code: chosenCode,
        name: cleanGroup,
        creatorId: deviceId,
        createdAtMs: nowMs,
        members: {deviceId: me},
        lastSyncedAtMs: nowMs,
      );
      groups = [created, ...groups.where((g) => g.code != chosenCode)];
      activeGroupCode = chosenCode;
      isOfflineFallback = false;
      await _persist();
      _startRealtimeListener();
      unawaited(evaluateResortPresence(requestPermissionIfNeeded: true, forceCheck: true));
      return FriendGroupActionResult(
        ok: true,
        message: 'Grupo creado · Código $chosenCode',
        group: created,
      );
    } catch (_) {
      return const FriendGroupActionResult(
        ok: false,
        message: 'Sin conexión a internet para crear el grupo.',
      );
    } finally {
      isBusy = false;
      notifyListeners();
    }
  }

  Future<FriendGroupActionResult> joinGroup({
    required String rawCode,
    required String memberName,
    String? colorHex,
  }) async {
    final code = normalizeGroupCode(rawCode);
    final cleanMember = memberName.trim();
    if (code.length != 6) {
      return const FriendGroupActionResult(
        ok: false,
        message: 'El código del grupo debe tener 6 caracteres.',
      );
    }
    if (cleanMember.isEmpty) {
      return const FriendGroupActionResult(ok: false, message: 'Escribe tu nombre o apodo.');
    }
    if (!isBackendConfigured) {
      return const FriendGroupActionResult(
        ok: false,
        message: 'Configura primero la URL de Firebase Realtime Database.',
      );
    }

    isBusy = true;
    notifyListeners();
    try {
      displayName = cleanMember;
      if (colorHex != null && colorHex.isNotEmpty) {
        avatarColorHex = colorHex;
      }

      final getResp = await _http
          .get(Uri.parse('$effectiveDbUrl/groups/$code.json'))
          .timeout(const Duration(seconds: 10));
      if (getResp.statusCode == 401 || getResp.statusCode == 403) {
        return const FriendGroupActionResult(
          ok: false,
          message: 'Permiso denegado en Firebase Realtime Database. Revisa las reglas de seguridad.',
        );
      }
      if (getResp.statusCode != 200 || getResp.body.trim() == 'null') {
        return FriendGroupActionResult(
          ok: false,
          message: 'No existe ningún grupo activo con el código $code.',
        );
      }

      final decoded = jsonDecode(getResp.body);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final existingGroup = FriendGroup.fromRemoteJson(code, decoded, syncedAtMs: nowMs);
      if (existingGroup == null) {
        return FriendGroupActionResult(
          ok: false,
          message: 'El grupo $code ya no es válido.',
        );
      }

      final prevSelf = existingGroup.members[deviceId];
      final me = (prevSelf ??
              FriendMemberLocation(
                memberId: deviceId,
                name: displayName,
                colorHex: avatarColorHex,
                joinedAtMs: nowMs,
              ))
          .copyWith(name: displayName, colorHex: avatarColorHex);

      final putResp = await _http
          .put(
            Uri.parse('$effectiveDbUrl/groups/$code/members/$deviceId.json'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode(me.toJson()),
          )
          .timeout(const Duration(seconds: 10));
      if (putResp.statusCode < 200 || putResp.statusCode >= 300) {
        return FriendGroupActionResult(
          ok: false,
          message: 'No se pudo unir al grupo (HTTP ${putResp.statusCode}).',
        );
      }

      final updatedMembers = Map<String, FriendMemberLocation>.from(existingGroup.members)
        ..[deviceId] = me;
      final joined = existingGroup.copyWith(
        members: updatedMembers,
        lastSyncedAtMs: nowMs,
      );

      groups = [joined, ...groups.where((g) => g.code != code)];
      activeGroupCode = code;
      isOfflineFallback = false;
      await _persist();
      _startRealtimeListener();
      unawaited(evaluateResortPresence(requestPermissionIfNeeded: true, forceCheck: true));
      return FriendGroupActionResult(
        ok: true,
        message: 'Te has unido a "${joined.name}"',
        group: joined,
      );
    } catch (_) {
      return const FriendGroupActionResult(
        ok: false,
        message: 'Sin conexión a internet para unirte al grupo.',
      );
    } finally {
      isBusy = false;
      notifyListeners();
    }
  }

  /// Elimina completamente el grupo en Firebase (solo disponible para el creador).
  Future<FriendGroupActionResult> deleteGroup(String code) async {
    final norm = normalizeGroupCode(code);
    if (isSimulating && norm == 'DEMO01') {
      await stopSimulation();
      return const FriendGroupActionResult(
        ok: true,
        message: 'Simulación de prueba detenida.',
      );
    }
    final idx = groups.indexWhere((g) => g.code == norm);
    if (idx < 0) {
      return const FriendGroupActionResult(ok: false, message: 'Grupo no encontrado.');
    }
    final target = groups[idx];
    if (!target.isCreator(deviceId)) {
      return const FriendGroupActionResult(
        ok: false,
        message: 'Solo el creador puede eliminar el grupo para todos.',
      );
    }

    isBusy = true;
    notifyListeners();
    try {
      if (isBackendConfigured) {
        final resp = await _http
            .delete(Uri.parse('$effectiveDbUrl/groups/$norm.json'))
            .timeout(const Duration(seconds: 10));
        if (resp.statusCode < 200 || resp.statusCode >= 300) {
          return FriendGroupActionResult(
            ok: false,
            message: 'No se pudo eliminar en el servidor (HTTP ${resp.statusCode}).',
          );
        }
      }
      await _removeLocalGroup(norm);
      return FriendGroupActionResult(
        ok: true,
        message: 'Grupo "${target.name}" eliminado para todos.',
      );
    } catch (_) {
      return const FriendGroupActionResult(
        ok: false,
        message: 'Sin conexión: vuelve a intentarlo cuando tengas red para borrarlo para todos.',
      );
    } finally {
      isBusy = false;
      notifyListeners();
    }
  }

  /// Sale del grupo (elimina únicamente tu miembro en Firebase y lo quita de este móvil).
  Future<FriendGroupActionResult> leaveGroup(String code) async {
    final norm = normalizeGroupCode(code);
    if (isSimulating && norm == 'DEMO01') {
      await stopSimulation();
      return const FriendGroupActionResult(
        ok: true,
        message: 'Simulación de prueba detenida.',
      );
    }
    final idx = groups.indexWhere((g) => g.code == norm);
    if (idx < 0) {
      return const FriendGroupActionResult(ok: false, message: 'Grupo no encontrado.');
    }
    final target = groups[idx];

    isBusy = true;
    notifyListeners();
    try {
      if (isBackendConfigured) {
        try {
          await _http
              .delete(Uri.parse('$effectiveDbUrl/groups/$norm/members/$deviceId.json'))
              .timeout(const Duration(seconds: 8));
        } catch (_) {
          // Permitimos salir localmente aunque no haya cobertura en ese momento
        }
      }
      await _removeLocalGroup(norm);
      return FriendGroupActionResult(
        ok: true,
        message: 'Has salido de "${target.name}".',
      );
    } finally {
      isBusy = false;
      notifyListeners();
    }
  }

  Future<void> _removeLocalGroup(String code) async {
    groups = groups.where((g) => g.code != code).toList();
    if (activeGroupCode == code) {
      activeGroupCode = groups.isNotEmpty ? groups.first.code : null;
    }
    await _persist();

    if (groups.isEmpty) {
      await _stopRealtimeListener();
      await _stopActiveResortGps();
      _presenceTimer?.cancel();
      nextPresenceCheckAt = null;
      trackingMode = FriendTrackingMode.idleNoGroups;
      await _syncNativeBackgroundTracking();
    } else if (isBackendConfigured) {
      _startRealtimeListener();
      unawaited(refreshActiveGroupOnce());
      unawaited(_syncNativeBackgroundTracking());
    }
  }

  /// Sincronización puntual por HTTP REST; si falla mantiene la última ubicación cacheada.
  Future<bool> refreshActiveGroupOnce() async {
    if (isSimulating) return !isOfflineFallback;
    final g = activeGroup;
    if (g == null || !isBackendConfigured) return false;

    try {
      final resp = await _http
          .get(Uri.parse('$effectiveDbUrl/groups/${g.code}.json'))
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) {
        isOfflineFallback = true;
        notifyListeners();
        return false;
      }

      final body = resp.body.trim();
      if (body == 'null') {
        lastNotice = 'El grupo "${g.name}" ha sido eliminado por su creador.';
        await _removeLocalGroup(g.code);
        notifyListeners();
        return true;
      }

      final decoded = jsonDecode(body);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final updated = FriendGroup.fromRemoteJson(
        g.code,
        decoded,
        syncedAtMs: nowMs,
        fallbackCache: g,
      );
      if (updated != null) {
        _replaceGroupInPlace(updated);
        isOfflineFallback = false;
        await _persist();
        notifyListeners();
        return true;
      }
      return false;
    } catch (_) {
      if (!isOfflineFallback) {
        isOfflineFallback = true;
        notifyListeners();
      }
      return false;
    }
  }

  /// Aplica un evento SSE de Firebase (`put` o `patch`) de forma pura y comprobable.
  /// Devuelve `(group: updatedGroup, deleted: bool)`.
  @visibleForTesting
  static ({FriendGroup? group, bool deleted}) applySseEvent({
    required FriendGroup current,
    required String eventType,
    required Map<String, dynamic> payload,
    int? nowMs,
  }) {
    final path = payload['path']?.toString() ?? '/';
    final data = payload['data'];
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;

    if (path == '/') {
      if (data == null && eventType == 'put') {
        return (group: null, deleted: true);
      }
      if (data is Map) {
        if (eventType == 'put') {
          final parsed = FriendGroup.fromRemoteJson(
            current.code,
            data,
            syncedAtMs: ts,
            fallbackCache: current,
          );
          return (group: parsed ?? current, deleted: false);
        }
        // patch en raíz
        final mergedMeta = data['meta'] is Map ? data['meta'] as Map : null;
        final nextName = mergedMeta?['name']?.toString() ?? current.name;
        final members = Map<String, FriendMemberLocation>.from(current.members);
        if (data['members'] is Map) {
          (data['members'] as Map).forEach((k, v) {
            final id = k.toString();
            if (v == null) {
              members.remove(id);
            } else {
              final m = FriendMemberLocation.fromJson(id, v);
              if (m != null) members[id] = m;
            }
          });
        }
        return (
          group: current.copyWith(name: nextName, members: members, lastSyncedAtMs: ts),
          deleted: false,
        );
      }
      return (group: current, deleted: false);
    }

    if (path == '/members') {
      final members = eventType == 'put'
          ? <String, FriendMemberLocation>{}
          : Map<String, FriendMemberLocation>.from(current.members);
      if (data is Map) {
        data.forEach((k, v) {
          final id = k.toString();
          if (v == null) {
            members.remove(id);
          } else {
            final parsed = FriendMemberLocation.fromJson(id, v);
            if (parsed != null) members[id] = parsed;
          }
        });
      }
      return (
        group: current.copyWith(members: members, lastSyncedAtMs: ts),
        deleted: false,
      );
    }

    if (path.startsWith('/members/')) {
      final segments = path.substring('/members/'.length).split('/');
      if (segments.isEmpty || segments.first.isEmpty) {
        return (group: current, deleted: false);
      }
      final memberId = segments.first;
      final members = Map<String, FriendMemberLocation>.from(current.members);

      if (segments.length == 1) {
        if (data == null && eventType == 'put') {
          members.remove(memberId);
        } else if (data is Map) {
          final existing = members[memberId];
          final mergedMap = <String, dynamic>{
            ...?existing?.toJson(),
            ...data.map((k, v) => MapEntry(k.toString(), v)),
          };
          final parsed = FriendMemberLocation.fromJson(memberId, mergedMap);
          if (parsed != null) members[memberId] = parsed;
        }
      } else if (segments.length == 2 && members.containsKey(memberId)) {
        final field = segments[1];
        final mergedMap = Map<String, dynamic>.from(members[memberId]!.toJson());
        if (data == null) {
          mergedMap.remove(field);
        } else {
          mergedMap[field] = data;
        }
        final parsed = FriendMemberLocation.fromJson(memberId, mergedMap);
        if (parsed != null) members[memberId] = parsed;
      }

      return (
        group: current.copyWith(members: members, lastSyncedAtMs: ts),
        deleted: false,
      );
    }

    return (group: current, deleted: false);
  }

  void _startRealtimeListener() {
    if (!_enableRealtimeSse) return;
    unawaited(_connectSseForActiveGroup());
  }

  Future<void> _stopRealtimeListener() async {
    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = null;
    _pollFallbackTimer?.cancel();
    _pollFallbackTimer = null;
    await _sseSub?.cancel();
    _sseSub = null;
    _sseClient?.close();
    _sseClient = null;
    _sseConnected = false;
  }

  Future<void> _connectSseForActiveGroup() async {
    await _stopRealtimeListener();
    final g = activeGroup;
    if (g == null || !isBackendConfigured || !_isForeground) return;

    final code = g.code;
    final client = http.Client();
    _sseClient = client;

    try {
      final req = http.Request('GET', Uri.parse('$effectiveDbUrl/groups/$code.json'));
      req.headers['Accept'] = 'text/event-stream';
      req.headers['Cache-Control'] = 'no-cache';

      final resp = await client.send(req).timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200 || _sseClient != client) {
        _handleSseDisconnected(code);
        return;
      }

      _sseConnected = true;
      isOfflineFallback = false;
      notifyListeners();

      String currentEvent = 'message';
      final dataBuf = StringBuffer();

      _sseSub = resp.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
        (line) {
          if (line.startsWith('event:')) {
            currentEvent = line.substring(6).trim();
          } else if (line.startsWith('data:')) {
            if (dataBuf.isNotEmpty) dataBuf.write('\n');
            dataBuf.write(line.substring(5).trim());
          } else if (line.isEmpty) {
            final rawData = dataBuf.toString();
            dataBuf.clear();
            if (rawData.isNotEmpty && (currentEvent == 'put' || currentEvent == 'patch')) {
              _onSsePayload(code, currentEvent, rawData);
            } else if (currentEvent == 'cancel' || currentEvent == 'auth_revoked') {
              _handleSseDisconnected(code);
            }
            currentEvent = 'message';
          }
        },
        onError: (_) => _handleSseDisconnected(code),
        onDone: () => _handleSseDisconnected(code),
        cancelOnError: true,
      );
    } catch (_) {
      _handleSseDisconnected(code);
    }
  }

  void _onSsePayload(String code, String eventType, String rawData) {
    final idx = groups.indexWhere((g) => g.code == code);
    if (idx < 0) return;
    try {
      final decoded = jsonDecode(rawData);
      if (decoded is! Map<String, dynamic>) return;
      final current = groups[idx];
      final applied = applySseEvent(
        current: current,
        eventType: eventType,
        payload: decoded,
      );
      if (applied.deleted) {
        lastNotice = 'El grupo "${current.name}" ha sido eliminado por su creador.';
        unawaited(_removeLocalGroup(code).then((_) => notifyListeners()));
        return;
      }
      if (applied.group != null) {
        _replaceGroupInPlace(applied.group!);
        isOfflineFallback = false;
        unawaited(_persist());
        notifyListeners();
      }
    } catch (_) {}
  }

  void _handleSseDisconnected(String code) {
    if (activeGroup?.code != code || !_isForeground) return;
    _sseConnected = false;
    _sseClient?.close();
    _sseClient = null;
    _sseSub = null;

    // Mientras SSE reconecta, lanza un fallback REST cada 6 s para redes 3G/montaña
    _pollFallbackTimer ??= Timer.periodic(const Duration(seconds: 6), (_) {
      if (!_sseConnected && _isForeground && activeGroup != null) {
        unawaited(refreshActiveGroupOnce());
      }
    });

    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = Timer(const Duration(seconds: 8), () {
      if (_isForeground && activeGroup?.code == code) {
        unawaited(_connectSseForActiveGroup());
      }
    });
  }

  void _replaceGroupInPlace(FriendGroup updated) {
    final idx = groups.indexWhere((g) => g.code == updated.code);
    if (idx >= 0) {
      final copy = List<FriendGroup>.from(groups);
      copy[idx] = updated;
      groups = copy;
    } else {
      groups = [updated, ...groups];
    }
  }

  void _recomputeIdleMode() {
    if (groups.isEmpty) {
      trackingMode = FriendTrackingMode.idleNoGroups;
    } else if (!sharingEnabled) {
      trackingMode = FriendTrackingMode.pausedByUser;
    } else if (!isBackendConfigured) {
      trackingMode = FriendTrackingMode.noBackendConfigured;
    } else if (trackingMode == FriendTrackingMode.idleNoGroups ||
        trackingMode == FriendTrackingMode.pausedByUser ||
        trackingMode == FriendTrackingMode.noBackendConfigured) {
      trackingMode = FriendTrackingMode.sleepingOutsideResorts;
    }
  }

  void _scheduleAdaptivePresenceCheck(Duration delay) {
    _presenceTimer?.cancel();
    final safeDelay = delay.inSeconds < 30 ? const Duration(seconds: 30) : delay;
    nextPresenceCheckAt = DateTime.now().add(safeDelay);
    if (!_isForeground || groups.isEmpty || !sharingEnabled || !isBackendConfigured) return;
    _presenceTimer = Timer(safeDelay, () {
      if (_isForeground && !isInsideResortMode) {
        unawaited(evaluateResortPresence(requestPermissionIfNeeded: false, forceCheck: true));
      }
    });
  }

  Future<void> _syncNativeBackgroundTracking({Duration? overrideNextDelay}) async {
    if (isSimulating) return;
    await _ensureBoundsLoaded();
    final enabled = groups.isNotEmpty && sharingEnabled && isBackendConfigured;
    final inResort = enabled && isInsideResortMode;
    final isResting = enabled && trackingMode == FriendTrackingMode.restingInResort;
    int delaySec = 300;
    if (overrideNextDelay != null) {
      delaySec = overrideNextDelay.inSeconds.clamp(45, 39600);
    } else if (nextPresenceCheckAt != null) {
      final diff = nextPresenceCheckAt!.difference(DateTime.now()).inSeconds;
      delaySec = diff.clamp(45, 39600);
    } else if (nearestResortDistKm != null) {
      delaySec = computeAdaptiveCheckInterval(distanceToMapKm: nearestResortDistKm!)
          .inSeconds
          .clamp(45, 39600);
    }

    await NativeBridge.configureFriendBackgroundTracking(
      enabled: enabled,
      dbUrl: effectiveDbUrl,
      groupCode: activeGroup?.code ?? '',
      memberId: deviceId,
      memberName: displayName.isEmpty ? 'Esquiador' : displayName,
      colorHex: avatarColorHex,
      inResort: inResort,
      isRestingInResort: isResting,
      currentResortId: currentResortId,
      currentResortName: currentResortName,
      nextCheckDelaySeconds: delaySec,
      resortBoundsJson: _resortBoundsJson,
    );
  }

  /// Comprueba con consumo mínimo si estás dentro del perímetro del mapa 3D de una estación.
  /// - Dentro del mapa 3D (en horario de esquí): activa el GPS en tiempo real (5 s al moverte)
  ///   y el servicio nativo en segundo plano para compartir aunque bloquees el móvil.
  /// - Fuera de estaciones o de noche en el apartamento: apaga el GPS y programa la próxima
  ///   comprobación según un tiempo realista de llegada (ETA) para ahorrar batería.
  Future<void> evaluateResortPresence({
    bool requestPermissionIfNeeded = false,
    bool forceCheck = false,
  }) async {
    if (isSimulating) return;
    if (groups.isEmpty) {
      await _stopActiveResortGps();
      _presenceTimer?.cancel();
      nextPresenceCheckAt = null;
      trackingMode = FriendTrackingMode.idleNoGroups;
      await _syncNativeBackgroundTracking();
      notifyListeners();
      return;
    }
    if (!sharingEnabled) {
      await _stopActiveResortGps();
      _presenceTimer?.cancel();
      nextPresenceCheckAt = null;
      trackingMode = FriendTrackingMode.pausedByUser;
      await _syncNativeBackgroundTracking();
      notifyListeners();
      return;
    }
    if (!isBackendConfigured) {
      await _stopActiveResortGps();
      _presenceTimer?.cancel();
      nextPresenceCheckAt = null;
      trackingMode = FriendTrackingMode.noBackendConfigured;
      await _syncNativeBackgroundTracking();
      notifyListeners();
      return;
    }
    if (isInsideResortMode) return;

    final now = DateTime.now();
    // Si todavía estamos dentro de la ventana ETA (p. ej. a 300 km) y no es comprobación forzada, no molestar al GPS
    if (!forceCheck &&
        nextPresenceCheckAt != null &&
        now.isBefore(nextPresenceCheckAt!) &&
        (_lastCoarseDistKm == null || _lastCoarseDistKm! > 2.0)) {
      _scheduleAdaptivePresenceCheck(nextPresenceCheckAt!.difference(now));
      await _syncNativeBackgroundTracking();
      return;
    }

    if (!requestPermissionIfNeeded) {
      final hasPerm = await NativeBridge.hasLocationPermission();
      if (!hasPerm) {
        trackingMode = FriendTrackingMode.permissionNeeded;
        notifyListeners();
        return;
      }
    }

    trackingMode = FriendTrackingMode.checkingResort;
    notifyListeners();

    final coarse = await NativeBridge.getSingleCoarseLocation(
      requestPermissionIfNeeded: requestPermissionIfNeeded,
    );
    if (coarse == null) {
      final hasPerm = await NativeBridge.hasLocationPermission();
      trackingMode = hasPerm
          ? FriendTrackingMode.sleepingOutsideResorts
          : FriendTrackingMode.permissionNeeded;
      if (hasPerm) {
        _scheduleAdaptivePresenceCheck(const Duration(minutes: 10));
        await _syncNativeBackgroundTracking();
      }
      notifyListeners();
      return;
    }

    await _ensureBoundsLoaded();
    lastKnownUserPosition = coarse;
    _lastCoarseCheckAt = now;

    final eval = evaluatePositionAgainstMapBounds(
      lat: coarse.lat,
      lon: coarse.lon,
      resorts: _resorts,
      boundsMap: _resortBounds,
    );
    nearestResortId = eval.nearestResort?.id;
    nearestResortName = eval.nearestResort?.name;
    nearestResortDistKm = eval.distanceToMapKm.isFinite ? eval.distanceToMapKm : null;
    _lastCoarseDistKm = eval.distanceToMapKm;

    final inResort = eval.insideResort;
    final isOvernight = now.hour >= 22 || now.hour < 7;

    if (inResort == null) {
      // Fuera de cualquier mapa 3D: GPS completamente apagado + espera adaptativa según distancia
      currentResortId = null;
      currentResortName = null;
      currentPisteOrLift = null;
      trackingMode = isOvernight && eval.distanceToMapKm <= 25.0
          ? FriendTrackingMode.sleepingAfterSki
          : FriendTrackingMode.sleepingOutsideResorts;
      await _stopActiveResortGps();
      final delay = computeAdaptiveCheckInterval(
        distanceToMapKm: eval.distanceToMapKm,
        now: now,
      );
      _scheduleAdaptivePresenceCheck(delay);
      await _syncNativeBackgroundTracking(overrideNextDelay: delay);
      notifyListeners();
      return;
    }

    // Dentro del perímetro 3D en horario nocturno (hotel/apartamento a pie de pistas):
    // reposa hasta las 07:30 salvo si el usuario pulsa explícitamente "Comprobar estación"
    if (isOvernight && !forceCheck) {
      currentResortId = null;
      currentResortName = null;
      currentPisteOrLift = null;
      trackingMode = FriendTrackingMode.sleepingAfterSki;
      await _stopActiveResortGps();
      final delay = computeAdaptiveCheckInterval(
        distanceToMapKm: 0.0,
        now: now,
        isStationaryAfterSki: true,
      );
      _scheduleAdaptivePresenceCheck(delay);
      await _syncNativeBackgroundTracking(overrideNextDelay: delay);
      notifyListeners();
      return;
    }

    // Dentro del mapa 3D de una estación de esquí -> activar ubicación en tiempo real
    nextPresenceCheckAt = null;
    _presenceTimer?.cancel();
    await _startActiveResortGps(inResort, initialPos: coarse);
  }

  Future<void> _startActiveResortGps(Resort resort, {GpsPosition? initialPos}) async {
    currentResortId = resort.id;
    currentResortName = resort.name;
    _outsideResortStreak = 0;
    _stationaryAnchorLat = initialPos?.lat;
    _stationaryAnchorLon = initialPos?.lon;
    _stationarySince = DateTime.now();
    trackingMode = FriendTrackingMode.activeInResort;
    nextPresenceCheckAt = null;
    _presenceTimer?.cancel();
    notifyListeners();

    await _gpsSub?.cancel();
    await _gpsErrSub?.cancel();
    _gpsSub = NativeBridge.locationStream.listen((pos) {
      unawaited(_handleActiveGpsFix(pos));
    });
    _gpsErrSub = NativeBridge.locationErrorStream.listen((code) {
      if (code == 'PERMISSION_DENIED') {
        unawaited(_stopActiveResortGps());
        trackingMode = FriendTrackingMode.permissionNeeded;
        notifyListeners();
      }
    });

    // Configura y persiste primero la sesión nativa en segundo plano (evita condición de carrera
    // en iOS si bloqueas la pantalla nada más abrir la app en pistas).
    await _syncNativeBackgroundTracking();

    final ok = await NativeBridge.acquireLocationUpdates('friend_group');
    if (!ok) {
      await _stopActiveResortGps();
      trackingMode = FriendTrackingMode.sleepingOutsideResorts;
      await _syncNativeBackgroundTracking();
      notifyListeners();
      return;
    }

    if (initialPos != null) {
      unawaited(_handleActiveGpsFix(initialPos));
    }
  }

  Future<void> _stopActiveResortGps() async {
    await _gpsSub?.cancel();
    await _gpsErrSub?.cancel();
    _gpsSub = null;
    _gpsErrSub = null;
    _smoothedAltitudeM = null;
    _altitudeDeltaM = null;
    _lastTrackMatch = null;
    _filteredLat = null;
    _filteredLon = null;
    _lastGoodFixAt = null;
    _stationaryAnchorLat = null;
    _stationaryAnchorLon = null;
    _stationarySince = null;
    await NativeBridge.releaseLocationUpdates('friend_group');
  }

  Future<void> _handleActiveGpsFix(GpsPosition pos) async {
    if (!sharingEnabled || groups.isEmpty) {
      await _stopActiveResortGps();
      await _syncNativeBackgroundTracking();
      return;
    }

    await _ensureBoundsLoaded();
    final now = DateTime.now();

    // Descarta picos GPS de baja precisión (>40 m) si ya tenemos una fijación buena reciente (<30 s)
    if (pos.accuracyM > 40.0 &&
        _lastGoodFixAt != null &&
        now.difference(_lastGoodFixAt!) < const Duration(seconds: 30)) {
      return;
    }

    // Suavizado ligero adaptativo para evitar saltos laterales de GPS cuando la señal oscila
    double cleanLat = pos.lat;
    double cleanLon = pos.lon;
    if (_filteredLat != null && _filteredLon != null) {
      final stepM = GpsTrackMatcher.haversineKm(_filteredLat!, _filteredLon!, pos.lat, pos.lon) * 1000.0;
      if (stepM < 80.0) {
        final alpha = pos.accuracyM <= 10.0 ? 0.85 : (pos.accuracyM <= 20.0 ? 0.65 : 0.45);
        cleanLat = _filteredLat! + (pos.lat - _filteredLat!) * alpha;
        cleanLon = _filteredLon! + (pos.lon - _filteredLon!) * alpha;
      }
    }
    _filteredLat = cleanLat;
    _filteredLon = cleanLon;
    if (pos.accuracyM <= 30.0) _lastGoodFixAt = now;

    final filteredPos = GpsPosition(
      lat: cleanLat,
      lon: cleanLon,
      altitudeM: pos.altitudeM,
      accuracyM: pos.accuracyM,
      speedKmh: pos.speedKmh,
      timestamp: pos.timestamp,
    );
    lastKnownUserPosition = filteredPos;

    final eval = evaluatePositionAgainstMapBounds(
      lat: filteredPos.lat,
      lon: filteredPos.lon,
      resorts: _resorts,
      boundsMap: _resortBounds,
      extraMarginKm: exitMapMarginKm,
    );
    nearestResortId = eval.nearestResort?.id;
    nearestResortName = eval.nearestResort?.name;
    nearestResortDistKm = eval.distanceToMapKm.isFinite ? eval.distanceToMapKm : null;
    final activeResort = eval.insideResort;

    if (activeResort == null) {
      _outsideResortStreak++;
      // Si sales del perímetro del mapa 3D (3 lecturas seguidas fuera), apaga el GPS y pasa a espera ETA
      if (_outsideResortStreak >= 3) {
        currentResortId = null;
        currentResortName = null;
        currentPisteOrLift = null;
        final isNight = now.hour >= 22 || now.hour < 7;
        trackingMode = isNight && eval.distanceToMapKm <= 25.0
            ? FriendTrackingMode.sleepingAfterSki
            : FriendTrackingMode.sleepingOutsideResorts;
        await _stopActiveResortGps();
        final delay = computeAdaptiveCheckInterval(
          distanceToMapKm: eval.distanceToMapKm,
          now: now,
        );
        _scheduleAdaptivePresenceCheck(delay);
        await _syncNativeBackgroundTracking(overrideNextDelay: delay);
        notifyListeners();
      }
      return;
    }

    _outsideResortStreak = 0;

    // Detección de parada (cafetería / descanso / fin de jornada) y de amigos todos juntos
    int stillMins = 0;
    if (_stationaryAnchorLat == null || _stationaryAnchorLon == null) {
      _stationaryAnchorLat = filteredPos.lat;
      _stationaryAnchorLon = filteredPos.lon;
      _stationarySince = now;
    } else {
      final driftM = GpsTrackMatcher.haversineKm(
            _stationaryAnchorLat!,
            _stationaryAnchorLon!,
            filteredPos.lat,
            filteredPos.lon,
          ) *
          1000.0;
      if (driftM >= _stationaryRadiusM) {
        _stationaryAnchorLat = filteredPos.lat;
        _stationaryAnchorLon = filteredPos.lon;
        _stationarySince = now;
        stillMins = 0;
      } else {
        stillMins = _stationarySince != null ? now.difference(_stationarySince!).inMinutes : 0;
        final isAfterLiftsClose = now.hour >= 19 || now.hour < 7;
        if (isAfterLiftsClose && stillMins >= _afterSkiStationaryMinutes) {
          currentResortId = null;
          currentResortName = null;
          currentPisteOrLift = null;
          trackingMode = FriendTrackingMode.sleepingAfterSki;
          await _stopActiveResortGps();
          final delay = computeAdaptiveCheckInterval(
            distanceToMapKm: 0.0,
            now: now,
            isStationaryAfterSki: true,
          );
          _scheduleAdaptivePresenceCheck(delay);
          await _syncNativeBackgroundTracking(overrideNextDelay: delay);
          notifyListeners();
          return;
        }
      }
    }

    final resort = activeResort;
    currentResortId = resort.id;
    currentResortName = resort.name;

    final allTogether = _areAllLiveFriendsTogether(filteredPos.lat, filteredPos.lon, resort, now);
    final nextMode = (stillMins >= _cafeBreakStillMinutes || allTogether)
        ? FriendTrackingMode.restingInResort
        : FriendTrackingMode.activeInResort;
    if (trackingMode != nextMode) {
      trackingMode = nextMode;
      unawaited(_syncNativeBackgroundTracking());
    }

    double? calibratedAlt = filteredPos.altitudeM;
    if (calibratedAlt != null) {
      // Descarta saltos absurdos de altitud GPS fuera del desnivel físico de la estación
      final minPlausible = (resort.elevationMin - 180).toDouble();
      final maxPlausible = (resort.elevationMax + 180).toDouble();
      if (calibratedAlt < minPlausible || calibratedAlt > maxPlausible) {
        calibratedAlt = _smoothedAltitudeM;
      } else if (_smoothedAltitudeM == null) {
        _smoothedAltitudeM = calibratedAlt;
        _altitudeDeltaM = 0.0;
      } else {
        final rawDelta = calibratedAlt - _smoothedAltitudeM!;
        _altitudeDeltaM = ((_altitudeDeltaM ?? 0.0) * 0.45) + (rawDelta * 0.55);
        _smoothedAltitudeM = (_smoothedAltitudeM! * 0.65) + (calibratedAlt * 0.35);
        calibratedAlt = _smoothedAltitudeM;
      }
    }

    // Resuelve pista o remonte exacto donde está esquiando
    String? pisteOrLift;
    try {
      final osm = await OsmMapService.loadForResort(resort);
      final match = GpsTrackMatcher.match(
        lat: filteredPos.lat,
        lon: filteredPos.lon,
        resort: resort,
        osmData: osm,
        previousMatch: _lastTrackMatch,
        altitudeDeltaM: _altitudeDeltaM,
      );
      _lastTrackMatch = match;
      if (match.kind == GpsMatchKind.piste && match.piste != null) {
        pisteOrLift = 'Pista ${match.piste!.name}';
      } else if (match.kind == GpsMatchKind.lift && match.lift != null) {
        pisteOrLift = GpsTrackMatcher.formatLiftName(match.lift!);
      }
    } catch (_) {}
    currentPisteOrLift = pisteOrLift;

    final nowMs = now.millisecondsSinceEpoch;
    final elapsedMs = nowMs - _lastUploadedMs;
    final movedM = (_lastUploadedLat != null && _lastUploadedLon != null)
        ? GpsTrackMatcher.haversineKm(
              _lastUploadedLat!,
              _lastUploadedLon!,
              filteredPos.lat,
              filteredPos.lon,
            ) *
            1000.0
        : double.infinity;

    // Esquiando: cada 3 s (>= 5 m); parada breve: 30 s; cafetería / todos juntos: 90 s (ahorro batería)
    final isFirstUpload = _lastUploadedMs == 0;
    final requiredIntervalMs = computeUploadIntervalMs(
      movedM: movedM,
      stillMinutes: stillMins,
      allFriendsTogether: allTogether,
    );
    if (!isFirstUpload && elapsedMs < requiredIntervalMs) {
      notifyListeners(); // Actualiza igualmente tu punto azul local en el mapa 3D al instante
      return;
    }

    final targetGroup = activeGroup;
    if (targetGroup == null) return;

    final updatedSelf = FriendMemberLocation(
      memberId: deviceId,
      name: displayName.isEmpty ? 'Esquiador' : displayName,
      colorHex: avatarColorHex,
      lat: filteredPos.lat,
      lon: filteredPos.lon,
      altitudeM: calibratedAlt,
      accuracyM: filteredPos.accuracyM,
      resortId: resort.id,
      resortName: resort.name,
      pisteOrLift: pisteOrLift,
      updatedAtMs: nowMs,
      joinedAtMs: targetGroup.members[deviceId]?.joinedAtMs ?? nowMs,
    );

    // Actualiza copia local al instante (respaldo offline)
    final nextMembers = Map<String, FriendMemberLocation>.from(targetGroup.members)
      ..[deviceId] = updatedSelf;
    _replaceGroupInPlace(targetGroup.copyWith(members: nextMembers));
    notifyListeners();

    final ok = await _patchMemberFields(targetGroup.code, updatedSelf.toJson());
    if (ok) {
      _lastUploadedLat = filteredPos.lat;
      _lastUploadedLon = filteredPos.lon;
      _lastUploadedMs = nowMs;
      isOfflineFallback = false;
      await _persist();
    } else {
      isOfflineFallback = true;
      await _persist();
    }
    notifyListeners();
  }

  Future<bool> _patchMemberFields(String code, Map<String, dynamic> fields) async {
    if (!isBackendConfigured) return false;
    try {
      final resp = await _http
          .patch(
            Uri.parse('$effectiveDbUrl/groups/$code/members/$deviceId.json'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode(fields),
          )
          .timeout(const Duration(seconds: 8));
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  /// Inicia una simulación local completa en [resort] (sin tocar Firebase ni GPS real):
  /// activa el modo EN PISTAS (botón verde animado) y coloca 3 amigos sobre pistas/remontes reales.
  Future<void> startSimulation(Resort resort) async {
    if (!isSimulating) {
      _savedRealGroups = List<FriendGroup>.from(groups);
      _savedRealActiveCode = activeGroupCode;
      _savedRealMode = trackingMode;
      _savedRealOffline = isOfflineFallback;
      _savedRealResortId = currentResortId;
      _savedRealResortName = currentResortName;
      _savedRealPisteOrLift = currentPisteOrLift;
      _savedRealNearestId = nearestResortId;
      _savedRealNearestName = nearestResortName;
      _savedRealNearestDistKm = nearestResortDistKm;
    }

    _presenceTimer?.cancel();
    await _stopRealtimeListener();
    await _stopActiveResortGps();

    final osm = await OsmMapService.loadForResort(resort);
    final openPistes = osm.pistes.where((p) => !p.isConnector && p.open && p.coords.length >= 2).toList();
    final anyPistes = osm.pistes.where((p) => !p.isConnector && p.coords.length >= 2).toList();
    final tracks = openPistes.length >= 4 ? openPistes : anyPistes;
    final lifts = osm.lifts.where((l) => l.coords.length >= 2).toList();

    List<List<double>> fallbackTrack(double dLon, double dLat) => [
          [resort.lon + dLon, resort.lat + dLat],
          [resort.lon + dLon + 0.0012, resort.lat + dLat - 0.0009],
          [resort.lon + dLon + 0.0024, resort.lat + dLat - 0.0018],
        ];

    final meTrack = tracks.isNotEmpty ? tracks[0].coords : fallbackTrack(0.0, 0.0);
    final carlosTrack = tracks.length > 1 ? tracks[1].coords : fallbackTrack(0.0020, 0.0014);
    final lauraTrack = lifts.isNotEmpty
        ? lifts[0].coords
        : (tracks.length > 2 ? tracks[2].coords : fallbackTrack(-0.0022, 0.0012));
    final marcosTrack = tracks.length > 3 ? tracks[3].coords : fallbackTrack(0.0018, -0.0022);

    _simTrackCoords = [meTrack, carlosTrack, lauraTrack, marcosTrack];
    _simStep = 0;

    final mePt = meTrack[meTrack.length ~/ 2];
    final carlosPt = carlosTrack[carlosTrack.length ~/ 2];
    final lauraPt = lauraTrack[lauraTrack.length ~/ 2];
    final marcosPt = marcosTrack[marcosTrack.length ~/ 2];

    final meLabel = tracks.isNotEmpty ? 'Pista ${tracks[0].name}' : 'Zona central';
    final carlosLabel = tracks.length > 1 ? 'Pista ${tracks[1].name}' : 'Sector norte';
    final lauraLabel = lifts.isNotEmpty
        ? GpsTrackMatcher.formatLiftName(lifts[0])
        : (tracks.length > 2 ? 'Pista ${tracks[2].name}' : 'Sector oeste');
    final marcosLabel = tracks.length > 3 ? 'Pista ${tracks[3].name}' : 'Zona baja';

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final myName = displayName.isEmpty ? 'Tú' : displayName;
    final midAlt = resort.elevationMid.toDouble();
    final hiAlt = ((resort.elevationMid + resort.elevationMax) / 2).roundToDouble();
    final lowAlt = ((resort.elevationMin + resort.elevationMid) / 2).roundToDouble();

    simulatedUserPosition = GpsPosition(
      lat: mePt[1],
      lon: mePt[0],
      altitudeM: midAlt,
      accuracyM: 6.0,
      speedKmh: 24.0,
      timestamp: DateTime.now(),
    );

    final demoMembers = <String, FriendMemberLocation>{
      deviceId: FriendMemberLocation(
        memberId: deviceId,
        name: myName,
        colorHex: avatarColorHex,
        lat: mePt[1],
        lon: mePt[0],
        altitudeM: midAlt,
        accuracyM: 6.0,
        resortId: resort.id,
        resortName: resort.name,
        pisteOrLift: meLabel,
        updatedAtMs: nowMs,
        joinedAtMs: nowMs - 3600000,
      ),
      'sim_carlos': FriendMemberLocation(
        memberId: 'sim_carlos',
        name: 'Carlos',
        colorHex: '#EC4899',
        lat: carlosPt[1],
        lon: carlosPt[0],
        altitudeM: hiAlt,
        accuracyM: 8.0,
        resortId: resort.id,
        resortName: resort.name,
        pisteOrLift: carlosLabel,
        updatedAtMs: nowMs - 15 * 1000,
        joinedAtMs: nowMs - 3600000,
      ),
      'sim_laura': FriendMemberLocation(
        memberId: 'sim_laura',
        name: 'Laura',
        colorHex: '#06B6D4',
        lat: lauraPt[1],
        lon: lauraPt[0],
        altitudeM: midAlt + 65,
        accuracyM: 9.0,
        resortId: resort.id,
        resortName: resort.name,
        pisteOrLift: lauraLabel,
        updatedAtMs: nowMs - 40 * 1000,
        joinedAtMs: nowMs - 3600000,
      ),
      'sim_marcos': FriendMemberLocation(
        memberId: 'sim_marcos',
        name: 'Marcos',
        colorHex: '#F97316',
        lat: marcosPt[1],
        lon: marcosPt[0],
        altitudeM: lowAlt,
        accuracyM: 18.0,
        resortId: resort.id,
        resortName: resort.name,
        pisteOrLift: marcosLabel,
        updatedAtMs: nowMs - 14 * 60 * 1000, // Última ubicación (sin señal hace 14 min)
        joinedAtMs: nowMs - 3600000,
      ),
    };

    isSimulating = true;
    simulatedResortId = resort.id;
    isOfflineFallback = false;
    trackingMode = FriendTrackingMode.activeInResort;
    currentResortId = resort.id;
    currentResortName = resort.name;
    currentPisteOrLift = meLabel;
    nearestResortId = resort.id;
    nearestResortName = resort.name;
    nearestResortDistKm = 0.0;
    groups = [
      FriendGroup(
        code: 'DEMO01',
        name: 'Prueba · ${resort.name}',
        creatorId: deviceId,
        createdAtMs: nowMs,
        members: demoMembers,
        lastSyncedAtMs: nowMs,
      ),
    ];
    activeGroupCode = 'DEMO01';
    notifyListeners();
  }

  /// Avanza a los amigos simulados (y tu posición) a lo largo de sus pistas reales.
  void stepSimulationMovement() {
    if (!isSimulating || groups.isEmpty || _simTrackCoords.length < 3) return;
    _simStep++;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final grp = groups.first;
    final members = Map<String, FriendMemberLocation>.from(grp.members);

    List<double> pointAlong(List<List<double>> coords, int step) {
      if (coords.length <= 1) return coords.first;
      final period = (coords.length - 1) * 2;
      final pos = step % period;
      final idx = pos < coords.length ? pos : period - pos;
      return coords[idx.clamp(0, coords.length - 1)];
    }

    final mePt = pointAlong(_simTrackCoords[0], _simStep + (_simTrackCoords[0].length ~/ 2));
    final carlosPt = pointAlong(_simTrackCoords[1], _simStep + (_simTrackCoords[1].length ~/ 2));
    final lauraPt = pointAlong(_simTrackCoords[2], _simStep + (_simTrackCoords[2].length ~/ 2));

    simulatedUserPosition = GpsPosition(
      lat: mePt[1],
      lon: mePt[0],
      altitudeM: simulatedUserPosition?.altitudeM,
      accuracyM: 6.0,
      speedKmh: 28.0,
      timestamp: DateTime.now(),
    );

    if (members[deviceId] != null) {
      members[deviceId] = members[deviceId]!.copyWith(
        lat: mePt[1],
        lon: mePt[0],
        updatedAtMs: nowMs,
      );
    }
    if (members['sim_carlos'] != null) {
      members['sim_carlos'] = members['sim_carlos']!.copyWith(
        lat: carlosPt[1],
        lon: carlosPt[0],
        updatedAtMs: nowMs,
      );
    }
    if (members['sim_laura'] != null) {
      members['sim_laura'] = members['sim_laura']!.copyWith(
        lat: lauraPt[1],
        lon: lauraPt[0],
        updatedAtMs: nowMs - 10 * 1000,
      );
    }

    groups = [grp.copyWith(members: members, lastSyncedAtMs: nowMs)];
    notifyListeners();
  }

  void setSimulationOffline(bool offline) {
    if (!isSimulating) return;
    isOfflineFallback = offline;
    notifyListeners();
  }

  Future<void> stopSimulation() async {
    if (!isSimulating) return;
    isSimulating = false;
    simulatedResortId = null;
    simulatedUserPosition = null;
    _simTrackCoords = const [];
    _simStep = 0;

    groups = _savedRealGroups ?? [];
    activeGroupCode = _savedRealActiveCode;
    trackingMode = _savedRealMode ?? FriendTrackingMode.idleNoGroups;
    isOfflineFallback = _savedRealOffline ?? false;
    currentResortId = _savedRealResortId;
    currentResortName = _savedRealResortName;
    currentPisteOrLift = _savedRealPisteOrLift;
    nearestResortId = _savedRealNearestId;
    nearestResortName = _savedRealNearestName;
    nearestResortDistKm = _savedRealNearestDistKm;

    _savedRealGroups = null;
    _savedRealActiveCode = null;
    _savedRealMode = null;
    _savedRealOffline = null;

    _recomputeIdleMode();
    notifyListeners();

    if (groups.isNotEmpty && isBackendConfigured && _isForeground) {
      unawaited(refreshActiveGroupOnce());
      _startRealtimeListener();
      if (sharingEnabled) {
        unawaited(evaluateResortPresence(requestPermissionIfNeeded: false, forceCheck: true));
      } else {
        unawaited(_syncNativeBackgroundTracking());
      }
    }
  }

  void onAppResumed() {
    _isForeground = true;
    if (isSimulating) return;
    unawaited(_handleAppResumedAsync());
  }

  Future<void> _handleAppResumedAsync() async {
    // Recarga preferencias por si el usuario pulsó "Pausar" en la notificación nativa de Android
    try {
      await _prefs?.reload();
      final diskSharing = _prefs?.getBool('cota_friend_sharing_enabled');
      if (diskSharing != null && diskSharing != sharingEnabled) {
        sharingEnabled = diskSharing;
        _recomputeIdleMode();
        notifyListeners();
      }
    } catch (_) {}

    hasBackgroundPermission = await NativeBridge.hasBackgroundLocationPermission();

    if (groups.isNotEmpty && isBackendConfigured) {
      unawaited(refreshActiveGroupOnce());
      _startRealtimeListener();
      if (sharingEnabled) {
        if (isInsideResortMode && currentResortId != null) {
          final r = _resorts.where((x) => x.id == currentResortId).firstOrNull;
          if (r != null && _gpsSub == null) {
            await _startActiveResortGps(r);
            return;
          }
        }
        final shouldForce = _lastCoarseCheckAt == null ||
            DateTime.now().difference(_lastCoarseCheckAt!) >= const Duration(minutes: 2);
        unawaited(evaluateResortPresence(requestPermissionIfNeeded: false, forceCheck: shouldForce));
      } else {
        unawaited(_syncNativeBackgroundTracking());
      }
    }
  }

  void onAppPaused() {
    _isForeground = false;
    if (isSimulating) return;
    _presenceTimer?.cancel();
    unawaited(_stopRealtimeListener());

    // Mantén activa la compartición en segundo plano si estás en pistas (Android Foreground
    // Service / iOS CoreLocation en segundo plano) para que tus amigos te vean con el móvil bloqueado.
    if (groups.isNotEmpty && sharingEnabled && isBackendConfigured) {
      unawaited(_syncNativeBackgroundTracking());
      if (Platform.isAndroid) {
        // En Android FriendLocationService asume el GPS nativo en segundo plano (evita doble listener)
        unawaited(_stopActiveResortGps());
      }
    } else {
      unawaited(_stopActiveResortGps());
    }
  }

  @override
  void dispose() {
    _presenceTimer?.cancel();
    unawaited(_stopRealtimeListener());
    unawaited(_stopActiveResortGps());
    _http.close();
    super.dispose();
  }
}
