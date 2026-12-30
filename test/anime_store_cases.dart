part of 'anime_extension_router_test.dart';

void animeStoreTests() {
  group('动漫扩展三槽持久化', () {
    late Directory base;
    late Directory directory;
    late AnimePluginStore store;
    const repo = 'sample-repo';
    const id = 'sample';

    AnimePluginPackage build(int version, {bool extra = false, String name = id, String script = '1;'}) =>
        parseAnimePluginPackage(
          packAnimePlugin(
            manifest: animeManifest(version: version, id: name)..['capabilities'] = ['search', if (extra) 'resolve'],
            license: 'MIT',
            script: script,
          ),
        );
    Future<void> install(int version, {bool extra = false}) =>
        store.install(build(version, extra: extra), repoId: repo);
    Future<AnimePluginState> read() async => (await AnimePluginStore(base).read(id))!;
    Future<File> slots() => directory.list().where((e) => e.path.endsWith('.slots')).cast<File>().single;

    setUp(() async {
      base = await Directory.systemTemp.createTemp('anime-slots-');
      addTearDown(() => base.delete(recursive: true));
      directory = Directory('${base.path}/toolbox/anime/extensions');
      store = AnimePluginStore(base);
    });

    test('写完暂存文件后撤权，注册表和安装槽都保留原版', () async {
      await install(1);
      await store.writeRegistry({'serial': 1});
      final temp = File('${directory.path}/.writing');
      void revoked() {
        expect(temp.lengthSync(), greaterThan(0));
        throw StateError('撤权');
      }
      await expectLater(store.install(build(2), repoId: repo, beforeCommit: revoked), throwsStateError);
      await expectLater(store.writeRegistry({'serial': 2}, beforeCommit: revoked), throwsStateError);
      expect(await temp.exists(), isFalse);
      expect((await read()).current.manifest.version, 1);
      expect(await store.readRegistry(), {'serial': 1});
    });

    test('安装默认启用，重新打开仍由同仓库持有', () async {
      await install(1);
      expect(await store.list(), [id]);
      final state = await read();
      expect(state.repoId, repo);
      expect(state.current.sha256, build(1).sha256);
      expect(state.previous, isNull);
      expect(state.enabled, isTrue);
      expect(state.revoked, isFalse);
      expect(state.pending, isNull);
      await store.setEnabled(id, false);
      await install(2);
      expect((await read()).enabled, isFalse);
    });

    test('升级仅留一版，回滚后不能借低版本替换已知最高版', () async {
      await install(1);
      await store.setEnabled(id, true);
      await install(2);
      await install(4);
      expect((await read()).previous!.manifest.version, 2);
      await store.rollback(id);
      final state = await read();
      expect(state.previous, isNull);
      expect(state.current.manifest.version, 2);
      expect(state.enabled, isTrue);
      await expectLater(store.rollback(id), throwsStateError);
      await expectLater(install(3), throwsStateError);
      await expectLater(store.install(build(4, script: '2;'), repoId: repo), throwsStateError);
      await install(4);
      expect((await read()).current.sha256, build(4).sha256);
    });

    test('扩权待审不打断旧版，旧的批准不能覆盖新版', () async {
      await install(1);
      await store.setEnabled(id, true);
      await install(2, extra: true);
      final stale = (await read()).pending!;
      await install(3, extra: true);
      await expectLater(store.approvePending(id, expectedSha256: stale.sha256), throwsStateError);
      var state = await read();
      expect(state.current.manifest.version, 1);
      expect(state.enabled, isTrue);
      expect(state.pending!.manifest.version, 3);
      await store.approvePending(id, expectedSha256: state.pending!.sha256);
      state = await read();
      expect(state.current.manifest.version, 3);
      expect(state.previous!.manifest.version, 1);
      expect(state.pending, isNull);
      expect(state.enabled, isTrue);
    });

    test('回滚到更宽权限的旧版后保持停用', () async {
      await install(1, extra: true);
      await store.setEnabled(id, true);
      await install(2);
      await store.rollback(id);
      expect((await read()).enabled, isFalse);
    });

    test('同仓库撤回会停用，拒绝恢复该版，允许回到尚未撤回的版本', () async {
      await install(1);
      await install(2);
      await store.setEnabled(id, true);
      await store.withdraw(id, 2, repoId: repo);
      final state = await read();
      expect(state.enabled, isFalse);
      expect(state.revoked, isTrue);
      await expectLater(store.setEnabled(id, true), throwsStateError);
      await expectLater(install(2), throwsStateError);
      await store.rollback(id);
      await expectLater(install(2), throwsStateError);
      expect((await read()).current.manifest.version, 1);
      await install(3);
      expect((await read()).enabled, isFalse);
    });

    test('一次撤回上版和待审版后无法回退或批准，当前版仍可用', () async {
      await install(1);
      await install(2);
      await store.setEnabled(id, true);
      await install(3, extra: true);
      await store.withdrawAll(id, {1, 3}, repoId: repo);
      final state = await read();
      expect(state.previous, isNull);
      expect(state.pending, isNull);
      expect(state.enabled, isTrue);
      await expectLater(store.rollback(id), throwsStateError);
      await expectLater(store.approvePending(id, expectedSha256: build(3, extra: true).sha256), throwsStateError);
      await expectLater(install(3, extra: true), throwsStateError);
    });

    test('其他仓库无权撤回和接管已有安装', () async {
      await install(1);
      await store.withdraw(id, 1, repoId: 'other');
      await expectLater(store.install(build(2), repoId: 'other'), throwsStateError);
      expect((await read()).revoked, isFalse);
    });

    test('临时文件残留不会发布，卸载清空所有槽位并保留仓库', () async {
      await install(1);
      await install(2);
      await install(3, extra: true);
      final staged = File('${directory.path}/.writing');
      await staged.writeAsString('partial');
      expect((await read()).current.manifest.version, 2);
      await store.writeRegistry({'revision': 4});
      expect(await staged.exists(), isFalse);
      await staged.writeAsString('partial');
      await store.uninstall(id);
      expect(await store.list(), isEmpty);
      expect(await store.read(id), isNull);
      expect(await directory.list().length, 1);
      expect(await store.readRegistry(), {'revision': 4});
    });

    test('临时文件被链接占用时升级失败，旧槽位和外部文件保持原样', () async {
      await install(1);
      final target = File('${base.path}/outside');
      await target.writeAsString('before');
      await Link('${directory.path}/.writing').create(target.path);
      await expectLater(install(2), throwsFormatException);
      expect((await read()).current.manifest.version, 1);
      expect(await target.readAsString(), 'before');
    });

    test('损坏的包与授权不能执行，可直接卸载清理', () async {
      await install(1);
      final file = await slots();
      final bytes = await file.readAsBytes();
      bytes[bytes.length ~/ 2] ^= 1;
      await file.writeAsBytes(bytes);
      await expectLater(store.read(id), throwsFormatException);
      await expectLater(store.setEnabled(id, true), throwsFormatException);
      await store.uninstall(id);
      expect(await store.list(), isEmpty);
    });

    test('目录层符号链接、文件层符号链接与穿越标识全部拒绝', () async {
      final link = Link('${base.path}/toolbox');
      await link.create(base.path);
      await expectLater(install(1), throwsFormatException);
      await link.delete();
      await expectLater(store.uninstall('../sample'), throwsFormatException);
      await install(1);
      final file = await slots();
      final target = await file.rename('${base.path}/outside');
      await Link(file.path).create(target.path);
      await expectLater(store.read(id), throwsFormatException);
      await expectLater(store.uninstall(id), throwsFormatException);
      expect(await target.exists(), isTrue);
    });

    test('多个工作区并发写入也不会互相覆盖，前一项失败后可继续', () async {
      final other = AnimePluginStore(base);
      await install(1);
      await Future.wait([
        store.install(build(2), repoId: repo),
        expectLater(other.install(build(1), repoId: repo), throwsStateError),
        other.setEnabled(id, true),
      ]);
      final state = await read();
      expect(state.current.manifest.version, 2);
      expect(state.enabled, isTrue);
      await Future.wait([
        for (final instance in [store, other])
          instance.withRegistry(() async {
            final data = await instance.readRegistry();
            data['revision'] = (data['revision'] as int? ?? 0) + 1;
            await instance.writeRegistry(data);
          }),
      ]);
      expect(await store.readRegistry(), {'revision': 2});
    });

    test('标识大小写保持隔离，达到安装上限仍允许更新', () async {
      await install(1);
      await store.install(build(1, name: 'Sample'), repoId: repo);
      await store.uninstall('Sample');
      expect(await store.list(), [id]);
      expect(animePluginInstallLimit, 100);
      for (var i = 1; i < animePluginInstallLimit; i++) {
        await store.install(build(1, name: 'source$i'), repoId: repo);
      }
      await expectLater(store.install(build(1, name: 'overflow'), repoId: repo), throwsStateError);
      await install(2);
      expect((await read()).current.manifest.version, 2);
    });
  });
}
