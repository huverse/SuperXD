import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart';
import 'package:superxd/gateway/anime/anime_trace_moe_client.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'anime_ui_search.dart' show awaitAnimeSearchResult, searchBangumiPage;
import 'anime_ui_support.dart';
import 'form_layout_support.dart';
import 'text_fit_support.dart';

const _url = 'https://images.example.org/query.jpg';

class _ClipEngine extends Fake with CinemaEngineExtras implements CinemaEngine {
  final actions = <String>[];
  late String path;
  @override
  Future<void> setVolume(double volume) async => actions.add('音量$volume');
  @override
  Future<void> openLocal(String file, {Duration start = Duration.zero}) async {
    path = file;
    actions.add('打开');
  }

  @override
  Widget view({required BoxFit fit, double? ratio}) => const Text('合成片段画面');
  @override
  Future<void> dispose() async => actions.add('释放');
  @override
  CinemaEngineCapabilities get capabilities => const CinemaEngineCapabilities(local: true);
}

class _Images extends FakeAnimeWorkspace implements AnimeImagePort, AnimeBrowsePort, AnimeDetailPort {
  @override
  bool get autoBrowseAllowed => true;

  @override
  bool browseAllowed = true;

  final urls = <String>[];
  final fetched = <http.Request>[];
  List<AnimeSubject> subjects = const [];
  final uploaded = <Uint8List>[];
  final searches = <String>[];
  final actions = <String>[];
  List<AnimeImageMatch> matches = const [];
  Completer<List<AnimeImageMatch>>? pending;
  Future<void>? cancellation;

  @override
  Future<List<AnimeSearchHistoryItem>> listSearchHistory() async => const [];

  @override
  Future<void> saveSearchHistory(AnimeSearchHistoryItem item) async {}

  @override
  Future<AnimeSubjectsPage> searchSubjects(
    String query, {
    int offset = 0,
    bool refresh = false,
    AnimeBangumiSearchQuery? structured,
    Future<void>? cancel,
  }) async {
    searches.add(query);
    return AnimeSubjectsPage(items: subjects, nextOffset: 0, hasMore: false);
  }

  @override
  Future<List<AnimeImageMatch>> searchByImageBytes(Uint8List bytes, {Future<void>? cancel}) async {
    cancellation = cancel;
    actions.add('识别');
    uploaded.add(bytes);
    return pending?.future ?? matches;
  }

  @override
  Future<List<AnimeImageMatch>> searchByImageUrl(String url, {Future<void>? cancel}) async {
    cancellation = cancel;
    urls.add(url);
    return pending?.future ?? matches;
  }
}

/// 只在测试层拼接两端客户端与 UI 端口。抓取、响应解析、检索表达式都用实际实现。
class _ImageClients extends _Images {
  _ImageClients(this.trace, this.bangumi);
  final AnimeTraceMoeClient trace;
  final AnimeBangumiClient bangumi;

  @override
  Future<List<AnimeImageMatch>> searchByImageUrl(String url, {Future<void>? cancel}) async => [
    for (final result in await trace.searchByImageUrl(url, cancel: cancel))
      AnimeImageMatch(
        title: result.title,
        similarity: result.similarity,
        episodes: result.episodes,
        from: result.from,
        to: result.to,
        image: result.image,
      ),
  ];

  @override
  Future<AnimeSubjectsPage> searchSubjects(
    String query, {
    int offset = 0,
    bool refresh = false,
    AnimeBangumiSearchQuery? structured,
    Future<void>? cancel,
  }) => searchBangumiPage(bangumi, structured ?? AnimeBangumiSearchQuery.parse(query), offset);
}

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAoAAAAICAIAAABPmPnhAAAADElEQVR4nGNgGJkAAAD4AAHEmkfOAAAAAElFTkSuQmCC',
);

CampusHttp _client(_Images workspace, [Future<http.Response> Function(http.Request)? load]) {
  final client = CampusHttp(
    'AnimeImage',
    client: MockClient((request) async {
      workspace.fetched.add(request);
      return load == null ? http.Response.bytes(_png, 200) : await load(request);
    }),
  );
  addTearDown(client.close);
  return client;
}

Future<_Images> _open(
  WidgetTester tester, {
  ToolboxImagePick? pickImage,
  Future<http.Response> Function(http.Request)? load,
  void Function(BuildContext, AnimeSubject)? onOpen,
  double width = 360,
}) async {
  final workspace = _Images();
  final service = AnimeService(workspace: workspace, pickImage: pickImage);
  addTearDown(service.dispose);
  await animePump(
    tester,
    AnimeImageSearchPage(service: service, previewClient: _client(workspace, load), onOpen: onOpen ?? (_, _) {}),
    width: width,
  );
  return workspace;
}

Future<void> _preview(WidgetTester tester, [String url = _url]) async {
  if (find.byType(TextField).evaluate().isEmpty) {
    await tester.tap(find.text('用图片链接'));
    await tester.pumpAndSettle();
  }
  await tester.enterText(find.byType(TextField), url);
  await tester.ensureVisible(find.text('预览图片'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('预览图片'));
  await tester.pump();
}

Future<void> _send(WidgetTester tester) async {
  await tester.ensureVisible(find.text('开始识别'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('开始识别'));
  await tester.pump();
}

Future<void> _submit(WidgetTester tester, [String url = _url]) async {
  await _preview(tester, url);
  await awaitAnimeSearchResult(tester, '开始识别');
  await _send(tester);
}

void main() => imageTests();

void imageTests() {
  testWidgets('窄屏键盘未收起时图搜主动露出第一条匹配，并向读屏报告结果', (tester) async {
    final images = await _open(
      tester,
      pickImage: ({required source, required maxSide, required quality}) async => null,
    );
    images.matches = [
      // 空 Uri 保留截图占位，测试不发图像请求。
      AnimeImageMatch(title: '晚风合成', similarity: .95, episodes: [1], from: 100, image: Uri()),
      const AnimeImageMatch(title: '合成灯塔', similarity: .84),
    ];
    await tester.tap(find.text('用图片链接'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), _url);
    tester.view.viewInsets = const FakeViewPadding(bottom: 440);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await awaitAnimeSearchResult(tester, '开始识别');
    expect(images.urls, isEmpty);
    await _send(tester);
    await tester.pumpAndSettle();
    expect(images.urls, [_url]);
    expect(find.text('晚风合成').hitTestable(), findsOneWidget);
    expect(find.text('相似度 95.0%').hitTestable(), findsOneWidget);
    expect(tester.getSize(find.byType(AnimePosterImage)), const Size(128, 72));
    expect(tester.getSemantics(find.bySemanticsLabel('匹配结果，共 2 条')), isSemantics(isLiveRegion: true));
    expect(tester.takeException(), isNull);
  });

  testWidgets('320dp 1.3 倍 Maple 匹配截图旁五字片名不留孤字', (tester) async {
    await loadCampusFonts(tester);
    final images = await _open(tester, width: 320);
    images.matches = [AnimeImageMatch(title: '星河渡口灯', similarity: .95, image: Uri())];
    await _submit(tester);
    await tester.pumpAndSettle();
    final title = find.text('星河渡口灯').hitTestable();
    expect(title, findsOneWidget);
    expect(tester.getRect(title).left, greaterThan(tester.getRect(find.byType(AnimePosterImage)).right));
    expect(MediaQuery.textScalerOf(tester.element(title)).scale(16), closeTo(20.8, .01));
    expect(scanTexts(tester).where((issue) => issue.kind == 'orphan'), isEmpty);
  });

  testWidgets('320dp 匹配截图在左，详情与片段另行排列，未点按不取片段', (tester) async {
    final images = await _open(tester, width: 320);
    final video = Uri.parse('https://cdn.example.org/preview.mp4');
    images.matches = [
      AnimeImageMatch(
        title: '远山灯塔',
        similarity: .95,
        episodes: [3],
        from: 81,
        to: 83,
        image: Uri(),
        videoUrl: video,
      ),
    ];
    await _submit(tester);
    await tester.pumpAndSettle();
    final image = find.byType(AnimePosterImage);
    final preview = tester.getRect(image);
    expect(preview.size, const Size(128, 72));
    expect(tester.widget<AnimePosterImage>(image).placeholderIcon, CampusIcons.image);
    for (final note in [find.text('远山灯塔'), findDotted('第 3 集 · 01:21–01:23'), find.text('相似度 95.0%')]) {
      expect(tester.getRect(note).left, greaterThan(preview.right));
    }
    Rect button(String label) {
      final text = find.text(label);
      final control = find.ancestor(of: text, matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));
      expect(find.ancestor(of: control, matching: find.byType(Wrap)), findsWidgets);
      final rect = tester.getRect(control);
      expect(rect.top, greaterThanOrEqualTo(preview.bottom));
      expect(rect.height, greaterThanOrEqualTo(48));
      expect(rect.right, lessThanOrEqualTo(320));
      return rect;
    }

    expect(button('详情').overlaps(button('预览片段')), isFalse);
    expect(images.fetched.single.url, Uri.parse(_url));
    expect(images.searches, isEmpty);
    expect(scanTexts(tester).where((issue) => issue.kind.contains('clip')), isEmpty);
  });

  testWidgets('窄屏键盘展开时图搜错误及空结果在视口内可读', (tester) async {
    await _open(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 440);
    addTearDown(tester.view.resetViewInsets);
    for (final (url, message) in [('http://localhost/image', '输入公网 HTTPS 图片链接'), (_url, '没认出来')]) {
      await tester.enterText(find.byType(TextField), url);
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      if (url == _url) {
        await awaitAnimeSearchResult(tester, '开始识别');
        await _send(tester);
      }
      await tester.pumpAndSettle();
      expect(find.text(message).hitTestable(), findsOneWidget);
      expect(tester.getSemantics(find.bySemanticsLabel(message)), isSemantics(isLiveRegion: true));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('trace.moe 真实客户端解析命中，点击后由 Bangumi 按片名检索并传递正确条目号', (tester) async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      final response = request.url.host == 'api.trace.moe'
          ? {
              'result': [
                {
                  'anilist': {
                    'id': 101,
                    'title': {'chinese': '合成夜航 id:1', 'native': '合成原名'},
                  },
                  'episode': 3,
                  'from': 102.1,
                  'to': 109.2,
                  'similarity': .862,
                },
              ],
            }
          : {
              'data': [
                {'id': 202, 'name_cn': '合成夜航 第二季'},
              ],
            };
      return http.Response.bytes(utf8.encode(jsonEncode(response)), 200);
    });
    final trace = AnimeTraceMoeClient(client: client);
    final bangumi = AnimeBangumiClient(client: client);
    addTearDown(trace.close);
    addTearDown(bangumi.close);
    final workspace = _ImageClients(trace, bangumi);
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    AnimeSubject? opened;
    await animePump(
      tester,
      AnimeImageSearchPage(
        service: service,
        onOpen: (_, subject) => opened = subject,
        previewClient: _client(workspace),
      ),
    );
    const url = '$_url?frame=15&size=small';
    await _preview(tester, url);
    await awaitAnimeSearchResult(tester, '开始识别');
    expect(find.textContaining('完整图片链接和参数发给 trace.moe'), findsOneWidget);
    expect(find.textContaining('JPEG 缩略图'), findsNothing);
    expect(requests, isEmpty);
    expect(workspace.fetched.single.url.toString(), url);
    expect(workspace.fetched.single.method, 'GET');
    await _send(tester);
    await awaitAnimeSearchResult(tester, '可能不准的 1 个结果');
    expect(find.text('合成夜航 id:1'), findsNothing);
    await tester.tap(find.text('可能不准的 1 个结果'));
    await tester.pumpAndSettle();
    final traceRequest = requests.single;
    expect(traceRequest.method, 'POST');
    expect(traceRequest.url.origin, 'https://api.trace.moe');
    expect(traceRequest.url.path, '/search');
    expect(traceRequest.url.queryParameters, {'anilistInfo': '2', 'url': url});
    expect(traceRequest.bodyBytes, isEmpty);
    expect(findDotted('第 3 集 · 01:42–01:49'), findsOneWidget);
    await tester.tap(find.text('合成夜航 id:1'));
    await awaitAnimeSearchResult(tester, '合成夜航 第二季');
    expect(requests, hasLength(2));
    final searchRequest = requests.last;
    expect(searchRequest.method, 'POST');
    expect(searchRequest.url.origin, 'https://api.bgm.tv');
    expect(searchRequest.url.path, '/v0/search/subjects');
    expect(jsonDecode(searchRequest.body), containsPair('keyword', '合成夜航 id:1'));
    await tester.tap(find.byKey(const ValueKey('bgm:202')));
    expect(opened?.bangumiId, 202);
    expect(tester.takeException(), isNull);
  });

  testWidgets('图搜按相似度排序，87% 边界只提示低于阈值的结果，窄屏展示集号与时间', (tester) async {
    final images = await _open(tester);
    images.matches = const [
      AnimeImageMatch(title: '远山夜雨', similarity: .86999, episodes: [1, 2], from: 90, to: 94),
      AnimeImageMatch(title: '合成风铃', similarity: .87, episodes: [8], from: 3689),
    ];
    await _submit(tester, ' $_url ');
    await tester.pumpAndSettle();
    expect(images.urls, [_url]);
    expect(find.text('合成风铃'), findsOneWidget);
    expect(find.text('相似度 87.0%'), findsOneWidget);
    expect(find.text('远山夜雨'), findsNothing);
    await tester.tap(find.text('可能不准的 1 个结果'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('合成风铃')).dy, lessThan(tester.getTopLeft(find.text('远山夜雨')).dy));
    expect(find.text('相似度 86.9%'), findsOneWidget);
    expect(findDotted('第 1、2 集 · 01:30–01:34'), findsOneWidget);
    expect(findDotted('第 8 集 · 1:01:29'), findsOneWidget);
    await tester.ensureVisible(find.text('相似度 86.9%'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(scanTexts(tester).where((issue) => issue.kind.contains('clip')), isEmpty);
  });

  testWidgets('点击图搜匹配项按片名回填番剧搜索', (tester) async {
    final images = await _open(tester);
    images.matches = const [AnimeImageMatch(title: '合成落星', similarity: .97)];
    await _submit(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text('合成落星'));
    await tester.pumpAndSettle();
    expect(tester.widget<AnimeSearchPage>(find.byType(AnimeSearchPage)).initialQuery, '合成落星');
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, '合成落星');
    expect(images.searches, ['合成落星']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('图搜拦截本机和非 HTTPS 链接，重新输入公网地址后可识别', (tester) async {
    final images = await _open(tester);
    for (final url in ['https://127.0.0.1/a.jpg', 'http://images.example.org/a.jpg', 'https://private.local/a.jpg']) {
      await _preview(tester, url);
      await tester.pumpAndSettle();
      expect(find.text('输入公网 HTTPS 图片链接'), findsOneWidget);
    }
    expect(images.urls, isEmpty);
    expect(images.fetched, isEmpty);
    await _submit(tester);
    await tester.pumpAndSettle();
    expect(images.urls, [_url]);
    expect(find.text('没认出来'), findsOneWidget);
  });

  testWidgets('图搜区分图片解析到内网、识别网络故障与浏览权限拦截', (tester) async {
    var private = true;
    final images = await _open(
      tester,
      load: (request) async {
        if (private) throw CampusHttpPrivateAddress(request.url.host);
        return http.Response.bytes(_png, 200);
      },
    );
    await _preview(tester);
    await awaitAnimeSearchResult(tester, '图片地址未连接到公网');
    expect(images.urls, isEmpty);
    private = false;
    final failed = images.pending = Completer<List<AnimeImageMatch>>();
    await _submit(tester);
    failed.completeError(const AnimeCatalogFailure(AnimeGatewayError.network));
    await tester.pumpAndSettle();
    expect(find.text('网络异常，检查连接后重试'), findsOneWidget);
    expect(find.text('仅这次识别'), findsNothing);
    final denied = images.pending = Completer<List<AnimeImageMatch>>();
    await _send(tester);
    denied.completeError(const AnimeCatalogFailure(AnimeGatewayError.denied));
    await tester.pumpAndSettle();
    expect(find.text('联网设置已关闭动漫浏览'), findsOneWidget);
    expect(find.text('仅这次识别'), findsOneWidget);
  });

  testWidgets('图搜识别时锁住重复提交，页面退出后迟到结果不再更新', (tester) async {
    final images = await _open(tester);
    final pending = images.pending = Completer<List<AnimeImageMatch>>();
    await _submit(tester);
    expect(find.byType(CampusProgressRing), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    await tester.tap(find.text('识别中'));
    await tester.pump();
    expect(images.urls, [_url]);
    await tester.pumpWidget(const SizedBox.shrink());
    await images.cancellation!;
    pending.complete([]);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('图搜单次取消后可发新请求，旧请求迟到不抹除新结果', (tester) async {
    final images = await _open(tester);
    final old = images.pending = Completer<List<AnimeImageMatch>>();
    await _submit(tester);
    final cancelled = images.cancellation!;
    await tester.tap(find.text('取消'));
    await tester.pump();
    await cancelled;
    images.pending = null;
    images.matches = const [AnimeImageMatch(title: '合成新图', similarity: .95)];
    expect(find.bySemanticsLabel('截图预览'), findsOneWidget);
    await _send(tester);
    expect(images.fetched, hasLength(1));
    await tester.pumpAndSettle();
    old.completeError(StateError('已撤销'));
    await tester.pumpAndSettle();
    expect(images.urls, [_url, _url]);
    expect(find.text('合成新图'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('返回开始即撤回图搜，不等页面退出动画结束', (tester) async {
    final images = _Images();
    final service = AnimeService(workspace: images);
    addTearDown(service.dispose);
    await animePump(tester, const Scaffold());
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final preview = _client(images);
    unawaited(
      navigator.push(
        CampusPageRoute<void>(
          builder: (_) => AnimeImageSearchPage(service: service, onOpen: (_, _) {}, previewClient: preview),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final slow = images.pending = Completer<List<AnimeImageMatch>>();
    await _submit(tester);
    var cancelled = false;
    unawaited(images.cancellation!.then((_) => cancelled = true));
    navigator.pop();
    await tester.pump();
    expect(cancelled, isTrue);
    expect(find.byType(AnimeImageSearchPage, skipOffstage: false), findsOneWidget);
    slow.complete([]);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('图搜从系统相册取图，选择前披露压缩脱敏，取消不上传', (tester) async {
    var selected = false;
    final images = await _open(
      tester,
      pickImage: ({required source, required maxSide, required quality}) async {
        expect(source, ImageSource.gallery);
        expect(maxSide, 1280);
        selected = true;
        return null;
      },
    );
    expect(find.textContaining('移除定位'), findsOneWidget);
    expect(find.textContaining('JPEG'), findsOneWidget);
    await tester.tap(find.text('从相册选'));
    await tester.pumpAndSettle();
    expect(selected, isTrue);
    expect(images.uploaded, isEmpty);
    expect(find.byType(CampusProgressRing), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('T11 相册预览先归还临时副本，确认前没有上传或预览网络请求', (tester) async {
    late final _Images images;
    images = await _open(
      tester,
      pickImage: ({required source, required maxSide, required quality}) async {
        return (
          path: 'assets/app_icon.webp',
          discard: () async {
            images.actions.add('归还');
          },
        );
      },
    );
    await tester.tap(find.text('从相册选'));
    await awaitAnimeSearchResult(tester, '开始识别');
    await tester.pump(const Duration(seconds: 3));
    expect(images.actions, ['归还']);
    expect(images.fetched, isEmpty);
    expect(images.urls, isEmpty);
    expect(images.uploaded, isEmpty);
    expect(find.textContaining('trace.moe'), findsOneWidget);
    expect(find.textContaining('JPEG 缩略图发给 trace.moe'), findsOneWidget);
    expect(find.textContaining('完整图片链接'), findsNothing);
    expect(find.textContaining('KB'), findsOneWidget);
    await _send(tester);
    await tester.pumpAndSettle();
    expect(images.actions, ['归还', '识别']);
    expect(images.uploaded.single, isNotEmpty);
    expect(find.text('没认出来'), findsOneWidget);
  });

  testWidgets('T11 链接预览拒绝跳转到内网，识别端没有收到链接', (tester) async {
    final images = await _open(
      tester,
      load: (_) async => http.Response('', 302, headers: {'location': 'https://10.0.0.1/a.png'}, isRedirect: true),
    );
    await _preview(tester);
    await awaitAnimeSearchResult(tester, '输入公网 HTTPS 图片链接');
    expect(images.fetched.single.url, Uri.parse(_url));
    expect(images.urls, isEmpty);
    expect(images.uploaded, isEmpty);
    expect(find.text('开始识别'), findsNothing);
  });

  testWidgets('T11 拍照后直接换图，从未提交识别并释放截图', (tester) async {
    var discarded = 0;
    final images = await _open(
      tester,
      width: 320,
      pickImage: ({required source, required maxSide, required quality}) async {
        expect(source, ImageSource.camera);
        return (
          path: 'assets/app_icon.webp',
          discard: () async {
            discarded++;
          },
        );
      },
    );
    await tester.tap(find.text('拍照'));
    await awaitAnimeSearchResult(tester, '开始识别');
    expect(discarded, 1);
    expect(find.bySemanticsLabel('截图预览'), findsOneWidget);
    expect(scanTexts(tester).where((issue) => issue.kind.contains('clip')), isEmpty);
    await tester.tap(find.text('换一张'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('截图预览'), findsNothing);
    expect(images.uploaded, isEmpty);
    expect(images.urls, isEmpty);
    expect(images.fetched, isEmpty);
  });

  testWidgets('识别限流保留截图且倒计时结束不会自动重试', (tester) async {
    final images = await _open(tester);
    final pending = images.pending = Completer<List<AnimeImageMatch>>();
    await _submit(tester);
    pending.completeError(const AnimeCatalogFailure(AnimeGatewayError.rateLimited, retryAfter: Duration(seconds: 3)));
    await tester.pumpAndSettle();
    expect(find.text('3 秒后重试'), findsOneWidget);
    expect(find.bySemanticsLabel('截图预览'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(images.urls, [_url]);
    expect(find.text('开始识别'), findsOneWidget);
  });

  testWidgets('详情按字面片名唯一匹配 Bangumi，绝不套用 AniList 编号', (tester) async {
    AnimeSubject? opened;
    final images = await _open(tester, onOpen: (_, subject) => opened = subject);
    const title = '合成夜航 id:1';
    images.matches = const [AnimeImageMatch(title: title, similarity: .99, anilistId: 1)];
    images.subjects = [AnimeSubject(subjectId: 'bgm:202', bangumiId: 202, title: title, updatedAt: DateTime.utc(2026))];
    await _submit(tester);
    await tester.pumpAndSettle();
    expect(find.text('预览片段'), findsNothing);
    await tester.tap(find.text('详情'));
    await tester.pumpAndSettle();
    expect(images.searches.single, title);
    expect(opened?.bangumiId, 202);
  });

  testWidgets('图搜同名多条时留给用户选择，不自动打开同编号条目', (tester) async {
    AnimeSubject? opened;
    final images = await _open(tester, onOpen: (_, subject) => opened = subject);
    const title = '银河渡口';
    images.matches = const [AnimeImageMatch(title: title, anilistId: 11, similarity: .99)];
    images.subjects = [
      for (final id in [11, 12])
        AnimeSubject(
          subjectId: 'bgm:$id',
          bangumiId: id,
          title: title,
          airDate: DateTime.utc(2000 + id),
          updatedAt: DateTime.utc(2026),
        ),
    ];
    await _submit(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text('详情'));
    await tester.pumpAndSettle();
    expect(opened, isNull);
    expect(find.text('选择对应番剧'), findsOneWidget);
    await tester.tap(find.text('2012'));
    await tester.pumpAndSettle();
    expect(opened?.bangumiId, 12);
    expect(images.searches, [title]);
  });

  testWidgets('片段只在点按后加载，静音后播放，关闭后释放引擎与临时副本', (tester) async {
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (_) async => Directory.systemTemp.path);
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    final engine = _ClipEngine();
    debugCinemaEngineFactory = (_) => engine;
    addTearDown(() => debugCinemaEngineFactory = null);
    final clip = Uri.parse('https://cdn.example.org/video.mp4');
    final images = await _open(
      tester,
      width: 320,
      load: (request) async =>
          http.Response.bytes(request.url == clip ? [0, 0, 0, 12, ...ascii.encode('ftypisom')] : _png, 200),
    );
    images.matches = [AnimeImageMatch(title: '演示番剧', similarity: 1, videoUrl: clip)];
    await _submit(tester);
    await tester.pumpAndSettle();
    expect(images.fetched.single.url, Uri.parse(_url));
    expect(engine.actions, isEmpty);
    await tester.tap(find.text('预览片段'));
    await awaitAnimeSearchResult(tester, '合成片段画面');
    expect(images.fetched.last.url, clip);
    expect(engine.actions, ['音量0.0', '打开']);
    expect(File(engine.path).existsSync(), isTrue);
    await tester.tap(find.byTooltip('关闭预览'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 100 && File(engine.path).existsSync(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
      await tester.pump();
    }
    expect(File(engine.path).existsSync(), isFalse);
    expect(engine.actions.last, '释放');
    expect(find.text('合成片段画面'), findsNothing);
  });

  testWidgets('取图途中撤回浏览权限，响应不进入预览也不会跟随跳转', (tester) async {
    late final _Images images;
    images = await _open(
      tester,
      load: (_) async {
        images.browseAllowed = false;
        return http.Response('', 302, headers: {'location': '/second.png'}, isRedirect: true);
      },
    );
    await _preview(tester);
    await awaitAnimeSearchResult(tester, '联网设置已关闭动漫浏览');
    expect(images.fetched.single.url, Uri.parse(_url));
    expect(find.text('开始识别'), findsNothing);
    expect(images.urls, isEmpty);
  });
}
