import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/download/channel_file_publisher.dart';

Future<void> showAnimeWatchListSheet(BuildContext context, AnimeService service) => showCampusSheet<void>(
  context: context,
  builder: (_) => CampusSheetPanel(child: _WatchListPicker(service)),
);

class _WatchListPicker extends StatefulWidget {
  const _WatchListPicker(this.service);
  final AnimeService service;

  @override
  State<_WatchListPicker> createState() => _WatchListPickerState();
}

class _WatchListPickerState extends State<_WatchListPicker> {
  final _selected = <String, AnimeFollowRecord>{};
  AnimeService get service => widget.service;
  late final _generation = service.dataGeneration;
  bool _busy = false;

  void _toggle(AnimeFollowRecord record) {
    if (!_selected.containsKey(record.subjectId) && _selected.length >= AnimeWatchListShare.maxItems) {
      showCampusToast(context, '最多选择 20 部番剧');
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
        items: [for (final record in _selected.values) _item(record, completed[record.subjectId] ?? 0)],
      );
      setState(() => _busy = false);
      await showAnimeSharePreview(context, card, service.shareCard);
    } catch (error, stack) {
      campusLog('[AnimeShare] action=preview errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, error is ShareCardException ? error.message : '生成番单失败');
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  AnimeWatchListItem _item(AnimeFollowRecord record, int watched) {
    final subject = record.subject!;
    final id = subject.bangumiId;
    final total = subject.totalEpisodes;
    return AnimeWatchListItem(
      title: subject.displayTitle.trim(),
      bangumiId: id,
      status: record.status,
      // 特别篇等也可完播。超过目录集数时不推断总集数。
      totalEpisodes: total < watched ? 0 : total,
      watchedEpisodes: watched,
      referenceUrl: id == null ? null : 'https://bgm.tv/subject/$id',
    );
  }

  Future<void> _more() async {
    if (!await service.loadMoreFollows() && mounted) showCampusToast(context, '加载失败，请重试');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: service,
    builder: (context, _) {
      final rows = service.follows;
      return Padding(
        padding: const EdgeInsets.all(CampusGap.large),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: CampusGap.medium,
          children: [
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: rows.length + (service.hasMoreFollows ? 1 : 0),
                itemBuilder: (_, index) {
                  if (index == rows.length) {
                    return TextButton.icon(
                      onPressed: _busy || service.loadingFollows ? null : _more,
                      icon: service.loadingFollows ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.add),
                      label: const Text('加载更多'),
                    );
                  }
                  final row = rows[index];
                  final selected = _selected.containsKey(row.subjectId);
                  return ListTile(
                    key: ValueKey(row.subjectId),
                    contentPadding: EdgeInsets.zero,
                    title: Text(row.subject?.displayTitle ?? '缺少番剧信息'),
                    subtitle: Text(row.status.label),
                    trailing: CampusIcon(selected ? CampusIcons.check : CampusIcons.add),
                    selected: selected,
                    onTap: row.subject == null || _busy ? null : () => _toggle(row),
                  );
                },
              ),
            ),
            CampusToastAnchor(
              child: FilledButton.icon(
                onPressed: _busy || _selected.isEmpty ? null : _preview,
                icon: _busy ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.open),
                label: Text('预览番单（${_selected.length} / ${AnimeWatchListShare.maxItems}）'),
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
Future<void> showAnimeSharePreview(BuildContext context, ShareCard card, AnimeShareSend? send) {
  final (title, text) = switch (card) {
    AnimeWatchListShare() => ('公开番单', card.toPublicShareText()),
    AnimeSyncPlayShare() => ('一起看邀请', card.toPublicShareText()),
    _ => throw const ShareCardException('无法分享该卡片'),
  };
  return showCampusSheet<void>(
    context: context,
    builder: (_) => CampusKnockShareScope(
      payloadKey: card,
      onActivate: () => CampusOhosShare.setKnockText(title: title, text: text),
      child: CampusSheetPanel(child: _Preview(card, title, text, send)),
    ),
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
    label: Text(label),
  );

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.all(CampusGap.large),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CampusGap.large,
      children: [
        Text(widget.text),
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
