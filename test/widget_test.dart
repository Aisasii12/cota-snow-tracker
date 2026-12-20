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
import 'package:cota_snow/services/update_service.dart';
import 'package:cota_snow/theme/app_theme.dart';
import 'package:cota_snow/widgets/history_chart.dart';
import 'package:cota_snow/widgets/resort_logo.dart';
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
    expect(UpdateService.isNewerVersion('v1.1.0', '1.0.1'), isTrue);
    expect(UpdateService.isNewerVersion('v2.0.0', '1.9.9'), isTrue);
    expect(UpdateService.isNewerVersion('v1.1.0', '1.1.0'), isFalse);
    expect(UpdateService.isNewerVersion('v0.9.9', '1.0.0'), isFalse);
  });

  test('InfonieveService decodes Spanish & Catalan HTML entities cleanly', () {
    expect(InfonieveService.decodeHtml('Baqueira - N&uacute;cleo 1800'), 'Baqueira - Núcleo 1800');
    expect(InfonieveService.decodeHtml('Beret - Cl&ograve;t der Os'), 'Beret - Clòt der Os');
    expect(InfonieveService.decodeHtml('Espa&ntilde;a &amp; Andorra'), 'España & Andorra');
  });

  test('Bundled resorts.json parses all 44 resorts with logos, slugs, 3D maps & roads', () {
    expect(parsedResorts.length, 44);
    expect(parsedResorts.where((r) => r.country == 'Andorra').length, 3);
    expect(parsedResorts.where((r) => r.country == 'España').length, 41);

    for (final r in parsedResorts) {
      expect(r.monogram.isNotEmpty, isTrue);
      expect(r.infonieveSlug.isNotEmpty, isTrue);
      expect(r.roads.isNotEmpty, isTrue);
      expect(r.map3d.pistes.isNotEmpty, isTrue);
      expect(r.map3d.pois.any((p) => p.type == 'wc'), isTrue);
      expect(r.map3d.pois.any((p) => p.type == 'cafe'), isTrue);
      expect(r.map3d.pois.any((p) => p.type == 'rental'), isTrue);
      expect(r.history30d.length, 30);
      expect(r.forecast.length, 7);
    }
  });

  testWidgets('HomeScreen, DetailScreen, PeninsulaMap and Settings render with zero overflows on 360dp phone',
      (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final controller = AppController();
    controller.resorts = parsedResorts;
    controller.isLoaded = true;

    // 1. HomeScreen (Favorites & Todas) at 1.2x text scale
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
    // Snow density option must be completely removed
    expect(find.textContaining('Densidad'), findsNothing);
    expect(find.textContaining('kg/m³'), findsNothing);

    await tester.tap(find.text('Todas'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('ANDORRA'), findsOneWidget);
    expect(find.text('Ordino Arcalís'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 2. ResortDetailScreen on narrow 360dp screen (scroll entire list to catch any overflow)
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
    expect(find.textContaining('DENSIDAD'), findsNothing);
    expect(find.text('ESPESOR NIEVE'), findsOneWidget);
    expect(find.text('PREVISIÓN 7 DÍAS'), findsOneWidget);

    // Scroll down through entire detail screen
    for (int i = 0; i < 6; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -420));
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(tester.takeException(), isNull);

    // 3. PeninsulaMapScreen on narrow 360dp screen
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
    expect(find.text('Pirineos y Andorra'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 4. SettingsScreen on narrow 360dp screen (scroll entire list)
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

    // 5. SkiMap3D & HistoryChart in Light theme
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
    expect(tester.takeException(), isNull);
  });
}
