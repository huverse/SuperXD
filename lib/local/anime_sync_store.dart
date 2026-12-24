part of 'package:superxd/local/anime_workspace.dart';

AnimePendingRule _restoredRule(_Json data) => AnimePendingRule(
  ruleId: data['ruleId'] as String,
  kind: data['kind'] as String,
  name: data['name'] as String,
  version: data['version'] as String,
  updatedAt: DateTime.parse(data['updatedAt'] as String),
);

/// 只在内存保存同步期间需要复核的本机版本，以及恢复时必须保留的设备字段。
final class AnimeSyncState {
  AnimeSyncState._(this._revision, this.snapshot, this.checkpoint, this._groups, this._playback, this.skippedFollows);

  final Object _revision;
  final AnimeSyncSnapshot snapshot;
  final Map<String, Object?>? checkpoint;
  final Map<String, String> _groups;
  final Map<(String, String), AnimeWatchProgress> _playback;

  /// 只保存待修复的本机编号，导出不携带这些追番，恢复不能静默丢掉原记录。
  final Set<String> skippedFollows;
}

// [人工决策-2026-12-24 21:09:45] 内核与超分仅存本机。defaults 整组不进快照，恢复也只替换下列字段。
const _portableSettings = {
  'followLayout',
  'followSort',
  'skipMode',
  'danmakuArea',
  'danmakuOpacity',
  'danmakuSpeed',
  'danmakuFontSize',
};

Future<_Json> _settingData(DatabaseExecutor db) async {
  final rows = await db.query('anime_setting', columns: ['data'], where: 'id=1');
  return rows.isEmpty ? {} : _decode(rows.single['data']);
}

_Json _preferenceTimes(_Json settings) {
  if (settings['syncTimes'] case final _Json times) return times;
  // 首版库没有编辑时间，仅保留偏离默认值的偏好。新设备空配置不会覆盖另一端。
  final defaults = const AnimeSettings().toJson();
  return {
    for (final name in _portableSettings)
      if (settings.containsKey(name) && settings[name] != defaults[name]) name: '1970-01-01T00:00:00.000Z',
  };
}

Future<void> _savePreferences(Database db, AnimeSettings settings) => db.transaction((tx) async {
  final before = await _settingData(tx);
  final next = settings.toJson();
  final now = DateTime.now().toUtc().toIso8601String();
  final timestamps = _preferenceTimes(before);
  final current = AnimeSettings.fromJson(before).toJson();
  for (final name in _portableSettings) {
    if (current[name] != next[name]) timestamps[name] = now;
  }
  await tx.insert('anime_setting', {
    'id': 1,
    'data': jsonEncode({...next, 'syncTimes': timestamps}),
  }, conflictAlgorithm: ConflictAlgorithm.replace);
});

Future<AnimeSyncState> _readSyncState(Database db, Object revision, List<AnimePendingRule> installed) async {
  final state = await db.query('anime_sync_state', columns: ['data'], where: 'id=1');
  final checkpoint = state.isEmpty ? null : jsonDecode(state.single['data'] as String) as _Json?;
  final settings = await _settingData(db);
  final timestamps = _preferenceTimes(settings);
  final values = AnimeSettings.fromJson(settings).toJson();
  final groups = <String, String>{};
  final skippedFollows = <String>{};
  final playback = <(String, String), AnimeWatchProgress>{};
  final collections = <AnimeSyncCollection>[];
  final local = <AnimeSyncLocalFollow>[];
  final progress = <AnimeSyncProgress>[];
  final segments = <AnimeSyncSegment>[];
  final danmaku = <AnimeSyncDanmaku>[];
  final shields = <String, AnimeSyncShield>{};
  final rules = <(String, String), AnimePendingRule>{};
  final tombstones = <AnimeSyncTombstone>[];

  // 通过 rowid 游标分批读，禁止全库结果一次跨平台传递。
  var remaining = 100000;
  Future<void> scan(
    String table,
    void Function(_Row) visit, {
    String join = '',
    String columns = 'r.data',
    String extra = '',
  }) async {
    var cursor = 0;
    while (true) {
      final rows = await db.rawQuery(
        '''
        SELECT r.rowid AS cursor, $columns $extra FROM $table r $join
        WHERE r.rowid>? ORDER BY r.rowid LIMIT 128''',
        [cursor],
      );
      if ((remaining -= rows.length) < 0) throw const FormatException('动漫同步记录过多');
      for (final row in rows) {
        visit(row);
      }
      if (rows.length < 128) return;
      cursor = rows.last['cursor'] as int;
    }
  }

  await scan(
    'anime_follow',
    (row) {
      final data = _decode(row['data']);
      final follow = AnimeFollowRecord.fromJson(data, subject: _subject(row));
      if (!AnimeSyncLocalFollow.canExport(follow)) {
        skippedFollows.add(follow.subjectId);
        return;
      }
      final id = follow.subject?.bangumiId;
      final status = AnimeSyncStatus.fromBangumiId(follow.status.bangumiId);
      if (follow.customGroup.isNotEmpty) groups[follow.subjectId] = follow.customGroup;
      if (id != null && follow.subjectId == 'bgm:$id') {
        collections.add(
          AnimeSyncCollection(
            subjectId: id,
            isPrivate: data['syncPrivate'] as bool?,
            status: status,
            rate: follow.score,
            comment: follow.comment,
            tags: follow.tags,
            updatedAt: follow.updatedAt,
          ),
        );
      } else {
        local.add(
          AnimeSyncLocalFollow(
            subjectId: follow.subjectId,
            title: follow.subject?.displayTitle ?? follow.subjectId,
            status: status,
            rate: follow.score,
            comment: follow.comment,
            tags: follow.tags,
            updatedAt: follow.updatedAt,
          ),
        );
      }
    },
    join: 'LEFT JOIN anime_subject s ON s.subject_id=r.subject_id',
    extra: ', s.data AS subject',
  );

  await scan(
    'anime_progress',
    (row) {
      final p = _progress(row);
      playback[(p.subjectId, p.episodeId)] = p;
      final episode = row['episode'] == null ? null : AnimeEpisode.fromJson(_decode(row['episode']));
      // 两端季号冲突时保留播放轴归属，不把另一季的真实分集号写入快照。
      final season = p.seasonId ?? episode?.seasonId;
      progress.add(
        AnimeSyncProgress(
          subjectId: p.subjectId,
          episodeId: p.episodeId,
          seasonId: season == AnimeSeason.legacyId ? null : season,
          bangumiEpisodeId: season == episode?.seasonId ? episode?.bangumiEpisodeId : null,
          updatedAt: p.updatedAt,
          lastPlayedAt: p.lastPlayedAt,
          syncedAt: p.syncedAt,
          // 旧播放器末帧回调可能略过总长。未知片长时保留进度。
          positionMs: p.durationMs > 0 && p.positionMs > p.durationMs ? p.durationMs : p.positionMs,
          durationMs: p.durationMs,
          completed: p.completed,
          playbackCompleted: p.playbackCompleted,
          cutDurationMs: p.cutDurationMs,
        ),
      );
    },
    join: 'LEFT JOIN anime_episode e ON e.subject_id=r.subject_id AND e.episode_id=r.episode_id',
    extra: ', e.data AS episode',
  );

  await scan('anime_segment', (row) {
    final s = AnimeOpEdSegment.fromJson(_decode(row['data']));
    segments.add(
      AnimeSyncSegment(
        subjectId: s.subjectId,
        seasonId: s.seasonId,
        cutKey: s.cutKey,
        updatedAt: s.updatedAt,
        opStartMs: s.opStartMs,
        opEndMs: s.opEndMs,
        edStartMs: s.edStartMs,
        edEndMs: s.edEndMs,
        userCalibrated: s.userCalibrated,
      ),
    );
  });
  await scan('anime_danmaku_map', (row) {
    final d = AnimeDanmakuMap.fromJson(_decode(row['data']));
    danmaku.add(
      AnimeSyncDanmaku(
        subjectId: d.subjectId,
        episodeId: d.episodeId,
        danmakuId: d.danmakuId,
        provider: d.provider,
        offsetMs: d.offsetMs,
        updatedAt: d.updatedAt,
      ),
    );
  });
  await scan('anime_sync_pending', (row) {
    final data = _decode(row['data']);
    if (row['kind'] == 'shield') {
      final updatedAt = DateTime.parse(data['updatedAt'] as String);
      final id = data['ruleId'] as String;
      shields[id] = AnimeSyncShield(ruleId: id, updatedAt: updatedAt, deleted: true);
    } else {
      final rule = _restoredRule(data);
      rules[(rule.kind, rule.ruleId)] = rule;
    }
  }, extra: ', r.kind');
  await scan('anime_shield_rule', (row) {
    final s = AnimeShieldRule.fromJson(_decode(row['data']));
    shields[s.ruleId] = AnimeSyncShield(
      ruleId: s.ruleId,
      pattern: s.pattern,
      regex: s.regex,
      enabled: s.enabled,
      updatedAt: s.updatedAt,
    );
  });
  await scan('anime_rule', (row) {
    final r = AnimeInstalledRule.fromJson(_decode(row['data']));
    rules[(r.kind.name, r.ruleId)] = AnimePendingRule(
      ruleId: r.ruleId,
      kind: r.kind.name,
      name: r.name,
      version: r.version,
      updatedAt: r.updatedAt,
    );
  });
  for (final rule in installed) {
    rules.putIfAbsent((rule.kind, rule.ruleId), () => rule);
  }
  await scan(_deletions, (row) {
    tombstones.add(AnimeSyncTombstone(
      kind: row['kind'] as String,
      subjectId: row['subject_id'] as String,
      episodeId: row['episode_id'] as String,
      updatedAt: DateTime.fromMicrosecondsSinceEpoch(row['updated_at'] as int, isUtc: true),
    ));
  }, columns: 'r.kind, r.subject_id, r.episode_id, r.updated_at');
  final snapshot = AnimeSyncSnapshot(
    tombstones: tombstones,
    collections: collections,
    localFollows: local,
    progress: progress,
    segments: segments,
    danmaku: danmaku,
    shields: shields.values.toList(),
    pendingRules: rules.values.toList(),
    preferences: [
      for (final name in _portableSettings)
        if (timestamps[name] case final String editedAt)
          AnimeSyncPreference(name: name, value: values[name]!, updatedAt: DateTime.parse(editedAt)),
    ],
  );
  return AnimeSyncState._(revision, snapshot, checkpoint, groups, playback, Set.unmodifiable(skippedFollows));
}

Future<void> _restoreSnapshot(Transaction tx, AnimeSyncState previous, AnimeSyncSnapshot snapshot) async {
  final settings = await _settingData(tx);
  final defaults = const AnimeSettings().toJson();
  final values = AnimeSettings.fromJson({
    ...settings,
    for (final name in _portableSettings) name: defaults[name],
    for (final preference in snapshot.preferences)
      if (_portableSettings.contains(preference.name)) preference.name: preference.value,
  });
  await tx.insert('anime_setting', {
    'id': 1,
    'data': jsonEncode({
      ...values.toJson(),
      'syncTimes': {
        for (final preference in snapshot.preferences)
          if (_portableSettings.contains(preference.name)) preference.name: preference.updatedAt.toIso8601String(),
      },
    }),
  }, conflictAlgorithm: ConflictAlgorithm.replace);
  if (previous.skippedFollows.isEmpty) {
    await tx.delete('anime_follow');
  } else {
    // 仅替换上次参与预览的记录。旧记录数量可能超过 SQLite 的绑定参数上限。
    final ids = [
      for (final item in previous.snapshot.localFollows) item.subjectId,
      for (final item in previous.snapshot.collections) 'bgm:${item.subjectId}',
    ];
    for (var start = 0; start < ids.length; start += 128) {
      final part = ids.skip(start).take(128).toList();
      await tx.delete(
        'anime_follow',
        where: 'subject_id IN (${List.filled(part.length, '?').join(',')})',
        whereArgs: part,
      );
    }
  }
  for (final table in [
    'anime_progress',
    'anime_segment',
    'anime_danmaku_map',
    'anime_shield_rule',
    'anime_sync_pending',
    _deletions,
  ]) {
    await tx.delete(table);
  }

  Future<void> write<T>(List<T> items, void Function(Batch, T) add) async {
    for (var start = 0; start < items.length; start += 128) {
      final batch = tx.batch();
      for (final item in items.skip(start).take(128)) {
        add(batch, item);
      }
      await batch.commit(noResult: true);
    }
  }

  // 在线条目的标题与封面属于本机缓存。只有还没有缓存时才用编号暂代标题。
  void subject(Batch batch, AnimeSubject item) {
    final id = item.subjectId;
    batch.insert('anime_subject', {
      'subject_id': id,
      'title': item.title,
      'rating': 0,
      'updated_at': item.updatedAt.microsecondsSinceEpoch,
      'search': _search([id, item.title]),
      'data': jsonEncode(item),
    }, conflictAlgorithm: id.startsWith('local:') ? ConflictAlgorithm.replace : ConflictAlgorithm.ignore);
  }

  void follow(Batch batch, AnimeFollowRecord f, {bool? syncPrivate}) {
    batch.insert('anime_follow', _followColumns(f, syncPrivate: syncPrivate));
  }

  await write(snapshot.localFollows, (batch, f) {
    final id = f.subjectId;
    if (previous.skippedFollows.contains(id)) return;
    subject(batch, AnimeSubject(subjectId: id, title: f.title, updatedAt: f.updatedAt));
    follow(
      batch,
      AnimeFollowRecord(
        subjectId: id,
        status: AnimeFollowStatus.fromBangumiId(f.status.bangumiId),
        updatedAt: f.updatedAt,
        score: f.rate,
        comment: f.comment,
        tags: f.tags,
        customGroup: previous._groups[id] ?? '',
      ),
    );
  });
  final catalog = <int>{};
  await write(snapshot.collections, (batch, f) {
    final id = 'bgm:${f.subjectId}';
    if (previous.skippedFollows.contains(id)) return;
    catalog.add(f.subjectId);
    follow(
      batch,
      AnimeFollowRecord(
        subjectId: id,
        status: AnimeFollowStatus.fromBangumiId(f.status.bangumiId),
        updatedAt: f.updatedAt,
        score: f.rate,
        comment: f.comment,
        tags: f.tags,
        customGroup: previous._groups[id] ?? '',
      ),
      syncPrivate: f.isPrivate,
    );
  });
  // 旧库的 bgm 占位可能已有真实标题却没有 bangumiId。只补编号，否则下一次导出又退回手填分区。
  final ids = catalog.toList();
  for (var start = 0; start < ids.length; start += 128) {
    final part = [for (final id in ids.skip(start).take(128)) 'bgm:$id'];
    final rows = await tx.query(
      'anime_subject',
      columns: ['subject_id', 'data'],
      where: 'subject_id IN (${List.filled(part.length, '?').join(',')})',
      whereArgs: part,
    );
    final batch = tx.batch();
    for (final row in rows) {
      final key = row['subject_id'] as String;
      final id = int.parse(key.substring(4));
      catalog.remove(id);
      final data = _decode(row['data']);
      if (data['bangumiId'] != null) continue;
      data['bangumiId'] = id;
      batch.update('anime_subject', {'data': jsonEncode(data)}, where: 'subject_id=?', whereArgs: [key]);
    }
    if (batch.length > 0) await batch.commit(noResult: true);
  }
  // 只看过而没追番的条目也要能重新打开详情。
  for (final row in snapshot.progress) {
    if (!row.subjectId.startsWith('bgm:')) continue;
    final id = int.tryParse(row.subjectId.substring(4), radix: 10);
    if (id != null && id > 0 && id <= 0x7fffffff && row.subjectId == 'bgm:$id') catalog.add(id);
  }
  await write(catalog.toList(), (batch, id) {
    subject(
      batch,
      AnimeSubject(
        subjectId: 'bgm:$id',
        title: 'bgm:$id',
        bangumiId: id,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      ),
    );
  });
  await _restoreProgress(tx, previous, snapshot.progress);
  await write(snapshot.segments, (batch, s) {
    batch.insert('anime_segment', {
      'subject_id': s.subjectId,
      'season_id': s.seasonId,
      'cut_key': s.cutKey,
      'data': jsonEncode(s),
    });
  });
  await write(snapshot.danmaku, (batch, d) {
    batch.insert('anime_danmaku_map', {'subject_id': d.subjectId, 'episode_id': d.episodeId, 'data': jsonEncode(d)});
  });
  await write(snapshot.shields, (batch, s) {
    if (s.deleted) {
      batch.insert('anime_sync_pending', {'kind': 'shield', 'id': s.ruleId, 'data': jsonEncode(s)});
    } else {
      batch.insert('anime_shield_rule', {'rule_id': s.ruleId, 'data': jsonEncode(s)});
    }
  });
  await write(snapshot.pendingRules, (batch, r) {
    batch.insert('anime_sync_pending', {'kind': r.kind, 'id': r.ruleId, 'data': jsonEncode(r)});
  });
  await write(snapshot.tombstones, (batch, item) {
    if (item.kind == AnimeSyncTombstone.follow && previous.skippedFollows.contains(item.subjectId)) return;
    batch.insert(_deletions, {
      'kind': item.kind,
      'subject_id': item.subjectId,
      'episode_id': item.episodeId,
      'updated_at': item.updatedAt.microsecondsSinceEpoch,
    });
  });
  await tx.delete(
    'anime_subject',
    where: '''$_localWithoutOtherLinks
    AND NOT EXISTS (SELECT 1 FROM anime_progress WHERE subject_id=anime_subject.subject_id)''',
  );
}

Future<void> _restoreProgress(
  DatabaseExecutor tx,
  AnimeSyncState previous,
  List<AnimeSyncProgress> progress, {
  bool validateOnly = false,
}) async {
  final seen = <(String, int)>{};
  for (var start = 0; start < progress.length; start += 128) {
    final rows = progress.skip(start).take(128).toList();
    final episodes = await _readEpisodeBatch(tx, [for (final row in rows) (row.subjectId, row.episodeId)]);
    // 已删历史仍可能留下下载依赖的分集。反向核对真实编号，避免同一集被绑定到不同播放键。
    final mapped = rows.where((row) => row.bangumiEpisodeId != null).toList();
    if (mapped.isNotEmpty) {
      final conflicts = await tx.rawQuery(
        '''WITH wanted(subject_id, episode_id, real_id) AS (VALUES ${List.filled(mapped.length, '(?,?,?)').join(',')})
           SELECT 1 FROM wanted w JOIN anime_episode e
             ON e.subject_id=w.subject_id AND e.bangumi_episode_id=w.real_id
           WHERE e.episode_id<>w.episode_id LIMIT 1''',
        [for (final row in mapped) ...[row.subjectId, row.episodeId, row.bangumiEpisodeId]],
      );
      if (conflicts.isNotEmpty) throw const FormatException('分集关联冲突');
    }
    for (final row in rows) {
      final key = (row.subjectId, row.episodeId);
      final cached = episodes[key];
      final localSeason = cached?.seasonId ?? previous._playback[key]?.seasonId;
      if (row.seasonId != null && localSeason != null && row.seasonId != localSeason) {
        throw const FormatException('分集季归属冲突');
      }
      final realId = row.bangumiEpisodeId;
      if (realId != null && (!seen.add((row.subjectId, realId)) ||
          cached?.bangumiEpisodeId != null && cached!.bangumiEpisodeId != realId)) {
        throw const FormatException('分集关联冲突');
      }
    }
    if (validateOnly) continue;
    // 旧快照没有季号，按本批番剧查一次明确的单季归属，多季条目不能按排序猜测。
    final missing = {
      for (final row in rows)
        if (row.seasonId == null && !episodes.containsKey((row.subjectId, row.episodeId))) row.subjectId,
    };
    final soleSeasons = <String, String>{
      if (missing.isNotEmpty)
        for (final row in await tx.rawQuery(
          '''SELECT subject_id, MIN(season_id) AS season_id FROM anime_season
             WHERE subject_id IN (${List.filled(missing.length, '?').join(',')})
             GROUP BY subject_id HAVING COUNT(*)=1''',
          missing.toList(),
        )) row['subject_id'] as String: row['season_id'] as String,
    };
    final batch = tx.batch();
    for (final p in rows) {
      final key = (p.subjectId, p.episodeId);
      final prior = previous._playback[key];
      final cached = episodes[key];
      final parts = p.episodeId.split(':');
      final byNumber = parts.length >= 3 && parts.first == 'ep';
      final number = byNumber ? double.tryParse(parts[2]) : null;
      final sequence = number != null && number.isFinite && number >= 0 ? number : 0.0;
      final episode =
          cached ??
          AnimeEpisode(
            subjectId: p.subjectId,
            episodeId: p.episodeId,
            seasonId: p.seasonId ?? prior?.seasonId ?? soleSeasons[p.subjectId] ?? AnimeSeason.legacyId,
            episodeNumber: prior?.episodeNumber ?? sequence,
            title: prior?.episodeTitle ?? '',
            kind: byNumber
                ? AnimeEpisodeKind.values.firstWhere(
                    (kind) => kind.storageName == parts[1],
                    orElse: () => AnimeEpisodeKind.other,
                  )
                : AnimeEpisodeKind.other,
            durationMs: p.durationMs,
          );
      final realId = p.bangumiEpisodeId;
      if (realId != null && episode.bangumiEpisodeId == null || cached == null && p.seasonId != null) {
        batch.insert('anime_episode', {
          'subject_id': p.subjectId,
          'episode_id': p.episodeId,
          'season_id': episode.seasonId,
          'bangumi_episode_id': realId,
          'sort_order': episode.sortOrder,
          'data': jsonEncode({...episode.toJson(), 'bangumiEpisodeId': ?realId}),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      final item = AnimeWatchProgress(
        subjectId: p.subjectId,
        episodeId: p.episodeId,
        seasonId: episode.seasonId,
        sourceId: prior?.sourceId ?? '',
        roadKey: prior?.roadKey ?? '',
        sourceDigest: prior?.sourceDigest,
        sourceRef: prior?.sourceRef,
        nextEpisode: p.playbackCompleted ? prior?.nextEpisode : null,
        episodeNumber: prior?.episodeNumber ?? episode.episodeNumber,
        episodeTitle: prior?.episodeTitle ?? (episode.titleCn.isNotEmpty ? episode.titleCn : episode.title),
        positionMs: p.positionMs,
        durationMs: p.durationMs,
        completed: p.completed,
        playbackCompleted: p.playbackCompleted,
        cutDurationMs: p.cutDurationMs,
        updatedAt: p.updatedAt,
        lastPlayedAt: p.lastPlayedAt,
        syncedAt: p.syncedAt,
      );
      batch.insert('anime_progress', {
        'subject_id': p.subjectId,
        'episode_id': p.episodeId,
        'updated_at': p.updatedAt.microsecondsSinceEpoch,
        'last_played_at': item.lastPlayedAt?.microsecondsSinceEpoch,
        'next_episode_id': item.nextEpisode?.episodeId,
        'completed': p.completed ? 1 : 0,
        'playback_completed': p.playbackCompleted ? 1 : 0,
        'search': _search([p.subjectId, item.episodeTitle, item.episodeNumber.toString()]),
        'data': jsonEncode(item),
      });
    }
    await batch.commit(noResult: true);
  }
}
