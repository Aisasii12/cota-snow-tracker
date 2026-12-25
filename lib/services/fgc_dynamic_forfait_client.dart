import 'dart:convert';
import 'package:http/http.dart' as http;

class FgcLiveForfaitResult {
  final Map<String, double> tiers;
  final String targetDateIso;
  final String source;

  const FgcLiveForfaitResult({
    required this.tiers,
    required this.targetDateIso,
    required this.source,
  });
}

/// Consulta los precios dinámicos diarios directamente a Axess Webshop
/// (`ecommerce.pirineu365.cat`) desde el dispositivo del usuario.
/// Descubre los enlaces de "Forfait 1 día" al vuelo desde la página Filter
/// de cada estación para resistir cambios de IDs o campañas temporales (p. ej. Nadal).
class FgcDynamicForfaitClient {
  static const String _baseHost = 'https://ecommerce.pirineu365.cat';
  static const String _ua =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';
  static const Duration _cacheTtl = Duration(minutes: 30);

  static const Map<String, String> _filterUuids = {
    'boi-taull': '6cbdc07d-1f18-4863-b1fb-059ed73b5ac9',
    'espot-esqui': '6b397244-5721-4e53-9a86-d5b83a7eca8c',
    'la-molina': '11ef737e-8dca-4e1d-b309-216f17653412',
    'port-aine': 'd544ff4d-4681-4c71-bfd6-3839533d3f07',
    'vallter-2000': 'a097f625-ee0c-4b13-abe2-4f5ab59c6051',
  };

  static final Map<String, _CacheEntry> _cache = {};
  static final Map<String, Future<FgcLiveForfaitResult?>> _inFlight = {};

  static List<String> get supportedResortIds => _filterUuids.keys.toList();

  static bool supportsResort(String resortId) =>
      _filterUuids.containsKey(resortId);

  static Future<FgcLiveForfaitResult?> fetchForResort({
    required String resortId,
    required DateTime targetDate,
    bool forceRefresh = false,
  }) {
    final uuid = _filterUuids[resortId];
    if (uuid == null) return Future.value(null);

    final targetIso = _formatIso(targetDate);
    final cacheKey = '$resortId::$targetIso';

    if (!forceRefresh) {
      final cached = _cache[cacheKey];
      if (cached != null && DateTime.now().difference(cached.fetchedAt) < _cacheTtl) {
        return Future.value(cached.result);
      }
    }

    final existing = _inFlight[cacheKey];
    if (existing != null && !forceRefresh) return existing;

    final future = _fetchInternal(
      uuid: uuid,
      targetIso: targetIso,
    ).then((res) {
      if (res != null) {
        _cache[cacheKey] = _CacheEntry(res, DateTime.now());
      }
      _inFlight.remove(cacheKey);
      return res;
    }).catchError((_) {
      _inFlight.remove(cacheKey);
      return null;
    });

    _inFlight[cacheKey] = future;
    return future;
  }

  static Future<FgcLiveForfaitResult?> _fetchInternal({
    required String uuid,
    required String targetIso,
  }) async {
    final cookies = <String, String>{};
    final filterUrl = '$_baseHost/es/Products/Tickets/Filter/$uuid';

    final filterResp = await http
        .get(Uri.parse(filterUrl), headers: _headers(cookies))
        .timeout(const Duration(seconds: 8));
    if (filterResp.statusCode != 200) return null;
    _captureCookies(filterResp.headers['set-cookie'], cookies);

    final candidates = _discoverOneDayLinks(filterResp.body);
    if (candidates.isEmpty) return null;

    // Prioriza los productos dinámicos (/Date/...) antes que los fijos (/Quantity/...)
    candidates.sort((a, b) {
      final aDate = a.contains('/Date/') ? 0 : 1;
      final bDate = b.contains('/Date/') ? 0 : 1;
      return aDate.compareTo(bDate);
    });

    for (final path in candidates) {
      final productUrl = path.startsWith('http') ? path : '$_baseHost$path';
      final pageResp = await http
          .get(
            Uri.parse(productUrl),
            headers: _headers(cookies, referer: filterUrl),
          )
          .timeout(const Duration(seconds: 8));
      if (pageResp.statusCode != 200) continue;
      _captureCookies(pageResp.headers['set-cookie'], cookies);

      final html = pageResp.body;
      final productList = _extractJsonArrayAfter(html, 'ProductList:');
      if (productList == null || productList.isEmpty) continue;

      final divisor = _extractDivisor(html);
      final subIdToTier = <int, String>{};
      final baseTiers = <String, double>{};

      for (final raw in productList) {
        if (raw is! Map) continue;
        final name = raw['Name']?.toString() ?? '';
        final tier = normalizeTierName(name);
        if (tier == null) continue;

        final subId = _asInt(raw['SubProductIdentifier']);
        if (subId != null) subIdToTier[subId] = tier;

        final priceRaw = _asNum(raw['Price']);
        if (priceRaw != null && priceRaw > 0) {
          baseTiers[tier] = _round2(priceRaw / divisor);
        }
      }

      // Si es producto con calendario dinámico (CheckDateLink), consulta la fecha exacta
      final checkDateMatch =
          RegExp(r"CheckDateLink\s*:\s*'([^']+)'").firstMatch(html);
      if (checkDateMatch != null) {
        final checkPath = checkDateMatch.group(1)!;
        final checkUrl =
            checkPath.startsWith('http') ? checkPath : '$_baseHost$checkPath';

        final postResp = await http
            .post(
              Uri.parse(checkUrl),
              headers: {
                ..._headers(cookies, referer: productUrl),
                'X-Requested-With': 'XMLHttpRequest',
                'Content-Type':
                    'application/x-www-form-urlencoded; charset=UTF-8',
              },
              body: {'from': targetIso, 'to': targetIso},
            )
            .timeout(const Duration(seconds: 8));

        if (postResp.statusCode == 200 &&
            postResp.body.trimLeft().startsWith('[')) {
          final days = jsonDecode(postResp.body);
          if (days is List) {
            final dynamicTiers = _parseDayTariffList(
              days: days,
              targetIso: targetIso,
              subIdToTier: subIdToTier,
              divisor: divisor,
            );
            if (dynamicTiers.isNotEmpty) {
              return FgcLiveForfaitResult(
                tiers: dynamicTiers,
                targetDateIso: targetIso,
                source: 'ecommerce.pirineu365.cat',
              );
            }
          }
        }
        // Si este producto /Date/ no tiene stock/fecha (p. ej. campaña Navidad ya caducada),
        // continúa al siguiente candidato (p. ej. /Quantity/ normal).
        continue;
      }

      if (baseTiers.isNotEmpty) {
        return FgcLiveForfaitResult(
          tiers: baseTiers,
          targetDateIso: targetIso,
          source: 'ecommerce.pirineu365.cat',
        );
      }
    }
    return null;
  }

  static List<String> _discoverOneDayLinks(String html) {
    final re = RegExp(
      r'<a[^>]+href="([^"]*Products/Tickets/(?:Date|Quantity)/[^"]+)"',
      caseSensitive: false,
    );
    final seen = <String>{};
    final out = <String>[];

    for (final m in re.allMatches(html)) {
      final href = m.group(1) ?? '';
      if (href.isEmpty || seen.contains(href)) continue;

      final start = (m.start - 900).clamp(0, m.start);
      final snippet = _decodeBasicEntities(
        html.substring(start, m.start).replaceAll(RegExp(r'<[^>]+>'), ' '),
      ).replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

      // Recorta a los últimos 140 caracteres antes del botón "Compra" (la tarjeta actual)
      final cardText = snippet.length > 140
          ? snippet.substring(snippet.length - 140)
          : snippet;

      final isOneDay = cardText.contains('forfait 1 d') ||
          cardText.contains('forfet 1 d');
      final isExcluded = cardText.contains('numerosa') ||
          cardText.contains('monoparental') ||
          cardText.contains('pack familiar') ||
          cardText.contains('regala') ||
          cardText.contains('debutant') ||
          cardText.contains('tarde') ||
          cardText.contains('tarda') ||
          cardText.contains('temporada') ||
          cardText.contains('seguro') ||
          cardText.contains('assegur') ||
          cardText.contains('club') ||
          cardText.contains('trineo') ||
          cardText.contains('alp2500') ||
          cardText.contains('2 d');

      if (isOneDay && !isExcluded) {
        seen.add(href);
        out.add(href);
      }
    }
    return out;
  }

  static Map<String, double> _parseDayTariffList({
    required List<dynamic> days,
    required String targetIso,
    required Map<int, String> subIdToTier,
    required double divisor,
  }) {
    for (final item in days) {
      if (item is! Map) continue;
      final d = item['Date']?.toString() ?? '';
      if (!d.startsWith(targetIso)) continue;

      final contingent = item['Contingent'] == true;
      final available = _asInt(item['Available']) ?? 0;
      if (contingent && available <= 0) return {};

      final tariffList = item['TariffList'];
      if (tariffList is! List) return {};

      final tiers = <String, double>{};
      for (final t in tariffList) {
        if (t is! Map) continue;
        final subId = _asInt(t['SubProductIdentifier']);
        final priceRaw = _asNum(t['Price']);
        final tier = subId != null ? subIdToTier[subId] : null;
        if (tier != null && priceRaw != null && priceRaw > 0) {
          tiers[tier] = _round2(priceRaw / divisor);
        }
      }
      return tiers;
    }
    return {};
  }

  static List<dynamic>? _extractJsonArrayAfter(String text, String marker) {
    final idx = text.indexOf(marker);
    if (idx < 0) return null;
    final start = text.indexOf('[', idx + marker.length);
    if (start < 0) return null;

    var depth = 0;
    var inStr = false;
    var escaped = false;

    for (var i = start; i < text.length; i++) {
      final ch = text.codeUnitAt(i);
      if (inStr) {
        if (escaped) {
          escaped = false;
        } else if (ch == 92) {
          escaped = true;
        } else if (ch == 34) {
          inStr = false;
        }
      } else {
        if (ch == 34) {
          inStr = true;
        } else if (ch == 91) {
          depth++;
        } else if (ch == 93) {
          depth--;
          if (depth == 0) {
            try {
              final decoded = jsonDecode(text.substring(start, i + 1));
              return decoded is List ? decoded : null;
            } catch (_) {
              return null;
            }
          }
        }
      }
    }
    return null;
  }

  static double _extractDivisor(String html) {
    final m = RegExp(r"NumberDivisor\s*:\s*'?(\d+)'?").firstMatch(html);
    final parsed = m != null ? double.tryParse(m.group(1)!) : null;
    return (parsed != null && parsed > 0) ? parsed : 100.0;
  }

  static String? normalizeTierName(String rawName) {
    final s = rawName.toLowerCase();
    if (s.contains('adult')) return 'adulto';
    if (s.contains('joven') || s.contains('jove')) return 'joven';
    if (s.contains('infantil') || s.contains('infant')) return 'infantil';
    if (s.contains('menor')) return 'menor';
    if (s.contains('veterano ii') ||
        s.contains('veterà ii') ||
        s.contains('+70') ||
        s.contains('+75') ||
        s.contains('mayores de 70') ||
        s.contains('mayores de 75') ||
        s.contains('més de 70') ||
        s.contains('més de 75')) {
      return 'veterano ii';
    }
    if (s.contains('veterano') || s.contains('veterà')) return 'veterano i';
    return null;
  }

  static void _captureCookies(String? setCookie, Map<String, String> jar) {
    if (setCookie == null || setCookie.isEmpty) return;
    final parts = setCookie.split(RegExp(r',\s*(?=[A-Za-z0-9_\-\.]+=)'));
    for (final p in parts) {
      final kv = p.split(';').first.trim();
      final eq = kv.indexOf('=');
      if (eq > 0) {
        jar[kv.substring(0, eq).trim()] = kv.substring(eq + 1).trim();
      }
    }
  }

  static Map<String, String> _headers(
    Map<String, String> cookies, {
    String? referer,
  }) {
    final h = <String, String>{
      'User-Agent': _ua,
      'Accept-Language': 'es-ES,es;q=0.9',
    };
    if (cookies.isNotEmpty) {
      h['Cookie'] = cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
    }
    if (referer != null) {
      h['Referer'] = referer;
    }
    return h;
  }

  static String _decodeBasicEntities(String s) => s
      .replaceAll('&#237;', 'í')
      .replaceAll('&#233;', 'é')
      .replaceAll('&#225;', 'á')
      .replaceAll('&#243;', 'ó')
      .replaceAll('&#250;', 'ú')
      .replaceAll('&#252;', 'ü')
      .replaceAll('&#232;', 'è')
      .replaceAll('&nbsp;', ' ');

  static String _formatIso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static int? _asInt(dynamic v) =>
      v is int ? v : (v is num ? v.toInt() : int.tryParse(v?.toString() ?? ''));

  static double? _asNum(dynamic v) =>
      v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '');

  static double _round2(double v) => (v * 100).round() / 100.0;
}

class _CacheEntry {
  final FgcLiveForfaitResult result;
  final DateTime fetchedAt;
  const _CacheEntry(this.result, this.fetchedAt);
}