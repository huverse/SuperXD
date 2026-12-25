import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/campus_clock.dart';

enum AnimeSourceStatus { ok, failed, timeout, cancelled, coolingDown, denied, rateLimited, needVerify, noMatch, reselect }

final class AnimeSourceHit {
  const AnimeSourceHit({required this.sourceId, required this.status, this.value, this.retryAt});

  final String sourceId;
  final AnimeSourceStatus status;
  final AnimeRuleSearchResult? value;
  final DateTime? retryAt;

  String get label {
    final text = switch (status) {
      AnimeSourceStatus.ok when value?.captchaDetected == true => '需要验证',
      AnimeSourceStatus.ok => value == null || value!.items.isEmpty ? '没有匹配' : '${value!.items.length} 项匹配',
      AnimeSourceStatus.failed => '搜索失败',
      AnimeSourceStatus.timeout => '超时',
      AnimeSourceStatus.cancelled => '已停止',
      AnimeSourceStatus.coolingDown => '冷却中',
      AnimeSourceStatus.denied => '未获授权',
      AnimeSourceStatus.rateLimited => '请求受限',
      AnimeSourceStatus.needVerify => '需要验证',
      AnimeSourceStatus.noMatch => '没有匹配',
      AnimeSourceStatus.reselect => '请重新选源确认条目',
    };
    final retry = retryAt;
    return retry == null ? text : '$text · ${formatCampusClock(retry, seconds: true)} 后重试';
  }
}

enum AnimeRouteHealth { ok, needVerify, rateLimited, timeout, unavailable, restricted }

typedef AnimeRouteMeasurement = ({String id, AnimeRouteHealth health, int? rttMs});

/// 搜索和单源改词共用路由器的并发窗口。取消订阅时一并撤销排队项与在途请求。
abstract interface class AnimeSourcePort {
  Stream<AnimeSourceHit> searchSources(String query, List<String> ids);

  /// 仅体检已授权路线，延迟从发出请求到收到响应头，不含本机排队。
  Future<List<AnimeRouteMeasurement>> probeSource(String id, {required Future<void> cancel});

  /// sourceRef 只交回原扩展，由工作区重新核对授权后请求。
  Future<AnimeRuleChaptersResult> sourceChapters(
    String id,
    String sourceRef, {
    required Future<void> cancel,
    AnimeSourceHit? hit,
  });
}

/// 由用户主动打开验证窗口。验证地址、Cookie 和 UA 仅在设备和网关层之间传递。
abstract interface class AnimeSourceChallengePort implements AnimeSourcePort {
  Future<bool> verifySource(String id, {required Future<void> cancel, void Function()? onBackground});
}

/// 请求分集时站点要求手动验证，保留原选集结果供验证完毕重试。
final class AnimeSourceChallenge implements Exception {
  const AnimeSourceChallenge();
}
