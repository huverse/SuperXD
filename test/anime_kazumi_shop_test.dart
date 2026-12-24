import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/gateway/anime/anime_kazumi_catalog.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_kazumi_shop.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

import 'anime_ui_support.dart';

AnimeKazumiOffer _offer(String name, String version, {String author = ''}) =>
    (name: name, version: version, author: author, antiCrawlerEnabled: false, useNativePlayer: true, lastUpdate: null);

AnimeExtensionItem _local(String name, String version) => AnimeExtensionItem(
  id: name.toLowerCase(),
  name: name,
  enabled: true,
  rule: AnimeKazumiRule(name: name, version: version, baseUrl: 'https://anime.example.test'),
);

class _Workspace extends FakeAnimeWorkspace implements AnimeExtensionsPort, AnimeKazumiShopPort {
  final installed = <String, AnimeExtensionItem>{};
  final offers = <AnimeKazumiOffer>[];
  final requests = <String>[];
  final downloaded = <String>[];
  final batches = <List<String>>[];
  Completer<void>? waiting;
  final broken = <String>{};
  bool cancelled = false;

  @override
  String kazumiRepository = '';

  @override
  Future<void> saveKazumiRepository(String raw) async {
    kazumiRepository = AnimeKazumiCatalog.normalize(raw);
  }

  @override
  Future<List<AnimeKazumiOffer>> kazumiIndex(String repository, Future<void> cancel) async {
    requests.add(repository);
    return offers;
  }

  @override
  Future<String> kazumiRule(String repository, String name, String version, Future<void> cancel) async {
    downloaded.add(name);
    if (waiting case final signal?) {
      await Future.any([
        signal.future,
        cancel.then((_) {
          cancelled = true;
        }),
      ]);
    }
    if (broken.contains(name)) throw const FormatException();
    return jsonEncode(_local(name, version).rule!.toJson());
  }

  @override
  Future<List<AnimeExtensionItem>> installedSources() async => installed.values.toList();

  @override
  Future<List<String>> importKazumi(String input, {required AnimeSourceExpectation expected}) async {
    expected.verify(installed.values);
    final rules = importKazumiRules(input);
    final names = rules.map((item) => item.name).toList();
    batches.add(names);
    for (final rule in rules) {
      installed[rule.name.toLowerCase()] = _local(rule.name, rule.version);
    }
    return names;
  }
}

void main() {
  late _Workspace workspace;
  late AnimeService service;

  setUp(() {
    workspace = _Workspace();
    service = AnimeService(workspace: workspace);
    addTearDown(service.close);
  });

  Future<void> open(WidgetTester tester, {double width = 360, double scale = 1.3}) => animePump(
    tester,
    AnimeKazumiShop(service: service),
    width: width,
    scale: scale,
  );

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target.first);
    await tester.pumpAndSettle();
    await tester.tap(target.first);
    await tester.pumpAndSettle();
  }

  testWidgets('按作者搜索，一次点击安装，回读已安装状态', (tester) async {
    workspace.offers.addAll([_offer('first', '1.0', author: '规则甲'), _offer('SECOND', '1.1')]);
    await open(tester);
    expect(workspace.requests, ['']);
    await tester.enterText(find.byType(TextField), '规则甲');
    await tester.pumpAndSettle();
    expect(find.text('SECOND'), findsNothing);
    await tap(tester, find.text('安装'));
    expect(workspace.downloaded, ['first']);
    expect(workspace.installed['first']?.rule?.version, '1.0');
    expect(find.text('已安装 1'), findsOneWidget);
    expect(find.text('安装'), findsNothing);
  });

  testWidgets('点分版本按数值逐段比较，全部更新分批执行并隔离单条失败', (tester) async {
    for (var i = 0; i < 7; i++) {
      workspace.offers.add(_offer('sample$i', '1.10'));
      workspace.installed['sample$i'] = _local('Sample$i', '1.9.8');
    }
    workspace.offers.addAll([_offer('same', '1.0'), _offer('older', '1.0'), _offer('new', '1.0')]);
    workspace.installed['same'] = _local('same', '1');
    workspace.installed['older'] = _local('older', '1.0.1');
    workspace.broken.add('sample0');
    await open(tester);
    await tap(tester, find.text('可更新 7'));
    await tap(tester, find.text('全部更新'));
    expect(workspace.downloaded, hasLength(7));
    expect(workspace.batches, [
      ['sample1', 'sample2', 'sample3'],
      ['sample4', 'sample5', 'sample6'],
    ]);
    expect(workspace.installed['older']?.rule?.version, '1.0.1');
    expect(find.text('可更新 1'), findsOneWidget);
    workspace.broken.clear();
    await tap(tester, find.text('重试'));
    expect(workspace.installed['sample0']?.rule?.version, '1.10');
    expect(find.text('可更新 0'), findsOneWidget);
  });

  testWidgets('自定仓库保存后加载新目录，手动检查与恢复内置仓库', (tester) async {
    await open(tester);
    await tap(tester, find.text('Predidit/KazumiRules'));
    await tester.enterText(find.byType(TextField).last, 'https://sample.example.test/rules/index.json');
    await tap(tester, find.text('保存并刷新'));
    const directory = 'https://sample.example.test/rules/';
    expect(workspace.requests, ['', directory]);
    await tap(tester, find.byType(CampusRefreshButton));
    expect(workspace.requests.last, directory);
    await tap(tester, find.text('sample.example.test'));
    await tap(tester, find.text('恢复 KazumiRules'));
    expect(workspace.requests, ['', directory, directory, '']);
  });

  testWidgets('停止下载后不写入，等待期间被外部更改的同名规则不被覆盖', (tester) async {
    workspace.offers.add(_offer('sample', '1.0'));
    workspace.waiting = Completer<void>();
    await open(tester);
    await tester.tap(find.text('安装'));
    await tester.pump();
    await tester.tap(find.text('停止'));
    await tester.pumpAndSettle();
    expect(workspace.cancelled, isTrue);
    expect(workspace.installed, isEmpty);
    await tester.tap(find.text('安装'));
    await tester.pump();
    workspace.installed['sample'] = _local('sample', '3.1');
    workspace.waiting!.complete();
    await tester.pumpAndSettle();
    expect(workspace.installed['sample']?.rule?.version, '3.1');
    expect(workspace.batches, isEmpty);
  });

  testWidgets('窄屏与大字号下长规则名及作者能换行', (tester) async {
    workspace.offers.add(_offer('合成规则' * 8, '1.0', author: '合成作者' * 8));
    await open(tester, width: 320, scale: 2);
    await tester.scrollUntilVisible(find.text('安装'), 160, scrollable: find.byType(Scrollable).first, maxScrolls: 40);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
