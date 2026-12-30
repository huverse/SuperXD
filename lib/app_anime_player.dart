import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/device/anime_cast.dart';
import 'package:superxd/device/anime_external_export.dart';
import 'package:superxd/device/anime_ohos_media.dart';
import 'package:superxd/domain/anime_cast_port.dart';
import 'package:superxd/domain/anime_export.dart';
import 'package:superxd/domain/anime_kazumi_rule.dart' as rule;
import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_rule_origins.dart';
import 'package:superxd/domain/anime_sync_models.dart' show AnimeSyncLocalFollow;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_dandan_client.dart' show AnimeDanDanClient;
import 'package:superxd/gateway/anime/anime_download_queue.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/gateway/anime/anime_media_gateway.dart';
import 'package:superxd/gateway/anime/anime_offline_lease.dart';
import 'package:superxd/gateway/anime/anime_source_router.dart' show AnimeSearchHit, AnimeSearchStatus;
import 'package:superxd/gateway/anime/anime_syncplay_client.dart';
import 'package:superxd/local/anime_offline_store.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_ohos_media_engine.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_page.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_syncplay_sheet.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

/// 播放、续看和离线入口都复用五栏已绑定的句柄。查询期间退出原页面就放弃推入。
Future<void> openAnimePlayer(
  BuildContext context,
  AnimeService service,
  AnimePlayLaunchRequest request, {
  DisplayOrientationPort? displayOrientation,
  CinemaEngine Function(CinemaEngineKind)? createEngine,
  AnimeCastPort? cast,
  Future<void> Function(bool)? setAwake,
  Future<bool> Function(Uint8List)? savePng,
}) async {
  final workspace = service.workspace as AnimeGatewayWorkspace;
  final generation = service.dataGeneration;
  final ports = service.ports;
  final sources = ports.sources! as AnimeSourcesBinding;
  final tracking = ports.tracking! as AnimeAutoTrackingPort;
  final downloads = ports.downloads! as AnimeDownloadBinding;
  final cancelled = service.cancelPlayback;
  final current = workspace.captureGeneration();
  final resume = request.progress != null && request.road == null;
  final checkLocal = resume && request.sourceId.isNotEmpty && request.roadKey.isNotEmpty;
  if (checkLocal) {
    await downloads.downloadsReady();
    if (!context.mounted || !current() || generation != service.dataGeneration || !_visible(context, service)) return;
  }
  final offline = request.offlinePath != null ||
      checkLocal && workspace.offlineStore.hasPublished(downloads._id(request).taskKey);
  if (!offline && !workspace.allows(NetworkService.animeBrowse)) {
    showCampusToast(context, '当前联网设置不允许在线播放');
    return;
  }
  final AnimePlayerArgs args;
  AnimeOfflinePublication Function(String)? verified;
  try {
    if (offline) {
      final download = await downloads.offlineArgs(request, cancelled: () => service.preparationCancelled);
      args = download.args;
      verified = download.publicationFor;
    } else {
      args = await sources.playerArgs(request, cancel: cancelled);
    }
  } on StateError {
    if (!resume || offline) rethrow;
    // 远端已看记录没有本机片源。旧来源已卸载或条目有变化时也由用户重新认领。
    var subject = request.subject;
    final id = subject.bangumiId;
    if (id != null && subject.displayTitle == subject.subjectId && generation == service.dataGeneration) {
      subject = await ports.detail!.fetchSubjectDetail(id);
    }
    if (context.mounted && current() && generation == service.dataGeneration && _visible(context, service)) {
      unawaited(_chooseSource(context, service, subject));
    }
    return;
  } on AnimeGatewayException catch (error) {
    if (error.code == AnimeGatewayError.cancelled) return;
    rethrow;
  }
  if (!context.mounted || !current() || generation != service.dataGeneration || !_visible(context, service)) return;
  final root = workspace.offlineStore.root;
  final publication = verified;
  final client = offline ? null : workspace.danDan;
  final danDan = client == null ? null : AnimeDanDanBinding(client, args.subject, current);
  await AnimePlayerPage(
    args: args,
    workspace: workspace,
    service: service,
    displayOrientation: displayOrientation,
    initialEngine: animePlaybackEngine(workspace.currentSettings.readDefault(AnimeDefault.playbackEngine)),
    createEngine:
        createEngine ??
        (kind) => campusIsOhos
            ? AnimeOhosMediaEngine(DeviceAnimeOhosMedia(offlineRoot: root))
            : createAnimeCinemaEngine(kind),
    cast: cast ?? (campusIsOhos || campusIsAndroid || campusIsIos ? DeviceAnimeCast(offlineRoot: root) : null),
    offlineHls: publication != null && (campusIsOhos || campusIsAndroid || campusIsIos)
        ? (path) async {
            final lease = await AnimeOfflineLease.open(publication(path), path);
            return AnimePlayerMedia(url: lease.url, playlist: true, canCast: lease.canCast, release: lease.close);
          }
        : null,
    castMp4: publication != null && (campusIsOhos || campusIsIos)
        ? (path) async {
            final lease = await AnimeOfflineLease.openMp4(publication(path), path);
            return AnimePlayerMedia(url: lease.url, release: lease.close);
          }
        : null,
    setAwake: setAwake,
    savePng: savePng,
    loadSources: offline ? null : () => sources.alternatives(args),
    retrySource: offline ? null : (id) => sources.alternatives(args, only: id),
    autoNextAllowed: () => current() && (offline || workspace.allows(NetworkService.animeBrowse, userInitiated: false)),
    danmakuAutoAllowed: () => current() && workspace.allows(NetworkService.animeDanmaku, userInitiated: false),
    canSave: current,
    publishAnimeWidget: ports.publishAnimeWidget,
    onCompleted: tracking.autoPush,
    searchDanDan: danDan?.search,
    matchDanDan: danDan?.match,
    openSyncplay: _roomFactory(workspace, service),
    invitation: service.invitation,
  ).push(context, trackRoute: service.trackRoute);
}

/// 只借用本代弹幕源。手选时逐部取集表，自动匹配只认本番明确的正片集号。
final class AnimeDanDanBinding {
  AnimeDanDanBinding(this._client, this._subject, this._current);

  final AnimeDanDanClient _client;
  final AnimeSubject _subject;
  final bool Function() _current;
  static final _extra = RegExp(
    r'^(?:SP(?:ECIAL)?|OVA|OAD|OP|ED|PV|MAD)(?:\d|\W|$)|特别篇|特別篇|番外|特典|总集篇|總集篇',
    caseSensitive: false,
  );

  Future<List<AnimeDanDanShow>> search(String keyword) async {
    if (!_current()) return const [];
    final shows = await _client.searchEpisodes(keyword);
    if (!_current()) return const [];
    return [
      for (final show in shows)
        (
          title: show.animeTitle.isEmpty ? '番剧 ${show.animeId}' : show.animeTitle,
          description: show.typeDescription,
          episodes: () => _episodes(show.animeId),
        ),
    ];
  }

  Future<List<AnimeDanDanChoice>> _episodes(int animeId) async {
    if (!_current()) return const [];
    final show = await _client.fetchAnimeDetail(animeId);
    if (!_current()) return const [];
    return [
      for (final episode in show.episodes)
        (
          title: episode.episodeTitle.isEmpty ? '分集 ${episode.episodeId}' : episode.episodeTitle,
          id: episode.episodeId,
        ),
    ];
  }

  Future<int?> match(AnimeEpisode episode, bool Function() allowed) async {
    final subjectId = _subject.bangumiId;
    final number = episode.episodeNumber;
    bool active() => _current() && allowed();
    if (subjectId == null || subjectId <= 0 || episode.subjectId != _subject.subjectId ||
        episode.kind != AnimeEpisodeKind.main || episode.episodeId.startsWith('src:') ||
        !number.isFinite || number < 1 || number != number.truncate() || !active()) {
      return null;
    }
    final n = number.toInt();
    var show = await _client.resolveByBangumiId(subjectId);
    if (!active()) return null;
    if (!show.episodes.any((e) => e.episodeNumber == n)) {
      // 搜索结果可能只有部分剧集，只有详情的完整无标号列表才可依返回顺序定位。
      show = await _client.fetchAnimeDetail(show.animeId);
      if (!active()) return null;
    }
    if (show.episodes.isEmpty || _extra.hasMatch(show.typeDescription.trim())) return null;
    final numbered = show.episodes.where((e) => e.episodeNumber != null);
    if (numbered.isNotEmpty) {
      final matches = numbered.where((e) => e.episodeNumber == n);
      if (matches.length != 1 || _extra.hasMatch(matches.single.episodeTitle.trim())) return null;
    } else if (show.episodes.any((e) => _extra.hasMatch(e.episodeTitle.trim()))) {
      // 夹有番外的无标号列表按下标选正片会错集，交给用户手选。
      return null;
    }
    final id = show.episodeIdFor(n);
    if (id == null || show.episodes.where((e) => e.episodeId == id).length != 1) return null;
    return id;
  }
}

bool _visible(BuildContext context, AnimeService service) =>
    !service.preparationCancelled &&
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
    TickerMode.valuesOf(context).enabled &&
    ModalRoute.isCurrentOf(context) != false;

// 不占用原续播的互斥窗口，选好新来源仍由同一入口启动播放器。
Future<void> _chooseSource(BuildContext context, AnimeService service, AnimeSubject subject) async {
  try {
    await showAnimeSourceSheet(context, service: service, subject: subject);
  } catch (error, stack) {
    campusLog('[AnimePlayer] action=reselect errorType=${error.runtimeType}\n$stack');
    if (context.mounted) showCampusToast(context, '未能打开选源');
  }
}

SyncPlayIdentity _identity(AnimeRoomIdentity value) =>
    SyncPlayIdentity(subjectId: value.subjectId, episodeId: value.episodeId, cutDurationMs: value.cutDurationMs);

AnimeSyncplayOpen _roomFactory(AnimeGatewayWorkspace workspace, AnimeService service) =>
    ({required endpoint, required username, required room, required identity, password}) async {
      final client = await workspace.openSyncPlay(
        endpoint: endpoint,
        username: username,
        room: room,
        identity: _identity(identity),
        password: password,
      );
      return AnimeSyncplayRoom(
        shareCard: service.shareCard,
        configureFile: client.configureFile,
        events: client.events.map((event) {
          final id = event.identity;
          return AnimeRoomEvent(
            AnimeRoomSignal.values.byName(event.type.name),
            username: event.username,
            identity: id == null
                ? null
                : (subjectId: id.subjectId, episodeId: id.episodeId, cutDurationMs: id.cutDurationMs),
            positionMs: event.positionMs,
            paused: event.paused,
            doSeek: event.doSeek,
            speed: event.speed,
            users: event.users,
          );
        }),
        chats: client.chats.map((event) => (username: event.username, message: event.message)),
        rttMs: () => client.rttMs,
        connect: client.connect,
        close: () => workspace.leaveSyncPlay(client),
        sendChat: client.sendChat,
        setIdentity: (value) => client.setIdentity(_identity(value)),
        updatePlayback: client.updatePlayback,
        takeInvitation: (title, episode) => SyncPlayInvitation(room: room, title: title, episode: episode).take(),
      );
    };

typedef AnimeResolvedMedia = ({
  AnimeMediaCandidate candidate,
  String sourceName,
  Set<String> allowedHosts,
  bool Function(Uri) allowTarget,
  bool Function() valid,
  Uri? danmaku,
  Uri? subtitle,
  bool invalidDanmaku,
  bool invalidSubtitle,
});

const _sourceDenied = AnimeGatewayException(AnimeGatewayError.denied);
const _sourceMissing = AnimeGatewayException(AnimeGatewayError.invalidResponse);

/// 仅随选集表保留本次所有线路，规则停用、覆盖、回滚或工作区清除均撤销授权。
typedef _AnimeSelection = ({String id, String ref, String query, bool Function() valid, List<rule.AnimeRuleRoad> roads});

typedef _SourceMatch = ({AnimeSourceHit hit, _AnimeSelection? selection});
typedef _Probe = ({bool Function() valid, List<AnimeRouteMeasurement> routes, DateTime probedAt});
typedef _SearchGrant = ({bool Function() valid, String query});

AnimeSourceHit _sourceHit(AnimeSearchHit<Object?> hit, [rule.AnimeRuleSearchResult? value]) => AnimeSourceHit(
  sourceId: hit.sourceId,
  status: switch (value) {
    rule.AnimeRuleSearchResult(captchaDetected: true) => AnimeSourceStatus.needVerify,
    rule.AnimeRuleSearchResult(items: []) => AnimeSourceStatus.noMatch,
    _ => AnimeSourceStatus.values.byName(hit.status.name),
  },
  value: value,
  retryAt: hit.retryAt,
);

final class AnimeSourcesBinding implements AnimeSourcePort, AnimeSourceChallengePort {
  AnimeSourcesBinding(this.workspace);
  final AnimeGatewayWorkspace workspace;

  @override
  Future<bool> verifySource(String id, {required Future<void> cancel, void Function()? onBackground}) =>
      workspace.extensionSearch.verifySource(id, workspace.mediaResolver, cancel: cancel, onBackground: onBackground);

  final _selections = Expando<_AnimeSelection>();
  // 选源面板按结果对象绑定检索词和授权，多个番并发搜同一来源也不会串词。
  // 旧调用方只交回来源编号时，仍按该来源最近一次成功查询复核授权。
  final _hitGrants = Expando<_SearchGrant>();
  final _searchGrants = <String, _SearchGrant>{};
  final _probes = AnimeTtlCache<String, _Probe>(
    capacity: 128,
    ttl: const Duration(minutes: 5),
    maxWeight: 2048,
  );

  _Probe? _measurements(String id) {
    final probe = _probes.get(id);
    return probe != null && probe.valid() ? probe : null;
  }

  @override
  Stream<AnimeSourceHit> searchSources(String query, List<String> ids) {
    final search = workspace.extensionSearch;
    final extensions = workspace.extensions;
    _searchGrants.removeWhere((_, grant) => !grant.valid());
    final alias = AnimeSyncLocalFollow.isPortableTitle(query) ? query.trim() : '';
    return workspace.router
        .search<({rule.AnimeRuleSearchResult value, _SearchGrant grant})>(query, {
          for (final id in ids)
            id: (keyword, cancel) async {
              final value = await search.source(id)(keyword, cancel);
              return (value: value, grant: (valid: extensions.validWhileUnchanged(id), query: alias));
            },
        })
        .map((result) {
          final hit = _sourceHit(result, result.value?.value);
          if (hit.status == AnimeSourceStatus.ok) {
            final grant = result.value!.grant;
            if (!grant.valid()) return AnimeSourceHit(sourceId: hit.sourceId, status: AnimeSourceStatus.denied);
            _hitGrants[hit] = _searchGrants[hit.sourceId] = grant;
          }
          return hit;
        });
  }

  @override
  Future<List<AnimeRouteMeasurement>> probeSource(String id, {required Future<void> cancel}) async {
    final search = workspace.extensionSearch;
    final bool kazumi;
    try {
      kazumi = (await workspace.extensions.requireEnabled(id)).isKazumi;
    } on StateError {
      throw _sourceDenied;
    }
    final valid = workspace.extensions.validWhileUnchanged(id);
    final routes = kazumi
        ? [await search.probeKazumi(id, workspace.router, cancel: cancel)]
        : (await search.probeEnabled(id, workspace.router, cancel: cancel)).routes;
    if (!valid()) throw _sourceDenied;
    final measurements = <AnimeRouteMeasurement>[
      for (final result in routes)
        (
          id: result.id,
          health: result.restricted ? AnimeRouteHealth.restricted : AnimeRouteHealth.values.byName(result.health.name),
          rttMs: result.rttMs,
        ),
    ];
    _probes.put(
      id,
      (valid: valid, routes: List.unmodifiable(measurements), probedAt: DateTime.now().toUtc()),
      weight: measurements.length,
    );
    return measurements;
  }

  @override
  Future<rule.AnimeRuleChaptersResult> sourceChapters(
    String id,
    String sourceRef, {
    required Future<void> cancel,
    AnimeSourceHit? hit,
  }) async {
    if (hit != null && (hit.sourceId != id || hit.value?.items.any((e) => e.sourceRef == sourceRef) != true)) {
      throw _sourceDenied;
    }
    final grant = hit == null ? _searchGrants[id] : _hitGrants[hit];
    if (grant == null) throw _sourceDenied;
    try {
      return await _chapters(id, sourceRef, grant.valid, grant.query, cancel);
    } on AnimeGatewayException catch (error) {
      if (error.requiresVerification) throw const AnimeSourceChallenge();
      rethrow;
    }
  }

  Future<rule.AnimeRuleChaptersResult> _chapters(
    String id,
    String sourceRef,
    bool Function() valid,
    String query,
    Future<void> cancel,
  ) async {
    if (!valid()) throw _sourceDenied;
    final result = await workspace.extensionSearch.chapters(id, sourceRef, cancel);
    if (!valid()) throw _sourceDenied;
    final selection = (id: id, ref: sourceRef, query: query, valid: valid, roads: result.roads);
    for (final road in result.roads) {
      _selections[road] = selection;
    }
    return result;
  }

  _AnimeSelection _selection(AnimePlayLaunchRequest request) {
    final road = request.road;
    if (road == null || request.episodeIndex < 0 || request.episodeIndex >= road.episodes.length) throw _sourceMissing;
    final selected = _selections[road];
    final index = request.roadIndex;
    if (selected == null ||
        !selected.valid() ||
        selected.id != request.sourceId ||
        selected.ref != request.sourceRef ||
        index < 0 ||
        index >= selected.roads.length ||
        !identical(selected.roads[index], request.road)) {
      throw _sourceDenied;
    }
    return selected;
  }

  // [人工决策-2026-12-24 17:20:00] 首帧确认后保存公开条目标识。直链、会话与临时参数不落库。
  Future<void> _remember(AnimeSubject subject, _AnimeSelection selection, String roadKey) async {
    try {
      if (!selection.valid() || !workspace.allows(NetworkService.animeBrowse) || workspace.currentSettings.incognito) {
        return;
      }
      await workspace.saveSourceBinding(
        AnimeSourceBinding(
          subjectId: subject.subjectId,
          sourceId: selection.id,
          roadKey: roadKey,
          sourceSubjectId: animeSourceRefDigest(selection.ref),
          sourceRef: selection.ref,
          searchAlias: selection.query == subject.displayTitle ? '' : selection.query,
          updatedAt: DateTime.now().toUtc(),
        ),
      );
    } catch (error, stack) {
      campusLog('[AnimePlayer] action=save_binding errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<_SourceMatch> _find(AnimeSubject subject, String id, AnimeSourceBinding? binding, Future<void> cancel) async {
    final extensions = workspace.extensions;
    final query = binding?.searchAlias ?? '';
    final results = await workspace.extensionSearch.source(id)(query.isEmpty ? subject.displayTitle : query, cancel);
    final valid = extensions.validWhileUnchanged(id);
    _SourceMatch outcome(AnimeSourceStatus status, [_AnimeSelection? selection]) =>
        (hit: AnimeSourceHit(sourceId: id, status: status, value: results), selection: selection);
    if (results.captchaDetected) return outcome(AnimeSourceStatus.needVerify);
    final String ref;
    if (binding != null) {
      // 已确认的条目消失时，即便只剩一部同名作品也必须重新认领。
      final original = results.items
          .where((e) => animeSourceRefDigest(e.sourceRef) == binding.sourceSubjectId)
          .firstOrNull;
      if (original == null) return outcome(AnimeSourceStatus.reselect);
      ref = original.sourceRef;
    } else {
      final titles = {subject.displayTitle, subject.title, ...subject.aliases}
          .map((title) => title.trim().toLowerCase()).where((title) => title.isNotEmpty).toSet();
      final exact = {
        for (final item in results.items)
          if (titles.contains(item.name.trim().toLowerCase())) item.sourceRef,
      };
      if (exact.isEmpty) return outcome(AnimeSourceStatus.noMatch);
      if (exact.length > 1) return outcome(AnimeSourceStatus.reselect);
      ref = exact.single;
    }
    final result = await _chapters(id, ref, valid, query, cancel);
    return result.roads.isEmpty
        ? outcome(AnimeSourceStatus.noMatch)
        : outcome(AnimeSourceStatus.ok, _selections[result.roads.first]);
  }

  Future<_AnimeSelection> _recoverSelection(
    AnimeSubject subject,
    String id,
    AnimeSourceBinding binding,
    Future<void>? cancel,
  ) async {
    final search = StreamIterator(
      workspace.router.search<_SourceMatch>(subject.displayTitle, {
        id: (_, stop) async {
          final ref = binding.sourceRef;
          // 优先直接取回原集表，旧记录或条目已失效时才按原检索词与摘要回查。
          if (ref != null) {
            try {
              await workspace.extensions.requireEnabled(id);
            } on StateError {
              throw _sourceDenied;
            }
            final valid = workspace.extensions.validWhileUnchanged(id);
            try {
              final chapters = await _chapters(id, ref, valid, binding.searchAlias, stop);
              if (chapters.roads.isNotEmpty) {
                return (
                  hit: AnimeSourceHit(sourceId: id, status: AnimeSourceStatus.ok),
                  selection: _selections[chapters.roads.first],
                );
              }
            } on AnimeGatewayException catch (error) {
              // 重开工作区后，站点跳转授权需要先重新搜索获取。
              final recheck =
                  error.code == AnimeGatewayError.invalidResponse ||
                  error.code == AnimeGatewayError.denied ||
                  error.statusCode == 404 ||
                  error.statusCode == 410;
              if (!recheck || !valid() || error.requiresVerification) rethrow;
            }
          }
          return _find(subject, id, binding, stop);
        },
      }),
    );
    try {
      if (!await Future.any([search.moveNext(), if (cancel != null) cancel.then((_) => false)])) {
        throw const AnimeGatewayException(AnimeGatewayError.cancelled);
      }
      final hit = search.current;
      switch (hit.status) {
        case AnimeSearchStatus.cancelled:
          throw const AnimeGatewayException(AnimeGatewayError.cancelled);
        case AnimeSearchStatus.rateLimited || AnimeSearchStatus.coolingDown:
          throw AnimeGatewayException(AnimeGatewayError.rateLimited, retryAfter: hit.retryAt?.difference(DateTime.now()));
        case AnimeSearchStatus.timeout:
          throw const AnimeGatewayException(AnimeGatewayError.timeout);
        case AnimeSearchStatus.failed:
          throw const AnimeGatewayException(AnimeGatewayError.network);
        case AnimeSearchStatus.ok || AnimeSearchStatus.denied || AnimeSearchStatus.needVerify:
          return hit.value?.selection ?? (throw StateError('原片源不可用，请重新选择片源'));
      }
    } finally {
      await search.cancel();
    }
  }

  Future<AnimePlayerArgs> playerArgs(AnimePlayLaunchRequest request, {Future<void>? cancel}) async {
    if (!workspace.allows(NetworkService.animeBrowse)) throw _sourceDenied;
    final subject = request.subject;
    final id = request.sourceId;
    final progress = request.progress;
    final _AnimeSelection selection;
    if (request.road != null) {
      selection = _selection(request);
    } else {
      if (id.isEmpty) throw StateError('请在此设备选择片源');
      if (progress != null &&
          (progress.subjectId != subject.subjectId || progress.sourceId != id ||
              progress.roadKey != request.roadKey || progress.episodeId != request.episodeId)) {
        throw StateError('原条目已变更，请重新选集');
      }
      final key = (subject.subjectId, id);
      final latest = (await workspace.loadDownloadBindings({key}))[key];
      final digest = progress?.sourceDigest;
      final original = latest != null && (digest == null || latest.sourceSubjectId == digest) ? latest : null;
      final ref = progress?.sourceRef;
      // [人工决策-2026-12-24 17:20:00] 逐集保留历史条目，同番同源换过版本也能按旧进度恢复。
      var binding = original;
      if (ref != null && digest != null && progress != null) {
        binding = AnimeSourceBinding(
          subjectId: subject.subjectId,
          sourceId: id,
          sourceSubjectId: digest,
          sourceRef: ref,
          searchAlias: original?.searchAlias ?? '',
          updatedAt: progress.updatedAt,
        );
      }
      if (binding == null) throw StateError('请重新确认原片源条目');
      selection = await _recoverSelection(subject, id, binding, cancel);
    }
    final episodes = await workspace.listEpisodes(subject.subjectId);
    final season = request.seasonId ?? (await workspace.listSeasons(subject.subjectId)).singleOrNull?.seasonId;
    final sources = await _sources(subject, selection, {for (final e in episodes) e.episodeId: e}, seasonId: season);
    final current = sources.where((source) => source.roadKey == request.roadKey).firstOrNull;
    final episode = current?.episodes.where((e) => e.episodeId == request.episodeId).firstOrNull;
    if (current == null || episode == null ||
        progress?.seasonId != null && progress!.seasonId != episode.seasonId ||
        request.road == null && progress?.sourceDigest != null && progress!.sourceDigest != current.sourceDigest) {
      throw StateError('原分集已变更，请重新选集');
    }
    final resume = workspace.currentSettings.incognito ? null : progress;
    return AnimePlayerArgs.online(
      subject: subject,
      episode: episode,
      sources: sources,
      current: current,
      start: resume == null ? null : Duration(milliseconds: request.resumeMs),
      resumeProgress: resume,
    );
  }

  // 打开换源面板才触发搜索。每个来源从匹配到取集共用一个路由名额和取消信号。
  Stream<AnimePlayerSourceBatch> alternatives(AnimePlayerArgs args, {String? only}) async* {
    if (!workspace.allows(NetworkService.animeBrowse)) throw _sourceDenied;
    final subject = args.subject;
    final installed = only == null
        ? await workspace.extensions.installed()
        : [await workspace.extensions.requireEnabled(only)];
    final names = {for (final e in installed) if (e.enabled && e.id != args.current!.sourceId) e.id: e.name};
    final bindings = {
      for (final value in await workspace.listSourceBindings(subject.subjectId)) value.sourceId: value,
    };
    final episodes = {for (final e in await workspace.listEpisodes(subject.subjectId)) e.episodeId: e};
    final router = workspace.router;
    final rtt = <String, int>{};
    final unavailable = <String>{};
    for (final id in names.keys) {
      final routes = _measurements(id)?.routes ?? const <AnimeRouteMeasurement>[];
      if (routes.isEmpty) continue;
      for (final route in routes) {
        final ms = route.rttMs;
        if (route.health == AnimeRouteHealth.ok && ms != null && (rtt[id] == null || ms < rtt[id]!)) rtt[id] = ms;
      }
      if (!rtt.containsKey(id)) unavailable.add(id);
    }
    final ids = router.rankSources(
      {for (final id in names.keys) id: bindings.containsKey(id) ? 1 : .9},
      rttMs: rtt,
      unavailable: unavailable,
    );
    final order = {for (final (index, id) in ids.indexed) id: index};
    yield* router
        .search<AnimePlayerSourceBatch>(subject.displayTitle, {
          for (final id in ids)
            id: (_, cancel) async {
              final match = await _find(subject, id, bindings[id], cancel);
              final selection = match.selection;
              return (
                name: names[id]!,
                hit: match.hit,
                sources: selection == null
                    ? const <AnimePlayerSource>[]
                    : await _sources(subject, selection, episodes, seasonId: args.episode.seasonId, rank: order[id]!),
              );
            },
        })
        .map((hit) => hit.value ?? (name: names[hit.sourceId]!, hit: _sourceHit(hit), sources: const <AnimePlayerSource>[]));
  }

  Future<List<AnimePlayerSource>> _sources(
    AnimeSubject subject,
    _AnimeSelection selection,
    Map<String, AnimeEpisode> known, {
    String? seasonId,
    int? rank,
  }) async {
    final installed = await workspace.extensions.requireEnabled(selection.id);
    if (!selection.valid()) throw _sourceDenied;
    final name = installed.name;
    final router = workspace.router;
    final probe = _measurements(selection.id);
    final digest = animeSourceRefDigest(selection.ref);
    final sourceRef = animeResumableSourceRef(selection.ref, digest);
    bool authorized() => selection.valid() && workspace.allows(NetworkService.animeBrowse);
    final sites = installed.package?.manifest.routes;
    final multiSite = (sites?.length ?? 0) > 1;
    final options = <AnimePlayerSource>[];
    for (final (index, road) in selection.roads.indexed) {
      if (road.episodes.isEmpty) continue;
      final requests = <String, AnimePlayLaunchRequest>{};
      final episodes = <AnimeEpisode>[];
      for (var i = 0; i < road.episodes.length; i++) {
        final request = AnimePlayLaunchRequest(
          subject: subject,
          seasonId: seasonId,
          knownEpisodes: known,
          sourceId: selection.id,
          sourceRef: selection.ref,
          road: road,
          roadIndex: index,
          episodeIndex: i,
        );
        requests[request.episodeId] = request;
        episodes.add(request.episode);
      }
      // 即使还没有测速，也把唯一的清单站点带给播放器。重名和编号与别站同名均视为歧义。
      final probeRouteId = multiSite
          ? sites!.where((site) => site.id == road.name || site.name == road.name).singleOrNull?.id
          : sites?.singleOrNull?.id;
      final measured = probe == null ? null : animePlayerMeasurement(
        probe.routes,
        roadName: road.name,
        probeRouteId: probeRouteId,
        multiSite: multiSite,
      );
      options.add(
        AnimePlayerSource(
          sourceId: selection.id,
          name: name,
          roadKey: 'road:$index',
          roadName: road.name,
          episodes: List.unmodifiable(episodes),
          sourceDigest: digest,
          sourceRef: sourceRef,
          ruleName: installed.rule?.name ?? installed.package?.manifest.name ?? name,
          rank: rank,
          score: router.playbackScore(selection.id),
          probeRouteId: probeRouteId,
          multiSite: multiSite,
          probedAt: measured == null ? null : probe?.probedAt,
          rttMs: measured?.health == AnimeRouteHealth.ok ? measured?.rttMs : null,
          health: measured?.health,
          isAuthorized: authorized,
          onPlayback: (success, elapsed) {
            if (authorized()) {
              router.recordPlayback(selection.id, success: success, firstFrameMs: success ? elapsed : null);
            }
          },
          onFirstFrame: () => _remember(subject, selection, 'road:$index'),
          // [人工决策-2026-12-24 17:20:00] 脚本、网页和直链共用逐集授权与解析。
          canAutoNext: true,
          canAutoPlay: (episode) => requests.containsKey(episode.episodeId),
          resolveAuto: (episode, cancel) => _play(requests[episode.episodeId]!, cancel, autoNext: true),
          resolve: (episode, cancel) => _play(requests[episode.episodeId]!, cancel),
        ),
      );
    }
    return options;
  }

  Future<AnimePlayerMedia> _play(AnimePlayLaunchRequest request, Future<void> cancel, {bool autoNext = false}) async {
    final selection = _selection(request);
    final media = workspace.media;
    final input = await _media(request, selection, cancel, autoNext: autoNext);
    bool authorized() => selection.valid() && workspace.allows(NetworkService.animeBrowse, userInitiated: !autoNext);
    AnimePlayerSidecar? sidecar(AnimeMediaLease lease, Uri? target, AnimeSidecarKind kind) {
      if (target == null) return null;
      final service = kind == AnimeSidecarKind.danmaku ? NetworkService.animeDanmaku : NetworkService.animeBrowse;
      return (stop, {required automatic}) async {
        bool allowed() => authorized() && workspace.allows(service, userInitiated: !automatic) &&
            (!automatic || WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);
        if (automatic && !allowed()) return null;
        return media.readSidecar(lease, target, kind, authorized: allowed, cancel: stop);
      };
    }

    final player = AnimePlayerGateway<AnimeMediaLease>(
      registerHls:
          (url, {required allowedHosts, required generation, required headers, required cancel, required body}) =>
              media.registerHls(
                url,
                sourceId: selection.id,
                filterAds: workspace.currentSettings.filterHlsAds,
                allowedHosts: allowedHosts,
                generation: generation,
                headers: headers,
                cancel: cancel,
                body: body,
                allowTarget: input.allowTarget,
                isAuthorized: authorized,
              ),
      registerStream: (url, {required allowedHosts, required generation, required headers, required cancel}) =>
          media.registerStream(
            url,
            sourceId: selection.id,
            filterAds: workspace.currentSettings.filterHlsAds,
            allowedHosts: allowedHosts,
            generation: generation,
            headers: headers,
            cancel: cancel,
            allowTarget: input.allowTarget,
            isAuthorized: authorized,
          ),
      url: (lease) => lease.url,
      lastRequest: (lease) => lease.lastRequest,
      detectedPlaylist: (lease) => lease.detectedPlaylist,
      isAuthorized: authorized,
      release: (lease) => media.releaseLease(lease.leaseId),
      subtitle: (lease) => sidecar(lease, input.subtitle, AnimeSidecarKind.subtitle),
      danmaku: (lease) => sidecar(lease, input.danmaku, AnimeSidecarKind.danmaku),
    );
    return player.direct((_) => input.candidate, input.allowedHosts)(request.episode, cancel);
  }

  Future<AnimeResolvedMedia> downloadMedia(AnimePlayLaunchRequest request, {Future<void>? cancel}) async =>
      _media(request, _selection(request), cancel ?? Completer<void>().future, download: true);

  Future<AnimeResolvedMedia> _media(
    AnimePlayLaunchRequest request,
    _AnimeSelection selection,
    Future<void> cancel, {
    bool download = false,
    bool autoNext = false,
  }) async {
    final purpose = download ? NetworkService.animeDownload : NetworkService.animeBrowse;
    if (!workspace.allows(purpose, userInitiated: !autoNext)) throw _sourceDenied;
    final id = selection.id;
    final installed = await workspace.extensions.requireEnabled(id);
    if (!selection.valid()) throw _sourceDenied;
    final manifest = installed.package?.manifest;
    final config = installed.rule;
    final entry = request.road!.episodes[request.episodeIndex];
    var address = entry.url;
    Map<String, Object?> result = const {};
    if (installed.package?.script != null && manifest!.capabilities.contains('resolve')) {
      final output = await workspace.extensionSearch.resolve(id, {
        'sourceRef': selection.ref,
        'url': address,
        'roadIndex': request.roadIndex,
        'episodeIndex': request.episodeIndex,
      }, cancel);
      if (output is! Map<String, Object?> || output['url'] is! String) throw _sourceMissing;
      result = output;
      address = output['url'] as String;
    }
    // [人工决策-2026-12-24 17:20:00] 解析出的媒体可以在动态公网 CDN。字幕、弹幕仍按原扩展授权。
    final url = animePublicMediaUri(address);
    if (url == null || !selection.valid()) throw _sourceDenied;
    final origins = config == null ? const <String>{} : animeRuleOrigins(config);
    final hosts = <String>{
      if (manifest == null)
        for (final origin in origins) Uri.parse(origin).host
      else ...[
        url.host,
        for (final entry in manifest.network)
          if (entry.methods.contains('GET')) entry.origin.host,
      ],
    };
    final headers = <String, String>{
      if (config != null) ...animeBrowserHeaders(config, url),
      if (result['headers'] case final Map<String, Object?> fields)
        for (final field in fields.entries)
          if (field.value is String &&
              const {'referer', 'user-agent', 'origin', 'cookie'}.contains(field.key.toLowerCase()))
            field.key.toLowerCase(): field.value as String,
      ...workspace.extensionSearch.cookieJar.headersFor(id, url),
    };
    final agent = headers['user-agent'] ?? animeBrowserUserAgent;
    final ref = headers['referer'];
    final referer = ref == null ? null : animePublicMediaUri(ref) ?? (throw _sourceDenied);
    final origin = headers['origin'];
    final valid = selection.valid;
    bool allowed(Uri target) => valid() && (manifest?.allows(target, 'GET') ?? origins.contains(target.origin));

    final type = switch (result['format']) {
      'mp4' => AnimeMediaFormat.mp4,
      'hls' || 'm3u8' => AnimeMediaFormat.hls,
      'other' || 'stream' => AnimeMediaFormat.other,
      null => _mediaFormat(address),
      _ => throw _sourceMissing,
    };
    final AnimeMediaCandidate candidate;
    if (type == null && config?.useWebview == true) {
      // 只核对签名扩展的首个导航。页面内第三方播放器和重定向交给隔离浏览器复查公网地址。
      if (manifest != null && (!manifest.capabilities.contains('resolve') || !allowed(url))) throw _sourceDenied;
      candidate = await _observe(
        AnimeMediaResolveRequest(
          sourceId: workspace.extensions.mediaPartition(id),
          episodePageUrl: url,
          allowedHosts: {url.host},
          userAgent: agent,
          referer: referer,
          cookie: headers['cookie'],
          useLegacyIframeParser: config!.useLegacyParser,
        ),
        id,
        cancel,
        download: download,
      );
    } else {
      candidate = AnimeMediaCandidate(
        url: url,
        format: type ?? AnimeMediaFormat.other,
        httpMethod: 'GET',
        discoveredBy: 'direct',
        userAgent: agent,
        referer: referer,
        origin: origin == null ? null : animePublicMediaUri(origin) ?? (throw _sourceDenied),
        cookie: headers['cookie'],
      );
    }
    Uri? sidecar(String key) {
      final raw = result[key];
      if (raw == null) return null;
      final target = raw is String ? animePublicUri(raw) : null;
      // 未获授权的附属资源单独丢弃，不扩权，也不影响已经校验过的正片。
      if (target == null || !allowed(target)) return null;
      hosts.add(target.host);
      return target;
    }

    if (!workspace.allows(purpose, userInitiated: !autoNext) || !valid()) throw _sourceDenied;
    final includeComments = manifest?.capabilities.contains('danmaku') == true &&
        workspace.allows(NetworkService.animeDanmaku);
    final comments = includeComments ? sidecar('danmaku') : null;
    final subtitle = sidecar('subtitle');
    return (
      candidate: candidate,
      sourceName: installed.name,
      allowedHosts: hosts,
      allowTarget: allowed,
      valid: valid,
      danmaku: comments,
      subtitle: subtitle,
      invalidDanmaku: includeComments && result['danmaku'] != null && comments == null,
      invalidSubtitle: result['subtitle'] != null && subtitle == null,
    );
  }

  Future<AnimeMediaCandidate> _observe(
    AnimeMediaResolveRequest input,
    String id,
    Future<void> cancel, {
    required bool download,
  }) async {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (!workspace.allows(NetworkService.animeWebResolve) ||
        !input.isValid ||
        lifecycle != AppLifecycleState.resumed && lifecycle != AppLifecycleState.inactive) {
      throw _sourceDenied;
    }
    final bridge = workspace.mediaResolver;
    Future<void> stop() async {
      try {
        await bridge.cancel(input.sessionId);
      } catch (error, stack) {
        campusLog('[AnimePlayer] action=cancel_observer errorType=${error.runtimeType}\n$stack');
      }
    }

    final background = AppLifecycleListener(onHide: () => unawaited(stop()), onPause: () => unawaited(stop()));
    final changes = workspace.extensions.changes.where((item) => item == id).listen((_) => unawaited(stop()));
    final external = cancel.asStream().listen((_) => unawaited(stop()));
    try {
      final outcome = await bridge
          .resolve(input)
          .timeout(
            input.timeout,
            onTimeout: () async {
              await stop();
              throw const AnimeGatewayException(AnimeGatewayError.timeout);
            },
          );
      if (outcome.status == AnimeMediaResolveStatus.timedOut) {
        throw const AnimeGatewayException(AnimeGatewayError.timeout);
      }
      if (outcome.status != AnimeMediaResolveStatus.found) throw _sourceMissing;
      for (final item in outcome.candidates) {
        if (animePublicHttp(item.url) && (!download || item.format != AnimeMediaFormat.unknown)) {
          return item;
        }
      }
      throw _sourceMissing;
    } finally {
      background.dispose();
      await changes.cancel();
      await external.cancel();
    }
  }
}

AnimeMediaFormat? _mediaFormat(String address) {
  final path = Uri.tryParse(address)?.path.toLowerCase();
  if (path == null) return null;
  if (path.endsWith('.mp4')) return AnimeMediaFormat.mp4;
  if (path.endsWith('.m3u8')) return AnimeMediaFormat.hls;
  return null;
}

final class AnimeDownloadBinding implements AnimeDownloadsPort, AnimeExportPort, AnimeOfflineIndexPort {
  AnimeDownloadBinding(this.workspace, this.sources);

  final AnimeGatewayWorkspace workspace;
  final AnimeSourcesBinding sources;

  // 下载页校验完会立即请求播放。仅保留最后一份交接，避免对同一视频连续做两遍完整哈希。
  ({AnimeOfflineId id, AnimeOfflinePublication publication})? _verified;

  @override
  Future<void> downloadsReady({bool retry = false}) async {
    final current = workspace.captureGeneration();
    await workspace.downloads.start(retry: retry);
    if (!current()) throw StateError('下载工作区已变更');
  }

  @override
  Stream<void> get downloadChanges => workspace.downloads.changes;
  @override
  int get downloadUsedBytes => workspace.offlineStore.usedBytes;
  @override
  List<AnimeDownloadItem> get downloadTasks => [for (final task in workspace.downloads.tasks) _item(task)];

  @override
  AnimeOfflineIndex get offlineIndex {
    final store = workspace.offlineStore;
    return (
      hasSubject: (id) => store.publishedFor(id).isNotEmpty,
      hasEpisode: (row) {
        if (row.sourceId.isEmpty || row.roadKey.isEmpty) return false;
        final id = AnimeOfflineId(
          subjectId: row.subjectId,
          episodeId: row.episodeId,
          sourceId: row.sourceId,
          roadKey: row.roadKey,
          sourceDigest: row.sourceDigest,
        );
        return store.hasPublished((id.sourceDigest == null ? store.resumeLegacy(id) : id).taskKey);
      },
    );
  }

  AnimeDownloadItem _item(AnimeDownloadTask task) {
    final id = task.id;
    final episode = task.metadata?.episode;
    final title = episode?.titleCn.trim().isNotEmpty == true ? episode!.titleCn : episode?.title;
    final source = id.sourceId.startsWith('kazumi:') ? 'Kazumi' : id.sourceId;
    final index = id.roadKey.startsWith('road:') ? int.tryParse(id.roadKey.substring(5)) : null;
    return AnimeDownloadItem(
      taskKey: task.taskKey,
      subject:
          task.metadata?.subject ??
          AnimeSubject(
            subjectId: id.subjectId,
            title: id.subjectId,
            updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
          ),
      episode: episode,
      episodeId: id.episodeId,
      episodeTitle: title == null || title.trim().isEmpty ? id.episodeId : title,
      sourceId: id.sourceId,
      sourceDigest: id.sourceDigest,
      sourceName: task.sourceName.isNotEmpty ? task.sourceName : source,
      roadKey: id.roadKey,
      roadName: task.roadName.isNotEmpty
          ? task.roadName
          : index == null
          ? id.roadKey
          : '线路 ${index + 1}',
      state: AnimeDownloadState.values.byName(task.status.name),
      failure: task.error == null ? null : AnimeDownloadFailure.values.byName(task.error!.name),
      receivedBytes: task.receivedBytes,
      totalBytes: task.totalBytes,
      completedSegments: task.completedSegments,
      totalSegments: task.totalSegments,
      needsSource: task.needsSource,
      sidecarStatus: task.sidecarStatus,
    );
  }

  AnimeOfflineId _id(AnimePlayLaunchRequest request) {
    final id = AnimeOfflineId(
      subjectId: request.subject.subjectId,
      episodeId: request.episodeId,
      sourceId: request.sourceId,
      roadKey: request.roadKey,
      sourceRef: request.sourceRef,
      searchAlias: request.road == null || workspace.currentSettings.incognito ? '' : sources._selection(request).query,
      sourceDigest: switch (request.sourceRef) {
        final ref? => animeSourceRefDigest(ref),
        null when request.offlinePath != null => _verified?.id.sourceDigest,
        null => request.progress?.sourceDigest,
      },
    );
    if (id.sourceDigest == null && request.offlinePath == null && request.progress != null) {
      return workspace.offlineStore.resumeLegacy(id);
    }
    return id;
  }

  @override
  Future<bool> enqueueEpisode(AnimePlayLaunchRequest request, {Future<bool?> Function()? confirmLegacy}) =>
      _enqueue(request, confirmLegacy: confirmLegacy);

  Future<bool> _enqueue(
    AnimePlayLaunchRequest request, {
    Future<bool?> Function()? confirmLegacy,
    AnimeOfflineId? expectedId,
    AnimeSidecarKind? sidecar,
    Future<void>? cancel,
    bool Function()? current,
  }) async {
    await downloadsReady();
    final queue = workspace.downloads;
    if (request.sourceRef?.trim().isNotEmpty != true) return false;
    final id = _id(request);
    final key = id.taskKey;
    bool valid() => current?.call() != false && (expectedId == null || identical(queue.task(key)?.id, expectedId));
    if (!valid()) return false;
    if (confirmLegacy != null && queue.task(key) == null) {
      final previous = queue.task(id.legacy.taskKey);
      if (previous != null) {
        final selection = sources._selection(request);
        final claim = await confirmLegacy();
        if (claim == null || !identical(queue, workspace.downloads) || !selection.valid()) return false;
        if (claim) {
          await queue.claimLegacy(previous.id, id);
          if (previous.status == AnimeDownloadStatus.completed) return true;
        }
      }
    }
    final old = queue.task(key);
    if (old != null && old.status == AnimeDownloadStatus.completed) {
      if (await workspace.offlineStore.readable(key) == null) return false;
      final verified = queue.task(key);
      if (verified == null || !identical(old.id, verified.id)) return false;
      if (!verified.sidecarStatus.containsValue(AnimeSidecarStatus.failed)) return true;
    }
    if (old?.status == AnimeDownloadStatus.queued || old?.status == AnimeDownloadStatus.running) return true;
    if (!valid() || !workspace.allows(NetworkService.animeDownload)) return false;
    final media = await sources.downloadMedia(request, cancel: cancel);
    final candidate = media.candidate;
    // [人工决策-2026-12-24 17:20:00] 下载也能复用观察到的 POST 清单，不重放原始请求。
    final postHls =
        candidate.httpMethod == 'POST' && candidate.format == AnimeMediaFormat.hls && candidate.manifestBody != null;
    if (candidate.httpMethod != 'GET' && !postHls || !identical(queue, workspace.downloads)) return false;
    final kind = switch (candidate.format) {
      AnimeMediaFormat.hls => AnimeDownloadKind.hls,
      AnimeMediaFormat.mp4 => AnimeDownloadKind.mp4,
      AnimeMediaFormat.other => AnimeDownloadKind.auto,
      _ => null,
    };
    if (kind == null) return false;
    final settings = workspace.currentSettings;
    final comments = settings.danmakuEnabled && workspace.allows(NetworkService.animeDanmaku);
    final mapped = comments && workspace.danDanConfigured && settings.readDefault(AnimeDefault.danDan)
        ? (await workspace.loadDanmakuMap(id.subjectId, id.episodeId))?.danDanEpisodeId
        : null;
    if (!valid() || !identical(queue, workspace.downloads) || !workspace.allows(NetworkService.animeDownload)) return false;
    final download = AnimeDownloadRequest(
      id: id,
      metadata: (subject: request.subject, episode: old?.metadata?.episode ?? request.episode),
      sourceName: media.sourceName,
      roadName: request.road?.name ?? '',
      url: candidate.url,
      kind: kind,
      allowedHosts: media.allowedHosts,
      allowTarget: media.allowTarget,
      authorized: media.valid,
      manifestBody: postHls ? candidate.manifestBody : null,
      refreshOnResume: candidate.discoveredBy != 'direct',
      filterAds: settings.filterHlsAds,
      headers: candidate.headers,
      danmaku: comments && mapped == null ? media.danmaku : null,
      invalidDanmaku: comments && mapped == null && media.invalidDanmaku,
      invalidSubtitle: media.invalidSubtitle,
      danDanEpisodeId: mapped,
      chConvert: settings.readDefault(AnimeDefault.chConvert),
      subtitle: media.subtitle,
      subtitleFormat: switch (p.extension(media.subtitle?.path ?? '').toLowerCase()) {
        '.vtt' => 'vtt',
        '.ass' || '.ssa' => 'ass',
        _ => 'srt',
      },
    );
    switch (queue.task(key)?.status) {
      case AnimeDownloadStatus.paused:
        await queue.resume(key, request: download, expectedId: old?.id);
      case AnimeDownloadStatus.failed:
        await queue.retry(key, request: download, expectedId: old?.id);
      case AnimeDownloadStatus.completed:
        await queue.retrySidecars(key, request: download, kind: sidecar, expectedId: old?.id);
      case null:
        await queue.enqueue(download);
      default:
        break;
    }
    return switch (queue.task(key)?.status) {
      AnimeDownloadStatus.queued || AnimeDownloadStatus.running || AnimeDownloadStatus.completed => true,
      _ => false,
    };
  }

  @override
  Future<void> pauseDownload(String taskKey) => workspace.downloads.pause(taskKey);
  @override
  Future<void> pauseAll() => workspace.downloads.pauseAll();
  @override
  Future<void> resumeAll({Future<void>? cancel}) async {
    await _recover(cancel: cancel);
  }

  @override
  Future<bool> recoverDownload(String taskKey, {required Future<void> cancel, AnimeSidecarKind? sidecar}) =>
      _recover(taskKey: taskKey, cancel: cancel, sidecar: sidecar);

  // 工作区重开后只在用户点继续时取新授权。同番同来源同版本共用一次搜源和集表，
  // 每次仅保留一个版本的临时地址。没有摘要或不再匹配时留给用户手动确认。
  Future<bool> _recover({String? taskKey, Future<void>? cancel, AnimeSidecarKind? sidecar}) async {
    final generation = workspace.captureGeneration();
    var stopped = false;
    if (cancel != null) unawaited(cancel.then<void>((_) => stopped = true));
    bool current() => !stopped && generation() && workspace.allows(NetworkService.animeDownload);
    await downloadsReady();
    if (!current()) return false;
    final queue = workspace.downloads;
    if (taskKey == null) await queue.resumeAll(current: current);
    if (!current() || !workspace.allows(NetworkService.animeBrowse)) return false;
    final groups = <(String, String, String), List<AnimeDownloadTask>>{};
    for (final task in queue.tasks) {
      final id = task.id;
      final digest = id.sourceDigest;
      if (!task.needsSource || digest == null || task.metadata?.subject == null && id.sourceRef == null) continue;
      if (taskKey == null ? task.status != AnimeDownloadStatus.paused : task.taskKey != taskKey) continue;
      if (sidecar == null && task.status == AnimeDownloadStatus.completed ||
          sidecar != null && task.sidecarStatus[sidecar] != AnimeSidecarStatus.failed) {
        continue;
      }
      (groups[(id.subjectId, id.sourceId, digest)] ??= []).add(task);
    }
    if (groups.isEmpty) return false;
    final aliases = await workspace.loadDownloadBindings({for (final key in groups.keys) (key.$1, key.$2)});
    var resumed = false;
    for (final entry in groups.entries) {
      if (!current()) break;
      final (subjectId, sourceId, digest) = entry.key;
      final subject =
          entry.value.first.metadata?.subject ??
          AnimeSubject(
            subjectId: subjectId,
            title: subjectId,
            updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
          );
      try {
        final saved = aliases[(subjectId, sourceId)];
        final original = entry.value.first.id;
        final history = saved?.sourceSubjectId == digest ? saved : null;
        final binding = AnimeSourceBinding(
          subjectId: subjectId,
          sourceId: sourceId,
          sourceSubjectId: digest,
          sourceRef: original.sourceRef ?? history?.sourceRef,
          searchAlias: original.searchAlias.isEmpty ? history?.searchAlias ?? '' : original.searchAlias,
          updatedAt: subject.updatedAt,
        );
        if (binding.sourceRef == null &&
            binding.searchAlias.isEmpty &&
            (subject.displayTitle.trim().isEmpty || subject.displayTitle == subjectId)) {
          continue;
        }
        final selected = await sources._recoverSelection(subject, sourceId, binding, cancel);
        final wanted = {
          for (final task in entry.value) (task.id.roadKey, task.id.episodeId): task,
        };
        final roads = entry.value.map((task) => task.id.roadKey).toSet();
        for (final (index, road) in selected.roads.indexed) {
          if (!current()) return resumed;
          if (!roads.contains('road:$index')) continue;
          for (var i = 0; i < road.episodes.length && wanted.isNotEmpty; i++) {
            final request = AnimePlayLaunchRequest(
              subject: subject,
              sourceId: sourceId,
              sourceRef: selected.ref,
              roadIndex: index,
              road: road,
              episodeIndex: i,
            );
            final task = wanted.remove((request.roadKey, request.episodeId));
            if (task == null || queue.task(task.taskKey)?.status != task.status) continue;
            try {
              if (await _enqueue(request, expectedId: task.id, sidecar: sidecar, cancel: cancel, current: current)) {
                resumed = true;
              }
            } catch (error, stack) {
              if (!current()) return resumed;
              if (taskKey != null) rethrow;
              campusLog('[AnimeDownload] action=recover_episode errorType=${error.runtimeType}\n$stack');
            }
          }
          if (wanted.isEmpty) break;
        }
      } catch (error, stack) {
        if (!current()) break;
        if (taskKey != null && error is! StateError) rethrow;
        campusLog('[AnimeDownload] action=recover_source errorType=${error.runtimeType}\n$stack');
      }
    }
    return resumed;
  }

  @override
  Future<void> clearCompleted() => workspace.downloads.clearCompleted();
  @override
  Future<void> restoreCompleted() => workspace.downloads.restoreCompleted();
  @override
  Future<void> clearFailed() => workspace.downloads.clearFailed();
  @override
  Future<List<AnimeCorruptArtifact>> listCorruptArtifacts() => workspace.downloads.listCorruptArtifacts();
  @override
  Future<int> cleanCorruptArtifacts({Set<String>? taskKeys}) =>
      workspace.downloads.cleanCorruptArtifacts(taskKeys: taskKeys);
  @override
  Future<void> resumeDownload(String taskKey) => workspace.downloads.resume(taskKey);
  @override
  Future<void> retryDownload(String taskKey) => workspace.downloads.retry(taskKey);
  @override
  Future<void> retrySidecars(String taskKey, {AnimeSidecarKind? kind}) =>
      workspace.downloads.retrySidecars(taskKey, kind: kind);
  @override
  Future<void> prioritizeDownload(String taskKey) => workspace.downloads.prioritize(taskKey);
  @override
  Future<void> deleteDownload(String taskKey) => workspace.downloads.deleteEpisode(taskKey);
  @override
  Future<void> deleteSubjectDownloads(String subjectId) => workspace.downloads.deleteSubject(subjectId);

  AnimeOfflineId _completed(String key) {
    final task = workspace.downloads.task(key);
    if (task == null || task.status != AnimeDownloadStatus.completed) throw StateError('离线任务不可用');
    return task.id;
  }

  @override
  Future<List<AnimeExportKind>> exportChoices(String taskKey) async {
    await downloadsReady();
    _completed(taskKey);
    return workspace.offlineStore.exportChoices(taskKey);
  }

  @override
  Future<bool> exportEpisode(String taskKey, AnimeExportKind kind, {required bool Function() current}) async {
    if (!current()) return false;
    await downloadsReady();
    if (!current()) return false;
    final id = _completed(taskKey);
    final metadata = workspace.downloads.task(taskKey)?.metadata;
    final episode = metadata?.episode ?? _offlineEpisode(id);
    final number = episode.episodeNumber;
    final label = number > 0 && number.isFinite
        ? '第${number == number.truncate() ? number.toInt() : number}集'
        : episode.title;
    final generation = workspace.captureGeneration();
    final store = workspace.offlineStore;
    bool valid() => current() && generation() && identical(workspace.downloads.task(taskKey)?.id, id);
    return store.readForExport(taskKey, kind, (file) {
      return AnimeExternalExport(store.root.parent)
          .episode(taskKey, kind, file, current: valid, title: metadata?.subject?.displayTitle, episodeLabel: label);
    });
  }

  @override
  Future<String?> offlinePath(String taskKey) async {
    _verified = null;
    await downloadsReady();
    final task = workspace.downloads.task(taskKey);
    if (task == null || task.status != AnimeDownloadStatus.completed) return null;
    final publication = await workspace.offlineStore.publication(taskKey);
    if (publication == null) return null;
    final dir = publication.directory;
    final mp4 = p.join(dir.path, 'video.mp4');
    final path = await File(mp4).exists() ? mp4 : p.join(dir.path, 'playlist.m3u8');
    if (!publication.isCurrent() || !identical(workspace.downloads.task(taskKey)?.id, task.id)) return null;
    _verified = (id: task.id, publication: publication);
    return path;
  }

  Future<({
    AnimePlayerArgs args,
    AnimeOfflinePublication publication,
    AnimeOfflinePublication Function(String path) publicationFor,
  })> offlineArgs(AnimePlayLaunchRequest request, {bool Function()? cancelled}) async {
    // 显式下载路径由 offlinePath 先对账并核验，交接前不让另一次异步查询覆盖这份代次。
    if (request.offlinePath == null) await downloadsReady();
    final key = _id(request).taskKey;
    final verified = _verified;
    _verified = null;
    final current = workspace.captureGeneration();
    final store = workspace.offlineStore;
    final jobs = await workspace.downloads.completedForPlayback(request.subject.subjectId);
    void check() {
      if (!current() || cancelled?.call() == true) throw const AnimeGatewayException(AnimeGatewayError.cancelled);
    }
    check();
    final task = jobs.where((item) => item.taskKey == key).firstOrNull;
    if (task == null) throw StateError('离线任务不可用');
    final publication = request.offlinePath == null
        ? await store.publication(key)
        : identical(verified?.id, task.id) ? verified?.publication : null;
    if (publication == null || !publication.isCurrent()) throw const FormatException('离线文件不可用');
    final subject = task.metadata?.subject ?? request.subject;
    final episode = task.metadata?.episode ?? request.offlineEpisode ??
        (request.progress == null ? _offlineEpisode(task.id) : request.episode);
    var firstOpen = true;
    final download = await AnimePlayerDownload.locate(
      directory: publication.directory,
      isCurrent: () => current() && publication.isCurrent(),
      verify: () async {
        if (firstOpen) {
          firstOpen = false;
        } else if (!identical(publication, await store.publication(key))) {
          throw const FormatException('离线文件已变更');
        }
      },
      taskKey: key,
      sourceId: task.id.sourceId,
      roadKey: task.id.roadKey,
      sourceDigest: task.id.sourceDigest,
    );
    if (!publication.isCurrent() || request.offlinePath != null && request.offlinePath != download.path) {
      throw const FormatException('离线文件已变更');
    }

    final publications = {download.path: publication};
    final other = <AnimeEpisode, AnimePlayerDownload>{};
    final seen = {episode.episodeId};
    // 同集有多个版本时，优先选原条目、原线路，其他版本只能手动切集。
    int priority(AnimeOfflineId id) {
      if (id.sourceId != task.id.sourceId) return 3;
      if (id.sourceDigest != task.id.sourceDigest) return 2;
      return id.roadKey == task.id.roadKey ? 0 : 1;
    }
    jobs.sort((a, b) {
      final order = priority(a.id).compareTo(priority(b.id));
      return order == 0 ? a.taskKey.compareTo(b.taskKey) : order;
    });
    for (final job in jobs) {
      check();
      final id = job.id;
      if (seen.contains(id.episodeId)) continue;
      try {
        final preview = await store.previewEpisode(job.taskKey);
        if (preview == null) continue;
        late final AnimePlayerDownload file;
        file = await AnimePlayerDownload.locate(
          directory: preview.directory,
          taskKey: job.taskKey,
          sourceId: id.sourceId,
          roadKey: id.roadKey,
          sourceDigest: id.sourceDigest,
          isCurrent: () => current() && preview.isCurrent(),
          verify: () async {
            publications[file.path] = await preview.verify();
          },
        );
        if (!preview.isCurrent()) continue;
        final item = job.metadata?.episode ?? _offlineEpisode(id);
        other[item] = file;
        seen.add(id.episodeId);
      } catch (error, stack) {
        check();
        campusLog('[AnimePlayer] action=offline_preview errorType=${error.runtimeType}\n$stack');
      }
    }
    check();
    if (!publication.isCurrent()) throw const FormatException('离线文件已变更');
    final progress = request.progress;
    final otherSeason = progress?.seasonId != null && progress!.seasonId != episode.seasonId;
    if (request.offlinePath == null && otherSeason) throw StateError('原分集已变更，请重新选集');
    final resume = workspace.currentSettings.incognito || otherSeason ? null : progress;
    return (
      args: AnimePlayerArgs.offline(
        subject: subject,
        episode: episode,
        download: download,
        otherDownloads: other,
        start: resume == null ? null : Duration(milliseconds: request.resumeMs),
        resumeProgress: resume,
      ),
      publication: publication,
      publicationFor: (String path) => publications[path] ?? (throw StateError('离线成品尚未校验')),
    );
  }

  // 旧下载可能缺失本机条目，仅从已保存的统一分集标识恢复集号。
  AnimeEpisode _offlineEpisode(AnimeOfflineId id) {
    final parts = id.episodeId.split(':');
    final known = parts.length == 3 && parts.first == 'ep';
    final number = known ? double.tryParse(parts.last) : null;
    final kind = known ? AnimeEpisodeKind.values.where((k) => k.storageName == parts[1]).firstOrNull : null;
    return AnimeEpisode(
      subjectId: id.subjectId,
      seasonId: AnimeSeason.legacyId,
      episodeId: id.episodeId,
      episodeNumber: number != null && number.isFinite ? number : 0,
      title: number == null ? id.episodeId : '',
      kind: kind ?? AnimeEpisodeKind.other,
    );
  }
}
