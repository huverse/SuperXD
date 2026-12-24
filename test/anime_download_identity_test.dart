import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/gateway/anime/anime_download_queue.dart';
import 'package:superxd/local/anime_offline_store.dart';

const _legacyKey = 'b7755934b7fc1f31315e48d6f94bcc76a44119a436e4f79925981e8aa8eeacff';
const _video = '\x00\x00\x00\x14ftypisom12345678';

AnimeOfflineId _identity([String? digest]) => AnimeOfflineId(
  subjectId: 'bgm:123',
  episodeId: 'ep:main:1',
  sourceId: 'source',
  roadKey: 'road:0',
  sourceDigest: digest,
);

void main() {
  final original = _identity('sha256:${'a' * 64}');
  final remake = _identity('sha256:${'b' * 64}');
  late Directory root;
  late AnimeOfflineStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('anime-download-identity-');
    addTearDown(() => root.delete(recursive: true));
    store = AnimeOfflineStore(root);
    addTearDown(store.close);
    await store.initialize();
  });

  Future<void> prepare(AnimeOfflineId id, {bool publish = true}) async {
    await store.stage(id);
    await store.prepare(id.taskKey, 'e' * 64);
    await store.write(id.taskKey, 'video.mp4', ascii.encode(_video));
    if (publish) await store.commit(id.taskKey);
  }

  Future<AnimeDownloadQueue> recover() async {
    final queue = AnimeDownloadQueue(store: store, onBeforeRequest: () => false);
    addTearDown(queue.close);
    await queue.start();
    return queue;
  }

  test('四字段旧键逐字节兼容，同源同线路两个条目分别恢复，拒绝明文伪装的摘要', () async {
    expect(original.legacy.taskKey, _legacyKey);
    expect(() => _identity('https://media.example.test/show/1').taskKey, throwsFormatException);
    await prepare(original.legacy);
    await prepare(original);
    await prepare(remake);
    final queue = await recover();
    final keys = queue.tasks.map((item) => item.taskKey).toSet();
    expect(keys, {_legacyKey, original.taskKey, remake.taskKey});
    expect(keys, hasLength(3));
    expect(queue.task(_legacyKey)!.id.sourceDigest, isNull);
    final previous = queue.task(_legacyKey)!.id;
    await expectLater(queue.claimLegacy(previous, original), throwsStateError);
    await queue.deleteEpisode(original.taskKey);
    expect(await store.readable(remake.taskKey), isNotNull);
    expect(await store.readable(_legacyKey), isNotNull);
    await queue.deleteEpisode(_legacyKey);
    expect(store.resumeLegacy(original.legacy).sourceDigest, isNull);
  });

  test('仅显式认领后迁移成品，旧播放代次撤销，重开后配额及文件保持一致', () async {
    await prepare(original.legacy);
    final queue = await recover();
    final lease = await store.publication(_legacyKey);
    final previous = queue.tasks.single.id;
    store.quotaBytes = store.usedBytes;
    await expectLater(queue.claimLegacy(previous, original), throwsA(isA<AnimeOfflineQuotaExceeded>()));
    expect(lease!.isCurrent(), isTrue);
    expect(queue.tasks.single.taskKey, _legacyKey);
    store.quotaBytes = AnimeOfflineStore.defaultQuotaBytes;
    await queue.claimLegacy(previous, original);
    expect(lease.isCurrent(), isFalse);
    expect(store.resumeLegacy(original.legacy).taskKey, original.taskKey);
    expect(queue.tasks.single.taskKey, original.taskKey);
    expect(await store.readable(_legacyKey), isNull);
    await queue.close();
    final total = store.usedBytes;
    final restored = await recover();
    expect(store.usedBytes, total);
    expect(restored.tasks.single.id.sourceDigest, original.sourceDigest);
    expect(store.resumeLegacy(original.legacy).taskKey, original.taskKey);
    final dir = await store.readable(original.taskKey);
    expect(await File('${dir!.path}/video.mp4').readAsBytes(), ascii.encode(_video));
    await restored.deleteEpisode(original.taskKey);
    expect(store.resumeLegacy(original.legacy).sourceDigest, isNull);
    expect(store.usedBytes, 0);
  });

  test('迁移在目录更名前中断，仍按四字段旧任务恢复', () async {
    await prepare(original.legacy);
    final meta = File('${store.root.path}/$_legacyKey/meta.json');
    final contents = jsonDecode(await meta.readAsString()) as Map<String, Object?>;
    (contents['id'] as List<Object?>).add(original.sourceDigest);
    contents['claim'] = true;
    await meta.writeAsString(jsonEncode(contents));
    final queue = await recover();
    expect(queue.tasks.single.taskKey, _legacyKey);
    expect(queue.tasks.single.id.sourceDigest, isNull);
    expect(await store.readable(_legacyKey), isNotNull);
    await queue.claimLegacy(queue.tasks.single.id, remake);
    expect(await store.readable(remake.taskKey), isNotNull);
  });

  test('旧暂存重选版本后保留核验过的分片，不隐式启动网络请求', () async {
    await prepare(original.legacy, publish: false);
    final queue = await recover();
    await queue.claimLegacy(queue.tasks.single.id, original);
    await queue.close();
    final restored = await recover();
    expect(restored.tasks.single.taskKey, original.taskKey);
    expect(restored.tasks.single.status, AnimeDownloadStatus.paused);
    expect(restored.tasks.single.needsSource, isTrue);
    await store.prepare(original.taskKey, 'e' * 64);
    expect(await store.hasFile(original.taskKey, 'video.mp4'), isTrue);
    await restored.deleteEpisode(original.taskKey);
    expect(store.usedBytes, 0);
  });

  test('播放进度读写保留摘要，旧进度不猜版本，外部地址不可写入摘要字段', () {
    final progress = AnimeWatchProgress(
      subjectId: original.subjectId,
      episodeId: original.episodeId,
      sourceId: original.sourceId,
      roadKey: original.roadKey,
      updatedAt: DateTime.utc(2026),
      sourceDigest: original.sourceDigest,
    ).toJson();
    expect(AnimeWatchProgress.fromJson(progress).sourceDigest, original.sourceDigest);
    progress.remove('sourceDigest');
    expect(AnimeWatchProgress.fromJson(progress).sourceDigest, isNull);
    progress['sourceDigest'] = 'https://media.example.test/show/1';
    expect(() => AnimeWatchProgress.fromJson(progress), throwsFormatException);
  });

  test('公开条目仅供本机恢复，不改变离线任务键，敏感引用或摘要不匹配时只保留摘要', () async {
    for (final (ref, keep) in [
      ('https://source.example.org/show/1', true),
      ('http://source.example.org:8080/show?id=7', true),
      ('series-1', true),
      ('https://source.example.org/show?token=example', false),
      ('https://source.example.org/show/session/example', false),
      ('https://source.example.org/show#private', false),
      ('https://source.example.org/play/video.mp4', false),
      ('https://127.0.0.1/show', false),
    ]) {
      final digest = animeSourceRefDigest(ref);
      final binding = AnimeSourceBinding(
        subjectId: 'show', sourceId: 'src', sourceSubjectId: digest, sourceRef: ref, updatedAt: DateTime.utc(2026),
      );
      final json = binding.toJson();
      expect(json['sourceRef'], keep ? ref : null);
      expect(AnimeSourceBinding.fromJson(json).sourceRef, keep ? ref : null);
      json['sourceRef'] = 'different';
      expect(AnimeSourceBinding.fromJson(json).sourceRef, isNull);
      final id = AnimeOfflineId(
        subjectId: original.subjectId, episodeId: original.episodeId, sourceId: original.sourceId,
        roadKey: original.roadKey, sourceDigest: digest, sourceRef: ref, searchAlias: 'token=example',
      );
      expect(id.taskKey, _identity(digest).taskKey);
      await store.stage(id);
      final meta = File('${store.root.path}/.staging/${id.taskKey}/meta.json');
      final saved = jsonDecode(await meta.readAsString());
      expect(saved['sourceRef'], keep ? ref : null);
      expect(saved['searchAlias'], isNull);
    }
  });
}
