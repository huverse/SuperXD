import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_setting_row.dart';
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
import 'package:superxd/toolbox/manga/manga_setting_controls.dart';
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
    required this.onLibrary,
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
  final VoidCallback onLibrary;
  final ValueChanged<bool> onClearing;
  final bool incognito;
  final ScrollController controller;
  final MangaModuleOverview overview;
  final MangaShellHost? host;

  @override
  State<MangaMoreView> createState() => MangaMoreViewState();
}

typedef _Queue = ({String size, String summary, bool attention});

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
    _accountRevision++;
    if (widget.service != oldWidget.service) {
      _trackers = _streak = _backup = null;
      _downloaded = _maintenance = null;
      _localSize = null;
    }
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
        var attention = 0;
        var running = 0;
        var paused = 0;
        for (final task in tasks) {
          if (task.needsAttention) {
            attention++;
          } else if (task.running) {
            running++;
          } else if (task.status == MangaDownloadStatus.paused) {
            paused++;
          }
        }
        final summary = switch ((attention, running, paused)) {
          (> 0, _, _) => '$attention章需处理',
          (_, > 0, _) => '下载中 $running',
          (_, _, > 0) => '已暂停 $paused',
          _ => '无任务',
        };
        final usage = await _read('downloadQuota', service.workspace.downloadQuota);
        final size = usage == null ? '—' : mangaByteSize(usage.usedBytes + usage.stagingBytes);
        yield (size: size, summary: summary, attention: attention > 0);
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
    final settings = page is MangaSettingsPage || page is MangaStorageSettingsPage;
    if (settings || page is MangaBackupPage) unawaited(_measureLocal());
    if (page is MangaSyncPage || page is MangaBackupPage || page is MangaMaintenancePage) widget.service.refresh();
    if (page is MangaTrackersPage) {
      await _accounts();
    } else if (settings || page is MangaDownloadsPage || page is MangaSyncPage || page is MangaBackupPage || page is MangaMaintenancePage) {
      await _load();
    }
  }

  // [人工决策-2026-12-31 22:14:18] D2 清除漫画数据只从高级设置确认，回到更多后再核对授权。
  Future<void> _clear(MangaService service, ToolboxRuntime runtime) async {
    // 高级设置可能仍持有上一个工作区的回调，核对更多页实际绑定的服务后再退出子路由。
    if (!mounted || !widget.active || _clearing || _saving ||
        !identical(widget.service, service) || !identical(widget.runtime, runtime)) {
      return;
    }
    final lock = service.lockRevision;
    final restore = service.restoreRevision;
    final home = ModalRoute.of(context);
    Navigator.popUntil(context, (route) => route == home);
    if (!mounted || home?.isCurrent != true || !service.mangaUnlocked || service.lockRevision != lock ||
        service.restoreRevision != restore || !identical(widget.service, service)) {
      return;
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

  String _shortTime(int ms, String empty) {
    if (ms <= 0) return empty;
    final full = formatCampusRelative(DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String());
    return full.startsWith('今天 ') ? full.substring(3) : full.split(' ').first;
  }

  void _stats() => unawaited(_open(MangaStatsPage(service: widget.service, onLibrary: widget.onLibrary)));

  // [人工决策-2026-12-31 22:14:18] D1 四格分别去书架、存储、存储与统计，按常用、数据、管理排列入口。
  Widget _identity(_Queue? queue) {
    final streak = switch (_streak) {
      null => '—',
      0 => '今天还没读',
      final days => '$days 天',
    };
    return mangaMetrics(context, [
      ('藏书', '${widget.overview.totalCount}', null),
      ('本地漫画', _localSize ?? '—', null),
      ('离线缓存', queue?.size ?? '—', null),
      ('连续阅读', streak, null),
    ], onTap: (index) {
      switch (index) {
        case 0:
          widget.onLibrary();
        case 1 || 2:
          unawaited(_open(MangaStorageSettingsPage(runtime: widget.runtime, service: widget.service)));
        case 3:
          _stats();
      }
    });
  }

  Widget _group(List<Widget> items) => Padding(
    padding: const EdgeInsets.only(top: CampusGap.medium),
    child: CampusSettingGroup(rows: items),
  );

  Widget _toggles() {
    const offline = '仅限已下载';
    const description = '书架只显示离线章节';
    final downloaded = widget.host?.downloadedOnly ?? _downloaded;
    final modes = [
      KeyedSubtree(
        key: _downloadedKey,
        child: downloaded == null
            ? CampusSettingRow(
                title: offline,
                icon: CampusIcons.cloudOff,
                subtitle: description,
                busy: _reading,
                onTap: widget.host == null ? _load : widget.service.refresh,
                trailing: const CampusIcon(CampusIcons.sync, semanticLabel: '重试'),
              )
            : mangaSettingToggle(offline, CampusIcons.cloudOff, downloaded, (v) => _toggle(v, download: true),
                subtitle: description),
      ),
      KeyedSubtree(
        key: _incognitoKey,
        child: mangaSettingToggle('无痕模式', CampusIcons.hatGlasses, widget.incognito, (v) => _toggle(v, download: false),
            subtitle: '不记录历史和时长'),
      ),
    ];
    return LayoutBuilder(builder: (context, constraints) {
      // 两组都能放下较长的离线模式说明时才并排，给行尾的平台开关留足触区。
      const fixed = 2 * CampusGap.large + 24 + CampusGap.medium + CampusGap.tight + 60;
      final text = Theme.of(context).textTheme;
      final labelWidth = math.max(
        campusTextWidth(context, offline, style: text.bodyLarge),
        campusTextWidth(context, description, style: text.bodyMedium),
      );
      if (constraints.maxWidth < 2 * (fixed + labelWidth) + CampusGap.medium) return _group(modes);
      return Row(
        spacing: CampusGap.medium,
        children: [for (final mode in modes) Expanded(child: _group([mode]))],
      );
    });
  }

  Widget _content(BuildContext context, _Queue? queue, double width) {
    final service = widget.service;
    final runtime = widget.runtime;
    final overview = widget.overview;
    final lastBackup = math.max(overview.lastExportAt, _backup ?? 0);
    // 双倍字号时优先收窄卡片外边距，避免两列概览把四字标题的末字挤到下一行。
    final titleWidth = campusTextWidth(context, '本地漫画', style: Theme.of(context).textTheme.bodyMedium).ceil();
    final margin = ((width - CampusGap.small) / 2 - CampusGap.medium - titleWidth).clamp(CampusGap.tight, CampusGap.large);
    return ListView(
      controller: widget.controller,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: campusScrollPadding(context, EdgeInsets.symmetric(horizontal: margin, vertical: CampusGap.large)),
      children: [
        _identity(queue),
        _toggles(),
        _group([
          CampusSettingRow(
            title: '下载队列',
            icon: CampusIcons.download,
            status: queue?.summary ?? '—',
            statusWarning: queue?.attention ?? false,
            onTap: () => _open(MangaDownloadsPage(runtime: runtime, service: service, onLibrary: widget.onLibrary)),
          ),
          CampusSettingRow(
            title: '分类管理',
            icon: CampusIcons.tags,
            status: '${overview.categoryCounts.length} 个',
            onTap: () => _open(MangaCategoriesPage(service: service)),
          ),
          CampusSettingRow(title: '阅读统计', icon: CampusIcons.weekGrid, onTap: _stats),
        ]),
        _group([
          CampusSettingRow(
            title: '导入与备份',
            icon: CampusIcons.exportLogs,
            status: _shortTime(lastBackup, '未备份'),
            onTap: () => _open(MangaBackupPage(runtime: runtime, service: service)),
          ),
          CampusSettingRow(
            title: 'WebDAV 加密同步',
            icon: CampusIcons.lock,
            status: overview.syncConflict ? '待处理' : _shortTime(overview.lastSyncedAt, '未同步'),
            statusWarning: overview.syncConflict,
            onTap: () => _open(MangaSyncPage(runtime: runtime, service: service)),
          ),
          CampusSettingRow(
            title: '追踪服务',
            icon: CampusIcons.bookmark,
            status: _trackers == null ? '—' : '已连接 $_trackers 个',
            subtitle: mangaTrackerSummary,
            onTap: () => _open(MangaTrackersPage(runtime: runtime, service: service)),
          ),
        ]),
        _group([
          CampusSettingRow(
            title: '设置',
            icon: CampusIcons.settings,
            status: '阅读、下载与隐私',
            onTap: () => _open(MangaSettingsPage(
              runtime: runtime, service: service, onClearData: (_) => _clear(service, runtime),
            )),
          ),
          CampusSettingRow(
            title: '扩展仓库',
            icon: CampusIcons.puzzle,
            onTap: () => _open(MangaRepositoriesPage(runtime: runtime, service: service)),
          ),
          CampusSettingRow(
            title: '后台维护',
            icon: CampusIcons.manageSchedule,
            status: _maintenance == null ? '—' : _maintenance! ? '已开启' : '未开启',
            onTap: () => _open(MangaMaintenancePage(service: service, runtime: runtime)),
          ),
          CampusSettingRow(
            title: '公开书单分享',
            icon: CampusIcons.share,
            onTap: () => _open(MangaShareListSheet(runtime: runtime, service: service)),
          ),
        ]),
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
                child: LayoutBuilder(builder: (context, box) => StreamBuilder<_Queue>(
                  key: ObjectKey(widget.service),
                  stream: _queue,
                  builder: (context, snapshot) => _content(context, snapshot.data, box.maxWidth),
                )),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
