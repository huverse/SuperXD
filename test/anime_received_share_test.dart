import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/page/share_card_view.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'anime_ui_support.dart';
import 'text_fit_support.dart';

final _list = AnimeWatchListShare(items: const [
  AnimeWatchListItem(title: '星海', bangumiId: 1),
  AnimeWatchListItem(title: '星河', bangumiId: 2, totalEpisodes: 12, watchedEpisodes: 4),
  AnimeWatchListItem(title: '山海', status: AnimeFollowStatus.watched),
  AnimeWatchListItem(title: '潮汐'),
]);

class _Gate implements FeatureGate {
  bool enabled = false;
  @override
  Stream<void> get changes => const Stream.empty();
  @override
  bool isOn(FeatureFlag flag) => flag == animeFlag && enabled;
}

class _Import extends Fake implements AnimeGatewayPort, AnimeWatchListPort {
  AnimeWatchListShare? imported;
  bool closed = false;
  @override
  Future<int> importWatchList(AnimeWatchListShare card) async {
    imported = card;
    return card.items.length;
  }

  @override
  Future<void> close() async => closed = true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('番单原子导入跳过已有追番、保留本机元数据，不复制对方进度，重复导入不写第二份', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final root = await Directory.systemTemp.createTemp('anime-received-');
    addTearDown(() => root.delete(recursive: true));
    final workspace = await openAnimeGatewayWorkspace(root, network: const OnlineNetworkPolicy());
    addTearDown(workspace.close);
    final date = DateTime.utc(2026);
    await workspace.saveFollow(AnimeFollowRecord(
      subjectId: 'bgm:1',
      subject: AnimeSubject(subjectId: 'bgm:1', title: '本机标题', bangumiId: 1, updatedAt: date),
      status: AnimeFollowStatus.wish,
      comment: '仅本机',
      updatedAt: date,
    ));
    await workspace.upsertSubject(AnimeSubject(subjectId: 'bgm:2', title: '本机缓存', bangumiId: 2, updatedAt: date));
    expect(await Future.wait([workspace.importWatchList(_list), workspace.importWatchList(_list)]), [3, 0]);
    final first = (await workspace.loadFollow('bgm:1'))!;
    expect(first.comment, '仅本机');
    expect(first.status, AnimeFollowStatus.wish);
    expect(first.subject?.title, '本机标题');
    expect((await workspace.loadFollow('bgm:2'))?.subject?.title, '本机缓存');
    final rows = await workspace.listFollows(const AnimeFollowQuery(status: AnimeFollowStatus.watching));
    expect(rows.length, 3);
    expect(await workspace.listHistory(), isEmpty);
    expect((await workspace.readSyncState()).snapshot.localFollows.length, 2);
  });

  testWidgets('番单卡片只展示前三部，查看经过灰度，点导入才开库并交还句柄', (tester) async {
    final gate = _Gate();
    final workspace = _Import();
    int opens = 0;
    final runtime = ToolboxRuntime(
      catalog: toolboxCatalog,
      features: gate,
      openAnimeGatewayWorkspace: () async {
        opens++;
        return workspace;
      },
    );
    addTearDown(runtime.close);
    final open = runtime.module('cinema')!.openShared!;
    expect(open(_list), isNull);
    gate.enabled = true;
    Widget? page;
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(body: ShareCardView(card: _list, outgoing: false, onOpenAnimeList: () => page = open(_list))),
    ));
    expect(find.text('山海'), findsOneWidget);
    expect(find.text('潮汐'), findsNothing);
    await tester.tap(find.text('查看番单'));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: page!));
    await tester.pumpAndSettle();
    expect(find.text('潮汐'), findsOneWidget);
    expect(find.text('已看 4/12 集'), findsOneWidget);
    expect(opens, 0);
    await tester.tap(find.text('导入追番'));
    await tester.pumpAndSettle();
    expect(opens, 1);
    expect(workspace.imported, same(_list));
    expect(workspace.closed, isTrue);
    expect(find.text('已导入'), findsOneWidget);
  });

  testWidgets('公开番单窄屏大字无裁切，宽屏列表居中，未接入导入时不显示按钮', (tester) async {
    final runtime = ToolboxRuntime(catalog: toolboxCatalog, features: _Gate()..enabled = true);
    addTearDown(runtime.close);
    final card = AnimeWatchListShare(
      items: const [
        AnimeWatchListItem(
          title: '星空旅人和海岸边的灯塔守望者',
          bangumiId: 123456,
          watchedEpisodes: 237,
          totalEpisodes: 365,
          referenceUrl: 'https://bgm.tv/subject/123456',
        ),
      ],
    );
    final page = runtime.module('cinema')!.openShared!(card)!;
    for (final width in [360.0, 900.0]) {
      await animePump(tester, page, width: width);
      expect(find.byType(CampusModuleBar), findsOneWidget);
      expect(find.text('导入追番'), findsNothing);
      expect(find.text('当前环境无法导入番单'), findsOneWidget);
      expect(find.text('已看 237/365 集'), findsOneWidget);
      expect(tester.getSize(find.byType(ListView)).width, width == 360 ? width : AnimeWidth.list);
      expect(tester.getCenter(find.byType(ListView)).dx, width / 2);
      expect(scanTexts(tester).where((issue) => issue.kind.contains('clip')), isEmpty);
    }
  });

  testWidgets('一起看邀请仅主动复制公开文本，保留 TLS 方式与分集身份', (tester) async {
    final invite = AnimeSyncPlayShare(
      host: 'sync.example.com', port: 8999, room: '星云', title: '银河',
      episodeLabel: '第四集', episodeId: 'ep:main:4', startTls: true,
    );
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map<Object?, Object?>)['text'] as String;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: Scaffold(body: ShareCardView(card: invite, outgoing: false))));
    expect(find.text('第四集'), findsOneWidget);
    expect(copied, isNull);
    await tester.tap(find.text('复制房间信息'));
    await tester.pumpAndSettle();
    expect(copied, invite.toPublicShareText());
    expect(copied, contains('starttls://sync.example.com:8999'));
    expect(copied, contains('ep:main:4'));
  });
}
