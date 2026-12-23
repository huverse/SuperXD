import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/gateway/anime/anime_bangumi_client.dart';

typedef _Link = Map<String, Object>;

_Link _link(int id, String relation, {int type = 2}) => {
  'id': id,
  'name': '条目$id',
  'name_cn': '中文条目$id',
  'subject_type': type,
  'relation': relation,
};

AnimeBangumiClient _graphClient(FutureOr<List<_Link>> Function(int id) load) {
  final client = AnimeBangumiClient(
    client: MockClient((request) async {
      expect(request.method, 'GET');
      final id = int.parse(request.url.pathSegments[2]);
      expect(request.url.path, '/v0/subjects/$id/subjects');
      return http.Response.bytes(utf8.encode(jsonEncode(await load(id))), 200);
    }),
  );
  addTearDown(client.close);
  return client;
}

void registerBangumiGraphTests() {
  group('Bangumi 关联图', () {
    test('同时遍历两向多跳关系，倒序排前传、正序排续集，同一节点只请求一次', () async {
      final calls = <int>[];
      final siblings = Completer<void>();
      final client = _graphClient((id) async {
        calls.add(id);
        if (id == 2 || id == 4) {
          if (calls.contains(2) && calls.contains(4)) siblings.complete();
          await siblings.future.timeout(const Duration(seconds: 2));
        }
        return [
          if (id < 5) _link(id + 1, '续集'),
          if (id > 1) _link(id - 1, '前传'),
          _link(id, '续集'),
          if (id == 3) _link(4, '续集'),
        ];
      });
      final graph = await client.fetchRelationGraph(3);
      expect(calls, unorderedEquals([1, 2, 3, 4, 5]));
      expect(graph.watchOrder, [1, 2, 3, 4, 5]);
      expect(graph.successors[3], {4});
      expect(graph.subjects[1]!.nameCn, '中文条目1');
      expect(graph.truncated, isFalse);
    });

    test('书籍跨节点去重，保留原作和改编，排除其他动画关系与非动画续集', () async {
      final calls = <int>[];
      final client = _graphClient((id) {
        calls.add(id);
        return [
          _link(10, '原作', type: 1),
          if (id == 1) _link(2, '续集'),
          if (id == 2) {'id': 11, 'name': '原作乙', 'type': 1, 'relation': '改编'},
          _link(12, '外传'),
          _link(13, '续集', type: 4),
          _link(0, '前传'),
        ];
      });
      final graph = await client.fetchRelationGraph(1);
      expect(calls, [1, 2]);
      expect(graph.watchOrder, [1, 2]);
      expect(graph.relatedBooks.map((item) => item.id), [10, 11]);
      expect(graph.relatedBooks.first.relation, '原作');
      expect(graph.relatedBooks.last.name, '原作乙');
      expect(graph.relatedBooks.every((book) => book.type == 1), isTrue);
      expect(graph.subjects.keys, [2]);
      expect(graph.relatedBooks.clear, throwsUnsupportedError);
    });

    test('分支间有依赖时，前传约束优先于层距和 ID', () async {
      final client = _graphClient(
        (id) => switch (id) {
          4 => [_link(1, '前传'), _link(2, '前传')],
          1 => [_link(2, '前传')],
          _ => [],
        },
      );
      final graph = await client.fetchRelationGraph(4);
      expect(graph.watchOrder, [2, 1, 4]);
      expect(graph.successors[2], {1, 4});
      expect(graph.successors[2]!.clear, throwsUnsupportedError);
    });

    test('循环引用仍可稳定收敛，单向边也保留', () async {
      final client = _graphClient(
        (id) => switch (id) {
          3 => [_link(2, '前传'), _link(1, '续集')],
          1 => [_link(2, '续集')],
          _ => [],
        },
      );
      final graph = await client.fetchRelationGraph(3);
      expect(graph.watchOrder, [2, 3, 1]);
      expect(graph.truncated, isFalse);
    });

    test('深度最多 12 层，收录末层但不继续扩展', () async {
      final calls = <int>[];
      final client = _graphClient((id) {
        calls.add(id);
        return [_link(id + 1, '续集')];
      });
      final graph = await client.fetchRelationGraph(1);
      expect(calls, List.generate(12, (i) => i + 1));
      expect(graph.watchOrder, List.generate(13, (i) => i + 1));
      expect(graph.truncated, isTrue);
    });

    test('中途限流保留冷却时间，停止扩展且不重试', () async {
      final calls = <int>[];
      final client = AnimeBangumiClient(
        client: MockClient((request) async {
          final id = int.parse(request.url.pathSegments[2]);
          calls.add(id);
          if (id == 2) {
            return http.Response('', 429, headers: {'retry-after': '19'});
          }
          final rows = id == 1
              ? [_link(2, '前传'), _link(3, '续集')]
              : [_link(4, '续集')];
          return http.Response.bytes(utf8.encode(jsonEncode(rows)), 200);
        }),
      );
      addTearDown(client.close);
      await expectLater(
        client.fetchRelationGraph(1),
        throwsA(
          isA<AnimeGatewayException>()
              .having((e) => e.code, 'code', AnimeGatewayError.rateLimited)
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(seconds: 19),
              ),
        ),
      );
      expect(calls, [1, 2, 3]);
    });

    test('取消整代在途的前传与续集，迟到的结果不会触发下一层', () async {
      final active = Completer<void>();
      final response = Completer<List<_Link>>();
      final calls = <int>[];
      final client = _graphClient((id) {
        calls.add(id);
        if (id == 1) return [_link(2, '前传'), _link(3, '续集')];
        if (calls.length == 3) active.complete();
        return response.future;
      });
      final done = expectLater(
        client.fetchRelationGraph(1),
        throwsA(
          isA<AnimeGatewayException>().having(
            (e) => e.code,
            'code',
            AnimeGatewayError.cancelled,
          ),
        ),
      );
      await active.future.timeout(const Duration(seconds: 2));
      client.cancelPending();
      await done.timeout(const Duration(seconds: 2));
      response.complete([_link(4, '续集')]);
      await Future<void>.delayed(Duration.zero);
      expect(calls, [1, 2, 3]);
    });

    test('异常密集的关联数据累计节点超限时报错，避免返回不完整的图', () async {
      final client = _graphClient(
        (id) => [
          if (id == 1) _link(2, '续集'),
          for (var i = 0; i < 2048; i++)
            {'id': id * 2048 + i, 'subject_type': 1},
        ],
      );
      await expectLater(
        client.fetchRelationGraph(1),
        throwsA(
          isA<AnimeGatewayException>().having(
            (e) => e.code,
            'code',
            AnimeGatewayError.tooLarge,
          ),
        ),
      );
    });

    test('超宽分支含根最多 20 请求，未展开节点仍可观看', () async {
      final calls = <int>[];
      final client = _graphClient((id) {
        calls.add(id);
        return [
          if (id == 1)
            for (var i = 2; i <= 25; i++) _link(i, '续集'),
        ];
      });
      final graph = await client.fetchRelationGraph(1);
      expect(calls.length, 20);
      expect(calls.toSet().length, 20);
      expect(graph.watchOrder, List.generate(25, (i) => i + 1));
      expect(graph.truncated, isTrue);
    });

    test('无关联的独立作品只保留根 ID，恰好耗尽预算且无剩余节点不算截断', () async {
      final client = _graphClient(
        (id) => [
          if (id == 1)
            for (var i = 2; i <= 20; i++) _link(i, '续集'),
        ],
      );
      final single = await client.fetchRelationGraph(21);
      expect(single.watchOrder, [21]);
      expect(single.truncated, isFalse);
      expect((await client.fetchRelationGraph(1)).truncated, isFalse);
    });
  });
}
