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
  });

  factory LastSnowfall.fromJson(Map<String, dynamic> j) => LastSnowfall(
        daysAgo: (j['daysAgo'] as num).toInt(),
        peakHour: (j['peakHour'] as num).toInt(),
        durationHours: (j['durationHours'] as num).toInt(),
        newSnowCm: (j['newSnowCm'] as num).toInt(),
        depthBeforeCm: (j['depthBeforeCm'] as num).toInt(),
        depthAfterCm: (j['depthAfterCm'] as num).toInt(),
        pistesBefore: (j['pistesBefore'] as num).toInt(),
        pistesAfter: (j['pistesAfter'] as num).toInt(),
        pistesGained: (j['pistesGained'] as num).toInt(),
        kmBefore: (j['kmBefore'] as num).toDouble(),
        kmAfter: (j['kmAfter'] as num).toDouble(),
        kmGained: (j['kmGained'] as num).toDouble(),
        resultingQuality: j['resultingQuality'] as String,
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

class RoadAccess {
  final String code;
  final String name;
  final int elevation;
  String status;
  String dgtLevel;
  String note;

  RoadAccess({
    required this.code,
    required this.name,
    required this.elevation,
    required this.status,
    required this.dgtLevel,
    required this.note,
  });

  factory RoadAccess.fromJson(Map<String, dynamic> j) => RoadAccess(
        code: j['code'] as String,
        name: j['name'] as String,
        elevation: (j['elevation'] as num).toInt(),
        status: j['status'] as String,
        dgtLevel: j['dgtLevel'] as String,
        note: j['note'] as String,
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
  final int snowDepthCm;
  final double kmOpen;
  final int pistesOpen;
  final int snowfallCm;

  HistoryPoint({
    required this.daysAgo,
    required this.snowDepthCm,
    required this.kmOpen,
    required this.pistesOpen,
    required this.snowfallCm,
  });

  factory HistoryPoint.fromJson(Map<String, dynamic> j) => HistoryPoint(
        daysAgo: (j['daysAgo'] as num).toInt(),
        snowDepthCm: (j['snowDepthCm'] as num).toInt(),
        kmOpen: (j['kmOpen'] as num).toDouble(),
        pistesOpen: (j['pistesOpen'] as num).toInt(),
        snowfallCm: (j['snowfallCm'] as num).toInt(),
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
  final String status;

  bool isSnowingNow;
  double currentSnowRateCmH;
  int snowDepthMin;
  int snowDepthMax;
  int snowDensity;
  String snowQuality;
  final double kmTotal;
  double kmOpen;
  final int pistesTotal;
  int pistesOpen;
  final PistesBreakdown pistesBreakdown;
  final int liftsOpen;
  final int liftsTotal;
  TempInfo temp;
  LastSnowfall lastSnowfall;
  List<ForecastDay> forecast;
  final List<WebcamInfo> webcams;
  final List<RoadAccess> roads;
  final Map3dData map3d;
  final List<HistoryPoint> history30d;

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
    required this.isSnowingNow,
    required this.currentSnowRateCmH,
    required this.snowDepthMin,
    required this.snowDepthMax,
    required this.snowDensity,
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
  });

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
        snowDensity: (j['snowDensity'] as num).toInt(),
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
  snowDensity,
  snowDepth,
  kmOpen,
  kmTotal,
  name,
}

enum AppThemePreference {
  dark,
  light,
  system,
}
