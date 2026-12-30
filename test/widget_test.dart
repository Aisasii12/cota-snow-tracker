import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cota_snow/main.dart';
import 'package:cota_snow/models/friend_group.dart';
import 'package:cota_snow/models/resort.dart';
import 'package:cota_snow/screens/friend_groups_screen.dart';
import 'package:cota_snow/screens/resort_detail_screen.dart';
import 'package:cota_snow/screens/settings_screen.dart';
import 'package:cota_snow/services/app_controller.dart';
import 'package:cota_snow/services/fgc_dynamic_forfait_client.dart';
import 'package:cota_snow/services/forfait_service.dart';
import 'package:cota_snow/services/friend_group_service.dart';
import 'package:cota_snow/services/gps_track_matcher.dart';
import 'package:cota_snow/services/infonieve_service.dart';
import 'package:cota_snow/services/live_piste_status_service.dart';
import 'package:cota_snow/services/offline_map_cache_service.dart';
import 'package:cota_snow/services/osm_map_service.dart';
import 'package:cota_snow/services/traffic_service.dart';
import 'package:cota_snow/services/update_service.dart';
import 'package:cota_snow/services/weather_service.dart';
import 'package:cota_snow/theme/app_theme.dart';
import 'package:cota_snow/widgets/elevation_weather_card.dart';
import 'package:cota_snow/widgets/history_chart.dart';
import 'package:cota_snow/widgets/interactive_webcam.dart';
import 'package:cota_snow/widgets/ios_update_sheet.dart';
import 'package:cota_snow/widgets/resort_logo.dart';
import 'package:cota_snow/widgets/share_report_sheet.dart';
import 'package:cota_snow/widgets/ski_map_3d.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<Resort> parsedResorts;

  setUpAll(() async {
    final raw = await rootBundle.loadString('assets/data/resorts.json');
    parsedResorts = (jsonDecode(raw) as List<dynamic>)
        .map((e) => Resort.fromJson(e as Map<String, dynamic>))
        .toList();
  });

  test('UpdateService compares semantic versions accurately', () {
    expect(UpdateService.isNewerVersion('v1.2.0', '1.1.0'), isTrue);
    expect(UpdateService.isNewerVersion('v2.0.0', '1.9.9'), isTrue);
    expect(UpdateService.isNewerVersion('v1.2.0', '1.2.0'), isFalse);
    expect(UpdateService.isNewerVersion('v0.9.9', '1.0.0'), isFalse);
  });

  test('InfonieveService decodes Spanish & Catalan HTML entities cleanly', () {
    expect(InfonieveService.decodeHtml('Baqueira - N&uacute;cleo 1800'), 'Baqueira - Núcleo 1800');
    expect(InfonieveService.decodeHtml('Port d&acute;Envalira'), "Port d'Envalira");
    expect(InfonieveService.decodeHtml('Espa&ntilde;a &amp; Andorra'), 'España & Andorra');
  });

  test('InteractiveWebcam daylight hours exclude dark nighttime hours', () {
    final (decMin, decMax) = InteractiveWebcamState.daylightRangeForDate(DateTime(2026, 12, 21));
    expect(decMin, greaterThanOrEqualTo(8));
    expect(decMax, lessThanOrEqualTo(18));

    final (marMin, marMax) = InteractiveWebcamState.daylightRangeForDate(DateTime(2027, 3, 15));
    expect(marMin, greaterThanOrEqualTo(7));
    expect(marMax, lessThanOrEqualTo(19));
  });

  test('Bundled resorts.json & osm_resorts.json.gz parse all 44 resorts cleanly', () async {
    expect(parsedResorts.length, 44);
    expect(parsedResorts.where((r) => r.country == 'Andorra').length, 3);
    expect(parsedResorts.where((r) => r.country == 'España').length, 41);

    for (final r in parsedResorts) {
      expect(r.monogram.isNotEmpty, isTrue);
      expect(r.infonieveSlug.isNotEmpty, isTrue);
      expect(r.roads.isNotEmpty, isTrue);
      expect(r.history30d.length, 30);
      expect(r.forecast.length, 7);
    }

    final baqueira = parsedResorts.firstWhere((r) => r.id == 'baqueira-beret');
    final osm = await OsmMapService.loadForResort(baqueira);
    expect(osm.pistes.length, greaterThan(20));
    expect(osm.lifts.length, greaterThan(5));
  });

  test('Interactive 3D map bounds camera strictly to resort and supports GPS + active highlight + offline proxy', () async {
    final html = await rootBundle.loadString('assets/map3d/map3d.html');
    expect(html, contains('renderWorldCopies: false'));
    expect(html, contains('setMaxBounds('));
    expect(html, contains('setMinZoom('));
    expect(html, contains('resort-outside-mask'));
    expect(html, contains('window.setUserLocation'));
    expect(html, contains('window.setActiveGpsFeature'));
    expect(html, contains('pistes-gps-active'));
    expect(html, contains('lifts-gps-active'));
    expect(html, contains('tileProxyBase'));
    expect(html, contains('pistes-open-black'));
    expect(html, contains('pistes-open-black-casing'));
    expect(html, contains('window.set3DMode'));
    expect(html, contains('attributionControl: false'));
    expect(html, contains('reloadStylePreservingOverlays'));
    expect(html, contains('pistes-closed-black'));
    expect(html, contains('lifts-hit'));
    expect(html, contains('lifts-selected'));
    expect(html, contains("type: 'lift'"));
    expect(html, contains('window.setFriendsLocations'));
    expect(html, contains('window.focusFriend'));
    expect(html, contains('friend-marker'));
    expect(html, isNot(contains('opentopomap')));
  });

  test('GpsTrackMatcher computes exact segment distance, lift priority, crossing hysteresis, and Nordic fallback', () async {
    final baqueira = parsedResorts.firstWhere((r) => r.id == 'baqueira-beret');
    final baseLat = baqueira.lat;
    final baseLon = baqueira.lon;

    // 1. Exact point-to-segment distance mid-segment (2 km long straight piste, endpoints ~1 km away)
    final longPiste = OsmPiste(
      id: 'p-long',
      name: 'Cara Nord',
      difficulty: 'red',
      lengthKm: 2.0,
      coords: [
        [baseLon - 0.012, baseLat],
        [baseLon + 0.012, baseLat],
      ],
      open: true,
    );
    // Point 18 m north of the exact midpoint (~1000 m from each vertex!)
    final midOffsetLat = baseLat + (18.0 / 111320.0);
    final segDist = GpsTrackMatcher.pointToPolylineDistanceM(midOffsetLat, baseLon, longPiste.coords);
    expect(segDist, closeTo(18.0, 2.0));

    // 2. Crossing hysteresis prevents flickering between two intersecting pistes
    final crossPiste = OsmPiste(
      id: 'p-cross',
      name: 'Mirador',
      difficulty: 'blue',
      lengthKm: 1.4,
      coords: [
        [baseLon, baseLat - 0.008],
        [baseLon, baseLat + 0.008],
      ],
      open: true,
    );
    final synthData = OsmResortMapData(
      pistes: [longPiste, crossPiste],
      lifts: [
        OsmLift(
          id: 'l-1',
          name: 'Pla de Baqueira',
          type: 'chair',
          coords: [
            [baseLon - 0.010, baseLat + (24.0 / 111320.0)],
            [baseLon + 0.010, baseLat + (24.0 / 111320.0)],
          ],
        ),
      ],
      pois: const [],
    );

    final firstMatch = GpsTrackMatcher.match(
      lat: midOffsetLat,
      lon: baseLon + 0.002,
      resort: baqueira,
      osmData: synthData,
      altitudeDeltaM: -4.0,
    );
    expect(firstMatch.kind, GpsMatchKind.piste);
    expect(firstMatch.piste?.id, 'p-long');
    expect(firstMatch.activeFeatureKind, 'piste');
    expect(firstMatch.activeFeatureId, 'p-long');

    // Near intersection: 28 m from p-long and 18 m from p-cross -> diff is 10 m < 18 m hysteresis -> stays p-long
    final nearCrossMatch = GpsTrackMatcher.match(
      lat: baseLat + (28.0 / 111320.0),
      lon: baseLon + (18.0 / (111320.0 * 0.73)),
      resort: baqueira,
      osmData: synthData,
      previousMatch: firstMatch,
      altitudeDeltaM: -4.0,
    );
    expect(nearCrossMatch.kind, GpsMatchKind.piste);
    expect(nearCrossMatch.piste?.id, 'p-long');

    // Clearly on p-cross (60 m from p-long, 4 m from p-cross) -> transitions cleanly to p-cross
    final transitionedMatch = GpsTrackMatcher.match(
      lat: baseLat + (60.0 / 111320.0),
      lon: baseLon + (4.0 / (111320.0 * 0.73)),
      resort: baqueira,
      osmData: synthData,
      previousMatch: firstMatch,
      altitudeDeltaM: -4.0,
    );
    expect(transitionedMatch.kind, GpsMatchKind.piste);
    expect(transitionedMatch.piste?.id, 'p-cross');

    // 3. Ski lift priority when climbing along the lift line
    final liftMatch = GpsTrackMatcher.match(
      lat: baseLat + (22.0 / 111320.0),
      lon: baseLon + 0.002,
      resort: baqueira,
      osmData: synthData,
      altitudeDeltaM: 5.0, // climbing!
    );
    expect(liftMatch.kind, GpsMatchKind.lift);
    expect(liftMatch.lift?.id, 'l-1');
    expect(liftMatch.activeFeatureKind, 'lift');
    expect(GpsTrackMatcher.formatLiftName(liftMatch.lift!), 'Telesilla Pla de Baqueira');

    // 4. Clean fallback for all 5 Nordic resorts without OSM vector tracks
    const vectorlessIds = [
      'llanos-del-hospital',
      'llessui-lles',
      'guils-fontanera',
      'puerto-la-ragua',
      'pineta',
    ];
    for (final id in vectorlessIds) {
      final nordic = parsedResorts.firstWhere((r) => r.id == id);
      final nordicOsm = await OsmMapService.loadForResort(nordic);
      final inside = GpsTrackMatcher.match(
        lat: nordic.lat,
        lon: nordic.lon,
        resort: nordic,
        osmData: nordicOsm,
      );
      expect(inside.hasVectorTracks, isFalse, reason: '$id has no OSM vector pistes');
      expect(inside.kind, GpsMatchKind.resortArea);

      final farOutside = GpsTrackMatcher.match(
        lat: 40.4168,
        lon: -3.7038,
        resort: nordic,
        osmData: nordicOsm,
      );
      expect(farOutside.kind, GpsMatchKind.outside);
    }
  });

  test('3-elevation weather lapse-rate estimates and Open-Meteo 3-band parser work accurately', () {
    final baqueira = parsedResorts.firstWhere((r) => r.id == 'baqueira-beret');
    baqueira.elevationWeather = {};

    final baseEst = baqueira.elevationBandOrEstimate('base');
    final midEst = baqueira.elevationBandOrEstimate('mid');
    final summitEst = baqueira.elevationBandOrEstimate('summit');
    expect(baseEst.elevationM, baqueira.elevationMin);
    expect(midEst.elevationM, baqueira.elevationMid);
    expect(summitEst.elevationM, baqueira.elevationMax);
    expect(baseEst.tempC, greaterThanOrEqualTo(midEst.tempC));
    expect(midEst.tempC, greaterThanOrEqualTo(summitEst.tempC));
    expect(summitEst.windKmh, greaterThanOrEqualTo(baseEst.windKmh));

    // Realistic batched 3-elevation Open-Meteo JSON response
    List<String> mkTimes() => List.generate(
          36,
          (i) => i < 24
              ? '2026-12-21T${i.toString().padLeft(2, '0')}:00'
              : '2026-12-22T${(i - 24).toString().padLeft(2, '0')}:00',
        );
    Map<String, dynamic> mkEntry({
      required double temp,
      required double wind,
      required double gusts,
      required int cloud,
      required double visM,
      required double uv,
      required double freezeM,
      required int code,
    }) =>
        {
          'current': {
            'time': '2026-12-21T10:15',
            'temperature_2m': temp,
            'apparent_temperature': temp - 4,
            'wind_speed_10m': wind,
            'wind_gusts_10m': gusts,
            'cloud_cover': cloud,
            'weather_code': code,
            'snowfall': 0.6,
          },
          'hourly': {
            'time': mkTimes(),
            'temperature_2m': List.filled(36, temp),
            'apparent_temperature': List.filled(36, temp - 4),
            'snowfall': List.filled(36, 0.5),
            'wind_speed_10m': List.filled(36, wind),
            'wind_gusts_10m': List.filled(36, gusts),
            'cloud_cover': List.filled(36, cloud),
            'visibility': List.filled(36, visM),
            'uv_index': List.filled(36, uv),
            'weather_code': List.filled(36, code),
            'freezing_level_height': List.filled(36, freezeM),
          },
        };

    final payload = [
      mkEntry(temp: 1.0, wind: 14, gusts: 24, cloud: 30, visM: 18000, uv: 3.2, freezeM: 1850, code: 1),
      mkEntry(temp: -3.0, wind: 26, gusts: 48, cloud: 90, visM: 600, uv: 2.1, freezeM: 1850, code: 45),
      mkEntry(temp: -7.0, wind: 48, gusts: 74, cloud: 95, visM: 1200, uv: 6.4, freezeM: 1850, code: 73),
    ];

    final parsed = WeatherService.parseElevationWeatherPayload(payload, baqueira);
    expect(parsed.keys, containsAll(['base', 'mid', 'summit']));
    expect(parsed['base']!.hourly.length, 24);
    expect(parsed['base']!.hourly.first.hour, 10); // aligned to current 10:15 Madrid hour
    expect(parsed['mid']!.visibilityLabel, 'Niebla densa');
    expect(parsed['mid']!.hasFogWarning, isTrue);
    expect(parsed['mid']!.windRiskLevel, 'moderate');
    expect(parsed['summit']!.windRiskLevel, 'high');
    expect(parsed['summit']!.uvRiskLabel, 'Alto');
    expect(parsed['summit']!.snowlineM, 1600); // 1850 - 250 = 1600
  });

  test('OfflineMapCacheService builds compact bounded tile plans for resorts', () async {
    final baqueira = parsedResorts.firstWhere((r) => r.id == 'baqueira-beret');
    final baqueiraOsm = await OsmMapService.loadForResort(baqueira);
    final bPlan = OfflineMapCacheService.planTilesForResort(baqueira, baqueiraOsm);
    expect(bPlan.tiles.length, greaterThan(20));
    expect(bPlan.tiles.length, lessThan(260));
    expect(bPlan.estimatedMb, lessThan(10.0));

    final grandvalira = parsedResorts.firstWhere((r) => r.id == 'grandvalira');
    final gvOsm = await OsmMapService.loadForResort(grandvalira);
    final gvPlan = OfflineMapCacheService.planTilesForResort(grandvalira, gvOsm);
    expect(gvPlan.tiles.length, greaterThan(20));
    expect(gvPlan.tiles.length, lessThan(260));
    expect(gvPlan.estimatedMb, lessThan(10.0));

    final llanos = parsedResorts.firstWhere((r) => r.id == 'llanos-del-hospital');
    final llanosOsm = await OsmMapService.loadForResort(llanos);
    final lPlan = OfflineMapCacheService.planTilesForResort(llanos, llanosOsm);
    expect(lPlan.tiles.any((t) => t.layer == 'opensnow'), isTrue);
  });

  test('All bundled resort PNG logos are genuine compressed PNGs under 64 KB', () async {
    const sampleIds = [
      'aransa',
      'balneario-panticosa',
      'masella',
      'somport-candanchu',
      'tuixent-la-vansa',
      'valle-laciana-leitariegos',
      'guils-fontanera',
      'baqueira-beret',
      'lunada',
      'punto-nieve-santa-ines',
      'pineta',
      'navafria',
      'sierra-nevada',
    ];
    for (final id in sampleIds) {
      final bd = await rootBundle.load('assets/logos_png/$id.png');
      final bytes = bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
      expect(bytes.length, lessThan(64 * 1024), reason: '$id.png should be compact');
      // PNG magic bytes: 89 50 4E 47 0D 0A 1A 0A
      expect(bytes.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
          reason: '$id.png must be a real PNG');
    }
  });

  test('ShareReportSheet formats concise snow report text cleanly', () {
    final baqueira = parsedResorts.firstWhere((r) => r.id == 'baqueira-beret');
    final txt = ShareReportSheet.buildShareText(baqueira);
    expect(txt, contains('COTA · Baqueira Beret'));
    expect(txt, contains('Espesor:'));
    expect(txt, contains('Previsión:'));
  });

  test('ForfaitService calculates age tiers, insurance, card fee, buy URLs, and off-season freeze accurately', () {
    final svc = ForfaitService();
    final highDay = DateTime(2026, 12, 26); // Navidad -> temporada alta
    final lowDay = DateTime(2027, 1, 13);   // Miércoles enero -> temporada baja

    // 1. Todas las 44 estaciones tienen perfil y URL oficial de compra válida
    for (final r in parsedResorts) {
      final q = svc.quoteForResort(r.id, onDate: highDay);
      expect(q, isNotNull, reason: 'Falta perfil de forfait para ${r.id}');
      expect(q!.priceNoCard, greaterThanOrEqualTo(0));
      expect(q.priceWithCard, greaterThanOrEqualTo(q.priceNoCard));
      final uri = svc.buyUriForResort(r.id, q, onDate: highDay);
      expect(uri, isNotNull, reason: 'Falta URL oficial de compra para ${r.id}');
      expect(uri!.scheme == 'https' || uri.scheme == 'http', isTrue);
      expect(uri.host.isNotEmpty, isTrue);
    }

    // 2. Cálculo exacto de edad antes y después del cumpleaños
    expect(ForfaitService.calculateAge(DateTime(2000, 12, 25), DateTime(2026, 12, 24)), 25);
    expect(ForfaitService.calculateAge(DateTime(2000, 12, 24), DateTime(2026, 12, 24)), 26);

    // 3. Sin fecha de nacimiento usa Adulto por defecto
    final defaultAdult = svc.quoteForResort('baqueira-beret', onDate: highDay)!;
    expect(defaultAdult.userAge, isNull);
    expect(defaultAdult.tierLabel.toLowerCase(), contains('adult'));

    // 4. Seguro opcional y suplemento de tarjeta física
    final withIns = svc.quoteForResort(
      'baqueira-beret',
      birthDate: DateTime(1996, 5, 10),
      includeInsurance: true,
      onDate: highDay,
    )!;
    final noIns = svc.quoteForResort(
      'baqueira-beret',
      birthDate: DateTime(1996, 5, 10),
      includeInsurance: false,
      onDate: highDay,
    )!;
    expect(withIns.priceNoCard, greaterThanOrEqualTo(noIns.priceNoCard));
    expect(withIns.priceWithCard, closeTo(withIns.priceNoCard + withIns.cardFee, 0.01));

    // 5. Regresiones: Veterano II vs Veterano I, stale T.Baja en T.Alta y off-season
    svc.applyRemoteDailyPayload({
      'date': '2026-12-25',
      'seasonMode': 'low',
      'resorts': {
        'la-molina': {
          'mode': 'live_official',
          'seasonMode': 'low',
          'updatedDate': '2026-12-25',
          'stale': true,
          'tiers': {'adulto': 39.0, 'veterano i': 32.5},
          'lastSeasonStandard': {'adulto': 46.0, 'veterano i': 35.0},
          'buyUrlTemplate': 'https://example.com/buy?d={date}&t={tier}&a={age}',
        },
        'masella': {
          'mode': 'live_official',
          'seasonMode': 'high',
          'updatedDate': '2026-12-26',
          'tiers': {'veterano i': 46.0, 'veterano ii': 10.0},
          'lastSeasonStandard': {'veterano i': 46.0, 'veterano ii': 10.0},
        },
      },
    });

    // Veterano II (76 años) en La Molina NO debe cruzar con 32.5 de Veterano I
    final vet2Molina = svc.quoteForResort(
      'la-molina',
      birthDate: DateTime(1950, 3, 1),
      includeInsurance: false,
      onDate: lowDay,
    )!;
    expect(vet2Molina.basePassPrice, isNot(32.5));

    // Veterano II en Masella sí coge 10.0 exacto y live
    final vet2Masella = svc.quoteForResort(
      'masella',
      birthDate: DateTime(1950, 3, 1),
      includeInsurance: false,
      onDate: highDay,
    )!;
    expect(vet2Masella.basePassPrice, 10.0);
    expect(vet2Masella.isLiveDaily, isTrue);

    // En día de temporada alta (2026-12-26), el stale de T. Baja (39.0) no debe pisar
    final adultMolinaHigh = svc.quoteForResort(
      'la-molina',
      birthDate: DateTime(1990, 6, 1),
      includeInsurance: false,
      onDate: highDay,
    )!;
    expect(adultMolinaHigh.basePassPrice, isNot(39.0));
    expect(adultMolinaHigh.isLiveDaily, isFalse);

    // Fuera de temporada congela lastSeasonStandard (46.0)
    final offSeasonMolina = svc.quoteForResort(
      'la-molina',
      birthDate: DateTime(1990, 6, 1),
      includeInsurance: false,
      isOffSeason: true,
      onDate: DateTime(2027, 7, 15),
    )!;
    expect(offSeasonMolina.isOffSeasonStandard, isTrue);
    expect(offSeasonMolina.isLiveDaily, isFalse);
    expect(offSeasonMolina.basePassPrice, 46.0);

    // Plantilla de URL sustituye {date}, {tier} y {age}
    final templatedUri = svc.buyUriForResort('la-molina', adultMolinaHigh, onDate: highDay)!;
    expect(templatedUri.toString(), 'https://example.com/buy?d=2026-12-26&t=adulto&a=36');

    // Corte de jornada a las 17:00 -> cita para mañana con isForTomorrow = true
    final morning = DateTime(2026, 12, 25, 10, 30);
    final evening = DateTime(2026, 12, 25, 18, 15);
    final (morningTarget, morningTomorrow) = ForfaitService.resolveTargetDate(morning);
    final (eveningTarget, eveningTomorrow) = ForfaitService.resolveTargetDate(evening);
    expect(morningTarget.day, 25);
    expect(morningTomorrow, isFalse);
    expect(eveningTarget.day, 26);
    expect(eveningTomorrow, isTrue);
    final qTomorrow = svc.quoteForResort('port-aine', onDate: evening)!;
    expect(qTomorrow.isForTomorrow, isTrue);
    expect(qTomorrow.targetDateIso, '2026-12-26');

    // FGC Axess tier normalization no debe confundir Veterano I (65 a 74 años) con Veterano II
    expect(FgcDynamicForfaitClient.normalizeTierName('VETERANO I (65 a 74 años)'), 'veterano i');
    expect(FgcDynamicForfaitClient.normalizeTierName('VETERANO II (+75 años)'), 'veterano ii');
    expect(FgcDynamicForfaitClient.normalizeTierName('ADULTO (26 a 64 años)'), 'adulto');

    // loadRemoteData conserva el precio dinámico en directo del móvil frente al estático de GitHub
    final (todayTarget, _) = ForfaitService.resolveTargetDate();
    final todayTargetIso =
        '${todayTarget.year.toString().padLeft(4, '0')}-${todayTarget.month.toString().padLeft(2, '0')}-${todayTarget.day.toString().padLeft(2, '0')}';
    final svcLive = ForfaitService();
    svcLive.loadRemoteData({
      'date': todayTargetIso,
      'targetDate': todayTargetIso,
      'seasonMode': 'high',
      'resorts': {
        'port-aine': {
          'mode': 'live_official',
          'source': 'ecommerce.pirineu365.cat',
          'targetDate': todayTargetIso,
          'updatedDate': todayTargetIso,
          'stale': false,
          'tiers': {'adulto': 23.5},
        },
      },
    });
    // Llega el JSON remoto de GitHub con tarifa estática pirineu365.cat (44.0)
    svcLive.loadRemoteData({
      'date': todayTargetIso,
      'targetDate': todayTargetIso,
      'seasonMode': 'high',
      'resorts': {
        'port-aine': {
          'mode': 'live_official',
          'source': 'pirineu365.cat',
          'targetDate': todayTargetIso,
          'updatedDate': todayTargetIso,
          'stale': false,
          'tiers': {'adulto': 44.0},
        },
      },
    });
    final qKeptLive = svcLive.quoteForResort('port-aine', includeInsurance: false)!;
    expect(qKeptLive.basePassPrice, 23.5);
    expect(svcLive.exportCachedPayload()['resorts'], isA<Map>());
  });

  test('LivePisteStatusService parses official FGC/Sierra Nevada reports and syncs exact open pistes and lifts on 3D map', () async {
    expect(LivePisteStatusService.normalizeName('Telecadira JET CIM', isLift: true), 'jet cim');
    expect(LivePisteStatusService.normalizeName('Cinta Debutants I', isLift: true), 'debutants 1');
    expect(LivePisteStatusService.normalizeName('PRATS DELS CLOTS'), 'prats clots');

    final fgcSample = jsonEncode({
      'results': [
        {
          'bunit': jsonEncode({'id': 19, 'name': 'Port Ainé'}),
          'skislopes': jsonEncode([
            {
              'is_open': true,
              'skislope': {
                'name': {
                  'ca': "Pic de l'Orri - Bellavista",
                  'es': "Pic de l'Orri - Bellavista",
                },
              },
            },
            {
              'is_open': false,
              'skislope': {
                'name': {'ca': 'El Gall Fer', 'es': 'El Gall Fer'},
              },
            },
          ]),
          'skilifts': jsonEncode([
            {
              'is_open': true,
              'skilift': {
                'sections': [
                  {
                    'last_exit': '16:30:00',
                    'name': {'ca': 'TSD Jet Cim', 'es': 'TSD Jet Cim'},
                  },
                ],
              },
            },
            {
              'is_open': false,
              'skilift': {
                'sections': [
                  {
                    'last_exit': '16:15:00',
                    'name': {'ca': 'TC Roní', 'es': 'TC Roní'},
                  },
                ],
              },
            },
          ]),
        },
      ],
    });

    final fgcParsed = LivePisteStatusService.parseFgcPayload(fgcSample);
    expect(fgcParsed.containsKey('port-aine'), isTrue);
    final paReport = fgcParsed['port-aine']!;
    expect(
      LivePisteStatusService.matchStatus("Pic de l'Orri - Bellavista", paReport.pistes),
      isTrue,
    );
    expect(LivePisteStatusService.matchStatus('Gall Fer', paReport.pistes), isFalse);
    expect(LivePisteStatusService.matchStatus('Telecadira Jet-Cim', paReport.lifts, isLift: true), isTrue);
    expect(LivePisteStatusService.matchStatus('Telecadira Roní', paReport.lifts, isLift: true), isFalse);
    expect(paReport.liftClosingTimes['jet cim'], '16:30');

    final portAine = parsedResorts.firstWhere((r) => r.id == 'port-aine');
    portAine.livePisteStatus = paReport;
    portAine.livePisteStatusVersion++;
    final osm = await OsmMapService.loadForResort(portAine);
    final openPistes = osm.pistes.where((p) => p.open).toList();
    final bellavista = osm.pistes.firstWhere((p) => p.name.toLowerCase().contains('bellavista'));
    expect(bellavista.open, isTrue);
    // Ninguna pista cerrada en el parte oficial debe marcarse abierta
    final gallFer = osm.pistes.where((p) => p.name.toLowerCase().contains('gall fer'));
    expect(gallFer, isNotEmpty);
    for (final p in gallFer) {
      expect(p.open, isFalse);
    }
    expect(openPistes.length, lessThan(osm.pistes.length));

    final jetCim = osm.lifts.firstWhere((l) => l.name.toLowerCase().contains('jet'));
    expect(jetCim.open, isTrue);
    expect(jetCim.closingTime, '16:30');
    final roni = osm.lifts.where((l) => l.name.toLowerCase().contains('ron'));
    expect(roni, isNotEmpty);
    for (final l in roni) {
      expect(l.open, isFalse);
    }
    // Restaura estado limpio
    portAine.livePisteStatus = null;

    final snSample = jsonEncode({
      'Partes': [
        {
          'Parte': {
            'partenieve': {
              'remontes': {
                'r1': {'@nombre': 'Tcb. Al-Andalus', '#text': 'true'},
                'r2': {'@nombre': 'Tsd. Stadium', '#text': 'false'},
              },
              'pistas': {
                'paginas': [
                  {
                    'pista': [
                      {'@nombre': 'El Río', '@estado': 'true'},
                      {'@nombre': 'Neveros', '@estado': 'false'},
                    ],
                  },
                ],
              },
            },
          },
        },
      ],
    });
    final snReport = LivePisteStatusService.parseSierraNevadaPayload(snSample);
    expect(snReport, isNotNull);
    expect(LivePisteStatusService.matchStatus('El Río', snReport!.pistes), isTrue);
    expect(LivePisteStatusService.matchStatus('Neveros', snReport.pistes), isFalse);
    expect(LivePisteStatusService.matchStatus('Al-Andalus', snReport.lifts, isLift: true), isTrue);
    expect(LivePisteStatusService.matchStatus('Stadium', snReport.lifts, isLift: true), isFalse);
  });

  test('TrafficService parses Mobilitat Andorra + FGC Cremallera and marks all 44 resorts official', () {
    // 1. Ninguna de las 44 estaciones conserva un código genérico "Acceso"
    for (final r in parsedResorts) {
      for (final rd in r.roads) {
        expect(rd.code.trim().toUpperCase(), isNot('ACCESO'),
            reason: '${r.id} todavía tiene código genérico Acceso');
      }
    }

    // 2. Mobilitat Andorra: Fase Amarilla = chains/amarillo (no closed por prohibición de motos),
    //    ignora Obras y cierre invernal de Port de Cabús.
    final mobSample = jsonEncode({
      'success': true,
      'result': [
        {
          'id': 393,
          'category_id': 13,
          'category': {'id': 13, 'title': 'Color de la nieve amarillo'},
          'title': 'FASE AMARILLA CG2 - Puerto de Envalira',
          'text': '<p>- Uso obligatorio de neumáticos especiales o equipamientos.</p><p>- Se prohíbe la circulación de motocicletas</p>',
          'lat': '42.5400',
          'lng': '1.7192',
        },
        {
          'id': 992,
          'category_id': 2,
          'category': {'id': 2, 'title': 'Obras'},
          'title': 'Obras de Embellecimiento CG-2 Canillo',
          'text': '',
          'lat': '42.5663',
          'lng': '1.5998',
        },
        {
          'id': 1030,
          'category_id': 16,
          'category': {'id': 16, 'title': 'Color de la nieve Negra'},
          'title': 'FASE NEGRA CG4- Accés al Port de Cabús',
          'text': '<p>- SE PROHÍBE LA CIRCULACIÓN</p>',
          'lat': '42.5471',
          'lng': '1.4526',
        },
      ],
    });
    final mobInc = TrafficService.parseMobilitatJson(mobSample);
    expect(mobInc.length, 1);
    expect(mobInc.first.status, 'chains');
    expect(mobInc.first.dgtLevel, 'amarillo');
    expect(mobInc.first.roadKeys, contains('CG2'));

    // 3. FGC Cremallera Vall de Núria
    final fgcSample = jsonEncode({
      'results': [
        {'name': 'Tren Cremallera Vall de Núria', 'facility_type': 'Accés', 'is_open': '1'},
      ],
    });
    final fgcRes = TrafficService.parseFgcCremalleraJson(fgcSample);
    expect(fgcRes.loaded, isTrue);
    expect(fgcRes.isOpen, isTrue);

    // 4. Con los 4 feeds oficiales cargados, TODAS las carreteras de las 44 estaciones son oficiales
    final snap = TrafficSnapshot(
      dgtLoaded: true,
      sctLoaded: true,
      mobilitatLoaded: true,
      fgcCremalleraLoaded: true,
      fgcCremalleraOpen: true,
      incidents: mobInc,
      fetchedAt: DateTime.now(),
    );
    final trafficSvc = TrafficService();
    for (final r in parsedResorts) {
      trafficSvc.applyToResort(r, snap);
      for (final rd in r.roads) {
        expect(rd.isLiveOfficial, isTrue,
            reason: '${r.id} (${rd.code}) debería tener datos oficiales reales');
      }
    }

    // 5. En Grandvalira, Fase Amarilla del Puerto de Envalira aplica al Puerto pero NO al Túnel
    final gv = parsedResorts.firstWhere((r) => r.id == 'grandvalira');
    final portEnvalira = gv.roads.firstWhere((rd) => rd.name.contains('Port'));
    final tunelEnvalira = gv.roads.firstWhere((rd) => rd.name.contains('Túnel'));
    final n145 = gv.roads.firstWhere((rd) => rd.code == 'N-145');
    expect(portEnvalira.status, 'chains');
    expect(portEnvalira.source, 'mobilitat');
    expect(tunelEnvalira.status, 'open');
    expect(tunelEnvalira.source, 'mobilitat');
    expect(n145.source, 'sct');
    expect(TrafficService.resortTrafficSummary(gv.roads), 'Mobilitat AND / SCT oficial');

    final nuria = parsedResorts.firstWhere((r) => r.id == 'vall-de-nuria');
    expect(nuria.roads.first.source, 'fgc');
    expect(TrafficService.resortTrafficSummary(nuria.roads), 'FGC oficial');
  });

  test('FriendGroupService supports multi-group RTDB sync, creator delete, offline fallback, SSE, and resort-only battery guard', () async {
    // 1. Código de 6 caracteres, paleta ampliada de colores y detección de estación para ahorrar batería
    expect(FriendGroupService.paletteHex.length, greaterThanOrEqualTo(16));
    expect(FriendGroupService.paletteHex.toSet().length, FriendGroupService.paletteHex.length);
    final code = FriendGroupService.generateGroupCode();
    expect(code.length, 6);
    expect(FriendGroupService.normalizeGroupCode(' k7m-4p9 '), 'K7M4P9');

    final portAine = parsedResorts.firstWhere((r) => r.id == 'port-aine');
    final nearRes = FriendGroupService.findNearbyResort(portAine.lat, portAine.lon, parsedResorts);
    expect(nearRes.resort?.id, 'port-aine');

    final madridRes = FriendGroupService.findNearbyResort(40.4168, -3.7038, parsedResorts);
    expect(madridRes.resort, isNull); // Fuera de pistas -> GPS permanece apagado

    final closestFromMadrid =
        FriendGroupService.findClosestResortAnyDistance(40.4168, -3.7038, parsedResorts);
    expect(closestFromMadrid.resort?.id, anyOf('puerto-navacerrada', 'valdesqui'));
    expect(closestFromMadrid.distanceKm, lessThan(60.0));

    // 2. Estado en directo vs última ubicación offline
    final now = DateTime.now();
    final liveFriend = FriendMemberLocation(
      memberId: 'u_live',
      name: 'Carlos',
      colorHex: '#06B6D4',
      lat: portAine.lat,
      lon: portAine.lon,
      altitudeM: 2140,
      resortId: 'port-aine',
      resortName: 'Port Ainé',
      pisteOrLift: 'Pista Bellavista',
      updatedAtMs: now.millisecondsSinceEpoch - 20 * 1000,
      joinedAtMs: now.millisecondsSinceEpoch - 3600 * 1000,
    );
    expect(liveFriend.isLiveAt(now), isTrue);
    expect(liveFriend.freshnessLabel(now), contains('En directo'));

    final cafeHeartbeatFriend = liveFriend.copyWith(
      updatedAtMs: now.millisecondsSinceEpoch - 210 * 1000,
    );
    expect(cafeHeartbeatFriend.isLiveAt(now), isTrue);
    expect(cafeHeartbeatFriend.freshnessLabel(now), contains('En directo'));

    final staleFriend = liveFriend.copyWith(
      updatedAtMs: now.millisecondsSinceEpoch - 12 * 60 * 1000,
    );
    expect(staleFriend.isLiveAt(now), isFalse);
    expect(staleFriend.freshnessLabel(now), contains('Última ubicación'));

    // 3. Mock Firebase Realtime Database para probar múltiples grupos, borrado por creador y fallback offline
    final dbStore = <String, Map<String, dynamic>>{};
    bool simulateOffline = false;

    final mockClient = MockClient((req) async {
      if (simulateOffline) {
        throw Exception('No internet');
      }
      final path = req.url.path; // /groups/<CODE>.json or /groups/<CODE>/meta.json or /groups/<CODE>/members/<ID>.json
      final clean = path.replaceFirst(RegExp(r'\.json$'), '');
      final segs = clean.split('/').where((s) => s.isNotEmpty).toList();
      if (segs.length >= 2 && segs[0] == 'groups') {
        final gCode = segs[1];
        if (req.method == 'GET') {
          final groupData = dbStore[gCode];
          if (segs.length == 2) {
            return http.Response(groupData == null ? 'null' : jsonEncode(groupData), 200);
          }
          if (segs.length == 3 && segs[2] == 'meta') {
            final meta = groupData?['meta'];
            return http.Response(meta == null ? 'null' : jsonEncode(meta), 200);
          }
        } else if (req.method == 'PUT') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          if (segs.length == 2) {
            dbStore[gCode] = body;
            return http.Response(jsonEncode(body), 200);
          }
          if (segs.length == 4 && segs[2] == 'members') {
            final groupData = dbStore[gCode]!;
            final members = Map<String, dynamic>.from((groupData['members'] as Map?) ?? {});
            members[segs[3]] = body;
            groupData['members'] = members;
            return http.Response(jsonEncode(body), 200);
          }
        } else if (req.method == 'DELETE') {
          if (segs.length == 2) {
            dbStore.remove(gCode);
            return http.Response('null', 200);
          }
          if (segs.length == 4 && segs[2] == 'members') {
            final groupData = dbStore[gCode];
            if (groupData != null && groupData['members'] is Map) {
              (groupData['members'] as Map).remove(segs[3]);
            }
            return http.Response('null', 200);
          }
        }
      }
      return http.Response('null', 404);
    });

    SharedPreferences.setMockInitialValues({
      'cota_friend_db_url_override': 'https://cota-test-default-rtdb.europe-west1.firebasedatabase.app',
    });
    final prefs = await SharedPreferences.getInstance();
    final svc = FriendGroupService(httpClient: mockClient);
    addTearDown(svc.dispose);
    await svc.init(prefs: prefs, resorts: parsedResorts);

    // Crear grupo 1 (somos creadores)
    final c1 = await svc.createGroup(groupName: 'Port Ainé Finde', memberName: 'Álex');
    expect(c1.ok, isTrue);
    expect(c1.group, isNotNull);
    final code1 = c1.group!.code;

    // Grupo 2 creado por otro usuario al que nos unimos
    dbStore['SKI222'] = {
      'meta': {'name': 'Baqueira Crew', 'creatorId': 'other_creator', 'createdAtMs': 1700000000000},
      'members': {
        'other_creator': {
          'name': 'Laura',
          'colorHex': '#EC4899',
          'lat': portAine.lat,
          'lon': portAine.lon,
          'altitudeM': 2100.0,
          'resortId': 'port-aine',
          'resortName': 'Port Ainé',
          'pisteOrLift': 'Pista Bellavista',
          'updatedAtMs': now.millisecondsSinceEpoch - 60000,
          'joinedAtMs': 1700000000000,
        },
      },
    };
    final j2 = await svc.joinGroup(rawCode: 'ski222', memberName: 'Álex');
    expect(j2.ok, isTrue);
    expect(svc.groups.length, 2);
    expect(svc.activeGroup?.code, 'SKI222');

    // Sin conexión: refreshActiveGroupOnce activa isOfflineFallback pero conserva la última ubicación de Laura
    simulateOffline = true;
    final refreshedOffline = await svc.refreshActiveGroupOnce();
    expect(refreshedOffline, isFalse);
    expect(svc.isOfflineFallback, isTrue);
    expect(svc.membersForResort(portAine).length, 1);
    expect(svc.membersForResort(portAine).first.name, 'Laura');

    // No podemos borrar el grupo de Laura (no somos creadores), pero sí salir
    simulateOffline = false;
    final forbiddenDel = await svc.deleteGroup('SKI222');
    expect(forbiddenDel.ok, isFalse);
    final leftRes = await svc.leaveGroup('SKI222');
    expect(leftRes.ok, isTrue);
    expect(svc.groups.length, 1);
    expect(svc.activeGroup?.code, code1);

    // SSE: patch de miembro actualiza ubicación; put con data=null detecta borrado remoto
    final ssePatched = FriendGroupService.applySseEvent(
      current: svc.activeGroup!,
      eventType: 'patch',
      payload: {
        'path': '/members/u_friend',
        'data': liveFriend.toJson(),
      },
    );
    expect(ssePatched.deleted, isFalse);
    expect(ssePatched.group?.members['u_friend']?.pisteOrLift, 'Pista Bellavista');

    final sseDeleted = FriendGroupService.applySseEvent(
      current: svc.activeGroup!,
      eventType: 'put',
      payload: {'path': '/', 'data': null},
    );
    expect(sseDeleted.deleted, isTrue);

    // Como creadores del grupo 1 sí podemos borrarlo para todos
    final del1 = await svc.deleteGroup(code1);
    expect(del1.ok, isTrue);
    expect(dbStore.containsKey(code1), isFalse);
    expect(svc.groups, isEmpty);

    // 4. Modo simulación local (Ajustes -> Probar ubicación): no toca Firebase y restaura al detenerse
    await svc.startSimulation(portAine);
    expect(svc.isSimulating, isTrue);
    expect(svc.trackingMode, FriendTrackingMode.activeInResort);
    expect(svc.activeGroup?.code, 'DEMO01');
    expect(svc.membersForResort(portAine, includeSelf: false).length, 3);
    expect(svc.simulatedUserPosition, isNotNull);
    svc.stepSimulationMovement();
    svc.setSimulationOffline(true);
    expect(svc.isOfflineFallback, isTrue);
    await svc.stopSimulation();
    expect(svc.isSimulating, isFalse);
    expect(svc.groups, isEmpty);
  });

  test('Resort.normalizeConsistency and OSM geo-clipping keep cards, breakdown, history, and 3D map aligned', () async {
    final fuentes = parsedResorts.firstWhere((r) => r.id == 'fuentes-de-invierno');
    final fuentesOsm = await OsmMapService.loadForResort(fuentes);
    expect(fuentesOsm.lifts.length, 5); // Sin remontes colados de San Isidro (mantiene Llomba)
    expect(fuentesOsm.pistes.any((p) => p.name.contains("Llana'l Fitu")), isTrue);

    final masella = parsedResorts.firstWhere((r) => r.id == 'masella');
    final masellaOsm = await OsmMapService.loadForResort(masella);
    expect(masellaOsm.lifts.length, 19); // Conserva La Tosa y excluye los 5 de La Molina
    expect(masellaOsm.lifts.any((l) => l.name.contains('Jumbo Tosa')), isTrue);
    expect(masellaOsm.lifts.any((l) => l.name.contains('Cadí-Moixeró')), isFalse);

    final nuria = parsedResorts.firstWhere((r) => r.id == 'vall-de-nuria');
    final nuriaOsm = await OsmMapService.loadForResort(nuria);
    expect(nuriaOsm.lifts.length, 5); // Sin duplicados sin nombre

    final larra = parsedResorts.firstWhere((r) => r.id == 'larra-belagua');
    final larraOsm = await OsmMapService.loadForResort(larra);
    expect(larraOsm.lifts, isEmpty); // Estación nórdica sin remontes ajenos

    // normalizeConsistency reconcilia desglose, límites e histórico de hoy
    final raw = await rootBundle.loadString('assets/data/resorts.json');
    final copyList = (jsonDecode(raw) as List<dynamic>)
        .map((e) => Resort.fromJson(e as Map<String, dynamic>))
        .toList();
    final testResort = copyList.firstWhere((r) => r.id == 'port-aine');
    testResort.pistesTotal = 25;
    testResort.pistesOpen = 12;
    testResort.snowDepthMax = 90;
    testResort.snowDepthMin = 120; // inconsistente > max
    testResort.pistesBreakdown = PistesBreakdown(
      green: [4, 5],
      blue: [6, 10],
      red: [6, 8],
      black: [2, 2],
    ); // suma 18 abiertas != 12
    testResort.normalizeConsistency();
    expect(testResort.snowDepthMin, 90);
    final pb = testResort.pistesBreakdown;
    expect(pb.green[0] + pb.blue[0] + pb.red[0] + pb.black[0], 12);
    expect(pb.green[1] + pb.blue[1] + pb.red[1] + pb.black[1], 25);
    expect(testResort.history30d.last.pistesOpen, 12);
    expect(testResort.history30d.last.snowDepthCm, 90);

    // Estación cerrada -> 0 abiertas en tarjetas, desglose, remontes y km
    testResort.status = 'Cerrada';
    testResort.liftsOpen = 5;
    testResort.kmOpen = 12.0;
    testResort.normalizeConsistency();
    expect(testResort.pistesOpen, 0);
    expect(testResort.liftsOpen, 0);
    expect(testResort.kmOpen, 0.0);
    expect(
      testResort.pistesBreakdown.green[0] +
          testResort.pistesBreakdown.blue[0] +
          testResort.pistesBreakdown.red[0] +
          testResort.pistesBreakdown.black[0],
      0,
    );

    // Persistencia de caché conserva hasRealBreakdown, hasRealSnowDepthMin y último cálculo real de km
    testResort.status = 'Abierta';
    testResort.pistesOpen = 24;
    testResort.pistesTotal = 27;
    testResort.hasRealBreakdown = true;
    testResort.hasRealSnowDepthMin = true;
    testResort.kmOpen = 26.4;
    testResort.kmOpenAvailable = true;
    testResort.kmOpenEstimated = true;
    testResort.kmOpenFromLivePistes = true;
    testResort.kmOpenCalcPistesOpen = 24;
    testResort.snowDepthMin = 45;
    testResort.snowDepthMax = 110;
    final snap = testResort.toCachedSnapshot();
    final freshCopy = copyList.firstWhere((r) => r.id == 'ordino-arcalis');
    freshCopy.hasRealBreakdown = false;
    freshCopy.hasRealSnowDepthMin = false;
    freshCopy.kmOpenFromLivePistes = false;
    freshCopy.kmOpenCalcPistesOpen = -1;
    freshCopy.applyCachedSnapshot(snap);
    expect(freshCopy.hasRealBreakdown, isTrue);
    expect(freshCopy.hasRealSnowDepthMin, isTrue);
    expect(freshCopy.kmOpen, 26.4);
    expect(freshCopy.kmOpenFromLivePistes, isTrue);
    expect(freshCopy.kmOpenCalcPistesOpen, 24);
    expect(freshCopy.snowDepthMin, 45);
  });

  test('3D resort map bounds and distance-adaptive ETA / overnight sleep scheduler work accurately', () async {
    final bounds = await OsmMapService.computeAllResortBounds(parsedResorts);
    expect(bounds.length, parsedResorts.length);

    final portAine = parsedResorts.firstWhere((r) => r.id == 'port-aine');
    final paBounds = bounds['port-aine']!;
    // El centro de Port Ainé cae dentro del perímetro del mapa 3D (0 km al borde)
    expect(paBounds.contains(portAine.lat, portAine.lon), isTrue);
    expect(paBounds.distanceToPerimeterKm(portAine.lat, portAine.lon), 0.0);
    // Sort (pueblo a ~10 km en el valle) queda FUERA del mapa 3D (no gasta GPS en el apartamento)
    expect(paBounds.contains(42.4119, 1.1306), isFalse);
    expect(paBounds.distanceToPerimeterKm(42.4119, 1.1306), greaterThan(3.0));

    // Comprobación adaptativa por distancia (día: 11:00)
    final daytime = DateTime(2026, 12, 26, 11, 0);
    final at100m = FriendGroupService.computeAdaptiveCheckInterval(
      distanceToMapKm: 0.1,
      now: daytime,
    );
    expect(at100m, const Duration(seconds: 45));

    final at300km = FriendGroupService.computeAdaptiveCheckInterval(
      distanceToMapKm: 300.0,
      now: daytime,
    );
    expect(at300km.inMinutes, greaterThanOrEqualTo(90));
    expect(at300km.inMinutes, lessThanOrEqualTo(120));

    // Noche en apartamento junto a pistas (22:30, a 1 km) -> duerme hasta las 07:30 del día siguiente (9 h)
    final night = DateTime(2026, 12, 26, 22, 30);
    final overnightSleep = FriendGroupService.computeAdaptiveCheckInterval(
      distanceToMapKm: 1.0,
      now: night,
    );
    expect(overnightSleep, const Duration(hours: 9));

    // Parado en hotel a pie de pistas tras cierre de remontes (18:30) -> reposo 30 min
    final apresSki = DateTime(2026, 12, 26, 18, 30);
    final restDur = FriendGroupService.computeAdaptiveCheckInterval(
      distanceToMapKm: 0.0,
      now: apresSki,
      isStationaryAfterSki: true,
    );
    expect(restDur, const Duration(minutes: 30));

    // Frecuencias adaptativas en pistas: esquiando 3 s, parada breve 30 s, cafetería/juntos 90 s
    expect(
      FriendGroupService.computeUploadIntervalMs(
        movedM: 12.0,
        stillMinutes: 0,
        allFriendsTogether: false,
      ),
      3000,
    );
    expect(
      FriendGroupService.computeUploadIntervalMs(
        movedM: 1.0,
        stillMinutes: 1,
        allFriendsTogether: false,
      ),
      30000,
    );
    expect(
      FriendGroupService.computeUploadIntervalMs(
        movedM: 2.0,
        stillMinutes: 5,
        allFriendsTogether: false,
      ),
      90000,
    );
    expect(
      FriendGroupService.computeUploadIntervalMs(
        movedM: 4.0,
        stillMinutes: 0,
        allFriendsTogether: true,
      ),
      90000,
    );
    expect(
      FriendGroupService.computeUploadIntervalMs(
        movedM: 25.0,
        stillMinutes: 10,
        allFriendsTogether: true,
      ),
      3000, // Al salir de la cafetería (>= 20 m), vuelve al instante a 3 s
    );

    // Plan offline 3D incluye zooms z10..satMaxZ y z8..demMaxZ (anti-aplanado 2D), anillo y bounds válidos
    final paOsm = await OsmMapService.loadForResort(portAine);
    final plan = OfflineMapCacheService.planTilesForResort(portAine, paOsm);
    expect(plan.satMinZ, 10);
    expect(plan.demMinZ, 8);
    expect(plan.satMaxZ, 15);
    expect(plan.demMaxZ, 14);
    expect(plan.bounds.length, 4);
    expect(plan.bounds[0], lessThan(plan.bounds[2]));
    expect(plan.bounds[1], lessThan(plan.bounds[3]));
    expect(plan.tiles.any((t) => t.layer == 'satellite' && t.z == 10), isTrue);
    expect(plan.tiles.any((t) => t.layer == 'dem' && t.z == 8), isTrue);
    expect(plan.tiles.any((t) => t.layer == 'dem' && t.z == 10), isTrue);
    expect(plan.tiles.any((t) => t.layer == 'opensnow'), isFalse); // No desperdicia opensnow con pistas OSM
  });

  testWidgets('HomeScreen, DetailScreen, ElevationWeatherCard, Settings, SkiMap3D and ShareReportSheet render with zero overflows on 360dp phone',
      (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final controller = AppController();
    controller.resorts = parsedResorts;
    controller.isLoaded = true;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(360, 740),
          textScaler: TextScaler.linear(1.2),
        ),
        child: CotaSnowApp(controller: controller),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Favoritos'), findsWidgets);
    expect(find.text('Todas'), findsOneWidget);
    expect(find.text('Baqueira Beret'), findsOneWidget);
    expect(find.byType(ResortLogo), findsWidgets);
    expect(find.text('ABIERTA'), findsWidgets);
    expect(find.textContaining('°C'), findsNothing);
    expect(find.textContaining('Densidad'), findsNothing);

    await tester.tap(find.text('Todas'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('ANDORRA'), findsOneWidget);
    // Aviso de fecha de nacimiento y selector DD / MM / AAAA
    expect(find.text('Configura tu fecha de nacimiento'), findsOneWidget);
    await tester.tap(find.text('Elegir'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('DD / MM / AAAA'), findsOneWidget);
    await tester.tap(find.text('Guardar'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.userBirthDate, isNotNull);
    expect(find.text('Configura tu fecha de nacimiento'), findsNothing);
    expect(tester.takeException(), isNull);

    final baqueira = controller.resortById('baqueira-beret')!;
    baqueira.isSnowingNow = true;
    baqueira.currentSnowRateCmH = 2.4;
    baqueira.elevationWeather = {
      'base': ElevationBandWeather(
        band: 'base',
        label: 'Base',
        elevationM: baqueira.elevationMin,
        tempC: 0,
        feelsLikeC: -4,
        windKmh: 16,
        windGustsKmh: 28,
        cloudCoverPct: 55,
        visibilityKm: 9.5,
        uvIndex: 3.4,
        snowlineM: 1450,
        freezingLevelM: 1700,
        weatherCode: 2,
        isLive: true,
        hourly: List.generate(
          12,
          (i) => HourlyElevationPoint(
            timeIso: '2026-12-21T${(10 + i).toString().padLeft(2, '0')}:00',
            hour: (10 + i) % 24,
            tempC: 0 - (i ~/ 4),
            feelsLikeC: -4 - (i ~/ 4),
            snowfallCm: i % 3 == 0 ? 0.6 : 0.0,
            windKmh: 16 + i,
            windGustsKmh: 28 + i * 2,
            cloudCoverPct: 55,
            visibilityKm: 9.5,
            uvIndex: i < 6 ? 3.5 : 0.0,
            weatherCode: 2,
            freezingLevelM: 1700,
          ),
        ),
      ),
      'mid': ElevationBandWeather(
        band: 'mid',
        label: 'Media',
        elevationM: baqueira.elevationMid,
        tempC: -4,
        feelsLikeC: -9,
        windKmh: 28,
        windGustsKmh: 50,
        cloudCoverPct: 90,
        visibilityKm: 1.4,
        uvIndex: 2.2,
        snowlineM: 1450,
        freezingLevelM: 1700,
        weatherCode: 45,
        isLive: true,
        hourly: List.generate(
          12,
          (i) => HourlyElevationPoint(
            timeIso: '2026-12-21T${(10 + i).toString().padLeft(2, '0')}:00',
            hour: (10 + i) % 24,
            tempC: -4 - (i ~/ 4),
            feelsLikeC: -9 - (i ~/ 4),
            snowfallCm: 1.2,
            windKmh: 28,
            windGustsKmh: 50,
            cloudCoverPct: 90,
            visibilityKm: 1.4,
            uvIndex: i < 5 ? 2.2 : 0.0,
            weatherCode: 45,
            freezingLevelM: 1700,
          ),
        ),
      ),
      'summit': ElevationBandWeather(
        band: 'summit',
        label: 'Cima',
        elevationM: baqueira.elevationMax,
        tempC: -8,
        feelsLikeC: -17,
        windKmh: 52,
        windGustsKmh: 78,
        cloudCoverPct: 95,
        visibilityKm: 0.6,
        uvIndex: 6.2,
        snowlineM: 1450,
        freezingLevelM: 1700,
        weatherCode: 75,
        isLive: true,
        hourly: List.generate(
          12,
          (i) => HourlyElevationPoint(
            timeIso: '2026-12-21T${(10 + i).toString().padLeft(2, '0')}:00',
            hour: (10 + i) % 24,
            tempC: -8,
            feelsLikeC: -17,
            snowfallCm: 2.5,
            windKmh: 52,
            windGustsKmh: 78,
            cloudCoverPct: 95,
            visibilityKm: 0.6,
            uvIndex: i < 5 ? 6.2 : 0.0,
            weatherCode: 75,
            freezingLevelM: 1700,
          ),
        ),
      ),
    };

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(CotaPalette.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.2)),
          child: child!,
        ),
        home: ResortDetailScreen(
          controller: controller,
          resortId: baqueira.id,
          onRequestFavoriteToggle: (_) async {},
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(ElevationWeatherCard), findsOneWidget);
    expect(find.text('Base'), findsOneWidget);
    expect(find.text('Media'), findsOneWidget);
    expect(find.text('Cima'), findsOneWidget);
    expect(find.text('ESPESOR NIEVE'), findsOneWidget);
    expect(find.text('PREVISIÓN 7 DÍAS'), findsWidgets);
    expect(find.text('Ver en webcam'), findsOneWidget);

    expect(find.text('TIEMPO HOY'), findsOneWidget);
    expect(find.textContaining('FORFAIT'), findsOneWidget);
    await tester.ensureVisible(find.text('Verdes'));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(find.text('Verdes'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.takeException(), isNull);

    // Switch elevation bands and tap an hourly forecast slot on 360dp @ 1.2x scale
    await tester.ensureVisible(find.text('Cima'));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(find.text('Cima'));
    await tester.pump(const Duration(milliseconds: 180));
    expect(find.textContaining('Riesgo cierre remontes'), findsOneWidget);
    expect(find.text('PREVISIÓN POR HORAS'), findsOneWidget);
    expect(find.textContaining('ISO'), findsNothing);
    expect(find.text('Muy baja'), findsWidgets);
    await tester.ensureVisible(find.text('Ahora'));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(find.text('Ahora'));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.textContaining('Rachas de 78 km/h'), findsOneWidget);
    await tester.ensureVisible(find.text('Base'));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(find.text('Base'));
    await tester.pump(const Duration(milliseconds: 180));
    expect(tester.takeException(), isNull);

    // Scroll down through entire detail screen
    for (int i = 0; i < 6; i++) {
      await tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, -420));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);

    // SettingsScreen
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(CotaPalette.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.2)),
          child: child!,
        ),
        home: SettingsScreen(controller: controller),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    for (int i = 0; i < 4; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -400));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);

    // SkiMap3D & HistoryChart
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(CotaPalette.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                SkiMap3D(resort: baqueira),
                HistoryChart(resort: baqueira),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('3D'), findsOneWidget);
    expect(find.text('Capas'), findsOneWidget);
    expect(find.byIcon(Icons.my_location_rounded), findsNothing);
    expect(find.byIcon(Icons.add_rounded), findsNothing);
    expect(find.byIcon(Icons.remove_rounded), findsNothing);
    expect(find.byIcon(Icons.rotate_right_rounded), findsNothing);
    expect(find.byIcon(Icons.center_focus_strong_rounded), findsNothing);
    expect(find.byIcon(Icons.fullscreen_rounded), findsOneWidget);
    expect(find.text('RELIEVE'), findsNothing);
    expect(find.text('Pistas ${baqueira.pistesOpen}/${baqueira.pistesTotal}'), findsOneWidget);
    expect(find.text('Remontes ${baqueira.liftsOpen}/${baqueira.liftsTotal}'), findsOneWidget);

    // Abrir hoja "Capas" y comprobar filtros unificados + botón maestro "Ocultar/Mostrar todos" servicios
    await tester.tap(find.text('Capas'));
    await tester.pumpAndSettle();
    expect(find.text('Capas y filtros del mapa'), findsOneWidget);
    expect(find.text('Todas (${baqueira.pistesTotal})'), findsOneWidget);
    expect(find.text('Abiertas (${baqueira.pistesOpen})'), findsOneWidget);
    expect(find.text('Cerradas (${baqueira.pistesTotal - baqueira.pistesOpen})'), findsOneWidget);
    expect(find.textContaining('Baños'), findsOneWidget);
    expect(find.textContaining('Cafeterías'), findsOneWidget);
    expect(find.textContaining('Alquiler'), findsOneWidget);
    expect(find.textContaining('offline'), findsOneWidget);
    expect(find.text('Servicios (6/6)'), findsOneWidget);
    await tester.ensureVisible(find.text('Ocultar todos'));
    await tester.pump();
    await tester.tap(find.text('Ocultar todos'));
    await tester.pump();
    expect(find.text('Servicios (0/6)'), findsOneWidget);
    expect(find.text('Mostrar todos'), findsOneWidget);
    await tester.ensureVisible(find.text('Mostrar todos'));
    await tester.pump();
    await tester.tap(find.text('Mostrar todos'));
    await tester.pump();
    expect(find.text('Servicios (6/6)'), findsOneWidget);
    Navigator.of(tester.element(find.text('Capas y filtros del mapa'))).pop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // ShareReportSheet (Postal 4:5 and Story 9:16)
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(CotaPalette.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.2)),
          child: child!,
        ),
        home: Scaffold(
          body: ShareReportSheet(resort: baqueira),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Compartir parte'), findsOneWidget);
    expect(find.text('Compartir imagen'), findsOneWidget);
    await tester.tap(find.text('Story 9:16'));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('COTA SNOW TRACKER'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // FriendGroupsScreen (360dp @ 1.2x text scale)
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(CotaPalette.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.2)),
          child: child!,
        ),
        home: FriendGroupsScreen(controller: controller),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Grupos de amigos'), findsOneWidget);
    expect(find.text('Crear grupo'), findsOneWidget);
    expect(find.text('Unirse con código'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // HomeScreen con grupo activo muestra FAB flotante abajo a la derecha (normal y en pistas animado)
    controller.friendGroupService.groups = [
      FriendGroup(
        code: 'PA1234',
        name: 'Equipo Port Ainé',
        creatorId: 'me',
        createdAtMs: 1700000000000,
        members: {
          'me': const FriendMemberLocation(
            memberId: 'me',
            name: 'Álex',
            colorHex: '#06B6D4',
            joinedAtMs: 1700000000000,
          ),
        },
      ),
    ];
    controller.friendGroupService.activeGroupCode = 'PA1234';
    controller.friendGroupService.nearestResortId = 'port-aine';
    controller.friendGroupService.nearestResortName = 'Port Ainé';
    controller.friendGroupService.nearestResortDistKm = 24.0;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(360, 740),
          textScaler: TextScaler.linear(1.2),
        ),
        child: CotaSnowApp(controller: controller),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Mapa 3D'), findsOneWidget);
    expect(find.text('Port Ainé · 24 km'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Al estar dentro de una estación, cambia al modo verde animado EN PISTAS
    controller.friendGroupService.trackingMode = FriendTrackingMode.activeInResort;
    controller.friendGroupService.currentResortId = 'port-aine';
    controller.friendGroupService.currentResortName = 'Port Ainé';
    await tester.pumpWidget(
      MediaQuery(
        key: const ValueKey('home-in-resort'),
        data: const MediaQueryData(
          size: Size(360, 740),
          textScaler: TextScaler.linear(1.2),
        ),
        child: CotaSnowApp(controller: controller),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('EN PISTAS · Port Ainé'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('iPhone easy updates: AltStore/SideStore source JSON, deep-links and iOS update sheet render cleanly',
      (WidgetTester tester) async {
    const repo = 'Aisasii12/cota-snow-tracker';
    const ipaUrl =
        'https://github.com/Aisasii12/cota-snow-tracker/releases/download/v1.4.14/cota-ios-v1.4.14.ipa';

    final srcUrl = UpdateService.altStoreSourceUrl(repo);
    expect(
      srcUrl,
      'https://raw.githubusercontent.com/Aisasii12/cota-snow-tracker/main/docs/altstore-source.json',
    );
    expect(
      UpdateService.sideStoreSourceUri(repo).toString(),
      startsWith('sidestore://source?url=https%3A%2F%2Fraw.githubusercontent.com'),
    );
    expect(
      UpdateService.altStoreSourceUri(repo).toString(),
      startsWith('altstore://source?url=https%3A%2F%2Fraw.githubusercontent.com'),
    );
    expect(
      UpdateService.sideStoreInstallUri(ipaUrl).toString(),
      startsWith('sidestore://install?url=https%3A%2F%2Fgithub.com'),
    );
    expect(
      UpdateService.altStoreInstallUri(ipaUrl).toString(),
      startsWith('altstore://install?url=https%3A%2F%2Fgithub.com'),
    );
    expect(
      UpdateService.trollStoreInstallUri(ipaUrl).toString(),
      startsWith('apple-magnifier://install?url=https%3A%2F%2Fgithub.com'),
    );

    // Valida el esquema de docs/altstore-source.json para SideStore / AltStore
    final sourceFile = File('docs/altstore-source.json');
    expect(sourceFile.existsSync(), isTrue);
    final sourceJson = jsonDecode(sourceFile.readAsStringSync()) as Map<String, dynamic>;
    expect(sourceJson['identifier'], 'com.cota.snow.source');
    expect(sourceJson['sourceURL'], srcUrl);
    final apps = sourceJson['apps'] as List<dynamic>;
    expect(apps, isNotEmpty);
    final app = apps.first as Map<String, dynamic>;
    expect(app['bundleIdentifier'], 'com.cota.snow.cotaSnow');
    final versions = app['versions'] as List<dynamic>;
    expect(versions, isNotEmpty);
    final latest = versions.first as Map<String, dynamic>;
    expect((latest['downloadURL'] as String).endsWith('.ipa'), isTrue);
    expect((latest['size'] as num).toInt(), greaterThan(1000000));
    final perms = app['appPermissions'] as Map<String, dynamic>;
    expect((perms['privacy'] as Map<String, dynamic>).containsKey('NSLocationWhenInUseUsageDescription'), isTrue);

    // Renderiza la hoja de actualización rápida para iPhone sin errores de layout/pintado
    final controller = AppController();
    controller.currentVersion = '1.4.13';
    controller.detectedIosInstaller = IosInstallerApp.sideStore;
    controller.updateResult = UpdateCheckResult(
      status: UpdateStatus.updateAvailable,
      currentVersion: '1.4.13',
      message: 'Nueva versión v1.4.14 disponible',
      release: ReleaseInfo(
        version: '1.4.14',
        tagName: 'v1.4.14',
        releaseNotes: 'Actualizaciones fáciles en iPhone.',
        htmlUrl: 'https://github.com/$repo/releases/tag/v1.4.14',
        ipaBrowserUrl: ipaUrl,
        ipaFileName: 'cota-ios-v1.4.14.ipa',
        ipaSizeMb: 8.9,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(CotaPalette.dark),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showIosUpdateSheet(context, controller),
                child: const Text('Abrir hoja iOS'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Abrir hoja iOS'));
    await tester.pumpAndSettle();
    expect(find.text('Actualizar COTA en iPhone'), findsOneWidget);
    expect(find.text('Actualizar en SideStore'), findsOneWidget);
    expect(find.text('Actualizar en AltStore'), findsOneWidget);
    expect(find.text('Descargar .ipa y compartir'), findsOneWidget);
    expect(find.text('+ SideStore'), findsOneWidget);
    expect(find.text('+ AltStore'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('v1.4.17 regressions: false valley fog filter, WebGL POI terrain reveal, and iOS background tracking', () async {
    final sierra = parsedResorts.firstWhere((r) => r.id == 'sierra-nevada');

    // 1. Falsa niebla por inversión de valle (cielo despejado / aire seco / sin nubes bajas) -> NO mostrar niebla
    final clearFalseFog = WeatherService.sanitizeMountainFog(
      weatherCode: 0,
      visibilityKm: 0.7,
      cloudCoverPct: 9,
      snowfallCm: 0.0,
      relativeHumidityPct: 80,
      cloudCoverLowPct: 0,
    );
    expect(clearFalseFog.code, 0);
    expect(clearFalseFog.visibilityKm, greaterThanOrEqualTo(10.0));

    final dryHighCloudFalseFog = WeatherService.sanitizeMountainFog(
      weatherCode: 45,
      visibilityKm: 1.3,
      cloudCoverPct: 100,
      snowfallCm: 0.0,
      relativeHumidityPct: 50,
      cloudCoverLowPct: 0,
    );
    expect(dryHighCloudFalseFog.code, 3);
    expect(dryHighCloudFalseFog.visibilityKm, greaterThanOrEqualTo(10.0));

    // Niebla real de montaña (HR >= 95%, nubes bajas 100%, visibilidad 0.5 km) -> SÍ mostrar niebla
    final realFog = WeatherService.sanitizeMountainFog(
      weatherCode: 45,
      visibilityKm: 0.5,
      cloudCoverPct: 100,
      snowfallCm: 0.0,
      relativeHumidityPct: 98,
      cloudCoverLowPct: 100,
    );
    expect(realFog.code, 45);
    expect(realFog.visibilityKm, 0.5);

    // En parseElevationWeatherPayload no debe aparecer aviso de niebla en días despejados con baja visibilidad de valle
    final times = List.generate(
      24,
      (i) => '2026-12-30T${i.toString().padLeft(2, '0')}:00',
    );
    final clearPayload = {
      'current': {
        'time': '2026-12-30T11:00',
        'temperature_2m': 2.0,
        'apparent_temperature': -1.0,
        'wind_speed_10m': 12.0,
        'wind_gusts_10m': 20.0,
        'cloud_cover': 15,
        'cloud_cover_low': 0,
        'relative_humidity_2m': 52,
        'weather_code': 1,
        'snowfall': 0.0,
      },
      'hourly': {
        'time': times,
        'temperature_2m': List.filled(24, 2.0),
        'apparent_temperature': List.filled(24, -1.0),
        'snowfall': List.filled(24, 0.0),
        'wind_speed_10m': List.filled(24, 12.0),
        'wind_gusts_10m': List.filled(24, 20.0),
        'cloud_cover': List.filled(24, 15),
        'cloud_cover_low': List.filled(24, 0),
        'relative_humidity_2m': List.filled(24, 52),
        'visibility': List.filled(24, 700.0), // artefacto típico de valle en Open-Meteo
        'uv_index': List.filled(24, 4.0),
        'weather_code': List.filled(24, 45), // código falso de niebla de valle
        'freezing_level_height': List.filled(24, 2400.0),
      },
    };
    final parsedClear = WeatherService.parseElevationWeatherPayload(clearPayload, sierra);
    final midClear = parsedClear['mid']!;
    expect(midClear.hasFogWarning, isFalse);
    expect(midClear.hourly.every((pt) => pt.weatherCode != 45 && pt.weatherCode != 48), isTrue);
    expect(midClear.hourly.every((pt) => pt.visibilityKm >= 10.0), isTrue);
    expect(
      ElevationWeatherCard.hourlyConditionTitle(midClear.hourly.first),
      isNot(contains('Niebla')),
    );

    // 2. Mapa 3D: POIs renderizados en WebGL sobre el relieve + espera al DEM sin saltos
    final mapHtml = await rootBundle.loadString('assets/map3d/map3d.html');
    expect(mapHtml, contains('pois-layer'));
    expect(mapHtml, contains('registerPoiSprites'));
    expect(mapHtml, contains('revealMapReady'));
    expect(mapHtml, contains('terrain-pending'));
    expect(mapHtml, isNot(contains('rebuildPoiMarkers')));

    // 3. iOS AppDelegate: tracking real-time dentro de estación sin abrir la app
    final swiftSrc = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    expect(swiftSrc, contains('didDetermineState'));
    expect(swiftSrc, contains('requestState(for:'));
    expect(swiftSrc, contains('kCLDistanceFilterNone'));
    expect(swiftSrc, contains('startApproachZoneWatch'));
    expect(swiftSrc, contains('didEnterBackgroundNotification'));
    expect(swiftSrc, contains('startMonitoringVisits'));
    expect(swiftSrc, contains('keepMotionWake'));
    expect(swiftSrc, isNot(contains('!= null')));
  });
}
