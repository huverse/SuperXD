part of 'anime_extension_router_test.dart';

const _animeSigningDomain = 'SXD1-animeplugin\n';
const _animePackageUrl = 'https://source.example.test/plugin.sxdanime';

Map<String, Object?> _animeOffer(Uint8List bytes) {
  final manifest = parseAnimePluginPackage(bytes).manifest;
  return {
    'id': manifest.id,
    'version': manifest.version,
    'url': _animePackageUrl,
    'size': bytes.length,
    'sha256': sha256.convert(bytes).toString(),
  };
}

// 每轮即时生成 Ed25519 密钥，直接对指定签名域和原始 UTF-8 载荷签名。
Future<Uint8List> _sealAnimeCatalog(
  int serial,
  List<Map<String, Object?>> plugins, {
  String repoId = 'demo',
  String? name,
  String domain = _animeSigningDomain,
  String keyId = 'official',
  required cryptography.SimpleKeyPair signer,
  DateTime? expiresAt,
  required DateTime publishedAt,
}) async {
  final payload = utf8.encode(
    jsonEncode({
      'format': 1,
      'repoId': repoId,
      'name': ?name,
      'version': serial,
      'publishedAt': publishedAt.toIso8601String(),
      if (expiresAt != null) 'expiresAt': expiresAt.toIso8601String(),
      'plugins': plugins,
    }),
  );
  final signature = await cryptography.Ed25519().sign([
    ...utf8.encode(domain),
    ...payload,
  ], keyPair: signer);
  return utf8.encode(
    jsonEncode({
      'signed': base64UrlNoPad(payload),
      'signatures': [
        {'keyId': keyId, 'sig': base64UrlNoPad(signature.bytes)},
      ],
    }),
  );
}

Future<void> installAnimeExample(
  AnimeExtensionService service,
  Uint8List bytes, {
  required cryptography.SimpleKeyPair signer,
  int serial = 1,
}) async {
  final offer = _animeOffer(bytes);
  final envelope = await _sealAnimeCatalog(
    serial,
    [offer],
    signer: signer,
    publishedAt: DateTime.now().toUtc(),
  );
  await service.refreshRepository('demo', envelope);
  await service.install('demo', offer['id']! as String, bytes: bytes);
}

void animeExtensionTests() {
  group('动漫双轨扩展', () {
    const repo = 'demo';
    const id = 'sample';
    final algorithm = cryptography.Ed25519();
    final clock = DateTime.utc(2026, 12, 23);
    late cryptography.SimpleKeyPair official, thirdParty;
    late String officialKey;
    late AnimeRepoKey pin;
    late Directory root;
    late AnimePluginStore store;
    late AnimeExtensionService service;
    late List<http.Request> requests;
    Future<void> Function()? beforeResponse;
    late bool online;
    late http.Response response;
    late Uint8List first;
    late DateTime now;

    Uint8List pack(
      int version, {
      bool expanded = false,
      String text = 'a',
      int minBuild = 0,
    }) {
      final manifest = animeManifest(version: version)
        ..['minAppBuild'] = minBuild;
      if (!expanded) {
        manifest['capabilities'] = ['search'];
        manifest.remove('routes');
      }
      return packAnimePlugin(
        manifest: manifest,
        script:
            'defineAnimeSource({search:()=>({type:"Done",value:"$text"})});',
        license: 'MIT',
      );
    }

    Map<String, Object?> withdrawn(int version) => {
      'id': id,
      'version': version,
      'withdrawn': true,
    };

    Future<Uint8List> seal(
      int serial,
      List<Map<String, Object?>> plugins, {
      String repoId = repo,
      String domain = _animeSigningDomain,
      String keyId = 'official',
      cryptography.SimpleKeyPair? signer,
      DateTime? expiresAt,
      DateTime? publishedAt,
    }) => _sealAnimeCatalog(
      serial,
      plugins,
      repoId: repoId,
      domain: domain,
      keyId: keyId,
      signer: signer ?? official,
      expiresAt: expiresAt,
      publishedAt: publishedAt ?? clock.subtract(const Duration(days: 1)),
    );

    Future<Uint8List> thirdPartyCatalog(
      int serial, {
      String keyId = 'partner',
    }) => seal(serial, [_animeOffer(first)], keyId: keyId, signer: thirdParty);

    void open() {
      store = AnimePluginStore(root);
      service = AnimeExtensionService(
        store: store,
        appBuild: 42,
        verify: AnimeEd25519Verifier({'official': officialKey}).call,
        now: () => now,
        onBeforeRequest: () => online,
        client: MockClient((request) async {
          requests.add(request);
          await beforeResponse?.call();
          return response;
        }),
      );
    }

    Future<void> publish(int serial, Uint8List bytes) async {
      await service.refreshRepository(
        repo,
        await seal(serial, [_animeOffer(bytes)]),
      );
    }

    Future<void> install(int serial, Uint8List bytes) async {
      await publish(serial, bytes);
      await service.install(repo, id, bytes: bytes);
    }

    Future<AnimeInstalledSource> source() async =>
        (await service.installed()).single;
    final conflict = throwsA(anyOf(isA<FormatException>(), isA<StateError>()));

    setUpAll(() async {
      official = await algorithm.newKeyPair();
      thirdParty = await algorithm.newKeyPair();
      officialKey = base64UrlNoPad((await official.extractPublicKey()).bytes);
      pin = AnimeRepoKey(
        keyId: 'partner',
        publicKey: base64UrlNoPad((await thirdParty.extractPublicKey()).bytes),
      );
      first = pack(1);
    });

    setUp(() async {
      root = await Directory.systemTemp.createTemp('anime-extensions-');
      addTearDown(() => root.delete(recursive: true));
      requests = [];
      beforeResponse = null;
      online = true;
      response = http.Response.bytes(first, 200);
      now = clock;
      open();
      addTearDown(() => service.close());
    });

    test('官方签名包允许发行站重定向，验签安装后直接启用', () async {
      await publish(1, first);
      const signed = 'https://cdn.example.test/asset?scope=release&sig=sample%2Bvalue';
      beforeResponse = () async {
        response = requests.length == 1
            ? http.Response('跳转', 302, headers: {'Location': signed, 'content-type': 'text/plain; charset=utf-8'})
            : http.Response.bytes(first, 200);
      };
      await service.install(repo, id);
      expect(requests.map((r) => r.url.toString()), [_animePackageUrl, signed]);
      expect(requests.every((r) => !r.followRedirects && !r.headers.containsKey('authorization') &&
          !r.headers.containsKey('cookie')), isTrue);
      final item = await source();
      expect(item.id, id);
      expect(item.package!.sha256, sha256.convert(first).toString());
      expect(item.enabled, isTrue);
      expect(item.revoked, isFalse);
      expect(item.pending, isNull);
    });

    test('逐跳拒绝降级、内网、循环和跳数超限，途中撤权后不发下一跳', () async {
      await publish(1, first);
      final denied = throwsA(isA<AnimeGatewayException>().having((e) => e.code, 'code', AnimeGatewayError.denied));
      for (final next in ['http://cdn.example.test/download', 'https://127.0.0.1/', 'https://[fe80::1]/',
          'https://169.254.169.254/', 'https://192.168.1.2/', _animePackageUrl]) {
        requests.clear();
        response = http.Response('', 307, headers: {'location': next});
        await expectLater(service.install(repo, id), denied);
        expect(requests, hasLength(1));
      }
      requests.clear();
      beforeResponse = () async { response = http.Response('', 302, headers: {'location': '/${requests.length}'}); };
      await expectLater(service.install(repo, id), denied);
      expect(requests, hasLength(6));
      beforeResponse = () async { online = false; };
      await expectLater(service.install(repo, id), denied);
      expect(requests, hasLength(7));
      online = true;
      response = http.Response.bytes(first, 200);
      await expectLater(service.install(repo, id), denied);
      expect(await service.installed(), isEmpty);
    });

    test('签名目录限流透传 Retry-After，禁止换线', () async {
      response = http.Response('', 429, headers: {'Retry-After': '91'});
      await expectLater(
        service.inspectExtensionRepo(Uri.parse(kOfficialPluginHubAnimeCatalogUrl)),
        throwsA(isA<AnimeGatewayException>().having((e) => e.statusCode, 'status', 429)
            .having((e) => e.retryAfter, 'retry', const Duration(seconds: 91))),
      );
      expect(requests, hasLength(1));
    });

    test('图标绑定包和目录，缺摘要不联网，损图、换代、撤权均不可交付', () async {
      final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMQCYgCAAE6AL8OBzgfAAAAAElFTkSuQmCC');
      final sha = sha256.convert(first).toString();
      Future<void> icons(int serial, [Uint8List? bytes]) async => service.refreshRepository(repo, await seal(serial, [
        {..._animeOffer(first), 'iconUrl': 'https://source.example.test/icon.png',
          if (bytes != null) 'iconSha256': sha256.convert(bytes).toString()},
      ]));
      Future<Uint8List?> read() => service.resolvePluginIcon(repo, id, sha);
      await icons(1);
      expect(await read(), isNull);
      await icons(2, png);
      expect(await service.resolvePluginIcon(repo, id, 'f' * 64), isNull);
      expect(requests, isEmpty);
      await expectLater(read(), throwsFormatException);
      response = http.Response.bytes(png, 200);
      expect(await read(), png);
      beforeResponse = () => icons(3, png);
      expect(await read(), isNull);
      beforeResponse = () async { online = false; };
      await expectLater(read(), throwsA(isA<AnimeGatewayException>()));
      beforeResponse = null;
      online = true;
      // 保持 PNG 静态容器及 CRC 有效，破坏 IDAT 中的压缩流，只能由真实解码拒绝。
      final broken = Uint8List.fromList(png)..[41] ^= 1;
      ByteData.sublistView(broken).setUint32(53, getCrc32(Uint8List.sublistView(broken, 37, 53)));
      expect(animePluginIconExtension(broken), 'png');
      await icons(4, broken);
      response = http.Response.bytes(broken, 200);
      await expectLater(read(), throwsFormatException);
    });

    test('同仓已装图标优先于当前更新目录，未联网也可核验，撤回后不可用', () async {
      final png = File('test/fixtures/manga_native/page.png').readAsBytesSync();
      final bytes = packAnimePlugin(manifest: animeManifest(), script: 'defineAnimeSource({});', license: 'MIT', icon: png);
      await install(1, bytes);
      final second = pack(2);
      await publish(2, second);
      online = false;
      for (final package in [bytes, second]) {
        expect(await service.resolvePluginIcon(repo, id, sha256.convert(package).toString()), png);
      }
      await service.refreshRepository(repo, await seal(3, [withdrawn(1), _animeOffer(second)]));
      expect(await service.resolvePluginIcon(repo, id, sha256.convert(bytes).toString()), isNull);
      expect(requests, isEmpty);
    });

    test('同一代图标目录只验签一次，缺失条目直接占位，过期或换代不复用', () async {
      var checks = 0;
      final verifier = AnimeEd25519Verifier({'official': officialKey});
      final local = AnimeExtensionService(
        store: store,
        appBuild: 42,
        now: () => now,
        verify: (bytes, {pinnedPublicKeyBase64}) {
          checks++;
          return verifier.call(bytes, pinnedPublicKeyBase64: pinnedPublicKeyBase64);
        },
      );
      addTearDown(local.close);
      final sha = sha256.convert(first).toString();
      final expiry = now.add(const Duration(minutes: 1));
      await service.refreshRepository(repo, await seal(1, [_animeOffer(first)], expiresAt: expiry));
      for (final key in ['missing', id, 'other']) {
        expect(await local.resolvePluginIcon(repo, key, sha), isNull);
      }
      expect(checks, 1);
      now = expiry;
      await expectLater(local.resolvePluginIcon(repo, id, sha), throwsFormatException);
      await service.refreshRepository(repo, await seal(2, [_animeOffer(first)]));
      expect(await local.resolvePluginIcon(repo, id, sha), isNull);
      expect(checks, 2);
      await service.removePluginRepo(repo);
      expect(await local.resolvePluginIcon(repo, id, sha), isNull);
    });

    test('中心先核身份与结构，已过期的旧镜像回退，过期新版和错用途资源停止', () async {
      const center = kOfficialPluginHubAnimeRepoId;
      final key = AnimeRepoKey(keyId: kOfficialPluginHubKeyId, publicKey: kOfficialPluginHubPublicKey);
      final url = Uri.parse(kOfficialPluginHubAnimeCatalogUrl);
      final png = File('test/fixtures/manga_native/page.png').readAsBytesSync();
      final sha = sha256.convert(first).toString(), iconSha = sha256.convert(png).toString();
      Uint8List catalog(int version, {String keyId = kOfficialPluginHubKeyId, bool expired = false, bool swapped = false, bool withdrawn = false}) =>
          utf8.encode(jsonEncode({
        'signers': [{'keyId': keyId, 'publicKey': key.publicKey}],
        'signatures': [{'keyId': keyId}],
        'format': 1, 'version': version, 'repoId': center,
        'publishedAt': clock.subtract(const Duration(days: 1)).toIso8601String(),
        if (expired) 'expiresAt': clock.toIso8601String(),
        'plugins': [{..._animeOffer(first), if (withdrawn) 'withdrawn': true, 'url': swapped
            ? '${kOfficialPluginHubCanonicalBase}anime/icons/$sha.png'
            : '${kOfficialPluginHubCanonicalBase}anime/plugins/$sha.sxdanime',
          'iconUrl': '${kOfficialPluginHubCanonicalBase}anime/icons/$iconSha.png', 'iconSha256': iconSha}],
      }));
      var primary = catalog(1, expired: true);
      final hub = EndpointRouteHub();
      addTearDown(hub.dispose);
      final local = AnimeExtensionService(store: store, appBuild: 42, now: () => now, onBeforeRequest: () => true,
        routeHub: hub,
        verify: (bytes, {pinnedPublicKeyBase64}) async {
          expect(pinnedPublicKeyBase64, key.publicKey);
          return bytes;
        },
        client: MockClient((request) async {
          requests.add(request);
          final url = request.url;
          final firstMirror = url.host == 'testingcf.jsdelivr.net';
          if (url.path.endsWith('catalog.json')) return http.Response.bytes(firstMirror ? primary : catalog(3), 200);
          if (firstMirror) return http.Response('', 404);
          return http.Response.bytes(url.path.endsWith('.png') ? png : first, 200);
        }),
      );
      addTearDown(local.close);
      await local.refreshRepository(center, catalog(2), pinnedKey: key);
      await local.fetchRepository(center, url, pinnedKey: key);
      expect(await local.resolvePluginIcon(center, id, sha), png);
      await local.install(center, id);
      expect(requests.map((r) => r.url.host), [for (var i = 0; i < 3; i++) ...['testingcf.jsdelivr.net', 'cdn.jsdelivr.net']]);
      expect(requests.every((r) => r.url.path.contains('/dist/anime/')), isTrue);
      for (final changed in [true, false]) {
        requests.clear();
        primary = catalog(4, keyId: changed ? 'changed' : kOfficialPluginHubKeyId);
        await local.probeCatalog(center, EndpointHubMirrorId.testingCf, Completer<void>().future);
        expect(requests.single.url.host, 'testingcf.jsdelivr.net');
        expect(hub.mirrorSnapshot.candidates.first.status,
            changed ? EndpointHealthStatus.verificationFailed : EndpointHealthStatus.available);
        expect(hub.mirrorSnapshot.activeMirrorId, EndpointHubMirrorId.cdn);
        expect(await local.verifiedCatalogVersion(center), 3);
      }
      for (final invalid in [
        catalog(4, expired: true), catalog(1, expired: true, swapped: true), catalog(1, swapped: true, withdrawn: true),
      ]) {
        requests.clear();
        primary = invalid;
        await expectLater(local.fetchRepository(center, url, pinnedKey: key), throwsFormatException);
        expect(requests, hasLength(1));
        expect((await store.readRegistry())['repos'][center]['version'], 3);
      }
      requests.clear();
      await expectLater(local.inspectExtensionRepo(url), throwsFormatException);
      expect(requests, hasLength(1));
      requests.clear();
      response = http.Response.bytes(catalog(4, keyId: 'changed'), 200);
      await expectLater(service.inspectExtensionRepo(url), throwsFormatException);
      expect(requests, hasLength(1));
    });

    test('动漫中心验签通过后写入失败不污染镜像，不重放到其他镜像', () async {
      const center = kOfficialPluginHubAnimeRepoId;
      final key = AnimeRepoKey(keyId: kOfficialPluginHubKeyId, publicKey: kOfficialPluginHubPublicKey);
      final url = Uri.parse(kOfficialPluginHubAnimeCatalogUrl);
      final hub = EndpointRouteHub();
      addTearDown(hub.dispose);
      final local = AnimeExtensionService(
        store: store,
        appBuild: 42,
        routeHub: hub,
        now: () => now,
        onBeforeRequest: () => true,
        verify: (bytes, {pinnedPublicKeyBase64}) async => bytes,
        client: MockClient((request) async {
          requests.add(request);
          return http.Response(jsonEncode({
            'signatures': [{'keyId': key.keyId}],
            'format': 1, 'version': 2, 'repoId': center,
            'publishedAt': clock.toIso8601String(), 'plugins': <Object?>[],
          }), 200);
        }),
      );
      addTearDown(local.close);
      // 暂存文件被目录占用，写入报 FormatException，与验签错误的外部异常类型相同。
      await Directory('${root.path}/toolbox/anime/extensions/.writing').create(recursive: true);
      await expectLater(local.fetchRepository(center, url, pinnedKey: key), throwsFormatException);
      expect(requests, hasLength(1));
      expect(hub.mirrorSnapshot.lastFailureClass, isNull);
      await hub.selectMirror(EndpointHubMirrorId.testingCf);
      expect(await store.readRegistry(), isEmpty);
    });

    test('动漫中心首镜像 503 挑战头或验证页立即停止，不重放到后续镜像', () async {
      final url = Uri.parse(kOfficialPluginHubAnimeCatalogUrl);
      final hub = EndpointRouteHub();
      addTearDown(hub.dispose);
      final local = AnimeExtensionService(
        store: store,
        appBuild: 42,
        routeHub: hub,
        onBeforeRequest: () => true,
        verify: (bytes, {pinnedPublicKeyBase64}) async => fail('验证页不进入验签'),
        client: MockClient((request) async {
          requests.add(request);
          return response;
        }),
      );
      addTearDown(local.close);
      for (final challenge in [
        http.Response('', 503, headers: {'cf-mitigated': 'challenge'}),
        http.Response('<html><body>captcha</body></html>', 503),
      ]) {
        response = challenge;
        requests.clear();
        await expectLater(
          local.inspectExtensionRepo(url),
          throwsA(isA<AnimeGatewayException>()
              .having((error) => error.statusCode, 'status', 503)
              .having((error) => error.requiresVerification, 'challenge', isTrue)),
        );
        expect(requests.single.url.host, 'testingcf.jsdelivr.net');
        expect(hub.mirrorSnapshot.lastFailureClass, EndpointFailureClass.challengeRequired);
      }
    });

    test('移仓会拦截在途安装，离线重开后仍不可运行，重新添加保留上版与最高版本', () async {
      await publish(1, first);
      beforeResponse = () => service.removePluginRepo(repo);
      await expectLater(service.install(repo, id), throwsA(isA<AnimeGatewayException>()));
      expect(await service.installed(), isEmpty);
      await expectLater(service.catalog(repo), throwsFormatException);
      beforeResponse = null;
      await install(1, first);
      await service.setEnabled(id, true);
      await install(2, pack(2));
      expect((await source()).canRollback, isTrue);
      await service.requireEnabled(id);
      final grant = service.validWhileUnchanged(id);
      await service.removePluginRepo(repo);
      expect(grant(), isFalse);
      expect((await source()).canRollback, isFalse);
      service.close();
      open();
      expect((await source()).enabled, isFalse);
      await expectLater(service.requireEnabled(id), throwsStateError);
      await expectLater(publish(3, first), throwsStateError);
      await publish(3, pack(3));
      expect((await source()).canRollback, isTrue);
      expect((await source()).enabled, isFalse);
    });

    test('联网拒绝不发请求，跳转循环时不能把响应当包安装', () async {
      await publish(1, first);
      online = false;
      await expectLater(
        service.install(repo, id),
        throwsA(isA<AnimeGatewayException>()),
      );
      expect(requests, isEmpty);
      online = true;
      response = http.Response(
        '',
        302,
        headers: {'location': 'https://redirect.example.test/'},
      );
      await expectLater(
        service.install(repo, id),
        throwsA(isA<AnimeGatewayException>()),
      );
      expect(requests.map((r) => r.url.host), ['source.example.test', 'redirect.example.test']);
      expect(await service.installed(), isEmpty);
    });

    test('未注入联网策略时只能用离线目录和包', () async {
      final local = AnimeExtensionService(
        store: store,
        appBuild: 42,
        now: () => now,
        verify: AnimeEd25519Verifier({'official': officialKey}).call,
        client: MockClient((request) async {
          requests.add(request);
          return response;
        }),
      );
      addTearDown(local.close);
      await local.refreshRepository(repo, await seal(1, [_animeOffer(first)]));
      await expectLater(
        local.install(repo, id),
        throwsA(
          isA<AnimeGatewayException>().having(
            (e) => e.code,
            'code',
            AnimeGatewayError.denied,
          ),
        ),
      );
      expect(requests, isEmpty);
      await local.install(repo, id, bytes: first);
      expect((await local.installed()).single.enabled, isTrue);
    });

    test('目录也经联网门禁，验签后才公开可安装条目', () async {
      final endpoint = Uri.https('source.example.test', '/index.json');
      response = http.Response.bytes(await seal(1, [_animeOffer(first)]), 200);
      online = false;
      await expectLater(
        service.fetchRepository(repo, endpoint),
        throwsA(
          isA<AnimeGatewayException>().having(
            (e) => e.code,
            'code',
            AnimeGatewayError.denied,
          ),
        ),
      );
      expect(requests, isEmpty);
      online = true;
      await service.fetchRepository(repo, endpoint);
      expect(requests.single.url, endpoint);
      expect(requests.single.followRedirects, isFalse);
      final plugin = (await service.catalog(repo)).single;
      expect(plugin.id, id);
      expect(plugin.sha256, sha256.convert(first).toString());
      expect(await service.installed(), isEmpty);
    });

    test('仓库预览先验签，核对公钥字节指纹后才提供用于添加的身份', () async {
      final endpoint = Uri.https('source.example.test', '/index.json');
      final icon = Uri.https('source.example.test', '/icons/cover.png');
      final offer = {
        ..._animeOffer(first),
        'name': '合成动画',
        'lang': 'zh',
        'summary': '合成简介',
        'changelog': '修订一\n修订二',
        'maxContentRating': 'teen',
        'iconUrl': icon.toString(),
        'iconSha256': 'a' * 64,
      };
      final raw = await _sealAnimeCatalog(
        7,
        [offer],
        signer: thirdParty,
        keyId: pin.keyId,
        name: '合成仓库',
        publishedAt: now,
      );
      final envelope = jsonDecode(utf8.decode(raw)) as Map<String, Object?>;
      final signer = {'keyId': pin.keyId, 'publicKey': pin.publicKey};
      envelope['signers'] = [signer];
      final bytes = utf8.encode(jsonEncode(envelope));
      response = http.Response.bytes(bytes, 200);
      final fingerprint = sha256.convert((await thirdParty.extractPublicKey()).bytes).toString();
      final preview = await service.inspectExtensionRepo(endpoint, expectedFingerprint: fingerprint);
      expect(preview.repo.repoId, repo);
      expect(preview.repo.name, '合成仓库');
      expect(preview.repo.url, endpoint);
      expect(preview.repo.pinnedPublicKey, pin.publicKey);
      expect(preview.repo.enabled, isTrue);
      expect(preview.keyId, pin.keyId);
      expect(preview.fingerprint, fingerprint.toUpperCase());
      expect(preview.version, 7);
      expect(preview.pluginCount, 1);
      expect(await store.readRegistry(), isEmpty);

      await expectLater(service.inspectExtensionRepo(endpoint, expectedFingerprint: 'f' * 64), throwsFormatException);
      for (final values in [
        [signer, signer],
        [{...signer, 'keyId': 'alias'}],
        [{...signer, 'publicKey': officialKey}],
      ]) {
        envelope['signers'] = values;
        response = http.Response.bytes(utf8.encode(jsonEncode(envelope)), 200);
        await expectLater(service.inspectExtensionRepo(endpoint), throwsFormatException);
      }
      expect(await store.readRegistry(), isEmpty);
      await service.refreshRepository(repo, bytes, pinnedKey: pin);
      final item = (await service.catalog(repo)).single;
      expect(item.name, offer['name']);
      expect(item.summary, offer['summary']);
      expect(item.changelog, offer['changelog']);
      expect(item.lang, offer['lang']);
      expect(item.maxContentRating, offer['maxContentRating']);
      expect(item.iconUrl, icon);
      expect(item.iconSha256, offer['iconSha256']);
    });

    test('无 signers 时只按内置公钥预览，不能替代带指定指纹的第三方仓库', () async {
      final endpoint = Uri.https('source.example.test', '/index.json');
      response = http.Response.bytes(await seal(1, [_animeOffer(first)]), 200);
      final preview = await service.inspectExtensionRepo(endpoint);
      expect(preview.repo.repoId, repo);
      expect(preview.repo.name, repo);
      expect(preview.repo.pinnedPublicKey, isNull);
      expect(preview.keyId, isNull);
      await expectLater(service.inspectExtensionRepo(endpoint, expectedFingerprint: 'a' * 64), throwsFormatException);
      response = http.Response.bytes(await thirdPartyCatalog(1), 200);
      await expectLater(service.inspectExtensionRepo(endpoint), throwsFormatException);
      expect(await store.readRegistry(), isEmpty);
    });

    test('仓库和规则按新容量校验，重开保留排序及启用位', () async {
      for (var i = 0; i < 50; i++) {
        final key = 'repo$i';
        await service.refreshRepository(key, await seal(1, [], repoId: key));
      }
      await expectLater(service.refreshRepository(repo, await seal(1, [])), throwsStateError);
      final ids = await service.importKazumi(jsonEncode([for (var i = 0; i < 500; i++) {'name': '规则$i'}]));
      await service.setSourceOrder(ids);
      service.close();
      open();
      final sources = await service.installed();
      expect(sources, hasLength(500));
      expect(sources.map((row) => row.id), ids);
      expect(sources.every((row) => row.enabled), isTrue);
      await expectLater(service.importKazumi('{"name":"新规则"}'), throwsStateError);
      expect(await service.catalog('repo49'), isEmpty);
    });

    test('包下载中目录仍可撤销，迟到的合法包不能写入', () async {
      await publish(1, first);
      final started = Completer<void>();
      final allow = Completer<void>();
      beforeResponse = () async {
        started.complete();
        await allow.future;
      };
      final result = expectLater(service.install(repo, id), throwsStateError);
      try {
        await started.future.timeout(const Duration(seconds: 5));
        await service
            .refreshRepository(repo, await seal(2, [withdrawn(1)]))
            .timeout(const Duration(seconds: 5));
      } finally {
        allow.complete();
        await result;
      }
      expect(await service.installed(), isEmpty);
      expect(await service.catalog(repo), isEmpty);
    });

    test('下载期间卸载的扩展不会因旧请求返回而恢复', () async {
      await install(1, first);
      final next = pack(2);
      await publish(2, next);
      response = http.Response.bytes(next, 200);
      beforeResponse = () => service.uninstall(id);
      await expectLater(service.install(repo, id), throwsStateError);
      expect(await service.installed(), isEmpty);
    });

    test('错误签名域、冒名公钥及跨仓载荷不能绑定仓库', () async {
      for (final invalid in [
        await seal(1, [_animeOffer(first)], domain: 'SXD1-mangaplugin\n'),
        await seal(1, [_animeOffer(first)], signer: thirdParty),
        await seal(1, [_animeOffer(first)], repoId: 'other'),
      ]) {
        await expectLater(
          service.refreshRepository(repo, invalid),
          throwsFormatException,
        );
      }
      // 未验证的目录不应抢占首次绑定。
      await service.refreshRepository(
        repo,
        await thirdPartyCatalog(1),
        pinnedKey: pin,
      );
      await service.install(repo, id, bytes: first);
      expect((await source()).id, id);
    });

    test('在验签后篡改载荷或转用同一签名均不能覆盖目录', () async {
      final original = await seal(1, [_animeOffer(first)]);
      await service.refreshRepository(repo, original);
      final forged = jsonDecode(utf8.decode(original)) as Map<String, Object?>;
      final replacement = await seal(2, [_animeOffer(pack(2))]);
      forged['signed'] = (jsonDecode(
        utf8.decode(replacement),
      ) as Map<String, Object?>)['signed'];
      await expectLater(
        service.refreshRepository(repo, utf8.encode(jsonEncode(forged))),
        throwsFormatException,
      );
      await service.install(repo, id, bytes: first);
      expect((await source()).package!.manifest.version, 1);
    });

    test('自声明公钥不授信，显式固定后重启仍按原公钥复核', () async {
      final initial = await thirdPartyCatalog(1);
      final raw = jsonDecode(utf8.decode(initial)) as Map<String, Object?>;
      raw['signers'] = [
        {'keyId': pin.keyId, 'publicKey': pin.publicKey},
      ];
      await expectLater(
        service.refreshRepository(repo, utf8.encode(jsonEncode(raw))),
        throwsFormatException,
      );
      await service.refreshRepository(repo, initial, pinnedKey: pin);
      service.close();
      open();
      await service.refreshRepository(repo, await thirdPartyCatalog(2));
      await expectLater(
        service.refreshRepository(repo, await seal(3, [_animeOffer(first)])),
        conflict,
      );
      await service.install(repo, id, bytes: first);
      expect((await source()).enabled, isTrue);
    });

    test('第三方公钥和标识必须同时匹配，拒绝换钥、重命名和冒签', () async {
      await service.refreshRepository(
        repo,
        await thirdPartyCatalog(1),
        pinnedKey: pin,
      );
      final replacement = AnimeRepoKey(
        keyId: pin.keyId,
        publicKey: officialKey,
      );
      final renamed = AnimeRepoKey(keyId: 'alias', publicKey: pin.publicKey);
      final forged = await seal(2, [_animeOffer(first)], keyId: pin.keyId);
      final alias = await thirdPartyCatalog(2, keyId: renamed.keyId);
      await expectLater(
        service.refreshRepository(repo, forged, pinnedKey: replacement),
        conflict,
      );
      await expectLater(service.refreshRepository(repo, forged), conflict);
      await expectLater(
        service.refreshRepository(repo, alias, pinnedKey: renamed),
        conflict,
      );
      await expectLater(service.refreshRepository(repo, alias), conflict);
      await service.refreshRepository(repo, await thirdPartyCatalog(2));
    });

    test('官方仓库不能原地切为自签仓库', () async {
      await publish(1, first);
      await expectLater(
        service.refreshRepository(
          repo,
          await thirdPartyCatalog(2),
          pinnedKey: pin,
        ),
        conflict,
      );
      await publish(2, first);
    });

    test('多签不能把一项的固定标识和另一项的合法签名拼在一起', () async {
      await service.refreshRepository(
        repo,
        await thirdPartyCatalog(1),
        pinnedKey: pin,
      );
      final alias = await thirdPartyCatalog(2, keyId: 'alias');
      final combined = jsonDecode(utf8.decode(alias)) as Map<String, Object?>;
      (combined['signatures']! as List<Object?>).add({
        'keyId': pin.keyId,
        'sig': base64UrlNoPad(Uint8List(64)),
      });
      await expectLater(
        service.refreshRepository(repo, utf8.encode(jsonEncode(combined))),
        throwsFormatException,
      );
      await service.refreshRepository(repo, await thirdPartyCatalog(2));
    });

    test('目录过期或发布时间超前时拒绝，缓存安装时重新核对时限', () async {
      for (final invalid in [
        await seal(1, [_animeOffer(first)], expiresAt: now),
        await seal(1, [
          _animeOffer(first),
        ], publishedAt: now.add(const Duration(days: 1))),
      ]) {
        await expectLater(service.refreshRepository(repo, invalid), conflict);
      }
      final expiry = now.add(const Duration(minutes: 1));
      await service.refreshRepository(
        repo,
        await seal(1, [_animeOffer(first)], expiresAt: expiry),
      );
      now = expiry;
      await expectLater(service.install(repo, id, bytes: first), conflict);
      expect(await service.installed(), isEmpty);
    });

    test('目录拒收明文、本机地址、非法摘要和重复条目', () async {
      final item = _animeOffer(first);
      for (final malformed in [
        [
          {...item, 'url': 'http://source.example.test/a.sxdanime'},
        ],
        [
          {...item, 'url': 'https://127.0.0.1/a.sxdanime'},
        ],
        [
          {...item, 'sha256': 'ff'},
        ],
        [
          {...item, 'iconUrl': 'https://127.0.0.1/icon.png'},
        ],
        [
          {...item, 'name': '不可\n显示'},
        ],
        [
          {...item, 'summary': '长' * 161},
        ],
        [item, item],
      ]) {
        await expectLater(
          service.refreshRepository(repo, await seal(1, malformed)),
          throwsFormatException,
        );
      }
      expect(requests, isEmpty);
    });

    test('重启后拒绝目录回放及同号异内容，保留已验证快照', () async {
      await publish(5, first);
      service.close();
      open();
      final next = pack(2);
      await expectLater(publish(4, next), conflict);
      await expectLater(publish(5, next), conflict);
      await service.install(repo, id, bytes: first);
      expect((await source()).package!.manifest.version, 1);
    });

    test('仓库索引丢失后同名新仓不能继承遗留包或启用授权', () async {
      await install(1, first);
      await service.setEnabled(id, true);
      service.close();
      await store.writeRegistry({});
      open();
      await expectLater(service.requireEnabled(id), throwsStateError);
      final envelope = await thirdPartyCatalog(2);
      await expectLater(
        service.refreshRepository(repo, envelope, pinnedKey: pin),
        throwsStateError,
      );
      expect((await source()).enabled, isFalse);
      await service.uninstall(id);
      await service.refreshRepository(repo, envelope, pinnedKey: pin);
      await service.install(repo, id, bytes: first);
      expect((await source()).enabled, isTrue);
    });

    test('缓存内容和摘要同时变化仍须复验签名', () async {
      await publish(1, first);
      final registry = await store.readRegistry();
      final repositories = registry['repos'] as Map<String, Object?>;
      final row = repositories[repo]! as Map<String, Object?>;
      final forged = await seal(1, [_animeOffer(first)], signer: thirdParty);
      row['envelope'] = utf8.decode(forged);
      row['digest'] = sha256.convert(forged).toString();
      await store.writeRegistry(registry);
      await expectLater(service.catalog(repo), throwsFormatException);
      await expectLater(service.install(repo, id), throwsFormatException);
      expect(requests, isEmpty);
      expect(await service.installed(), isEmpty);
    });

    test('仅提高目录号不能覆盖同版本包或把包降版', () async {
      final second = pack(2);
      await install(1, second);
      for (final bad in [first, pack(2, text: 'b')]) {
        await expectLater(publish(2, bad), throwsStateError);
        expect(
          (await source()).package!.sha256,
          sha256.convert(second).toString(),
        );
      }
    });

    test('下载长度和摘要都要匹配，失败不会安装', () async {
      await publish(1, first);
      for (final corrupt in [
        first.sublist(1),
        Uint8List.fromList(first)..[0] ^= 1,
      ]) {
        await expectLater(service.install(repo, id, bytes: corrupt), conflict);
        expect(await service.installed(), isEmpty);
      }
    });

    test('包内版本和构建门槛均需复验', () async {
      final future = pack(3, minBuild: 43);
      final claimed = {..._animeOffer(first), 'version': 2};
      await service.refreshRepository(repo, await seal(1, [claimed]));
      await expectLater(service.install(repo, id, bytes: first), conflict);
      await expectLater(install(2, future), conflict);
      expect(await service.installed(), isEmpty);
    });

    test('目录构建门槛在发出包请求之前生效', () async {
      final incompatible = {..._animeOffer(first), 'minAppBuild': 43};
      await service.refreshRepository(repo, await seal(1, [incompatible]));
      await expectLater(service.install(repo, id), conflict);
      expect(requests, isEmpty);
    });

    test('同名包不能跨仓接管，另一仓吊销也不影响原仓', () async {
      await install(1, first);
      await service.setEnabled(id, true);
      final other = pack(2);
      await service.refreshRepository(
        'other',
        await seal(1, [_animeOffer(other)], repoId: 'other'),
      );
      await expectLater(service.install('other', id, bytes: other), conflict);
      await service.refreshRepository(
        'other',
        await seal(2, [withdrawn(1)], repoId: 'other'),
      );
      final old = await source();
      expect(old.enabled, isTrue);
      expect(old.revoked, isFalse);
      expect(old.package!.manifest.version, 1);
    });

    test('扩权只进待审，整批启停不能批准，显式批准需核对待审摘要', () async {
      await install(1, first);
      final second = pack(2, expanded: true);
      await install(2, second);
      await service.setEnabledAll([id], true);
      final staged = await source();
      expect(staged.enabled, isTrue);
      expect(staged.package!.manifest.version, 1);
      expect(staged.pending!.manifest.version, 2);
      await expectLater(
        service.approvePending(id, expectedSha256: staged.package!.sha256),
        conflict,
      );
      await service.approvePending(id, expectedSha256: staged.pending!.sha256);
      expect((await source()).package!.manifest.version, 2);
      expect((await source()).pending, isNull);
      await service.rollback(id);
      expect((await source()).package!.manifest.version, 1);
    });

    test('恢复权限更大的上版时撤销原启用授权', () async {
      await install(1, pack(1, expanded: true));
      await service.setEnabled(id, true);
      await install(2, pack(2));
      expect((await source()).enabled, isTrue);
      await service.rollback(id);
      expect((await source()).package!.manifest.version, 1);
      expect((await source()).enabled, isFalse);
    });

    test('新目录替换候选后不能批准已失效的待审包', () async {
      await install(1, first);
      await install(2, pack(2, expanded: true));
      final staged = (await source()).pending!;
      await publish(3, pack(3, expanded: true));
      await expectLater(
        service.approvePending(id, expectedSha256: staged.sha256),
        conflict,
      );
      expect((await source()).package!.manifest.version, 1);
    });

    test('网页会话按来源与授权代次隔离，换版、停用、重启均不可复用', () async {
      await install(1, first);
      final other = (await service.importKazumi('{"name":"合成来源"}')).single;
      expect(() => service.mediaPartition(id), throwsStateError);
      await service.requireEnabled(id);
      final partition = service.mediaPartition(id);
      await service.requireEnabled(other);
      expect(service.mediaPartition(other), isNot(partition));
      await service.requireEnabled(id);
      expect(service.mediaPartition(id), partition);
      await install(2, pack(2));
      expect(() => service.mediaPartition(id), throwsStateError);
      await service.requireEnabled(id);
      final next = service.mediaPartition(id);
      expect(next, isNot(partition));
      await service.setEnabled(id, false);
      await service.setEnabled(id, true);
      expect(() => service.mediaPartition(id), throwsStateError);
      await service.requireEnabled(id);
      final restored = service.mediaPartition(id);
      expect(restored, isNot(next));
      service.close();
      expect(() => service.mediaPartition(id), throwsStateError);
      open();
      await service.requireEnabled(id);
      expect(service.mediaPartition(id), isNot(restored));
    });

    test('变更只通知一次，按最新授权读取执行包，吊销后立即失效', () async {
      final changes = <String>[];
      final watch = service.changes.listen(changes.add);
      addTearDown(watch.cancel);
      await install(1, first);
      expect((await service.requireEnabled(id)).enabled, isTrue);
      await install(2, pack(2));
      expect((await service.requireEnabled(id)).package!.manifest.version, 2);
      expect(changes, [id, id]);
      final later = <String>[];
      final watchLater = service.changes.listen(later.add);
      addTearDown(watchLater.cancel);
      await service.refreshRepository(repo, await seal(3, [withdrawn(2)]));
      await expectLater(service.requireEnabled(id), throwsStateError);
      await service.uninstall(id);
      expect(later, [id, id]);
      expect(changes, [id, id, id, id]);
    });

    test('目录已提交但槽位尚未撤销时重启，在读取授权前重放', () async {
      await install(1, first);
      await service.setEnabled(id, true);
      final slot = await root
          .list(recursive: true, followLinks: false)
          .where((entry) => entry.path.endsWith('.slots'))
          .cast<File>()
          .single;
      final old = await slot.readAsBytes();
      await service.refreshRepository(repo, await seal(2, [withdrawn(1)]));
      service.close();
      // 模拟索引已原子切换、槽位仍是旧文件的崩溃现场。
      final registry = await store.readRegistry();
      registry['revocations'] = {
        'repo': repo,
        'versions': {
          id: [1],
        },
      };
      await store.writeRegistry(registry);
      await slot.writeAsBytes(old);
      expect((await store.read(id))!.enabled, isTrue);
      open();
      await expectLater(service.requireEnabled(id), throwsStateError);
      await expectLater(service.setEnabledAll([id], true), throwsStateError);
      expect((await store.read(id))!.revoked, isTrue);
      expect(await store.readRegistry(), isNot(contains('revocations')));
    });

    test('已吊销版本立即停用，重开后不能批量恢复或卸载重装', () async {
      await install(1, first);
      await service.setEnabled(id, true);
      await service.refreshRepository(repo, await seal(2, [withdrawn(1)]));
      expect((await source()).enabled, isFalse);
      expect((await source()).revoked, isTrue);
      service.close();
      open();
      await expectLater(service.setEnabledAll([id], true), conflict);
      expect((await source()).enabled, isFalse);
      await service.uninstall(id);
      await expectLater(install(3, first), conflict);
      expect(await service.installed(), isEmpty);
    });

    test('目录回退推荐版本不阻断吊销，用户仍可回滚本机上版', () async {
      await install(1, first);
      await install(2, pack(2));
      await service.setEnabled(id, true);
      await service.refreshRepository(
        repo,
        await seal(3, [withdrawn(2), _animeOffer(first)]),
      );
      final revoked = await source();
      expect(revoked.revoked, isTrue);
      expect(revoked.enabled, isFalse);
      expect(await service.catalog(repo), isEmpty);
      await expectLater(
        service.install(repo, id, bytes: first),
        throwsStateError,
      );
      await service.rollback(id);
      final restored = await source();
      expect(restored.package!.manifest.version, 1);
      expect(restored.revoked, isFalse);
      expect(restored.enabled, isFalse);
    });

    test('前版和候选同时被吊销，不能回滚或审批，当前版保持可用', () async {
      await install(1, first);
      await install(2, pack(2));
      await service.setEnabled(id, true);
      await install(3, pack(3, expanded: true));
      final pending = (await source()).pending!;
      await service.refreshRepository(
        repo,
        await seal(4, [withdrawn(1), withdrawn(3)]),
      );
      await expectLater(service.rollback(id), conflict);
      await expectLater(
        service.approvePending(id, expectedSha256: pending.sha256),
        conflict,
      );
      expect((await source()).package!.manifest.version, 2);
      expect((await source()).enabled, isTrue);
    });

    test('单个损坏包不能阻断其他包的撤回，仍能逐个卸载', () async {
      await install(1, first);
      final broken = await root
          .list(recursive: true, followLinks: false)
          .where((entry) => entry.path.endsWith('.slots'))
          .cast<File>()
          .single;
      const otherId = 'second';
      final other = packAnimePlugin(
        manifest: animeManifest(id: otherId),
        license: 'MIT',
        script: 'defineAnimeSource({});',
      );
      await publish(2, other);
      await service.install(repo, otherId, bytes: other);
      await service.setEnabledAll([id, otherId], true);
      await broken.writeAsBytes([1, 2, 3]);
      expect((await service.requireEnabled(otherId)).id, otherId);
      await service.refreshRepository(
        repo,
        await seal(3, [
          withdrawn(1),
          {...withdrawn(1), 'id': otherId},
        ]),
      );
      final sources = await service.installed();
      expect(sources, hasLength(2));
      expect(sources.every((s) => s.revoked && !s.enabled), isTrue);
      expect((await store.read(otherId))!.revoked, isTrue);
      await service.uninstall(id);
      expect((await source()).id, otherId);
    });

    test('Kazumi 分享导入保留公开头并清理凭据和验证脚本，重启仍启用', () async {
      const headers = {
        'Accept': 'keep',
        'Referer': 'https://source.example.test/',
        'Origin': 'https://source.example.test',
        'X-Requested-With': 'XMLHttpRequest',
        'X-Public': 'public',
      };
      final raw = jsonEncode({
        'name': '合成来源',
        'api': 10,
        'baseURL': 'https://source.example.test',
        'searchApiConfig': {
          'request': {
            'headers': {'X-Token': 'remove', 'Cookie': 'remove', ...headers},
          },
        },
        'antiCrawlerConfig': {'captchaScript': 'remove'},
      });
      final imported = await service.importKazumi(
        'kazumi://${base64Encode(utf8.encode(raw))}',
      );
      service.close();
      open();
      final item = await source();
      expect(item.id, imported.single);
      expect(item.package, isNull);
      expect(item.enabled, isTrue);
      final rule = item.rule!;
      expect(rule.searchApiConfig.request.headers, headers);
      expect(rule.antiCrawlerConfig.captchaScript, isEmpty);
      expect(exportRuleForShare(rule).warnings, isEmpty);
    });

    test('无签名规则同名更新保留手动开关，批次内坏项整批拒绝', () async {
      final original = (await service.importKazumi(
        '{"name":"Rule","version":"1"}',
      )).single;
      await service.setEnabled(original, true);
      expect((await source()).enabled, isTrue);
      await expectLater(
        service.importKazumi('[{"name":"new"},{"api":0}]'),
        throwsFormatException,
      );
      expect((await source()).enabled, isTrue);
      final replacement = (await service.importKazumi(
        '{"name":"rule","version":"2"}',
      )).single;
      expect(replacement, original);
      expect((await source()).enabled, isTrue);
      expect((await source()).rule!.version, '2');
      await service.setEnabled(original, false);
      await service.importKazumi('{"name":"Rule","version":"3"}');
      expect((await source()).enabled, isFalse);
      expect((await source()).rule!.version, '3');
      await service.uninstall(original);
      expect(await service.installed(), isEmpty);
    });

    test('双轨同名可共存，按源和批量启停跨重启生效', () async {
      await install(1, first);
      final unsigned = (await service.importKazumi(
        jsonEncode({'name': (await source()).name}),
      )).single;
      expect(unsigned, isNot(id));
      await service.setEnabledAll([id, unsigned], true);
      service.close();
      open();
      expect((await service.installed()).where((s) => s.enabled), hasLength(2));
      await service.setEnabled(id, false);
      expect(
        (await service.installed()).singleWhere((s) => s.enabled).id,
        unsigned,
      );
      await service.setEnabledAll([id, unsigned], false);
      expect((await service.installed()).where((s) => s.enabled), isEmpty);
      await service.uninstall(unsigned);
      expect((await source()).id, id);
      expect(requests, isEmpty);
    });

    test('整批启用预检包含不兼容规则时，不会先启用另一轨来源', () async {
      await install(1, first);
      await service.setEnabled(id, false);
      final imported = await service.importKazumi('{"name":"未来规则","api":11}');
      await expectLater(
        service.setEnabledAll([id, ...imported], true),
        throwsStateError,
      );
      final sources = await service.installed();
      expect(sources, hasLength(2));
      expect(sources.where((source) => source.enabled), isEmpty);
    });
  });
}
