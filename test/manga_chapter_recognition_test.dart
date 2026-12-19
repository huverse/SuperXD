import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/manga_chapter_recognition.dart';

void main() {
  test('从归档名去掉汉化组与书名括号，保留完整章节原文', () {
    const expected = (title: '在超市后门吸烟的二人', chapter: '第66话');
    expect(splitMangaFileName('《在超市后门吸烟的二人》第66话.zip'), expected);
    expect(splitMangaFileName('[团子汉化] 《在超市后门吸烟的二人》 第66话.cbz'), expected);
    for (final (file, title, chapter) in [
      ('【书名】第66话.cbr', '书名', '第66话'),
      ('[汉化组] 书名 第12话.cbz', '书名', '第12话'),
      ('Title Vol.02 Ch.15.cbz', 'Title', 'Vol.02 Ch.15'),
      ('书名 Vol.2 Ch.15.cb7', '书名', 'Vol.2 Ch.15'),
      ('Title_003.zip', 'Title', '003'),
      ('书名 - 012.rar', '书名', '012'),
      ('书名_066.7z', '书名', '066'),
      ('书名 66.cbt', '书名', '66'),
      ('书名 第1.5话.tar', '书名', '第1.5话'),
      ('书名 第66话.EPUB', '书名', '第66话'),
      ('书名 第66话.bin', '书名', '第66话'),
      ('第66话.zip', '', '第66话'),
      ('066.zip', '', '066'),
    ]) {
      expect(splitMangaFileName(file), (title: title, chapter: chapter), reason: file);
    }
  });

  test('丢失后缀或含未知后缀的选择器文件名不会截掉小数及正文', () {
    expect(splitMangaFileName('第1.5').chapter, '第1.5');
    expect(splitMangaFileName('星图.番外').chapter, '星图.番外');
  });

  test('批量导入优先用共同书名，再取干净的公共前缀或首本书名', () {
    expect(inferCommonMangaTitle(['[甲] 《星河》第1话.zip', '星河_002.cbz', '【星河】第3话.rar']), '星河');
    expect(inferCommonMangaTitle(['第1话.zip', '星河_002.cbz', '第3话.rar']), '星河');
    expect(inferCommonMangaTitle(['星河 - 起航.cbz', '星河 - 到岸.zip']), '星河');
    expect(inferCommonMangaTitle(['星河 第1话.zip', '月夜 第3话.cbz']), '星河');
    expect(inferCommonMangaTitle(['第66话.zip', '第67话.zip']), isEmpty);
    expect(inferCommonMangaTitle([]), isEmpty);
  });
}
