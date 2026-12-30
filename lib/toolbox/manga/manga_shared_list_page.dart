import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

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
          builder: (page) => MangaAccessGuard(
            runtime: runtime,
            service: service,
            builder: (_) => MangaGlobalSearchPage(
              runtime: runtime, service: service, detailBuilder: MangaDetailPage.new, initialQuery: title,
            ),
            onLeave: () => Navigator.pop(page),
          ),
        ),
      );
    } catch (error, stack) {
      if (context.mounted) showMangaError(context, error, stack, message: '无法打开搜源');
    }
  }

  Future<void> _linkMenu(BuildContext context, String url) async {
    try {
      final copy = await showCampusMenu<bool>(
        context,
        items: const [CampusMenuItem(value: true, label: '复制链接', icon: CampusIcons.copy)],
      );
      if (copy != true || !context.mounted) return;
      await Clipboard.setData(ClipboardData(text: url));
      if (context.mounted) showCampusToast(context, '已复制链接');
    } catch (error, stack) {
      if (context.mounted) showMangaError(context, error, stack, message: '无法复制链接');
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final media = MediaQuery.of(context);
    final width = media.size.width - media.padding.horizontal - kToolbarHeight - CampusGap.large;
    final longTitle = campusTextWidth(context, card.listTitle, style: text.titleLarge) > width;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(tooltip: '返回', icon: const CampusIcon(CampusIcons.back), onPressed: () => Navigator.maybePop(context)),
        title: Text(longTitle ? '公开书单' : card.listTitle),
      ),
      body: CampusScrollFade(
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                children: [
                  if (longTitle)
                    Padding(
                      padding: const EdgeInsets.only(bottom: CampusGap.medium),
                      child: Semantics(header: true, child: BalancedText(card.listTitle, style: text.titleLarge)),
                    ),
                  CampusSurface(
                    padding: EdgeInsets.zero,
                    child: Column(
                      children: [
                        for (var index = 0; index < card.items.length; index++) ...[
                          if (index > 0) const Divider(height: 1, indent: CampusGap.large, endIndent: CampusGap.large),
                          _row(context, card.items[index], text),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, MangaReadingListItem item, TextTheme text) {
    // 书单反序列化已校验公开链接。这里只展示主机名，原链接仅用于主动复制。
    final url = item.referenceUrl;
    final hasLink = url != null && url.isNotEmpty;
    final status = item.status > 0 ? MangaStatus.values.elementAtOrNull(item.status) : null;
    final details = [
      if (item.author.isNotEmpty) item.author,
      if (status != null) mangaStatusLabel(status),
      if (item.chapterCount > 0) '${item.chapterCount}章',
    ];
    return Row(
      children: [
        Expanded(
          child: Tooltip(
            message: '在全局搜源中查找',
            child: InkWell(
              onTap: () => _find(context, item.title),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 64),
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(CampusGap.large, CampusGap.small, 0, CampusGap.small),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            BalancedText(item.title, style: text.titleMedium),
                            if (details.isNotEmpty) DotSeparatedText(details.join(' · '), style: text.bodyMedium),
                            if (hasLink) Text(Uri.parse(url).host, style: text.bodyMedium),
                          ],
                        ),
                      ),
                      const SizedBox.square(
                        dimension: kMinInteractiveDimension,
                        child: Center(child: CampusIcon(CampusIcons.search, size: 20)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (hasLink)
          Builder(
            builder: (anchor) => SizedBox.square(
              dimension: kMinInteractiveDimension,
              child: IconButton(
                tooltip: '链接操作',
                onPressed: () => _linkMenu(anchor, url),
                icon: const CampusIcon(CampusIcons.manage),
              ),
            ),
          ),
      ],
    );
  }
}
