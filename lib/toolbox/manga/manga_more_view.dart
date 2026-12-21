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
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_settings_page.dart';
import 'package:superxd/toolbox/manga/manga_share_sheet.dart';
import 'package:superxd/toolbox/manga/manga_stats_page.dart';
import 'package:superxd/toolbox/manga/manga_sync_page.dart';
import 'package:superxd/toolbox/manga/manga_trackers_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_module.dart';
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
  });

  final ToolboxRuntime runtime;
  final MangaService service;
  final bool active;
  final VoidCallback onBack;
  final ValueChanged<bool> onClearing;
  final bool incognito;
  final ScrollController controller;
  final MangaModuleOverview overview;

  @override
  State<MangaMoreView> createState() => _MoreState();
}

typedef _Queue = ({String size, String summary});

class _MoreState extends State<MangaMoreView> {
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
      _read('preferences', workspace.preferences),
      _read('maintenance', workspace.maintenancePreferences),
      _read('stats', workspace.readingHeatmap),
    ).wait;
    if (!mounted || _clearing || generation != _generation) return;
    setState(() {
      _reading = false;
      _downloaded = prefs?.downloadedOnly;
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
    final workspace = service.workspace;
    setState(() => _saving = true);
    try {
      if (download) {
        final prefs = await workspace.preferences();
        await workspace.savePreferences(prefs.copyWith(downloadedOnly: value));
        _downloaded = value;
      } else {
        final prefs = await workspace.readerPreferences();
        await workspace.saveReaderPreferences(prefs.copyWith(incognito: value));
      }
      service.refresh();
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

  Future<void> _clear([BuildContext? origin]) async {
    if (_clearing || _saving) return;
    final runtime = widget.runtime;
    final module = runtime.module(MangaService.serviceId);
    if (module == null || module.openService == null) {
      showCampusToast(context, '无法确认清除范围，请从百宝箱重新打开漫画');
      return;
    }
    final agreed = await showCampusConfirm(
      origin ?? context,
      title: '清除漫画数据？',
      message: '会删除本机保存的${toolboxClearedData(module)}；已保存到相册或下载目录的文件保留。',
      action: '清除',
      destructive: true,
    );
    if (!agreed || !mounted || !widget.active) return;
    if (origin != null) {
      if (!origin.mounted || ModalRoute.isCurrentOf(origin) != true) return;
      final home = ModalRoute.of(context);
      Navigator.popUntil(context, (route) => route == home);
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
    final text = Theme.of(context).textTheme;
    final muted = CampusPalette.of(context).onSurfaceVariant;
    Widget value(String label, String content, {String? spoken}) => Expanded(
      child: Semantics(
        container: true,
        label: '$label，${spoken ?? content}',
        excludeSemantics: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final style = text.titleLarge!.copyWith(fontSize: CampusFontSize.dialogTitle, fontWeight: FontWeight.w600);
                final compact = campusTextWidth(context, content, style: style) > constraints.maxWidth;
                final compactStyle = style.copyWith(fontSize: CampusFontSize.body);
                final joined = content.replaceAll(' ', '');
                final fits = compact && campusTextWidth(context, joined, style: compactStyle) <= constraints.maxWidth;
                return Text(
                  fits ? joined : content,
                  textAlign: TextAlign.center,
                  style: compact ? compactStyle : style,
                );
              },
            ),
            const SizedBox(height: CampusGap.tight),
            BalancedText(label, style: text.bodyMedium?.copyWith(color: muted), textAlign: TextAlign.center),
          ],
        ),
      ),
    );
    final synced = _time(overview.lastSyncedAt, '未同步');
    final syncLabel = _shortTime(overview.lastSyncedAt, '未同步');
    final items = [
      value('藏书', '${overview.totalCount}'),
      value('本地漫画', _localSize ?? '—'),
      value('离线缓存', queue?.size ?? '—'),
      value('上次同步', syncLabel, spoken: synced),
    ];
    Widget row(List<Widget> cells) => Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: cells,
    );
    return CampusSurface(
      padding: const EdgeInsets.symmetric(vertical: CampusGap.medium),
      child: LayoutBuilder(builder: (context, box) {
        final minWidth = math.max(
          campusTextWidth(context, '本地漫画', style: text.bodyMedium),
          campusTextWidth(context, '999MiB', style: text.bodyLarge),
        );
        if (box.maxWidth / 4 >= minWidth + CampusGap.small) return row(items);
        return Column(
          spacing: CampusGap.medium,
          children: [row(items.sublist(0, 2)), row(items.sublist(2))],
        );
      }),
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
      if (_downloaded case final enabled?)
        CampusSwitchTile(
          title: const BalancedText('仅限已下载'),
          leading: CampusIcon(CampusIcons.cloudOff, color: CampusPalette.of(context).primary),
          value: enabled,
          onChanged: (v) => _toggle(v, download: true),
        )
      else
        MangaSettingRow(
          label: '仅限已下载',
          icon: CampusIcons.cloudOff,
          onTap: _reading ? null : _load,
          trailing: _reading ? const CampusLoader(size: 22) : const CampusIcon(CampusIcons.sync, semanticLabel: '重试'),
        ),
      CampusSwitchTile(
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
            summary: '阅读、下载与隐私',
            onTap: () => _open(MangaSettingsPage(runtime: runtime, service: service, onClearData: _clear)),
          ),
          MangaSettingRow(
            label: '下载队列',
            icon: CampusIcons.download,
            summary: queue?.summary ?? '—',
            onTap: () => _open(MangaDownloadsPage(runtime: runtime, service: service)),
          ),
          MangaSettingRow(
            label: '分类管理',
            icon: CampusIcons.tags,
            summary: '${overview.categoryCounts.length} 个',
            onTap: () => _open(MangaCategoriesPage(service: service)),
          ),
          MangaSettingRow(
            label: '阅读统计',
            icon: CampusIcons.weekGrid,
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
            summary: _trackers == null ? '—' : _trackers == 0 ? '未绑定' : '已绑定 $_trackers 个',
            subtitle: mangaTrackerSummary,
            onTap: () => _open(MangaTrackersPage(runtime: runtime, service: service)),
          ),
          MangaSettingRow(
            label: 'WebDAV 加密同步',
            icon: CampusIcons.lock,
            summary: overview.syncConflict ? '待处理' : _shortTime(overview.lastSyncedAt, '未同步'),
            attention: overview.syncConflict,
            onTap: () => _open(MangaSyncPage(runtime: runtime, service: service)),
          ),
          MangaSettingRow(
            label: '导入与备份',
            icon: CampusIcons.exportLogs,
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
            summary: _maintenance == null ? '—' : _maintenance! ? '已开启' : '未开启',
            onTap: () => _open(MangaMaintenancePage(service: service)),
          ),
        ]),
        CampusSurface(
          margin: const EdgeInsets.only(top: CampusGap.medium),
          onTap: _clearing ? null : _clear,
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
    appBar: mangaAppBar(context, '更多', onBack: widget.onBack, incognito: widget.incognito),
    body: CampusScrollFade(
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
  );
}
