import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_url.dart';
import 'package:superxd/toolbox/short_video/media_resource.dart';
import 'package:superxd/toolbox/short_video/parse_result.dart';
import 'package:superxd/toolbox/download/toolbox_download_manager.dart';

import 'toolbox_test_support.dart';

void main() {
  late ToolboxFixture fixture;
  setUp(() async {
    fixture = ToolboxFixture();
    await fixture.initialize();
  });
  tearDown(() async {
    await fixture.close();
  });
  ParseResult single(MediaKind kind, String name) => ParseResult(
    sourceUrl: Uri.parse('https://example.com/$name'),
    providerId: 'bugpk',
    title: '',
    author: '',
    resources: [
      MediaResource(
        id: 'media',
        kind: kind,
        url: Uri.parse('https://cdn.example.com/$name'),
        label: '媒体',
      ),
    ],
  );

  test('权限弹窗未结束时不暴露尚未入队的可取消任务', () async {
    fixture.transfer.notificationPermission = Completer<void>();
    final started = fixture.downloadVideo(ToolboxFixture.video);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(fixture.manager.forTool('short_video'), isEmpty);
    expect(fixture.transfer.enqueueCount, 0);
    fixture.transfer.notificationPermission!.complete();
    final id = await started;
    expect(fixture.manager.byId(id)!.state, ToolboxDownloadState.queued);
  });

  test('入队中取消必须等待入队完成，不能取消后复活下载', () async {
    fixture.transfer.enqueueGate = Completer<void>();
    final starting = fixture.downloadVideo(ToolboxFixture.video);
    for (var attempt = 0; attempt < 2000 && fixture.manager.forTool('short_video').isEmpty; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    if (fixture.manager.forTool('short_video').isEmpty) fail('等待超时：下载任务登记到短视频工具');
    final id = fixture.manager.forTool('short_video').single.id;
    final cancelling = fixture.manager.cancel(id);
    fixture.transfer.enqueueGate!.complete();
    await starting;
    await cancelling;
    expect(fixture.manager.byId(id)!.state, ToolboxDownloadState.cancelled);
    expect(fixture.transfer.records.containsKey(id), isFalse);
  });

  test('重复点击只入队一次，校验后成功发布才标已保存', () async {
    final ids = await Future.wait([
      fixture.downloadVideo(ToolboxFixture.video),
      fixture.downloadVideo(ToolboxFixture.video),
    ]);
    expect(ids[0], ids[1]);
    expect(fixture.transfer.enqueueCount, 1);
    await fixture.finish(ids[0], ToolboxFixture.mp4, mimeType: 'video/mp4');
    await fixture.waitFor(ids[0], ToolboxDownloadState.saved);
    expect(fixture.manager.byId(ids[0])!.savedUri, isNotNull);
    expect(fixture.manager.byId(ids[0])!.url, isNull);
    expect(
      await fixture.manager.file(fixture.manager.byId(ids[0])!).exists(),
      isFalse,
    );
  });

  test('HTML错误页不能伪装视频保存，错误任务清掉临时文件', () async {
    final id = await fixture.downloadVideo(ToolboxFixture.video);
    await fixture.finish(
      id,
      '<html>not a video</html>'.codeUnits,
      mimeType: 'text/html',
    );
    await fixture.waitFor(id, ToolboxDownloadState.failed);
    expect(fixture.publisher.calls, 0);
    expect(
      await fixture.manager.file(fixture.manager.byId(id)!).exists(),
      isFalse,
    );
  });

  test('保存失败或导出没交回地址时保留私有源文件，不误报成功且可重试', () async {
    fixture.publisher.fail = true;
    final id = await fixture.downloadVideo(ToolboxFixture.video);
    await fixture.finish(id, ToolboxFixture.mp4);
    await fixture.waitForSaveFailed(id);
    expect(
      await fixture.manager.file(fixture.manager.byId(id)!).exists(),
      isTrue,
    );
    fixture.publisher.fail = false;
    fixture.publisher.cancel = true;
    await fixture.manager.save(id);
    expect(fixture.manager.byId(id)!.saveFailed, isTrue);
    fixture.publisher.cancel = false;
    await fixture.manager.save(id);
    expect(fixture.manager.byId(id)!.state, ToolboxDownloadState.saved);
  });

  test('排队等导出不算失败也不给取消，排队中再点保存不重复导出、不回退已保存', () async {
    fixture.publisher.gate = Completer<void>();
    final first = await fixture.downloadVideo(ToolboxFixture.video);
    final second = await fixture.downloadVideo(
      single(MediaKind.video, 'queued'),
    );
    await fixture.finish(first, ToolboxFixture.mp4);
    await fixture.waitFor(first, ToolboxDownloadState.saving);
    await fixture.finish(second, ToolboxFixture.mp4);
    await fixture.waitFor(second, ToolboxDownloadState.awaitingSave);
    expect(fixture.manager.byId(second)!.saveFailed, isFalse);
    expect(fixture.manager.byId(second)!.canCancel, isFalse);
    final retry = fixture.manager.save(second);
    fixture.publisher.gate!.complete();
    await retry;
    expect(fixture.manager.byId(second)!.state, ToolboxDownloadState.saved);
    expect(fixture.manager.byId(second)!.error, isNull);
    expect(fixture.publisher.calls, 2);
  });

  test('mime默认表漏掉的m4a、其余MP4品牌、QuickTime与无ID3的mp3按文件头保存', () async {
    // 文件头取自 ffmpeg 实际输出（m4a、纯音频 isom、mov、iso5、m4v、22.05kHz 无 ID3 mp3）；FF F2、FF FA 是带 CRC 的帧头。
    List<int> box(String brand) => [
      0,
      0,
      0,
      28,
      ...'ftyp$brand'.codeUnits,
      0,
      0,
      2,
      0,
    ];
    final cases = [
      (MediaKind.audio, box('M4A '), 'audio/mp4'),
      (MediaKind.audio, box('isom'), 'audio/mp4'),
      (MediaKind.audio, [0xFF, 0xF3, 0x40, 0xC4], 'audio/mpeg'),
      (MediaKind.audio, [0xFF, 0xF2, 0x40, 0xC4], 'audio/mpeg'),
      (MediaKind.audio, [0xFF, 0xFA, 0x50, 0xC4], 'audio/mpeg'),
      (MediaKind.video, box('iso5'), 'video/mp4'),
      (MediaKind.video, box('M4V '), 'video/mp4'),
      (MediaKind.video, box('qt  '), 'video/quicktime'),
    ];
    for (final (index, (kind, bytes, mimeType)) in cases.indexed) {
      final id = await fixture.downloadVideo(single(kind, 'header_$index'));
      await fixture.finish(id, bytes);
      await fixture.waitFor(id, ToolboxDownloadState.saved);
      expect(fixture.manager.byId(id)!.mimeType, mimeType, reason: '第$index组');
    }
  });

  test('文件头不认识时不按Content-Type或链接后缀放行', () async {
    final id = await fixture.downloadVideo(
      single(MediaKind.audio, 'music.m4a'),
    );
    await fixture.finish(
      id,
      List.generate(16, (index) => index + 1),
      mimeType: 'audio/mp4',
    );
    await fixture.waitFor(id, ToolboxDownloadState.failed);
    expect(fixture.publisher.calls, 0);
  });

  test('后台传输完成保持待保存，恢复前台后完成发布', () async {
    fixture.manager.foreground = false;
    final id = await fixture.downloadVideo(ToolboxFixture.video);
    await fixture.finish(id, ToolboxFixture.mp4);
    await fixture.waitFor(id, ToolboxDownloadState.awaitingSave);
    expect(fixture.publisher.calls, 0);
    expect(await fixture.downloadVideo(ToolboxFixture.video), id);
    await fixture.manager.resume();
    expect(fixture.manager.byId(id)!.state, ToolboxDownloadState.saved);
  });

  test('取消等待原生停止，迟到完成回调不会保存或重建任务', () async {
    final id = await fixture.downloadVideo(ToolboxFixture.video);
    await fixture.manager
        .file(fixture.manager.byId(id)!)
        .writeAsBytes(ToolboxFixture.mp4);
    fixture.transfer.cancellation = Completer<void>();
    final operation = fixture.manager.cancel(id);
    await fixture.waitFor(id, ToolboxDownloadState.cancelling);
    expect(
      await fixture.manager.file(fixture.manager.byId(id)!).exists(),
      isTrue,
    );
    fixture.transfer.send(
      ToolboxTransferUpdate(id, ToolboxDownloadState.verifying),
    );
    fixture.transfer.cancellation!.complete();
    await operation;
    await fixture.waitFor(id, ToolboxDownloadState.cancelled);
    expect(fixture.publisher.calls, 0);
    expect(
      await fixture.manager.file(fixture.manager.byId(id)!).exists(),
      isFalse,
    );
  });

  test('资源真实下载校验成功后才可用，卸载不删除已导出视频', () async {
    final videoId = await fixture.downloadVideo(ToolboxFixture.video);
    await fixture.finish(videoId, ToolboxFixture.mp4);
    await fixture.waitFor(videoId, ToolboxDownloadState.saved);
    final resourceId = await fixture.manager.downloadResource('large_tool');
    expect(fixture.resources.installed('large_tool'), isFalse);
    await fixture.finish(resourceId, ToolboxFixture.resourceBytes);
    await fixture.waitFor(resourceId, ToolboxDownloadState.installed);
    expect(fixture.resources.installed('large_tool'), isTrue);
    expect(
      await fixture.resources.file('large_tool').readAsBytes(),
      ToolboxFixture.resourceBytes,
    );
    await fixture.manager.uninstall('large_tool');
    expect(fixture.resources.installed('large_tool'), isFalse);
    expect(fixture.publisher.published.containsKey(videoId), isTrue);
    expect(fixture.manager.byId(videoId)!.state, ToolboxDownloadState.saved);
  });

  test('同大小错误hash资源拒绝安装并清理', () async {
    final id = await fixture.manager.downloadResource('large_tool');
    await fixture.finish(id, [5, 4, 3, 2, 1]);
    await fixture.waitFor(id, ToolboxDownloadState.failed);
    expect(fixture.resources.installed('large_tool'), isFalse);
    expect(
      await fixture.manager.file(fixture.manager.byId(id)!).exists(),
      isFalse,
    );
  });

  test('缺失或不完整资源在重启核对时不视为已安装', () async {
    await fixture.store.putResource('large_tool', ToolboxFixture.resource);
    await fixture.resources.restore();
    expect(fixture.resources.installed('large_tool'), isFalse);
    final target = fixture.resources.file('large_tool');
    await target.parent.create(recursive: true);
    await target.writeAsBytes([1]);
    await fixture.resources.restore();
    expect(fixture.resources.installed('large_tool'), isFalse);
  });

  test('媒体允许公网 HTTP 与非标准端口，工具资源仍须 HTTPS', () async {
    const media = 'http://cdn.example.com:8080/video.mp4';
    Future<List<String>> enqueue(String url, ToolboxDownloadKind kind) =>
        fixture.manager.enqueue(
          toolId: 'test',
          title: '合成媒体',
          identity: url,
          items: [
            ToolboxDownloadRequest(
              id: kind.name,
              url: Uri.parse(url),
              kind: kind,
            ),
          ],
        );
    final id = (await enqueue(media, ToolboxDownloadKind.video)).single;
    expect(fixture.manager.byId(id)!.url.toString(), media);
    expect(fixture.transfer.records.containsKey(id), isTrue);
    await expectLater(
      enqueue(media, ToolboxDownloadKind.resource),
      throwsA(isA<ToolboxException>()),
    );
    for (final url in [
      'http://127.0.0.1:8080/video',
      'http://10.1.1.1:8080/video',
      'http://user@example.com:8080/video',
      'ftp://example.com:8080/video',
      'https://example.com:65536/video',
      'https://example.com:0/video',
      'https://example.com:99999999999999999999999999/video',
    ]) {
      await expectLater(
        enqueue(url, ToolboxDownloadKind.video),
        throwsA(isA<ToolboxException>()),
      );
    }
    expect(
      () => toolboxPublicUrl(media, httpsOnly: true),
      throwsA(isA<ToolboxException>()),
    );
    expect(
      () => toolboxPublicUrl(media, anyPort: false),
      throwsA(isA<ToolboxException>()),
    );
    expect(
      toolboxPublicUrl(
        'https://cdn.example.com:8443/video',
        httpsOnly: true,
      ).port,
      8443,
    );
    expect(fixture.transfer.enqueueCount, 1);
  });

  test('媒体和工具资源共用 100 个任务组，满额时仍可复用已有任务', () async {
    for (var index = 0; index < 100; index++) {
      await fixture.downloadVideo(single(MediaKind.video, 'video_$index'));
    }
    expect(fixture.manager.forTool('short_video'), hasLength(100));
    expect(fixture.transfer.enqueueCount, 6);
    await expectLater(
      fixture.downloadVideo(ToolboxFixture.video),
      throwsA(isA<ToolboxException>()),
    );
    await expectLater(
      fixture.manager.downloadResource('large_tool'),
      throwsA(isA<ToolboxException>()),
    );
    final id = await fixture.downloadVideo(single(MediaKind.video, 'video_0'));
    await fixture.manager.cancel(id);
    await fixture.manager.downloadResource('large_tool');
    expect(fixture.transfer.enqueueCount, 7);
  });

  test('暂停后补位，满六项时继续需等有空位', () async {
    final ids = <String>[];
    for (var index = 0; index < 7; index++) {
      ids.add(
        await fixture.downloadVideo(single(MediaKind.video, 'video_$index')),
      );
    }
    await fixture.manager.pauseTask(ids.first);
    expect(fixture.manager.byId(ids.last)!.submitted, isTrue);
    await expectLater(
      fixture.manager.resumeTask(ids.first),
      throwsA(isA<ToolboxException>()),
    );
    expect(fixture.manager.byId(ids.first)!.state, ToolboxDownloadState.paused);
    await fixture.manager.cancel(ids.last);
    await fixture.manager.resumeTask(ids.first);
    expect(
      fixture.transfer.records[ids.first]!.state,
      ToolboxDownloadState.downloading,
    );
  });

  test('大图集不超过重启可恢复的记录数，清理后可以再次入队', () async {
    Future<List<String>> album(int index, int count) => fixture.manager.enqueue(
      toolId: 'album',
      title: '合成图集',
      identity: 'album_$index',
      items: [
        for (var i = 0; i < count; i++)
          ToolboxDownloadRequest(
            id: 'image_$i',
            url: Uri.parse('https://cdn.example.com/$index/$i.png'),
            kind: ToolboxDownloadKind.image,
          ),
      ],
    );
    for (var i = 0; i < 11; i++) {
      await album(i, 100);
    }
    await album(11, 20);
    await expectLater(album(12, 1), throwsA(isA<ToolboxException>()));
    expect(await fixture.store.downloads(), hasLength(1120));
    await fixture.manager.clearTool('album');
    expect(await fixture.store.downloads(), isEmpty);
    expect(await album(12, 1), hasLength(1));
  });

  test('保存中崩溃重启按任务ID发布，已有公共文件不重复创建', () async {
    final now = DateTime.now().toUtc();
    final record = ToolboxDownload(
      id: 'recover',
      toolId: 'short_video',
      kind: ToolboxDownloadKind.video,
      filename: 'recover.part',
      createdAt: now,
      updatedAt: now,
      state: ToolboxDownloadState.saving,
      mimeType: 'video/mp4',
    );
    await fixture.store.putDownload(record);
    await fixture.manager.file(record).writeAsBytes(ToolboxFixture.mp4);
    fixture.publisher.published['recover'] = Uri.parse(
      'content://media/downloads/existing',
    );
    final restored = ToolboxDownloadManager(
      store: fixture.store,
      transfer: FakeTransfer(),
      publisher: fixture.publisher,
      directory: fixture.manager.directory,
      resources: fixture.resources,
    );
    await restored.initialize();
    expect(restored.byId('recover')!.state, ToolboxDownloadState.saved);
    expect(fixture.publisher.published, hasLength(1));
    await restored.close();
  });

  test('超过 24 小时的待保存视频重启时保留，回前台继续保存', () async {
    final old = DateTime.now().toUtc().subtract(const Duration(days: 2));
    final record = ToolboxDownload(
      id: 'old',
      toolId: 'short_video',
      kind: ToolboxDownloadKind.video,
      filename: 'old.part',
      createdAt: old,
      updatedAt: old,
      state: ToolboxDownloadState.awaitingSave,
      mimeType: 'video/mp4',
    );
    await fixture.store.putDownload(record);
    await File('${fixture.manager.directory.path}/old.part')
        .writeAsBytes(ToolboxFixture.mp4);
    final restored = ToolboxDownloadManager(
      store: fixture.store,
      transfer: FakeTransfer(),
      publisher: fixture.publisher,
      directory: fixture.manager.directory,
      resources: fixture.resources,
    )..foreground = false;
    await restored.initialize();
    expect(restored.byId('old')!.state, ToolboxDownloadState.awaitingSave);
    expect(
      await File('${fixture.manager.directory.path}/old.part').exists(),
      isTrue,
    );
    expect(fixture.publisher.calls, 0);
    await restored.resume();
    expect(restored.byId('old')!.state, ToolboxDownloadState.saved);
    expect(fixture.publisher.calls, 1);
    await restored.close();
  });

  test('重启按状态处理旧任务，保留暂停、派发排队、完成用户已发起的取消', () async {
    final old = DateTime.now().toUtc().subtract(const Duration(days: 45));
    await fixture.store.putDownloads([
      for (final state in [
        ToolboxDownloadState.queued,
        ToolboxDownloadState.paused,
        ToolboxDownloadState.cancelling,
      ])
        ToolboxDownload(
          id: state.name,
          toolId: 'short_video',
          kind: ToolboxDownloadKind.video,
          filename: '${state.name}.part',
          createdAt: old,
          updatedAt: old,
          state: state,
          url: Uri.parse('https://cdn.example.com/${state.name}.mp4'),
        ),
    ]);
    final transfer = FakeTransfer();
    final restored = ToolboxDownloadManager(
      store: fixture.store,
      transfer: transfer,
      publisher: fixture.publisher,
      directory: fixture.manager.directory,
      resources: fixture.resources,
    );
    await restored.initialize();
    await restored.resume();
    expect(transfer.records.keys, ['queued']);
    expect(restored.byId('paused')!.state, ToolboxDownloadState.paused);
    expect(restored.byId('cancelling')!.state, ToolboxDownloadState.cancelled);
    await restored.close();
  });
}
