import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/local/manga_remote_vault.dart';

void main() {
  final invalid = throwsA(isA<MangaRemoteException>());

  test('只有已发布和已取消是终态，仅普通失败能批量重试，状态写错后调序落库仍保留原因', () {
    final task = MangaDownloadTask(
      chapterId: 10, mangaId: 1, instanceId: 'test', title: '星海', chapterName: '第 1 话', updatedAt: DateTime.utc(2026),
    );
    for (final status in MangaDownloadStatus.values) {
      final item = task.copyWith(status: status, failureReason: MangaDownloadFailureReason.timeout);
      expect(item.isFinished, {MangaDownloadStatus.published, MangaDownloadStatus.cancelled}.contains(status));
      expect(item.needsAttention, {MangaDownloadStatus.authRequired, MangaDownloadStatus.failed}.contains(status));
      expect(item.canBatchRetry, status == MangaDownloadStatus.failed);
      if (status == MangaDownloadStatus.authRequired) {
        expect(item.failureReason, MangaDownloadFailureReason.unauthorized);
      }
    }
    expect(MangaDownloadFailureReason.fromCode(MangaErrorCode.writeUnknown), MangaDownloadFailureReason.writeUnknown);
    for (final reason in MangaDownloadFailureReason.values) {
      final failed = task.copyWith(status: MangaDownloadStatus.failed, failureReason: reason);
      expect(failed.canBatchRetry, const {
        MangaDownloadFailureReason.timeout, MangaDownloadFailureReason.corrupt, MangaDownloadFailureReason.network,
      }.contains(reason));
      final warning = failed.unsavedFailure().copyWith(position: 2);
      final reloaded = task.copyWith(status: MangaDownloadStatus.failed, error: warning.error);
      for (final item in [warning, reloaded]) {
        expect(item.failureReason, reason);
        expect(item.canBatchRetry, isFalse);
      }
    }
  });

  test('重试确认不能用于同章新一轮失败，调序和在途进度刷新仍属同一目标', () {
    final task = MangaDownloadTask(
      chapterId: 10, mangaId: 1, instanceId: 'test', title: '星海', chapterName: '第 1 话', updatedAt: DateTime.utc(2026),
    );
    expect(task.sameTargetAs(task.copyWith(updatedAt: DateTime.utc(2027))), isTrue);
    final failed = task.copyWith(status: MangaDownloadStatus.failed, failureReason: MangaDownloadFailureReason.timeout);
    expect(failed.sameTargetAs(failed.copyWith(position: 5)), isTrue);
    expect(failed.sameTargetAs(failed.copyWith(updatedAt: DateTime.utc(2027))), isFalse);
    expect(failed.sameTargetAs(failed.copyWith(failureReason: MangaDownloadFailureReason.challengeRequired)), isFalse);
    expect(failed.sameTargetAs(null), isFalse);
  });

  test('标题可包含认证词和双斜线，仍排除真实凭据的回显和完整链接', () {
    final config = MangaRemoteServerConfig(
      instanceId: 'synthetic',
      kind: MangaRemoteKind.komga,
      displayName: '合成书库',
      origin: Uri.https('reader.example.org'),
      authKind: MangaRemoteAuthKind.basic,
      username: 'sample',
      secret: 'synthetic-secret',
    );
    for (final title in ['Basic Story', 'Bearer of Light', 'key=光', 'token:雨', '日常 // 本篇']) {
      expect(config.safeLabel(title), isTrue);
    }
    for (final label in ['Basic Story', 'Bearer of Light', 'token:雨', 'token=sample']) {
      expect(safeMangaRemoteText(label), isFalse);
    }
    for (final title in [
      ' ', '第一话\n', 'https://reader.example.org/private', 'token:${config.secret}', 'Basic ${config.basicToken}',
    ]) {
      expect(config.safeLabel(title), isFalse);
    }
  });

  test('局域网 HTTP 可存取带查询参数的 OPDS 定位符，凭据代次仍隔离', () async {
    final vault = MemoryMangaRemoteVault();
    final key = 'a' * 64;
    for (final host in [
      'nas.local', 'books.lan', 'nas.home.arpa', 'nas', '192.168.1.1', '172.16.0.1', '172.31.255.255',
      '10.0.0.5', '[fd00::123]', '[::ffff:10.0.0.5]',
    ]) {
      final address = 'http://$host:4567/opds/';
      expect(() => parseMangaRemoteOrigin(address, allowPrivateNetwork: false), invalid);
      final config = MangaRemoteServerConfig(
        instanceId: 'synthetic',
        kind: MangaRemoteKind.opds,
        displayName: '合成书库',
        origin: parseMangaRemoteOrigin(address, allowPrivateNetwork: true, preserveDirectory: true),
        allowPrivateNetwork: true,
        cacheId: 'first',
      );
      await vault.save(config);
      final stored = (await vault.read(config.instanceId))!;
      expect(stored.origin, config.origin);
      final link = stored.origin.resolve('feed?page=2');
      await vault.saveLink(stored.instanceId, key, link, cacheId: stored.cacheId);
      expect(await vault.readLink(stored.instanceId, key, cacheId: stored.cacheId), link);
      expect(await vault.readLink(stored.instanceId, key, cacheId: 'second'), isNull);
    }
  });

  test('私网授权不能用于公网、链路本地、组播和非标准主机的 HTTP 地址', () async {
    final vault = MemoryMangaRemoteVault();
    for (final host in [
      'example.org', 'nas.local.example.org', '8.8.8.8', '172.15.255.255', '172.32.0.1', '192.167.1.1',
      '169.254.169.254', '224.1.1.1', '0.0.0.0', '010.0.0.1', '[::]', '[fe80::1]', '[::ffff:8.8.8.8]',
    ]) {
      final address = 'http://$host/opds';
      expect(() => parseMangaRemoteOrigin(address, allowPrivateNetwork: true), invalid, reason: host);
      await expectLater(vault.saveLink('synthetic', 'b' * 64, Uri.parse(address)), invalid, reason: host);
    }
  });
}
