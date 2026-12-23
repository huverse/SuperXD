import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';

/// 同一授权代次的分集合并输入。分集元数据已由工作区与 Bangumi 的条目、分集编号核对。
typedef AnimeTrackingEpisodeState = ({AnimeEpisode episode, bool watched, bool dropped});

/// 网关保留原始合并报告与登录代次，所有回调在执行前重新核对授权。
typedef AnimeTrackingPlan = ({
  List<AnimeTrackingChange> changes,
  bool Function() sessionCurrent,
  Future<AnimeSyncCollection?> Function(int subjectId) currentCollection,
  Future<void> Function(int subjectId) pushPlanned,
  Future<AnimeSubject> Function(int subjectId) subject,
  Future<List<AnimeTrackingEpisodeState>> Function(int subjectId) pullEpisodes,
  Future<void> Function(int subjectId, List<int> episodeIds) pushEpisodes,
});

// 本机追番不存可见性。仅比较时沿用远端标志，提交仍用引擎保留私密性的原始报告。
AnimeTrackingChange _visibleChange(AnimeTrackingChange row, String? localTitle) {
  final local = row.local;
  final remote = row.remote;
  var direction = row.direction;
  if (local != null && remote != null && local.isPrivate == null && remote.isPrivate != null &&
      direction != AnimeTrackingDirection.unchanged) {
    final comparable = AnimeSyncCollection.fromJson({...local.toJson(), 'private': remote.isPrivate});
    if (comparable.sameContent(remote)) direction = AnimeTrackingDirection.unchanged;
  }
  return (
    title: localTitle ?? row.title,
    local: local,
    remote: remote,
    merged: row.merged,
    direction: direction,
  );
}

/// 供工作区适配器复用。收藏冲突由引擎仲裁，本机提交前逐项核对，分集另行预览。
mixin AnimeTrackingMerge implements AnimeTrackingPort {
  AnimeWorkspacePort get workspace;
  Future<AnimeTrackingPlan> planTracking(List<AnimeSyncCollection> local, AnimeTrackingStrategy strategy);

  @override
  Future<AnimeTrackingPreview> previewTracking(AnimeTrackingStrategy strategy) async {
    const pageSize = 200;
    final source = <int, AnimeFollowRecord>{};
    for (var offset = 0; ; offset += pageSize) {
      final page = await workspace.listFollows(AnimeFollowQuery(offset: offset, limit: pageSize));
      for (final item in page) {
        final id = item.subject?.bangumiId;
        if (id == null) continue;
        if (source.containsKey(id)) throw StateError('重复的 Bangumi 条目');
        source[id] = item;
      }
      if (page.length < pageSize) break;
    }
    final plan = await planTracking([
      for (final MapEntry(key: id, value: row) in source.entries)
        AnimeSyncCollection(
          subjectId: id,
          status: AnimeSyncStatus.fromBangumiId(row.status.bangumiId),
          updatedAt: row.updatedAt,
          rate: row.score,
          comment: row.comment,
          tags: row.tags,
        ),
    ], strategy);
    final changes = [
      for (final change in plan.changes)
        _visibleChange(change, source[change.merged.subjectId]?.subject?.displayTitle),
    ];
    final byId = {for (final row in changes) row.merged.subjectId: row};
    if (byId.length != plan.changes.length) throw StateError('重复的合并条目');
    Future<AnimeSubject> subject(int id) async {
      final item = source[id]?.subject ?? await plan.subject(id);
      if (item.bangumiId != id) throw StateError('番剧编号已变化');
      return item;
    }

    var used = false;
    return (
      changes: changes,
      apply: (Set<int> selected, void Function(int) progress, bool Function() stopped) async {
        if (used || !selected.every(byId.containsKey)) throw StateError('请重新预览');
        used = true;
        var done = 0;
        for (final id in selected) {
          if (stopped()) return;
          final row = byId[id]!;
          if (row.direction == AnimeTrackingDirection.unchanged) continue;
          if (!plan.sessionCurrent()) throw StateError('追踪授权已变化');
          final item = await subject(id);
          if (row.direction == AnimeTrackingDirection.pull) {
            final remote = await plan.currentCollection(id);
            if (remote == null || row.remote?.updatedAt != remote.updatedAt ||
                row.remote?.sameContent(remote) != true) {
              throw StateError('远端收藏已变化');
            }
          }
          final current = await workspace.loadFollow(item.subjectId);
          if (!plan.sessionCurrent()) throw StateError('追踪授权已变化');
          final expected = source[id];
          if (current?.updatedAt != expected?.updatedAt || current?.subject?.bangumiId != expected?.subject?.bangumiId) {
            throw StateError('本机追番已变化');
          }
          switch (row.direction) {
            case AnimeTrackingDirection.push:
              await plan.pushPlanned(id);
            case AnimeTrackingDirection.pull:
              final merged = row.merged;
              await workspace.saveFollow(AnimeFollowRecord(
                subjectId: item.subjectId,
                subject: item,
                status: AnimeFollowStatus.fromBangumiId(merged.status.bangumiId),
                updatedAt: merged.updatedAt,
                score: merged.rate,
                comment: merged.comment,
                tags: merged.tags,
                customGroup: current?.customGroup ?? '',
              ));
            case AnimeTrackingDirection.unchanged:
              continue;
          }
          progress(++done);
        }
      },
      episodes: (int id) async {
        if (used || !plan.sessionCurrent() || byId[id]?.remote == null) throw StateError('请重新预览');
        return _planEpisodes(await subject(id), plan);
      },
    );
  }

  // [人工决策-2026-12-23 19:05:06] D9 分集进度只按真实 episode.id 同步。
  // 明确抛弃的分集不自动推进。只拉取已看状态，保留本机剪辑、线路和播放位置。
  Future<AnimeTrackingEpisodes> _planEpisodes(AnimeSubject subject, AnimeTrackingPlan plan) async {
    if ((await workspace.loadSettings()).incognito) throw StateError('无痕模式');
    final id = subject.bangumiId!;
    final states = await plan.pullEpisodes(id);
    final cached = await workspace.listEpisodes(subject.subjectId);
    final byId = {for (final item in cached) if (item.bangumiEpisodeId != null) item.bangumiEpisodeId!: item};
    final localKeys = {for (final item in cached) item.episodeId: item.bangumiEpisodeId};
    final rows = <int, AnimeEpisode>{};
    final push = <int>[];
    final pull = <int>[];
    final keys = <String>{};
    final previous = <int, AnimeWatchProgress?>{};
    for (final state in states) {
      final wire = state.episode;
      final realId = wire.bangumiEpisodeId;
      if (realId == null || realId <= 0 || wire.subjectId != subject.subjectId || rows.containsKey(realId)) {
        throw StateError('分集编号不符');
      }
      final episode = byId[realId] ?? wire;
      final localId = localKeys[episode.episodeId];
      if (!keys.add(episode.episodeId) || localId != null && localId != realId) {
        throw StateError('分集关联冲突');
      }
      rows[realId] = episode;
      final value = await workspace.loadProgress(subject.subjectId, episode.episodeId);
      previous[realId] = value;
      if (value?.completed == true) {
        if (!state.watched && !state.dropped) push.add(realId);
      } else if (state.watched) {
        pull.add(realId);
      }
    }

    var used = false;
    return (
      push: List<int>.unmodifiable(push),
      pull: List<int>.unmodifiable(pull),
      apply: () async {
        if (used || !plan.sessionCurrent()) throw StateError('请重新预览分集');
        used = true;
        if ((await workspace.loadSettings()).incognito) throw StateError('无痕模式');
        final fresh = await plan.pullEpisodes(id);
        final remote = {for (final state in fresh) state.episode.bangumiEpisodeId: state};
        for (final key in push.followedBy(pull)) {
          final row = rows[key]!;
          final before = previous[key];
          final current = await workspace.loadProgress(subject.subjectId, row.episodeId);
          final state = remote[key];
          if (before?.updatedAt != current?.updatedAt ||
              state == null || state.episode.subjectId != subject.subjectId ||
              state.watched == (before?.completed == true) || state.dropped) {
            throw StateError('分集进度已变化');
          }
        }
        for (var start = 0; start < push.length; start += 100) {
          if ((await workspace.loadSettings()).incognito) throw StateError('无痕模式');
          if (!plan.sessionCurrent()) throw StateError('追踪授权已变化');
          await plan.pushEpisodes(id, push.skip(start).take(100).toList());
        }
        for (final key in pull) {
          final row = rows[key]!;
          final before = previous[key];
          if (byId[key] == null) {
            if ((await workspace.loadSettings()).incognito) throw StateError('无痕模式');
            if (!plan.sessionCurrent()) throw StateError('追踪授权已变化');
            await workspace.upsertEpisode(row);
          }
          if ((await workspace.loadProgress(subject.subjectId, row.episodeId))?.updatedAt != before?.updatedAt) {
            throw StateError('分集进度已变化');
          }
          if ((await workspace.loadSettings()).incognito) throw StateError('无痕模式');
          if (!plan.sessionCurrent()) throw StateError('追踪授权已变化');
          await workspace.saveProgress(AnimeWatchProgress(
            subjectId: subject.subjectId,
            episodeId: row.episodeId,
            subject: subject,
            sourceId: before?.sourceId ?? '',
            roadKey: before?.roadKey ?? '',
            episodeNumber: before?.episodeNumber ?? row.episodeNumber,
            episodeTitle: before?.episodeTitle ?? (row.titleCn.isEmpty ? row.title : row.titleCn),
            positionMs: before?.positionMs ?? 0,
            durationMs: before?.durationMs ?? row.durationMs,
            cutDurationMs: before?.cutDurationMs ?? 0,
            completed: true,
            updatedAt: DateTime.now().toUtc(),
          ));
        }
      },
    );
  }
}
