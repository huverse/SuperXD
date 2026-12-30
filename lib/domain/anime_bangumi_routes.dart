import 'package:superxd/domain/anime_media_resolve.dart' show campusPublicUrl;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/endpoint_route.dart';

/// 测速只发布工作区读数。手选和恢复自动仍走同一次设置持久化。
abstract interface class AnimeBangumiRoutePort {
  Stream<void> get changes;
  List<EndpointGroupSnapshot> get bangumiGroups;
  Future<void> probeBangumiRoutes({String? candidateId, required Future<void> cancel});
}

/// 同目录的其它句柄只接收已提交的设置变更，不订阅逐张图片的健康读数。
abstract interface class AnimeRouteSettingsChanges {
  Stream<void> get externalRouteSettings;
}

typedef AnimeCoverObservation = void Function(
  Uri target, Duration elapsed, EndpointFailureClass failure, int? statusCode, String? retryAfter,
);

/// 海报与头图都借用当前目录绑定，避免把网关带入图片缓存。
abstract interface class AnimePosterRoutePort {
  AnimeSettings get currentSettings;
  Future<void> get coverCancel;
  AnimeCoverObservation get onCoverNetwork;
  bool canSendCover(Uri target);
  bool get relayFirst;
}

const bangumiCoverCandidates = [
  (BangumiCandidate.lain, '官方图床', 'lain.bgm.tv'),
  (BangumiCandidate.wsrv, '大陆中继', 'wsrv.nl'),
];

/// 纯本机工作区也能设置偏好，没有探测能力时保留相同的候选顺序和禁用规则。
List<EndpointGroupSnapshot> defaultBangumiGroups(AnimeSettings settings) {
  final official = settings.bangumiHostMode == AnimeBangumiHostMode.official;
  final custom = Uri.tryParse(settings.bangumiMirror)?.host ?? '';
  final api = settings.bangumiPinnedApiCandidate;
  final cover = settings.bangumiPinnedCoverCandidate;
  final fallback = switch (settings.bangumiHostMode) {
    AnimeBangumiHostMode.apiFirst => custom.isEmpty ? BangumiCandidate.api : BangumiCandidate.custom,
    AnimeBangumiHostMode.mainlandFirst => BangumiCandidate.builtin,
    _ => BangumiCandidate.next,
  };
  EndpointGroupSnapshot group(String id, String label, String pin, String current,
      List<(String, String, String)> candidates) {
    final manual = candidates.any((c) => c.$1 == pin);
    return EndpointGroupSnapshot(
      scope: EndpointScope.animeBangumi, serviceId: 'bangumi', groupId: id, label: label,
      currentCandidateId: manual ? pin : current,
      selectionOrigin: manual ? EndpointSelectionOrigin.manual : EndpointSelectionOrigin.auto,
      selectionRevision: 0, lastProbedAt: null,
      candidates: [
        for (final (key, name, host) in candidates)
          EndpointCandidateSnapshot(candidateId: key, label: name, host: host),
      ],
    );
  }
  return [
    group('catalog', '公共目录', official && api != BangumiCandidate.api && api != BangumiCandidate.next ? '' : api, fallback, [
      (BangumiCandidate.next, '官方 next', 'next.bgm.tv'),
      (BangumiCandidate.api, '官方 API', 'api.bgm.tv'),
      (BangumiCandidate.builtin, '内置镜像', 'api.bgmapi.com'),
      if (custom.isNotEmpty) (BangumiCandidate.custom, '自选镜像', custom),
    ]),
    group('cover', '封面', settings.allowCoverRelay || cover == BangumiCandidate.lain ? cover : '',
        BangumiCandidate.lain, bangumiCoverCandidates),
  ];
}

final _publicPicture = RegExp(r'^/(?:r/[1-9][0-9]{0,3}/)?pic/(?:[A-Za-z0-9_-]+/)*[A-Za-z0-9_-]+\.[A-Za-z0-9]+$');

/// 只把公开图床的无参数图片交给中继。带签名、查询或片段的地址不得据此生成另一条请求。
Uri? animeCoverRelayUri(Uri target) {
  if (target.scheme != 'https' || target.authority != 'lain.bgm.tv' || target.hasQuery ||
      target.hasFragment || !_publicPicture.hasMatch(target.path)) {
    return null;
  }
  return Uri.https('wsrv.nl', '/', {'url': target.toString()});
}

// [人工决策-2026-12-30 17:31:48] 仅官方时逐跳限定官方图床。中继只接受本机能从公开原图生成的完整地址。
bool allowAnimePoster(Uri target, AnimeSettings settings) {
  if (target.scheme != 'https' || campusPublicUrl(target.toString()) == null) return false;
  if (target.authority == 'lain.bgm.tv') return true;
  if (settings.bangumiHostMode == AnimeBangumiHostMode.official) return false;
  final host = target.host;
  if (host == 'wsrv.nl') {
    if (!settings.allowCoverRelay || target.authority != host) return false;
    try {
      final native = Uri.tryParse(target.queryParameters['url'] ?? '');
      return native != null && target == animeCoverRelayUri(native);
    } on FormatException {
      // 外部链接可能带不能解码为 UTF-8 的查询串。
      return false;
    }
  }
  return !host.endsWith('.wsrv.nl') && host != 'weserv.nl' && !host.endsWith('.weserv.nl');
}
