import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../models/resort.dart';

class TrafficIncident {
  final String source; // 'dgt' | 'sct'
  final List<String> roadKeys; // Códigos normalizados sin guiones ni espacios, ej. 'A136'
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
  final List<TrafficIncident> incidents;
  final DateTime fetchedAt;

  const TrafficSnapshot({
    required this.dgtLoaded,
    required this.sctLoaded,
    required this.incidents,
    required this.fetchedAt,
  });

  bool get anyLoaded => dgtLoaded || sctLoaded;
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
  final roadRe = RegExp(
    r'<(?:[a-zA-Z0-9_]+:)?(?:roadName|roadNumber)(?:\s[^>]*)?>([^<]+)</(?:[a-zA-Z0-9_]+:)?(?:roadName|roadNumber)>',
  );
  final latRe = RegExp(r'<(?:[a-zA-Z0-9_]+:)?latitude>([^<]+)</(?:[a-zA-Z0-9_]+:)?latitude>');
  final lonRe = RegExp(r'<(?:[a-zA-Z0-9_]+:)?longitude>([^<]+)</(?:[a-zA-Z0-9_]+:)?longitude>');
  final commentRe = RegExp(
    r'<(?:[a-zA-Z0-9_]+:)?value[^>]*>([^<]+)</(?:[a-zA-Z0-9_]+:)?value>',
  );

  final results = <TrafficIncident>[];

  for (final m in recordRe.allMatches(xml)) {
    final block = m.group(1) ?? '';
    if (block.isEmpty) continue;
    final lower = block.toLowerCase();

    final isClosed = lower.contains('roadclosed') ||
        lower.contains('carriagewayclosed') ||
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
    for (final rm in roadRe.allMatches(block)) {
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
      defaultNote = 'Uso obligatorio de cadenas o neumáticos de invierno (${req.source.toUpperCase()})';
    } else {
      status = 'caution';
      dgtLevel = 'amarillo';
      defaultNote = 'Precaución por nieve o hielo en la calzada (${req.source.toUpperCase()})';
    }

    String? bestComment;
    for (final cm in commentRe.allMatches(block)) {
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

  TrafficSnapshot? _cached;

  Future<TrafficSnapshot> fetchSnapshot({bool forceRefresh = false}) async {
    final now = DateTime.now();
    if (!forceRefresh &&
        _cached != null &&
        now.difference(_cached!.fetchedAt) < const Duration(minutes: 5)) {
      return _cached!;
    }

    final dgtFuture = _fetchFeed(_dgtUrl, 'dgt');
    final sctFuture = _fetchFeed(_sctUrl, 'sct');
    final dgtRes = await dgtFuture;
    final sctRes = await sctFuture;

    if (!dgtRes.loaded && !sctRes.loaded && _cached != null) {
      return _cached!;
    }

    final snap = TrafficSnapshot(
      dgtLoaded: dgtRes.loaded,
      sctLoaded: sctRes.loaded,
      incidents: [...dgtRes.incidents, ...sctRes.incidents],
      fetchedAt: DateTime.now(),
    );
    if (snap.anyLoaded) {
      _cached = snap;
    }
    return snap;
  }

  Future<({bool loaded, List<TrafficIncident> incidents})> _fetchFeed(
    String url,
    String source,
  ) async {
    try {
      final resp = await http.get(
        Uri.parse(url),
        headers: const {
          'User-Agent': 'COTA-Snow-App/1.3.12',
          'Accept': 'application/xml, text/xml;q=0.9, */*;q=0.8',
        },
      ).timeout(const Duration(seconds: 12));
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

  static bool _isCataloniaResort(Resort resort) {
    final loc = resort.location.toLowerCase();
    return loc.contains('lleida') ||
        loc.contains('girona') ||
        loc.contains('barcelona') ||
        loc.contains('tarragona');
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

  /// Aplica incidencias oficiales DGT/SCT a los accesos del [resort].
  /// Las vías sin cobertura DGT/SCT (p. ej. CG-* o Cremallera) mantienen su estimación meteo.
  void applyToResort(Resort resort, TrafficSnapshot snapshot) {
    if (!snapshot.anyLoaded) return;

    final isCat = _isCataloniaResort(resort);
    final primarySource = isCat ? 'sct' : 'dgt';
    final primaryLoaded = isCat ? snapshot.sctLoaded : snapshot.dgtLoaded;

    for (final rd in resort.roads) {
      final codeUpper = rd.code.trim().toUpperCase();
      if (codeUpper.startsWith('CG-') || codeUpper == 'CREMALLERA') {
        continue;
      }

      final isGenericAccess = codeUpper == 'ACCESO';
      final roadKey = _normalizeRoadKey(codeUpper);

      TrafficIncident? worst;
      for (final inc in snapshot.incidents) {
        bool matches = false;
        if (!isGenericAccess && roadKey.isNotEmpty && inc.roadKeys.contains(roadKey)) {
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