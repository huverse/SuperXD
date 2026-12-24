import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as image;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/gateway/anime/anime_trace_moe_client.dart';

void registerTraceTests() {
  group('trace.moe', () {
    const source = 'https://images.example.org/shot.png';
    final requests = <http.Request>[];
    late AnimeTraceMoeClient client;
    late http.Response response;

    AnimeTraceMoeClient create({String? apiKey, bool Function()? before}) {
      final client = AnimeTraceMoeClient(
        apiKey: apiKey,
        onBeforeRequest: before,
        client: MockClient((request) async {
          requests.add(request);
          return response;
        }),
      );
      addTearDown(client.close);
      return client;
    }

    Matcher failed(AnimeGatewayError code) => throwsA(
      isA<AnimeGatewayException>().having((e) => e.code, 'code', code),
    );

    setUp(() {
      requests.clear();
      response = http.Response('{"error":"","result":[]}', 200);
      client = create();
    });

    test('PNG 仅向搜索端点上传等比缩放的 JPEG', () async {
      final png = image.encodePng(image.Image(width: 1600, height: 800));
      expect(await client.searchByImageBytes(png), isEmpty);
      final request = requests.single;
      expect(request.method, 'POST');
      expect(
        request.url.toString(),
        'https://api.trace.moe/search?anilistInfo=2',
      );
      expect(request.headers['x-trace-key'], isNull);
      expect(request.headers['content-type'], 'image/jpeg');
      expect(request.bodyBytes.length, lessThanOrEqualTo(4 << 20));
      final decoded = image.decodeJpg(request.bodyBytes)!;
      expect((decoded.width, decoded.height), (1280, 640));
      expect(image.decodeJpgExif(request.bodyBytes), isNull);
    });

    test('JPEG 自动转正一次，清除相机、GPS、内嵌缩略图和 ICC', () async {
      final frame = image.Image(width: 40, height: 24);
      frame.exif.imageIfd
        ..orientation = 6
        ..model = 'SyntheticCamera';
      frame.exif.gpsIfd.setGpsLocation(latitude: 1, longitude: 2);
      frame.exif.thumbnailIfd.orientation = 1;
      frame.exif.thumbnailData = image.encodeJpg(
        image.Image(width: 3, height: 2),
      );
      frame.iccProfile = image.IccProfile(
        'icc',
        image.IccProfileCompression.none,
        Uint8List.fromList(utf8.encode('SyntheticProfile')),
      );
      final original = image.encodeJpg(frame);
      final exif = image.decodeJpgExif(original)!;
      expect(exif.imageIfd.orientation, 6);
      expect(exif.imageIfd.model, contains('SyntheticCamera'));
      expect(exif.gpsIfd.gpsLatitude, 1);
      expect(exif.thumbnailData, isNotEmpty);
      expect(image.decodeJpg(original)!.iccProfile, isNotNull);
      await client.searchByImageBytes(original);
      final jpeg = requests.single.bodyBytes;
      final decoded = image.decodeJpg(jpeg)!;
      expect((decoded.width, decoded.height), (24, 40));
      expect(image.decodeJpgExif(jpeg), isNull);
      expect(decoded.iccProfile, isNull);
      expect(latin1.decode(jpeg), isNot(contains('Synthetic')));
    });

    test('从 PNG eXIf 读取方向，输出不携带方向标签', () async {
      final png = image.encodePng(image.Image(width: 32, height: 16));
      // IHDR 后插入仅含 orientation=6 的 TIFF 目录与 eXIf 块校验码。
      final chunk = base64Decode(
        'AAAAGmVYSWZJSSoACAAAAAEAEgEDAAEAAAAGAAAAAAAAALdIESk=',
      );
      await client.searchByImageBytes(
        Uint8List.fromList([...png.take(33), ...chunk, ...png.skip(33)]),
      );
      final jpeg = requests.single.bodyBytes;
      final decoded = image.decodeJpg(jpeg)!;
      expect((decoded.width, decoded.height), (16, 32));
      expect(image.decodeJpgExif(jpeg), isNull);
    });

    test('WebP 小图不放大，仍重编码 JPEG', () async {
      final bytes = image.encodeWebP(image.Image(width: 15, height: 18));
      await client.searchByImageBytes(bytes);
      final imageOut = image.decodeJpg(requests.single.bodyBytes)!;
      expect((imageOut.width, imageOut.height), (15, 18));
    });

    test('大 JPEG 自动按较长边缩小，压缩品质与目标一致', () async {
      final source = image.Image(width: 96, height: 1536);
      final original = image.encodeJpg(source);
      await client.searchByImageBytes(original);
      final scaled = image.Image(width: 80, height: 1280);
      expect(requests.single.bodyBytes, image.encodeJpg(scaled, quality: 85));
    });

    test('超长图片短边保留至少一像素', () async {
      await client.searchByImageBytes(
        image.encodePng(image.Image(width: 1, height: 3200)),
      );
      final decoded = image.decodeJpg(requests.single.bodyBytes)!;
      expect((decoded.width, decoded.height), (1, 1280));
    });

    test('空输入、魔数不符和截断文件均拒绝上传', () async {
      for (final bytes in [
        Uint8List(0),
        Uint8List.fromList(utf8.encode('<html/>')),
        Uint8List.fromList([255, 216, 255, 224]),
        Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
      ]) {
        await expectLater(
          client.searchByImageBytes(bytes),
          failed(AnimeGatewayError.invalidInput),
        );
      }
      expect(requests, isEmpty);
    });

    test('原始文件超过 25 MiB 在解码前拒绝', () async {
      await expectLater(
        client.searchByImageBytes(Uint8List((25 << 20) + 1)),
        failed(AnimeGatewayError.tooLarge),
      );
      expect(requests, isEmpty);
    });

    test('图像预处理期间撤销搜索，不得上传旧图', () async {
      final bytes = image.encodePng(image.Image(width: 16, height: 8));
      final pending = client.searchByImageBytes(bytes);
      client.cancelPending();
      await expectLater(pending, failed(AnimeGatewayError.cancelled));
      expect(requests, isEmpty);
      await client.searchByImageUrl(source);
      expect(requests, hasLength(1));
    });

    test('单次撤回图片预处理不上传旧图，不中断同工作区的链接请求', () async {
      final bytes = image.encodePng(image.Image(width: 1200, height: 900));
      final stop = Completer<void>();
      final pending = client.searchByImageBytes(bytes, cancel: stop.future);
      final other = client.searchByImageUrl(source);
      stop.complete();
      await expectLater(pending, failed(AnimeGatewayError.cancelled));
      expect(await other, isEmpty);
      expect(requests.single.url.queryParameters['url'], source);
    });

    test('单次撤回已发出的图搜，其他请求仍可独立完成', () async {
      final ready = Completer<void>();
      final stop = Completer<void>();
      final slow = Completer<http.Response>();
      final trace = AnimeTraceMoeClient(
        client: MockClient((request) async {
          if (ready.isCompleted) return response;
          ready.complete();
          return slow.future;
        }),
      );
      addTearDown(trace.close);
      final pending = trace.searchByImageUrl(source, cancel: stop.future);
      await ready.future;
      stop.complete();
      await expectLater(pending, failed(AnimeGatewayError.cancelled));
      expect(await trace.searchByImageUrl(source), isEmpty);
      slow.complete(response);
    });

    test('公网图片地址作为独立参数，密钥仅出现在请求头，日志不含图片和凭据', () async {
      final previous = campusLog;
      final diagnostics = campusDiagnostics;
      final logs = <String>[];
      addTearDown(() {
        campusLog = previous;
        campusDiagnostics = diagnostics;
      });
      campusLog = logs.add;
      campusDiagnostics = true;
      var checks = 0;
      const url = '$source?img=testImage&x=2';
      await create(
        apiKey: 'testCredential',
        before: () {
          checks++;
          return true;
        },
      ).searchByImageUrl(url);
      final request = requests.single;
      expect(checks, 1);
      expect(request.method, 'POST');
      expect(request.url.host, 'api.trace.moe');
      expect(request.url.queryParameters, {'anilistInfo': '2', 'url': url});
      expect(request.headers['x-trace-key'], 'testCredential');
      expect(request.bodyBytes, isEmpty);
      expect(logs, isNotEmpty);
      expect(
        logs.join(),
        isNot(
          matches(
            RegExp('https|testCredential|testImage|shot.png|anilistInfo'),
          ),
        ),
      );
    });

    test('密钥含换行或联网策略拒绝，均不发送图片', () async {
      final bytes = image.encodePng(image.Image(width: 16, height: 8));
      await expectLater(
        create(apiKey: 'a\r\nb').searchByImageBytes(bytes),
        failed(AnimeGatewayError.invalidInput),
      );
      await expectLater(
        create(before: () => throw StateError('denied'))
            .searchByImageBytes(bytes),
        failed(AnimeGatewayError.denied),
      );
      expect(requests, isEmpty);
    });

    test('拒绝明文、带凭据、内网、回环、畸形及混淆主机的图片地址', () async {
      for (final url in [
        'http://images.example.org/p.png',
        'https://a:b@images.example.org/p.png',
        'https://@images.example.org/p.png',
        'https://localhost/p.png',
        'https://127.0.0.1/p.png',
        'https://[::1]/p.png',
        'https://[::ffff:10.0.0.1]/p.png',
        'https://10.0.1.1/p.png',
        'https://127.1/p.png',
        'https://0x7f000001/p.png',
        'https://2130706433/p.png',
        'https://images.example.org\\@127.0.0.1/p.png',
        'file:///p.png',
        'https:///p.png',
        '$source\n',
      ]) {
        await expectLater(
          client.searchByImageUrl(url),
          failed(AnimeGatewayError.invalidInput),
          reason: url,
        );
      }
      expect(requests, isEmpty);
    });

    test('相似度降序，0.87 及以上可信，兼容整集、合集和未知', () async {
      response = http.Response(
        jsonEncode({
          'result': [
            {'similarity': 0.869, 'episode': null},
            {
              'similarity': 0.99,
              'anilist': {'id': 111},
              'episode': [1, 2, 2.5],
              'from': 3,
              'to': 4.3,
              'image': source,
              'video': 'https://clips.example.org/clip.mp4',
            },
            {'similarity': 0.87, 'episode': 6, 'anilist': 222},
          ],
        }),
        200,
      );
      final rows = await client.searchByImageUrl(source);
      expect(rows.map((row) => row.similarity), [0.99, 0.87, 0.869]);
      expect(rows.map((row) => row.isLowConfidence), [false, false, true]);
      expect(rows.map((row) => row.anilistId), [111, 222, null]);
      expect(rows.map((row) => row.episodes), [
        [1, 2, 2.5],
        [6],
        <num>[],
      ]);
      expect(rows.first.from, 3);
      expect(rows.first.to, 4.3);
      expect(rows.first.image, Uri.parse(source));
      expect(rows.first.video, Uri.parse('https://clips.example.org/clip.mp4'));
    });

    test('标题依次用中文、原名、罗马音、英文及文件名，跳过空白', () async {
      const keys = ['chinese', 'native', 'romaji', 'english'];
      const names = ['中文', '原名', 'Roma', 'Title'];
      response = http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'result': [
              for (var i = 0; i <= keys.length; i++)
                {
                  'similarity': 1 - i / 10,
                  'anilist': {
                    'title': {
                      for (var j = 0; j < keys.length; j++)
                        keys[j]: j < i ? '   ' : names[j],
                    },
                  },
                  'filename': 'sample.mp4',
                },
            ],
          }),
        ),
        200,
      );
      final rows = await client.searchByImageUrl(source);
      expect(rows.map((row) => row.title), [...names, 'sample.mp4']);
    });

    test('忽略无效命中及非公网预览，保留合法项', () async {
      response = http.Response(
        '{"result":[null,{"similarity":2},'
        '{"similarity":1,"image":"http://127.0.0.1/",'
        '"video":"https://192.168.0.2/"}]}',
        200,
      );
      final row = (await client.searchByImageUrl(source)).single;
      expect(row.image, isNull);
      expect(row.video, isNull);
    });

    test('正文错误、无效结构与全坏命中均归类为响应错误', () async {
      for (final body in [
        'invalid json',
        '{"error":"upstream","result":[]}',
        '{}',
        '{"result":[{}]}',
      ]) {
        response = http.Response(body, 200);
        await expectLater(
          client.searchByImageUrl(source),
          failed(AnimeGatewayError.invalidResponse),
        );
      }
    });

    test('402 额度不足，不自动重新上传', () async {
      response = http.Response('', 402);
      await expectLater(
        client.searchByImageUrl(source),
        failed(AnimeGatewayError.quotaExceeded),
      );
      expect(requests, hasLength(1));
    });

    test('429 返回 Retry-After，不自动重试', () async {
      response = http.Response('', 429, headers: {'Retry-After': '25'});
      await expectLater(
        client.searchByImageUrl(source),
        throwsA(
          isA<AnimeGatewayException>()
              .having((e) => e.code, 'code', AnimeGatewayError.rateLimited)
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(seconds: 25),
              ),
        ),
      );
      expect(requests, hasLength(1));
    });
  });
}
