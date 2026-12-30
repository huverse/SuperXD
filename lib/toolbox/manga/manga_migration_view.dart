import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart';
import 'package:superxd/toolbox/manga/manga_migration_page.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_plugin_icon.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

typedef _Groups = ({
  List<MangaSourceGroup> sources,
  Map<MihonSourceId, MangaSourceDescriptor?> descriptors,
  List<MangaMigrationRecord> history,
});

class MangaMigrationView extends StatefulWidget {
  const MangaMigrationView({
    super.key,
    required this.runtime,
    required this.service,
    required this.controller,
    this.active = true,
    this.incognito = false,
    this.onRouteChanged,
  });

  final ToolboxRuntime runtime;
  final MangaService service;
  final ScrollController controller;
  final bool active;
  final bool incognito;
  final ValueChanged<String>? onRouteChanged;

  @override
  State<MangaMigrationView> createState() => _MangaMigrationViewState();
}

class _MangaMigrationViewState extends State<MangaMigrationView> {
  late Future<_Groups> _groups = _load();
  bool _dirty = false;
  MangaMigrationRecord? _undoing;
  MangaMigrationRecord? _unknownUndo;
  MangaSourceGroup? _opening;
  bool get _busy => _undoing != null || _opening != null;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_reload);
  }

  @override
  void didUpdateWidget(MangaMigrationView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.service != oldWidget.service) {
      oldWidget.service.removeListener(_reload);
      widget.service.addListener(_reload);
      _dirty = true;
      _unknownUndo = null;
    }
    if (widget.active && _dirty) {
      _dirty = false;
      _groups = _load();
    }
  }

  @override
  void dispose() {
    widget.service.removeListener(_reload);
    super.dispose();
  }

  // 同帧刷新可能在 FutureBuilder 订阅前替换请求。立即接住错误，当前请求仍交给界面展示。
  Future<_Groups> _load() => readMangaData<_Groups>(() async {
    final workspace = widget.service.workspace;
    final sources = await workspace.librarySources();
    final descriptors = <MihonSourceId, MangaSourceDescriptor?>{};
    if (sources.any((s) => !s.sourceId.isLocal)) {
      try {
        // 旧备份只有来源编号。缺源或编号不唯一时保留通用图标。
        for (final source in await workspace.allSources()) {
          if (!source.sourceId.isLocal) {
            descriptors[source.sourceId] = descriptors.containsKey(source.sourceId) ? null : source;
          }
        }
      } catch (error, stack) {
        campusLog('[Manga] action=migrationIcons errorType=${error.runtimeType}\n$stack');
      }
    }
    return (sources: sources, descriptors: descriptors, history: await workspace.migrationHistory());
  })..ignore();

  void _reload() {
    _dirty = !widget.active;
    if (_dirty) return;
    setState(() {
      _groups = _load();
    });
  }

  Future<void> _select(MangaSourceGroup source) async {
    if (_busy) return;
    final service = widget.service;
    final runtime = widget.runtime;
    final id = await showCampusSheet<int>(
      context: context,
      builder: (sheet) => MangaSheet(
        title: '选择漫画',
        child: MangaPagedList<MangaLibraryEntry>(
          service: service,
          searching: false,
          hint: '选择漫画',
          shrinkWrap: true,
          load: (_, offset, limit) => service.workspace.library(sourceId: source.sourceId, offset: offset, limit: limit),
          emptyBuilder: (_, _) => const Center(child: Text('还没有收藏的漫画')),
          sliverBuilder: (_, books) => SliverList.builder(
            itemCount: books.length + 1,
            itemBuilder: (context, index) {
              // 长图源名随书目滚动，避免占满弹层的固定标题区。
              if (index == 0) {
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.tight),
                  child: BalancedText(source.name, style: Theme.of(context).textTheme.bodyMedium),
                );
              }
              final book = books[index - 1];
              return MangaSettingRow(
                key: ValueKey(book.id),
                icon: CampusIcons.manga,
                label: book.title,
                onTap: () => Navigator.pop(sheet, book.id),
              );
            },
          ),
        ),
      ),
    );
    if (!mounted || id == null) return;
    setState(() => _opening = source);
    try {
      final book = await service.workspace.manga(id);
      if (!mounted || !widget.active || ModalRoute.of(context)?.isCurrent != true) return;
      if (book == null || !book.favorite || book.data.source != source.sourceId) {
        showCampusToast(context, '书目已变更，请重新选择');
        _reload();
        return;
      }
      await Navigator.push(
        context,
        CampusPageRoute<void>(
          builder: (_) => MangaMigrationPage(
            detailBuilder: MangaDetailPage.new,
            runtime: runtime, service: service, book: book, incognito: widget.incognito,
            onRouteChanged: widget.onRouteChanged,
          ),
        ),
      );
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '读取书目失败');
    } finally {
      if (mounted) setState(() => _opening = null);
    }
  }

  Future<void> _undo(MangaMigrationRecord record, Future<_Groups> groups) async {
    if (_busy || groups != _groups || !mangaMigrationActive(context, widget.service)) return;
    final service = widget.service;
    final lock = service.lockRevision;
    if (_unknownUndo?.migrationId == record.migrationId) {
      setState(() => _undoing = record);
      try {
        final history = await service.workspace.migrationHistory();
        if (!mounted || service != widget.service || !widget.active || lock != service.lockRevision) return;
        _unknownUndo = null;
        final present = history.any((item) => item.migrationId == record.migrationId);
        showCampusToast(context, present ? '迁移记录仍在' : '迁移记录已移除，请核对书架');
        service.refresh();
      } catch (error, stack) {
        if (mounted && widget.active) showMangaError(context, error, stack, message: '暂时无法核对迁移记录');
      } finally {
        if (mounted) setState(() => _undoing = null);
      }
      return;
    }
    final ok = await showCampusConfirm(
      context,
      title: '撤销迁移？',
      message: '撤销《${record.title}》从「${record.fromSource}」到「${record.toSource}」的迁移，保留后续修改。',
      action: '确认撤销',
      destructive: true,
    );
    if (!mounted || !ok || !widget.active || _busy || service != widget.service ||
        lock != service.lockRevision || !mangaMigrationActive(context, service)) {
      return;
    }
    if (groups != _groups) {
      showCampusToast(context, '迁移记录已刷新，请重新确认');
      return;
    }
    setState(() => _undoing = record);
    try {
      final kept = await service.workspace.rollbackMigration(record.migrationId);
      service.refresh();
      if (mounted && widget.active) {
        showCampusToast(context, mangaUndoMessage(kept));
      }
    } catch (error, stack) {
      if (mounted) {
        final conflict = error is MangaRemoteException && error.code == MangaErrorCode.conflict;
        if (!conflict) _unknownUndo = record;
        showMangaError(context, error, stack, message: conflict ? '请先撤销后续迁移' : '撤销结果待核对');
      }
    } finally {
      if (mounted) setState(() => _undoing = null);
    }
  }

  Widget _history(MangaMigrationRecord record, VoidCallback? undo) {
    final text = Theme.of(context).textTheme;
    final time = record.migratedAt == 0
        ? null
        : formatCampusRelative(DateTime.fromMillisecondsSinceEpoch(record.migratedAt, isUtc: true).toIso8601String());
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.medium),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: CampusGap.medium,
        runSpacing: CampusGap.small,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: CampusGap.tight,
            children: [
              BalancedText(record.title, style: text.titleMedium),
              DotSeparatedText(
                ['${record.fromSource} → ${record.toSource}', ?time].join(' · '),
                style: text.bodyMedium,
              ),
            ],
          ),
          if (record.migrationId != _unknownUndo?.migrationId)
            mangaAction('撤销', CampusIcons.undo, _unknownUndo == null ? undo : null, busy: _undoing == record),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_Groups>(
    future: _groups,
    builder: (context, snapshot) {
      final loading = snapshot.connectionState != ConnectionState.done;
      final data = snapshot.data;
      if (data == null) {
        return mangaScrollPlaceholder(
          controller: widget.controller,
          child: !loading && snapshot.hasError
              ? CampusLoadError(message: '读取迁移记录失败', onRetry: _reload)
              : const CampusLoading(label: '读取中'),
        );
      }
      if (data.sources.isEmpty && data.history.isEmpty && _unknownUndo == null) {
        return mangaScrollPlaceholder(
          controller: widget.controller,
          child: mangaActivityEmpty(
            context,
            CampusIcons.swapDevice,
            '还没有可迁移的漫画',
            subtitle: '将漫画加入书架后，可在这里更换图源',
          ),
        );
      }
      // 撤销写入已结束时，FutureBuilder 仍可能展示上一轮的记录。
      final groups = _groups;
      return CampusReloadGuard(
        loading: loading,
        child: CustomScrollView(
          key: const PageStorageKey('manga-migration'),
          controller: widget.controller,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            // 回读时原行可能已被撤销或超出历史上限，核对入口独立于历史列表。
            if (_unknownUndo case final record?)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(CampusGap.large),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: CampusGap.small,
                    children: [
                      BalancedText('《${record.title}》撤销结果待核对'),
                      mangaAction('核对结果', CampusIcons.sync,
                          loading || _busy ? null : () => _undo(record, groups), busy: _undoing == record),
                    ],
                  ),
                ),
              ),
            MangaBrowseSection<MangaSourceGroup>(
              title: '选择图源',
              items: data.sources,
              keyOf: (source) => ValueKey(source.sourceId),
              row: (source) => MangaSettingRow(
                icon: source.sourceId.isLocal ? CampusIcons.folder : CampusIcons.web,
                leading: switch (data.descriptors[source.sourceId]) {
                  final descriptor? => mangaSourceIcon(descriptor, size: 24),
                  null => null,
                },
                label: source.name,
                summary: '${source.count} 本',
                wrapSummary: true,
                onTap: _busy ? null : () => _select(source),
                trailing: _opening == source ? const CampusLoader(size: 20) : null,
              ),
            ),
            MangaBrowseSection<MangaMigrationRecord>(
              title: '最近迁移',
              items: data.history,
              keyOf: (item) => ValueKey(item.migrationId),
              indent: CampusGap.large,
              // 分组卡会把移除的条目保留到退场动画结束，期间也不恢复撤销。
              row: (record) => _history(
                record,
                loading || _busy || !data.history.contains(record) ? null : () => _undo(record, groups),
              ),
            ),
            if (data.history.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
                  child: Text('仅保留最近10次迁移记录', style: Theme.of(context).textTheme.bodyMedium),
                ),
              ),
            const CampusScrollTail(),
          ],
        ),
      );
    },
  );
}
