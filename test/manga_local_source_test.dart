import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/local/manga_database.dart';
import 'package:superxd/local/manga_local_files.dart';
import 'package:superxd/local/manga_local_metadata.dart';
import 'package:superxd/local/manga_tachibk_codec.dart';
import 'package:superxd/local/manga_workspace.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

File _fixture(String name) => File('test/fixtures/manga_native/$name').absolute;

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory temp;
  late Directory local;
  late Directory cache;
  late MangaWorkspacePort workspace;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('manga-local-');
    addTearDown(() => temp.delete(recursive: true));
    final base = Directory('${temp.path}/manga');
    local = Directory('${base.path}/local');
    cache = await Directory('${temp.path}/cache').create();
    workspace = await openLocalMangaWorkspace(base, cacheDirectory: cache);
    addTearDown(workspace.close);
  });

  test('扫描八种后缀的真实归档，保留 Mihon 目录键和扩展名', () async {
    final book = await Directory('${local.path}/星海').create();
    const archives = {
      '01.cbz': 'multi.zip',
      '02.ZIP': 'page.zip',
      '03.cbr': 'legacy.rar',
      '04.rar': 'page.rar',
      '05.cb7': 'page.7z',
      '06.7z': 'page.7z',
      '07.cbt': 'page.tar',
      '08.tar': 'page.tar',
    };
    for (final item in archives.entries) {
      await _fixture(item.value).copy('${book.path}/${item.key}');
    }
    final result = await workspace.scanLocal();
    expect((result.mangaCount, result.chapterCount), (1, archives.length));
    final entry = (await workspace.library()).single;
    expect(entry.source, MihonSourceId.local);
    expect(entry.url, '星海');
    expect(entry.totalCount, archives.length);
    final chapters = await workspace.chapters(entry.id);
    expect(chapters.map((chapter) => chapter.data.url), unorderedEquals(archives.keys.map((name) => '星海/$name')));
    for (final chapter in chapters) {
      final pages = chapter.data.url.endsWith('01.cbz') ? ['01.png', '02.jpg'] : ['page.png'];
      expect(chapter.pageCount, pages.length);
      expect(chapter.pageNames, pages);
    }
    expect(cache.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('根目录 ComicInfo 优先，目录章独立解析卷、话、汉化组和日期，页名自然排序且只展示摘要', () async {
    final chapter = await Directory('${local.path}/星海/第2话').create(recursive: true);
    await File('${chapter.parent.path}/details.json').writeAsString('{"title":"旧标题"}');
    await File('${chapter.parent.path}/ComicInfo.xml').writeAsString('''
<ComicInfo xmlns:ty="http://www.w3.org/2001/XMLSchema">
  <Series>星海新篇</Series><Writer>笔名甲</Writer><Summary>星际航行</Summary>
  <Penciller>画室甲</Penciller><Inker>画室乙</Inker><Genre>科幻, 冒险</Genre>
  <Tags>科幻, 太空</Tags><ty:Categories>未来</ty:Categories>
  <ty:PublishingStatusTachiyomi>Completed</ty:PublishingStatusTachiyomi>
</ComicInfo>''');
    await File('${chapter.path}/ComicInfo.xml').writeAsString('''
<ComicInfo>
  <Series>章节内旧书名</Series><Title>初航</Title><Number>2.5</Number><Volume>1.5</Volume>
  <Translator>星组, 月组, 星组</Translator><LanguageISO>zh</LanguageISO>
  <Year>2026</Year><Month>9</Month><Day>5</Day>
</ComicInfo>''');
    for (var page = 12; page > 0; page--) {
      await _fixture('page.png').copy('${chapter.path}/$page.png');
    }
    await File('${chapter.path}/目录.txt').writeAsString('章外资料');
    await workspace.scanLocal();
    final entry = (await workspace.library()).single;
    final book = (await workspace.manga(entry.id))!;
    expect(book.title, '星海新篇');
    expect(book.data.author, '笔名甲');
    expect(book.data.artist, '画室甲, 画室乙');
    expect(book.data.description, '星际航行');
    expect(book.data.status, MangaStatus.completed.index);
    expect(book.data.genre, ['科幻', '冒险', '太空', '未来']);
    expect(book.scanlators, {'星组', '月组'});
    final record = (await workspace.chapters(entry.id)).single;
    expect(record.data.url, '星海/第2话');
    expect(record.name, '初航');
    expect(record.data.number, '2.5');
    expect(record.data.volume, '1.5');
    expect(record.chapterNumber, 2.5);
    expect(record.data.language, 'zh');
    expect(record.data.scanlators, ['星组', '月组']);
    expect(record.data.dateUpload, campusMoment('2026-09-05', 0).millisecondsSinceEpoch);
    expect(record.pageCount, 12);
    expect(record.pageNames, List.generate(10, (i) => '${i + 1}.png'));
  });

  test('旧 details.json 提供书目，扫描不删除或改写原文件', () async {
    final book = await Directory('${local.path}/旧目录').create();
    final details = File('${book.path}/details.json');
    const json = '''
{"title":"小行星","author":"笔名乙","artist":"画室乙","description":"短篇","genre":["科幻","冒险"],"status":2}
''';
    await details.writeAsString(json);
    await _fixture('page.rar').copy('${book.path}/第3话.cbr');
    await workspace.scanLocal();
    final entry = (await workspace.library()).single;
    final data = (await workspace.manga(entry.id))!.data;
    expect((data.title, data.author, data.artist), ('小行星', '笔名乙', '画室乙'));
    expect(data.description, '短篇');
    expect(data.genre, ['科幻', '冒险']);
    expect(data.status, MangaStatus.completed.index);
    expect((await workspace.chapters(entry.id)).single.chapterNumber, 3);
    expect(await details.readAsString(), json);
  });

  test('归档导入从内部 XML 回填书目，提取自然顺序第一页作封面并收回租约', () async {
    final archive = File('${temp.path}/sample.cbz');
    final png = await _fixture('page.png').readAsBytes();
    const MangaNativeBridge().writeCbz(archive.path, [
      (name: '10.jpg', data: await _fixture('page.jpg').readAsBytes()),
      (name: '2.png', data: png),
      (
        name: 'ComicInfo.xml',
        data: utf8.encode('<ComicInfo><Series>远航</Series><Title>进港</Title><Number>6</Number></ComicInfo>'),
      ),
    ]);
    final result = await workspace.importArchive(archive, title: '星海', fileName: '卷一.cbz');
    expect((result.mangaCount, result.chapterCount), (1, 1));
    await expectLater(
      workspace.importArchive(_fixture('page.zip'), title: '星海', fileName: '卷一.cbz'),
      throwsFormatException,
    );
    expect(await File('${local.path}/星海/卷一.cbz').readAsBytes(), await archive.readAsBytes());
    final book = (await workspace.library()).single;
    expect(book.title, '远航');
    final chapter = (await workspace.chapters(book.id)).single;
    expect((chapter.name, chapter.chapterNumber), ('进港', 6.0));
    expect(chapter.pageNames, ['2.png', '10.jpg']);
    expect(await File(book.coverPath!).readAsBytes(), png);
    expect(cache.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('选择器改写后缀，分次乱序导入仍按源顺序排列，封面伪图回退到首章', () async {
    final book = await Directory('${local.path}/星海').create();
    await _fixture('page.tar').copy('${book.path}/cover.jpg');
    final archive = await _fixture('multi.zip').copy('${temp.path}/1.bin');
    await workspace.importArchive(archive, title: '星海', fileName: '第10话');
    final entry = (await workspace.library()).single;
    final previous = (await workspace.chapters(entry.id)).single;
    expect(previous.data.url, '星海/第10话.cbz');
    await workspace.setChapter(previous.id, bookmark: true);
    final image = await _fixture('page.jpg').copy('${temp.path}/2.bin');
    final noSuffix = await _fixture('page.webp').copy('${temp.path}/无后缀');
    await workspace.importImages([image, noSuffix], title: '星海', chapterName: '第1话');
    await workspace.importArchive(_fixture('page.tar'), title: '星海', fileName: '第2话');
    await workspace.importArchive(_fixture('page.7z'), title: '星海', fileName: '第3话');
    await workspace.importArchive(archive, title: '星海', fileName: '第4话.bin');
    final inserted = await workspace.chapters(entry.id);
    expect(inserted.map((item) => item.chapterNumber), [10, 4, 3, 2, 1]);
    expect(inserted.map((item) => item.data.url), ['星海/第10话.cbz', '星海/第4话.cbz', '星海/第3话.cb7', '星海/第2话.cbt', '星海/第1话']);
    await workspace.scanLocal();
    final scanned = await workspace.chapters(entry.id);
    expect(scanned.map((item) => item.id), inserted.map((item) => item.id));
    expect(scanned.first.bookmark, isTrue);
    expect(scanned.last.pageCount, 2);
    final refreshed = (await workspace.library()).single;
    expect(await File(refreshed.coverPath!).readAsBytes(), await image.readAsBytes());
  });

  test('目录和归档首图伪造时封面回退到下一页，XML 仅有标题时从文件名补话号', () async {
    final directory = await Directory('${local.path}/星海/第5话').create(recursive: true);
    final archive = await Directory('${local.path}/星河').create();
    const xml = '<ComicInfo><Title>初航</Title></ComicInfo>';
    await File('${directory.path}/ComicInfo.xml').writeAsString(xml);
    final bad = await _fixture('page.tar').copy('${directory.path}/0.png');
    final good = await _fixture('page.png').copy('${directory.path}/1.png');
    const MangaNativeBridge().writeCbz('${archive.path}/第5话.cbz', [
      (name: 'ComicInfo.xml', data: utf8.encode(xml)),
      (name: '0.png', data: await bad.readAsBytes()),
      (name: '1.png', data: await good.readAsBytes()),
    ]);
    await workspace.scanLocal();
    final books = await workspace.library();
    expect(books, hasLength(2));
    for (final book in books) {
      final record = (await workspace.chapters(book.id)).single;
      expect((record.name, record.chapterNumber), ('初航', 5.0));
      expect(record.pageCount, 1);
      expect(record.pageNames, ['1.png']);
      expect(await File(book.coverPath!).readAsBytes(), await good.readAsBytes());
    }
  });

  test('导入图片后重扫更新探测封面，自定义封面优先且坏图不会覆盖，重置恢复探测结果', () async {
    final result = await workspace.importImages(
      [_fixture('page.png'), _fixture('page.jpg')],
      title: '星海',
      chapterName: '第1话',
    );
    expect((result.mangaCount, result.chapterCount), (1, 1));
    final entry = (await workspace.library()).single;
    expect((await workspace.chapters(entry.id)).single.pageCount, 2);
    final first = File(entry.coverPath!);
    expect(await first.readAsBytes(), await _fixture('page.png').readAsBytes());
    final cover = await _fixture('page.webp').copy('${local.path}/星海/cover.png');
    await workspace.scanLocal();
    final detected = (await workspace.manga(entry.id))!;
    expect(await first.exists(), isFalse);
    expect(detected.customCover, isFalse);
    expect(detected.coverPath, endsWith('.webp'));
    expect(await File(detected.coverPath!).readAsBytes(), await cover.readAsBytes());
    final custom = await _fixture('page.jpg').copy('${temp.path}/自定义.jpg');
    await workspace.setCover(entry.id, custom);
    await workspace.setCover(entry.id, custom);
    await custom.delete();
    await workspace.scanLocal();
    final fake = await _fixture('page.zip').copy('${temp.path}/伪装.jpg');
    await expectLater(workspace.setCover(entry.id, fake), throwsA(isA<MangaNativeException>()));
    final saved = (await workspace.manga(entry.id))!;
    expect(saved.customCover, isTrue);
    expect(await File(saved.coverPath!).readAsBytes(), await _fixture('page.jpg').readAsBytes());
    await workspace.importArchive(_fixture('page.rar'), title: '星河', fileName: '第1话.bin');
    final second = (await workspace.library(query: '星河')).single;
    expect((await workspace.chapters(second.id)).single.data.url, '星河/第1话.cbr');
    await workspace.setCover(second.id, _fixture('page.jpg'));
    await workspace.setCover(entry.id, null);
    final reset = (await workspace.manga(entry.id))!;
    expect(reset.customCover, isFalse);
    expect(await File(saved.coverPath!).exists(), isFalse);
    final otherCover = (await workspace.manga(second.id))!.coverPath!;
    expect(await File(otherCover).readAsBytes(), await _fixture('page.jpg').readAsBytes());
    expect(await File(reset.coverPath!).readAsBytes(), await cover.readAsBytes());
  });

  test('本地长图封面按预览实际透明度选编码，保留源文件与半透明颜色', () async {
    final chapter = await Directory('${local.path}/星海/第1话').create(recursive: true);
    final page = File('${chapter.path}/1.png');
    final frame = image.Image(width: 8, height: 16385, numChannels: 4)..clear(image.ColorRgba8(80, 60, 40, 255));
    for (final alpha in [255, 128]) {
      frame.setPixelRgba(7, 15, 80, 60, 40, alpha);
      final source = image.encodePng(frame);
      await page.writeAsBytes(source);
      await workspace.scanLocal();
      final cover = File((await workspace.library()).single.coverPath!);
      expect(cover.path, endsWith(alpha == 255 ? '.jpg' : '.png'));
      final preview = image.decodeImage(await cover.readAsBytes())!;
      expect((preview.width, preview.height), (8, 16));
      if (alpha == 128) {
        final pixel = preview.getPixel(7, 15);
        expect((pixel.r, pixel.g, pixel.b, pixel.a), (80, 60, 40, 128));
      }
      expect(await page.readAsBytes(), source);
    }
  });

  test('恢复本地源再补文件，重扫复用章节 ID，保留进度、书签、笔记与分类', () async {
    final backup = Backup(
      backupCategories: [const BackupCategory(id: 9, order: 3, name: '重读')],
      backupManga: [
        BackupManga(
          source: MihonSourceId.local,
          url: '星海',
          title: '星海',
          notes: '温习',
          categories: [3],
          chapters: [BackupChapter(url: '星海/第1话.cbz', name: '第1话', read: true, bookmark: true, lastPageRead: 1)],
        ),
      ],
    );
    final file = File('${temp.path}/本机.tachibk');
    await const MangaTachibkCodec().encode(backup).pipe(file.openWrite());
    final plan = await workspace.inspectBackup(file);
    try {
      await workspace.restoreBackup(plan);
    } finally {
      await workspace.discardBackup(plan);
    }
    final id = (await workspace.library()).single.id;
    final old = (await workspace.chapters(id)).single;
    final book = await Directory('${local.path}/星海').create();
    await _fixture('multi.zip').copy('${book.path}/第1话.cbz');
    await _fixture('page.7z').copy('${book.path}/第2话.cb7');
    await workspace.scanLocal();
    await workspace.scanLocal();
    final entry = (await workspace.library()).single;
    expect(entry.id, id);
    expect(entry.notes, '温习');
    final category = (await workspace.categories()).singleWhere((item) => item.name == '重读');
    expect(entry.categoryIds, {category.id});
    expect((entry.totalCount, entry.readCount, entry.bookmarkCount), (2, 1, 1));
    final restored = (await workspace.chapters(id)).singleWhere((item) => item.id == old.id);
    expect(restored.pageCount, 2);
    expect((restored.read, restored.bookmark, restored.data.lastPageRead), (true, true, 1));
    await workspace.setFavorite({id}, false);
    await workspace.scanLocal();
    expect(await workspace.library(), isEmpty);
    expect((await workspace.manga(id))!.favorite, isFalse);
  });

  test('重扫替换书名和汉化组，及时更新搜索和摘要过滤', () async {
    final chapter = await Directory('${local.path}/星海/第1话').create(recursive: true);
    await _fixture('page.png').copy('${chapter.path}/1.png');
    final root = File('${chapter.parent.path}/ComicInfo.xml');
    final info = File('${chapter.path}/ComicInfo.xml');
    await root.writeAsString('<ComicInfo><Series>初版</Series></ComicInfo>');
    await info.writeAsString('<ComicInfo><Translator>星组</Translator></ComicInfo>');
    await workspace.scanLocal();
    final id = (await workspace.library(query: '初版')).single.id;
    await workspace.setExcludedScanlators(id, {'星组'});
    expect(await workspace.chapters(id), isEmpty);
    expect((await workspace.library()).single.totalCount, 0);
    await root.writeAsString('<ComicInfo><Series>再版</Series></ComicInfo>');
    await info.writeAsString('<ComicInfo><Translator>月组</Translator></ComicInfo>');
    await workspace.scanLocal();
    expect(await workspace.library(query: '初版'), isEmpty);
    expect((await workspace.library(query: '再版')).single.totalCount, 1);
    expect((await workspace.chapters(id)).single.data.scanlators, ['月组']);
    expect((await workspace.manga(id))!.scanlators, {'月组'});
  });

  test('跳过链接和损坏归档仍可索引正常章节，链接目标和库外文件保持原样', () async {
    final external = await Directory('${temp.path}/外部').create();
    final file = await _fixture('page.zip').copy('${external.path}/2.zip');
    final book = await Directory('${local.path}/星海').create();
    await _fixture('page.zip').copy('${book.path}/1.zip');
    await Link('${local.path}/书目链接').create(external.path);
    await Link('${book.path}/目录链接').create(external.path);
    await Link('${book.path}/链接.zip').create(file.path);
    await _fixture('traversal.zip').copy('${book.path}/异常.cbz');
    final result = await workspace.scanLocal();
    expect(result.skipped, isPositive);
    expect((result.mangaCount, result.chapterCount), (1, 1));
    final entry = (await workspace.library()).single;
    expect((await workspace.chapters(entry.id)).single.data.url, '星海/1.zip');
    await expectLater(
      workspace.importArchive(file, title: '书目链接', fileName: '3.zip'),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(
      workspace.importArchive(File('${book.path}/链接.zip'), title: '星海', fileName: '4.zip'),
      throwsA(isA<FileSystemException>()),
    );
    expect(external.listSync().single.path, file.path);
    expect(await file.readAsBytes(), await _fixture('page.zip').readAsBytes());
  });

  test('选择器传入的源文件经过父目录链接时拒绝导入', () async {
    final external = await Directory('${temp.path}/外部').create();
    final file = await _fixture('page.zip').copy('${external.path}/1.zip');
    final parent = await Link('${temp.path}/链接目录').create(external.path);
    final source = File('${parent.path}/1.zip');
    expect(await source.exists(), isTrue);
    await expectLater(
      workspace.importArchive(source, title: '星海', fileName: '第1话.cbz'),
      throwsA(isA<FileSystemException>()),
    );
    expect(await workspace.library(), isEmpty);
    expect(await file.readAsBytes(), await _fixture('page.zip').readAsBytes());
  });

  test('拒绝路径穿越、恶意归档及混入伪图的整组导入，不落半章和临时页', () async {
    for (final name in ['../目录', r'..\目录', '/绝对路径', '..']) {
      await expectLater(
        workspace.importImages([_fixture('page.jpg')], title: name, chapterName: '第1话'),
        throwsFormatException,
      );
      await expectLater(
        workspace.importImages([_fixture('page.jpg')], title: '星海', chapterName: name),
        throwsFormatException,
      );
      await expectLater(
        workspace.importArchive(_fixture('page.zip'), title: '星海', fileName: '$name.zip'),
        throwsFormatException,
      );
    }
    for (final name in ['traversal.zip', 'absolute.zip', 'symlink.tar', 'hardlink.tar', 'encrypted.zip']) {
      await expectLater(
        workspace.importArchive(_fixture(name), title: '星海', fileName: name),
        throwsA(
          isA<MangaNativeException>().having(
            (error) => error.status,
            'status',
            name == 'encrypted.zip' ? MangaNativeStatus.encryptedArchive : MangaNativeStatus.unsafePath,
          ),
        ),
        reason: name,
      );
    }
    final fake = await _fixture('page.7z').copy('${temp.path}/2.png');
    await expectLater(
      workspace.importImages([_fixture('page.png'), fake], title: '星海', chapterName: '第1话'),
      throwsA(isA<MangaNativeException>()),
    );
    expect(await workspace.library(), isEmpty);
    expect(local.listSync(recursive: true).whereType<File>(), isEmpty);
    expect(Directory('${local.parent.path}/local_import').listSync(), isEmpty);
    expect(cache.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  Future<void> reopenWithTriggers(List<String> triggers) async {
    await workspace.close();
    final base = local.parent;
    final database = MangaDatabase('${base.path}/manga.db');
    await database.open();
    try {
      for (final trigger in triggers) {
        await database.raw.execute(trigger);
      }
    } finally {
      await database.close();
    }
    workspace = await openLocalMangaWorkspace(base, cacheDirectory: cache);
    addTearDown(workspace.close);
  }

  test('原样重扫不改更新时间，不重写漫画、章节或摘要', () async {
    final book = await Directory('${local.path}/星海').create();
    await _fixture('page.zip').copy('${book.path}/第1话.cbz');
    await workspace.scanLocal();
    final first = (await workspace.library()).single;
    await reopenWithTriggers([
      for (final table in ['manga', 'chapter', 'manga_library_summary'])
        for (final action in ['INSERT', 'UPDATE'])
          "CREATE TRIGGER reject_${table}_$action BEFORE $action ON $table BEGIN SELECT RAISE(ABORT, 'test'); END",
    ]);
    final scanned = await workspace.scanLocal();
    expect((scanned.mangaCount, scanned.chapterCount, scanned.skipped), (1, 1, 0));
    final next = (await workspace.library()).single;
    expect((next.id, next.lastUpdated), (first.id, first.lastUpdated));
  });

  test('写入章节失败会撤回整本新增记录、导入副本和派生封面，原件仍可重试', () async {
    // 仅在这个工作区模拟落库中断，覆盖原生探测与文件复制成功后的补偿。
    final base = local.parent;
    await reopenWithTriggers([
      '''
        CREATE TRIGGER reject_chapter BEFORE INSERT ON chapter
        WHEN NEW.remote_url LIKE '星海/%' BEGIN SELECT RAISE(ABORT, 'test'); END
      ''',
    ]);
    final input = await _fixture('page.zip').copy('${temp.path}/输入.cbz');
    await expectLater(
      workspace.importArchive(input, title: '星海', fileName: '1.cbz'),
      throwsA(isA<DatabaseException>()),
    );
    await expectLater(
      workspace.importImages([_fixture('page.png')], title: '星海', chapterName: '第2话'),
      throwsA(isA<DatabaseException>()),
    );
    expect(await workspace.library(), isEmpty);
    expect(local.listSync(recursive: true).whereType<File>(), isEmpty);
    expect(Directory('${base.path}/local_import').listSync(), isEmpty);
    expect(Directory('${base.path}/covers').listSync(recursive: true).whereType<File>(), isEmpty);
    expect(cache.listSync(recursive: true).whereType<File>(), isEmpty);
    expect(await input.readAsBytes(), await _fixture('page.zip').readAsBytes());
    await workspace.importArchive(input, title: '星河', fileName: '1.cbz');
    expect((await workspace.library()).single.url, '星河');
  });

  test('同书元数据和页名共用扫描文本预算，恰好到上限后再增加一个字符即拒绝', () {
    final budget = MangaScanBudget();
    budget.add(
      metadata: const MangaLocalMetadata(title: '星', description: '河', scanlators: ['甲']),
      pages: ['x' * (mangaScanTextLimit - 3)],
    );
    expect(() => budget.add(metadata: null, pages: ['页']), throwsFormatException);
  });

  test('拒绝包含 DTD、非法实体、错误根节点和超限的元数据', () {
    for (final value in [
      '<!DOCTYPE ComicInfo [<!ENTITY item "值">]><ComicInfo><Title>&item;</Title></ComicInfo>',
      '<ComicInfo><Title>&missing;</Title></ComicInfo>',
      '<ComicInfo><Title>&#x110000;</Title></ComicInfo>',
      '<ComicInfo><Title>&#9999999;</Title></ComicInfo>',
      '<ComicInfo><Title>&#xD800;</Title></ComicInfo>',
      '<NotComicInfo/>',
      '<ComicInfo><Series></ComicInfo>',
    ]) {
      expect(() => MangaLocalMetadata.comicInfo(utf8.encode(value)), throwsFormatException);
    }
    final oversized = Uint8List(MangaLocalMetadata.maxBytes + 1);
    expect(() => MangaLocalMetadata.comicInfo(oversized), throwsFormatException);
    expect(() => MangaLocalMetadata.details(oversized), throwsFormatException);
    expect(() => MangaLocalMetadata.details(utf8.encode('[]')), throwsFormatException);
    expect(() => MangaLocalMetadata.details(utf8.encode(r'{"title":"\uDC00"}')), throwsFormatException);
    final emoji = MangaLocalMetadata.details(utf8.encode(r'{"title":"\uD83D\uDE80"}'));
    expect(emoji.title, '🚀');
  });
}
