import 'package:flutter/material.dart';

import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_overlays.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';

/// 同一回执的所有站点共用一个接收时刻。搜索、播放器首帧和本机排队耗时均不进入此快照。
EndpointGroupSnapshot animeSourceSnapshot(
  String sourceId,
  List<AnimeRouteMeasurement> measurements,
  DateTime probedAt,
) {
  final at = probedAt.toUtc();
  EndpointCandidateSnapshot candidate(AnimeRouteMeasurement route) {
    final ms = route.rttMs;
    final status = switch (route.health) {
      AnimeRouteHealth.ok when ms != null && ms >= 0 => EndpointHealthStatus.available,
      AnimeRouteHealth.ok => EndpointHealthStatus.unknown,
      AnimeRouteHealth.needVerify => EndpointHealthStatus.challengeRequired,
      AnimeRouteHealth.rateLimited => EndpointHealthStatus.rateLimited,
      AnimeRouteHealth.timeout => EndpointHealthStatus.timeout,
      AnimeRouteHealth.unavailable => EndpointHealthStatus.unreachable,
      AnimeRouteHealth.restricted => EndpointHealthStatus.blocked,
    };
    final available = status == EndpointHealthStatus.available;
    return EndpointCandidateSnapshot(
      candidateId: route.id,
      label: route.id,
      host: '',
      status: status,
      evidence: available ? EndpointEvidenceLevel.connectivity : EndpointEvidenceLevel.none,
      rttMs: available ? ms : null,
      probedAt: at,
    );
  }

  return EndpointGroupSnapshot(
    scope: EndpointScope.animeSource,
    serviceId: sourceId,
    groupId: sourceId,
    label: '番源线路',
    currentCandidateId: null,
    selectionOrigin: EndpointSelectionOrigin.auto,
    selectionRevision: 0,
    lastProbedAt: at,
    candidates: measurements.map(candidate),
  );
}

/// 只供整源汇总。播放器按实际线路身份查找候选，不共用最快站点的耗时。
EndpointCandidateSnapshot? fastestAnimeSource(EndpointGroupSnapshot group) {
  EndpointCandidateSnapshot? best;
  for (final candidate in group.candidates) {
    if (candidate.status != EndpointHealthStatus.available || candidate.rttMs == null) continue;
    if (best == null || candidate.rttMs! < best.rttMs!) best = candidate;
  }
  return best;
}

Future<void> showAnimeSourceDiagnostic(
  BuildContext context,
  AnimeService? service,
  String sourceName,
  EndpointGroupSnapshot group,
) => showAnimePlayerSheet<void>(
  context: context,
  service: service,
  builder: (_) => EndpointRouteSheet(subtitle: sourceName, groups: [group], diagnostic: ''),
);

/// 可点胶囊与线路面板各自按候选的原始时间安排过期重绘。
class AnimeSourceHealthPill extends StatelessWidget {
  const AnimeSourceHealthPill({
    super.key,
    required this.service,
    required this.sourceName,
    required this.group,
    required this.candidate,
  });

  final AnimeService? service;
  final String sourceName;
  final EndpointGroupSnapshot group;
  final EndpointCandidateSnapshot candidate;

  @override
  Widget build(BuildContext context) => EndpointHealthPill(
    candidate,
    semanticsLabel: '$sourceName，${EndpointHealthPill.label(candidate)}，查看线路',
    onTap: () => showAnimeSourceDiagnostic(context, service, sourceName, group),
  );
}
