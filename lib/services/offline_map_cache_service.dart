import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:http/http.dart' as http;
import '../models/resort.dart';
import 'native_bridge.dart';
import 'osm_map_service.dart';

class TileCoord {
  final String layer; // 'satellite' | 'dem' | 'topo' | 'opensnow'
  final int z;
  final int x;
  final int y;

  const TileCoord({
    required this.layer,
    required this.z,
    required this.x,
    required this.y,
  });

  String get key => '$layer/$z/$x/$y';
}

class ResortOfflineCacheInfo {
  final String resortId;
  final int tileCount;
  final int totalBytes;
  final DateTime updatedAt;

  const ResortOfflineCacheInfo({
    required this.resortId,
    required this.tileCount,
    required this.totalBytes,
    required this.updatedAt,
  });

  double get sizeMb => totalBytes / (1024 * 1024);

  String get formattedSize {
    if (totalBytes < 1024 * 1024) {
      return '${(totalBytes / 1024).round()} KB';
    }
    return '${sizeMb.toStringAsFixed(1)} MB';
  }
}

class OfflineDownloadPlan {
  final List<TileCoord> tiles;
  final double estimatedMb;

  const OfflineDownloadPlan({
    required this.tiles,
    required this.estimatedMb,
  });
}

/// Manages per-resort bounded offline map tiles (Satellite, Terrarium 3D DEM, Topo)
/// and runs a lightweight localhost HTTP tile proxy so MapLibre GL inside WebView
/// serves cached tiles instantaneously with zero signal on the mountain.
class OfflineMapCacheService {
  static final OfflineMapCacheService instance = OfflineMapCacheService._();

  OfflineMapCacheService._();

  HttpServer? _server;
  String? _proxyBaseUrl;
  String? _cacheRootPath;
  final http.Client _httpClient = http.Client();

  static const Map<String, String> _upstreamHeaders = {
    'User-Agent': 'COTA-Snow-App/1.2 (+https://github.com/Aisasii12/cota-snow-tracker)',
  };

  static int lonToTileX(double lon, int z) {
    final n = 1 << z;
    return (((lon + 180.0) / 360.0) * n).floor().clamp(0, n - 1);
  }

  static int latToTileY(double lat, int z) {
    final clampedLat = lat.clamp(-85.0511, 85.0511);
    final latRad = clampedLat * math.pi / 180.0;
    final n = 1 << z;
    final y = ((1.0 - math.log(math.tan(latRad) + 1.0 / math.cos(latRad)) / math.pi) / 2.0) * n;
    return y.floor().clamp(0, n - 1);
  }

  static Uri upstreamUriFor(String layer, int z, int x, int y) {
    switch (layer) {
      case 'satellite':
        return Uri.parse(
          'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/$z/$y/$x',
        );
      case 'dem':
        return Uri.parse(
          'https://s3.amazonaws.com/elevation-tiles-prod/terrarium/$z/$x/$y.png',
        );
      case 'topo':
        return Uri.parse('https://a.tile.opentopomap.org/$z/$x/$y.png');
      case 'opensnow':
      default:
        return Uri.parse('https://tiles.opensnowmap.org/pistes/$z/$x/$y.png');
    }
  }

  static String contentTypeFor(String layer) {
    return layer == 'satellite' ? 'image/jpeg' : 'image/png';
  }

  /// Computes the compact geographic bounds of [resort] matching `map3d.html`.
  static ({double minLon, double maxLon, double minLat, double maxLat}) computeResortGeoBounds(
    Resort resort,
    OsmResortMapData? osmData,
  ) {
    final pts = <(double, double)>[];
    if (osmData != null) {
      for (final p in osmData.pistes) {
        for (final c in p.coords) {
          pts.add((c[0], c[1]));
        }
      }
      for (final l in osmData.lifts) {
        for (final c in l.coords) {
          pts.add((c[0], c[1]));
        }
      }
      for (final poi in osmData.pois) {
        pts.add((poi.lon, poi.lat));
      }
    }

    double minLon, maxLon, minLat, maxLat;
    if (pts.length >= 2) {
      minLon = 180.0;
      maxLon = -180.0;
      minLat = 90.0;
      maxLat = -90.0;
      for (final (x, y) in pts) {
        if (x < minLon) minLon = x;
        if (x > maxLon) maxLon = x;
        if (y < minLat) minLat = y;
        if (y > maxLat) maxLat = y;
      }
    } else {
      minLon = resort.lon - 0.014;
      maxLon = resort.lon + 0.014;
      minLat = resort.lat - 0.010;
      maxLat = resort.lat + 0.010;
    }

    final cx = (minLon + maxLon) / 2.0;
    final cy = (minLat + maxLat) / 2.0;
    final spanLon = math.max(maxLon - minLon, 0.010);
    final spanLat = math.max(maxLat - minLat, 0.008);
    final padLon = (spanLon * 0.16).clamp(0.003, 0.014);
    final padLat = (spanLat * 0.16).clamp(0.0025, 0.010);

    return (
      minLon: cx - spanLon / 2.0 - padLon,
      maxLon: cx + spanLon / 2.0 + padLon,
      minLat: cy - spanLat / 2.0 - padLat,
      maxLat: cy + spanLat / 2.0 + padLat,
    );
  }

  /// Plans the exact bounded tile set for offline 3D rendering of [resort].
  static OfflineDownloadPlan planTilesForResort(Resort resort, OsmResortMapData? osmData) {
    final b = computeResortGeoBounds(resort, osmData);

    List<TileCoord> tilesForZoomRange(String layer, int minZ, int maxZ) {
      final list = <TileCoord>[];
      for (int z = minZ; z <= maxZ; z++) {
        final x0 = lonToTileX(b.minLon, z);
        final x1 = lonToTileX(b.maxLon, z);
        final y0 = latToTileY(b.maxLat, z); // North is smaller Y
        final y1 = latToTileY(b.minLat, z);
        for (int x = math.min(x0, x1); x <= math.max(x0, x1); x++) {
          for (int y = math.min(y0, y1); y <= math.max(y0, y1); y++) {
            list.add(TileCoord(layer: layer, z: z, x: x, y: y));
          }
        }
      }
      return list;
    }

    // Check how many z15 satellite tiles cover this resort; for giant multi-sector domains
    // (Grandvalira, Formigal-Panticosa) cap satellite at z14 so downloads stay fast (~3-6 MB).
    final z15Count = tilesForZoomRange('satellite', 15, 15).length;
    final satMaxZ = z15Count <= 70 ? 15 : 14;
    final demMaxZ = z15Count <= 70 ? 14 : 13;

    final tiles = <TileCoord>[
      ...tilesForZoomRange('satellite', 11, satMaxZ),
      ...tilesForZoomRange('dem', 11, demMaxZ),
      ...tilesForZoomRange('topo', 11, 13),
    ];

    if ((osmData?.pistes.isEmpty ?? true)) {
      tiles.addAll(tilesForZoomRange('opensnow', 12, 14));
    }

    // Approximate average KB per tile by layer (satellite ~22 KB, DEM ~42 KB, topo ~28 KB)
    double estKb = 0;
    for (final t in tiles) {
      switch (t.layer) {
        case 'satellite':
          estKb += 22;
          break;
        case 'dem':
          estKb += 42;
          break;
        case 'topo':
          estKb += 28;
          break;
        default:
          estKb += 14;
      }
    }

    return OfflineDownloadPlan(
      tiles: tiles,
      estimatedMb: math.max(0.3, estKb / 1024.0),
    );
  }

  Future<String> _getCacheRoot() async {
    if (_cacheRootPath != null) return _cacheRootPath!;
    final base = await NativeBridge.getStorageDir();
    final root = Directory('$base/cota_offline_maps');
    if (!await root.exists()) {
      await root.create(recursive: true);
    }
    _cacheRootPath = root.path;
    return root.path;
  }

  Future<File> _tileFile(String layer, int z, int x, int y) async {
    final root = await _getCacheRoot();
    return File('$root/tiles/$layer/$z/$x/$y');
  }

  Future<File> _manifestFile(String resortId) async {
    final root = await _getCacheRoot();
    final safeId = resortId.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return File('$root/manifests/$safeId.json');
  }

  /// Ensures the local loopback HTTP tile proxy is running and returns its base URL
  /// (e.g. `http://127.0.0.1:43210`).
  Future<String?> ensureProxyUrl() async {
    if (_proxyBaseUrl != null && _server != null) return _proxyBaseUrl;
    try {
      await _getCacheRoot();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _server = server;
      _proxyBaseUrl = 'http://127.0.0.1:${server.port}';
      server.listen(_handleProxyRequest);
      return _proxyBaseUrl;
    } catch (_) {
      return null;
    }
  }

  Future<void> _handleProxyRequest(HttpRequest req) async {
    final res = req.response;
    res.headers.set('Access-Control-Allow-Origin', '*');
    res.headers.set('Access-Control-Allow-Methods', 'GET, OPTIONS');

    if (req.method == 'OPTIONS') {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }

    final segs = req.uri.pathSegments;
    // Expected: /tiles/{layer}/{z}/{x}/{y}
    if (segs.length != 5 || segs[0] != 'tiles') {
      res.statusCode = HttpStatus.notFound;
      await res.close();
      return;
    }

    final layer = segs[1];
    final z = int.tryParse(segs[2]);
    final x = int.tryParse(segs[3]);
    final y = int.tryParse(segs[4]);
    if (z == null || x == null || y == null ||
        !const {'satellite', 'dem', 'topo', 'opensnow'}.contains(layer)) {
      res.statusCode = HttpStatus.badRequest;
      await res.close();
      return;
    }

    try {
      final cachedFile = await _tileFile(layer, z, x, y);
      if (await cachedFile.exists()) {
        final bytes = await cachedFile.readAsBytes();
        if (bytes.isNotEmpty) {
          res.statusCode = HttpStatus.ok;
          res.headers.set('Content-Type', contentTypeFor(layer));
          res.headers.set('Cache-Control', 'public, max-age=86400');
          res.headers.set('X-Cota-Cache', 'HIT');
          res.add(bytes);
          await res.close();
          return;
        }
      }

      // Not cached on disk: proxy live from upstream tile provider
      final upstream = upstreamUriFor(layer, z, x, y);
      final upResp = await _httpClient
          .get(upstream, headers: _upstreamHeaders)
          .timeout(const Duration(seconds: 8));
      if (upResp.statusCode == 200 && upResp.bodyBytes.isNotEmpty) {
        res.statusCode = HttpStatus.ok;
        res.headers.set(
          'Content-Type',
          upResp.headers['content-type'] ?? contentTypeFor(layer),
        );
        res.headers.set('Cache-Control', 'public, max-age=3600');
        res.headers.set('X-Cota-Cache', 'MISS');
        res.add(upResp.bodyBytes);
        await res.close();
        return;
      }

      res.statusCode = upResp.statusCode == 404 ? HttpStatus.notFound : HttpStatus.badGateway;
      await res.close();
    } catch (_) {
      // Offline or upstream unreachable for an uncached tile
      res.statusCode = HttpStatus.notFound;
      await res.close();
    }
  }

  Future<ResortOfflineCacheInfo?> getCacheInfo(String resortId) async {
    try {
      final file = await _manifestFile(resortId);
      if (!await file.exists()) return null;
      final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return ResortOfflineCacheInfo(
        resortId: resortId,
        tileCount: (data['tileCount'] as num?)?.toInt() ?? 0,
        totalBytes: (data['totalBytes'] as num?)?.toInt() ?? 0,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(
          (data['updatedAtMs'] as num?)?.toInt() ?? 0,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  /// Downloads all bounded tiles for [resort] concurrently and persists a manifest.
  Future<ResortOfflineCacheInfo?> downloadResort(
    Resort resort,
    OsmResortMapData? osmData, {
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final plan = planTilesForResort(resort, osmData);
    final tiles = plan.tiles;
    if (tiles.isEmpty) return null;

    int done = 0;
    int savedCount = 0;
    int totalBytes = 0;
    final savedKeys = <String>[];
    final queue = List<TileCoord>.from(tiles);

    const concurrency = 6;
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        if (isCancelled?.call() == true) return;
        final tile = queue.removeAt(0);
        try {
          final file = await _tileFile(tile.layer, tile.z, tile.x, tile.y);
          if (await file.exists()) {
            final len = await file.length();
            if (len > 0) {
              savedCount++;
              totalBytes += len;
              savedKeys.add(tile.key);
              done++;
              onProgress?.call(done, tiles.length);
              continue;
            }
          }

          final uri = upstreamUriFor(tile.layer, tile.z, tile.x, tile.y);
          final resp = await _httpClient
              .get(uri, headers: _upstreamHeaders)
              .timeout(const Duration(seconds: 10));
          if (resp.statusCode == 200 && resp.bodyBytes.isNotEmpty) {
            if (!await file.parent.exists()) {
              await file.parent.create(recursive: true);
            }
            await file.writeAsBytes(resp.bodyBytes, flush: false);
            savedCount++;
            totalBytes += resp.bodyBytes.length;
            savedKeys.add(tile.key);
          }
        } catch (_) {
          // Best effort: skip single missing tile rather than aborting entire resort pack
        }
        done++;
        onProgress?.call(done, tiles.length);
      }
    }

    await Future.wait(List.generate(concurrency, (_) => worker()));

    if (isCancelled?.call() == true || savedCount == 0) {
      return null;
    }

    final now = DateTime.now();
    final manifest = await _manifestFile(resort.id);
    if (!await manifest.parent.exists()) {
      await manifest.parent.create(recursive: true);
    }
    await manifest.writeAsString(
      jsonEncode({
        'resortId': resort.id,
        'tileCount': savedCount,
        'totalBytes': totalBytes,
        'updatedAtMs': now.millisecondsSinceEpoch,
        'tiles': savedKeys,
      }),
    );

    return ResortOfflineCacheInfo(
      resortId: resort.id,
      tileCount: savedCount,
      totalBytes: totalBytes,
      updatedAt: now,
    );
  }

  /// Deletes the offline manifest for [resortId] and garbage-collects unreferenced tiles.
  Future<void> deleteResortCache(String resortId) async {
    try {
      final root = await _getCacheRoot();
      final targetManifest = await _manifestFile(resortId);
      List<String> candidateKeys = [];
      if (await targetManifest.exists()) {
        try {
          final data = jsonDecode(await targetManifest.readAsString()) as Map<String, dynamic>;
          candidateKeys = (data['tiles'] as List?)?.map((e) => e.toString()).toList() ?? [];
        } catch (_) {}
        await targetManifest.delete();
      }

      // Collect keys still referenced by other cached resorts so shared tiles stay intact
      final keptKeys = <String>{};
      final manifestsDir = Directory('$root/manifests');
      if (await manifestsDir.exists()) {
        await for (final entity in manifestsDir.list()) {
          if (entity is File && entity.path.endsWith('.json')) {
            try {
              final data = jsonDecode(await entity.readAsString()) as Map<String, dynamic>;
              for (final k in (data['tiles'] as List? ?? const [])) {
                keptKeys.add(k.toString());
              }
            } catch (_) {}
          }
        }
      }

      for (final key in candidateKeys) {
        if (keptKeys.contains(key)) continue;
        final f = File('$root/tiles/$key');
        if (await f.exists()) {
          await f.delete();
        }
      }
    } catch (_) {}
  }
}
