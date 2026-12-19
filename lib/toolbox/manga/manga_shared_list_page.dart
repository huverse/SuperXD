import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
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
            builder: (_) => MangaGlobalSearchPage(runtime: runtime, service: service, initialQuery: title),
            onLeave: () => Navigator.pop(page),
          ),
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
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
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
      ),
    ),
  );
}
