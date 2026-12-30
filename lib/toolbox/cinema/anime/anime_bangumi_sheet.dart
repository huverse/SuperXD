import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_bangumi_routes.dart';
import 'package:superxd/domain/anime_catalog.dart' show AnimeCatalogFailure, AnimeGatewayError;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';

String animeBangumiModeLabel(AnimeBangumiHostMode mode) => switch (mode) {
  AnimeBangumiHostMode.auto => '自动',
  AnimeBangumiHostMode.official => '仅官方',
  AnimeBangumiHostMode.apiFirst => 'API优先',
  AnimeBangumiHostMode.mainlandFirst => '大陆优先',
};

/// 首次确认与开关、可选的封面手选一次提交。取消说明弹层不视为保存失败。
Future<bool> setAnimeCoverRelay(
  BuildContext context,
  AnimeService service,
  bool enabled, {
  bool prompt = false,
  bool pin = false,
}) async {
  final generation = service.dataGeneration;
  if (service.busy || service.settings.bangumiHostMode == AnimeBangumiHostMode.official) return true;
  if (enabled && !await service.confirmCoverRelay(context, prompt: prompt)) return true;
  if (!context.mounted || service.busy || generation != service.dataGeneration ||
      service.settings.bangumiHostMode == AnimeBangumiHostMode.official) {
    return true;
  }
  return service.updateSettings((s) {
    if (s.bangumiHostMode == AnimeBangumiHostMode.official) throw StateError('仅官方模式下停用');
    return s.copyWith(
      coverRelayEnabled: enabled,
      coverRelayConsentGiven: enabled || s.coverRelayConsentGiven,
      bangumiPinnedCoverCandidate: pin ? BangumiCandidate.wsrv
          : !enabled && s.bangumiPinnedCoverCandidate == BangumiCandidate.wsrv ? '' : null,
    );
  });
}

Future<void> showAnimeBangumiRoutes(BuildContext context, AnimeService service) =>
    service.pushSheet<void>(context, (_) => _BangumiSheet(service));

class AnimeBangumiRouteRow extends StatelessWidget {
  const AnimeBangumiRouteRow({super.key, required this.service});
  final AnimeService service;

  static const title = 'Bangumi 线路与测速';

  @override
  Widget build(BuildContext context) => _CatalogCurrent(
    service: service,
    builder: (current) {
      final mode = animeBangumiModeLabel(service.settings.bangumiHostMode);
      final measured = current != null && (current.status != EndpointHealthStatus.unknown ||
          current.failureClass != EndpointFailureClass.none || current.isProbing);
      return CampusSettingRow(
        title: title,
        icon: CampusIcons.speed,
        subtitle: measured ? '$mode · ${current.label} · ${EndpointHealthPill.label(current)}' : '$mode · 未测速',
        subtitleWarning: measured && !current.isStale() && (current.isSlow || switch (current.status) {
          EndpointHealthStatus.available || EndpointHealthStatus.probing || EndpointHealthStatus.unknown => false,
          _ => true,
        }),
        onTap: service.busy ? null : () => showAnimeBangumiRoutes(context, service),
      );
    },
  );
}

/// 错误页只读公共目录当前线路，封面手选和测速结果不能替代它。
class AnimeCatalogRouteStatus extends StatelessWidget {
  const AnimeCatalogRouteStatus({super.key, required this.service});
  final AnimeService service;

  @override
  Widget build(BuildContext context) => _CatalogCurrent(
    service: service,
    builder: (current) => current == null ? const SizedBox.shrink() : Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: CampusGap.small,
      runSpacing: CampusGap.tight,
      children: [
        Text(current.label, style: Theme.of(context).textTheme.bodyMedium),
        EndpointHealthPill(current),
      ],
    ),
  );
}

class _CatalogCurrent extends StatefulWidget {
  const _CatalogCurrent({required this.service, required this.builder});
  final AnimeService service;
  final Widget Function(EndpointCandidateSnapshot?) builder;

  @override
  State<_CatalogCurrent> createState() => _CatalogCurrentState();
}

class _CatalogCurrentState extends State<_CatalogCurrent> {
  Timer? _expiry;

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.service,
    builder: (context, _) {
      final port = widget.service.ports.bangumiRoutes;
      return StreamBuilder<void>(
        stream: port?.changes,
        builder: (context, _) {
          final groups = port?.bangumiGroups ?? defaultBangumiGroups(widget.service.settings);
          final group = groups.where((g) => g.scope == EndpointScope.animeBangumi && g.groupId == 'catalog').firstOrNull;
          final current = group?.candidates.where((c) => c.candidateId == group.currentCandidateId).firstOrNull;
          // 只读胶囊不自行计时。按原测量时间安排一次失效，重建不延长有效期。
          _expiry?.cancel();
          final at = current?.probedAt;
          final now = DateTime.now().toUtc();
          if (at != null && !current!.isStale(now)) {
            _expiry = Timer(at.add(EndpointCandidateSnapshot.ttl).difference(now), () => setState(() {}));
          }
          return widget.builder(current);
        },
      );
    },
  );
}

class _BangumiSheet extends StatefulWidget {
  const _BangumiSheet(this.service);
  final AnimeService service;

  @override
  State<_BangumiSheet> createState() => _BangumiSheetState();
}

typedef _Route = (String, String);

class _BangumiSheetState extends State<_BangumiSheet> {
  late final _service = widget.service;
  late final _routes = _service.ports.bangumiRoutes;
  late final int _generation;
  final _probes = <_Route?, Completer<void>>{};
  final _previous = <String, DateTime?>{};
  bool _saving = false;
  _Route? _savingCandidate;

  bool get _active => mounted && _generation == _service.dataGeneration &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed && ModalRoute.isCurrentOf(context) == true;

  @override
  void initState() {
    super.initState();
    _generation = _service.dataGeneration;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) != true) _cancel();
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  void _cancel() {
    for (final stop in _probes.values) {
      if (!stop.isCompleted) stop.complete();
    }
  }

  bool _official(String id) => id == BangumiCandidate.next || id == BangumiCandidate.api || id == BangumiCandidate.lain;

  bool _disabled(String group, String id) =>
      _service.settings.bangumiHostMode == AnimeBangumiHostMode.official && !_official(id);

  bool _canProbe(String group, String id) => _routes != null && !_disabled(group, id) &&
      (id != BangumiCandidate.wsrv || _service.settings.allowCoverRelay);

  Future<void> _probe([_Route? target]) async {
    final port = _routes;
    if (!_active || _saving || port == null || _probes.containsKey(null) || _probes.containsKey(target)) return;
    if (target == null) {
      if (_probes.isNotEmpty) return;
      _previous.clear();
      for (final group in port.bangumiGroups) {
        for (final c in group.candidates) {
          if (!c.cooling() && _canProbe(group.groupId, c.candidateId)) _previous[c.candidateId] = c.probedAt;
        }
      }
    } else if (!_canProbe(target.$1, target.$2)) {
      return;
    }
    final stop = Completer<void>();
    setState(() => _probes[target] = stop);
    try {
      await port.probeBangumiRoutes(candidateId: target?.$2, cancel: stop.future);
    } catch (error, stack) {
      campusLog('[Anime] action=probe_bangumi errorType=${error.runtimeType}\n$stack');
      if (mounted && _active && !stop.isCompleted) {
        final denied = error is AnimeCatalogFailure && error.code == AnimeGatewayError.denied;
        showCampusToast(context, denied ? '联网受限' : '测速未完成，请重试');
      }
    } finally {
      if (mounted) setState(() => _probes.remove(target));
    }
  }

  // 只读 Hub 的本轮观测，进入面板和测速均不写设置。
  (int, int)? _progress(List<EndpointGroupSnapshot> groups) {
    if (!_probes.containsKey(null)) return null;
    final done = groups.expand((g) => g.candidates).where((c) =>
        _previous.containsKey(c.candidateId) && !c.isProbing && c.probedAt != _previous[c.candidateId]);
    return (done.length, _previous.length);
  }

  Future<void> _save(Future<bool> Function() submit, [_Route? target]) async {
    if (!_active || _saving || _service.busy) return;
    _cancel();
    setState(() {
      _saving = true;
      _savingCandidate = target;
    });
    try {
      final saved = await submit();
      if (mounted && !saved && _active) showCampusToast(context, '设置未保存，请重试');
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _savingCandidate = null;
        });
      }
    }
  }

  void _select(String group, String id, String mirror) {
    if (_disabled(group, id)) return;
    _save(() {
      if (id == BangumiCandidate.wsrv) return setAnimeCoverRelay(context, _service, true, pin: true);
      return _service.updateSettings((s) {
        // 排队期间其它入口可能改址或切回仅官方，不能把手选交给未展示过的站点。
        if (id == BangumiCandidate.custom && s.bangumiMirror != mirror ||
            s.bangumiHostMode == AnimeBangumiHostMode.official && !_official(id)) {
          throw StateError('线路已变更');
        }
        return group == 'cover' ? s.copyWith(bangumiPinnedCoverCandidate: id) : s.copyWith(bangumiPinnedApiCandidate: id);
      });
    }, (group, id));
  }

  void _reset([String? group]) => _save(() => _service.updateSettings((s) => s.copyWith(
    bangumiPinnedApiCandidate: group == 'cover' ? null : '',
    bangumiPinnedCoverCandidate: group == 'catalog' ? null : '',
  )));

  Widget _heading(BuildContext context, EndpointGroupSnapshot group, bool reset) => Row(children: [
    Expanded(child: Padding(
      padding: const EdgeInsets.only(top: CampusGap.large, bottom: CampusGap.small),
      child: Semantics(header: true, child: Text(group.label, style: Theme.of(context).textTheme.titleMedium)),
    )),
    if (reset)
      IconButton(
        tooltip: '恢复自动 · ${group.label}',
        onPressed: () => _reset(group.groupId),
        icon: const CampusIcon(CampusIcons.restore, size: 20),
      ),
  ]);

  Widget _modes(BuildContext context, AnimeBangumiHostMode selected) {
    final text = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: CampusGap.small, children: [
      Semantics(header: true, child: Text('访问方式', style: text.titleMedium)),
      for (final row in const [
        [AnimeBangumiHostMode.auto, AnimeBangumiHostMode.official],
        [AnimeBangumiHostMode.apiFirst, AnimeBangumiHostMode.mainlandFirst],
      ])
        Row(spacing: CampusGap.small, children: [
          for (final mode in row)
            Expanded(child: CampusGlassChip(
              key: ValueKey(mode),
              label: animeBangumiModeLabel(mode),
              selected: selected == mode,
              onSelected: (choose) {
                if (choose) _save(() => _service.updateSettings((s) => s.copyWith(bangumiHostMode: mode)));
              },
            )),
        ]),
      BalancedText(switch (selected) {
        AnimeBangumiHostMode.auto => '先用官方，连不上时换备用',
        AnimeBangumiHostMode.official => '只连 Bangumi 官方，不用镜像和中继',
        AnimeBangumiHostMode.apiFirst => '先用自选镜像或官方 API',
        AnimeBangumiHostMode.mainlandFirst => '优先用已核验的大陆可达线路',
      }, style: text.bodyMedium),
    ]);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _service,
    builder: (context, _) => StreamBuilder<void>(
      stream: _routes?.changes,
      builder: (context, _) {
        final settings = _service.settings;
        final groups = _routes?.bangumiGroups ?? defaultBangumiGroups(settings);
        final apiPin = settings.bangumiPinnedApiCandidate.isNotEmpty;
        final coverPin = settings.bangumiPinnedCoverCandidate.isNotEmpty;
        return EndpointRouteSheet(
          subtitle: 'Bangumi',
          groups: groups,
          header: _modes(context, settings.bangumiHostMode),
          groupHeader: (group) => _heading(context, group, apiPin && coverPin),
          fixedFooter: BalancedText('镜像可收到搜索词和筛选条件，账号授权只发给官方', style: Theme.of(context).textTheme.bodyMedium),
          saving: _saving,
          savingCandidate: _savingCandidate,
          probingCandidate: _probes.keys.firstOrNull,
          progress: _progress(groups),
          onProbe: _routes == null ? null : _probe,
          onProbeOne: (group, id) => _probe((group, id)),
          canProbe: _canProbe,
          onCancel: _cancel,
          disabledReason: (group, id) => _disabled(group, id) ? '仅官方模式下停用' : null,
          candidateNote: (group, id) => switch (id) {
            BangumiCandidate.builtin => const ['不支持评论，评论仍走官方', '部分接口未核实'],
            BangumiCandidate.custom || BangumiCandidate.edge => const ['部分接口未核实'],
            _ => const [],
          },
          onSelect: (group, id) => _select(group, id, settings.bangumiMirror),
          allowPinCurrent: true,
          hasManualSelection: apiPin || coverPin,
          onReset: _reset,
        );
      },
    ),
  );
}
