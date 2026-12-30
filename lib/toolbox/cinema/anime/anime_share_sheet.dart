import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_overlays.dart';
import 'package:superxd/toolbox/download/channel_file_publisher.dart';

/// 多选只展示带入的记录，普通分享沿用全部追番的筛选、排序和分页。
Future<void> showAnimeWatchListSheet(
  BuildContext context,
  AnimeService service, {
  Iterable<AnimeFollowRecord>? selected,
}) {
  final shelf = selected == null ? service.followShelf(null) : null;
  if (shelf != null && shelf.items.isEmpty && !shelf.loading && !shelf.failed) {
    unawaited(shelf.reload());
  }
  final rows = selected?.toList(growable: false);
  return service.pushSheet<void>(context, (_) => CampusSheetPanel(child: _WatchListPicker(service, rows, shelf)));
}

class _WatchListPicker extends StatefulWidget {
  const _WatchListPicker(this.service, this.rows, this.shelf);
  final AnimeService service;
  final List<AnimeFollowRecord>? rows;
  final AnimeShelf<AnimeFollowRecord>? shelf;

  @override
  State<_WatchListPicker> createState() => _WatchListPickerState();
}

class _WatchListPickerState extends State<_WatchListPicker> {
  static const _limit = AnimeWatchListShare.maxItems;
  final _selected = <String, AnimeFollowRecord>{};
  List<AnimeFollowRecord> _source = const [];
  List<AnimeFollowRecord> _available = const [];
  AnimeService get service => widget.service;
  late final int _generation;
  bool _busy = false;

  // 只分享有稳定目录编号的条目。旧版本传来的无编号番单仍可导入。
  void _readRows() {
    final rows = widget.rows ?? widget.shelf!.items;
    if (identical(rows, _source)) return;
    _source = rows;
    _available = rows.where((row) => (row.subject?.bangumiId ?? 0) > 0).toList(growable: false);
  }

  @override
  void initState() {
    super.initState();
    _generation = service.dataGeneration;
    if (widget.rows != null) {
      _readRows();
      for (final record in _available.take(_limit)) {
        _selected[record.subjectId] = record;
      }
    }
  }

  void _toggle(AnimeFollowRecord record) {
    if (!_selected.containsKey(record.subjectId) && _selected.length >= _limit) {
      showCampusToast(context, '最多选择 $_limit 部番剧');
      return;
    }
    setState(() {
      if (_selected.remove(record.subjectId) == null) _selected[record.subjectId] = record;
    });
  }

  Future<void> _preview() async {
    if (_busy || _selected.isEmpty || service.dataGeneration != _generation) return;
    setState(() => _busy = true);
    try {
      final workspace = service.workspace;
      final completed = workspace is AnimeWatchListPort && !service.settings.incognito
          ? await (workspace as AnimeWatchListPort).countCompletedEpisodes(_selected.keys.toSet())
          : const <String, int>{};
      if (!mounted || service.dataGeneration != _generation || ModalRoute.isCurrentOf(context) != true) return;
      // 不序列化追番记录、历史或片源，只把已勾选番剧的公开字段放入卡片。
      final card = AnimeWatchListShare(
        items: [
          for (final record in _selected.values)
            _item(record, service.settings.incognito ? 0 : completed[record.subjectId] ?? 0),
        ],
      );
      setState(() => _busy = false);
      await service.pushSheet<void>(context, _previewBuilder(card, service.shareCard));
    } catch (error, stack) {
      campusLog('[AnimeShare] action=preview errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, error is ShareCardException ? error.message : '生成番单失败');
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  AnimeWatchListItem _item(AnimeFollowRecord record, int watched) {
    final subject = record.subject!;
    final id = subject.bangumiId!;
    final total = subject.totalEpisodes;
    return AnimeWatchListItem(
      title: subject.displayTitle.trim(),
      bangumiId: id,
      status: record.status,
      // 特别篇等也可完播。超过目录集数时不推断总集数。
      totalEpisodes: total < watched ? 0 : total,
      watchedEpisodes: watched,
      referenceUrl: 'https://bgm.tv/subject/$id',
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.shelf ?? service,
    builder: (context, _) {
      final shelf = widget.shelf;
      _readRows();
      final excluded = _source.length - _available.length;
      final palette = CampusPalette.of(context);
      final text = Theme.of(context).textTheme;
      final detail = text.bodyMedium?.copyWith(
        color: palette.onSurfaceVariant,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
      return Padding(
        padding: const EdgeInsets.all(CampusGap.large),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.medium,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: CampusGap.small,
              runSpacing: CampusGap.tight,
              children: [
                Text('分享番单', style: text.titleMedium),
                Text('已选 ${_selected.length} / $_limit 部', style: detail),
              ],
            ),
            Flexible(
              child: CustomScrollView(
                shrinkWrap: true,
                slivers: [
                  if (excluded > 0) SliverToBoxAdapter(child: BalancedText('$excluded 部没有番剧库编号，无法分享', style: detail)),
                  if (widget.rows != null && _available.length > _limit)
                    SliverToBoxAdapter(child: BalancedText('已预选前 $_limit 部，可调整选择', style: detail)),
                  SliverList.builder(
                    itemCount: _available.length,
                    itemBuilder: (_, index) {
                      final row = _available[index];
                      final selected = _selected.containsKey(row.subjectId);
                      return ListTile(
                        key: ValueKey(row.subjectId),
                        contentPadding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
                        title: BalancedText(row.subject!.displayTitle, style: text.titleMedium),
                        subtitle: Text(row.status.label, style: detail),
                        trailing: CampusIcon(selected ? CampusIcons.check : CampusIcons.add),
                        selected: selected,
                        selectedTileColor: palette.selectedFill,
                        onTap: _busy ? null : () => _toggle(row),
                      );
                    },
                  ),
                  if (shelf != null && (shelf.loading || shelf.hasMore || shelf.failed))
                    SliverToBoxAdapter(
                      child: TextButton.icon(
                        onPressed: _busy || shelf.loading
                            ? null
                            : shelf.hasMore
                            ? shelf.more
                            : shelf.reload,
                        icon: shelf.loading ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.sync),
                        label: Text(
                          shelf.loading
                              ? '正在读取追番'
                              : shelf.failed
                              ? '读取失败，重试'
                              : '加载更多',
                        ),
                      ),
                    )
                  else if (_source.isEmpty)
                    const SliverToBoxAdapter(
                      child: CampusActivityEmpty(icon: CampusIcons.follow, title: '暂无可分享的番剧'),
                    ),
                ],
              ),
            ),
            CampusToastAnchor(
              child: FilledButton(
                style: campusProminent.copyWith(minimumSize: const WidgetStatePropertyAll(Size(0, 52))),
                onPressed: _busy || _selected.isEmpty ? null : _preview,
                child: CampusBusyContent(
                  busy: _busy,
                  label: '预览番单',
                  busyLabel: '正在生成',
                  icon: const CampusIcon(CampusIcons.open),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

typedef AnimeShareSend = Future<void> Function(BuildContext context, ShareCard card);

/// 只在公开内容预览页挂载碰一碰。复制与系统分享共用同一份已校验文本。
Future<void> showAnimeSharePreview(BuildContext context, ShareCard card, AnimeShareSend? send) =>
    showAnimePlayerSheet<void>(context: context, builder: _previewBuilder(card, send));

WidgetBuilder _previewBuilder(ShareCard card, AnimeShareSend? send) {
  final (title, text) = switch (card) {
    AnimeWatchListShare() => ('公开番单', card.toPublicShareText()),
    AnimeSyncPlayShare() => ('一起看邀请', card.toPublicShareText()),
    _ => throw const ShareCardException('无法分享该卡片'),
  };
  return (_) => CampusKnockShareScope(
    payloadKey: card,
    onActivate: () => CampusOhosShare.setKnockText(title: title, text: text),
    child: CampusSheetPanel(child: _Preview(card, title, text, send)),
  );
}

class _Preview extends StatefulWidget {
  const _Preview(this.card, this.title, this.text, this.send);
  final ShareCard card;
  final String title, text;
  final AnimeShareSend? send;

  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  String? _busy;

  Future<void> _run(String label, Future<void> Function() operation) async {
    if (_busy != null) return;
    setState(() => _busy = label);
    try {
      await operation();
    } catch (error, stack) {
      campusLog('[AnimeShare] action=send errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '分享未完成');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Widget _action(String label, IconData icon, Future<void> Function() operation) => FilledButton.tonalIcon(
    onPressed: _busy == null ? () => _run(label, operation) : null,
    icon: _busy == label ? const CampusLoader(size: 20) : CampusIcon(icon),
    label: BalancedText(label, textAlign: TextAlign.center),
  );

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.all(CampusGap.large),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CampusGap.large,
      children: [
        Text(
          widget.text,
          style: Theme.of(context).textTheme.bodyLarge?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
        ),
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            if (widget.send case final send?)
              _action('面对面蓝牙 / 好友分享', CampusIcons.send, () => send(context, widget.card)),
            if (campusIsOhos || campusIsAndroid || campusIsIos)
              _action(campusIsOhos ? '碰一碰 / 系统分享' : '系统分享', CampusIcons.share, () async {
                final ok = await ChannelFilePublisher.shareText(title: widget.title, text: widget.text);
                if (!ok && context.mounted) showCampusToast(context, '系统分享未完成');
              }),
            _action(widget.card is AnimeWatchListShare ? '复制番单' : '复制完整邀请', CampusIcons.copy, () async {
              await Clipboard.setData(ClipboardData(text: widget.text));
              if (context.mounted) showCampusToast(context, '已复制${widget.title}');
            }),
          ],
        ),
      ],
    ),
  );
}
