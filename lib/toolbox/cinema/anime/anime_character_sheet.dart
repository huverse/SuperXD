import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';

Future<T?> _read<T>(String action, Future<T> Function() read) async {
  try {
    return await read();
  } catch (error, stack) {
    campusLog('[Anime] action=$action errorType=${error.runtimeType}\n$stack');
    return null;
  }
}

class AnimeCharacterSheet extends StatefulWidget {
  const AnimeCharacterSheet({super.key, required this.port, required this.character});

  final AnimeDetailPort port;
  final AnimeCharacterProfile character;

  @override
  State<AnimeCharacterSheet> createState() => _AnimeCharacterSheetState();
}

class _AnimeCharacterSheetState extends State<AnimeCharacterSheet> {
  late Future<AnimeCharacterProfile?> _profile;

  @override
  void initState() {
    super.initState();
    _loadProfile();
  }

  void _loadProfile() {
    _profile = _read('character', () => widget.port.fetchCharacterDetail(widget.character.id));
  }

  // 角色接口侧重人物资料，条目接口提供本作声优。资料读取失败也保留条目已有信息。
  Widget _bio(BuildContext context, AsyncSnapshot<AnimeCharacterProfile?> snapshot) {
    final original = widget.character;
    final detail = snapshot.data;
    String prefer(String? value, String fallback) => value == null || value.isEmpty ? fallback : value;
    final name = prefer(detail?.name, original.name);
    final other = prefer(detail?.originalName, original.originalName);
    final image = prefer(detail?.image, original.image);
    final role = prefer(original.relation, detail?.relation ?? '');
    final summary = prefer(detail?.summary, original.summary);
    final cast = <int, AnimePerson>{
      if (detail != null)
        for (final actor in detail.actors) actor.id: actor,
      for (final actor in original.actors) actor.id: actor,
    };
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.medium,
      children: [
        Row(
          spacing: CampusGap.medium,
          children: [
            AnimePortrait(url: image, size: 72),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: CampusGap.tight,
                children: [
                  Text(name, style: text.titleMedium),
                  if (other.isNotEmpty && other != name) Text(other, style: text.bodyMedium),
                  if (role.isNotEmpty) Text(role, style: text.bodyMedium),
                ],
              ),
            ),
          ],
        ),
        if (summary.isNotEmpty) Text(summary, style: text.bodyLarge),
        if (snapshot.connectionState != ConnectionState.done)
          const _Reading(icon: CampusIcons.account, label: '正在加载角色资料')
        else if (detail == null)
          CampusLoadError(message: '角色资料加载失败', onRetry: () => setState(_loadProfile)),
        if (cast.isNotEmpty) ...[
          Text('声优', style: text.titleMedium),
          for (final actor in cast.values)
            Row(
              spacing: CampusGap.small,
              children: [
                AnimePortrait(url: actor.image, size: 36),
                Expanded(child: Text(actor.name, style: text.bodyLarge)),
              ],
            ),
        ],
        Text('评论', style: text.titleMedium),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => AnimePosterScope(
    detail: widget.port,
    child: Builder(builder: _content),
  );

  Widget _content(BuildContext context) => CampusSheetPanel(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
          child: Row(
            children: [
              Expanded(child: Text('角色资料', style: Theme.of(context).textTheme.titleLarge)),
              IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.maybePop(context),
                icon: const CampusIcon(CampusIcons.close),
              ),
            ],
          ),
        ),
        Flexible(
          child: CampusScrollFade(
            fogVeil: false,
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.medium),
                  sliver: SliverToBoxAdapter(
                    child: FutureBuilder<AnimeCharacterProfile?>(future: _profile, builder: _bio),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
                  sliver: AnimeCommentsSliver(
                    action: 'character_comments',
                    load: () => widget.port.fetchCharacterComments(widget.character.id),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

/// 角色和分集讨论共用按需列表，失败时只重试评论。
class AnimeCommentsSliver extends StatefulWidget {
  const AnimeCommentsSliver({super.key, required this.action, required this.load});

  final String action;
  final Future<List<AnimeDetailComment>> Function() load;

  @override
  State<AnimeCommentsSliver> createState() => _AnimeCommentsSliverState();
}

class _AnimeCommentsSliverState extends State<AnimeCommentsSliver> {
  late Future<List<AnimeDetailComment>?> _comments = _read(widget.action, widget.load);

  void _retry() => setState(() {
    _comments = _read(widget.action, widget.load);
  });

  Widget _discussion(BuildContext context, AsyncSnapshot<List<AnimeDetailComment>?> snapshot) {
    if (snapshot.connectionState != ConnectionState.done) {
      return const SliverToBoxAdapter(child: _Reading(icon: CampusIcons.messages, label: '正在加载评论'));
    }
    final comments = snapshot.data;
    if (comments == null) {
      return SliverToBoxAdapter(
        child: CampusLoadError(message: '评论加载失败', onRetry: _retry),
      );
    }
    if (comments.isEmpty) return const SliverToBoxAdapter(child: Text('暂无评论'));
    return SliverList.separated(
      itemCount: comments.length,
      itemBuilder: (_, i) => AnimeCommentCard(comment: comments[i]),
      separatorBuilder: (_, _) => const SizedBox(height: CampusGap.small),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<AnimeDetailComment>?>(
    future: _comments,
    builder: _discussion,
  );
}

class _Reading extends StatelessWidget {
  const _Reading({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    spacing: CampusGap.small,
    children: [
      CampusProgressRing(size: 32, child: CampusIcon(icon, size: 16)),
      Expanded(child: Text(label)),
    ],
  );
}

class AnimePortrait extends StatelessWidget {
  const AnimePortrait({super.key, required this.url, required this.size});

  final String url;
  final double size;

  @override
  Widget build(BuildContext context) => ClipOval(
    child: SizedBox.square(
      dimension: size,
      child: url.isNotEmpty
          ? AnimePosterImage(url: url)
          : ColoredBox(
              color: CampusPalette.of(context).surfaceSelected,
              child: Center(child: CampusIcon(CampusIcons.account, size: size * .5)),
            ),
    ),
  );
}

class AnimeCommentCard extends StatefulWidget {
  const AnimeCommentCard({super.key, required this.comment});

  final AnimeDetailComment comment;

  @override
  State<AnimeCommentCard> createState() => _AnimeCommentCardState();
}

class _AnimeCommentCardState extends State<AnimeCommentCard> {
  int _visibleReplies = 2;

  Widget _entry(BuildContext context, AnimeDetailComment entry) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final meta = [
      if (entry.rate > 0) '${entry.rate} 分',
      if (entry.createdAt case final stamp?) formatCampusRelative(stamp.toUtc().toIso8601String()),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.small,
      children: [
        Row(
          spacing: CampusGap.small,
          children: [
            AnimePortrait(url: entry.avatar, size: 36),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.nickname.isEmpty ? '匿名' : entry.nickname, style: text.titleMedium),
                  if (meta.isNotEmpty)
                    DotSeparatedText(meta.join(' · '), style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant)),
                ],
              ),
            ),
          ],
        ),
        if (entry.content.isNotEmpty) Text(entry.content, style: text.bodyLarge),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final replies = widget.comment.replies;
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.medium,
        children: [
          _entry(context, widget.comment),
          if (replies.isNotEmpty)
            Container(
              decoration: BoxDecoration(
                border: BorderDirectional(start: BorderSide(color: CampusPalette.of(context).outlineSubtle, width: 2)),
              ),
              padding: const EdgeInsetsDirectional.only(start: CampusGap.medium),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: CampusGap.medium,
                children: [
                  for (final reply in replies.take(_visibleReplies)) _entry(context, reply),
                  if (_visibleReplies < replies.length)
                    TextButton.icon(
                      onPressed: () => setState(() => _visibleReplies += 10),
                      icon: const CampusIcon(CampusIcons.expand),
                      label: const Text('更多回复'),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
