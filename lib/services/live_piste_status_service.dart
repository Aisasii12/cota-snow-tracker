import 'dart:convert';
import 'package:http/http.dart' as http;
import 'infonieve_service.dart';

class LivePisteLiftReport {
  final String resortId;
  final String source;

  /// Normalized piste name -> true (open) / false (closed).
  final Map<String, bool> pistes;

  /// Normalized lift name -> true (open) / false (closed).
  final Map<String, bool> lifts;

  /// Optional real lift closing times (normalized lift name -> 'HH:mm').
  final Map<String, String> liftClosingTimes;

  /// When true (e.g. Masella infoneu), only OPEN pistes/lifts are listed by the
  /// source, so any unmatched named item is genuinely closed.
  final bool openListOnly;

  /// Optional exact item-level official counts when the source provides a clean,
  /// complete list of pistes and lifts separately (e.g. FGC Open Data, Spotlio, Candanchú).
  final int? officialPistesOpen;
  final int? officialPistesTotal;
  final int? officialLiftsOpen;
  final int? officialLiftsTotal;

  final DateTime fetchedAt;

  const LivePisteLiftReport({
    required this.resortId,
    required this.source,
    required this.pistes,
    required this.lifts,
    this.liftClosingTimes = const {},
    this.openListOnly = false,
    this.officialPistesOpen,
    this.officialPistesTotal,
    this.officialLiftsOpen,
    this.officialLiftsTotal,
    required this.fetchedAt,
  });

  bool get hasPistes => pistes.isNotEmpty;
  bool get hasLifts => lifts.isNotEmpty;
}

/// Fetches real-time per-piste and per-lift open/closed statuses directly from
/// official Spanish & Andorran resort APIs and live snow report pages.
class LivePisteStatusService {
  static const String _ua =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  static const Duration _cacheTtl = Duration(minutes: 5);

  static const Map<int, String> _fgcBunitToResortId = {
    15: 'la-molina',
    16: 'vall-de-nuria',
    17: 'vallter-2000',
    18: 'espot-esqui',
    19: 'port-aine',
    20: 'boi-taull',
  };

  static const Set<String> _fgcResortIds = {
    'la-molina',
    'vall-de-nuria',
    'vallter-2000',
    'espot-esqui',
    'port-aine',
    'boi-taull',
  };

  /// True si la estación tiene feed oficial FGC Open Data con listado real de pistas/remontes.
  static bool isFgcResort(String resortId) => _fgcResortIds.contains(resortId);

  static const Map<String, String> _grandvaliraUrls = {
    'grandvalira': 'https://www.grandvalira.com/es/estacion/estado-pistas',
    'ordino-arcalis': 'https://www.ordinoarcalis.com/es/estacion/estado-pistas',
    'pal-arinsal': 'https://www.palarinsal.com/es/estacion/parte-nieve',
  };

  static const Set<String> _aramonSlugs = {
    'formigal-panticosa',
    'cerler',
    'javalambre',
    'valdelinares',
  };

  final Map<String, LivePisteLiftReport> _cache = {};
  final Map<String, Future<LivePisteLiftReport?>> _inFlight = {};
  DateTime? _fgcBatchFetchedAt;

  /// Normalizes a piste or lift name for cross-source matching against OSM names.
  static String normalizeName(String raw, {bool isLift = false}) {
    var s = InfonieveService.decodeHtml(raw).trim().toLowerCase();
    if (s.isEmpty) return '';

    const accents = {
      'á': 'a', 'à': 'a', 'ä': 'a', 'â': 'a',
      'é': 'e', 'è': 'e', 'ë': 'e', 'ê': 'e',
      'í': 'i', 'ì': 'i', 'ï': 'i', 'î': 'i',
      'ó': 'o', 'ò': 'o', 'ö': 'o', 'ô': 'o',
      'ú': 'u', 'ù': 'u', 'ü': 'u', 'û': 'u',
      'ñ': 'n', 'ç': 'c', '·': ' ',
    };
    final sb = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      final ch = s[i];
      sb.write(accents[ch] ?? ch);
    }
    s = sb.toString();

    // Remove parenthetical annotations like "(1600)" or "(sector)"
    s = s.replaceAll(RegExp(r'\([^)]*\)'), ' ').trim();

    if (isLift) {
      final prefixRe = RegExp(
        r'^(?:tsd\d*|tsf\d*|tsb\d*|ts\d*|tcb\d*|tc\d*|tks\d*|tq\d*|tk\d*|'
        r'tg\d*|ct\d*|cm\d*|alf\.?|alfombra|'
        r'telecadira|telesilla|telecabina|teleferico|teleferic|'
        r'telesqui|teleesqui|cinta\s+transportadora|cinta|tapiz|'
        r'remonte|remuntador|funicamp|funitel|telecuerda|telecorda)\b\.?\s*',
      );
      s = s.replaceFirst(prefixRe, '').trim();
      s = s.replaceFirst(prefixRe, '').trim();
    }

    s = s.replaceAll(RegExp(r"['’`´\-_/.,:;]+"), ' ');

    const roman = {'iv': '4', 'iii': '3', 'ii': '2', 'i': '1', 'v': '5'};
    const stopWords = {
      'el', 'la', 'l', 'els', 'les', 'lo', 'los', 'las',
      'de', 'del', 'dels', 'd', 'a', 'al', 'en', 'pista',
    };

    final tokens = <String>[];
    for (final rawTok in s.split(RegExp(r'\s+'))) {
      if (rawTok.isEmpty) continue;
      final tok = roman[rawTok] ?? rawTok;
      if (stopWords.contains(tok)) continue;
      tokens.add(tok);
    }
    return tokens.join(' ');
  }

  /// Matches an OSM piste or lift name against a normalized live status map.
  static bool? matchStatus(
    String osmName,
    Map<String, bool> liveMap, {
    bool isLift = false,
  }) {
    final key = matchKey(osmName, liveMap.keys, isLift: isLift);
    return key != null ? liveMap[key] : null;
  }

  /// Matches an OSM piste or lift name against normalized keys and returns the best key.
  static String? matchKey(
    String osmName,
    Iterable<String> keys, {
    bool isLift = false,
  }) {
    final nk = normalizeName(osmName, isLift: isLift);
    if (nk.isEmpty) return null;

    String? compactHit;
    String? baseHit;
    final compact = nk.replaceAll(' ', '');
    final nkBase = nk.replaceFirst(RegExp(r'\s+[12]$'), '');

    for (final k in keys) {
      if (k == nk) return k;
      if (compactHit == null && k.replaceAll(' ', '') == compact) {
        compactHit = k;
      }
      if (baseHit == null && nkBase.length >= 4) {
        final kBase = k.replaceFirst(RegExp(r'\s+[12]$'), '');
        if (kBase == nkBase) {
          baseHit = k;
        }
      }
    }
    if (compactHit != null) return compactHit;
    if (baseHit != null) return baseHit;

    // Fuzzy token overlap (handles singular/plural like "Prat dels Clots" vs "Prats dels Clots")
    final nkTokens = nk.split(' ').where((t) => t.isNotEmpty).toSet();
    if (nkTokens.isEmpty) return null;

    String? bestKey;
    double bestScore = 0.0;
    for (final k in keys) {
      final kt = k.split(' ').where((t) => t.isNotEmpty).toSet();
      if (kt.isEmpty) continue;
      int matched = 0;
      for (final t1 in nkTokens) {
        if (kt.contains(t1)) {
          matched++;
          continue;
        }
        if (t1.length >= 4) {
          final s1 = t1.endsWith('s') ? t1.substring(0, t1.length - 1) : t1;
          final hit = kt.any((t2) {
            if (t2.length < 4) return false;
            final s2 = t2.endsWith('s') ? t2.substring(0, t2.length - 1) : t2;
            return s1 == s2;
          });
          if (hit) matched++;
        }
      }
      final denom = nkTokens.length > kt.length ? nkTokens.length : kt.length;
      final score = matched / denom;
      if (score > bestScore && score >= 0.75) {
        bestScore = score;
        bestKey = k;
      }
    }
    return bestKey;
  }

  Future<LivePisteLiftReport?> fetchForResort(
    String resortId, {
    bool forceRefresh = false,
  }) {
    final now = DateTime.now();
    if (!forceRefresh) {
      final cached = _cache[resortId];
      if (cached != null && now.difference(cached.fetchedAt) < _cacheTtl) {
        return Future.value(cached);
      }
    }

    final existing = _inFlight[resortId];
    if (existing != null && !forceRefresh) return existing;

    final future = _fetchInternal(resortId, forceRefresh: forceRefresh).then((res) {
      if (res != null) {
        _cache[resortId] = res;
      }
      _inFlight.remove(resortId);
      return res;
    }).catchError((_) {
      _inFlight.remove(resortId);
      return _cache[resortId];
    });

    _inFlight[resortId] = future;
    return future;
  }

  Future<String?> _getText(String url, {int timeoutSec = 12, bool acceptJson = false}) async {
    try {
      final resp = await http.get(
        Uri.parse(url),
        headers: {
          'User-Agent': _ua,
          'Accept': acceptJson
              ? 'application/json, text/plain, */*'
              : 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'es-ES,es;q=0.9,ca;q=0.8',
        },
      ).timeout(Duration(seconds: timeoutSec));
      if (resp.statusCode == 200 && resp.bodyBytes.isNotEmpty) {
        return utf8.decode(resp.bodyBytes, allowMalformed: true);
      }
    } catch (_) {}
    return null;
  }

  Future<LivePisteLiftReport?> _fetchInternal(
    String resortId, {
    required bool forceRefresh,
  }) async {
    if (_fgcResortIds.contains(resortId)) {
      return _fetchFgcResort(resortId, forceRefresh: forceRefresh);
    }
    if (resortId == 'baqueira-beret') {
      return _fetchBaqueira();
    }
    if (resortId == 'sierra-nevada') {
      return _fetchSierraNevada();
    }
    if (_grandvaliraUrls.containsKey(resortId)) {
      return _fetchGrandvaliraResort(resortId, _grandvaliraUrls[resortId]!);
    }
    if (_aramonSlugs.contains(resortId)) {
      return _fetchAramonResort(resortId);
    }
    switch (resortId) {
      case 'masella':
        return _fetchMasella();
      case 'candanchu':
        return _fetchCandanchu();
      case 'astun':
        return _fetchAstun();
      case 'alto-campoo':
        return _fetchAltoCampoo();
      case 'valdezcaray':
        return _fetchValdezcaray();
      case 'valdesqui':
        return _fetchValdesqui();
      case 'valgrande-pajares':
        return _fetchValgrandePajares();
      case 'fuentes-de-invierno':
        return _fetchFuentesDeInvierno();
      case 'port-del-comte':
        return _fetchPortDelComte();
      case 'san-isidro':
        return _fetchSanIsidro();
      case 'puerto-navacerrada':
        return _fetchPuertoNavacerrada();
      default:
        return null;
    }
  }

  // ── 1. FGC OPEN DATA (La Molina, Boí Taüll, Port Ainé, Espot, Vallter, Núria) ──

  Future<LivePisteLiftReport?> _fetchFgcResort(
    String resortId, {
    required bool forceRefresh,
  }) async {
    final now = DateTime.now();
    if (!forceRefresh &&
        _fgcBatchFetchedAt != null &&
        now.difference(_fgcBatchFetchedAt!) < _cacheTtl &&
        _cache.containsKey(resortId)) {
      return _cache[resortId];
    }

    const url =
        'https://dadesobertes.fgc.cat/api/explore/v2.1/catalog/datasets/'
        'estat-obertura-equipaments-turistics-dev/records'
        '?select=bunit,skislopes,skilifts&limit=10';
    final raw = await _getText(url, timeoutSec: 20, acceptJson: true);
    if (raw == null) return _cache[resortId];

    final parsed = parseFgcPayload(raw);
    if (parsed.isNotEmpty) {
      _fgcBatchFetchedAt = DateTime.now();
      _cache.addAll(parsed);
    }
    return parsed[resortId] ?? _cache[resortId];
  }

  static Map<String, LivePisteLiftReport> parseFgcPayload(String rawJson) {
    final out = <String, LivePisteLiftReport>{};
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return out;
      final results = decoded['results'];
      if (results is! List) return out;
      final now = DateTime.now();

      dynamic decodeMaybeString(dynamic val) {
        if (val is String && val.isNotEmpty) {
          try {
            return jsonDecode(val);
          } catch (_) {
            return null;
          }
        }
        return val;
      }

      for (final rec in results) {
        if (rec is! Map<String, dynamic>) continue;
        final bunit = decodeMaybeString(rec['bunit']);
        if (bunit is! Map) continue;
        final bunitId = bunit['id'] is int
            ? bunit['id'] as int
            : int.tryParse(bunit['id']?.toString() ?? '');
        final rid = bunitId != null ? _fgcBunitToResortId[bunitId] : null;
        if (rid == null) continue;

        final pistes = <String, bool>{};
        int fgcPistesOpen = 0;
        int fgcPistesTotal = 0;
        final slopes = decodeMaybeString(rec['skislopes']);
        if (slopes is List) {
          for (final item in slopes) {
            if (item is! Map) continue;
            final isOpen = item['is_open'] == 1 ||
                item['is_open'] == '1' ||
                item['is_open'] == true;
            final slope = item['skislope'];
            if (slope is! Map) continue;
            fgcPistesTotal++;
            if (isOpen) fgcPistesOpen++;
            final names = slope['name'];
            if (names is Map) {
              for (final lang in const ['ca', 'es', 'en']) {
                final rawName = names[lang]?.toString() ?? '';
                final nk = normalizeName(rawName, isLift: false);
                if (nk.isNotEmpty) pistes[nk] = isOpen;
              }
            }
          }
        }

        final lifts = <String, bool>{};
        final closingTimes = <String, String>{};
        int fgcLiftsOpen = 0;
        int fgcLiftsTotal = 0;
        final rawLifts = decodeMaybeString(rec['skilifts']);
        if (rawLifts is List) {
          for (final item in rawLifts) {
            if (item is! Map) continue;
            final isOpen = item['is_open'] == 1 ||
                item['is_open'] == '1' ||
                item['is_open'] == true;
            final lift = item['skilift'];
            if (lift is! Map) continue;
            fgcLiftsTotal++;
            if (isOpen) fgcLiftsOpen++;
            final sections = lift['sections'];
            if (sections is List) {
              for (final sec in sections) {
                if (sec is! Map) continue;
                final lastExit = sec['last_exit']?.toString() ?? '';
                final hhmm = lastExit.length >= 5 ? lastExit.substring(0, 5) : '';
                final names = sec['name'];
                if (names is Map) {
                  for (final lang in const ['ca', 'es', 'en']) {
                    final rawName = names[lang]?.toString() ?? '';
                    final nk = normalizeName(rawName, isLift: true);
                    if (nk.isNotEmpty) {
                      lifts[nk] = isOpen;
                      if (hhmm.contains(':')) {
                        closingTimes[nk] = hhmm;
                      }
                    }
                  }
                }
              }
            }
          }
        }

        if (pistes.isNotEmpty || lifts.isNotEmpty) {
          out[rid] = LivePisteLiftReport(
            resortId: rid,
            source: 'FGC Open Data',
            pistes: pistes,
            lifts: lifts,
            liftClosingTimes: closingTimes,
            officialPistesOpen: fgcPistesTotal > 0 ? fgcPistesOpen : null,
            officialPistesTotal: fgcPistesTotal > 0 ? fgcPistesTotal : null,
            officialLiftsOpen: fgcLiftsTotal > 0 ? fgcLiftsOpen : null,
            officialLiftsTotal: fgcLiftsTotal > 0 ? fgcLiftsTotal : null,
            fetchedAt: now,
          );
        }
      }
    } catch (_) {}
    return out;
  }

  // ── 2. BAQUEIRA BERET (Spotlio Headless JSON) ───────────────────────────────

  Future<LivePisteLiftReport?> _fetchBaqueira() async {
    const zones = ['baqueira', 'beret', 'bonaigua', 'baciver'];
    final responses = await Future.wait(
      zones.map(
        (z) => _getText(
          'https://www.baqueira.es/bb-content/headless/spotlio/$z',
          timeoutSec: 12,
          acceptJson: true,
        ),
      ),
    );
    final pistes = <String, bool>{};
    final lifts = <String, bool>{};

    for (final raw in responses) {
      if (raw == null) continue;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) continue;
        final groups = decoded['groups'];
        if (groups is! Map) continue;

        final pItems = (groups['pistas'] is Map) ? groups['pistas']['items'] : null;
        if (pItems is List) {
          for (final it in pItems) {
            if (it is! Map) continue;
            final name = it['name']?.toString() ?? '';
            final nk = normalizeName(name, isLift: false);
            if (nk.isEmpty) continue;
            final st = (it['status']?.toString() ?? '').toLowerCase();
            if (st == 'open' || st == 'close' || st == 'closed') {
              pistes[nk] = st == 'open';
            }
          }
        }

        final lItems = (groups['remontes'] is Map) ? groups['remontes']['items'] : null;
        if (lItems is List) {
          for (final it in lItems) {
            if (it is! Map) continue;
            final name = it['name']?.toString() ?? '';
            final nk = normalizeName(name, isLift: true);
            if (nk.isEmpty) continue;
            final st = (it['status']?.toString() ?? '').toLowerCase();
            if (st == 'open' || st == 'close' || st == 'closed') {
              lifts[nk] = st == 'open';
            }
          }
        }
      } catch (_) {}
    }

    if (pistes.isEmpty && lifts.isEmpty) return null;
    return LivePisteLiftReport(
      resortId: 'baqueira-beret',
      source: 'baqueira.es',
      pistes: pistes,
      lifts: lifts,
      fetchedAt: DateTime.now(),
    );
  }

  // ── 3. SIERRA NEVADA (Umbraco JSON API) ─────────────────────────────────────

  Future<LivePisteLiftReport?> _fetchSierraNevada() async {
    const url = 'https://umb.sierranevada.es/umbraco/api/parte/previsiones?culture=es';
    final raw = await _getText(url, timeoutSec: 14, acceptJson: true);
    if (raw == null) return null;
    return parseSierraNevadaPayload(raw);
  }

  static LivePisteLiftReport? parseSierraNevadaPayload(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;
      final partes = decoded['Partes'];
      if (partes is! List || partes.isEmpty) return null;
      final first = partes.first;
      if (first is! Map) return null;
      final parte = first['Parte'];
      if (parte is! Map) return null;
      final pn = parte['partenieve'];
      if (pn is! Map) return null;

      final lifts = <String, bool>{};
      final rawRemontes = pn['remontes'];
      if (rawRemontes is Map) {
        rawRemontes.forEach((_, value) {
          if (value is Map && value['@nombre'] != null) {
            final nk = normalizeName(value['@nombre'].toString(), isLift: true);
            final txt = (value['#text'] ?? value['@estado'] ?? '').toString().toLowerCase();
            if (nk.isNotEmpty && (txt == 'true' || txt == 'false')) {
              lifts[nk] = txt == 'true';
            }
          }
        });
      }

      final pistes = <String, bool>{};
      void walkPistes(dynamic node) {
        if (node is Map) {
          final nombre = node['@nombre']?.toString();
          final estado = (node['@estado'] ?? node['#text'])?.toString().toLowerCase();
          if (nombre != null && (estado == 'true' || estado == 'false')) {
            final nk = normalizeName(nombre, isLift: false);
            if (nk.isNotEmpty) {
              pistes[nk] = estado == 'true';
            }
          }
          for (final v in node.values) {
            if (v is Map || v is List) walkPistes(v);
          }
        } else if (node is List) {
          for (final item in node) {
            walkPistes(item);
          }
        }
      }

      walkPistes(pn['pistas']);

      if (pistes.isEmpty && lifts.isEmpty) return null;
      return LivePisteLiftReport(
        resortId: 'sierra-nevada',
        source: 'sierranevada.es',
        pistes: pistes,
        lifts: lifts,
        fetchedAt: DateTime.now(),
      );
    } catch (_) {
      return null;
    }
  }

  // ── 4. GRANDVALIRA RESORTS (Grandvalira, Ordino Arcalís, Pal Arinsal) ───────

  Future<LivePisteLiftReport?> _fetchGrandvaliraResort(
    String resortId,
    String url,
  ) async {
    final html = await _getText(url, timeoutSec: 18);
    if (html == null) return null;

    final pistes = <String, bool>{};
    final lifts = <String, bool>{};
    final re = RegExp(
      r'<span class="badge__label">([^<]+)</span>\s*<span[^>]*aria-label="([^"]+)"',
    );
    for (final m in re.allMatches(html)) {
      final rawName = InfonieveService.decodeHtml(m.group(1) ?? '').trim();
      final aria = InfonieveService.decodeHtml(m.group(2) ?? '').toLowerCase();
      if (rawName.isEmpty || aria.isEmpty) continue;

      final isOpen = aria.contains('abierto') ||
          aria.contains('abierta') ||
          aria.contains('obert') ||
          aria.contains('habilitado');
      final isClosed = aria.contains('cerrado') ||
          aria.contains('cerrada') ||
          aria.contains('tancat') ||
          aria.contains('mantenimiento');
      if (!isOpen && !isClosed) continue;

      if (aria.contains('pista') ||
          aria.contains('itinerario') ||
          aria.contains('freeride') ||
          aria.contains('debutantes')) {
        final nk = normalizeName(rawName, isLift: false);
        if (nk.isNotEmpty) pistes[nk] = isOpen;
      } else if (aria.contains('telesilla') ||
          aria.contains('telecabina') ||
          aria.contains('telesqu') ||
          aria.contains('tapiz') ||
          aria.contains('cinta') ||
          aria.contains('telecuerda') ||
          aria.contains('funicamp') ||
          aria.contains('funitel') ||
          aria.contains('teleferic') ||
          aria.contains('teleféric') ||
          aria.contains('remonte')) {
        final nk = normalizeName(rawName, isLift: true);
        if (nk.isNotEmpty) lifts[nk] = isOpen;
      }
    }

    if (pistes.isEmpty && lifts.isEmpty) return null;
    return LivePisteLiftReport(
      resortId: resortId,
      source: resortId == 'grandvalira'
          ? 'grandvalira.com'
          : (resortId == 'ordino-arcalis' ? 'ordinoarcalis.com' : 'palarinsal.com'),
      pistes: pistes,
      lifts: lifts,
      fetchedAt: DateTime.now(),
    );
  }

  // ── 5. ARAMÓN (Formigal-Panticosa, Cerler, Javalambre, Valdelinares) ────────

  Future<LivePisteLiftReport?> _fetchAramonResort(String slug) async {
    final html = await _getText(
      'https://www.aramon.com/$slug/partes/parteNieve',
      timeoutSec: 18,
    );
    if (html == null) return null;

    final pistes = <String, bool>{};
    final lifts = <String, bool>{};
    final re = RegExp(
      r'<span class="score-item__text">([^<]+)</span>\s*<div class="tag-legend tag-legend--([^"\s]+)"',
    );
    for (final m in re.allMatches(html)) {
      final status = (m.group(2) ?? '').toLowerCase();
      if (status != 'open' &&
          status != 'close' &&
          status != 'process' &&
          status != 'warning') {
        continue;
      }
      final rawName = InfonieveService.decodeHtml(m.group(1) ?? '').trim();
      if (rawName.isEmpty) continue;
      final isOpen = status == 'open';

      final np = normalizeName(rawName, isLift: false);
      if (np.isNotEmpty) pistes[np] = isOpen;
      final nl = normalizeName(rawName, isLift: true);
      if (nl.isNotEmpty) lifts[nl] = isOpen;
    }

    if (pistes.isEmpty && lifts.isEmpty) return null;
    return LivePisteLiftReport(
      resortId: slug,
      source: 'aramon.com',
      pistes: pistes,
      lifts: lifts,
      fetchedAt: DateTime.now(),
    );
  }

  // ── 6. MASELLA (Infoneu HTML — lists open pistes & open lifts) ──────────────

  Future<LivePisteLiftReport?> _fetchMasella() async {
    final html = await _getText('https://www.masella.com/es/infoneu', timeoutSec: 12);
    if (html == null) return null;

    final splitIdx = html.toLowerCase().indexOf('remontes en funcionamiento');
    final pHtml = splitIdx >= 0 ? html.substring(0, splitIdx) : html;
    final lHtml = splitIdx >= 0 ? html.substring(splitIdx) : '';

    final pistes = <String, bool>{};
    for (final m in RegExp(r'<span class="color_00[1-4]">([^<]+)</span>').allMatches(pHtml)) {
      final nk = normalizeName(m.group(1) ?? '', isLift: false);
      if (nk.isNotEmpty) pistes[nk] = true;
    }

    final lifts = <String, bool>{};
    for (final m in RegExp(r'-->\s*([^<]+?)\s*</p>').allMatches(lHtml)) {
      final nk = normalizeName(m.group(1) ?? '', isLift: true);
      if (nk.isNotEmpty) lifts[nk] = true;
    }

    if (pistes.isEmpty && lifts.isEmpty) return null;
    return LivePisteLiftReport(
      resortId: 'masella',
      source: 'masella.com',
      pistes: pistes,
      lifts: lifts,
      openListOnly: true,
      fetchedAt: DateTime.now(),
    );
  }

  // ── 7. CANDANCHÚ (Official estado.json) ─────────────────────────────────────

  Future<LivePisteLiftReport?> _fetchCandanchu() async {
    final raw = await _getText(
      'https://candanchu.com/data/estado.json',
      timeoutSec: 12,
      acceptJson: true,
    );
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final pistes = <String, bool>{};
      final lifts = <String, bool>{};

      final sectores = decoded['sectores'];
      if (sectores is List) {
        for (final sec in sectores) {
          if (sec is! Map) continue;
          final rawPistas = sec['pistas'];
          if (rawPistas is! List) continue;
          for (final p in rawPistas) {
            if (p is List && p.length >= 4) {
              final nk = normalizeName(p[1]?.toString() ?? '', isLift: false);
              if (nk.isNotEmpty) pistes[nk] = p[3] == true;
            }
          }
        }
      }

      final remontes = decoded['remontes'];
      if (remontes is List) {
        for (final l in remontes) {
          if (l is List && l.length >= 4) {
            final nk = normalizeName(l[1]?.toString() ?? '', isLift: true);
            if (nk.isNotEmpty) lifts[nk] = l[3] == true;
          }
        }
      }

      if (pistes.isEmpty && lifts.isEmpty) return null;
      return LivePisteLiftReport(
        resortId: 'candanchu',
        source: 'candanchu.com',
        pistes: pistes,
        lifts: lifts,
        fetchedAt: DateTime.now(),
      );
    } catch (_) {
      return null;
    }
  }

  // ── 8. ASTÚN (Official partenieve HTML) ─────────────────────────────────────

  Future<LivePisteLiftReport?> _fetchAstun() async {
    String id = '10362';
    final mainHtml = await _getText(
      'https://tienda.astuncandanchu.com/partenieve/partenieve',
      timeoutSec: 10,
    );
    if (mainHtml != null) {
      final idM = RegExp(r'/partenieve/pistas/(\d+)').firstMatch(mainHtml);
      if (idM != null) id = idM.group(1)!;
    }

    final results = await Future.wait([
      _getText('https://tienda.astuncandanchu.com/partenieve/pistas/$id', timeoutSec: 14),
      _getText('https://tienda.astuncandanchu.com/partenieve/remontes/$id', timeoutSec: 14),
    ]);

    final rowRe = RegExp(
      r'LabDatoNom[^"]*">([^<]+)</span>\s*</td>\s*<td>\s*<span[^>]*LabDatoEstado[^"]*"[^>]*>([^<]+)</span>',
      dotAll: true,
    );

    final pistes = <String, bool>{};
    final pHtml = results[0];
    if (pHtml != null) {
      for (final m in rowRe.allMatches(pHtml)) {
        final nk = normalizeName(m.group(1) ?? '', isLift: false);
        final st = (m.group(2) ?? '').toLowerCase();
        if (nk.isNotEmpty) pistes[nk] = st.contains('abiert');
      }
    }

    final lifts = <String, bool>{};
    final lHtml = results[1];
    if (lHtml != null) {
      for (final m in rowRe.allMatches(lHtml)) {
        final nk = normalizeName(m.group(1) ?? '', isLift: true);
        final st = (m.group(2) ?? '').toLowerCase();
        if (nk.isNotEmpty) lifts[nk] = st.contains('abiert');
      }
    }

    if (pistes.isEmpty && lifts.isEmpty) return null;
    return LivePisteLiftReport(
      resortId: 'astun',
      source: 'astuncandanchu.com',
      pistes: pistes,
      lifts: lifts,
      fetchedAt: DateTime.now(),
    );
  }

  // ── 9. ALTO CAMPOO ──────────────────────────────────────────────────────────

  Future<LivePisteLiftReport?> _fetchAltoCampoo() async {
    final html = await _getText('https://altocampoo.com/parte-de-nieve/', timeoutSec: 14);
    if (html == null) return null;

    final pistes = <String, bool>{};
    final lifts = <String, bool>{};
    final re = RegExp(
      r'<span class="w-text-value">([^<]+)</span></span></span>'
      r'<div class="w-post-elm post_custom_field[^"]*">'
      r'<span class="w-post-elm-value">([^<]+)</span>',
    );
    for (final m in re.allMatches(html)) {
      final rawName = InfonieveService.decodeHtml(m.group(1) ?? '').trim();
      final st = (m.group(2) ?? '').trim().toLowerCase();
      if (rawName.isEmpty || (!st.contains('abiert') && !st.contains('cerrad'))) continue;
      final isOpen = st.contains('abiert');
      final np = normalizeName(rawName, isLift: false);
      if (np.isNotEmpty) pistes[np] = isOpen;
      final nl = normalizeName(rawName, isLift: true);
      if (nl.isNotEmpty) lifts[nl] = isOpen;
    }

    if (pistes.isEmpty && lifts.isEmpty) return null;
    return LivePisteLiftReport(
      resortId: 'alto-campoo',
      source: 'altocampoo.com',
      pistes: pistes,
      lifts: lifts,
      fetchedAt: DateTime.now(),
    );
  }

  // ── 10. VALDEZCARAY ─────────────────────────────────────────────────────────

  Future<LivePisteLiftReport?> _fetchValdezcaray() async {
    final html = await _getText('https://www.valdezcaray.es/parte-de-nieve/', timeoutSec: 14);
    if (html == null) return null;

    final splitIdx = html.indexOf('remontesDatos');
    final pHtml = splitIdx >= 0 ? html.substring(0, splitIdx) : html;
    final lHtml = splitIdx >= 0 ? html.substring(splitIdx) : '';

    final re = RegExp(
      r"<p class='nombrePista'>([^<]+)</p><span class='estadoPista[^']*'>([^<]+)</span>",
    );

    final pistes = <String, bool>{};
    for (final m in re.allMatches(pHtml)) {
      final nk = normalizeName(m.group(1) ?? '', isLift: false);
      final st = (m.group(2) ?? '').toLowerCase();
      if (nk.isNotEmpty) pistes[nk] = st.contains('abiert');
    }

    final lifts = <String, bool>{};
    for (final m in re.allMatches(lHtml)) {
      final nk = normalizeName(m.group(1) ?? '', isLift: true);
      final st = (m.group(2) ?? '').toLowerCase();
      if (nk.isNotEmpty) lifts[nk] = st.contains('abiert');
    }

    if (pistes.isEmpty && lifts.isEmpty) return null;
    return LivePisteLiftReport(
      resortId: 'valdezcaray',
      source: 'valdezcaray.es',
      pistes: pistes,
      lifts: lifts,
      fetchedAt: DateTime.now(),
    );
  }

  // ── 11. VALDESQUÍ ───────────────────────────────────────────────────────────

  Future<LivePisteLiftReport?> _fetchValdesqui() async {
    final html = await _getText('https://valdesqui.es/valdesqui-hoy/', timeoutSec: 14);
    if (html == null) return null;

    final pistes = <String, bool>{};
    final lifts = <String, bool>{};
    final re = RegExp(
      r'<span class="badge[^"]*text-white">([^<]+)</span>\s*<i class="fa (fa-times|fa-check)',
    );
    for (final m in re.allMatches(html)) {
      final rawName = InfonieveService.decodeHtml(m.group(1) ?? '').trim();
      final isOpen = m.group(2) == 'fa-check';
      if (rawName.isEmpty) continue;
      final np = normalizeName(rawName, isLift: false);
      if (np.isNotEmpty) pistes[np] = isOpen;
      final nl = normalizeName(rawName, isLift: true);
      if (nl.isNotEmpty) lifts[nl] = isOpen;
    }

    if (pistes.isEmpty && lifts.isEmpty) return null;
    return LivePisteLiftReport(
      resortId: 'valdesqui',
      source: 'valdesqui.es',
      pistes: pistes,
      lifts: lifts,
      fetchedAt: DateTime.now(),
    );
  }

  // ── 12. VALGRANDE-PAJARES ───────────────────────────────────────────────────

  Future<LivePisteLiftReport?> _fetchValgrandePajares() async {
    final html = await _getText(
      'https://www.valgrande-pajares.com/parte-de-nieve-meteo/',
      timeoutSec: 14,
    );
    if (html == null) return null;

    final pistes = <String, bool>{};
    final lifts = <String, bool>{};

    // Pistes: <td> <span style="color:..."> Name </span> </td> <td> ... m </td> <td> <span class="open|close">
    final pRe = RegExp(
      r'<td>\s*<span style="color:[^"]+">\s*([^<]+?)\s*</span>\s*</td>\s*'
      r'<td>.*?</td>\s*<td>\s*<span class="(open|close)">',
      dotAll: true,
    );
    for (final m in pRe.allMatches(html)) {
      final nk = normalizeName(m.group(1) ?? '', isLift: false);
      if (nk.isNotEmpty) pistes[nk] = m.group(2) == 'open';
    }

    // Lifts: <tr ...> <td> Telesilla ... </td> <td> TS </td> <td> <span class="open|close">
    final lRe = RegExp(
      r'<tr[^>]*>\s*<td[^>]*>\s*([^<]+?)\s*</td>\s*<td[^>]*>\s*(?:TS|TQ|TC|C|TSD|TSF)\s*</td>\s*'
      r'<td[^>]*>\s*<span class="(open|close)">',
      dotAll: true,
    );
    for (final m in lRe.allMatches(html)) {
      final nk = normalizeName(m.group(1) ?? '', isLift: true);
      if (nk.isNotEmpty) lifts[nk] = m.group(2) == 'open';
    }

    if (pistes.isEmpty && lifts.isEmpty) return null;
    return LivePisteLiftReport(
      resortId: 'valgrande-pajares',
      source: 'valgrande-pajares.com',
      pistes: pistes,
      lifts: lifts,
      fetchedAt: DateTime.now(),
    );
  }

  // ── 13. FUENTES DE INVIERNO ─────────────────────────────────────────────────

  Future<LivePisteLiftReport?> _fetchFuentesDeInvierno() async {
    final html = await _getText(
      'https://fuentesdeinvierno.com/es/2325/parte-meteorologico.html',
      timeoutSec: 12,
    );
    if (html == null) return null;

    final pistes = <String, bool>{};
    final lifts = <String, bool>{};
    final re = RegExp(
      r'<td class="parte-tit">([^<]+)</td><td class="parte-dat">.*?</td>'
      r'<td class="parte-dat">(Abierta|Cerrada|Abierto|Cerrado)',
      dotAll: true,
      caseSensitive: false,
    );
    for (final m in re.allMatches(html)) {
      final rawName = InfonieveService.decodeHtml(m.group(1) ?? '').trim();
      final isOpen = (m.group(2) ?? '').toLowerCase().startsWith('abiert');
      if (rawName.isEmpty) continue;
      final np = normalizeName(rawName, isLift: false);
      if (np.isNotEmpty) pistes[np] = isOpen;
      final nl = normalizeName(rawName, isLift: true);
      if (nl.isNotEmpty) lifts[nl] = isOpen;
    }

    if (pistes.isEmpty && lifts.isEmpty) return null;
    return LivePisteLiftReport(
      resortId: 'fuentes-de-invierno',
      source: 'fuentesdeinvierno.com',
      pistes: pistes,
      lifts: lifts,
      fetchedAt: DateTime.now(),
    );
  }

  // ── 14. PORT DEL COMTE ──────────────────────────────────────────────────────

  Future<LivePisteLiftReport?> _fetchPortDelComte() async {
    final html = await _getText('https://portdelcomte.net/pistes/', timeoutSec: 14);
    if (html == null) return null;

    final pistes = <String, bool>{};
    final pRe = RegExp(
      r'<div class="pista\s+([^"]+)">\s*<div class="pista-nombre">([^<]+)</div>',
    );
    for (final m in pRe.allMatches(html)) {
      final cls = (m.group(1) ?? '').toLowerCase();
      final nk = normalizeName(m.group(2) ?? '', isLift: false);
      if (nk.isNotEmpty) pistes[nk] = cls.contains('obert');
    }

    final lifts = <String, bool>{};
    final lRe = RegExp(
      r'<div class="remonte[^"]*">\s*<div class="remonte-nombre">([^<]+)</div>\s*'
      r'<div class="remonte-estado">.*?<span class="([^"]+)">',
      dotAll: true,
    );
    for (final m in lRe.allMatches(html)) {
      final nk = normalizeName(m.group(1) ?? '', isLift: true);
      final cls = (m.group(2) ?? '').toLowerCase();
      if (nk.isNotEmpty) lifts[nk] = cls.contains('obert');
    }

    if (pistes.isEmpty && lifts.isEmpty) return null;
    return LivePisteLiftReport(
      resortId: 'port-del-comte',
      source: 'portdelcomte.net',
      pistes: pistes,
      lifts: lifts,
      fetchedAt: DateTime.now(),
    );
  }

  // ── 15. SAN ISIDRO ──────────────────────────────────────────────────────────

  Future<LivePisteLiftReport?> _fetchSanIsidro() async {
    const sectors = ['cebolledo', 'requejines', 'riopinos', 'salencias'];
    final pages = await Future.wait(
      sectors.map(
        (s) => _getText(
          'https://www.nieveleonsanisidro.com/pistas_remontes/$s/',
          timeoutSec: 10,
        ),
      ),
    );
    final pistes = <String, bool>{};
    final lifts = <String, bool>{};
    final rowRe = RegExp(r'<tr class="(?:uno|dos)">(.*?)</tr>', dotAll: true);
    final pisteNameRe = RegExp(
      r'<span class="pista-[^"]+">\s*(?:<!--[^>]*-->\s*)?([^<]+)</span>',
      dotAll: true,
    );

    for (final html in pages) {
      if (html == null) continue;
      for (final m in rowRe.allMatches(html)) {
        final row = m.group(1) ?? '';
        final rowLower = row.toLowerCase();
        final isOpen = rowLower.contains('abierta') ||
            rowLower.contains('abierto') ||
            rowLower.contains('verde.gif') ||
            rowLower.contains('ok.gif');
        final isClosed = rowLower.contains('cerrada') ||
            rowLower.contains('cerrado') ||
            rowLower.contains('roja.gif') ||
            rowLower.contains('ko.gif');
        if (!isOpen && !isClosed) continue;

        final pm = pisteNameRe.firstMatch(row);
        if (pm != null) {
          final nk = normalizeName(pm.group(1) ?? '', isLift: false);
          if (nk.isNotEmpty) pistes[nk] = isOpen;
        } else {
          final tdM = RegExp(r'<td[^>]*>([^<]+)</td>').firstMatch(row);
          if (tdM != null) {
            final raw = tdM.group(1)!.replaceFirst(RegExp(r'^\s*\d+\.\s*'), '').trim();
            final nl = normalizeName(raw, isLift: true);
            if (nl.isNotEmpty) lifts[nl] = isOpen;
          }
        }
      }
    }

    if (pistes.isEmpty && lifts.isEmpty) return null;
    return LivePisteLiftReport(
      resortId: 'san-isidro',
      source: 'nieveleonsanisidro.com',
      pistes: pistes,
      lifts: lifts,
      fetchedAt: DateTime.now(),
    );
  }

  // ── 16. PUERTO DE NAVACERRADA ───────────────────────────────────────────────

  Future<LivePisteLiftReport?> _fetchPuertoNavacerrada() async {
    final html = await _getText(
      'https://puertonavacerrada.com/temporada/pistas-y-remontes/',
      timeoutSec: 14,
    );
    if (html == null) return null;

    final pistes = <String, bool>{};
    final lifts = <String, bool>{};
    final rowRe = RegExp(r'<tr[^>]*>(.*?)</tr>', dotAll: true);
    for (final m in rowRe.allMatches(html)) {
      final row = m.group(1) ?? '';
      if (!row.contains('celdaizqtabla')) continue;
      final isOpen = row.contains('SI.png') || row.toLowerCase().contains('>abiert');
      final isClosed = row.contains('NO.png') || row.toLowerCase().contains('>cerrad');
      if (!isOpen && !isClosed) continue;

      final cells = RegExp(r'<td[^>]*class="celdaizqtabla"[^>]*>(.*?)</td>', dotAll: true)
          .allMatches(row)
          .map((c) => InfonieveService.decodeHtml(c.group(1)!.replaceAll(RegExp(r'<[^>]+>'), ' ')).trim())
          .where((s) => s.isNotEmpty && RegExp(r'[A-Za-zÁÉÍÓÚáéíóú]').hasMatch(s))
          .toList();
      if (cells.isEmpty) continue;
      final name = cells.first;
      final np = normalizeName(name, isLift: false);
      if (np.isNotEmpty) pistes[np] = isOpen;
      final nl = normalizeName(name, isLift: true);
      if (nl.isNotEmpty) lifts[nl] = isOpen;
    }

    if (pistes.isEmpty && lifts.isEmpty) return null;
    return LivePisteLiftReport(
      resortId: 'puerto-navacerrada',
      source: 'puertonavacerrada.com',
      pistes: pistes,
      lifts: lifts,
      fetchedAt: DateTime.now(),
    );
  }
}
