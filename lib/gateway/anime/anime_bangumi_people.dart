part of 'package:superxd/gateway/anime/anime_bangumi_client.dart';

int _idFromRow(_Json row) {
  final value = _int(row['id']);
  return value > 0 ? value : throw _badResponse;
}

String _personNameCn(_Json row) => _first([
  row['name_cn'],
  row['nameCN'],
  for (final field in _maps(row['infobox']))
    if (field['key'] == '简体中文名' || field['key'] == '中文名')
      ..._labels(field['values'] ?? field['value']),
]);

final class AnimeBangumiActor {
  AnimeBangumiActor._(_Json row)
    : id = _int(row['id']),
      name = _text(row['name']),
      nameCn = _personNameCn(row),
      image = _image(row);

  final int id;
  final String name;
  final String nameCn;
  final String image;
}

final class AnimeBangumiCharacter {
  AnimeBangumiCharacter._(
    _Json row,
    this.relation,
    Iterable<AnimeBangumiActor> cast,
  ) : id = _int(row['id']),
      name = _text(row['name']),
      nameCn = _personNameCn(row),
      image = _image(row),
      summary = _text(row['summary']),
      actors = List.unmodifiable(cast);

  final int id;
  final String name;
  final String nameCn;
  final String image;
  final String summary;
  final String relation;
  final List<AnimeBangumiActor> actors;
}

final class AnimeBangumiStaff {
  AnimeBangumiStaff._(_Json row, List<String> roles)
    : id = _int(row['id']),
      name = _text(row['name']),
      nameCn = _personNameCn(row),
      image = _image(row),
      positions = List.unmodifiable(roles);

  final int id;
  final String name;
  final String nameCn;
  final String image;
  final List<String> positions;
}

// 同一人可能有多个岗位或声优。先按 ID 合并，同一优先级保持接口顺序。
Map<int, List<_Json>> _peopleById(List<_Json> rows) {
  final groups = <int, List<_Json>>{};
  for (final row in rows) {
    (groups[_idFromRow(row)] ??= []).add(row);
  }
  return groups;
}

const _roleOrder = ['主角', '配角', '客串'];
const _staffOrder = [
  '原作',
  '总导演',
  '导演',
  '副导演',
  '系列构成',
  '脚本',
  '人物设定',
  '角色设计',
  '总作画监督',
  '作画监督',
  '美术监督',
  '摄影监督',
  '音乐',
  '音响监督',
  '动画制作',
  '制作',
];

int _priority(String role, List<String> order) {
  final index = order.indexOf(role);
  return index < 0 ? order.length : index;
}

List<T> _people<T>(
  List<_Json> rows,
  List<String> order,
  T Function(List<_Json> group, List<String> roles) build,
) {
  final buckets = List.generate(order.length + 1, (_) => <T>[]);
  for (final group in _peopleById(rows).values) {
    final roles = {
      for (final row in group) _text(row['relation'] ?? row['staff']),
    }..remove('');
    final positions = [
      for (final role in order)
        if (roles.remove(role)) role,
      ...roles,
    ];
    final primary = _priority(positions.firstOrNull ?? '', order);
    buckets[primary].add(build(group, positions));
  }
  return List.unmodifiable(buckets.expand((bucket) => bucket));
}

AnimeBangumiCharacter _cast(List<_Json> group, List<String> roles) {
  final actors = <int, AnimeBangumiActor>{};
  for (final row in group) {
    for (final actor in _maps(row['actors'])) {
      final id = _int(actor['id']);
      if (id > 0) actors.putIfAbsent(id, () => AnimeBangumiActor._(actor));
    }
  }
  return AnimeBangumiCharacter._(
    group.first,
    roles.firstOrNull ?? '',
    actors.values,
  );
}

AnimeBangumiCharacter _character(_Json row) {
  if (_int(row['id']) <= 0) throw _badResponse;
  return _cast([row], [_text(row['relation'])]);
}

List<AnimeBangumiCharacter> _characters(List<_Json> rows) =>
    _people(rows, _roleOrder, _cast);

List<AnimeBangumiStaff> _staff(List<_Json> rows) => _people(
  rows,
  _staffOrder,
  (group, roles) => AnimeBangumiStaff._(group.first, roles),
);

/// 条目吐槽用 comment、updatedAt，角色与章节用 content、createdAt。
/// p1 只有一级楼中楼，回复本身不再递归。
final class AnimeBangumiComment {
  AnimeBangumiComment._(_Json row, _Json user, this.replies)
    : id = row['id'] == null ? null : _idFromRow(row),
      content = _first([row['content'], row['comment']]),
      userId = _int(user['id'] ?? row['creatorID']),
      nickname = _first([user['nickname'], user['username']]),
      avatar = _text(_map(user['avatar'])['medium']),
      rate = _int(row['rate']),
      timestamp = _int(row['createdAt'] ?? row['updatedAt']) {
    if (id == null && content.isEmpty) throw _badResponse;
  }

  /// 兼容仅有用户与正文的吐槽，保持编号缺失，不拿用户 ID 代替。
  final int? id;
  final String content;
  final int userId;
  final String nickname;
  final String avatar;
  final int rate;

  /// UTC Unix 秒。上游未提供时为零。
  final int timestamp;
  final List<AnimeBangumiComment> replies;
}

List<AnimeBangumiComment> _comments(List<_Json> rows, {bool replies = true}) =>
    List.unmodifiable([
      for (final row in rows)
        AnimeBangumiComment._(
          row,
          _map(row['user'] ?? row['creator']),
          replies && row['replies'] != null
              ? _comments(_rows(row['replies']), replies: false)
              : const [],
        ),
    ]);

enum AnimeBangumiEpisodeKind {
  normal,
  sp,
  ova,
  op,
  ed,
  preview,
  mad,
  movie,
  recap,
  other,
}

final class AnimeBangumiEpisode {
  AnimeBangumiEpisode._(_Json row)
    : id = _int(row['id']),
      type = switch (row['type']) {
        int n => n,
        String s => int.tryParse(s, radix: 10) ?? -1,
        _ => -1,
      },
      sort = _number(row['sort']) ?? 0,
      ep = _number(row['ep']),
      // 只接收明确的正整数季号。标题、日期和集序均不能证明季归属。
      seasonNumber = switch (_int(row['season_number'] ?? row['season'])) {
        final n when n > 0 && n <= 0x7fffffff => n,
        _ => null,
      },
      name = _text(row['name']),
      nameCn = _first([row['name_cn'], row['nameCN']]),
      airdate = _text(row['airdate']),
      duration = _text(row['duration']),
      description = _text(row['desc']),
      commentCount = _int(row['comment']);

  final int id;
  final int type;
  final double sort;
  final double? ep;
  final int? seasonNumber;
  final String name;
  final String nameCn;
  final String airdate;
  final String duration;
  final String description;
  final int commentCount;

  static double? _number(Object? value) =>
      value is num && value.isFinite ? value.toDouble() : null;

  // v0 没有独立的 OVA 数值。只识别标题明确标出的 OVA，保留原始 type。
  static final _ova = RegExp(
    r'^\s*[【\[(]?OVA(?![A-Za-z])',
    caseSensitive: false,
  );
  static final _movie = RegExp(
    r'^\s*[【\[(]?(剧场版|劇場版|Movie(?![A-Za-z]))',
    caseSensitive: false,
  );
  static final _recap = RegExp(
    r'^\s*[【\[(]?(总集篇|總集篇|総集編|Recap(?![A-Za-z]))',
    caseSensitive: false,
  );

  AnimeBangumiEpisodeKind get kind => switch (type) {
    2 => AnimeBangumiEpisodeKind.op,
    3 => AnimeBangumiEpisodeKind.ed,
    4 => AnimeBangumiEpisodeKind.preview,
    5 => AnimeBangumiEpisodeKind.mad,
    _ when _ova.hasMatch(name) || _ova.hasMatch(nameCn) =>
      AnimeBangumiEpisodeKind.ova,
    _ when _movie.hasMatch(name) || _movie.hasMatch(nameCn) =>
      AnimeBangumiEpisodeKind.movie,
    _ when _recap.hasMatch(name) || _recap.hasMatch(nameCn) =>
      AnimeBangumiEpisodeKind.recap,
    0 => AnimeBangumiEpisodeKind.normal,
    1 => AnimeBangumiEpisodeKind.sp,
    _ => AnimeBangumiEpisodeKind.other,
  };
}

List<AnimeBangumiEpisode> _episodes(List<_Json> rows) {
  final seen = <int>{};
  return List.unmodifiable([
    for (final row in rows)
      if (seen.add(_idFromRow(row))) AnimeBangumiEpisode._(row),
  ]);
}
