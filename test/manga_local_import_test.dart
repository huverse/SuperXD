import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/device/manga_external_storage.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_chapter_recognition.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/local/manga_workspace.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

File _fixture(String name) => File('test/fixtures/manga_native/$name').absolute;

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory temp;
  late Directory base;
  late MangaWorkspacePort workspace;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('manga-import-');
    addTearDown(() => temp.delete(recursive: true));
    base = Directory('${temp.path}/manga');
    final cache = await Directory('${temp.path}/cache').create();
    workspace = await openLocalMangaWorkspace(base, cacheDirectory: cache);
    addTearDown(workspace.close);
  });

  Future<void> expectPage(int chapterId, int index, String fixture) async {
    final copy = await workspace.stageReaderPageForExport(chapterId, index);
    try {
      expect(await copy.readAsBytes(), await _fixture(fixture).readAsBytes());
    } finally {
      await copy.delete();
    }
  }

  test('续导预检分批按本地目录键找书，含未收藏和选择器首 500 本之外的书目', () async {
    final keys = List.generate(501, (index) => '书${index.toString().padLeft(3, '0')}');
    final writer = await openDatabase('${base.path}/manga.db', singleInstance: false);
    try {
      final batch = writer.batch();
      for (final key in keys) {
        batch.insert('manga', {'source_id': '0', 'remote_url': key, 'title': '书名$key'});
      }
      batch.insert('manga', {'source_id': '0', 'remote_url': 'Light Ａ', 'title': '显示名', 'favorite': 0});
      batch.insert('manga', {'source_id': '1', 'remote_url': '远端', 'title': 'Light'});
      await batch.commit(noResult: true);
    } finally {
      await writer.close();
    }
    final choices = await workspace.localMangaTitles();
    expect(choices, keys.take(500));
    expect(await workspace.existingLocalBookKeys(keys), keys.toSet());
    final titles = [choices.first, 'Light Ａ', 'light Ａ', 'Light A', 'Light Ａ ', '显示名', '远端', 'Light'];
    final pending = workspace.existingLocalBookKeys(titles);
    titles.clear();
    expect(await pending, {keys.first, 'Light Ａ'});
    expect(Directory('${base.path}/local').listSync(), isEmpty);
  });

  test('续导预检识别手输和推断出的未扫描目录，不跟随链接或把文件当书', () async {
    final local = Directory('${base.path}/local');
    await Directory('${local.path}/星河').create();
    await Directory('${local.path}/星图').create();
    await Link('${local.path}/链接').create(temp.path);
    await File('${local.path}/文件').create();
    final inferred = inferCommonMangaTitle(['[甲] 《星河》第1话.zip', '星河_002.cbz']);
    final single = splitMangaFileName('《星图》第1话.zip').title;
    expect(await workspace.existingLocalBookKeys(['星河', inferred, single, '链接', '文件', '空']), {'星河', '星图'});
    for (final name in ['', '../星河', '星河/卷一', '.隐藏']) {
      await expectLater(workspace.existingLocalBookKeys([name]), throwsFormatException);
    }
    await expectLater(
      workspace.existingLocalBookKeys(List.generate(mangaPickFileLimit + 1, (index) => '书$index')),
      throwsFormatException,
    );
    expect(await workspace.library(), isEmpty);
  });

  test('绑定外部目录时单本与多本预检都查外部和私有目录，授权失效时拒绝预检', () async {
    final root = await Directory('${temp.path}/外部').create();
    final private = Directory('${temp.path}/本机');
    final storage = DeviceMangaExternalStorage(
      baseDirectory: private,
      os: CampusOs.other,
      directoryPicker: () async => root.path,
    );
    final bound = await openLocalMangaWorkspace(private, externalStorage: storage);
    addTearDown(bound.close);
    await bound.pickExternalStorage();
    await Directory('${private.path}/local/书甲').create();
    await Directory('${root.path}/local/书乙').create();
    await File('${root.path}/local/文件').create();
    expect(await bound.existingLocalBookKeys(['书乙']), {'书乙'});
    expect(await bound.existingLocalBookKeys(['书甲', '书乙', '书丙', '文件']), {'书甲', '书乙'});
    expect(await bound.library(), isEmpty);
    await root.rename('${temp.path}/已移走');
    await expectLater(bound.existingLocalBookKeys(['书甲']), throwsA(isA<MangaException>()));
  });

  test('乱序归档合为一本，跳过重名和坏包后继续导入，不覆盖原章或书签', () async {
    final first = await workspace.importArchives([
      (file: _fixture('multi.zip'), fileName: '《星海》第10话.zip'),
      (file: _fixture('page.zip'), fileName: '星海 第2话.cbz'),
      (file: _fixture('page.zip'), fileName: '星海 第2话.cbz'),
    ], title: '星海');
    expect((first.mangaCount, first.chapterCount, first.skipped), (1, 2, 1));
    final book = (await workspace.library()).single;
    expect(book.title, '星海');
    final chapters = await workspace.chapters(book.id);
    expect(chapters.map((c) => c.name), ['第10话', '第2话']);
    await workspace.setChapter(chapters.first.id, bookmark: true);

    final second = await workspace.importArchives([
      (file: _fixture('page.zip'), fileName: '《星海》第10话.zip'),
      (file: _fixture('traversal.zip'), fileName: '第3话.zip'),
      (file: _fixture('page.zip'), fileName: '第4话.zip'),
      (file: _fixture('page.zip'), fileName: '第11话.zip'),
      (file: _fixture('page.zip'), fileName: '第5话.zip'),
      (file: _fixture('page.zip'), fileName: '第1话.zip'),
      (file: _fixture('page.zip'), fileName: '第0话.zip'),
    ], title: '星海');
    expect((second.mangaCount, second.chapterCount, second.skipped), (1, 5, 2));
    expect(Directory('${base.path}/local_import').listSync(), isEmpty);
    final merged = await workspace.chapters(book.id);
    expect(merged.map((c) => c.chapterNumber), [11, 10, 5, 4, 2, 1, 0]);
    expect(merged.map((c) => c.data.sourceOrder).toSet(), hasLength(7));
    expect((await workspace.scanLocal()).skipped, 0);
    expect((await workspace.library()).single.totalCount, 7);
    final updated = await workspace.chapters(book.id);
    expect(updated.map((c) => c.id), merged.map((c) => c.id));
    expect(updated[1].id, chapters.first.id);
    expect(updated[1].bookmark, isTrue);
    await expectPage(updated[1].id, 1, 'page.jpg');
  });

  test('已有百余章时跨页续导，批次交界与末尾的章节仍各占一个位置', () async {
    final archive = _fixture('page.zip');
    Future<void> append(Iterable<int> numbers) async {
      final result = await workspace.importArchives([
        for (final number in numbers) (file: archive, fileName: '第$number话.zip'),
      ], title: '星海');
      expect((result.mangaCount, result.chapterCount, result.skipped), (1, numbers.length, 0));
    }

    final numbers = List.generate(137, (index) => index + 1);
    // 旧章超过一页，续导的章节跨两个写入批次，含两章连续尾插。
    bool incoming(int number) => number % 4 == 1 || number == 2;
    await append(numbers.where((number) => !incoming(number)));
    await append(numbers.where(incoming));
    final book = (await workspace.library()).single;
    final chapters = [
      ...await workspace.chapters(book.id),
      ...await workspace.chapters(book.id, offset: 100),
    ];
    expect(chapters.map((c) => c.chapterNumber), numbers.reversed);
    expect(chapters.map((c) => c.data.sourceOrder).toSet(), hasLength(numbers.length));
  });

  test('整批无可读章时不留空书、临时副本或派生封面', () async {
    final result = await workspace.importArchives([
      (file: _fixture('encrypted.zip'), fileName: '第1话.zip'),
      (file: _fixture('page.jpg'), fileName: '第2话.zip'),
    ], title: '星海');
    expect((result.mangaCount, result.chapterCount, result.skipped), (0, 0, 2));
    expect(await workspace.library(), isEmpty);
    for (final name in ['local', 'local_import', 'covers']) {
      expect(Directory('${base.path}/$name').listSync(), isEmpty, reason: name);
    }
  });

  test('取得首章封面后仍拒绝仅含伪图的归档，下一章照常导入', () async {
    final invalid = File('${temp.path}/第2话.cbz');
    const MangaNativeBridge().writeCbz(invalid.path, [
      (name: '1.jpg', data: await _fixture('page.tar').readAsBytes()),
    ]);
    final result = await workspace.importArchives([
      (file: _fixture('page.zip'), fileName: '第1话.zip'),
      (file: invalid, fileName: '第2话.cbz'),
      (file: _fixture('multi.zip'), fileName: '第3话.zip'),
    ], title: '星海');
    expect((result.mangaCount, result.chapterCount, result.skipped), (1, 2, 1));
    final book = (await workspace.library()).single;
    expect((await workspace.chapters(book.id)).map((c) => c.chapterNumber), [3, 1]);
    expect(File('${base.path}/local/星海/第2话.cbz').existsSync(), isFalse);
  });

  test('平铺图片以文件夹名建单章，按页号排序，忽略隐藏文件和链接', () async {
    final folder = await Directory('${temp.path}/第66话').create();
    await _fixture('page.jpg').copy('${folder.path}/10.jpg');
    await _fixture('page.png').copy('${folder.path}/2.png');
    final hidden = await _fixture('page.png').copy('${folder.path}/.1.png');
    await Link('${folder.path}/3.png').create(hidden.path);
    final result = await workspace.importDirectory(folder);
    expect((result.mangaCount, result.chapterCount), (1, 1));
    final book = (await workspace.library()).single;
    expect(book.title, '第66话');
    final chapter = (await workspace.chapters(book.id)).single;
    expect((chapter.name, chapter.chapterNumber, chapter.pageCount), ('第66话', 66, 2));
    expect(chapter.pageNames, ['2.png', '10.jpg']);
    await folder.delete(recursive: true);
    await expectPage(chapter.id, 0, 'page.png');
    await expectPage(chapter.id, 1, 'page.jpg');
  });

  test('目录导入拒绝父路径链接和越界书名，原件不变', () async {
    final source = await Directory('${temp.path}/原件/星海').create(recursive: true);
    final archive = await _fixture('page.zip').copy('${source.path}/第1话.zip');
    final link = await Link('${temp.path}/入口').create(source.parent.path);
    await expectLater(
      workspace.existingLocalBookKeys(const [], autoDirectory: Directory('${link.path}/星海')),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(
      workspace.importDirectory(Directory('${link.path}/星海')),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(workspace.importDirectory(source, title: '../越界'), throwsFormatException);
    expect(await workspace.library(), isEmpty);
    expect(Directory('${base.path}/越界').existsSync(), isFalse);
    expect(await archive.readAsBytes(), await _fixture('page.zip').readAsBytes());
  });

  test('单书目录合并归档与图片章，保留根目录封面、书目及章节元数据', () async {
    final bookDir = await Directory('${temp.path}/星海').create();
    await _fixture('page.zip').copy('${bookDir.path}/第65话.zip');
    await _fixture('page.webp').copy('${bookDir.path}/cover.webp');
    await File('${bookDir.path}/ComicInfo.xml').writeAsString('<ComicInfo><Writer>笔名甲</Writer></ComicInfo>');
    final folder = await Directory('${bookDir.path}/第66话').create();
    await _fixture('page.jpg').copy('${folder.path}/1.jpg');
    await File('${folder.path}/ComicInfo.xml').writeAsString('<ComicInfo><Title>启程</Title></ComicInfo>');

    final result = await workspace.importDirectory(bookDir, title: '星海新篇');
    expect((result.mangaCount, result.chapterCount, result.skipped), (1, 2, 0));
    await bookDir.delete(recursive: true);
    final scanned = await workspace.scanLocal();
    expect((scanned.mangaCount, scanned.chapterCount, scanned.skipped), (1, 2, 0));
    final entry = (await workspace.library()).single;
    expect(entry.url, '星海新篇');
    expect((await workspace.manga(entry.id))!.data.author, '笔名甲');
    expect(await File(entry.coverPath!).readAsBytes(), await _fixture('page.webp').readAsBytes());
    final chapters = await workspace.chapters(entry.id);
    expect(chapters.map((c) => c.chapterNumber), unorderedEquals([65, 66]));
    await expectPage(chapters.singleWhere((c) => c.name == '启程').id, 0, 'page.jpg');
    await expectPage(chapters.singleWhere((c) => c.chapterNumber == 65).id, 0, 'page.png');
  });

  test('只有图片章的单书目录不因空子目录被误分成多本', () async {
    final book = await Directory('${temp.path}/星海').create();
    for (final number in [65, 66]) {
      final chapter = await Directory('${book.path}/第$number话').create();
      await _fixture('page.jpg').copy('${chapter.path}/1.jpg');
      await Directory('${chapter.path}/空目录').create();
    }
    final result = await workspace.importDirectory(book);
    expect((result.mangaCount, result.chapterCount, result.skipped), (1, 2, 0));
    final entry = (await workspace.library()).single;
    expect(entry.title, '星海');
    expect((await workspace.chapters(entry.id)).map((c) => c.chapterNumber), [66, 65]);
    expect(await workspace.existingLocalBookKeys(const [], autoDirectory: book), {'星海'});
  });

  test('多书父目录按子目录分书，元数据改显示名后仍按原目录续导', () async {
    final root = await Directory('${temp.path}/本地漫画').create();
    final a = await Directory('${root.path}/书甲').create();
    await _fixture('page.zip').copy('${a.path}/第1话.zip');
    await File('${a.path}/details.json').writeAsString('{"title":"星海"}');
    final b = await Directory('${root.path}/书乙/第1话').create(recursive: true);
    await _fixture('page.jpg').copy('${b.path}/1.jpg');

    await Directory('${base.path}/local/书甲').create();
    await Directory('${base.path}/local/本地漫画').create();
    expect(await workspace.existingLocalBookKeys(const [], autoDirectory: root), {'书甲'});
    expect(await workspace.existingLocalBookKeys(['本地漫画']), {'本地漫画'});
    final result = await workspace.importDirectory(root);
    expect((result.mangaCount, result.chapterCount, result.skipped), (2, 2, 0));
    expect(await workspace.localMangaTitles(), unorderedEquals(['书甲', '书乙']));
    final books = await workspace.library();
    expect(books.map((book) => book.title), unorderedEquals(['星海', '书乙']));
    expect(await workspace.existingLocalBookKeys(['星海', '书甲'], autoDirectory: root), {'书甲', '书乙'});
    for (final book in books) {
      final chapter = (await workspace.chapters(book.id)).single;
      expect(chapter.chapterNumber, 1);
      await expectPage(chapter.id, 0, book.url == '书甲' ? 'page.png' : 'page.jpg');
    }
    await _fixture('page.zip').copy('${a.path}/第2话.zip');
    final next = await workspace.importDirectory(root);
    expect((next.mangaCount, next.chapterCount), (1, 1));
    expect(next.skipped, greaterThanOrEqualTo(2));
    expect((await workspace.library()).singleWhere((book) => book.title == '星海').totalCount, 2);
  });

  test('指定书名合并多级目录时，子目录里的同名章节都可阅读', () async {
    final root = await Directory('${temp.path}/本地漫画').create();
    for (final (name, archive) in [('上卷', 'multi.zip'), ('下卷', 'page.zip')]) {
      final volume = await Directory('${root.path}/$name').create();
      await _fixture(archive).copy('${volume.path}/第1话.zip');
    }
    final result = await workspace.importDirectory(root, title: '合订本');
    expect((result.mangaCount, result.chapterCount, result.skipped), (1, 2, 0));
    final book = (await workspace.library()).single;
    expect(book.title, '合订本');
    final chapters = await workspace.chapters(book.id);
    expect(chapters.map((c) => c.name).toSet(), hasLength(2));
    await expectPage(chapters.singleWhere((c) => c.name.contains('上卷')).id, 1, 'page.jpg');
    await expectPage(chapters.singleWhere((c) => c.name.contains('下卷')).id, 0, 'page.png');
  });
}
