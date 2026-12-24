import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/app_anime_player.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/gateway/anime/anime_dandan_client.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_page.dart';

import 'anime_player_flow.dart' show FlowFixture, flowSubject;
import 'manga_ui_support.dart' show MangaWidgetTest;

void main() {
  final subject = AnimeSubject(subjectId: 'bgm:26', bangumiId: 26, title: '星河', updatedAt: DateTime.utc(2026));
  const episode = AnimeEpisode(subjectId: 'bgm:26', seasonId: 's1', episodeId: 'ep:main:2', episodeNumber: 2);
  late AnimeDanDanClient client;
  late AnimeDanDanBinding binding;
  late List<String> requests;
  late Map<String, Object> Function(String path) response;
  late bool current;
  bool allowed() => true;

  setUp(() {
    current = true;
    requests = [];
    client = AnimeDanDanClient(
      appId: 'test-app',
      appSecret: 'test-only',
      client: MockClient((request) async {
        final path = request.url.path;
        requests.add(path);
        return http.Response.bytes(utf8.encode(jsonEncode(response(path))), 200);
      }),
    );
    addTearDown(client.close);
    binding = AnimeDanDanBinding(client, subject, () => current);
  });

  testWidgets('弹弹play 播放器按当前分集匹配，切集后重查并保存另一真实编号', (tester) async {
    response = (_) => {
      'animeId': 79,
      'episodes': [
        {'episodeNumber': 2, 'episodeId': 830},
        {'episodeNumber': 1, 'episodeId': 732},
      ],
    };
    final flow = FlowFixture();
    flow.workspace
      ..settings = const AnimeSettings(danmakuEnabled: true)
      ..mapping = null;
    final show = AnimeSubject(
      subjectId: flowSubject.subjectId,
      title: flowSubject.title,
      updatedAt: flowSubject.updatedAt,
      bangumiId: 26,
    );
    final args = flow.args();
    final danDan = AnimeDanDanBinding(client, show, () => current);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: AnimePlayerPage(
          args: AnimePlayerArgs.online(
            subject: show,
            episode: args.episode,
            sources: args.sources,
            current: args.current!,
          ),
          workspace: flow.workspace,
          createEngine: flow.createEngine,
          setAwake: flow.setAwake,
          matchDanDan: danDan.match,
          danmakuAutoAllowed: allowed,
        ),
      ),
    );
    await tester.until(() => flow.workspace.fetches.isNotEmpty, '等待首集弹幕');
    expect(requests, ['/api/v2/bangumi/bgmtv/26']);
    expect(flow.workspace.mapping?.danDanEpisodeId, 732);
    await tester.tap(find.byTooltip('下一集'));
    await tester.until(() => flow.workspace.fetches.length >= 2, '等待下一集弹幕');
    expect(flow.workspace.fetches, [732, 830]);
    expect(flow.workspace.mapping?.danDanEpisodeId, 830);
    expect(flow.workspace.mapping?.episodeId, 'ep2');
    await flow.close(tester);
  });

  test('弹弹play 按 Bangumi 编号定位，集表缺失时再取详情，不拼接分集编号', () async {
    response = (path) => {
      'bangumi': {
        'animeId': 79,
        if (path.endsWith('/79'))
          'episodes': [
            {'episodeNumber': 8, 'episodeId': 712},
            {'episodeNumber': 2, 'episodeId': 830},
          ],
      },
    };
    expect(await binding.match(episode, allowed), 830);
    expect(requests, ['/api/v2/bangumi/bgmtv/26', '/api/v2/bangumi/79']);
    response = (_) => {'animeId': 79};
    expect(await binding.match(episode, allowed), isNull);
  });

  test('弹弹play 已有唯一集号直接读取真实编号，重复集号与重复编号都不自动映射', () async {
    const second = {'episodeNumber': 2, 'episodeId': 31};
    for (final (extra, expected) in [
      ({'episodeNumber': 3, 'episodeId': 32}, 31),
      ({'episodeNumber': 2, 'episodeId': 32}, null),
      ({'episodeNumber': 3, 'episodeId': 31}, null),
    ]) {
      response = (_) => {
        'animeId': 79,
        'episodes': [second, extra],
      };
      expect(await binding.match(episode, allowed), expected);
    }
    expect(requests, List.filled(3, '/api/v2/bangumi/bgmtv/26'));
  });

  test('弹弹play 跳过非正片、同源重号、非整数和受限请求，撤权后不再获取详情', () async {
    for (final kind in [AnimeEpisodeKind.ova, AnimeEpisodeKind.sp]) {
      final other = AnimeEpisode(
        subjectId: 'bgm:26',
        seasonId: 's1',
        episodeId: 'special',
        kind: kind,
        episodeNumber: 2,
      );
      expect(await binding.match(other, allowed), isNull);
    }
    for (final other in [
      const AnimeEpisode(subjectId: 'bgm:26', seasonId: 's1', episodeId: 'src:ambiguous', episodeNumber: 2),
      const AnimeEpisode(subjectId: 'bgm:26', seasonId: 's1', episodeId: 'ep:main:2.5', episodeNumber: 2.5),
    ]) {
      expect(await binding.match(other, allowed), isNull);
    }
    expect(await binding.match(episode, () => false), isNull);
    expect(requests, isEmpty);
    response = (_) {
      current = false;
      return {'animeId': 79};
    };
    expect(await binding.match(episode, allowed), isNull);
    expect(requests, ['/api/v2/bangumi/bgmtv/26']);
  });

  test('弹弹play 完整无标号列表只用真实编号，混入番外须手动选集', () async {
    for (final (title, expected) in [('起点', 11), ('SP 1', null), ('OVA', null)]) {
      response = (_) => {
        'animeId': 79,
        'episodes': [
          {'episodeId': 3, 'episodeTitle': title},
          {'episodeId': 11, 'episodeTitle': '转折'},
        ],
      };
      expect(await binding.match(episode, allowed), expected);
    }
  });

  test('弹弹play 无集表和仅有部分集表的番剧都能手选，按选中条目加载完整集表', () async {
    response = (path) {
      if (path.endsWith('/episodes')) {
        return {
          'animes': [
            {'animeId': 80, 'animeTitle': '星河'},
            {
              'animeId': 81,
              'animeTitle': '星河第二季',
              'episodes': [
                {'episodeId': 3},
              ],
            },
          ],
        };
      }
      return {
        'animeId': int.parse(path.split('/').last),
        'episodes': [
          {'episodeId': 3, 'episodeTitle': '序章'},
          {'episodeId': 11, 'episodeTitle': '转折'},
        ],
      };
    };
    final shows = await binding.search('星河');
    expect(shows.map((show) => show.title), ['星河', '星河第二季']);
    expect(requests, ['/api/v2/search/episodes']);
    expect((await shows.last.episodes()).last, (title: '转折', id: 11));
    expect((await shows.first.episodes()).first, (title: '序章', id: 3));
    expect(requests.skip(1), ['/api/v2/bangumi/81', '/api/v2/bangumi/80']);
  });
}
