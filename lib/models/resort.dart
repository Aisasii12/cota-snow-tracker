import 'dart:math' as math;
import '../services/live_piste_status_service.dart';

class TempInfo {
  int current;
  int min;
  int max;
  int feelsLike;
  int windKmh;
  int snowline;

  TempInfo({
    required this.current,
    required this.min,
    required this.max,
    required this.feelsLike,
    required this.windKmh,
    required this.snowline,
  });

  factory TempInfo.fromJson(Map<String, dynamic> j) => TempInfo(
        current: (j['current'] as num).round(),
        min: (j['min'] as num).round(),
        max: (j['max'] as num).round(),
        feelsLike: (j['feelsLike'] as num).round(),
        windKmh: (j['windKmh'] as num).round(),
        snowline: (j['snowline'] as num).round(),
      );
}

class HourlyElevationPoint {
  final String timeIso;
  final int hour;
  final int tempC;
  final int feelsLikeC;
  final double snowfallCm;
  final int windKmh;
  final int windGustsKmh;
  final int cloudCoverPct;
  final double visibilityKm;
  final double uvIndex;
  final int weatherCode;
  final int? freezingLevelM;

  const HourlyElevationPoint({
    required this.timeIso,
    required this.hour,
    required this.tempC,
    required this.feelsLikeC,
    required this.snowfallCm,
    required this.windKmh,
    required this.windGustsKmh,
    required this.cloudCoverPct,
    required this.visibilityKm,
    required this.uvIndex,
    required this.weatherCode,
    this.freezingLevelM,
  });
}

class ElevationBandWeather {
  final String band; // 'base' | 'mid' | 'summit'
  final String label; // 'Base' | 'Media' | 'Cima'
  final int elevationM;
  final int tempC;
  final int feelsLikeC;
  final int windKmh;
  final int windGustsKmh;
  final int cloudCoverPct;
  final double visibilityKm;
  final double uvIndex;
  final int snowlineM;
  final int? freezingLevelM;
  final int weatherCode;
  final double currentSnowfallCmH;
  final bool isLive;
  final List<HourlyElevationPoint> hourly;

  const ElevationBandWeather({
    required this.band,
    required this.label,
    required this.elevationM,
    required this.tempC,
    required this.feelsLikeC,
    required this.windKmh,
    required this.windGustsKmh,
    required this.cloudCoverPct,
    required this.visibilityKm,
    required this.uvIndex,
    required this.snowlineM,
    this.freezingLevelM,
    this.weatherCode = 3,
    this.currentSnowfallCmH = 0.0,
    this.isLive = false,
    this.hourly = const [],
  });

  /// Risk of lift closures / wind holds based on sustained wind and peak gusts.
  String get windRiskLevel {
    if (windGustsKmh >= 65 || windKmh >= 45) return 'high';
    if (windGustsKmh >= 45 || windKmh >= 30) return 'moderate';
    return 'low';
  }

  String get windRiskLabel {
    switch (windRiskLevel) {
      case 'high':
        return 'Riesgo cierre remontes';
      case 'moderate':
        return 'Rachas moderadas';
      default:
        return 'Viento favorable';
    }
  }

  bool get _isSnowWeatherCode =>
      weatherCode == 71 ||
      weatherCode == 73 ||
      weatherCode == 75 ||
      weatherCode == 77 ||
      weatherCode == 85 ||
      weatherCode == 86;

  /// Visibility / cloudiness summary for skiing conditions.
  String get visibilityLabel {
    if (weatherCode == 45 || weatherCode == 48) {
      return 'Niebla densa';
    }
    if (!_isSnowWeatherCode && visibilityKm < 0.8 && cloudCoverPct >= 75) {
      return 'Niebla densa';
    }
    if (!_isSnowWeatherCode && visibilityKm < 1.0 && cloudCoverPct >= 75) {
      return 'Niebla';
    }
    if (visibilityKm < 2.0 && (cloudCoverPct >= 70 || _isSnowWeatherCode)) {
      return 'Visibilidad baja';
    }
    if (cloudCoverPct >= 85) return 'Muy nublado';
    if (cloudCoverPct >= 45) return 'Parcial';
    return 'Despejado';
  }

  bool get hasFogWarning =>
      weatherCode == 45 ||
      weatherCode == 48 ||
      (!_isSnowWeatherCode && visibilityKm < 1.0 && cloudCoverPct >= 75);

  String get uvRiskLabel {
    if (uvIndex >= 8.0) return 'Muy alto';
    if (uvIndex >= 6.0) return 'Alto';
    if (uvIndex >= 3.0) return 'Moderado';
    return 'Bajo';
  }

  int get peakGustsNext12h {
    int peak = windGustsKmh;
    final limit = hourly.length < 12 ? hourly.length : 12;
    for (int i = 0; i < limit; i++) {
      if (hourly[i].windGustsKmh > peak) peak = hourly[i].windGustsKmh;
    }
    return peak;
  }

  double get peakUvNext12h {
    double peak = uvIndex;
    final limit = hourly.length < 12 ? hourly.length : 12;
    for (int i = 0; i < limit; i++) {
      if (hourly[i].uvIndex > peak) peak = hourly[i].uvIndex;
    }
    return peak;
  }
}

class LastSnowfall {
  final int daysAgo;
  final int peakHour;
  final int durationHours;
  final int newSnowCm;
  final int depthBeforeCm;
  final int depthAfterCm;
  final int pistesBefore;
  final int pistesAfter;
  final int pistesGained;
  final double kmBefore;
  final double kmAfter;
  final double kmGained;
  final String resultingQuality;
  final bool isRealData;
  final String? startTimeIso;
  final String? endTimeIso;

  LastSnowfall({
    required this.daysAgo,
    required this.peakHour,
    required this.durationHours,
    required this.newSnowCm,
    required this.depthBeforeCm,
    required this.depthAfterCm,
    required this.pistesBefore,
    required this.pistesAfter,
    required this.pistesGained,
    required this.kmBefore,
    required this.kmAfter,
    required this.kmGained,
    required this.resultingQuality,
    this.isRealData = false,
    this.startTimeIso,
    this.endTimeIso,
  });

  /// Calcula los días transcurridos respecto a hoy usando endTimeIso para que nunca quede obsoleto.
  int get effectiveDaysAgo {
    if (endTimeIso != null && endTimeIso!.isNotEmpty) {
      final dt = DateTime.tryParse(endTimeIso!);
      if (dt != null) {
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        final endDay = DateTime(dt.year, dt.month, dt.day);
        final diff = today.difference(endDay).inDays;
        return diff < 0 ? 0 : diff;
      }
    }
    return daysAgo;
  }

  /// Devuelve true solo si esta nevada es más reciente o tiene mayor precisión horaria que [other].
  bool isNewerOrMoreDetailedThan(LastSnowfall other) {
    if (isRealData && !other.isRealData) return true;
    if (!isRealData && other.isRealData) return false;

    final aEnd = endTimeIso ?? '';
    final bEnd = other.endTimeIso ?? '';
    if (aEnd.isNotEmpty && bEnd.isEmpty) return true;
    if (aEnd.isEmpty && bEnd.isNotEmpty) return false;

    if (aEnd.isNotEmpty && bEnd.isNotEmpty) {
      final aDay = aEnd.length >= 10 ? aEnd.substring(0, 10) : aEnd;
      final bDay = bEnd.length >= 10 ? bEnd.substring(0, 10) : bEnd;
      final dayCmp = aDay.compareTo(bDay);
      if (dayCmp != 0) return dayCmp > 0;

      // Mismo día: priorizamos el dato con hora exacta ("T") frente al diario
      final aHasTime = aEnd.contains('T');
      final bHasTime = bEnd.contains('T');
      if (aHasTime != bHasTime) return aHasTime;

      final fullCmp = aEnd.compareTo(bEnd);
      if (fullCmp != 0) return fullCmp > 0;
      if (newSnowCm != other.newSnowCm) return newSnowCm > other.newSnowCm;
      if (depthAfterCm != other.depthAfterCm) return depthAfterCm > other.depthAfterCm;
      if (pistesAfter != other.pistesAfter) return pistesAfter > other.pistesAfter;
      return kmAfter > other.kmAfter;
    }

    return effectiveDaysAgo < other.effectiveDaysAgo;
  }

  Map<String, dynamic> toJson() => {
        'daysAgo': effectiveDaysAgo,
        'peakHour': peakHour,
        'durationHours': durationHours,
        'newSnowCm': newSnowCm,
        'depthBeforeCm': depthBeforeCm,
        'depthAfterCm': depthAfterCm,
        'pistesBefore': pistesBefore,
        'pistesAfter': pistesAfter,
        'pistesGained': pistesGained,
        'kmBefore': kmBefore,
        'kmAfter': kmAfter,
        'kmGained': kmGained,
        'resultingQuality': resultingQuality,
        'isRealData': isRealData,
        if (startTimeIso != null) 'startTimeIso': startTimeIso,
        if (endTimeIso != null) 'endTimeIso': endTimeIso,
      };

  factory LastSnowfall.fromJson(Map<String, dynamic> j) => LastSnowfall(
        daysAgo: (j['daysAgo'] as num?)?.toInt() ?? 0,
        peakHour: (j['peakHour'] as num?)?.toInt() ?? 12,
        durationHours: (j['durationHours'] as num?)?.toInt() ?? 6,
        newSnowCm: (j['newSnowCm'] as num?)?.toInt() ?? 0,
        depthBeforeCm: (j['depthBeforeCm'] as num?)?.toInt() ?? 0,
        depthAfterCm: (j['depthAfterCm'] as num?)?.toInt() ?? 0,
        pistesBefore: (j['pistesBefore'] as num?)?.toInt() ?? 0,
        pistesAfter: (j['pistesAfter'] as num?)?.toInt() ?? 0,
        pistesGained: (j['pistesGained'] as num?)?.toInt() ?? 0,
        kmBefore: (j['kmBefore'] as num?)?.toDouble() ?? 0.0,
        kmAfter: (j['kmAfter'] as num?)?.toDouble() ?? 0.0,
        kmGained: (j['kmGained'] as num?)?.toDouble() ?? 0.0,
        resultingQuality: (j['resultingQuality'] as String?) ?? 'Polvo',
        isRealData: j['isRealData'] == true,
        startTimeIso: j['startTimeIso'] as String?,
        endTimeIso: j['endTimeIso'] as String?,
      );
}

class ForecastDay {
  final int offsetDays;
  final String? dateIso;
  final int snowCm;
  final int probSnow;
  final int tempMin;
  final int tempMax;
  final String condition;
  final int snowline;

  ForecastDay({
    required this.offsetDays,
    this.dateIso,
    required this.snowCm,
    required this.probSnow,
    required this.tempMin,
    required this.tempMax,
    required this.condition,
    required this.snowline,
  });

  factory ForecastDay.fromJson(Map<String, dynamic> j) => ForecastDay(
        offsetDays: (j['offsetDays'] as num).toInt(),
        dateIso: j['dateIso'] as String?,
        snowCm: (j['snowCm'] as num).toInt(),
        probSnow: (j['probSnow'] as num).toInt(),
        tempMin: (j['tempMin'] as num).toInt(),
        tempMax: (j['tempMax'] as num).toInt(),
        condition: j['condition'] as String,
        snowline: (j['snowline'] as num).toInt(),
      );
}

class WebcamInfo {
  final String id;
  final String name;
  final String sector;
  final int elevation;
  final String orientation;
  final int seed;
  final String terrainStyle;
  final bool hasLift;
  final bool hasTrees;

  WebcamInfo({
    required this.id,
    required this.name,
    required this.sector,
    required this.elevation,
    required this.orientation,
    required this.seed,
    required this.terrainStyle,
    required this.hasLift,
    required this.hasTrees,
  });

  factory WebcamInfo.fromJson(Map<String, dynamic> j) => WebcamInfo(
        id: j['id'] as String,
        name: j['name'] as String,
        sector: j['sector'] as String,
        elevation: (j['elevation'] as num).toInt(),
        orientation: j['orientation'] as String,
        seed: (j['seed'] as num).toInt(),
        terrainStyle: j['terrainStyle'] as String,
        hasLift: j['hasLift'] as bool,
        hasTrees: j['hasTrees'] as bool,
      );
}

class LiveWebcam {
  final String id;
  final String name;
  final String liveUrl;
  final DateTime? capturedAt;

  const LiveWebcam({
    required this.id,
    required this.name,
    required this.liveUrl,
    this.capturedAt,
  });
}

class RoadAccess {
  final String code;
  final String name;
  final int elevation;
  String status;
  String dgtLevel;
  String note;
  String source; // 'dgt' | 'sct' | 'meteo'
  bool isLiveOfficial;

  RoadAccess({
    required this.code,
    required this.name,
    required this.elevation,
    required this.status,
    required this.dgtLevel,
    required this.note,
    this.source = 'meteo',
    this.isLiveOfficial = false,
  });

  factory RoadAccess.fromJson(Map<String, dynamic> j) => RoadAccess(
        code: j['code'] as String,
        name: j['name'] as String,
        elevation: (j['elevation'] as num).toInt(),
        status: j['status'] as String,
        dgtLevel: j['dgtLevel'] as String,
        note: j['note'] as String,
        source: (j['source'] as String?) ?? 'meteo',
        isLiveOfficial: j['isLiveOfficial'] == true,
      );
}

class Sector3d {
  final String name;
  final int elevation;
  final double x;
  final double z;

  Sector3d({
    required this.name,
    required this.elevation,
    required this.x,
    required this.z,
  });

  factory Sector3d.fromJson(Map<String, dynamic> j) => Sector3d(
        name: j['name'] as String,
        elevation: (j['elevation'] as num).toInt(),
        x: (j['x'] as num).toDouble(),
        z: (j['z'] as num).toDouble(),
      );
}

class Piste3d {
  final String id;
  final String name;
  final String difficulty;
  final bool open;
  final double lengthKm;
  final int verticalM;
  final String sector;
  final List<List<double>> points;

  Piste3d({
    required this.id,
    required this.name,
    required this.difficulty,
    required this.open,
    required this.lengthKm,
    required this.verticalM,
    required this.sector,
    required this.points,
  });

  factory Piste3d.fromJson(Map<String, dynamic> j) => Piste3d(
        id: j['id'] as String,
        name: j['name'] as String,
        difficulty: j['difficulty'] as String,
        open: j['open'] as bool,
        lengthKm: (j['lengthKm'] as num).toDouble(),
        verticalM: (j['verticalM'] as num).toInt(),
        sector: j['sector'] as String,
        points: (j['points'] as List)
            .map((p) => [(p[0] as num).toDouble(), (p[1] as num).toDouble()])
            .toList(),
      );
}

class Lift3d {
  final String id;
  final String name;
  final String type;
  final bool open;
  final List<double> start;
  final List<double> end;

  Lift3d({
    required this.id,
    required this.name,
    required this.type,
    required this.open,
    required this.start,
    required this.end,
  });

  factory Lift3d.fromJson(Map<String, dynamic> j) => Lift3d(
        id: j['id'] as String,
        name: j['name'] as String,
        type: j['type'] as String,
        open: j['open'] as bool,
        start: [(j['start'][0] as num).toDouble(), (j['start'][1] as num).toDouble()],
        end: [(j['end'][0] as num).toDouble(), (j['end'][1] as num).toDouble()],
      );
}

class Poi3d {
  final String id;
  final String type;
  final String name;
  final String sector;
  final int elevation;
  final double x;
  final double z;
  final String detail;

  Poi3d({
    required this.id,
    required this.type,
    required this.name,
    required this.sector,
    required this.elevation,
    required this.x,
    required this.z,
    required this.detail,
  });

  factory Poi3d.fromJson(Map<String, dynamic> j) => Poi3d(
        id: j['id'] as String,
        type: j['type'] as String,
        name: j['name'] as String,
        sector: j['sector'] as String,
        elevation: (j['elevation'] as num).toInt(),
        x: (j['x'] as num).toDouble(),
        z: (j['z'] as num).toDouble(),
        detail: j['detail'] as String,
      );
}

class Map3dData {
  final int terrainSeed;
  final String terrainStyle;
  final List<Sector3d> sectors;
  final List<Piste3d> pistes;
  final List<Lift3d> lifts;
  final List<Poi3d> pois;

  Map3dData({
    required this.terrainSeed,
    required this.terrainStyle,
    required this.sectors,
    required this.pistes,
    required this.lifts,
    required this.pois,
  });

  factory Map3dData.fromJson(Map<String, dynamic> j) => Map3dData(
        terrainSeed: (j['terrainSeed'] as num).toInt(),
        terrainStyle: j['terrainStyle'] as String,
        sectors: (j['sectors'] as List).map((e) => Sector3d.fromJson(e)).toList(),
        pistes: (j['pistes'] as List).map((e) => Piste3d.fromJson(e)).toList(),
        lifts: (j['lifts'] as List).map((e) => Lift3d.fromJson(e)).toList(),
        pois: (j['pois'] as List).map((e) => Poi3d.fromJson(e)).toList(),
      );
}

class HistoryPoint {
  final int daysAgo;
  int snowDepthCm;
  double kmOpen;
  int pistesOpen;
  int snowfallCm;
  final bool isEstimated;
  final bool kmEstimated;

  HistoryPoint({
    required this.daysAgo,
    required this.snowDepthCm,
    required this.kmOpen,
    required this.pistesOpen,
    required this.snowfallCm,
    this.isEstimated = false,
    this.kmEstimated = false,
  });

  factory HistoryPoint.fromJson(Map<String, dynamic> j) => HistoryPoint(
        daysAgo: (j['daysAgo'] as num).toInt(),
        snowDepthCm: (j['snowDepthCm'] as num).toInt(),
        kmOpen: (j['kmOpen'] as num).toDouble(),
        pistesOpen: (j['pistesOpen'] as num).toInt(),
        snowfallCm: (j['snowfallCm'] as num).toInt(),
        isEstimated: j['isEstimated'] == true,
        kmEstimated: j['kmEstimated'] == true,
      );
}

class PistesBreakdown {
  final List<int> green;
  final List<int> blue;
  final List<int> red;
  final List<int> black;

  PistesBreakdown({
    required this.green,
    required this.blue,
    required this.red,
    required this.black,
  });

  factory PistesBreakdown.fromJson(Map<String, dynamic> j) => PistesBreakdown(
        green: (j['green'] as List).map((e) => (e as num).toInt()).toList(),
        blue: (j['blue'] as List).map((e) => (e as num).toInt()).toList(),
        red: (j['red'] as List).map((e) => (e as num).toInt()).toList(),
        black: (j['black'] as List).map((e) => (e as num).toInt()).toList(),
      );
}

class Resort {
  final String id;
  final String name;
  final String location;
  final String country;
  final String range;
  final double lat;
  final double lon;
  final int elevationMin;
  final int elevationMax;
  final int elevationMid;
  final String logo;
  final String officialWebcamUrl;

  String status;
  String? reportDateLabel;
  String? seasonOpenIso;
  String? seasonCloseIso;
  bool hasSavedStatus;
  bool hasLiveSnowReport;
  bool hasLiveWeather;
  bool hasRealBreakdown;
  bool hasRealSnowDepthMin;
  bool hasRealHistory30d;
  DateTime? detailReportSyncedAt;
  LivePisteLiftReport? livePisteStatus;
  int livePisteStatusVersion;
  bool kmOpenAvailable;
  bool kmOpenEstimated;
  bool kmOpenFromLivePistes;
  int kmOpenCalcPistesOpen;
  bool elevationWeatherLoading;
  bool elevationWeatherFailed;
  DateTime? elevationWeatherFetchedAt;
  int? avalancheLevel;
  String? avalancheText;

  bool isSnowingNow;
  double currentSnowRateCmH;
  int snowDepthMin;
  int snowDepthMax;
  String snowQuality;
  double kmTotal;
  double kmOpen;
  int pistesTotal;
  int pistesOpen;
  PistesBreakdown pistesBreakdown;
  int liftsOpen;
  int liftsTotal;
  TempInfo temp;
  LastSnowfall lastSnowfall;
  List<ForecastDay> forecast;
  final List<WebcamInfo> webcams;
  final List<RoadAccess> roads;
  final Map3dData map3d;
  List<HistoryPoint> history30d;
  Map<String, ElevationBandWeather> elevationWeather;

  Resort({
    required this.id,
    required this.name,
    required this.location,
    required this.country,
    required this.range,
    required this.lat,
    required this.lon,
    required this.elevationMin,
    required this.elevationMax,
    required this.elevationMid,
    required this.logo,
    required this.officialWebcamUrl,
    required this.status,
    this.reportDateLabel,
    this.seasonOpenIso,
    this.seasonCloseIso,
    this.hasSavedStatus = false,
    this.hasLiveSnowReport = false,
    this.hasLiveWeather = false,
    this.hasRealBreakdown = false,
    this.hasRealSnowDepthMin = false,
    this.hasRealHistory30d = false,
    this.detailReportSyncedAt,
    this.livePisteStatus,
    this.livePisteStatusVersion = 0,
    this.kmOpenAvailable = true,
    this.kmOpenEstimated = false,
    this.kmOpenFromLivePistes = false,
    this.kmOpenCalcPistesOpen = -1,
    this.elevationWeatherLoading = false,
    this.elevationWeatherFailed = false,
    this.elevationWeatherFetchedAt,
    this.avalancheLevel,
    this.avalancheText,
    required this.isSnowingNow,
    required this.currentSnowRateCmH,
    required this.snowDepthMin,
    required this.snowDepthMax,
    required this.snowQuality,
    required this.kmTotal,
    required this.kmOpen,
    required this.pistesTotal,
    required this.pistesOpen,
    required this.pistesBreakdown,
    required this.liftsOpen,
    required this.liftsTotal,
    required this.temp,
    required this.lastSnowfall,
    required this.forecast,
    required this.webcams,
    required this.roads,
    required this.map3d,
    required this.history30d,
    Map<String, ElevationBandWeather>? elevationWeather,
  }) : elevationWeather = elevationWeather ?? {};

  bool get hasLiveElevationWeather =>
      elevationWeather.length == 3 &&
      elevationWeather.values.any((b) => b.isLive && b.hourly.isNotEmpty);

  bool get hasRealPisteLiftStatus =>
      livePisteStatus != null &&
      (livePisteStatus!.hasPistes || livePisteStatus!.hasLifts);


  bool get isOpenStatus {
    final s = status.toLowerCase();
    return s != 'cerrada' && s != 'closed';
  }

  /// Parsea la fecha del parte de Infonieve ("Hoy", "22/12/2026", "22 dic", "22 de diciembre", etc.).
  static DateTime? parseReportDate(String? raw) {
    if (raw == null) return null;
    final cleaned = raw.trim().toLowerCase();
    if (cleaned.isEmpty) return null;

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (cleaned.contains('hoy')) return today;
    if (cleaned.contains('ayer')) return today.subtract(const Duration(days: 1));

    final isoM = RegExp(r'(\d{4})-(\d{1,2})-(\d{1,2})').firstMatch(cleaned);
    if (isoM != null) {
      return DateTime(
        int.parse(isoM.group(1)!),
        int.parse(isoM.group(2)!),
        int.parse(isoM.group(3)!),
      );
    }

    final dmyM = RegExp(r'(\d{1,2})[/\-](\d{1,2})(?:[/\-](\d{2,4}))?').firstMatch(cleaned);
    if (dmyM != null) {
      final d = int.parse(dmyM.group(1)!);
      final mo = int.parse(dmyM.group(2)!);
      final rawY = dmyM.group(3);
      int y = now.year;
      if (rawY != null) {
        y = int.parse(rawY);
        if (y < 100) y += 2000;
      } else if (mo == 12 && now.month == 1) {
        y = now.year - 1;
      }
      return DateTime(y, mo, d);
    }

    const months = {
      'ene': 1, 'enero': 1,
      'feb': 2, 'febrero': 2,
      'mar': 3, 'marzo': 3,
      'abr': 4, 'abril': 4,
      'may': 5, 'mayo': 5,
      'jun': 6, 'junio': 6,
      'jul': 7, 'julio': 7,
      'ago': 8, 'agosto': 8,
      'sep': 9, 'sept': 9, 'septiembre': 9,
      'oct': 10, 'octubre': 10,
      'nov': 11, 'noviembre': 11,
      'dic': 12, 'diciembre': 12,
    };
    final wordM = RegExp(
      r'(\d{1,2})\s*(?:de\s+)?([a-záéíóú]+)(?:\s*(?:de\s+)?(\d{2,4}))?',
    ).firstMatch(cleaned);
    if (wordM != null) {
      final d = int.parse(wordM.group(1)!);
      final mo = months[wordM.group(2)!];
      if (mo != null) {
        int y = now.year;
        final rawY = wordM.group(3);
        if (rawY != null) {
          y = int.parse(rawY);
          if (y < 100) y += 2000;
        } else if (mo == 12 && now.month == 1) {
          y = now.year - 1;
        }
        return DateTime(y, mo, d);
      }
    }
    return null;
  }

  /// True si la estación está cerrada fuera de sus fechas oficiales de temporada.
  bool get isOffSeason {
    if (isOpenStatus) return false;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    if (seasonCloseIso != null && seasonCloseIso!.length >= 10) {
      final closeDt = DateTime.tryParse(seasonCloseIso!.substring(0, 10));
      if (closeDt != null && today.isAfter(closeDt)) return true;
    }
    if (seasonOpenIso != null && seasonOpenIso!.length >= 10) {
      final openDt = DateTime.tryParse(seasonOpenIso!.substring(0, 10));
      if (openDt != null && today.isBefore(openDt)) return true;
    }
    // Red de seguridad fuera de temporada (mayo–octubre) si Infonieve marca "sin determinar"
    if (seasonOpenIso == null && seasonCloseIso == null) {
      return today.month >= 5 && today.month <= 10;
    }
    return false;
  }

  /// True cuando el parte oficial de Infonieve corresponde ya al día de hoy.
  bool get isStatusConfirmedToday {
    final dt = parseReportDate(reportDateLabel);
    if (dt == null) return false;
    final now = DateTime.now();
    return dt.year == now.year && dt.month == now.month && dt.day == now.day;
  }

  /// True a partir de las 00:00 si todavía se muestra el estado del día anterior
  /// sin confirmar hoy (salvo que esté cerrada por fuera de temporada).
  bool get isStatusUnconfirmed {
    if (!hasLiveSnowReport && !hasSavedStatus) return false;
    if (isStatusConfirmedToday) return false;
    if (isOffSeason) return false;
    return true;
  }

  String get statusBadgeLabel {
    final base = isOpenStatus ? 'ABIERTA' : 'CERRADA';
    return isStatusUnconfirmed ? '$base (sin confirmar)' : base;
  }

  /// Garantiza coherencia estricta entre estado abierta/cerrada, pistas abiertas/totales,
  /// desglose por colores (Verdes+Azules+Rojas+Negras), remontes, km, espesor, temperatura
  /// y el punto de hoy del histórico de 30 días.
  void normalizeConsistency() {
    if (pistesTotal < 0) pistesTotal = 0;
    if (liftsTotal < 0) liftsTotal = 0;
    if (kmTotal < 0) kmTotal = 0.0;
    if (snowDepthMax < 0) snowDepthMax = 0;

    if (!isOpenStatus) {
      pistesOpen = 0;
      liftsOpen = 0;
      kmOpen = 0.0;
      kmOpenAvailable = true;
      kmOpenEstimated = false;
    } else {
      if (pistesTotal > 0) {
        pistesOpen = pistesOpen.clamp(0, pistesTotal);
      } else if (pistesOpen < 0) {
        pistesOpen = 0;
      }
      if (liftsTotal > 0) {
        liftsOpen = liftsOpen.clamp(0, liftsTotal);
      } else {
        liftsOpen = 0;
      }
      if (kmTotal > 0) {
        kmOpen = kmOpen.clamp(0.0, kmTotal);
      } else if (kmOpen < 0) {
        kmOpen = 0.0;
      }
    }

    snowDepthMin = snowDepthMin.clamp(0, snowDepthMax);
    if (temp.min > temp.current) temp.min = temp.current;
    if (temp.max < temp.current) temp.max = temp.current;

    // Reconcilia totales y abiertas del desglose por colores con pistesOpen / pistesTotal
    final pb = pistesBreakdown;
    final totals = [
      math.max(0, pb.green[1]),
      math.max(0, pb.blue[1]),
      math.max(0, pb.red[1]),
      math.max(0, pb.black[1]),
    ];
    final opens = [
      math.max(0, pb.green[0]),
      math.max(0, pb.blue[0]),
      math.max(0, pb.red[0]),
      math.max(0, pb.black[0]),
    ];

    int sumTot = totals.fold(0, (a, b) => a + b);
    if (pistesTotal > 0 && sumTot > 0 && sumTot != pistesTotal) {
      final scaled = List<int>.generate(
        4,
        (i) => ((totals[i] * pistesTotal) / sumTot).round(),
      );
      int diff = pistesTotal - scaled.fold(0, (a, b) => a + b);
      int guard = 0;
      while (diff != 0 && guard < 200) {
        guard++;
        if (diff > 0) {
          // Suma al color con mayor peso original
          int best = 0;
          for (int i = 1; i < 4; i++) {
            if (totals[i] > totals[best]) best = i;
          }
          scaled[best]++;
          diff--;
        } else {
          int best = -1;
          for (int i = 3; i >= 0; i--) {
            if (scaled[i] > 0 && (best == -1 || scaled[i] > scaled[best])) {
              best = i;
            }
          }
          if (best == -1) break;
          scaled[best]--;
          diff++;
        }
      }
      for (int i = 0; i < 4; i++) {
        totals[i] = scaled[i];
      }
      sumTot = pistesTotal;
    }

    if (pistesOpen <= 0 || !isOpenStatus) {
      for (int i = 0; i < 4; i++) {
        opens[i] = 0;
      }
    } else if (sumTot > 0) {
      for (int i = 0; i < 4; i++) {
        opens[i] = opens[i].clamp(0, totals[i]);
      }
      final targetOpen = pistesOpen.clamp(0, sumTot);
      int curOpen = opens.fold(0, (a, b) => a + b);
      int guard = 0;
      while (curOpen != targetOpen && guard < 300) {
        guard++;
        if (curOpen < targetOpen) {
          bool added = false;
          for (int i = 0; i < 4 && curOpen < targetOpen; i++) {
            if (opens[i] < totals[i]) {
              opens[i]++;
              curOpen++;
              added = true;
            }
          }
          if (!added) break;
        } else {
          bool removed = false;
          for (int i = 3; i >= 0 && curOpen > targetOpen; i--) {
            if (opens[i] > 0) {
              opens[i]--;
              curOpen--;
              removed = true;
            }
          }
          if (!removed) break;
        }
      }
    }

    pistesBreakdown = PistesBreakdown(
      green: [opens[0], totals[0]],
      blue: [opens[1], totals[1]],
      red: [opens[2], totals[2]],
      black: [opens[3], totals[3]],
    );

    // Mantiene el punto "Hoy" (daysAgo == 0) del histórico de 30 días coherente con las tarjetas
    if (history30d.isNotEmpty && history30d.last.daysAgo == 0) {
      final last = history30d.last;
      final nextKm = kmOpenAvailable ? kmOpen : last.kmOpen;
      if (last.snowDepthCm != snowDepthMax ||
          last.pistesOpen != pistesOpen ||
          (kmOpenAvailable && (last.kmOpen - nextKm).abs() > 0.05)) {
        history30d = [
          ...history30d.sublist(0, history30d.length - 1),
          HistoryPoint(
            daysAgo: 0,
            snowDepthCm: snowDepthMax,
            kmOpen: nextKm,
            pistesOpen: pistesOpen,
            snowfallCm: last.snowfallCm,
            isEstimated: last.isEstimated,
            kmEstimated: kmOpenAvailable ? kmOpenEstimated : last.kmEstimated,
          ),
        ];
      }
    }
  }

  /// Instantánea ligera de los datos dinámicos recibidos en vivo (excluye metadatos estáticos).
  Map<String, dynamic> toCachedSnapshot() => {
        'status': status,
        if (reportDateLabel != null) 'reportDateLabel': reportDateLabel,
        'isSnowingNow': isSnowingNow,
        'currentSnowRateCmH': currentSnowRateCmH,
        'snowDepthMin': snowDepthMin,
        'snowDepthMax': snowDepthMax,
        'snowQuality': snowQuality,
        'kmTotal': kmTotal,
        'kmOpen': kmOpen,
        'kmOpenAvailable': kmOpenAvailable,
        'kmOpenEstimated': kmOpenEstimated,
        'kmOpenFromLivePistes': kmOpenFromLivePistes,
        'kmOpenCalcPistesOpen': kmOpenCalcPistesOpen,
        'hasRealBreakdown': hasRealBreakdown,
        'hasRealSnowDepthMin': hasRealSnowDepthMin,
        'pistesTotal': pistesTotal,
        'pistesOpen': pistesOpen,
        'pistesBreakdown': {
          'green': pistesBreakdown.green,
          'blue': pistesBreakdown.blue,
          'red': pistesBreakdown.red,
          'black': pistesBreakdown.black,
        },
        'liftsOpen': liftsOpen,
        'liftsTotal': liftsTotal,
        if (avalancheLevel != null) 'avalancheLevel': avalancheLevel,
        if (avalancheText != null) 'avalancheText': avalancheText,
        'temp': {
          'current': temp.current,
          'min': temp.min,
          'max': temp.max,
          'feelsLike': temp.feelsLike,
          'windKmh': temp.windKmh,
          'snowline': temp.snowline,
        },
        'forecast': forecast
            .map((f) => {
                  'offsetDays': f.offsetDays,
                  if (f.dateIso != null) 'dateIso': f.dateIso,
                  'snowCm': f.snowCm,
                  'probSnow': f.probSnow,
                  'tempMin': f.tempMin,
                  'tempMax': f.tempMax,
                  'condition': f.condition,
                  'snowline': f.snowline,
                })
            .toList(),
        'roads': roads
            .map((r) => {
                  'code': r.code,
                  'status': r.status,
                  'dgtLevel': r.dgtLevel,
                  'note': r.note,
                  'source': r.source,
                  'isLiveOfficial': r.isLiveOfficial,
                })
            .toList(),
      };

  /// Aplica los últimos datos reales guardados antes de que termine la sincronización inicial.
  void applyCachedSnapshot(Map<String, dynamic> j) {
    final savedStatus = j['status'] as String?;
    if (savedStatus != null && savedStatus.isNotEmpty) {
      status = savedStatus;
      hasSavedStatus = true;
    }
    if (j['reportDateLabel'] is String) {
      reportDateLabel = j['reportDateLabel'] as String;
    }
    if (j['isSnowingNow'] is bool) isSnowingNow = j['isSnowingNow'] as bool;
    if (j['currentSnowRateCmH'] is num) {
      currentSnowRateCmH = (j['currentSnowRateCmH'] as num).toDouble();
    }
    if (j['snowDepthMin'] is num) snowDepthMin = (j['snowDepthMin'] as num).round();
    if (j['snowDepthMax'] is num) snowDepthMax = (j['snowDepthMax'] as num).round();
    if (j['snowQuality'] is String && (j['snowQuality'] as String).isNotEmpty) {
      snowQuality = j['snowQuality'] as String;
    }
    if (j['kmTotal'] is num) kmTotal = (j['kmTotal'] as num).toDouble();
    if (j['kmOpen'] is num) kmOpen = (j['kmOpen'] as num).toDouble();
    if (j['kmOpenAvailable'] is bool) kmOpenAvailable = j['kmOpenAvailable'] as bool;
    if (j['kmOpenEstimated'] is bool) kmOpenEstimated = j['kmOpenEstimated'] as bool;
    if (j['kmOpenFromLivePistes'] is bool) {
      kmOpenFromLivePistes = j['kmOpenFromLivePistes'] as bool;
    }
    if (j['kmOpenCalcPistesOpen'] is num) {
      kmOpenCalcPistesOpen = (j['kmOpenCalcPistesOpen'] as num).round();
    }
    if (j['hasRealBreakdown'] is bool) hasRealBreakdown = j['hasRealBreakdown'] as bool;
    if (j['hasRealSnowDepthMin'] is bool) hasRealSnowDepthMin = j['hasRealSnowDepthMin'] as bool;
    if (j['pistesTotal'] is num) pistesTotal = (j['pistesTotal'] as num).round();
    if (j['pistesOpen'] is num) pistesOpen = (j['pistesOpen'] as num).round();
    if (j['liftsOpen'] is num) liftsOpen = (j['liftsOpen'] as num).round();
    if (j['liftsTotal'] is num) liftsTotal = (j['liftsTotal'] as num).round();
    if (j['avalancheLevel'] is num) avalancheLevel = (j['avalancheLevel'] as num).round();
    if (j['avalancheText'] is String) avalancheText = j['avalancheText'] as String;

    final pbRaw = j['pistesBreakdown'];
    if (pbRaw is Map<String, dynamic>) {
      List<int> pair(dynamic raw, List<int> fallback) {
        if (raw is List && raw.length >= 2) {
          return [(raw[0] as num).round(), (raw[1] as num).round()];
        }
        return fallback;
      }

      pistesBreakdown = PistesBreakdown(
        green: pair(pbRaw['green'], pistesBreakdown.green),
        blue: pair(pbRaw['blue'], pistesBreakdown.blue),
        red: pair(pbRaw['red'], pistesBreakdown.red),
        black: pair(pbRaw['black'], pistesBreakdown.black),
      );
    }

    final tRaw = j['temp'];
    if (tRaw is Map<String, dynamic>) {
      if (tRaw['current'] is num) temp.current = (tRaw['current'] as num).round();
      if (tRaw['min'] is num) temp.min = (tRaw['min'] as num).round();
      if (tRaw['max'] is num) temp.max = (tRaw['max'] as num).round();
      if (tRaw['feelsLike'] is num) temp.feelsLike = (tRaw['feelsLike'] as num).round();
      if (tRaw['windKmh'] is num) temp.windKmh = (tRaw['windKmh'] as num).round();
      if (tRaw['snowline'] is num) temp.snowline = (tRaw['snowline'] as num).round();
    }

    final fcRaw = j['forecast'];
    if (fcRaw is List && fcRaw.isNotEmpty) {
      final restored = <ForecastDay>[];
      for (final item in fcRaw) {
        if (item is! Map<String, dynamic>) continue;
        restored.add(ForecastDay(
          offsetDays: (item['offsetDays'] as num?)?.round() ?? restored.length + 1,
          dateIso: item['dateIso'] as String?,
          snowCm: (item['snowCm'] as num?)?.round() ?? 0,
          probSnow: (item['probSnow'] as num?)?.round() ?? 0,
          tempMin: (item['tempMin'] as num?)?.round() ?? 0,
          tempMax: (item['tempMax'] as num?)?.round() ?? 0,
          condition: (item['condition'] as String?) ?? 'cloudy',
          snowline: (item['snowline'] as num?)?.round() ?? 1600,
        ));
      }
      if (restored.isNotEmpty) forecast = restored;
    }

    final roadsRaw = j['roads'];
    if (roadsRaw is List && roadsRaw.isNotEmpty) {
      for (int i = 0; i < roads.length && i < roadsRaw.length; i++) {
        final rItem = roadsRaw[i];
        if (rItem is! Map<String, dynamic>) continue;
        final cachedCode = rItem['code'] as String?;
        if (cachedCode != null && cachedCode != roads[i].code) continue;
        if (rItem['status'] is String) roads[i].status = rItem['status'] as String;
        if (rItem['dgtLevel'] is String) roads[i].dgtLevel = rItem['dgtLevel'] as String;
        if (rItem['note'] is String) roads[i].note = rItem['note'] as String;
        if (rItem['source'] is String) roads[i].source = rItem['source'] as String;
        if (rItem['isLiveOfficial'] is bool) {
          roads[i].isLiveOfficial = rItem['isLiveOfficial'] as bool;
        }
      }
    }
    normalizeConsistency();
  }

  /// Returns live 3-elevation Open-Meteo data for [band] ('base' | 'mid' | 'summit'),
  /// or a physically consistent lapse-rate estimate (-0.65 °C / 100 m) before live detail loads.
  ElevationBandWeather elevationBandOrEstimate(String band) {
    final live = elevationWeather[band];
    if (live != null) return live;

    final int elev;
    final String label;
    final double windFactor;
    final String resolvedBand;
    switch (band) {
      case 'base':
        resolvedBand = 'base';
        elev = elevationMin;
        label = 'Base';
        windFactor = 0.80;
        break;
      case 'summit':
        resolvedBand = 'summit';
        elev = elevationMax;
        label = 'Cima';
        windFactor = 1.30;
        break;
      case 'mid':
      default:
        resolvedBand = 'mid';
        elev = elevationMid;
        label = 'Media';
        windFactor = 1.0;
        break;
    }

    final deltaElevM = elev - elevationMid;
    final tempDelta = (-0.65 * (deltaElevM / 100.0)).round();
    final t = temp.current + tempDelta;
    final wind = (temp.windKmh * windFactor).round().clamp(0, 140);
    final gusts = (wind * 1.45).round().clamp(wind, 180);
    final windChillExtra = wind >= 25 ? -((wind - 15) ~/ 10) : 0;
    final feels = temp.feelsLike + tempDelta + windChillExtra;
    final clouds = isSnowingNow ? 92 : 35;
    final visKm = isSnowingNow ? 1.8 : 14.0;
    final freezingEst = (temp.snowline + 250).clamp(600, 3800);

    return ElevationBandWeather(
      band: resolvedBand,
      label: label,
      elevationM: elev,
      tempC: t,
      feelsLikeC: feels,
      windKmh: wind,
      windGustsKmh: gusts,
      cloudCoverPct: clouds,
      visibilityKm: visKm,
      uvIndex: isSnowingNow ? 1.5 : (resolvedBand == 'summit' ? 4.5 : 3.5),
      snowlineM: temp.snowline,
      freezingLevelM: freezingEst,
      weatherCode: isSnowingNow ? 73 : 2,
      currentSnowfallCmH: isSnowingNow ? currentSnowRateCmH : 0.0,
      isLive: false,
      hourly: const [],
    );
  }

  static const Map<String, String> _infonieveSlugs = {
    'grandvalira': 'grandvalira',
    'ordino-arcalis': 'ordino-arcalis',
    'pal-arinsal': 'pal-arinsal',
    'alto-campoo': 'alto-campoo',
    'cerler': 'cerler',
    'formigal-panticosa': 'formigal-panticosa',
    'javalambre': 'javalambre',
    'valdelinares': 'valdelinares',
    'astun': 'astun',
    'baqueira-beret': 'baqueira-beret',
    'boi-taull': 'boi-taull',
    'candanchu': 'candanchu',
    'espot-esqui': 'espot',
    'fuentes-de-invierno': 'fuentes-de-invierno',
    'la-molina': 'la-molina',
    'la-pinilla': 'la-pinilla',
    'manzaneda': 'manzaneda',
    'masella': 'masella',
    'port-aine': 'port-aine',
    'port-del-comte': 'port-del-comte',
    'puerto-navacerrada': 'puerto-de-navacerrada',
    'san-isidro': 'san-isidro',
    'sierra-bejar': 'sierra-de-bejar',
    'sierra-nevada': 'sierra-nevada',
    'tavascan': 'tavascan',
    'valdesqui': 'valdesqui',
    'valdezcaray': 'valdezcaray',
    'valgrande-pajares': 'valgrande-pajares',
    'vall-de-nuria': 'vall-de-nuria',
    'valle-laciana-leitariegos': 'valle-laciana-leitariegos',
    'vallter-2000': 'vallter',
    'lunada': 'lunada',
    'punto-nieve-santa-ines': 'punto-de-nieve-santa-ines',
    'larra-belagua': 'larra-belagua',
    'llanos-del-hospital': 'llanos-del-hospital',
    'tuixent-la-vansa': 'tuixent-la-vansa',
    'aransa': 'aransa',
    'llessui-lles': 'lles-de-cerdanya',
    'guils-fontanera': 'guils-fontanera',
    'puerto-la-ragua': 'puerto-de-la-ragua',
    'somport-candanchu': 'le-somport',
    'balneario-panticosa': 'balneario-de-panticosa',
    'pineta': 'pineta',
    'navafria': 'puerto-de-navafria',
  };

  static const Set<String> _nordicResortIds = {
    'larra-belagua',
    'llanos-del-hospital',
    'tuixent-la-vansa',
    'aransa',
    'llessui-lles',
    'guils-fontanera',
    'puerto-la-ragua',
    'somport-candanchu',
    'balneario-panticosa',
    'pineta',
    'navafria',
  };

  static const Map<String, String> _fallbackWebcamSlugs = {
    'formigal-panticosa': 'formigal',
    'balneario-panticosa': 'panticosa',
    'somport-candanchu': 'candanchu',
  };

  String get infonieveSlug => _infonieveSlugs[id] ?? id;
  bool get isNordicInfonieve => _nordicResortIds.contains(id);
  String? get fallbackWebcamSlug => _fallbackWebcamSlugs[id];

  String get monogram {
    final cleaned = name
        .replaceAll('Aramón ', '')
        .replaceAll('Puerto de ', '')
        .replaceAll('Espacio Nórdico ', '')
        .replaceAll('Valle Laciana · ', '')
        .replaceAll('Sierra de ', '')
        .replaceAll('·', ' ')
        .replaceAll('-', ' ');
    final words = cleaned.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return 'CT';
    if (words.length == 1) {
      final w = words.first.toUpperCase();
      return w.length >= 2 ? w.substring(0, 2) : w;
    }
    final skip = {'DE', 'DEL', 'LA', 'EL', 'LOS', 'LAS', 'Y'};
    final significant = words.where((w) => !skip.contains(w.toUpperCase())).toList();
    final src = significant.length >= 2 ? significant : words;
    return '${src[0][0]}${src[1][0]}'.toUpperCase();
  }

  int get forecastNext24hCm => forecast.isNotEmpty ? forecast.first.snowCm : 0;

  int get forecastNext48hCm {
    int sum = 0;
    for (int i = 0; i < forecast.length && i < 2; i++) {
      sum += forecast[i].snowCm;
    }
    return sum;
  }

  int get forecastNext3dCm {
    int sum = 0;
    for (int i = 0; i < forecast.length && i < 3; i++) {
      sum += forecast[i].snowCm;
    }
    return sum;
  }

  int get forecastNext7dCm => forecast.fold(0, (a, b) => a + b.snowCm);

  bool get needsChains => roads.any((r) => r.status == 'chains' || r.status == 'closed');
  bool get hasRoadCaution => roads.any((r) => r.status == 'caution');

  String get worstRoadStatus {
    if (roads.any((r) => r.status == 'closed')) return 'closed';
    if (roads.any((r) => r.status == 'chains')) return 'chains';
    if (roads.any((r) => r.status == 'caution')) return 'caution';
    return 'open';
  }

  factory Resort.fromJson(Map<String, dynamic> j) => Resort(
        id: j['id'] as String,
        name: j['name'] as String,
        location: j['location'] as String,
        country: j['country'] as String,
        range: j['range'] as String,
        lat: (j['lat'] as num).toDouble(),
        lon: (j['lon'] as num).toDouble(),
        elevationMin: (j['elevationMin'] as num).toInt(),
        elevationMax: (j['elevationMax'] as num).toInt(),
        elevationMid: (j['elevationMid'] as num).toInt(),
        logo: j['logo'] as String,
        officialWebcamUrl: j['officialWebcamUrl'] as String,
        status: j['status'] as String,
        isSnowingNow: j['isSnowingNow'] as bool,
        currentSnowRateCmH: (j['currentSnowRateCmH'] as num).toDouble(),
        snowDepthMin: (j['snowDepthMin'] as num).toInt(),
        snowDepthMax: (j['snowDepthMax'] as num).toInt(),
        snowQuality: j['snowQuality'] as String,
        kmTotal: (j['kmTotal'] as num).toDouble(),
        kmOpen: (j['kmOpen'] as num).toDouble(),
        pistesTotal: (j['pistesTotal'] as num).toInt(),
        pistesOpen: (j['pistesOpen'] as num).toInt(),
        pistesBreakdown: PistesBreakdown.fromJson(j['pistesBreakdown']),
        liftsOpen: (j['liftsOpen'] as num).toInt(),
        liftsTotal: (j['liftsTotal'] as num).toInt(),
        temp: TempInfo.fromJson(j['temp']),
        lastSnowfall: LastSnowfall.fromJson(j['lastSnowfall']),
        forecast: (j['forecast'] as List).map((e) => ForecastDay.fromJson(e)).toList(),
        webcams: (j['webcams'] as List).map((e) => WebcamInfo.fromJson(e)).toList(),
        roads: (j['roads'] as List).map((e) => RoadAccess.fromJson(e)).toList(),
        map3d: Map3dData.fromJson(j['map3d']),
        history30d: (j['history30d'] as List).map((e) => HistoryPoint.fromJson(e)).toList(),
      );
}

class AlertRecord {
  final String id;
  final String kind;
  final String resortId;
  final String resortName;
  final String title;
  final String body;
  final List<String> metrics;
  final int timestampMs;
  bool read;

  AlertRecord({
    required this.id,
    required this.kind,
    required this.resortId,
    required this.resortName,
    required this.title,
    required this.body,
    required this.metrics,
    required this.timestampMs,
    this.read = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind,
        'resortId': resortId,
        'resortName': resortName,
        'title': title,
        'body': body,
        'metrics': metrics,
        'timestampMs': timestampMs,
        'read': read,
      };

  factory AlertRecord.fromJson(Map<String, dynamic> j) => AlertRecord(
        id: j['id'] as String,
        kind: j['kind'] as String,
        resortId: j['resortId'] as String,
        resortName: j['resortName'] as String,
        title: j['title'] as String,
        body: j['body'] as String,
        metrics: (j['metrics'] as List).map((e) => e.toString()).toList(),
        timestampMs: (j['timestampMs'] as num).toInt(),
        read: j['read'] as bool? ?? false,
      );
}

enum ResortSortKey {
  country,
  snowDepth,
  kmOpen,
  kmTotal,
  forfaitPrice,
  name,
}

enum AppThemePreference {
  dark,
  light,
  system,
}
