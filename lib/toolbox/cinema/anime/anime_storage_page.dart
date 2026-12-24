import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

class AnimeStoragePage extends StatelessWidget {
  const AnimeStoragePage({super.key, required this.service});

  final AnimeService service;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: const CampusModuleBar(title: Text('存储与缓存')),
    body: SafeArea(
      bottom: false,
      child: AnimeContent(
        width: AnimeWidth.list,
        child: CampusScrollFade(
          child: ListenableBuilder(
            listenable: service,
            // 清除会替换整个下载队列，旧的订阅和统计不能带到新工作区。
            builder: (context, _) =>
                _Usage(key: ValueKey((service, service.dataGeneration, service.ports.downloads)), service: service),
          ),
        ),
      ),
    ),
  );
}

class _Usage extends StatefulWidget {
  const _Usage({super.key, required this.service});

  final AnimeService service;

  @override
  State<_Usage> createState() => _UsageState();
}

class _UsageState extends State<_Usage> {
  AnimeService get _service => widget.service;
  late final int _generation;
  late final AnimeDownloadsPort? _queue = _service.ports.downloads;
  StreamSubscription<void>? _subscription;
  int? _offline;
  int? _covers;
  int? _residue;
  bool _unreadable = false;
  bool _counting = true;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    _generation = _service.dataGeneration;
    unawaited(_readQueue());
    unawaited(_readCovers());
  }

  @override
  void dispose() {
    unawaited(
      _subscription?.cancel().catchError((Object error, StackTrace stack) {
        campusLog('[AnimeStorage] action=cancel_subscription errorType=${error.runtimeType}\n$stack');
      }),
    );
    super.dispose();
  }

  bool get _current => mounted && _generation == _service.dataGeneration && identical(_queue, _service.ports.downloads);

  Future<void> _readQueue({bool retry = false}) async {
    final queue = _queue;
    if (queue == null) return;
    if (retry) {
      setState(() {
        _unreadable = false;
        _offline = null;
      });
    }
    try {
      await queue.downloadsReady(retry: retry);
      if (!_current) return;
      _subscription ??= queue.downloadChanges.listen((_) => _updateUsage(), onError: _failed);
      _updateUsage();
    } catch (error, stack) {
      _failed(error, stack);
    }
  }

  void _failed(Object error, StackTrace stack) {
    campusLog('[AnimeStorage] action=read_downloads errorType=${error.runtimeType}\n$stack');
    if (_current) setState(() => _unreadable = true);
  }

  void _updateUsage() {
    if (!_current || _queue == null) return;
    try {
      final next = _queue.downloadUsedBytes;
      if (next != _offline || _unreadable) {
        setState(() {
          _offline = next;
          _unreadable = false;
        });
      }
    } catch (error, stack) {
      _failed(error, stack);
    }
  }

  Future<void> _readCovers() async {
    if (!_counting) setState(() => _counting = true);
    try {
      _covers = await _service.coverCacheBytes();
    } catch (error, stack) {
      campusLog('[AnimeStorage] action=read_covers errorType=${error.runtimeType}\n$stack');
      _covers = null;
    } finally {
      if (mounted) setState(() => _counting = false);
    }
  }

  Future<void> _clearCovers() async {
    if (_service.busy || _clearing || _counting) return;
    if (_covers == null) return _readCovers();
    if (_covers == 0) {
      showCampusToast(context, '暂无图片缓存');
      return;
    }
    final confirmed = await showCampusConfirm(
      context,
      title: '清理图片缓存？',
      message: '只清理动漫封面。离线视频和普通影院海报会保留。',
      action: '清理',
      destructive: true,
    );
    if (!confirmed || !mounted || !_current || _service.busy) return;
    setState(() => _clearing = true);
    final ok = await _service.clearCoverCache();
    if (!mounted) return;
    showCampusToast(context, ok ? '已清理图片缓存' : '图片缓存清理失败');
    setState(() => _clearing = false);
    await _readCovers();
  }

  Future<void> _audit() async {
    if (_service.busy || _offline == null) return;
    // 逐集核验需要读取视频正文，只有用户点按检查才开始。
    await AnimeDownloadAuditSheet.show(
      context,
      _service,
      onScanned: (bytes) {
        if (_current) setState(() => _residue = bytes);
      },
    );
    _updateUsage();
  }

  Future<void> _downloads() async {
    await AnimeRoutes.downloads(context, _service);
    if (!_current) return;
    setState(() => _residue = null);
    _updateUsage();
    await _readCovers();
  }

  Widget _action(IconData icon, String label) => Tooltip(
    message: label,
    child: CampusIcon(icon, size: 20, color: CampusPalette.of(context).onSurfaceVariant),
  );

  @override
  Widget build(BuildContext context) => ListView(
    padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
    children: [
      if (_offline case final used? when !_unreadable) ...[
        AnimeDownloadUsage(service: _service, used: used),
        const SizedBox(height: CampusGap.medium),
      ],
      CampusSettingGroup(
        rows: [
          if (_queue != null)
            CampusSettingRow(
              title: '离线视频',
              icon: CampusIcons.video,
              status: _unreadable
                  ? '读不到离线目录'
                  : _offline == null
                  ? null
                  : animeBytes(_offline!),
              statusWarning: _unreadable,
              busy: _offline == null && !_unreadable,
              trailing: _unreadable ? _action(CampusIcons.sync, '重新读取离线目录') : null,
              onTap: _unreadable ? () => _readQueue(retry: true) : _downloads,
            ),
          CampusSettingRow(
            title: '图片缓存',
            icon: CampusIcons.images,
            status: _covers == null
                ? _counting
                      ? null
                      : '统计失败'
                : animeBytes(_covers!),
            statusWarning: !_counting && _covers == null,
            busy: _counting || _clearing,
            trailing: _covers == null ? _action(CampusIcons.sync, '重新统计') : _action(CampusIcons.delete, '清理图片缓存'),
            onTap: _service.busy ? null : _clearCovers,
          ),
          if (_queue != null && _offline != null && !_unreadable)
            CampusSettingRow(
              title: '损坏残留',
              icon: CampusIcons.shieldAlert,
              status: _residue == null ? null : animeBytes(_residue!),
              statusWarning: (_residue ?? 0) > 0,
              subtitle: '检查离线文件',
              onTap: _audit,
            ),
        ],
      ),
      const SizedBox(height: CampusGap.section),
      CampusSettingGroup(rows: [AnimeClearAllControl(service: _service)]),
    ],
  );
}
