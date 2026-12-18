// 参照 Mihon (Apache-2.0) BackupStreamTest 的协议场景，均为合成数据。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/local/manga_tachibk_codec.dart';

const _codec = MangaTachibkCodec();
const _max = 0x7fffffffffffffff;
const _min = -9223372036854775808;
const _source = MihonSourceId(3100117499901280806);

final _books = [
  BackupManga(
    source: _source,
    url: '/a',
    title: '甲',
    artist: '画师甲',
    author: '作者甲',
    description: '描述',
    genre: ['推理', '校园'],
    status: 2,
    thumbnailUrl: '/cover',
    dateAdded: 1700000000123,
    viewer: 4,
    chapters: [
      BackupChapter(
        url: '/ch1',
        name: '序',
        scanlator: '旧组',
        read: true,
        bookmark: true,
        lastPageRead: 42,
        dateFetch: 1700000000123,
        dateUpload: 1690000000123,
        chapterNumber: 1.25,
        sourceOrder: -3,
        memo: utf8.encode('{"a":1}'),
        volume: '2',
        number: '1.25a',
        scanlators: ['组甲', '组乙'],
        language: 'zh',
        contentAccess: 3,
        note: '附注',
        unlockAt: 1700000000124,
        thumbnailUrl: '/img',
        thumbnailAspectRatio: 1.2345678901,
        views: 99,
        likes: 33,
        hasMusic: true,
      ),
      BackupChapter(url: '/ch2', name: '二', scanlator: '', number: '2.5'),
    ],
    categories: [0, 2, _max],
    tracking: const [
      BackupTracking(
        syncId: 2,
        libraryId: _min,
        mediaIdInt: 99,
        trackingUrl: '/t',
        title: '追踪',
        lastChapterRead: 7.5,
        totalChapters: 9,
        score: 8.75,
        status: 1,
        startedReadingDate: 1000000000123,
        finishedReadingDate: 1700000000123,
        private: true,
        mediaId: _max,
      ),
      BackupTracking(syncId: 3, libraryId: _max, mediaId: -20),
    ],
    favorite: false,
    chapterFlags: -2147483648,
    viewerFlags: 1028,
    history: const [
      BackupHistory(url: '/ch1', lastRead: _max, readDuration: 60),
    ],
    updateStrategy: UpdateStrategy.onlyFetchOnce,
    favoriteModifiedAt: 1600000000,
    excludedScanlators: ['组丙'],
    notes: '备注',
    initialized: true,
    memo: utf8.encode('{"k":"v"}'),
    nextUpdate: 1700000000125,
    altTitles: ['别名'],
    banner: '/b',
    language: 'zh',
    contentRating: 1,
    score: 92,
    readingMode: 2,
    votes: 1234,
    originalLanguage: 'en',
    externalLinks: const [
      BackupExternalLink(label: '页面', url: '/web', language: 'en'),
    ],
    trackers: {'bangumi': 'abc-23', 'other': 'xyz-45'},
    views: 8888,
    likes: 7777,
    followers: 6666,
    extraInfo: const [BackupExtraInfo(label: '标签', value: '说明')],
  ),
  BackupManga(source: const MihonSourceId(_max), url: '/b', viewer: 2),
  BackupManga(
    source: const MihonSourceId(-13),
    url: '/c',
    description: '字' * 300,
    chapters: List.generate(
      200,
      (i) => BackupChapter(url: '/c/$i', name: '篇$i'),
    ),
  ),
];

final _metadata = Backup(
  backupCategories: const [
    BackupCategory(name: '甲', order: 2, id: -1, flags: _max),
    BackupCategory(name: '乙'),
  ],
  backupSources: const [
    BackupSource(name: '甲源', sourceId: _source, language: 'zh'),
    BackupSource(sourceId: MihonSourceId(_min)),
  ],
  backupPreferences: [
    const BackupPreference(key: 'int', value: IntPreferenceValue(-7)),
    const BackupPreference(key: 'long', value: LongPreferenceValue(_max)),
    const BackupPreference(key: 'float', value: FloatPreferenceValue(0.25)),
    const BackupPreference(
      key: '__PRIVATE_demo',
      value: StringPreferenceValue('示例'),
    ),
    const BackupPreference(key: 'flag', value: BooleanPreferenceValue(false)),
    BackupPreference(key: 'tags', value: StringSetPreferenceValue(['甲', '乙'])),
    BackupPreference(key: 'empty', value: StringSetPreferenceValue([])),
    const BackupPreference(key: 'zero', value: IntPreferenceValue(0)),
  ],
  backupSourcePreferences: [
    BackupSourcePreferences(
      sourceKey: 'source_3100117499901280806',
      prefs: const [
        BackupPreference(
          key: '__APP_STATE_timer',
          value: BooleanPreferenceValue(true),
        ),
        BackupPreference(key: 'unknown', value: StringPreferenceValue('en')),
      ],
    ),
  ],
  backupExtensionStores: const [
    BackupExtensionStore(
      indexUrl: 'https://example.invalid/i',
      name: '示例',
      badgeLabel: '标签',
      contactWebsite: 'https://example.invalid/w',
      signingKey: 'test-only',
      contactDiscord: '示例频道',
      isLegacy: false,
      extensionListUrl: '/list',
      iconUrl: '/icon',
    ),
  ],
);

Backup _backup() => Backup(
  backupManga: _books,
  backupCategories: _metadata.backupCategories,
  backupSources: _metadata.backupSources,
  backupPreferences: _metadata.backupPreferences,
  backupSourcePreferences: _metadata.backupSourcePreferences,
  backupExtensionStores: _metadata.backupExtensionStores,
);

Future<List<int>> _collect(Stream<List<int>> stream) =>
    stream.fold(<int>[], (all, part) => all..addAll(part));

Future<List<int>> _raw(Backup backup) =>
    _collect(_codec.encode(backup, compressed: false));

Stream<List<int>> _split(List<int> data) async* {
  yield [];
  for (final byte in data) {
    yield [byte];
  }
}

Future<void> _invalid(
  List<int> data, [
  BackupLimits limits = const BackupLimits(),
]) => expectLater(
  MangaTachibkCodec(limits: limits).inspect(Stream.value(data)),
  throwsFormatException,
);

void main() {
  test('整包与逐本写出等价，按单字节切分读取 Gzip 与裸包', () async {
    final raw = await _raw(_backup());
    expect(raw.first, 0x0a);
    final chunks = await _codec
        .encodeStream(
          Stream.fromIterable(_books),
          metadata: _metadata,
          compressed: false,
        )
        .toList();
    expect(chunks.length, _books.length + 1);
    expect(chunks.expand((e) => e), raw);
    expect(chunks.last, await _raw(_metadata));
    final zipped = await _collect(_codec.encode(_backup()));
    expect(zipped.take(2), [31, 139]);
    expect(gzip.decode(zipped), raw);
    for (final data in [raw, zipped]) {
      final entries = <BackupManga>[];
      final report = await _codec.decode(_split(data), onManga: entries.add);
      expect(report.metadata.backupManga, isEmpty);
      expect(report.mangaCount, 3);
      expect(report.chapterCount, 202);
      expect(report.expandedBytes, raw.length);
      expect(report.isGzip, data == zipped);
      expect(
        report.sourceIds.map((id) => id.value),
        unorderedEquals([_source.value, _max, -13]),
      );
      expect(report.trackerIds, unorderedEquals([2, 3]));
      expect(
        await _collect(
          _codec.encodeStream(
            Stream.fromIterable(entries),
            metadata: report.metadata,
            compressed: false,
          ),
        ),
        raw,
      );
    }
  });

  test('字符串开头的 U+FEFF 属于值，非法 UTF-8 异常不携带原始数据', () async {
    final raw = await _raw(
      Backup(
        backupManga: [
          BackupManga(
            source: _source,
            url: '\ufeff/a',
            genre: ['\ufeff\ufeff甲'],
          ),
        ],
      ),
    );
    final books = <BackupManga>[];
    await _codec.decode(Stream.value(raw), onManga: books.add);
    expect(books.single.url, '\ufeff/a');
    expect(books.single.genre.single, '\ufeff\ufeff甲');
    await expectLater(
      _codec.inspect(Stream.value([10, 5, 8, 0, 18, 1, 255])),
      throwsA(isA<FormatException>().having((e) => e.source, 'source', isNull)),
    );
  });

  test('手写线格式向量，缺省收藏为真，显式默认值不会消失', () async {
    // 源为本地 0，URL /，旧 viewer 2，显式 #100 true、#103 0。
    final raw = [10, 13, 8, 0, 18, 1, 47, 112, 2, 0xa0, 6, 1, 0xb8, 6, 0];
    final entries = <BackupManga>[];
    await _codec.decode(Stream.value(raw), onManga: entries.add);
    final book = entries.single;
    expect(book.source.isLocal, isTrue);
    expect(book.url, '/');
    expect(book.viewer, 2);
    expect(book.effectiveViewerFlags, 0);
    expect(book.favoriteInFile, isTrue);
    expect(book.titleInFile, isNull);
    expect(book.title, '');
    expect(book.memo, utf8.encode('{}'));
    expect(book.updateStrategy, UpdateStrategy.alwaysUpdate);
    expect(await _raw(Backup(backupManga: entries)), raw);
    final old = [10, 7, ...raw.sublist(2, 9)];
    await _codec.decode(Stream.value(old), onManga: entries.add);
    expect(entries.last.favoriteInFile, isNull);
    expect(entries.last.favorite, isTrue);
    expect(entries.last.effectiveViewerFlags, 2);
  });

  test('章节、分类、历史、追踪与原始 ID 保真，兼容字段保持独立', () async {
    final entries = <BackupManga>[];
    await _codec.decode(_codec.encode(_backup()), onManga: entries.add);
    final b = entries.first;
    expect(b.source.decimal, '3100117499901280806');
    expect(b.title, '甲');
    expect(b.genre, ['推理', '校园']);
    expect(b.favorite, isFalse);
    expect(b.dateAdded, 1700000000123);
    expect(b.favoriteModifiedAt, 1600000000);
    expect(b.viewer, 4);
    expect(b.effectiveViewerFlags, 1028);
    expect(b.chapterFlags, -2147483648);
    expect(b.readingMode, 2);
    expect(b.categories, [0, 2, _max]);
    expect(b.tracking.first.libraryId, _min);
    expect(b.tracking.first.mediaId, _max);
    expect(b.tracking.first.effectiveMediaId, 99);
    expect(b.tracking.first.lastChapterRead, 7.5);
    expect(b.tracking.first.score, 8.75);
    expect(b.tracking.last.effectiveMediaId, -20);
    expect(b.trackers, {'bangumi': 'abc-23', 'other': 'xyz-45'});
    expect(b.history.single.lastRead, _max);
    expect(b.history.single.readDuration, 60);
    expect(b.updateStrategy, UpdateStrategy.onlyFetchOnce);
    expect(b.externalLinks.single.label, '页面');
    expect(b.extraInfo.single.value, '说明');
    expect(b.followers, 6666);
    final c = b.chapters.first;
    expect(c.scanlator, '旧组');
    expect(c.scanlators, ['组甲', '组乙']);
    expect(c.chapterNumber, 1.25);
    expect(c.number, '1.25a');
    expect(c.sourceOrder, -3);
    expect(c.thumbnailAspectRatio, 1.2345678901);
    expect(c.memo, utf8.encode('{"a":1}'));
    expect(c.hasMusic, isTrue);
    expect(b.chapters.last.scanlator, '');
    expect(b.chapters.last.scanlators, isEmpty);
    expect(b.chapters.last.number, '2.5');
    expect(b.chapters.last.thumbnailAspectRatio, 1.0);
    expect(entries.last.chapters.last.name, '篇199');
  });

  test('六类偏好与空集合使用 Kotlin 多态包装，仓库和偏好只进入待审区', () async {
    final bytes = await _raw(_metadata);
    final text = utf8.decode(bytes, allowMalformed: true);
    for (final type in [
      'Int',
      'Long',
      'Float',
      'String',
      'Boolean',
      'StringSet',
    ]) {
      expect(
        text,
        contains(
          'eu.kanade.tachiyomi.data.backup.models.${type}PreferenceValue',
        ),
      );
    }
    final report = await _codec.inspect(Stream.value(bytes));
    final m = report.metadata;
    expect(m.backupSources.first.sourceId.decimal, _source.decimal);
    expect(m.backupSources.last.sourceId.value, _min);
    expect(m.backupCategories.first.flags, _max);
    expect(m.backupCategories.last.orderInFile, isNull);
    expect(report.pendingStoreCount, 1);
    expect(report.pendingPreferenceCount, 10);
    expect(report.sensitivePreferenceCount, 2);
    expect(m.backupExtensionStores.single.review, BackupReview.pending);
    expect(m.backupExtensionStores.single.isLegacy, isFalse);
    expect(m.backupExtensionStores.single.signingKey, 'test-only');
    final prefs = m.backupPreferences;
    expect((prefs[0].value as IntPreferenceValue).value, -7);
    expect((prefs[1].value as LongPreferenceValue).value, _max);
    expect((prefs[2].value as FloatPreferenceValue).value, 0.25);
    expect((prefs[3].value as StringPreferenceValue).value, '示例');
    expect(prefs[3].review, BackupReview.sensitive);
    expect((prefs[4].value as BooleanPreferenceValue).value, isFalse);
    expect((prefs[5].value as StringSetPreferenceValue).value, {'甲', '乙'});
    expect((prefs[6].value as StringSetPreferenceValue).value, isEmpty);
    expect((prefs[7].value as IntPreferenceValue).value, 0);
    final source = m.backupSourcePreferences.single;
    expect(source.prefs.first.review, BackupReview.sensitive);
    expect(source.prefs.last.review, BackupReview.pending);
    expect(source.sourceKey, 'source_3100117499901280806');
    final corrupt = List<int>.from(bytes);
    final index = latin1.decode(bytes).indexOf('IntPreferenceValue');
    corrupt[index] = 0x58;
    await _invalid(corrupt);
  });

  test('只计数跳过内容，投影只读源、地址、追踪，完整预检仍拒绝坏章节', () async {
    final bytes = await _raw(_backup());
    final counted = await _codec.readMetadata(_split(bytes));
    expect(counted.mangaCount, 3);
    expect(await _raw(counted.metadata), await _raw(_metadata));
    final tracks = <(int, String, List<int>)>[];
    final projected = await _codec.readMetadata(
      Stream.value(bytes),
      onTracking: (id, url, items) {
        tracks.add((
          id.value,
          url,
          [for (final item in items) item.effectiveMediaId],
        ));
      },
    );
    expect(projected.mangaCount, 3);
    expect(await _raw(projected.metadata), await _raw(_metadata));
    expect(tracks.first.$1, _source.value);
    expect(tracks.first.$2, '/a');
    expect(tracks.first.$3, [99, -20]);
    final bad = [10, 8, 8, 1, 18, 0, 130, 1, 1, 0];
    expect((await _codec.readMetadata(Stream.value(bad))).mangaCount, 1);
    await _codec.readMetadata(Stream.value(bad), onTracking: (_, _, _) {});
    await _invalid(bad);
  });

  test('元数据可插在任意两本之间，未知的四种合法 wire 均跳过', () async {
    final raw = <int>[
      ...await _raw(Backup(backupSources: _metadata.backupSources)),
      ...await _raw(Backup(backupManga: [_books[0]])),
      24,
      150,
      1,
      33,
      42,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      ...await _raw(
        Backup(
          backupManga: [_books[1]],
          backupCategories: _metadata.backupCategories,
        ),
      ),
      45,
      42,
      0,
      0,
      0,
      50,
      2,
      0,
      255,
      ...await _raw(Backup(backupPreferences: _metadata.backupPreferences)),
      ...await _raw(
        Backup(
          backupManga: [_books[2]],
          backupExtensionStores: _metadata.backupExtensionStores,
        ),
      ),
      ...await _raw(
        Backup(backupSourcePreferences: _metadata.backupSourcePreferences),
      ),
    ];
    final entries = <BackupManga>[];
    final report = await _codec.decode(_split(raw), onManga: entries.add);
    expect(await _raw(report.metadata), await _raw(_metadata));
    expect(
      await _raw(Backup(backupManga: entries)),
      await _raw(Backup(backupManga: _books)),
    );
  });

  test('空备份支持裸包与 Gzip', () async {
    expect(await _raw(Backup()), isEmpty);
    for (final compressed in [true, false]) {
      final report = await _codec.inspect(
        _codec.encode(Backup(), compressed: compressed),
      );
      expect(report.mangaCount, 0);
      expect(report.expandedBytes, 0);
    }
  });

  test('逐本等待隔离写入，回调失败时保留原错并关闭上游', () async {
    final events = <String>[];
    final failure = StateError('测试失败');
    Stream<BackupManga> produce() async* {
      try {
        for (final b in _books) {
          events.add('读${b.url}');
          yield b;
        }
      } finally {
        events.add('关闭');
      }
    }

    await expectLater(
      _codec.decode(
        _codec.encodeStream(produce(), compressed: false),
        onManga: (b) async {
          await Future<void>.delayed(Duration.zero);
          events.add('写${b.url}');
          if (b.url == '/b') throw failure;
        },
      ),
      throwsA(same(failure)),
    );
    expect(events, ['读/a', '写/a', '读/b', '写/b', '关闭']);
  });

  test('消息与元数据截断、坏 tag、错 wire、溢出与负长度一律拒收', () async {
    final raw = await _raw(_backup());
    final boundary = (await _raw(Backup(backupManga: _books))).length;
    for (final cut in [boundary - 1, boundary + 1, raw.length - 1]) {
      await _invalid(raw.sublist(0, cut));
    }
    for (final bad in [
      [0],
      [0, 0],
      [2, 0],
      [0x0f],
      [0x0a, 0x10, 1],
      [0x0a, 2, 15, 0],
      [11, 0],
      [12, 0],
      [14, 0],
      [8, 1],
      [0x80, 0],
      List.filled(11, 255),
      [24, ...List.filled(9, 255), 2],
      [10, ...List.filled(9, 255), 1],
      [10, 128, 128, 128, 128, 8],
      [10, 0],
      [10, 2, 8, 0],
      [10, 4, 10, 0, 18, 0],
      [10, 5, 8, 0, 18, 1, 255],
      [10, 6, 8, 1, 8, 2, 18, 0],
      [10, 7, 8, 0, 18, 0, 160, 6, 3],
      [10, 7, 8, 0, 18, 0, 200, 6, 99],
      [10, 7, 8, 0, 18, 0, 25, 1, 0],
      [33, 1],
      [45, 2],
      [50, 3, 1],
    ]) {
      await _invalid(bad);
    }
  });

  test('拒收三种 JSON 开头，损坏和截断的 Gzip 尾部', () async {
    for (final second in [0x7d, 0x22, 0x0a]) {
      await expectLater(
        _codec.inspect(_split([0x7b, second])),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('JSON'),
          ),
        ),
      );
    }
    final zipped = gzip.encode(await _raw(_backup()));
    for (var cut = 1; cut <= 8; cut++) {
      await _invalid(zipped.sublist(0, zipped.length - cut));
    }
    for (final offset in [1, 4, 5, 8]) {
      final bad = [...zipped];
      bad[bad.length - offset] ^= 1;
      await _invalid(bad);
    }
    await _invalid([...zipped]..removeAt(zipped.length - 9));
    await _invalid([...gzip.encode([])]..removeAt(11));
    await _invalid([...zipped, 0]);
    await _invalid([31, 139]);
  });

  test('输入、解压、元数据、单条、深度、字段数和书数分别限额', () async {
    final raw = await _raw(_backup());
    final zipped = gzip.encode(raw);
    await _invalid(zipped, BackupLimits(maxCompressedBytes: zipped.length - 1));
    await _invalid(zipped, BackupLimits(maxExpandedBytes: raw.length - 1));
    await _invalid(raw, BackupLimits(maxExpandedBytes: raw.length - 1));
    await _invalid(raw, const BackupLimits(maxEntryBytes: 100));
    await _invalid(raw, const BackupLimits(maxMetadataBytes: 10));
    await _invalid(raw, const BackupLimits(maxDepth: 1));
    await _invalid(raw, const BackupLimits(maxFieldsPerEntry: 10));
    await _invalid(raw, const BackupLimits(maxMetadataFields: 5));
    await _invalid(raw, const BackupLimits(maxManga: 2));
    await _invalid(raw, const BackupLimits(maxDistinctIds: 1));
    final nested = await _raw(
      Backup(backupSourcePreferences: _metadata.backupSourcePreferences),
    );
    await _invalid(nested, const BackupLimits(maxDepth: 3));
    final payload = await _raw(
      Backup(
        backupManga: [
          BackupManga(source: _source, url: '/', description: 'x' * (2 << 20)),
        ],
      ),
    );
    final small = gzip.encode(payload);
    expect(small.length, lessThan(4096));
    await _invalid(small, const BackupLimits(maxExpandedBytes: 64 << 10));
    await expectLater(
      const MangaTachibkCodec(limits: BackupLimits(maxEntryBytes: 32))
          .encode(_backup())
          .drain<void>(),
      throwsFormatException,
    );
  });

  test('集合与字节不受外部突变影响，侧车元数据与标准包独立', () {
    final list = ['a'];
    final bytes = [123, 125];
    final map = {'a': 'b'};
    final b = BackupManga(
      source: _source,
      url: '/',
      memo: bytes,
      genre: list,
      trackers: map,
    );
    final tags = StringSetPreferenceValue(list);
    final sidecar = MangaSidecarMeta(
      version: 1,
      backupSha256: '0' * 64,
      cipherSuite: 'test',
      keyDerivation: 'test',
      salt: bytes,
      nonce: bytes,
      authenticationTag: bytes,
      createdAt: DateTime(2026),
    );
    list.add('b');
    bytes[0] = 0;
    map.clear();
    expect(b.genre, ['a']);
    expect(b.trackers, {'a': 'b'});
    expect(b.memo, [123, 125]);
    expect(tags.value, {'a'});
    expect(sidecar.nonce, [123, 125]);
    expect(sidecar.createdAtUtc.isUtc, isTrue);
    expect(() => b.memo[0] = 1, throwsUnsupportedError);
    expect(() => b.genre.add('c'), throwsUnsupportedError);
    expect(() => tags.value.add('c'), throwsUnsupportedError);
    expect(() => b.trackers.clear(), throwsUnsupportedError);
  });

  test('protoc --decode_raw 交叉核对顶层、64 位值、浮点和兼容字段号', () async {
    final raw = await _raw(_backup());
    final process = await Process.start('protoc', ['--decode_raw']);
    final out = process.stdout.transform(utf8.decoder).join();
    final err = process.stderr.transform(utf8.decoder).join();
    process.stdin.add(raw);
    await process.stdin.close();
    expect(await process.exitCode, 0, reason: await err);
    final text = await out;
    for (final tag in [1, 2, 101, 104, 105, 106]) {
      expect(text, contains(RegExp('^$tag \\{', multiLine: true)));
    }
    for (final field in [
      '1: 3100117499901280806',
      '13: 1700000000123',
      '14: 4',
      '16 {',
      '9: 0x3fa00000',
      '15: "1.25a"',
      '17: 9223372036854775807',
      '18 {',
      '2: 9223372036854775808',
      '3: 99',
      '100: 9223372036854775807',
      '100: 0',
      '103: 1028',
      '107: 1600000000',
      '123 {',
      '127 {',
      'eu.kanade.tachiyomi.data.backup.models.BooleanPreferenceValue',
    ]) {
      expect(text, contains(field));
    }
  }, skip: _hasProtoc() ? false : '当前环境未安装 protoc');
}

bool _hasProtoc() {
  try {
    return Process.runSync('protoc', ['--version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}
