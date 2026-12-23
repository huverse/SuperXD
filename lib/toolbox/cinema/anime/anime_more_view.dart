import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

class AnimeMoreView extends StatefulWidget {
  const AnimeMoreView({super.key, required this.service});

  final AnimeService service;

  @override
  State<AnimeMoreView> createState() => _AnimeMoreViewState();
}

enum _Action { startup, incognito, clear }

class _AnimeMoreViewState extends State<AnimeMoreView> {
  AnimeService get service => widget.service;
  _Action? _pending;

  Future<void> _run(_Action action, Future<bool> Function() update) async {
    if (_pending != null || service.busy) return;
    setState(() => _pending = action);
    final saved = await update();
    if (!mounted) return;
    setState(() => _pending = null);
    if (action == _Action.clear) {
      showCampusToast(context, saved ? '已清除动漫数据' : '未能全部清除，请核对动漫数据');
    } else if (!saved) {
      showCampusToast(context, '设置未保存，请重试');
    }
  }

  Future<void> _manageData(BuildContext anchor) async {
    final clear = await showCampusMenu<bool>(
      anchor,
      items: const [
        CampusMenuItem(value: true, label: '清除动漫数据', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (clear != true || !mounted || service.busy) return;
    final proceed = await showCampusConfirm(
      context,
      title: '清除动漫数据？',
      message: '会删除本机追番、历史、规则、下载和设置，下次默认进入普通模式。普通影院数据保留。',
      action: '继续',
    );
    if (!proceed || !mounted || service.busy) return;
    final confirmed = await showCampusConfirm(
      context,
      title: '确认清除动漫数据？',
      message: '本机的动漫授权、同步凭据和密钥也会删除，无法撤销。请先保管好恢复码。',
      action: '确认清除',
      destructive: true,
    );
    if (confirmed && mounted) await _run(_Action.clear, service.clearAll);
  }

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
              Builder(
                builder: (anchor) => IconButton(
                  tooltip: '数据管理',
                  onPressed: service.busy ? null : () => _manageData(anchor),
                  icon: _pending == _Action.clear ? const CampusLoader(size: 22) : const CampusIcon(CampusIcons.manage),
                ),
              ),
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

  Widget _preferences(BuildContext context) {
    final settings = service.settings;
    return CampusSurface(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.large, CampusGap.large, CampusGap.small),
            child: Row(
              children: [
                Expanded(child: Text('默认启动模式', style: Theme.of(context).textTheme.titleMedium)),
                if (_pending == _Action.startup) const CampusLoader(size: 22),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium),
            child: CampusSegmented<CinemaStartupMode>(
              // 切栏时结束旧的按压动画，隐藏期间设置写回也不启动选中块动画。
              key: ValueKey(TickerMode.valuesOf(context).enabled ? null : settings.startupMode),
              values: CinemaStartupMode.values,
              label: (mode) => switch (mode) {
                CinemaStartupMode.normal => '普通',
                CinemaStartupMode.anime => '动漫',
                CinemaStartupMode.rememberLast => '记住上次',
              },
              selected: settings.startupMode,
              onSelected: service.busy
                  ? null
                  : (mode) {
                      if (mode != settings.startupMode) _run(_Action.startup, () => service.setStartupMode(mode));
                    },
            ),
          ),
          CampusGlassScope(
            mode: CampusGlassMode.off,
            capped: false,
            child: IgnorePointer(
              ignoring: service.busy,
              child: CampusSwitchTile(
                leading: _pending == _Action.incognito
                    ? const CampusLoader(size: 24)
                    : CampusIcon(CampusIcons.hatGlasses, color: CampusPalette.of(context).primary),
                title: const BalancedText('无痕模式'),
                value: settings.incognito,
                onChanged: (value) => _run(_Action.incognito, () => service.setIncognito(value)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _content(BuildContext context) => ListView(
    padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
    children: [
      _statistics(context),
      const SizedBox(height: CampusGap.medium),
      _preferences(context),
      const SizedBox(height: CampusGap.medium),
      CampusSurface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('暂未开放', style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: CampusGap.small),
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              children: [
                for (final (label, icon) in const [
                  ('跳过片头片尾', CampusIcons.episodes),
                  ('弹幕', CampusIcons.messages),
                  ('下载', CampusIcons.download),
                  ('扩展', CampusIcons.puzzle),
                  ('同步', CampusIcons.sync),
                ])
                  CampusGlassChip(
                    label: label,
                    leading: CampusIcon(icon, size: 18),
                    selected: false,
                    unavailable: true,
                    onSelected: null,
                  ),
              ],
            ),
          ],
        ),
      ),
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
