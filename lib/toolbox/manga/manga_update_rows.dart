part of 'package:superxd/toolbox/manga/manga_updates_page.dart';

const _coverWidth = 40.0;
const _coverLane = CampusGap.medium + _coverWidth;
const _titleInset = _coverLane + CampusGap.large;

typedef _UpdateLine = ({
  _Group key,
  List<MangaUpdateEntry> entries,
  MangaUpdateEntry? child,
  bool grouped,
  int chosen,
  _Members? members,
});

extension _UpdateRows on MangaUpdatesPageState {
  // 保留各书首次出现的顺序。组首只按日期和书编号定位，后续分页补入的章节不挪动组首。
  Widget _feed(BuildContext context, List<MangaUpdateEntry> rows) {
    final days = <DateTime, Map<_Group, List<MangaUpdateEntry>>>{};
    for (final entry in rows) {
      final key = _groupOf(entry);
      ((days[key.day] ??= {})[key] ??= []).add(entry);
    }
    final selected = <_Group, Set<int>>{};
    for (final entry in _selected.values) {
      (selected[_groupOf(entry)] ??= {}).add(entry.chapterId);
    }
    final complete = !mangaListHasPrevious(context) && !mangaListHasMore(context);
    final now = DateTime.now().toUtc();
    final slivers = <Widget>[];
    for (final MapEntry(key: day, value: books) in days.entries) {
      final first = books.values.first.first;
      final instant = DateTime.fromMillisecondsSinceEpoch(first.fetchedAt, isUtc: true);
      final date = formatCampusRelative(instant.toIso8601String(), now: now).split(' ').first;
      final lines = <_UpdateLine>[];
      for (final MapEntry(key: key, value: entries) in books.entries) {
        entries.sort((a, b) {
          final order = b.chapterNumber.compareTo(a.chapterNumber);
          return order != 0 ? order : b.chapterId.compareTo(a.chapterId);
        });
        final ids = selected[key] ?? const <int>{};
        final members = _members[key] ?? (complete && ids.isNotEmpty ? _membersOf(entries) : null);
        // 同组在当前窗可能只剩一章。箭头、子行、分母和角标共用一次判定。
        final grouped = entries.length > 1 || (members?.ids.length ?? 0) > 1 ||
            ids.isNotEmpty && members == null;
        final chosen = members == null ? ids.length : ids.where(members.ids.contains).length;
        lines.add((key: key, entries: entries, child: null, grouped: grouped, chosen: chosen, members: members));
        if (grouped && _expanded.contains(key)) {
          for (final chapter in entries) {
            lines.add((key: key, entries: entries, child: chapter, grouped: false, chosen: 0, members: null));
          }
        }
      }
      slivers.add(_dateHeader(context, date, first: slivers.isEmpty));
      slivers.add(CampusSliverCard(
        key: ValueKey(day),
        sliver: CampusAnimatedSliverList<_UpdateLine>(
          items: lines,
          keyOf: (line) => line.child == null ? ValueKey(line.key) : ValueKey(line.child!.chapterId),
          itemBuilder: (context, line, index, count) => CampusCardRow(
            first: index == 0,
            last: index == count - 1,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (index > 0 && line.child == null)
                  Divider(
                    height: 1, thickness: 1, indent: _titleInset, endIndent: CampusGap.medium,
                    color: CampusPalette.of(context).outlineSubtle,
                  ),
                _updateLine(context, line),
              ],
            ),
          ),
        ),
      ));
    }
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      sliver: SliverMainAxisGroup(slivers: slivers),
    );
  }

  Widget _dateHeader(BuildContext context, String date, {required bool first}) {
    final style = _secondary(context);
    final checked = DateTime.fromMillisecondsSinceEpoch(widget.lastCheckedAt, isUtc: true);
    return SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          CampusGap.medium, first ? CampusGap.medium : CampusGap.section, CampusGap.medium, CampusGap.small,
        ),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: CampusGap.small,
          runSpacing: CampusGap.tight,
          children: [
            Text(date, style: style.copyWith(fontWeight: FontWeight.w600)),
            if (first && widget.lastCheckedAt > 0) Text('检查于 ${formatCampusClock(checked)}', style: style),
          ],
        ),
      ),
    );
  }

  TextStyle _secondary(BuildContext context) => Theme.of(context).textTheme.bodyMedium!.copyWith(
    fontSize: CampusFontSize.secondary, height: 20 / CampusFontSize.secondary, fontWeight: FontWeight.w500,
    color: CampusPalette.of(context).onSurfaceVariant,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  Widget _updateLine(BuildContext context, _UpdateLine line) {
    final entries = line.entries;
    final entry = line.child ?? entries.first;
    final key = line.key;
    final nested = line.child != null;
    final grouped = line.grouped;
    final total = line.members?.ids.length;
    final chosen = line.chosen;
    if (grouped && chosen > 0 && total == null && _canSelect) _requestMembers(key);
    final expanded = grouped && _expanded.contains(key);
    final unread = grouped ? line.members?.unread ?? entries.where((chapter) => !chapter.read).length : entry.read ? 0 : 1;
    final selected = grouped ? chosen > 0 && chosen == total : _selected.containsKey(entry.chapterId);
    final partial = grouped && chosen > 0 && !selected;
    final dim = !nested && widget.host?.downloadedOnly == true &&
        !entries.any((chapter) => chapter.local || chapter.offline);
    final palette = CampusPalette.of(context);
    final service = widget.service;
    final runtime = widget.runtime;
    final duration = MediaQuery.disableAnimationsOf(context) ? Duration.zero : campusListDuration;
    final active = widget.active && _loaded.isNotEmpty;
    void toggle() => grouped ? unawaited(_toggleGroup(entries)) : _toggle(entry);
    void expand() => _expand(key);
    void openDetails() {
      if (!active || !mangaCanAct(context, service, _restoreRevision)) return;
      Navigator.push(context, CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(service: service, runtime: runtime, mangaId: entry.mangaId),
      ));
    }
    void read() => unawaited(openActivityChapter(
      context, service, runtime, entry.mangaId,
      chapterId: entry.chapterId, local: entry.local,
      canRead: () => mounted && widget.active && widget.service == service && !selecting && _loaded.isNotEmpty,
    ));

    final secondary = _secondary(context);
    return Semantics(
      button: true,
      expanded: grouped ? expanded : null,
      checked: selecting && !partial ? selected : null,
      mixed: partial ? true : null,
      label: grouped ? null : entry.read ? '已读' : '未读',
      child: Ink(
        color: selected ? palette.selectedFill : Colors.transparent,
        child: InkWell(
          splashFactory: NoSplash.splashFactory,
          enableFeedback: false,
          onLongPress: _canSelect ? toggle : null,
          onTap: !active ? null : grouped ? expand : selecting ? toggle : read,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: nested ? 0 : CampusGap.medium),
            child: Row(
              children: [
                if (nested)
                  const SizedBox(width: _coverLane)
                else
                  Semantics(
                    button: true,
                    container: true,
                    label: selecting ? '切换选择${entry.title}' : '查看${entry.title}详情',
                    child: InkWell(
                      enableFeedback: false,
                      onLongPress: _canSelect ? toggle : null,
                      onTap: !active ? null : selecting ? toggle : openDetails,
                      child: Padding(
                        padding: const EdgeInsets.only(left: CampusGap.medium),
                        child: ExcludeSemantics(
                          child: Opacity(
                            opacity: dim && !selecting ? .5 : 1,
                            child: SizedBox(
                              width: _coverWidth, height: 60,
                              child: MangaCoverTile(
                                thumbnail: true, path: entry.coverPath, fallbackTitle: entry.title,
                                selected: grouped && selecting ? selected : null,
                                partialSelected: partial,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                // [人工决策-2026-12-29 21:46:00] 未读标记在固定沟槽内淡换，不影响书名和尾槽的坐标。
                SizedBox(
                  width: CampusGap.large,
                  child: Center(
                    child: AnimatedOpacity(
                      opacity: !expanded && unread > 0 ? 1 : 0,
                      duration: duration,
                      child: Container(
                        width: CampusGap.small, height: CampusGap.small,
                        decoration: BoxDecoration(shape: BoxShape.circle, color: palette.unreadMark),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: nested
                      ? _chapter(context, entry, secondary.copyWith(color: entry.read ? palette.onSurfaceVariant : palette.onSurface))
                      : _description(context, entry, secondary,
                          total: grouped ? total ?? entries.length : null, unread: unread, dim: dim,
                          selection: grouped && selecting && (!expanded || total != entries.length)
                              ? total == null ? '已选$chosen章' : '已选$chosen/$total章'
                              : null),
                ),
                const SizedBox(width: CampusGap.tight),
                SizedBox.square(
                  dimension: kMinInteractiveDimension,
                  child: grouped
                      ? IconButton(
                          tooltip: expanded ? '收起' : '展开',
                          onPressed: active ? expand : null,
                          icon: AnimatedRotation(
                            turns: expanded ? .5 : 0,
                            duration: duration,
                            child: CampusIcon(CampusIcons.expand, size: 20, color: palette.onSurfaceVariant),
                          ),
                        )
                      : selecting
                      ? ExcludeSemantics(child: Checkbox(value: selected, onChanged: _canSelect ? (_) => toggle() : null))
                      : entry.local
                      ? null
                      : MangaChapterDownloadButton(
                          chapterId: entry.chapterId,
                          offline: entry.offline,
                          enabled: active,
                          downloadable: _downloadable(entry),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _description(
    BuildContext context, MangaUpdateEntry entry, TextStyle secondary, {
    required int? total,
    required int unread,
    required bool dim,
    required String? selection,
  }) {
    final palette = CampusPalette.of(context);
    final style = Theme.of(context).textTheme.titleMedium!.copyWith(
      fontSize: CampusFontSize.body, height: 24 / CampusFontSize.body,
      fontWeight: FontWeight.w600, color: dim ? palette.onSurfaceVariant : palette.onSurface,
    );
    final summary = total == null ? null : '$total章更新 · $unread未读';
    return LayoutBuilder(
      builder: (context, bounds) {
        // 页码另起一行时为次信息留足两行，总计最多三行正文。组首按完整摘要预留，展开时箭头不动。
        final wrap = summary == null
            ? _pageWraps(context, entry, secondary, bounds.maxWidth)
            : campusTextWidth(context, summary, style: secondary) > bounds.maxWidth;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: CampusGap.tight,
          children: [
            MangaBookTitle(entry.title, maxLines: wrap ? 1 : 2, style: style),
            if (summary == null)
              _chapter(context, entry, secondary)
            else
              ConstrainedBox(
                constraints: BoxConstraints(minHeight: wrap ? 2 * campusTextHeight(context, summary, style: secondary) : 0),
                child: selection == null ? DotSeparatedText(summary, style: secondary) : Text(selection, style: secondary),
              ),
          ],
        );
      },
    );
  }

  bool _pageWraps(BuildContext context, MangaUpdateEntry entry, TextStyle style, double width) {
    if (entry.read || entry.lastPageRead <= 0) return false;
    final text = '${mangaChapterDigits(entry.chapterName)} · 第${entry.lastPageRead + 1}页';
    return campusTextWidth(context, text, style: style) + (entry.bookmarked ? CampusGap.tight + 14 : 0) > width;
  }

  Widget _chapter(BuildContext context, MangaUpdateEntry entry, TextStyle style) {
    final name = mangaChapterDigits(entry.chapterName);
    final page = !entry.read && entry.lastPageRead > 0 ? '第${entry.lastPageRead + 1}页' : null;
    final chapter = Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    Widget withMark(Widget child) => !entry.bookmarked ? child : Row(
      mainAxisSize: MainAxisSize.min,
      spacing: CampusGap.tight,
      children: [
        Flexible(child: child),
        CampusIcon(CampusIcons.bookmark, size: 14, color: CampusPalette.of(context).accentText, semanticLabel: '有书签'),
      ],
    );
    if (page == null) return withMark(chapter);
    return LayoutBuilder(
      builder: (context, bounds) {
        if (!_pageWraps(context, entry, style, bounds.maxWidth)) {
          return withMark(DotSeparatedText('$name · $page', style: style));
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: CampusGap.hairline,
          children: [withMark(chapter), Text(page, style: style)],
        );
      },
    );
  }
}
