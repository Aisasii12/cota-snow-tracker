import 'dart:math' as math;
import '../models/resort.dart';
import 'osm_map_service.dart';

enum GpsMatchKind {
  piste,
  lift,
  resortArea,
  outside,
}

class GpsTrackMatch {
  final GpsMatchKind kind;
  final OsmPiste? piste;
  final OsmLift? lift;
  final double distanceM;
  final double distanceToResortKm;
  final bool hasVectorTracks;

  const GpsTrackMatch({
    required this.kind,
    this.piste,
    this.lift,
    this.distanceM = double.infinity,
    required this.distanceToResortKm,
    required this.hasVectorTracks,
  });

  String? get activeFeatureKind {
    switch (kind) {
      case GpsMatchKind.piste:
        return 'piste';
      case GpsMatchKind.lift:
        return 'lift';
      default:
        return null;
    }
  }

  String? get activeFeatureId {
    switch (kind) {
      case GpsMatchKind.piste:
        return piste?.id;
      case GpsMatchKind.lift:
        return lift?.id;
      default:
        return null;
    }
  }
}

/// Pure geometric matcher that maps a live GPS fix to the exact OSM ski piste or
/// ski lift using local-metric point-to-segment projection, crossing hysteresis,
/// altitude-trend lift discrimination, and clean fallback for vectorless Nordic domains.
class GpsTrackMatcher {
  static const double pisteMatchThresholdM = 90.0;
  static const double liftMatchThresholdM = 55.0;
  static const double pisteHysteresisM = 18.0;
  static const double liftHysteresisM = 15.0;

  static double haversineKm(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371.0;
    final dLat = (lat2 - lat1) * math.pi / 180.0;
    final dLon = (lon2 - lon1) * math.pi / 180.0;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180.0) *
            math.cos(lat2 * math.pi / 180.0) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    }

  static double pointToSegmentsDistanceM(
    double lat,
    double lon,
    List<List<List<double>>> segments,
  ) {
    double best = double.infinity;
    for (final seg in segments) {
      final d = pointToPolylineDistanceM(lat, lon, seg);
      if (d < best) best = d;
    }
    return best;
  }

  /// Exact shortest distance in meters from `(lat, lon)` to any segment of polyline
  /// `coords` (`[[lon, lat], ...]`), projected onto a local tangent metric plane.
  static double pointToPolylineDistanceM(
    double lat,
    double lon,
    List<List<double>> coords,
  ) {
    if (coords.isEmpty) return double.infinity;
    const mPerDegLat = 111320.0;
    final mPerDegLon = mPerDegLat * math.cos(lat * math.pi / 180.0).clamp(0.1, 1.0);

    if (coords.length == 1) {
      final ax = (coords[0][0] - lon) * mPerDegLon;
      final ay = (coords[0][1] - lat) * mPerDegLat;
      return math.sqrt(ax * ax + ay * ay);
    }

    double bestDist2 = double.infinity;
    double ax = (coords[0][0] - lon) * mPerDegLon;
    double ay = (coords[0][1] - lat) * mPerDegLat;

    for (int i = 1; i < coords.length; i++) {
      final bx = (coords[i][0] - lon) * mPerDegLon;
      final by = (coords[i][1] - lat) * mPerDegLat;
      final dx = bx - ax;
      final dy = by - ay;
      final len2 = dx * dx + dy * dy;

      double px;
      double py;
      if (len2 <= 1e-6) {
        px = ax;
        py = ay;
      } else {
        // Projection of user origin (0, 0) onto segment A -> B
        final t = (-(ax * dx + ay * dy) / len2).clamp(0.0, 1.0);
        px = ax + t * dx;
        py = ay + t * dy;
      }

      final d2 = px * px + py * py;
      if (d2 < bestDist2) bestDist2 = d2;

      ax = bx;
      ay = by;
    }

    return math.sqrt(bestDist2);
  }

  /// Formats a user-friendly Spanish label for a matched lift without repeating
  /// prefixes like "Telesilla" or "Telecabina" when OSM already includes them.
  static String formatLiftName(OsmLift lift) {
    final name = lift.name.trim();
    final lower = name.toLowerCase();
    const knownPrefixes = [
      'telesilla',
      'telecabina',
      'telesquí',
      'telesqui',
      'teleférico',
      'teleferico',
      'cinta',
      'remonte',
      'ts ',
      'tsd ',
      'tc ',
      'tq ',
      'tk ',
    ];
    for (final prefix in knownPrefixes) {
      if (lower.startsWith(prefix)) return name;
    }

    final typePrefix = switch (lift.type) {
      'gondola' => 'Telecabina',
      'chair' => 'Telesilla',
      'drag' => 'Telesquí',
      'carpet' => 'Cinta',
      _ => 'Remonte',
    };
    if (name.isEmpty || lower == 'remonte') return typePrefix;
    return '$typePrefix $name';
  }

  /// Matches `(lat, lon)` against all OSM pistes and lifts of [resort].
  ///
  /// - Uses exact point-to-segment distance (never vertex-only).
  /// - Applies crossing hysteresis against [previousMatch] to stop banner flicker.
  /// - Uses [altitudeDeltaM] (positive = climbing) to disambiguate ski lifts that
  ///   pass directly over or beside pistes.
  /// - Cleanly handles Nordic domains with zero OSM vector tracks.
  static GpsTrackMatch match({
    required double lat,
    required double lon,
    required Resort resort,
    required OsmResortMapData? osmData,
    GpsTrackMatch? previousMatch,
    double? altitudeDeltaM,
  }) {
    final distResortKm = haversineKm(lat, lon, resort.lat, resort.lon);
    final pistes = osmData?.pistes ?? const <OsmPiste>[];
    final lifts = osmData?.lifts ?? const <OsmLift>[];
    final hasVectorTracks = pistes.isNotEmpty || lifts.isNotEmpty;

    if (!hasVectorTracks) {
      final inNordicArea = distResortKm <= 6.0;
      return GpsTrackMatch(
        kind: inNordicArea ? GpsMatchKind.resortArea : GpsMatchKind.outside,
        distanceToResortKm: distResortKm,
        hasVectorTracks: false,
      );
    }

    OsmPiste? bestPiste;
    double bestPisteDist = double.infinity;
    for (final p in pistes) {
      final d = pointToSegmentsDistanceM(lat, lon, p.segments);
      if (d < bestPisteDist) {
        bestPisteDist = d;
        bestPiste = p;
      }
    }

    OsmLift? bestLift;
    double bestLiftDist = double.infinity;
    for (final l in lifts) {
      final d = pointToPolylineDistanceM(lat, lon, l.coords);
      if (d < bestLiftDist) {
        bestLiftDist = d;
        bestLift = l;
      }
    }

    final inResortArea = distResortKm <= 14.0 ||
        bestPisteDist <= 1200.0 ||
        bestLiftDist <= 1200.0;

    if (!inResortArea) {
      return GpsTrackMatch(
        kind: GpsMatchKind.outside,
        distanceToResortKm: distResortKm,
        hasVectorTracks: true,
      );
    }

    final isClimbing = altitudeDeltaM != null && altitudeDeltaM >= 2.5;
    final isDescending = altitudeDeltaM != null && altitudeDeltaM <= -3.0;

    // Crossing hysteresis: retain previous piste or lift while still close enough
    OsmPiste? stickyPiste;
    double stickyPisteDist = double.infinity;
    if (previousMatch?.kind == GpsMatchKind.piste && previousMatch?.piste != null) {
      final prevId = previousMatch!.piste!.id;
      final found = pistes.where((p) => p.id == prevId).firstOrNull;
      if (found != null) {
        final d = pointToSegmentsDistanceM(lat, lon, found.segments);
        if (d <= pisteMatchThresholdM && d <= bestPisteDist + pisteHysteresisM) {
          stickyPiste = found;
          stickyPisteDist = d;
        }
      }
    }

    OsmLift? stickyLift;
    double stickyLiftDist = double.infinity;
    if (previousMatch?.kind == GpsMatchKind.lift && previousMatch?.lift != null) {
      final prevId = previousMatch!.lift!.id;
      final found = lifts.where((l) => l.id == prevId).firstOrNull;
      if (found != null) {
        final d = pointToPolylineDistanceM(lat, lon, found.coords);
        if (d <= liftMatchThresholdM && d <= bestLiftDist + liftHysteresisM) {
          stickyLift = found;
          stickyLiftDist = d;
        }
      }
    }

    final candidatePiste = stickyPiste ?? (bestPisteDist <= pisteMatchThresholdM ? bestPiste : null);
    final candidatePisteDist = stickyPiste != null ? stickyPisteDist : bestPisteDist;

    final candidateLift = stickyLift ?? (bestLiftDist <= liftMatchThresholdM ? bestLift : null);
    final candidateLiftDist = stickyLift != null ? stickyLiftDist : bestLiftDist;

    // Decide between ski lift and piste when both are within range
    bool preferLift = false;
    if (candidateLift != null) {
      if (candidatePiste == null) {
        preferLift = true;
      } else if (isClimbing && candidateLiftDist <= candidatePisteDist + 15.0) {
        preferLift = true;
      } else if (stickyLift != null &&
          !isDescending &&
          candidateLiftDist <= candidatePisteDist + 12.0) {
        preferLift = true;
      } else if (!isDescending &&
          candidateLiftDist <= 35.0 &&
          candidateLiftDist < candidatePisteDist) {
        preferLift = true;
      }
    }

    if (preferLift) {
      return GpsTrackMatch(
        kind: GpsMatchKind.lift,
        lift: candidateLift,
        distanceM: candidateLiftDist,
        distanceToResortKm: distResortKm,
        hasVectorTracks: true,
      );
    }

    if (candidatePiste != null) {
      return GpsTrackMatch(
        kind: GpsMatchKind.piste,
        piste: candidatePiste,
        distanceM: candidatePisteDist,
        distanceToResortKm: distResortKm,
        hasVectorTracks: true,
      );
    }

    return GpsTrackMatch(
      kind: GpsMatchKind.resortArea,
      distanceM: math.min(bestPisteDist, bestLiftDist),
      distanceToResortKm: distResortKm,
      hasVectorTracks: true,
    );
  }
}
