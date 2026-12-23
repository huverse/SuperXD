import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:pool/pool.dart';
import 'package:quiver/collection.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/cinema/cinema_catalog.dart';
import 'package:superxd/toolbox/cinema/cinema_cloud_parse.dart';
import 'package:superxd/toolbox/cinema/cinema_http.dart';
import 'package:superxd/toolbox/cinema/cinema_models.dart';
import 'package:superxd/toolbox/cinema/cinema_proxy.dart';
import 'package:superxd/toolbox/cinema/cinema_rule.dart';
import 'package:superxd/toolbox/cinema/cinema_rule_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_store.dart';
import 'package:superxd/toolbox/toolbox_image.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_module.dart';

// [人工决策-2026-11-19 22:42:37] 百宝箱新增电影院（灰度测试，用户四项选择）：
// - 灰度：功能开关 toolbox.cinema，可按比例放量与点名，没登录应用账号的设备也能被比例抽中（11-23 全量、11-27 删掉开关，见 domain/feature_flags.dart）；
// - 积分授权预接好、不启用：以后按「有效期」卖（花积分买 N 天，到期时刻记在服务器、续买往后叠加），规则见服务端 src/modules/unlock/unlock_rules.ts；
// - 片源规则不进公开仓库：维护者本机签名后经中转下发（/v1/app/cinema，签名内容类型 cinema），应用不内置，第一次打开时拉取并缓存；
// - 播放器用 media_kit（libmpv，Kazumi 同款）。11-21 用户改：安卓默认系统播放器 ExoPlayer、可以自己换回 mpv（人工决策见 cinema_engine.dart 文件头）。
// 服务器负担（用户要求尽量不在服务端处理）：搜索、选集、云解析、取流全在手机上直连片源，中转只发几 KB 的签名规则包；
// 交接原设计把视频字节经服务端转发（一个 1080p 观众约 3–8 Mbps），这里改成手机上的本机代理只改写 m3u8 文本、播放器直连 CDN。
// [人工决策-2026-11-21 15:30:18] 改上面「搜索、选集全在手机上直连」一句（用户选「境外转发，直连不通的源才走它」，并在说明了绕过封锁的法律风险后确认照做）：
// 国内连不上的源（11-21 从国内出口实测 6 个源的接口域名被封，它们的播放列表与分片在国内照样连得上），规则里标 forward，
// 搜索与选集请求经开发者部署在 Cloudflare 上的转发（server/edge/cinema_forward.ts：只转白名单主机的 GET、不保存不记录、不把手机 IP 转给片源站）；
// 播放列表、密钥与视频照旧手机直连。同意弹窗写明、改走转发的源重新同意，隐私政策升修订 13。
// 规则写法借鉴 Kazumi（GPL-3.0，与本项目同许可，出处见 assets/third_party_notices.txt），第一版只做它的 API 模式；XPath 规则与网页嗅探下一轮做。

// 组合根注入的规则包来源：中转下发、验签通过的载荷字节，与本机构建号（规则包的 minClient 按它比）。
class CinemaRulesFeed {
  const CinemaRulesFeed({required this.fetch, required this.versionCode});
  final Future<Uint8List> Function() fetch;
  final Future<int> Function() versionCode;
}

// 同意的主体：一条片源规则或一个云解析，按接口主机认（换了主机要重新同意）。
String cinemaRuleSubject(CinemaRule rule) => 'rule:${rule.id}';
String cinemaParserSubject(CinemaParser parser) => 'parser:${parser.id}';

// 这个源还没同意（新源、换了接口主机或改走境外转发），没发请求（见 CinemaService.chapters）。
class CinemaConsentNeeded implements Exception {
  const CinemaConsentNeeded(this.rule);
  final CinemaRule rule;
  @override
  String toString() => 'CinemaConsentNeeded(${rule.id})';
}

class CinemaPlayable {
  const CinemaPlayable({required this.uri, required this.headers, this.playlist = false});
  // 交给播放器的地址（m3u8 是本机代理地址）。
  final Uri uri;
  // 是 HLS 清单（经本机代理，地址没有 .m3u8 后缀；系统播放器要明说格式）。
  final bool playlist;
  // 播放器取分片、密钥时带的请求头（规则的 UA，没写 Referer 就不带）。
  final Map<String, String> headers;
}

class CinemaService implements ToolboxService {
  CinemaService._(this.store, this._feed, this._directory, {CinemaHttp? http, DateTime Function()? now, Uri? relay})
    : _http = http ?? CinemaHttp(),
      _now = now ?? DateTime.now {
    _proxy = CinemaProxy(_http);
    cloud = CinemaCloudParse(_http, now: _now);
    catalog = CinemaCatalog(_http, relay: relay);
  }

  static const serviceId = 'cinema';
  // 积分时长券的编号（人工决策见 domain/pass.dart；中转的 passes.json 写了它才收，现在没写）。
  static const passId = 'toolbox.cinema';
  // 两次拉规则包至少隔这么久（同灰度配置）。
  static const refreshGap = Duration(hours: 1);
  // 同时搜几个源。各源是不同域名，一次全发（11-21 由 6 调到 16，现有 14 个源）：只有 6 路时，挂着的源要占名额到接口超时，
  // 其余的源排在后面等（DeepSeek 实测 10 个源 6 路 3.10 秒、10 路 1.82 秒）；单源已返回的条目全数合入，不截断。
  static const searchConcurrency = 16;
  // [人工决策-2026-11-20 15:38:08] 边搜边显示、连续失败就暂停（用户选定，同 Kazumi、TVBox 类做法）：哪个源先回来先合进结果；
  // 同一个源连续失败 pauseAfter 次就暂停 pauseFor 不再去请求，列在「暂不可用」里，点重试（resume）立即恢复。暂停只记在内存（本次运行），不上传。
  // [人工决策-2026-11-21 10:46:00] 暂停由 30 分钟缩短到 2 分钟（DeepSeek 建议，用户选定；没选 5 分钟、保持 30 分钟）：搜索一次全发后坏源不再拖慢别的源，
  // 暂停只为少打连着失败的源；偶发超时这类瞬时故障连着 3 次就被停半小时，源早恢复了还搜不到。同常见熔断的短冷却。
  static const pauseAfter = 3;
  static const pauseFor = Duration(minutes: 2);
  // 拉规则包失败后这么久内不再去拉（照旧用本机的；页面上的「重试」不等）：进页面、同意、搜索不会接连撞同一个失败的请求。
  static const retryGap = Duration(minutes: 5);
  // 选集在内存里留多久、最多几部（规则包换了版本即失效；播放地址可能带签名会过期，所以短；「重新载入」不用缓存）。
  static const chaptersLifetime = Duration(minutes: 10);
  static const chaptersLimit = 64;
  // 一次搜索的结果最多带着多少集搜索自带的剧集（每集一个地址，约 2MB 内）：长剧多的词不至于把一堆用不上的地址留在内存里。
  static const carriedEpisodeLimit = 20000;
  // [人工决策-2026-11-21 13:37:52] 最近的搜索结果（11-21 Codex 总交接第 7.4 节，用户说按最佳实践做）：同一个源、同一个词（折叠后）
  // searchCacheLifetime 内再搜直接用上次的结果，不再请求（返回首页再搜、找其他片源、改了词又改回来），同常见搜索的短期缓存；
  // 只记成功的（搜不到也算成功，HTTP 200 的繁忙、超时、连不上都不记）；键带规则包版本与规则版本，换了规则即失效；
  // 最多 searchCacheLimit 份、估算大小 searchCacheWeight 内（超了先丢最旧的），只在内存，不落库、不上传。
  // 结果正显示着时再按一次同一个词的搜索是「重新搜」（fresh），不用缓存。
  static const searchCacheLifetime = Duration(minutes: 1);
  static const searchCacheLimit = 64;
  static const searchCacheWeight = 4 * 1024 * 1024;
  // 「找其他片源」不再搜这么久内刚失败过的源（见 findMoreSources）。
  static const recentFailure = Duration(minutes: 1);

  final CinemaStore store;
  final CinemaRulesFeed? _feed;
  final Directory _directory;
  final CinemaHttp _http;
  final DateTime Function() _now;
  late final CinemaProxy _proxy;
  late final CinemaCloudParse cloud;
  late final CinemaCatalog catalog;
  CinemaPackage? _package;
  Future<CinemaPackage>? _loading;
  // 各源连续失败几次、暂停到什么时刻、最后一次失败属于哪类（暂停着时按它分组；只在内存，每个源一项）。
  final _strikes = <String, int>{};
  final _pausedUntil = <String, DateTime>{};
  final _lastFailure = <String, CinemaFailureKind>{};
  // 各源最近一次失败的时刻（只在内存，找其他片源用）、正在搜的（同一个源同一个词只发一次）与最近的搜索结果。
  final _failedAt = <String, DateTime>{};
  final _searching = <String, CinemaShared<(DateTime, List<CinemaHit>)>>{};
  final _searchCache = _SearchCache();
  DateTime? _retryAt;
  // 选集缓存（键见 _chaptersKey）与正在取的（同一部片同时只发一次，几处一起等）。
  final _chapters = LruMap<String, (DateTime, List<CinemaRoad>)>(maximumSize: chaptersLimit);
  final _chaptersLoading = <String, CinemaShared<List<CinemaRoad>>>{};
  Map<String, CinemaSourceStat>? _stats;

  // 本机记下的播放内核（cinema_engine.dart 的 CinemaEngineKind 的名字；没选过为空，按平台默认，人工决策见 cinema_engine.dart 文件头）。
  String? enginePreference;

  Future<void> chooseEngine(String kind) async {
    enginePreference = kind;
    await store.savePreference('engine', kind);
  }

  static Future<CinemaService> open(ToolboxServiceContext context, {required CinemaRulesFeed? feed, CinemaHttp? http, DateTime Function()? now, Uri? relay}) async {
    final directory = Directory(path.join(context.base.path, serviceId));
    await directory.create(recursive: true);
    final service = CinemaService._(await CinemaStore.open(path.join(directory.path, 'cinema.db')), feed, directory, http: http, now: now, relay: relay);
    service.enginePreference = await service.store.preference('engine');
    final cached = await service.store.package();
    if (cached != null) {
      try {
        service._package = decodeCinemaPackage(cached.payload);
      } on CinemaRuleException catch (error) {
        campusLog('[Cinema] action=cached_package errorType=CinemaRuleException message=${error.message}');
      }
    }
    return service;
  }

  CinemaPackage? get package => _package;
  List<CinemaHistory>? peekHistory() => store.peekHistory(_now());

  // 当前的规则包：本机没有或拉过超过 refreshGap 才去中转拉；拉不到照旧用本机的，本机也没有才报错；失败后 retryGap 内不再拉。
  // force 为真时不等间隔（页面上的「重试」）。本机有规则包时页面不必等它，见 cinema_page.dart 的 _initialize。
  Future<CinemaPackage> rules({bool force = false}) => _loading ??= _rules(force).whenComplete(() => _loading = null);

  // 现在能用的规则包：本机有就直接用（到了间隔顺带在后台更新，不等它），没有才等拉取。同意与搜索用它，后台刷新挡不住搜索。
  Future<CinemaPackage> usable() async {
    final current = _package;
    if (current == null) return rules();
    unawaited(rules().then<void>((_) {}, onError: (Object error, StackTrace stack) => campusLog('[Cinema] action=rules_background errorType=${error.runtimeType}\n$stack')));
    return current;
  }

  Future<CinemaPackage> _rules(bool force) async {
    final cached = await store.package();
    final current = _package;
    final feed = _feed;
    if (feed == null || (!force && current != null && cached != null && _now().difference(cached.fetchedAt) < refreshGap)) {
      return current ?? (throw const CinemaRuleException('还没拿到片源规则'));
    }
    final retryAt = _retryAt;
    if (!force && retryAt != null && _now().isBefore(retryAt)) return current ?? (throw const CinemaRuleException('连不上服务器，拿不到片源规则'));
    _retryAt = _now().add(retryGap);
    try {
      final payload = await feed.fetch();
      final fetched = decodeCinemaPackage(payload);
      if (current != null && fetched.version <= current.version) {
        _retryAt = null;
        await store.touchPackage(_now());
        return current;
      }
      if (fetched.minClient > await feed.versionCode()) {
        campusLog('[Cinema] action=rules skip=min_client version=${fetched.version}');
        if (current == null) throw const CinemaRuleException('片源规则要更新应用才能用');
        await store.touchPackage(_now());
        return current;
      }
      await store.savePackage(fetched.version, payload, _now());
      _retryAt = null;
      campusLog('[Cinema] action=rules version=${fetched.version} rules=${fetched.rules.length} parsers=${fetched.parsers.length}');
      return _package = fetched;
    } on CinemaRuleException catch (error) {
      campusLog('[Cinema] action=rules errorType=CinemaRuleException message=${error.message}');
      return current ?? (throw error);
    } catch (error, stack) {
      campusLog('[Cinema] action=rules errorType=${error.runtimeType}\n$stack');
      return current ?? (throw const CinemaRuleException('连不上服务器，拿不到片源规则'));
    }
  }

  // 还没同意过的（新源、换了主机的）。
  Future<List<CinemaRule>> unconsentedRules(CinemaPackage package) async {
    final granted = await store.consents();
    return [for (final rule in package.rules) if (granted[cinemaRuleSubject(rule)] != rule.host) rule];
  }

  Future<bool> parserConsented(CinemaParser parser) async => (await store.consents())[cinemaParserSubject(parser)] == parser.host;

  Future<void> grantRules(Iterable<CinemaRule> rules) => store.grant({for (final rule in rules) cinemaRuleSubject(rule): rule.host});

  Future<void> grantParser(CinemaParser parser) => store.grant({cinemaParserSubject(parser): parser.host});

  // 多源并行搜索（只搜同意过的源），按片名加年份聚合，边搜边给快照（CinemaSearchResult.pending 是还没回来的源数，最后一份为 0）。
  // 一个源失败只进 failures，不影响别的源；暂停着的源不去请求、直接列进 failures。结果按第一次出现的先后排、只往后加，搜的过程中不跳动。
  // cancel 完成时中断还没回来的请求。fresh 为真时不用最近的搜索结果（见 searchCacheLifetime），页面上同一个词再按一次搜索就是它。
  Stream<CinemaSearchResult> search(String keyword, {Future<void>? cancel, bool fresh = false}) => _search(keyword, cancel: cancel, fresh: fresh);

  // only 为空是全部同意过的源；「找其他片源」只搜这部片还没有的、刚才没失败的源。
  // 首条带片名的结果与全部结束都立即推快照；中间各源紧挨着返回时按约两帧（32ms）合并一次，避免十几个源连珠炮回来时列表一秒重排十几次。
  Stream<CinemaSearchResult> _search(String keyword, {Future<void>? cancel, bool fresh = false, bool Function(CinemaRule rule)? only}) {
    late final StreamController<CinemaSearchResult> out;
    Timer? coalesceTimer;
    StreamSubscription<_Arrival>? subscription;
    Pool? activePool;

    Future<void> cleanup() async {
      coalesceTimer?.cancel();
      coalesceTimer = null;
      await subscription?.cancel();
      subscription = null;
      final pool = activePool;
      activePool = null;
      if (pool != null) await pool.close();
    }

    out = StreamController<CinemaSearchResult>(
      onCancel: cleanup,
      onListen: () {
        unawaited(() async {
          try {
            final package = await usable();
            final granted = await store.consents();
            if (out.isClosed) return;
            final now = _now();
            final failures = <CinemaFailure>[];
            final active = <CinemaRule>[];
            for (final rule in package.rules) {
              if (granted[cinemaRuleSubject(rule)] != rule.host || (only != null && !only(rule))) continue;
              final until = _pausedUntil[rule.id];
              if (until != null && now.isBefore(until)) {
                failures.add(CinemaFailure(ruleId: rule.id, name: rule.name, message: '${rule.name}连续没连上，${formatCampusClock(until)}前先不搜', kind: _lastFailure[rule.id] ?? CinemaFailureKind.broken, paused: true));
              } else {
                active.add(rule);
              }
            }
            final titles = <String, CinemaTitle>{};
            var pending = active.length;
            CinemaSearchResult snapshot() => CinemaSearchResult(titles: [...titles.values], failures: [...failures], pending: pending);
            campusLog('[Cinema] action=search rules=${package.version} sources=${active.length} paused=${failures.length} fresh=$fresh');
            if (!out.isClosed) out.add(snapshot());
            if (active.isEmpty) {
              if (!out.isClosed) await out.close();
              return;
            }
            // 开发者模式的诊断（11-21 Codex 总交接第 8 节）：每个源排队多久、从发出搜索到回来多久、结果分类，整轮的首条结果与全部结束；不记片名。
            final watch = Stopwatch()..start();
            int? firstMs;
            final pool = activePool = Pool(searchConcurrency);
            final arrivals = StreamController<_Arrival>();
            for (final rule in active) {
              final queued = watch.elapsed;
              unawaited(
                pool
                    .withResource(() => _searchOne(package, rule, keyword, cancel, fresh: fresh, waited: watch.elapsed - queued, started: watch))
                    .then((arrival) {
                      if (!arrivals.isClosed) arrivals.add(arrival);
                    }),
              );
            }
            var carriedEpisodes = 0;
            var emittedFirstHits = false;
            var lastEmitMs = 0;
            var dirty = false;
            const coalesceWindowMs = 32;

            void emitNow() {
              coalesceTimer?.cancel();
              coalesceTimer = null;
              dirty = false;
              lastEmitMs = watch.elapsedMilliseconds;
              if (!out.isClosed) out.add(snapshot());
            }

            final done = Completer<void>();
            subscription = arrivals.stream.take(active.length).listen(
              (arrival) {
                final rule = arrival.rule, hits = arrival.hits, failure = arrival.failure;
                pending--;
                if (hits != null) {
                  _strikes.remove(rule.id);
                  _failedAt.remove(rule.id);
                  if (hits.isNotEmpty) firstMs ??= watch.elapsedMilliseconds;
                  for (final hit in hits) {
                    // 搜索回复自带的剧集挂在这条片源上（见 CinemaSourceRef.carried），点开不再请求详情；一次搜索最多带 carriedEpisodeLimit 集，超出的点开再取。
                    // 取到的时刻用这份结果真正取到的时候（最近的搜索结果里拿的就是当时），地址可能带签名、按它算有效期。
                    final roads = hit.roads;
                    final episodes = roads == null ? 0 : roads.fold(0, (sum, road) => sum + road.episodes.length);
                    final carry = episodes > 0 && carriedEpisodes + episodes <= carriedEpisodeLimit;
                    if (carry) carriedEpisodes += episodes;
                    final key = cinemaTitleKey(hit.name, hit.year, category: hit.category);
                    final title = titles.putIfAbsent(key, () => CinemaTitle(key: key, name: hit.name, year: hit.year, cover: hit.cover, remarks: hit.remarks, category: hit.category));
                    title.addCover(hit.cover);
                    title.addSource(CinemaSourceRef(ruleId: hit.ruleId, source: hit.source, name: hit.name, remarks: hit.remarks, carried: carry ? (arrival.fetchedAt!, roads!) : null));
                  }
                }
                if (failure != null) {
                  // 页面按原因分组只写源名，具体原因（HTTP 状态、人机验证、超时、看不懂回复）记在这里；不带搜的片名。
                  campusLog('[Cinema] action=search_source rule=${rule.id} failed=${failure.message}');
                  failures.add(failure);
                  _failedAt[rule.id] = _now();
                  _lastFailure[rule.id] = failure.kind;
                  final strikes = (_strikes[rule.id] ?? 0) + 1;
                  _strikes[rule.id] = strikes;
                  if (strikes >= pauseAfter) {
                    _strikes.remove(rule.id);
                    _pausedUntil[rule.id] = _now().add(pauseFor);
                    campusLog('[Cinema] action=pause rule=${rule.id}');
                  }
                }
                dirty = true;
                if (pending == 0) {
                  emitNow();
                  return;
                }
                if (!emittedFirstHits && titles.isNotEmpty) {
                  emittedFirstHits = true;
                  emitNow();
                  return;
                }
                final elapsed = watch.elapsedMilliseconds - lastEmitMs;
                if (elapsed >= coalesceWindowMs) {
                  emitNow();
                } else {
                  coalesceTimer ??= Timer(Duration(milliseconds: coalesceWindowMs - elapsed), () {
                    coalesceTimer = null;
                    if (dirty && !out.isClosed) emitNow();
                  });
                }
              },
              onDone: () {
                if (!done.isCompleted) done.complete();
              },
              onError: (Object error, StackTrace stack) {
                if (!out.isClosed) out.addError(error, stack);
                if (!done.isCompleted) done.complete();
              },
            );
            await done.future;
            coalesceTimer?.cancel();
            coalesceTimer = null;
            if (dirty && !out.isClosed) emitNow();
            subscription = null;
            await arrivals.close();
            activePool = null;
            await pool.close();
            campusLog('[Cinema] action=search titles=${titles.length} failures=${failures.length} firstMs=${firstMs ?? '-'} totalMs=${watch.elapsedMilliseconds}');
            if (!out.isClosed) await out.close();
          } catch (error, stack) {
            coalesceTimer?.cancel();
            coalesceTimer = null;
            if (!out.isClosed) {
              out.addError(error, stack);
              await out.close();
            }
          }
        }());
      },
    );

    return out.stream;
  }

  // 一个源搜一次：成功给结果，失败给原因，被取消（新的一次搜索顶掉或离开了页面）两个都为空、不算这个源失败。不抛错。
  // 先看最近的搜索结果（fresh 不看）；同一个源同一个词正在搜就一起等（CinemaShared，各处可以单独不等了，都不等了才中断）。
  Future<_Arrival> _searchOne(CinemaPackage package, CinemaRule rule, String keyword, Future<void>? cancel, {required bool fresh, required Duration waited, required Stopwatch started}) async {
    final key = '${package.version}\u0000${rule.id}\u0000${rule.version}\u0000${cinemaFold(keyword)}';
    void note(String result, {List<CinemaHit>? hits, String? stage}) {
      if (campusDiagnostics) campusLog('[Cinema] action=search_source rule=${rule.id} result=$result${stage == null ? '' : ' stage=$stage'} waitMs=${waited.inMilliseconds} ms=${started.elapsedMilliseconds} hits=${hits?.length ?? '-'}');
    }

    final cached = fresh ? null : _searchCache.read(key, _now());
    if (cached != null) {
      note('cached', hits: cached.$2);
      return _Arrival(rule, cached.$2, null, cached.$1);
    }
    try {
      final running = _searching[key];
      final CinemaShared<(DateTime, List<CinemaHit>)> shared;
      if (!fresh && running != null && running.live) {
        shared = running;
      } else {
        late final CinemaShared<(DateTime, List<CinemaHit>)> created;
        shared = created = _searching[key] = CinemaShared((abort) async {
          final hits = await _fetchHits(rule, keyword, abort);
          final at = _now();
          _searchCache.write(key, hits, at);
          return (at, hits);
        });
        unawaited(created.settled.then((_) {
          if (identical(_searching[key], created)) _searching.remove(key);
        }));
      }
      final (at, hits) = await shared.wait(cancel);
      note(hits.isEmpty ? 'empty' : 'ok', hits: hits);
      return _Arrival(rule, hits, null, at);
    } on CinemaHttpException catch (error) {
      note(error.challenge ? 'failed_challenge' : error.status == null ? 'failed_${_httpFailureKind(error.kind)}' : 'failed_http_${error.status}', stage: error.stage);
      return _Arrival(rule, null, CinemaFailure(ruleId: rule.id, name: rule.name, message: '${rule.name}${error.message}', kind: _failureGroup(error)), null);
    } on CinemaRuleException catch (error) {
      note('failed_${_ruleFailureKind(error.kind)}');
      return _Arrival(rule, null, CinemaFailure(ruleId: rule.id, name: rule.name, message: '${rule.name}：${error.message}'), null);
    } on http.RequestAbortedException {
      note('cancelled');
      return _Arrival(rule, null, null, null);
    } catch (error, stack) {
      campusLog('[Cinema] action=search_source errorType=${error.runtimeType}\n$stack');
      return _Arrival(rule, null, CinemaFailure(ruleId: rule.id, name: rule.name, message: '${rule.name}出错了'), null);
    }
  }

  // 真去请求一次（几处共用，见 _searchOne）；开发者模式下记网络与解析各用了多久、回复多大。
  Future<List<CinemaHit>> _fetchHits(CinemaRule rule, String keyword, Future<void> abort) async {
    if (rule.catalog != null) return catalog.search(rule, keyword, cancel: abort);
    final request = prepareCinemaRequest(rule.search.request, {'keyword': keyword});
    final watch = Stopwatch()..start();
    final raw = await _http.text(request, userAgent: rule.userAgent, referer: rule.referer, cancel: abort, forward: rule.forward);
    final fetched = watch.elapsedMilliseconds;
    try {
      return parseCinemaSearch(raw, rule, base: request.uri);
    } finally {
      if (campusDiagnostics) campusLog('[Cinema] action=search_fetch rule=${rule.id} forward=${rule.forward != null} fetchMs=$fetched parseMs=${watch.elapsedMilliseconds - fetched} bytes=${utf8.encode(raw).length}');
    }
  }

  // 页面上分的组（CinemaFailureKind）：片源拒绝的、连接失败或超时的，其余（别的状态码、回复太大、地址不对、转发不可用）算出错。
  static CinemaFailureKind _failureGroup(CinemaHttpException error) => error.refused
      ? CinemaFailureKind.refused
      : error.status == null && (error.kind == CinemaHttpErrorKind.timeout || error.kind == CinemaHttpErrorKind.unreachable)
      ? CinemaFailureKind.unreachable
      : CinemaFailureKind.broken;

  // 失败原因的分类（日志用，页面按 _failureGroup 分组只写源名）。
  static String _httpFailureKind(CinemaHttpErrorKind kind) => switch (kind) {
    CinemaHttpErrorKind.timeout => 'timeout',
    CinemaHttpErrorKind.unreachable => 'unreachable',
    CinemaHttpErrorKind.tooLarge => 'too_large',
    CinemaHttpErrorKind.badAddress || CinemaHttpErrorKind.tooManyRedirects || CinemaHttpErrorKind.httpStatus || CinemaHttpErrorKind.other => 'other',
  };

  static String _ruleFailureKind(CinemaRuleErrorKind kind) => switch (kind) {
    CinemaRuleErrorKind.noList => 'no_list',
    CinemaRuleErrorKind.badList => 'bad_list',
    CinemaRuleErrorKind.notJson => 'not_json',
    CinemaRuleErrorKind.other => 'other',
  };

  // [人工决策-2026-11-21 11:59:29] 播放页「找其他片源」（用户选「点了才搜」，同 TVBox、Kazumi 的换源；没选续播时后台自动补搜）：
  // 从「看过的」续播只带着当时那个源，源坏了或下架就没得换。点了才按片名搜同意过的源（暂停着的照旧不搜），
  // 聚合键（片名加年份）与这部片相同的源接进这部片（addSource，已打开的菜单随之多出来），由用户自己选；返回新加了几个。cancel 完成时不再等。
  // 11-21 Codex 总交接第 7.2 节：这部片已经有的源、recentFailure 内刚失败过的源不再搜（刚失败的立刻再打一次多半还是失败，白占对方与流量）；
  // 一分钟内搜过同一个词的源直接用那次的结果（见 searchCacheLifetime）。
  Future<int> findMoreSources(CinemaTitle title, {Future<void>? cancel}) async {
    var added = 0;
    final now = _now();
    bool wanted(CinemaRule rule) => !title.sources.any((ref) => ref.ruleId == rule.id) && !(_failedAt[rule.id]?.add(recentFailure).isAfter(now) ?? false);
    await for (final result in _search(title.name, cancel: cancel, only: wanted)) {
      for (final found in result.titles.where((found) => found.key == title.key)) {
        for (final ref in found.sources) {
          if (title.addSource(ref)) added++;
        }
      }
    }
    return added;
  }

  // 有没有暂停着的源（页面据此给「重试」）；resume 立即恢复全部。
  bool get hasPaused => _pausedUntil.values.any(_now().isBefore);

  void resume() {
    _pausedUntil.clear();
    _strikes.clear();
    _failedAt.clear();
  }

  CinemaRule? rule(String id) => _package?.rules.where((rule) => rule.id == id).firstOrNull;

  // 选集缓存的键：规则包版本、规则与它的版本、这个源里的编号（规则包换了或这条规则改了即对不上）。
  String _chaptersKey(CinemaRule rule, String source) => '${_package?.version}\u0000${rule.id}\u0000${rule.version}\u0000$source';

  // 一个源里这部片的选集（只留能直接播的线路），没有可播的报错让用户换源。先看缓存（选集页取过的，再看这条片源搜索自带的 carried）；
  // 同一部片同时只发一次，选集页与播放页一起等；cancel 完成时这一处不等了（抛 RequestAbortedException），别处还在等就不中断请求。
  // fresh 为真时不用缓存（「重新载入」）。
  // 先核对同意（11-22 Codex 复核 P1：原来只在首页搜索前核，续播、选集页、换源直接取选集，源换了接口主机或加了境外转发也照发）：
  // 这个源没同意过、或同意时的接口主机不是现在的（含转发主机，见 CinemaRule.host），不发请求，抛 CinemaConsentNeeded，页面当场问（cinema_consent.dart）。
  // 放在看缓存之前：核对要读本机库，放在后面的话等它时另一处已经取完，这里会再发一次。
  Future<List<CinemaRoad>> chapters(CinemaRule rule, String source, {bool fresh = false, Future<void>? cancel, (DateTime, List<CinemaRoad>)? carried}) async {
    var gone = false;
    unawaited(cancel?.then((_) => gone = true));
    final allowed = await consented(rule);
    // 等授权记录时可能已经换源，取消优先于提示同意或发请求。
    if (gone) throw http.RequestAbortedException();
    if (!allowed) {
      campusLog('[Cinema] action=chapters consent=missing rule=${rule.id}');
      throw CinemaConsentNeeded(rule);
    }
    final key = _chaptersKey(rule, source);
    if (!fresh) {
      for (final entry in [_chapters[key], carried]) {
        if (entry != null && _now().difference(entry.$1) < chaptersLifetime) return entry.$2;
      }
    }
    final loading = _chaptersLoading[key];
    if (!fresh && loading != null && loading.live) return loading.wait(cancel);
    late final CinemaShared<List<CinemaRoad>> shared;
    shared = _chaptersLoading[key] = CinemaShared((abort) => _fetchChapters(rule, source, key, abort, current: () => identical(_chaptersLoading[key], shared)));
    unawaited(shared.settled.then((_) {
      if (identical(_chaptersLoading[key], shared)) _chaptersLoading.remove(key);
    }));
    return shared.wait(cancel);
  }

  // 这个源同意过、且同意的就是现在的接口主机。
  Future<bool> consented(CinemaRule rule) async => (await store.consents())[cinemaRuleSubject(rule)] == rule.host;

  // current 为假时（「重新载入」另起了更新的一次）不写缓存：新的先回来、旧的后回来时，旧地址不会盖掉新的。
  Future<List<CinemaRoad>> _fetchChapters(CinemaRule rule, String source, String key, Future<void> abort, {required bool Function() current}) async {
    final request = prepareCinemaRequest(rule.chapters.request, {'source': source});
    final raw = await _http.text(request, userAgent: rule.userAgent, referer: rule.referer, cancel: abort, forward: rule.forward);
    final roads = parseCinemaChapters(raw, rule, request.uri);
    if (roads.isEmpty) throw const CinemaRuleException('这个源没有能直接播的剧集，换一个源试试');
    if (current()) _chapters[key] = (_now(), roads);
    return roads;
  }

  // 交给播放器的地址：m3u8 经本机代理改写清单（不删分片，人工决策见 cinema_playlist.dart 文件头），其余直接播；rule 为空（云解析的结果）时用默认 UA、不带 Referer。
  // m3u8 先等本机代理把清单、密钥与探测备好再交出去（播放器 5 秒读不到就放弃，人工决策见 cinema_proxy.dart 文件头）；cancel 完成时不再等。
  // 换集、换源、离开播放页时交回 release，本机代理里这一路还没回来的请求随之中断。fresh（「重新载入」）时预取不用缓存、探测重新做。
  // 地址是本机或内网的（选集与解析结果都不签名）不交出去，抛 CinemaHttpException（见 cinema_http.dart 的 cinemaPublicUrl）。
  Future<CinemaPlayable> playable(String url, {CinemaRule? rule, bool playlist = false, bool fresh = false, Future<void>? cancel}) async {
    final headers = cinemaHeaders(rule?.userAgent ?? '', rule?.referer ?? '');
    final uri = Uri.parse(url);
    if (!cinemaPublicUrl(uri)) {
      campusLog('[Cinema] action=playable blocked=private');
      throw const CinemaHttpException('地址不对');
    }
    if (!playlist && !cinemaPlaylistUrl(url)) return CinemaPlayable(uri: uri, headers: headers);
    final stream = CinemaStream(headers: headers);
    await _proxy.warm(uri, stream, cancel: cancel, fresh: fresh);
    return CinemaPlayable(uri: await _proxy.open(uri, stream), headers: headers, playlist: true);
  }

  void release(CinemaPlayable playable) => _proxy.release(playable.uri);

  // [人工决策-2026-11-20 20:32:51] 预取（Codex 建议第 6 条，用户选「快播完时预取下一集，再加选集页预取当前集」）：选集页取到选集后预取「接着看」那一集（没看过就第一集），
  // 一集剩最后 2 分钟时预取下一集。只取播放清单（主清单再取第一个码率的子清单）并探好域名前置，几 KB，发给的是用户同意过的同一个片源站；
  // 结果在本机代理里留几分钟（直播清单不留），出错只记日志。直链（不是 m3u8）不预取。cancel 由发起的页面管（换源、离开时完成），别处还在等同一份就不中断。
  Future<void> warm(String url, {CinemaRule? rule, Future<void>? cancel}) async {
    if (!cinemaPlaylistUrl(url)) return;
    await _proxy.warm(Uri.parse(url), CinemaStream(headers: cinemaHeaders(rule?.userAgent ?? '', rule?.referer ?? '')), cancel: cancel);
  }

  // [人工决策-2026-11-20 20:32:51] 选源看能不能播（Codex 建议第 5 条，用户选「本机记录，能播的排前并标注」，没选只标注与自动换源）：
  // 播放页每次打开记一次结果（出了首帧算播成、记首帧用时；出错，或等了 15 秒还没出首帧就换集换源或离开，算没播成），只记在本机 cinema.db、30 天没再播的删掉；
  // 选集页按 rankCinemaSources 排片源、默认选最前面的，片源名后标「上次能播」「上次没播成」；不自动换源。
  Future<Map<String, CinemaSourceStat>> sourceStats() async => _stats ??= await store.sourceStats(_now());

  // 已经读过的播放结果（没读过为空），给不便等的地方用。
  Map<String, CinemaSourceStat> get knownStats => _stats ?? const {};

  Future<void> recordPlayback(String ruleId, {required bool ok, Duration? firstFrame}) async {
    final at = _now().toUtc();
    await store.recordPlayback(ruleId, ok: ok, firstFrame: firstFrame, at: at);
    final stats = await sourceStats();
    final old = stats[ruleId];
    stats[ruleId] = ok ? CinemaSourceStat(okAt: at, failAt: old?.failAt, firstFrame: firstFrame) : CinemaSourceStat(okAt: old?.okAt, failAt: at, firstFrame: old?.firstFrame);
    campusLog('[Cinema] action=playback rule=$ruleId ok=$ok firstFrameMs=${firstFrame?.inMilliseconds}');
  }

  @override
  Future<void> close() async {
    _chapters.clear();
    await _proxy.close();
    _http.close();
    await store.close();
  }

  // 清除数据：删掉 cinema.db（规则包缓存、同意记录、看过的记录）与海报磁盘缓存，再用要重新拉规则、重新同意。
  @override
  Future<void> clearData() async {
    await close();
    await ToolboxRemoteImage.clearDiskCache('cinema');
    if (await _directory.exists()) await _directory.delete(recursive: true);
  }
}

// 片源的显示名：源名、这个源里的备注、最近的播放结果（选集页与播放页的片源菜单共用）。
String cinemaSourceLabel(CinemaService service, CinemaSourceRef ref) => [
  service.rule(ref.ruleId)?.name ?? ref.ruleId,
  if (ref.remarks.isNotEmpty) ref.remarks,
  ?cinemaSourceStatLabel(service.knownStats[ref.ruleId]),
].join(' · ');

// 一个源这一次搜索的结果：成功给 hits 与取到的时刻，失败给原因，被取消两个都为空。
class _Arrival {
  const _Arrival(this.rule, this.hits, this.failure, this.fetchedAt);
  final CinemaRule rule;
  final List<CinemaHit>? hits;
  final CinemaFailure? failure;
  final DateTime? fetchedAt;
}

// 最近的搜索结果（规则见 CinemaService.searchCacheLifetime）：按插入先后排，超了先丢最旧的；大小按条数与剧集数估算。
class _SearchCache {
  final _entries = <String, (DateTime, List<CinemaHit>, int)>{};
  var _weight = 0;

  (DateTime, List<CinemaHit>)? read(String key, DateTime now) {
    final entry = _entries[key];
    if (entry == null) return null;
    if (now.difference(entry.$1) < CinemaService.searchCacheLifetime) return (entry.$1, entry.$2);
    _remove(key);
    return null;
  }

  void write(String key, List<CinemaHit> hits, DateTime at) {
    _remove(key);
    final weight = hits.fold(0, (sum, hit) => sum + 256 + (hit.roads ?? const <CinemaRoad>[]).fold(0, (sum, road) => sum + 128 * road.episodes.length));
    _entries[key] = (at, hits, weight);
    _weight += weight;
    while (_entries.length > CinemaService.searchCacheLimit || (_weight > CinemaService.searchCacheWeight && _entries.length > 1)) {
      _remove(_entries.keys.first);
    }
  }

  void _remove(String key) {
    final entry = _entries.remove(key);
    if (entry != null) _weight -= entry.$3;
  }
}
