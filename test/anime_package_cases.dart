part of 'anime_extension_router_test.dart';

Map<String, Object?> animeManifest({int version = 1, String id = 'sample', String mode = 'script'}) => {
  'id': id,
  'name': '合成动画',
  'version': version,
  'minAppBuild': 1,
  'lang': 'zh',
  'mode': mode,
  'maxContentRating': 'teen',
  'network': [
    <String, Object?>{
      'origin': 'https://source.example.test',
      'pathPrefix': '/',
      'methods': ['GET', 'POST'],
      'allowedHeaders': ['x-sample'],
    },
  ],
  'capabilities': ['search', 'detail', 'episodes', 'resolve', 'danmaku', 'routes'],
  'routes': <Object?>[],
  'changelog': '首版',
};

void animePackageTests() {
  const origin = 'https://source.example.test';
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMQCYgCAAE6AL8OBzgfAAAAAElFTkSuQmCC',
  );
  final webp = base64Decode('UklGRjQAAABXRUJQVlA4ICgAAACQAQCdASoBAAEAAUAmJZgCdLoAA5gA/vbmByMht0c/+Fa5h+YewoAA');
  final lossless = base64Decode('UklGRh4AAABXRUJQVlA4TBEAAAAvAAAAAAdQqFJUq/+BiOh/AAA=');
  Uint8List pack({Map<String, Object?>? manifest, Uint8List? icon}) => packAnimePlugin(
    manifest: manifest ?? animeManifest(),
    license: 'MIT',
    script: 'defineAnimeSource({});',
    icon: icon,
  );

  Uint8List zip({Map<String, List<int>> files = const {}, bool stream = false}) {
    final archive = Archive();
    final entries = <String, List<int>>{
      'manifest.json': utf8.encode(jsonEncode(animeManifest())),
      'LICENSE': utf8.encode('MIT'),
      'index.js': utf8.encode('defineAnimeSource({});'),
      ...files,
    };
    for (final entry in entries.entries) {
      archive.add(ArchiveFile.bytes(entry.key, entry.value));
    }
    return ZipEncoder(streamed: stream).encodeBytes(archive);
  }

  void reject(List<int> zip) => expect(() => parseAnimePluginPackage(zip), throwsFormatException);
  int central(Uint8List zip) => ByteData.sublistView(zip).getUint32(zip.length - 6, Endian.little);

  group('动漫扩展 ZIP', () {
    test('确定性打包固定 JSON 键序、DOS 日期和摘要', () {
      final bytes = pack();
      final reordered = Map.fromEntries(animeManifest().entries.toList().reversed);
      expect(pack(manifest: reordered), bytes);
      final view = ByteData.sublistView(bytes);
      expect(view.getUint32(10, Endian.little), 0x00210000);
      expect(view.getUint32(central(bytes) + 12, Endian.little), 0x00210000);
      final package = parseAnimePluginPackage(bytes);
      expect(package.sha256, sha256.convert(bytes).toString());
      expect(package.script, 'defineAnimeSource({});');
      expect(package.rule, isNull);
      expect(package.license, 'MIT');
    });

    test('LICENSE 可为其他许可标识或完整正文', () {
      const license = 'LicenseRef-custom\nexample terms';
      expect(parseAnimePluginPackage(zip(files: {'LICENSE': utf8.encode(license)})).license, license);
    });

    test('兼容 DEFLATE 与流式数据描述符，损坏的描述符无法通过', () {
      expect(parseAnimePluginPackage(zip()).manifest.id, 'sample');
      final streamed = zip(stream: true);
      expect(parseAnimePluginPackage(streamed).manifest.id, 'sample');
      streamed[central(streamed) - 1] ^= 1;
      reject(streamed);
    });

    test('声明式规则经 Kazumi 解析并受引擎等级限制', () {
      Uint8List encode(String api) => packAnimePlugin(
        manifest: animeManifest(mode: 'declarative'),
        license: 'MIT',
        rule: {'api': api, 'name': '合成规则', 'baseURL': origin, 'searchURL': '/search'},
      );
      final package = parseAnimePluginPackage(encode('10'));
      expect(package.rule!.baseUrl, origin);
      expect(package.script, isNull);
      expect(() => encode('11'), throwsFormatException);
    });

    test('声明式和脚本入口只能存在与清单模式相符的一个', () {
      reject(zip(files: {'rule.json': utf8.encode('{}')}));
      expect(() => pack(manifest: animeManifest(mode: 'declarative')), throwsFormatException);
      expect(() => packAnimePlugin(manifest: animeManifest(), license: 'MIT'), throwsFormatException);
    });

    test('包与图标保留只读副本，调用方改原始字节不会改变校验结果', () {
      final original = Uint8List.fromList(pack(icon: png));
      final package = parseAnimePluginPackage(original);
      original.fillRange(0, original.length, 0);
      expect(package.bytes.first, 0x50);
      expect(package.iconBytes, png);
      expect(() => package.bytes[0] = 0, throwsUnsupportedError);
      expect(() => package.iconBytes![0] = 0, throwsUnsupportedError);
      expect(() => package.manifest.capabilities.clear(), throwsUnsupportedError);
    });

    test('限制整包与解压后总字节', () {
      reject(Uint8List(animePluginByteLimit + 1));
      final bomb = zip(files: {'LICENSE': Uint8List(2 << 20)});
      expect(bomb.length, lessThan(animePluginByteLimit));
      reject(bomb);
    });

    test('双头一致谎报尺寸也不能绕过解压器硬上限', () {
      final bytes = zip(files: {'index.js': Uint8List(4 << 20)});
      final directory = ZipDirectory()..read(InputMemoryStream(bytes));
      final offset = directory.fileHeaders.last.localHeaderOffset;
      final view = ByteData.sublistView(bytes);
      final entry =
          central(bytes) +
          directory.fileHeaders
              .take(2)
              .fold<int>(0, (n, h) => n + 46 + h.filename.length + (h.extraField?.length ?? 0));
      view.setUint32(offset + 22, 20, Endian.little);
      view.setUint32(entry + 24, 20, Endian.little);
      reject(bytes);
    });

    test('拒绝绝对路径、穿越、脚本图标及附加条目', () {
      for (final key in ['../x.js', '/x.js', 'icon.svg', 'icon.js', 'extra', 'dir/icon.png']) {
        reject(zip(files: {key: png}));
      }
    });

    test('拒绝本地文件名与中央目录不一致', () {
      final bytes = Uint8List.fromList(pack());
      bytes.setRange(30, 33, ascii.encode('../'));
      reject(bytes);
    });

    test('拒绝伪造目录类型和重叠位置', () {
      final bytes = Uint8List.fromList(pack());
      final view = ByteData.sublistView(bytes);
      final at = central(bytes);
      view.setUint32(at + 38, 0xa1ff0000, Endian.little);
      reject(bytes);
      view.setUint32(at + 38, 0x81a40000, Endian.little);
      view.setUint32(at + 42, at - 4, Endian.little);
      reject(bytes);
    });

    test('逐项比对本地头标志、压缩方式、CRC 和大小', () {
      for (final index in [6, 8, 14, 18, 22]) {
        final bytes = Uint8List.fromList(pack());
        bytes[index] ^= 1;
        reject(bytes);
      }
    });

    test('双头 CRC 一致仍检查内容', () {
      final bytes = Uint8List.fromList(pack());
      bytes[14] ^= 1;
      bytes[central(bytes) + 16] ^= 1;
      reject(bytes);
    });

    test('拒绝多卷、截断以及附加数据', () {
      final bytes = Uint8List.fromList(pack());
      reject(bytes.sublist(0, bytes.length - 1));
      reject([...bytes, 0]);
      bytes[bytes.length - 18] = 1;
      reject(bytes);
    });

    test('文本严格 UTF-8 且许可和代码非空', () {
      reject(
        zip(
          files: {
            'index.js': [255],
          },
        ),
      );
      reject(
        zip(
          files: {
            'LICENSE': [0x20],
          },
        ),
      );
      reject(
        zip(
          files: {
            'index.js': [0],
          },
        ),
      );
      reject(
        zip(
          files: {
            'manifest.json': [0xff],
          },
        ),
      );
    });

    test('接受合成 PNG 与两种静态 WebP', () {
      for (final icon in [png, webp, lossless]) {
        final package = parseAnimePluginPackage(pack(icon: icon));
        expect(package.iconBytes, icon);
        expect(package.iconExtension, icon == png ? 'png' : 'webp');
      }
    });

    test('拒绝 SVG 和伪造 PNG、WebP 魔数或文件尾', () {
      reject(zip(files: {'icon.png': utf8.encode('<svg><script/></svg>')}));
      reject(zip(files: {'icon.webp': png}));
      reject(zip(files: {'icon.png': webp}));
      reject(
        zip(
          files: {
            'icon.png': [...png, 0],
          },
        ),
      );
      reject(
        zip(
          files: {
            'icon.webp': [0, ...webp.skip(1)],
          },
        ),
      );
    });

    test('按像素边长拒绝小文件伪造巨大画布', () {
      final wide = Uint8List.fromList(png);
      final data = ByteData.sublistView(wide);
      data.setUint32(16, 1025);
      data.setUint32(29, getCrc32(Uint8List.sublistView(wide, 12, 29)));
      reject(zip(files: {'icon.png': wide}));
      final tall = Uint8List.fromList(webp);
      ByteData.sublistView(tall).setUint16(28, 1025, Endian.little);
      reject(zip(files: {'icon.webp': tall}));
    });

    test('拒绝动画块、超大图标、双图标', () {
      final animated = Uint8List.fromList(webp)..setRange(12, 16, ascii.encode('ANIM'));
      reject(zip(files: {'icon.webp': animated}));
      reject(zip(files: {'icon.png': Uint8List(animePluginIconByteLimit + 1)}));
      reject(zip(files: {'icon.png': png, 'icon.webp': webp}));
    });
  });

  group('动漫扩展权限', () {
    Map<String, Object?> network([Map<String, Object?> extra = const {}]) => {
      'origin': origin,
      'pathPrefix': '/api',
      'methods': ['GET'],
      'allowedHeaders': ['x-sample'],
      ...extra,
    };

    AnimePluginManifest decode([Map<String, Object?> rule = const {}]) =>
        AnimePluginManifest.decode(animeManifest()..['network'] = [network(rule)]);

    test('逐项校验编号、版本、构建号、模式、语言和分级', () {
      for (final entry in <String, Object?>{
        'id': '../x',
        'name': '   ',
        'version': 0,
        'minAppBuild': -1,
        'mode': 'custom',
        'lang': '中',
        'maxContentRating': 'unknown',
        'changelog': '\x00',
      }.entries) {
        expect(() => AnimePluginManifest.decode(animeManifest()..[entry.key] = entry.value), throwsFormatException);
      }
    });

    test('能力列表非空且无重复和未知项', () {
      for (final items in [
        <String>[],
        ['search', 'search'],
        ['unknown'],
      ]) {
        expect(() => AnimePluginManifest.decode(animeManifest()..['capabilities'] = items), throwsFormatException);
      }
    });

    test('只接受绝对 HTTPS 公网源', () {
      for (final address in [
        'http://source.example.test',
        'https://127.0.0.1',
        'https://[::1]',
        'https://localhost',
        'https://user@host.test',
        'https://host.test/path',
        'https://host.test?test',
        'https://host.local',
        'https://host.home',
        'https://host.arpa',
        'https://host.localdomain',
        'https://host.test:65536',
      ]) {
        expect(() => decode({'origin': address}), throwsFormatException, reason: address);
      }
    });

    test('通配授权禁止 IP、公共后缀、平台及直接租户', () {
      for (final host in [
        '127.1',
        '127.0.0.1',
        'com',
        'com.cn',
        'co.uk',
        'school.nz',
        'museum.no',
        'example.co.jp',
        'example.com.cn',
        'bj.cn',
        'id.au',
        'pages.dev',
        'tenant.github.io',
        's3.amazonaws.com',
        'chtr.k12.ma.us',
        'tenant.k12.ma.us',
        'tenant.foo.kawasaki.jp',
        'render.com',
        'schools.nsw.edu.au',
        'tenant.run.app',
        'edge.tenant.run.app',
        'app.render.com',
        'eu.org',
        'tenant.eu.org',
        'wordpress.com',
        'host.test.',
      ]) {
        expect(
          () => decode({'origin': 'https://$host', 'includeSubdomains': true}),
          throwsFormatException,
          reason: host,
        );
      }
    });

    test('国家和地区顶级域依据真实后缀区分独立站点和共享平台', () {
      for (final suffix in ['tv', 'me', 'cc', 'io', 'to', 'la', 'ac', 'gg', 'ai', 'cn', 'jp', 'com.cn', 'co.jp']) {
        final root = suffix.contains('.') ? 'player.example.$suffix' : 'example.$suffix';
        final manifest = decode({'origin': 'https://$root', 'includeSubdomains': true});
        expect(manifest.allows(Uri.parse('https://media.$root/api'), 'GET'), isTrue, reason: root);
      }
    });

    test('通配授权固定端口、边界、方法和完整路径段', () {
      final manifest = decode({'includeSubdomains': true});
      expect(manifest.allows(Uri.parse('https://cdn.source.example.test/api/a'), 'GET'), isTrue);
      expect(manifest.allows(Uri.parse('$origin/api'), 'GET'), isTrue);
      expect(manifest.allows(Uri.parse('$origin/api'), 'POST'), isFalse);
      for (final url in [
        '$origin/apis',
        '$origin/api?_method=DELETE',
        '$origin/api?%5fMETHOD=DELETE',
        '$origin/api/%252f',
        '$origin/api/a%3bb',
        '$origin/api/a%5cb',
        '$origin:444/api',
        'https://x-source.example.test/api',
        '$origin/api#fragment',
      ]) {
        expect(manifest.allows(Uri.parse(url), 'GET'), isFalse, reason: url);
      }
    });

    test('拒绝目录穿越、双重转义和路径分隔符注入', () {
      for (final path in ['api', '/api/../', '/a//b', '/a%252f', '/a%2fb', '/a\\b', '/api;']) {
        expect(() => decode({'pathPrefix': path}), throwsFormatException, reason: path);
      }
    });

    test('源站声明 Referer、Origin 和 Cookie 后仅在指定范围内生效', () {
      final manifest = decode({
        'allowedHeaders': ['Referer', 'origin', 'Cookie', 'x-requested-with', 'x-custom'],
      });
      const headers = {
        'referer': origin,
        'Origin': origin,
        'Cookie': 'theme=dark',
        'X-Requested-With': 'XMLHttpRequest',
        'X-Custom': 'public',
      };
      expect(manifest.allows(Uri.parse('$origin/api'), 'GET', headers), isTrue);
      expect(manifest.allows(Uri.parse('$origin/other'), 'GET', headers), isFalse);
      expect(manifest.allows(Uri.parse('$origin/api'), 'GET', {'cookie': 'a', 'Cookie': 'b'}), isFalse);
    });

    test('禁用其他凭据、代理、跳点和方法改写头', () {
      for (final header in [
        'host',
        'connection',
        'set-cookie',
        'authorization',
        'x-api-key',
        'proxy-authorization',
        'sec-fetch-site',
        'x-forwarded-host',
        'x-http-method-override',
        'content-length',
        'transfer-encoding',
        'x-header\n',
      ]) {
        expect(
          () => decode({
            'allowedHeaders': [header],
          }),
          throwsFormatException,
          reason: header,
        );
      }
    });

    test('请求头不区分大小写，禁止重复、换行、其他方法或路径越权', () {
      final manifest = AnimePluginManifest.decode(
        animeManifest()
          ..['network'] = [
            network(),
            network({
              'methods': ['POST'],
              'allowedHeaders': ['x-post'],
            }),
            network({
              'pathPrefix': '/api/v2',
              'allowedHeaders': ['x-v2'],
            }),
          ],
      );
      final uri = Uri.parse('$origin/api');
      expect(manifest.allows(uri, 'GET', {'X-Sample': 'a'}), isTrue);
      expect(manifest.allows(uri, 'GET', {'X-Sample': 'a', 'x-sample': 'b'}), isFalse);
      expect(manifest.allows(uri, 'GET', {'X-Sample': 'a\rb'}), isFalse);
      expect(manifest.allows(uri, 'GET', {'x-post': 'a'}), isFalse);
      expect(manifest.allows(uri, 'GET', {'x-v2': 'a'}), isFalse);
      expect(manifest.allows(Uri.parse('$origin/api/v2'), 'GET', {'x-v2': 'a', 'x-sample': 'b'}), isTrue);
    });

    test('线路必须有 routes 能力、唯一编号并满足 GET 授权', () {
      Map<String, Object?> route(String url) => {'id': 'a', 'name': '主线', 'url': url};
      final entry = route('$origin/api');
      final spec = animeManifest()
        ..['network'] = [network()]
        ..['routes'] = [entry];
      expect(AnimePluginManifest.decode(spec).routes.single.url, Uri.parse('$origin/api'));
      for (final routes in [
        [entry, entry],
        [route('https://@source.example.test/api')],
        [route('$origin/other')],
        [route('$origin/api?api_key=sample')],
        [route('$origin/api?accessToken=sample')],
        [route('$origin/api?x-http-method=DELETE')],
      ]) {
        expect(() => AnimePluginManifest.decode(spec..['routes'] = routes), throwsFormatException);
      }
      spec['routes'] = [entry];
      spec['capabilities'] = ['search'];
      expect(() => AnimePluginManifest.decode(spec), throwsFormatException);
    });

    test('增加方法、扩大路径、开放子域或请求头均需复审，反向收窄可直接应用', () {
      final before = decode();
      for (final change in <Map<String, Object?>>[
        {
          'methods': ['GET', 'POST'],
        },
        {'pathPrefix': '/'},
        {'includeSubdomains': true},
        {
          'allowedHeaders': ['x-sample', 'x-extra'],
        },
      ]) {
        final after = decode(change);
        expect(after.expandsPermissions(before), isTrue);
        expect(before.expandsPermissions(after), isFalse);
      }
    });

    test('提高分级、速率或改用脚本需复审', () {
      final initial = AnimePluginManifest.decode(animeManifest());
      final higher = AnimePluginManifest.decode(animeManifest()..['maxContentRating'] = 'mature');
      final faster = AnimePluginManifest.decode(animeManifest()..['pacing'] = {'requests': 5, 'windowMs': 1000});
      final declarative = AnimePluginManifest.decode(animeManifest(mode: 'declarative'));
      expect(higher.expandsPermissions(initial), isTrue);
      expect(faster.expandsPermissions(initial), isTrue);
      expect(initial.expandsPermissions(declarative), isTrue);
    });
  });
}
