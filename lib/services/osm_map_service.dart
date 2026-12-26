import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import '../models/resort.dart';
import 'live_piste_status_service.dart';

class _PisteOverride {
  final String? name;
  final String? difficulty;
  final bool isConnector;

  const _PisteOverride({
    this.name,
    this.difficulty,
    this.isConnector = false,
  });
}

class _RawPistePart {
  final String id;
  final String name;
  final String difficulty;
  final double lengthKm;
  final List<List<double>> coords;

  const _RawPistePart({
    required this.id,
    required this.name,
    required this.difficulty,
    required this.lengthKm,
    required this.coords,
  });
}

class OsmPiste {
  final String id;
  final String name;
  final String difficulty; // green, blue, red, black
  final double lengthKm;
  final List<List<double>> coords; // [[lon, lat], ...]
  final List<List<List<double>>> segments; // [[[lon, lat], ...], ...]
  final bool isConnector;
  bool open;

  OsmPiste({
    required this.id,
    required this.name,
    required this.difficulty,
    required this.lengthKm,
    required this.coords,
    List<List<List<double>>>? segments,
    this.isConnector = false,
    this.open = true,
  }) : segments = (segments != null && segments.isNotEmpty)
            ? segments
            : (coords.isNotEmpty ? [coords] : const []);
}

class OsmLift {
  final String id;
  final String name;
  final String type; // gondola, chair, drag, carpet
  final List<List<double>> coords;
  final double lengthKm;
  String closingTime;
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

/// Perímetro geográfico real del mapa 3D de una estación (calculado a partir de
/// sus pistas, remontes y servicios OSM con un margen ajustado para el pie de pistas).
class ResortMapBounds {
  final String resortId;
  final String resortName;
  final double minLat;
  final double maxLat;
  final double minLon;
  final double maxLon;
  final double centerLat;
  final double centerLon;

  const ResortMapBounds({
    required this.resortId,
    required this.resortName,
    required this.minLat,
    required this.maxLat,
    required this.minLon,
    required this.maxLon,
    required this.centerLat,
    required this.centerLon,
  });

  /// True si `(lat, lon)` cae dentro del perímetro del mapa 3D (más [extraMarginKm] opcional).
  bool contains(double lat, double lon, {double extraMarginKm = 0.0}) {
    if (extraMarginKm <= 0.0) {
      return lat >= minLat && lat <= maxLat && lon >= minLon && lon <= maxLon;
    }
    return distanceToPerimeterKm(lat, lon) <= extraMarginKm;
  }

  /// Distancia en km desde `(lat, lon)` al borde más cercano del mapa 3D (`0.0` si está dentro).
  double distanceToPerimeterKm(double lat, double lon) {
    final cLat = lat.clamp(minLat, maxLat).toDouble();
    final cLon = lon.clamp(minLon, maxLon).toDouble();
    if (cLat == lat && cLon == lon) return 0.0;
    const r = 6371.0;
    final dLat = (cLat - lat) * math.pi / 180.0;
    final dLon = (cLon - lon) * math.pi / 180.0;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat * math.pi / 180.0) *
            math.cos(cLat * math.pi / 180.0) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    return r * 2.0 * math.atan2(math.sqrt(a), math.sqrt(math.max(0.0, 1.0 - a)));
  }

  Map<String, dynamic> toJson() => {
        'id': resortId,
        'name': resortName,
        'minLat': minLat,
        'maxLat': maxLat,
        'minLon': minLon,
        'maxLon': maxLon,
        'cLat': centerLat,
        'cLon': centerLon,
      };
}

/// Loads real OpenStreetMap pistes, lifts, and mountain services (WC, cafeterías,
/// alquiler, escuela, parking, enfermería) bundled in assets/data/osm_resorts.json.gz.
class OsmMapService {
  static Map<String, dynamic>? _rawIndex;
  static Map<String, ResortMapBounds>? _boundsCache;

  /// Correcciones oficiales por (resortId -> { osmId: _PisteOverride })
  /// para pistas sin etiquetar, variantes, colores o enlaces en OpenStreetMap.
  static const Map<String, Map<String, _PisteOverride>> _pisteOverrides = {
    'alto-campoo': {
      '259337100': _PisteOverride(name: 'El Chivo', difficulty: 'blue'),
      '259337104': _PisteOverride(name: 'El Chivo', difficulty: 'blue'),
      '259337120': _PisteOverride(name: 'Variante de El Castro I'),
      '816800320': _PisteOverride(name: 'Las Hoyas (Itinerario)'),
      '816800324': _PisteOverride(name: 'Enlace rojo', isConnector: true),
    },
    'astun': {
      '166430949': _PisteOverride(name: 'Pista Salida'),
      '232780007': _PisteOverride(name: 'Balsas'),
      '259144821': _PisteOverride(name: 'Toboganes'),
      '259144827': _PisteOverride(name: 'Pista Salida'),
      '259200412': _PisteOverride(name: 'Balsas'),
      '259200413': _PisteOverride(name: 'Enlace Anayet'),
      '319983245': _PisteOverride(name: 'Pista Salida'),
    },
    'baqueira-beret': {
      '333799719': _PisteOverride(name: 'Ta Baqueira 1'),
    },
    'boi-taull': {
      '423216633': _PisteOverride(name: 'Vista Aneto', difficulty: 'black'),
    },
    'fuentes-de-invierno': {
      '329460114': _PisteOverride(name: 'Fuera de pistas'),
    },
    'grandvalira': {
      '271448758': _PisteOverride(name: 'Diagonal'),
      '721756957': _PisteOverride(name: 'Enlace verde', isConnector: true),
      '758768532': _PisteOverride(name: 'Pista Escola'),
    },
    'la-molina': {
      '312299774': _PisteOverride(name: 'Volta Muntanya Sagrada'),
    },
    'larra-belagua': {
      '52127998': _PisteOverride(name: 'Iniciación'),
    },
    'masella': {
      '312406765': _PisteOverride(name: 'Debutants'),
    },
    'pal-arinsal': {
      '269224751': _PisteOverride(name: 'Port Vell', difficulty: 'blue'),
    },
    'port-aine': {
      '296776821': _PisteOverride(name: "El Tub de l'Olla"),
      '296776823': _PisteOverride(name: 'Baixant de Port-Ainé'),
      '296776832': _PisteOverride(name: 'Prat dels Clots'),
      '296776837': _PisteOverride(name: 'Enlace azul', isConnector: true),
      '296776838': _PisteOverride(name: "Planells de l'Olla"),
      '296776841': _PisteOverride(name: 'Passeig Port Ainé'),
      '296776843': _PisteOverride(name: 'Passeig Port Ainé'),
      '422489229': _PisteOverride(name: 'Estadi'),
    },
    'puerto-navacerrada': {
      '254524817': _PisteOverride(name: 'Iniciación 1'),
      '1458528028': _PisteOverride(name: 'Iniciación 2', difficulty: 'blue'),
      '103406446': _PisteOverride(name: 'Escaparate'),
      '29350021': _PisteOverride(name: 'Escaparate'),
      '29350030': _PisteOverride(name: 'Telégrafo'),
      '103430498': _PisteOverride(name: 'Telégrafo'),
      '103430501': _PisteOverride(name: 'Guarramillas II'),
      '103442139': _PisteOverride(name: 'Guarramillas II'),
      '103430492': _PisteOverride(name: 'Guarramillas II'),
      '103406442': _PisteOverride(name: 'Bosque'),
      '103442157': _PisteOverride(name: 'Guarramillas I'),
      '103442118': _PisteOverride(name: 'Pala Montañeros'),
    },
    'sierra-bejar': {
      '300567260': _PisteOverride(name: 'Valdesancho'),
    },
    'sierra-nevada': {
      '1122956099': _PisteOverride(name: 'Principiantes 1'),
    },
    'tavascan': {
      '375788949': _PisteOverride(name: 'Mascarida', difficulty: 'red'),
    },
    'valdezcaray': {
      '200681600': _PisteOverride(name: 'Salegares 1'),
      '200681604': _PisteOverride(name: 'Salegares'),
      '200681605': _PisteOverride(name: 'Salegares 2'),
    },
    'valgrande-pajares': {
      '86441306': _PisteOverride(name: 'Muro'),
    },
    'valle-laciana-leitariegos': {
      '53772917': _PisteOverride(name: 'Autovía de Arbas'),
      '53772926': _PisteOverride(name: 'Autovía de Arbas'),
      '54580012': _PisteOverride(name: 'Autovía de Arbas'),
    },
  };

  /// Pistas ajenas a la estación, trazos aislados o itinerarios de travesía a excluir.
  static const Map<String, Set<String>> _ignoredPisteIds = {
    'boi-taull': {'1303918100'}, // Tramo suelto a 1,46 km hacia Vall Fosca
    'fuentes-de-invierno': {'1503527533'}, // Itinerario esquí de montaña a 1,68 km
    'grandvalira': {'1122964916'}, // Martin Bonis (Porté-Puymorens)
  };

  /// Remontes desmantelados, cerrados, duplicados sin nombre o de estaciones vecinas.
  static const Map<String, Set<String>> _ignoredLiftIds = {
    'astun': {
      '1074007005', // Duplicado sin nombre en base
      '1387991144', // Telecabina Astún-Candanchú (externo)
    },
    'boi-taull': {'1554552741'}, // Unfinished Uni-G detachable quad Vall Fosca
    'cerler': {'1503685096'}, // Telecabina Benasque - Cerler
    'la-molina': {'393890764', '393890765'}, // Antiguo Telesilla Turó de la Perdiu (cerrado)
    'masella': {
      '47853184', // TCB Cadí-Moixeró (La Molina)
      '589088066', // Telecabina Cadí-Moixeró (La Molina)
      '589089033', // TSC El Llac (La Molina)
      '259999836', // CT Comabella (La Molina)
      '260000026', // TQ Sant Jordi (La Molina)
    },
    'port-aine': {'179954332'}, // Telecadira Pic de l'Orri (retirado)
    'port-del-comte': {
      '153175074', // Telesquí Prat de l'Orri (Estivella cerrado)
      '153175075', // Telesquí Clot Rodó
      '153175077', // Telecadira l'Estivella
      '153175079', // Telesquí els Carbassers
    },
    'vall-de-nuria': {'206017771', '259979656'}, // Duplicados sin nombre en debutantes
  };

  /// Recorte geográfico (minLat, maxLat, minLon, maxLon) para excluir estaciones
  /// vecinas que se colaron en el bbox de OpenStreetMap.
  static const Map<String, ({double? minLat, double? maxLat, double? minLon, double? maxLon})>
      _resortGeoClip = {
    'fuentes-de-invierno': (
      minLat: 43.0470, // Conserva TS Llomba (43.0496) y excluye Cebolledo / Riopinos (San Isidro <= 43.0447)
      maxLat: null,
      minLon: null,
      maxLon: -5.3870, // Conserva pista Llana'l Fitu (-5.3873) y excluye Salencias / La Raya (San Isidro)
    ),
    'larra-belagua': (
      minLat: null,
      maxLat: null,
      minLon: null,
      maxLon: -0.757, // Excluye la estación francesa vecina (La Pierre Saint-Martin)
    ),
    'masella': (
      minLat: 42.3200, // Conserva La Tosa (Jumbo Tosa / Set Fonts >= 42.3210) y excluye Comabella / Dues Estacions (La Molina)
      maxLat: null,
      minLon: null,
      maxLon: 1.9230, // Conserva Rovellons / l'Excursió y excluye Olímpica / El Llac (La Molina)
    ),
  };

  static bool _isOutsideGeoClip(
    List<List<double>> coords,
    ({double? minLat, double? maxLat, double? minLon, double? maxLon})? clip,
  ) {
    if (clip == null) return false;
    return coords.any((pt) {
      final lon = pt[0];
      final lat = pt[1];
      if (clip.minLat != null && lat < clip.minLat!) return true;
      if (clip.maxLat != null && lat > clip.maxLat!) return true;
      if (clip.minLon != null && lon < clip.minLon!) return true;
      if (clip.maxLon != null && lon > clip.maxLon!) return true;
      return false;
    });
  }

  static bool _isPointOutsideGeoClip(
    double lon,
    double lat,
    ({double? minLat, double? maxLat, double? minLon, double? maxLon})? clip,
  ) {
    if (clip == null) return false;
    if (clip.minLat != null && lat < clip.minLat!) return true;
    if (clip.maxLat != null && lat > clip.maxLat!) return true;
    if (clip.minLon != null && lon < clip.minLon!) return true;
    if (clip.maxLon != null && lon > clip.maxLon!) return true;
    return false;
  }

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

  static Future<void> preload() => _ensureLoaded();

  /// Calcula (y cachea en memoria) el perímetro exacto del mapa 3D de cada estación
  /// usando sus pistas, remontes y POIs reales (coherente con `computeResortBounds` en `map3d.html`).
  static Future<Map<String, ResortMapBounds>> computeAllResortBounds(
    List<Resort> resorts,
  ) async {
    await _ensureLoaded();
    if (_boundsCache != null && _boundsCache!.length >= resorts.length) {
      return _boundsCache!;
    }
    final out = <String, ResortMapBounds>{};
    for (final resort in resorts) {
      out[resort.id] = _boundsForResortSync(resort);
    }
    _boundsCache = out;
    return out;
  }

  /// Devuelve el perímetro 3D de una sola estación (carga el índice OSM si aún no está listo).
  static Future<ResortMapBounds> boundsForResort(Resort resort) async {
    await _ensureLoaded();
    final cached = _boundsCache?[resort.id];
    if (cached != null) return cached;
    final b = _boundsForResortSync(resort);
    (_boundsCache ??= {})[resort.id] = b;
    return b;
  }

  static ResortMapBounds _boundsForResortSync(Resort resort) {
    final entry = _rawIndex?[resort.id] as Map<String, dynamic>?;
    final geoClip = _resortGeoClip[resort.id];
    final ignoredPistes = _ignoredPisteIds[resort.id];
    final ignoredLifts = _ignoredLiftIds[resort.id];

    double minLat = 90.0;
    double maxLat = -90.0;
    double minLon = 180.0;
    double maxLon = -180.0;
    int pts = 0;

    void addPt(double lon, double lat) {
      if (lon < minLon) minLon = lon;
      if (lon > maxLon) maxLon = lon;
      if (lat < minLat) minLat = lat;
      if (lat > maxLat) maxLat = lat;
      pts++;
    }

    if (entry != null) {
      final rawPistes = entry['pistes'] as List<dynamic>? ?? const [];
      for (int i = 0; i < rawPistes.length; i++) {
        final p = rawPistes[i] as Map<String, dynamic>;
        final id = (p['id'] ?? 'p$i').toString();
        if (ignoredPistes != null && ignoredPistes.contains(id)) continue;
        final coords = (p['c'] as List<dynamic>)
            .map((pt) => [(pt[0] as num).toDouble(), (pt[1] as num).toDouble()])
            .toList();
        if (coords.length < 2 || _isOutsideGeoClip(coords, geoClip)) continue;
        for (final pt in coords) {
          addPt(pt[0], pt[1]);
        }
      }

      if (resort.liftsTotal > 0) {
        final rawLifts = entry['lifts'] as List<dynamic>? ?? const [];
        for (int i = 0; i < rawLifts.length; i++) {
          final l = rawLifts[i] as Map<String, dynamic>;
          final id = (l['id'] ?? 'l$i').toString();
          if (ignoredLifts != null && ignoredLifts.contains(id)) continue;
          final coords = (l['c'] as List<dynamic>)
              .map((pt) => [(pt[0] as num).toDouble(), (pt[1] as num).toDouble()])
              .toList();
          if (coords.length < 2 || _isOutsideGeoClip(coords, geoClip)) continue;
          for (final pt in coords) {
            addPt(pt[0], pt[1]);
          }
        }
      }

      final rawPois = entry['pois'] as List<dynamic>? ?? const [];
      for (final raw in rawPois) {
        final po = raw as Map<String, dynamic>;
        final lon = (po['x'] as num).toDouble();
        final lat = (po['y'] as num).toDouble();
        if (_isPointOutsideGeoClip(lon, lat, geoClip)) continue;
        addPt(lon, lat);
      }
    }

    if (pts < 2) {
      // Mismo fallback compacto (~1.5 km) que map3d.html para dominios nórdicos sin trazas OSM
      return ResortMapBounds(
        resortId: resort.id,
        resortName: resort.name,
        minLat: resort.lat - 0.011,
        maxLat: resort.lat + 0.011,
        minLon: resort.lon - 0.015,
        maxLon: resort.lon + 0.015,
        centerLat: resort.lat,
        centerLon: resort.lon,
      );
    }

    // Asegura tamaño mínimo (~1 km) + margen ajustado (~400 m) para cubrir pie de pistas/parkings
    // sin abarcar pueblos o apartamentos alejados.
    final cx = (minLon + maxLon) / 2.0;
    final cy = (minLat + maxLat) / 2.0;
    final spanLon = math.max(maxLon - minLon, 0.010);
    final spanLat = math.max(maxLat - minLat, 0.008);
    final padLon = (spanLon * 0.14).clamp(0.0035, 0.011);
    final padLat = (spanLat * 0.14).clamp(0.0030, 0.0085);

    return ResortMapBounds(
      resortId: resort.id,
      resortName: resort.name,
      minLat: cy - spanLat / 2.0 - padLat,
      maxLat: cy + spanLat / 2.0 + padLat,
      minLon: cx - spanLon / 2.0 - padLon,
      maxLon: cx + spanLon / 2.0 + padLon,
      centerLat: cy,
      centerLon: cx,
    );
  }

  static String _normalizePisteName(String raw) {
    final trimmed = raw.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
    const replacements = {
      'á': 'a', 'à': 'a', 'ä': 'a', 'â': 'a',
      'é': 'e', 'è': 'e', 'ë': 'e', 'ê': 'e',
      'í': 'i', 'ì': 'i', 'ï': 'i', 'î': 'i',
      'ó': 'o', 'ò': 'o', 'ö': 'o', 'ô': 'o',
      'ú': 'u', 'ù': 'u', 'ü': 'u', 'û': 'u',
      'ñ': 'n', 'ç': 'c',
    };
    final buf = StringBuffer();
    for (int i = 0; i < trimmed.length; i++) {
      final ch = trimmed[i];
      buf.write(replacements[ch] ?? ch);
    }
    return buf.toString();
  }

  static double _pointDistM(List<double> a, List<double> b) {
    final latAvg = (a[1] + b[1]) * 0.5 * math.pi / 180.0;
    final dx = (a[0] - b[0]) * 111320.0 * math.cos(latAvg).clamp(0.1, 1.0);
    final dy = (a[1] - b[1]) * 111320.0;
    return math.sqrt(dx * dx + dy * dy);
  }

  static double _minSegmentGapM(List<List<double>> a, List<List<double>> b) {
    double best = double.infinity;
    for (final pa in a) {
      for (final pb in b) {
        final d = _pointDistM(pa, pb);
        if (d < best) {
          best = d;
          if (best <= 25.0) return best;
        }
      }
    }
    return best;
  }

  static List<List<_RawPistePart>> _clusterNearbyParts(
    List<_RawPistePart> parts, {
    double maxGapM = 1200.0,
  }) {
    final visited = List<bool>.filled(parts.length, false);
    final clusters = <List<_RawPistePart>>[];
    for (int i = 0; i < parts.length; i++) {
      if (visited[i]) continue;
      visited[i] = true;
      final cluster = <_RawPistePart>[parts[i]];
      final queue = <int>[i];
      while (queue.isNotEmpty) {
        final curIdx = queue.removeLast();
        for (int j = 0; j < parts.length; j++) {
          if (visited[j]) continue;
          if (_minSegmentGapM(parts[curIdx].coords, parts[j].coords) <= maxGapM) {
            visited[j] = true;
            cluster.add(parts[j]);
            queue.add(j);
          }
        }
      }
      clusters.add(cluster);
    }
    return clusters;
  }

  static List<List<List<double>>> _chainSegments(
    List<List<List<double>>> rawSegments, {
    double snapM = 25.0,
  }) {
    final remaining = <List<List<double>>>[
      for (final s in rawSegments)
        if (s.length >= 2) List<List<double>>.from(s),
    ];
    final chained = <List<List<double>>>[];

    while (remaining.isNotEmpty) {
      var cur = remaining.removeAt(0);
      var changed = true;
      while (changed) {
        changed = false;
        int bestIdx = -1;
        int bestMode = 0; // 1: tail->head, 2: tail->tail, 3: head->tail, 4: head->head
        double bestDist = snapM;

        for (int i = 0; i < remaining.length; i++) {
          final cand = remaining[i];
          final dTH = _pointDistM(cur.last, cand.first);
          if (dTH <= bestDist) {
            bestDist = dTH;
            bestIdx = i;
            bestMode = 1;
          }
          final dTT = _pointDistM(cur.last, cand.last);
          if (dTT <= bestDist) {
            bestDist = dTT;
            bestIdx = i;
            bestMode = 2;
          }
          final dHT = _pointDistM(cur.first, cand.last);
          if (dHT <= bestDist) {
            bestDist = dHT;
            bestIdx = i;
            bestMode = 3;
          }
          final dHH = _pointDistM(cur.first, cand.first);
          if (dHH <= bestDist) {
            bestDist = dHH;
            bestIdx = i;
            bestMode = 4;
          }
        }

        if (bestIdx != -1) {
          final cand = remaining.removeAt(bestIdx);
          final dropShared = bestDist <= 2.0;
          if (bestMode == 1) {
            cur = [...cur, ...(dropShared ? cand.sublist(1) : cand)];
          } else if (bestMode == 2) {
            final rev = cand.reversed.toList();
            cur = [...cur, ...(dropShared ? rev.sublist(1) : rev)];
          } else if (bestMode == 3) {
            cur = [...cand, ...(dropShared ? cur.sublist(1) : cur)];
          } else if (bestMode == 4) {
            final rev = cand.reversed.toList();
            cur = [...rev, ...(dropShared ? cur.sublist(1) : cur)];
          }
          changed = true;
        }
      }
      chained.add(cur);
    }
    return chained;
  }

  static bool _isClosedPolygon(List<List<double>> coords) {
    return coords.length >= 4 && _pointDistM(coords.first, coords.last) <= 1.0;
  }

  static double _endpointToEndpointGapM(List<List<double>> a, List<List<double>> b) {
    final d1 = _pointDistM(a.first, b.first);
    final d2 = _pointDistM(a.first, b.last);
    final d3 = _pointDistM(a.last, b.first);
    final d4 = _pointDistM(a.last, b.last);
    return math.min(math.min(d1, d2), math.min(d3, d4));
  }

  static String _pickBestPisteName(List<_RawPistePart> cluster) {
    final namedParts = cluster.where((p) => p.name.isNotEmpty).toList();
    if (namedParts.isEmpty) return '';
    var best = namedParts.first.name;
    int score(String s) {
      int sc = 0;
      if (RegExp(r'[ÁÉÍÓÚÀÈÒÄËÏÖÜÑÇáéíóúàèòäëïöüñç]').hasMatch(s)) sc += 2;
      if (s != s.toLowerCase() && s != s.toUpperCase()) sc += 1;
      return sc;
    }

    for (final p in namedParts.skip(1)) {
      if (score(p.name) > score(best)) best = p.name;
    }
    return best;
  }

  static String _connectorName(String diff) {
    switch (diff) {
      case 'green':
        return 'Enlace verde';
      case 'blue':
        return 'Enlace azul';
      case 'red':
        return 'Enlace rojo';
      default:
        return 'Enlace negro';
    }
  }

  static String _unnamedPisteName(String diff, int idx, int totalOfDiff) {
    final base = switch (diff) {
      'green' => 'Pista verde (sin nombre)',
      'blue' => 'Pista azul (sin nombre)',
      'red' => 'Pista roja (sin nombre)',
      _ => 'Pista negra (sin nombre)',
    };
    return totalOfDiff > 1 ? '$base $idx' : base;
  }

  static List<OsmPiste> _buildPistesSync(Resort resort) {
    final entry = _rawIndex?[resort.id] as Map<String, dynamic>?;
    final pistes = <OsmPiste>[];
    if (entry == null) return pistes;

    final rawPistes = entry['pistes'] as List<dynamic>? ?? [];
    final overrides = _pisteOverrides[resort.id];
    final ignoredPistes = _ignoredPisteIds[resort.id];
    final geoClip = _resortGeoClip[resort.id];
    final hasAnyOriginalNamed = rawPistes.any(
      (p) => p is Map<String, dynamic> && ((p['n'] as String?) ?? '').trim().isNotEmpty,
    );

    final namedGroups = <String, List<_RawPistePart>>{};
    final namedOrder = <String>[];
    final rawUnnamed = <_RawPistePart>[];
    final forcedConnectors = <OsmPiste>[];

    for (int i = 0; i < rawPistes.length; i++) {
      final p = rawPistes[i] as Map<String, dynamic>;
      final id = (p['id'] ?? 'p$i').toString();
      if (ignoredPistes != null && ignoredPistes.contains(id)) continue;
      final ov = overrides?[id];
      final diff = ov?.difficulty ?? (p['d'] as String?) ?? 'blue';
      final rawName = (ov?.name ?? (p['n'] as String? ?? '')).trim();
      final coords = (p['c'] as List<dynamic>)
          .map((pt) => [(pt[0] as num).toDouble(), (pt[1] as num).toDouble()])
          .toList();
      if (coords.length < 2) continue;
      if (_isOutsideGeoClip(coords, geoClip)) continue;
      final lenKm = (p['l'] as num?)?.toDouble() ?? _polylineLengthKm(coords);

      if (ov?.isConnector == true) {
        forcedConnectors.add(OsmPiste(
          id: id,
          name: rawName.isEmpty ? _connectorName(diff) : rawName,
          difficulty: diff,
          lengthKm: lenKm,
          coords: coords,
          isConnector: true,
        ));
        continue;
      }

      if (rawName.isEmpty) {
        // En estaciones con pistas nombradas, los anillos cerrados sin nombre son polígonos area=yes (no pistas)
        if (hasAnyOriginalNamed && _isClosedPolygon(coords)) continue;
        rawUnnamed.add(_RawPistePart(
          id: id,
          name: '',
          difficulty: diff,
          lengthKm: lenKm,
          coords: coords,
        ));
      } else {
        final key = '${_normalizePisteName(rawName)}|$diff';
        if (!namedGroups.containsKey(key)) {
          namedGroups[key] = [];
          namedOrder.add(key);
        }
        namedGroups[key]!.add(_RawPistePart(
          id: id,
          name: rawName,
          difficulty: diff,
          lengthKm: lenKm,
          coords: coords,
        ));
      }
    }

    // 1) Agrupar tramos con nombre en clusters cercanos
    final namedClusters = <List<_RawPistePart>>[];
    for (final key in namedOrder) {
      final parts = namedGroups[key]!;
      final clusters = parts.length == 1
          ? [parts]
          : _clusterNearbyParts(parts, maxGapM: 1200.0);
      for (final c in clusters) {
        namedClusters.add(List<_RawPistePart>.from(c));
      }
    }

    // 2) Absorber fragmentos cortos sin nombre (<= 0.35 km) pegados (<= 30 m)
    // a una pista con nombre de la misma dificultad (máx. 3 pasadas)
    var remainingUnnamed = rawUnnamed;
    if (namedClusters.isNotEmpty && remainingUnnamed.isNotEmpty) {
      for (int pass = 0; pass < 3; pass++) {
        final nextRemaining = <_RawPistePart>[];
        var changed = false;

        for (final u in remainingUnnamed) {
          if (u.lengthKm > 0.35) {
            nextRemaining.add(u);
            continue;
          }
          int bestClusterIdx = -1;
          double bestGap = 30.0;
          for (int ci = 0; ci < namedClusters.length; ci++) {
            final cluster = namedClusters[ci];
            if (cluster.first.difficulty != u.difficulty) continue;
            for (final np in cluster) {
              final gap = _minSegmentGapM(u.coords, np.coords);
              if (gap <= bestGap) {
                bestGap = gap;
                bestClusterIdx = ci;
              }
            }
          }
          if (bestClusterIdx != -1) {
            namedClusters[bestClusterIdx].add(u);
            changed = true;
          } else {
            nextRemaining.add(u);
          }
        }

        remainingUnnamed = nextRemaining;
        if (!changed) break;
      }

      // 3) Absorber continuaciones exactas punta-con-punta (<= 25 m, misma dificultad)
      final afterContinuations = <_RawPistePart>[];
      for (final u in remainingUnnamed) {
        if (u.lengthKm < 0.25) {
          afterContinuations.add(u);
          continue;
        }
        int bestClusterIdx = -1;
        double bestEpGap = 25.0;
        for (int ci = 0; ci < namedClusters.length; ci++) {
          final cluster = namedClusters[ci];
          if (cluster.first.difficulty != u.difficulty) continue;
          for (final np in cluster) {
            final epGap = _endpointToEndpointGapM(u.coords, np.coords);
            if (epGap <= bestEpGap) {
              bestEpGap = epGap;
              bestClusterIdx = ci;
            }
          }
        }
        if (bestClusterIdx != -1) {
          namedClusters[bestClusterIdx].add(u);
        } else {
          afterContinuations.add(u);
        }
      }
      remainingUnnamed = afterContinuations;
    }

    // 4) Construir pistas con nombre (incluidos fragmentos y continuaciones absorbidos)
    for (final cluster in namedClusters) {
      final segments = cluster.length == 1
          ? [cluster.first.coords]
          : _chainSegments(cluster.map((e) => e.coords).toList());
      final flatCoords = <List<double>>[
        for (final seg in segments) ...seg,
      ];
      final totalKm = double.parse(
        cluster.fold<double>(0.0, (sum, e) => sum + e.lengthKm).toStringAsFixed(2),
      );
      pistes.add(OsmPiste(
        id: cluster.first.id,
        name: _pickBestPisteName(cluster),
        difficulty: cluster.first.difficulty,
        lengthKm: totalKm,
        coords: flatCoords,
        segments: segments,
      ));
    }

    // 5) Conectores marcados manualmente y tramos sin nombre restantes
    pistes.addAll(forcedConnectors);

    if (namedClusters.isEmpty) {
      // Estaciones sin ningún nombre en OSM: se mantienen todos como pistas visibles
      for (int i = 0; i < remainingUnnamed.length; i++) {
        final u = remainingUnnamed[i];
        pistes.add(OsmPiste(
          id: u.id,
          name: _defaultPisteName(u.difficulty, i + 1),
          difficulty: u.difficulty,
          lengthKm: u.lengthKm,
          coords: u.coords,
        ));
      }
    } else {
      final longUnnamed = remainingUnnamed.where((u) => u.lengthKm >= 0.25).toList();
      final totalByDiff = <String, int>{};
      for (final u in longUnnamed) {
        totalByDiff[u.difficulty] = (totalByDiff[u.difficulty] ?? 0) + 1;
      }
      final seenByDiff = <String, int>{};

      for (final u in remainingUnnamed) {
        if (u.lengthKm < 0.25) {
          pistes.add(OsmPiste(
            id: u.id,
            name: _connectorName(u.difficulty),
            difficulty: u.difficulty,
            lengthKm: u.lengthKm,
            coords: u.coords,
            isConnector: true,
          ));
        } else {
          final idx = (seenByDiff[u.difficulty] ?? 0) + 1;
          seenByDiff[u.difficulty] = idx;
          pistes.add(OsmPiste(
            id: u.id,
            name: _unnamedPisteName(u.difficulty, idx, totalByDiff[u.difficulty] ?? 1),
            difficulty: u.difficulty,
            lengthKm: u.lengthKm,
            coords: u.coords,
          ));
        }
      }
    }

    return pistes;
  }

  static Future<OsmResortMapData> loadForResort(Resort resort) async {
    await _ensureLoaded();
    final entry = _rawIndex?[resort.id] as Map<String, dynamic>?;
    final pistes = _buildPistesSync(resort);
    final lifts = <OsmLift>[];
    final pois = <OsmPoi>[];

    if (entry != null) {
      final ignoredLifts = _ignoredLiftIds[resort.id];
      final geoClip = _resortGeoClip[resort.id];
      final rawLifts = entry['lifts'] as List<dynamic>? ?? [];
      // En dominios nórdicos sin remontes (liftsTotal == 0) no cargamos remontes ajenos de OSM
      if (resort.liftsTotal > 0) {
        for (int i = 0; i < rawLifts.length; i++) {
          final l = rawLifts[i] as Map<String, dynamic>;
          final liftId = (l['id'] ?? 'l$i').toString();
          if (ignoredLifts != null && ignoredLifts.contains(liftId)) continue;
          final coords = (l['c'] as List<dynamic>)
              .map((pt) => [(pt[0] as num).toDouble(), (pt[1] as num).toDouble()])
              .toList();
          if (coords.length < 2) continue;
          if (_isOutsideGeoClip(coords, geoClip)) continue;

          final type = (l['t'] as String?) ?? 'chair';
          final rawName = (l['n'] as String? ?? '').trim();
          lifts.add(OsmLift(
            id: liftId,
            name: rawName.isEmpty ? 'Remonte #${i + 1}' : rawName,
            type: type,
            coords: coords,
            lengthKm: _polylineLengthKm(coords),
            closingTime: closingTimeForLift(resort, type),
          ));
        }
      }

      final rawPois = entry['pois'] as List<dynamic>? ?? [];
      for (int i = 0; i < rawPois.length; i++) {
        final po = rawPois[i] as Map<String, dynamic>;
        final lon = (po['x'] as num).toDouble();
        final lat = (po['y'] as num).toDouble();
        if (_isPointOutsideGeoClip(lon, lat, geoClip)) continue;
        pois.add(OsmPoi(
          id: 'poi$i',
          type: (po['t'] as String?) ?? 'cafe',
          name: (po['n'] as String?) ?? 'Servicio',
          lon: lon,
          lat: lat,
        ));
      }
    }

    // Sync open/closed status of pistes and lifts against the resort's live snow report
    _syncPistesOpenStatus(pistes, resort);
    _syncLiftsOpenStatus(lifts, resort);

    return OsmResortMapData(pistes: pistes, lifts: lifts, pois: pois);
  }

  /// Estimates open skiable km by summing lengths of open OSM pistes when official km
  /// are unavailable. Returns `null` if OSM lacks tracks or the sum fails sanity checks.
  static Future<double?> estimateOpenKmFromPistes(Resort resort) async {
    if (resort.status.toLowerCase() == 'cerrada' || resort.pistesOpen <= 0) {
      return 0.0;
    }
    final data = await loadForResort(resort);
    return _computeValidatedOpenKm(data.pistes, resort, resort.pistesOpen);
  }

  /// Synchronous variant for 30-day history: sums individual OSM piste lengths for any
  /// historical open piste count (requires `preload()` to have run first).
  static double? estimateOpenKmForPisteCountSync(Resort resort, int pistesOpen) {
    if (pistesOpen <= 0) return 0.0;
    if (_rawIndex == null) return null;

    final pistes = _buildPistesSync(resort);
    if (pistes.isEmpty) return null;

    final pb = (pistesOpen == resort.pistesOpen && resort.pistesOpen > 0)
        ? resort.pistesBreakdown
        : _breakdownForOpenCount(resort, pistesOpen);

    _applyOpenStatusByBreakdown(pistes, resort, pb, pistesOpen);
    return _computeValidatedOpenKm(pistes, resort, pistesOpen);
  }

  static double? _computeValidatedOpenKm(
    List<OsmPiste> pistes,
    Resort resort,
    int pistesOpen,
  ) {
    if (pistes.isEmpty || pistesOpen <= 0) return null;

    double openSumKm = 0.0;
    double totalOsmKm = 0.0;
    int openCount = 0;
    for (final p in pistes) {
      totalOsmKm += p.lengthKm;
      if (p.open) {
        openSumKm += p.lengthKm;
        openCount++;
      }
    }
    if (openCount == 0 || openSumKm < 0.2) return null;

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
    final avgPerPiste = openSumKm / pistesOpen;
    final maxAvg = resort.liftsTotal == 0 ? 12.0 : 5.5;
    if (avgPerPiste < 0.15 || avgPerPiste > maxAvg) {
      return null;
    }

    final capped = resort.kmTotal > 0 ? math.min(openSumKm, resort.kmTotal) : openSumKm;
    return double.parse(capped.toStringAsFixed(1));
  }

  static PistesBreakdown _breakdownForOpenCount(Resort resort, int targetOpen) {
    final pb = resort.pistesBreakdown;
    final totals = [pb.green[1], pb.blue[1], pb.red[1], pb.black[1]];
    final sumTotals = totals.fold<int>(0, (a, b) => a + b);
    if (sumTotals <= 0) {
      return PistesBreakdown(
        green: [0, 0],
        blue: [0, 0],
        red: [0, 0],
        black: [0, 0],
      );
    }

    final target = targetOpen.clamp(0, sumTotals);
    const priority = [1.35, 1.15, 0.85, 0.55];
    final weights = List<double>.generate(4, (i) => totals[i] * priority[i]);
    final wSum = weights.fold<double>(0.0, (a, b) => a + b);

    final opens = List<int>.filled(4, 0);
    int assigned = 0;
    for (int i = 0; i < 4; i++) {
      final est = wSum > 0 ? ((target * weights[i]) / wSum).round() : 0;
      opens[i] = est.clamp(0, totals[i]);
      assigned += opens[i];
    }

    int guard = 0;
    while (assigned != target && guard < 200) {
      guard++;
      if (assigned < target) {
        for (int i = 0; i < 4 && assigned < target; i++) {
          if (opens[i] < totals[i]) {
            opens[i]++;
            assigned++;
          }
        }
      } else {
        for (int i = 3; i >= 0 && assigned > target; i--) {
          if (opens[i] > 0) {
            opens[i]--;
            assigned--;
          }
        }
      }
    }

    return PistesBreakdown(
      green: [opens[0], totals[0]],
      blue: [opens[1], totals[1]],
      red: [opens[2], totals[2]],
      black: [opens[3], totals[3]],
    );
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

    final live = resort.livePisteStatus;
    if (live != null && live.hasPistes) {
      final nonConnectors = pistes.where((p) => !p.isConnector).toList();
      final matchedValues = <OsmPiste, bool>{};
      for (final p in nonConnectors) {
        final st = LivePisteStatusService.matchStatus(
          p.name,
          live.pistes,
          isLift: false,
        );
        if (st != null) {
          matchedValues[p] = st;
        }
      }

      if (matchedValues.isNotEmpty || live.openListOnly) {
        final openNonConnectors = <OsmPiste>[];
        for (final p in nonConnectors) {
          final st = matchedValues[p];
          p.open = st ?? false;
          if (p.open) openNonConnectors.add(p);
        }

        // Open connectors only when adjacent to at least one genuinely open piste
        for (final c in pistes.where((p) => p.isConnector)) {
          if (openNonConnectors.isEmpty) {
            c.open = false;
            continue;
          }
          bool touchesOpen = false;
          for (final op in openNonConnectors) {
            if (_minSegmentGapM(c.coords, op.coords) <= 180.0) {
              touchesOpen = true;
              break;
            }
          }
          c.open = touchesOpen;
        }
        return;
      }
    }

    _applyOpenStatusByBreakdown(pistes, resort, resort.pistesBreakdown, resort.pistesOpen);
  }

  static void _applyOpenStatusByBreakdown(
    List<OsmPiste> pistes,
    Resort resort,
    PistesBreakdown pb,
    int pistesOpen,
  ) {
    if (pistesOpen <= 0) {
      for (final p in pistes) {
        p.open = false;
      }
      return;
    }

    final openByDiff = <String, int>{
      'green': pb.green[0],
      'blue': pb.blue[0],
      'red': pb.red[0],
      'black': pb.black[0],
    };
    final totalByDiff = <String, int>{
      'green': pb.green[1],
      'blue': pb.blue[1],
      'red': pb.red[1],
      'black': pb.black[1],
    };
    const defaultRatioByDiff = <String, double>{
      'green': 0.5,
      'blue': 0.5,
      'red': 0.3,
      'black': 0.2,
    };

    for (final diff in ['green', 'blue', 'red', 'black']) {
      final group = pistes.where((p) => p.difficulty == diff && !p.isConnector).toList();
      final connectors = pistes.where((p) => p.difficulty == diff && p.isConnector).toList();
      if (group.isEmpty) {
        for (final c in connectors) {
          c.open = pistesOpen > 0;
        }
        continue;
      }
      // Prefer pistes closer to the resort core/base to be open first
      group.sort((a, b) {
        final da = _dist2(a.coords.first[1], a.coords.first[0], resort.lat, resort.lon);
        final db = _dist2(b.coords.first[1], b.coords.first[0], resort.lat, resort.lon);
        return da.compareTo(db);
      });

      final openForDiff = openByDiff[diff] ?? 0;
      final totalForDiff = totalByDiff[diff] ?? 0;
      final int openTarget;
      if (totalForDiff > 0) {
        openTarget = openForDiff <= 0
            ? 0
            : math
                .max(1, (group.length * (openForDiff / totalForDiff).clamp(0.0, 1.0)).round())
                .clamp(0, group.length);
      } else {
        final fallbackRatio = resort.pistesTotal > 0
            ? (pistesOpen / resort.pistesTotal).clamp(0.0, 1.0)
            : (defaultRatioByDiff[diff] ?? 0.4);
        openTarget = (group.length * fallbackRatio).round().clamp(0, group.length);
      }

      for (int i = 0; i < group.length; i++) {
        group[i].open = i < openTarget;
      }
      for (final c in connectors) {
        c.open = openTarget > 0;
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

    final live = resort.livePisteStatus;
    if (live != null && live.hasLifts) {
      final matchedValues = <OsmLift, bool>{};
      for (final l in lifts) {
        final st = LivePisteStatusService.matchStatus(
          l.name,
          live.lifts,
          isLift: true,
        );
        if (st != null) {
          matchedValues[l] = st;
        }
        if (live.liftClosingTimes.isNotEmpty) {
          final ck = LivePisteStatusService.matchKey(
            l.name,
            live.liftClosingTimes.keys,
            isLift: true,
          );
          if (ck != null && live.liftClosingTimes[ck] != null) {
            l.closingTime = live.liftClosingTimes[ck]!;
          }
        }
      }

      if (matchedValues.isNotEmpty || live.openListOnly) {
        for (final l in lifts) {
          l.open = matchedValues[l] ?? false;
        }
        return;
      }
    }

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
