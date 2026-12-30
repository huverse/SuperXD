import 'dart:collection';

/// auto 优先官方 p1，apiFirst 优先自选镜像或官方 v0。
/// [人工决策-2026-12-30 17:31:12] mainlandFirst 按操作优先已核验的大陆线路。
/// official 禁用全部镜像和中继，包括手选、测速和后台任务。
enum AnimeBangumiHostMode { auto, official, apiFirst, mainlandFirst }

/// 只持久化稳定候选标识。空串恢复自动，分页协议另由 AnimeCatalogSource 表示。
abstract final class BangumiCandidate {
  static const next = 'next', api = 'api', builtin = 'builtin', custom = 'custom', edge = 'edge';
  static const lain = 'lain', wsrv = 'wsrv';
  static const apiIds = {next, api, builtin, custom, edge};
  static const coverIds = {lain, wsrv};
}

/// 标明本批实际使用的接口，翻页时不要混用趋势和按热度排序的搜索。
enum AnimeCatalogSource { next, api, mirror }

enum AnimeGatewayError {
  rateLimited,
  quotaExceeded,
  http,
  network,
  timeout,
  tooLarge,
  cancelled,
  invalidResponse,
  invalidInput,
  denied,
}

/// 上层按分类决定是否提供手动加载或重试，不解析服务端原文。
class AnimeCatalogFailure implements Exception {
  const AnimeCatalogFailure(this.code, {this.statusCode, this.retryAfter});

  final AnimeGatewayError code;
  final int? statusCode;
  final Duration? retryAfter;

  String get message => switch (code) {
    AnimeGatewayError.denied => '仅本机模式或联网权限受限',
    AnimeGatewayError.timeout => '连接 Bangumi 超时',
    AnimeGatewayError.rateLimited => switch (retryAfter) {
      final wait? => '请求过于频繁，请在 ${wait.inSeconds} 秒后重试',
      null => '请求过于频繁，请稍后重试',
    },
    AnimeGatewayError.http when statusCode == 403 => '目录访问受限（403）',
    AnimeGatewayError.http => '目录服务暂不可用（HTTP $statusCode）',
    AnimeGatewayError.network => '网络异常，请检查连接',
    AnimeGatewayError.invalidResponse => '暂时无法解析目录',
    AnimeGatewayError.tooLarge => '目录响应过大',
    AnimeGatewayError.quotaExceeded => '服务额度不足',
    AnimeGatewayError.cancelled => '已取消',
    AnimeGatewayError.invalidInput => '查询条件无效',
  };
}

/// 已有内容与局部失败一起返回。触及页数上限时 partial 为真且没有异常。
final class AnimeCatalogCalendar<T> extends UnmodifiableMapView<int, List<T>> {
  AnimeCatalogCalendar(
    Map<int, List<T>> days, {
    required this.source,
    this.partial = false,
    this.failure,
  }) : super({
         for (final entry in days.entries)
           entry.key: List<T>.unmodifiable(entry.value),
       });

  final AnimeCatalogSource source;
  final bool partial;
  final AnimeCatalogFailure? failure;
}

/// 显式的 date、rank、score 区间两端都包含。季度截至下一季首日之前。
/// 不同条件取交集，多标签也取交集。星期列表中命中任意一天即可。
final class AnimeBangumiSearchQuery {
  const AnimeBangumiSearchQuery._({
    this.id,
    this.keyword = '',
    required this.sort,
    this.tags = const [],
    this.weekdays = const [],
    this.airDate = const [],
    this.rank = const [],
    this.score = const [],
  });

  final int? id;
  final String keyword;
  final String sort;
  final List<String> tags;
  final List<int> weekdays;
  final List<String> airDate;
  final List<String> rank;
  final List<String> score;

  factory AnimeBangumiSearchQuery.parse(String raw) {
    if (raw.length > 4096) throw _invalid;
    final keywords = <String>[];
    final tags = <String>{};
    final days = <int>{};
    final dates = <String>[];
    final ranks = <String>[];
    final scores = <String>[];
    int? id;
    var sort = 'heat';
    for (final token in _tokens(raw)) {
      final colon = token.indexOf(':');
      final field = colon > 0 ? token.substring(0, colon).toLowerCase() : '';
      final value = token.substring(colon + 1);
      switch (field) {
        case 'id':
          final next = _positive(value);
          if (id != null && next != id) throw _invalid;
          id = next;
        case 'tag':
          for (final tag in value.split(',')) {
            if (tag.isEmpty || tag.length > 512) throw _invalid;
            tags.add(tag);
          }
        case 'sort':
          sort = _sort(value);
        case 'weekday':
          for (final item in value.split(',')) {
            final day = _positive(item);
            if (day > 7) throw _invalid;
            days.add(day);
          }
        case 'season':
          dates.addAll(_seasonText(value));
        case 'date':
          dates.addAll(_dateRange(value));
        case 'rank':
          ranks.addAll(_numericRange(value, _positive));
        case 'score':
          scores.addAll(_numericRange(value, _score));
        case 'nsfw':
          // 兼容旧检索串，内容分级仅由本机设置决定。
          continue;
        default:
          keywords.add(token);
      }
    }
    return AnimeBangumiSearchQuery._(
      id: id,
      keyword: keywords.join(' '),
      sort: sort,
      tags: List.unmodifiable(tags),
      weekdays: List.unmodifiable(days.toList()..sort()),
      airDate: List.unmodifiable(dates),
      rank: List.unmodifiable(ranks),
      score: List.unmodifiable(scores),
    );
  }

  /// 关键词和标签均按字面值处理。区间沿用文本检索的「下界..上界」格式。
  factory AnimeBangumiSearchQuery.structured({
    int? id,
    String keyword = '',
    String sort = 'heat',
    Iterable<String> tags = const [],
    Iterable<int> weekdays = const [],
    String? season,
    String? date,
    String? rank,
    String? score,
  }) {
    final days = weekdays.toSet().toList()..sort();
    if ((id != null && id <= 0) ||
        keyword.length > 4096 ||
        days.any((d) => d < 1 || d > 7)) {
      throw _invalid;
    }
    final dates = <String>[];
    if (season != null) dates.addAll(_seasonText(season));
    if (date != null) dates.addAll(_dateRange(date));
    return AnimeBangumiSearchQuery._(
      id: id,
      keyword: keyword.trim(),
      sort: _sort(sort),
      tags: _literalTags(tags),
      weekdays: List.unmodifiable(days),
      airDate: List.unmodifiable(dates),
      rank: rank == null
          ? const []
          : List.unmodifiable(_numericRange(rank, _positive)),
      score: score == null
          ? const []
          : List.unmodifiable(_numericRange(score, _score)),
    );
  }

  static List<String> _literalTags(Iterable<String> tags) {
    final result = <String>{};
    var remaining = 4096;
    for (final raw in tags) {
      final tag = raw.trim();
      remaining -= raw.length;
      if (tag.isEmpty || raw.length > 512 || remaining < 0) throw _invalid;
      result.add(tag);
    }
    return List.unmodifiable(result);
  }

  AnimeBangumiSearchQuery withKeyword(String value) {
    if (value.length > 4096) throw _invalid;
    return _copyWith(keyword: value.trim());
  }

  AnimeBangumiSearchQuery withAdditionalTags(Iterable<String> values) =>
      _copyWith(tags: _literalTags(tags.followedBy(values)));

  AnimeBangumiSearchQuery _copyWith({String? keyword, List<String>? tags}) =>
      AnimeBangumiSearchQuery._(
        id: id,
        keyword: keyword ?? this.keyword,
        sort: sort,
        tags: tags ?? this.tags,
        weekdays: weekdays,
        airDate: airDate,
        rank: rank,
        score: score,
      );

  factory AnimeBangumiSearchQuery.season(
    int year,
    int quarter, {
    String sort = 'heat',
  }) => AnimeBangumiSearchQuery._(
    sort: _sort(sort),
    airDate: _season(year, quarter),
  );

  // 标签页传入的标签按字面值使用，保留标签内的空格和冒号。
  factory AnimeBangumiSearchQuery.byTag(String tag, {String sort = 'heat'}) {
    return AnimeBangumiSearchQuery.structured(sort: sort, tags: [tag]);
  }

  /// 按 id 查详情。兼容 air_weekday 扩展，不识别此字段的服务端另在本机筛选。
  Map<String, Object> toBody({bool showNsfw = false}) => {
    'keyword': keyword,
    'sort': sort,
    'filter': <String, Object>{
      'type': const [2],
      'nsfw': showNsfw,
      if (tags.isNotEmpty) 'tag': tags,
      if (weekdays.isNotEmpty) 'air_weekday': weekdays,
      if (airDate.isNotEmpty) 'air_date': airDate,
      if (rank.isNotEmpty) 'rank': rank,
      if (score.isNotEmpty) 'rating': score,
    },
  };

  static const _invalid = FormatException('番剧检索条件无效');
  static final _field = RegExp(
    r'(?:id|tag|sort|weekday|season|date|rank|score|nsfw):',
    caseSensitive: false,
  );

  // 仅在条件内部兼容连写，避免把关键词内部的 id: 等片段识别为指令。
  static Iterable<String> _tokens(String raw) sync* {
    for (final word in raw.trim().split(RegExp(r'\s+'))) {
      var start = 0;
      if (_field.matchAsPrefix(word) != null) {
        for (final match in _field.allMatches(word).skip(1)) {
          yield word.substring(start, match.start);
          start = match.start;
        }
      }
      yield word.substring(start);
    }
  }

  static String _sort(String value) => switch (value.toLowerCase()) {
    'heat' || 'rank' || 'score' || 'match' => value.toLowerCase(),
    _ => throw _invalid,
  };

  static int _positive(String text) {
    final number = int.tryParse(text, radix: 10);
    if (number == null || number < 1 || !RegExp(r'^\d+$').hasMatch(text)) {
      throw _invalid;
    }
    return number;
  }

  static double _score(String text) {
    if (!RegExp(r'^\d+(?:\.\d+)?$').hasMatch(text)) throw _invalid;
    final value = double.parse(text);
    if (value > 10) throw _invalid;
    return value;
  }

  static (String, String) _bounds(String text) {
    final values = text.split('..');
    if (values.length != 2) throw _invalid;
    return (values.first, values.last);
  }

  static List<String> _numericRange(String text, num Function(String) parse) {
    final (first, last) = _bounds(text);
    final lower = first.isEmpty ? null : parse(first);
    final upper = last.isEmpty ? null : parse(last);
    if (lower == null && upper == null) throw _invalid;
    if (lower != null && upper != null && lower > upper) throw _invalid;
    return [if (lower != null) '>=$first', if (upper != null) '<=$last'];
  }

  static bool _isDate(String text) =>
      RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text) &&
      !text.startsWith('0000') &&
      DateTime.tryParse('${text}T00:00:00Z')
              ?.toIso8601String()
              .startsWith(text) ==
          true;

  static List<String> _dateRange(String text) {
    final (first, last) = _bounds(text);
    if (!_isDate(first) || !_isDate(last) || first.compareTo(last) > 0) {
      throw _invalid;
    }
    return ['>=$first', '<=$last'];
  }

  static List<String> _seasonText(String value) {
    final match = RegExp(r'^(\d{4})[Qq]([1-4])$').firstMatch(value);
    if (match == null) throw _invalid;
    return _season(int.parse(match[1]!), int.parse(match[2]!));
  }

  static List<String> _season(int year, int quarter) {
    if (year < 1 ||
        year > 9999 ||
        quarter < 1 ||
        quarter > 4 ||
        (year == 9999 && quarter == 4)) {
      throw _invalid;
    }
    String start(int q) =>
        DateTime.utc(year, q * 3 - 2).toIso8601String().substring(0, 10);
    return List.unmodifiable(['>=${start(quarter)}', '<${start(quarter + 1)}']);
  }
}
