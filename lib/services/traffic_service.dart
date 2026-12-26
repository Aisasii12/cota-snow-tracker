import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../models/resort.dart';

class TrafficIncident {
  final String source; // 'dgt' | 'sct' | 'mobilitat' | 'fgc'
  final List<String> roadKeys; // Códigos normalizados sin guiones ni espacios, ej. 'A136', 'CG2'
  final String status; // 'closed' | 'chains' | 'caution' | 'open'
  final String dgtLevel; // 'negro' | 'rojo' | 'amarillo' | 'verde'
  final String note;
  final double? lat;
  final double? lon;

  const TrafficIncident({
    required this.source,
    required this.roadKeys,
    required this.status,
    required this.dgtLevel,
    required this.note,
    this.lat,
    this.lon,
  });

  int get severityRank {
    switch (status) {
      case 'closed':
        return 3;
      case 'chains':
        return 2;
      case 'caution':
        return 1;
      default:
        return 0;
    }
  }
}

class TrafficSnapshot {
  final bool dgtLoaded;
  final bool sctLoaded;
  final bool mobilitatLoaded;
  final bool fgcCremalleraLoaded;
  final bool fgcCremalleraOpen;
  final List<TrafficIncident> incidents;
  final DateTime fetchedAt;

  const TrafficSnapshot({
    required this.dgtLoaded,
    required this.sctLoaded,
    this.mobilitatLoaded = false,
    this.fgcCremalleraLoaded = false,
    this.fgcCremalleraOpen = true,
    required this.incidents,
    required this.fetchedAt,
  });

  bool get anyLoaded =>
      dgtLoaded || sctLoaded || mobilitatLoaded || fgcCremalleraLoaded;
}

class _DatexParseRequest {
  final String xml;
  final String source;
  const _DatexParseRequest(this.xml, this.source);
}

String _normalizeRoadKey(String raw) {
  return raw.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
}

String _decodeXmlEntities(String input) {
  return input
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&nbsp;', ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Parsea en isolate secundario los bloques situationRecord de DATEX2 (DGT v3.7 y SCT).
List<TrafficIncident> _parseDatex2Xml(_DatexParseRequest req) {
  final xml = req.xml;
  if (xml.isEmpty) return const [];

  final recordRe = RegExp(
    r'<(?:[a-zA-Z0-9_]+:)?situationRecord\b[^>]*>([\s\S]*?)</(?:[a-zA-Z0-9_]+:)?situationRecord>',
  );
  final roadDirectRe = RegExp(
    r'<(?:[a-zA-Z0-9_]+:)?(?:roadName|roadNumber)(?:\s[^>]*)?>([^<]+)</(?:[a-zA-Z0-9_]+:)?(?:roadName|roadNumber)>',
  );
  final roadNestedRe = RegExp(
    r'<(?:[a-zA-Z0-9_]+:)?roadName[^>]*>\s*<(?:[a-zA-Z0-9_]+:)?value[^>]*>([^<]+)</(?:[a-zA-Z0-9_]+:)?value>',
    dotAll: true,
  );
  final latRe = RegExp(r'<(?:[a-zA-Z0-9_]+:)?latitude>([^<]+)</(?:[a-zA-Z0-9_]+:)?latitude>');
  final lonRe = RegExp(r'<(?:[a-zA-Z0-9_]+:)?longitude>([^<]+)</(?:[a-zA-Z0-9_]+:)?longitude>');
  final publicCommentRe = RegExp(
    r'<(?:[a-zA-Z0-9_]+:)?(?:generalPublicComment|comment)\b[^>]*>[\s\S]*?<(?:[a-zA-Z0-9_]+:)?value[^>]*>([^<]+)</(?:[a-zA-Z0-9_]+:)?value>',
  );

  final results = <TrafficIncident>[];

  for (final m in recordRe.allMatches(xml)) {
    final block = m.group(1) ?? '';
    if (block.isEmpty) continue;
    final lower = block.toLowerCase();

    final isClosed = lower.contains('roadclosed') ||
        lower.contains('carriagewayclosed') ||
        lower.contains('impactontraffic>impossible') ||
        lower.contains('intransitable') ||
        lower.contains('corte total') ||
        lower.contains('nivel negro') ||
        lower.contains('tancada');

    final isChains = lower.contains('snowchains') ||
        lower.contains('winterequipment') ||
        lower.contains('winterdriving') ||
        lower.contains('cadenas') ||
        lower.contains('cadenes') ||
        lower.contains('neumáticos de invierno') ||
        lower.contains('neumaticos de invierno') ||
        lower.contains('nivel rojo');

    final isWinterCaution = lower.contains('snowontheroad') ||
        lower.contains('snowfall') ||
        lower.contains('blizzard') ||
        lower.contains('blackice') ||
        lower.contains('slush') ||
        lower.contains('packedsnow') ||
        lower.contains('weatherrelatedroadcondition') ||
        lower.contains('poorenvironment') ||
        lower.contains('sleet') ||
        lower.contains('hail') ||
        lower.contains('nieve') ||
        lower.contains('hielo') ||
        lower.contains('ventisca') ||
        lower.contains('helada') ||
        lower.contains('nivel amarillo') ||
        lower.contains('prohibido camiones') ||
        lower.contains('vialidad invernal');

    if (!isClosed && !isChains && !isWinterCaution) continue;

    final roadKeys = <String>{};
    for (final rm in roadDirectRe.allMatches(block)) {
      final rawRoad = _decodeXmlEntities(rm.group(1) ?? '');
      final key = _normalizeRoadKey(rawRoad);
      if (key.length >= 2 && key.length <= 12) {
        roadKeys.add(key);
      }
    }
    for (final rm in roadNestedRe.allMatches(block)) {
      final rawRoad = _decodeXmlEntities(rm.group(1) ?? '');
      final key = _normalizeRoadKey(rawRoad);
      if (key.length >= 2 && key.length <= 12) {
        roadKeys.add(key);
      }
    }

    final latM = latRe.firstMatch(block);
    final lonM = lonRe.firstMatch(block);
    final lat = latM != null ? double.tryParse(latM.group(1)!.trim()) : null;
    final lon = lonM != null ? double.tryParse(lonM.group(1)!.trim()) : null;
    if (roadKeys.isEmpty && (lat == null || lon == null)) continue;

    String status;
    String dgtLevel;
    String defaultNote;
    if (isClosed) {
      status = 'closed';
      dgtLevel = 'negro';
      defaultNote = 'Puerto o acceso cortado al tráfico (${req.source.toUpperCase()})';
    } else if (isChains) {
      status = 'chains';
      dgtLevel = 'rojo';
      defaultNote =
          'Uso obligatorio de cadenas o neumáticos de invierno (${req.source.toUpperCase()})';
    } else {
      status = 'caution';
      dgtLevel = 'amarillo';
      defaultNote = 'Precaución por nieve o hielo en la calzada (${req.source.toUpperCase()})';
    }

    String? bestComment;
    for (final cm in publicCommentRe.allMatches(block)) {
      final candidate = _decodeXmlEntities(cm.group(1) ?? '');
      if (candidate.length >= 12 &&
          !candidate.startsWith('http') &&
          !candidate.contains('DATEX')) {
        bestComment = candidate;
        break;
      }
    }

    results.add(TrafficIncident(
      source: req.source,
      roadKeys: roadKeys.toList(),
      status: status,
      dgtLevel: dgtLevel,
      note: bestComment != null && bestComment.length <= 140
          ? bestComment
          : defaultNote,
      lat: lat,
      lon: lon,
    ));
  }

  return results;
}

class TrafficService {
  static const String _dgtUrl =
      'https://nap.dgt.es/datex2/v3/dgt/SituationPublication/datex2_v37.xml';
  static const String _sctUrl =
      'https://nap.dgt.es/datex2/sct/SituationPublication/all/content.xml';
  static const String _mobilitatUrl =
      'https://app.mobilitat.ad/api/v1/incidents/es';
  static const String _fgcNuriaUrl =
      'https://dadesobertes.fgc.cat/api/explore/v2.1/catalog/datasets/'
      'estat-dels-serveis-explotacio-vall-de-nuria/records?limit=100';

  TrafficSnapshot? _cached;

  static String sourceShortLabel(String source) {
    switch (source.toLowerCase()) {
      case 'dgt':
        return 'DGT';
      case 'sct':
        return 'SCT';
      case 'mobilitat':
        return 'Mobilitat AND';
      case 'fgc':
        return 'FGC';
      default:
        return source.toUpperCase();
    }
  }

  static String sourceDisplayLabel(String source) => '${sourceShortLabel(source)} oficial';

  static String resortTrafficSummary(List<RoadAccess> roads) {
    final sources = <String>[];
    for (final rd in roads) {
      if (!rd.isLiveOfficial) continue;
      final label = sourceShortLabel(rd.source);
      if (!sources.contains(label)) {
        sources.add(label);
      }
    }
    if (sources.isEmpty) return 'Estimado meteo';
    return '${sources.join(' / ')} oficial';
  }

  @visibleForTesting
  static List<TrafficIncident> parseMobilitatJson(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return const [];
      final items = decoded['result'];
      if (items is! List) return const [];

      final roadCodeRe = RegExp(
        r'\b(CG|CS|RN|N)\s*[- ]?\s*(\d{1,3}[A-Za-z]?)\b',
        caseSensitive: false,
      );

      final out = <TrafficIncident>[];
      for (final raw in items) {
        if (raw is! Map) continue;
        final title = _decodeXmlEntities(raw['title']?.toString() ?? '');
        final rawText = raw['text']?.toString() ?? '';
        final cleanText = _decodeXmlEntities(rawText.replaceAll(RegExp(r'<[^>]+>'), ' '));
        final cat = raw['category'];
        final catTitle =
            cat is Map ? _decodeXmlEntities(cat['title']?.toString() ?? '') : '';
        final catId = raw['category_id'] is int
            ? raw['category_id'] as int
            : int.tryParse(raw['category_id']?.toString() ?? '');

        final combined = '$title $catTitle $cleanText'.toLowerCase();
        if (combined.trim().isEmpty) continue;

        // El paso fronterizo del Port de Cabús (más allá de Coll de la Botella) cierra
        // todo el invierno y no impide el acceso desde La Massana al sector Pal.
        if (combined.contains('cabús') || combined.contains('cabus')) {
          continue;
        }

        final isSnowCat =
            catId == 13 || catId == 14 || catId == 15 || catId == 16;
        final isFaseNegra = catId == 16 ||
            combined.contains('fase negra') ||
            combined.contains('corte total') ||
            combined.contains('carretera cerrada') ||
            combined.contains('tancada');
        final isRedChains = catId == 14 ||
            catId == 15 ||
            combined.contains('fase roja') ||
            combined.contains('fase vermella');
        final isYellowChains = catId == 13 ||
            combined.contains('fase amarilla') ||
            combined.contains('fase groga') ||
            combined.contains('neumáticos especiales') ||
            combined.contains('neumaticos especiales') ||
            combined.contains('equipamientos') ||
            combined.contains('equipaments') ||
            combined.contains('cadenas') ||
            combined.contains('cadenes');
        final isFullBan = (combined.contains('se prohíbe la circulación') ||
                combined.contains('se prohibe la circulacion')) &&
            !isYellowChains &&
            !isRedChains &&
            !combined.contains('motocicletas') &&
            !combined.contains('camiones') &&
            !combined.contains('pesados');
        final isClosed = isFaseNegra || isFullBan;
        final isWinterCaution = isSnowCat ||
            combined.contains('nieve') ||
            combined.contains('neu') ||
            combined.contains('hielo') ||
            combined.contains('gel') ||
            combined.contains('alud') ||
            combined.contains('allau');

        if (!isClosed && !isRedChains && !isYellowChains && !isWinterCaution) {
          continue;
        }

        final roadKeys = <String>{};
        for (final rm in roadCodeRe.allMatches('$title $cleanText')) {
          final key = '${rm.group(1)!.toUpperCase()}${rm.group(2)!.toUpperCase()}';
          roadKeys.add(key);
        }
        if (combined.contains('envalira')) roadKeys.add('CG2');
        if (combined.contains('arcalís') || combined.contains('arcalis')) {
          roadKeys.add('CG3');
        }
        if (combined.contains('arinsal')) roadKeys.add('CG5');
        if (combined.contains('botella') || RegExp(r'\bpal\b').hasMatch(combined)) {
          roadKeys.add('CG4');
        }

        final lat = double.tryParse(raw['lat']?.toString() ?? '');
        final lon = double.tryParse(raw['lng']?.toString() ?? '');
        if (roadKeys.isEmpty && (lat == null || lon == null)) continue;

        String status;
        String dgtLevel;
        String note;
        if (isClosed) {
          status = 'closed';
          dgtLevel = 'negro';
          note = title.isNotEmpty
              ? '$title · Circulación prohibida'
              : 'Acceso cortado al tráfico (Mobilitat Andorra)';
        } else if (isRedChains) {
          status = 'chains';
          dgtLevel = 'rojo';
          note = title.isNotEmpty
              ? '$title · Cadenas o neumáticos de invierno obligatorios'
              : 'Fase roja · Equipamiento de invierno obligatorio (Mobilitat Andorra)';
        } else if (isYellowChains) {
          status = 'chains';
          dgtLevel = 'amarillo';
          note = title.isNotEmpty
              ? '$title · Neumáticos de invierno o cadenas obligatorios'
              : 'Fase amarilla · Neumáticos especiales o cadenas (Mobilitat Andorra)';
        } else {
          status = 'caution';
          dgtLevel = 'amarillo';
          note = title.isNotEmpty
              ? title
              : 'Precaución por nieve o hielo en la calzada (Mobilitat Andorra)';
        }

        out.add(TrafficIncident(
          source: 'mobilitat',
          roadKeys: roadKeys.toList(),
          status: status,
          dgtLevel: dgtLevel,
          note: note,
          lat: lat,
          lon: lon,
        ));
      }

      return out;
    } catch (_) {
      return const [];
    }
  }

  @visibleForTesting
  static ({bool loaded, bool isOpen}) parseFgcCremalleraJson(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) {
        return (loaded: false, isOpen: true);
      }
      final results = decoded['results'];
      if (results is! List) return (loaded: false, isOpen: true);

      for (final item in results) {
        if (item is! Map) continue;
        final name = (item['name']?.toString() ?? '').toLowerCase();
        final type = (item['facility_type']?.toString() ?? '').toLowerCase();
        final isCremalleraAccess = name.contains('tren cremallera') ||
            (name.contains('cremallera') && type.startsWith('acc'));
        if (!isCremalleraAccess) continue;

        final rawOpen = item['is_open'];
        final isOpen = rawOpen == 1 || rawOpen == '1' || rawOpen == true;
        return (loaded: true, isOpen: isOpen);
      }
      return (loaded: false, isOpen: true);
    } catch (_) {
      return (loaded: false, isOpen: true);
    }
  }

  Future<TrafficSnapshot> fetchSnapshot({bool forceRefresh = false}) async {
    final now = DateTime.now();
    if (!forceRefresh &&
        _cached != null &&
        now.difference(_cached!.fetchedAt) < const Duration(minutes: 5)) {
      return _cached!;
    }

    final dgtFuture = _fetchDatexFeed(_dgtUrl, 'dgt');
    final sctFuture = _fetchDatexFeed(_sctUrl, 'sct');
    final mobFuture = _fetchMobilitatFeed();
    final fgcFuture = _fetchFgcCremalleraFeed();

    final dgtRes = await dgtFuture;
    final sctRes = await sctFuture;
    final mobRes = await mobFuture;
    final fgcRes = await fgcFuture;

    final anyLoaded =
        dgtRes.loaded || sctRes.loaded || mobRes.loaded || fgcRes.loaded;
    if (!anyLoaded && _cached != null) {
      return _cached!;
    }

    final snap = TrafficSnapshot(
      dgtLoaded: dgtRes.loaded,
      sctLoaded: sctRes.loaded,
      mobilitatLoaded: mobRes.loaded,
      fgcCremalleraLoaded: fgcRes.loaded,
      fgcCremalleraOpen: fgcRes.isOpen,
      incidents: [
        ...dgtRes.incidents,
        ...sctRes.incidents,
        ...mobRes.incidents,
      ],
      fetchedAt: DateTime.now(),
    );
    if (snap.anyLoaded) {
      _cached = snap;
    }
    return snap;
  }

  Future<({bool loaded, List<TrafficIncident> incidents})> _fetchDatexFeed(
    String url,
    String source,
  ) async {
    try {
      final resp = await http.get(
        Uri.parse(url),
        headers: const {
          'User-Agent': 'COTA-Snow-App/1.4.11',
          'Accept': 'application/xml, text/xml;q=0.9, */*;q=0.8',
        },
      ).timeout(const Duration(seconds: 16));
      if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
        return (loaded: false, incidents: const <TrafficIncident>[]);
      }
      final xml = utf8.decode(resp.bodyBytes, allowMalformed: true);
      final parsed = await compute(_parseDatex2Xml, _DatexParseRequest(xml, source));
      return (loaded: true, incidents: parsed);
    } catch (_) {
      return (loaded: false, incidents: const <TrafficIncident>[]);
    }
  }

  Future<({bool loaded, List<TrafficIncident> incidents})> _fetchMobilitatFeed() async {
    try {
      final resp = await http.get(
        Uri.parse(_mobilitatUrl),
        headers: const {
          'User-Agent': 'COTA-Snow-App/1.4.11',
          'Accept': 'application/json, text/plain, */*',
        },
      ).timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
        return (loaded: false, incidents: const <TrafficIncident>[]);
      }
      final raw = utf8.decode(resp.bodyBytes, allowMalformed: true);
      return (loaded: true, incidents: parseMobilitatJson(raw));
    } catch (_) {
      return (loaded: false, incidents: const <TrafficIncident>[]);
    }
  }

  Future<({bool loaded, bool isOpen})> _fetchFgcCremalleraFeed() async {
    try {
      final resp = await http.get(
        Uri.parse(_fgcNuriaUrl),
        headers: const {
          'User-Agent': 'COTA-Snow-App/1.4.11',
          'Accept': 'application/json, text/plain, */*',
        },
      ).timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
        return (loaded: false, isOpen: true);
      }
      final raw = utf8.decode(resp.bodyBytes, allowMalformed: true);
      return parseFgcCremalleraJson(raw);
    } catch (_) {
      return (loaded: false, isOpen: true);
    }
  }

  static bool _isCataloniaResort(Resort resort) {
    final loc = resort.location.toLowerCase();
    return loc.contains('lleida') ||
        loc.contains('girona') ||
        loc.contains('barcelona') ||
        loc.contains('tarragona');
  }

  static bool _roadKeyMatches(String roadKey, List<String> incidentKeys) {
    if (roadKey.isEmpty) return false;
    for (final k in incidentKeys) {
      if (k == roadKey) return true;
      // Cubre variantes como N-330a / N-330b frente a N-330
      if (k.length == roadKey.length + 1 &&
          k.startsWith(roadKey) &&
          RegExp(r'[A-Z]$').hasMatch(k)) {
        return true;
      }
      if (roadKey.length == k.length + 1 &&
          roadKey.startsWith(k) &&
          RegExp(r'[A-Z]$').hasMatch(roadKey)) {
        return true;
      }
    }
    return false;
  }

  static bool _matchesRoadSegment(RoadAccess rd, TrafficIncident inc) {
    final codeUpper = rd.code.trim().toUpperCase();
    final rdLower = rd.name.toLowerCase();
    if (inc.source == 'mobilitat' && codeUpper == 'CG-2') {
      final incLower = inc.note.toLowerCase();
      final incIsPassOnly = (incLower.contains('puerto de envalira') ||
              incLower.contains("port d'envalira") ||
              incLower.contains('port envalira')) &&
          !incLower.contains('túnel') &&
          !incLower.contains('tunel') &&
          !incLower.contains('soldeu') &&
          !incLower.contains('grau roig') &&
          !incLower.contains('canillo') &&
          !incLower.contains('encamp');
      final rdIsTunnel = rdLower.contains('túnel') || rdLower.contains('tunel');
      if (rdIsTunnel && incIsPassOnly) return false;

      final incIsTunnelOnly = (incLower.contains('túnel') || incLower.contains('tunel')) &&
          !incLower.contains('puerto') &&
          !incLower.contains('port');
      if (!rdIsTunnel && incIsTunnelOnly) return false;
    }

    // En Baqueira Beret, Port de la Bonaigua (este de Baqueira 1500, lon >= 0.955)
    // no debe marcar como cortado el tramo oeste Vielha – Baqueira 1500.
    if (codeUpper == 'C-28' && inc.lon != null) {
      if (rdLower.contains('vielha') && inc.lon! >= 0.955) return false;
      if (rdLower.contains('bonaigua') && inc.lon! < 0.920) return false;
    }
    return true;
  }

  static double _distanceKm(double lat1, double lon1, double lat2, double lon2) {
    const earthR = 6371.0;
    final dLat = (lat2 - lat1) * math.pi / 180.0;
    final dLon = (lon2 - lon1) * math.pi / 180.0;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180.0) *
            math.cos(lat2 * math.pi / 180.0) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    return earthR * 2.0 * math.atan2(math.sqrt(a), math.sqrt(math.max(0.0, 1.0 - a)));
  }

  /// Aplica incidencias oficiales (DGT, SCT, Mobilitat Andorra y FGC Cremallera)
  /// a todos los accesos del [resort].
  void applyToResort(Resort resort, TrafficSnapshot snapshot) {
    if (!snapshot.anyLoaded) return;

    final isCatResort = _isCataloniaResort(resort);

    for (final rd in resort.roads) {
      final codeUpper = rd.code.trim().toUpperCase();

      // 1. Ferrocarril Cremallera Vall de Núria (FGC Open Data oficial)
      if (codeUpper == 'CREMALLERA') {
        if (snapshot.fgcCremalleraLoaded) {
          rd.status = snapshot.fgcCremalleraOpen ? 'open' : 'closed';
          rd.dgtLevel = snapshot.fgcCremalleraOpen ? 'verde' : 'negro';
          rd.note = snapshot.fgcCremalleraOpen
              ? 'Tren Cremallera en servicio · Acceso abierto (FGC)'
              : 'Tren Cremallera fuera de servicio · Acceso cerrado (FGC)';
          rd.source = 'fgc';
          rd.isLiveOfficial = true;
        }
        continue;
      }

      // 2. Carreteras de Andorra (Mobilitat Andorra oficial)
      if (codeUpper.startsWith('CG-') || codeUpper.startsWith('CS-')) {
        final roadKey = _normalizeRoadKey(codeUpper);
        TrafficIncident? worst;
        for (final inc in snapshot.incidents) {
          if (inc.source != 'mobilitat') continue;
          if (!_roadKeyMatches(roadKey, inc.roadKeys)) continue;
          if (!_matchesRoadSegment(rd, inc)) continue;
          if (worst == null || inc.severityRank > worst.severityRank) {
            worst = inc;
          }
        }

        if (worst != null) {
          rd.status = worst.status;
          rd.dgtLevel = worst.dgtLevel;
          rd.note = worst.note;
          rd.source = 'mobilitat';
          rd.isLiveOfficial = true;
        } else if (snapshot.mobilitatLoaded) {
          rd.status = 'open';
          rd.dgtLevel = 'verde';
          rd.note = 'Acceso abierto · Sin incidencias en Mobilitat Andorra';
          rd.source = 'mobilitat';
          rd.isLiveOfficial = true;
        }
        continue;
      }

      // 3. Carreteras de España (DGT DATEX2 y SCT Catalunya DATEX2)
      final isSctRoad = isCatResort || codeUpper == 'N-145';
      final primarySource = isSctRoad ? 'sct' : 'dgt';
      final primaryLoaded = isSctRoad ? snapshot.sctLoaded : snapshot.dgtLoaded;
      final isGenericAccess = codeUpper == 'ACCESO';
      final roadKey = _normalizeRoadKey(codeUpper);

      TrafficIncident? worst;
      for (final inc in snapshot.incidents) {
        if (inc.source == 'mobilitat' || inc.source == 'fgc') continue;
        bool matches = false;
        if (!isGenericAccess && _roadKeyMatches(roadKey, inc.roadKeys)) {
          if (!_matchesRoadSegment(rd, inc)) continue;
          if (inc.lat != null && inc.lon != null) {
            matches = _distanceKm(resort.lat, resort.lon, inc.lat!, inc.lon!) <= 35.0;
          } else {
            matches = inc.source == primarySource;
          }
        } else if (isGenericAccess && inc.lat != null && inc.lon != null) {
          matches = _distanceKm(resort.lat, resort.lon, inc.lat!, inc.lon!) <= 12.0;
        }

        if (matches && (worst == null || inc.severityRank > worst.severityRank)) {
          worst = inc;
        }
      }

      if (worst != null) {
        rd.status = worst.status;
        rd.dgtLevel = worst.dgtLevel;
        rd.note = worst.note;
        rd.source = worst.source;
        rd.isLiveOfficial = true;
      } else if (!isGenericAccess && primaryLoaded) {
        rd.status = 'open';
        rd.dgtLevel = 'verde';
        rd.note = 'Acceso abierto · Sin incidencias en ${primarySource.toUpperCase()}';
        rd.source = primarySource;
        rd.isLiveOfficial = true;
      }
    }
  }
}
