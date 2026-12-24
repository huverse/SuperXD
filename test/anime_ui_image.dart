import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart';
import 'package:superxd/gateway/anime/anime_trace_moe_client.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'anime_ui_search.dart' show awaitAnimeSearchResult, searchBangumiPage;
import 'anime_ui_support.dart';
import 'text_fit_support.dart';

const _url = 'https://images.example.org/query.jpg';

class _Images extends FakeAnimeWorkspace implements AnimeImagePort, AnimeBrowsePort {
  final urls = <String>[];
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
    AnimeBangumiSearchQuery? structured,
    Future<void>? cancel,
  }) async {
    searches.add(query);
    return AnimeSubjectsPage(items: const <AnimeSubject>[], nextOffset: 0, hasMore: false);
  }

  @override
  Future<List<AnimeImageMatch>> searchByImageBytes(Uint8List bytes, {Future<void>? cancel}) async {
    cancellation = cancel;
    actions.add('识别');
    uploaded.add(bytes);
    return matches;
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
    AnimeBangumiSearchQuery? structured,
    Future<void>? cancel,
  }) =>
      searchBangumiPage(bangumi, structured ?? AnimeBangumiSearchQuery.parse(query), offset);
}

Future<_Images> _open(WidgetTester tester, {ToolboxImagePick? pickImage}) async {
  final workspace = _Images();
  final service = AnimeService(workspace: workspace, pickImage: pickImage);
  addTearDown(service.dispose);
  await animePump(tester, AnimeImageSearchPage(service: service, onOpen: (_, _) {}));
  return workspace;
}

Future<void> _submit(WidgetTester tester, [String url = _url]) async {
  await tester.enterText(find.byType(TextField), url);
  await tester.tap(find.text('识别链接'));
  await tester.pump();
}

void main() => imageTests();

void imageTests() {
  testWidgets('窄屏键盘未收起时图搜主动露出第一条匹配，并向读屏报告结果', (tester) async {
    final images = await _open(tester, pickImage: ({required source, required maxSide, required quality}) async => null);
    images.matches = [
      // 保留 16:9 预览占位模拟首卡高于键盘上方空间，测试不发图像请求。
      AnimeImageMatch(title: '晚风合成', similarity: .95, episodes: [1], from: 100, image: Uri()),
      const AnimeImageMatch(title: '合成灯塔', similarity: .84),
    ];
    await tester.enterText(find.byType(TextField), _url);
    tester.view.viewInsets = const FakeViewPadding(bottom: 440);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(images.urls, [_url]);
    expect(find.text('晚风合成').hitTestable(), findsOneWidget);
    expect(find.text('相似度 95.0%').hitTestable(), findsOneWidget);
    expect(tester.getSemantics(find.bySemanticsLabel('匹配结果，共 2 条')), isSemantics(isLiveRegion: true));
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏键盘展开时图搜错误及空结果在视口内可读', (tester) async {
    await _open(tester, pickImage: ({required source, required maxSide, required quality}) async => null);
    tester.view.viewInsets = const FakeViewPadding(bottom: 440);
    addTearDown(tester.view.resetViewInsets);
    for (final (url, message) in [('http://localhost/image', '请输入公网 HTTPS 图片链接'), (_url, '暂无匹配，换张画面试试')]) {
      await tester.enterText(find.byType(TextField), url);
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.search);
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
                  'anilist': {'id': 101, 'title': {'chinese': '合成夜航 id:1', 'native': '合成原名'}},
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
    final service = AnimeService(workspace: _ImageClients(trace, bangumi));
    addTearDown(service.dispose);
    AnimeSubject? opened;
    await animePump(tester, AnimeImageSearchPage(service: service, onOpen: (_, subject) => opened = subject));
    const url = '$_url?frame=15&size=small';
    await _submit(tester, url);
    await awaitAnimeSearchResult(tester, '合成夜航 id:1');
    final traceRequest = requests.single;
    expect(traceRequest.method, 'POST');
    expect(traceRequest.url.origin, 'https://api.trace.moe');
    expect(traceRequest.url.path, '/search');
    expect(traceRequest.url.queryParameters, {'anilistInfo': '2', 'url': url});
    expect(traceRequest.bodyBytes, isEmpty);
    expect(findDotted('第 3 集 · 01:42–01:49'), findsOneWidget);
    expect(find.text('低置信度'), findsOneWidget);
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
    expect(tester.getTopLeft(find.text('合成风铃')).dy, lessThan(tester.getTopLeft(find.text('远山夜雨')).dy));
    expect(find.text('相似度 86.9%'), findsOneWidget);
    expect(find.text('低置信度'), findsOneWidget);
    expect(findDotted('第 1、2 集 · 01:30–01:34'), findsOneWidget);
    expect(findDotted('第 8 集 · 1:01:29'), findsOneWidget);
    await tester.ensureVisible(find.text('低置信度'));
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
      await _submit(tester, url);
      await tester.pumpAndSettle();
      expect(find.text('请输入公网 HTTPS 图片链接'), findsOneWidget);
    }
    expect(images.urls, isEmpty);
    await _submit(tester);
    await tester.pumpAndSettle();
    expect(images.urls, [_url]);
    expect(find.text('暂无匹配，换张画面试试'), findsOneWidget);
  });

  testWidgets('图搜识别时锁住重复提交，页面退出后迟到结果不再更新', (tester) async {
    final images = await _open(tester);
    final pending = images.pending = Completer<List<AnimeImageMatch>>();
    await _submit(tester);
    expect(find.byType(CampusProgressRing), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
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
    await tester.tap(find.text('取消识别'));
    await tester.pump();
    await cancelled;
    images.pending = null;
    images.matches = const [AnimeImageMatch(title: '合成新图', similarity: .95)];
    await _submit(tester);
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
    unawaited(navigator.push(CampusPageRoute<void>(
      builder: (_) => AnimeImageSearchPage(service: service, onOpen: (_, _) {}),
    )));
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
    final images = await _open(tester, pickImage: ({required source, required maxSide, required quality}) async {
      expect(source, ImageSource.gallery);
      expect(maxSide, 1280);
      selected = true;
      return null;
    });
    expect(find.textContaining('移除定位'), findsOneWidget);
    expect(find.textContaining('JPEG'), findsOneWidget);
    expect(find.textContaining('私密链接'), findsOneWidget);
    await tester.tap(find.text('从相册选图'));
    await tester.pumpAndSettle();
    expect(selected, isTrue);
    expect(images.uploaded, isEmpty);
    expect(find.byType(CampusProgressRing), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('图搜先归还相册临时副本，再把图片交给图搜端口', (tester) async {
    late final _Images images;
    images = await _open(tester, pickImage: ({required source, required maxSide, required quality}) async {
      return (path: 'assets/app_icon.webp', discard: () async { images.actions.add('归还'); });
    });
    await tester.tap(find.text('从相册选图'));
    await awaitAnimeSearchResult(tester, '暂无匹配，换张画面试试');
    expect(images.actions, ['归还', '识别']);
    expect(images.uploaded.single, isNotEmpty);
    expect(find.text('暂无匹配，换张画面试试'), findsOneWidget);
  });
}
