import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

/// 预览只展示卡片内的文本，主动导入时才短暂借用动漫工作区。
class AnimeSharedListPage extends StatefulWidget {
  const AnimeSharedListPage({super.key, required this.runtime, required this.card});

  final ToolboxRuntime runtime;
  final AnimeWatchListShare card;

  @override
  State<AnimeSharedListPage> createState() => _AnimeSharedListPageState();
}

class _AnimeSharedListPageState extends State<AnimeSharedListPage> {
  StreamSubscription<void>? _features;
  bool _busy = false;
  int? _added;

  bool get _enabled => widget.runtime.features?.isOn(animeFlag) ?? animeFlag.fallback;

  @override
  void initState() {
    super.initState();
    _features = widget.runtime.features?.changes.listen((_) {
      if (!mounted || _enabled) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
  }

  @override
  void dispose() {
    unawaited(_features?.cancel());
    super.dispose();
  }

  Future<void> _import() async {
    if (_busy || _added != null || !_enabled) return;
    final runtime = widget.runtime;
    final open = runtime.openAnimeGatewayWorkspace;
    if (open == null) return;
    setState(() => _busy = true);
    AnimeGatewayPort? workspace;
    try {
      workspace = await open();
      if (!mounted || !_enabled) return;
      if (workspace is! AnimeWatchListPort) throw StateError('当前环境无法导入番单');
      final count = await (workspace as AnimeWatchListPort).importWatchList(widget.card);
      if (mounted) {
        setState(() => _added = count);
        showCampusToast(context, count > 0 ? '已加入追番 $count 部' : '番单中的作品都已在追番列表');
      }
      if (count > 0 && mounted && _enabled) {
        try {
          await runtime.bindAnimeUi?.call(workspace).publishAnimeWidget?.call();
        } catch (error, stack) {
          campusLog('[AnimeList] action=publish errorType=${error.runtimeType}\n$stack');
        }
      }
    } catch (error, stack) {
      campusLog('[AnimeList] action=import errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '导入未确认，请查看追番列表');
    } finally {
      try {
        await workspace?.close();
      } catch (error, stack) {
        campusLog('[AnimeList] action=close errorType=${error.runtimeType}\n$stack');
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final meta = text.bodyMedium?.copyWith(
      color: CampusPalette.of(context).onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Scaffold(
      appBar: const CampusModuleBar(title: Text('公开番单')),
      body: CampusScrollFade(
        child: SafeArea(
          bottom: false,
          child: AnimeContent(
            width: AnimeWidth.list,
            child: ListView.builder(
              padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
              itemCount: widget.card.items.length,
              itemBuilder: (context, index) {
                final item = widget.card.items[index];
                final total = item.totalEpisodes == 0 ? '' : '/${item.totalEpisodes}';
                return CampusSurface(
                  margin: const EdgeInsets.only(bottom: CampusGap.medium),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: CampusGap.tight,
                    children: [
                      BalancedText(item.title, style: text.titleMedium),
                      DotSeparatedText(
                        [
                          item.status.label,
                          if (item.bangumiId case final id?) 'Bangumi $id',
                          '已看 ${item.watchedEpisodes}$total 集',
                        ].join(' · '),
                        style: meta,
                      ),
                      if (item.referenceUrl case final url?) Text(url, style: meta),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
      bottomNavigationBar: CampusToastAnchor(
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.all(CampusGap.large),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: CampusGap.small,
            children: [
              if (widget.runtime.openAnimeGatewayWorkspace != null && _enabled) ...[
                BalancedText('新条目加入「在看」，保留已有追番和进度。', style: meta, textAlign: TextAlign.center),
                FilledButton(
                  style: campusProminent.copyWith(minimumSize: const WidgetStatePropertyAll(Size(0, 52))),
                  onPressed: _busy || _added != null ? null : _import,
                  child: CampusBusyContent(
                    busy: _busy && _added == null,
                    label: _added == null ? '导入追番' : '已导入',
                    busyLabel: '正在导入',
                    icon: CampusIcon(_added == null ? CampusIcons.follow : CampusIcons.success),
                  ),
                ),
              ] else
                BalancedText('当前环境无法导入番单', style: meta, textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    );
  }
}
