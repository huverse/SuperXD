part of 'package:superxd/gateway/manga/manga_gateway_workspace.dart';

/// 每次只派发一个任务给空闲协程。结果按图源顺序交付，单个失败不取消同批其它任务。
Future<void> _parallel(int length, int concurrency, Future<void> Function(int) job) async {
  var next = 0;
  Future<void> work() async {
    while (next < length) {
      await job(next++);
    }
  }

  await Future.wait(List.generate(min(length, concurrency), (_) => work()));
}

typedef _MigrationContinuation = ({
  MangaRecord book,
  MangaSourceDescriptor source,
  Iterable<MangaMigrationCandidate> remaining,
  List<({String query, String cursor})> cursors,
});
typedef _MigrationChapter = ({int id, String name, bool read, bool bookmark, int page});
typedef _ChapterIndex = ({int count, Map<double, _MigrationChapter?> numbers, double? latest});
typedef _MigrationPreview = ({
  MangaMigrationTarget? remote, void Function() check, Stopwatch age, Uri? link, String? cacheId,
});

// 整轮只订阅一次取消信号，按书只保留正在处理的请求。详情刷新和手动下载不登记。
final class _LibraryUpdate {
  _LibraryUpdate(Future<void>? cancel) {
    if (cancel != null) {
      _Binding._forward(cancel, WeakReference(stop));
      unawaited(stop.future.then((_) => cancelBooks()));
    }
  }

  final stop = Completer<void>();
  final books = <int, Completer<void>>{};

  void cancelBooks([Set<int>? ids]) {
    for (final entry in books.entries) {
      if (ids != null && !ids.contains(entry.key)) continue;
      if (!entry.value.isCompleted) entry.value.complete();
    }
  }
}

mixin _SearchMigration on _ExtensionService implements MangaMigrationSessionPort, MangaMigrationContinuationPort {
  Future<List<MangaRemoteServerSummary>> remoteServers();

  @override
  Future<List<MangaSourceDescriptor>> allSources() async {
    final prefs = await updatePreferences();
    final servers = await remoteServers();
    final plugins = await installedPlugins();
    final pinned = await _gate(_db.pinnedSources);
    return [
      MangaSourceDescriptor(
        instanceId: 'local',
        sourceId: MihonSourceId.local,
        name: '本地',
        kind: MangaRuntimeKind.local,
        pinned: pinned.contains('local'),
      ),
      // [人工决策-2026-12-24 17:20:00] 已保存的自托管书库继续参与浏览与搜源，连接时复核实际地址。
      for (final server in servers)
        MangaSourceDescriptor(
          instanceId: server.instanceId,
          sourceId: server.sourceId,
          name: server.displayName,
          kind: MangaRuntimeKind.https,
          remoteKind: server.kind,
          pinned: pinned.contains(server.instanceId),
        ),
      for (final plugin in plugins)
        if (plugin.enabled && !plugin.revoked)
          for (final source in plugin.manifest.sources)
            if (source.rating.index <= prefs.maxContentRating.index)
              MangaSourceDescriptor(
                instanceId: source.instanceId,
                sourceId: source.sourceId,
                name: source.name,
                kind: MangaRuntimeKind.javascript,
                pinned: pinned.contains(source.instanceId),
                language: source.language,
                rating: source.rating,
                pluginId: plugin.id,
                iconPath: plugin.iconPath,
                filters: source.filters,
                dynamicFilters: source.capabilities.contains(MangaPluginCapability.filters),
                preferences: source.preferences,
              ),
    ];
  }

  // 同一次失败只能换线一次。连接器对象随包、授权或线路改变，A→B→A 也不能复用。
  final _failovers = Expando<WeakReference<_ScriptConnector>>();

  Future<MangaRemoteCatalogPage> _browseScript(
    _ScriptConnector script, String query, String? cursor, Map<String, String> filters, bool latest, Future<void> stop, {
    required bool readOnlyReplay,
  }) async {
    query = effectiveMangaSearchQuery(script.package.manifest.id, query);
    final hub = _routeHub;
    final auth = _distributionGeneration;
    final network = hub.networkGeneration;
    final workspace = hub.workspaceGeneration(EndpointScope.mangaSource, _db.dbPath);
    final request = script._request(MangaPurpose.browse, stop);
    final trace = _http.traceCatalog(request, readOnlyReplay: readOnlyReplay);
    final source = script.source;
    final configuration = _configuration(script);
    EndpointRouteKey? route() {
      final origin = trace.origin;
      // 单纯换线沿用配置代次。旧连接器仍能证明本次 GET 的来源，但不能凭它再次触发换线。
      final current = _bindings[source.instanceId]?.connector;
      if (origin == null || auth != _distributionGeneration || network != hub.networkGeneration ||
          workspace != hub.workspaceGeneration(EndpointScope.mangaSource, _db.dbPath) ||
          current == null || configuration != _configuration(current) || !_http.allowsProbe) {
        return null;
      }
      final match = [
        for (final group in deriveMangaSourceRouteGroups(script.package.manifest, source))
          for (final option in group.options)
            if (option.purpose == 'metadata' && option.probeUri?.origin == origin) (group, option),
      ];
      if (match.length != 1) return null;
      final (group, option) = match.single;
      if (group.kind == MangaPluginRouteKind.reader || group.kind == MangaPluginRouteKind.image ||
          script.preferences[group.prefId] != option.value) {
        return null;
      }
      return _routeKey(hub, script.package, source.instanceId, group, option, script);
    }
    MangaCatalogProvenance provenance({bool transportFailure = false}) => MangaCatalogProvenance(
      script._catalogOperation(query, latest), script.package.sha256, configuration, route(),
      transportFailure: transportFailure,
    );
    try {
      final page = await script.browse(query: query, cursor: cursor, filters: filters, latest: latest, catalogRequest: request);
      return MangaRemoteCatalogPage(items: page.items, nextCursor: page.nextCursor,
          provenance: provenance(), sendPhase: trace.phase, hasPost: request.hasPost);
    } on MangaRemoteException catch (error, stack) {
      final origin = _http.failedCatalogOrigin(error);
      final proof = provenance(transportFailure: !request.hasPost && origin != null && origin == trace.origin);
      final current = !readOnlyReplay && _bindings[source.instanceId]?.connector == script;
      final failed = MangaRemoteException(
        error.message, code: error.code, statusCode: error.statusCode, retryAt: error.retryAt, challenge: error.challenge,
        provenance: proof, sendPhase: trace.phase, hasPost: request.hasPost,
        failoverRoute: current && proof.transportFailure ? proof.route : null,
      );
      if (failed.canFailoverRoute) _failovers[failed] = WeakReference(script);
      Error.throwWithStackTrace(failed, stack);
    }
  }

  @override
  Future<MangaRemoteCatalogPage> browseSource(
    String instanceId, {
    String query = '',
    String? cursor,
    Map<String, String> filters = const {},
    bool latest = false,
    bool readOnlyReplay = false,
    Future<void>? cancel,
  }) async {
    // 全局搜源也经过这里。网址只能交给声明了对应站点的扩展，不转发给自托管书库。
    final link = _linkPrefix.hasMatch(query.trimLeft());
    if (link && !_isJs(instanceId)) return const MangaRemoteCatalogPage(items: []);
    if (query.length > (link ? 8192 : 512) || (cursor?.length ?? 0) > 2048) throw _invalid;
    if (instanceId == 'local') {
      final offset = cursor == null ? 0 : int.tryParse(cursor);
      if (offset == null || offset < 0) throw _invalid;
      final statusName = filters['status'];
      final status = MangaStatus.values.where((s) => s.name == statusName).firstOrNull;
      final rawTags = filters['tags'] ?? '';
      if ((statusName != null && status == null) || rawTags.length > MangaCatalogFilter.maxTagCharacters) throw _invalid;
      final tags = rawTags.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toSet();
      if (tags.length > MangaCatalogFilter.maxTags) throw _invalid;
      // 书架摘要没有收藏标志，旧备份的收藏时间可以为零，直接沿用查询范围。
      const favorite = true;
      final local = await _gate(() => _db.library(
        sourceId: MihonSourceId.local,
        favorite: favorite,
        query: query,
        catalog: MangaCatalogFilter(status: status, tags: tags),
        preferences: latest
            ? const MangaLibraryPreferences(sort: MangaSort.lastUpdated, descending: true)
            : const MangaLibraryPreferences(),
        offset: offset,
        limit: 101,
      ));
      return MangaRemoteCatalogPage(
        items: [
          for (final item in local.take(100))
            MangaRemoteMangaItem(
              id: item.id.toString(),
              title: item.title,
              author: item.author,
              chapterCount: item.totalCount,
              coverPath: item.coverPath,
              inLibrary: favorite,
              status: item.status < 0 ? null : MangaStatus.values.elementAtOrNull(item.status),
              tags: item.genre.toSet(),
            ),
        ],
        nextCursor: local.length > 100 ? '${offset + 100}' : null,
      );
    }
    final binding = await _binding(instanceId);
    final connector = binding.connector;
    if (readOnlyReplay && connector is! _ScriptConnector) throw _cancelled;
    return binding.use((stop) async {
      final page = connector is _ScriptConnector
          ? await _browseScript(connector, query, cursor, filters, latest, stop, readOnlyReplay: readOnlyReplay)
          : await connector.browse(query: query, cursor: cursor, cancel: stop);
      final source = connector is _ScriptConnector ? connector.source.sourceId : binding.config!.summary.sourceId;
      return _gate(() => _catalogStatus(binding, source, page));
    }, cancel: cancel);
  }

  // 按 (source_id, remote_url) 唯一键分批核对这一页，目录和未绑定的备份不参与。
  Future<MangaRemoteCatalogPage> _catalogStatus(_Binding binding, MihonSourceId source, MangaRemoteCatalogPage page) async {
    final ids = [for (final item in page.items) if (item.navigationCursor == null) item.id];
    final known = <String, ({bool favorite, String? path})>{};
    const batchSize = 400;
    for (var i = 0; i < ids.length; i += batchSize) {
      binding.check();
      final batch = ids.sublist(i, min(i + batchSize, ids.length));
      final slots = List.filled(batch.length, '?').join(',');
      final rows = await _db.raw.query(
        'manga',
        // 收藏标志只投影，放入 WHERE 时 SQLite 对大页会改用 manga_shelf 扫描全部收藏。
        columns: ['remote_url', 'favorite', 'cover_path', 'custom_cover_path'],
        where: 'source_id=? AND remote_url IN ($slots) '
            'AND EXISTS (SELECT 1 FROM remote_binding WHERE manga_id=manga.id AND chapter_id=0)',
        whereArgs: [source.decimal, ...batch],
      );
      await Future.wait(rows.map((row) async {
        final path = await mangaCoverPath(_db.baseDirectory, row);
        final favorite = row['favorite'] == 1;
        if (favorite || path != null) known[row['remote_url'] as String] = (favorite: favorite, path: path);
      }));
    }
    binding.check();
    if (known.isEmpty) return page;
    return MangaRemoteCatalogPage(
      nextCursor: page.nextCursor,
      provenance: page.provenance, sendPhase: page.sendPhase, hasPost: page.hasPost,
      items: [
        for (final item in page.items)
          if (known[item.id] case final record? when item.navigationCursor == null)
            MangaRemoteMangaItem(
              id: item.id, title: item.title, author: item.author, status: item.status, tags: item.tags,
              chapterCount: item.chapterCount,
              coverPath: record.path ?? item.coverPath, inLibrary: record.favorite,
              cover: item.cover, description: item.description,
            )
          else
            item,
      ],
    );
  }

  @override
  Future<List<MangaAggregateSearchHit>> aggregateSearch(
    String query, {
    Set<String>? instanceIds,
    Future<void>? cancel,
    void Function(MangaAggregateSearchHit)? onResult,
  }) async {
    final stop = Completer<void>();
    if (cancel != null) _Binding._forward(cancel, WeakReference(stop));
    final sources = (await allSources())
        .where((s) => instanceIds == null || instanceIds.contains(s.instanceId))
        .toList();
    final result = List<MangaAggregateSearchHit?>.filled(sources.length, null);
    final settings = await _gate(_db.moduleSettings);
    await _parallel(sources.length, settings.globalSearchConcurrency, (index) async {
      if (_closed || stop.isCompleted) return;
      final source = sources[index];
      MangaAggregateSearchHit hit;
      try {
        final page = await browseSource(source.instanceId, query: query, cancel: stop.future);
        hit = MangaAggregateSearchHit(source: source, items: page.items, nextCursor: page.nextCursor);
      } catch (error, stack) {
        if (_closed || stop.isCompleted) return;
        campusLog('[Manga] action=search errorType=${error.runtimeType}\n$stack');
        hit = MangaAggregateSearchHit(
          source: source,
          error: error is MangaRemoteException ? error.code : MangaErrorCode.corrupt,
          challenge: error is MangaRemoteException ? error.challenge : null,
          retryAt: error is MangaRemoteException ? error.retryAt : null,
        );
      }
      if (_closed || stop.isCompleted) return;
      result[index] = hit;
      onResult?.call(hit);
    });
    return result.whereType<MangaAggregateSearchHit>().toList();
  }

  @override
  Future<int> syncSourceManga(String instanceId, MangaRemoteMangaItem item, {bool favorite = true}) async {
    if (instanceId != 'local') return _sync(instanceId, item, favorite, MangaPurpose.browse, persistCover: true);
    final id = int.tryParse(item.id) ?? (throw _invalid);
    return _gate(() async {
      final book = await _db.manga(id);
      if (book == null || !book.data.source.isLocal) throw _missing;
      if (favorite && !book.favorite) await _db.setFavorite({id}, true);
      return id;
    }, write: favorite);
  }

  Iterable<String> _titles(MangaRecord book) => {
    for (final text in [book.title, ...book.data.altTitles])
      if (text.trim().isNotEmpty) normalizeMangaSearchText(text),
  }.take(5);

  double _similarity(MangaRecord original, String target) =>
      _titles(original).fold<double>(0, (best, title) => max(best, mangaTitleSimilarity(title, target)));

  // 按源翻页。缓存余项优先，真实游标只与返回它的那个别名配对，不写数据库。
  final _continuations = Expando<_MigrationContinuation>();

  MangaMigrationCandidatePage _page(_MigrationContinuation state, {MangaRemoteException? error}) {
    final candidates = state.remaining.take(50).toList();
    final rest = state.remaining.skip(candidates.length);
    final hit = MangaAggregateSearchHit(
      source: state.source,
      items: [for (final c in candidates) c.item],
      nextCursor: rest.isNotEmpty ? 'cached' : state.cursors.firstOrNull?.cursor,
      error: error?.code, challenge: error?.challenge, retryAt: error?.retryAt,
    );
    if (hit.hasMore) {
      _continuations[hit] = (
        source: state.source, book: state.book, remaining: rest, cursors: state.cursors,
      );
    }
    return (hit: hit, candidates: candidates);
  }

  List<MangaMigrationCandidate> _rank(MangaRecord book, MangaSourceDescriptor source, Iterable<MangaRemoteMangaItem> items) =>
      [for (final item in items) MangaMigrationCandidate(source: source, item: item, score: _similarity(book, item.title))]
        ..sort(_compareCandidates);

  int _compareCandidates(MangaMigrationCandidate a, MangaMigrationCandidate b) {
    final byScore = b.score.compareTo(a.score);
    if (byScore != 0) return byScore;
    final bySource = a.source.instanceId.compareTo(b.source.instanceId);
    return bySource == 0 ? a.item.id.compareTo(b.item.id) : bySource;
  }

  @override
  Future<MangaMigrationCandidatePage> continueMigrationSearch(MangaAggregateSearchHit hit, {Future<void>? cancel}) async {
    final state = _continuations[hit];
    if (_closed || state == null) throw _changed;
    if (state.remaining.isNotEmpty) return _page(state);
    final request = state.cursors.first;
    final next = await browseSource(hit.source.instanceId, query: request.query, cursor: request.cursor, cancel: cancel);
    final cursors = [
      if (next.nextCursor case final cursor? when cursor != request.cursor) (query: request.query, cursor: cursor),
      ...state.cursors.skip(1),
    ];
    return _page((
      book: state.book, source: state.source, cursors: cursors,
      remaining: _rank(state.book, state.source, next.items.where((i) => i.navigationCursor == null)),
    ));
  }

  @override
  Future<List<MangaMigrationCandidate>> findMigrationCandidates(int mangaId, {String? instanceId}) =>
      searchMigration(mangaId, instanceId: instanceId);

  @override
  Future<List<MangaMigrationCandidate>> searchMigration(
    int mangaId, {
    String? instanceId,
    String? query,
    Future<void>? cancel,
    void Function(MangaAggregateSearchHit hit, List<MangaMigrationCandidate> candidates)? onResult,
  }) async {
    final stop = Completer<void>();
    if (cancel != null) _Binding._forward(cancel, WeakReference(stop));
    final book = await _gate(() => _db.manga(mangaId)) ?? (throw _missing);
    final targets = (await allSources()).where((s) => s.sourceId != book.data.source &&
        (instanceId == null || instanceId == s.instanceId)).toList();
    if (instanceId != null && targets.isEmpty) throw _missing;
    final terms = (query == null ? _titles(book) : [query.trim()]).where((q) => q.isNotEmpty).toList();
    final limit = (await _gate(_db.moduleSettings)).globalSearchConcurrency;
    final best = <MangaMigrationCandidate>[];
    MangaRemoteException? failure;
    bool active() => !_closed && !stop.isCompleted;
    // 每源的别名共用限额。单源失败即停止该源，不阻塞其他已完成源的交付。
    await _parallel(targets.length, limit, (index) async {
      if (!active()) return;
      final source = targets[index];
      final items = <String, MangaRemoteMangaItem>{};
      MangaRemoteException? error;
      final cursors = <({String query, String cursor})>[];
      for (final term in terms.map((q) => effectiveMangaSearchQuery(source.pluginId, q)).toSet()) {
        if (!active()) return;
        try {
          final page = await browseSource(source.instanceId, query: term, cancel: stop.future);
          if (page.nextCursor case final next?) cursors.add((query: term, cursor: next));
          for (final item in page.items.where((i) => i.navigationCursor == null)) {
            items.putIfAbsent(item.id, () => item);
          }
        } catch (e, stack) {
          if (!active()) return;
          campusLog('[Manga] action=migrationSearch errorType=${e.runtimeType}\n$stack');
          error = e is MangaRemoteException ? e : _invalid;
          failure ??= error;
          break;
        }
      }
      if (!active()) return;
      final page = _page((
        source: source, book: book, remaining: _rank(book, source, items.values), cursors: cursors,
      ), error: error);
      best.addAll(page.candidates);
      best.sort(_compareCandidates);
      if (best.length > 100) best.length = 100;
      onResult?.call(page.hit, List.unmodifiable(best));
    });
    if (!active()) throw _cancelled;
    if (best.isEmpty && failure != null) throw failure!;
    return best;
  }

  final _previews = Expando<_MigrationPreview>();
  final _receipts = Expando<({String receipt, OpdsMigrationLink? link})>();

  Future<MangaRemoteLinkVaultPort> _linkVault(OpdsMigrationLink link) async {
    final vault = _vault;
    if (vault is! MangaRemoteLinkVaultPort || (await vault.read(link.id))?.cacheId != link.cacheId) {
      throw OpdsMigrationLink.pending;
    }
    return vault as MangaRemoteLinkVaultPort;
  }

  Future<void> _publishLink(OpdsMigrationLink link) async {
    await link.publish(await _linkVault(link));
    await _db.finishMigrationLink(link.id, link.receipt);
  }

  Future<void> _recoverMigrationLinks([String? id]) async {
    for (final row in await _db.pendingMigrationLinks(id)) {
      try {
        await _publishLink(OpdsMigrationLink(row.id, row.key, row.cacheId, row.receipt));
      } catch (error, stack) {
        campusLog('[Manga] action=recoverOpdsLink errorType=${error.runtimeType}\n$stack');
        // 开库时隔离故障实例。访问该实例时明确报告待恢复，不能静默回退根目录。
        if (id != null) throw OpdsMigrationLink.pending;
      }
    }
  }

  // 已有远端目标也按本次详情匹配，阅读状态按稳定远端章键叠加。重号不猜测译本。
  _ChapterIndex _index(MangaMigrationBook? stored, [MangaMigrationTarget? remote]) {
    final numbers = <double, _MigrationChapter?>{};
    double? latest;
    var count = 0;
    void add(int id, String name, double number, MangaChapterRecord? local) {
      count++;
      if (number < 0 || !number.isFinite) return;
      latest = max(latest ?? number, number);
      numbers[number] = numbers.containsKey(number) ? null : (
        id: id, name: name, read: local?.read ?? false, bookmark: local?.bookmark ?? false,
        page: local?.data.lastPageRead ?? 0,
      );
    }
    if (remote == null) {
      for (final chapter in stored!.chapters) {
        add(chapter.id, chapter.name, chapter.chapterNumber, chapter);
      }
    } else {
      final known = {for (final c in stored?.chapters ?? const <MangaChapterRecord>[]) c.data.url: c};
      final excluded = stored?.book.excludedScanlators.toSet() ?? const <String>{};
      for (final (i, c) in remote.chapters.indexed) {
        final local = known.remove(c.id);
        if (excluded.contains(c.scanlator ?? '')) continue;
        add(-i - 1, c.name, c.number, local);
      }
      // 增量同步不会删除远端本次未返回的旧译本，它们同样参与判重。
      for (final c in known.values) {
        add(c.id, c.name, c.chapterNumber, c);
      }
    }
    return (count: count, numbers: numbers, latest: latest);
  }

  MangaMigrationDiff _diff(MangaMigrationPair pair, MangaMigrationTarget? remote) {
    final original = pair.original.book;
    final target = pair.target?.book;
    final verifiedTitle = remote?.book.title ?? target!.title;
    final before = _index(pair.original);
    final after = _index(pair.target, remote);
    final matches = <MangaMigrationChapterMatch>[];
    var progress = 0;
    for (final entry in before.numbers.entries) {
      final from = entry.value, to = after.numbers[entry.key];
      if (from == null || to == null) continue;
      if (from.read && !to.read || from.bookmark && !to.bookmark || from.page > to.page) progress++;
      matches.add(MangaMigrationChapterMatch(
        originalChapterId: from.id, targetChapterId: to.id, number: entry.key,
        originalName: from.name, targetName: to.name,
      ));
    }
    final duplicateNumbers = {
      for (final e in [...before.numbers.entries, ...after.numbers.entries]) if (e.value == null) e.key,
    };
    final title = _similarity(original, verifiedTitle);
    final overlap = matches.length / max(1, before.count);
    final retained = {for (final track in target?.tracks ?? const <MangaTrackRecord>[]) track.trackerId};
    return MangaMigrationDiff(
      originalId: original.id, targetId: target?.id ?? 0,
      verifiedTitle: verifiedTitle, author: remote?.book.author ?? target?.data.author,
      cover: remote?.book.cover, coverPath: target?.coverPath, originalCoverPath: original.coverPath,
      previewSnapshotRevision: pair.revision,
      titleSimilarity: title, score: 0.6 * title + 0.4 * overlap,
      chapterCount: after.count, originalChapterCount: before.count, chapterCountDelta: after.count - before.count,
      originalLatest: before.latest, targetLatest: after.latest,
      matches: List.unmodifiable(matches), unmatchedCount: before.count - matches.length,
      duplicateNumberCount: duplicateNumbers.length, progressCount: progress,
      newCategoryCount: original.categoryIds.difference(target?.categoryIds ?? const {}).length,
      newTrackerCount: original.tracks.where((t) => !retained.contains(t.trackerId)).length,
      retainedTrackerCount: retained.length,
      hasExistingNotes: target?.notes.isNotEmpty ?? false, hasExistingCustomCover: target?.customCover ?? false,
      hasOriginalNotes: original.notes.isNotEmpty, hasOriginalCustomCover: original.customCover,
      reasons: [
        title == 1 ? '书名或别名一致' : '书名接近 ${(title * 100).round()}%',
        '章号匹配 ${matches.length}/${before.count}',
        if (duplicateNumbers.isNotEmpty) '重号章节不迁移',
        if (before.latest != null && after.latest != null && before.latest! > after.latest!) '目标最新章较早',
      ],
    );
  }

  @override
  Future<MangaMigrationDiff> previewMigration(
    int mangaId,
    MangaMigrationCandidate candidate, {
    Future<void>? cancel,
    MangaChallengeSession? session,
    bool Function()? authorized,
  }) async {
    final stop = Completer<void>();
    if (cancel != null) _Binding._forward(cancel, WeakReference(stop));
    final source = candidate.source;
    final item = candidate.item;
    final id = source.instanceId;
    final current = await _gate(() => _db.manga(mangaId)) ?? (throw _missing);
    if (source.sourceId == current.data.source || item.navigationCursor != null) throw _changed;
    final binding = id == 'local' ? null : await _binding(id);
    final connector = binding?.connector;
    final revision = connector == null ? null : _configuration(connector);
    void check() {
      if (authorized?.call() == false) throw _changed;
      if (_closed || stop.isCompleted) throw _cancelled;
      if (connector != null && (_bindings[id]?.connector != connector || _configuration(connector) != revision ||
          _revoking.contains(id) || _withdrawing.contains(id))) {
        throw _changed;
      }
    }
    check();
    final localId = binding == null ? int.tryParse(item.id) ?? (throw _invalid) : 0;
    Uri? link;
    Future<MangaMigrationTarget> load(Future<void> signal) async {
      if (connector is _ScriptConnector) {
        if (source.sourceId != connector.source.sourceId) throw _changed;
        if (!connector.source.capabilities.contains(MangaPluginCapability.details)) {
          throw const MangaRemoteException('图源不支持核对详情', code: MangaErrorCode.unsupported);
        }
        final snap = await connector.snapshot(item, MangaPurpose.browse, signal);
        return (
          instanceId: id, sourceId: source.sourceId, book: snap.book,
          chapters: snap.chapters, dates: snap.dates, strategy: connector.source.updateStrategy,
        );
      }
      final config = binding!.config ?? (throw _missing);
      if (config.summary.sourceId != source.sourceId || !config.safeLabel(item.id)) throw _changed;
      final chapters = connector is OpdsConnector
          ? await connector.chapters(item.id, cancel: signal, deferLink: (uri) => link = uri)
          : await connector!.chapters(item.id, cancel: signal);
      check();
      if (chapters.isEmpty || chapters.any((c) => !config.safeLabel(c.name) || !config.safeLabel(c.id))) throw _invalid;
      final book = await connector!.readMetadata(item.id, chapters, MangaPurpose.browse, signal);
      if (book.id != item.id || !config.safeLabel(book.title) ||
          book.author != null && !config.safeLabel(book.author!) || !book.tags.every(config.safeLabel)) {
        throw _invalid;
      }
      return (
        instanceId: id, sourceId: source.sourceId, book: book,
        chapters: chapters, dates: const <int>[], strategy: null,
      );
    }
    final remote = await binding?.use<MangaMigrationTarget>(
      (signal) => _http.withPreviewSession(id, session, () => load(signal)), cancel: stop.future,
    );
    check();
    final pair = await _gate(() => _db.migrationPair(mangaId, localId, remote));
    check();
    final diff = _diff(pair, remote);
    _previews[diff] = (remote: remote, check: check, age: Stopwatch()..start(), link: link, cacheId: binding?.config?.cacheId);
    return diff;
  }

  @override
  Future<MangaMigrationResult> executeMigration(MangaMigrationDiff diff, MangaMigrationOptions options) =>
      _gate(() async {
        final preview = _previews[diff];
        _previews[diff] = null;
        if (preview == null || preview.age.elapsed >= const Duration(minutes: 15)) throw _changed;
        preview.check();
        final receipt = const Uuid().v4();
        final remote = preview.remote;
        final link = preview.link == null ? null :
            OpdsMigrationLink(remote!.instanceId, remote.book.id, preview.cacheId!, receipt);
        _receipts[diff] = (receipt: receipt, link: link);
        if (link != null) {
          await _recoverMigrationLinks(link.id);
          preview.check();
          await link.stage(await _linkVault(link), preview.link!);
          preview.check();
        }
        final result = await _db.executeMigrationTransaction(
          diff, options, remote: remote, receipt: receipt, authorized: preview.check, opdsCacheId: link?.cacheId,
        );
        if (link != null) await _publishLink(link);
        return result;
      }, write: true);

  @override
  Future<MangaMigrationResult?> checkMigrationResult(MangaMigrationDiff diff) => _gate(() async {
    final saved = _receipts[diff] ?? (throw _changed);
    final result = await _db.migrationReceipt(saved.receipt);
    final link = saved.link;
    if (result != null && link != null) {
      await _recoverMigrationLinks(link.id);
      final vault = await _linkVault(link);
      if (await vault.readLink(link.id, link.key, cacheId: link.cacheId) == null) throw OpdsMigrationLink.pending;
    }
    return result;
  }, write: true);

  @override
  Future<int> rollbackMigration(int migrationId) =>
      _gate(() => _db.rollbackMigrationTransaction(migrationId), write: true);

  @override
  Future<MangaUpdatePreferences> updatePreferences() => _gate(_db.updatePreferences);

  @override
  Future<void> saveUpdatePreferences(MangaUpdatePreferences preferences) => _changeExtension(() async {
    final old = await updatePreferences();
    final affected = <String>{};
    if (preferences.maxContentRating.index < old.maxContentRating.index) {
      for (final plugin in await _summaries()) {
        for (final source in plugin.manifest.sources) {
          if (source.rating.index > preferences.maxContentRating.index) affected.add(source.instanceId);
        }
      }
    }
    await _invalidate(affected, () => _db.saveUpdatePreferences(preferences), commitFirst: true);
  });

  @override
  Future<List<MangaUpcomingEntry>> upcomingCalendar({int days = 30}) =>
      _gate(() => _db.upcomingBooks(DateTime.now().toUtc(), days: days));

  @override
  Future<MangaLibraryUpdateResult> updateLibrary({
    void Function(MangaLibraryUpdateProgress)? onProgress,
    Future<void>? cancel,
  }) => _update(false, onProgress, cancel);

  @override
  Future<MangaLibraryUpdateResult> updateDueLibrary({
    void Function(MangaLibraryUpdateProgress)? onProgress,
    Future<void>? cancel,
  }) => _update(true, onProgress, cancel);

  _LibraryUpdate? _updating;

  void cancelLibraryUpdates(Set<int> mangaIds) => _updating?.cancelBooks(mangaIds);

  Future<MangaLibraryUpdateResult> _update(
    bool due,
    void Function(MangaLibraryUpdateProgress)? progress,
    Future<void>? cancel, {
    bool Function()? proceed,
    void Function(int)? onCursor,
    Future<void> Function(int, bool Function())? onUpdated,
  }) async {
    if (_updating != null) throw _changed;
    if (!_http.network.allows(due ? NetworkService.mangaAuto : NetworkService.mangaBrowse) ||
        !_http.network.allows(NetworkService.mangaRemote)) {
      throw _restricted;
    }
    final update = _updating = _LibraryUpdate(cancel);
    try {
      final stop = update.stop;
      final prefs = await updatePreferences();
      final excludedDownloads =
          onUpdated == null ? const <int>{} : (await _gate(_db.moduleSettings)).autoDownloadExcludedCategories;
      final sources = (await allSources()).map((s) => s.instanceId).toSet();
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      var total = 0, updated = 0, failed = 0, skipped = 0;
      final bounded = proceed != null;
      bool running() => !_closed && !stop.isCompleted && (proceed?.call() ?? true);
      Future<bool> updateBook(MangaUpdateCandidate book, Completer<void> request) async {
        bool current() => !request.isCompleted && running();
        final remote = await _gate(() async {
          if (!await _db.isFavorite(book.id)) return null;
          return _db.remoteManga(book.id);
        });
        if (remote == null || !current()) return false;
        if (remote.instanceId != book.instanceId) throw _changed;
        await _sync(
          book.instanceId,
          remote.manga,
          false,
          due ? MangaPurpose.maintenance : MangaPurpose.browse,
          cancel: request.future,
          keepGoing: current,
          refreshMetadata: prefs.refreshMetadata,
        );
        if (onUpdated != null && !book.categories.any(excludedDownloads.contains) && current()) {
          if (!await _gate(() => _db.isFavorite(book.id))) return false;
          if (current()) await onUpdated(book.id, current);
        }
        return !request.isCompleted;
      }

      var cursor = bounded ? await _gate(_db.maintenanceCursor) : 0;
      void report() => progress?.call(MangaLibraryUpdateProgress(completed: updated + failed + skipped, total: total));
      while (running()) {
        final limit = bounded ? 20 : 100;
        final books = await _gate(() => _db.updateCandidates(afterId: cursor, limit: limit));
        if (books.isEmpty) {
          if (bounded && cursor > 0) {
            cursor = 0;
            continue;
          }
          break;
        }
        cursor = books.last.id;
        total += books.length;
        report();
        await _parallel(books.length, bounded ? 1 : 3, (index) async {
          if (!running()) return;
          final book = books[index];
          if (!sources.contains(book.instanceId) ||
              book.strategy == UpdateStrategy.onlyFetchOnce ||
              prefs.skipCompleted &&
                  const {MangaStatus.completed, MangaStatus.cancelled, MangaStatus.dropped}.contains(book.status) ||
              prefs.skipUnread && book.unread > 0 ||
              prefs.skipUnstarted && !book.started ||
              book.categories.any(prefs.excludedCategoryIds.contains) ||
              due && prefs.smartUpdate && book.nextUpdate > now) {
            skipped++;
          } else {
            final request = update.books[book.id] = Completer<void>();
            try {
              if (await updateBook(book, request)) {
                updated++;
              } else if (running()) {
                skipped++;
              } else {
                return;
              }
            } catch (error, stack) {
              if (_closed || stop.isCompleted) return;
              if (request.isCompleted) {
                skipped++;
              } else {
                campusLog('[Manga] action=update_book errorType=${error.runtimeType}\n$stack');
                failed++;
              }
            } finally {
              update.books.remove(book.id);
            }
          }
          onCursor?.call(book.id == cursor && books.length < limit ? 0 : book.id);
          report();
        });
        if (bounded) break;
      }
      if (!_closed && !stop.isCompleted) await _gate(_db.recordLibraryCheck);
      return MangaLibraryUpdateResult(
        updated: updated,
        skipped: skipped,
        failed: failed,
        cancelled: _closed || stop.isCompleted,
      );
    } finally {
      _updating = null;
    }
  }
}
