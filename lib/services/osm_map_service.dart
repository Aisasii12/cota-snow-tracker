import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import '../models/resort.dart';

class OsmPiste {
  final String id;
  final String name;
  final String difficulty; // green, blue, red, black
  final double lengthKm;
  final List<List<double>> coords; // [[lon, lat], ...]
  bool open;

  OsmPiste({
    required this.id,
    required this.name,
    required this.difficulty,
    required this.lengthKm,
    required this.coords,
    this.open = true,
  });
}

class OsmLift {
  final String id;
  final String name;
  final String type; // gondola, chair, drag, carpet
  final List<List<double>> coords;
  final double lengthKm;
  final String closingTime;
  bool open;

  OsmLift({
    required this.id,
    required this.name,
    required this.type,
    required this.coords,
    this.lengthKm = 0.0,
    this.closingTime = '16:45',
    this.open = true,
  });
}

class OsmPoi {
  final String id;
  final String type; // wc, cafe, rental, school, parking, medical
  final String name;
  final double lon;
  final double lat;

  const OsmPoi({
    required this.id,
    required this.type,
    required this.name,
    required this.lon,
    required this.lat,
  });
}

class OsmResortMapData {
  final List<OsmPiste> pistes;
  final List<OsmLift> lifts;
  final List<OsmPoi> pois;

  const OsmResortMapData({
    required this.pistes,
    required this.lifts,
    required this.pois,
  });
}

/// Loads real OpenStreetMap pistes, lifts, and mountain services (WC, cafeterías,
/// alquiler, escuela, parking, enfermería) bundled in assets/data/osm_resorts.json.gz.
class OsmMapService {
  static Map<String, dynamic>? _rawIndex;

  static Future<void> _ensureLoaded() async {
    if (_rawIndex != null) return;
    try {
      final bd = await rootBundle.load('assets/data/osm_resorts.json.gz');
      final gzBytes = bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
      final jsonBytes = gzip.decode(gzBytes);
      final decoded = jsonDecode(utf8.decode(jsonBytes));
      if (decoded is Map<String, dynamic>) {
        _rawIndex = decoded;
      } else {
        _rawIndex = {};
      }
    } catch (_) {
      _rawIndex = {};
    }
  }

  /// Standard ski-lift closing time for Spanish & Andorran resorts by resort and lift type.
  static String closingTimeForLift(Resort resort, String liftType) {
    // Base closing schedules by resort (main access gondola / chair vs upper drag)
    const lateCloseResorts = {
      'grandvalira',
      'ordino-arcalis',
      'pal-arinsal',
      'formigal-panticosa',
      'cerler',
      'javalambre',
      'valdelinares',
      'la-molina',
      'masella',
      'boi-taull',
      'port-aine',
      'espot-esqui',
      'vallter-2000',
      'vall-de-nuria',
    };
    final isLate = lateCloseResorts.contains(resort.id);
    switch (liftType) {
      case 'gondola':
      case 'cable_car':
        return '17:00';
      case 'chair':
        return isLate ? '16:45' : '16:30';
      case 'drag':
        return '16:30';
      case 'carpet':
        return isLate ? '16:45' : '16:30';
      default:
        return isLate ? '16:45' : '16:30';
    }
  }

  static double _polylineLengthKm(List<List<double>> coords) {
    if (coords.length < 2) return 0.0;
    double totalM = 0.0;
    const earthR = 6371000.0;
    for (int i = 1; i < coords.length; i++) {
      final lon1 = coords[i - 1][0] * math.pi / 180.0;
      final lat1 = coords[i - 1][1] * math.pi / 180.0;
      final lon2 = coords[i][0] * math.pi / 180.0;
      final lat2 = coords[i][1] * math.pi / 180.0;
      final dLat = lat2 - lat1;
      final dLon = lon2 - lon1;
      final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
          math.cos(lat1) * math.cos(lat2) * math.sin(dLon / 2) * math.sin(dLon / 2);
      totalM += earthR * 2.0 * math.atan2(math.sqrt(a), math.sqrt(math.max(0.0, 1.0 - a)));
    }
    return double.parse((totalM / 1000.0).toStringAsFixed(2));
  }

  static Future<OsmResortMapData> loadForResort(Resort resort) async {
    await _ensureLoaded();
    final entry = _rawIndex?[resort.id] as Map<String, dynamic>?;
    final pistes = <OsmPiste>[];
    final lifts = <OsmLift>[];
    final pois = <OsmPoi>[];

    if (entry != null) {
      final rawPistes = entry['pistes'] as List<dynamic>? ?? [];
      for (int i = 0; i < rawPistes.length; i++) {
        final p = rawPistes[i] as Map<String, dynamic>;
        final diff = (p['d'] as String?) ?? 'blue';
        final rawName = (p['n'] as String? ?? '').trim();
        final coords = (p['c'] as List<dynamic>)
            .map((pt) => [(pt[0] as num).toDouble(), (pt[1] as num).toDouble()])
            .toList();
        if (coords.length < 2) continue;
        pistes.add(OsmPiste(
          id: (p['id'] ?? 'p$i').toString(),
          name: rawName.isEmpty ? _defaultPisteName(diff, i + 1) : rawName,
          difficulty: diff,
          lengthKm: (p['l'] as num?)?.toDouble() ?? 0.5,
          coords: coords,
        ));
      }

      final rawLifts = entry['lifts'] as List<dynamic>? ?? [];
      for (int i = 0; i < rawLifts.length; i++) {
        final l = rawLifts[i] as Map<String, dynamic>;
        final coords = (l['c'] as List<dynamic>)
            .map((pt) => [(pt[0] as num).toDouble(), (pt[1] as num).toDouble()])
            .toList();
        if (coords.length < 2) continue;
        final type = (l['t'] as String?) ?? 'chair';
        final rawName = (l['n'] as String? ?? '').trim();
        lifts.add(OsmLift(
          id: (l['id'] ?? 'l$i').toString(),
          name: rawName.isEmpty ? 'Remonte #${i + 1}' : rawName,
          type: type,
          coords: coords,
          lengthKm: _polylineLengthKm(coords),
          closingTime: closingTimeForLift(resort, type),
        ));
      }

      final rawPois = entry['pois'] as List<dynamic>? ?? [];
      for (int i = 0; i < rawPois.length; i++) {
        final po = rawPois[i] as Map<String, dynamic>;
        pois.add(OsmPoi(
          id: 'poi-$i',
          type: (po['t'] as String?) ?? 'cafe',
          name: (po['n'] as String? ?? 'Servicio').trim(),
          lon: (po['x'] as num).toDouble(),
          lat: (po['y'] as num).toDouble(),
        ));
      }
    }

    // Sync open/closed status of pistes and lifts against the resort's live snow report
    _syncPistesOpenStatus(pistes, resort);
    _syncLiftsOpenStatus(lifts, resort);

    return OsmResortMapData(pistes: pistes, lifts: lifts, pois: pois);
  }

  /// Estimates open skiable km by summing lengths of open OSM pistes when official km
  /// are unavailable. Returns `null` if OSM lacks tracks or the sum fails sanity checks
  /// (so the UI can display "—" instead of a nonsensical figure).
  static Future<double?> estimateOpenKmFromPistes(Resort resort) async {
    if (resort.status.toLowerCase() == 'cerrada' || resort.pistesOpen <= 0) {
      return 0.0;
    }
    final data = await loadForResort(resort);
    if (data.pistes.isEmpty) return null;

    double openSumKm = 0.0;
    double totalOsmKm = 0.0;
    int openCount = 0;
    for (final p in data.pistes) {
      totalOsmKm += p.lengthKm;
      if (p.open) {
        openSumKm += p.lengthKm;
        openCount++;
      }
    }
    if (openCount == 0 || openSumKm < 0.3) return null;

    if (resort.kmTotal > 0) {
      // Reject if OSM coverage is severely incomplete (<38%) or heavily duplicated (>165%)
      if (totalOsmKm < resort.kmTotal * 0.38 || totalOsmKm > resort.kmTotal * 1.65) {
        return null;
      }
      // Reject if summed open pistes exceed the entire resort's skiable km
      if (openSumKm > resort.kmTotal * 1.08) {
        return null;
      }
    }

    // Average km per open piste must be physically plausible
    final avgPerPiste = openSumKm / resort.pistesOpen;
    final maxAvg = resort.liftsTotal == 0 ? 12.0 : 5.5;
    if (avgPerPiste < 0.15 || avgPerPiste > maxAvg) {
      return null;
    }

    final capped = resort.kmTotal > 0 ? math.min(openSumKm, resort.kmTotal) : openSumKm;
    return double.parse(capped.toStringAsFixed(1));
  }

  static String _defaultPisteName(String diff, int idx) {
    switch (diff) {
      case 'green':
        return 'Pista Verde #$idx';
      case 'blue':
        return 'Pista Azul #$idx';
      case 'red':
        return 'Pista Roja #$idx';
      default:
        return 'Pista Negra #$idx';
    }
  }

  static void _syncPistesOpenStatus(List<OsmPiste> pistes, Resort resort) {
    final isClosed = resort.status.toLowerCase() == 'cerrada' || resort.pistesOpen <= 0;
    if (isClosed) {
      for (final p in pistes) {
        p.open = false;
      }
      return;
    }

    final pb = resort.pistesBreakdown;
    final ratioByDiff = <String, double>{
      'green': pb.green[1] > 0 ? (pb.green[0] / pb.green[1]).clamp(0.0, 1.0) : 0.5,
      'blue': pb.blue[1] > 0 ? (pb.blue[0] / pb.blue[1]).clamp(0.0, 1.0) : 0.5,
      'red': pb.red[1] > 0 ? (pb.red[0] / pb.red[1]).clamp(0.0, 1.0) : 0.3,
      'black': pb.black[1] > 0 ? (pb.black[0] / pb.black[1]).clamp(0.0, 1.0) : 0.2,
    };

    for (final diff in ['green', 'blue', 'red', 'black']) {
      final group = pistes.where((p) => p.difficulty == diff).toList();
      if (group.isEmpty) continue;
      // Prefer pistes closer to the resort core/base to be open first
      group.sort((a, b) {
        final da = _dist2(a.coords.first[1], a.coords.first[0], resort.lat, resort.lon);
        final db = _dist2(b.coords.first[1], b.coords.first[0], resort.lat, resort.lon);
        return da.compareTo(db);
      });
      final ratio = ratioByDiff[diff] ?? 0.4;
      final openTarget = (group.length * ratio).round().clamp(0, group.length);
      for (int i = 0; i < group.length; i++) {
        group[i].open = i < openTarget;
      }
    }
  }

  static void _syncLiftsOpenStatus(List<OsmLift> lifts, Resort resort) {
    final isClosed = resort.status.toLowerCase() == 'cerrada' || resort.liftsOpen <= 0;
    if (isClosed) {
      for (final l in lifts) {
        l.open = false;
      }
      return;
    }
    if (lifts.isEmpty) return;
    final ratio = resort.liftsTotal > 0
        ? (resort.liftsOpen / resort.liftsTotal).clamp(0.0, 1.0)
        : 1.0;
    final sorted = List<OsmLift>.from(lifts)
      ..sort((a, b) {
        // Prioritize main access gondolas and lifts closest to resort base
        final pa = a.type == 'gondola' ? -0.0002 : 0.0;
        final pb = b.type == 'gondola' ? -0.0002 : 0.0;
        final da = _dist2(a.coords.first[1], a.coords.first[0], resort.lat, resort.lon) + pa;
        final db = _dist2(b.coords.first[1], b.coords.first[0], resort.lat, resort.lon) + pb;
        return da.compareTo(db);
      });
    final openTarget = (sorted.length * ratio).round().clamp(0, sorted.length);
    for (int i = 0; i < sorted.length; i++) {
      sorted[i].open = i < openTarget;
    }
  }

  static double _dist2(double lat1, double lon1, double lat2, double lon2) {
    final d1 = lat1 - lat2;
    final d2 = lon1 - lon2;
    return d1 * d1 + d2 * d2;
  }
}
