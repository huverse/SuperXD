import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_page.dart';

class AnimeMoreView extends StatelessWidget {
  const AnimeMoreView({super.key, required this.service});

  final AnimeService service;

  Widget _statistics(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final stats = service.stats;
    return CampusSurface(
      padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.tight, CampusGap.large, CampusGap.large),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: Text('追番统计', style: text.titleMedium)),
              AnimeDataMenu(service: service),
            ],
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (label, count) in [
                ('在看', stats.watchingCount),
                ('追番数', stats.followCount),
                ('已看集数', stats.watchedEpisodes),
              ])
                Expanded(
                  child: Column(
                    children: [
                      Text('$count', style: text.titleLarge),
                      BalancedText(label, style: text.bodyMedium, textAlign: TextAlign.center),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _tools(BuildContext context) {
    final colors = CampusPalette.of(context);
    final pages = [
      ('离线下载', CampusIcons.download, AnimeDownloadsPage(service: service)),
      ('扩展管理', CampusIcons.puzzle, AnimeExtensionsPage(service: service)),
      ('账号与同步', CampusIcons.sync, AnimeSyncPage(service: service)),
      ('动漫设置', CampusIcons.settings, AnimeSettingsPage(service: service)),
    ];
    return CampusSurface(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (final (label, icon, page) in pages)
            ListTile(
              leading: CampusIcon(icon, color: colors.primary),
              title: Text(label),
              trailing: CampusIcon(CampusIcons.next, color: colors.onSurfaceVariant, size: 20),
              onTap: () => service.pushPage(context, CampusPageRoute<void>(builder: (_) => page)),
            ),
          if (campusIsOhos && service.ports.openAnimeFormManager != null) _AnimeCardTile(service: service),
        ],
      ),
    );
  }

  Widget _content(BuildContext context) => ListView(
    padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
    children: [
      _statistics(context),
      const SizedBox(height: CampusGap.medium),
      CampusSurface(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AnimeStartupControl(service: service),
            AnimeIncognitoControl(service: service),
          ],
        ),
      ),
      const SizedBox(height: CampusGap.medium),
      _tools(context),
    ],
  );

  @override
  Widget build(BuildContext context) => CampusScrollFade(
    bottom: MediaQuery.paddingOf(context).bottom,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: _content(context),
      ),
    ),
  );
}

class _AnimeCardTile extends StatefulWidget {
  const _AnimeCardTile({required this.service});
  final AnimeService service;

  @override
  State<_AnimeCardTile> createState() => _AnimeCardTileState();
}

class _AnimeCardTileState extends State<_AnimeCardTile> {
  bool _opening = false;

  Future<void> _open() async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final ports = widget.service.ports;
      await ports.publishAnimeWidget?.call();
      if (!mounted || ModalRoute.of(context)?.isCurrent != true || ports != widget.service.ports) return;
      final opened = await ports.openAnimeFormManager?.call();
      if (mounted && opened != true) showCampusToast(context, '请从系统卡片管理添加追番卡片');
    } catch (error, stack) {
      campusLog('[AnimeWidget] action=add errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '追番卡片更新失败，请重试');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final icon = CampusIcon(CampusIcons.add, color: CampusPalette.of(context).primary);
    return ListTile(
      leading: _opening ? CampusProgressRing(size: 28, child: icon) : icon,
      title: Text(_opening ? '正在打开' : '添加追番桌面卡片'),
      onTap: _opening ? null : _open,
    );
  }
}
