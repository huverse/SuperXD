import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:http/http.dart' as http;
import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';

export 'package:superxd/gateway/anime/anime_gateway_http.dart'
    show AnimeGatewayError, AnimeGatewayException;

const _invalidInput = AnimeGatewayException(AnimeGatewayError.invalidInput);
const _invalidResponse = AnimeGatewayException(
  AnimeGatewayError.invalidResponse,
);

final class AnimeDanDanNotConfiguredException implements Exception {
  const AnimeDanDanNotConfiguredException();

  @override
  String toString() => '弹弹play 未配置凭据';
}

final class AnimeDanDanEpisode {
  AnimeDanDanEpisode._(Map<String, dynamic> row)
    : episodeId = _id(row['episodeId']),
      episodeTitle = _text(row['episodeTitle']),
      episodeNumber = row['episodeNumber'] == null
          ? null
          : _id(row['episodeNumber']);

  final int episodeId;
  final String episodeTitle;
  final int? episodeNumber;
}

final class AnimeDanDanAnime {
  AnimeDanDanAnime._(Map<String, dynamic> row)
    : animeId = _id(row['animeId']),
      animeTitle = _text(row['animeTitle']),
      typeDescription = _text(row['typeDescription']),
      hasEpisodeList = row['episodes'] != null,
      episodes = List.unmodifiable([
        for (final episode in _list(row['episodes'] ?? const []))
          AnimeDanDanEpisode._(_object(episode)),
      ]);

  final int animeId;
  final String animeTitle;
  final String typeDescription;
  final List<AnimeDanDanEpisode> episodes;
  final bool hasEpisodeList;

  /// [人工决策-2026-12-23 19:05:06] 有列表就只用真实 ID。搜索可能只返回
  /// 部分剧集，未匹配时由调用方取全量详情或让用户手选。
  int? episodeIdFor(int episodeNumber) {
    if (episodeNumber < 1) return null;
    if (!hasEpisodeList) {
      if (episodeNumber > 9999) return null;
      return int.tryParse(
        '$animeId${episodeNumber.toString().padLeft(4, '0')}',
      );
    }
    for (final episode in episodes) {
      if (episode.episodeNumber == episodeNumber) return episode.episodeId;
    }
    if (episodeNumber > episodes.length) return null;
    final indexed = episodes[episodeNumber - 1];
    return indexed.episodeNumber == null ? indexed.episodeId : null;
  }
}

typedef _CommentKey = (int, bool, int);

/// [人工决策-2026-12-23 19:05:06] D7 每个实例只绑定一个弹幕源与一组外部
/// 凭据，未配置时不联网。切源或切换授权时销毁旧实例。
final class AnimeDanDanClient {
  AnimeDanDanClient({
    String? appId,
    String? appSecret,
    String baseUrl = 'https://api.dandanplay.net/api/v2',
    http.Client? client,
    AnimeBeforeRequest? onBeforeRequest,
    DateTime Function()? now,
  }) : _base = _baseUri(baseUrl),
       _signer = AnimeDanDanSigner(
         appId: appId ?? '',
         appSecret: appSecret ?? '',
       ),
       _now = now ?? DateTime.now,
       _cache = AnimeTtlCache(
         capacity: 32,
         ttl: const Duration(minutes: 15),
         maxWeight: 32 * 1024 * 1024,
         now: now,
       ),
       _http = AnimeGatewayHttp(
         'AnimeDanDan',
         client: client,
         onBeforeRequest: onBeforeRequest,
       );

  final Uri _base;
  final AnimeDanDanSigner _signer;
  final AnimeGatewayHttp _http;
  final DateTime Function() _now;
  final AnimeTtlCache<_CommentKey, List<AnimeDanmakuItem>> _cache;
  final _pending = <_CommentKey, Future<List<AnimeDanmakuItem>>>{};

  bool get configured => _signer.enabled;

  static Uri _baseUri(String baseUrl) {
    final uri = animePublicUri(baseUrl);
    if (uri == null || uri.hasQuery) throw _invalidInput;
    return uri.replace(path: "${uri.path.replaceFirst(RegExp(r'/+$'), '')}/");
  }

  Future<String> _get(
    String action,
    String path, {
    Map<String, String>? query,
    int limit = 4 * 1024 * 1024,
  }) {
    if (!configured) throw const AnimeDanDanNotConfiguredException();
    final uri = _base.resolve(path).replace(queryParameters: query);
    final timestamp = _now().millisecondsSinceEpoch ~/ 1000;
    return _http.send(
      'GET',
      uri,
      followRedirects: false,
      action: action,
      headers: _signer.headers(uri.toString(), timestamp: timestamp),
      timeout: const Duration(seconds: 15),
      limit: limit,
    );
  }

  Future<AnimeDanDanAnime> resolveByBangumiId(int bangumiSubjectId) async {
    if (bangumiSubjectId <= 0) throw _invalidInput;
    final body = await _get('resolve', 'bangumi/bgmtv/$bangumiSubjectId');
    return _anime(body);
  }

  Future<List<AnimeDanDanAnime>> searchEpisodes(String keyword) async {
    final title = keyword.trim();
    if (title.isEmpty) throw _invalidInput;
    final body = await _get(
      'search',
      'search/episodes',
      query: {'anime': title, 'v2': 'true'},
    );
    return List.unmodifiable([
      for (final row in _list(_response(body)['animes']))
        AnimeDanDanAnime._(_object(row)),
    ]);
  }

  Future<AnimeDanDanAnime> fetchAnimeDetail(int animeId) async {
    if (animeId <= 0) throw _invalidInput;
    final anime = _anime(await _get('detail', 'bangumi/$animeId'));
    if (anime.animeId != animeId) throw _invalidResponse;
    return anime;
  }

  Future<List<AnimeDanmakuItem>> fetchComments(
    int episodeId, {
    bool withRelated = true,
    int chConvert = 0,
  }) async {
    if (episodeId <= 0 || chConvert < 0 || chConvert > 2) throw _invalidInput;
    final key = (episodeId, withRelated, chConvert);
    final cached = _cache.get(key);
    if (cached != null) return cached;
    final pending = _pending[key];
    if (pending != null) return pending;
    final task = _comments(key, _http.generation);
    _pending[key] = task;
    try {
      return await task;
    } finally {
      // 取消后可能已在下一代请求同一集。
      if (identical(_pending[key], task)) unawaited(_pending.remove(key));
    }
  }

  Future<List<AnimeDanmakuItem>> _comments(
    _CommentKey key,
    int generation,
  ) async {
    final (episodeId, withRelated, chConvert) = key;
    final body = await _get(
      'comments',
      'comment/$episodeId',
      query: {'withRelated': '$withRelated', 'chConvert': '$chConvert'},
      limit: AnimeDanmakuParser.maxBytes,
    );
    final (items, weight) = body.length < 128 * 1024
        ? _parseComments(body)
        : await Isolate.run(() => _parseComments(body));
    _http.checkGeneration(generation);
    _cache.put(key, items, weight: weight);
    return items;
  }

  void cancelPending() {
    _pending.clear();
    _http.cancelPending();
  }

  void close() {
    _pending.clear();
    _cache.clear();
    _http.close();
  }
}

AnimeDanDanAnime _anime(String body) {
  final row = _response(body);
  return AnimeDanDanAnime._(_object(row['bangumi'] ?? row));
}

// 领域解析器只读 comments。正常响应不再解码第二次，疑似异常的状态字段
// 或转义键再按完整 JSON 复核，以免把上游失败缓存为空弹幕。
final _checkStatus = RegExp(
  r'"success"\s*:(?!\s*true)|"errorCode"\s*:(?!\s*0\s*[,}])|\\u',
);

(List<AnimeDanmakuItem>, int) _parseComments(String body) {
  try {
    final items = AnimeDanmakuParser.parseDanDanPlay(body);
    if (_checkStatus.hasMatch(body)) _response(body);
    // 与解析一起估算驻留字节，限制长弹幕的缓存占用。
    final weight = items.fold<int>(
      0,
      (sum, item) => sum + 96 + 2 * item.text.length,
    );
    return (List<AnimeDanmakuItem>.unmodifiable(items), weight);
  } on FormatException {
    throw _invalidResponse;
  }
}

Map<String, dynamic> _response(String body) {
  try {
    final row = _object(jsonDecode(body));
    if ((row['success'] ?? true) != true || (row['errorCode'] ?? 0) != 0) {
      throw _invalidResponse;
    }
    return row;
  } on FormatException {
    throw _invalidResponse;
  }
}

Map<String, dynamic> _object(Object? value) =>
    value is Map<String, dynamic> ? value : throw _invalidResponse;

List<dynamic> _list(Object? value) =>
    value is List<dynamic> ? value : throw _invalidResponse;

String _text(Object? value) => value is String ? value : '';

int _id(Object? value) {
  final id = value is String ? int.tryParse(value, radix: 10) : value;
  if (id is! int || id <= 0) throw _invalidResponse;
  return id;
}
