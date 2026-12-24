import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';

const animeFollowIcons = {
  AnimeFollowStatus.watching: CampusIcons.resume,
  AnimeFollowStatus.wish: CampusIcons.bookmark,
  AnimeFollowStatus.watched: CampusIcons.success,
  AnimeFollowStatus.onHold: CampusIcons.pause,
  AnimeFollowStatus.dropped: CampusIcons.stop,
};

/// 列表和网格共用封面比例，历史记录在海报下缘标出本集进度。
class AnimeCollectionCover extends StatelessWidget {
  const AnimeCollectionCover({
    super.key,
    required this.subject,
    required this.width,
    this.progress,
    this.showScore = false,
    this.allowImages = true,
    this.large = false,
  });

  final AnimeSubject? subject;
  final double width;
  final double? progress;
  final bool showScore;
  final bool allowImages;
  final bool large;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(CampusGap.medium),
    child: SizedBox(
      width: width,
      height: width * 1.5,
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimePosterImage.cover(allowImages ? subject : null, large: large),
          if (showScore && (subject?.ratingScore ?? 0) > 0)
            Positioned(
              left: CampusGap.tight,
              right: CampusGap.tight,
              bottom: CampusGap.tight,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: AnimePosterScore(score: subject!.ratingScore.toStringAsFixed(1)),
              ),
            ),
          if (progress case final value?)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: LinearProgressIndicator(
                value: value.clamp(0.0, 1.0),
                semanticsLabel: '本集进度',
                minHeight: CampusGap.small,
              ),
            ),
        ],
      ),
    ),
  );
}

/// 追番与历史的本机检索。搜索框和列表一起滚走，顶栏发起搜索时回到开头。
/// 外部重置搜索时换 key，让尚未提交的输入和旧的滚动位置一起失效。
class AnimeCollection extends StatefulWidget {
  const AnimeCollection({
    super.key,
    required this.hint,
    required this.keyword,
    required this.search,
    required this.actions,
    required this.sliver,
    required this.empty,
    required this.loading,
    required this.hasMore,
    required this.loadMore,
    this.focusNode,
    this.header,
  });

  final String hint;
  final String keyword;
  final Future<bool> Function(String) search;
  final List<Widget> actions;
  final Widget? sliver;
  final String empty;
  final bool loading;
  final bool hasMore;
  final Future<bool> Function() loadMore;
  final FocusNode? focusNode;
  final Widget? header;

  @override
  State<AnimeCollection> createState() => _AnimeCollectionState();
}

class _AnimeCollectionState extends State<AnimeCollection> {
  late String _input = widget.keyword;
  late final _field = TextEditingController(text: _input)..addListener(_changed);
  final _scroll = ScrollController();
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    widget.focusNode?.addListener(_reveal);
  }

  @override
  void didUpdateWidget(AnimeCollection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode?.removeListener(_reveal);
      widget.focusNode?.addListener(_reveal);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    widget.focusNode?.removeListener(_reveal);
    _field.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _reveal() {
    if (widget.focusNode?.hasFocus == true && _scroll.hasClients) _scroll.jumpTo(0);
  }

  void _changed() {
    if (_input == _field.text) return;
    _input = _field.text;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () => _submit(_input));
  }

  Future<void> _submit(String value) async {
    _debounce?.cancel();
    if (widget.loading && value.trim() == widget.keyword) return;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    final ok = await widget.search(value.trim());
    if (!ok && mounted && _input == value) showCampusToast(context, '搜索失败，请重试');
  }

  Future<void> _more() async {
    final ok = await widget.loadMore();
    if (!ok && mounted) showCampusToast(context, '加载失败，请重试');
  }

  @override
  Widget build(BuildContext context) => CampusScrollFade(
    bottom: MediaQuery.paddingOf(context).bottom,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: CustomScrollView(
          controller: _scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverPadding(
              padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
              sliver: SliverMainAxisGroup(
                slivers: [
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: CampusGap.small,
                      children: [
                        Row(
                          spacing: CampusGap.tight,
                          children: [
                            Expanded(
                              child: CampusSearchField(
                                controller: _field,
                                focusNode: widget.focusNode,
                                onSubmitted: _submit,
                                hint: widget.hint,
                              ),
                            ),
                            ...widget.actions,
                          ],
                        ),
                        ?widget.header,
                        const SizedBox(height: CampusGap.tight),
                      ],
                    ),
                  ),
                  if (widget.sliver != null)
                    widget.sliver!
                  else if (!widget.loading && !widget.hasMore)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: CampusGap.section),
                        child: Text(
                          widget.empty,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                            color: CampusPalette.of(context).onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  if (widget.loading || widget.hasMore)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.only(top: CampusGap.medium),
                        child: Center(
                          child: widget.loading
                              ? const CampusLoading(label: '正在加载', inline: true)
                              : TextButton.icon(
                                  onPressed: _more,
                                  icon: const CampusIcon(CampusIcons.expand),
                                  label: const Text('加载更多'),
                                ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
