import 'dart:math' as math;
import 'package:http/http.dart' as http;
import '../models/resort.dart';

class OfficialSnowReport {
  final String slug;
  final String status; // 'Abierta' | 'Cerrada'
  final String? reportDate;
  final int liftsOpen;
  final int? liftsTotal;
  final int pistesOpen;
  final int? pistesTotal;
  final double kmOpen;
  final double? kmTotal;
  final int? snowDepthMin;
  final int? snowDepthMax;
  final String? snowQuality;

  const OfficialSnowReport({
    required this.slug,
    required this.status,
    this.reportDate,
    required this.liftsOpen,
    this.liftsTotal,
    required this.pistesOpen,
    this.pistesTotal,
    required this.kmOpen,
    this.kmTotal,
    this.snowDepthMin,
    this.snowDepthMax,
    this.snowQuality,
  });
}

class HistoricalWebcamResult {
  final String imageUrl;
  final DateTime? actualTimestamp;

  const HistoricalWebcamResult({
    required this.imageUrl,
    this.actualTimestamp,
  });
}

class InfonieveService {
  static const String userAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

  static const Map<String, String> defaultHeaders = {
    'User-Agent': userAgent,
    'Referer': 'https://www.infonieve.es/',
  };

  final Map<String, ({DateTime fetchedAt, List<LiveWebcam> cams})> _webcamCache = {};
  final Map<String, HistoricalWebcamResult?> _historyCache = {};

  static String decodeHtml(String input) {
    var s = input
        .replaceAll('&aacute;', 'á')
        .replaceAll('&eacute;', 'é')
        .replaceAll('&iacute;', 'í')
        .replaceAll('&oacute;', 'ó')
        .replaceAll('&uacute;', 'ú')
        .replaceAll('&Aacute;', 'Á')
        .replaceAll('&Eacute;', 'É')
        .replaceAll('&Iacute;', 'Í')
        .replaceAll('&Oacute;', 'Ó')
        .replaceAll('&Uacute;', 'Ú')
        .replaceAll('&ntilde;', 'ñ')
        .replaceAll('&Ntilde;', 'Ñ')
        .replaceAll('&agrave;', 'à')
        .replaceAll('&egrave;', 'è')
        .replaceAll('&igrave;', 'ì')
        .replaceAll('&ograve;', 'ò')
        .replaceAll('&ugrave;', 'ù')
        .replaceAll('&uuml;', 'ü')
        .replaceAll('&Uuml;', 'Ü')
        .replaceAll('&ccedil;', 'ç')
        .replaceAll('&Ccedil;', 'Ç')
        .replaceAll('&middot;', '·')
        .replaceAll('&ordm;', 'º')
        .replaceAll('&deg;', '°')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&acute;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&#039;', "'")
        .replaceAll('&rsquo;', "'")
        .replaceAll('&lsquo;', "'")
        .replaceAll('&nbsp;', ' ');

    s = s.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '');
      return code != null ? String.fromCharCode(code) : m.group(0)!;
    });
    return s.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String _stripTags(String html) =>
      decodeHtml(html.replaceAll(RegExp(r'<[^>]+>'), ' '));

  static DateTime? _parseTimestampFromUrl(String url) {
    // Matches _2026-12-20-22-30- or _2026-12-20-12-
    final mFull = RegExp(r'_(\d{4})-(\d{2})-(\d{2})-(\d{2})-(\d{2})-').firstMatch(url);
    if (mFull != null) {
      return DateTime(
        int.parse(mFull.group(1)!),
        int.parse(mFull.group(2)!),
        int.parse(mFull.group(3)!),
        int.parse(mFull.group(4)!),
        int.parse(mFull.group(5)!),
      );
    }
    final mHour = RegExp(r'_(\d{4})-(\d{2})-(\d{2})-(\d{2})-').firstMatch(url);
    if (mHour != null) {
      return DateTime(
        int.parse(mHour.group(1)!),
        int.parse(mHour.group(2)!),
        int.parse(mHour.group(3)!),
        int.parse(mHour.group(4)!),
      );
    }
    return null;
  }

  /// Fetches live official snow reports for Spain and Andorra in one request.
  Future<Map<String, OfficialSnowReport>> fetchSnowReports() async {
    final uri = Uri.parse('https://www.infonieve.es/parte-de-nieve/espana/');
    try {
      final resp = await http
          .get(uri, headers: defaultHeaders)
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return {};

      final html = resp.body;
      final results = <String, OfficialSnowReport>{};

      final rowRegex = RegExp(
        r'<div class="tr">(.*?)<a class="td tdxgo"',
        dotAll: true,
      );

      for (final m in rowRegex.allMatches(html)) {
        final chunk = m.group(1) ?? '';
        final slugMatch = RegExp(r'estacion-esqui/([a-z0-9\-]+)/parte-de-nieve/').firstMatch(chunk);
        if (slugMatch == null) continue;
        final slug = slugMatch.group(1)!;
        if (results.containsKey(slug)) continue;

        final tdx1 = RegExp(r'<a class="td tdx1[^"]*"[^>]*>(.*?)</a>', dotAll: true).firstMatch(chunk)?.group(1) ?? '';
        final tdx2 = RegExp(r'<a class="td tdx2[^"]*"[^>]*>(.*?)</a>', dotAll: true).firstMatch(chunk)?.group(1) ?? '';
        final tdx3 = RegExp(r'<a class="td tdx3[^"]*"[^>]*>(.*?)</a>', dotAll: true).firstMatch(chunk)?.group(1) ?? '';
        final tdx4 = RegExp(r'<a class="td tdx4[^"]*"[^>]*>(.*?)</a>', dotAll: true).firstMatch(chunk)?.group(1) ?? '';
        final tdx5 = RegExp(r'<a class="td tdx5[^"]*"[^>]*>(.*?)</a>', dotAll: true).firstMatch(chunk)?.group(1) ?? '';
        final tdx6 = RegExp(r'<a class="td tdx6[^"]*"[^>]*>(.*?)</a>', dotAll: true).firstMatch(chunk)?.group(1) ?? '';

        // Report date
        String? reportDate;
        final dateMatch = RegExp(r'Parte del\s*</span>\s*([^<]+)', caseSensitive: false).firstMatch(tdx1);
        if (dateMatch != null) {
          reportDate = decodeHtml(dateMatch.group(1)!);
        }

        // Status
        final statusTitle = RegExp(r'title="([^"]+)"').allMatches(tdx2).lastOrNull?.group(1) ?? '';
        final statusLower = statusTitle.toLowerCase();
        final status = statusLower.contains('abierta')
            ? 'Abierta'
            : (statusLower.contains('cerrada') ? 'Cerrada' : 'Cerrada');

        // Helper for open/total numeric cells
        (double, double?) parsePair(String cellHtml) {
          final txt = _stripTags(cellHtml).replaceAll(',', '.');
          final pair = RegExp(r'([\d.]+|-)\s*/\s*([\d.]+)').firstMatch(txt);
          if (pair != null) {
            final openVal = pair.group(1) == '-' ? 0.0 : (double.tryParse(pair.group(1)!) ?? 0.0);
            final totVal = double.tryParse(pair.group(2)!);
            return (openVal, totVal);
          }
          final single = RegExp(r'([\d.]+)').firstMatch(txt);
          if (single != null) {
            return (double.tryParse(single.group(1)!) ?? 0.0, null);
          }
          return (0.0, null);
        }

        final (liftsOpenD, liftsTotalD) = parsePair(tdx3);
        final (pistesOpenD, pistesTotalD) = parsePair(tdx4);
        final (kmOpenD, kmTotalD) = parsePair(tdx5);

        // Snow depth & quality (tdx6: e.g. "40 CM Fresca/Dura" or "20/60 CM Polvo" or "- CM")
        int? snowMin;
        int? snowMax;
        String? snowQuality;
        final tdx6Text = _stripTags(tdx6);
        final depthRange = RegExp(r'(\d+)\s*[/\-]\s*(\d+)\s*CM', caseSensitive: false).firstMatch(tdx6Text);
        if (depthRange != null) {
          final a = int.parse(depthRange.group(1)!);
          final b = int.parse(depthRange.group(2)!);
          snowMin = math.min(a, b);
          snowMax = math.max(a, b);
        } else {
          final depthSingle = RegExp(r'(\d+)\s*CM', caseSensitive: false).firstMatch(tdx6Text);
          if (depthSingle != null) {
            snowMax = int.parse(depthSingle.group(1)!);
            snowMin = math.max(10, (snowMax * 0.55).round());
          }
        }
        final qualMatch = RegExp(r'CM\s+([A-Za-záéíóúÁÉÍÓÚñÑ/\s]+)$', caseSensitive: false).firstMatch(tdx6Text);
        if (qualMatch != null) {
          final q = qualMatch.group(1)!.trim();
          if (q.isNotEmpty) snowQuality = q;
        }

        results[slug] = OfficialSnowReport(
          slug: slug,
          status: status,
          reportDate: reportDate,
          liftsOpen: liftsOpenD.round(),
          liftsTotal: liftsTotalD?.round(),
          pistesOpen: pistesOpenD.round(),
          pistesTotal: pistesTotalD?.round(),
          kmOpen: double.parse(kmOpenD.toStringAsFixed(1)),
          kmTotal: kmTotalD != null ? double.parse(kmTotalD.toStringAsFixed(1)) : null,
          snowDepthMin: snowMin,
          snowDepthMax: snowMax,
          snowQuality: snowQuality,
        );
      }
      return results;
    } catch (_) {
      return {};
    }
  }

  /// Fetches the live real mountain webcams list for a resort from Infonieve.
  Future<List<LiveWebcam>> fetchWebcams(
    Resort resort, {
    bool forceRefresh = false,
  }) async {
    final slug = resort.infonieveSlug;
    final cached = _webcamCache[slug];
    if (!forceRefresh &&
        cached != null &&
        DateTime.now().difference(cached.fetchedAt) < const Duration(minutes: 4)) {
      return cached.cams;
    }

    var cams = await _fetchWebcamsBySlug(slug);
    if (cams.length <= 2 && resort.fallbackWebcamSlug != null) {
      final extra = await _fetchWebcamsBySlug(resort.fallbackWebcamSlug!);
      if (extra.isNotEmpty) {
        cams = extra;
      }
    }

    if (cams.isNotEmpty) {
      _webcamCache[slug] = (fetchedAt: DateTime.now(), cams: cams);
    }
    return cams;
  }

  Future<List<LiveWebcam>> _fetchWebcamsBySlug(String slug) async {
    final uri = Uri.parse('https://www.infonieve.es/estacion-esqui/$slug/webcams/');
    try {
      final resp = await http
          .get(uri, headers: defaultHeaders)
          .timeout(const Duration(seconds: 9));
      if (resp.statusCode != 200) return [];

      final html = resp.body;
      final cams = <LiveWebcam>[];
      final seenUrls = <String>{};

      final imgRegex = RegExp(r'<img\b([^>]+)>', caseSensitive: false);
      for (final m in imgRegex.allMatches(html)) {
        final attrs = m.group(1) ?? '';
        final srcMatch = RegExp(r'src="([^"]*infonieve\.es/webcams/[^"]+\.jpg[^"]*)"').firstMatch(attrs);
        if (srcMatch == null) continue;
        var src = srcMatch.group(1)!;
        if (src.startsWith('//')) src = 'https:$src';
        if (seenUrls.contains(src)) continue;
        seenUrls.add(src);

        final relMatch = RegExp(r'rel="webcam_(\d+)"').firstMatch(attrs);
        final altMatch = RegExp(r'alt="([^"]*)"').firstMatch(attrs);
        final id = relMatch?.group(1) ?? '${cams.length}';
        final rawName = altMatch?.group(1) ?? 'Cámara ${cams.length + 1}';
        final name = decodeHtml(rawName).isEmpty ? 'Cámara ${cams.length + 1}' : decodeHtml(rawName);

        cams.add(LiveWebcam(
          id: id,
          name: name,
          liveUrl: src,
          capturedAt: _parseTimestampFromUrl(src),
        ));
      }

      return cams;
    } catch (_) {
      return [];
    }
  }

  /// Fetches a real historical archive photograph for a camera ID at a specific date and hour.
  Future<HistoricalWebcamResult?> fetchHistoricalPhoto({
    required String camId,
    required DateTime date,
    required int hour,
  }) async {
    if (int.tryParse(camId) == null) return null;
    final y = date.year.toString();
    final m = date.month.toString().padLeft(2, '0');
    final d = date.day.toString().padLeft(2, '0');
    final h = hour.clamp(0, 23).toString().padLeft(2, '0');

    final cacheKey = '$camId-$y-$m-$d-$h';
    if (_historyCache.containsKey(cacheKey)) {
      return _historyCache[cacheKey];
    }

    final uri = Uri.parse(
      'https://www.infonieve.es/webcams/historico.php'
      '?id=$camId&showimg=1&anyo=$y&mes=$m&dia=$d&hora=$h',
    );
    try {
      final resp = await http
          .get(uri, headers: defaultHeaders)
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) return null;

      final match = RegExp(
        r'src="((?:https?:)?//www\.infonieve\.es/files/historico/[^"]+\.jpg[^"]*)"',
      ).firstMatch(resp.body);
      if (match == null) {
        _historyCache[cacheKey] = null;
        return null;
      }

      var url = match.group(1)!;
      if (url.startsWith('//')) url = 'https:$url';
      final result = HistoricalWebcamResult(
        imageUrl: url,
        actualTimestamp: _parseTimestampFromUrl(url),
      );
      _historyCache[cacheKey] = result;
      return result;
    } catch (_) {
      return null;
    }
  }
}
