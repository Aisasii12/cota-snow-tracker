import 'dart:convert';
import 'dart:io' show Platform;
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import '../config/app_config.dart';
import 'native_bridge.dart';

enum UpdateStatus {
  idle,
  checking,
  upToDate,
  updateAvailable,
  authRequired,
  noReleases,
  error,
}

enum IosInstallerApp {
  sideStore,
  altStore,
  trollStore,
}

extension IosInstallerAppLabel on IosInstallerApp {
  String get displayName {
    switch (this) {
      case IosInstallerApp.sideStore:
        return 'SideStore';
      case IosInstallerApp.altStore:
        return 'AltStore';
      case IosInstallerApp.trollStore:
        return 'TrollStore';
    }
  }
}

class ReleaseInfo {
  final String version;
  final String tagName;
  final String releaseNotes;
  final String htmlUrl;
  final String? apkApiUrl;
  final String? apkBrowserUrl;
  final String? apkFileName;
  final double? apkSizeMb;
  final String? ipaApiUrl;
  final String? ipaBrowserUrl;
  final String? ipaFileName;
  final double? ipaSizeMb;

  ReleaseInfo({
    required this.version,
    required this.tagName,
    required this.releaseNotes,
    required this.htmlUrl,
    this.apkApiUrl,
    this.apkBrowserUrl,
    this.apkFileName,
    this.apkSizeMb,
    this.ipaApiUrl,
    this.ipaBrowserUrl,
    this.ipaFileName,
    this.ipaSizeMb,
  });

  bool get hasIpa =>
      (ipaBrowserUrl != null && ipaBrowserUrl!.isNotEmpty) ||
      (ipaApiUrl != null && ipaApiUrl!.isNotEmpty);
}

class UpdateCheckResult {
  final UpdateStatus status;
  final String currentVersion;
  final ReleaseInfo? release;
  final String message;

  UpdateCheckResult({
    required this.status,
    required this.currentVersion,
    this.release,
    required this.message,
  });
}

class UpdateService {
  static String cleanRepoSlug(String repoSlug) =>
      repoSlug.trim().isEmpty ? AppConfig.defaultGithubRepo : repoSlug.trim();

  /// URL permanente del feed AltStore / SideStore autoactualizado en cada release por CI.
  static String altStoreSourceUrl(String repoSlug) =>
      'https://raw.githubusercontent.com/${cleanRepoSlug(repoSlug)}/main/docs/altstore-source.json';

  static Uri sideStoreSourceUri(String repoSlug) => Uri.parse(
        'sidestore://source?url=${Uri.encodeQueryComponent(altStoreSourceUrl(repoSlug))}',
      );

  static Uri altStoreSourceUri(String repoSlug) => Uri.parse(
        'altstore://source?url=${Uri.encodeQueryComponent(altStoreSourceUrl(repoSlug))}',
      );

  static Uri sideStoreInstallUri(String ipaUrl) => Uri.parse(
        'sidestore://install?url=${Uri.encodeQueryComponent(ipaUrl)}',
      );

  static Uri altStoreInstallUri(String ipaUrl) => Uri.parse(
        'altstore://install?url=${Uri.encodeQueryComponent(ipaUrl)}',
      );

  static Uri trollStoreInstallUri(String ipaUrl) => Uri.parse(
        'apple-magnifier://install?url=${Uri.encodeQueryComponent(ipaUrl)}',
      );

  static Uri iosInstallUriFor(IosInstallerApp app, String ipaUrl) {
    switch (app) {
      case IosInstallerApp.sideStore:
        return sideStoreInstallUri(ipaUrl);
      case IosInstallerApp.altStore:
        return altStoreInstallUri(ipaUrl);
      case IosInstallerApp.trollStore:
        return trollStoreInstallUri(ipaUrl);
    }
  }

  /// Detecta en iPhone si SideStore, AltStore o TrollStore están instalados
  /// (requiere LSApplicationQueriesSchemes en ios/Runner/Info.plist).
  Future<IosInstallerApp?> detectInstalledIosInstaller() async {
    if (!Platform.isIOS) return null;
    final checks = <(IosInstallerApp, String)>[
      (IosInstallerApp.sideStore, 'sidestore://'),
      (IosInstallerApp.altStore, 'altstore://'),
      (IosInstallerApp.trollStore, 'apple-magnifier://'),
    ];
    for (final (app, scheme) in checks) {
      try {
        if (await canLaunchUrl(Uri.parse(scheme))) {
          return app;
        }
      } catch (_) {}
    }
    return null;
  }

  static String normalizeVersion(String raw) {
    final clean = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
    return clean.split('+').first.split('-').first;
  }

  static bool isNewerVersion(String latestRaw, String currentRaw) {
    final lParts = normalizeVersion(latestRaw).split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final cParts = normalizeVersion(currentRaw).split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final len = lParts.length > cParts.length ? lParts.length : cParts.length;
    for (int i = 0; i < len; i++) {
      final lv = i < lParts.length ? lParts[i] : 0;
      final cv = i < cParts.length ? cParts[i] : 0;
      if (lv > cv) return true;
      if (lv < cv) return false;
    }
    return false;
  }

  Future<UpdateCheckResult> checkForUpdate({
    required String repoSlug,
    String githubToken = '',
    bool? isIosOverride,
  }) async {
    final currentVersion = await NativeBridge.getAppVersion();
    final slug = cleanRepoSlug(repoSlug);
    final isIos = isIosOverride ?? Platform.isIOS;
    final uri = Uri.parse('https://api.github.com/repos/$slug/releases/latest');

    final headers = <String, String>{
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'COTA-Snow-App/$currentVersion',
    };
    if (githubToken.trim().isNotEmpty) {
      headers['Authorization'] = 'Bearer ${githubToken.trim()}';
    }

    try {
      var resp = await http.get(uri, headers: headers).timeout(const Duration(seconds: 10));

      // If a stale or invalid token was saved on a public repo, retry anonymously
      if ((resp.statusCode == 401 || resp.statusCode == 403) &&
          headers.containsKey('Authorization')) {
        final publicHeaders = Map<String, String>.from(headers)..remove('Authorization');
        final retryResp =
            await http.get(uri, headers: publicHeaders).timeout(const Duration(seconds: 10));
        if (retryResp.statusCode == 200) {
          resp = retryResp;
        }
      }

      if (resp.statusCode == 404 || resp.statusCode == 401 || resp.statusCode == 403) {
        if (githubToken.trim().isEmpty) {
          return UpdateCheckResult(
            status: UpdateStatus.authRequired,
            currentVersion: currentVersion,
            message:
                'Repo privado: añade un token de solo lectura en Ajustes o abre GitHub Releases.',
          );
        }
        return UpdateCheckResult(
          status: resp.statusCode == 404 ? UpdateStatus.noReleases : UpdateStatus.authRequired,
          currentVersion: currentVersion,
          message: resp.statusCode == 404
              ? 'No se encontró ninguna release publicada todavía.'
              : 'Token sin permisos de lectura para Releases (HTTP ${resp.statusCode}).',
        );
      }

      if (resp.statusCode != 200) {
        return UpdateCheckResult(
          status: UpdateStatus.error,
          currentVersion: currentVersion,
          message: 'Error al consultar GitHub (HTTP ${resp.statusCode}).',
        );
      }

      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final tagName = (data['tag_name'] as String? ?? '').trim();
      final version = normalizeVersion(tagName.isEmpty ? '1.0.0' : tagName);
      final notes = (data['body'] as String? ?? '').trim();
      final htmlUrl =
          (data['html_url'] as String?) ?? 'https://github.com/$slug/releases/latest';

      String? apkApiUrl;
      String? apkBrowserUrl;
      String? apkFileName;
      double? apkSizeMb;
      String? ipaApiUrl;
      String? ipaBrowserUrl;
      String? ipaFileName;
      double? ipaSizeMb;

      final assets = data['assets'] as List<dynamic>? ?? [];
      for (final item in assets) {
        if (item is! Map<String, dynamic>) continue;
        final name = (item['name'] as String? ?? '').toLowerCase();
        if (name.endsWith('.apk') && apkApiUrl == null) {
          apkApiUrl = item['url'] as String?;
          apkBrowserUrl = item['browser_download_url'] as String?;
          apkFileName = item['name'] as String?;
          final bytes = (item['size'] as num?)?.toDouble();
          if (bytes != null) apkSizeMb = bytes / (1024 * 1024);
        } else if (name.endsWith('.ipa') && ipaBrowserUrl == null) {
          ipaApiUrl = item['url'] as String?;
          ipaBrowserUrl = item['browser_download_url'] as String?;
          ipaFileName = item['name'] as String?;
          final bytes = (item['size'] as num?)?.toDouble();
          if (bytes != null) ipaSizeMb = bytes / (1024 * 1024);
        }
      }

      final info = ReleaseInfo(
        version: version,
        tagName: tagName,
        releaseNotes: notes.isEmpty ? 'Mejoras generales y datos actualizados.' : notes,
        htmlUrl: htmlUrl,
        apkApiUrl: apkApiUrl,
        apkBrowserUrl: apkBrowserUrl,
        apkFileName: apkFileName,
        apkSizeMb: apkSizeMb,
        ipaApiUrl: ipaApiUrl,
        ipaBrowserUrl: ipaBrowserUrl,
        ipaFileName: ipaFileName,
        ipaSizeMb: ipaSizeMb,
      );

      if (isNewerVersion(version, currentVersion)) {
        // En iPhone esperamos a que el job de macOS termine de adjuntar el .ipa
        // para no mostrar un botón roto durante los 2-3 min intermedios.
        if (isIos && !info.hasIpa) {
          return UpdateCheckResult(
            status: UpdateStatus.upToDate,
            currentVersion: currentVersion,
            release: info,
            message:
                'v$version detectada · compilando archivo .ipa para iPhone (vuelve a probar en unos minutos).',
          );
        }
        return UpdateCheckResult(
          status: UpdateStatus.updateAvailable,
          currentVersion: currentVersion,
          release: info,
          message: 'Nueva versión v$version disponible (instalada v$currentVersion).',
        );
      }

      return UpdateCheckResult(
        status: UpdateStatus.upToDate,
        currentVersion: currentVersion,
        release: info,
        message: 'Tienes la última versión instalada (v$currentVersion).',
      );
    } catch (e) {
      return UpdateCheckResult(
        status: UpdateStatus.error,
        currentVersion: currentVersion,
        message: 'No se pudo comprobar actualizaciones (sin conexión).',
      );
    }
  }
}
