import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_backup_page.dart';
import 'package:superxd/toolbox/manga/manga_categories_page.dart';
import 'package:superxd/toolbox/manga/manga_downloads_page.dart';
import 'package:superxd/toolbox/manga/manga_maintenance_page.dart';
import 'package:superxd/toolbox/manga/manga_metrics.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_settings_page.dart';
import 'package:superxd/toolbox/manga/manga_share_sheet.dart';
import 'package:superxd/toolbox/manga/manga_stats_page.dart';
import 'package:superxd/toolbox/manga/manga_sync_page.dart';
import 'package:superxd/toolbox/manga/manga_trackers_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaMoreView extends StatefulWidget {
  const MangaMoreView({
    super.key,
    required this.runtime,
    required this.service,
    required this.active,
    required this.onBack,
    required this.onClearing,
    required this.incognito,
    required this.controller,
    required this.overview,
    this.host,
  });

  final ToolboxRuntime runtime;
  final MangaService service;
  final bool active;
  final VoidCallback onBack;
  final ValueChanged<bool> onClearing;
  final bool incognito;
  final ScrollController controller;
  final MangaModuleOverview overview;
  final MangaShellHost? host;

  @override
  State<MangaMoreView> createState() => MangaMoreViewState();
}

typedef _Queue = ({String size, String summary});

class MangaMoreViewState extends State<MangaMoreView> {
  final _incognitoKey = GlobalKey();
  final _downloadedKey = GlobalKey();

  void revealMode({required bool incognito}) {
    final controller = widget.controller;
    if (!mounted || !widget.active || !controller.hasClients) return;
    // 开关在概览之后，滚得很远时 ListView 可能已回收这一项。
    final key = incognito ? _incognitoKey : _downloadedKey;
    void reveal() {
      if (!mounted || !widget.active) return;
      final target = key.currentContext;
      if (target != null) {
        unawaited(Scrollable.ensureVisible(target, alignment: .3,
            duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200)));
      }
    }
    if (key.currentContext == null) {
      controller.jumpTo(0);
      WidgetsBinding.instance.addPostFrameCallback((_) => reveal());
    } else {
      reveal();
    }
  }

  bool? _downloaded;
  bool _saving = false;
  bool _reading = false;
  bool _clearing = false;
  int _generation = 0;
  int? _trackers;
  int? _streak;
  int? _backup;
  String? _localSize;
  bool _measuring = false;
  bool _measureAgain = false;
  bool? _maintenance;
  Stream<_Queue>? _queue;
  StreamSubscription<MangaOAuthEvent>? _oauth;
  int _accountRevision = 0;

  @override
  void initState() {
    super.initState();
    if (widget.active) _activate();
  }

  @override
  void dispose() {
    unawaited(_oauth?.cancel());
    super.dispose();
  }

  @override
  void didUpdateWidget(MangaMoreView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active == oldWidget.active && widget.service == oldWidget.service) return;
    unawaited(_oauth?.cancel());
    _oauth = null;
    if (widget.active) {
      _activate();
    } else {
      _generation++;
      _queue = null;
    }
  }

  void _activate() {
    _queue = _watch(widget.service).distinct();
    unawaited(_measureLocal());
    // 外部浏览器授权可能在追踪页退出后才回到应用。
    _oauth = widget.service.oauthEvents.listen((event) {
      if (mounted && widget.active && !_clearing && event.connected == true) unawaited(_accounts());
    });
    unawaited(_load());
  }

  // 工作区支持纯本地图源。远端信息读不到时，其余行仍显示本机结果。
  Future<T?> _read<T>(String action, Future<T> Function() read) async {
    try {
      return await read();
    } catch (error, stack) {
      campusLog('[Manga] action=$action errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }

  Future<void> _load() async {
    final generation = ++_generation;
    final workspace = widget.service.workspace;
    setState(() => _reading = true);
    final (prefs, maintenance, stats) = await (
      widget.host == null
          ? _read('preferences', () async => (await workspace.preferences()).downloadedOnly)
          : Future<bool?>.value(),
      _read('maintenance', workspace.maintenancePreferences),
      _read('stats', workspace.readingHeatmap),
    ).wait;
    if (!mounted || _clearing || generation != _generation) return;
    setState(() {
      _reading = false;
      _downloaded = prefs;
      _maintenance = maintenance?.enabled;
      _backup = maintenance?.lastBackupAt?.millisecondsSinceEpoch;
      _streak = stats?.currentStreak;
    });
    // 安全存储可能需要多次跨端调用，不阻塞本地开关。
    await _accounts();
  }

  Future<void> _accounts() async {
    final revision = ++_accountRevision;
    final accounts = await _read('trackers', widget.service.workspace.trackerAccounts);
    if (mounted && widget.active && !_clearing && revision == _accountRevision) {
      setState(() => _trackers = accounts?.where((account) => !account.needsReauth).length);
    }
  }

  // 只在进入更多或从可导入的页面返回时读取本地目录，下载进度不重复扫文件。
  Future<void> _measureLocal() async {
    if (_measuring) {
      _measureAgain = true;
      return;
    }
    _measuring = true;
    do {
      _measureAgain = false;
      final bytes = await _read('localMangaBytes', widget.service.workspace.localMangaBytes);
      if (!mounted || !widget.active || _clearing) break;
      if (!_measureAgain) setState(() => _localSize = bytes == null ? null : mangaByteSize(bytes));
    } while (_measureAgain);
    _measuring = false;
  }

  // 只在更多可见时订阅。忽略当前页数变化，只让任务数或磁盘占用变化刷新界面。
  Stream<_Queue> _watch(MangaService service) async* {
    try {
      await for (final tasks in service.watchDownloads()) {
        final usage = await service.workspace.downloadQuota();
        final count = tasks.where((task) => task.running).length;
        final paused = tasks.where((task) => task.status == MangaDownloadStatus.paused).length;
        final bytes = usage.usedBytes + usage.stagingBytes;
        final size = mangaByteSize(bytes);
        final summary = count > 0 ? '下载中 $count' : paused > 0 ? '已暂停 $paused' : '$size / ${mangaByteSize(usage.quotaBytes)}';
        yield (size: size, summary: summary);
      }
    } catch (error, stack) {
      campusLog('[Manga] action=queueSummary errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<void> _toggle(bool value, {required bool download}) async {
    if (_saving || _clearing) return;
    final service = widget.service;
    final host = widget.host;
    setState(() => _saving = true);
    try {
      if (host != null) {
        await (download ? host.setDownloadedOnly(value) : host.setIncognito(value));
      } else if (download) {
        await service.setDownloadedOnly(value);
        _downloaded = value;
      } else {
        await service.setIncognito(value);
      }
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '设置未保存，请重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _open(Widget page) async {
    try {
      if (page is MangaSyncPage) {
        await pushMangaPrivate<void>(context, widget.runtime.displayOrientation, page);
      } else if (page is MangaShareListSheet) {
        await showCampusSheet<void>(context: context, builder: (_) => page);
      } else {
        await Navigator.push(context, CampusPageRoute<void>(builder: (_) => page));
      }
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '无法打开页面');
    }
    if (!mounted || !widget.active || _clearing) return;
    if (page is MangaSettingsPage || page is MangaBackupPage) unawaited(_measureLocal());
    if (page is MangaSyncPage || page is MangaBackupPage || page is MangaMaintenancePage) widget.service.refresh();
    if (page is MangaTrackersPage) {
      await _accounts();
    } else if (page is MangaSettingsPage || page is MangaDownloadsPage || page is MangaSyncPage || page is MangaBackupPage || page is MangaMaintenancePage) {
      await _load();
    }
  }

  Future<void> _clear(MangaService service, ToolboxRuntime runtime, [BuildContext? origin]) async {
    // 高级设置可能仍持有上一个工作区的回调，核对更多页实际绑定的服务后再退出子路由。
    if (!mounted || !widget.active || _clearing || _saving ||
        !identical(widget.service, service) || !identical(widget.runtime, runtime)) {
      return;
    }
    if (origin != null) {
      final lock = service.lockRevision;
      final restore = service.restoreRevision;
      final home = ModalRoute.of(context);
      Navigator.popUntil(context, (route) => route == home);
      if (!mounted || home?.isCurrent != true || !service.mangaUnlocked || service.lockRevision != lock ||
          service.restoreRevision != restore || !identical(widget.service, service)) {
        return;
      }
    }
    setState(() {
      _clearing = true;
      _queue = null;
    });
    widget.onClearing(true);
    try {
      await runtime.clearData(MangaService.serviceId);
      if (mounted) showCampusToast(context, '已清除漫画数据');
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '漫画数据未完全清除，请重新核对');
    } finally {
      // 框架先撤下当前服务。清理中途失败也不能让用户回到已经关闭的工作区。
      if (mounted) widget.onBack();
    }
  }

  String _time(int ms, String empty) => ms <= 0
      ? empty
      : formatCampusRelative(DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String());

  String _shortTime(int ms, String empty) {
    final full = _time(ms, empty);
    return full.startsWith('今天 ') ? full.substring(3) : full.split(' ').first;
  }

  Widget _identity(_Queue? queue) {
    final overview = widget.overview;
    final synced = _time(overview.lastSyncedAt, '未同步');
    final values = [
      ('藏书', '${overview.totalCount}', null),
      ('本地漫画', _localSize ?? '—', null),
      ('离线缓存', queue?.size ?? '—', null),
      ('上次同步', _shortTime(overview.lastSyncedAt, '未同步'), synced),
    ];
    return CampusSurface(
      padding: const EdgeInsets.all(CampusGap.medium),
      child: mangaMetrics(context, values),
    );
  }

  Widget _group(List<Widget> items) => Padding(
    padding: const EdgeInsets.only(top: CampusGap.medium),
    child: mangaSettingGroup(context, items),
  );

  Widget _toggles() => CampusGlassScope(
    mode: CampusGlassMode.off,
    capped: false,
    child: _group([
      if (widget.host?.downloadedOnly ?? _downloaded case final enabled?)
        CampusSwitchTile(
          key: _downloadedKey,
          title: const BalancedText('仅限已下载'),
          leading: CampusIcon(CampusIcons.cloudOff, color: CampusPalette.of(context).primary),
          value: enabled,
          onChanged: (v) => _toggle(v, download: true),
        )
      else
        MangaSettingRow(
          label: '仅限已下载',
          icon: CampusIcons.cloudOff,
          onTap: _reading ? null : widget.host == null ? _load : widget.service.refresh,
          trailing: _reading ? const CampusLoader(size: 22) : const CampusIcon(CampusIcons.sync, semanticLabel: '重试'),
        ),
      CampusSwitchTile(
        key: _incognitoKey,
        title: const BalancedText('无痕模式'),
        leading: CampusIcon(CampusIcons.hatGlasses, color: CampusPalette.of(context).primary),
        value: widget.incognito,
        onChanged: (v) => _toggle(v, download: false),
      ),
    ]),
  );

  Widget _content(_Queue? queue) {
    final service = widget.service;
    final runtime = widget.runtime;
    final overview = widget.overview;
    final danger = CampusPalette.of(context).danger;
    final trackers = _trackers == null ? '—' : _trackers == 0 ? '未绑定' : '已绑定 $_trackers 个';
    final lastBackup = math.max(overview.lastExportAt, _backup ?? 0);
    return ListView(
      controller: widget.controller,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
      children: [
        _identity(queue),
        _toggles(),
        _group([
          MangaSettingRow(
            label: '设置',
            icon: CampusIcons.settings,
            wrapSummary: true,
            summary: '阅读、下载与隐私',
            onTap: () => _open(MangaSettingsPage(
              runtime: runtime, service: service, onClearData: (origin) => _clear(service, runtime, origin),
            )),
          ),
          MangaSettingRow(
            label: '下载队列',
            icon: CampusIcons.download,
            wrapSummary: true,
            summary: queue?.summary ?? '—',
            onTap: () => _open(MangaDownloadsPage(runtime: runtime, service: service)),
          ),
          MangaSettingRow(
            label: '分类管理',
            icon: CampusIcons.tags,
            wrapSummary: true,
            summary: '${overview.categoryCounts.length} 个',
            onTap: () => _open(MangaCategoriesPage(service: service)),
          ),
          MangaSettingRow(
            label: '阅读统计',
            icon: CampusIcons.weekGrid,
            wrapSummary: true,
            summary: _streak == null ? '—' : '连续 $_streak 天',
            onTap: () => _open(MangaStatsPage(service: service)),
          ),
          MangaSettingRow(
            label: '扩展仓库',
            icon: CampusIcons.puzzle,
            onTap: () => _open(MangaRepositoriesPage(runtime: runtime, service: service)),
          ),
        ]),
        _group([
          MangaSettingRow(
            label: '追踪服务',
            icon: CampusIcons.bookmark,
            summary: trackers,
            // 有副标题的行通常把状态置于右侧，超过共用行的最小预留宽度才换行。
            wrapSummary: campusTextWidth(context, trackers, style: Theme.of(context).textTheme.bodyMedium) > 68,
            subtitle: mangaTrackerSummary,
            onTap: () => _open(MangaTrackersPage(runtime: runtime, service: service)),
          ),
          MangaSettingRow(
            label: 'WebDAV 加密同步',
            icon: CampusIcons.lock,
            wrapSummary: true,
            summary: overview.syncConflict ? '待处理' : _shortTime(overview.lastSyncedAt, '未同步'),
            attention: overview.syncConflict,
            onTap: () => _open(MangaSyncPage(runtime: runtime, service: service)),
          ),
          MangaSettingRow(
            label: '导入与备份',
            icon: CampusIcons.exportLogs,
            wrapSummary: true,
            summary: _shortTime(lastBackup, '未备份'),
            onTap: () => _open(MangaBackupPage(runtime: runtime, service: service)),
          ),
          MangaSettingRow(
            label: '公开书单分享',
            icon: CampusIcons.share,
            onTap: () => _open(MangaShareListSheet(runtime: runtime, service: service)),
          ),
        ]),
        _group([
          MangaSettingRow(
            label: '后台维护与自动备份',
            icon: CampusIcons.manageSchedule,
            wrapSummary: true,
            summary: _maintenance == null ? '—' : _maintenance! ? '已开启' : '未开启',
            onTap: () => _open(MangaMaintenancePage(service: service)),
          ),
        ]),
        CampusSurface(
          margin: const EdgeInsets.only(top: CampusGap.medium),
          onTap: _clearing ? null : () => confirmMangaClearData(context, service, runtime, () => _clear(service, runtime)),
          child: Center(
            child: DefaultTextStyle.merge(
              style: TextStyle(color: danger, fontSize: CampusFontSize.body, fontWeight: FontWeight.w500),
              child: CampusBusyContent(
                label: '清除漫画数据',
                busyLabel: '清除中',
                busy: _clearing,
                color: danger,
                icon: CampusIcon(CampusIcons.delete, color: danger),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: mangaAppBar(context, '更多', onBack: widget.onBack, incognito: widget.incognito, showIncognitoIcon: false),
    body: MangaModeStrip(
      host: widget.host,
      child: CampusScrollFade(
        bottom: MediaQuery.paddingOf(context).bottom,
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: IgnorePointer(
                ignoring: _clearing || _saving,
                child: StreamBuilder<_Queue>(
                  stream: _queue,
                  builder: (_, snapshot) => _content(snapshot.data),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
