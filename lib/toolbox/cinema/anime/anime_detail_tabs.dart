import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_character_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_related.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';

enum _Section {
  summary('概览', CampusIcons.info),
  episodes('分集', CampusIcons.episodes),
  comments('吐槽', CampusIcons.messages),
  cast('角色', CampusIcons.account),
  related('关联', CampusIcons.mergeSchedule),
  staff('制作人员', CampusIcons.switchAccount);

  const _Section(this.label, this.icon);
  final String label;
  final IconData icon;
}

class AnimeDetailTabs extends StatefulWidget {
  const AnimeDetailTabs({
    super.key,
    required this.subject,
    required this.port,
    required this.canOpenManga,
    required this.overview,
    required this.onOpen,
  });

  final AnimeSubject subject;
  final AnimeDetailPort? port;
  final bool Function() canOpenManga;
  final WidgetBuilder overview;
  final ValueChanged<AnimeSubject> onOpen;

  @override
  State<AnimeDetailTabs> createState() => _AnimeDetailTabsState();
}

class _AnimeDetailTabsState extends State<AnimeDetailTabs> {
  static const _limit = 20;
  _Section _current = _Section.summary;
  final _loading = <_Section>{};
  final _failed = <_Section>{};
  final _comments = <AnimeDetailComment>[];
  final _episodes = <AnimeEpisode>[];
  final _episodeIds = <String>{};
  int? _nextEpisode = 0;
  bool _more = true;
  List<AnimeCharacterProfile>? _cast;
  List<AnimePerson>? _staff;
  AnimeSeries? _series;

  // 只取当前标签需要的资料，切走仍接收已发出的响应。返回时沿用原列表及分页位置。
  Future<void> _load(_Section section, {bool append = false}) async {
    final port = widget.port;
    final id = widget.subject.bangumiId;
    if (port == null || id == null || _loading.contains(section)) return;
    final loaded = switch (section) {
      _Section.summary => true,
      _Section.episodes => _nextEpisode == null || (!append && _episodes.isNotEmpty),
      _Section.comments => !_more || (!append && _comments.isNotEmpty),
      _Section.cast => _cast != null,
      _Section.related => _series != null,
      _Section.staff => _staff != null,
    };
    if (loaded) return;
    if (!port.browseAllowed) {
      setState(() => _failed.add(section));
      return;
    }
    setState(() {
      _loading.add(section);
      _failed.remove(section);
    });
    try {
      switch (section) {
        case _Section.summary:
          break;
        case _Section.episodes:
          final next = await port.fetchSubjectEpisodes(id, offset: _nextEpisode!);
          _episodes.addAll(next.items.where((e) => _episodeIds.add(e.episodeId)));
          _nextEpisode = next.hasMore && next.nextOffset > _nextEpisode! ? next.nextOffset : null;
        case _Section.comments:
          final next = await port.fetchSubjectComments(id, limit: _limit, offset: _comments.length);
          _comments.addAll(next);
          _more = next.length >= _limit;
        case _Section.cast:
          _cast = await port.fetchSubjectCharacters(id);
        case _Section.related:
          _series = await port.fetchRelationGraph(id, root: widget.subject);
        case _Section.staff:
          _staff = await port.fetchSubjectStaff(id);
      }
    } catch (error, stack) {
      campusLog('[Anime] action=detail_${section.name} errorType=${error.runtimeType}\n$stack');
      _failed.add(section);
    } finally {
      if (mounted) setState(() => _loading.remove(section));
    }
  }

  Widget _tabs() => SingleChildScrollView(
    padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
    scrollDirection: Axis.horizontal,
    child: Row(
      spacing: CampusGap.small,
      children: [
        for (final item in _Section.values)
          CampusGlassChip(
            label: item.label,
            leading: CampusIcon(item.icon, size: 16),
            selected: _current == item,
            onSelected: (selected) {
              if (!selected) return;
              setState(() => _current = item);
              unawaited(_load(item));
            },
          ),
      ],
    ),
  );

  Widget _message(String label) => SliverToBoxAdapter(child: Center(child: Text(label)));

  Widget _waiting() => SliverToBoxAdapter(
    child: Center(child: CampusProgressRing(size: 36, child: CampusIcon(_current.icon, size: 18))),
  );

  Widget _retry() => SliverToBoxAdapter(
    child: CampusLoadError(message: '${_current.label}加载失败', onRetry: () => _load(_current, append: true)),
  );

  Future<void> _discussion(AnimeDetailPort port, int episodeId) => showCampusSheet<void>(
    context: context,
    builder: (context) => AnimePosterScope(
      detail: port,
      child: CampusSheetPanel(
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: [
                    Expanded(child: Text('分集评论', style: Theme.of(context).textTheme.titleLarge)),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.maybePop(context),
                      icon: const CampusIcon(CampusIcons.close),
                    ),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.all(CampusGap.large),
              sliver: AnimeCommentsSliver(
                action: 'episode_comments',
                load: () => port.fetchEpisodeComments(episodeId),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _episode(AnimeEpisode item) {
    final label = switch (item.kind) {
      AnimeEpisodeKind.main => '正片',
      AnimeEpisodeKind.sp => '特别篇',
      AnimeEpisodeKind.ova => 'OVA',
      AnimeEpisodeKind.movie => '剧场版',
      AnimeEpisodeKind.recap => '总集篇',
      AnimeEpisodeKind.pv => '预告',
      AnimeEpisodeKind.op => 'OP',
      AnimeEpisodeKind.ed => 'ED',
      AnimeEpisodeKind.mad => 'MAD',
      AnimeEpisodeKind.other => '其他',
    };
    final number = item.episodeNumber;
    final title = item.titleCn.isEmpty ? item.title : item.titleCn;
    final text = Theme.of(context).textTheme;
    final meta = [
      if (item.airDate case final date?) formatCampusDate(campusInstant(date)),
      if (item.duration.isNotEmpty) item.duration,
    ];
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CampusGap.tight,
        children: [
          Text(number > 0 ? '$label ${number == number.truncate() ? number.truncate() : number}' : label,
              style: text.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant)),
          if (title.isNotEmpty) Text(title, style: text.titleMedium),
          if (meta.isNotEmpty) DotSeparatedText(meta.join(' · '), style: text.bodyMedium),
          if (item.summary.isNotEmpty) Text(item.summary, style: text.bodyMedium),
          if (item.bangumiEpisodeId case final id? when id > 0)
            TextButton.icon(
              onPressed: () => _discussion(widget.port!, id),
              icon: const CampusIcon(CampusIcons.messages, size: 16),
              label: Text(item.commentCount > 0 ? '${item.commentCount} 条评论' : '分集评论'),
            ),
        ],
      ),
    );
  }

  Widget _pagedList() {
    final episodes = _current == _Section.episodes;
    final count = episodes ? _episodes.length : _comments.length;
    final more = episodes ? _nextEpisode != null : _more;
    if (count == 0 && !more) return _message('暂无${_current.label}');
    return SliverMainAxisGroup(
      slivers: [
        SliverList.separated(
          itemCount: count,
          itemBuilder: (_, i) => episodes ? _episode(_episodes[i]) : AnimeCommentCard(comment: _comments[i]),
          separatorBuilder: (_, _) => const SizedBox(height: CampusGap.medium),
        ),
        if (_loading.contains(_current))
          _waiting()
        else if (_failed.contains(_current))
          _retry()
        else if (more)
          SliverToBoxAdapter(
            child: Center(
              child: TextButton.icon(
                icon: const CampusIcon(CampusIcons.expand),
                label: Text('加载更多${_current.label}'),
                onPressed: () => _load(_current, append: true),
              ),
            ),
          ),
      ],
    );
  }

  Widget _person({required String image, required String name, required List<String> roles, VoidCallback? onTap}) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    return CampusSurface(
      onTap: onTap,
      child: Row(
        spacing: CampusGap.medium,
        children: [
          AnimePortrait(url: image, size: 56),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CampusGap.tight,
              children: [
                Text(name, style: text.titleMedium),
                if (roles.isNotEmpty)
                  DotSeparatedText(roles.join(' · '), style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant)),
              ],
            ),
          ),
          if (onTap != null) CampusIcon(CampusIcons.next, color: palette.primary),
        ],
      ),
    );
  }

  Widget _people(AnimeDetailPort port, {required bool cast}) {
    final count = cast ? _cast!.length : _staff!.length;
    if (count == 0) return _message(cast ? '暂无角色资料' : '暂无制作人员');
    return SliverList.separated(
      itemCount: count,
      separatorBuilder: (_, _) => const SizedBox(height: CampusGap.small),
      itemBuilder: (context, i) {
        if (!cast) {
          final item = _staff![i];
          return _person(image: item.image, name: item.name, roles: item.positions);
        }
        final person = _cast![i];
        return _person(
          image: person.image,
          name: person.name,
          roles: [
            if (person.relation.isNotEmpty) person.relation,
            for (final actor in person.actors) actor.name,
          ],
          onTap: () => showCampusSheet<void>(
            context: context,
            builder: (_) => AnimeCharacterSheet(port: port, character: person),
          ),
        );
      },
    );
  }

  Widget _body(BuildContext context) {
    if (_current == _Section.summary) return SliverToBoxAdapter(child: widget.overview(context));
    if (widget.subject.bangumiId == null) return _message('本机番剧暂无 Bangumi 资料');
    final port = widget.port;
    if (port == null) return _message('当前工作区暂时无法读取资料');
    if (!port.browseAllowed) return _message('联网设置已关闭动漫浏览');
    if (_current == _Section.comments && _comments.isNotEmpty || _current == _Section.episodes && _episodes.isNotEmpty) {
      return _pagedList();
    }
    if (_failed.contains(_current)) return _retry();
    if (_loading.contains(_current)) return _waiting();
    return switch (_current) {
      _Section.comments || _Section.episodes => _pagedList(),
      _Section.cast => _people(port, cast: true),
      _Section.staff => _people(port, cast: false),
      _Section.related => AnimeRelatedSliver(
        subject: widget.subject,
        series: _series!,
        canOpenManga: widget.canOpenManga,
        onOpen: widget.onOpen,
      ),
      _Section.summary => throw StateError('概览应由详情页提供'),
    };
  }

  @override
  Widget build(BuildContext context) => SliverMainAxisGroup(
    slivers: [
      SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.only(top: CampusGap.medium), child: _tabs())),
      SliverPadding(padding: const EdgeInsets.all(CampusGap.large), sliver: _body(context)),
    ],
  );
}
