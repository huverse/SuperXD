import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';

/// 线路与集号始终使用规则返回的原始下标。倒序、分段和多选只改变显示。
class AnimeSourceEpisodes extends StatefulWidget {
  const AnimeSourceEpisodes({
    super.key,
    required this.roads,
    required this.onPlay,
    required this.onDownload,
  });

  final List<AnimeRuleRoad> roads;
  final Future<void> Function(int roadIndex, int episodeIndex) onPlay;
  final Future<bool> Function(int roadIndex, int episodeIndex)? onDownload;

  @override
  State<AnimeSourceEpisodes> createState() => _AnimeSourceEpisodesState();
}

class _AnimeSourceEpisodesState extends State<AnimeSourceEpisodes> with WidgetsBindingObserver {
  late int _road = widget.roads.indexWhere((road) => road.episodes.isNotEmpty);
  final _scroll = ScrollController();
  final _selections = <int, Set<int>>{};
  final _queued = <(int, int)>{};
  int _size = 50, _page = 0;
  bool _reverse = false, _batch = false, _stop = false;
  int _processed = 0, _total = 0;
  int? _playing;

  List<AnimeRuleEpisode> get _episodes => widget.roads[_road].episodes;
  Set<int> get _selected => _selections.putIfAbsent(_road, () => <int>{});
  int get _last => (_episodes.length - 1) ~/ _size;
  bool get _busy => _total > 0 || _playing != null;
  bool get _active => mounted && ModalRoute.isCurrentOf(context) == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _total > 0) _stop = true;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scroll.dispose();
    super.dispose();
  }

  void _switchView({int? road, int? size, bool? reverse, int? page}) {
    if (_busy) return;
    setState(() {
      _road = road ?? _road;
      _size = size ?? _size;
      _reverse = reverse ?? _reverse;
      _page = page ?? (_reverse ? _last : 0);
    });
    // 倒序按钮常驻，用户可能已经滚到分段末尾。切换后从新分段首集展示。
    _scroll.jumpTo(0);
  }

  Future<void> _tap(int index) async {
    if (_busy || !_active) return;
    if (_batch) {
      setState(() {
        if (!_selected.remove(index)) _selected.add(index);
      });
      return;
    }
    setState(() => _playing = index);
    try {
      await widget.onPlay(_road, index);
    } catch (error, stack) {
      campusLog('[Anime] action=source_play errorType=${error.runtimeType}\n$stack');
      if (mounted && _active) showCampusToast(context, '暂时无法播放');
    } finally {
      if (mounted) setState(() => _playing = null);
    }
  }

  // 只提交当前线路的勾选。退出或退后台时等本集回执，不再启动下一集。
  Future<void> _submit() async {
    final download = widget.onDownload;
    if (download == null || _busy || _selected.isEmpty || !_active) return;
    final road = _road;
    final selected = _selected;
    final indices = selected.toList()..sort();
    setState(() {
      _total = indices.length;
      _processed = 0;
      _stop = false;
    });
    var added = 0;
    var unknown = false;
    try {
      for (final index in indices) {
        if (_stop || !_active) break;
        final success = await download(road, index);
        if (!mounted) return;
        setState(() {
          _processed++;
          if (success) {
            added++;
            _queued.add((road, index));
            selected.remove(index);
          }
        });
      }
    } catch (error, stack) {
      campusLog('[Anime] action=source_download errorType=${error.runtimeType}\n$stack');
      unknown = true;
    } finally {
      if (mounted) {
        setState(() {
          _total = 0;
          _batch = _selections.values.any((items) => items.isNotEmpty);
        });
        if (_active) {
          final message = unknown
              ? '有任务未确认，请核对下载列表'
              : selected.isEmpty
              ? '已加入 $added 集'
              : '已加入 $added 集，${selected.length} 集未加入';
          showCampusToast(context, message);
        }
      }
    }
  }

  Widget _roads(BuildContext context) {
    final height = campusTextHeight(context, '线路', style: Theme.of(context).textTheme.bodyMedium);
    return SizedBox(
      height: math.max(48, height + CampusGap.section),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: widget.roads.length,
        separatorBuilder: (_, _) => const SizedBox(width: CampusGap.small),
        itemBuilder: (context, index) {
          final road = widget.roads[index];
          final name = road.name.isEmpty ? '线路 ${index + 1}' : road.name.replaceAll(RegExp(r'[\r\n]+'), ' ');
          final prefix = name.characters.take(12).toString();
          return Center(
            child: Tooltip(
              message: name,
              child: CampusGlassChip(
                label: name.length > prefix.length ? '$prefix…${index + 1}' : name,
                selected: index == _road,
                leading: const CampusIcon(CampusIcons.video, size: 16),
                unavailable: road.episodes.isEmpty,
                onSelected: _busy ? null : (_) => _switchView(road: index),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _segments() => Row(
    spacing: CampusGap.small,
    children: [
      Expanded(
        child: SingleChildScrollView(
          key: ValueKey((_road, _size, _reverse)),
          scrollDirection: Axis.horizontal,
          child: Row(
            spacing: CampusGap.small,
            children: [
              for (var i = 0; i <= _last; i++) _segment(_reverse ? _last - i : i),
            ],
          ),
        ),
      ),
      TextButton.icon(
        icon: const CampusIcon(CampusIcons.episodes, size: 16),
        label: Text(_size == 50 ? '100 集' : '50 集'),
        onPressed: _busy ? null : () => _switchView(size: _size == 50 ? 100 : 50),
      ),
    ],
  );

  Widget _segment(int index) => CampusGlassChip(
    label: '${index * _size + 1}–${math.min((index + 1) * _size, _episodes.length)}',
    leading: const CampusIcon(CampusIcons.services, size: 16),
    selected: _page == index,
    onSelected: _busy ? null : (_) => _switchView(page: index),
  );

  Widget _grid(BuildContext context, int start, int end) {
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(color: CampusPalette.of(context).onSurface);
    final width = campusTextWidth(context, '第${_episodes.length}集', style: style) + 48;
    final height = math.max(48.0, campusTextHeight(context, '第1集', style: style) + CampusGap.section);
    return SliverLayoutBuilder(
      builder: (context, constraints) => SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: math.max(1, (constraints.crossAxisExtent + CampusGap.small) ~/ (width + CampusGap.small)),
          mainAxisExtent: height,
          crossAxisSpacing: CampusGap.small,
          mainAxisSpacing: CampusGap.tight,
        ),
        itemCount: end - start,
        itemBuilder: (context, i) => _episode(context, _reverse ? end - i - 1 : start + i, style),
      ),
    );
  }

  Widget _episode(BuildContext context, int index, TextStyle style) {
    final name = _episodes[index].name;
    final selected = _batch && _selected.contains(index);
    final queued = _batch && _queued.contains((_road, index));
    final actionIcon = !_batch ? CampusIcons.resume : queued ? CampusIcons.success : CampusIcons.download;
    return Semantics(
      key: ValueKey((_road, index)),
      selected: _batch ? selected : null,
      label: !_batch ? '播放' : queued ? '已加入' : '选择下载',
      child: Tooltip(
        message: name,
        child: FilledButton(
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
            backgroundBuilder: (_, states, child) => CampusTonalSurface(
              states: selected ? {...states, WidgetState.selected} : states,
              neutral: true,
              child: child!,
            ),
          ),
          onPressed: _busy || queued ? null : () => _tap(index),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: CampusGap.tight,
            children: [
              if (_playing == index)
                const CampusProgressRing(size: 24, child: CampusIcon(CampusIcons.resume, size: 14))
              else
                CampusIcon(selected && MediaQuery.highContrastOf(context) ? CampusIcons.check : actionIcon, size: 16),
              Flexible(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: style)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _actions(int start, int end) {
    if (!_batch) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        spacing: CampusGap.small,
        children: [
          Flexible(
            child: TextButton.icon(
              onPressed: _busy ? null : () => _switchView(reverse: !_reverse),
              icon: const CampusIcon(CampusIcons.arrange, size: 16),
              label: Text(_reverse ? '正序' : '倒序'),
            ),
          ),
          Flexible(
            child: FilledButton.icon(
              onPressed: _busy ? null : () {
                if (widget.onDownload == null) {
                  showCampusToast(context, '当前工作区未接入离线下载');
                  return;
                }
                setState(() => _batch = true);
              },
              icon: const CampusIcon(CampusIcons.download, size: 16),
              label: const Text('批量下载'),
            ),
          ),
        ],
      );
    }
    if (_total > 0) {
      return FilledButton.icon(
        onPressed: _stop ? null : () => setState(() => _stop = true),
        icon: CampusProgressRing(
          size: 26,
          progress: _processed / _total,
          child: const CampusIcon(CampusIcons.stop, size: 16),
        ),
        label: Text('${_stop ? '正在停止' : '停止加入'}  $_processed/$_total'),
      );
    }
    final available = [for (var i = start; i < end; i++) if (!_queued.contains((_road, i))) i];
    final all = available.every(_selected.contains);
    return Row(
      spacing: CampusGap.tight,
      children: [
        IconButton(
          tooltip: '取消多选',
          onPressed: () => setState(() {
            _batch = false;
            _selections.clear();
          }),
          icon: const CampusIcon(CampusIcons.close),
        ),
        IconButton(
          tooltip: all ? '取消本段全选' : '全选本段',
          onPressed: available.isEmpty ? null : () => setState(() {
            if (all) {
              _selected.removeAll(available);
            } else {
              _selected.addAll(available);
            }
          }),
          icon: CampusIcon(all ? CampusIcons.invertSelection : CampusIcons.selectMultiple),
        ),
        Expanded(
          child: FilledButton.icon(
            style: campusProminent,
            onPressed: _selected.isEmpty ? null : _submit,
            icon: const CampusIcon(CampusIcons.download, size: 16),
            label: Text('加入下载（${_selected.length}）', textAlign: TextAlign.center),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_road < 0) return const Center(child: Text('暂无可选分集'));
    final start = _page * _size;
    final end = math.min(start + _size, _episodes.length);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: CustomScrollView(
            controller: _scroll,
            slivers: [
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _roads(context),
                    if (_episodes.length > 50) _segments(),
                    const SizedBox(height: CampusGap.small),
                  ],
                ),
              ),
              _grid(context, start, end),
            ],
          ),
        ),
        CampusToastAnchor(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: CampusGap.small),
            child: _actions(start, end),
          ),
        ),
      ],
    );
  }
}
