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
  final int satMinZ;
  final int satMaxZ;
  final int demMinZ;
  final int demMaxZ;
  final int? opensnowMinZ;
  final int? opensnowMaxZ;
  final List<double>? bounds; // [minLon, minLat, maxLon, maxLat]

  const ResortOfflineCacheInfo({
    required this.resortId,
    required this.tileCount,
    required this.totalBytes,
    required this.updatedAt,
    this.satMinZ = 10,
    this.satMaxZ = 14,
    this.demMinZ = 10,
    this.demMaxZ = 13,
    this.opensnowMinZ,
    this.opensnowMaxZ,
    this.bounds,
  });

  double get sizeMb => totalBytes / (1024 * 1024);

  String get formattedSize {
    if (totalBytes < 1024 * 1024) {
      return '${(totalBytes / 1024).round()} KB';
    }
    return '${sizeMb.toStringAsFixed(1)} MB';
  }

  Map<String, dynamic> toMapConfig() => {
        'satMinZ': satMinZ,
        'satMaxZ': satMaxZ,
        'demMinZ': demMinZ,
        'demMaxZ': demMaxZ,
        'opensnowMinZ': ?opensnowMinZ,
        'opensnowMaxZ': ?opensnowMaxZ,
        'bounds': ?bounds,
      };
}

class OfflineDownloadPlan {
  final List<TileCoord> tiles;
  final double estimatedMb;
  final int satMinZ;
  final int satMaxZ;
  final int demMinZ;
  final int demMaxZ;
  final int? opensnowMinZ;
  final int? opensnowMaxZ;
  final List<double> bounds; // [minLon, minLat, maxLon, maxLat]

  const OfflineDownloadPlan({
    required this.tiles,
    required this.estimatedMb,
    required this.satMinZ,
    required this.satMaxZ,
    required this.demMinZ,
    required this.demMaxZ,
    this.opensnowMinZ,
    this.opensnowMaxZ,
    required this.bounds,
  });
}

/// Manages per-resort bounded offline map tiles (Satellite, Terrarium 3D DEM, OpenSnowMap)
/// and runs a lightweight localhost HTTP tile proxy so MapLibre GL inside WebView
/// serves cached tiles instantaneously with zero signal on the mountain.
class OfflineMapCacheService {
  static final OfflineMapCacheService instance = OfflineMapCacheService._();

  OfflineMapCacheService._();

  HttpServer? _server;
  String? _proxyBaseUrl;
  String? _cacheRootPath;
  DateTime? _offlineFastFailUntil;
  final http.Client _httpClient = http.Client();

  static const Map<String, String> _upstreamHeaders = {
    'User-Agent': 'COTA-Snow-App/1.4.15 (+https://github.com/Aisasii12/cota-snow-tracker)',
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

  /// Computes the compact geographic bounds of [resort] matching `map3d.html`
  /// (inspecting ALL multi-segment piste geometries, lifts, and POIs).
  static ({double minLon, double maxLon, double minLat, double maxLat}) computeResortGeoBounds(
    Resort resort,
    OsmResortMapData? osmData,
  ) {
    final pts = <(double, double)>[];
    if (osmData != null) {
      for (final p in osmData.pistes) {
        final segs = p.segments.isNotEmpty ? p.segments : [p.coords];
        for (final seg in segs) {
          for (final c in seg) {
            if (c.length >= 2) pts.add((c[0], c[1]));
          }
        }
      }
      for (final l in osmData.lifts) {
        for (final c in l.coords) {
          if (c.length >= 2) pts.add((c[0], c[1]));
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
    // Slightly wider than map3d.html's visible mask (0.14) so the entire visible area is 100% cached
    final padLon = (spanLon * 0.18).clamp(0.0035, 0.015);
    final padLat = (spanLat * 0.18).clamp(0.0030, 0.011);

    return (
      minLon: cx - spanLon / 2.0 - padLon,
      maxLon: cx + spanLon / 2.0 + padLon,
      minLat: cy - spanLat / 2.0 - padLat,
      maxLat: cy + spanLat / 2.0 + padLat,
    );
  }

  /// Plans the exact bounded tile set for offline 3D rendering of [resort],
  /// including z=10..12 horizon cushion tiles so tilted 3D camera views never hit missing terrain.
  static OfflineDownloadPlan planTilesForResort(Resort resort, OsmResortMapData? osmData) {
    final b = computeResortGeoBounds(resort, osmData);

    List<TileCoord> tilesForZoomRange(
      String layer,
      int minZ,
      int maxZ, {
      int padTilesUpToZoom = -1,
    }) {
      final list = <TileCoord>[];
      for (int z = minZ; z <= maxZ; z++) {
        final n = 1 << z;
        final pad = z <= padTilesUpToZoom ? 1 : 0;
        final x0 = (lonToTileX(b.minLon, z) - pad).clamp(0, n - 1);
        final x1 = (lonToTileX(b.maxLon, z) + pad).clamp(0, n - 1);
        final y0 = (latToTileY(b.maxLat, z) - pad).clamp(0, n - 1); // North is smaller Y
        final y1 = (latToTileY(b.minLat, z) + pad).clamp(0, n - 1);
        for (int x = math.min(x0, x1); x <= math.max(x0, x1); x++) {
          for (int y = math.min(y0, y1); y <= math.max(y0, y1); y++) {
            list.add(TileCoord(layer: layer, z: z, x: x, y: y));
          }
        }
      }
      return list;
    }

    // Check how many z15 satellite tiles cover this resort; for giant multi-sector domains
    // (Baqueira, Grandvalira, Formigal) cap satellite at z14 so downloads stay compact (~4-7 MB).
    final z15Count = tilesForZoomRange('satellite', 15, 15).length;
    const satMinZ = 10;
    // Incluye z=8 y z=9 en DEM (~2 tiles, ~40 KB) para que MapLibre siempre tenga padre DEM
    // al alejar o inclinar en 3D sin aplanarse jamás a un plano 2D.
    const demMinZ = 8;
    final satMaxZ = z15Count <= 100 ? 15 : 14;
    final demMaxZ = z15Count <= 100 ? 14 : 13;

    final tiles = <TileCoord>[
      ...tilesForZoomRange('satellite', satMinZ, satMaxZ, padTilesUpToZoom: 12),
      ...tilesForZoomRange('dem', demMinZ, demMaxZ, padTilesUpToZoom: 12),
    ];

    int? opensnowMinZ;
    int? opensnowMaxZ;
    if ((osmData?.pistes.isEmpty ?? true)) {
      opensnowMinZ = 11;
      opensnowMaxZ = 14;
      tiles.addAll(tilesForZoomRange('opensnow', opensnowMinZ, opensnowMaxZ));
    }

    // Approximate average KB per tile by layer (satellite ~22 KB, DEM ~42 KB, opensnow ~14 KB)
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

    // Inset bounds by ~20 m so MapLibre never requests an uncached neighbor tile on a tile border
    const eps = 0.0002;
    return OfflineDownloadPlan(
      tiles: tiles,
      estimatedMb: math.max(0.3, estKb / 1024.0),
      satMinZ: satMinZ,
      satMaxZ: satMaxZ,
      demMinZ: demMinZ,
      demMaxZ: demMaxZ,
      opensnowMinZ: opensnowMinZ,
      opensnowMaxZ: opensnowMaxZ,
      bounds: [b.minLon + eps, b.minLat + eps, b.maxLon - eps, b.maxLat - eps],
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
    if (z == null ||
        x == null ||
        y == null ||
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

      // Fast-fail if we already detected no internet seconds ago, avoiding 8s socket pileups offline
      final now = DateTime.now();
      if (_offlineFastFailUntil != null && now.isBefore(_offlineFastFailUntil!)) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }

      // Not cached on disk: proxy live from upstream tile provider
      final upstream = upstreamUriFor(layer, z, x, y);
      final upResp = await _httpClient
          .get(upstream, headers: _upstreamHeaders)
          .timeout(const Duration(seconds: 6));
      _offlineFastFailUntil = null;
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
    } on SocketException {
      _offlineFastFailUntil = DateTime.now().add(const Duration(seconds: 8));
      res.statusCode = HttpStatus.notFound;
      await res.close();
    } catch (_) {
      res.statusCode = HttpStatus.notFound;
      await res.close();
    }
  }

  /// Derives min/max zooms from saved tile keys when reading legacy manifests created before v1.4.10.
  static ({int satMinZ, int satMaxZ, int demMinZ, int demMaxZ, int? osMinZ, int? osMaxZ})
      _inferZoomsFromTileKeys(List<dynamic>? rawKeys) {
    int satMin = 99, satMax = 0, demMin = 99, demMax = 0, osMin = 99, osMax = 0;
    for (final k in rawKeys ?? const []) {
      final parts = k.toString().split('/');
      if (parts.length != 4) continue;
      final z = int.tryParse(parts[1]);
      if (z == null) continue;
      if (parts[0] == 'satellite') {
        if (z < satMin) satMin = z;
        if (z > satMax) satMax = z;
      } else if (parts[0] == 'dem') {
        if (z < demMin) demMin = z;
        if (z > demMax) demMax = z;
      } else if (parts[0] == 'opensnow') {
        if (z < osMin) osMin = z;
        if (z > osMax) osMax = z;
      }
    }
    return (
      satMinZ: satMin <= satMax ? satMin : 11,
      satMaxZ: satMax > 0 ? satMax : 14,
      demMinZ: demMin <= demMax ? demMin : 11,
      demMaxZ: demMax > 0 ? demMax : 13,
      osMinZ: osMin <= osMax ? osMin : null,
      osMaxZ: osMax > 0 ? osMax : null,
    );
  }

  Future<ResortOfflineCacheInfo?> getCacheInfo(
    String resortId, {
    List<double>? fallbackBounds,
  }) async {
    try {
      final file = await _manifestFile(resortId);
      if (!await file.exists()) return null;
      final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final inferred = _inferZoomsFromTileKeys(data['tiles'] as List?);
      final rawBounds = data['bounds'] as List?;
      final parsedBounds = (rawBounds != null && rawBounds.length == 4)
          ? rawBounds.map((e) => (e as num).toDouble()).toList()
          : fallbackBounds;
      return ResortOfflineCacheInfo(
        resortId: resortId,
        tileCount: (data['tileCount'] as num?)?.toInt() ?? 0,
        totalBytes: (data['totalBytes'] as num?)?.toInt() ?? 0,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(
          (data['updatedAtMs'] as num?)?.toInt() ?? 0,
        ),
        satMinZ: (data['satMinZ'] as num?)?.toInt() ?? inferred.satMinZ,
        satMaxZ: (data['satMaxZ'] as num?)?.toInt() ?? inferred.satMaxZ,
        demMinZ: (data['demMinZ'] as num?)?.toInt() ?? inferred.demMinZ,
        demMaxZ: (data['demMaxZ'] as num?)?.toInt() ?? inferred.demMaxZ,
        opensnowMinZ: (data['opensnowMinZ'] as num?)?.toInt() ?? inferred.osMinZ,
        opensnowMaxZ: (data['opensnowMaxZ'] as num?)?.toInt() ?? inferred.osMaxZ,
        bounds: parsedBounds,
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
    _offlineFastFailUntil = null;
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
        'satMinZ': plan.satMinZ,
        'satMaxZ': plan.satMaxZ,
        'demMinZ': plan.demMinZ,
        'demMaxZ': plan.demMaxZ,
        'opensnowMinZ': ?plan.opensnowMinZ,
        'opensnowMaxZ': ?plan.opensnowMaxZ,
        'bounds': plan.bounds,
        'tiles': savedKeys,
      }),
    );

    return ResortOfflineCacheInfo(
      resortId: resort.id,
      tileCount: savedCount,
      totalBytes: totalBytes,
      updatedAt: now,
      satMinZ: plan.satMinZ,
      satMaxZ: plan.satMaxZ,
      demMinZ: plan.demMinZ,
      demMaxZ: plan.demMaxZ,
      opensnowMinZ: plan.opensnowMinZ,
      opensnowMaxZ: plan.opensnowMaxZ,
      bounds: plan.bounds,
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
