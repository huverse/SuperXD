import 'package:superxd/domain/anime_kazumi_rule.dart';

enum AnimeSourceStatus { ok, failed, timeout, cancelled, coolingDown, denied, rateLimited }

typedef AnimeSourceHit = ({String sourceId, AnimeSourceStatus status, AnimeRuleSearchResult? value});

enum AnimeRouteHealth { ok, needVerify, rateLimited, timeout, unavailable, restricted }

typedef AnimeRouteMeasurement = ({String id, AnimeRouteHealth health, int? rttMs});

/// 搜索和单源改词共用路由器的并发窗口。取消订阅时一并撤销排队项与在途请求。
abstract interface class AnimeSourcePort {
  Stream<AnimeSourceHit> searchSources(String query, List<String> ids);

  /// 仅体检已授权路线，延迟从发出请求到收到响应头，不含本机排队。
  Future<List<AnimeRouteMeasurement>> probeSource(String id, {required Future<void> cancel});

  /// sourceRef 只交回原扩展，由工作区重新核对授权后请求。
  Future<AnimeRuleChaptersResult> sourceChapters(String id, String sourceRef, {required Future<void> cancel});
}
