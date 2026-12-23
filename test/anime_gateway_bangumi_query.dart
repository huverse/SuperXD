import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/gateway/anime/anime_bangumi_query.dart';

void registerBangumiQueryTests() {
  group('Bangumi 检索条件', () {
    final parse = AnimeBangumiSearchQuery.parse;

    test('常规关键词和默认动画分级', () {
      expect(parse('  星海   旅途:重逢  ').toBody(), {
        'keyword': '星海 旅途:重逢',
        'sort': 'heat',
        'filter': {
          'type': [2],
          'nsfw': false,
        },
      });
    });

    test('完整语法拆分，兼容放送日扩展筛选', () {
      final query = parse(
        'id:12345 tag:校园 星海 tag:科幻,校园 sort:heat '
        'season:2026Q1 date:2026-01-01..2026-04-01 '
        'rank:1..1000 score:7..10 weekday:1,3,5 旅途',
      );
      expect(query.id, 12345);
      expect(query.weekdays, [1, 3, 5]);
      expect(query.toBody(), {
        'keyword': '星海 旅途',
        'sort': 'heat',
        'filter': {
          'type': [2],
          'nsfw': false,
          'tag': ['校园', '科幻'],
          'air_weekday': [1, 3, 5],
          'air_date': [
            '>=2026-01-01',
            '<2026-04-01',
            '>=2026-01-01',
            '<=2026-04-01',
          ],
          'rank': ['>=1', '<=1000'],
          'rating': ['>=7', '<=10'],
        },
      });
    });

    test('四种排序逐项保留，未指定排名时不添加随机条件', () {
      for (final sort in ['match', 'score', 'rank', 'heat']) {
        final query = parse('sort:$sort');
        expect(query.sort, sort);
        expect(query.toBody()['filter'], isNot(contains('rank')));
      }
    });

    test('按季度计算半开日期，第四季度跨自然年', () {
      final query = AnimeBangumiSearchQuery.season(2026, 4);
      expect(query.airDate, ['>=2026-10-01', '<2027-01-01']);
      expect(query.toBody(), parse('season:2026q4 sort:heat').toBody());
    });

    test('同一天的首尾日期均包含，闰日有效，评分支持小数', () {
      final query = parse('date:2024-02-29..2024-02-29 score:7.5..9.9');
      expect(query.airDate, ['>=2024-02-29', '<=2024-02-29']);
      expect(query.score, ['>=7.5', '<=9.9']);
    });

    test('单标签请求不会把标签内空格和冒号解释成额外条件', () {
      final query = AnimeBangumiSearchQuery.byTag('  校园 sort:rank  ');
      expect(query.tags, ['校园 sort:rank']);
      expect(query.sort, 'heat');
      expect(query.rank, isEmpty);
      expect(() => query.tags.clear(), throwsUnsupportedError);
    });

    test('星期重复取并集，与标签条件互不干扰', () {
      final query = parse('weekday:7,1,7 weekday:5 tag:冒险');
      expect(query.weekdays, [1, 5, 7]);
      expect(query.tags, ['冒险']);
      expect(() => query.weekdays.add(4), throwsUnsupportedError);
    });

    test('兼容连写条件和旧的分级字段，保留关键词内的相似片段', () {
      final query = parse('tag:向阳：旅途sort:rankTAG:音乐 nsfw:true android:5');
      expect(query.tags, ['向阳：旅途', '音乐']);
      expect(query.sort, 'rank');
      expect(query.keyword, 'android:5');
      expect(query.toBody()['filter'], containsPair('nsfw', false));
    });

    test('排名和评分允许单侧界限', () {
      expect(parse('rank:1..').rank, ['>=1']);
      expect(parse('rank:..1000').rank, ['<=1000']);
      expect(parse('score:7..').score, ['>=7']);
      expect(parse('score:..8.5').score, ['<=8.5']);
    });

    test('拒绝无效日期、季度、空条件、倒置和越界范围', () {
      for (final token in [
        'date:2026-02-29..2026-03-01',
        'date:2026-03-01..2026-02-01',
        'date:2026-01-01',
        'season:2026Q5',
        'season:2026',
        'rank:80..1',
        'rank:0..5',
        'rank:2.1..5',
        'score:10..11',
        'score:NaN..8',
        'score:..',
        'weekday:0',
        'weekday:2,8',
        'id:0',
        'id:1 id:2',
        'tag:',
        'sort:unknown',
        'tag:${'a' * 513}',
        'a' * 4097,
      ]) {
        expect(() => parse(token), throwsFormatException, reason: token);
      }
      expect(
        () => AnimeBangumiSearchQuery.season(2026, 0),
        throwsFormatException,
      );
      expect(() => AnimeBangumiSearchQuery.byTag(' '), throwsFormatException);
      expect(
        () => AnimeBangumiSearchQuery.byTag('a' * 513),
        throwsFormatException,
      );
    });
  });
}
