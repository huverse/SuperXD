import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/manga_chapter_recognition.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_query.dart';

void main() {
  const local = MangaLibraryEntry(
    id: 1,
    title: '夜行列车',
    altTitles: ['Night Train'],
    author: 'Studio 12',
    artist: '纸鹤组',
    genre: ['科幻', '冒险'],
    notes: '旅程起点',
    totalCount: 8,
    unreadCount: 8,
    trackerMean: 8.5,
    status: 2,
  );
  const remote = MangaLibraryEntry(
    id: 2,
    title: '星空',
    source: MihonSourceId(23),
    sourceName: '外部图源',
    status: 1,
    totalCount: 3,
    readCount: 3,
  );

  List<int> search(String query) =>
      [local, remote].where(MangaQuery.parse(query).matches).map((e) => e.id).toList();

  test('书架短语大小写、别名、标签、笔记和来源', () {
    expect(search('  '), [1, 2]);
    expect(search('「night train」 artist:纸鹤组'), [1]);
    expect(search('title:"NIGHT TRAIN" author:"studio 12"'), [1]);
    expect(search("author:'Studio 12' genre:幻 tag:冒险 notes:起点"), [1]);
    expect(search('source:local'), [1]);
    expect(search('source:本地'), [1]);
    expect(search('source:0'), [1]);
    expect(search('source:外部'), [2]);
    expect(search('status:completed'), [1]);
    expect(search('status:连载'), [2]);
    expect(search('status:2'), [1]);
    expect(search('夜行 旅程'), [1]);
    expect(search('"列车 旅程"'), isEmpty);
  });

  test('隐式与、显式与优先于或，否定只作用于紧随的条件', () {
    expect(search('夜行 OR 星空 AND -tag:冒险'), [1, 2]);
    expect(search('夜行 AND -tag:冒险 OR 星空'), [2]);
    expect(search('NOT source:local'), [2]);
    expect(search('-NOT source:local'), [2]);
    expect(search('-"night train"'), [2]);
    expect(search('-notes:起点 -title:星空'), isEmpty);
    expect(search('夜行 && genre:科幻 || 星空'), [1, 2]);
    expect(search('"or"'), isEmpty);
    expect(search('artist:科幻'), isEmpty);
  });

  test('数值条件支持小数、等号与不等式', () {
    expect(search('unread:>0 chapters:>=5 read:=0 score:>=8'), [1]);
    expect(search('unread<=0 chapters<5 read>0 score=0'), [2]);
    expect(search('score:8.5 read:0'), [1]);
    expect(search('-score:>8.5'), [1, 2]);
    expect(search('score:!=8.5'), [2]);
  });

  test('非法条件按关键词查找，不丢弃残缺逻辑后缀或插值为比较符', () {
    for (final text in [
      '"未闭合',
      "'",
      "author:'未闭合",
      '星空 OR',
      'AND 书',
      'unread:>=错',
      'status:坏',
      'score:NaN',
      'unknown:test',
      'read:>0;1',
    ]) {
      final query = MangaQuery.parse(text);
      expect(query.matches(MangaLibraryEntry(id: 3, title: text)), isTrue, reason: text);
      expect(query.matches(remote), isFalse, reason: text);
      expect(query.groups.single.single.field, MangaQueryField.any);
    }
    final longQuery = List.filled(256, '列车').join(' ');
    expect(MangaQuery.parse(longQuery).groups.single.single.text, longQuery);
  });

  test('卷季与版本不混为章节，识别小数、繁简、全角、中文数字和标题', () {
    expect(normalizeChapterTitle('  星河2 -  Ch.   7  ', mangaTitle: '星河2'), 'Ch. 7');
    expect(recognizeChapter('星河2 Vol.03 Ch. 4.50', mangaTitle: '星河2'), (
      number: '4.5',
      volume: '3',
      chapterNumber: 4.5,
    ));
    expect(recognizeChapter('第２卷 第０９．５話'), (number: '9.5', volume: '2', chapterNumber: 9.5));
    expect(recognizeChapter('S3 - Ep. 7').chapterNumber, 7);
    expect(recognizeChapter('第十一章').chapterNumber, 11);
    expect(recognizeChapter('第十五卷 第三十二话').volume, '15');
    expect(recognizeChapter('第十五卷 第三十二话').chapterNumber, 32);
    expect(recognizeChapter('Group 2 Chapter 105').chapterNumber, 105);
    expect(recognizeChapter('Volume 2: 8').chapterNumber, 8);
    expect(recognizeChapter('0').number, '0');
    expect(recognizeChapter('星河2', mangaTitle: '星河2').number, isNull);
    expect(recognizeChapter('第3话').chapterNumber, 3);
    expect(recognizeChapter('第2卷').chapterNumber, -1);
    expect(recognizeChapter('Vol.2').number, isNull);
    expect(recognizeChapter('星河2_028 Vol. 3', mangaTitle: '星河2').chapterNumber, 28);
    expect(recognizeChapter('Ver002 019').chapterNumber, 19);
    expect(recognizeChapter('番外').chapterNumber, -1);
  });

  test('字母、分话、番外与逗号小数保留 Mihon 顺序', () {
    expect(recognizeChapter('Ch.19a'), (number: '19a', volume: null, chapterNumber: 19.1));
    expect(recognizeChapter('Chapter 1.5 Part II'), (number: '1.5b', volume: null, chapterNumber: 1.5));
    expect(recognizeChapter('Ch.3-a').chapterNumber, 3.1);
    expect(recognizeChapter('ch 300,005').chapterNumber, 300.005);
    expect(recognizeChapter('Ch.12 extra').chapterNumber, 12.99);
    expect(recognizeChapter('Ch.12 special').chapterNumber, 12.97);
    expect(recognizeChapter('Ch.12 omake').chapterNumber, 12.98);
    expect(recognizeChapter('Ch.${'9' * 400}').number, isNull);
  });

  test('文件名自然排序支持多个数字段、前导零和超长页号', () {
    final names = ['p10_2', 'p2_10', 'p02_1', 'p2_1', 'p2_2', 'P1_1', 'p${'9' * 30}', 'p${'1' * 31}'];
    names.sort(compareNatural);
    expect(names, ['P1_1', 'p2_1', 'p02_1', 'p2_2', 'p2_10', 'p10_2', 'p${'9' * 30}', 'p${'1' * 31}']);
    expect(compareNatural('封面', '封面'), 0);
    expect(compareNatural('p2', 'p2a'), lessThan(0));
    expect(compareNatural('p10', 'P9'), greaterThan(0));
  });
}
