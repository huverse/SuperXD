import 'dart:async';
import 'dart:typed_data';

import 'package:superxd/app_anime_player.dart';
import 'package:superxd/app_anime_widgets.dart';
import 'package:superxd/device/anime_external_export.dart';
import 'package:superxd/device/anime_widget_publisher.dart';
import 'package:superxd/domain/anime_bangumi_routes.dart';
import 'package:superxd/domain/anime_kazumi_rule.dart'
    show AnimeKazumiRule, AnimeRuleChaptersResult, AnimeRuleSearchResult;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_plugin_models.dart'
    show AnimeExtensionRepoPreview, AnimeExtensionTrust, AnimePluginRepo, AnimeRepoRefreshStatus;
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart' as catalog;
import 'package:superxd/gateway/anime/anime_bangumi_sync.dart';
import 'package:superxd/gateway/anime/anime_extension_service.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/gateway/anime/anime_kazumi_catalog.dart';
import 'package:superxd/gateway/anime/anime_script_arbiter.dart' show runAnimeParser;
import 'package:superxd/gateway/anime/anime_trace_moe_client.dart';
import 'package:superxd/gateway/anime/anime_webdav_sync.dart' as dav;
import 'package:superxd/local/anime_plugin_package.dart' show AnimePluginPackage;
import 'package:superxd/local/anime_sync_vault.dart';
import 'package:superxd/local/anime_tracker_vault.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_kazumi_shop.dart';
import 'package:superxd/toolbox/cinema/anime/anime_rule_test_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_merge.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_ports.dart';

/// 每个入口只借用自己的工作区句柄。清除后由 AnimeService 重新绑定新一代引擎。
AnimeUiPorts bindAnimeGatewayUi(
  AnimeGatewayPort port, {
  bool Function()? animeEnabled,
  AnimeWidgetLifecycle? animeWidgets,
  AnimeMaintenancePort? maintenance,
  Future<void> Function()? onCleared,
}) {
  if (port is! AnimeGatewayWorkspace) throw ArgumentError('需要完整的动漫工作区');
  final card = campusIsOhos ? _AnimeCardBinding(port, animeEnabled, animeWidgets) : null;
  final catalog = AnimeCatalogBinding(port, onCalendar: card?.updateCalendar);
  final extensions = AnimeExtensionBinding(port);
  final sources = AnimeSourcesBinding(port);
  return AnimeUiPorts(
    browse: catalog,
    detail: catalog,
    images: catalog,
    sources: sources,
    extensions: extensions,
    officialCenter: Uri.parse(kOfficialPluginHubAnimeCatalogUrl),
    pluginIcons: extensions,
    endpointRoutes: port.endpointRoutes,
    bangumiRoutes: port,
    ruleTest: extensions,
    runRuleSample: runAnimeParser,
    downloads: AnimeDownloadBinding(port, sources),
    tracking: AnimeTrackingBinding(port),
    webDav: AnimeWebDavBinding(port),
    defaults: AnimeDefaultsBinding(port),
    publishAnimeWidget: card?.publish,
    openAnimeFormManager: card?.open,
    maintenance: maintenance,
    onCleared: () async {
      // 清除时页面可能已退出，不能依赖重新绑定工作区或下一次发布才能撤下快照。
      await Future.wait([
        if (card != null) card.widgets.clear(),
        if (onCleared != null) onCleared(),
      ]);
    },
  );
}

typedef AnimeCalendarWeek = Map<int, List<catalog.AnimeBangumiSubject>>;

/// 每个句柄仅保留当前放送表的星期与钟点。卡片沿用页面结果，不另发网络请求。
final class _AnimeCardBinding {
  _AnimeCardBinding(this.workspace, bool Function()? enabled, AnimeWidgetLifecycle? lifecycle)
    : current = workspace.captureGeneration(),
      enabled = enabled ?? (lifecycle == null ? null : () => lifecycle.enabled),
      widgets = lifecycle ?? _standalone;

  final AnimeGatewayWorkspace workspace;
  static final _standalone = AnimeWidgetLifecycle();
  final AnimeWidgetLifecycle widgets;
  final bool Function()? enabled;
  final bool Function() current;
  bool get active => current() && (enabled?.call() ?? true);
  static const _publisher = AnimeWidgetPublisher();
  static const _watching = AnimeFollowQuery(status: AnimeFollowStatus.watching, limit: 100);
  Map<int, (int, String?)>? _calendar;

  void updateCalendar(AnimeCalendarWeek week) {
    if (!active) return;
    _calendar = {
      for (final day in week.entries)
        for (final entry in day.value) entry.id: (day.key, entry.airTime),
    };
    unawaited(publish().catchError((Object error, StackTrace stack) {
      campusLog('[AnimeWidget] action=calendar errorType=${error.runtimeType}\n$stack');
    }));
  }

  Iterable<AnimeWidgetSchedule> _schedule(List<AnimeFollowRecord> records) sync* {
    for (final row in records) {
      final item = row.subject;
      if (item == null) continue;
      final slot = _calendar?[item.bangumiId];
      if (_calendar != null && item.bangumiId != null && slot == null) continue;
      final day = item.airWeekday > 0 ? item.airWeekday : item.airDate == null ? 0 : campusInstant(item.airDate).weekday;
      yield (title: item.displayTitle, weekday: slot?.$1 ?? day, time: slot?.$2 ?? item.airTime);
    }
  }

  Future<void> publish() async {
    if (!current()) return;
    if (workspace.currentSettings.incognito) return widgets.clear();
    if (!active) return;
    final currentPublication = widgets.beginPublication();
    final (watching, history) = await (workspace.listFollows(_watching), workspace.listHistory(limit: 1)).wait;
    // 另一入口清空或撤权时，旧的日历回调不得恢复已撤下的标题。
    if (!currentPublication() || !active) return;
    if (workspace.currentSettings.incognito) return widgets.clear();
    await widgets.publish(history.firstOrNull, _schedule(watching));
  }

  Future<bool> open() async => active && await _publisher.openFormManager();
}

final class AnimeCatalogBinding implements AnimeBrowsePort, AnimeDetailPort, AnimeImagePort, AnimePosterRoutePort {
  const AnimeCatalogBinding(this.workspace, {this.onCalendar});

  final AnimeGatewayWorkspace workspace;
  final void Function(AnimeCalendarWeek)? onCalendar;

  // [人工决策-2026-12-24 17:20:00] 打开动漫页面就可以读取目录与封面，后台维护仍单独检查 animeAuto。
  @override
  bool get autoBrowseAllowed => browseAllowed;

  @override
  bool get browseAllowed => workspace.allows(NetworkService.animeBrowse);

  @override
  AnimeSettings get currentSettings => workspace.coverPolicySettings;
  @override
  Future<void> get coverCancel => workspace.coverCancel;
  @override
  bool canSendCover(Uri target) => workspace.canSendCover(target);
  @override
  AnimeCoverObservation get onCoverNetwork => workspace.onCoverNetwork;
  @override
  bool get relayFirst => currentSettings.allowCoverRelay &&
      currentSettings.bangumiPinnedCoverCandidate == BangumiCandidate.wsrv;

  String _image(String raw) {
    if (raw.isEmpty || !browseAllowed) return '';
    final target = animePublicUri(raw);
    return target != null && allowAnimePoster(target, currentSettings) ? target.toString() : '';
  }

  static DateTime? _airDate(String date) {
    final validDate =
        RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date) &&
        DateTime.tryParse('${date}T00:00:00Z')?.toIso8601String().startsWith(date) == true;
    return validDate ? campusMoment(date, 0) : null;
  }

  AnimeSubject _subject(catalog.AnimeBangumiSubject item) {
    if (item.type != 2 || !workspace.bangumi.visible(item)) {
      throw const AnimeGatewayException(AnimeGatewayError.invalidResponse);
    }
    return AnimeSubject(
      subjectId: 'bgm:${item.id}',
      bangumiId: item.id,
      title: item.name,
      titleCn: item.nameCn,
      coverUrl: _image(item.image),
      coverMediumUrl: _image(item.coverMediumUrl),
      coverLargeUrl: _image(item.coverLargeUrl),
      summary: item.summary,
      airDate: _airDate(item.date),
      airTime: item.airTime,
      airWeekday: item.weekday,
      rank: item.rank,
      ratingScore: item.score,
      votes: item.votes,
      votesCount: {
        for (final (i, count) in item.ratingCounts.indexed)
          if (count > 0) '${i + 1}': count,
      },
      tags: item.tags,
      tagCounts: item.tagCounts,
      metaTags: item.metaTags,
      aliases: item.aliases,
      totalEpisodes: item.episodes,
      updatedAt: DateTime.now().toUtc(),
    );
  }

  AnimeSubjectsPage _page(catalog.AnimeBangumiPage<catalog.AnimeBangumiSubject> page) => AnimeSubjectsPage(
    items: page.map(_subject).toList(growable: false),
    hasMore: page.hasMore,
    nextOffset: page.nextOffset,
    source: page.source,
  );

  @override
  Future<AnimeSubjectsPage> discover({
    String? tag,
    int offset = 0,
    bool refresh = false,
    bool ranked = false,
    bool userInitiated = true,
    AnimeCatalogSource? source,
    Future<void>? cancel,
  }) async {
    final client = workspace.bangumi;
    final allowed = userInitiated ? null : () => autoBrowseAllowed;
    if (ranked) {
      // Bangumi v0 search 按 rank 升序排列，未上榜条目的 rank=0 会排在最前，必须限定 rank>=1。
      return _page(await client.searchSubjects(
        AnimeBangumiSearchQuery.structured(
          tags: [?tag],
          sort: 'rank',
          rank: '1..',
        ),
        offset: offset,
        limit: 24,
        refresh: refresh,
        cancel: cancel,
        allowed: allowed,
      ));
    }
    if (tag != null) {
      return _page(await client.fetchByTag(
        tag, offset: offset, refresh: refresh, sort: 'heat', cancel: cancel, allowed: allowed,
      ));
    }
    return _page(await client.fetchTrending(
      offset: offset, refresh: refresh, source: source, cancel: cancel, allowed: allowed,
    ));
  }

  @override
  Future<AnimeSubjectsPage> searchSubjects(
    String query, {
    int offset = 0,
    bool refresh = false,
    AnimeBangumiSearchQuery? structured,
    Future<void>? cancel,
  }) async => _page(await workspace.bangumi.searchSubjects(
    structured ?? AnimeBangumiSearchQuery.parse(query), offset: offset, refresh: refresh, cancel: cancel,
  ));

  @override
  Future<AnimeCatalogCalendar<AnimeSubject>> calendar({
    int? year,
    int? quarter,
    bool refresh = false,
    bool userInitiated = true,
    Future<void>? cancel,
  }) async {
    final allowed = userInitiated ? null : () => autoBrowseAllowed;
    final week = switch ((year, quarter)) {
      (null, null) => await workspace.bangumi.fetchCurrentCalendar(refresh: refresh, cancel: cancel, allowed: allowed),
      (final int y, final int q) => await workspace.bangumi.fetchSeasonCalendar(
        y, q, refresh: refresh, cancel: cancel, allowed: allowed,
      ),
      _ => throw const FormatException('年份和季度需同时指定'),
    };
    if (year == null && quarter == null) onCalendar?.call(week);
    return AnimeCatalogCalendar(
      week.map((day, list) => MapEntry(day, list.map(_subject).toList(growable: false))),
      source: week.source,
      partial: week.partial,
      failure: week.failure,
    );
  }

  @override
  Future<AnimeSubject> fetchSubjectDetail(int subjectId, {bool refresh = false}) async {
    final current = workspace.captureGeneration();
    final item = _subject(await workspace.bangumi.fetchSubjectDetail(subjectId, refresh: refresh));
    if (!current()) throw const AnimeGatewayException(AnimeGatewayError.cancelled);
    await workspace.hydrateSubjects([item]);
    return item;
  }

  @override
  Future<AnimeSubjectHydration> hydrateMissingSubjects({
    String after = '',
    int limit = 24,
    Future<void>? cancel,
  }) async {
    if (limit < 1 || limit > 100) throw ArgumentError.value(limit, 'limit');
    final current = workspace.captureGeneration();
    final client = workspace.bangumi;
    var cancelled = false;
    unawaited(cancel?.then<void>((_) { cancelled = true; }));
    void checkCurrent() {
      if (cancelled || !current()) throw const AnimeGatewayException(AnimeGatewayError.cancelled);
      if (!browseAllowed) throw const AnimeGatewayException(AnimeGatewayError.denied);
    }
    final ids = await workspace.missingSubjectIds(after, limit + 1);
    checkCurrent();
    final failed = <String>[];
    var done = 0;
    var updated = 0;
    AnimeCatalogFailure? failure;
    // 两条并行读取，逐批提交，限流、网络故障或撤权时不继续打满整页。
    while (done < ids.length && done < limit && failure == null) {
      checkCurrent();
      final part = ids.take(limit).skip(done).take(2);
      final fetched = await Future.wait(part.map((key) async {
        final id = int.tryParse(key.substring(4));
        try {
          if (id == null || key != 'bgm:$id') throw const AnimeGatewayException(AnimeGatewayError.invalidInput);
          final subject = _subject(await client.fetchSubjectDetail(id, cancel: cancel));
          if (subject.displayTitle.isEmpty || subject.displayTitle == key) {
            throw const AnimeGatewayException(AnimeGatewayError.invalidResponse);
          }
          return subject;
        } on AnimeCatalogFailure catch (error) {
          if (error.code == AnimeGatewayError.cancelled || error.code == AnimeGatewayError.denied) rethrow;
          if (error.code != AnimeGatewayError.invalidResponse &&
              error.code != AnimeGatewayError.invalidInput && error.statusCode != 404) {
            failure ??= error;
          }
          return null;
        }
      }));
      checkCurrent();
      for (final item in fetched) {
        if (item == null) failed.add(ids[done]);
        done++;
      }
      updated += await workspace.hydrateSubjects(fetched.nonNulls.toList());
    }
    return (
      updated: updated,
      failed: List<String>.unmodifiable(failed),
      nextCursor: done < ids.length ? ids[done - 1] : null,
      failure: failure,
    );
  }

  AnimeDetailComment _comment(catalog.AnimeBangumiComment item) => AnimeDetailComment(
    content: item.content,
    nickname: item.nickname,
    avatar: _image(item.avatar),
    rate: item.rate,
    createdAt: item.timestamp > 0 && item.timestamp <= 8640000000000
        ? DateTime.fromMillisecondsSinceEpoch(item.timestamp * 1000, isUtc: true)
        : null,
    replies: item.replies.map(_comment).toList(growable: false),
  );

  @override
  Future<List<AnimeDetailComment>> fetchSubjectComments(int subjectId, {int limit = 20, int offset = 0}) async =>
      (await workspace.bangumi.fetchSubjectComments(
        subjectId,
        limit: limit,
        offset: offset,
      )).map(_comment).toList(growable: false);

  @override
  Future<List<AnimeDetailComment>> fetchEpisodeComments(int episodeId) async =>
      (await workspace.bangumi.fetchEpisodeComments(episodeId)).map(_comment).toList(growable: false);

  @override
  Future<List<AnimeDetailComment>> fetchCharacterComments(int characterId) async =>
      (await workspace.bangumi.fetchCharacterComments(characterId)).map(_comment).toList(growable: false);

  AnimeCharacterProfile _character(catalog.AnimeBangumiCharacter item) => AnimeCharacterProfile(
    id: item.id,
    name: item.nameCn.isEmpty ? item.name : item.nameCn,
    originalName: item.name,
    relation: item.relation,
    image: _image(item.image),
    summary: item.summary,
    actors: [
      for (final actor in item.actors)
        (
          id: actor.id,
          name: actor.nameCn.isEmpty ? actor.name : actor.nameCn,
          image: _image(actor.image),
          positions: const ['配音'],
        ),
    ],
  );

  @override
  Future<List<AnimeCharacterProfile>> fetchSubjectCharacters(int subjectId) async =>
      (await workspace.bangumi.fetchSubjectCharacters(subjectId)).map(_character).toList(growable: false);

  @override
  Future<AnimeCharacterProfile> fetchCharacterDetail(int characterId) async =>
      _character(await workspace.bangumi.fetchCharacterDetail(characterId));

  @override
  Future<List<AnimePerson>> fetchSubjectStaff(int subjectId) async => [
    for (final person in await workspace.bangumi.fetchSubjectStaff(subjectId))
      (
        id: person.id,
        name: person.nameCn.isEmpty ? person.name : person.nameCn,
        image: _image(person.image),
        positions: person.positions,
      ),
  ];

  AnimeBookKind _bookKind(catalog.AnimeBangumiSubject item) {
    final manga = item.tags.any(const {'漫画', '漫畫', 'マンガ'}.contains);
    final novel = item.tags.any(const {'小说', '小說', '轻小说', '輕小說', 'ライトノベル'}.contains);
    if (manga == novel) return AnimeBookKind.unknown;
    return manga ? AnimeBookKind.manga : AnimeBookKind.novel;
  }

  @override
  Future<AnimeSeries> fetchRelationGraph(int subjectId, {AnimeSubject? root}) async {
    if (root != null && (root.subjectId != 'bgm:$subjectId' || root.bangumiId != subjectId)) {
      throw const AnimeGatewayException(AnimeGatewayError.invalidInput);
    }
    final client = workspace.bangumi;
    final graph = await client.fetchRelationGraph(subjectId);
    // 详情已有本篇时，关联只读 v0。不能让 p1 详情故障掩盖已取到的漫画与番外。
    final subjects = <int, AnimeSubject>{
      subjectId: root ?? _subject(graph.subjects[subjectId] ?? await client.fetchSubjectDetail(subjectId)),
      for (final entry in graph.subjects.entries)
        if (entry.key != subjectId && client.visible(entry.value)) entry.key: _subject(entry.value),
    };
    List<AnimeSubject> group(Iterable<catalog.AnimeBangumiSubject> items) => [
      for (final item in items)
        if (client.visible(item)) subjects[item.id] ?? _subject(item),
    ];
    return AnimeSeries(
      watchOrder: [for (final id in graph.watchOrder) ?subjects[id]],
      prequels: group(graph.prequels),
      sequels: group(graph.sequels),
      moviesOva: group(graph.moviesOva),
      sideStories: group(graph.sideStories),
      otherAnime: group(graph.otherAnime),
      successors: {
        for (final edge in graph.successors.entries)
          if (subjects.containsKey(edge.key)) edge.key: edge.value.where(subjects.containsKey).toSet(),
      },
      books: [
        for (final book in graph.relatedBooks)
          if (client.visible(book) && book.title.isNotEmpty)
            (
              bangumiId: book.id,
              title: book.title,
              image: _image(book.coverMediumUrl.isEmpty ? book.image : book.coverMediumUrl),
              relation: book.relation,
              kind: _bookKind(book),
            ),
      ],
      truncated: graph.truncated,
    );
  }

  static AnimeEpisodeKind _kind(catalog.AnimeBangumiEpisode row) => switch (row.kind) {
    catalog.AnimeBangumiEpisodeKind.normal => AnimeEpisodeKind.main,
    catalog.AnimeBangumiEpisodeKind.sp => AnimeEpisodeKind.sp,
    catalog.AnimeBangumiEpisodeKind.ova => AnimeEpisodeKind.ova,
    catalog.AnimeBangumiEpisodeKind.preview => AnimeEpisodeKind.pv,
    catalog.AnimeBangumiEpisodeKind.op => AnimeEpisodeKind.op,
    catalog.AnimeBangumiEpisodeKind.ed => AnimeEpisodeKind.ed,
    catalog.AnimeBangumiEpisodeKind.mad => AnimeEpisodeKind.mad,
    catalog.AnimeBangumiEpisodeKind.movie => AnimeEpisodeKind.movie,
    catalog.AnimeBangumiEpisodeKind.recap => AnimeEpisodeKind.recap,
    catalog.AnimeBangumiEpisodeKind.other => AnimeEpisodeKind.other,
  };

  static String _episodeKey(catalog.AnimeBangumiEpisode row, {required bool match}) {
    if (!match) return 'bgmep:${row.id}';
    final number = row.ep ?? row.sort;
    final label = number == number.truncate() ? number.truncate().toString() : number.toString();
    return 'ep:${_kind(row).storageName}:$label';
  }

  Future<List<AnimeEpisode>> _episodes(
    int subjectId,
    List<catalog.AnimeBangumiEpisode> rows, {
    int offset = 0,
    bool complete = false,
    bool detail = false,
  }) async {
    if (rows.isEmpty) return const [];
    final id = 'bgm:$subjectId';
    final current = workspace.captureGeneration();
    final seasons = await workspace.listSeasons(id);
    final seasonKeys = <int, String?>{};
    for (final item in seasons) {
      seasonKeys.update(item.seasonNumber, (_) => null, ifAbsent: () => item.seasonId);
    }
    final counts = <(AnimeEpisodeKind, double), int>{};
    if (complete) {
      for (final row in rows) {
        counts.update((_kind(row), row.ep ?? row.sort), (n) => n + 1, ifAbsent: () => 1);
      }
    }
    const numbered = {
      AnimeEpisodeKind.main, AnimeEpisodeKind.sp, AnimeEpisodeKind.ova, AnimeEpisodeKind.movie, AnimeEpisodeKind.pv,
    };
    final keys = <int, String>{};
    for (final row in rows) {
      final number = row.ep ?? row.sort;
      final kind = _kind(row);
      final match = number > 0 && numbered.contains(kind) && counts[(kind, number)] == 1;
      keys[row.id] = _episodeKey(row, match: match);
    }
    final known = await workspace.episodeSeasons(id, keys);
    final added = <int, AnimeSeason>{};
    String season(catalog.AnimeBangumiEpisode row) {
      if (known[row.id] case final key?) return key;
      if (row.seasonNumber case final number?) {
        if (seasonKeys.containsKey(number)) return seasonKeys[number] ?? AnimeSeason.legacyId;
        return added.putIfAbsent(number, () => AnimeSeason(
          subjectId: id, seasonId: 's$number', seasonNumber: number,
        )).seasonId;
      }
      return seasons.singleOrNull?.seasonId ?? AnimeSeason.legacyId;
    }
    final items = <AnimeEpisode>[];
    final missing = <AnimeEpisode>[];
    for (final (i, row) in rows.indexed) {
      final key = keys[row.id]!;
      final seasonId = season(row);
      final pageKey = detail ? 'bgmep:${row.id}' : key;
      final item = _episode(id, row, offset + i, pageKey, seasonId);
      items.add(item);
      if (row.seasonNumber != null && key.startsWith('ep:') && !known.containsKey(row.id)) {
        missing.add(detail ? _episode(id, row, i, key, seasonId) : item);
      }
    }
    if (!current()) throw const AnimeGatewayException(AnimeGatewayError.cancelled);
    if (complete && !workspace.currentSettings.incognito && (added.isNotEmpty || missing.isNotEmpty)) {
      await workspace.hydrateEpisodeSeasons(id, added.values.toList(), missing);
    }
    return items;
  }

  static AnimeEpisode _episode(String id, catalog.AnimeBangumiEpisode row, int index, String key, String season) {
    return AnimeEpisode(
      subjectId: id,
      seasonId: season,
      episodeId: key,
      bangumiEpisodeId: row.id,
      kind: _kind(row),
      episodeNumber: row.ep ?? row.sort,
      sortOrder: index,
      title: row.name,
      titleCn: row.nameCn,
      airDate: _airDate(row.airdate),
      duration: row.duration,
      summary: row.description,
      commentCount: row.commentCount,
    );
  }

  @override
  Future<AnimeEpisodesPage> fetchSubjectEpisodes(int subjectId, {int offset = 0}) async {
    final page = await workspace.bangumi.fetchEpisodes(subjectId, offset: offset);
    return (
      items: await _episodes(
        subjectId, page, offset: offset, detail: true,
        complete: offset == 0 && !page.hasMore && page.length == page.rawCount &&
            (page.total == null || page.length == page.total),
      ),
      nextOffset: page.nextOffset,
      hasMore: page.hasMore,
    );
  }

  // 追踪对齐前先核对完整目录。同号分集、缺号及片头片尾只能按真实 ID 区分，不能推断播放记录。
  Future<List<AnimeEpisode>> catalogEpisodes(int subjectId, {bool userInitiated = true}) async {
    final client = workspace.bangumi;
    final rows = <int, catalog.AnimeBangumiEpisode>{};
    var offset = 0;
    const maxPages = 40;
    for (var index = 0; ; index++) {
      if (index >= maxPages) throw const AnimeGatewayException(AnimeGatewayError.tooLarge);
      if (!workspace.allows(NetworkService.animeBrowse, userInitiated: userInitiated)) {
        throw const AnimeGatewayException(AnimeGatewayError.denied);
      }
      final page = await client.fetchEpisodes(
        subjectId,
        offset: offset,
        allowed: userInitiated ? null : () => workspace.allows(NetworkService.animeBrowse, userInitiated: false),
      );
      for (final row in page) {
        if (rows.containsKey(row.id)) throw const AnimeGatewayException(AnimeGatewayError.invalidResponse);
        rows[row.id] = row;
      }
      offset = page.nextOffset;
      if (!page.hasMore) {
        if (rows.length != offset || page.total != null && offset != page.total) {
          throw const AnimeGatewayException(AnimeGatewayError.invalidResponse);
        }
        break;
      }
    }
    return _episodes(subjectId, rows.values.toList(growable: false), complete: true);
  }

  static AnimeImageMatch _match(AnimeTraceResult row) => AnimeImageMatch(
    title: row.title,
    similarity: row.similarity,
    episodes: row.episodes,
    from: row.from,
    to: row.to,
    image: row.image,
    videoUrl: row.video,
    anilistId: row.anilistId,
  );

  @override
  Future<List<AnimeImageMatch>> searchByImageBytes(Uint8List bytes, {Future<void>? cancel}) async =>
      (await workspace.traceMoe.searchByImageBytes(bytes, cancel: cancel)).map(_match).toList(growable: false);

  @override
  Future<List<AnimeImageMatch>> searchByImageUrl(String url, {Future<void>? cancel}) async =>
      (await workspace.traceMoe.searchByImageUrl(url, cancel: cancel)).map(_match).toList(growable: false);
}

/// 将扩展包映射为授权摘要。脚本和归档不会交给页面，确认的版本在服务持锁期间复查。
final class AnimeExtensionBinding implements AnimeExtensionsPort, AnimeRuleTestPort, AnimeKazumiShopPort, AnimePluginIconPort {
  const AnimeExtensionBinding(this.workspace);
  final AnimeGatewayWorkspace workspace;

  @override
  String get kazumiRepository => workspace.currentSettings.kazumiRepository;

  @override
  Future<void> saveKazumiRepository(String raw) => workspace.updateSettings(
    (settings) => settings.copyWith(kazumiRepository: AnimeKazumiCatalog.normalize(raw)),
  );

  @override
  Future<List<AnimeKazumiOffer>> kazumiIndex(String repository, Future<void> cancel) =>
      workspace.kazumiCatalog.index(repository, cancel);

  @override
  Future<String> kazumiRule(String repository, String name, String version, Future<void> cancel) =>
      workspace.kazumiCatalog.rule(repository, name, version, cancel);

  @override
  Future<AnimeExtensionRepoPreview> inspectExtensionRepo(Uri url, {String? expectedFingerprint}) =>
      workspace.extensions.inspectExtensionRepo(url, expectedFingerprint: expectedFingerprint);

  @override
  Future<Uint8List?> resolvePluginIcon(String repoId, String pluginId, String expectedPackageSha, {Future<void>? cancel}) =>
      workspace.extensions.resolvePluginIcon(repoId, pluginId, expectedPackageSha, cancel: cancel);

  AnimeExtensionVersion? _version(AnimePluginPackage? package) {
    if (package == null) return null;
    final manifest = package.manifest;
    return (
      version: manifest.version,
      sha256: package.sha256,
      changelog: manifest.changelog,
      mode: manifest.mode,
      maxContentRating: manifest.maxContentRating,
      capabilities: manifest.capabilities,
      network: [
        for (final scope in manifest.network)
          (
            origin: scope.origin,
            pathPrefix: scope.pathPrefix,
            methods: scope.methods,
            allowedHeaders: scope.allowedHeaders,
            includeSubdomains: scope.includeSubdomains,
          ),
      ],
      pacing: manifest.pacing,
    );
  }

  AnimeExtensionItem _item(AnimeInstalledSource source) {
    final package = source.package;
    final manifest = package?.manifest;
    return AnimeExtensionItem(
      id: source.id,
      name: source.name,
      enabled: source.enabled,
      pinned: source.pinned,
      revoked: source.revoked,
      compatible: manifest == null || manifest.minAppBuild <= workspace.extensions.appBuild,
      canProbe: source.enabled && (manifest == null ? source.isKazumi : manifest.routes.isNotEmpty),
      canRollback: source.canRollback,
      repoId: source.repoId,
      rule: source.isKazumi ? source.rule : null,
      current: _version(package),
      pending: _version(source.pending),
      icon: package?.iconBytes,
    );
  }

  AnimeSourceCheck _check(AnimeSourceExpectation expected) =>
      (sources) => expected.verify(sources.map(_item));

  @override
  Future<List<AnimeExtensionItem>> installedSources() async =>
      (await workspace.extensions.installed()).map(_item).toList(growable: false);

  @override
  Future<void> setSourceOrder(List<String> ids) => workspace.extensions.setSourceOrder(ids);

  @override
  Future<void> pinSource(String id, [bool pinned = true]) => workspace.extensions.pinSource(id, pinned);

  @override
  Future<void> removePluginRepo(String repoId, {AnimePluginRepo? expected}) =>
      workspace.extensions.removePluginRepo(repoId, expected: expected);

  @override
  Future<Map<String, AnimeRepoRefreshStatus>> refreshAllRepos({
    bool Function()? isCurrent,
    Iterable<AnimePluginRepo>? expected,
  }) => workspace.extensions.refreshAllRepos(isCurrent: isCurrent, expected: expected);

  @override
  Future<void> setEnabledAll(Iterable<String> ids, bool enabled, {required AnimeSourceExpectation expected}) =>
      workspace.extensions.setEnabledAll(ids, enabled, check: _check(expected));

  @override
  Future<void> uninstall(String id, {required AnimeSourceExpectation expected}) =>
      workspace.extensions.uninstall(id, check: _check(expected));

  @override
  Future<void> rollback(String id, {required AnimeSourceExpectation expected}) =>
      workspace.extensions.rollback(id, check: _check(expected));

  @override
  Future<List<String>> importKazumi(String input, {required AnimeSourceExpectation expected}) =>
      workspace.extensions.importKazumi(input, check: _check(expected));

  @override
  Future<void> fetchRepository(
    AnimePluginRepo repo, {
    String? keyId,
    bool adding = false,
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent()) throw const AnimeSourceChanged();
    final key = repo.pinnedPublicKey;
    if (repo.trust == AnimeExtensionTrust.userImported || key == null && keyId != null) {
      throw const FormatException('请核对仓库类型与签名身份');
    }
    // 第三方初次绑定时固定公钥和标识。刷新只有公钥，必须与服务已经固定的身份一致。
    await workspace.extensions.fetchRepository(
      repo.repoId,
      repo.url,
      registration: adding ? repo : null,
      existing: !adding && keyId == null ? repo : null,
      pinnedKey: key != null && keyId != null ? AnimeRepoKey(keyId: keyId, publicKey: key) : null,
      checkIdentity: (pin) {
        if (!isCurrent() || pin?.publicKey != key) throw const AnimeSourceChanged();
      },
    );
  }

  AnimeExtensionOffer _offer(AnimeCatalogPlugin item) => (
    id: item.id,
    version: item.version,
    sha256: item.sha256,
    url: item.url,
    name: item.name,
    summary: item.summary,
    changelog: item.changelog,
    lang: item.lang,
    iconUrl: item.iconSha256 == null ? null : item.iconUrl,
    maxContentRating: item.maxContentRating,
    compatible: item.minAppBuild <= workspace.extensions.appBuild,
  );

  @override
  Future<List<AnimeExtensionOffer>> catalog(String repoId) async =>
      (await workspace.extensions.catalog(repoId)).map(_offer).toList(growable: false);

  @override
  Future<void> install(String repoId, AnimeExtensionOffer offer, {required AnimeSourceExpectation expected}) =>
      workspace.extensions.install(
        repoId,
        offer.id,
        check: _check(expected),
        checkOffer: (item) {
          if (_offer(item) != offer) throw const AnimeSourceChanged();
        },
      );

  @override
  Future<void> approvePending(String id, {required String expectedSha256, required AnimeSourceExpectation expected}) =>
      workspace.extensions.approvePending(id, expectedSha256: expectedSha256, check: _check(expected));

  @override
  Future<AnimeRuleSearchResult> testSearch(AnimeKazumiRule rule, String keyword, Future<void> cancel) =>
      workspace.extensionSearch.testSearch(rule, keyword, cancel);

  @override
  Future<AnimeRuleChaptersResult> testChapters(AnimeKazumiRule rule, String sourceRef, Future<void> cancel) =>
      workspace.extensionSearch.testChapters(rule, sourceRef, cancel);
}

final class AnimeDefaultsBinding implements AnimeDefaultsPort {
  const AnimeDefaultsBinding(this.workspace);
  final AnimeGatewayWorkspace workspace;

  @override
  String? normalizeBangumiMirror(String raw) {
    try {
      return catalog.AnimeBangumiClient.validateMirror(raw);
    } on AnimeGatewayException {
      return null;
    }
  }

  @override
  T currentDefault<T extends Object>(AnimeDefault<T> key) => workspace.currentSettings.readDefault(key);

  @override
  Future<void> saveDefault<T extends Object>(AnimeDefault<T> key, T value) =>
      workspace.updateSettings((settings) => settings.withDefault(key, value));
}

final class AnimeTrackingBinding with AnimeTrackingMerge implements AnimeAutoTrackingPort {
  AnimeTrackingBinding(this.workspace);

  @override
  final AnimeGatewayWorkspace workspace;
  late final _catalog = AnimeCatalogBinding(workspace);
  bool Function()? _session;
  bool _autoPush = false;

  bool Function() _displayedSession() {
    final current = _session;
    if (current == null || !current()) throw StateError('请重新读取授权');
    return current;
  }

  @override
  bool get autoPushEnabled => _autoPush && _session?.call() == true;

  @override
  Future<void> setAutoPush(bool enabled, {required String username}) async {
    _displayedSession();
    await workspace.bangumiSync.setAutoPush(enabled, username: username);
    _autoPush = enabled;
  }

  @override
  Future<AnimeTrackingAccount?> trackingAccount() async {
    final tracker = workspace.bangumiSync;
    final current = tracker.captureSession();
    final account = await workspace.trackerVault.read();
    if (account == null) {
      _session = null;
      _autoPush = false;
      return null;
    }
    final pending = await tracker.pendingWrite();
    if (!current()) throw StateError('追踪授权已变化');
    _session = current;
    _autoPush = account.autoPush;
    return (
      nickname: account.nickname,
      username: account.username,
      pkce: account.authMode == AnimeTrackerAuthMode.oauthPkce,
      linkedFromShared: account.linkedFromShared,
      needsReauth: account.needsReauth,
      pending: pending == null
          ? null
          : (
              subjectId: pending.subjectId,
              collection: pending.collection,
              overwritesReview: pending.overwritesReview,
              episodeIds: pending.episodeIds,
              retry: ({bool confirmReviewOverwrite = false}) async {
                if (pending.collection == null && workspace.currentSettings.incognito) {
                  throw StateError('无痕模式');
                }
                await tracker.retryPending(confirmed: pending, confirmReviewOverwrite: confirmReviewOverwrite);
              },
              discard: () => tracker.discardPending(pending),
            ),
    );
  }

  @override
  Future<void> connectPat(String token, {bool linkedFromShared = false, String? expectedUsername}) async {
    await workspace.bangumiSync.connectPat(token, linkedFromShared: linkedFromShared, expectedUsername: expectedUsername);
  }

  @override
  Future<Uri> beginOAuth(String clientId) => workspace.bangumiSync.beginOAuth(clientId: clientId);

  @override
  Future<void> completeOAuth(Uri callback) async {
    await workspace.bangumiSync.completeOAuth(callback);
  }

  @override
  Future<bool> completeSystemOAuth(Uri callback, AnimeOAuthAttempt attempt) =>
      workspace.bangumiSync.completeSystemOAuth(callback, attempt);

  @override
  Future<void> disconnectTracker() async {
    await workspace.bangumiSync.disconnect(confirmed: _displayedSession());
  }

  @override
  Future<AnimeTrackingPlan> planTracking(
    List<AnimeSyncCollection> local,
    AnimeTrackingStrategy strategy, {
    required AnimeCollectionLayer layer,
  }) async {
    final tracker = workspace.bangumiSync;
    final current = _displayedSession();
    final report = await tracker.planCollections(
      local,
      strategy: AnimeCollectionStrategy.values.byName(strategy.name),
      layer: layer,
    );
    return (
      changes: [
        for (final row in report.changes)
          (
            title: report.titles[row.merged.subjectId] ?? 'Bangumi #${row.merged.subjectId}',
            local: row.local,
            remote: row.remote,
            merged: row.merged,
            direction: switch (row.decision) {
              AnimeCollectionDecision.keepLocal || AnimeCollectionDecision.localOnly => AnimeTrackingDirection.push,
              AnimeCollectionDecision.takeRemote || AnimeCollectionDecision.remoteOnly => AnimeTrackingDirection.pull,
              AnimeCollectionDecision.unchanged => AnimeTrackingDirection.unchanged,
            },
          ),
      ],
      sessionCurrent: current,
      currentCollection: tracker.currentCollection,
      pushPlanned: (int id, AnimeSyncCollection? confirmedReview) async {
        await tracker.pushPlanned(report, id, confirmedReview: confirmedReview);
      },
      subject: _catalog.fetchSubjectDetail,
      pullEpisodes: (int id) async {
        if (!current() || workspace.currentSettings.incognito) throw StateError('请重新预览分集');
        final states = await tracker.pullEpisodes(id);
        if (!current() || workspace.currentSettings.incognito) throw StateError('请重新预览分集');
        final byId = {for (final row in await _catalog.catalogEpisodes(id)) row.bangumiEpisodeId!: row};
        if (!current() || workspace.currentSettings.incognito) throw StateError('请重新预览分集');
        return [
          for (final state in states)
            (
              episode: byId[state.bangumiEpisodeId] ?? (throw StateError('分集目录已变化')),
              watched: state.status == AnimeBangumiEpisodeStatus.watched,
              dropped: state.status == AnimeBangumiEpisodeStatus.dropped,
            ),
        ];
      },
      pushEpisodes: (int id, List<int> ids) async {
        await tracker.pushEpisodes(id, ids);
      },
    );
  }

  @override
  Future<void> autoPush(AnimeWatchProgress progress) async {
    bool allowed() =>
        workspace.allows(NetworkService.animeTracker, userInitiated: false) && !workspace.currentSettings.incognito;
    try {
      if (!progress.completed || !allowed()) return;
      final tracker = workspace.autoBangumiSync;
      final current = tracker.captureSession();
      final account = await workspace.trackerVault.read();
      if (account == null || !account.autoPush || account.needsReauth || !current()) return;
      final saved = await workspace.loadProgress(progress.subjectId, progress.episodeId);
      final id = saved?.subject?.bangumiId;
      if (id == null || saved?.completed != true || !allowed() || !current()) return;
      final season = saved?.seasonId ?? progress.seasonId;
      if (progress.seasonId != null && progress.seasonId != season) return;
      AnimeEpisode? match(Iterable<AnimeEpisode> episodes) => episodes
          .where((row) => row.subjectId == progress.subjectId && row.episodeId == progress.episodeId)
          .singleOrNull;
      final cached = match(await workspace.listEpisodes(progress.subjectId));
      if (season != null && cached != null && cached.seasonId != season) return;
      if (!allowed() || !current()) return;
      final episode = cached?.bangumiEpisodeId != null
          ? cached
          : match(await _catalog.catalogEpisodes(id, userInitiated: false));
      final episodeId = episode?.bangumiEpisodeId;
      if (episodeId == null || season != null && episode?.seasonId != season || !allowed() || !current()) return;
      // 再由授权引擎核对该分集属于本番，跳过远端已看或抛弃的分集。
      await tracker.pushEpisode(id, episodeId);
    } catch (error, stack) {
      campusLog('[AnimeTracker] action=auto_push errorType=${error.runtimeType}\n$stack');
    }
  }
}

final class AnimeWebDavBinding implements AnimeWebDavPort, AnimeBackupPort {
  AnimeWebDavBinding(this.workspace);

  final AnimeGatewayWorkspace workspace;
  (String, String)? _shownAccount;
  String? _shownFingerprint;

  @override
  Future<List<AnimePendingRule>> listPendingRestoredRules({int offset = 0, int limit = 100}) =>
      workspace.listPendingRestoredRules(offset: offset, limit: limit);

  @override
  Future<void> dismissPendingRestoredRule(AnimePendingRule rule) => workspace.dismissPendingRestoredRule(rule);

  @override
  Future<AnimeWebDavProfile> readWebDavProfile() async {
    final config = await workspace.syncCredentialVault.read();
    final key = await workspace.syncKeyVault.read();
    _shownAccount = (config?.endpointUrl ?? '', config?.username ?? '');
    _shownFingerprint = key?.fingerprint ?? '';
    return AnimeWebDavProfile(
      endpointUrl: config?.endpointUrl ?? '',
      username: config?.username ?? '',
      allowWeakEtag: config?.allowWeakEtag ?? false,
      lanConsentOrigin: config?.lanConsentOrigin,
      keyFingerprint: key?.fingerprint ?? '',
      syncAllowed: workspace.allows(NetworkService.animeSync),
    );
  }

  @override
  Future<void> saveWebDavConfig({
    required String endpointUrl,
    required String username,
    required String? password,
    required bool allowWeakEtag,
    required String? lanConsentOrigin,
  }) async {
    await workspace.syncCredentialVault.write(
      AnimeWebDavConfig(
        endpointUrl: endpointUrl,
        username: username,
        password: password ?? '',
        allowWeakEtag: allowWeakEtag,
        lanConsentOrigin: lanConsentOrigin,
      ),
      reusePassword: password == null,
      expectedAccount: _shownAccount,
    );
    _shownAccount = (endpointUrl, username);
  }

  @override
  Future<void> forgetWebDavConfig() async {
    final expected = _shownAccount;
    await workspace.syncCredentialVault.deleteAll(
      matches: (current) => current != null && expected == (current.endpointUrl, current.username),
    );
    _shownAccount = ('', '');
  }

  @override
  Future<String> generateWebDavCode() async => AnimeSyncKey.generate().recoveryCode;

  @override
  Future<void> importWebDavCode(String code, {required String expectedFingerprint}) async {
    final key = await workspace.syncKeyVault.importRecoveryCode(
      code,
      replaceExisting: expectedFingerprint.isNotEmpty,
      expectedFingerprint: expectedFingerprint,
    );
    _shownFingerprint = key.fingerprint;
  }

  @override
  Future<void> testWebDavConnection() => workspace.testWebDavConnection(expectedAccount: _shownAccount);

  @override
  int get maxBackupBytes => dav.AnimeLocalBackup.maxBytes;

  Future<AnimeSyncKey> _backupKey(String fingerprint) async {
    final key = await workspace.syncKeyVault.read();
    if (key == null || key.fingerprint != fingerprint) throw StateError('请重新核对密钥指纹');
    return key;
  }

  @override
  Future<Uint8List> exportBackup(String expectedFingerprint, {void Function(Set<String>)? onSkipped}) async {
    final key = await _backupKey(expectedFingerprint);
    final state = await workspace.readSyncState();
    final bytes = await dav.AnimeLocalBackup.encode(state.snapshot, key);
    await _backupKey(expectedFingerprint);
    if (state.skippedFollows.isNotEmpty) onSkipped?.call(state.skippedFollows);
    return bytes;
  }

  @override
  Future<bool> exportBackupToFile(
    String expectedFingerprint, {
    required bool Function() current,
    void Function(Set<String>)? onSkipped,
  }) async {
    if (!current()) return false;
    final generation = workspace.captureGeneration();
    final exporter = AnimeExternalExport(workspace.offlineStore.root.parent);
    final keys = workspace.syncKeyVault;
    var changed = false;
    void invalidate() => changed = true;
    keys.addListener(invalidate);
    try {
      return await exporter.backup(
        () => exportBackup(expectedFingerprint, onSkipped: onSkipped),
        current: () => current() && generation() && !changed,
      );
    } finally {
      keys.removeListener(invalidate);
    }
  }

  @override
  Future<Future<void> Function()> previewBackup(
    Uint8List bytes,
    String expectedFingerprint, {
    void Function(Set<String>)? onSkipped,
  }) async {
    final key = await _backupKey(expectedFingerprint);
    final before = await workspace.readSyncState();
    final snapshot = await dav.AnimeLocalBackup.decode(bytes, key);
    if (before.skippedFollows.isNotEmpty) onSkipped?.call(before.skippedFollows);
    return () async {
      await _backupKey(expectedFingerprint);
      await workspace.commitSyncState(before, snapshot);
    };
  }

  @override
  Future<AnimeWebDavResult> syncWebDav() => _sync();

  Future<AnimeWebDavResult> _sync({
    dav.AnimeWebDavSync? session,
    dav.AnimeSyncConflict? conflict,
    AnimeWebDavChoice? choice,
  }) async {
    try {
      final client =
          session ??
          await workspace.openWebDavSync(expectedAccount: _shownAccount, expectedFingerprint: _shownFingerprint);
      // 每次确认都重新读取本机快照，服务端版本与本机摘要交给同一会话二次核对。
      final local = await workspace.readSyncState();
      final checkpoint = local.checkpoint;
      final result = await client.sync(
        local.snapshot,
        includeConflictPreview: true,
        skippedFollows: local.skippedFollows,
        validateMerge: (snapshot) => workspace.validateSyncSnapshot(local, snapshot),
        previous: checkpoint == null ? null : dav.AnimeSyncCheckpoint.fromJson(checkpoint),
        confirmedConflict: conflict,
        resolution: choice == null ? null : dav.AnimeSyncResolution.values.byName(choice.name),
      );
      if (result is dav.AnimeSyncConflict) {
        if (!result.canConfirm) return const AnimeWebDavReport(AnimeWebDavStatus.writeUnknown);
        return AnimeWebDavConflict(
          reason: AnimeWebDavReason.values.byName(result.reason.name),
          canDownload: result.canDownload,
          preview: result.preview,
          mergeBlocked: result.mergeBlocked,
          skippedFollows: local.skippedFollows.length,
          resolve: (value) => _sync(session: client, conflict: result, choice: value),
        );
      }
      final success = result as dav.AnimeSyncSuccess;
      if (conflict != null || success.status != dav.AnimeWebDavStatus.upToDate) {
        await workspace.commitSyncState(local, success.snapshot, session: client, checkpoint: success.checkpoint);
      }
      return AnimeWebDavReport(
        AnimeWebDavStatus.values.byName(success.status.name),
        manifestWarning: success.manifestWarning,
        skippedFollows: local.skippedFollows.length,
      );
    } on AnimeGatewayException catch (error) {
      if (error.code == AnimeGatewayError.denied) return const AnimeWebDavReport(AnimeWebDavStatus.denied);
      rethrow;
    } on dav.AnimeWebDavException catch (error) {
      final status = switch (error.code) {
        dav.AnimeWebDavError.wrongKey => AnimeWebDavStatus.wrongKey,
        dav.AnimeWebDavError.strongEtagRequired => AnimeWebDavStatus.strongEtagRequired,
        dav.AnimeWebDavError.writeUnknown => AnimeWebDavStatus.writeUnknown,
        _ => null,
      };
      if (status == null) rethrow;
      return AnimeWebDavReport(status);
    }
  }
}
