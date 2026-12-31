import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/ohos_selector_copy.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';

typedef AnimeDanDanChoice = ({String title, int id});
typedef AnimeDanDanShow = ({String title, String description, Future<List<AnimeDanDanChoice>> Function() episodes});
typedef AnimeDanDanSearch = Future<List<AnimeDanDanShow>> Function(String keyword);
typedef AnimeDanDanMatch = Future<int?> Function(AnimeEpisode episode, bool Function() allowed);
typedef AnimePlayerResolve = Future<AnimePlayerMedia> Function(AnimeEpisode episode, Future<void> cancel);
typedef AnimePlayerRequest = ({String stage, int? status, String host});

/// 自动联网受限时跳过并返回空值，手动操作失败向调用方报告。
typedef AnimePlayerSidecar = Future<Uint8List?> Function(Future<void> cancel, {required bool automatic});

/// 在线只接收受控媒体网关的回环租约。取消解析和归还已交付的租约分开处理。
final class AnimePlayerMedia {
  AnimePlayerMedia({
    required this.url,
    required this._release,
    this.remoteUrl,
    this.externalHeaders = const {},
    this.lastRequest,
    this.detectedPlaylist,
    this.isAuthorized,
    this.playlist = false,
    this.canCast = true,
    this.readSubtitle,
    this.readDanmaku,
  }) {
    if (url.scheme != 'http' || url.host != '127.0.0.1' || !url.hasPort || url.port <= 0 || url.userInfo.isNotEmpty) {
      throw const FormatException('未授权的播放地址');
    }
  }

  final Uri url;
  // 仅交给用户主动选择的外部应用。POST 清单仍需从本机租约取得，Cookie 只供网关使用。
  final Uri? remoteUrl;
  final Map<String, String> externalHeaders;
  final AnimePlayerRequest? Function()? lastRequest;
  final Uri? Function()? detectedPlaylist;
  final bool Function()? isAuthorized;
  final bool playlist, canCast;
  // 附属文件跟随本集租约。界面只拿按需读取的能力，不接触扩展地址或请求头。
  final AnimePlayerSidecar? readSubtitle, readDanmaku;
  final Future<void> Function() _release;
  Future<void>? _closing;
  Future<void> release() => _closing ??= Future.sync(_release);
}

typedef AnimePlayerRegister<T> = Future<T> Function(
  Uri url, {
  required Set<String> allowedHosts,
  required int generation,
  required Map<String, String> headers,
  required Future<void> cancel,
});

/// 组合根传入工作区 media.registerHls、registerStream 与租约的取址、归还方法。
/// T 只在接线处具体化，页面不持有网关实例或 WebView 会话。
final class AnimePlayerGateway<T> {
  AnimePlayerGateway({
    required this.registerHls,
    required this.registerStream,
    required this.url,
    required this.release,
    this.lastRequest,
    this.detectedPlaylist,
    this.isAuthorized,
    this.subtitle,
    this.danmaku,
  });

  final AnimePlayerRegister<T> registerStream;
  final Future<T> Function(
    Uri url, {
    required Set<String> allowedHosts,
    required int generation,
    required Map<String, String> headers,
    required Future<void> cancel,
    required String? body,
  })
  registerHls;
  final Uri Function(T) url;
  final Future<void> Function(T) release;
  final AnimePlayerRequest? Function(T)? lastRequest;
  final Uri? Function(T)? detectedPlaylist;
  final bool Function()? isAuthorized;
  final AnimePlayerSidecar? Function(T)? subtitle, danmaku;
  int _generation = 0;

  AnimePlayerResolve direct(AnimeMediaCandidate Function(AnimeEpisode) candidate, Set<String> allowedHosts) {
    final hosts = Set<String>.unmodifiable(allowedHosts);
    return (episode, cancel) async => _register(candidate(episode), hosts, cancel);
  }

  // [人工决策-2026-12-24 17:20:00] 前台播放和连播均可触发隔离观察，网页本身不交给播放器。
  AnimePlayerResolve observe(AnimeMediaResolvePort resolver, AnimeMediaResolveRequest Function(AnimeEpisode) request) =>
      (episode, cancel) async {
        final input = request(episode);
        if (!input.isValid) throw const FormatException('播放页参数无效');
        var active = true;
        Future<void> stop() async {
          if (!active) return;
          active = false;
          try {
            await resolver.cancel(input.sessionId);
          } catch (error, stack) {
            campusLog('[AnimePlayer] action=cancel_observer errorType=${error.runtimeType}\n$stack');
          }
        }

        unawaited(cancel.then((_) => stop()));
        try {
          final result = await resolver
              .resolve(input)
              .timeout(
                input.timeout,
                onTimeout: () async {
                  await stop();
                  throw TimeoutException('解析超时');
                },
              );
          if (!active || result.status != AnimeMediaResolveStatus.found || result.candidates.isEmpty) {
            throw StateError('未取得授权媒体');
          }
          return await _register(result.candidates.first, input.allowedHosts, cancel);
        } finally {
          active = false;
        }
      };

  Future<AnimePlayerMedia> _register(AnimeMediaCandidate candidate, Set<String> hosts, Future<void> cancel) async {
    final hls = candidate.format == AnimeMediaFormat.hls;
    final post = candidate.httpMethod == 'POST';
    if (campusPublicUrl(candidate.url.toString()) == null ||
        candidate.httpMethod != 'GET' && !(post && hls && candidate.manifestBody != null)) {
      throw const FormatException('媒体来源未获授权');
    }
    final headers = candidate.headers;
    final generation = ++_generation;
    final lease = await (hls
        ? registerHls(
            candidate.url,
            allowedHosts: hosts,
            generation: generation,
            headers: headers,
            cancel: cancel,
            body: post ? candidate.manifestBody : null,
          )
        : registerStream(candidate.url, allowedHosts: hosts, generation: generation, headers: headers, cancel: cancel));
    try {
      return AnimePlayerMedia(
        url: url(lease),
        remoteUrl: post ? null : candidate.url,
        externalHeaders: post
            ? const {}
            : Map.unmodifiable({'user-agent': ?candidate.userAgent, 'referer': ?headers['referer']}),
        isAuthorized: isAuthorized,
        lastRequest: () => lastRequest?.call(lease),
        detectedPlaylist: () => detectedPlaylist?.call(lease),
        playlist: hls,
        readSubtitle: subtitle?.call(lease),
        readDanmaku: danmaku?.call(lease),
        release: () => release(lease),
      );
    } catch (_) {
      await release(lease);
      rethrow;
    }
  }
}

// 旧校准记录没有条目摘要，不能凭同线路、同片长推断它属于哪个版本。
// 仅无摘要的旧来源沿用原键，带摘要的条目不从旧键自动认领。
String animePlayerCutKey(String sourceId, String roadKey, Duration duration, {String? sourceDigest}) {
  final identity = [sourceId, roadKey, duration.inMilliseconds, ?sourceDigest];
  return 'cut:${sha256.convert(utf8.encode(jsonEncode(identity)))}';
}

typedef AnimePlayerHealth = AnimeRouteHealth;

/// 每个来源交付一批，未取到线路时也保留本次查询的结果和冷却时间。
typedef AnimePlayerSourceBatch = ({String name, AnimeSourceHit hit, List<AnimePlayerSource> sources});

/// 绑定缓存与现场测速共用同一身份。多站清单未唯一命中时禁止退回线路名或下标。
/// 未提供清单的旧调用方只在单站时共用读数，多站仍需唯一命中站点编号。
AnimeRouteMeasurement? animePlayerMeasurement(
  List<AnimeRouteMeasurement> routes, {
  required String roadName,
  required String? probeRouteId,
  required bool multiSite,
}) {
  if (probeRouteId == null) {
    if (multiSite) return null;
    if (routes.length == 1) return routes.single;
  }
  return routes.where((route) => route.id == (probeRouteId ?? roadName)).singleOrNull;
}

/// 每条线路独立解析。episodes 采用番剧库的统一分集 ID，源内编号留在 resolve 闭包。
final class AnimePlayerSource {
  const AnimePlayerSource({
    required this.sourceId,
    required this.name,
    required this.roadKey,
    required this.roadName,
    required this.episodes,
    required this.resolve,
    this.sourceDigest,
    this.sourceRef,
    this.ruleName = '',
    this.probeRouteId,
    this.multiSite = false,
    this.probedAt,
    this.rttMs,
    this.health,
    this.score,
    this.rank,
    this.cutKey,
    this.canAutoNext = false,
    this.isAuthorized,
    this.canAutoPlay,
    this.resolveAuto,
    this.onFirstFrame,
    this.onPlayback,
  });

  final String sourceId, name, roadKey, roadName, ruleName;
  final String? sourceDigest, sourceRef;
  final List<AnimeEpisode> episodes;
  final AnimePlayerResolve resolve;
  // 清单的测速站点编号与播放 roadKey 分开。缓存只带回原接收时间，不能在打开面板时重新计时。
  final String? probeRouteId;
  final bool multiSite;
  final DateTime? probedAt;
  final int? rttMs;
  final AnimePlayerHealth? health;
  final double? score;
  final int? rank;
  final String? cutKey;
  // 混合线路逐集复核授权，离线时逐集复核成品代次。
  final bool canAutoNext;
  final bool Function()? isAuthorized;
  final bool Function(AnimeEpisode)? canAutoPlay;
  // 自动续集的在线租约要在每次取流时另外核对自动联网权限。
  final AnimePlayerResolve? resolveAuto;
  bool canAutoPlayEpisode(AnimeEpisode episode) =>
      isAuthorized?.call() != false && (canAutoPlay?.call(episode) ?? canAutoNext);

  // 取到回环地址不代表成功。交接成功才确认所选条目，失败的候选只上报测速结果。
  final Future<void> Function()? onFirstFrame;
  final void Function(bool success, int elapsedMs)? onPlayback;
}

final class AnimePlayerDownload {
  const AnimePlayerDownload({
    required this.taskKey,
    required this.path,
    required this.sourceId,
    required this.roadKey,
    this.sourceDigest,
    this.isCurrent,
    this.verify,
    this.danmakuPath,
    this.subtitlePath,
    this.cutKey,
  });
  final String taskKey, path, sourceId, roadKey;
  final String? sourceDigest;
  // 同键重下仍会使用原路径，校验的是进入播放页时的成品代次。
  final bool Function()? isCurrent;
  // 整季清单只作预检，实际选中这一集时才读完视频核对摘要。
  final Future<void> Function()? verify;
  final String? danmakuPath, subtitlePath, cutKey;

  /// 仅识别队列成品中约定的相对文件名。预检目录交给播放器前仍须 verify。
  static Future<AnimePlayerDownload> locate({
    required Directory directory,
    required String taskKey,
    required String sourceId,
    required String roadKey,
    String? sourceDigest,
    bool Function()? isCurrent,
    Future<void> Function()? verify,
    String? cutKey,
  }) async {
    Future<String?> find(List<String> names) async {
      for (final name in names) {
        final path = p.join(directory.path, name);
        if (await FileSystemEntity.type(path, followLinks: false) == FileSystemEntityType.file) {
          return path;
        }
      }
      return null;
    }

    final path = await find(['video.mp4', 'playlist.m3u8']);
    if (path == null) throw const FormatException('离线视频缺失');
    return AnimePlayerDownload(
      taskKey: taskKey,
      sourceId: sourceId,
      roadKey: roadKey,
      sourceDigest: sourceDigest,
      path: path,
      isCurrent: isCurrent,
      verify: verify,
      cutKey: cutKey,
      danmakuPath: await find(['danmaku.json']),
      subtitlePath: await find(['subtitle.srt', 'subtitle.vtt', 'subtitle.ass']),
    );
  }
}

final class AnimePlayerArgs {
  AnimePlayerArgs.online({
    required this.subject,
    required this.episode,
    required List<AnimePlayerSource> sources,
    required AnimePlayerSource current,
    this.start,
    this.resumeProgress,
  }) : sources = List.unmodifiable(sources),
       current = current,
       _downloads = const {},
       offline = null {
    if (!sources.contains(current) ||
        subject.subjectId != episode.subjectId ||
        !current.episodes.any((e) => e.episodeId == episode.episodeId && e.seasonId == episode.seasonId) ||
        sources.any((s) => s.episodes.any((e) => e.subjectId != subject.subjectId))) {
      throw ArgumentError('片源与剧集不符');
    }
    _checkResume();
  }

  factory AnimePlayerArgs.offline({
    required AnimeSubject subject,
    required AnimeEpisode episode,
    required AnimePlayerDownload download,
    Map<AnimeEpisode, AnimePlayerDownload> otherDownloads = const {},
    Duration? start,
    AnimeWatchProgress? resumeProgress,
  }) {
    final files = <(String, String), AnimePlayerDownload>{};
    final episodes = <AnimeEpisode>[];
    for (final entry in {episode: download, ...otherDownloads}.entries) {
      final item = entry.key, file = entry.value;
      if (item.subjectId != subject.subjectId ||
          !p.isAbsolute(file.path) ||
          file.taskKey.isEmpty ||
          files.containsKey((item.seasonId, item.episodeId)) ||
          item == episode && file != download) {
        throw ArgumentError('离线任务无效');
      }
      episodes.add(item);
      files[(item.seasonId, item.episodeId)] = file;
    }
    episodes.sort((left, right) {
      final season = left.seasonId.compareTo(right.seasonId);
      if (season != 0) return season;
      final kind = left.kind.index.compareTo(right.kind.index);
      if (kind != 0) return kind;
      final number = left.episodeNumber.compareTo(right.episodeNumber);
      if (number != 0) return number;
      final order = left.sortOrder.compareTo(right.sortOrder);
      return order != 0 ? order : left.episodeId.compareTo(right.episodeId);
    });
    final source = AnimePlayerSource(
      sourceId: download.sourceId,
      sourceDigest: download.sourceDigest,
      roadKey: download.roadKey,
      name: '离线播放',
      roadName: '',
      episodes: List.unmodifiable(episodes),
      canAutoNext: true,
      canAutoPlay: (next) {
        final file = files[(next.seasonId, next.episodeId)];
        return next.subjectId == subject.subjectId && file != null && file.isCurrent?.call() != false;
      },
      resolve: (_, _) => throw StateError('离线任务不能在线解析'),
    );
    return AnimePlayerArgs._offline(subject, episode, download, source, files, start, resumeProgress);
  }

  AnimePlayerArgs._offline(
    this.subject,
    this.episode,
    this.offline,
    AnimePlayerSource source,
    this._downloads,
    this.start,
    this.resumeProgress,
  ) : current = source,
      sources = List.unmodifiable([source]) {
    _checkResume();
  }

  // 同一集可以手动换剪辑，旧片长和来源始终属于原始快照。
  void _checkResume() {
    final row = resumeProgress;
    if (row != null &&
        (row.subjectId != subject.subjectId ||
            row.episodeId != episode.episodeId ||
            row.seasonId != null && row.seasonId != episode.seasonId)) {
      throw ArgumentError('续播进度与剧集不符');
    }
  }

  final Map<(String, String), AnimePlayerDownload> _downloads;

  AnimePlayerDownload? downloadFor(AnimeEpisode item) {
    if (offline == null) return null;
    if (item.subjectId != subject.subjectId) throw ArgumentError('离线番剧不符');
    return _downloads[(item.seasonId, item.episodeId)] ?? (throw ArgumentError('离线分集不存在'));
  }

  bool canAutoContinue(AnimeEpisode from, AnimeEpisode next) {
    if (offline == null) return true;
    final a = downloadFor(from)!, b = downloadFor(next)!;
    return from.seasonId == next.seasonId &&
        from.kind == next.kind &&
        a.sourceId == b.sourceId &&
        a.sourceDigest == b.sourceDigest;
  }

  final AnimeSubject subject;
  final AnimeEpisode episode;
  final List<AnimePlayerSource> sources;
  final AnimePlayerSource? current;
  final AnimePlayerDownload? offline;
  // 省略时仅查这一集的进度，显式零表示从头播放。
  final Duration? start;
  final AnimeWatchProgress? resumeProgress;

  /// directory 必须来自离线队列的 readable(taskKey)，只识别已发布的文件名。
  static Future<AnimePlayerArgs> fromDownload({
    required Directory directory,
    required String taskKey,
    required AnimeSubject subject,
    required AnimeEpisode episode,
    required String sourceId,
    required String roadKey,
    String? sourceDigest,
    bool Function()? isCurrent,
    Future<void> Function()? verify,
    String? cutKey,
    Duration? start,
    AnimeWatchProgress? resumeProgress,
  }) async {
    return AnimePlayerArgs.offline(
      subject: subject,
      episode: episode,
      start: start,
      resumeProgress: resumeProgress,
      download: await AnimePlayerDownload.locate(
        directory: directory,
        taskKey: taskKey,
        sourceId: sourceId,
        roadKey: roadKey,
        sourceDigest: sourceDigest,
        isCurrent: isCurrent,
        verify: verify,
        cutKey: cutKey,
      ),
    );
  }
}

Future<Uint8List> readAnimeSidecar(String path, int maxBytes) => _readBounded(XFile(path), maxBytes);

Future<Uint8List> _readBounded(XFile file, int maxBytes) async {
  if (await file.length() > maxBytes) throw const FormatException('文件过大');
  final data = BytesBuilder(copy: false);
  await for (final chunk in file.openRead()) {
    if (data.length + chunk.length > maxBytes) {
      throw const FormatException('文件过大');
    }
    data.add(chunk);
  }
  return data.takeBytes();
}

Future<Uint8List?> pickAnimeSidecar(int maxBytes) async {
  final file = await openFile();
  if (file == null) return null;
  try {
    return await _readBounded(file, maxBytes);
  } finally {
    try {
      if (campusIsOhos) {
        await discardOhosSelectorCopy(file.path, await getTemporaryDirectory());
      } else if (campusIsAndroid || campusIsIos) {
        final copy = File(file.path);
        // 仅回收选择器为本次导入建立的缓存副本，外部文件保留原样。
        final cache = (await getTemporaryDirectory()).path;
        if (p.isWithin(cache, copy.path)) {
          await copy.delete();
          if (campusIsAndroid && copy.parent.path != cache) await copy.parent.delete();
        }
      }
    } catch (error, stack) {
      campusLog('[AnimePlayer] action=discard_copy errorType=${error.runtimeType}\n$stack');
    }
  }
}

// 弹幕与片头片尾共用一份偏好。按工作区串行读改写，避免快速切换面板丢掉上一次设置。
final _preferences = Expando<AnimeSyncLock>();
Future<void> updateAnimePlayerSettings(AnimeWorkspacePort workspace, AnimeSettings Function(AnimeSettings) change) =>
    switch (workspace) {
      final AnimeSettingsUpdater updater => updater.updateSettings(change),
      _ => (_preferences[workspace] ??= AnimeSyncLock()).synchronized(() async {
        await workspace.saveSettings(change(await workspace.loadSettings()));
      }),
    };
