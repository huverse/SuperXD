part of 'package:superxd/gateway/anime/anime_bangumi_client.dart';

/// [watchOrder] 含根条目。关联接口只给邻居的元数据，根可能不在 [subjects] 中。
/// [successors] 保留分支，统一按前传指向续集。书籍仅作跨媒介入口。
final class AnimeBangumiRelationGraph {
  AnimeBangumiRelationGraph._(
    List<int> order,
    Map<int, AnimeBangumiSubject> nodes,
    Map<int, Set<int>> edges,
    Iterable<AnimeBangumiSubject> books,
    this.truncated,
  ) : watchOrder = List.unmodifiable(order),
      subjects = Map.unmodifiable(nodes),
      successors = Map.unmodifiable({
        for (final entry in edges.entries)
          entry.key: Set<int>.unmodifiable(entry.value),
      }),
      relatedBooks = List.unmodifiable(books);

  final List<int> watchOrder;
  final Map<int, AnimeBangumiSubject> subjects;
  final Map<int, Set<int>> successors;
  final List<AnimeBangumiSubject> relatedBooks;

  /// 触及深度或请求预算且还有节点未展开。
  final bool truncated;
}

Future<AnimeBangumiRelationGraph> _relationGraph(
  int subjectId,
  Future<List<_Json>> Function(int id) fetch,
) async {
  const maxDepth = 12;
  const maxRequests = 20;
  const concurrency = 4;
  // 多份响应可能同时给出大量短记录，单份字节上限不足以约束累计对象数。
  const maxNodes = 4096;
  final subjects = <int, AnimeBangumiSubject>{};
  final books = <int, AnimeBangumiSubject>{};
  final edges = <int, Set<int>>{};
  final distance = {subjectId: 0};
  var frontier = [subjectId];
  var remaining = maxRequests;
  var truncated = false;

  // 根在第 0 层。最后一轮收录第 12 层的邻居，不再为它们发起请求。
  for (var depth = 0; depth < maxDepth && frontier.isNotEmpty; depth++) {
    if (remaining == 0) break;
    final next = <int>[];
    if (frontier.length > remaining) truncated = true;
    var start = 0;
    while (start < frontier.length && remaining > 0) {
      final batch = frontier
          .skip(start)
          .take(remaining)
          .take(concurrency)
          .toList();
      start += batch.length;
      remaining -= batch.length;
      // 按发现顺序合并，同层请求的完成时序不会改变遍历结果。
      final rows = await Future.wait(batch.map(fetch));
      for (final (index, id) in batch.indexed) {
        for (final row in rows[index]) {
          final other = _int(row['id']);
          if (other <= 0 || id == other) continue;
          final type = _int(row['subject_type'] ?? row['type'] ?? 2);
          if (type == 1) {
            books.putIfAbsent(other, () => _subject(row));
          } else if (type == 2) {
            final direction = switch (_text(row['relation']).toLowerCase()) {
              '前传' || '前傳' || '前作' || 'prequel' => -1,
              '续集' || '續集' || '续作' || '續作' || 'sequel' => 1,
              _ => 0,
            };
            if (direction == 0) continue;
            final (from, to) = direction < 0 ? (other, id) : (id, other);
            (edges[from] ??= {}).add(to);
            subjects.putIfAbsent(other, () => _subject(row));
            if (distance.containsKey(other)) continue;
            distance[other] = distance[id]! + direction;
            next.add(other);
          }
          if (distance.length + books.length > maxNodes) {
            throw const AnimeGatewayException(AnimeGatewayError.tooLarge);
          }
        }
      }
    }
    frontier = next;
  }

  return AnimeBangumiRelationGraph._(
    _watchOrder(edges, distance),
    subjects,
    edges,
    books.values,
    truncated || frontier.isNotEmpty,
  );
}

// 有多条路径时先满足前传关系，同级按相对根的距离和 ID 排序。
// 上游出现闭环而无入度为零的节点时，仍按同一优先级取一点打破环。
List<int> _watchOrder(Map<int, Set<int>> edges, Map<int, int> distance) {
  int compare(int a, int b) {
    final byDistance = distance[a]!.compareTo(distance[b]!);
    return byDistance == 0 ? a.compareTo(b) : byDistance;
  }

  final incoming = <int, int>{};
  for (final targets in edges.values) {
    for (final id in targets) {
      incoming[id] = (incoming[id] ?? 0) + 1;
    }
  }
  final pending = SplayTreeSet<int>.of(distance.keys, compare);
  final ready = SplayTreeSet<int>.of(
    distance.keys.where((id) => !incoming.containsKey(id)),
    compare,
  );
  final order = <int>[];
  while (pending.isNotEmpty) {
    final id = ready.isEmpty ? pending.first : ready.first;
    ready.remove(id);
    pending.remove(id);
    order.add(id);
    for (final target in edges[id] ?? const <int>{}) {
      final count = incoming[target]! - 1;
      incoming[target] = count;
      if (count == 0 && pending.contains(target)) ready.add(target);
    }
  }
  return order;
}
