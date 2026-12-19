// 依 Mihon e4329370 (Apache-2.0) 的章号语义独立实现，另识别中文卷章。
import 'package:superxd/domain/manga_library_models.dart';

final _spaces = RegExp(r'[\s_]+');
final _separator = RegExp(r'^[\s_.:：—-]+');
final _fullWidth = RegExp(r'[！-～]');
final _chineseNumber = RegExp(r'第\s*([零〇一二两三四五六七八九十百千]{1,16})\s*([卷季章话話回])');

String _halfWidth(String text) =>
    text.replaceAllMapped(_fullWidth, (match) => String.fromCharCode(match[0]!.codeUnitAt(0) - 0xfee0));

String _normalize(String text) => _halfWidth(text).replaceAll(_spaces, ' ').trim();

/// 去掉重复书名和文件名分隔符。只处理显示名，文件身份仍用原名。
String normalizeChapterTitle(String name, {String mangaTitle = ''}) {
  final text = _normalize(name);
  final title = _normalize(mangaTitle);
  if (title.isEmpty || !text.toLowerCase().startsWith(title.toLowerCase())) {
    return text;
  }
  final suffix = text.substring(title.length).replaceFirst(_separator, '');
  return suffix.isEmpty ? text : suffix;
}

String _convertNumber(Match match) {
  var total = 0;
  var digits = 0;
  for (final char in match[1]!.split('')) {
    final unit = const {'十': 10, '百': 100, '千': 1000}[char];
    if (unit == null) {
      final digit = switch (char) {
        '两' => 2,
        '〇' => 0,
        _ => '零一二三四五六七八九'.indexOf(char),
      };
      digits = digits * 10 + digit;
    } else {
      total += (digits == 0 ? 1 : digits) * unit;
      digits = 0;
    }
  }
  return '第${total + digits}${match[2]}';
}

const _decimal = r'\d+(?:[.,]\d+)?';
final _volume = RegExp(
  r'\b(?:(?:vol(?:ume)?|season)[. -]*|[vs]\.?)'
  '($_decimal)'
  r'|第\s*'
  '($_decimal)'
  r'\s*[卷季]',
);
final _part = RegExp(r'\bpart\.? *(\d+|i{1,3}|iv|vi{0,3}|ix|x)\b');
final _version = RegExp(r'\bver(?:sion)?[. -]*\d+(?:[.,]\d+)?');
final _chapter = RegExp(r'(?:\b(?:ch(?:ap(?:ter)?)?|ep(?:isode)?)[.,: -]*|[#第]\s*)(?=\d)');
final _number = RegExp(r'(\d+(?:[.,-]\d+)?)(?:[.,-]?([a-i])\b|[., -]?(extra|special|omake))?');

final _scanlatorTags = RegExp(r'^(?:\[[^\]]+\][\s_]*)+');
final _bookTitle = RegExp(r'^(?:《([^》]+)》|【([^】]+)】)');
final _chapterStart = RegExp(
  '${_volume.pattern}|${_chapter.pattern}|${_chineseNumber.pattern}',
  caseSensitive: false,
);
final _trailingNumber = RegExp(r'(?:^|[\s—-])(\d+(?:[.,]\d+)?)$');
final _titleEnd = RegExp(r'[\s_.:：—-]+$');

/// 仅对识别用的副本转半角，按原文切分，保留书名标点、卷号和章号前导零。
({String title, String chapter}) splitMangaFileName(String fileName) {
  var stem = fileName.trim();
  final dot = stem.lastIndexOf('.');
  if (dot > 0) {
    final suffix = stem.substring(dot).toLowerCase();
    if (suffix == '.bin' || mangaArchiveExtensions.contains(suffix)) {
      stem = stem.substring(0, dot).trimRight();
    }
  }
  stem = stem.replaceFirst(_scanlatorTags, '');
  final book = _bookTitle.firstMatch(stem);
  if (book != null) {
    final title = (book[1] ?? book[2]!).trim();
    final chapter = stem.substring(book.end).replaceFirst(_separator, '');
    return (title: title, chapter: chapter.isEmpty ? title : chapter);
  }
  final text = _halfWidth(stem).replaceAll('_', ' ');
  final start = _chapterStart.firstMatch(text)?.start;
  final number = _trailingNumber.firstMatch(text)?[1];
  if (start == null && number == null) return (title: stem, chapter: stem);
  final index = start ?? stem.length - number!.length;
  return (title: stem.substring(0, index).replaceFirst(_titleEnd, ''), chapter: stem.substring(index));
}

/// 纯章号没有书名线索，保留空值供选择已有漫画。按码点找前缀，避免截断增补汉字。
String inferCommonMangaTitle(List<String> fileNames) {
  final titles = fileNames
      .map((file) => splitMangaFileName(file).title)
      .where((title) => title.isNotEmpty)
      .iterator;
  if (!titles.moveNext()) return '';
  final first = titles.current;
  final prefix = first.runes.toList();
  while (titles.moveNext()) {
    var length = 0;
    for (final rune in titles.current.runes) {
      if (length == prefix.length || rune != prefix[length]) break;
      length++;
    }
    if (length == 0) return first;
    prefix.length = length;
  }
  final raw = String.fromCharCodes(prefix);
  if (raw == first) return first;
  final common = raw.replaceFirst(_titleEnd, '');
  return common.isEmpty ? first : common;
}

String _format(double value) => value.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');

/// 书架和备份同时需要文本话号及对应的数值。没有章号时保留未知。
({String? number, String? volume, double chapterNumber}) recognizeChapter(
  String name, {
  String mangaTitle = '',
}) {
  var text = normalizeChapterTitle(name, mangaTitle: mangaTitle).toLowerCase();
  if (mangaTitle.isNotEmpty && text == _normalize(mangaTitle).toLowerCase()) {
    return (number: null, volume: null, chapterNumber: -1.0);
  }
  text = text.replaceAllMapped(_chineseNumber, _convertNumber);
  final volumeMatch = _volume.firstMatch(text);
  String? volume;
  if (volumeMatch != null) {
    final value = _parseValue(volumeMatch[1] ?? volumeMatch[2]!);
    if (value != null) volume = _format(value);
    text = text.replaceAll(_volume, ' ');
  }
  final withoutVersion = text.replaceAll(_version, ' ');
  if (_number.hasMatch(withoutVersion)) text = withoutVersion;

  final part = _part.firstMatch(text);
  String? letter;
  if (part != null) {
    const roman = ['i', 'ii', 'iii', 'iv', 'v', 'vi', 'vii', 'viii', 'ix', 'x'];
    final index = int.tryParse(part[1]!) ?? roman.indexOf(part[1]!) + 1;
    final rest = text.replaceRange(part.start, part.end, ' ');
    if (index >= 1 && index <= 26 && _number.hasMatch(rest)) {
      text = rest;
      letter = String.fromCharCode(96 + index);
    }
  }
  final prefix = _chapter.firstMatch(text);
  final match = _number.firstMatch(prefix == null ? text : text.substring(prefix.end));
  final value = match == null ? null : _parseValue(match[1]!);
  if (value == null || match == null) {
    return (number: null, volume: volume, chapterNumber: -1.0);
  }
  letter = match[2] ?? letter;
  final extra = switch (match[3]) {
    'extra' => .99,
    'omake' => .98,
    'special' => .97,
    _ => 0.0,
  };
  final base = match[1]!.contains(RegExp('[.,-]')) ? value : value + extra;
  final tenth = letter == null ? 0 : letter.codeUnitAt(0) - 96;
  final numeric = base % 1 == 0 && tenth <= 9 ? base + tenth / 10 : base;
  return (number: '${_format(base)}${letter ?? ''}', volume: volume, chapterNumber: numeric);
}

double? _parseValue(String text) {
  final value = double.tryParse(text.replaceAll(',', '.').replaceAll('-', '.'));
  return value != null && value < 1e21 ? value : null;
}

bool _digit(int code) => code >= 48 && code <= 57;

/// 页号逐段按整数比较，超长页号也不溢出。仅当前后文全部相同才比较前导零和大小写。
int compareNatural(String a, String b) {
  final left = a.toLowerCase();
  final right = b.toLowerCase();
  var i = 0;
  var j = 0;
  var padding = 0;
  while (i < left.length && j < right.length) {
    final x = left.codeUnitAt(i);
    final y = right.codeUnitAt(j);
    if (_digit(x) && _digit(y)) {
      final first = i;
      final second = j;
      while (i < left.length && _digit(left.codeUnitAt(i))) {
        i++;
      }
      while (j < right.length && _digit(right.codeUnitAt(j))) {
        j++;
      }
      if (padding == 0) padding = (i - first) - (j - second);
      var startA = first;
      var startB = second;
      while (startA < i && left.codeUnitAt(startA) == 48) {
        startA++;
      }
      while (startB < j && right.codeUnitAt(startB) == 48) {
        startB++;
      }
      final difference = (i - startA) - (j - startB);
      if (difference != 0) return difference;
      while (startA < i) {
        final diff = left.codeUnitAt(startA++) - right.codeUnitAt(startB++);
        if (diff != 0) return diff;
      }
    } else {
      if (x != y) return x - y;
      i++;
      j++;
    }
  }
  if (i < left.length || j < right.length) return i < left.length ? 1 : -1;
  return padding == 0 ? a.compareTo(b) : padding;
}
