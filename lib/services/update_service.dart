import 'dart:convert';
import 'package:http/http.dart' as http;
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

class ReleaseInfo {
  final String version;
  final String tagName;
  final String releaseNotes;
  final String htmlUrl;
  final String? apkApiUrl;
  final String? apkBrowserUrl;
  final String? apkFileName;
  final double? apkSizeMb;
  final String? ipaBrowserUrl;

  ReleaseInfo({
    required this.version,
    required this.tagName,
    required this.releaseNotes,
    required this.htmlUrl,
    this.apkApiUrl,
    this.apkBrowserUrl,
    this.apkFileName,
    this.apkSizeMb,
    this.ipaBrowserUrl,
  });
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
  }) async {
    final currentVersion = await NativeBridge.getAppVersion();
    final slug = repoSlug.trim().isEmpty ? AppConfig.defaultGithubRepo : repoSlug.trim();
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
      String? ipaBrowserUrl;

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
          ipaBrowserUrl = item['browser_download_url'] as String?;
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
        ipaBrowserUrl: ipaBrowserUrl,
      );

      if (isNewerVersion(version, currentVersion)) {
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
