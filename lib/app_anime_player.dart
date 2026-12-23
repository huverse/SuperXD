import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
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
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/anime/anime_download_queue.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/gateway/anime/anime_media_gateway.dart';
import 'package:superxd/gateway/anime/anime_offline_lease.dart';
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
  final offline =
      request.offlinePath != null ||
      resume &&
          request.sourceId.isNotEmpty &&
          request.roadKey.isNotEmpty &&
          workspace.downloads.task(downloads._id(request).taskKey)?.status == AnimeDownloadStatus.completed;
  if (!offline && !workspace.allows(NetworkService.animeBrowse)) {
    showCampusToast(context, '当前联网设置不允许在线播放');
    return;
  }
  final AnimePlayerArgs args;
  AnimeOfflinePublication? verified;
  try {
    if (offline) {
      final download = await downloads.offlineArgs(request);
      args = download.args;
      verified = download.publication;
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
      if (current()) await workspace.upsertSubject(subject);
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
  await AnimePlayerPage(
    args: args,
    workspace: workspace,
    displayOrientation: displayOrientation,
    createEngine: createEngine ?? (kind) => campusIsOhos
        ? AnimeOhosMediaEngine(DeviceAnimeOhosMedia(offlineRoot: root))
        : createCinemaEngine(kind),
    cast: cast ?? (campusIsOhos || campusIsAndroid || campusIsIos ? DeviceAnimeCast(offlineRoot: root) : null),
    offlineHls: publication != null && (campusIsOhos || campusIsAndroid || campusIsIos)
        ? (path) async {
            final lease = await AnimeOfflineLease.open(publication, path);
            return AnimePlayerMedia(url: lease.url, playlist: true, canCast: lease.canCast, release: lease.close);
          }
        : null,
    castMp4: publication != null && campusIsOhos
        ? (path) async {
            final lease = await AnimeOfflineLease.openMp4(publication, path);
            return AnimePlayerMedia(url: lease.url, release: lease.close);
          }
        : null,
    setAwake: setAwake,
    savePng: savePng,
    loadSources: offline ? null : () => sources.alternatives(args),
    autoNextAllowed: () => workspace.allows(NetworkService.animeBrowse, userInitiated: false),
    danmakuAutoAllowed: () => workspace.allows(NetworkService.animeDanmaku, userInitiated: false),
    canSave: current,
    publishAnimeWidget: ports.publishAnimeWidget,
    onCompleted: tracking.autoPush,
    searchDanDan: offline || !workspace.danDanConfigured
        ? null
        : (keyword) async {
            final matches = await workspace.danDan!.searchEpisodes(keyword);
            return [
              for (final match in matches)
                for (final episode in match.episodes)
                  (title: match.animeTitle, episode: episode.episodeTitle, id: episode.episodeId),
            ];
          },
    openSyncplay: _roomFactory(workspace, service),
  ).push(context, trackRoute: service.trackRoute);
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
});

const _sourceDenied = AnimeGatewayException(AnimeGatewayError.denied);
const _sourceMissing = AnimeGatewayException(AnimeGatewayError.invalidResponse);

String _refDigest(String ref) => 'sha256:${sha256.convert(utf8.encode(ref))}';

/// 仅随选集表保留本次所有线路，规则停用、覆盖、回滚或工作区清除均撤销授权。
typedef _AnimeSelection = ({String id, String ref, bool Function() valid, List<rule.AnimeRuleRoad> roads});

final class AnimeSourcesBinding implements AnimeSourcePort {
  AnimeSourcesBinding(this.workspace);
  final AnimeGatewayWorkspace workspace;
  final _selections = Expando<_AnimeSelection>();
  // 一个选源面板每个来源只保留最近一轮授权，不缓存搜索词、条目或链接。
  final _searchGrants = <String, bool Function()>{};

  @override
  Stream<AnimeSourceHit> searchSources(String query, List<String> ids) {
    final search = workspace.extensionSearch;
    final extensions = workspace.extensions;
    _searchGrants.removeWhere((_, valid) => !valid());
    return workspace.router
        .search<rule.AnimeRuleSearchResult>(query, {
          for (final id in ids)
            id: (keyword, cancel) async {
              final value = await search.source(id)(keyword, cancel);
              _searchGrants[id] = extensions.validWhileUnchanged(id);
              return value;
            },
        })
        .map(
          (hit) => (sourceId: hit.sourceId, status: AnimeSourceStatus.values.byName(hit.status.name), value: hit.value),
        );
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
    final routes = kazumi
        ? [await search.probeKazumi(id, workspace.router, cancel: cancel)]
        : (await search.probeEnabled(id, workspace.router, cancel: cancel)).routes;
    return [
      for (final result in routes)
        (
          id: result.id,
          health: result.restricted ? AnimeRouteHealth.restricted : AnimeRouteHealth.values.byName(result.health.name),
          rttMs: result.rttMs,
        ),
    ];
  }

  @override
  Future<rule.AnimeRuleChaptersResult> sourceChapters(
    String id,
    String sourceRef, {
    required Future<void> cancel,
  }) async {
    final valid = _searchGrants[id];
    if (valid == null) throw _sourceDenied;
    return _chapters(id, sourceRef, valid, cancel);
  }

  Future<rule.AnimeRuleChaptersResult> _chapters(
    String id,
    String sourceRef,
    bool Function() valid,
    Future<void> cancel,
  ) async {
    if (!valid()) throw _sourceDenied;
    final result = await workspace.extensionSearch.chapters(id, sourceRef, cancel);
    if (!valid()) throw _sourceDenied;
    final selection = (id: id, ref: sourceRef, valid: valid, roads: result.roads);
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

  // 续播只保存所选条目的摘要，绝不落库网页地址、直链或临时授权参数。
  Future<void> _remember(AnimeSubject subject, _AnimeSelection selection, String roadKey) async {
    try {
      if (!selection.valid() || workspace.currentSettings.incognito) return;
      await workspace.saveSourceBinding(
        AnimeSourceBinding(
          subjectId: subject.subjectId,
          sourceId: selection.id,
          roadKey: roadKey,
          sourceSubjectId: _refDigest(selection.ref),
          updatedAt: DateTime.now().toUtc(),
        ),
      );
    } catch (error, stack) {
      campusLog('[AnimePlayer] action=save_binding errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<_AnimeSelection?> _find(AnimeSubject subject, String id, String? digest, Future<void> cancel) async {
    final extensions = workspace.extensions;
    final results = await workspace.extensionSearch.source(id)(subject.displayTitle, cancel);
    final valid = extensions.validWhileUnchanged(id);
    final titles = {
      subject.displayTitle,
      subject.title,
      ...subject.aliases,
    }.map((title) => title.trim().toLowerCase()).toSet();
    final exact = <String>{};
    String? ref;
    for (final result in results.items) {
      if (digest != null && _refDigest(result.sourceRef) == digest) {
        ref = result.sourceRef;
        break;
      }
      if (titles.contains(result.name.trim().toLowerCase())) exact.add(result.sourceRef);
    }
    ref ??= exact.length == 1 ? exact.single : null;
    if (ref == null) return null;
    final result = await _chapters(id, ref, valid, cancel);
    return result.roads.isEmpty ? null : _selections[result.roads.first];
  }

  Future<AnimePlayerArgs> playerArgs(AnimePlayLaunchRequest request, {Future<void>? cancel}) async {
    if (!workspace.allows(NetworkService.animeBrowse)) throw _sourceDenied;
    final subject = request.subject;
    final id = request.sourceId;
    final _AnimeSelection selection;
    if (request.road != null) {
      selection = _selection(request);
    } else {
      if (id.isEmpty) throw StateError('请在此设备选择片源');
      final bindings = await workspace.listSourceBindings(subject.subjectId);
      final digest = bindings.where((item) => item.sourceId == id).firstOrNull?.sourceSubjectId;
      final search = StreamIterator(
        workspace.router.search<_AnimeSelection?>(subject.displayTitle, {
          id: (_, stop) => _find(subject, id, digest, stop),
        }),
      );
      try {
        if (!await Future.any([search.moveNext(), if (cancel != null) cancel.then((_) => false)])) {
          throw const AnimeGatewayException(AnimeGatewayError.cancelled);
        }
        selection = search.current.value ?? (throw StateError('原片源不可用，请重新选择片源'));
      } finally {
        await search.cancel();
      }
    }
    final episodes = await workspace.listEpisodes(subject.subjectId);
    final sources = await _sources(subject, selection, {for (final e in episodes) e.episodeId: e});
    final current = sources.where((source) => source.roadKey == request.roadKey).firstOrNull;
    final episode = current?.episodes.where((e) => e.episodeId == request.episodeId).firstOrNull;
    if (current == null || episode == null) throw StateError('原分集已变更，请重新选集');
    return AnimePlayerArgs.online(
      subject: subject,
      episode: episode,
      sources: sources,
      current: current,
      start: request.progress == null ? null : Duration(milliseconds: request.resumeMs),
    );
  }

  // 打开换源面板才触发搜索。每个来源从匹配到取集共用一个路由名额和取消信号。
  Stream<List<AnimePlayerSource>> alternatives(AnimePlayerArgs args) async* {
    if (!workspace.allows(NetworkService.animeBrowse)) throw _sourceDenied;
    final subject = args.subject;
    final installed = await workspace.extensions.installed();
    final ids = installed.where((e) => e.enabled && e.id != args.current!.sourceId).map((e) => e.id);
    final bindings = {
      for (final value in await workspace.listSourceBindings(subject.subjectId)) value.sourceId: value.sourceSubjectId,
    };
    final episodes = {for (final e in await workspace.listEpisodes(subject.subjectId)) e.episodeId: e};
    yield* workspace.router
        .search<List<AnimePlayerSource>>(subject.displayTitle, {
          for (final id in ids)
            id: (_, cancel) async {
              final match = await _find(subject, id, bindings[id], cancel);
              if (match == null) return const [];
              return _sources(subject, match, episodes);
            },
        })
        .map((hit) => hit.value ?? const <AnimePlayerSource>[])
        .where((items) => items.isNotEmpty);
  }

  Future<List<AnimePlayerSource>> _sources(
    AnimeSubject subject,
    _AnimeSelection selection,
    Map<String, AnimeEpisode> known,
  ) async {
    final installed = await workspace.extensions.requireEnabled(selection.id);
    if (!selection.valid()) throw _sourceDenied;
    final name = installed.name;
    final direct = installed.package?.script == null;
    final options = <AnimePlayerSource>[];
    for (final (index, road) in selection.roads.indexed) {
      if (road.episodes.isEmpty) continue;
      final requests = <String, AnimePlayLaunchRequest>{};
      final episodes = <AnimeEpisode>[];
      for (var i = 0; i < road.episodes.length; i++) {
        final request = AnimePlayLaunchRequest(
          subject: subject,
          sourceId: selection.id,
          sourceRef: selection.ref,
          road: road,
          roadIndex: index,
          episodeIndex: i,
        );
        requests[request.episodeId] = request;
        episodes.add(known[request.episodeId] ?? request.episode);
      }
      options.add(
        AnimePlayerSource(
          sourceId: selection.id,
          name: name,
          roadKey: 'road:$index',
          roadName: road.name,
          episodes: List.unmodifiable(episodes),
          canAutoNext: direct && road.episodes.every((e) => _mediaFormat(e.url) != null),
          resolve: (episode, cancel) => _play(requests[episode.episodeId]!, cancel),
        ),
      );
    }
    return options;
  }

  Future<AnimePlayerMedia> _play(AnimePlayLaunchRequest request, Future<void> cancel) async {
    final selection = _selection(request);
    final media = workspace.media;
    final input = await _media(request, selection, cancel);
    bool authorized() => selection.valid() && workspace.allows(NetworkService.animeBrowse);
    final player = AnimePlayerGateway<AnimeMediaLease>(
      registerHls:
          (url, {required allowedHosts, required generation, required headers, required cancel, required body}) =>
              media.registerHls(
                url,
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
            allowedHosts: allowedHosts,
            generation: generation,
            headers: headers,
            cancel: cancel,
            allowTarget: input.allowTarget,
            isAuthorized: authorized,
          ),
      url: (lease) => lease.url,
      release: (lease) => media.releaseLease(lease.leaseId),
    );
    final lease = await player.direct((_) => input.candidate, input.allowedHosts)(request.episode, cancel);
    await _remember(request.subject, selection, request.roadKey);
    return lease;
  }

  Future<AnimeResolvedMedia> downloadMedia(AnimePlayLaunchRequest request) async =>
      _media(request, _selection(request), Completer<void>().future, download: true);

  Future<AnimeResolvedMedia> _media(
    AnimePlayLaunchRequest request,
    _AnimeSelection selection,
    Future<void> cancel, {
    bool download = false,
  }) async {
    final purpose = download ? NetworkService.animeDownload : NetworkService.animeBrowse;
    if (!workspace.allows(purpose)) throw _sourceDenied;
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
    final url = animePublicUri(address);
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
    final agent = config?.userAgent.trim() ?? '';
    final ref = config?.referer.trim() ?? '';
    final referer = ref.isEmpty ? null : animePublicUri(ref) ?? (throw _sourceDenied);
    final headers = <String, String>{
      if (agent.isNotEmpty) 'user-agent': agent,
      if (referer != null) 'referer': referer.toString(),
    };
    final valid = selection.valid;
    bool allowed(Uri target) =>
        valid() && (manifest?.allows(target, 'GET', headers) ?? origins.contains(target.origin));
    if (!allowed(url)) throw _sourceDenied;

    final type = switch (result['format']) {
      'mp4' => AnimeMediaFormat.mp4,
      'hls' => AnimeMediaFormat.hls,
      null => _mediaFormat(address),
      _ => throw _sourceMissing,
    };
    final AnimeMediaCandidate candidate;
    if (type == null && config?.useWebview == true) {
      // 原生观察桥只识别 HTTPS 默认端口的整站授权。受限路径或方法不能放大成整站权限。
      hosts.retainWhere((host) {
        final site = Uri.https(host, '/');
        if (manifest == null) return origins.contains(site.origin);
        return manifest.capabilities.contains('resolve') &&
            manifest.allows(site, 'GET', headers) &&
            manifest.allows(site, 'POST', headers);
      });
      if (!hosts.contains(url.host)) throw _sourceDenied;
      candidate = await _observe(
        AnimeMediaResolveRequest(
          episodePageUrl: url,
          allowedHosts: hosts,
          userAgent: agent.isEmpty ? null : agent,
          referer: referer,
          useLegacyIframeParser: config!.useLegacyParser,
        ),
        id,
        allowed,
        cancel,
        download: download,
      );
    } else {
      if (type == null) throw _sourceMissing;
      candidate = AnimeMediaCandidate(
        url: url,
        format: type,
        httpMethod: 'GET',
        discoveredBy: 'direct',
        userAgent: agent.isEmpty ? null : agent,
        referer: referer,
      );
    }
    Uri? sidecar(String key) {
      final raw = result[key];
      if (!download || raw == null) return null;
      final target = raw is String ? animePublicUri(raw) : null;
      if (target == null || !allowed(target)) throw _sourceDenied;
      hosts.add(target.host);
      return target;
    }

    if (!workspace.allows(purpose) || !valid()) throw _sourceDenied;
    return (
      candidate: candidate,
      sourceName: installed.name,
      allowedHosts: hosts,
      allowTarget: allowed,
      valid: valid,
      danmaku: manifest?.capabilities.contains('danmaku') == true && workspace.allows(NetworkService.animeDanmaku)
          ? sidecar('danmaku')
          : null,
      subtitle: sidecar('subtitle'),
    );
  }

  Future<AnimeMediaCandidate> _observe(
    AnimeMediaResolveRequest input,
    String id,
    bool Function(Uri) allowed,
    Future<void> cancel, {
    required bool download,
  }) async {
    if (!workspace.allows(NetworkService.animeWebResolve) ||
        !input.isValid ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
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
      if (outcome.status != AnimeMediaResolveStatus.found) throw _sourceMissing;
      for (final item in outcome.candidates) {
        if (allowed(item.url) &&
            input.allowedHosts.contains(item.url.host) &&
            (!download ||
                item.httpMethod == 'GET' &&
                    (item.format == AnimeMediaFormat.hls || item.format == AnimeMediaFormat.mp4))) {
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

final class AnimeDownloadBinding implements AnimeDownloadsPort, AnimeExportPort {
  AnimeDownloadBinding(this.workspace, this.sources);

  final AnimeGatewayWorkspace workspace;
  final AnimeSourcesBinding sources;

  // 下载页校验完会立即请求播放。仅保留最后一份交接，避免对同一视频连续做两遍完整哈希。
  ({AnimeOfflineId id, AnimeOfflinePublication publication})? _verified;

  @override
  Stream<void> get downloadChanges => workspace.downloads.changes;
  @override
  int get downloadUsedBytes => workspace.offlineStore.usedBytes;
  @override
  List<AnimeDownloadItem> get downloadTasks => [for (final task in workspace.downloads.tasks) _item(task)];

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
      needsSource: task.needsSource,
    );
  }

  AnimeOfflineId _id(AnimePlayLaunchRequest request) => AnimeOfflineId(
    subjectId: request.subject.subjectId,
    episodeId: request.episodeId,
    sourceId: request.sourceId,
    roadKey: request.roadKey,
  );

  @override
  Future<bool> enqueueEpisode(AnimePlayLaunchRequest request) async {
    final queue = workspace.downloads;
    final id = _id(request);
    final key = id.taskKey;
    final old = queue.task(key);
    if (old?.status == AnimeDownloadStatus.completed) return await workspace.offlineStore.readable(key) != null;
    if (old?.status == AnimeDownloadStatus.queued || old?.status == AnimeDownloadStatus.running) return true;
    if (!workspace.allows(NetworkService.animeDownload)) return false;
    final media = await sources.downloadMedia(request);
    final candidate = media.candidate;
    // POST 只授权本次播放读取观察到的正文，不能交给下载队列重放。
    if (candidate.httpMethod != 'GET' || !identical(queue, workspace.downloads)) return false;
    final kind = switch (candidate.format) {
      AnimeMediaFormat.hls => AnimeDownloadKind.hls,
      AnimeMediaFormat.mp4 => AnimeDownloadKind.mp4,
      _ => null,
    };
    if (kind == null) return false;
    final settings = workspace.currentSettings;
    final comments = settings.danmakuEnabled && workspace.allows(NetworkService.animeDanmaku);
    final mapped = comments && workspace.danDanConfigured && settings.readDefault(AnimeDefault.danDan)
        ? (await workspace.loadDanmakuMap(id.subjectId, id.episodeId))?.danDanEpisodeId
        : null;
    if (!identical(queue, workspace.downloads) || !workspace.allows(NetworkService.animeDownload)) return false;
    final download = AnimeDownloadRequest(
      id: id,
      metadata: (subject: request.subject, episode: request.episode),
      sourceName: media.sourceName,
      roadName: request.road?.name ?? '',
      url: candidate.url,
      kind: kind,
      allowedHosts: media.allowedHosts,
      allowTarget: media.allowTarget,
      authorized: media.valid,
      headers: {'user-agent': ?candidate.userAgent, 'referer': ?candidate.referer?.toString()},
      danmaku: comments && mapped == null ? media.danmaku : null,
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
        await queue.resume(key, request: download);
      case AnimeDownloadStatus.failed:
        await queue.retry(key, request: download);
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
  Future<void> resumeDownload(String taskKey) => workspace.downloads.resume(taskKey);
  @override
  Future<void> retryDownload(String taskKey) => workspace.downloads.retry(taskKey);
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
    _completed(taskKey);
    return workspace.offlineStore.exportChoices(taskKey);
  }

  @override
  Future<bool> exportEpisode(String taskKey, AnimeExportKind kind, {required bool Function() current}) async {
    if (!current()) return false;
    final id = _completed(taskKey);
    final generation = workspace.captureGeneration();
    final store = workspace.offlineStore;
    bool valid() => current() && generation() && identical(workspace.downloads.task(taskKey)?.id, id);
    return store.readForExport(taskKey, kind, (file) {
      return AnimeExternalExport(store.root.parent).episode(taskKey, kind, file, current: valid);
    });
  }

  @override
  Future<String?> offlinePath(String taskKey) async {
    _verified = null;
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

  Future<({AnimePlayerArgs args, AnimeOfflinePublication publication})> offlineArgs(AnimePlayLaunchRequest request) async {
    final key = _id(request).taskKey;
    final task = workspace.downloads.task(key);
    final verified = _verified;
    _verified = null;
    if (task == null || task.status != AnimeDownloadStatus.completed) throw StateError('离线任务不可用');
    final publication = request.offlinePath == null
        ? await workspace.offlineStore.publication(key)
        : identical(verified?.id, task.id) ? verified?.publication : null;
    if (publication == null || !publication.isCurrent()) throw const FormatException('离线文件不可用');
    final args = await AnimePlayerArgs.fromDownload(
      directory: publication.directory,
      isCurrent: publication.isCurrent,
      taskKey: key,
      subject: task.metadata?.subject ?? request.subject,
      episode: task.metadata?.episode ?? request.episode,
      sourceId: task.id.sourceId,
      roadKey: task.id.roadKey,
    );
    if (!publication.isCurrent() || !identical(workspace.downloads.task(key)?.id, task.id) ||
        request.offlinePath != null && request.offlinePath != args.offline!.path) {
      throw const FormatException('离线文件已变更');
    }
    return (args: args, publication: publication);
  }
}
