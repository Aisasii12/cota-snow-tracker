import 'package:material_ui/material_ui.dart';
import 'screens/home_screen.dart';
import 'services/app_controller.dart';
import 'theme/app_theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = AppController();
  runApp(CotaSnowApp(controller: controller));
  await controller.init();
}

class CotaSnowApp extends StatelessWidget {
  final AppController controller;

  const CotaSnowApp({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return MaterialApp(
          title: 'COTA',
          debugShowCheckedModeBanner: false,
          themeMode: controller.themeMode,
          theme: AppTheme.build(CotaPalette.light),
          darkTheme: AppTheme.build(CotaPalette.dark),
          home: HomeScreen(controller: controller),
        );
      },
    );
  }
}
