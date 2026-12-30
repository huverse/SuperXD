import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_catalog.dart' show MangaDetailBuilder;
import 'package:superxd/toolbox/manga/manga_extensions_page.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_search_progress.dart';
import 'package:superxd/toolbox/manga/manga_server_editor.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

bool mangaMigrationActive(BuildContext context, MangaService service) {
  final lifecycle = WidgetsBinding.instance.lifecycleState;
  return (lifecycle == null || lifecycle == AppLifecycleState.resumed) && ModalRoute.isCurrentOf(context) == true &&
      !service.applyingPrivacy && (!service.mangaPinEnabled || service.mangaUnlocked);
}

class MangaMigrationPage extends StatefulWidget {
  const MangaMigrationPage({
    super.key,
    required this.runtime,
    required this.service,
    required this.book,
    required this.detailBuilder,
    this.incognito = false,
    this.onRouteChanged,
  });

  final ToolboxRuntime runtime;
  final bool incognito;
  final ValueChanged<String>? onRouteChanged;
  final MangaService service;
  final MangaRecord book;
  final MangaDetailBuilder detailBuilder;

  @override
  State<MangaMigrationPage> createState() => _MangaMigrationPageState();
}

class _MangaMigrationPageState extends State<MangaMigrationPage> {
  late Future<List<MangaSourceDescriptor>> _sources = _load();
  String _instance = '';
  late final _query = TextEditingController(text: widget.book.title);
  final _comparisonScroll = ScrollController();
  final _hits = <String, MangaAggregateSearchHit>{};
  List<MangaMigrationCandidate>? _candidates;
  MangaMigrationCandidatePage? _batch;
  MangaAggregateSearchHit? _next;
  Completer<void>? _searchRequest, _previewRequest;
  String? _submitted;
  int? _verifyingAt;
  bool _linkPending = false;
  bool _stopped = false;
  bool _stale = false;
  bool _unknown = false;
  bool _restored = false;
  Timer? _cooldown;
  late int _restore, _extension;
  MangaMigrationCandidate? _candidate;
  MangaMigrationDiff? _diff;
  MangaMigrationResult? _result;
  MangaMigrationOptions _options = const MangaMigrationOptions();
  bool _busy = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _restore = widget.service.restoreRevision;
    _extension = widget.service.extensionRevision;
    widget.service.lockChanges.addListener(_locked);
    widget.service.addListener(_changed);
  }

  @override
  void dispose() {
    widget.service.removeListener(_changed);
    widget.service.lockChanges.removeListener(_locked);
    _cancelReads();
    _query.dispose();
    _comparisonScroll.dispose();
    super.dispose();
  }

  void _cancelReads() {
    _verifyingAt = null;
    _searchRequest?.complete();
    _searchRequest = null;
    _previewRequest?.complete();
    _previewRequest = null;
    _cooldown?.cancel();
  }

  // 独立 Activity 最多跨一次锁屏。只在主动验证期间保留原操作，重放开始即收回豁免。
  void _verifying(bool active) {
    _verifyingAt = active ? widget.service.lockRevision : null;
  }

  void _locked() {
    if (_saving || _unknown || _result != null) {
      _cancelReads();
      return;
    }
    final intent = _verifyingAt;
    setState(() {
      _diff = null;
      _resetSearch();
      if (intent == widget.service.lockRevision - 1) _verifyingAt = intent;
    });
  }

  // 旧预览和取消句柄已经销毁。只为刚通过验证的操作重建请求，不恢复其他组或旧的覆盖选项。
  void _resumeVerification(VoidCallback resume) {
    if (_verifyingAt == widget.service.lockRevision - 1) resume();
  }

  void _changed() {
    final service = widget.service;
    if (_restore == service.restoreRevision && _extension == service.extensionRevision) return;
    final restored = _restore != service.restoreRevision;
    _restore = service.restoreRevision;
    _extension = service.extensionRevision;
    if (restored) {
      setState(() {
        _restored = true;
        _diff = null;
        _unknown = false;
        _result = null;
        _resetSearch();
      });
      return;
    }
    if (_saving || _unknown || _result != null) return;
    _cancelReads();
    setState(() {
      if (_diff == null) {
        _reloadSources();
      } else {
        _stale = true;
      }
    });
  }

  bool get _active => mounted && !_restored && mangaMigrationActive(context, widget.service);

  MangaMigrationSessionPort? get _session => switch (widget.service.workspace) {
    MangaMigrationSessionPort session => session,
    _ => null,
  };

  Future<List<MangaSourceDescriptor>> _load() => readMangaData(() async {
    final sources = await widget.service.workspace.allSources();
    return sources.where((s) => s.enabled && s.sourceId != widget.book.data.source).toList();
  });

  Future<void> _run(Future<void> Function() action, {bool saving = false}) async {
    if (_busy || !_active) return;
    setState(() {
      _busy = true;
      _saving = saving;
    });
    try {
      await action();
      if (saving && mounted) widget.service.refresh();
    } catch (error, stack) {
      if (mounted && _active) {
        showMangaError(context, error, stack,
            message: _linkPending ? 'OPDS 目录入口待恢复，请稍后再核对' : mangaRemoteError(error, '迁源操作失败'));
      } else {
        campusLog('[Manga] action=migration errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _saving = false;
        });
      }
    }
  }

  Future<void> _configure({required bool extensions}) => _run(() async {
    _cancelReads();
    final service = widget.service;
    final runtime = widget.runtime;
    final incognito = widget.incognito;
    final onRouteChanged = widget.onRouteChanged;
    if (extensions) {
      final extensionsKey = GlobalKey<MangaExtensionsPageState>();
      void closeSelection() => extensionsKey.currentState?.closeSelection();
      final addServer = await Navigator.push(context, CampusPageRoute<bool>(
        name: 'MangaExtensionsPage',
        builder: (page) => StatefulBuilder(
          builder: (context, rebuild) {
            final selecting = extensionsKey.currentState?.selecting ?? false;
            return PopScope<bool>(
              canPop: !selecting,
              onPopInvokedWithResult: (popped, _) {
                if (!popped && selecting) closeSelection();
              },
              child: MangaEditingSwipe(
                onBack: selecting ? closeSelection : null,
                child: Scaffold(
                  appBar: selecting
                      ? extensionsKey.currentState!.selectionBar(page, onBack: closeSelection)
                      : mangaAppBar(page, '扩展管理', incognito: incognito, onBack: () => Navigator.pop(page)),
                  body: CampusScrollFade(
                    child: SafeArea(
                      bottom: false,
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 720),
                          child: MangaExtensionsPage(
                            key: extensionsKey,
                            detailBuilder: widget.detailBuilder,
                            runtime: runtime, service: service, controller: PrimaryScrollController.of(page),
                            incognito: incognito, onSources: () => Navigator.pop(page, true),
                            onRouteChanged: onRouteChanged,
                            onSelectionChanged: () => rebuild(() {}),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ));
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      if (addServer != true) {
        _reloadSources();
        return;
      }
    }
    final saved = await pushMangaPrivate<bool>(
      context, runtime.displayOrientation, MangaServerEditor(service: service, runtime: runtime),
    );
    if (!mounted) return;
    if (saved == true) showCampusToast(context, '图源已保存');
    _reloadSources();
  });

  void _reloadSources() {
    _resetSearch();
    _instance = '';
    _sources = _load();
  }

  void _resetSearch() {
    _cancelReads();
    _stopped = false;
    _submitted = null;
    _hits.clear();
    _batch = null;
    _next = null;
    _candidates = null;
    _candidate = null;
    _stale = false;
  }

  void _stop() {
    if (_searchRequest == null) return;
    setState(() {
      _searchRequest!.complete();
      _searchRequest = null;
      _stopped = true;
    });
  }

  void _scheduleRetry() {
    _cooldown?.cancel();
    final now = DateTime.now().toUtc();
    final deadlines = _hits.values.map((hit) => hit.retryAt).whereType<DateTime>().where((at) => at.isAfter(now)).toList()
      ..sort();
    if (deadlines.isNotEmpty) {
      _cooldown = Timer(deadlines.first.difference(now), () {
        if (mounted) setState(_scheduleRetry);
      });
    }
  }

  // 继续时只补未完成的图源。验证后也只替换该源的候选，不丢失其余搜索结果。
  Future<void> _search(List<MangaSourceDescriptor> sources, {bool resume = false, String? retry}) async {
    if (!_active || _busy) return;
    final partial = resume || retry != null;
    final text = _query.text.trim();
    if (!partial && text.isEmpty) {
      showCampusToast(context, '请输入书名');
      return;
    }
    FocusScope.of(context).unfocus();
    final request = Completer<void>();
    final targets = sources.where((s) => _instance.isEmpty || _instance == s.instanceId);
    final workspace = widget.service.workspace;
    final session = _session;
    setState(() {
      if (!partial) {
        _resetSearch();
        _submitted = text == widget.book.title ? null : text;
        _candidates = [];
      } else {
        _searchRequest?.complete();
        _hits.remove(retry);
        _next = null;
        _batch = null;
      }
      _stopped = false;
      _searchRequest = request;
    });
    bool current() => mounted && _searchRequest == request;
    void apply(String? id, List<MangaMigrationCandidate> items) {
      if (id == null) {
        _candidates = items.take(100).toList();
        return;
      }
      final merged = [..._candidates!.where((c) => c.source.instanceId != id), ...items]
        ..sort((a, b) => b.score.compareTo(a.score));
      _candidates = merged.take(100).toList();
    }
    try {
      final ids = partial
          ? [for (final s in targets) if (s.instanceId == retry || resume && !_hits.containsKey(s.instanceId)) s.instanceId]
          : <String?>[_instance.isEmpty ? null : _instance];
      for (final id in ids) {
        if (!current()) return;
        try {
          final items = session != null
              ? await session.searchMigration(
                  widget.book.id,
                  instanceId: id,
                  query: _submitted,
                  cancel: request.future,
                  onResult: (hit, candidates) {
                    if (!current()) return;
                    setState(() {
                      _hits[hit.source.instanceId] = hit;
                      apply(id, candidates);
                      _scheduleRetry();
                    });
                  },
                )
              : await workspace.findMigrationCandidates(widget.book.id, instanceId: id);
          if (!current()) return;
          setState(() => apply(id, items));
        } catch (error, stack) {
          if (!current()) return;
          if (id == null ? _hits.isEmpty : !_hits.containsKey(id)) rethrow;
          // 全部失败时网关同时交付分源原因和整轮失败，界面保留可操作的分源状态。
          campusLog('[Manga] action=migrationSearch errorType=${error.runtimeType}\n$stack');
        }
      }
    } catch (error, stack) {
      if (!current()) return;
      if (_hits.isEmpty) _candidates = null;
      if (mounted && _active) showMangaError(context, error, stack, message: mangaRemoteError(error, '搜索失败'));
    } finally {
      if (current()) setState(() => _searchRequest = null);
    }
  }

  // 只持有首批和一个单源续页。切换图源沿用该源首批回执，不用编辑框中的新草稿。
  Future<void> _continue(MangaAggregateSearchHit hit) async {
    if (!_active || _busy || _searchRequest != null ||
        (_hits[hit.source.instanceId] != hit && _batch?.hit != hit)) {
      return;
    }
    if (widget.service.workspace case MangaMigrationContinuationPort port) {
      var request = Completer<void>();
      setState(() {
        _searchRequest = request;
        _next = hit;
        _stopped = false;
      });
      try {
        final page = await mangaManualRead(
          context,
          MangaInteraction(
            () => widget.service, hit.source.instanceId, source: hit.source, matches: () => _searchRequest == request,
          ),
          widget.runtime.displayOrientation, () => port.continueMigrationSearch(hit, cancel: request.future),
          onVerifying: _verifying,
          onUnlocked: () => _resumeVerification(() {
            _searchRequest = request = Completer<void>();
            _next = hit;
            _candidates = [];
          }),
        );
        if (_searchRequest != request || !_active) return;
        _batch = page;
      } catch (error, stack) {
        if (mounted && _active && _searchRequest == request) {
          showMangaError(context, error, stack, message: mangaRemoteError(error, '读取候选失败'));
        }
      } finally {
        if (mounted && _searchRequest == request) {
          setState(() {
            _searchRequest = null;
            _next = null;
          });
        }
      }
    }
  }

  Future<void> _verify(List<MangaSourceDescriptor> sources, MangaAggregateSearchHit hit) async {
    final challenge = hit.challenge!;
    final id = hit.source.instanceId;
    final access = MangaInteraction(() => widget.service, id, source: hit.source, matches: () => _hits[id] == hit);
    final submitted = _submitted;
    _verifying(true);
    try {
      if (!await confirmMangaInteraction(context, access, widget.runtime.displayOrientation, challenge,
          onUnlocked: () => _resumeVerification(() {
            _hits[id] = hit;
            _candidates = [];
            _submitted = submitted;
          })) ||
          !mounted || !access.current(context)) {
        return;
      }
    } finally {
      _verifying(false);
    }
    await challenge.retry(() => _search(sources, retry: id));
  }

  Future<void> _preview(MangaMigrationCandidate candidate) => _run(() async {
    if ((_batch?.candidates ?? _candidates)?.contains(candidate) != true) return;
    _stop();
    _candidate = candidate;
    var request = _previewRequest = Completer<void>();
    final session = _session;
    final service = widget.service;
    MangaChallengeSession? temporary;
    Future<MangaMigrationDiff> read() {
      final lock = service.lockRevision;
      final restore = service.restoreRevision, extension = service.extensionRevision;
      bool authorized() => mounted && identical(service, widget.service) && _previewRequest == request &&
          service.lockRevision == lock && service.restoreRevision == restore && service.extensionRevision == extension;
      return session != null
          ? session.previewMigration(widget.book.id, candidate, cancel: request.future,
              session: temporary, authorized: authorized)
          : service.workspace.previewMigration(widget.book.id, candidate);
    }
    final MangaMigrationDiff preview;
    try {
      preview = await mangaManualRead(
        context,
        MangaInteraction(
          () => widget.service, candidate.source.instanceId, source: candidate.source,
          matches: () => _previewRequest == request,
        ),
        widget.runtime.displayOrientation, read,
        stageSession: (value) => temporary = value, onVerifying: _verifying,
        onUnlocked: () => _resumeVerification(() {
          _previewRequest = request = Completer<void>();
          _candidate = candidate;
        }),
      );
    } finally {
      temporary = null;
    }
    if (_previewRequest != request || !_active) return;
    _stale = false;
    _diff = preview;
    // [人工决策-2026-12-30 18:43:05] 目标已有笔记或自定义封面时，该项默认关闭，重新预览也重新核对。
    _options = MangaMigrationOptions(
      progress: preview.progressCount > 0,
      categories: preview.newCategoryCount > 0,
      notes: preview.hasOriginalNotes && !preview.hasExistingNotes,
      cover: preview.hasOriginalCustomCover && !preview.hasExistingCustomCover,
      trackers: preview.newTrackerCount > 0,
      keepOriginal: widget.book.favorite,
    );
    if (_comparisonScroll.hasClients) _comparisonScroll.jumpTo(0);
  });

  String _title(MangaMigrationDiff diff) => diff.targetTitle.isNotEmpty ? diff.targetTitle : _candidate!.item.title;

  List<String> _overwrites(MangaMigrationDiff diff) => [
    if (_options.notes && diff.hasExistingNotes) '笔记',
    if (_options.cover && diff.hasExistingCustomCover) '自定义封面',
  ];

  Future<void> _migrate(MangaMigrationDiff diff) async {
    if (_busy || !_active || diff != _diff || _stale || _unknown || _result != null) return;
    final selected = _candidate!;
    final options = _options;
    final overwrite = _overwrites(diff);
    final approved = await showCampusConfirm(
      context,
      title: diff.lowConfidenceWarning ? '低置信，仍要迁源？' : '确认迁源？',
      message: [
        '目标为「${selected.source.name}」的《${_title(diff)}》。',
        if (diff.lowConfidenceWarning) '可能是不同作品，进度与书签可能对应错误。',
        for (final item in overwrite) '将覆盖目标书的$item',
        if (widget.book.favorite) options.keepOriginal ? '原书保留。' : '原书将移出书架，保留记录和文件。',
      ].join('\n'),
      action: '确认迁源',
      destructive: overwrite.isNotEmpty || diff.lowConfidenceWarning || !options.keepOriginal,
    );
    if (!approved || !_active || _diff != diff || _stale || options != _options) return;
    await _run(() async {
      try {
        _result = await widget.service.workspace.executeMigration(diff, options);
      } catch (error, stack) {
        campusLog('[Manga] action=executeMigration errorType=${error.runtimeType}\n$stack');
        _stale = error is MangaRemoteException && error.code == MangaErrorCode.conflict;
        _unknown = !_stale;
        _linkPending = error is MangaRemoteException && error.code == MangaErrorCode.writeUnknown &&
            selected.source.remoteKind == MangaRemoteKind.opds;
        if (_stale && _previewRequest == null) {
          _diff = null;
          _resetSearch();
        }
        if (mounted && _comparisonScroll.hasClients) _comparisonScroll.jumpTo(0);
      }
    }, saving: true);
  }

  Future<void> _check(MangaMigrationDiff diff) => _run(() async {
    if (!_unknown || _diff != diff) return;
    final workspace = widget.service.workspace;
    if (_result case final undo?) {
      final history = await workspace.migrationHistory();
      if (!mounted || !_active) return;
      if (!history.any((entry) => entry.migrationId == undo.migrationId)) {
        showCampusToast(context, '迁移记录已移除，请核对书架');
        Navigator.pop(context);
        return;
      }
    } else {
      final session = _session;
      if (session == null) {
        showCampusToast(context, '请返回最近迁移核对记录');
        return;
      }
      try {
        _result = await session.checkMigrationResult(diff);
      } on MangaRemoteException catch (error) {
        if (error.code == MangaErrorCode.writeUnknown && _candidate?.source.remoteKind == MangaRemoteKind.opds) {
          _linkPending = true;
        }
        rethrow;
      }
      _linkPending = false;
      _stale = _result == null;
    }
    _unknown = false;
  }, saving: true);

  Future<void> _undo(MangaMigrationResult result) async {
    if (!_active || _busy || _unknown || result != _result) return;
    final service = widget.service;
    final lock = service.lockRevision;
    final restore = service.restoreRevision;
    final agreed = await showCampusConfirm(
      context,
      title: '撤销迁移？',
      message: '撤销迁移到《${_title(_diff!)}》的改动，保留后续修改。',
      action: '确认撤销',
      destructive: true,
    );
    if (!agreed || !_active || lock != service.lockRevision || restore != service.restoreRevision) return;
    await _run(() async {
      try {
        final kept = await service.workspace.rollbackMigration(result.migrationId);
        if (!mounted || !_active) return;
        showCampusToast(context, mangaUndoMessage(kept));
        Navigator.pop(context);
      } catch (error, stack) {
        if (error is MangaRemoteException && error.code == MangaErrorCode.conflict) {
          if (mounted && _active) showMangaError(context, error, stack, message: '请先撤销后续迁移');
          return;
        }
        campusLog('[Manga] action=undoMigration errorType=${error.runtimeType}\n$stack');
        _unknown = true;
      }
    }, saving: true);
  }

  Widget _confidence(MangaMigrationConfidence confidence) => switch (confidence) {
    MangaMigrationConfidence.high => const EndpointTag('高置信'),
    MangaMigrationConfidence.medium => const EndpointTag('中置信'),
    MangaMigrationConfidence.low => EndpointStatusPill(
      '低置信', tone: CampusPalette.of(context).attentionText, icon: CampusIcons.warning,
    ),
  };

  Widget _criteria(List<MangaSourceDescriptor> sources) => CampusSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(widget.book.title, style: Theme.of(context).textTheme.titleMedium),
        Text(widget.book.sourceName),
        SizedBox(height: campusFieldGap(context)),
        if (sources.every((s) => s.sourceId.isLocal)) ...[
          Text(sources.isEmpty ? '请先添加远端图源或启用其他扩展' : '当前只能迁移到本地图源'),
          const SizedBox(height: CampusGap.medium),
          mangaAction('添加自托管服务器', CampusIcons.web, _busy ? null : () => _configure(extensions: false)),
          const SizedBox(height: CampusGap.small),
          mangaAction('前往扩展管理', CampusIcons.puzzle, _busy ? null : () => _configure(extensions: true)),
          if (sources.isNotEmpty) SizedBox(height: campusFieldGap(context)),
        ],
        if (sources.isNotEmpty) ...[
          CampusMenuField<String>(
            label: '目标图源',
            value: _instance,
            items: [
              const CampusMenuItem(value: '', label: '全部可用图源'),
              for (final source in sources) CampusMenuItem(value: source.instanceId, label: source.name),
            ],
            onChanged: _busy ? null : (value) => setState(() {
              _instance = value;
              _resetSearch();
            }),
          ),
          const SizedBox(height: CampusGap.medium),
          if (_session != null) ...[
            CampusSearchField(
              controller: _query, hint: '搜索漫画', enabled: !_busy,
              enableIMEPersonalizedLearning: !widget.incognito && !widget.service.confirmedIncognito,
              onSubmitted: (_) => _search(sources),
            ),
            const SizedBox(height: CampusGap.small),
          ],
          mangaAction('按书名搜索', CampusIcons.search, _busy ? null : () => _search(sources), primary: true),
          if (_candidates?.isEmpty == true && _searchRequest == null && !_stopped && !_hits.values.any((h) => h.error != null))
            const Text('未找到候选书目'),
        ],
      ],
    ),
  );

  Widget _cover(double width, String? path, {String? instanceId, MangaRemoteCoverRef? remote}) => SizedBox(
    width: width, height: width * 1.5,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(CampusGap.tight),
      child: MangaRemoteCover(
        service: widget.service, instanceId: instanceId, localPath: path, remote: remote,
        cacheScope: this, paused: _stopped && _diff == null,
      ),
    ),
  );

  Widget _row(MangaMigrationCandidate candidate) {
    final item = candidate.item;
    final source = candidate.source;
    return CampusSurface(
      key: ValueKey((source.instanceId, item.id)),
      margin: const EdgeInsets.only(top: CampusGap.small),
      onTap: _busy ? null : () => _preview(candidate),
      child: Row(
        spacing: CampusGap.small,
        children: [
          _cover(40, item.coverPath, instanceId: source.instanceId, remote: item.cover),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CampusGap.tight,
              children: [
                Text(item.title, style: Theme.of(context).textTheme.titleMedium),
                DotSeparatedText(
                  [source.name, if (item.chapterCount case final count?) '$count章', ?item.author].join(' · '),
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                _confidence(candidate.confidence),
              ],
            ),
          ),
          if (_busy && _candidate == candidate) const CampusLoader(size: 20) else const CampusIcon(CampusIcons.next),
        ],
      ),
    );
  }

  Widget _failure(List<MangaSourceDescriptor> sources, MangaAggregateSearchHit hit) {
    final retryAt = hit.retryAt;
    final message = retryAt != null ? mangaRetryMessage(retryAt) : mangaSourceError(hit.error!, '搜索失败');
    final wait = retryAt?.isAfter(DateTime.now().toUtc()) == true || _busy || _searchRequest != null;
    return CampusSurface(
      margin: const EdgeInsets.only(top: CampusGap.small),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(hit.source.name, style: Theme.of(context).textTheme.titleMedium),
        BalancedText(message),
        if (hit.challenge != null)
          mangaAction('进行验证', CampusIcons.shieldAlert, wait ? null : () => _verify(sources, hit))
        else
          mangaAction('重试', CampusIcons.sync, wait ? null : () => _search(sources, retry: hit.source.instanceId)),
      ]),
    );
  }

  Widget _choose(List<MangaSourceDescriptor> sources) {
    final page = _batch;
    final entries = page?.candidates ?? _candidates;
    final failures = _hits.values.where((hit) => hit.error != null).toList();
    final total = _instance.isEmpty ? sources.length : 1;
    final found = _hits.isEmpty
        ? entries?.map((c) => c.source.instanceId).toSet().length ?? 0
        : _hits.values.where((hit) => hit.items.isNotEmpty).length;
    final next = _next;
    final idle = _searchRequest == null && !_busy;
    final links = <Widget>[];
    if (_candidates != null && widget.service.workspace is MangaMigrationContinuationPort) {
      final shown = <String, int>{};
      for (final candidate in _candidates!) {
        final id = candidate.source.instanceId;
        shown[id] = (shown[id] ?? 0) + 1;
      }
      for (final source in sources) {
        final id = source.instanceId;
        final current = page?.hit.source.instanceId == id;
        final hit = current ? page!.hit : _hits[id];
        if (hit == null || hit.error != null) continue;
        if (!current && _instance.isEmpty && hit.items.length > (shown[id] ?? 0)) {
          links.add(mangaAction('仅查${source.name}', CampusIcons.search, !idle ? null : () {
            _instance = id;
            _query.text = _submitted ?? widget.book.title;
            unawaited(_search(sources));
          }));
        }
        if (hit.hasMore) {
          links.add(mangaAction('继续查找 · ${source.name}', CampusIcons.next,
              idle ? () => _continue(hit) : null, busy: _searchRequest != null && hit == next));
        }
      }
    }
    return Column(children: [
      if (entries != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
          child: MangaSearchProgress(
            completed: next == null ? _hits.length : 0, total: next == null ? total : 1, withResults: found,
            onStop: _searchRequest != null ? _stop : null,
            onResume: _stopped ? () => next != null ? _continue(next) : _search(sources, resume: true) : null,
            doneLabel: page != null ? '${page.hit.source.name} · 本批${entries.length}本'
                : failures.isEmpty ? null : '$total个图源 · $found个有结果 · ${failures.length}个失败',
          ),
        ),
      if (page != null)
        mangaAction('回到首批', CampusIcons.back, !idle ? null : () => setState(() {
          _batch = null;
          _stopped = false;
          _next = null;
        })),
      Expanded(
        child: ListView.builder(
          key: page == null ? const PageStorageKey('migration-search') : ObjectKey(page.hit),
          padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
          itemCount: 1 + failures.length + (entries?.length ?? 0) + links.length,
          itemBuilder: (_, index) {
            if (index == 0) return _criteria(sources);
            if (index <= failures.length) return _failure(sources, failures[index - 1]);
            final row = index - failures.length - 1;
            return row < entries!.length ? _row(entries[row]) : links[row - entries.length];
          },
        ),
      ),
    ]);
  }

  Widget _books(MangaMigrationDiff diff) => LayoutBuilder(builder: (context, box) {
    final book = widget.book;
    final candidate = _candidate!;
    final text = Theme.of(context).textTheme.bodyMedium!;
    final stacked = box.maxWidth < 280 || MediaQuery.textScalerOf(context).scale(14) >= 14 * 1.6;
    Widget bookCard(String label, Widget cover, String title, String source, int count, String? author) =>
        Column(spacing: CampusGap.tight, children: [
          Text(label, style: text),
          cover,
          Text(title, style: text.copyWith(fontWeight: FontWeight.w600),
              textAlign: TextAlign.center, maxLines: 3, overflow: TextOverflow.ellipsis),
          if (author != null && author.isNotEmpty) BalancedText(author, style: text, textAlign: TextAlign.center),
          BalancedText(source, style: text, textAlign: TextAlign.center),
          Text('$count章', style: text),
        ]);
    final before = bookCard('原书', _cover(72, diff.originalCoverPath ?? book.coverPath),
        book.title, book.sourceName, diff.originalChapterCount, book.data.author);
    final after = bookCard(
      '目标书',
      _cover(72, diff.coverPath ?? candidate.item.coverPath,
          instanceId: candidate.source.instanceId, remote: diff.cover ?? candidate.item.cover),
      _title(diff), candidate.source.name, diff.chapterCount, diff.author,
    );
    if (stacked) {
      return Column(spacing: CampusGap.small, children: [
        before, const CampusIcon(CampusIcons.arrowDown, size: 20), after,
      ]);
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(child: before),
      const SizedBox(
        width: 32, height: 156,
        child: Center(child: RotatedBox(quarterTurns: -1, child: CampusIcon(CampusIcons.arrowDown, size: 20))),
      ),
      Expanded(child: after),
    ]);
  });

  Future<void> _chapters(MangaMigrationDiff diff) => showCampusSheet<void>(
    context: context,
    builder: (sheet) => MangaSheet(
      title: '章节对应',
      child: ListView.builder(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
        itemCount: diff.matches.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Padding(
              padding: const EdgeInsets.only(bottom: CampusGap.small),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                for (final reason in diff.reasons) BalancedText(reason),
                if (diff.matches.isEmpty) const Text('没有可匹配的章节'),
              ]),
            );
          }
          final match = diff.matches[index - 1];
          final chapter = '第${match.number.toString().replaceFirst(RegExp(r'\.0$'), '')}章';
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: CampusGap.small),
            child: Row(spacing: CampusGap.small, children: [
              Expanded(child: BalancedText(match.originalName.isEmpty ? chapter : match.originalName)),
              const CampusIcon(CampusIcons.next, size: 20),
              Expanded(child: BalancedText(match.targetName.isEmpty ? chapter : match.targetName)),
            ]),
          );
        },
      ),
    ),
  );

  Widget _toggle(String label, bool value, Widget impact, MangaMigrationOptions Function(bool)? update) {
    final subtitle = DefaultTextStyle(style: Theme.of(context).textTheme.bodyMedium!, child: impact);
    if (_busy || _stale || update == null) {
      return ListTile(
        enabled: false, contentPadding: EdgeInsets.zero,
        title: Text(label), subtitle: subtitle,
        trailing: Switch.adaptive(value: value, onChanged: null),
      );
    }
    return CampusSwitchTile(
      contentPadding: EdgeInsets.zero, title: Text(label), subtitle: subtitle, value: value,
      onChanged: (next) {
        if (!_busy && !_stale) setState(() => _options = update(next));
      },
    );
  }

  Widget _optionsList(MangaMigrationDiff diff) {
    final palette = CampusPalette.of(context);
    Widget impact(bool available, bool existing, String missing, {bool cover = false}) {
      if (!available) return Text(missing);
      if (!existing) return const BalancedText('目标为空，直接写入');
      return Wrap(spacing: CampusGap.small, runSpacing: CampusGap.tight, crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          EndpointStatusPill('将覆盖', tone: palette.danger, icon: CampusIcons.warning),
          if (cover) ...[
            Semantics(label: '原书封面', child: _cover(32, diff.originalCoverPath ?? widget.book.coverPath)),
            Semantics(label: '目标原封面', child: _cover(32, diff.coverPath)),
          ],
        ],
      );
    }
    final progress = diff.progressCount == 0 ? '没有可更新的进度或书签' : '更新${diff.progressCount}章';
    return Column(children: [
      _toggle('进度与书签', _options.progress,
          BalancedText(diff.duplicateNumberCount > 0 ? '$progress，跳过${diff.duplicateNumberCount}章重号' : progress),
          diff.progressCount > 0 ? (v) => _options.copyWith(progress: v) : null),
      _toggle('分类', _options.categories, Text(diff.newCategoryCount > 0 ? '新增${diff.newCategoryCount}' : '没有新增'),
          diff.newCategoryCount > 0 ? (v) => _options.copyWith(categories: v) : null),
      _toggle('笔记', _options.notes, impact(diff.hasOriginalNotes, diff.hasExistingNotes, '原书没有笔记'),
          diff.hasOriginalNotes ? (v) => _options.copyWith(notes: v) : null),
      _toggle('自定义封面', _options.cover, impact(diff.hasOriginalCustomCover, diff.hasExistingCustomCover,
          '原书没有自定义封面', cover: true), diff.hasOriginalCustomCover ? (v) => _options.copyWith(cover: v) : null),
      _toggle('追踪记录', _options.trackers, BalancedText(diff.newTrackerCount + diff.retainedTrackerCount == 0
          ? '没有追踪记录' : '新增${diff.newTrackerCount}，保留${diff.retainedTrackerCount}'),
          diff.newTrackerCount > 0 ? (v) => _options.copyWith(trackers: v) : null),
      _toggle('保留原书收藏', _options.keepOriginal, !widget.book.favorite ? const Text('原书未收藏')
          : _options.keepOriginal ? const Text('原书留在书架')
          : Row(spacing: CampusGap.tight, children: [
              CampusIcon(CampusIcons.warning, color: palette.attentionText, size: 16),
              const Expanded(child: BalancedText('原书移出书架，文件保留')),
            ]),
          widget.book.favorite ? (v) => _options.copyWith(keepOriginal: v) : null),
    ]);
  }

  Widget _bottom(MangaMigrationDiff diff) {
    final destructive = _overwrites(diff).isNotEmpty;
    final compact = ButtonStyle(
      padding: const WidgetStatePropertyAll(EdgeInsets.all(CampusGap.small)),
      minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
      textStyle: WidgetStatePropertyAll(Theme.of(context).textTheme.bodyMedium!.copyWith(fontWeight: FontWeight.w600)),
    );
    final back = OutlinedButton.icon(
      style: compact, icon: const CampusIcon(CampusIcons.previous, size: 20), label: const Text('重选'),
      onPressed: _busy ? null : () => setState(() {
        _cancelReads();
        _diff = null;
        _candidate = null;
        if (_stale) _reloadSources();
      }),
    );
    final commit = FilledButton.icon(
      style: (destructive ? campusDestructive : campusProminent).merge(compact),
      icon: _saving ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.swapDevice, size: 20),
      label: Text(_saving ? '正在迁移' : '迁移到此书'),
      onPressed: _busy || _stale ? null : () => _migrate(diff),
    );
    return CampusToastAnchor(
      child: Padding(
        padding: campusScrollPadding(context, const EdgeInsets.symmetric(
          horizontal: CampusGap.large, vertical: CampusGap.small,
        )),
        child: LayoutBuilder(builder: (context, box) {
          final style = compact.textStyle!.resolve({})!.copyWith(inherit: false);
          if (campusTextWidth(context, '迁移到此书', style: style) + 44 > (box.maxWidth - 8) / 2) {
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: CampusGap.tight, children: [back, commit]);
          }
          return Row(spacing: CampusGap.small, children: [Expanded(child: back), Expanded(child: commit)]);
        }),
      ),
    );
  }

  Widget _comparison(MangaMigrationDiff diff) {
    final candidate = _candidate!;
    final mismatch = _title(diff) != candidate.item.title;
    final warnings = [
      if (_stale) '书目已变化',
      if (mismatch) '目标书名与搜索结果不同\n搜索时为《${candidate.item.title}》，实际为《${_title(diff)}》',
      if (diff.lowConfidenceWarning) '可能是不同作品，请核对书名与话号',
    ];
    return Column(children: [
      Expanded(
        child: SingleChildScrollView(
          controller: _comparisonScroll, padding: const EdgeInsets.all(CampusGap.large),
          child: CampusSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: CampusGap.medium,
              children: [
                _books(diff),
                if (warnings.isNotEmpty) MangaMigrationWarning(
                  reasons: warnings.take(2).toList(),
                  action: _stale ? mangaAction('重新预览', CampusIcons.sync, _busy ? null : () => _preview(candidate),
                      busy: _busy) : null,
                ),
                Wrap(spacing: CampusGap.small, runSpacing: CampusGap.tight, crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _confidence(diff.confidence),
                    Text('标题相似度 ${(diff.titleSimilarity * 100).round()}%'),
                    if (diff.previewSnapshotRevision.isEmpty) for (final reason in diff.reasons) EndpointTag(reason),
                  ],
                ),
                DotSeparatedText('匹配${diff.matchedCount}章 · ${diff.unmatchedCount}章未匹配 · ${diff.duplicateNumberCount}章重号'),
                TextButton.icon(
                  iconAlignment: IconAlignment.end, icon: const CampusIcon(CampusIcons.next, size: 20),
                  label: const Text('查看章节对应'), onPressed: _busy ? null : () => _chapters(diff),
                ),
                _optionsList(diff),
              ],
            ),
          ),
        ),
      ),
      _bottom(diff),
    ]);
  }

  Widget _outcome(MangaMigrationDiff diff) {
    final result = _result;
    return ListView(
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
      children: [
        CampusSurface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: CampusGap.small,
            children: [
              if (result == null || _unknown) ...[
                Text(_linkPending ? 'OPDS 目录入口待恢复' : result == null ? '迁移结果待核对' : '撤销结果待核对'),
                FilledButton.icon(
                  style: campusProminent, icon: _busy ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.sync),
                  label: const Text('核对结果'), onPressed: _busy ? null : () => _check(diff),
                ),
              ] else ...[
                BalancedText('已迁移到《${_title(diff)}》', style: Theme.of(context).textTheme.titleMedium),
                FilledButton.icon(
                  style: campusProminent, icon: const CampusIcon(CampusIcons.course), label: const Text('打开目标书'),
                  onPressed: _busy ? null : () => Navigator.push(context, CampusPageRoute<void>(
                    builder: (_) => widget.detailBuilder(
                      runtime: widget.runtime, service: widget.service, mangaId: result.targetId,
                    ),
                  )),
                ),
                mangaAction('撤销', CampusIcons.undo, _busy ? null : () => _undo(result), busy: _busy),
                mangaAction('完成', CampusIcons.check, _busy ? null : () => Navigator.pop(context)),
              ],
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => MangaToolPage(
    title: '迁移', future: _sources, saving: _saving,
    retry: () => setState(() {
      _sources = _load();
    }),
    content: (sources) {
      if (_restored) return const Center(child: Text('书库已恢复，请返回重新选书'));
      final diff = _diff;
      if (diff == null) return _choose(sources);
      return _unknown || _result != null ? _outcome(diff) : _comparison(diff);
    },
  );
}

String mangaUndoMessage(int kept) =>
    kept == 0 ? '已撤销迁移' : '已撤销迁移，保留了 $kept 条已修改或无法核实的追踪绑定';

class MangaMigrationWarning extends StatelessWidget {
  const MangaMigrationWarning({super.key, required this.reasons, this.action});
  final List<String> reasons;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.onSurface);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Color.alphaBlend(p.attention.withValues(alpha: .14), p.surface),
        borderRadius: BorderRadius.circular(CampusGap.medium),
      ),
      child: Padding(
        padding: const EdgeInsets.all(CampusGap.medium),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: CampusGap.small,
          children: [
            CampusIcon(CampusIcons.warning, color: p.attentionText, size: 20),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: CampusGap.tight,
                children: [
                  for (final reason in reasons)
                    for (final line in reason.split('\n')) BalancedText(line, style: style),
                  ?action,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
