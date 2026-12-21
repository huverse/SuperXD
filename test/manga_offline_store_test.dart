import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/local/manga_offline_store.dart';

void main() {
  final image = File('test/fixtures/manga_native/page.png').readAsBytesSync();
  late Directory base;
  late Directory pages;
  late MangaOfflineStore store;

  setUp(() async {
    base = await Directory.systemTemp.createTemp('manga-page-cache-');
    addTearDown(() => base.delete(recursive: true));
    pages = Directory(p.join(base.path, 'cache', 'pages'));
    store = MangaOfflineStore(base);
    await store.initialize(keepStaging: {}, published: []);
    await store.resumePages(1, 'r1');
    await store.stagePage(1, 0, image);
    final chapter = await store.publish(chapterId: 1, mangaId: 1, pageCount: 1, asCbz: true);
    final cbz = (await store.readerPages(chapter)).single.file;
    final original = await cbz.readAsBytes();
    addTearDown(() async {
      expect(await store.hasPublished(chapter), isTrue);
      expect(await cbz.readAsBytes(), original);
    });
  });

  Future<MangaCachedPageLease> acquire(String key) => store.acquirePage(key, () async => image, incognito: false);

  Future<File> load(String key) async {
    final lease = await acquire(key);
    await lease.release();
    return lease.file;
  }

  test('降档按最近使用次序立即回收，多重租约超额时等最后一次释放', () async {
    final held = await acquire('held');
    final second = await acquire('held');
    final first = await load('first');
    final oldest = await load('second');
    await load('first');
    expect(store.cacheBytes, 3 * image.length);
    expect(await store.setPageCacheLimit(2 * image.length), image.length);
    expect(await oldest.exists(), isFalse);
    expect(await first.exists(), isTrue);
    expect(await store.setPageCacheLimit(image.length - 1), image.length);
    expect(await first.exists(), isFalse);
    expect(store.cacheBytes, image.length);
    await held.release();
    expect(await second.file.readAsBytes(), image);
    await second.release();
    expect(await second.file.exists(), isFalse);
    expect(store.cacheBytes, 0);
    expect(await store.setPageCacheLimit(image.length), 0);
    expect(await (await load('again')).exists(), isTrue);
    expect(await store.clearPageCache(), image.length);
  });

  test('七天到期按最后命中计，跳过在读页和隐身暂存，清理新旧临时文件', () async {
    final old = DateTime.now().toUtc().subtract(const Duration(days: 8));
    final stale = await load('stale');
    final fresh = await load('fresh');
    final held = await acquire('held');
    final hidden = await store.acquirePage('hidden', () async => image, incognito: true);
    for (final file in [stale, fresh, held.file, hidden.file]) {
      await file.setLastModified(old);
    }
    await load('fresh');
    final temp = await File(p.join(pages.path, 'partial.tmp')).writeAsBytes([1, 2]);
    expect(await store.pruneExpiredPageCache(), image.length + 2);
    expect(await temp.exists(), isFalse);
    expect(await stale.exists(), isFalse);
    expect(await fresh.exists(), isTrue);
    expect(await held.file.exists(), isTrue);
    expect(await hidden.file.readAsBytes(), image);
    expect(store.cacheBytes, image.length * 2);
    await held.release();
    await hidden.release();
    expect(await store.pruneExpiredPageCache(), image.length);
    expect(await store.pruneExpiredPageCache(), 0);
    expect(store.cacheBytes, image.length);
  });

  test('仅恢复缓存时跳过过期页，按设定容量保留最新页，不对账离线目录', () async {
    final stale = await load('stale');
    final older = await load('older');
    final fresh = await load('fresh');
    final now = DateTime.now().toUtc();
    await stale.setLastModified(now.subtract(const Duration(days: 8)));
    await older.setLastModified(now.subtract(const Duration(days: 6)));
    final temp = await File(p.join(pages.path, 'partial.tmp')).writeAsBytes([1]);
    final local = MangaOfflineStore(base);
    await local.initializePageCache();
    expect(local.cacheBytes, 2 * image.length);
    expect(await temp.exists(), isFalse);
    expect(await stale.exists(), isFalse);
    expect(await local.setPageCacheLimit(image.length), image.length);
    expect(await older.exists(), isFalse);
    expect(await fresh.exists(), isTrue);
  });

  test('缓存父目录被链接替代时，过期回收、降档和清理都不碰链接目标', () async {
    final file = await load('one');
    final other = await Directory(p.join(base.path, 'local', 'pages')).create(recursive: true);
    final original = await File(p.join(other.path, p.basename(file.path))).writeAsBytes(image);
    await original.setLastModified(DateTime.now().toUtc().subtract(const Duration(days: 8)));
    final temp = await File(p.join(other.path, 'original.tmp')).writeAsBytes([1]);
    await pages.parent.rename(p.join(base.path, 'old-cache'));
    await Link(p.join(base.path, 'cache')).create(other.parent.path);
    expect(await store.pruneExpiredPageCache(), 0);
    expect(await store.setPageCacheLimit(0), 0);
    expect(await store.clearPageCache(), 0);
    expect(await original.readAsBytes(), image);
    expect(await temp.readAsBytes(), [1]);
  }, skip: Platform.isWindows);
}
