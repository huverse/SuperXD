import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';

void main() {
  final source = MangaSourceKey(
    runtimeKind: MangaRuntimeKind.https,
    issuerOrInstance: 'synthetic',
    packageId: 'demo',
    stableKey: 'tachidesk',
  );
  test('Mihon 默认源编号与十进制字符串精确往返', () {
    final id = MihonSourceId.computeDefaultId('tachidesk', 'en', 1);
    expect(id.value, 3100117499901280806);
    expect(MihonSourceId.parse(id.decimal), id);
    expect(MihonSourceId.parse('9223372036854775807').decimal, '9223372036854775807');
    expect(MihonSourceId.local.isLocal, isTrue);
    expect(() => MihonSourceId.remote(0), throwsFormatException);
  });
  test('原页和锚点保留章节与版本，拒绝无效坐标和页序', () {
    final chapter = (book: (source: source, bookId: 'book'), chapterId: 'chapter');
    final page = PageRef(chapter: chapter, pageIndex: 2, revision: 'r1');
    final anchor = ReadingAnchor(page: page, x: .4, y: .9, half: PageHalf.right, sequence: 3);
    expect((anchor.pageIndex, anchor.revision, anchor.half), (2, 'r1', PageHalf.right));
    expect(() => ReadingAnchor(page: page, x: 2, y: 0, sequence: 0), throwsFormatException);
    expect(() => PageRef(chapter: chapter, pageIndex: -1, revision: 'r1'), throwsRangeError);
  });
  test('定时解锁缺失时间或访问码未知按锁定处理', () {
    expect(ChapterAccessState.fromCode(0), ChapterAccessState.open);
    expect(ChapterAccessState.fromCode(1), ChapterAccessState.unlocked);
    expect(ChapterAccessState.fromCode(3), ChapterAccessState.locked);
    expect(ChapterAccessState.fromCode(3, unlockAt: DateTime.utc(2027)), ChapterAccessState.scheduled);
    expect(ChapterAccessState.fromCode(99), ChapterAccessState.locked);
  });
  test('灰度开关默认关闭，Mihon 枚举顺序与冻结基线一致', () {
    expect(featureFlags.singleWhere((item) => item.id == 'toolbox.manga'), same(mangaFlag));
    expect(mangaFlag.fallback, false);
    expect(MangaReadingMode.values.map((mode) => mode.name), [
      'followDefault',
      'ltr',
      'rtl',
      'vertical',
      'webtoon',
      'continuousVertical',
    ]);
    expect(MangaStatus.values.map((status) => status.name), [
      'unknown',
      'ongoing',
      'completed',
      'licensed',
      'publishingFinished',
      'cancelled',
      'onHiatus',
      'dropped',
      'upcoming',
    ]);
    expect(ContentRating.values, [
      ContentRating.everyone,
      ContentRating.teen,
      ContentRating.mature,
      ContentRating.adults,
    ]);
    expect(UpdateStrategy.values, [UpdateStrategy.alwaysUpdate, UpdateStrategy.onlyFetchOnce]);
  });

  test('保留负值、零与 64 位极值，JSON 不隐式变成浮点数', () {
    expect(MihonSourceId.computeDefaultId('TachiDesk', 'en', 1).decimal, '3100117499901280806');
    for (final text in ['-9223372036854775808', '9223372036854775807', '-2', '0', '9007199254740993']) {
      final parsed = MihonSourceId.parse(text);
      expect(parsed.toString(), text);
      expect(jsonDecode(jsonEncode(parsed)), text);
      expect(parsed.isLocal, text == '0');
    }
    for (final text in ['-9223372036854775809', '9223372036854775808', '1.0', '+1', ' 1', '0x01', '']) {
      expect(() => MihonSourceId.parse(text), throwsFormatException);
    }
  });

  test('来源按实例隔离，分页结果冻结', () {
    MangaSourceKey key(String instance) => MangaSourceKey(
      runtimeKind: MangaRuntimeKind.https,
      issuerOrInstance: instance,
      packageId: 'demo',
      stableKey: 'tachidesk',
    );
    expect({source, key('synthetic'), key('other')}, hasLength(2));
    expect(() => key('  '), throwsFormatException);
    final list = [source];
    final batch = MangaBatch(items: list, revision: 'r', complete: false, nextCursor: 'n');
    list.clear();
    expect(batch.items, [source]);
    expect(batch.items.clear, throwsUnsupportedError);
    expect((batch.complete, batch.nextCursor), (false, 'n'));
  });

  test('页面租约并发归还只执行一次，等待同一结果并传播错误', () async {
    final pending = Completer<void>();
    var calls = 0;
    final lease = PageLease(
      opaqueHandle: 'token',
      mime: 'image/jpeg',
      length: 42,
      digest: 'digest',
      generation: 1,
      release: () {
        calls++;
        return pending.future;
      },
    );
    final first = lease.close();
    expect(identical(first, lease.close()), isTrue);
    expect(calls, 1);
    final check = expectLater(first, throwsStateError);
    pending.completeError(StateError('synthetic'));
    await check;
    await expectLater(lease.close(), throwsStateError);
    expect(calls, 1);
  });

  test('脚本计划冻结请求头，续跑状态必须是受限的 JSON', () {
    final headers = {'accept': 'text/plain'};
    final plan = MangaHttpPlan(method: 'GET', uri: Uri.https('synthetic.example', '/'), headers: headers);
    headers.clear();
    expect(plan.headers['accept'], 'text/plain');
    expect(plan.headers.clear, throwsUnsupportedError);
    expect(() => MangaHttpPlan(method: 'GET', uri: Uri.http('synthetic.example', '/')), throwsFormatException);
    expect(NeedHttp(plan, '{}').continuation, '{}');
    expect(() => NeedHttp(plan, 'broken'), throwsFormatException);
    expect(() => NeedHttp(plan, jsonEncode('例' * 22000)), throwsFormatException);
    final request = MangaRequest(
      requestId: 'id',
      sessionGeneration: 1,
      authorizationGeneration: 2,
      purpose: MangaPurpose.browse,
      userInitiated: true,
      timeout: Duration.zero,
      cancel: Future.value(),
    );
    expect(request.remaining, Duration.zero);
  });
}
