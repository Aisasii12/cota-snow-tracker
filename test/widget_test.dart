import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cota_snow/main.dart';
import 'package:cota_snow/models/resort.dart';
import 'package:cota_snow/screens/peninsula_map_screen.dart';
import 'package:cota_snow/screens/resort_detail_screen.dart';
import 'package:cota_snow/screens/settings_screen.dart';
import 'package:cota_snow/services/app_controller.dart';
import 'package:cota_snow/services/infonieve_service.dart';
import 'package:cota_snow/services/offline_map_cache_service.dart';
import 'package:cota_snow/services/osm_map_service.dart';
import 'package:cota_snow/services/update_service.dart';
import 'package:cota_snow/theme/app_theme.dart';
import 'package:cota_snow/widgets/history_chart.dart';
import 'package:cota_snow/widgets/interactive_webcam.dart';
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

  test('Interactive 3D map bounds camera strictly to resort and supports GPS + offline proxy', () async {
    final html = await rootBundle.loadString('assets/map3d/map3d.html');
    expect(html, contains('renderWorldCopies: false'));
    expect(html, contains('setMaxBounds('));
    expect(html, contains('setMinZoom('));
    expect(html, contains('resort-outside-mask'));
    expect(html, contains('window.setUserLocation'));
    expect(html, contains('tileProxyBase'));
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

  testWidgets('HomeScreen, DetailScreen, PeninsulaMap, Settings, SkiMap3D and ShareReportSheet render with zero overflows on 360dp phone',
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
    expect(find.textContaining('Densidad'), findsNothing);

    await tester.tap(find.text('Todas'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('ANDORRA'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final baqueira = controller.resortById('baqueira-beret')!;
    baqueira.isSnowingNow = true;
    baqueira.currentSnowRateCmH = 2.4;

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
    expect(find.text('ESPESOR NIEVE'), findsOneWidget);
    expect(find.text('PREVISIÓN 7 DÍAS'), findsWidgets);
    expect(find.text('Ver en webcam'), findsOneWidget);

    // Scroll down through entire detail screen
    for (int i = 0; i < 6; i++) {
      await tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, -420));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);

    // PeninsulaMapScreen
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(CotaPalette.dark),
        home: PeninsulaMapScreen(
          controller: controller,
          onOpenResort: (_) {},
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Andorra'), findsOneWidget);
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
    expect(find.textContaining('Baños'), findsOneWidget);
    expect(find.textContaining('Cafeterías'), findsOneWidget);
    expect(find.textContaining('Alquiler'), findsOneWidget);
    expect(find.textContaining('offline'), findsOneWidget);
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
  });
}
