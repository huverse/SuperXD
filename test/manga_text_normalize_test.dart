import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_query.dart';
import 'package:superxd/domain/manga_text_normalize.dart';

void main() {
  test('常见繁简、日文异体、假名和全角字符归一化，保留未知文字', () {
    const original = '進撃  鬼滅 海賊 獵人 龍珠 銀魂 學園 戀愛 異世界 轉生 冒險 戰記 漫畫 連載 完結 漢化';
    const folded = '进击 鬼灭 海贼 猎人 龙珠 银魂 学园 恋爱 异世界 转生 冒险 战记 漫画 连载 完结 汉化';
    expect(normalizeMangaSearchText(original), folded);
    expect(normalizeMangaSearchText(folded), folded);
    expect(normalizeMangaSearchText('　ＦｏＯ　１２３！　\tカタカナ\nァヴヶ 𠀀 '), 'foo 123! かたかな ぁゔゖ 𠀀');
    expect(normalizeMangaSearchText('黒紅藍綠黃蒼櫻蘭葉樹鳥魚獸貓鳳龜蟲'), '黑红蓝绿黄苍樱兰叶树鸟鱼兽猫凤龟虫');
    expect(normalizeMangaSearchText('國體書話電風雲飛點網車門長東華愛夢劍聖靈惡無雙萬發開關'), '国体书话电风云飞点网车门长东华爱梦剑圣灵恶无双万发开关');
    expect(normalizeMangaSearchText('聲聽樂氣殺鬥決勝敗強實現場號總結線組級'), '声听乐气杀斗决胜败强实现场号总结线组级');
    expect(normalizeMangaSearchText('時間機會對與為這個們來進過還從後見觀說語讀寫畫'), '时间机会对与为这个们来进过还从后见观说语读写画');
    expect(normalizeMangaSearchText('聖劍靈魂鬥氣經歷傳紀錄館園島鐵銀銅鏡響'), '圣剑灵魂斗气经历传纪录馆园岛铁银铜镜响');
  });

  test('拼音按单字首字母折叠，同名繁简和混合数字索引一致', () {
    for (final title in ['進撃的巨人', '進擊的巨人', '进击的巨人']) {
      expect(mangaPinyinInitials(title), 'jjdjr');
    }
    const sample = '龍珠 銀魂 學園戀愛 異世界轉生 冒險戰記 漫畫連載 完結 漢化';
    expect(mangaPinyinInitials(sample), 'lzyhxylaysjzsmxzjmhlzwjhh');
    expect(mangaPinyinInitials(sample), mangaPinyinInitials(normalizeMangaSearchText(sample)));
    expect(mangaPinyinInitials('鬼滅之刃・海賊王'), 'gmzrhzw');
    expect(mangaPinyinInitials('Ａ龍珠２'), 'alz2');
    final index = mangaSearchIndexText(['鬼滅・之刃', 'Ｎｉｇｈｔ　Ｔｒａｉｎ']);
    for (final token in ['鬼灭・之刃', '鬼灭之刃', 'gmzr', 'night train', 'nighttrain']) {
      expect(index, contains(token));
    }
    expect(index, isNot(contains('之刃night')));
    expect(mangaSearchIndexText(['', '  ']), isEmpty);
  });

  test('书架字段、逻辑、别名和关键词共用数据库检索写法', () {
    const entry = MangaLibraryEntry(
      id: 10,
      title: '冒險・戰記',
      altTitles: ['龍珠', 'テスト', 'New Title'],
      author: '夢幻島',
      artist: '星河列車',
      sourceName: '漫畫來源',
      genre: ['科幻', '戀愛'],
      notes: '汉化組',
      status: 1,
    );
    for (final input in [
      '冒险战记',
      'mxzj',
      'title:ＬＺ',
      'title:てすと',
      'ＴＩＴＬＥ：ＮＥＷＴＩＴＬＥ',
      'author:mhd artist:xhlc',
      'genre:恋爱 notes:hhz',
      'source:漫画来源 status:連載',
      '「ＮＥＷ　　ＴＩＴＬＥ」 -genre:奇幻',
    ]) {
      expect(MangaQuery.parse(input).matches(entry), isTrue, reason: input);
    }
    expect(MangaQuery.parse('NOT author:梦幻岛').matches(entry), isFalse);
    expect(MangaQuery.parse('「冒险战记 龙珠」').matches(entry), isFalse);
  });

  test('迁源同名、包含和双字 Dice 对称，不能凭首字母或空标题认同书', () {
    expect(mangaTitleSimilarity('漫畫・戰記Ａ', '漫画战记a'), 1);
    expect(mangaTitleSimilarity('学园', '学园篇'), inExclusiveRange(0.65, 1));
    expect(mangaTitleSimilarity('星河列车', '星河列传'), closeTo(2 / 3, 1e-9));
    expect(mangaTitleSimilarity('星河列传', '星河列车'), closeTo(2 / 3, 1e-9));
    expect(mangaTitleSimilarity('星星星星', '星星月'), closeTo(0.4, 1e-9));
    expect(mangaTitleSimilarity('龙珠', 'lz'), 0);
    expect(mangaTitleSimilarity('', ''), 0);
    expect(mangaTitleSimilarity('　！', '。'), 0);
  });
}
