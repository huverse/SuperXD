import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:superxd/domain/anime_catalog.dart';
import 'package:superxd/domain/campus_clock.dart'
    show clockMinutes, campusInstant, formatCampusDate;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';

export 'package:superxd/domain/anime_catalog.dart';
export 'package:superxd/gateway/anime/anime_gateway_http.dart'
    show AnimeGatewayError, AnimeGatewayException;

part 'package:superxd/gateway/anime/anime_bangumi_graph.dart';
part 'package:superxd/gateway/anime/anime_bangumi_people.dart';

typedef _Json = Map<String, dynamic>;

const _badResponse = AnimeGatewayException(AnimeGatewayError.invalidResponse);
const _badInput = AnimeGatewayException(AnimeGatewayError.invalidInput);

_Json _map(Object? value) => value is _Json ? value : const {};
List<_Json> _maps(Object? value) =>
    value is List<Object?> ? value.whereType<_Json>().toList() : const [];
String _text(Object? value) => value is String ? value.trim() : '';
int _int(Object? value) => switch (value) {
  int n => n,
  String s => int.tryParse(s, radix: 10) ?? 0,
  _ => 0,
};

String _first(Iterable<Object?> values) {
  for (final value in values) {
    final text = _text(value);
    if (text.isNotEmpty) return text;
  }
  return '';
}

String _image(_Json row) {
  final images = _map(row['images']);
  return _first([
    images['large'],
    images['common'],
    images['medium'],
    images['small'],
    images['grid'],
    row['image'],
  ]);
}

final class AnimeBangumiSubject {
  const AnimeBangumiSubject._({
    required this.id,
    required this.type,
    required this.name,
    required this.nameCn,
    required this.summary,
    required this.image,
    required this.coverMediumUrl,
    required this.coverLargeUrl,
    required this.tagCounts,
    required this.metaTags,
    required this.tags,
    required this.aliases,
    required this.date,
    required this.weekday,
    required this.airTime,
    required this.rank,
    required this.score,
    required this.votes,
    required this.ratingCounts,
    required this.relation,
    required this.episodes,
    required this.nsfw,
  });

  final int id;
  final int type;
  final String name;
  final String nameCn;
  final String summary;
  final String image;
  final String coverMediumUrl;
  final String coverLargeUrl;
  final Map<String, int> tagCounts;
  final List<String> metaTags;
  final List<String> tags;
  final List<String> aliases;
  final String date;

  /// 1 为星期一，7 为星期日。上游未给放送日且日期不可用时为 0。
  final int weekday;

  /// 上游未给出明确的放送钟点时保持为空，首播日期的零点不能当作更新时间。
  final String? airTime;
  final int rank;
  final double score;
  final int votes;

  /// 从 1 分到 10 分的票数。
  final List<int> ratingCounts;
  final String relation;
  final int episodes;
  final bool nsfw;
  String get title => nameCn.isEmpty ? name : nameCn;
}

int _weekday(Object? explicit, String date) {
  final day = _int(_map(explicit)['id'] ?? explicit);
  if (day >= 1 && day <= 7) return day;
  final parsed = DateTime.tryParse('${date}T00:00:00Z');
  return parsed != null && parsed.toIso8601String().startsWith(date)
      ? parsed.weekday
      : 0;
}

Iterable<String> _labels(Object? values) sync* {
  for (final raw in values is List<Object?> ? values : [values]) {
    final row = _map(raw);
    final name = _first([row['name'], row['v'], raw]);
    if (name.isNotEmpty) yield name;
  }
}

bool _validSubject(_Json row) {
  final id = _int(row['id']);
  final type = _int(
    row['subject_type'] ?? (row.containsKey('type') ? row['type'] : 2),
  );
  return id > 0 &&
      id <= 0x7fffffff &&
      type >= 1 &&
      type <= 6 &&
      (!row.containsKey('nsfw') || row['nsfw'] is bool);
}

AnimeBangumiSubject _subject(_Json row, {int? weekday, _Json? entry}) {
  final id = _int(row['id']);
  final airtime = _map(row['airtime']);
  final time = _first([
    _map(entry?['airtime'])['time'],
    entry?['air_time'],
    airtime['time'],
    row['air_time'],
  ]);
  final date = _first([row['date'], airtime['date'], row['air_date']]);
  final rating = _map(row['rating']);
  final counts = rating['count'];
  final distribution = List<int>.generate(10, (i) {
    final index = counts is List<Object?> && counts.length == 11 ? i + 1 : i;
    final value = counts is List<Object?> && index < counts.length
        ? counts[index]
        : _map(counts)['${i + 1}'];
    final n = _int(value);
    return n > 0 ? n : 0;
  });
  final score = rating['score'];
  final points = score is num
      ? score.toDouble()
      : double.tryParse(_text(score));
  final votes = _int(rating['total']);
  final images = _map(row['images']);
  final metadata = _labels(row['metaTags'] ?? row['meta_tags']).toSet();
  final tagCounts = <String, int>{};
  for (final tag in _maps(row['tags'])) {
    final name = _text(tag['name']);
    final count = _int(tag['count']);
    if (name.isNotEmpty && count > (tagCounts[name] ?? 0)) {
      tagCounts[name] = count;
    }
  }
  return AnimeBangumiSubject._(
    id: id,
    type: _int(row['subject_type'] ?? row['type'] ?? 2),
    name: _text(row['name']),
    nameCn: _first([row['name_cn'], row['nameCN']]),
    summary: _text(row['summary']),
    image: _image(row),
    coverMediumUrl: _first([
      images['medium'],
      images['common'],
      images['small'],
      images['grid'],
    ]),
    coverLargeUrl: _first([images['large'], images['common'], row['image']]),
    tagCounts: Map.unmodifiable(tagCounts),
    metaTags: List.unmodifiable(metadata),
    tags: List.unmodifiable({..._labels(row['tags']), ...metadata}),
    aliases: List.unmodifiable({
      ..._labels(row['aliases']),
      for (final field in _maps(row['infobox']))
        if (field['key'] == '别名') ..._labels(field['values'] ?? field['value']),
    }),
    date: date,
    airTime: clockMinutes(time) == null ? null : time.padLeft(5, '0'),
    weekday:
        weekday ??
        _weekday(
          airtime['weekday'] ?? row['air_weekday'] ?? row['weekday'],
          date,
        ),
    rank: _int(rating['rank'] ?? row['rank']),
    score: points != null && points >= 0 && points <= 10 ? points : 0,
    votes: votes > 0 ? votes : distribution.fold<int>(0, (a, b) => a + b),
    ratingCounts: List.unmodifiable(distribution),
    relation: _text(row['relation']),
    episodes: _int(row['eps'] ?? row['total_episodes'] ?? row['totalEpisodes']),
    nsfw: row['nsfw'] == true,
  );
}

// 仅在容许缺行的目录列表内隔离畸形条目。分集同步等身份敏感操作继续严格校验。
AnimeBangumiSubject? _catalogEntry(Object? raw, {int? weekday}) {
  final row = _map(raw);
  final data = _map(row.containsKey('subject') ? row['subject'] : row);
  if (!_validSubject(data)) return null;
  return _subject(data, weekday: weekday, entry: row);
}

bool _matches(AnimeBangumiSubject item, AnimeBangumiSearchQuery query) {
  if (query.tags.isNotEmpty && !item.tags.toSet().containsAll(query.tags)) {
    return false;
  }
  if (query.keyword.isNotEmpty) {
    final names = [
      item.name,
      item.nameCn,
      ...item.aliases,
    ].join(' ').toLowerCase();
    if (!query.keyword
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .every(names.contains)) {
      return false;
    }
  }
  if (query.airDate.isNotEmpty) {
    final date = item.date;
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date) ||
        DateTime.tryParse('${date}T00:00:00Z')
                ?.toIso8601String()
                .startsWith(date) !=
            true) {
      return false;
    }
    for (final bound in query.airDate) {
      final matches = switch (bound.substring(0, 2)) {
        '>=' => date.compareTo(bound.substring(2)) >= 0,
        '<=' => date.compareTo(bound.substring(2)) <= 0,
        _ => date.compareTo(bound.substring(1)) < 0,
      };
      if (!matches) return false;
    }
  }
  bool within(num value, List<String> bounds) =>
      bounds.isEmpty ||
      value > 0 &&
          bounds.every((bound) {
            final endpoint = num.parse(bound.substring(2));
            return bound.startsWith('>=')
                ? value >= endpoint
                : value <= endpoint;
          });
  return within(item.rank, query.rank) && within(item.score, query.score);
}

/// 翻页使用上游原始条数，不能用去重和筛选后的列表长度推算偏移。
final class AnimeBangumiPage<T> extends UnmodifiableListView<T> {
  AnimeBangumiPage._(
    super.items,
    this.rawCount,
    this.total,
    int offset,
    int limit, {
    this.source = AnimeCatalogSource.api,
  }) : nextOffset = offset + rawCount,
       hasMore =
           rawCount > 0 &&
           (total == null ? rawCount >= limit : offset + rawCount < total);

  final AnimeCatalogSource source;
  final int rawCount;
  final int? total;
  final int nextOffset;
  final bool hasMore;
}

List<Object?> _rawRows(Object? payload) {
  final object = _map(payload);
  final values = payload is List<Object?>
      ? payload
      : object['data'] ?? object['list'];
  if (values is! List<Object?>) throw _badResponse;
  return values;
}

List<_Json> _rows(Object? payload) {
  final values = _rawRows(payload);
  final rows = _maps(values);
  if (rows.length != values.length) throw _badResponse;
  return rows;
}

Map<String, String> _page(int limit, int offset) {
  if (limit <= 0 || limit > 100 || offset < 0) throw _badInput;
  return {'limit': '$limit', 'offset': '$offset'};
}

int _id(int value) => value > 0 ? value : throw _badInput;

// [人工决策-2026-12-24 21:00:00] 公开目录可经自选、第一方边缘和内置镜像回退。
// 仅官方模式不走镜像。镜像一律不带认证，账号授权与同步始终由独立客户端直连。
const _edgeMirror = String.fromEnvironment('SUPERXD_ANIME_BANGUMI_MIRROR');
const _next = 'https://next.bgm.tv';
const _api = 'https://api.bgm.tv';
const _publicMirror = 'https://api.bgmapi.com';

enum _Endpoint { discovery, v0Only, detail, comments }

bool _supportsP1(String base) =>
    base != _api && Uri.parse(base).host != 'api.bgmapi.com';

final class _Route {
  const _Route(this.base, this.timeout);
  final String base;
  final Duration timeout;
  AnimeCatalogSource get source => switch (base) {
    _next => AnimeCatalogSource.next,
    _api => AnimeCatalogSource.api,
    _ => AnimeCatalogSource.mirror,
  };

  String get detailVersion => _supportsP1(base) ? 'p1' : 'v0';
}

final class AnimeBangumiClient {
  /// 离线回放可为已有的单站样本补充其他站点的响应。真实传输始终使用 publicOnly。
  @visibleForTesting
  static http.Client Function(http.Client)? wrapReplayClient;

  AnimeBangumiClient({
    http.Client? client,
    AnimeBeforeRequest? onBeforeRequest,
    String? accessToken,
    this._hostMode = AnimeBangumiHostMode.auto,
    this._showNsfw = false,
    String mirror = '',
    String userAgent = 'SuperXD/2.0 (https://github.com/huverse/SuperXD)',
    DateTime Function()? now,
    Duration cacheTtl = const Duration(minutes: 10),
  }) : _mirror = validateMirror(mirror),
       _now = now ?? DateTime.now,
       _http = AnimeGatewayHttp(
         'AnimeBangumi',
         client: client == null
             ? null
             : wrapReplayClient?.call(client) ?? client,
         onBeforeRequest: onBeforeRequest,
       ),
       _headers = {'Accept': 'application/json', 'User-Agent': userAgent},
       _authorization = accessToken == null || accessToken.trim().isEmpty
           ? null
           : 'Bearer ${accessToken.trim()}',
       _cache = AnimeTtlCache(
         capacity: 128,
         ttl: cacheTtl,
         maxWeight: 16 * 1024 * 1024,
         now: now,
       );

  final AnimeGatewayHttp _http;
  final DateTime Function() _now;
  final Map<String, String> _headers;
  final String? _authorization;
  final AnimeTtlCache<(Uri, String?), String> _cache;
  AnimeBangumiHostMode _hostMode;
  bool _showNsfw;
  String _mirror;
  String? _preferred;
  String? _preferredComments;
  static const _probe = Duration(seconds: 6);
  static const _timeout = Duration(seconds: 15);
  static final _edge = _configuredEdge();

  static String _configuredEdge() {
    try {
      return validateMirror(_edgeMirror);
    } on AnimeGatewayException catch (error, stack) {
      // 可选构建参数无效时不向该地址发请求，官方目录仍可使用。
      campusLog(
        '[AnimeBangumi] action=configure_edge errorType=${error.code.name}\n$stack',
      );
      return '';
    }
  }

  // [人工决策-2026-12-24 17:20:00] 搜索请求和目录、详情、关联使用同一个本机分级开关。
  bool visible(AnimeBangumiSubject subject) => _showNsfw || !subject.nsfw;

  /// 公开镜像可挂在子路径下，地址长度与设备偏好保持一致。
  static String validateMirror(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return '';
    final uri = animePublicUri(text);
    if (uri == null || uri.hasQuery) throw _badInput;
    final normalized = uri.toString().replaceFirst(RegExp(r'/+$'), '');
    if (normalized.length > 512) throw _badInput;
    return normalized;
  }

  void configure({
    required AnimeBangumiHostMode hostMode,
    required String mirror,
    bool showNsfw = false,
  }) {
    final next = validateMirror(mirror);
    if (_hostMode == hostMode && _mirror == next && _showNsfw == showNsfw) {
      return;
    }
    cancelPending();
    _cache.clear();
    _hostMode = hostMode;
    _showNsfw = showNsfw;
    _mirror = next;
    _preferred = null;
    _preferredComments = null;
  }

  List<String> _routes(_Endpoint endpoint, AnimeCatalogSource? pageSource) {
    final mirrors = _hostMode != AnimeBangumiHostMode.official;
    final custom = mirrors && _mirror.isNotEmpty;
    final comments = endpoint == _Endpoint.comments;
    final p1 = endpoint != _Endpoint.v0Only;
    // 已有凭据的详情仍先问官方 p1；只有公开副本可转交镜像。
    final apiFirst =
        _hostMode == AnimeBangumiHostMode.apiFirst &&
        !comments &&
        !(endpoint == _Endpoint.detail && _authorization != null);
    final bases = <String>{
      if (apiFirst && custom) _mirror,
      if (apiFirst) _api,
      if (p1) _next,
      if (!comments) _api,
      if (custom) _mirror,
      if (mirrors && _edge.isNotEmpty) _edge,
      if (mirrors && !comments) _publicMirror,
    };
    // 趋势与热度搜索的偏移不可混用，后续页只切同协议的入口。
    if (comments || pageSource == AnimeCatalogSource.next) {
      bases.removeWhere((base) => !_supportsP1(base));
    } else if (pageSource != null) {
      bases.remove(_next);
    }
    final preferred = comments ? _preferredComments : _preferred;
    return [
      if (preferred != null && bases.remove(preferred)) preferred,
      ...bases,
    ];
  }

  /// 每个入口只试一次。解析、权限、取消与限流错误直接返回，不把它们当作线路不可达。
  Future<T> _select<T>(
    _Endpoint endpoint,
    Future<T> Function(_Route) fetch, {
    AnimeCatalogSource? pageSource,
    Duration? budget,
  }) async {
    final generation = _http.generation;
    final routes = _routes(endpoint, pageSource);
    final elapsed = Stopwatch()..start();
    for (final (index, base) in routes.indexed) {
      final last = index == routes.length - 1;
      final remaining = budget == null ? _timeout : budget - elapsed.elapsed;
      if (remaining <= Duration.zero) {
        throw const AnimeGatewayException(AnimeGatewayError.timeout);
      }
      final cap = last ? _timeout : _probe;
      final route = _Route(base, remaining < cap ? remaining : cap);
      try {
        final result = await fetch(route);
        _http.checkGeneration(generation);
        // 仅故障切换会改变偏好，普通 v0 查询成功不改变首页的 p1 优先级。
        if (index > 0) {
          if (endpoint == _Endpoint.comments) {
            _preferredComments = base;
          } else {
            _preferred = base;
          }
        }
        return result;
      } on AnimeGatewayException catch (error, stack) {
        _http.checkGeneration(generation);
        if (last ||
            !const {
              AnimeGatewayError.network,
              AnimeGatewayError.timeout,
              AnimeGatewayError.http,
            }.contains(error.code)) {
          rethrow;
        }
        campusLog(
          '[AnimeBangumi] action=fallback source=${route.source.name} errorType=${error.code.name}\n$stack',
        );
      }
    }
    throw _badInput;
  }

  void close() {
    _cache.clear();
    _http.close();
  }

  void cancelPending() => _http.cancelPending();
  void cancelAutomatic() => _http.cancelAutomatic();

  // 只缓存通过结构校验的原文，按 UTF-16 大小估重。凭据固定在实例内。
  Future<T> _read<T>(
    _Route route,
    String action,
    String path,
    T Function(Object? data) parse, {
    Map<String, String>? params,
    Map<String, Object>? body,
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
  }) async {
    final generation = _http.generation;
    _http.checkGeneration(generation);
    final uri = Uri.parse('${route.base}$path')
        .replace(queryParameters: params);
    final encoded = body == null ? null : jsonEncode(body);
    final key = (uri, encoded);
    final hit = refresh ? null : _cache.get(key);
    if (hit != null && cancel != null) await _checkCachedCancellation(cancel);
    final raw =
        hit ??
        await _http.send(
          encoded == null ? 'GET' : 'POST',
          uri,
          action: action,
          body: encoded,
          cancel: cancel,
          allowed: allowed,
          timeout: route.timeout,
          beforeSend: (target, _) {
            // 仅接受同一公开接口的规范化跳转。跨站、换接口只能通过路由表。
            if (target.origin != uri.origin ||
                target.path != uri.path && target.path != '${uri.path}/') {
              throw const AnimeGatewayException(AnimeGatewayError.http);
            }
            return const {};
          },
          headers: {
            ..._headers,
            if (route.source != AnimeCatalogSource.mirror)
              'Authorization': ?_authorization,
            if (encoded != null)
              'Content-Type': 'application/json; charset=utf-8',
          },
        );
    _http.checkGeneration(generation);
    try {
      final result = parse(jsonDecode(raw));
      if (hit == null) {
        _cache.put(key, raw, weight: (raw.length + (encoded?.length ?? 0)) * 2);
      }
      return result;
    } on FormatException {
      throw _badResponse;
    }
  }

  static Future<void> _checkCachedCancellation(Future<void> cancel) async {
    var stopped = false;
    unawaited(
      cancel.then<void>(
        (_) {
          stopped = true;
        },
        onError: (Object _) {
          stopped = true;
        },
      ),
    );
    await Future<void>.value();
    if (stopped) throw const AnimeGatewayException(AnimeGatewayError.cancelled);
  }

  Future<AnimeBangumiPage<AnimeBangumiSubject>> _subjects({
    required int limit,
    required int offset,
    required Set<int> excludeIds,
    AnimeCatalogSource? pageSource,
    AnimeBangumiSearchQuery? query,
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
    Duration? budget,
  }) async {
    final params = _page(limit, offset);
    final weekdays = query?.weekdays ?? const <int>[];
    final seen = <int>{};
    bool include(AnimeBangumiSubject subject) =>
        subject.type == 2 &&
        visible(subject) &&
        !excludeIds.contains(subject.id) &&
        (weekdays.isEmpty || weekdays.contains(subject.weekday)) &&
        seen.add(subject.id);

    // v0 没有 ID 过滤器。查详情后逐一核对同时指定的条件，缺少判定依据时不命中。
    if (query?.id case final id?) {
      if (offset > 0) {
        return AnimeBangumiPage._(
          [],
          0,
          1,
          offset,
          limit,
          source: AnimeCatalogSource.next,
        );
      }
      final (item, source) = await _subjectDetail(
        id,
        refresh: refresh,
        cancel: cancel,
        allowed: allowed,
      );
      return AnimeBangumiPage._(
        [if (include(item) && _matches(item, query!)) item],
        1,
        1,
        offset,
        limit,
        source: source,
      );
    }
    return _select(
      query == null ? _Endpoint.discovery : _Endpoint.v0Only,
      (route) {
        final trending =
            query == null &&
            (route.base == _next || pageSource == AnimeCatalogSource.next);
        final source = trending ? AnimeCatalogSource.next : route.source;
        return _read(
          route,
          trending ? 'trending' : 'search',
          trending ? '/p1/trending/subjects' : '/v0/search/subjects',
          (data) {
            final rows = _rawRows(data);
            final total = _map(data)['total'];
            final items = <AnimeBangumiSubject>[];
            var valid = 0;
            for (final row in rows) {
              final item = _catalogEntry(row);
              if (item == null) continue;
              valid++;
              if (include(item)) items.add(item);
            }
            if (rows.isNotEmpty && valid == 0) throw _badResponse;
            return AnimeBangumiPage._(
              items,
              rows.length,
              total is int && total >= 0 ? total : null,
              offset,
              limit,
              source: source,
            );
          },
          params: trending ? {...params, 'type': '2'} : params,
          body: trending
              ? null
              : (query ?? _recent()).toBody(showNsfw: _showNsfw),
          refresh: refresh,
          cancel: cancel,
          allowed: allowed,
        );
      },
      pageSource: pageSource,
      budget: budget,
    );
  }

  Future<AnimeBangumiPage<AnimeBangumiSubject>> searchSubjects(
    AnimeBangumiSearchQuery query, {
    int limit = 20,
    int offset = 0,
    Set<int> excludeIds = const {},
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
  }) => _subjects(
    query: query,
    limit: limit,
    offset: offset,
    excludeIds: excludeIds,
    refresh: refresh,
    cancel: cancel,
    allowed: allowed,
  );

  // 热门替代页只搜最近半年已开播的动画，按校园日界截断，月末向前钳位。
  AnimeBangumiSearchQuery _recent() {
    final today = campusInstant(_now());
    final last = DateTime.utc(today.year, today.month - 5, 0);
    final first = DateTime.utc(
      last.year,
      last.month,
      today.day.clamp(1, last.day),
    );
    return AnimeBangumiSearchQuery.structured(
      date: '${formatCampusDate(first)}..${formatCampusDate(today)}',
    );
  }

  Future<AnimeBangumiPage<AnimeBangumiSubject>> fetchTrending({
    int limit = 24,
    int offset = 0,
    Set<int> excludeIds = const {},
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
    AnimeCatalogSource? source,
  }) {
    return _subjects(
      limit: limit,
      offset: offset,
      excludeIds: excludeIds,
      refresh: refresh,
      cancel: cancel,
      allowed: allowed,
      pageSource: offset > 0 ? source : null,
    );
  }

  /// 换一批时传上一页的 nextOffset，并把已展示的 ID 放入 excludeIds。
  Future<AnimeBangumiPage<AnimeBangumiSubject>> fetchByTag(
    String tag, {
    int limit = 24,
    int offset = 0,
    String sort = 'heat',
    Set<int> excludeIds = const {},
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
  }) => searchSubjects(
    AnimeBangumiSearchQuery.byTag(tag, sort: sort),
    limit: limit,
    offset: offset,
    excludeIds: excludeIds,
    refresh: refresh,
    cancel: cancel,
    allowed: allowed,
  );

  Future<AnimeCatalogCalendar<AnimeBangumiSubject>> fetchCurrentCalendar({
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
  }) => _select(
    _Endpoint.discovery,
    (route) => _read(
      route,
      'calendar',
      route.base == _next ? '/p1/calendar' : '/calendar',
      (payload) => _calendar(payload, route.source),
      refresh: refresh,
      cancel: cancel,
      allowed: allowed,
    ),
  );

  AnimeCatalogCalendar<AnimeBangumiSubject> _calendar(
    Object? payload,
    AnimeCatalogSource source,
  ) {
    final data = _map(payload)['data'] ?? payload;
    final week = _emptyWeek();
    final seen = <(int, int)>{};
    var malformed = false;
    var valid = false;
    void add(int day, Object? entries) {
      if (day < 1 || day > 7 || entries is! List<Object?>) {
        malformed = true;
        return;
      }
      for (final row in entries) {
        final item = _catalogEntry(row, weekday: day);
        if (item == null) {
          malformed = true;
          continue;
        }
        valid = true;
        if (item.type == 2 && visible(item) && seen.add((day, item.id))) {
          week[day]!.add(item);
        }
      }
    }

    if (source == AnimeCatalogSource.next) {
      final days = _map(data);
      if (!week.keys.any((day) => days.containsKey('$day'))) throw _badResponse;
      for (final day in week.keys) {
        if (days.containsKey('$day')) add(day, days['$day']);
      }
    } else {
      if (data is! List<Object?>) throw _badResponse;
      for (final raw in data) {
        final row = _map(raw);
        add(_int(_map(row['weekday'])['id']), row['items']);
      }
    }
    if (malformed && !valid) throw _badResponse;
    return AnimeCatalogCalendar(week, source: source);
  }

  /// 热度以评分人数计，热度或评分相同的条目按 ID 升序。整轮共享一次预算。
  Future<AnimeCatalogCalendar<AnimeBangumiSubject>> fetchSeasonCalendar(
    int year,
    int quarter, {
    int maxPages = 8,
    String sort = 'heat',
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
    Duration budget = const Duration(seconds: 30),
  }) async {
    if (maxPages < 1 ||
        maxPages > 100 ||
        !const {'heat', 'score', 'id'}.contains(sort)) {
      throw _badInput;
    }
    final query = AnimeBangumiSearchQuery.season(year, quarter);
    final generation = _http.generation;
    final elapsed = Stopwatch()..start();
    final week = _emptyWeek();
    final seen = <int>{};
    var offset = 0;
    var partial = false;
    var source = AnimeCatalogSource.api;
    AnimeCatalogFailure? failure;
    for (var page = 0; page < maxPages; page++) {
      try {
        final remaining = budget - elapsed.elapsed;
        if (remaining <= Duration.zero) {
          throw const AnimeGatewayException(AnimeGatewayError.timeout);
        }
        final result = await _subjects(
          query: query,
          offset: offset,
          limit: 100,
          excludeIds: seen,
          refresh: refresh,
          cancel: cancel,
          allowed: allowed,
          budget: remaining,
        );
        _http.checkGeneration(generation);
        source = result.source;
        for (final subject in result) {
          week[subject.weekday]?.add(subject);
          seen.add(subject.id);
        }
        partial = result.hasMore;
        if (!partial) break;
        offset = result.nextOffset;
      } on AnimeGatewayException catch (error, stack) {
        if (error.code == AnimeGatewayError.cancelled ||
            error.code == AnimeGatewayError.denied ||
            !week.values.any((day) => day.isNotEmpty)) {
          rethrow;
        }
        campusLog(
          '[AnimeBangumi] action=season page=$page errorType=${error.code.name}\n$stack',
        );
        failure = error;
        partial = true;
        break;
      }
    }
    for (final day in week.values) {
      day.sort((a, b) {
        final order = switch (sort) {
          'score' => b.score.compareTo(a.score),
          'heat' => b.votes.compareTo(a.votes),
          _ => 0,
        };
        return order != 0 ? order : a.id.compareTo(b.id);
      });
    }
    return AnimeCatalogCalendar(
      week,
      source: source,
      partial: partial,
      failure: failure,
    );
  }

  static Map<int, List<AnimeBangumiSubject>> _emptyWeek() => {
    for (var i = 1; i <= 7; i++) i: [],
  };

  Future<AnimeBangumiSubject> fetchSubjectDetail(
    int subjectId, {
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
  }) async => (await _subjectDetail(
    subjectId,
    refresh: refresh,
    cancel: cancel,
    allowed: allowed,
  )).$1;

  Future<(AnimeBangumiSubject, AnimeCatalogSource)> _subjectDetail(
    int subjectId, {
    required bool refresh,
    Future<void>? cancel,
    bool Function()? allowed,
  }) => _select(
    _Endpoint.detail,
    (route) => _read(
      route,
      'subject',
      '/${route.detailVersion}/subjects/${_id(subjectId)}',
      (value) {
        final row = _map(value);
        if (!_validSubject(row) || _int(row['id']) != subjectId) {
          throw _badResponse;
        }
        return (_subject(row), route.source);
      },
      refresh: refresh,
      cancel: cancel,
      allowed: allowed,
    ),
  );

  Future<T> _list<T>(
    String action,
    String path,
    T Function(List<_Json>) parse, {
    Map<String, String>? params,
  }) => _select(
    path.startsWith('/p1/') ? _Endpoint.comments : _Endpoint.v0Only,
    (route) => _read(
      route,
      action,
      path,
      (data) => parse(_rows(data)),
      params: params,
    ),
  );

  Future<List<AnimeBangumiCharacter>> fetchSubjectCharacters(int subjectId) =>
      _list(
        'characters',
        '/v0/subjects/${_id(subjectId)}/characters',
        _characters,
      );

  Future<AnimeBangumiCharacter> fetchCharacterDetail(int characterId) =>
      _select(
        _Endpoint.detail,
        (route) => _read(
          route,
          'character',
          '/${route.detailVersion}/characters/${_id(characterId)}',
          (data) {
            final item = _character(_map(data));
            if (item.id != characterId) throw _badResponse;
            return item;
          },
        ),
      );

  Future<List<AnimeBangumiComment>> fetchCharacterComments(int characterId) =>
      _list(
        'characterComments',
        '/p1/characters/${_id(characterId)}/comments',
        _comments,
      );

  Future<List<AnimeBangumiStaff>> fetchSubjectStaff(int subjectId) =>
      _list('staff', '/v0/subjects/${_id(subjectId)}/persons', _staff);

  Future<List<AnimeBangumiComment>> fetchSubjectComments(
    int subjectId, {
    int limit = 20,
    int offset = 0,
  }) => _list(
    'subjectComments',
    '/p1/subjects/${_id(subjectId)}/comments',
    _comments,
    params: _page(limit, offset),
  );

  Future<AnimeBangumiPage<AnimeBangumiEpisode>> fetchEpisodes(
    int subjectId, {
    int limit = 100,
    int offset = 0,
    int? type,
    bool Function()? allowed,
  }) => _select(
    _Endpoint.v0Only,
    (route) => _read(
      route,
      'episodes',
      '/v0/episodes',
      (data) {
        final rows = _rows(data);
        final total = _map(data)['total'];
        if (rows.length > limit ||
            rows.any(
              (row) =>
                  row.containsKey('subject_id') &&
                  _int(row['subject_id']) != subjectId,
            )) {
          throw _badResponse;
        }
        return AnimeBangumiPage._(
          _episodes(rows),
          rows.length,
          total is int && total >= 0 ? total : null,
          offset,
          limit,
          source: route.source,
        );
      },
      params: {
        'subject_id': '${_id(subjectId)}',
        ..._page(limit, offset),
        if (type != null) 'type': '$type',
      },
      allowed: allowed,
    ),
  );

  Future<List<AnimeBangumiComment>> fetchEpisodeComments(int episodeId) =>
      _list(
        'episodeComments',
        '/p1/episodes/${_id(episodeId)}/comments',
        _comments,
      );

  Future<AnimeBangumiRelationGraph> fetchRelationGraph(int subjectId) async {
    final generation = _http.generation;
    final graph = await _relationGraph(_id(subjectId), (id) {
      _http.checkGeneration(generation);
      return _list('relations', '/v0/subjects/$id/subjects', (rows) => rows);
    });
    _http.checkGeneration(generation);
    return graph;
  }
}
