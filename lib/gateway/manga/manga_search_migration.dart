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

typedef _ChapterIndex = ({int count, Map<double, int?> numbers, double? latest, String revision});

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

mixin _SearchMigration on _ExtensionService {
  @override
  Future<List<MangaSourceDescriptor>> allSources() async {
    final prefs = await updatePreferences();
    final servers = await _gate(_db.remoteServers);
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
        hit = MangaAggregateSearchHit(source: source, items: page.items);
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

  @override
  Future<List<MangaMigrationCandidate>> findMigrationCandidates(int mangaId, {String? instanceId}) async {
    final book = await _gate(() => _db.manga(mangaId)) ?? (throw _missing);
    final targets = {
      for (final source in await allSources())
        if (source.sourceId != book.data.source && (instanceId == null || instanceId == source.instanceId))
          source.instanceId,
    };
    if (instanceId != null && targets.isEmpty) throw _missing;
    final candidates = <(String, String), MangaMigrationCandidate>{};
    MangaRemoteException? firstFailure;
    for (final query in _titles(book)) {
      if (targets.isEmpty || _closed) break;
      final hits = await aggregateSearch(query, instanceIds: targets);
      if (hits.length < targets.length) {
        // 搜索期间图源可能被停用，不能把丢失的目标算作搜索成功。
        targets.retainAll(hits.map((hit) => hit.source.instanceId));
        firstFailure ??= _missing;
      }
      for (final hit in hits) {
        if (hit.error case final code?) {
          targets.remove(hit.source.instanceId);
          firstFailure ??= MangaRemoteException(
            '迁源搜索失败',
            code: code,
            challenge: hit.challenge,
            retryAt: hit.retryAt,
          );
          continue;
        }
        for (final item in hit.items.where((item) => item.navigationCursor == null).take(50)) {
          final key = (hit.source.instanceId, item.id);
          candidates.putIfAbsent(
            key,
            () => MangaMigrationCandidate(source: hit.source, item: item, score: _similarity(book, item.title)),
          );
        }
      }
    }
    // 有可用候选时保留其它图源的成果。只有完整查完也没有候选，才是空结果。
    if (_closed) throw _cancelled;
    if (candidates.isEmpty && firstFailure != null) throw firstFailure;
    final sorted = candidates.values.toList()..sort((a, b) => b.score.compareTo(a.score));
    return sorted.take(100).toList();
  }

  // 同章号有多个译本时不猜测。预览和执行分别核对章号、阅读状态和身份，拒绝过期预览。
  Future<_ChapterIndex> _index(MangaRecord book) async {
    final numbers = <double, int?>{};
    double? latest;
    var count = 0, cursor = 0;
    final pages = <String>[];
    while (true) {
      final page = await _db.migrationChapters(book.id, cursor);
      final states = <Object?>[];
      for (final chapter in page) {
        final number = chapter.chapterNumber >= 0
            ? chapter.chapterNumber
            : recognizeChapter(chapter.name, mangaTitle: book.title).chapterNumber;
        states.add([chapter.id, chapter.data.url, number, chapter.read, chapter.bookmark, chapter.data.lastPageRead]);
        if (number < 0 || !number.isFinite) continue;
        latest = max(latest ?? number, number);
        numbers[number] = numbers.containsKey(number) ? null : chapter.id;
      }
      pages.add(_hash(states));
      count += page.length;
      if (page.length < 500) break;
      if (count >= 50000) throw const MangaRemoteException('迁源章节过多', code: MangaErrorCode.budgetExceeded);
      cursor = page.last.id;
    }
    final revision = _hash([
      book.id,
      book.data.source.decimal,
      book.data.url,
      book.title,
      book.favorite,
      book.notes,
      book.remoteInstanceId,
      book.categoryIds.toList()..sort(),
      book.coverPath,
      pages,
    ]);
    return (count: count, numbers: numbers, latest: latest, revision: revision);
  }

  static String _hash(Object value) => sha256.convert(utf8.encode(jsonEncode(value))).toString();

  final _previews = Expando<String>();

  Future<MangaMigrationDiff> _diff(int originalId, int targetId) async {
    final original = await _db.manga(originalId) ?? (throw _missing);
    final target = await _db.manga(targetId) ?? (throw _missing);
    if (original.data.source == target.data.source ||
        !target.data.source.isLocal && (target.remoteInstanceId ?? '').isEmpty) {
      throw _changed;
    }
    final before = await _index(original);
    final after = await _index(target);
    final matches = [
      for (final entry in before.numbers.entries)
        if (entry.value != null && after.numbers[entry.key] != null)
          MangaMigrationChapterMatch(
            originalChapterId: entry.value!,
            targetChapterId: after.numbers[entry.key]!,
            number: entry.key,
          ),
    ];
    final title = _similarity(original, target.title);
    final overlap = matches.length / max(1, before.count);
    final score = 0.6 * title + 0.4 * overlap;
    final diff = MangaMigrationDiff(
      originalId: originalId,
      targetId: targetId,
      titleSimilarity: title,
      score: score,
      chapterCountDelta: after.count - before.count,
      originalLatest: before.latest,
      targetLatest: after.latest,
      matches: List.unmodifiable(matches),
      reasons: [
        title == 1 ? '书名或别名一致' : '书名接近 ${(title * 100).round()}%',
        '章号匹配 ${matches.length}/${before.count}',
        if (before.numbers.containsValue(null) || after.numbers.containsValue(null)) '重号章节不迁移',
        if (before.latest != null && after.latest != null && before.latest! > after.latest!) '目标最新章较早',
      ],
    );
    _previews[diff] = before.revision + after.revision;
    return diff;
  }

  @override
  Future<MangaMigrationDiff> previewMigration(int mangaId, MangaMigrationCandidate candidate) async {
    final current = await _gate(() => _db.manga(mangaId)) ?? (throw _missing);
    if (candidate.source.sourceId == current.data.source) throw _changed;
    final id = await syncSourceManga(candidate.source.instanceId, candidate.item, favorite: false);
    return _gate(() => _diff(mangaId, id));
  }

  @override
  Future<MangaMigrationResult> executeMigration(MangaMigrationDiff diff, MangaMigrationOptions options) =>
      _gate(() async {
        final revision = _previews[diff];
        if (revision == null) throw _changed;
        final fresh = await _diff(diff.originalId, diff.targetId);
        if (_previews[fresh] != revision) throw _changed;
        _previews[diff] = null;
        return _db.executeMigrationTransaction(fresh, options);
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
