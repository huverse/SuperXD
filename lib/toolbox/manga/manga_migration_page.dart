import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_extensions_page.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_server_editor.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaMigrationPage extends StatefulWidget {
  const MangaMigrationPage({
    super.key,
    required this.runtime,
    required this.service,
    required this.book,
    this.incognito = false,
    this.onRouteChanged,
  });

  final ToolboxRuntime runtime;
  final bool incognito;
  final ValueChanged<String>? onRouteChanged;
  final MangaService service;
  final MangaRecord book;

  @override
  State<MangaMigrationPage> createState() => _MangaMigrationPageState();
}

class _MangaMigrationPageState extends State<MangaMigrationPage> {
  late Future<List<MangaSourceDescriptor>> _sources = _load();
  String _instance = '';
  List<MangaMigrationCandidate>? _candidates;
  MangaMigrationCandidate? _candidate;
  MangaMigrationDiff? _diff;
  MangaMigrationResult? _result;
  MangaMigrationOptions _options = const MangaMigrationOptions();
  bool _busy = false;
  bool _saving = false;

  Future<List<MangaSourceDescriptor>> _load() => readMangaData(() async {
    final sources = await widget.service.workspace.allSources();
    return sources.where((s) => s.enabled && s.sourceId != widget.book.data.source).toList();
  });

  Future<void> _run(Future<void> Function() action, {bool saving = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _saving = saving;
    });
    try {
      await action();
      if (saving && mounted) widget.service.refresh();
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '迁源操作失败'));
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
    _instance = '';
    _candidates = null;
    _candidate = null;
    _sources = _load();
  }

  Future<void> _search() => _run(() async {
    _candidate = null;
    _candidates = null;
    _candidates = await widget.service.workspace.findMigrationCandidates(
      widget.book.id,
      instanceId: _instance.isEmpty ? null : _instance,
    );
  });

  Future<void> _preview(MangaMigrationCandidate candidate) => _run(() async {
    _candidate = candidate;
    final service = widget.service;
    _diff = await mangaManualRead(
      context,
      MangaInteraction(
        () => widget.service, candidate.source.instanceId, source: candidate.source, matches: () => _candidate == candidate,
      ),
      widget.runtime.displayOrientation, () => service.workspace.previewMigration(widget.book.id, candidate),
    );
  });

  Future<void> _migrate(MangaMigrationDiff diff) async {
    final selected = _candidate!;
    final approved = await showCampusConfirm(
      context,
      title: diff.lowConfidenceWarning ? '低置信，仍要迁源？' : '确认迁源？',
      message: [
        '目标为「${selected.source.name}」的《${selected.item.title}》。',
        if (diff.lowConfidenceWarning) '可能是不同作品，进度与书签可能对应错误。',
        '已选项目可能覆盖目标书中的记录。',
        _options.keepOriginal ? '原书保留。' : '原书将移出书架，保留记录和文件。',
      ].join('\n'),
      action: '确认迁源',
      destructive: diff.lowConfidenceWarning || !_options.keepOriginal,
    );
    if (!mounted || !approved) return;
    await _run(() async {
      _result = await widget.service.workspace.executeMigration(diff, _options);
    }, saving: true);
  }

  Widget _badge(String label, {bool warning = false}) {
    final palette = CampusPalette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(color: palette.surfaceSelected, borderRadius: BorderRadius.circular(CampusGap.medium)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.tight),
        child: Text(label, style: TextStyle(color: warning ? palette.attentionText : palette.onSurfaceVariant)),
      ),
    );
  }

  Widget _confidence(MangaMigrationConfidence confidence) => switch (confidence) {
    MangaMigrationConfidence.high => _badge('高置信'),
    MangaMigrationConfidence.medium => _badge('中置信'),
    MangaMigrationConfidence.low => _badge('低置信', warning: true),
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
            onChanged: _busy
                ? null
                : (value) => setState(() {
                    _instance = value;
                    _candidates = null;
                  }),
          ),
          const SizedBox(height: CampusGap.medium),
          mangaAction('按书名搜索', CampusIcons.search, _busy ? null : _search, primary: true, busy: _busy && _candidate == null),
          if (_candidates?.isEmpty == true) const Text('未找到候选书目'),
        ],
      ],
    ),
  );

  Widget _row(MangaMigrationCandidate candidate) => CampusSurface(
    margin: const EdgeInsets.only(top: CampusGap.small),
    onTap: _busy ? null : () => _preview(candidate),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(candidate.item.title, style: Theme.of(context).textTheme.titleMedium),
              Text(candidate.source.name),
            ],
          ),
        ),
        _confidence(candidate.confidence),
        if (_busy && _candidate == candidate) const CampusLoader(size: 20) else const CampusIcon(CampusIcons.next),
      ],
    ),
  );

  Widget _toggle(String label, bool value, MangaMigrationOptions Function(bool) update) => CampusSwitchTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    value: value,
    onChanged: (next) => setState(() => _options = update(next)),
  );

  Widget _comparison(MangaMigrationDiff diff) {
    final candidate = _candidate!;
    final delta = diff.chapterCountDelta;
    String latest(double? value) => value == null ? '未知' : value.toString().replaceFirst(RegExp(r'\.0$'), '');
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('${widget.book.title} → ${candidate.item.title}', style: Theme.of(context).textTheme.titleMedium),
          Text(candidate.source.name),
          const SizedBox(height: CampusGap.small),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [_confidence(diff.confidence), for (final reason in diff.reasons) _badge(reason)],
          ),
          const SizedBox(height: CampusGap.medium),
          Text('标题相似度 ${(diff.titleSimilarity * 100).round()}%'),
          Text('章节差额 ${delta > 0 ? '+' : ''}$delta，匹配 ${diff.matches.length} 章'),
          Text('最新话 ${latest(diff.originalLatest)} → ${latest(diff.targetLatest)}'),
          if (diff.lowConfidenceWarning)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: CampusGap.medium),
              child: Row(
                children: [
                  CampusIcon(CampusIcons.warning, color: CampusPalette.of(context).attentionText),
                  const SizedBox(width: CampusGap.small),
                  const Expanded(child: Text('可能是不同作品，请核对书名与话号。')),
                ],
              ),
            ),
          IgnorePointer(
            ignoring: _busy,
            child: Column(
              children: [
                _toggle('进度与书签', _options.progress, (v) => _options.copyWith(progress: v)),
                _toggle('分类', _options.categories, (v) => _options.copyWith(categories: v)),
                _toggle('笔记', _options.notes, (v) => _options.copyWith(notes: v)),
                _toggle('自定义封面', _options.cover, (v) => _options.copyWith(cover: v)),
                _toggle('追踪记录', _options.trackers, (v) => _options.copyWith(trackers: v)),
                _toggle('保留原书收藏', _options.keepOriginal, (v) => _options.copyWith(keepOriginal: v)),
              ],
            ),
          ),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: CampusGap.small,
            runSpacing: CampusGap.tight,
            children: [
              TextButton.icon(
                onPressed: _busy ? null : () => setState(() => _diff = null),
                icon: const CampusIcon(CampusIcons.back),
                label: const Text('重选'),
              ),
              mangaAction('迁移到此书', CampusIcons.swapDevice, _busy ? null : () => _migrate(diff), primary: true, busy: _busy),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MangaToolPage(
    title: '迁移',
    future: _sources,
    saving: _saving,
    retry: () => setState(() {
      _sources = _load();
    }),
    content: (sources) => ListView.builder(
      key: ValueKey((_diff != null, _result != null)),
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
      itemCount: _diff != null ? 1 : 1 + (_candidates?.length ?? 0),
      itemBuilder: (_, index) {
        if (_result != null) {
          return CampusSurface(
            child: Column(
              children: [
                Text('已迁移到《${_candidate!.item.title}》'),
                mangaAction('完成', CampusIcons.check, _busy ? null : () => Navigator.pop(context), primary: true),
              ],
            ),
          );
        }
        if (_diff case final diff?) return _comparison(diff);
        return index == 0 ? _criteria(sources) : _row(_candidates![index - 1]);
      },
    ),
  );
}
