import 'dart:convert';
import 'dart:io';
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

  const OsmLift({
    required this.id,
    required this.name,
    required this.type,
    required this.coords,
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
        lifts.add(OsmLift(
          id: (l['id'] ?? 'l$i').toString(),
          name: (l['n'] as String? ?? 'Remonte').trim(),
          type: (l['t'] as String?) ?? 'chair',
          coords: coords,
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

    // Sync open/closed status of pistes strictly against the resort's live per-color breakdown
    // so the map open ratio matches the official snow report for Verdes, Azules, Rojas, Negras.
    _syncPistesOpenStatus(pistes, resort);

    return OsmResortMapData(pistes: pistes, lifts: lifts, pois: pois);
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

  static double _dist2(double lat1, double lon1, double lat2, double lon2) {
    final d1 = lat1 - lat2;
    final d2 = lon1 - lon2;
    return d1 * d1 + d2 * d2;
  }
}
