import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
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
    AnimePlayerHealth.restricted => '未获授权',
    null => null,
  };
}

// 用户明确要换源时才在备选线路中择优。优先工作区的实测健康和综合评分，
// 同分用 RTT、首帧拆分，仍相同时用路由器的排序。首帧耗时不充当 RTT。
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
  if (first != second) return first > 0 && (second <= 0 || first < second);
  return a.rank != null && b.rank != null && a.rank! < b.rank!;
}

Future<({AnimePlayerSource source, bool automatic})?> showAnimeSwitchSourceSheet(
  BuildContext context, {
  required List<AnimePlayerSource> sources,
  required AnimePlayerSource current,
  required String episodeId,
  required AnimeWorkspacePort workspace,
  Stream<AnimePlayerSourceBatch> Function()? loadSources,
}) => showCampusSheet<_Choice>(
  context: context,
  builder: (_) => _SwitchSheet(
    current: current,
    episode: current.episodes.where((item) => item.episodeId == episodeId).firstOrNull,
    sources: sources,
    workspace: workspace,
    loadSources: loadSources,
  ),
);

class _SwitchSheet extends StatefulWidget {
  const _SwitchSheet({
    required this.current,
    required this.episode,
    required this.sources,
    required this.workspace,
    required this.loadSources,
  });

  final AnimePlayerSource current;
  final AnimeEpisode? episode;
  final List<AnimePlayerSource> sources;
  final AnimeWorkspacePort workspace;
  final Stream<AnimePlayerSourceBatch> Function()? loadSources;

  @override
  State<_SwitchSheet> createState() => _SwitchSheetState();
}

class _SwitchSheetState extends State<_SwitchSheet> with WidgetsBindingObserver {
  final _rows = <({AnimePlayerSource? source, String name, String reason})>[];
  final _routes = <_Route>{};
  final _differences = <_Route, Duration>{};
  final _stats = <_Route, AnimeRouteStat>{};
  final _seenIds = <String>{};
  int _reading = 0;
  StreamSubscription<AnimePlayerSourceBatch>? _search;
  String? _message;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _append([widget.current, ...widget.sources]);
    final load = widget.loadSources;
    if (load == null || widget.episode == null || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    try {
      _search = load().listen(
        (batch) => setState(() {
          _append(batch.sources);
          if (!_seenIds.contains(batch.hit.sourceId)) {
            final reason = batch.hit.status == AnimeSourceStatus.ok ? '没有本集' : batch.hit.label;
            _rows.add((source: null, name: batch.name, reason: reason));
          }
        }),
        onError: (Object error, StackTrace stack) => setState(() => _failed(error, stack)),
        onDone: () => setState(() => _search = null),
      );
    } catch (error, stack) {
      _failed(error, stack);
    }
  }

  void _failed(Object error, StackTrace stack) {
    campusLog('[AnimePlayer] action=search_sources errorType=${error.runtimeType}\n$stack');
    _message = '查找其他片源失败';
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _search != null) _cancelSearch();
  }

  void _cancelSearch() {
    _stop();
    setState(() => _message = '已停止查找');
  }

  void _stop() {
    final search = _search;
    _search = null;
    unawaited(search?.cancel().catchError((Object error, StackTrace stack) {
      campusLog('[AnimePlayer] action=cancel_sources errorType=${error.runtimeType}\n$stack');
    }));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    super.dispose();
  }

  // 禁止按集名或下标猜集，特别篇可能和正片共用一个序号。新线路只追加，不移动已有项。
  void _append(List<AnimePlayerSource> sources) {
    final episode = widget.episode;
    for (final source in sources) {
      if (_routes.contains(source.route)) continue;
      if (source != widget.current) {
        if (episode == null) continue;
        final match = source.episodes.where((item) =>
            item.subjectId == episode.subjectId &&
            item.seasonId == episode.seasonId &&
            item.episodeId == episode.episodeId).firstOrNull;
        if (match == null) continue;
        final difference = cinemaCutDiffers(
          Duration(milliseconds: episode.durationMs),
          Duration(milliseconds: match.durationMs),
        );
        if (difference != null) _differences[source.route] = difference;
      }
      _routes.add(source.route);
      _rows.add((source: source, name: source.name, reason: ''));
      if (_seenIds.add(source.sourceId)) unawaited(_readStats(source.sourceId));
    }
  }

  // 同源各批次共用一份本机统计。打开和择优都不发测速或解析请求。
  Future<void> _readStats(String id) async {
    _reading++;
    try {
      for (final stat in await widget.workspace.listRouteStats(id)) {
        if (stat.sourceId == id) _stats[(id, stat.roadKey)] = stat;
      }
    } catch (error, stack) {
      campusLog('[AnimePlayer] action=route_stats errorType=${error.runtimeType}\n$stack');
    } finally {
      if (mounted) setState(() => _reading--);
    }
  }

  void _select(AnimePlayerSource source, {bool automatic = false}) {
    if (ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop<_Choice>(context, (source: source, automatic: automatic));
    }
  }

  Widget _header() {
    final alternatives = _rows.skip(1).map((row) => row.source).nonNulls;
    final best = _search == null && _reading == 0 ? _bestAlternative(alternatives, _stats) : null;
    return Wrap(
      spacing: CampusGap.medium,
      runSpacing: CampusGap.tight,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('切换片源', style: Theme.of(context).textTheme.titleLarge),
        if (_search != null)
          FilledButton.tonalIcon(
            icon: const CampusProgressRing(size: 25, child: CampusIcon(CampusIcons.stop, size: 16)),
            label: const Text('停止查找'),
            onPressed: _cancelSearch,
          )
        else if (_routes.length == 1)
          Text(_message ?? (_rows.length == 1 ? '没有其他线路提供本集' : '暂无可切换的片源'))
        else if (_reading > 0)
          const CampusLoading(label: '读取线路记录', inline: true)
        else
          FilledButton.tonalIcon(
            icon: const CampusIcon(CampusIcons.speed),
            label: const Text('自动择优'),
            onPressed: best == null ? null : () => _select(best, automatic: true),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope<_Choice>(
    onPopInvokedWithResult: (popped, _) {
      if (popped) _stop();
    },
    child: CampusSheetPanel(
      child: ListView.builder(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(CampusGap.medium, 0, CampusGap.medium, CampusGap.medium),
        itemCount: _rows.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) return _header();
          final row = _rows[index - 1];
          final source = row.source;
          if (source == null) return ListTile(title: Text(row.name), subtitle: Text(row.reason));
          return _SourceRow(
            source: source,
            stat: _stats[source.route],
            difference: _differences[source.route],
            onTap: source.route == widget.current.route ? null : () => _select(source),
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
