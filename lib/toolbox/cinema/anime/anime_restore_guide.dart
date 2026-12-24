import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_catalog.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

/// 同一工作区的追番与同步共用关闭状态和在途操作。只查本机，补全要用户主动发起。
class AnimeRestoreGuide extends StatefulWidget {
  const AnimeRestoreGuide({super.key, required this.service});

  final AnimeService service;

  static final _sessions = Expando<_RestoreSession>();
  static _RestoreSession _of(AnimeService service) => _sessions[service] ??= _RestoreSession();

  static void refresh(AnimeService service) => _sessions[service]?.refresh();

  /// 新快照不能沿用上一次的关闭状态或分页位置。
  static void restored(AnimeService service) => _of(service)
    ..hidden = false
    ..cursor = null
    ..refresh();

  static String? cursorOf(AnimeService service) => _of(service).cursor;
  static void hydrated(AnimeService service, String? nextCursor) => _of(service)
    ..cursor = nextCursor
    ..refresh();

  static ValueListenable<bool> activityOf(AnimeService service) => _of(service).running;

  @override
  State<AnimeRestoreGuide> createState() => _AnimeRestoreGuideState();
}

class _RestoreSession extends ChangeNotifier {
  final running = ValueNotifier(false);
  Completer<void>? cancel;
  bool hidden = false;
  String? cursor;

  void stop() {
    final current = cancel;
    if (current != null && !current.isCompleted) current.complete();
  }

  void close() {
    hidden = true;
    notifyListeners();
  }

  void refresh() => notifyListeners();
}

class _AnimeRestoreGuideState extends State<AnimeRestoreGuide> {
  AnimeService get _service => widget.service;
  _RestoreSession get _session => AnimeRestoreGuide._of(_service);
  int _revision = -1;
  int _read = 0;
  int _generation = 0;
  int _pending = 0;
  Completer<void>? _cancel;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  @override
  void didUpdateWidget(AnimeRestoreGuide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service == _service) return;
    _detach(oldWidget.service);
    _attach();
  }

  void _attach() {
    _generation = _service.dataGeneration;
    _revision = _service.followRevision;
    _service.addListener(_changed);
    _session.addListener(_refresh);
    _pending = 0;
    unawaited(_readPending());
  }

  void _detach(AnimeService service) {
    _read++;
    final session = AnimeRestoreGuide._of(service);
    if (_cancel != null && session.cancel == _cancel) session.stop();
    _cancel = null;
    service.removeListener(_changed);
    AnimeRestoreGuide._of(service).removeListener(_refresh);
  }

  @override
  void dispose() {
    _detach(_service);
    super.dispose();
  }

  void _changed() {
    if (_generation != _service.dataGeneration) {
      _read++;
      _session.stop();
      _generation = _service.dataGeneration;
      _pending = 0;
      _session
        ..hidden = false
        ..cursor = null;
    }
    if (_revision != _service.followRevision) {
      _revision = _service.followRevision;
      unawaited(_readPending());
    }
    setState(() {});
  }

  void _refresh() {
    setState(() {});
    unawaited(_readPending());
  }

  Future<void> _readPending() async {
    final ticket = ++_read;
    final port = _service.ports.webDav;
    if (port == null || _session.hidden) return;
    try {
      // 只要能提示去规则页即可，完整列表由规则页翻页。
      final rows = await port.listPendingRestoredRules(limit: 101);
      if (mounted && ticket == _read) setState(() => _pending = rows.length);
    } catch (error, stack) {
      campusLog('[AnimeRestore] action=read_pending errorType=${error.runtimeType}\n$stack');
    }
  }

  // 没有全库缺失计数端口。检查服务已经读出的条目，不把当前页命中数当作总数。
  bool get _needsDetails {
    if (_service.ports.detail == null) return false;
    if (_session.cursor != null) return true;
    bool missing(String id, AnimeSubject? subject) =>
        id.startsWith('bgm:') && (subject == null || subject.displayTitle == id);
    return _service.follows.any((row) => missing(row.subjectId, row.subject)) ||
        _service.watching.any((row) => missing(row.subjectId, row.subject)) ||
        _service.history.any((row) => missing(row.subjectId, row.subject)) ||
        _service.recentHistory.any((row) => missing(row.subjectId, row.subject));
  }

  Future<void> _hydrate() async {
    final service = _service;
    final generation = _generation;
    final session = _session;
    if (session.running.value || service.busy) return;
    final cancel = _cancel = Completer<void>();
    session.cancel = cancel;
    session.running.value = true;
    try {
      final result = await service.hydrateMissingSubjects(after: session.cursor ?? '', cancel: cancel.future);
      if (!mounted || service != _service || service.dataGeneration != generation) return;
      if (cancel.isCompleted) {
        showCampusToast(context, '已停止补全');
        return;
      }
      session.cursor = result.nextCursor;
      final missed = result.failed.isEmpty ? '' : '，${result.failed.length} 部未补全';
      final failure = result.failure?.message;
      showCampusToast(context, '已补全 ${result.updated} 部$missed${failure == null ? '' : '。$failure'}');
    } catch (error, stack) {
      if (!cancel.isCompleted) {
        campusLog('[AnimeRestore] action=hydrate errorType=${error.runtimeType}\n$stack');
      }
      if (!mounted || service != _service || service.dataGeneration != generation) return;
      showCampusToast(
        context,
        cancel.isCompleted
            ? '已停止补全'
            : error is AnimeCatalogFailure
            ? error.message
            : '资料未补全，检查联网后重试',
      );
    } finally {
      if (_cancel == cancel) _cancel = null;
      session.cancel = null;
      session.running.value = false;
    }
  }

  Future<void> _rules() async {
    final service = _service;
    await AnimeRoutes.extensions(context, service, tab: AnimeExtensionsTab.rules);
    if (mounted && service == _service) AnimeRestoreGuide.refresh(service);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _session.running,
    builder: (context, running, _) {
      final details = running || _needsDetails;
      if (_session.hidden || (!details && _pending == 0)) return const SizedBox.shrink();
      final palette = CampusPalette.of(context);
      final text = Theme.of(context).textTheme;
      final count = _pending > 100 ? '100+' : '$_pending';
      return CampusSurface(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.tight),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              spacing: CampusGap.small,
              children: [
                CampusIcon(CampusIcons.restore, color: palette.attentionText),
                Expanded(child: BalancedText('恢复后还需处理', style: text.titleMedium)),
                if (running)
                  const CampusProgressRing(size: 22, child: SizedBox.shrink())
                else
                  IconButton(tooltip: '关闭恢复向导', icon: const CampusIcon(CampusIcons.close), onPressed: _session.close),
              ],
            ),
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.tight,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (details)
                  FilledButton.tonalIcon(
                    onPressed: running
                        ? _session.stop
                        : _service.busy
                        ? null
                        : _hydrate,
                    icon: CampusIcon(running ? CampusIcons.stop : CampusIcons.sync),
                    label: Text(
                      running
                          ? '停止补全'
                          : _session.cursor == null
                          ? '补全资料'
                          : '继续补全',
                    ),
                  ),
                if (_pending > 0)
                  TextButton.icon(
                    onPressed: running || _service.busy ? null : _rules,
                    icon: const CampusIcon(CampusIcons.shieldAlert),
                    label: Text('查看待确认番源（$count）'),
                  ),
              ],
            ),
          ],
        ),
      );
    },
  );
}
