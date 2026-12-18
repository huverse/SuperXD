// 对照 Mihon e4329370（Apache-2.0）LocalSource 与 ComicInfo 独立实现。
import 'dart:convert';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_models.dart';
// M1 复用项目锁定的 xml 传递依赖，不更改依赖清单。
// ignore: depend_on_referenced_packages
import 'package:xml/xml.dart';

/// 只提取展示与排序字段，文件里的来源、链接和分类不授予任何权限。
final class MangaLocalMetadata {
  const MangaLocalMetadata({
    this.title,
    this.chapterTitle,
    this.volume,
    this.number,
    this.writer,
    this.artist,
    this.description,
    this.language,
    this.uploadedAt,
    this.status,
    this.readingMode,
    this.genre = const [],
    this.scanlators = const [],
  });

  static const maxBytes = 1 << 20;
  // JSON 反转义后仍可能出现孤立代理项，转码写库时会被静默替换。
  static final _invalidText = RegExp(r'[\x00\uD800-\uDFFF]', unicode: true);
  final String? title;
  final String? chapterTitle;
  final String? volume;
  final String? number;
  final String? writer;
  final String? artist;
  final String? description;
  final String? language;
  final DateTime? uploadedAt;
  final int? status;
  final int? readingMode;
  final List<String> genre;
  final List<String> scanlators;

  factory MangaLocalMetadata.comicInfo(List<int> bytes) {
    final xml = _decode(bytes);
    // 在构造节点前拒绝 DTD，限制小标签和属性带来的对象放大。
    if (xml.contains('<!DOCTYPE') || RegExp(r'[<=]').allMatches(xml).skip(16384).isNotEmpty) {
      throw const FormatException('漫画元数据格式不受支持');
    }
    final XmlDocument document;
    try {
      document = XmlDocument.parse(xml, entityMapping: mangaXmlEntities);
    } on XmlException {
      throw const FormatException('ComicInfo.xml 格式错误');
    }
    if (document.children.any((node) => node is XmlCDATA || node is XmlText && node.value.trim().isNotEmpty)) {
      throw const FormatException('ComicInfo 根节点之外含有内容');
    }
    final root = document.rootElement;
    if (root.localName != 'ComicInfo') throw const FormatException('缺少 ComicInfo 根节点');
    String? field(String name, {int limit = 1024}) =>
        _string(root.getElement(name, namespaceUri: '*')?.innerText, limit: limit);
    List<String> items(List<String> names) =>
        _items(names.map(field).whereType<String>().expand((value) => value.split(',')));
    final artists = items(['Penciller', 'Inker', 'Colorist', 'Letterer', 'CoverArtist']);
    return MangaLocalMetadata(
      title: field('Series'),
      chapterTitle: field('Title'),
      volume: field('Volume', limit: 64),
      number: field('Number', limit: 64),
      writer: field('Writer'),
      artist: artists.isEmpty ? null : artists.join(', '),
      description: field('Summary', limit: 16384),
      genre: items(['Genre', 'Tags', 'Categories']),
      scanlators: items(['Translator']),
      language: field('LanguageISO', limit: 64),
      uploadedAt: _date(field('Year'), field('Month'), field('Day')),
      status: _status(field('PublishingStatusTachiyomi') ?? field('Status')),
      // 来源建议的 PreferredReadingMode.RightToLeft，不更改 viewer_flags。
      readingMode: field('Manga') == 'YesAndRightToLeft' ? 0 : null,
    );
  }

  factory MangaLocalMetadata.details(List<int> bytes) {
    final raw = _decode(bytes);
    if (RegExp(r'[\[{,]').allMatches(raw).skip(4096).isNotEmpty) {
      throw const FormatException('details.json 内容过多');
    }
    final Object? data;
    try {
      data = jsonDecode(raw);
    } on FormatException {
      throw const FormatException('details.json 格式错误');
    }
    if (data is! Map<String, Object?>) throw const FormatException('details.json 格式错误');
    final genres = switch (data['genre']) {
      List<Object?> values when values.every((item) => item is String) => values.cast<String>(),
      String text => text.split(','),
      null => const <String>[],
      _ => throw const FormatException('漫画题材格式错误'),
    };
    return MangaLocalMetadata(
      title: _string(data['title']),
      writer: _string(data['author']),
      artist: _string(data['artist']),
      description: _string(data['description'], limit: 16384),
      genre: _items(genres),
      status: _status(data['status']),
    );
  }

  static String _decode(List<int> bytes) {
    if (bytes.isEmpty || bytes.length > maxBytes) throw const FormatException('漫画元数据大小异常');
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw const FormatException('漫画元数据编码错误');
    }
  }

  static String? _string(Object? value, {int limit = 1024}) {
    if (value == null) return null;
    if (value is! String || value.length > limit || _invalidText.hasMatch(value)) {
      throw const FormatException('漫画元数据字段无效');
    }
    final text = value.trim();
    return text.isEmpty ? null : text;
  }

  static List<String> _items(Iterable<String> values) {
    final items = <String>{};
    for (final value in values) {
      final item = _string(value, limit: 256);
      if (item != null) items.add(item);
      if (items.length > 256) throw const FormatException('漫画元数据条目过多');
    }
    return List.unmodifiable(items);
  }

  static int? _status(Object? value) {
    final key = value is int ? null : _string(value)?.toLowerCase().replaceAll(' ', '');
    final code = value is int ? value : int.tryParse(key ?? '');
    for (final status in MangaStatus.values) {
      if (status.index == code || status.name.toLowerCase() == key) return status.index;
    }
    return null;
  }

  static DateTime? _date(String? year, String? month, String? day) {
    final y = int.tryParse(year ?? '');
    if (y == null || y < 1 || y > 9999) return null;
    final m = (int.tryParse(month ?? '') ?? 1).clamp(1, 12);
    final d = (int.tryParse(day ?? '') ?? 1).clamp(1, 31);
    if (DateTime.utc(y, m, d).day != d) return null;
    return campusMoment('$y-$m-$d', 0);
  }
}

/// 本地源各类 XML 统一只允许标准实体和有效的字符引用。
const XmlDefaultEntityMapping mangaXmlEntities = _ComicEntities();

// 默认映射遇到连续无效的 & 会重复向后查找同一分号，先过滤非标准实体。
final class _ComicEntities extends XmlDefaultEntityMapping {
  const _ComicEntities() : super.xml();
  static final _invalid = RegExp(r'&(?!(?:amp|apos|gt|lt|quot|#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6});)');

  @override
  String decode(String input) {
    if (_invalid.hasMatch(input)) throw const FormatException('无效的 XML 字符引用');
    return super.decode(input);
  }

  @override
  String decodeEntity(String input) {
    final value = super.decodeEntity(input) ?? (throw const FormatException('无效的 XML 字符引用'));
    // XML 1.0 允许的字符。默认映射会把越界引用留作原文，也允许代理项。
    return switch (value.runes.single) {
      9 || 10 || 13 || >= 0x20 && <= 0xd7ff || >= 0xe000 && <= 0xfffd || >= 0x10000 && <= 0x10ffff => value,
      _ => throw const FormatException('无效的 XML 字符引用'),
    };
  }
}
