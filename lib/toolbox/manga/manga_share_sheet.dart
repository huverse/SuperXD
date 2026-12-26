import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/download/channel_file_publisher.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaShareListSheet extends StatefulWidget {
  const MangaShareListSheet({super.key, required this.service, required this.runtime, this.mangaId});
  final int? mangaId;
  final MangaService service;
  final ToolboxRuntime runtime;

  @override
  State<MangaShareListSheet> createState() => _ShareState();
}

class _ShareState extends State<MangaShareListSheet> {
  final _selection = <int>{};
  MangaReadingListShare? _card;
  int _bytes = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.mangaId case final id?) _toggle(id);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: error is ShareCardException ? error.message : '书单操作失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggle(int id) => _run(() async {
    final next = {..._selection};
    if (!next.remove(id)) {
      if (next.length >= MangaReadingListShare.maxItems) {
        showCampusToast(context, '最多选择 20 本漫画');
        return;
      }
      next.add(id);
    }
    // 只有通过完整卡片校验才替换选区和所有分享通道的载荷。
    final card = next.isEmpty ? null : await widget.service.workspace.buildPublicReadingList(next);
    if (!mounted) return;
    _card = card;
    _bytes = card == null ? 0 : utf8.encode(jsonEncode(encodeShareCard(card))).length;
    _selection
      ..clear()
      ..addAll(next);
  });

  Widget _preview(MangaReadingListShare card) => MangaSheet(
    title: '公开内容预览',
    child: SingleChildScrollView(padding: const EdgeInsets.all(CampusGap.large), child: Text(card.toPublicShareText())),
  );

  Widget _actions(MangaReadingListShare? card) {
    final runtime = widget.runtime;
    final text = card?.toPublicShareText() ?? '';
    Widget action(String label, IconData icon, Future<void> Function() run) =>
        mangaAction(label, icon, card == null || _busy ? null : () => _run(run));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.mangaId == null)
            DotSeparatedText('已选 ${_selection.length} / 20 · ${(_bytes / 1024).toStringAsFixed(2)} / 16 KiB'),
          const SizedBox(height: CampusGap.tight),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.tight,
            children: [
              if (widget.mangaId == null)
                action('预览', CampusIcons.open, () => showCampusSheet<void>(context: context, builder: (_) => _preview(card!))),
              if (runtime.shareCard case final share?) action('面对面蓝牙 / 好友分享', CampusIcons.send, () => share(context, card!)),
              if (campusIsOhos || campusIsAndroid || campusIsIos)
                action(campusIsOhos ? '碰一碰 / 系统分享' : '系统分享', CampusIcons.share, () async {
                  final ok = await ChannelFilePublisher.shareText(title: card!.listTitle, text: text);
                  if (!ok && mounted) showCampusToast(context, '系统分享未完成');
                }),
              action('复制书单', CampusIcons.copy, () async {
                await Clipboard.setData(ClipboardData(text: text));
                if (mounted) showCampusToast(context, '已复制公开书单');
              }),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final card = _card;
    return CampusKnockShareScope(
      enabled: card != null,
      payloadKey: card,
      onActivate: () => CampusOhosShare.setKnockText(title: card!.listTitle, text: card.toPublicShareText()),
      child: MangaSheet(
        title: widget.mangaId == null ? '公开书单分享' : '分享本书',
        child: LayoutBuilder(
          builder: (context, constraints) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.mangaId case final id?)
                Flexible(
                  child: card == null
                      ? _busy
                          ? const CampusLoading(label: '读取中')
                          : CampusLoadError(message: '无法生成分享内容', onRetry: () => _toggle(id))
                      : SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                          child: Text(card.toPublicShareText()),
                        ),
                )
              else
                Flexible(
                  child: MangaPagedList<MangaLibraryEntry>(
                    service: widget.service,
                    shrinkWrap: true,
                    searching: false,
                    hint: '搜索书架',
                    load: (q, offset, limit) => widget.service.workspace.library(query: q, offset: offset, limit: limit),
                    emptyBuilder: (context, _) => Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: CampusGap.small,
                      children: [
                        const CampusIcon(CampusIcons.library),
                        Text('书架暂无漫画', style: Theme.of(context).textTheme.bodyMedium),
                      ],
                    ),
                    sliverBuilder: (_, items) => SliverList.builder(
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final item = items[index];
                        final checked = _selection.contains(item.id);
                        return ListTile(
                          key: ValueKey(item.id),
                          title: BalancedText(item.title),
                          trailing: CampusIcon(checked ? CampusIcons.check : CampusIcons.add),
                          selected: checked,
                          onTap: _busy ? null : () => _toggle(item.id),
                        );
                      },
                    ),
                  ),
                ),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: constraints.maxHeight * .56),
                child: CampusScrollFade(child: SingleChildScrollView(child: _actions(card))),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
