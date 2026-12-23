import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';
import 'package:superxd/toolbox/cinema/cinema_models.dart';

typedef _Choice = ({AnimePlayerSource source, bool automatic});
typedef _Route = (String, String);
typedef _Stats = Map<_Route, AnimeRouteStat>;

extension on AnimePlayerSource {
  _Route get route => (sourceId, roadKey);

  String? get status => switch (health) {
    AnimePlayerHealth.ok => '正常',
    AnimePlayerHealth.needVerify => '需验证',
    AnimePlayerHealth.rateLimited => '限流',
    AnimePlayerHealth.timeout => '超时',
    AnimePlayerHealth.unavailable => '不可用',
    null => null,
  };
}

// 按源读取一次本机统计。面板打开和择优都不发测速或解析请求。
Future<_Stats> _readStats(AnimeWorkspacePort workspace, Iterable<AnimePlayerSource> sources) async {
  final routes = sources.map((source) => source.route).toSet();
  final result = <_Route, AnimeRouteStat>{};
  for (final id in routes.map((route) => route.$1).toSet()) {
    try {
      for (final stat in await workspace.listRouteStats(id)) {
        final route = (id, stat.roadKey);
        if (stat.sourceId == id && routes.contains(route)) result[route] = stat;
      }
    } catch (error, stack) {
      // 统计只用于辅助选择。单个片源的本机记录读不到时仍可手选。
      campusLog('[AnimePlayer] action=route_stats errorType=${error.runtimeType}\n$stack');
    }
  }
  return result;
}

// 用户明确要换源时才在备选线路中择优。优先工作区的实测健康和综合评分，
// 同分用 RTT、首帧拆分，仍相同时保持传入顺序。首帧耗时不充当 RTT。
AnimePlayerSource? _bestAlternative(Iterable<AnimePlayerSource> sources, _Stats stats) {
  AnimePlayerSource? best;
  for (final source in sources) {
    final stat = stats[source.route];
    if (source.health != null && source.health != AnimePlayerHealth.ok) continue;
    if (source.health == null && source.rttMs == null && source.score == null && (stat?.successes ?? 0) <= 0) continue;
    if (best == null || _better(source, best, stats)) best = source;
  }
  return best;
}

bool _better(AnimePlayerSource a, AnimePlayerSource b, _Stats stats) {
  if (a.health != b.health) return a.health == AnimePlayerHealth.ok;
  if (a.score != b.score) return (a.score ?? -1) > (b.score ?? -1);
  if (a.rttMs != b.rttMs) return (a.rttMs ?? double.infinity) < (b.rttMs ?? double.infinity);

  double successRate(AnimeRouteStat? stat) {
    final total = (stat?.successes ?? 0) + (stat?.failures ?? 0);
    return total == 0 ? 0.5 : stat!.successes / total;
  }

  final left = stats[a.route], right = stats[b.route];
  final rate = successRate(left).compareTo(successRate(right));
  if (rate != 0) return rate > 0;
  final first = left?.firstFrameMs ?? 0, second = right?.firstFrameMs ?? 0;
  return first > 0 && (second <= 0 || first < second);
}

Future<({AnimePlayerSource source, bool automatic})?> showAnimeSwitchSourceSheet(
  BuildContext context, {
  required List<AnimePlayerSource> sources,
  required AnimePlayerSource current,
  required String episodeId,
  required AnimeWorkspacePort workspace,
}) {
  // 禁止按集名或下标猜集，特别篇可能和正片共用一个序号。
  final episode = current.episodes.where((item) => item.episodeId == episodeId).firstOrNull;
  final routes = <_Route, AnimePlayerSource>{current.route: current};
  final differences = <_Route, Duration>{};
  if (episode != null) {
    for (final source in sources) {
      if (routes.containsKey(source.route)) continue;
      final match = source.episodes.where((item) =>
          item.subjectId == episode.subjectId &&
          item.seasonId == episode.seasonId &&
          item.episodeId == episodeId).firstOrNull;
      if (match == null) continue;
      routes[source.route] = source;
      final difference = cinemaCutDiffers(
        Duration(milliseconds: episode.durationMs),
        Duration(milliseconds: match.durationMs),
      );
      if (difference != null) differences[source.route] = difference;
    }
  }
  final options = routes.values.toList(growable: false);
  final pending = _readStats(workspace, options);
  return showCampusSheet<_Choice>(
    context: context,
    builder: (context) => CampusSheetPanel(
      child: FutureBuilder<_Stats>(
        future: pending,
        builder: (context, snapshot) {
          final stats = snapshot.data ?? const <_Route, AnimeRouteStat>{};
          final best = _bestAlternative(options.skip(1), stats);
          void select(AnimePlayerSource source, {bool automatic = false}) {
            if (ModalRoute.isCurrentOf(context) == true) {
              Navigator.pop<_Choice>(context, (source: source, automatic: automatic));
            }
          }
          return ListView.builder(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(CampusGap.medium, 0, CampusGap.medium, CampusGap.medium),
            itemCount: options.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Wrap(
                  spacing: CampusGap.medium,
                  runSpacing: CampusGap.tight,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('切换片源', style: Theme.of(context).textTheme.titleLarge),
                    if (options.length == 1)
                      const Text('没有其他线路提供本集')
                    else if (!snapshot.hasData)
                      const CampusLoading(label: '读取线路记录', inline: true)
                    else
                      FilledButton.tonalIcon(
                        icon: const CampusIcon(CampusIcons.speed),
                        label: const Text('自动择优'),
                        onPressed: best == null ? null : () => select(best, automatic: true),
                      ),
                  ],
                );
              }
              final source = options[index - 1];
              final selected = source.route == current.route;
              return _SourceRow(
                source: source,
                stat: stats[source.route],
                difference: differences[source.route],
                onTap: selected ? null : () => select(source),
              );
            },
          );
        },
      ),
    ),
  );
}

class _SourceRow extends StatelessWidget {
  const _SourceRow({required this.source, required this.stat, required this.difference, required this.onTap});

  final AnimePlayerSource source;
  final AnimeRouteStat? stat;
  final Duration? difference;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final theme = Theme.of(context).textTheme;
    final status = source.status ?? switch (stat) {
      AnimeRouteStat(successes: > 0) => '曾播成功',
      AnimeRouteStat(failures: > 0) => '曾播失败',
      _ => source.rttMs == null ? '未测速' : '已测速',
    };
    final labels = {source.roadName, source.ruleName}..removeAll(['', source.name]);
    final selected = onTap == null;
    return CampusSurface(
      selected: selected,
      margin: const EdgeInsets.only(top: CampusGap.small),
      padding: const EdgeInsets.all(CampusGap.medium),
      onTap: onTap,
      child: Row(
        spacing: CampusGap.medium,
        children: [
          CampusIcon(selected ? CampusIcons.check : CampusIcons.swapDevice),
          Expanded(
            child: Column(
              spacing: CampusGap.tight,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(source.name, style: theme.titleMedium),
                if (labels.isNotEmpty)
                  DotSeparatedText(labels.join(' · '), style: theme.bodyMedium?.copyWith(color: palette.onSurfaceVariant)),
                Wrap(
                  spacing: CampusGap.small,
                  runSpacing: CampusGap.tight,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (selected) const Text('当前'),
                    DecoratedBox(
                      decoration: ShapeDecoration(color: palette.outlineSubtle, shape: const StadiumBorder()),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.hairline),
                        child: Text(status, style: theme.bodyMedium),
                      ),
                    ),
                    if (source.rttMs case final ms?) Text('RTT $ms ms'),
                    if (stat?.firstFrameMs case final ms? when ms > 0) Text('首帧 $ms ms'),
                    if (difference case final delta?)
                      Text('比当前${delta.isNegative ? '短' : '长'} ${delta.abs().inMinutes} 分钟',
                        style: theme.bodyMedium?.copyWith(color: palette.attentionText)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
