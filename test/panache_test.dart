import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/lab/panache/panache_client.dart';
import 'package:superxd/toolbox/lab/panache/panache_models.dart';
import 'package:superxd/toolbox/lab/panache/panache_page.dart';
import 'package:superxd/toolbox/lab/panache/panache_service.dart';
import 'package:superxd/toolbox/lab/panache/panache_store.dart';
import 'package:superxd/toolbox/lab/panache/panache_text_prep.dart';
import 'package:superxd/toolbox/lab/panache/panache_vault.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'toolbox_test_support.dart';

// 1x1 有效 PNG 字节，供渲染结果与预览测试使用。
final _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg==',
);

const _testToken = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
final _testEndpoint = PanacheEndpoint(
  origin: Uri.parse('https://panache.example.com:8443'),
  token: _testToken,
  custom: false,
);

http.Response _jsonResponse(Object payload, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(payload)),
  status,
  headers: const {'content-type': 'application/json; charset=utf-8'},
);

Future<void> _waitUntil(WidgetTester tester, bool Function() done) async {
  for (var attempt = 0; attempt < 200 && !done(); attempt++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(done(), isTrue);
}

class _FakePublisher implements ToolboxFilePublisher {
  final published = <({String source, String filename, String mimeType, int bytes})>[];
  final opened = <({Uri uri, String mimeType})>[];

  @override
  Future<Uri?> publish({
    required String id,
    required String source,
    required String filename,
    required String mimeType,
  }) async => Uri.parse('content://downloads/$filename');

  @override
  Future<Uri?> publishExternal({
    required String source,
    required String filename,
    required String mimeType,
  }) async {
    final file = File(source);
    expect(await file.exists(), isTrue, reason: '导出时缓存源文件必须存在');
    published.add((source: source, filename: filename, mimeType: mimeType, bytes: await file.length()));
    return Uri.parse('content://downloads/$filename');
  }

  @override
  Future<void> open(Uri uri, String mimeType) async {
    opened.add((uri: uri, mimeType: mimeType));
  }
}

void main() {
  group('Panache 地址校验与参数序列化', () {
    test('parsePanacheOrigin 支持 HTTP(S)、内网与自选端口，拒绝凭据、路径和非法端口', () {
      expect(PanacheService.serviceId, 'lab.panache');
      expect(parsePanacheOrigin('https://203.0.113.10:8443/').toString(), 'https://203.0.113.10:8443');
      expect(parsePanacheOrigin('https://write.example.com').toString(), 'https://write.example.com');
      expect(parsePanacheOrigin('http://127.0.0.1:5006').toString(), 'http://127.0.0.1:5006');
      expect(parsePanacheOrigin('http://localhost:5006').toString(), 'http://localhost:5006');

      for (final address in [
        'http://203.0.113.10:8443',
        'https://192.168.1.10:8443',
        'http://10.0.0.1:8443',
        'https://example.local:8443',
        'http://panache:5006',
        'http://[fd00::1]:5006',
      ]) {
        expect(parsePanacheOrigin(address).origin, address);
      }

      for (final bad in [
        '',
        'ftp://example.local',
        'http://example.local:0',
        'http://example.local:65536',
        'http://example.local:99999999999999999999999999',
        'http://example.local#part',
        'http://host name',
        'https://user:pass@write.example.com',
        'https://write.example.com/subpath',
        'https://write.example.com?a=1',
      ]) {
        expect(() => parsePanacheOrigin(bad), throwsA(isA<PanacheException>()), reason: bad);
      }
    });

    test('自托管允许短令牌，空白令牌不发请求，拒绝跳转不写入配置', () async {
      final vault = MemoryPanacheVault();
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        expect(request.followRedirects, isFalse);
        expect(request.headers['Authorization'], 'Bearer x');
        if (request.url.host == 'redirect.local') {
          return http.Response('', 302, headers: {'location': 'https://other.example.com/'});
        }
        expect(request.headers['Origin'], 'http://[fd00::1]:5006');
        return _jsonResponse({'rendering_available': true});
      });
      final service = PanacheService(vault: vault, store: MemoryPanacheStore(), client: PanacheClient(client: client));
      addTearDown(service.close);
      const url = 'http://[fd00::1]:5006';
      await expectLater(
        service.saveCustomServer(url, '   '),
        throwsA(isA<PanacheException>().having((e) => e.failure, 'failure', PanacheFailure.invalidParameter)),
      );
      expect(requests, 0);
      await expectLater(
        service.saveCustomServer('http://redirect.local', 'x'),
        throwsA(isA<PanacheException>().having((e) => e.message, 'message', contains('HTTP 302'))),
      );
      expect(await vault.load(), isNull);
      await service.saveCustomServer(url, ' x ');
      final saved = await vault.load();
      expect(saved?.url, url);
      expect(saved?.token, 'x');
    });

    test('PanacheSettings.toFormFields 正确映射纸张、墨色、自然度与导出模式', () {
      const base = PanacheSettings(
        fontOption: '霞鹜文楷.ttf',
        paper: PanachePaperPreset.grid,
        size: PanacheSizePreset.a5,
        fontSize: 90,
        lineSpacing: 150,
        inkId: 'blue_black',
        naturalness: 0.5,
        strikethrough: true,
        firstLineIndent: true,
      );
      final preview = base.toFormFields(
        text: '测试正文',
        preview: true,
        fullPreview: true,
        pdfSave: false,
        hasPhotoBackground: false,
      );
      expect(preview['font_option'], '霞鹜文楷.ttf');
      expect(preview['paper_pattern'], 'grid');
      expect(preview['width'], '1748');
      expect(preview['height'], '2480');
      expect(preview['fill'], '26,52,108,255');
      expect(preview['strikethrough_probability'], '0.005');
      expect(preview['first_line_indent'], 'true');
      expect(preview['preview'], 'true');
      expect(preview['full_preview'], 'true');
      expect(preview['pdf_save'], 'false');

      final photoFields = base
          .copyWith(paper: PanachePaperPreset.photo, guidedRows: true)
          .toFormFields(
            text: '纸上作业',
            preview: false,
            fullPreview: false,
            pdfSave: true,
            hasPhotoBackground: true,
          );
      expect(photoFields.containsKey('width'), isFalse);
      expect(photoFields['background_ruled'], 'true');
      expect(photoFields['pdf_save'], 'true');
      expect(photoFields['grid_layout'], 'false');

      final tuned = base
          .copyWith(
            latinFont: PanacheLatinFont.kalam,
            latinDigits: true,
            inkThickness: 0.44,
            inkSoftness: 1.26,
            exportBlurPx: 0.76,
            monospaced: true,
            gridLayout: true,
            autoFormat: false,
          )
          .toFormFields(
            text: '方格纸',
            preview: true,
            fullPreview: false,
            pdfSave: false,
            hasPhotoBackground: false,
          );
      expect(tuned['latin_font_option'], 'kalam');
      expect(tuned['digit_font'], 'latin');
      expect(tuned['ink_thickness'], '0.4');
      expect(tuned['ink_softness'], '1.3');
      expect(tuned['export_blur_px'], '0.8');
      expect(tuned['monospaced'], 'true');
      expect(tuned['grid_layout'], 'true');

      final restored = PanacheSettings.fromJson(
        base
            .copyWith(
              latinFont: PanacheLatinFont.handlee,
              latinDigits: true,
              inkThickness: -0.5,
              inkSoftness: 0.6,
              exportBlurPx: 0.4,
              monospaced: true,
              gridLayout: true,
              autoFormat: false,
            )
            .toJson(),
      );
      expect(restored.latinFont, PanacheLatinFont.handlee);
      expect(restored.latinDigits, isTrue);
      expect(restored.inkThickness, -0.5);
      expect(restored.inkSoftness, 0.6);
      expect(restored.exportBlurPx, 0.4);
      expect(restored.monospaced, isTrue);
      expect(restored.gridLayout, isTrue);
      expect(restored.autoFormat, isFalse);
    });

    test('preparePanacheText 正确转换 Markdown 与 LaTeX 公式并原样保留 Panache 原生指令', () {
      const sample = '''
# 实验报告

- 质能方程：\$E = mc^2\$，求根公式：\$\$x = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}\$\$
- 积分：\$\\int_0^\\infty e^{-x}\\,dx = 1\$，角度 \$90^\\circ\$，向量 \$\\vec{F} = m\\vec{a}\$，实数集 \$x \\in \\mathbb{R}\$
- **重点**：价格 \\\$50 不误伤，`raw_code^2` 保留原样

| 变量 | 取值 |
| --- | :---: |
| \$\\alpha\$ | \$\\frac{1}{2}\$ |

---
>>> 2026年12月9日
⟦boxed|保留节点⟧
\\begin{circuitikz}
\\draw (0,0) to[R] (2,0);
\\end{circuitikz}
![图](data:image/png;base64,AAAA)
''';
      final out = preparePanacheText(sample);
      expect(out, contains('实验报告'));
      expect(out, isNot(contains('# 实验报告')));
      expect(out, contains('• 质能方程：E = mc^(2)'));
      expect(out, contains('x = (-b ± √(b^(2) - 4ac))/2a'));
      expect(out, contains('∫_(0)^(∞) e^(-x) dx = 1'));
      expect(out, contains('90°'));
      expect(out, contains('F\u{20d7} = ma\u{20d7}'));
      expect(out, contains('x ∈ ℝ'));
      expect(out, contains('重点：价格 \$50 不误伤，raw_code^2 保留原样'));
      expect(out, contains('变量    取值'));
      expect(out, contains('α    1/2'));
      expect(out, isNot(contains('| --- |')));
      expect(out, contains('\n---\n'));
      expect(out, contains('>>> 2026年12月9日'));
      expect(out, contains('⟦boxed|保留节点⟧'));
      expect(out, contains(r'\begin{circuitikz}'));
      expect(out, contains('![图](data:image/png;base64,AAAA)'));
    });
  });

  group('Panache 安全存储与本机状态持久化', () {
    test('PanacheVault 读写与损坏容错', () async {
      final vault = MemoryPanacheVault();
      expect(await vault.load(), isNull);
      await vault.save(const PanacheCustomConfig(url: 'https://write.example.com:8443', token: _testToken));
      final loaded = await vault.load();
      expect(loaded?.url, 'https://write.example.com:8443');
      expect(loaded?.token, _testToken);
      vault.raw = '{坏数据';
      expect(await vault.load(), isNull);
      await vault.deleteAll();
      expect(await vault.load(), isNull);
    });

    test('FilePanacheStore 原子读写、预设 20 条上限与清除', () async {
      final dir = await Directory.systemTemp.createTemp('panache_store');
      addTearDown(() => dir.delete(recursive: true));
      final store = FilePanacheStore(File('${dir.path}/panache_state.json'));
      expect((await store.load()).draft, isEmpty);

      final presets = [
        for (var i = 0; i < 25; i++)
          PanacheNamedPreset(id: 'p$i', name: '预设$i', settings: PanacheSettings(fontSize: 60 + i.toDouble())),
      ];
      await store.save(PanacheWorkspaceState(draft: '你好 Panache', settings: const PanacheSettings(fontSize: 96), presets: presets));
      final reloaded = await store.load();
      expect(reloaded.draft, '你好 Panache');
      expect(reloaded.settings.fontSize, 96);
      expect(reloaded.presets, hasLength(panachePresetLimit));
      expect(File('${dir.path}/panache_state.json.tmp').existsSync(), isFalse);

      await store.clear();
      expect((await store.load()).presets, isEmpty);
    });
  });

  group('PanacheClient 与 PanacheService', () {
    test('健康检查、字体列表、文档提取、横线识别与多页渲染轮询全链路', () async {
      var pollCount = 0;
      String? capturedTaskId;
      final mock = MockClient((request) async {
        expect(request.headers['Authorization'], 'Bearer $_testToken');
        expect(request.headers['Origin'], 'https://panache.example.com:8443');
        switch (request.url.path) {
          case '/api/health':
            return _jsonResponse({'status': 'ok', 'rendering_available': true});
          case '/api/version':
            return _jsonResponse({'version': '1.25.0'});
          case '/api/fonts_info':
            return _jsonResponse(['霞鹜文楷.ttf', '云烟体.ttf']);
          case '/api/textfileprocess':
            return _jsonResponse({'text': '提取出的文档内容'});
          case '/api/imagefileprocess':
            return _jsonResponse({
              'marginLeft': 80,
              'marginRight': 80,
              'marginTop': 120,
              'marginBottom': 100,
              'lineSpacing': 160,
              'layoutTopMargin': 130,
              'layoutBottomMargin': 100,
              'imageWidth': 2000,
              'imageHeight': 2800,
              'deskewAngleDegrees': 1.2,
              'confidence': 0.92,
            });
          case '/api/generate_handwriting':
            capturedTaskId = request.headers['X-Panache-Task-Id'];
            return _jsonResponse({'status': 'accepted', 'task_id': capturedTaskId});
          case final p when p.startsWith('/api/generate_handwriting/task/') && p.endsWith('/result'):
            return _jsonResponse({
              'status': 'success',
              'images': [base64Encode(_tinyPng), base64Encode(_tinyPng)],
            });
          case final p when p.startsWith('/api/generate_handwriting/task/'):
            pollCount++;
            return _jsonResponse({
              'task_id': capturedTaskId,
              'task_status': pollCount >= 2 ? 'completed' : 'processing',
              'task_stage': pollCount >= 2 ? 'completed' : 'rendering',
              'task_progress': pollCount >= 2 ? 100 : 45,
              'task_message': pollCount >= 2 ? '生成完成' : '已生成 1 页',
              'pages_completed': pollCount >= 2 ? 2 : 1,
            });
          default:
            return http.Response('not found', 404);
        }
      });

      final client = PanacheClient(client: mock, pollInterval: const Duration(milliseconds: 5));
      addTearDown(client.close);

      final health = await client.health(_testEndpoint);
      expect((health.version, health.renderingAvailable), ('1.25.0', true));
      expect(await client.fonts(_testEndpoint), ['霞鹜文楷.ttf', '云烟体.ttf']);
      expect(
        await client.extractTextFile(_testEndpoint, filename: 'note.txt', bytes: Uint8List.fromList(utf8.encode('hi'))),
        '提取出的文档内容',
      );
      final paper = await client.identifyPaper(_testEndpoint, filename: 'paper.jpg', bytes: _tinyPng);
      expect((paper.lineSpacing, paper.marginLeft), (160, 80));

      final progresses = <int>[];
      final result = await client.renderAndFetch(
        _testEndpoint,
        fields: const PanacheSettings().toFormFields(
          text: '多页手写',
          preview: true,
          fullPreview: true,
          pdfSave: false,
          hasPhotoBackground: false,
        ),
        onProgress: (state) => progresses.add(state.progress),
      );
      expect(progresses, [45, 100]);
      final pages = PanacheClient.decodePreviewPages(result.bytes, result.contentType);
      expect(pages, hasLength(2));
      expect(pages.first, _tinyPng);
    });

    test('HTTP 401/403/503 错误码映射与取消任务通知服务端', () async {
      var cancelCalled = false;
      final mock = MockClient((request) async {
        if (request.url.path == '/api/health') {
          return _jsonResponse({'error_code': 'unauthorized', 'message': '需要访问令牌'}, 401);
        }
        if (request.url.path == '/api/fonts_info') {
          return _jsonResponse({'error_code': 'queue_full', 'message': '队列已满'}, 503);
        }
        if (request.url.path == '/api/generate_handwriting') {
          return _jsonResponse({'status': 'accepted', 'task_id': request.headers['X-Panache-Task-Id']});
        }
        if (request.url.path.endsWith('/cancel')) {
          cancelCalled = true;
          return _jsonResponse({'task_status': 'cancelled'});
        }
        return _jsonResponse({
          'task_status': 'processing',
          'task_stage': 'rendering',
          'task_progress': 10,
          'task_message': '渲染中',
          'pages_completed': 0,
        });
      });

      final client = PanacheClient(client: mock, pollInterval: const Duration(milliseconds: 50));
      addTearDown(client.close);

      await expectLater(
        () => client.health(_testEndpoint),
        throwsA(isA<PanacheException>().having((e) => e.failure, 'failure', PanacheFailure.unauthorized)),
      );
      await expectLater(
        () => client.fonts(_testEndpoint),
        throwsA(isA<PanacheException>().having((e) => e.failure, 'failure', PanacheFailure.queueFull)),
      );

      final cancel = Completer<void>();
      Future<void>.delayed(const Duration(milliseconds: 20), cancel.complete);
      await expectLater(
        () => client.renderAndFetch(
          _testEndpoint,
          fields: const {'text': 'hello'},
          cancel: cancel.future,
        ),
        throwsA(isA<PanacheException>().having((e) => e.failure, 'failure', PanacheFailure.cancelled)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(cancelCalled, isTrue);
    });

    test('服务端错误文案剥离网址与 IP，且 TlsException/HttpException 统一收口为网络错误', () async {
      final mock = MockClient((request) async {
        if (request.url.path == '/api/health') {
          return _jsonResponse({
            'error_code': 'server_error',
            'message': 'upstream https://203.0.113.10:8443/x failed at 198.51.100.7:5006 Bearer $_testToken',
          }, 500);
        }
        if (request.url.path == '/api/fonts_info') {
          throw const TlsException('handshake failed for 203.0.113.10');
        }
        throw const HttpException('connection closed at 203.0.113.10:8443');
      });
      final client = PanacheClient(client: mock, pollInterval: const Duration(milliseconds: 1));
      addTearDown(client.close);

      await expectLater(
        () => client.health(_testEndpoint),
        throwsA(
          isA<PanacheException>()
              .having((e) => e.message, 'message', contains('HTTP 500'))
              .having((e) => e.message, 'message', isNot(contains(_testToken)))
              .having((e) => e.message, 'message', isNot(contains('203.0.113.10')))
              .having((e) => e.message, 'message', isNot(contains('198.51.100.7'))),
        ),
      );
      await expectLater(
        () => client.fonts(_testEndpoint),
        throwsA(isA<PanacheException>().having((e) => e.failure, 'failure', PanacheFailure.network)),
      );
      await expectLater(
        () => client.extractTextFile(_testEndpoint, filename: 'a.docx', bytes: Uint8List(4)),
        throwsA(isA<PanacheException>().having((e) => e.failure, 'failure', PanacheFailure.network)),
      );
    });

    test('客户端拒绝非法请求头时不回显令牌', () async {
      final client = PanacheClient(
        client: MockClient((request) async => throw FormatException('invalid header: ${request.headers['Authorization']}')),
      );
      addTearDown(client.close);
      await expectLater(
        client.health(_testEndpoint),
        throwsA(
          isA<PanacheException>()
              .having((e) => e.failure, 'failure', PanacheFailure.invalidParameter)
              .having((e) => e.toString(), 'message', isNot(contains(_testToken))),
        ),
      );
    });

    test('PanacheService 导出 PDF 经缓存落盘并清理临时文件，clearData 清空令牌与状态', () async {
      final cache = await Directory.systemTemp.createTemp('panache_cache');
      addTearDown(() => cache.delete(recursive: true));
      final publisher = _FakePublisher();
      final vault = MemoryPanacheVault();
      final store = MemoryPanacheStore();
      final mock = MockClient((request) async {
        if (request.url.path == '/api/health') {
          return _jsonResponse({'status': 'ok', 'rendering_available': true});
        }
        if (request.url.path == '/api/version') {
          return _jsonResponse({'version': '1.25.0'});
        }
        if (request.url.path == '/api/generate_handwriting') {
          return _jsonResponse({'status': 'accepted', 'task_id': request.headers['X-Panache-Task-Id']});
        }
        if (request.url.path.endsWith('/result')) {
          return http.Response.bytes(
            utf8.encode('%PDF-1.4 sample'),
            200,
            headers: {'content-type': 'application/pdf'},
          );
        }
        return _jsonResponse({
          'task_status': 'completed',
          'task_stage': 'completed',
          'task_progress': 100,
          'task_message': '完成',
          'pages_completed': 1,
        });
      });

      final service = PanacheService(
        vault: vault,
        store: store,
        client: PanacheClient(client: mock, pollInterval: const Duration(milliseconds: 1)),
        publisher: publisher,
        defaultEndpoint: _testEndpoint,
        cacheDirectory: () async => cache,
      );
      addTearDown(service.close);

      final exported = await service.exportDocument(
        format: PanacheExportFormat.pdf,
        text: '测试导出',
        settings: const PanacheSettings(),
      );
      expect(exported.mimeType, 'application/pdf');
      expect(exported.filename, endsWith('.pdf'));
      expect(publisher.published, hasLength(1));
      expect(File(publisher.published.single.source).existsSync(), isFalse, reason: '导出后临时文件应立即删除');

      await service.saveCustomServer('https://custom.example.com:8443', _testToken);
      expect((await service.resolveEndpoint())?.custom, isTrue);
      await service.saveWorkspace(const PanacheWorkspaceState(draft: '草稿'));
      await service.clearData();
      expect(await vault.load(), isNull);
      expect((await store.load()).draft, isEmpty);
    });
  });

  group('PanachePage 界面交互', () {
    late ToolboxFixture fixture;
    late Directory cacheDir;
    setUp(() async {
      fixture = ToolboxFixture();
      await fixture.initialize();
      cacheDir = await Directory.systemTemp.createTemp('panache_ui_cache');
    });
    tearDown(() async {
      await fixture.close();
      if (await cacheDir.exists()) await cacheDir.delete(recursive: true);
    });

    testWidgets('未配置默认服务时展示配置提示，可在服务设置验证并保存自定义服务', (tester) async {
      final mock = MockClient((request) async {
        if (request.url.path == '/api/health') {
          return _jsonResponse({'status': 'ok', 'rendering_available': true});
        }
        if (request.url.path == '/api/version') {
          return _jsonResponse({'version': '1.25.0'});
        }
        return http.Response('not found', 404);
      });
      final service = PanacheService(
        vault: MemoryPanacheVault(),
        store: MemoryPanacheStore(),
        client: PanacheClient(client: mock, pollInterval: const Duration(milliseconds: 1)),
        publisher: _FakePublisher(),
        defaultEndpoint: null,
        cacheDirectory: () async => cacheDir,
      );
      addTearDown(service.close);

      final runtime = ToolboxRuntime.testing(
        catalog: toolboxCatalog,
        store: fixture.store,
        downloads: fixture.manager,
        services: {PanacheService.serviceId: service},
      );

      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: PanachePage(runtime: runtime)));
      await _waitUntil(tester, () => find.text('配置手写服务').evaluate().isNotEmpty);
      expect(find.text('尚未配置手写服务'), findsOneWidget);

      await tester.tap(find.text('配置手写服务'));
      await tester.pumpAndSettle();
      expect(find.text('服务设置'), findsOneWidget);

      await tester.enterText(find.widgetWithText(TextField, '服务地址'), 'http://192.168.1.10:5006');
      await tester.enterText(find.widgetWithText(TextField, '访问令牌'), 'test');
      await tester.tap(find.text('验证并保存'));
      await _waitUntil(tester, () => find.text('服务设置').evaluate().isEmpty);

      expect(find.text('尚未配置手写服务'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    const original = 'https://writer.example.com';
    for (final other in ['http://writer.example.com', 'https://other.example.com', '$original:8443']) {
      testWidgets('切换至 $other 清空预填令牌，只有新输入的令牌可发往新服务', (tester) async {
        final vault = MemoryPanacheVault();
        await vault.save(const PanacheCustomConfig(url: original, token: _testToken));
        final requests = <http.Request>[];
        final mock = MockClient((request) async {
          requests.add(request);
          if (request.url.path == '/api/fonts_info') return _jsonResponse([]);
          return _jsonResponse({'rendering_available': true});
        });
        final service = PanacheService(
          vault: vault,
          store: MemoryPanacheStore(),
          client: PanacheClient(client: mock),
        );
        addTearDown(service.close);
        final runtime = ToolboxRuntime.testing(
          catalog: toolboxCatalog,
          store: fixture.store,
          downloads: fixture.manager,
          services: {PanacheService.serviceId: service},
        );

        await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: PanachePage(runtime: runtime)));
        await tester.pumpAndSettle();
        await tester.tap(find.bySemanticsLabel('服务设置'));
        final address = find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == '服务地址');
        final token = find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == '访问令牌');
        await _waitUntil(tester, () => token.evaluate().isNotEmpty);
        await tester.pumpAndSettle();
        String currentToken() => tester.widget<TextField>(token).controller!.text;
        expect(currentToken(), _testToken);
        await tester.enterText(address, 'https://WRITER.example.com:443/');
        expect(currentToken(), _testToken);
        await tester.enterText(address, other);
        expect(currentToken(), isEmpty);
        await tester.tap(find.text('验证并保存'));
        await tester.pumpAndSettle();
        expect(find.text('请填写访问令牌'), findsOneWidget);
        expect(requests.every((request) => request.url.origin == original), isTrue);

        await tester.enterText(token, 'new');
        await tester.enterText(address, 'http://writer.local:5006');
        expect(currentToken(), 'new');
        await tester.tap(find.text('验证并保存'));
        await tester.pumpAndSettle();
        final updated = requests.where((request) => request.url.origin != original);
        expect(updated, isNotEmpty);
        expect(updated.every((request) => request.headers['Authorization'] == 'Bearer new'), isTrue);
        expect((await vault.load())?.token, 'new');
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('验证时关闭服务设置，版本请求迟到也不覆盖原配置', (tester) async {
      final vault = MemoryPanacheVault();
      await vault.save(const PanacheCustomConfig(url: 'https://writer.example.com', token: _testToken));
      final version = Completer<http.Response>();
      var checkingVersion = false;
      final mock = MockClient((request) async {
        if (request.url.path == '/api/fonts_info') return _jsonResponse([]);
        if (request.url.path == '/api/version') {
          checkingVersion = true;
          return version.future;
        }
        return _jsonResponse({'rendering_available': true});
      });
      final service = PanacheService(
        vault: vault,
        store: MemoryPanacheStore(),
        client: PanacheClient(client: mock),
      );
      addTearDown(service.close);
      final runtime = ToolboxRuntime.testing(
        catalog: toolboxCatalog,
        store: fixture.store,
        downloads: fixture.manager,
        services: {PanacheService.serviceId: service},
      );

      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: PanachePage(runtime: runtime)));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('服务设置'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, '访问令牌'), 'new');
      await tester.tap(find.text('验证并保存'));
      await _waitUntil(tester, () => checkingVersion);
      await tester.tap(find.byTooltip('关闭'));
      version.complete(_jsonResponse({'version': '1.2.3'}));
      await tester.pumpAndSettle();
      expect((await vault.load())?.token, _testToken);
      expect(find.text('已连接自定义服务'), findsNothing);
      expect(find.text('手写文档'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('内置默认服务在服务设置弹层中绝不暴露服务器 IP 或默认地址', (tester) async {
      final ipEndpoint = PanacheEndpoint(
        origin: Uri.parse('https://203.0.113.10:8443'),
        token: _testToken,
        custom: false,
      );
      final service = PanacheService(
        vault: MemoryPanacheVault(),
        store: MemoryPanacheStore(),
        client: PanacheClient(client: MockClient((_) async => _jsonResponse({'status': 'ok'}))),
        publisher: _FakePublisher(),
        defaultEndpoint: ipEndpoint,
        cacheDirectory: () async => cacheDir,
      );
      addTearDown(service.close);

      final runtime = ToolboxRuntime.testing(
        catalog: toolboxCatalog,
        store: fixture.store,
        downloads: fixture.manager,
        services: {PanacheService.serviceId: service},
      );

      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: PanachePage(runtime: runtime)));
      await _waitUntil(tester, () => find.text('正文与公式').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('服务设置'));
      await _waitUntil(tester, () => find.text('当前：内置默认服务').evaluate().isNotEmpty);
      await tester.pumpAndSettle();

      expect(find.text('当前：内置默认服务'), findsOneWidget);
      expect(find.textContaining('203.0.113.10'), findsNothing);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('首次生成直接渲染预览、全屏查看、保存 PNG、打开与预设管理', (tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);

      final publisher = _FakePublisher();
      var submissions = 0;
      final mock = MockClient((request) async {
        if (request.method == 'POST') submissions++;
        if (request.url.path == '/api/fonts_info') {
          return _jsonResponse(['霞鹜文楷.ttf', '云烟体.ttf']);
        }
        if (request.url.path == '/api/generate_handwriting') {
          return _jsonResponse({'status': 'accepted', 'task_id': request.headers['X-Panache-Task-Id']});
        }
        if (request.url.path.endsWith('/result')) {
          return http.Response.bytes(_tinyPng, 200, headers: {'content-type': 'image/png'});
        }
        return _jsonResponse({
          'task_status': 'completed',
          'task_stage': 'completed',
          'task_progress': 100,
          'task_message': '完成',
          'pages_completed': 1,
        });
      });

      final service = PanacheService(
        vault: MemoryPanacheVault(),
        store: MemoryPanacheStore(),
        client: PanacheClient(client: mock, pollInterval: const Duration(milliseconds: 1)),
        publisher: publisher,
        defaultEndpoint: _testEndpoint,
        cacheDirectory: () async => cacheDir,
      );
      addTearDown(service.close);

      final runtime = ToolboxRuntime.testing(
        catalog: toolboxCatalog,
        store: fixture.store,
        downloads: fixture.manager,
        services: {PanacheService.serviceId: service},
      );

      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: PanachePage(runtime: runtime)));
      await _waitUntil(tester, () => find.text('正文与公式').evaluate().isNotEmpty);

      // 进入后可预取字体，点击生成前不提交任何文档。
      expect(submissions, 0);

      await tester.enterText(find.byType(TextField).first, '你好，手写文档测试');
      await tester.pump();
      await tester.ensureVisible(find.text('生成预览'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('生成预览'));
      await _waitUntil(tester, () => find.text('预览结果').evaluate().isNotEmpty);
      await tester.pumpAndSettle();

      expect(submissions, 1);
      expect(find.text('同意并继续'), findsNothing);

      // 进入全屏预览再返回。
      await tester.ensureVisible(find.text('放大查看'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('放大查看'));
      await _waitUntil(tester, () => find.text('手写预览').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('返回'));
      await _waitUntil(tester, () => find.text('手写预览').evaluate().isEmpty);
      await tester.pumpAndSettle();

      // 保存当前页 PNG 并打开。
      await tester.ensureVisible(find.text('保存 PNG'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存 PNG'));
      await _waitUntil(
        tester,
        () => publisher.published.isNotEmpty && find.text('打开').evaluate().isNotEmpty && find.text('导出中').evaluate().isEmpty,
      );
      await tester.pumpAndSettle();

      expect(publisher.published.single.mimeType, 'image/png');
      await tester.ensureVisible(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开'));
      await _waitUntil(tester, () => publisher.opened.isNotEmpty);

      // 打开排版参数与预设弹层，保存一个命名预设。
      await tester.ensureVisible(find.text('详细参数'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('详细参数'));
      await _waitUntil(tester, () => find.text('排版参数与预设').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('保存当前'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存当前'));
      await _waitUntil(tester, () => find.text('保存为预设').evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.enterText(find.widgetWithText(TextField, '预设名称'), '测试作业纸');
      await tester.tap(find.text('保存'));
      await _waitUntil(tester, () => find.text('测试作业纸').evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('360dp 窄屏与 1.3 倍大字号无溢出', (tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      final service = PanacheService(
        vault: MemoryPanacheVault(),
        store: MemoryPanacheStore(),
        client: PanacheClient(client: MockClient((_) async => _jsonResponse({'status': 'ok'}))),
        publisher: _FakePublisher(),
        defaultEndpoint: _testEndpoint,
        cacheDirectory: () async => cacheDir,
      );
      addTearDown(service.close);

      final runtime = ToolboxRuntime.testing(
        catalog: toolboxCatalog,
        store: fixture.store,
        downloads: fixture.manager,
        services: {PanacheService.serviceId: service},
      );

      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: PanachePage(runtime: runtime)));
      await _waitUntil(tester, () => find.text('正文与公式').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('多页预览翻页、全屏导出 PDF/ZIP、套用与删除预设、纸张切换与清空', (tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);

      final publisher = _FakePublisher();
      final mock = MockClient((request) async {
        if (request.url.path == '/api/fonts_info') {
          return _jsonResponse(['霞鹜文楷.ttf', '云烟体.ttf']);
        }
        if (request.url.path == '/api/generate_handwriting') {
          return _jsonResponse({'status': 'accepted', 'task_id': request.headers['X-Panache-Task-Id']});
        }
        if (request.url.path.endsWith('/result')) {
          return _jsonResponse({
            'images': [base64Encode(_tinyPng), base64Encode(_tinyPng)],
          });
        }
        return _jsonResponse({
          'task_status': 'completed',
          'task_stage': 'completed',
          'task_progress': 100,
          'task_message': '渲染完成',
          'pages_completed': 2,
        });
      });

      final presetStore = MemoryPanacheStore();
      await presetStore.save(
        const PanacheWorkspaceState(
          draft: '第一页内容\n第二页内容',
          settings: PanacheSettings(),
          presets: [
            PanacheNamedPreset(
              id: 'p1',
              name: '已有预设',
              settings: PanacheSettings(paper: PanachePaperPreset.grid, fontSize: 68),
            ),
          ],
        ),
      );
      final service = PanacheService(
        vault: MemoryPanacheVault(),
        store: presetStore,
        client: PanacheClient(client: mock, pollInterval: const Duration(milliseconds: 1)),
        publisher: publisher,
        defaultEndpoint: _testEndpoint,
        cacheDirectory: () async => cacheDir,
      );
      addTearDown(service.close);

      final runtime = ToolboxRuntime.testing(
        catalog: toolboxCatalog,
        store: fixture.store,
        downloads: fixture.manager,
        services: {PanacheService.serviceId: service},
      );

      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: PanachePage(runtime: runtime)));
      await _waitUntil(tester, () => find.text('已有预设').evaluate().isEmpty && find.text('清空').evaluate().isNotEmpty);

      // 切换纸张与预览模式，并渲染多页结果。
      await tester.tap(find.text('方格纸'));
      await tester.pump();
      await tester.tap(find.text('纸张照片'));
      await tester.pump();
      expect(find.text('相册选纸'), findsOneWidget);
      await tester.tap(find.text('横线纸'));
      await tester.pump();
      await tester.tap(find.text('预览全部页'));
      await tester.pump();

      await tester.ensureVisible(find.text('生成预览'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('生成预览'));
      await _waitUntil(tester, () => find.text('预览（第 1 / 2 页）').evaluate().isNotEmpty);
      await tester.pumpAndSettle();

      // 内联翻页。
      await tester.ensureVisible(find.text('下一页'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下一页'));
      await tester.pumpAndSettle();
      expect(find.text('预览（第 2 / 2 页）'), findsOneWidget);
      await tester.tap(find.text('上一页'));
      await tester.pumpAndSettle();
      expect(find.text('预览（第 1 / 2 页）'), findsOneWidget);

      // 全屏预览翻页与导出。
      await tester.ensureVisible(find.text('放大查看'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('放大查看'));
      await _waitUntil(tester, () => find.text('第 1 / 2 页').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.tap(find.text('下一页'));
      await tester.pumpAndSettle();
      expect(find.text('第 2 / 2 页'), findsOneWidget);
      await tester.tap(find.text('上一页'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存 PNG'));
      // 导出后还要等临时文件清理完成，顶栏才会退出忙碌态。
      await _waitUntil(tester, () => publisher.published.isNotEmpty && find.byType(CampusProgressRing).evaluate().isEmpty);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('返回'));
      await _waitUntil(tester, () => find.text('第 1 / 2 页').evaluate().isEmpty);
      await tester.pumpAndSettle();

      // 打开排版参数：恢复默认、套用预设、删除预设。
      await tester.ensureVisible(find.text('详细参数'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('详细参数'));
      await _waitUntil(tester, () => find.text('已有预设').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('恢复默认排版'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复默认排版'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.ensureVisible(find.text('已有预设'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('已有预设'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.ensureVisible(find.byTooltip('删除预设'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('删除预设'));
      await _waitUntil(tester, () => find.text('删除预设？').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await _waitUntil(tester, () => find.text('已有预设').evaluate().isEmpty);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      // 清空正文会清除预览。
      await tester.scrollUntilVisible(find.text('清空'), -200, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.text('清空'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清空'));
      await tester.pumpAndSettle();
      expect(find.text('预览（第 1 / 2 页）'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });
  });
}
