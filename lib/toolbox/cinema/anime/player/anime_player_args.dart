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

typedef AnimeDanDanSearch = Future<List<({String title, String episode, int id})>> Function(String keyword);
typedef AnimePlayerResolve = Future<AnimePlayerMedia> Function(AnimeEpisode episode, Future<void> cancel);

/// 在线只接收受控媒体网关的回环租约。取消解析和归还已交付的租约分开处理。
final class AnimePlayerMedia {
  AnimePlayerMedia({required this.url, required this._release, this.playlist = false, this.canCast = true}) {
    if (url.scheme != 'http' || url.host != '127.0.0.1' || !url.hasPort || url.port <= 0 || url.userInfo.isNotEmpty) {
      throw const FormatException('未授权的播放地址');
    }
  }

  final Uri url;
  final bool playlist, canCast;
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
/// T 只在接线处具体化，页面不持有网关实例、上游请求头或 WebView 会话。
final class AnimePlayerGateway<T> {
  AnimePlayerGateway({required this.registerHls, required this.registerStream, required this.url, required this.release});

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
  int _generation = 0;

  AnimePlayerResolve direct(AnimeMediaCandidate Function(AnimeEpisode) candidate, Set<String> allowedHosts) {
    final hosts = Set<String>.unmodifiable(allowedHosts);
    return (episode, cancel) async => _register(candidate(episode), hosts, cancel);
  }

  // [人工决策-2026-12-23 19:05:06] 仅前台手选触发隔离观察，不把网页地址直接交给播放器。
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
    if (!hosts.contains(candidate.url.host) ||
        candidate.url.scheme != 'https' ||
        candidate.httpMethod != 'GET' && !(post && hls && candidate.manifestBody != null)) {
      throw const FormatException('媒体来源未获授权');
    }
    final headers = <String, String>{'user-agent': ?candidate.userAgent, 'referer': ?candidate.referer?.toString()};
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
      return AnimePlayerMedia(url: url(lease), playlist: hls, release: () => release(lease));
    } catch (_) {
      await release(lease);
      rethrow;
    }
  }
}

// 与下载任务一样只保留稳定摘要。中文线路名或带分隔符的本机编号不会直接进入剪辑同步键。
String animePlayerCutKey(String sourceId, String roadKey, Duration duration) =>
    'cut:${sha256.convert(utf8.encode(jsonEncode([sourceId, roadKey, duration.inMilliseconds])))}';

enum AnimePlayerHealth { ok, needVerify, rateLimited, timeout, unavailable }

/// 每条线路独立解析。episodes 采用番剧库的统一分集 ID，源内编号留在 resolve 闭包。
final class AnimePlayerSource {
  const AnimePlayerSource({
    required this.sourceId,
    required this.name,
    required this.roadKey,
    required this.roadName,
    required this.episodes,
    required this.resolve,
    this.ruleName = '',
    this.rttMs,
    this.health,
    this.score,
    this.cutKey,
    this.canAutoNext = false,
  });

  final String sourceId, name, roadKey, roadName, ruleName;
  final List<AnimeEpisode> episodes;
  final AnimePlayerResolve resolve;
  final int? rttMs;
  final AnimePlayerHealth? health;
  final double? score;
  final String? cutKey;
  // 只有不需要观察窗口且获准自动取流的直连线路才可连续播放。
  final bool canAutoNext;
}

final class AnimePlayerDownload {
  const AnimePlayerDownload({
    required this.taskKey,
    required this.path,
    required this.sourceId,
    required this.roadKey,
    this.isCurrent,
    this.danmakuPath,
    this.subtitlePath,
    this.cutKey,
  });
  final String taskKey, path, sourceId, roadKey;
  // 同键重下仍会使用原路径，校验的是进入播放页时的成品代次。
  final bool Function()? isCurrent;
  final String? danmakuPath, subtitlePath, cutKey;
}

final class AnimePlayerArgs {
  AnimePlayerArgs.online({
    required this.subject,
    required this.episode,
    required List<AnimePlayerSource> sources,
    required AnimePlayerSource current,
    this.start,
  }) : sources = List.unmodifiable(sources),
       current = current,
       offline = null {
    if (!sources.contains(current) ||
        subject.subjectId != episode.subjectId ||
        !current.episodes.any((e) => e.episodeId == episode.episodeId && e.seasonId == episode.seasonId) ||
        sources.any((s) => s.episodes.any((e) => e.subjectId != subject.subjectId))) {
      throw ArgumentError('片源与剧集不符');
    }
  }

  AnimePlayerArgs.offline({required this.subject, required this.episode, required AnimePlayerDownload download, this.start})
    : offline = download,
      current = null,
      sources = const [] {
    if (episode.subjectId != subject.subjectId || !p.isAbsolute(download.path) || download.taskKey.isEmpty) {
      throw ArgumentError('离线任务无效');
    }
  }

  final AnimeSubject subject;
  final AnimeEpisode episode;
  final List<AnimePlayerSource> sources;
  final AnimePlayerSource? current;
  final AnimePlayerDownload? offline;
  // 省略时仅查这一集的进度，显式零表示从头播放。
  final Duration? start;

  /// directory 必须来自离线队列的 readable(taskKey)，只识别已发布的文件名。
  static Future<AnimePlayerArgs> fromDownload({
    required Directory directory,
    required String taskKey,
    required AnimeSubject subject,
    required AnimeEpisode episode,
    required String sourceId,
    required String roadKey,
    bool Function()? isCurrent,
    String? cutKey,
    Duration? start,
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
    return AnimePlayerArgs.offline(
      subject: subject,
      episode: episode,
      start: start,
      download: AnimePlayerDownload(
        taskKey: taskKey,
        sourceId: sourceId,
        roadKey: roadKey,
        path: path,
        isCurrent: isCurrent,
        cutKey: cutKey,
        danmakuPath: await find(['danmaku.json']),
        subtitlePath: await find(['subtitle.srt', 'subtitle.vtt', 'subtitle.ass']),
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
