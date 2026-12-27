enum FriendTrackingMode {
  idleNoGroups,
  pausedByUser,
  noBackendConfigured,
  permissionNeeded,
  checkingResort,
  sleepingOutsideResorts,
  sleepingAfterSki,
  restingInResort,
  activeInResort,
}

class FriendMemberLocation {
  final String memberId;
  final String name;
  final String colorHex;
  final double? lat;
  final double? lon;
  final double? altitudeM;
  final double? accuracyM;
  final String? resortId;
  final String? resortName;
  final String? pisteOrLift;
  final int? updatedAtMs;
  final int joinedAtMs;

  const FriendMemberLocation({
    required this.memberId,
    required this.name,
    required this.colorHex,
    this.lat,
    this.lon,
    this.altitudeM,
    this.accuracyM,
    this.resortId,
    this.resortName,
    this.pisteOrLift,
    this.updatedAtMs,
    required this.joinedAtMs,
  });

  bool get hasCoordinates => lat != null && lon != null;

  /// Considera la ubicación "en directo" si se actualizó en los últimos 4 minutos
  /// (margen de 2 latidos completos en modo ahorro de cafetería de 90 s).
  bool isLiveAt([DateTime? now]) {
    if (!hasCoordinates || updatedAtMs == null) return false;
    final refMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    return (refMs - updatedAtMs!) <= 4 * 60 * 1000;
  }

  String freshnessLabel([DateTime? now]) {
    if (!hasCoordinates) return 'Sin ubicación en pistas aún';
    if (updatedAtMs == null) return 'Última ubicación guardada';
    final refMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final diffSec = ((refMs - updatedAtMs!) / 1000).floor();
    if (diffSec < 45) return 'En directo · ahora';
    if (diffSec < 240) {
      final mins = diffSec ~/ 60;
      return mins <= 0 ? 'En directo · hace ${diffSec}s' : 'En directo · hace $mins min';
    }
    if (diffSec < 3600) return 'Última ubicación · hace ${diffSec ~/ 60} min';
    if (diffSec < 86400) return 'Última ubicación · hace ${diffSec ~/ 3600} h';
    return 'Última ubicación · hace ${diffSec ~/ 86400} d';
  }

  String get initials {
    final parts = name.trim().split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) {
      return parts.first.substring(0, parts.first.length >= 2 ? 2 : 1).toUpperCase();
    }
    return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
  }

  FriendMemberLocation copyWith({
    String? name,
    String? colorHex,
    double? lat,
    double? lon,
    double? altitudeM,
    double? accuracyM,
    String? resortId,
    String? resortName,
    String? pisteOrLift,
    int? updatedAtMs,
    int? joinedAtMs,
  }) {
    return FriendMemberLocation(
      memberId: memberId,
      name: name ?? this.name,
      colorHex: colorHex ?? this.colorHex,
      lat: lat ?? this.lat,
      lon: lon ?? this.lon,
      altitudeM: altitudeM ?? this.altitudeM,
      accuracyM: accuracyM ?? this.accuracyM,
      resortId: resortId ?? this.resortId,
      resortName: resortName ?? this.resortName,
      pisteOrLift: pisteOrLift ?? this.pisteOrLift,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      joinedAtMs: joinedAtMs ?? this.joinedAtMs,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'colorHex': colorHex,
        'lat': ?lat,
        'lon': ?lon,
        'altitudeM': ?altitudeM,
        'accuracyM': ?accuracyM,
        'resortId': ?resortId,
        'resortName': ?resortName,
        'pisteOrLift': ?pisteOrLift,
        'updatedAtMs': ?updatedAtMs,
        'joinedAtMs': joinedAtMs,
      };

  static FriendMemberLocation? fromJson(String memberId, dynamic raw) {
    if (raw is! Map) return null;
    final name = (raw['name']?.toString() ?? '').trim();
    if (name.isEmpty) return null;
    return FriendMemberLocation(
      memberId: memberId,
      name: name,
      colorHex: (raw['colorHex']?.toString() ?? '#06B6D4').trim(),
      lat: (raw['lat'] as num?)?.toDouble(),
      lon: (raw['lon'] as num?)?.toDouble(),
      altitudeM: (raw['altitudeM'] as num?)?.toDouble(),
      accuracyM: (raw['accuracyM'] as num?)?.toDouble(),
      resortId: raw['resortId']?.toString(),
      resortName: raw['resortName']?.toString(),
      pisteOrLift: raw['pisteOrLift']?.toString(),
      updatedAtMs: (raw['updatedAtMs'] as num?)?.toInt(),
      joinedAtMs: (raw['joinedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class FriendGroup {
  final String code;
  final String name;
  final String creatorId;
  final int createdAtMs;
  final Map<String, FriendMemberLocation> members;
  final int? lastSyncedAtMs;

  const FriendGroup({
    required this.code,
    required this.name,
    required this.creatorId,
    required this.createdAtMs,
    required this.members,
    this.lastSyncedAtMs,
  });

  bool isCreator(String deviceId) => creatorId == deviceId;

  List<FriendMemberLocation> sortedMembers(String myDeviceId) {
    final list = members.values.toList();
    list.sort((a, b) {
      if (a.memberId == myDeviceId && b.memberId != myDeviceId) return -1;
      if (b.memberId == myDeviceId && a.memberId != myDeviceId) return 1;
      final aUpd = a.updatedAtMs ?? 0;
      final bUpd = b.updatedAtMs ?? 0;
      if (aUpd != bUpd) return bUpd.compareTo(aUpd);
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return list;
  }

  FriendGroup copyWith({
    String? name,
    String? creatorId,
    int? createdAtMs,
    Map<String, FriendMemberLocation>? members,
    int? lastSyncedAtMs,
  }) {
    return FriendGroup(
      code: code,
      name: name ?? this.name,
      creatorId: creatorId ?? this.creatorId,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      members: members ?? this.members,
      lastSyncedAtMs: lastSyncedAtMs ?? this.lastSyncedAtMs,
    );
  }

  Map<String, dynamic> toLocalJson() => {
        'code': code,
        'meta': {
          'name': name,
          'creatorId': creatorId,
          'createdAtMs': createdAtMs,
        },
        'members': members.map((k, v) => MapEntry(k, v.toJson())),
        'lastSyncedAtMs': ?lastSyncedAtMs,
      };

  static FriendGroup? fromRemoteJson(
    String code,
    dynamic raw, {
    int? syncedAtMs,
    FriendGroup? fallbackCache,
  }) {
    if (raw is! Map) return null;
    final meta = raw['meta'];
    if (meta is! Map) return null;
    final name = (meta['name']?.toString() ?? '').trim();
    final creatorId = (meta['creatorId']?.toString() ?? '').trim();
    if (name.isEmpty || creatorId.isEmpty) return null;
    final createdAtMs = (meta['createdAtMs'] as num?)?.toInt() ?? 0;

    final parsedMembers = <String, FriendMemberLocation>{};
    final rawMembers = raw['members'];
    if (rawMembers is Map) {
      rawMembers.forEach((key, value) {
        final id = key.toString();
        final parsed = FriendMemberLocation.fromJson(id, value);
        if (parsed != null) {
          // Conserva la última coordenada cacheada si el registro remoto aún no la tiene
          final prev = fallbackCache?.members[id];
          if (!parsed.hasCoordinates && prev != null && prev.hasCoordinates) {
            parsedMembers[id] = parsed.copyWith(
              lat: prev.lat,
              lon: prev.lon,
              altitudeM: prev.altitudeM,
              accuracyM: prev.accuracyM,
              resortId: prev.resortId,
              resortName: prev.resortName,
              pisteOrLift: prev.pisteOrLift,
              updatedAtMs: prev.updatedAtMs,
            );
          } else {
            parsedMembers[id] = parsed;
          }
        }
      });
    }

    return FriendGroup(
      code: code.toUpperCase(),
      name: name,
      creatorId: creatorId,
      createdAtMs: createdAtMs,
      members: parsedMembers,
      lastSyncedAtMs: syncedAtMs ?? (raw['lastSyncedAtMs'] as num?)?.toInt(),
    );
  }
}
