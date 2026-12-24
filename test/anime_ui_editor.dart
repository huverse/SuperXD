import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_rule_editor_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_rule_test_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

import 'anime_ui_support.dart';
import 'text_fit_support.dart';

const _site = 'https://anime.example.test';
const _rule = AnimeKazumiRule(
  name: '合成星河',
  version: '1',
  baseUrl: _site,
  searchUrl: '$_site/find?q=@keyword',
  searchList: '//article',
  searchName: '//a',
  searchResult: '//a',
  chapterRoads: '//section',
  chapterResult: '//a',
  searchApiConfig: AnimeSearchApiConfig(
    request: AnimeApiRequestConfig(url: '$_site/api/find', query: {'q': '@keyword'}),
  ),
  chapterApiConfig: AnimeChapterApiConfig(
    request: AnimeApiRequestConfig(url: '$_site/api/detail', query: {'id': '@source'}),
  ),
);

class _Online extends FakeAnimeWorkspace implements AnimeRuleTestPort {
  final searches = <String>[];
  final chapters = <String>[];
  final testedRules = <AnimeKazumiRule>[];
  Completer<AnimeRuleSearchResult>? pending;
  bool cancelled = false;
  String hitName = '合成春日';
  String episode = '/play/1';

  @override
  Future<AnimeRuleSearchResult> testSearch(AnimeKazumiRule rule, String keyword, Future<void> cancel) async {
    searches.add(keyword);
    testedRules.add(rule);
    if (pending case final gate?) {
      unawaited(cancel.then((_) => cancelled = true));
      return gate.future;
    }
    return parseSearchResponse(
      rule,
      '<article><a href="/item/42">$hitName</a></article>',
      buildSearchRequest(rule, keyword).url,
    );
  }

  @override
  Future<AnimeRuleChaptersResult> testChapters(AnimeKazumiRule rule, String sourceRef, Future<void> cancel) async {
    chapters.add(sourceRef);
    return parseChaptersResponse(
      rule,
      '<section><a href="$episode">第1集</a></section>',
      buildChaptersRequest(rule, sourceRef).url,
      sourceRef: sourceRef,
    );
  }
}

class _WithResolver extends _Online implements AnimeGatewayPort, AnimeMediaResolvePort {
  final requests = <AnimeMediaResolveRequest>[];
  final stops = <String>[];
  Completer<AnimeMediaResolveOutcome>? resolving;

  @override
  AnimeMediaResolvePort get mediaResolver => this;

  @override
  bool get isSupported => true;

  @override
  Future<void> cancel(String sessionId) async => stops.add(sessionId);

  @override
  Future<AnimeMediaResolveOutcome> resolve(AnimeMediaResolveRequest request) async {
    requests.add(request);
    if (resolving case final gate?) return gate.future;
    return AnimeMediaResolveOutcome(
      status: AnimeMediaResolveStatus.found,
      elapsedMs: 14,
      candidates: [
        AnimeMediaCandidate(
          url: Uri.parse('https://cdn.example.test:8443/media/video.mp4?token=secret'),
          format: AnimeMediaFormat.mp4,
          httpMethod: 'GET',
          discoveredBy: 'dom',
        ),
      ],
    );
  }
}

class _Editor {
  _Editor(this.tester);

  final WidgetTester tester;
  final saves = <AnimeKazumiRule>[];
  Completer<bool>? pending;
  bool? result;

  Future<void> open({
    AnimeKazumiRule? rule = _rule,
    AnimeWorkspacePort? workspace,
    bool diagnostics = false,
    double width = 360,
    double scale = 1.3,
  }) async {
    final service = AnimeService(workspace: workspace ?? FakeAnimeWorkspace());
    addTearDown(service.dispose);
    await animePump(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () async {
              result = await Navigator.push(
                context,
                CampusPageRoute<bool>(
                  builder: (context) => AnimeRuleEditorPage(
                    service: service,
                    initialRule: rule,
                    initialDiagnostics: diagnostics,
                    onSave: (_, draft) async {
                      saves.add(draft);
                      return await pending?.future ?? true;
                    },
                  ),
                ),
              );
            },
            child: const Text('编辑'),
          ),
        ),
      ),
      height: 740,
      width: width,
      scale: scale,
    );
    await tap('编辑');
  }

  Finder field(String path) => find.byKey(ValueKey('rule.$path'));

  Future<void> tap(String label) async {
    final target = find.text(label);
    await Scrollable.ensureVisible(tester.element(target), alignment: .5);
    await tester.pump();
    await tester.tap(target);
    await tester.pumpAndSettle();
    checkLayout();
  }

  Future<void> type(String path, String value) async {
    final target = field(path);
    await Scrollable.ensureVisible(tester.element(target), alignment: .5);
    await tester.pump();
    await tester.enterText(target, value);
    await tester.pumpAndSettle();
    checkLayout();
  }

  void checkLayout() {
    expect(tester.takeException(), isNull);
    expect(scanTexts(tester).where((e) => e.kind.startsWith('clip-') || e.kind == 'parent-clip'), isEmpty);
  }

  Future<void> samples(String search, {String? chapters}) async {
    await tap('测试');
    if (find.text('样本').evaluate().isNotEmpty) await tap('样本');
    await type('keyword', '合成搜索词');
    await type('searchSample', search);
    if (chapters != null) await type('chaptersSample', chapters);
  }

  Future<void> onlineResults(_Online online) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await open(workspace: online, diagnostics: true, width: 320);
    await type('keyword', '星空');
    await tap('联测首条');
  }

  Future<void> save() async {
    await tester.tap(find.byTooltip('保存规则'));
    await tester.pumpAndSettle();
    checkLayout();
  }
}

void main() => editorTests();

void editorTests() {
  for (final search in ['XPath', 'API']) {
    for (final chapters in ['XPath', 'API']) {
      testWidgets('窄屏大字号编辑 $search 搜索与 $chapters 分集，保存时保留两端请求', (tester) async {
        final page = _Editor(tester);
        await page.open();
        await page.type('name', '合成新名称');
        await page.tap('搜索');
        await page.tap(search);
        if (search == 'API') {
          await page.type('searchApiConfig.sourceTemplate', '$_site/entry/@source');
        } else {
          await page.type('searchList', '//main');
        }
        await page.tap('选集');
        await page.tap(chapters);
        if (chapters == 'API') {
          await page.tap('播放');
          await page.type('chapterApiConfig.episodePage.url', '$_site/item/@episodeNumber');
        } else {
          await page.type('chapterRoads', '//nav');
        }
        await page.save();
        expect(page.result, isTrue);
        final saved = page.saves.single;
        expect(saved.name, '合成新名称');
        expect(saved.searchMode, search.toLowerCase());
        expect(saved.chapterMode, chapters.toLowerCase());
        expect(saved.searchApiConfig.request.query, {'q': '@keyword'});
        expect(saved.chapterApiConfig.request.query, {'id': '@source'});
        if (search == 'API') {
          expect(saved.searchApiConfig.sourceTemplate, '$_site/entry/@source');
        } else {
          expect(saved.searchList, '//main');
        }
        if (chapters == 'API') {
          expect(saved.chapterApiConfig.format, 'nested');
          expect(saved.chapterApiConfig.episodePage?.url, '$_site/item/@episodeNumber');
        } else {
          expect(saved.chapterRoads, '//nav');
        }
      });
    }
  }

  for (final option in ['广告拦截', '使用原生播放器', '多线路']) {
    testWidgets('播放栏可独立修改「$option」，切栏后保存', (tester) async {
      final page = _Editor(tester);
      await page.open(width: 320, scale: 2);
      await page.tap('播放');
      await page.tap(option);
      await page.tap('选集');
      await page.save();
      final saved = page.saves.single;
      expect(saved.adBlocker, option == '广告拦截');
      expect(saved.useNativePlayer, option != '使用原生播放器');
      expect(saved.muliSources, option != '多线路');
      expect(saved.useWebview, _rule.useWebview);
    });
  }

  for (final (index, label) in ['图形验证码', '点击验证', '交互验证'].indexed) {
    testWidgets('窄屏大字号用中文选择「$label」，保存仍用规则编号', (tester) async {
      final page = _Editor(tester);
      await page.open(width: 320, scale: 2);
      await page.tap('高级');
      await page.tap('检测验证码');
      if (index == 0) await page.tap('交互验证');
      await page.tap(label);
      await page.save();
      final config = page.saves.single.antiCrawlerConfig;
      expect(config.enabled, isTrue);
      expect(config.captchaType, index + 1);
      expect(config.captchaDetectType, 1);
    });
  }

  testWidgets('分隔格式修改三种分隔符，切回嵌套再切换时保留草稿', (tester) async {
    final page = _Editor(tester);
    await page.open();
    await page.tap('选集');
    await page.tap('API');
    await page.tap('分隔');
    await page.type('chapterApiConfig.roadNamesPath', r'$.lines');
    await page.type('chapterApiConfig.roadEpisodesPath', r'$.items');
    await page.type('chapterApiConfig.roadSeparator', '||');
    await page.type('chapterApiConfig.episodeSeparator', ';');
    await page.type('chapterApiConfig.fieldSeparator', '=');
    await page.tap('嵌套');
    expect(page.field('chapterApiConfig.roadSeparator'), findsNothing);
    await page.tap('分隔');
    await page.save();
    final saved = page.saves.single;
    expect(saved.chapterApiConfig.format, 'delimited');
    final parsed = parseChaptersResponse(saved, '{"lines":"甲||乙","items":"1=/a;2=/b||3=/c"}', Uri.parse(_site));
    expect(parsed.roads.map((road) => road.name), ['甲', '乙']);
    expect(parsed.roads.first.episodes.map((e) => e.url), ['$_site/a', '$_site/b']);
  });

  testWidgets('空白名称未交给保存回调', (tester) async {
    final page = _Editor(tester);
    await page.open(rule: null);
    await page.type('name', '   ');
    await page.save();
    expect(page.saves, isEmpty);
    expect(find.text('填写规则名称'), findsOneWidget);
    expect(find.byType(AnimeRuleEditorPage), findsOneWidget);
  });

  testWidgets('来源模板缺少变量时不落库，修正后可继续保存', (tester) async {
    final page = _Editor(tester);
    await page.open();
    await page.tap('搜索');
    await page.tap('API');
    await page.type('searchApiConfig.sourceTemplate', '$_site/show/');
    await page.save();
    expect(page.saves, isEmpty);
    expect(find.text('来源模板缺少 @source'), findsOneWidget);
    expect(find.byType(AnimeRuleEditorPage), findsOneWidget);
    await page.type('searchApiConfig.sourceTemplate', '$_site/show/@source');
    await page.save();
    expect(page.saves.single.searchApiConfig.sourceTemplate, '$_site/show/@source');
  });

  testWidgets('新规则保留默认路径，API 参数草稿跨栏保留且按对象校验', (tester) async {
    final page = _Editor(tester);
    await page.open(rule: null);
    await page.type('name', '合成轨道');
    await page.type('baseURL', _site);
    await page.tap('搜索');
    await page.tap('API');
    await page.type('searchApiConfig.request.url', '$_site/api');
    await page.type('searchApiConfig.request.query', '["q"]');
    await page.tap('基本');
    await page.save();
    expect(page.saves, isEmpty);
    await page.tap('搜索');
    expect(find.text('["q"]'), findsOneWidget);
    await page.type('searchApiConfig.request.query', '{"q":"@keyword","p":1}');
    await page.save();
    final saved = page.saves.single;
    expect(saved.api, '10');
    expect(saved.chapterResult, '//a');
    expect(saved.searchApiConfig.request.query, {'q': '@keyword', 'p': 1});
  });

  testWidgets('保存中阻止重复提交，取消落库后草稿仍在', (tester) async {
    final page = _Editor(tester);
    await page.open();
    await page.type('name', '待确认的草稿');
    final gate = page.pending = Completer<bool>();
    final save = find.byTooltip('保存规则');
    await tester.tap(save);
    await tester.pump();
    expect(find.byType(CampusProgressRing), findsOneWidget);
    await tester.tap(save);
    await tester.pump();
    expect(page.saves, hasLength(1));
    gate.complete(false);
    await tester.pumpAndSettle();
    expect(find.text('待确认的草稿'), findsOneWidget);
    expect(find.byType(CampusProgressRing), findsNothing);
    page.pending = null;
    await page.save();
    expect(page.saves.last.name, '待确认的草稿');
    expect(page.result, isTrue);
  });

  testWidgets('系统返回提醒放弃修改，取消后可继续编辑嵌套 POST 请求', (tester) async {
    final page = _Editor(tester);
    await page.open();
    await page.tap('搜索');
    await page.tap('API');
    await page.tap('POST');
    await page.tap('JSON');
    await page.type('searchApiConfig.request.body', '{"list":["@keyword",false,3]}');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的修改？'), findsOneWidget);
    await page.tap('取消');
    await page.save();
    final request = buildSearchRequest(page.saves.single, '合成夏日');
    expect(request.method, 'POST');
    expect(request.bodyType, 'json');
    expect(request.body, {
      'list': ['合成夏日', false, 3],
    });
  });

  testWidgets('样本联测用未保存的搜索路径和分集路径，诊断不显示原始地址', (tester) async {
    final page = _Editor(tester);
    await page.open();
    await page.tap('搜索');
    await page.type('searchList', '//main');
    await page.tap('选集');
    await page.type('chapterRoads', '//nav');
    await page.samples(
      '<main><a href="/show/private">样本星海</a></main>',
      chapters: '<nav><a href="/play/private">第3集</a></nav>',
    );
    await page.tap('联测首条');
    expect(find.textContaining('有效搜索结果'), findsOneWidget);
    expect(find.textContaining('有效分集'), findsOneWidget);
    expect(find.textContaining('有效线路'), findsOneWidget);
    expect(find.textContaining('$_site/play/private'), findsNothing);
    expect(page.saves, isEmpty);
  });

  testWidgets('验证码样本展示人工验证且不执行或回显第三方脚本', (tester) async {
    final page = _Editor(tester);
    await page.open(
      rule: AnimeKazumiRule.fromJson({
        ..._rule.toJson(),
        'antiCrawlerConfig': {
          'enabled': true,
          'captchaDetectType': 2,
          'captchaDetectValue': '样本验证',
          'captchaScript': 'disabledSample()',
        },
      }),
    );
    await page.tap('高级');
    expect(find.text('captchaScript 已按安全策略禁用'), findsOneWidget);
    expect(find.textContaining('disabledSample'), findsNothing);
    await page.samples('<p>样本验证</p><article><a href="/item">隐藏结果</a></article>');
    await page.tap('测试搜索');
    expect(find.textContaining('需要手动验证'), findsWidgets);
    expect(find.text('测试选集'), findsNothing);
    expect(find.textContaining('disabledSample'), findsNothing);
    expect(page.saves, isEmpty);
  });

  testWidgets('短样本在隔离线程匹配验证正则，识别后提示用户手动完成', (tester) async {
    final page = _Editor(tester);
    await page.open(
      rule: AnimeKazumiRule.fromJson({
        ..._rule.toJson(),
        'antiCrawlerConfig': {'enabled': true, 'captchaDetectType': 3, 'captchaDetectValue': r'(验证|确认)\s*身份'},
      }),
    );
    await page.samples('<p>验证 身份</p><article><a href="/entry">甲</a></article>');
    await tester.tap(find.text('测试搜索'));
    final verified = find.textContaining('需要手动验证');
    // 隔离线程按真实时钟交还解析结果，动画与检查走测试时钟。
    for (var i = 0; i < 500 && verified.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 4)));
      await tester.pump(const Duration(milliseconds: 2));
    }
    await tester.pumpAndSettle();
    expect(verified, findsWidgets);
    expect(find.text('测试选集'), findsNothing);
  });

  testWidgets('API 草稿可分步测试搜索与分集，改词后撤销旧结果', (tester) async {
    final page = _Editor(tester);
    await page.open();
    await page.tap('搜索');
    await page.tap('API');
    await page.tap('选集');
    await page.tap('API');
    await page.samples(
      '{"data":[{"name":"合成银河","url":"7"}]}',
      chapters: '{"data":{"roads":[{"name":"甲","episodes":[{"name":"01","url":"/play"}]}]}}',
    );
    await page.tap('测试搜索');
    expect(find.textContaining('合成银河'), findsWidgets);
    expect(find.textContaining('有效分集'), findsNothing);
    await page.tap('测试选集');
    expect(find.textContaining('有效分集'), findsOneWidget);
    await page.type('keyword', '不同的合成词');
    expect(find.text('测试选集'), findsNothing);
    expect(find.textContaining('有效分集'), findsNothing);
    expect(page.saves, isEmpty);
  });

  testWidgets('跨栏修正路径后保留离线输入并撤回旧结果，重测应用新路径', (tester) async {
    final online = _Online();
    final page = _Editor(tester);
    await page.open(workspace: online);
    const search = '<article><a href="/first">样本甲</a></article><main><a href="/next">样本乙</a></main>';
    const chapters = '<section><a href="/play/1">第一集</a></section>';
    await page.samples(search, chapters: chapters);
    await page.tap('联测首条');
    expect(find.text('样本甲'), findsOneWidget);
    expect(find.textContaining('有效分集'), findsOneWidget);
    await page.tap('搜索');
    await page.type('searchList', '//main');
    await page.tap('测试');
    expect(find.text('样本甲'), findsNothing);
    expect(find.textContaining('有效分集'), findsNothing);
    expect(find.text('合成搜索词'), findsOneWidget);
    expect(find.text(search), findsOneWidget);
    expect(find.text(chapters), findsOneWidget);
    await page.tap('联测首条');
    expect(find.text('样本乙'), findsOneWidget);
    expect(find.textContaining('有效分集'), findsOneWidget);
    expect(online.searches, isEmpty);
  });

  testWidgets('联网测试交给端口的临时规则已移除两端凭据头及验证脚本', (tester) async {
    final online = _Online();
    final page = _Editor(tester);
    await page.open(
      workspace: online,
      rule: AnimeKazumiRule.fromJson({
        ..._rule.toJson(),
        'antiCrawlerConfig': {'captchaScript': 'disabledSample()'},
        'searchApiConfig': {
          'request': {
            'url': '$_site/search',
            'headers': {'Authorization': 'sample', 'Accept': 'application/json'},
          },
        },
        'chapterApiConfig': {
          'request': {
            'url': '$_site/detail',
            'headers': {'Cookie': 'sample'},
          },
        },
      }),
    );
    await page.tap('测试');
    await page.type('keyword', '星空');
    await page.tap('测试搜索');
    expect(find.textContaining('disabledSample'), findsNothing);
    expect(find.textContaining('sample'), findsNothing);
    final draft = online.testedRules.single;
    expect(draft.searchApiConfig.request.headers, {'Accept': 'application/json'});
    expect(draft.chapterApiConfig.request.headers, isEmpty);
    expect(draft.antiCrawlerConfig.captchaScript, isEmpty);
    expect(page.saves, isEmpty);
  });

  testWidgets('联网联测一次完成搜索和选集，不出现二次确认', (tester) async {
    final online = _Online();
    final page = _Editor(tester);
    await page.open(workspace: online);
    await page.tap('测试');
    await page.type('keyword', '星空');
    await page.tap('联测首条');
    expect(online.searches, ['星空']);
    expect(online.chapters, ['$_site/item/42']);
    expect(find.text('允许这次'), findsNothing);
    expect(find.textContaining('有效分集'), findsOneWidget);
    expect(page.saves, isEmpty);
  });

  testWidgets('停止挂起的测试会通知工作区并拒收迟到的搜索结果', (tester) async {
    final online = _Online();
    final gate = online.pending = Completer<AnimeRuleSearchResult>();
    final page = _Editor(tester);
    await page.open(workspace: online);
    await page.tap('测试');
    await page.type('keyword', '星空');
    await tester.tap(find.text('测试搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pump();
    expect(online.searches, ['星空']);
    final stop = find.text('停止测试');
    await tester.ensureVisible(stop);
    await tester.pump();
    await tester.tap(stop);
    await tester.pump();
    expect(online.cancelled, isTrue);
    gate.complete(const AnimeRuleSearchResult([AnimeRuleSearchItem('迟到的结果', '42')], []));
    await tester.pumpAndSettle();
    expect(find.text('测试选集'), findsNothing);
    expect(find.text('停止测试'), findsNothing);
    expect(online.chapters, isEmpty);
  });

  testWidgets('从扩展测试直达诊断台，五步默认不发请求，结果为空可返回修改字段', (tester) async {
    final page = _Editor(tester);
    await page.open(diagnostics: true, width: 320);
    for (final stage in ['搜索请求', '解析结果', '选集请求', '解析线路', '取流']) {
      expect(find.text(stage), findsOneWidget);
    }
    expect(find.text('联网'), findsNothing);
    await page.type('keyword', '星空');
    await page.type('searchSample', '<main>无条目</main>');
    await page.tap('测试搜索');
    await page.tap('检查 searchList');
    expect(tester.widget<TextField>(page.field('searchList')).focusNode!.hasFocus, isTrue);
    expect(page.saves, isEmpty);
  });

  testWidgets('诊断隐去含凭据的片名，复制不含名称、路径、查询、媒体地址', (tester) async {
    final page = _Editor(tester);
    final online = _WithResolver()..hitName = 'Cookie:session=secret';
    await page.onlineResults(online);
    expect(find.textContaining('Cookie'), findsNothing);
    expect(find.textContaining('secret'), findsNothing);
    expect(online.requests, isEmpty);
    await page.tap('测试首集取流');
    expect(find.text('停止测试'), findsNothing);
    expect(online.requests.single.allowedHosts, {'anime.example.test'});
    expect(find.textContaining('找到 1 个媒体地址'), findsOneWidget);
    expect(find.textContaining('.mp4'), findsNothing);
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map<Object?, Object?>)['text'] as String;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final copy = find.byTooltip('复制脱敏诊断');
    await tester.ensureVisible(copy);
    await tester.pump();
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(copied, contains('解析线路'));
    expect(copied, contains('找到 1 个媒体地址'));
    expect(copied, isNot(contains(RegExp('星空|Cookie|secret|example|/|token|[?]'))));
  });

  testWidgets('草稿取流接受跨域播放器和非默认端口，不展示其参数', (tester) async {
    final page = _Editor(tester);
    final online = _WithResolver()..episode = 'https://other.example.test:8443/player?token=secret';
    await page.onlineResults(online);
    await page.tap('测试首集取流');
    expect(online.requests.single.allowedHosts, {'other.example.test'});
    expect(online.requests.single.episodePageUrl.port, 8443);
    expect(find.textContaining('找到 1 个媒体地址'), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing);
  });

  testWidgets('草稿播放页为私网时阻止取流', (tester) async {
    final page = _Editor(tester);
    final online = _WithResolver()..episode = 'https://192.168.1.120/player?token=secret';
    await page.onlineResults(online);
    await page.tap('测试首集取流');
    expect(find.textContaining('播放地址不是有效的公网地址'), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing);
    expect(online.requests, isEmpty);
  });

  testWidgets('取流中切后台通知工作区，只撤回当前会话且不接受迟到结果', (tester) async {
    final page = _Editor(tester);
    final online = _WithResolver();
    final gate = online.resolving = Completer<AnimeMediaResolveOutcome>();
    await page.onlineResults(online);
    final resolve = find.text('测试首集取流');
    await tester.ensureVisible(resolve);
    await tester.pump();
    await tester.tap(resolve);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pump();
    expect(online.requests, hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(online.stops, [online.requests.single.sessionId]);
    gate.complete(const AnimeMediaResolveOutcome(status: AnimeMediaResolveStatus.error, elapsedMs: 3));
    await tester.pumpAndSettle();
    expect(find.text('已停止'), findsOneWidget);
    expect(find.textContaining('未发现可用媒体地址'), findsNothing);
  });

  testWidgets('直链只辨识格式，样本不发请求也不调用隔离观察', (tester) async {
    final online = _WithResolver();
    final page = _Editor(tester);
    await page.open(workspace: online);
    await page.samples(
      '<article><a href="/show">样本</a></article>',
      chapters: '<section><a href="/play/main.m3u8?token=sample">第1集</a></section>',
    );
    await page.tap('联测首条');
    await page.tap('检查首集入口');
    expect(find.textContaining('HLS 直链，未试播'), findsOneWidget);
    expect(online.searches, isEmpty);
    expect(online.requests, isEmpty);
  });

  testWidgets('诊断定位 API 路径错误，不泄露原文且修正后可继续编辑', (tester) async {
    final page = _Editor(tester);
    await page.open(width: 320);
    await page.tap('搜索');
    await page.tap('API');
    await page.type('searchApiConfig.listPath', 'broken.token.secret');
    await page.samples('{"data":[]}');
    await page.tap('测试搜索');
    expect(find.textContaining('broken.token.secret'), findsNothing);
    await page.tap('检查 listPath');
    final field = tester.widget<TextField>(page.field('searchApiConfig.listPath'));
    expect(field.focusNode!.hasFocus, isTrue);
    await page.type('searchApiConfig.listPath', r'$.data[*]');
    await page.save();
    expect(page.saves.single.searchApiConfig.listPath, r'$.data[*]');
  });

  testWidgets('大字号横滑分段保留草稿，顶栏返回必须确认放弃', (tester) async {
    final page = _Editor(tester);
    await page.open(scale: 2);
    await page.type('name', '合成名字');
    await tester.dragFrom(const Offset(332, 370), const Offset(-286, 0));
    await tester.pumpAndSettle();
    expect(page.field('searchList'), findsOneWidget);
    await page.tap('API');
    await page.tap('选集');
    await page.tap('API');
    await page.tap('播放');
    await page.tap('高级');
    await page.tap('测试');
    await page.tap('基本');
    expect(find.text('合成名字'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await page.tap('放弃修改');
    expect(page.saves, isEmpty);
    expect(find.byType(AnimeRuleEditorPage), findsNothing);
  });

  testWidgets('XPath 模式可修正 API 的隐藏请求头，不自动切换请求方式', (tester) async {
    final page = _Editor(tester);
    await page.open();
    await page.tap('搜索');
    await page.tap('API');
    const field = 'searchApiConfig.request.headers';
    await page.type(field, '{');
    await page.tap('XPath');
    await page.save();
    expect(find.text('修正未启用的字段'), findsOneWidget);
    expect(tester.widget<TextField>(page.field(field)).obscureText, isTrue);
    await page.type(field, '{"Accept":"application/json"}');
    await page.save();
    expect(page.saves.single.searchMode, 'xpath');
    expect(page.saves.single.searchApiConfig.request.headers, {'Accept': 'application/json'});
  });
}
