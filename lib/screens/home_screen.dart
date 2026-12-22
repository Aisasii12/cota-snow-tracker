import 'dart:async';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/resort.dart';
import '../services/app_controller.dart';
import '../services/native_bridge.dart';
import '../services/update_service.dart';
import '../theme/app_theme.dart';
import '../widgets/resort_card.dart';
import '../widgets/resort_logo.dart';
import 'alerts_sheet.dart';
import 'peninsula_map_screen.dart';
import 'resort_detail_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  final AppController controller;

  const HomeScreen({super.key, required this.controller});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tabIndex = 0;
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  StreamSubscription<AlertRecord>? _inAppAlertSub;
  StreamSubscription<String>? _openResortSub;
  StreamSubscription<void>? _openUpdateSub;
  StreamSubscription<void>? _nativeOpenUpdateSub;
  AlertRecord? _activeBanner;
  Timer? _bannerTimer;
  String? _promptedUpdateTag;
  bool _updateDialogOpen = false;

  static const _allSortOptions = [
    (ResortSortKey.country, 'País · A–Z'),
    (ResortSortKey.snowDepth, 'Espesor (cm)'),
    (ResortSortKey.kmOpen, 'Km actuales'),
    (ResortSortKey.kmTotal, 'Km totales'),
    (ResortSortKey.name, 'Nombre'),
  ];

  static const _favSortOptions = [
    (ResortSortKey.snowDepth, 'Espesor (cm)'),
    (ResortSortKey.kmOpen, 'Km actuales'),
    (ResortSortKey.kmTotal, 'Km totales'),
    (ResortSortKey.name, 'Nombre'),
  ];

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _inAppAlertSub = widget.controller.notificationService.inAppAlerts.listen((rec) {
      if (!mounted) return;
      _bannerTimer?.cancel();
      setState(() => _activeBanner = rec);
      _bannerTimer = Timer(const Duration(seconds: 6), () {
        if (mounted) setState(() => _activeBanner = null);
      });
    });
    _openResortSub = widget.controller.notificationService.openResortRequests.listen((resortId) {
      if (!mounted) return;
      _openResortById(resortId);
    });
    _openUpdateSub = widget.controller.notificationService.openUpdateRequests.listen((_) {
      if (!mounted) return;
      _handleOpenUpdateNotification();
    });
    _nativeOpenUpdateSub = NativeBridge.openUpdateStream.listen((_) {
      if (!mounted) return;
      _handleOpenUpdateNotification();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.controller.notificationService.pendingOpenUpdate) {
        _handleOpenUpdateNotification();
      } else {
        _maybePromptAvailableUpdate();
      }
    });
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _inAppAlertSub?.cancel();
    _openResortSub?.cancel();
    _openUpdateSub?.cancel();
    _bannerTimer?.cancel();
    _nativeOpenUpdateSub?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    _maybePromptAvailableUpdate();
  }

  Future<void> _handleOpenUpdateNotification() async {
    widget.controller.notificationService.pendingOpenUpdate = false;
    final res = widget.controller.updateResult;
    if (res?.status == UpdateStatus.updateAvailable && res?.release != null) {
      _promptedUpdateTag = res!.release!.tagName;
      await _showUpdateDialog(res.release!);
      return;
    }
    final fresh = await widget.controller.checkForUpdates();
    if (!mounted) return;
    if (fresh.status == UpdateStatus.updateAvailable && fresh.release != null) {
      _promptedUpdateTag = fresh.release!.tagName;
      await _showUpdateDialog(fresh.release!);
    } else {
      _openSettings();
    }
  }

  void _maybePromptAvailableUpdate() {
    final res = widget.controller.updateResult;
    final rel = res?.release;
    if (res?.status != UpdateStatus.updateAvailable || rel == null) return;
    if (_promptedUpdateTag == rel.tagName || _updateDialogOpen) return;
    _promptedUpdateTag = rel.tagName;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _updateDialogOpen) return;
      _showUpdateDialog(rel);
    });
  }

  Future<void> _showUpdateDialog(ReleaseInfo release) async {
    if (_updateDialogOpen || !mounted) return;
    _updateDialogOpen = true;
    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) => ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            final c = widget.controller;
            final p = context.cota;
            final sizeLabel = Platform.isAndroid && release.apkSizeMb != null
                ? ' (${release.apkSizeMb!.toStringAsFixed(1)} MB)'
                : '';
            return Dialog(
              backgroundColor: p.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(22),
                side: BorderSide(color: p.borderStrong),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 50,
                      height: 50,
                      decoration: BoxDecoration(
                        color: p.accent,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(Icons.system_update_rounded, size: 26, color: p.accentInk),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Nueva versión v${release.version}',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Tienes instalada la v${c.currentVersion}. Actualiza a la v${release.version}$sizeLabel sin perder tus favoritos ni alertas.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: p.textSecondary, height: 1.45),
                    ),
                    if (c.isDownloadingUpdate) ...[
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              c.updateDownloadProgress > 0
                                  ? 'Descargando actualización…'
                                  : 'Iniciando descarga…',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: p.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${(c.updateDownloadProgress * 100).round()}%',
                            style: monoStyle(
                              context,
                              size: 12,
                              weight: FontWeight.w700,
                              color: p.textPrimary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(99),
                        child: LinearProgressIndicator(
                          value: c.updateDownloadProgress > 0 ? c.updateDownloadProgress : null,
                          minHeight: 8,
                          backgroundColor: p.surface3,
                          valueColor: AlwaysStoppedAnimation(p.accent),
                        ),
                      ),
                    ],
                    if (c.updateDownloadError != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        c.updateDownloadError!,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12, color: p.textSecondary),
                      ),
                    ],
                    const SizedBox(height: 18),
                    if (c.isDownloadingUpdate)
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: p.textPrimary,
                            side: BorderSide(color: p.borderStrong),
                            minimumSize: const Size.fromHeight(42),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          onPressed: () => Navigator.of(ctx).pop(),
                          child: const Text('Seguir en segundo plano'),
                        ),
                      )
                    else
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: p.textPrimary,
                                side: BorderSide(color: p.borderStrong),
                                minimumSize: const Size.fromHeight(42),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              ),
                              onPressed: () => Navigator.of(ctx).pop(),
                              child: const Text('Más tarde'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: p.accent,
                                foregroundColor: p.accentInk,
                                elevation: 0,
                                minimumSize: const Size.fromHeight(42),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              ),
                              onPressed: () async {
                                if (Platform.isAndroid) {
                                  await c.installLatestAndroidApk();
                                } else {
                                  final url = release.htmlUrl.isNotEmpty
                                      ? release.htmlUrl
                                      : 'https://github.com/${c.githubRepo}/releases';
                                  await launchUrl(
                                    Uri.parse(url),
                                    mode: LaunchMode.externalApplication,
                                  );
                                  if (ctx.mounted) Navigator.of(ctx).pop();
                                }
                              },
                              child: Text(
                                Platform.isAndroid ? 'Actualizar' : 'Ver en GitHub',
                              ),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      );
    } finally {
      _updateDialogOpen = false;
    }
  }

  void _openResortById(String id) {
    final r = widget.controller.resortById(id);
    if (r == null) return;
    widget.controller.triggerTapFeedback();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ResortDetailScreen(
          controller: widget.controller,
          resortId: r.id,
          onRequestFavoriteToggle: _handleFavoriteTap,
        ),
      ),
    );
  }

  Future<void> _handleFavoriteTap(Resort resort) async {
    if (!widget.controller.isFavorite(resort.id)) {
      await widget.controller.addFavorite(resort.id);
      return;
    }

    final p = context.cota;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: p.borderStrong),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ResortLogo(resort: resort, size: 54, borderRadius: 14),
              const SizedBox(height: 12),
              Text(
                'Quitar de favoritos',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: p.textPrimary),
              ),
              const SizedBox(height: 6),
              Text(
                '¿Seguro que quieres quitar ${resort.name} de tus favoritos? Podrás volver a añadirla cuando quieras desde Todas.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: p.textSecondary, height: 1.45),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: p.textPrimary,
                        side: BorderSide(color: p.borderStrong),
                        minimumSize: const Size.fromHeight(42),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () => Navigator.of(ctx).pop(false),
                      child: const Text('Cancelar'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: p.accent,
                        foregroundColor: p.accentInk,
                        elevation: 0,
                        minimumSize: const Size.fromHeight(42),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () => Navigator.of(ctx).pop(true),
                      child: const Text('Quitar'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    if (confirmed == true) {
      await widget.controller.removeFavorite(resort.id);
    }
  }

  Future<void> _handleNotifTap(Resort resort) async {
    final nowSub = await widget.controller.toggleSubscription(resort.id);
    if (nowSub && !widget.controller.notificationsEnabled && mounted) {
      final p = context.cota;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: p.surface2,
            content: Text(
              'Guardado para ${resort.name}. Activa las notificaciones globales en Ajustes.',
              style: TextStyle(color: p.textPrimary, fontSize: 12.5),
            ),
          ),
        );
    }
  }

  void _openPeninsulaMap() {
    widget.controller.triggerTapFeedback();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PeninsulaMapScreen(
          controller: widget.controller,
          onOpenResort: (resort) => _openResortById(resort.id),
        ),
      ),
    );
  }

  void _openAlertsSheet() {
    widget.controller.triggerTapFeedback();
    widget.controller.markAllAlertsRead();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => AlertsSheet(
        controller: widget.controller,
        onOpenResort: _openResortById,
      ),
    );
  }

  void _openSettings() {
    widget.controller.triggerTapFeedback();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(controller: widget.controller),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final c = widget.controller;
        final p = context.cota;
        final isFavTab = _tabIndex == 0;

        if (!c.isLoaded) {
          return Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'COTA',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 6,
                      color: p.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2, color: p.accent),
                  ),
                ],
              ),
            ),
          );
        }

        final sortKey = isFavTab ? c.favSortKey : c.allSortKey;
        final sortAsc = isFavTab ? c.favSortAsc : c.allSortAsc;
        final sortOptions = isFavTab ? _favSortOptions : _allSortOptions;

        List<Resort> baseList = isFavTab
            ? c.resorts.where((r) => c.isFavorite(r.id)).toList()
            : List<Resort>.from(c.resorts);

        final q = _query.trim().toLowerCase();
        if (q.isNotEmpty) {
          baseList = baseList
              .where(
                (r) =>
                    r.name.toLowerCase().contains(q) ||
                    r.location.toLowerCase().contains(q) ||
                    r.country.toLowerCase().contains(q) ||
                    r.range.toLowerCase().contains(q),
              )
              .toList();
        }

        final unread = c.unreadAlertsCount;

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 14,
            title: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(color: p.borderStrong),
                  ),
                  child: Icon(Icons.terrain_rounded, size: 18, color: p.textPrimary),
                ),
                const SizedBox(width: 9),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'COTA',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 3.0,
                          color: p.textPrimary,
                        ),
                      ),
                      Text(
                        'ESPAÑA · ANDORRA',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: monoStyle(context, size: 8.5, color: p.textMuted, letterSpacing: 0.8),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              GestureDetector(
                onTap: _openPeninsulaMap,
                child: Container(
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: p.borderStrong),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.map_outlined, size: 15, color: p.textPrimary),
                      const SizedBox(width: 5),
                      Text(
                        'Mapa',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Stack(
                clipBehavior: Clip.none,
                children: [
                  _circleHeaderBtn(
                    context,
                    icon: Icons.notifications_none_rounded,
                    tooltip: 'Alertas de nevada',
                    onTap: _openAlertsSheet,
                  ),
                  if (unread > 0)
                    Positioned(
                      right: -2,
                      top: -2,
                      child: Container(
                        constraints: const BoxConstraints(minWidth: 17, minHeight: 17),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          color: p.accent,
                          borderRadius: BorderRadius.circular(99),
                          border: Border.all(color: p.bg, width: 2),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          '$unread',
                          style: monoStyle(
                            context,
                            size: 9.5,
                            weight: FontWeight.w700,
                            color: p.accentInk,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 6),
              _circleHeaderBtn(
                context,
                icon: Icons.tune_rounded,
                tooltip: 'Ajustes',
                onTap: _openSettings,
              ),
              const SizedBox(width: 12),
            ],
          ),
          body: Stack(
            children: [
              RefreshIndicator(
                color: p.accent,
                backgroundColor: p.surface,
                onRefresh: () => c.syncNow(),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    if (c.updateResult?.status == UpdateStatus.updateAvailable &&
                        c.updateResult?.release != null &&
                        !c.updateBannerDismissed) ...[
                      Container(
                        padding: const EdgeInsets.all(12),
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: p.accent,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Nueva versión v${c.updateResult!.release!.version} disponible',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: p.accentInk,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                GestureDetector(
                                  onTap: c.dismissUpdateBanner,
                                  child: Icon(Icons.close_rounded, size: 16, color: p.accentInk),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            if (c.isDownloadingUpdate) ...[
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      c.updateDownloadProgress > 0
                                          ? 'Descargando actualización…'
                                          : 'Iniciando descarga…',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: p.accentInk,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    '${(c.updateDownloadProgress * 100).round()}%',
                                    style: monoStyle(
                                      context,
                                      size: 11.5,
                                      weight: FontWeight.w700,
                                      color: p.accentInk,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(99),
                                child: LinearProgressIndicator(
                                  value: c.updateDownloadProgress > 0
                                      ? c.updateDownloadProgress
                                      : null,
                                  minHeight: 8,
                                  backgroundColor: p.accentInk.withValues(alpha: 0.18),
                                  valueColor: AlwaysStoppedAnimation(p.accentInk),
                                ),
                              ),
                            ] else ...[
                              Text(
                                c.updateDownloadError ??
                                    'Actualiza directamente sin perder tus favoritos ni alertas.',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: p.accentInk.withValues(alpha: 0.85),
                                ),
                              ),
                              const SizedBox(height: 8),
                              SizedBox(
                                height: 34,
                                child: OutlinedButton(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: p.accentInk,
                                    side: BorderSide(color: p.accentInk.withValues(alpha: 0.45)),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(9),
                                    ),
                                  ),
                                  onPressed: () async {
                                    if (Platform.isAndroid) {
                                      await c.installLatestAndroidApk();
                                    } else {
                                      final url = c.updateResult?.release?.htmlUrl ??
                                          'https://github.com/${c.githubRepo}/releases';
                                      await launchUrl(
                                        Uri.parse(url),
                                        mode: LaunchMode.externalApplication,
                                      );
                                    }
                                  },
                                  child: Text(
                                    Platform.isAndroid
                                        ? 'Actualizar ahora'
                                        : 'Ver actualización (iOS)',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                    if (!c.notificationsEnabled) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: p.surface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: p.borderStrong),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Notificaciones globales silenciadas',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: p.textSecondary),
                              ),
                            ),
                            const SizedBox(width: 8),
                            GestureDetector(
                              onTap: () => c.setNotificationsEnabled(true),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(99),
                                  border: Border.all(color: p.borderStrong),
                                ),
                                child: Text(
                                  'Activar',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: p.textPrimary,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Expanded(
                          child: Text(
                            isFavTab ? 'Favoritos' : 'Todas las estaciones',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.headlineMedium,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: c.isLiveConnected ? p.accent : p.textMuted,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              c.isSyncing
                                  ? 'SYNC...'
                                  : (c.isLiveConnected ? 'LIVE · ${c.livePollSeconds}s' : 'LOCAL'),
                              style: monoStyle(context, size: 10, color: p.textMuted),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _query = v),
                      style: TextStyle(fontSize: 13.5, color: p.textPrimary),
                      decoration: InputDecoration(
                        isDense: true,
                        filled: true,
                        fillColor: p.surface,
                        hintText:
                            isFavTab ? 'Buscar en favoritos…' : 'Buscar estación, valle o país…',
                        hintStyle: TextStyle(fontSize: 13, color: p.textMuted),
                        prefixIcon: Icon(Icons.search_rounded, size: 18, color: p.textMuted),
                        suffixIcon: _query.isNotEmpty
                            ? IconButton(
                                icon: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _query = '');
                                },
                              )
                            : null,
                        contentPadding: const EdgeInsets.symmetric(vertical: 11),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: p.border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: p.border),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: p.borderStrong),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 32,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: sortOptions.length,
                              separatorBuilder: (_, _) => const SizedBox(width: 6),
                              itemBuilder: (context, idx) {
                                final (key, label) = sortOptions[idx];
                                final active = sortKey == key;
                                return GestureDetector(
                                  onTap: () => c.setSort(forFavorites: isFavTab, key: key),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 11),
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: active ? p.accent : p.surface,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(color: active ? p.accent : p.border),
                                    ),
                                    child: Text(
                                      label,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                                        color: active ? p.accentInk : p.textSecondary,
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GestureDetector(
                          onTap: () => c.setSort(
                            forFavorites: isFavTab,
                            key: sortKey,
                            asc: !sortAsc,
                          ),
                          child: Container(
                            height: 32,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: p.surface2,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: p.borderStrong),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  sortAsc
                                      ? Icons.arrow_upward_rounded
                                      : Icons.arrow_downward_rounded,
                                  size: 13,
                                  color: p.textPrimary,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  sortAsc ? 'ASC' : 'DESC',
                                  style: monoStyle(context, size: 10.5, weight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    if (isFavTab && c.favorites.isEmpty)
                      _buildEmptyFavorites(context)
                    else if (baseList.isEmpty)
                      _buildEmptySearch(context)
                    else if (!isFavTab && sortKey == ResortSortKey.country)
                      ..._buildCountryGroupedList(baseList, sortAsc, sortKey)
                    else
                      ...c
                          .sortedResorts(baseList, sortKey, sortAsc)
                          .map((r) => Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: ResortCard(
                                  resort: r,
                                  isFavorite: c.isFavorite(r.id),
                                  isSubscribed: c.isSubscribed(r.id),
                                  globalNotificationsEnabled: c.notificationsEnabled,
                                  activeSort: sortKey,
                                  onTap: () => _openResortById(r.id),
                                  onFavoriteTap: () => _handleFavoriteTap(r),
                                  onNotificationTap: () => _handleNotifTap(r),
                                ),
                              )),
                  ],
                ),
              ),
              if (_activeBanner != null)
                Positioned(
                  top: 8,
                  left: 12,
                  right: 12,
                  child: _buildFloatingBanner(_activeBanner!),
                ),
            ],
          ),
          bottomNavigationBar: Container(
            decoration: BoxDecoration(
              color: p.bg,
              border: Border(top: BorderSide(color: p.border)),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    Expanded(
                      child: _bottomNavButton(
                        context,
                        label: 'Favoritos',
                        count: c.favorites.length,
                        icon: _tabIndex == 0 ? Icons.star_rounded : Icons.star_outline_rounded,
                        active: _tabIndex == 0,
                        onTap: () {
                          c.triggerTapFeedback();
                          setState(() {
                            _tabIndex = 0;
                            _query = '';
                            _searchCtrl.clear();
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _bottomNavButton(
                        context,
                        label: 'Todas',
                        count: c.resorts.length,
                        icon: Icons.terrain_rounded,
                        active: _tabIndex == 1,
                        onTap: () {
                          c.triggerTapFeedback();
                          setState(() {
                            _tabIndex = 1;
                            _query = '';
                            _searchCtrl.clear();
                          });
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _buildCountryGroupedList(List<Resort> baseList, bool asc, ResortSortKey sortKey) {
    final c = widget.controller;
    final p = context.cota;
    final countries = asc ? ['Andorra', 'España'] : ['España', 'Andorra'];
    final widgets = <Widget>[];

    for (final country in countries) {
      final group = baseList.where((r) => r.country == country).toList();
      if (group.isEmpty) continue;
      final ordered = c.sortedResorts(group, ResortSortKey.name, asc);

      widgets.add(
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                country.toUpperCase(),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.5,
                  color: p.textSecondary,
                ),
              ),
              Text(
                '${ordered.length} ${ordered.length == 1 ? 'estación' : 'estaciones'}',
                style: monoStyle(context, size: 10.5, color: p.textMuted),
              ),
            ],
          ),
        ),
      );
      widgets.add(Divider(height: 1, color: p.border));
      widgets.add(const SizedBox(height: 8));

      for (final r in ordered) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: ResortCard(
              resort: r,
              isFavorite: c.isFavorite(r.id),
              isSubscribed: c.isSubscribed(r.id),
              globalNotificationsEnabled: c.notificationsEnabled,
              activeSort: sortKey,
              onTap: () => _openResortById(r.id),
              onFavoriteTap: () => _handleFavoriteTap(r),
              onNotificationTap: () => _handleNotifTap(r),
            ),
          ),
        );
      }
      widgets.add(const SizedBox(height: 10));
    }

    return widgets;
  }

  Widget _buildEmptyFavorites(BuildContext context) {
    final p = context.cota;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 34),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: p.border),
      ),
      child: Column(
        children: [
          Icon(Icons.star_outline_rounded, size: 32, color: p.textMuted),
          const SizedBox(height: 10),
          Text(
            'Sin estaciones en favoritos',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.textPrimary),
          ),
          const SizedBox(height: 6),
          Text(
            'Explora todas las estaciones de España y Andorra y guarda tus favoritas para ver sus webcams, pistas y nevadas al instante.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: p.textSecondary, height: 1.45),
          ),
          const SizedBox(height: 16),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: p.accent,
              foregroundColor: p.accentInk,
              elevation: 0,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () => setState(() => _tabIndex = 1),
            child: const Text('Ver todas las estaciones'),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptySearch(BuildContext context) {
    final p = context.cota;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 30),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Column(
        children: [
          Text(
            'Sin resultados para "$_query"',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.textPrimary),
          ),
          const SizedBox(height: 4),
          Text(
            'Prueba con otro nombre, cordillera o país.',
            style: TextStyle(fontSize: 12.5, color: p.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _circleHeaderBtn(
    BuildContext context, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    final p = context.cota;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: p.surface,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: p.border),
            ),
            child: Icon(icon, size: 18, color: p.textPrimary),
          ),
        ),
      ),
    );
  }

  Widget _bottomNavButton(
    BuildContext context, {
    required String label,
    required int count,
    required IconData icon,
    required bool active,
    required VoidCallback onTap,
  }) {
    final p = context.cota;
    return Material(
      color: active ? p.accent : p.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          height: 46,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: active ? p.accent : p.border),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 17, color: active ? p.accentInk : p.textSecondary),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: active ? p.accentInk : p.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                decoration: BoxDecoration(
                  color: active
                      ? p.accentInk.withValues(alpha: 0.14)
                      : p.surface2,
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text(
                  '$count',
                  style: monoStyle(
                    context,
                    size: 10.5,
                    weight: FontWeight.w700,
                    color: active ? p.accentInk : p.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingBanner(AlertRecord rec) {
    final p = context.cota;
    return Material(
      color: p.surface,
      borderRadius: BorderRadius.circular(16),
      elevation: 10,
      child: InkWell(
        onTap: () {
          setState(() => _activeBanner = null);
          _openResortById(rec.resortId);
        },
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: p.borderStrong),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      rec.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  GestureDetector(
                    onTap: () => setState(() => _activeBanner = null),
                    child: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                rec.body,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: p.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
