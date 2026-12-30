import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_page.dart' show AnimeIncognitoControl;
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

class AnimeMoreView extends StatefulWidget {
  const AnimeMoreView({super.key, required this.service, this.host, this.onShowFollows, this.active = true});

  final AnimeService service;
  final AnimeSectionHost? host;
  final ValueChanged<AnimeFollowStatus?>? onShowFollows;
  final bool active;

  @override
  State<AnimeMoreView> createState() => _AnimeMoreViewState();
}

typedef _Status = ({String label, bool warning});
_Status _status(String label, {bool warning = false}) => (label: label, warning: warning);

class _AnimeMoreViewState extends State<AnimeMoreView> implements AnimeSectionHandle {
  final _scroll = ScrollController();
  AnimeUiPorts? _ports;
  AnimeUiPorts? _lastPorts;
  StreamSubscription<void>? _downloads;
  int? _frame;
  int _revision = 0;
  bool _current = false;
  bool _opening = false;
  String? _used;
  _Status? _download, _extensions, _bangumi, _webDav, _storage;

  AnimeService get service => widget.service;

  @override
  bool handleBack() => false;

  @override
  void scrollToTop() => animeScrollToTop(_scroll);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _current = ModalRoute.isCurrentOf(context) ?? true;
    _activate();
  }

  @override
  void didUpdateWidget(AnimeMoreView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _activate();
  }

  @override
  void dispose() {
    _stop();
    _scroll.dispose();
    super.dispose();
  }

  void _stop() {
    _revision++;
    if (_frame case final id?) {
      WidgetsBinding.instance.cancelFrameCallbackWithId(id);
    }
    _frame = null;
    unawaited(
      _downloads?.cancel().catchError((Object error, StackTrace stack) {
        campusLog('[AnimeMore] action=stop_downloads errorType=${error.runtimeType}\n$stack');
      }),
    );
    _downloads = null;
  }

  // 进入更多、从二级页返回或清库重绑时重读。下载进度不触发缓存统计或账号读取。
  void _activate() {
    final ports = widget.active && _current ? service.ports : null;
    if (ports == _ports) return;
    _stop();
    _ports = ports;
    if (ports == null) return;
    final revision = _revision;
    if (ports != _lastPorts) {
      _lastPorts = ports;
      _used = null;
      _download = _extensions = _bangumi = _webDav = _storage = null;
    }
    if (ports.downloads case final queue?) unawaited(_watch(queue, revision));
    void read(String action, Future<_Status> Function() load, ValueChanged<_Status> apply) {
      unawaited(_read(action, revision, load, apply));
    }

    if (ports.extensions case final extensions?) {
      read('extensions', () => _extensionSummary(extensions, revision), (value) => _extensions = value);
    }
    if (ports.tracking case final tracker?) {
      read('tracking', () async {
        final account = await tracker.trackingAccount();
        if (account == null) return _status('未绑定');
        if (account.needsReauth) return _status('需重新授权', warning: true);
        if (account.pending != null) return _status('1 项待处理', warning: true);
        final name = account.nickname.trim();
        return _status(name.isEmpty ? '已绑定' : name);
      }, (value) => _bangumi = value);
    }
    if (ports.webDav case final dav?) {
      read('webdav', () async {
        final rules = await dav.listPendingRestoredRules(limit: 1);
        if (rules.isNotEmpty) return _status('有规则待确认', warning: true);
        if (revision != _revision) return _status('');
        final profile = await dav.readWebDavProfile();
        return _status(profile.endpointUrl.isEmpty ? '未配置' : '已配置');
      }, (value) => _webDav = value);
    }
    read(
      'covers',
      () async => _status('图片 ${animeBytes(await service.coverCacheBytes())}'),
      (value) => _storage = value,
    );
  }

  Future<void> _read(String action, int revision, Future<_Status> Function() load, ValueChanged<_Status> apply) async {
    _Status status;
    try {
      status = await load();
    } catch (error, stack) {
      campusLog('[AnimeMore] action=$action errorType=${error.runtimeType}\n$stack');
      status = _status('读取失败', warning: true);
    }
    if (mounted && revision == _revision) setState(() => apply(status));
  }

  Future<_Status> _extensionSummary(AnimeExtensionsPort port, int revision) async {
    final items = await port.installedSources();
    if (items.isEmpty) return _status('未添加');
    final pending = items.where((item) => item.pending != null).length;
    if (pending > 0) return _status('$pending 个待确认', warning: true);
    // catalog 只读取本机签名目录。一个仓库的多条扩展合并比较，不联网检查更新。
    final versions = {for (final item in items) (item.repoId, item.id): item.current?.version ?? 0};
    var updates = 0;
    for (final id in items.map((item) => item.repoId).nonNulls.toSet()) {
      if (revision != _revision) break;
      try {
        for (final offer in await port.catalog(id)) {
          final version = versions[(id, offer.id)];
          if (version != null && offer.compatible && offer.version > version) {
            updates++;
          }
        }
      } catch (error, stack) {
        campusLog('[AnimeMore] action=catalog errorType=${error.runtimeType}\n$stack');
      }
    }
    if (updates > 0) return _status('$updates 个可更新');
    final enabled = items.where((item) => item.enabled && item.canEnable).length;
    return _status('$enabled 个已启用');
  }

  Future<void> _watch(AnimeDownloadsPort queue, int revision) async {
    try {
      await queue.downloadsReady();
      if (revision != _revision) return;
      _downloads = queue.downloadChanges.listen(
        (_) {
          // 批量命令逐集通知，每帧只取一份队列快照。
          _frame ??= WidgetsBinding.instance.scheduleFrameCallback((_) {
            _frame = null;
            if (revision == _revision) _updateDownloads(queue);
          });
        },
        onError: _downloadError,
        cancelOnError: true,
      );
      _updateDownloads(queue);
    } catch (error, stack) {
      if (revision == _revision) _downloadError(error, stack);
    }
  }

  void _downloadError(Object error, StackTrace stack) {
    campusLog('[AnimeMore] action=downloads errorType=${error.runtimeType}\n$stack');
    if (mounted && _ports != null) {
      setState(() => _download = _status('读取失败', warning: true));
    }
  }

  void _updateDownloads(AnimeDownloadsPort queue) {
    try {
      final used = animeBytes(queue.downloadUsedBytes);
      final tasks = queue.downloadTasks;
      final failed = tasks.where((task) => task.state == AnimeDownloadState.failed).length;
      final active = tasks
          .where((task) => task.state == AnimeDownloadState.running || task.state == AnimeDownloadState.queued)
          .length;
      final status = failed > 0
          ? _status('$failed 集失败', warning: true)
          : active > 0
          ? _status('正在下载 $active 集')
          : _status('$used / ${animeBytes(service.settings.offlineQuotaBytes)}');
      if (used != _used || status != _download) {
        setState(() {
          _used = used;
          _download = status;
        });
      }
    } catch (error, stack) {
      _downloadError(error, stack);
    }
  }

  Future<void> _openWidget() async {
    if (_opening) return;
    final ports = service.ports;
    setState(() => _opening = true);
    try {
      await ports.publishAnimeWidget?.call();
      if (!mounted || _ports != ports) return;
      final opened = await ports.openAnimeFormManager?.call();
      if (mounted && opened != true) showCampusToast(context, '请从系统卡片管理添加追番卡片');
    } catch (error, stack) {
      campusLog('[AnimeWidget] action=add errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '追番卡片更新失败，请重试');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Widget _metrics() {
    final stats = service.stats;
    return CampusMetrics(
      values: [
        ('在看', '${stats.watchingCount}', '${stats.watchingCount} 部'),
        ('追番', '${stats.followCount}', '${stats.followCount} 部'),
        ('已看集', '${stats.watchedEpisodes}', '${stats.watchedEpisodes} 集'),
        ('离线占用', _used ?? '—', null),
      ],
      onTap: (index) {
        switch (index) {
          case 0:
          case 1:
            if (widget.onShowFollows case final select?) {
              select(index == 0 ? AnimeFollowStatus.watching : null);
            } else {
              widget.host?.select(AnimeSection.follow);
            }
          case 2:
            widget.host?.select(AnimeSection.history);
          case 3:
            unawaited(AnimeRoutes.downloads(context, service));
        }
      },
    );
  }

  Widget _switches(BuildContext context) {
    final host = widget.host;
    Widget downloaded(bool value) => CampusSwitchTile(
      leading: CampusIcon(CampusIcons.download, color: CampusPalette.of(context).primary),
      title: const BalancedText('仅看已下载'),
      subtitle: const BalancedText('只影响追番和历史'),
      value: value,
      onChanged: host?.setOnlyDownloaded ?? service.setOnlyDownloaded,
    );
    return CampusGlassScope(
      mode: CampusGlassMode.off,
      capped: false,
      child: CampusSettingGroup(
        rows: [
          AnimeIncognitoControl(service: service),
          if (host == null)
            ListenableBuilder(listenable: service, builder: (_, _) => downloaded(service.onlyDownloaded))
          else
            ValueListenableBuilder(valueListenable: host.onlyDownloaded, builder: (_, value, _) => downloaded(value)),
        ],
      ),
    );
  }

  Widget _row(String title, IconData icon, _Status? status, Future<void> Function() open, {bool available = true}) =>
      CampusSettingRow(
        title: title,
        icon: icon,
        status: available ? status?.label : '未接入',
        statusWarning: status?.warning ?? false,
        onTap: open,
      );

  @override
  Widget build(BuildContext context) {
    final ports = service.ports;
    return Scaffold(
      appBar: CampusModuleBar(
        title: AnimeSectionTitle(host: widget.host),
        incognito: service.settings.incognito,
        actions: [
          CampusGlassCircleButton(
            label: '设置',
            size: 44,
            onPressed: () => AnimeRoutes.settings(context, service),
            icon: const CampusIcon(CampusIcons.settings),
          ),
        ],
      ),
      body: AnimeModeStrip(
        service: service,
        child: CampusScrollFade(
          bottom: MediaQuery.paddingOf(context).bottom,
          child: SafeArea(
            bottom: false,
            child: AnimeContent(
              width: AnimeWidth.list,
              child: ListView(
                controller: _scroll,
                padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                children: [
                  _metrics(),
                  const SizedBox(height: CampusGap.medium),
                  _switches(context),
                  const SizedBox(height: CampusGap.medium),
                  CampusSettingGroup(
                    rows: [
                      _row(
                        '离线下载',
                        CampusIcons.download,
                        _download,
                        () => AnimeRoutes.downloads(context, service),
                        available: ports.downloads != null,
                      ),
                      _row(
                        '扩展管理',
                        CampusIcons.puzzle,
                        _extensions,
                        () => AnimeRoutes.extensions(context, service),
                        available: ports.extensions != null,
                      ),
                    ],
                  ),
                  const SizedBox(height: CampusGap.medium),
                  CampusSettingGroup(
                    rows: [
                      _row(
                        'Bangumi',
                        CampusIcons.account,
                        _bangumi,
                        () => AnimeRoutes.sync(context, service),
                        available: ports.tracking != null,
                      ),
                      _row(
                        'WebDAV',
                        CampusIcons.sync,
                        _webDav,
                        () => AnimeRoutes.sync(context, service, tab: AnimeSyncTab.webDav),
                        available: ports.webDav != null,
                      ),
                    ],
                  ),
                  const SizedBox(height: CampusGap.medium),
                  CampusSettingGroup(
                    rows: [
                      _row('存储与缓存', CampusIcons.folder, _storage, () => AnimeRoutes.storage(context, service)),
                      if (campusIsOhos && ports.openAnimeFormManager != null)
                        CampusSettingRow(
                          title: '添加追番桌面卡片',
                          icon: CampusIcons.gridView,
                          status: service.settings.incognito ? '无痕中' : null,
                          busy: _opening,
                          onTap: _openWidget,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
