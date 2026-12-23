import 'dart:collection';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:superxd/domain/campus_clock.dart' show clockMinutes;
import 'package:superxd/gateway/anime/anime_bangumi_query.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';

export 'package:superxd/gateway/anime/anime_bangumi_query.dart';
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

AnimeBangumiSubject _subject(_Json row, {int? weekday, _Json? entry}) {
  final id = _int(row['id']);
  if (id < 1) throw _badResponse;
  final airtime = _map(row['airtime']);
  final time = _first([_map(entry?['airtime'])['time'], entry?['air_time'], airtime['time'], row['air_time']]);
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
  return AnimeBangumiSubject._(
    id: id,
    type: _int(row['subject_type'] ?? row['type'] ?? 2),
    name: _text(row['name']),
    nameCn: _first([row['name_cn'], row['nameCN']]),
    summary: _text(row['summary']),
    image: _image(row),
    tags: List.unmodifiable({
      ..._labels(row['tags']),
      ..._labels(row['metaTags'] ?? row['meta_tags']),
    }),
    aliases: List.unmodifiable({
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

/// 翻页使用上游原始条数，不能用去重和筛选后的列表长度推算偏移。
final class AnimeBangumiPage<T> extends UnmodifiableListView<T> {
  AnimeBangumiPage._(
    super.items,
    this.rawCount,
    this.total,
    int offset,
    int limit,
  ) : nextOffset = offset + rawCount,
      hasMore =
          rawCount > 0 &&
          (total == null ? rawCount >= limit : offset + rawCount < total);

  final int rawCount;
  final int? total;
  final int nextOffset;
  final bool hasMore;
}

List<_Json> _rows(Object? payload) {
  final object = _map(payload);
  final values = payload is List<Object?>
      ? payload
      : object['data'] ?? object['list'];
  if (values is! List<Object?>) throw _badResponse;
  final rows = _maps(values);
  if (rows.length != values.length) throw _badResponse;
  return rows;
}

Map<String, String> _page(int limit, int offset) {
  if (limit <= 0 || limit > 100 || offset < 0) throw _badInput;
  return {'limit': '$limit', 'offset': '$offset'};
}

int _id(int value) => value > 0 ? value : throw _badInput;

final class AnimeBangumiClient {
  AnimeBangumiClient({
    http.Client? client,
    AnimeBeforeRequest? onBeforeRequest,
    String? accessToken,
    String userAgent = 'SuperXD/2.0 (https://github.com/huverse/SuperXD)',
    DateTime Function()? now,
    Duration cacheTtl = const Duration(minutes: 10),
  }) : _http = AnimeGatewayHttp(
         'AnimeBangumi',
         client: client,
         onBeforeRequest: onBeforeRequest,
       ),
       _headers = {
         'Accept': 'application/json',
         'User-Agent': userAgent,
         if (accessToken != null && accessToken.trim().isNotEmpty)
           'Authorization': 'Bearer ${accessToken.trim()}',
       },
       _cache = AnimeTtlCache(
         capacity: 128,
         ttl: cacheTtl,
         maxWeight: 16 * 1024 * 1024,
         now: now,
       );

  final AnimeGatewayHttp _http;
  final Map<String, String> _headers;
  final AnimeTtlCache<(Uri, String?), String> _cache;

  void close() {
    _cache.clear();
    _http.close();
  }

  void cancelPending() => _http.cancelPending();

  // 只缓存通过结构校验的原文，按 UTF-16 大小估重。凭据固定在实例内。
  Future<T> _read<T>(
    String action,
    String path,
    T Function(Object? data) parse, {
    Map<String, String>? params,
    Map<String, Object>? body,
    bool refresh = false,
  }) async {
    final generation = _http.generation;
    _http.checkGeneration(generation);
    final uri = Uri.https(
      path.startsWith('/p1/') ? 'next.bgm.tv' : 'api.bgm.tv',
      path,
      params,
    );
    final encoded = body == null ? null : jsonEncode(body);
    final key = (uri, encoded);
    final hit = refresh ? null : _cache.get(key);
    final raw =
        hit ??
        await _http.send(
          encoded == null ? 'GET' : 'POST',
          uri,
          action: action,
          body: encoded,
          headers: {
            ..._headers,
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

  Future<AnimeBangumiPage<AnimeBangumiSubject>> _subjects({
    required int limit,
    required int offset,
    required Set<int> excludeIds,
    AnimeBangumiSearchQuery? query,
    bool refresh = false,
  }) async {
    final params = _page(limit, offset);
    final weekdays = query?.weekdays ?? const <int>[];
    final seen = <int>{};
    bool include(AnimeBangumiSubject subject) =>
        subject.type == 2 &&
        !subject.nsfw &&
        !excludeIds.contains(subject.id) &&
        (weekdays.isEmpty || weekdays.contains(subject.weekday)) &&
        seen.add(subject.id);

    // v0 无 ID 过滤器。精确定位直接读取详情，不把数字作为关键词提交。
    if (query?.id case final id?) {
      if (offset > 0) return AnimeBangumiPage._([], 0, 1, offset, limit);
      final item = await fetchSubjectDetail(id, refresh: refresh);
      return AnimeBangumiPage._([if (include(item)) item], 1, 1, offset, limit);
    }
    if (query == null) params['type'] = '2';
    return _read(
      query == null ? 'trending' : 'search',
      query == null ? '/p1/trending/subjects' : '/v0/search/subjects',
      (data) {
        final rows = _rows(data);
        final total = _map(data)['total'];
        final items = <AnimeBangumiSubject>[];
        for (final row in rows) {
          final subject = _subject(_map(row['subject'] ?? row));
          if (include(subject)) items.add(subject);
        }
        return AnimeBangumiPage._(
          items,
          rows.length,
          total is int && total >= 0 ? total : null,
          offset,
          limit,
        );
      },
      params: params,
      body: query?.toBody(),
      refresh: refresh,
    );
  }

  Future<AnimeBangumiPage<AnimeBangumiSubject>> searchSubjects(
    AnimeBangumiSearchQuery query, {
    int limit = 20,
    int offset = 0,
    Set<int> excludeIds = const {},
    bool refresh = false,
  }) => _subjects(
    query: query,
    limit: limit,
    offset: offset,
    excludeIds: excludeIds,
    refresh: refresh,
  );

  Future<AnimeBangumiPage<AnimeBangumiSubject>> fetchTrending({
    int limit = 24,
    int offset = 0,
    Set<int> excludeIds = const {},
    bool refresh = false,
  }) => _subjects(limit: limit, offset: offset, excludeIds: excludeIds, refresh: refresh);

  /// 换一批时传上一页的 nextOffset，并把已展示的 ID 放入 excludeIds。
  Future<AnimeBangumiPage<AnimeBangumiSubject>> fetchByTag(
    String tag, {
    int limit = 24,
    int offset = 0,
    String sort = 'heat',
    Set<int> excludeIds = const {},
    bool refresh = false,
  }) => searchSubjects(
    AnimeBangumiSearchQuery.byTag(tag, sort: sort),
    limit: limit,
    offset: offset,
    excludeIds: excludeIds,
    refresh: refresh,
  );

  Future<Map<int, List<AnimeBangumiSubject>>> fetchCurrentCalendar({bool refresh = false}) =>
      _read('calendar', '/p1/calendar', (payload) {
        final days = _map(_map(payload)['data'] ?? payload);
        if (!days.keys.any(
          (key) => const {'1', '2', '3', '4', '5', '6', '7'}.contains(key),
        )) {
          throw _badResponse;
        }
        final calendar = _emptyWeek();
        for (final day in calendar.keys) {
          final seen = <int>{};
          for (final row in _rows(days['$day'] ?? const [])) {
            final item = _subject(_map(row['subject'] ?? row), weekday: day, entry: row);
            if (item.type == 2 && !item.nsfw && seen.add(item.id)) {
              calendar[day]!.add(item);
            }
          }
        }
        return calendar;
      }, refresh: refresh);

  /// 热度以评分人数计，热度或评分相同的条目按 ID 升序。
  Future<Map<int, List<AnimeBangumiSubject>>> fetchSeasonCalendar(
    int year,
    int quarter, {
    int maxPages = 8,
    String sort = 'heat',
    bool refresh = false,
  }) async {
    if (maxPages < 1 ||
        maxPages > 100 ||
        !const {'heat', 'score', 'id'}.contains(sort)) {
      throw _badInput;
    }
    final query = AnimeBangumiSearchQuery.season(year, quarter);
    final generation = _http.generation;
    final week = _emptyWeek();
    final seen = <int>{};
    var offset = 0;
    for (var page = 0; page < maxPages; page++) {
      final result = await searchSubjects(
        query,
        offset: offset,
        limit: 100,
        excludeIds: seen,
        refresh: refresh,
      );
      _http.checkGeneration(generation);
      for (final subject in result) {
        week[subject.weekday]?.add(subject);
        seen.add(subject.id);
      }
      if (!result.hasMore) break;
      offset = result.nextOffset;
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
    return week;
  }

  static Map<int, List<AnimeBangumiSubject>> _emptyWeek() => {
    for (var i = 1; i <= 7; i++) i: [],
  };

  Future<AnimeBangumiSubject> fetchSubjectDetail(int subjectId, {bool refresh = false}) =>
      _read('subject', '/p1/subjects/${_id(subjectId)}', (value) {
        final subject = _subject(_map(value));
        if (subject.id != subjectId) throw _badResponse;
        return subject;
      }, refresh: refresh);

  Future<List<AnimeBangumiCharacter>> fetchSubjectCharacters(int subjectId) =>
      _read(
        'characters',
        '/v0/subjects/${_id(subjectId)}/characters',
        (data) => _characters(_rows(data)),
      );

  Future<AnimeBangumiCharacter> fetchCharacterDetail(int characterId) =>
      _read('character', '/p1/characters/${_id(characterId)}', (data) {
        final item = _character(_map(data));
        if (item.id != characterId) throw _badResponse;
        return item;
      });

  Future<List<AnimeBangumiComment>> fetchCharacterComments(int characterId) =>
      _read(
        'characterComments',
        '/p1/characters/${_id(characterId)}/comments',
        (data) => _comments(_rows(data)),
      );

  Future<List<AnimeBangumiStaff>> fetchSubjectStaff(int subjectId) => _read(
    'staff',
    '/v0/subjects/${_id(subjectId)}/persons',
    (data) => _staff(_rows(data)),
  );

  Future<List<AnimeBangumiComment>> fetchSubjectComments(
    int subjectId, {
    int limit = 20,
    int offset = 0,
  }) => _read(
    'subjectComments',
    '/p1/subjects/${_id(subjectId)}/comments',
    (data) => _comments(_rows(data)),
    params: _page(limit, offset),
  );

  Future<AnimeBangumiPage<AnimeBangumiEpisode>> fetchEpisodes(
    int subjectId, {
    int limit = 100,
    int offset = 0,
    int? type,
  }) => _read(
    'episodes',
    '/v0/episodes',
    (data) {
      final rows = _rows(data);
      final total = _map(data)['total'];
      if (rows.length > limit || rows.any((row) =>
          row.containsKey('subject_id') && _int(row['subject_id']) != subjectId)) {
        throw _badResponse;
      }
      return AnimeBangumiPage._(
        _episodes(rows),
        rows.length,
        total is int && total >= 0 ? total : null,
        offset,
        limit,
      );
    },
    params: {
      'subject_id': '${_id(subjectId)}',
      ..._page(limit, offset),
      if (type != null) 'type': '$type',
    },
  );

  Future<List<AnimeBangumiComment>> fetchEpisodeComments(int episodeId) =>
      _read(
        'episodeComments',
        '/p1/episodes/${_id(episodeId)}/comments',
        (data) => _comments(_rows(data)),
      );

  Future<AnimeBangumiRelationGraph> fetchRelationGraph(int subjectId) async {
    final generation = _http.generation;
    final graph = await _relationGraph(_id(subjectId), (id) {
      _http.checkGeneration(generation);
      return _read('relations', '/v0/subjects/$id/subjects', _rows);
    });
    _http.checkGeneration(generation);
    return graph;
  }
}
