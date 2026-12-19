import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_text_normalize.dart';

enum MangaQueryField {
  any,
  title,
  author,
  artist,
  genre,
  source,
  notes,
  status,
  unread,
  chapters,
  read,
  score,
}

/// 外层取并集，组内取交集。数据库按同一份条件在分页之前筛选。
final class MangaQuery {
  MangaQuery._(List<List<MangaQueryTerm>> groups)
    : groups = List.unmodifiable(groups.map(List<MangaQueryTerm>.unmodifiable));

  final List<List<MangaQueryTerm>> groups;

  bool matches(MangaLibraryEntry entry) =>
      groups.isEmpty || groups.any((group) => group.every((t) => t.matches(entry)));

  // 限制下推到数据库的绑定参数数目和表达式深度。语法不完整时整句作为关键词。
  factory MangaQuery.parse(String input) {
    final text = normalizeMangaSearchText(input);
    if (text.isEmpty) return MangaQuery._([]);
    MangaQuery literal() => MangaQuery._([
      [MangaQueryTerm._(MangaQueryField.any, text, false)],
    ]);
    if (text.length > 4096) return literal();

    final groups = <List<MangaQueryTerm>>[[]];
    var needsTerm = true;
    var negate = false;
    var count = 0;
    var offset = 0;
    while (offset < text.length) {
      final token = _token.matchAsPrefix(text, offset);
      if (token == null) return literal();
      offset = token.end;
      final raw = token[1]!;
      switch (raw) {
        case 'or' || '||' || 'and' || '&&':
          if (needsTerm) return literal();
          if (raw == 'or' || raw == '||') groups.add([]);
          needsTerm = true;
        case 'not' || '-' || '-not':
          negate = !negate;
          needsTerm = true;
        default:
          if (++count > 48) return literal();
          final excluded = raw.startsWith('-');
          final term = _parseTerm(excluded ? raw.substring(1) : raw, negate != excluded);
          if (term == null) return literal();
          groups.last.add(term);
          needsTerm = false;
          negate = false;
      }
    }
    return needsTerm ? literal() : MangaQuery._(groups);
  }
}

// 双引号、单引号、直角引号内保留空格和逻辑运算符。
final _token = RegExp(r'''(-?(?:[a-z]+:)?(?:"[^"]*"|'[^']*'|「[^」]*」)|[^\s"「」]+)(?:\s+|$)''');
final _numeric = RegExp(r'^(unread|chapters|read|score):?(>=|<=|!=|=|>|<)?(-?[0-9]+(?:\.[0-9]+)?)$');

const _fields = {
  'title': MangaQueryField.title,
  'author': MangaQueryField.author,
  'artist': MangaQueryField.artist,
  'genre': MangaQueryField.genre,
  'tag': MangaQueryField.genre,
  'source': MangaQueryField.source,
  'notes': MangaQueryField.notes,
  'status': MangaQueryField.status,
};

const _numericFields = {
  'unread': MangaQueryField.unread,
  'chapters': MangaQueryField.chapters,
  'read': MangaQueryField.read,
  'score': MangaQueryField.score,
};

final _statuses = {
  for (final status in MangaStatus.values) status.name.toLowerCase(): status,
  '未知': MangaStatus.unknown,
  '连载': MangaStatus.ongoing,
  '连载中': MangaStatus.ongoing,
  '完结': MangaStatus.completed,
  '已完结': MangaStatus.completed,
  '授权': MangaStatus.licensed,
  '出版完结': MangaStatus.publishingFinished,
  '取消': MangaStatus.cancelled,
  '休刊': MangaStatus.onHiatus,
  '停更': MangaStatus.dropped,
  '即将连载': MangaStatus.upcoming,
};

MangaQueryTerm? _parseTerm(String raw, bool negated) {
  final numeric = _numeric.firstMatch(raw);
  if (numeric != null && (numeric[2] != null || raw.contains(':'))) {
    final number = num.tryParse(numeric[3]!);
    if (number == null || !number.isFinite) return null;
    return MangaQueryTerm._(_numericFields[numeric[1]]!, numeric[3]!, negated, number, numeric[2] ?? '=');
  }

  final colon = raw.indexOf(':');
  final qualified = colon >= 0 && !_quoted(raw);
  final field = qualified ? _fields[raw.substring(0, colon)] : MangaQueryField.any;
  var value = qualified ? raw.substring(colon + 1) : raw;
  if (_quoted(value)) {
    if (value.length < 2 || !value.endsWith(value.startsWith('「') ? '」' : value[0])) return null;
    value = value.substring(1, value.length - 1);
  }
  if (value.isEmpty || field == null) return null;
  if (field == MangaQueryField.status) {
    final status = _statuses[value]?.index ?? int.tryParse(value, radix: 10);
    return status == null ? null : MangaQueryTerm._(field, value, negated, status);
  }
  return MangaQueryTerm._(field, value, negated);
}

bool _quoted(String text) => text.startsWith('"') || text.startsWith("'") || text.startsWith('「');

final class MangaQueryTerm {
  const MangaQueryTerm._(this.field, this.text, this.negated, [this.number, this.comparator = '=']);

  final MangaQueryField field;
  final String text;
  final bool negated;
  final num? number;
  final String comparator;

  bool get isLocalSource =>
      field == MangaQueryField.source && (text == '本地' || text == 'local' || text == '0');

  bool matches(MangaLibraryEntry entry) {
    bool contains(String? value) => value != null && mangaSearchIndexText([value]).contains(text);
    bool title() => contains(entry.title) || entry.altTitles.any(contains);
    final matches = switch (field) {
      MangaQueryField.any =>
        title() ||
            contains(entry.author) ||
            contains(entry.artist) ||
            entry.genre.any(contains) ||
            contains(entry.sourceName) ||
            contains(entry.notes),
      MangaQueryField.title => title(),
      MangaQueryField.author => contains(entry.author),
      MangaQueryField.artist => contains(entry.artist),
      MangaQueryField.genre => entry.genre.any(contains),
      MangaQueryField.source => isLocalSource ? entry.source.isLocal : contains(entry.sourceName),
      MangaQueryField.notes => contains(entry.notes),
      MangaQueryField.status => entry.status == number,
      MangaQueryField.unread => _compare(entry.unreadCount),
      MangaQueryField.chapters => _compare(entry.totalCount),
      MangaQueryField.read => _compare(entry.readCount),
      MangaQueryField.score => _compare(entry.trackerMean),
    };
    return matches != negated;
  }

  bool _compare(num value) => switch (comparator) {
    '>=' => value >= number!,
    '<=' => value <= number!,
    '<' => value < number!,
    '>' => value > number!,
    '!=' => value != number,
    _ => value == number,
  };
}
