import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/local/manga_remote_vault.dart';

void main() {
  final invalid = throwsA(isA<MangaRemoteException>());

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
