import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:superxd/domain/anime_catalog.dart';
import 'package:superxd/domain/anime_models.dart' show AnimeSettings;
import 'package:superxd/domain/campus_clock.dart'
    show clockMinutes, campusInstant, formatCampusDate;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';

export 'package:superxd/domain/anime_catalog.dart';
export 'package:superxd/gateway/anime/anime_gateway_http.dart'
    show AnimeGatewayError, AnimeGatewayException;

part 'package:superxd/gateway/anime/anime_bangumi_graph.dart';
part 'package:superxd/gateway/anime/anime_bangumi_people.dart';

typedef _Json = Map<String, dynamic>;

const _badResponse = AnimeGatewayException(AnimeGatewayError.invalidResponse);
const _badInput = AnimeGatewayException(AnimeGatewayError.invalidInput);

_Json _map(Object? value) => value is _Json ? value : const {};
List<_Json> _maps(Object? value) =>
    value is List<Object?> ? value.whereType<_Json>().toList() : const [];
String _text(Object? value) => value is String ? value.trim() : '';
int _int(Object? value) => switch (value) {
  int n => n,
  String s => int.tryParse(s, radix: 10) ?? 0,
  _ => 0,
};

String _first(Iterable<Object?> values) {
  for (final value in values) {
    final text = _text(value);
    if (text.isNotEmpty) return text;
  }
  return '';
}

String _image(_Json row) {
  final images = _map(row['images']);
  return _first([
    images['large'],
    images['common'],
    images['medium'],
    images['small'],
    images['grid'],
    row['image'],
  ]);
}

final class AnimeBangumiSubject {
  const AnimeBangumiSubject._({
    required this.id,
    required this.type,
    required this.name,
    required this.nameCn,
    required this.summary,
    required this.image,
    required this.coverMediumUrl,
    required this.coverLargeUrl,
    required this.tagCounts,
    required this.metaTags,
    required this.tags,
    required this.aliases,
    required this.date,
    required this.weekday,
    required this.airTime,
    required this.rank,
    required this.score,
    required this.votes,
    required this.ratingCounts,
    required this.relation,
    required this.episodes,
    required this.nsfw,
  });

  final int id;
  final int type;
  final String name;
  final String nameCn;
  final String summary;
  final String image;
  final String coverMediumUrl;
  final String coverLargeUrl;
  final Map<String, int> tagCounts;
  final List<String> metaTags;
  final List<String> tags;
  final List<String> aliases;
  final String date;

  /// 1 为星期一，7 为星期日。上游未给放送日且日期不可用时为 0。
  final int weekday;

  /// 上游未给出明确的放送钟点时保持为空，首播日期的零点不能当作更新时间。
  final String? airTime;
  final int rank;
  final double score;
  final int votes;

  /// 从 1 分到 10 分的票数。
  final List<int> ratingCounts;
  final String relation;
  final int episodes;
  final bool nsfw;
  String get title => nameCn.isEmpty ? name : nameCn;
}

int _weekday(Object? explicit, String date) {
  final day = _int(_map(explicit)['id'] ?? explicit);
  if (day >= 1 && day <= 7) return day;
  final parsed = DateTime.tryParse('${date}T00:00:00Z');
  return parsed != null && parsed.toIso8601String().startsWith(date)
      ? parsed.weekday
      : 0;
}

Iterable<String> _labels(Object? values) sync* {
  for (final raw in values is List<Object?> ? values : [values]) {
    final row = _map(raw);
    final name = _first([row['name'], row['v'], raw]);
    if (name.isNotEmpty) yield name;
  }
}

bool _validSubject(_Json row) {
  final id = _int(row['id']);
  final type = _int(
    row['subject_type'] ?? (row.containsKey('type') ? row['type'] : 2),
  );
  return id > 0 &&
      id <= 0x7fffffff &&
      type >= 1 &&
      type <= 6 &&
      (!row.containsKey('nsfw') || row['nsfw'] is bool);
}

AnimeBangumiSubject _subject(_Json row, {int? weekday, _Json? entry}) {
  final id = _int(row['id']);
  final airtime = _map(row['airtime']);
  final time = _first([
    _map(entry?['airtime'])['time'],
    entry?['air_time'],
    airtime['time'],
    row['air_time'],
  ]);
  final date = _first([row['date'], airtime['date'], row['air_date']]);
  final rating = _map(row['rating']);
  final counts = rating['count'];
  final distribution = List<int>.generate(10, (i) {
    final index = counts is List<Object?> && counts.length == 11 ? i + 1 : i;
    final value = counts is List<Object?> && index < counts.length
        ? counts[index]
        : _map(counts)['${i + 1}'];
    final n = _int(value);
    return n > 0 ? n : 0;
  });
  final score = rating['score'];
  final points = score is num
      ? score.toDouble()
      : double.tryParse(_text(score));
  final votes = _int(rating['total']);
  final images = _map(row['images']);
  final metadata = _labels(row['metaTags'] ?? row['meta_tags']).toSet();
  final tagCounts = <String, int>{};
  for (final tag in _maps(row['tags'])) {
    final name = _text(tag['name']);
    final count = _int(tag['count']);
    if (name.isNotEmpty && count > (tagCounts[name] ?? 0)) {
      tagCounts[name] = count;
    }
  }
  return AnimeBangumiSubject._(
    id: id,
    type: _int(row['subject_type'] ?? row['type'] ?? 2),
    name: _text(row['name']),
    nameCn: _first([row['name_cn'], row['nameCN']]),
    summary: _text(row['summary']),
    image: _image(row),
    coverMediumUrl: _first([
      images['medium'],
      images['common'],
      images['small'],
      images['grid'],
    ]),
    coverLargeUrl: _first([images['large'], images['common'], row['image']]),
    tagCounts: Map.unmodifiable(tagCounts),
    metaTags: List.unmodifiable(metadata),
    tags: List.unmodifiable({..._labels(row['tags']), ...metadata}),
    aliases: List.unmodifiable({
      ..._labels(row['aliases']),
      for (final field in _maps(row['infobox']))
        if (field['key'] == '别名') ..._labels(field['values'] ?? field['value']),
    }),
    date: date,
    airTime: clockMinutes(time) == null ? null : time.padLeft(5, '0'),
    weekday:
        weekday ??
        _weekday(
          airtime['weekday'] ?? row['air_weekday'] ?? row['weekday'],
          date,
        ),
    rank: _int(rating['rank'] ?? row['rank']),
    score: points != null && points >= 0 && points <= 10 ? points : 0,
    votes: votes > 0 ? votes : distribution.fold<int>(0, (a, b) => a + b),
    ratingCounts: List.unmodifiable(distribution),
    relation: _text(row['relation']),
    episodes: _int(row['eps'] ?? row['total_episodes'] ?? row['totalEpisodes']),
    nsfw: row['nsfw'] == true,
  );
}

// 仅在容许缺行的目录列表内隔离畸形条目。分集同步等身份敏感操作继续严格校验。
AnimeBangumiSubject? _catalogEntry(Object? raw, {int? weekday}) {
  final row = _map(raw);
  final data = _map(row.containsKey('subject') ? row['subject'] : row);
  if (!_validSubject(data)) return null;
  return _subject(data, weekday: weekday, entry: row);
}

bool _matches(AnimeBangumiSubject item, AnimeBangumiSearchQuery query) {
  if (query.tags.isNotEmpty && !item.tags.toSet().containsAll(query.tags)) {
    return false;
  }
  if (query.keyword.isNotEmpty) {
    final names = [
      item.name,
      item.nameCn,
      ...item.aliases,
    ].join(' ').toLowerCase();
    if (!query.keyword
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .every(names.contains)) {
      return false;
    }
  }
  if (query.airDate.isNotEmpty) {
    final date = item.date;
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date) ||
        DateTime.tryParse('${date}T00:00:00Z')
                ?.toIso8601String()
                .startsWith(date) !=
            true) {
      return false;
    }
    for (final bound in query.airDate) {
      final matches = switch (bound.substring(0, 2)) {
        '>=' => date.compareTo(bound.substring(2)) >= 0,
        '<=' => date.compareTo(bound.substring(2)) <= 0,
        _ => date.compareTo(bound.substring(1)) < 0,
      };
      if (!matches) return false;
    }
  }
  bool within(num value, List<String> bounds) =>
      bounds.isEmpty ||
      value > 0 &&
          bounds.every((bound) {
            final endpoint = num.parse(bound.substring(2));
            return bound.startsWith('>=')
                ? value >= endpoint
                : value <= endpoint;
          });
  return within(item.rank, query.rank) && within(item.score, query.score);
}

/// 翻页使用上游原始条数，不能用去重和筛选后的列表长度推算偏移。
final class AnimeBangumiPage<T> extends UnmodifiableListView<T> {
  AnimeBangumiPage._(
    super.items,
    this.rawCount,
    this.total,
    int offset,
    int limit, {
    this.source = AnimeCatalogSource.api,
  }) : nextOffset = offset + rawCount,
       hasMore =
           rawCount > 0 &&
           (total == null ? rawCount >= limit : offset + rawCount < total);

  final AnimeCatalogSource source;
  final int rawCount;
  final int? total;
  final int nextOffset;
  final bool hasMore;
}

List<Object?> _rawRows(Object? payload) {
  final object = _map(payload);
  final values = payload is List<Object?>
      ? payload
      : object['data'] ?? object['list'];
  if (values is! List<Object?>) throw _badResponse;
  return values;
}

List<_Json> _rows(Object? payload) {
  final values = _rawRows(payload);
  final rows = _maps(values);
  if (rows.length != values.length) throw _badResponse;
  return rows;
}

Map<String, String> _page(int limit, int offset) {
  if (limit <= 0 || limit > 100 || offset < 0) throw _badInput;
  return {'limit': '$limit', 'offset': '$offset'};
}

int _id(int value) => value > 0 ? value : throw _badInput;

// [人工决策-2026-12-24 21:00:00] 公开目录可经自选、第一方边缘和内置镜像回退。
// 仅官方模式不走镜像。镜像一律不带认证，账号授权与同步始终由独立客户端直连。
const _edgeMirror = String.fromEnvironment('SUPERXD_ANIME_BANGUMI_MIRROR');
const _next = 'https://next.bgm.tv';
const _api = 'https://api.bgm.tv';
const _publicMirror = 'https://api.bgmapi.com';

// p1 趋势和 v0 搜索虽都能提供推荐，偏移、健康证据与支持范围互不通用。
enum _Operation {
  trending, recommended, search, subject, character, characters, staff, relations, episodes,
  subjectComments, characterComments, episodeComments, calendar;

  bool supports(bool p1) => switch (this) {
    trending || subjectComments || characterComments || episodeComments => p1,
    recommended || search || characters || staff || relations || episodes => !p1,
    subject || character || calendar => true,
  };

  _Operation forEndpoint(_Endpoint site) =>
      this == trending && !site.p1 ? recommended : this;
}

final class _Endpoint {
  const _Endpoint(this.id, this.label, this.base);

  final String id, label, base;
  String get host => Uri.parse(base).host;
  bool get mirror => id != BangumiCandidate.next && id != BangumiCandidate.api;
  // 自选、编译期镜像均没有 p1 证明。即使出站主机重合，也只按声明的身份授权。
  bool get p1 => base == _next;
}

final class _Route {
  const _Route(this.endpoint, this.key, this.timeout, {this.cacheOnly = false});

  final _Endpoint endpoint;
  final EndpointRouteKey key;
  final Duration timeout;
  final bool cacheOnly;
  AnimeCatalogSource get source => endpoint.p1 ? AnimeCatalogSource.next :
      endpoint.mirror ? AnimeCatalogSource.mirror : AnimeCatalogSource.api;
}

final class AnimeBangumiClient {
  /// 离线回放可为已有的单站样本补充其他站点的响应。真实传输始终使用 publicOnly。
  @visibleForTesting
  static http.Client Function(http.Client)? wrapReplayClient;

  AnimeBangumiClient({
    http.Client? client,
    AnimeBeforeRequest? onBeforeRequest,
    String? accessToken,
    EndpointRouteHub? routeHub,
    this._workspaceId = 'bangumi',
    String pinnedApiCandidate = '',
    this._hostMode = AnimeBangumiHostMode.auto,
    this._showNsfw = false,
    String mirror = '',
    String userAgent = 'SuperXD/2.0 (https://github.com/huverse/SuperXD)',
    DateTime Function()? now,
    Duration cacheTtl = const Duration(minutes: 10),
  }) : _mirror = validateMirror(mirror),
       _pinned = _validatePin(pinnedApiCandidate),
       _ownsHub = routeHub == null,
       _hub = routeHub ?? EndpointRouteHub(clock: now),
       _now = now ?? DateTime.now,
       _http = AnimeGatewayHttp(
         'AnimeBangumi',
         client: client == null
             ? null
             : wrapReplayClient?.call(client) ?? client,
         onBeforeRequest: onBeforeRequest,
       ),
       _headers = {'Accept': 'application/json', 'User-Agent': userAgent},
       _authorization = accessToken == null || accessToken.trim().isEmpty
           ? null
           : 'Bearer ${accessToken.trim()}',
       _cache = AnimeTtlCache(
         capacity: 128,
         ttl: cacheTtl,
         maxWeight: 16 * 1024 * 1024,
         now: now,
       );

  final AnimeGatewayHttp _http;
  final DateTime Function() _now;
  final Map<String, String> _headers;
  final String? _authorization;
  final AnimeTtlCache<(String, Uri, String?), String> _cache;
  AnimeBangumiHostMode _hostMode;
  bool _showNsfw;
  String _mirror;
  String _pinned;
  final String _workspaceId;
  final EndpointRouteHub _hub;
  final bool _ownsHub;
  final _probing = <Completer<void>>{};
  int _revision = 0, _configuration = 0;
  static const _scope = EndpointScope.animeBangumi;
  static const _catalog = 'catalog';
  static const _probe = Duration(seconds: 6);
  static const _timeout = Duration(seconds: 15);
  static final _edge = _configuredEdge();
  static bool get edgeAvailable => _edge.isNotEmpty;

  // 前台和维护任务共用同一份恢复规则，旧镜像失效时不阻断官方访问。
  static AnimeSettings restoredSettings(AnimeSettings settings) {
    if (settings.bangumiPinnedApiCandidate == BangumiCandidate.edge && !edgeAvailable) {
      settings = settings.copyWith(bangumiPinnedApiCandidate: '');
    }
    try {
      return settings.copyWith(
        bangumiMirror: validateMirror(settings.bangumiMirror),
        bangumiPinnedApiCandidate: settings.bangumiPinnedApiCandidate,
      );
    } on AnimeGatewayException catch (error, stack) {
      campusLog('[Anime] action=restore_mirror errorType=${error.runtimeType}\n$stack');
      return settings.copyWith(bangumiMirror: '');
    }
  }

  static String _configuredEdge() {
    try {
      return validateMirror(_edgeMirror);
    } on AnimeGatewayException catch (error, stack) {
      // 可选构建参数无效时不向该地址发请求，官方目录仍可使用。
      campusLog(
        '[AnimeBangumi] action=configure_edge errorType=${error.code.name}\n$stack',
      );
      return '';
    }
  }

  // [人工决策-2026-12-24 17:20:00] 搜索请求和目录、详情、关联使用同一个本机分级开关。
  bool visible(AnimeBangumiSubject subject) => _showNsfw || !subject.nsfw;

  /// 公开镜像可挂在子路径下，地址长度与设备偏好保持一致。
  static String validateMirror(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return '';
    final uri = animePublicUri(text);
    if (uri == null || uri.hasQuery || const ['wsrv.nl', 'weserv.nl'].any(
        (host) => uri.host == host || uri.host.endsWith('.$host'))) {
      throw _badInput;
    }
    final normalized = uri.toString().replaceFirst(RegExp(r'/+$'), '');
    if (normalized.length > 512) throw _badInput;
    return normalized;
  }

  static String _validatePin(String pin) {
    if (pin.isNotEmpty && !BangumiCandidate.apiIds.contains(pin)) throw _badInput;
    return pin;
  }

  void configure({
    required AnimeBangumiHostMode hostMode,
    required String mirror,
    String pinnedApiCandidate = '',
    bool showNsfw = false,
  }) {
    final next = validateMirror(mirror), pin = _validatePin(pinnedApiCandidate);
    if (_hostMode == hostMode && _mirror == next && _showNsfw == showNsfw && _pinned == pin) return;
    cancelPending();
    _cache.clear();
    if (_mirror != next) _configuration++;
    _revision++;
    _hostMode = hostMode;
    _showNsfw = showNsfw;
    _mirror = next;
    _pinned = pin;
    _hub.onBindingsChanged();
  }

  List<_Endpoint> get _declared => [
    const _Endpoint(BangumiCandidate.next, '官方 next', _next),
    const _Endpoint(BangumiCandidate.api, '官方 API', _api),
    const _Endpoint(BangumiCandidate.builtin, '内置镜像', _publicMirror),
    if (_mirror.isNotEmpty) _Endpoint(BangumiCandidate.custom, '自选镜像', _mirror),
    if (_edge.isNotEmpty) _Endpoint(BangumiCandidate.edge, '编译期镜像', _edge),
  ];

  bool supportsCandidate(String id) => _declared.any((e) => e.id == id);

  bool _enabled(_Endpoint site) => _hostMode != AnimeBangumiHostMode.official || !site.mirror;

  EndpointRouteKey _key(_Endpoint site, _Operation op) => EndpointRouteKey(
    scope: _scope, serviceId: 'bangumi', groupId: _catalog, candidateId: site.id,
    operation: op.forEndpoint(site).name, protocol: site.p1 ? 'p1' : op == _Operation.calendar ? 'legacy' : 'v0',
    workspaceId: _workspaceId, workspaceGeneration: _hub.workspaceGeneration(_scope, _workspaceId),
    networkGeneration: _hub.networkGeneration, configurationRevision: _configuration,
  );

  // 展示用同一份公开条目详情样本。测速与真实目录共用该操作的调度和证据，
  // 不把查到条目理解为已验证评论、搜索或日历。
  EndpointGroupSnapshot get catalogSnapshot {
    const op = _Operation.subject;
    final sites = _declared;
    final current = _routes(op, null).first;
    final readings = _readings(op, sites.where(_enabled).toList(), current.id);
    final times = readings.values.map((r) => r.probedAt).nonNulls.toList()..sort();
    return EndpointGroupSnapshot(
      scope: _scope, serviceId: 'bangumi', groupId: _catalog, label: '公共目录',
      currentKey: _key(current, op), currentCandidateId: current.id,
      selectionOrigin: _pinned == current.id ? EndpointSelectionOrigin.manual : EndpointSelectionOrigin.auto,
      selectionRevision: _revision, lastProbedAt: times.lastOrNull,
      candidates: [
        for (final site in sites)
          readings[site.id] ?? EndpointCandidateSnapshot(candidateId: site.id, label: site.label, host: site.host),
      ],
    );
  }

  Map<String, EndpointCandidateSnapshot> _readings(_Operation op, List<_Endpoint> sites, String current) {
    final readings = <String, EndpointCandidateSnapshot>{};
    for (final p1 in [true, false]) {
      final group = sites.where((s) => s.p1 == p1);
      if (group.isEmpty) continue;
      final snapshot = _hub.snapshot(_key(group.first, op),
          currentCandidateId: group.any((s) => s.id == current) ? current : group.first.id,
          declared: group.map((s) => (s.id, s.label, s.host)));
      for (final row in snapshot.candidates) {
        readings[row.candidateId] = row;
      }
    }
    return readings;
  }

  List<_Endpoint> _routes(_Operation op, AnimeCatalogSource? pageSource) {
    // 趋势首次可降级为 v0 推荐。续页只接受同协议，镜像身份不参与协议判断。
    final available = {
      for (final site in _declared)
        if (_enabled(site) && op.forEndpoint(site).supports(site.p1) &&
            (pageSource == null || site.p1 == (pageSource == AnimeCatalogSource.next)))
          site.id: site,
    };
    // 旧调用方携带个人令牌查询详情时保留原有的官方 p1 默认入口。
    final personal = _authorization != null && (op == _Operation.subject || op == _Operation.character);
    final apiFirst = !personal && _hostMode == AnimeBangumiHostMode.apiFirst;
    final order = <String>{
      if (apiFirst) ...[BangumiCandidate.custom, BangumiCandidate.api],
      BangumiCandidate.next, BangumiCandidate.api, BangumiCandidate.custom,
      BangumiCandidate.edge, BangumiCandidate.builtin,
    };
    final sites = [for (final id in order) ?available[id]];
    final readings = _readings(op, sites, sites.first.id);
    bool mainland(_Endpoint site) {
      if (_hostMode != AnimeBangumiHostMode.mainlandFirst || !site.mirror) return false;
      // 历史大陆证据仅覆盖内置镜像 v0 公开条目查询。其它接口需本次同组成功。
      if (op == _Operation.subject && site.id == BangumiCandidate.builtin) return true;
      final sample = readings[site.id]!;
      return !sample.isStale(_now()) && sample.status == EndpointHealthStatus.available &&
          sample.evidence == EndpointEvidenceLevel.contentVerified;
    }
    final ranked = <_Endpoint>{
      ?available[_pinned],
      ...sites.where(mainland),
      ...sites,
    }.toList();
    // 手选和协议顺序优先。只有同操作同协议的有效读数可触发健康排序。
    for (final p1 in [true, false]) {
      final group = ranked.where((s) => s.p1 == p1 && s.id != _pinned);
      if (group.length < 2) continue;
      final first = group.first, active = readings[first.id]!;
      final best = group.where((s) => readings[s.id]!.isRecommended).firstOrNull;
      if (best == null || best == first || active.isStale(_now()) ||
          !active.failureClass.transient && (active.status != EndpointHealthStatus.available ||
              !EndpointRouteHub.faster(active.rttMs!, readings[best.id]!.rttMs!))) {
        continue;
      }
      ranked.remove(best);
      ranked.insert(ranked.indexOf(first), best);
    }
    final unique = <String>{};
    return ranked.where((site) => unique.add(site.base)).toList();
  }

  EndpointObservation _failure(AnimeGatewayException error) {
    if (error.failureClass == EndpointFailureClass.cancelled) {
      return const EndpointObservation(failureClass: EndpointFailureClass.cancelled);
    }
    return EndpointObservation(
      statusCode: error.statusCode, failureClass: error.failureClass,
      retryAfter: error.statusCode == 429 ? _hub.retryAt(error.retryAfter) : null,
    );
  }

  Future<void> probeCatalogCandidate(String candidateId, Future<void> cancel) async {
    final site = _declared.where((s) => s.id == candidateId).firstOrNull;
    if (site == null || !_enabled(site)) return;
    final generation = _http.generation;
    final key = _key(site, _Operation.subject);
    final progress = EndpointProbeProgress();
    final stop = Completer<void>();
    _probing.add(stop);
    void abort(Object? _) {
      if (!stop.isCompleted) stop.complete();
    }
    final subscription = cancel.asStream().listen(abort, onError: abort);
    try {
      await _hub.probe(key, host: site.host, budget: _probe, cancel: stop.future, progress: progress,
          run: (remaining, signal) async {
        try {
          _http.checkGeneration(generation);
          await _read(_Route(site, key, remaining), 'probe', '/${key.protocol}/subjects/8',
              (data) => _parseSubject(data, 8), cancel: signal, progress: progress);
          return const EndpointObservation(statusCode: 200, evidence: EndpointEvidenceLevel.contentVerified);
        } on AnimeGatewayException catch (error, stack) {
          if (error.code != AnimeGatewayError.cancelled) {
            campusLog('[AnimeBangumi] action=probe errorType=${error.failureClass.name}\n$stack');
          }
          return _failure(error);
        }
      });
    } finally {
      _probing.remove(stop);
      await subscription.cancel();
    }
  }

  /// 同协议可用的原文缓存先查完。未命中才借用半开资格，且每次派发前和每跳都重新核对策略。
  Future<T> _select<T extends Object>(
    _Operation op,
    Future<T?> Function(_Route) fetch, {
    AnimeCatalogSource? pageSource,
    Duration? budget,
  }) async {
    final generation = _http.generation;
    final sites = _routes(op, pageSource);
    final elapsed = Stopwatch()..start();
    final keys = [for (final site in sites) _key(site, op)];
    for (final (i, site) in sites.indexed) {
      final hit = await fetch(_Route(site, keys[i], Duration.zero, cacheOnly: true));
      _http.checkGeneration(generation);
      if (hit != null) return hit;
    }
    AnimeGatewayException? failure;
    for (final (index, site) in sites.indexed) {
      final key = keys[index];
      final last = index == sites.length - 1;
      final remaining = budget == null ? _timeout : budget - elapsed.elapsed;
      if (remaining <= Duration.zero) throw const AnimeGatewayException(AnimeGatewayError.timeout);
      if (_hub.networkGeneration != key.networkGeneration) {
        throw const AnimeGatewayException(AnimeGatewayError.cancelled);
      }
      if (!_hub.tryBegin(key)) {
        final row = _hub.snapshot(key).candidates.where((c) => c.candidateId == site.id).firstOrNull;
        if (row?.failureClass == EndpointFailureClass.rateLimited) {
          throw AnimeGatewayException(AnimeGatewayError.rateLimited, statusCode: 429,
              retryAfter: row?.retryAfter?.difference(_now()));
        }
        continue;
      }
      final cap = last ? _timeout : _probe;
      final route = _Route(site, key, remaining < cap ? remaining : cap);
      final watch = Stopwatch()..start();
      try {
        final result = await fetch(route);
        _http.checkGeneration(generation);
        _hub.record(key, rttMs: watch.elapsedMilliseconds, label: site.label, host: site.host,
            statusCode: 200, evidence: EndpointEvidenceLevel.contentVerified);
        return result!;
      } on AnimeGatewayException catch (error, stack) {
        final observation = _failure(error);
        _hub.record(key, rttMs: watch.elapsedMilliseconds, label: site.label, host: site.host,
            failureClass: observation.failureClass, statusCode: observation.statusCode, retryAfter: observation.retryAfter);
        _http.checkGeneration(generation);
        if (last || !observation.failureClass.transient) rethrow;
        failure = error;
        campusLog('[AnimeBangumi] action=fallback source=${route.source.name} errorType=${error.code.name}\n$stack');
      }
    }
    throw failure ?? const AnimeGatewayException(AnimeGatewayError.network);
  }

  void close() {
    _cache.clear();
    cancelPending();
    _http.close();
    if (_ownsHub) _hub.dispose();
  }

  void cancelPending() {
    _http.cancelPending();
    for (final stop in _probing) {
      if (!stop.isCompleted) stop.complete();
    }
  }

  void cancelAutomatic() => _http.cancelAutomatic();

  // 只缓存通过结构校验的原文，按 UTF-16 大小估重。同址自选与官方请求也按身份隔离。
  Future<T?> _read<T>(
    _Route route,
    String action,
    String path,
    T Function(Object? data) parse, {
    Map<String, String>? params,
    Map<String, Object>? body,
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
    EndpointProbeProgress? progress,
  }) async {
    final generation = _http.generation;
    _http.checkGeneration(generation);
    final uri = Uri.parse('${route.endpoint.base}$path')
        .replace(queryParameters: params);
    final encoded = body == null ? null : jsonEncode(body);
    final key = (route.endpoint.id, uri, encoded);
    final hit = route.cacheOnly && !refresh ? _cache.get(key) : null;
    if (route.cacheOnly && hit == null) return null;
    if (hit != null && cancel != null) await _checkCachedCancellation(cancel);
    final raw =
        hit ??
        await _http.send(
          encoded == null ? 'GET' : 'POST',
          uri,
          action: action,
          body: encoded,
          cancel: cancel,
          allowed: allowed,
          timeout: route.timeout,
          onHeaders: (head, delay) {
            progress?.received(head.statusCode, challenge: animeChallengeHeader(head.headers),
                retryAfter: head.statusCode == 429 ? _hub.retryAt(delay) : null);
            if (head.statusCode > 200 && head.statusCode < 300) {
              throw AnimeGatewayException(AnimeGatewayError.invalidResponse, statusCode: head.statusCode);
            }
          },
          beforeSend: (target, method) {
            // 每跳只允许同源、同方法、同接口和查询的规范化跳转，重新生成公开头。
            if (!_enabled(route.endpoint) || target.origin != uri.origin ||
                method != (encoded == null ? 'GET' : 'POST') || target.query != uri.query ||
                target.path != uri.path && target.path != '${uri.path}/') {
              throw const AnimeGatewayException(AnimeGatewayError.http, failureClass: EndpointFailureClass.policyDenied);
            }
            progress?.sending();
            return {
              ..._headers,
              if (!route.endpoint.mirror && progress == null) 'Authorization': ?_authorization,
              if (encoded != null) 'Content-Type': 'application/json; charset=utf-8',
            };
          },
        );
    _http.checkGeneration(generation);
    try {
      final result = parse(jsonDecode(raw));
      if (hit == null && progress == null) {
        _cache.put(key, raw, weight: (raw.length + (encoded?.length ?? 0)) * 2);
      }
      return result;
    } on FormatException {
      throw _badResponse;
    }
  }

  static Future<void> _checkCachedCancellation(Future<void> cancel) async {
    var stopped = false;
    unawaited(
      cancel.then<void>(
        (_) {
          stopped = true;
        },
        onError: (Object _) {
          stopped = true;
        },
      ),
    );
    await Future<void>.value();
    if (stopped) throw const AnimeGatewayException(AnimeGatewayError.cancelled);
  }

  Future<AnimeBangumiPage<AnimeBangumiSubject>> _subjects({
    required int limit,
    required int offset,
    required Set<int> excludeIds,
    AnimeCatalogSource? pageSource,
    AnimeBangumiSearchQuery? query,
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
    Duration? budget,
  }) async {
    final params = _page(limit, offset);
    final weekdays = query?.weekdays ?? const <int>[];
    final seen = <int>{};
    bool include(AnimeBangumiSubject subject) =>
        subject.type == 2 &&
        visible(subject) &&
        !excludeIds.contains(subject.id) &&
        (weekdays.isEmpty || weekdays.contains(subject.weekday)) &&
        seen.add(subject.id);

    // v0 没有 ID 过滤器。查详情后逐一核对同时指定的条件，缺少判定依据时不命中。
    if (query?.id case final id?) {
      if (offset > 0) {
        return AnimeBangumiPage._(
          [],
          0,
          1,
          offset,
          limit,
          source: AnimeCatalogSource.next,
        );
      }
      final (item, source) = await _subjectDetail(
        id,
        refresh: refresh,
        cancel: cancel,
        allowed: allowed,
      );
      return AnimeBangumiPage._(
        [if (include(item) && _matches(item, query!)) item],
        1,
        1,
        offset,
        limit,
        source: source,
      );
    }
    return _select(
      query == null ? _Operation.trending : _Operation.search,
      (route) {
        final trending = route.endpoint.p1;
        return _read(
          route,
          trending ? 'trending' : 'search',
          trending ? '/p1/trending/subjects' : '/v0/search/subjects',
          (data) {
            final rows = _rawRows(data);
            final total = _map(data)['total'];
            final items = <AnimeBangumiSubject>[];
            var valid = 0;
            for (final row in rows) {
              final item = _catalogEntry(row);
              if (item == null) continue;
              valid++;
              if (include(item)) items.add(item);
            }
            if (rows.isNotEmpty && valid == 0) throw _badResponse;
            return AnimeBangumiPage._(
              items,
              rows.length,
              total is int && total >= 0 ? total : null,
              offset,
              limit,
              source: route.source,
            );
          },
          params: trending ? {...params, 'type': '2'} : params,
          body: trending
              ? null
              : (query ?? _recent()).toBody(showNsfw: _showNsfw),
          refresh: refresh,
          cancel: cancel,
          allowed: allowed,
        );
      },
      pageSource: pageSource,
      budget: budget,
    );
  }

  Future<AnimeBangumiPage<AnimeBangumiSubject>> searchSubjects(
    AnimeBangumiSearchQuery query, {
    int limit = 20,
    int offset = 0,
    Set<int> excludeIds = const {},
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
  }) => _subjects(
    query: query,
    limit: limit,
    offset: offset,
    excludeIds: excludeIds,
    refresh: refresh,
    cancel: cancel,
    allowed: allowed,
  );

  // 热门替代页只搜最近半年已开播的动画，按校园日界截断，月末向前钳位。
  AnimeBangumiSearchQuery _recent() {
    final today = campusInstant(_now());
    final last = DateTime.utc(today.year, today.month - 5, 0);
    final first = DateTime.utc(
      last.year,
      last.month,
      today.day.clamp(1, last.day),
    );
    return AnimeBangumiSearchQuery.structured(
      date: '${formatCampusDate(first)}..${formatCampusDate(today)}',
    );
  }

  Future<AnimeBangumiPage<AnimeBangumiSubject>> fetchTrending({
    int limit = 24,
    int offset = 0,
    Set<int> excludeIds = const {},
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
    AnimeCatalogSource? source,
  }) {
    return _subjects(
      limit: limit,
      offset: offset,
      excludeIds: excludeIds,
      refresh: refresh,
      cancel: cancel,
      allowed: allowed,
      pageSource: offset > 0 ? source : null,
    );
  }

  /// 换一批时传上一页的 nextOffset，并把已展示的 ID 放入 excludeIds。
  Future<AnimeBangumiPage<AnimeBangumiSubject>> fetchByTag(
    String tag, {
    int limit = 24,
    int offset = 0,
    String sort = 'heat',
    Set<int> excludeIds = const {},
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
  }) => searchSubjects(
    AnimeBangumiSearchQuery.byTag(tag, sort: sort),
    limit: limit,
    offset: offset,
    excludeIds: excludeIds,
    refresh: refresh,
    cancel: cancel,
    allowed: allowed,
  );

  Future<AnimeCatalogCalendar<AnimeBangumiSubject>> fetchCurrentCalendar({
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
  }) => _select(
    _Operation.calendar,
    (route) => _read(
      route,
      'calendar',
      route.endpoint.p1 ? '/p1/calendar' : '/calendar',
      (payload) => _calendar(payload, route.source),
      refresh: refresh,
      cancel: cancel,
      allowed: allowed,
    ),
  );

  AnimeCatalogCalendar<AnimeBangumiSubject> _calendar(
    Object? payload,
    AnimeCatalogSource source,
  ) {
    final data = _map(payload)['data'] ?? payload;
    final week = _emptyWeek();
    final seen = <(int, int)>{};
    var malformed = false;
    var valid = false;
    void add(int day, Object? entries) {
      if (day < 1 || day > 7 || entries is! List<Object?>) {
        malformed = true;
        return;
      }
      for (final row in entries) {
        final item = _catalogEntry(row, weekday: day);
        if (item == null) {
          malformed = true;
          continue;
        }
        valid = true;
        if (item.type == 2 && visible(item) && seen.add((day, item.id))) {
          week[day]!.add(item);
        }
      }
    }

    if (source == AnimeCatalogSource.next) {
      final days = _map(data);
      if (!week.keys.any((day) => days.containsKey('$day'))) throw _badResponse;
      for (final day in week.keys) {
        if (days.containsKey('$day')) add(day, days['$day']);
      }
    } else {
      if (data is! List<Object?>) throw _badResponse;
      for (final raw in data) {
        final row = _map(raw);
        add(_int(_map(row['weekday'])['id']), row['items']);
      }
    }
    if (malformed && !valid) throw _badResponse;
    return AnimeCatalogCalendar(week, source: source);
  }

  /// 热度以评分人数计，热度或评分相同的条目按 ID 升序。整轮共享一次预算。
  Future<AnimeCatalogCalendar<AnimeBangumiSubject>> fetchSeasonCalendar(
    int year,
    int quarter, {
    int maxPages = 8,
    String sort = 'heat',
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
    Duration budget = const Duration(seconds: 30),
  }) async {
    if (maxPages < 1 ||
        maxPages > 100 ||
        !const {'heat', 'score', 'id'}.contains(sort)) {
      throw _badInput;
    }
    final query = AnimeBangumiSearchQuery.season(year, quarter);
    final generation = _http.generation;
    final elapsed = Stopwatch()..start();
    final week = _emptyWeek();
    final seen = <int>{};
    var offset = 0;
    var partial = false;
    var source = AnimeCatalogSource.api;
    AnimeCatalogFailure? failure;
    for (var page = 0; page < maxPages; page++) {
      try {
        final remaining = budget - elapsed.elapsed;
        if (remaining <= Duration.zero) {
          throw const AnimeGatewayException(AnimeGatewayError.timeout);
        }
        final result = await _subjects(
          query: query,
          offset: offset,
          limit: 100,
          excludeIds: seen,
          refresh: refresh,
          cancel: cancel,
          allowed: allowed,
          budget: remaining,
        );
        _http.checkGeneration(generation);
        source = result.source;
        for (final subject in result) {
          week[subject.weekday]?.add(subject);
          seen.add(subject.id);
        }
        partial = result.hasMore;
        if (!partial) break;
        offset = result.nextOffset;
      } on AnimeGatewayException catch (error, stack) {
        if (error.code == AnimeGatewayError.cancelled ||
            error.code == AnimeGatewayError.denied ||
            !week.values.any((day) => day.isNotEmpty)) {
          rethrow;
        }
        campusLog(
          '[AnimeBangumi] action=season page=$page errorType=${error.code.name}\n$stack',
        );
        failure = error;
        partial = true;
        break;
      }
    }
    for (final day in week.values) {
      day.sort((a, b) {
        final order = switch (sort) {
          'score' => b.score.compareTo(a.score),
          'heat' => b.votes.compareTo(a.votes),
          _ => 0,
        };
        return order != 0 ? order : a.id.compareTo(b.id);
      });
    }
    return AnimeCatalogCalendar(
      week,
      source: source,
      partial: partial,
      failure: failure,
    );
  }

  static Map<int, List<AnimeBangumiSubject>> _emptyWeek() => {
    for (var i = 1; i <= 7; i++) i: [],
  };

  Future<AnimeBangumiSubject> fetchSubjectDetail(
    int subjectId, {
    bool refresh = false,
    Future<void>? cancel,
    bool Function()? allowed,
  }) async => (await _subjectDetail(
    subjectId,
    refresh: refresh,
    cancel: cancel,
    allowed: allowed,
  )).$1;

  static AnimeBangumiSubject _parseSubject(Object? value, int subjectId) {
    final row = _map(value);
    if (!_validSubject(row) || _int(row['id']) != subjectId) throw _badResponse;
    return _subject(row);
  }

  Future<(AnimeBangumiSubject, AnimeCatalogSource)> _subjectDetail(
    int subjectId, {
    required bool refresh,
    Future<void>? cancel,
    bool Function()? allowed,
  }) => _select(
    _Operation.subject,
    (route) => _read(
      route,
      'subject',
      '/${route.key.protocol}/subjects/${_id(subjectId)}',
      (value) => (_parseSubject(value, subjectId), route.source),
      refresh: refresh,
      cancel: cancel,
      allowed: allowed,
    ),
  );

  Future<T> _list<T extends Object>(
    _Operation op,
    String path,
    T Function(List<_Json>) parse, {
    Map<String, String>? params,
  }) => _select(
    op,
    (route) => _read(
      route,
      op.name,
      path,
      (data) => parse(_rows(data)),
      params: params,
    ),
  );

  Future<List<AnimeBangumiCharacter>> fetchSubjectCharacters(int subjectId) =>
      _list(
        _Operation.characters,
        '/v0/subjects/${_id(subjectId)}/characters',
        _characters,
      );

  Future<AnimeBangumiCharacter> fetchCharacterDetail(int characterId) =>
      _select(
        _Operation.character,
        (route) => _read(
          route,
          'character',
          '/${route.key.protocol}/characters/${_id(characterId)}',
          (data) {
            final item = _character(_map(data));
            if (item.id != characterId) throw _badResponse;
            return item;
          },
        ),
      );

  Future<List<AnimeBangumiComment>> fetchCharacterComments(int characterId) =>
      _list(
        _Operation.characterComments,
        '/p1/characters/${_id(characterId)}/comments',
        _comments,
      );

  Future<List<AnimeBangumiStaff>> fetchSubjectStaff(int subjectId) =>
      _list(_Operation.staff, '/v0/subjects/${_id(subjectId)}/persons', _staff);

  Future<List<AnimeBangumiComment>> fetchSubjectComments(
    int subjectId, {
    int limit = 20,
    int offset = 0,
  }) => _list(
    _Operation.subjectComments,
    '/p1/subjects/${_id(subjectId)}/comments',
    _comments,
    params: _page(limit, offset),
  );

  Future<AnimeBangumiPage<AnimeBangumiEpisode>> fetchEpisodes(
    int subjectId, {
    int limit = 100,
    int offset = 0,
    int? type,
    bool Function()? allowed,
  }) => _select(
    _Operation.episodes,
    (route) => _read(
      route,
      'episodes',
      '/v0/episodes',
      (data) {
        final rows = _rows(data);
        final total = _map(data)['total'];
        if (rows.length > limit ||
            rows.any(
              (row) =>
                  row.containsKey('subject_id') &&
                  _int(row['subject_id']) != subjectId,
            )) {
          throw _badResponse;
        }
        return AnimeBangumiPage._(
          _episodes(rows),
          rows.length,
          total is int && total >= 0 ? total : null,
          offset,
          limit,
          source: route.source,
        );
      },
      params: {
        'subject_id': '${_id(subjectId)}',
        ..._page(limit, offset),
        if (type != null) 'type': '$type',
      },
      allowed: allowed,
    ),
  );

  Future<List<AnimeBangumiComment>> fetchEpisodeComments(int episodeId) =>
      _list(
        _Operation.episodeComments,
        '/p1/episodes/${_id(episodeId)}/comments',
        _comments,
      );

  Future<AnimeBangumiRelationGraph> fetchRelationGraph(int subjectId) async {
    final generation = _http.generation;
    final graph = await _relationGraph(_id(subjectId), (id) {
      _http.checkGeneration(generation);
      return _list(_Operation.relations, '/v0/subjects/$id/subjects', (rows) => rows);
    });
    _http.checkGeneration(generation);
    return graph;
  }
}
