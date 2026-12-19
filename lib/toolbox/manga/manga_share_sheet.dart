import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaShareListSheet extends StatefulWidget {
  const MangaShareListSheet({super.key, required this.service, required this.runtime});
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
          DotSeparatedText('已选 ${_selection.length} / 20 · ${(_bytes / 1024).toStringAsFixed(2)} / 16 KiB'),
          const SizedBox(height: CampusGap.tight),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.tight,
            children: [
              action('预览', CampusIcons.open, () => showCampusSheet<void>(context: context, builder: (_) => _preview(card!))),
              if (runtime.shareCard case final share?) action('面对面蓝牙 / 好友分享', CampusIcons.send, () => share(context, card!)),
              if (campusIsOhos)
                action('碰一碰 / 系统分享', CampusIcons.share, () async {
                  final ok = await CampusOhosShare.shareText(title: card!.listTitle, text: text);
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
        title: '分享公开书单',
        child: LayoutBuilder(
          builder: (context, constraints) => Column(
            children: [
              Expanded(
                child: MangaPagedList<MangaLibraryEntry>(
                  service: widget.service,
                  searching: false,
                  hint: '搜索书架',
                  load: (q, offset, limit) => widget.service.workspace.library(query: q, offset: offset, limit: limit),
                  emptyBuilder: (_, _) => const Center(child: Text('书架暂无漫画')),
                  sliverBuilder: (_, items) => SliverList.builder(
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      final checked = _selection.contains(item.id);
                      return ListTile(
                        key: ValueKey(item.id),
                        title: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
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
                child: SingleChildScrollView(child: _actions(card)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 接收卡片时仅读取内嵌文本。用户主动查找某本书时才将该标题交给已配置的图源。
class MangaSharedListPage extends StatelessWidget {
  const MangaSharedListPage({super.key, required this.runtime, required this.card});
  final ToolboxRuntime runtime;
  final MangaReadingListShare card;

  Future<void> _find(BuildContext context, String title) async {
    try {
      final service = await showCampusWaiting<MangaService>(
        context,
        label: '打开搜源',
        operation: () async {
          await runtime.initialize();
          return runtime.service<MangaService>(MangaService.serviceId);
        },
      );
      if (!context.mounted) return;
      await Navigator.push(
        context,
        CampusPageRoute<void>(
          builder: (_) => MangaGlobalSearchPage(runtime: runtime, service: service, initialQuery: title),
        ),
      );
    } catch (error, stack) {
      if (context.mounted) showMangaError(context, error, stack, message: '无法打开搜源');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(card.listTitle)),
    body: CampusScrollFade(
      child: SafeArea(
        bottom: false,
        child: ListView.builder(
          padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
          itemCount: card.items.length,
          itemBuilder: (context, index) {
            final item = card.items[index];
            final status = item.status > 0 ? MangaStatus.values.elementAtOrNull(item.status) : null;
            return CampusSurface(
              margin: const EdgeInsets.only(bottom: CampusGap.medium),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.title, style: Theme.of(context).textTheme.titleMedium),
                  if (item.author.isNotEmpty) Text(item.author),
                  if (status != null) Text(mangaStatusLabel(status)),
                  if (item.chapterCount > 0) Text('共 ${item.chapterCount} 章'),
                  if (item.referenceUrl?.isNotEmpty == true) Text(item.referenceUrl!),
                  const SizedBox(height: CampusGap.small),
                  mangaAction('在全局搜源中查找', CampusIcons.search, () => _find(context, item.title)),
                ],
              ),
            );
          },
        ),
      ),
    ),
  );
}
