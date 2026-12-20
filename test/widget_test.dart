import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cota_snow/main.dart';
import 'package:cota_snow/models/resort.dart';
import 'package:cota_snow/services/app_controller.dart';
import 'package:cota_snow/services/update_service.dart';
import 'package:cota_snow/theme/app_theme.dart';
import 'package:cota_snow/widgets/history_chart.dart';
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
    expect(UpdateService.isNewerVersion('v1.0.1', '1.0.0'), isTrue);
    expect(UpdateService.isNewerVersion('v1.1.0', '1.0.9'), isTrue);
    expect(UpdateService.isNewerVersion('v2.0.0', '1.9.9'), isTrue);
    expect(UpdateService.isNewerVersion('v1.0.0', '1.0.0'), isFalse);
    expect(UpdateService.isNewerVersion('v0.9.9', '1.0.0'), isFalse);
  });

  test('Bundled resorts.json parses all 44 resorts with 3D maps, roads & 30d history', () {
    expect(parsedResorts.length, 44);
    expect(parsedResorts.where((r) => r.country == 'Andorra').length, 3);
    expect(parsedResorts.where((r) => r.country == 'España').length, 41);

    for (final r in parsedResorts) {
      expect(r.roads.isNotEmpty, isTrue);
      expect(r.map3d.pistes.isNotEmpty, isTrue);
      expect(r.map3d.pois.any((p) => p.type == 'wc'), isTrue);
      expect(r.map3d.pois.any((p) => p.type == 'cafe'), isTrue);
      expect(r.map3d.pois.any((p) => p.type == 'rental'), isTrue);
      expect(r.history30d.length, 30);
      expect(r.forecast.length, 7);
      expect(r.webcams.length, greaterThanOrEqualTo(3));
    }
  });

  testWidgets('App renders Favorites default tab, 2 bottom buttons, and switches to Todas',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final controller = AppController();
    controller.resorts = parsedResorts;
    controller.isLoaded = true;

    await tester.pumpWidget(CotaSnowApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Favoritos'), findsWidgets);
    expect(find.text('Todas'), findsOneWidget);
    expect(find.text('Baqueira Beret'), findsOneWidget);

    await tester.tap(find.text('Todas'));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('ANDORRA'), findsOneWidget);
    expect(find.text('Ordino Arcalís'), findsOneWidget);

    // Verify SkiMap3D & HistoryChart render cleanly in Light theme (Modo Nieve)
    final baqueira = controller.resortById('baqueira-beret')!;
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
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.textContaining('Baños'), findsOneWidget);
    expect(find.textContaining('Cafeterías'), findsOneWidget);
    expect(find.textContaining('Alquiler'), findsOneWidget);
  });
}
