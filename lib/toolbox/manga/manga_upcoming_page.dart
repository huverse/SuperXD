import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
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
import 'package:superxd/toolbox/manga/manga_chapter_download.dart' show mangaCanAct;
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart' show mangaActivityEmpty;
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaUpcomingPage extends StatefulWidget {
  const MangaUpcomingPage({
    super.key,
    required this.service,
    required this.runtime,
    this.onCheck,
    this.incognito = false,
    this.now,
  });

  final MangaService service;
  final ToolboxRuntime runtime;
  final VoidCallback? onCheck;
  final bool incognito;
  final DateTime Function()? now;

  @override
  State<MangaUpcomingPage> createState() => _MangaUpcomingPageState();
}

const _days = 14;
const _motion = Duration(milliseconds: 200);
const _coverWidth = 40.0;
const _titleInset = CampusGap.medium + _coverWidth + CampusGap.large;

DateTime _date(DateTime day) => DateTime.utc(day.year, day.month, day.day);
String _weekday(DateTime day) => '周${'一二三四五六日'[day.weekday - 1]}';
String _shortDate(DateTime day) => '${day.month}/${day.day}';

class _Forecast {
  _Forecast(this.start);

  // 这里的 UTC 年月日只表示校园日历格。真实的午夜一律由 campusMoment 换算。
  final DateTime start;
  final counts = <DateTime, int>{};
  final legacy = <DateTime, List<MangaUpcomingEntry>>{};

  DateTime day(int index) => start.add(Duration(days: index));

  DateTime? jumpFrom(int index) {
    for (var i = index + 1; i < _days; i++) {
      if ((counts[day(i)] ?? 0) > 0) return day(i);
    }
    for (var i = index - 1; i >= 0; i--) {
      if ((counts[day(i)] ?? 0) > 0) return day(i);
    }
    return null;
  }
}

class _MangaUpcomingPageState extends State<MangaUpcomingPage> {
  late Future<_Forecast> _forecast;
  late final AppLifecycleListener _lifecycle;
  final _strip = ScrollController(keepScrollOffset: false);
  (int, double, double)? _centered;
  DateTime? _selected;
  Timer? _midnight;
  Completer<void>? _cancel;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_refresh);
    _lifecycle = AppLifecycleListener(onResume: _reload, onHide: _stop);
    _forecast = _load();
  }

  @override
  void didUpdateWidget(MangaUpcomingPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service == widget.service) return;
    oldWidget.service.removeListener(_refresh);
    _stop();
    _cancel = null;
    widget.service.addListener(_refresh);
    _selected = null;
    _forecast = _load();
  }

  @override
  void dispose() {
    widget.service.removeListener(_refresh);
    _stop();
    _midnight?.cancel();
    _lifecycle.dispose();
    _strip.dispose();
    super.dispose();
  }

  // 服务通知和唤醒可早于下一帧。立即接住快错，FutureBuilder 仍在重建后展示同一读取结果。
  Future<_Forecast> _load() => readMangaData(() async {
    final now = widget.now?.call() ?? DateTime.now().toUtc();
    final forecast = _Forecast(_date(campusInstant(now)));
    _midnight?.cancel();
    final next = campusMoment(formatCampusDate(forecast.day(1)), 0);
    _midnight = Timer(next.difference(now), _reload);
    if (_selected == null || _selected!.isBefore(forecast.start) || !_selected!.isBefore(forecast.day(_days))) {
      _selected = forecast.start;
    }

    final workspace = widget.service.workspace;
    if (workspace case final MangaActivityWorkspacePort activity) {
      final summaries = await activity.upcomingDaySummaries(days: _days, now: now);
      for (final summary in summaries) {
        forecast.counts[_date(summary.day)] = summary.count;
      }
    } else {
      for (final entry in await workspace.upcomingCalendar(days: _days)) {
        final day = _date(entry.day);
        final group = forecast.legacy[day] ??= [];
        group.add(entry);
        forecast.counts[day] = group.length;
      }
    }
    return forecast;
  })..ignore();

  // 服务刷新时分页列表也会回读。只有独立回读（如跨日、回前台）才另推列表修订。
  void _refresh() => setState(() {
    _forecast = _load();
  });

  void _reload() {
    _revision++;
    _refresh();
  }

  void _select(DateTime day) => setState(() {
    _selected = day;
    // 手动横拖后重选同一天也要重新定位，普通重建则保留滚动位置。
    _centered = null;
  });

  void _stop() {
    if (_cancel?.isCompleted == false) _cancel!.complete();
  }

  Future<void> _check() async {
    final service = widget.service;
    final revision = service.restoreRevision;
    final lock = service.lockRevision;
    bool current() => mounted && service == widget.service && mangaCanAct(context, service, revision, lockRevision: lock);
    if (!current() || _cancel != null) return;
    // 从更新页进入时复用该页的检查、停止和结果摘要。
    if (widget.onCheck case final check?) {
      if (Navigator.canPop(context)) Navigator.pop(context);
      check();
      return;
    }
    final cancel = Completer<void>();
    setState(() => _cancel = cancel);
    try {
      final result = await service.workspace.updateLibrary(cancel: cancel.future);
      if (mounted && current()) showCampusToast(context, mangaUpdateSummary(result));
    } catch (error, stack) {
      if (mounted && current()) {
        showMangaError(context, error, stack, message: mangaRemoteError(error, '更新失败'));
      } else {
        campusLog('[Manga] action=upcomingUpdate errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted && _cancel == cancel) setState(() => _cancel = null);
      service.refresh();
    }
  }

  Future<void> _open(int id) async {
    final service = widget.service;
    if (!mangaCanAct(context, service, service.restoreRevision)) return;
    await Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(service: service, runtime: widget.runtime, mangaId: id),
      ),
    );
    if (mounted && widget.service == service) _reload();
  }

  Widget _empty(_Forecast forecast, int index) {
    final day = forecast.jumpFrom(index);
    if (day == null) {
      return mangaActivityEmpty(
        context, CampusIcons.today, '未来两周暂无预计更新',
        action: _cancel == null
            ? mangaAction('检查更新', CampusIcons.sync, _check)
            : mangaAction('停止', CampusIcons.stop, _stop, busy: true),
      );
    }
    final palette = CampusPalette.of(context);
    return mangaActivityEmpty(
      context, CampusIcons.today, '当天暂无预计更新',
      action: FilledButton.tonalIcon(
        style: FilledButton.styleFrom(
          foregroundColor: palette.primary,
          backgroundColor: palette.selectedFill,
          minimumSize: const Size.square(kMinInteractiveDimension),
        ),
        onPressed: () => _select(day),
        icon: const CampusIcon(CampusIcons.today, size: 20),
        label: DotSeparatedText('看${_weekday(day)} ${_shortDate(day)} · ${forecast.counts[day]}本'),
      ),
    );
  }

  Widget _row(BuildContext context, MangaUpcomingEntry entry) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final title = text.titleMedium?.copyWith(
      fontSize: CampusFontSize.body, fontWeight: FontWeight.w600, height: 1.5, color: palette.onSurface,
    );
    final subtitle = [
      if (entry.intervalDays case final days?) '约每$days天更新',
      if (entry.sourceName.isNotEmpty) entry.sourceName,
    ].join(' · ');
    return InkWell(
      onTap: () => _open(entry.mangaId),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(CampusGap.medium, CampusGap.medium, 0, CampusGap.medium),
        child: Row(
          children: [
            SizedBox(
              width: _coverWidth,
              height: 60,
              child: MangaCoverTile(path: entry.coverPath, thumbnail: true, fallbackTitle: entry.title),
            ),
            const SizedBox(width: CampusGap.large),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: CampusGap.tight,
                children: [
                  if (MediaQuery.textScalerOf(context).scale(CampusFontSize.body) > CampusFontSize.body * 1.3)
                    BalancedText(entry.title, style: title)
                  else
                    MangaBookTitle(entry.title, maxLines: 2, style: title),
                  if (subtitle.isNotEmpty)
                    DotSeparatedText(subtitle, style: text.bodyMedium?.copyWith(
                      fontSize: CampusFontSize.secondary, fontWeight: FontWeight.w500,
                      height: 20 / CampusFontSize.secondary, color: palette.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    )),
                ],
              ),
            ),
            const SizedBox(width: CampusGap.tight),
            SizedBox.square(
              dimension: kMinInteractiveDimension,
              child: Center(child: CampusIcon(CampusIcons.next, size: 20, color: palette.onSurfaceVariant)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _books(_Forecast forecast, int index, bool wide) {
    final day = forecast.day(index);
    final workspace = widget.service.workspace;
    final activity = workspace is MangaActivityWorkspacePort ? workspace as MangaActivityWorkspacePort : null;
    return MangaPagedList<MangaUpcomingEntry>(
      key: const ValueKey('manga-upcoming-books'),
      service: widget.service,
      searching: false,
      hint: '',
      filter: day,
      projection: activity == null ? forecast : _revision,
      idOf: activity == null ? null : (entry) => entry.mangaId,
      load: (_, offset, limit) async => (forecast.legacy[day] ?? const []).skip(offset).take(limit).toList(),
      loadCursor: activity == null ? null : (after, limit) async {
        final page = await activity.upcomingBooksForDay(day, after: after as MangaUpcomingCursor?, limit: limit);
        return MangaPagedCursorPage<MangaUpcomingEntry>(
          items: page.items, hasMore: page.hasMore, nextCursor: page.nextCursor,
        );
      },
      emptyBuilder: (_, _) => _empty(forecast, index),
      sliverBuilder: (context, items) => SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: wide ? 0 : CampusGap.large),
        sliver: CampusSliverCard(
          sliver: SliverList.builder(
            itemCount: items.length,
            itemBuilder: (context, i) => CampusCardRow(
              first: i == 0,
              last: i == items.length - 1,
              child: Column(
                children: [
                  if (i > 0)
                    Divider(
                      height: 1, indent: _titleInset, endIndent: CampusGap.medium,
                      color: CampusPalette.of(context).outlineSubtle,
                    ),
                  _row(context, items[i]),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _center(int index, double width, double viewport) {
    final target = (index, width, viewport);
    if (_centered == target && _strip.hasClients) return;
    _centered = target;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _centered != target || !_strip.hasClients) return;
      final position = _strip.position;
      final center = CampusGap.large + (width + CampusGap.small) * index + width / 2;
      final offset = (center - position.viewportDimension / 2).clamp(0.0, position.maxScrollExtent).toDouble();
      if (offset == position.pixels) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        _strip.jumpTo(offset);
      } else {
        unawaited(_strip.animateTo(offset, duration: _motion, curve: Curves.easeOutCubic));
      }
    });
  }

  Widget _dates(BuildContext context, _Forecast forecast, int selected, {required bool wide, double viewport = 0}) {
    final palette = CampusPalette.of(context);
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(
      fontWeight: FontWeight.w500, fontSize: CampusFontSize.secondary, height: wide ? 1.1 : 1.35,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final numbers = style.copyWith(fontWeight: FontWeight.w600);
    final width = wide ? kMinInteractiveDimension : math.max(60.0, campusTextWidth(context, '12/29', style: numbers) + CampusGap.large);
    final height = wide ? 64.0 : 80.0;
    final gap = wide ? CampusGap.tight : CampusGap.small;
    final columns = wide ? DateTime.daysPerWeek : _days;
    final leading = wide ? forecast.start.weekday - DateTime.monday : 0;
    final rows = (leading + _days + columns - 1) ~/ columns;
    double left(int index) => (leading + index) % columns * (width + gap);
    double top(int index) => ((leading + index) ~/ columns) * (height + gap);
    final radius = BorderRadius.circular(CampusGap.large);
    Widget cell(int index) {
      final day = forecast.day(index);
      final count = forecast.counts[day] ?? 0;
      final label = switch (index) {
        0 => '今天',
        1 => '明天',
        _ => _weekday(day),
      };
      final current = index == selected;
      final today = index == 0;
      final color = current ? Colors.white : today ? palette.accentText : count > 0 ? palette.onSurface : palette.onSurfaceVariant;
      return Semantics(
        key: ValueKey('manga-upcoming-day-$index'),
        selected: current,
        button: true,
        onTap: () => _select(day),
        excludeSemantics: true,
        label: '$label ${_shortDate(day)}，${count == 0 ? "暂无预计更新" : "预计更新 $count 本"}',
        child: DecoratedBox(
          key: ValueKey('manga-upcoming-outline-$index'),
          decoration: BoxDecoration(
            borderRadius: radius,
            // 浅色云雾会降低强调文字对比度，今天未选中时单独铺底。
            color: today && !current && !palette.isDark ? Colors.white : null,
            border: today && !current ? Border.all(color: palette.accentText, width: 1.5) : null,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => _select(day),
              borderRadius: radius,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  Text(label, style: style.copyWith(color: color), maxLines: 1),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(_shortDate(day), style: numbers.copyWith(color: color), maxLines: 1),
                  ),
                  if (count == 0)
                    SizedBox(height: math.max(20.0, campusTextHeight(context, '0', style: numbers)))
                  else
                    Container(
                      key: ValueKey('manga-upcoming-count-$index'),
                      padding: const EdgeInsets.symmetric(horizontal: CampusGap.tight),
                      constraints: const BoxConstraints(minWidth: CampusGap.section, minHeight: 20),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(CampusGap.large),
                        color: current ? Colors.black.withValues(alpha: .22) : palette.selectedFill,
                      ),
                      child: Center(
                        widthFactor: 1, heightFactor: 1,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('$count', maxLines: 1, style: numbers.copyWith(color: current ? Colors.white : palette.primary)),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final dates = SizedBox(
      width: columns * (width + gap) - gap,
      height: rows * (height + gap) - gap,
      child: Stack(
        children: [
          AnimatedPositioned(
            duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : _motion,
            curve: Curves.easeOutCubic,
            left: left(selected), top: top(selected), width: width, height: height,
            child: DecoratedBox(
              key: const ValueKey('manga-upcoming-highlight'),
              decoration: BoxDecoration(borderRadius: radius, color: palette.accent),
            ),
          ),
          for (var i = 0; i < _days; i++)
            Positioned(left: left(i), top: top(i), width: width, height: height, child: cell(i)),
        ],
      ),
    );
    if (wide) return dates;
    _center(selected, width, viewport);
    return SingleChildScrollView(
      controller: _strip,
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.tight, CampusGap.large, CampusGap.medium),
      child: dates,
    );
  }

  Widget _content(_Forecast forecast, int index) => LayoutBuilder(
    builder: (context, box) {
      final wide = box.maxWidth >= 840;
      if (wide) _centered = null;
      final dates = MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: Builder(builder: (context) => _dates(context, forecast, index, wide: wide, viewport: box.maxWidth)),
      );
      final books = Expanded(child: _books(forecast, index, wide));
      if (!wide) {
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [dates, books]),
          ),
        );
      }
      return Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360 + CampusGap.section + 560),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CampusGap.section,
              children: [
                SizedBox(
                  key: const ValueKey('manga-upcoming-calendar'),
                  width: 360,
                  child: CampusScrollFade(
                    child: SingleChildScrollView(
                      padding: campusScrollPadding(context, const EdgeInsets.only(top: CampusGap.tight)),
                      child: dates,
                    ),
                  ),
                ),
                books,
              ],
            ),
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<_Forecast>(
    key: ValueKey((widget.service, widget.service.restoreRevision)),
    future: _forecast,
    builder: (context, snapshot) {
      final loading = snapshot.connectionState != ConnectionState.done;
      final data = snapshot.data;
      final index = data == null ? 0 : _selected!.difference(data.start).inDays.clamp(0, _days - 1);
      return Scaffold(
        appBar: mangaAppBar(
          context, '预计日历',
          onBack: () => Navigator.maybePop(context),
          incognito: widget.incognito,
          actions: [
            if (data != null && index > 0)
              CampusGlassCircleButton(
                size: 44,
                label: '回到今天',
                icon: const CampusIcon(CampusIcons.today),
                onPressed: loading ? null : () => _select(data.start),
              ),
          ],
        ),
        body: SafeArea(
          bottom: false,
          child: !loading && snapshot.hasError
              ? Center(child: CampusLoadError(message: mangaRemoteError(snapshot.error, '读取失败'), onRetry: _reload))
              : data == null
              ? const Center(child: CampusLoading(label: '读取中'))
              : CampusReloadGuard(loading: loading, child: _content(data, index)),
        ),
      );
    },
  );
}
