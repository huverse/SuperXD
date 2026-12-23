import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart';

AnimeBangumiClient _client(
  String path,
  Object response, {
  Map<String, String>? query,
}) {
  final client = AnimeBangumiClient(
    client: MockClient((request) async {
      expect(request.method, 'GET');
      expect(
        request.url.host,
        path.startsWith('/p1') ? 'next.bgm.tv' : 'api.bgm.tv',
      );
      expect(request.url.path, path);
      if (query != null) expect(request.url.queryParameters, query);
      return http.Response.bytes(utf8.encode(jsonEncode(response)), 200);
    }),
  );
  addTearDown(client.close);
  return client;
}

void registerBangumiPeopleTests() {
  group('Bangumi 演职员与评论', () {
    test('先合并跨行声优与角色，再按主角、配角、客串稳定排序', () async {
      final client = _client('/v0/subjects/7/characters', [
        {'id': 1, 'relation': '客串'},
        {'id': 3, 'relation': '配角'},
        {
          'id': 2,
          'name': '角色乙',
          'relation': '配角',
          'actors': [
            {'id': 10, 'name': '声优甲'},
          ],
        },
        {'id': 8, 'relation': '配角'},
        {
          'id': 2,
          'relation': '主角',
          'actors': [
            {'id': 10},
            {'id': 12, 'name': '声优乙'},
          ],
        },
      ]);
      final result = await client.fetchSubjectCharacters(7);
      expect(result.map((item) => item.id), [2, 3, 8, 1]);
      expect(result.first.relation, '主角');
      expect(result.first.actors.map((actor) => actor.name), ['声优甲', '声优乙']);
      expect(() => result.first.actors.clear(), throwsUnsupportedError);
    });

    test('角色详情保留译名和简介', () async {
      final client = _client('/p1/characters/31', {
        'id': 31,
        'name': 'Cast A',
        'nameCN': '角色甲',
        'summary': '主角介绍',
      });
      final role = await client.fetchCharacterDetail(31);
      expect(role.nameCn, '角色甲');
      expect(role.summary, '主角介绍');
      expect(role.actors, isEmpty);
    });

    test('角色和声优的空译名从新旧 infobox 补齐', () async {
      final client = _client('/v0/subjects/17/characters', [
        {
          'id': 2,
          'nameCN': '',
          'relation': '主角',
          'infobox': [
            {'key': '简体中文名', 'value': '角色乙'},
          ],
          'actors': [
            {
              'id': 12,
              'infobox': [
                {
                  'key': '中文名',
                  'values': [
                    {'v': '声优乙'},
                  ],
                },
              ],
            },
          ],
        },
      ]);
      final result = (await client.fetchSubjectCharacters(17)).single;
      expect(result.nameCn, '角色乙');
      expect(result.actors.single.nameCn, '声优乙');
    });

    test('角色详情无有效 ID 时拒绝结果', () async {
      final client = _client('/p1/characters/31', {'name': '无效'});
      await expectLater(
        client.fetchCharacterDetail(31),
        throwsA(isA<AnimeGatewayException>()),
      );
    });

    test('人员同 ID 跨岗位合并去重，按主创优先级排序', () async {
      final client = _client('/v0/subjects/34/persons', [
        {'id': 4, 'relation': '特别感谢'},
        {'id': 1, 'relation': '音乐'},
        {'id': 2, 'relation': '脚本'},
        {'id': 3, 'relation': '原作'},
        {'id': 1, 'relation': '导演'},
        {'id': 1, 'relation': '导演'},
      ]);
      final result = await client.fetchSubjectStaff(34);
      expect(result.map((item) => item.id), [3, 1, 2, 4]);
      expect(result[1].positions, ['导演', '音乐']);
      expect(() => result[1].positions.clear(), throwsUnsupportedError);
    });

    test('角色吐槽解析作者与楼中楼', () async {
      final client = _client('/p1/characters/42/comments', [
        {
          'id': 3,
          'content': '角色评论',
          'user': {'nickname': '匿名甲'},
          'replies': [
            {'id': 4, 'content': '第一条'},
          ],
        },
      ]);
      final comment = (await client.fetchCharacterComments(42)).single;
      expect(comment.nickname, '匿名甲');
      expect(comment.replies.single.content, '第一条');
    });

    test('条目吐槽带分页和评分，读取 updatedAt', () async {
      final client = _client(
        '/p1/subjects/42/comments',
        {
          'total': 11,
          'data': [
            {
              'id': 55,
              'user': {'id': 9, 'nickname': '账号甲'},
              'rate': 8,
              'comment': '本季佳作',
              'updatedAt': 123,
            },
          ],
        },
        query: {'limit': '5', 'offset': '10'},
      );
      final comment = (await client.fetchSubjectComments(
        42,
        limit: 5,
        offset: 10,
      )).single;
      expect(comment.rate, 8);
      expect(comment.userId, 9);
      expect(comment.content, '本季佳作');
      expect(comment.timestamp, 123);
    });

    test('无独立编号的吐槽和回复仍可读，不以用户 ID 代替评论编号', () async {
      final subject = _client('/p1/subjects/42/comments', {
        'data': [
          {
            'user': {'id': 9},
            'comment': '结尾精彩',
            'updatedAt': 27,
          },
        ],
      });
      final comment = (await subject.fetchSubjectComments(42)).single;
      expect(comment.id, isNull);
      expect(comment.userId, 9);
      expect(comment.content, '结尾精彩');
      final episode = _client('/p1/episodes/13/comments', [
        {
          'content': '讨论',
          'replies': [
            {'content': '回复'},
          ],
        },
      ]);
      final thread = (await episode.fetchEpisodeComments(13)).single;
      expect(thread.replies.single.content, '回复');
      expect(thread.replies.single.id, isNull);
    });

    test('评论行完全缺少身份和正文时拒收', () async {
      final client = _client('/p1/subjects/42/comments', [<String, Object>{}]);
      await expectLater(
        client.fetchSubjectComments(42),
        throwsA(isA<AnimeGatewayException>()),
      );
    });

    test('章节类型保留数值，OVA 只按显式前缀识别，保留小数话数', () async {
      final client = _client('/v0/episodes', {
        'total': 6,
        'data': [
          {'id': 10, 'type': 0, 'name': 'OVAL', 'ep': 3, 'sort': 4},
          {'id': 11, 'type': 1, 'sort': 4.5},
          {'id': 12, 'type': 1, 'name_cn': '【OVA】番外'},
          {'id': 13, 'type': 2},
          {'id': 14, 'type': 3},
          {'id': 15, 'type': 4},
        ],
      });
      final episodes = await client.fetchEpisodes(15);
      expect(episodes.map((episode) => episode.kind.name), [
        'normal',
        'sp',
        'ova',
        'op',
        'ed',
        'preview',
      ]);
      expect(episodes.first.ep, 3);
      expect(episodes.first.sort, 4);
      expect(episodes[1].sort, 4.5);
      expect(episodes[2].type, 1);
    });

    test('按章节类型和偏移请求，保留 type=0，去掉重复 ID', () async {
      final client = _client(
        '/v0/episodes',
        {
          'total': 22,
          'data': [
            {'id': 11, 'type': 0, 'name': '正篇'},
            {'id': 11, 'type': 0},
          ],
        },
        query: {'subject_id': '21', 'type': '0', 'offset': '20', 'limit': '2'},
      );
      final episodes = await client.fetchEpisodes(
        21,
        type: 0,
        offset: 20,
        limit: 2,
      );
      expect(episodes.single.name, '正篇');
    });

    test('楼中楼格式错误时拒收整页评论', () async {
      final client = _client('/p1/episodes/88/comments', [
        {'id': 1, 'content': '本话讨论', 'replies': '截断'},
      ]);
      await expectLater(
        client.fetchEpisodeComments(88),
        throwsA(
          isA<AnimeGatewayException>().having(
            (e) => e.code,
            'code',
            AnimeGatewayError.invalidResponse,
          ),
        ),
      );
    });

    test('剧集楼中楼保留楼序，缺失用户资料时可读', () async {
      final client = _client('/p1/episodes/77/comments', [
        {
          'id': 5,
          'content': '本话讨论',
          'creatorID': 11,
          'createdAt': 456,
          'replies': [
            {'id': 7, 'content': '乙'},
            {'id': 6, 'content': '甲'},
          ],
        },
      ]);
      final comment = (await client.fetchEpisodeComments(77)).single;
      expect(comment.userId, 11);
      expect(comment.timestamp, 456);
      expect(comment.replies.map((reply) => reply.id), [7, 6]);
      expect(() => comment.replies.clear(), throwsUnsupportedError);
    });
  });
}
