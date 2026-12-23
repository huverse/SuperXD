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
          final match = RegExp(r'^(\d{4})[Qq]([1-4])$').firstMatch(value);
          if (match == null) throw _invalid;
          dates.addAll(_season(int.parse(match[1]!), int.parse(match[2]!)));
        case 'date':
          final (first, last) = _bounds(value);
          if (!_isDate(first) || !_isDate(last) || first.compareTo(last) > 0) {
            throw _invalid;
          }
          dates.addAll(['>=$first', '<=$last']);
        case 'rank':
          ranks.addAll(_numericRange(value, _positive));
        case 'score':
          scores.addAll(_numericRange(value, _score));
        case 'nsfw':
          // 兼容旧检索串，分级固定为 false。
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
    if (tag.length > 512 || tag.trim().isEmpty) throw _invalid;
    return AnimeBangumiSearchQuery._(
      sort: _sort(sort),
      tags: List.unmodifiable([tag.trim()]),
    );
  }

  /// 按 id 查详情。兼容 air_weekday 扩展，不识别此字段的服务端另在本机筛选。
  Map<String, Object> toBody() => {
    'keyword': keyword,
    'sort': sort,
    'filter': <String, Object>{
      'type': const [2],
      'nsfw': false,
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
