part of 'package:superxd/local/anime_workspace.dart';

/// 只在内存保存同步期间需要复核的本机版本，以及恢复时必须保留的设备字段。
final class AnimeSyncState {
  AnimeSyncState._(this._revision, this.snapshot, this.checkpoint, this._groups, this._playback);

  final Object _revision;
  final AnimeSyncSnapshot snapshot;
  final Map<String, Object?>? checkpoint;
  final Map<String, String> _groups;
  final Map<(String, String), AnimeWatchProgress> _playback;
}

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
  final playback = <(String, String), AnimeWatchProgress>{};
  final collections = <AnimeSyncCollection>[];
  final local = <AnimeSyncLocalFollow>[];
  final progress = <AnimeSyncProgress>[];
  final segments = <AnimeSyncSegment>[];
  final danmaku = <AnimeSyncDanmaku>[];
  final shields = <String, AnimeSyncShield>{};
  final rules = <(String, String), AnimePendingRule>{};

  // 通过 rowid 游标分批读，禁止全库结果一次跨平台传递。
  var remaining = 100000;
  Future<void> scan(String table, void Function(_Row) visit, {String join = '', String extra = ''}) async {
    var cursor = 0;
    while (true) {
      final rows = await db.rawQuery(
        '''
        SELECT r.rowid AS cursor, r.data $extra FROM $table r $join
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
      progress.add(
        AnimeSyncProgress(
          subjectId: p.subjectId,
          episodeId: p.episodeId,
          bangumiEpisodeId: episode?.bangumiEpisodeId,
          updatedAt: p.updatedAt,
          // 旧播放器末帧回调可能略过总长。未知片长时保留进度。
          positionMs: p.durationMs > 0 && p.positionMs > p.durationMs ? p.durationMs : p.positionMs,
          durationMs: p.durationMs,
          completed: p.completed,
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
    final updatedAt = DateTime.parse(data['updatedAt'] as String);
    if (row['kind'] == 'shield') {
      final id = data['ruleId'] as String;
      shields[id] = AnimeSyncShield(ruleId: id, updatedAt: updatedAt, deleted: true);
    } else {
      final rule = AnimePendingRule(
        ruleId: data['ruleId'] as String,
        kind: data['kind'] as String,
        name: data['name'] as String,
        version: data['version'] as String,
        updatedAt: updatedAt,
      );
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
  final snapshot = AnimeSyncSnapshot(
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
  return AnimeSyncState._(revision, snapshot, checkpoint, groups, playback);
}

Future<void> _restoreSnapshot(Transaction tx, AnimeSyncState previous, AnimeSyncSnapshot snapshot) async {
  final settings = await _settingData(tx);
  final defaults = const AnimeSettings().toJson();
  final values = AnimeSettings.fromJson({
    ...settings,
    for (final name in _portableSettings) name: defaults[name],
    for (final preference in snapshot.preferences) preference.name: preference.value,
  });
  await tx.insert('anime_setting', {
    'id': 1,
    'data': jsonEncode({
      ...values.toJson(),
      'syncTimes': {
        for (final preference in snapshot.preferences) preference.name: preference.updatedAt.toIso8601String(),
      },
    }),
  }, conflictAlgorithm: ConflictAlgorithm.replace);
  for (final table in [
    'anime_follow',
    'anime_progress',
    'anime_segment',
    'anime_danmaku_map',
    'anime_shield_rule',
    'anime_sync_pending',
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
    batch.insert('anime_follow', {
      'subject_id': f.subjectId,
      'status': f.status.name,
      'updated_at': f.updatedAt.microsecondsSinceEpoch,
      'search': _search([f.subjectId, ...f.tags, f.customGroup, f.comment]),
      // 只供旧快照往返，不能用此标志改写追踪账号的可见性。
      'data': jsonEncode({...f.toJson(), 'syncPrivate': ?syncPrivate}),
    });
  }

  await write(snapshot.localFollows, (batch, f) {
    final id = f.subjectId;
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
  await tx.delete(
    'anime_subject',
    where: '''$_localWithoutOtherLinks
    AND NOT EXISTS (SELECT 1 FROM anime_progress WHERE subject_id=anime_subject.subject_id)''',
  );
}

Future<void> _restoreProgress(Transaction tx, AnimeSyncState previous, List<AnimeSyncProgress> progress) async {
  final seen = <(String, int)>{};
  for (var start = 0; start < progress.length; start += 128) {
    final rows = progress.skip(start).take(128).toList();
    final episodes = await _readEpisodeBatch(tx, [for (final row in rows) (row.subjectId, row.episodeId)]);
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
            seasonId: 's1',
            episodeNumber: prior?.episodeNumber ?? sequence,
            title: prior?.episodeTitle ?? '',
            kind: byNumber
                ? AnimeEpisodeKind.values.firstWhere(
                    (kind) => kind.name == parts[1],
                    orElse: () => AnimeEpisodeKind.other,
                  )
                : AnimeEpisodeKind.other,
            durationMs: p.durationMs,
          );
      if (p.bangumiEpisodeId case final realId?) {
        if (!seen.add((p.subjectId, realId)) ||
            episode.bangumiEpisodeId != null && episode.bangumiEpisodeId != realId) {
          throw const FormatException('分集关联冲突');
        }
        if (episode.bangumiEpisodeId == null) {
          batch.insert('anime_episode', {
            'subject_id': p.subjectId,
            'episode_id': p.episodeId,
            'season_id': episode.seasonId,
            'sort_order': episode.sortOrder,
            'data': jsonEncode({...episode.toJson(), 'bangumiEpisodeId': realId}),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
      final item = AnimeWatchProgress(
        subjectId: p.subjectId,
        episodeId: p.episodeId,
        sourceId: prior?.sourceId ?? '',
        roadKey: prior?.roadKey ?? '',
        episodeNumber: prior?.episodeNumber ?? episode.episodeNumber,
        episodeTitle: prior?.episodeTitle ?? (episode.titleCn.isNotEmpty ? episode.titleCn : episode.title),
        positionMs: p.positionMs,
        durationMs: p.durationMs,
        completed: p.completed,
        cutDurationMs: p.cutDurationMs,
        updatedAt: p.updatedAt,
      );
      batch.insert('anime_progress', {
        'subject_id': p.subjectId,
        'episode_id': p.episodeId,
        'updated_at': p.updatedAt.microsecondsSinceEpoch,
        'completed': p.completed ? 1 : 0,
        'search': _search([p.subjectId, item.episodeTitle, item.episodeNumber.toString()]),
        'data': jsonEncode(item),
      });
    }
    await batch.commit(noResult: true);
  }
}
