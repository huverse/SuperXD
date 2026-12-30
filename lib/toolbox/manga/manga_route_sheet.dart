import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

bool mangaRouteForeground(MangaService service) =>
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
    (!service.mangaPinEnabled || service.mangaUnlocked);

Future<void> showMangaRouteSheet(
  BuildContext context,
  MangaService service,
  String instanceId,
  String sourceName, {
  MangaPluginSourceDef? source,
  VoidCallback? onRouteChanged,
  DisplayOrientationPort? display,
}) => showCampusSheet<void>(
  context: context,
  builder: (_) => MangaRouteSheet(
    service: service, instanceId: instanceId, sourceName: sourceName,
    source: source, onRouteChanged: onRouteChanged, display: display,
  ),
);

String _switchedLabel(String label, int? latency) {
  final name = label.contains('线路') || label.contains('線路') ? label : '$label 线路';
  return latency == null ? '已切至 $name' : '已切至 $name（${latency}ms）';
}

/// 多组一次保存，切回也只提交一次。工作区核对版本和当前线路，不能覆盖后来的手选。
void showMangaRouteSwitchToast(
  BuildContext context,
  MangaService service,
  MangaSourceRouteProbeReport report, {
  VoidCallback? onRouteChanged,
}) {
  final changed = report.groups.where((g) => g.switchedToValue != null).toList();
  if (!report.autoSwitched || changed.isEmpty || !context.mounted || !mangaRouteForeground(service)) return;
  service.setNeedsVerification(report.instanceId, false);
  final first = changed.first;
  final result = first.results.where((r) => r.optionValue == first.switchedToValue).firstOrNull;
  final label = _switchedLabel(result?.optionLabel ?? first.switchedToValue!, result?.rttMs);
  showCampusToast(
    context, changed.length == 1 ? label : '$label 等 ${changed.length} 组',
    action: '切回',
    onAction: () async {
      if (!context.mounted || !mangaRouteForeground(service)) return;
      try {
        await service.workspace.revertSourceRoutes(report);
        service.setNeedsVerification(report.instanceId, false);
        if (!context.mounted) return;
        onRouteChanged?.call();
        if (mangaRouteForeground(service)) showCampusToast(context, '已切回原线路');
      } catch (error, stack) {
        if (context.mounted && mangaRouteForeground(service)) {
          showMangaError(context, error, stack, message: mangaRemoteError(error, '切回失败'));
        }
      }
    },
  );
}

/// 图源列表与线路面板共用。只显示分类、状态码和延迟，不展示请求或异常原文。
class MangaRouteHealthBadge extends StatelessWidget {
  const MangaRouteHealthBadge({super.key, required this.health, this.rttMs, this.statusCode});

  final MangaRouteHealth health;
  final int? rttMs;
  final int? statusCode;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final tone = switch (health) {
      MangaRouteHealth.available => switch (rttMs ?? 0) {
        >= EndpointCandidateSnapshot.slowThresholdMs => palette.attentionText,
        _ => palette.tagColors[2],
      },
      MangaRouteHealth.challengeRequired || MangaRouteHealth.rateLimited => palette.attentionText,
      MangaRouteHealth.blocked => palette.onSurfaceVariant,
      _ => palette.danger,
    };
    // 体检列表、选中行与浮层的底色不同，先合成实底。小圆点保留分档色，文字向正文色收深或提亮。
    final fill = Color.alphaBlend(tone.withValues(alpha: .08), palette.surface);
    final color = MediaQuery.highContrastOf(context) ? palette.onSurface : Color.lerp(tone, palette.onSurface, .22)!;
    final available = health == MangaRouteHealth.available;
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: color, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()],
    );
    return DecoratedBox(
      decoration: ShapeDecoration(color: fill, shape: const StadiumBorder()),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.tight),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: CampusGap.tight,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(color: tone, shape: BoxShape.circle),
              child: const SizedBox.square(dimension: CampusGap.small),
            ),
            Flexible(
              child: Wrap(
                spacing: CampusGap.tight,
                runSpacing: CampusGap.hairline,
                alignment: WrapAlignment.center,
                children: [
                  BalancedText(available && rttMs != null ? '$rttMs ms' : health.label, style: style),
                  if (!available && statusCode != null) Text('$statusCode', style: style),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class MangaRouteSheet extends StatefulWidget {
  const MangaRouteSheet({
    super.key,
    required this.service,
    required this.instanceId,
    required this.sourceName,
    this.source,
    this.onRouteChanged,
    this.display,
  });

  final MangaService service;
  final String instanceId;
  final String sourceName;
  final MangaPluginSourceDef? source;
  final VoidCallback? onRouteChanged;
  final DisplayOrientationPort? display;

  @override
  State<MangaRouteSheet> createState() => _MangaRouteSheetState();
}

class _MangaRouteSheetState extends State<MangaRouteSheet> with WidgetsBindingObserver {
  MangaSourceRoutes? _routes;
  String? _error;
  bool _auto = false;
  final _values = <String, String>{};
  final _results = <(String, String), MangaRouteProbeResult>{};
  Completer<void>? _stop;
  Object? _saving;
  bool get _busy => _stop != null || _saving != null;
  bool get _foreground => mounted && ModalRoute.isCurrentOf(context) == true &&
      mangaRouteForeground(widget.service);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) _cancel();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _cancel();
  }

  void _cancel() {
    final stop = _stop;
    if (stop != null && !stop.isCompleted) stop.complete();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (_error != null) setState(() => _error = null);
    final workspace = widget.service.workspace;
    try {
      // 以工作区核对后的版本为准，打开面板只读本机非敏感偏好。
      final routes = await workspace.sourceRoutes(widget.instanceId);
      final settings = await workspace.moduleSettings();
      if (!mounted) return;
      setState(() {
        _routes = routes;
        _values..clear()..addAll(routes.values);
        _auto = settings.autoSwitchFastestRoute;
      });
    } catch (error, stack) {
      campusLog('[Manga] action=loadRoutes errorType=${error.runtimeType}\n$stack');
      if (mounted) setState(() => _error = mangaRemoteError(error, '无法读取图源线路'));
    }
  }

  Future<void> _probe() async {
    if (_busy || !_foreground) return;
    hideCampusToast();
    final stop = Completer<void>();
    setState(() => _stop = stop);
    final service = widget.service;
    final changed = widget.onRouteChanged;
    final navigator = Navigator.of(context);
    try {
      final report = await service.workspace.probeSourceRoutes(widget.instanceId, cancel: stop.future);
      if (!mounted || !_foreground) {
        if (report.autoSwitched && navigator.mounted && mangaRouteForeground(service)) {
          changed?.call();
          showMangaRouteSwitchToast(navigator.context, service, report, onRouteChanged: changed);
        }
        return;
      }
      if (stop.isCompleted && !report.autoSwitched) return;
      setState(() {
        _results.clear();
        for (final group in report.groups) {
          _values[group.group.prefId] = group.switchedToValue ?? group.currentValue;
          for (final result in group.results) {
            _results[(group.group.prefId, result.optionValue)] = result;
          }
        }
      });
      if (!report.autoSwitched) return;
      changed?.call();
      // 提示条在根浮层，面板先关闭也能从原目录切回。
      showMangaRouteSwitchToast(navigator.context, service, report, onRouteChanged: () {
        if (mounted) {
          setState(() {
            for (final group in report.groups) {
              if (group.previousValue case final previous?) _values[group.group.prefId] = previous;
            }
          });
        }
        changed?.call();
      });
    } catch (error, stack) {
      if (stop.isCompleted || error is MangaRemoteException && error.code == MangaErrorCode.cancelled) return;
      if (mounted && _foreground) showMangaError(context, error, stack, message: mangaRemoteError(error, '测速失败'));
    } finally {
      if (mounted) setState(() => _stop = null);
    }
  }

  Future<void> _save(Object key, Future<void> Function() action) async {
    if (_busy || !_foreground) return;
    if (key != 'auto') hideCampusToast();
    setState(() => _saving = key);
    try {
      await action();
    } catch (error, stack) {
      if (mounted && _foreground) showMangaError(context, error, stack, message: mangaRemoteError(error, '无法保存图源设置'));
    } finally {
      if (mounted) setState(() => _saving = null);
    }
  }

  Future<void> _toggle(bool value) => _save('auto', () async {
    final service = widget.service;
    final settings = await service.workspace.moduleSettings();
    await service.saveModuleSettings(settings.copyWith(autoSwitchFastestRoute: value));
    if (mounted) setState(() => _auto = value);
  });

  Future<void> _select(MangaPluginPreferenceDef field, String value) => _save((field.id, value), () async {
    await widget.service.workspace.saveSourcePreferences(
      widget.instanceId, {field.id: value}, expectedVersion: _routes!.version,
    );
    if (!mounted) return;
    setState(() => _values[field.id] = value);
    if (!_foreground) return;
    final rtt = _results[(field.id, value)];
    showCampusToast(context, _switchedLabel(field.labelOf(value),
        rtt?.health == MangaRouteHealth.available ? rtt?.rttMs : null));
    widget.service.setNeedsVerification(widget.instanceId, false);
    widget.onRouteChanged?.call();
  });

  Future<void> _more(List<MangaPluginPreferenceDef> fields) => _save('more', () async {
    final workspace = widget.service.workspace;
    final id = widget.instanceId;
    final routes = _routes!;
    final display = widget.display;
    final owner = Object();
    try {
      await display?.setPrivacyCaptureSuppressed(owner, true);
      final sensitive = fields.any((field) => field.sensitive);
      final values = sensitive ? await workspace.sourcePreferences(id) : null;
      // 不可将新版本的敏感值交给旧版本的普通输入框。
      final current = await workspace.sourceRoutes(id);
      if (current.version != routes.version) {
        if (mounted && _foreground) showCampusToast(context, '扩展已变化，请重新打开线路设置');
        return;
      }
      if (!mounted || !_foreground) return;
      final initial = values ?? current.values;
      final result = await showMangaSourceForm(context, routes.source.name, fields, initial);
      if (!mounted || !_foreground || result == null) return;
      final changes = {
        for (final field in fields)
          if (result[field.id] case final value? when value != initial[field.id]) field.id: value,
      };
      if (changes.isEmpty) return;
      await workspace.saveSourcePreferences(id, changes, expectedVersion: routes.version);
      if (!mounted || !_foreground) return;
      showCampusToast(context, '图源偏好已保存');
      widget.onRouteChanged?.call();
    } finally {
      await display?.setPrivacyCaptureSuppressed(owner, false);
    }
  });

  Widget _content(MangaSourceRoutes data) {
    final fields = {for (final field in data.source.preferences) field.id: field};
    final groups = {for (final group in data.groups) group.prefId: group};
    final other = fields.values.where((f) => !groups.containsKey(f.id) && (!f.sensitive || widget.display != null)).toList();
    final canProbe = groups.values.any((g) => g.options.any((o) => o.probeUri != null));
    final running = _stop != null;
    final text = Theme.of(context).textTheme;
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
      children: [
        if (canProbe) ...[
          mangaAction(
            running ? '停止' : '全部测速', running ? CampusIcons.stop : CampusIcons.speed,
            running ? _cancel : _busy ? null : _probe, primary: !running, busy: running,
          ),
          const SizedBox(height: CampusGap.small),
          CampusReloadGuard(
            loading: _busy,
            child: CampusSwitchTile(
              title: BalancedText('自动切至最快线路', style: text.bodyLarge),
              subtitle: BalancedText('测速或当前线路失败时自动切换，并提示可切回', style: text.bodyMedium),
              leading: _saving == 'auto' ? const CampusLoader(size: 20) : null,
              contentPadding: EdgeInsets.zero,
              value: _auto,
              onChanged: _toggle,
            ),
          ),
        ],
        for (final group in groups.values) ...[
          Padding(
            padding: const EdgeInsets.only(top: CampusGap.large, bottom: CampusGap.small),
            child: Semantics(header: true, child: BalancedText(group.label, style: text.titleMedium)),
          ),
          for (final option in group.options)
            _RouteRow(
              key: ValueKey((group.prefId, option.value)),
              option: option,
              label: fields[group.prefId]!.labelOf(option.value),
              current: (_values[group.prefId] ?? fields[group.prefId]!.defaultValue) == option.value,
              result: _results[(group.prefId, option.value)],
              saving: _saving == (group.prefId, option.value),
              onTap: _busy ? null : () => _select(fields[group.prefId]!, option.value),
            ),
        ],
        if (other.isNotEmpty) ...[
          const SizedBox(height: CampusGap.large),
          mangaAction('更多图源设置', CampusIcons.settings, _busy ? null : () => _more(other), busy: _saving == 'more'),
        ],
        if (groups.isEmpty && other.isEmpty) const Text('暂无可切换的线路'),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: _saving == null,
    onPopInvokedWithResult: (popped, _) {
      if (popped) _cancel();
    },
    child: MangaSheet(
      title: _routes?.source.name ?? widget.source?.name ?? widget.sourceName,
      child: _error != null
          ? CampusLoadError(message: _error!, onRetry: _load)
          : _routes == null
          ? const Padding(padding: EdgeInsets.all(CampusGap.section), child: Center(child: CampusLoader()))
          : _content(_routes!),
    ),
  );
}

class _RouteRow extends StatelessWidget {
  const _RouteRow({
    super.key,
    required this.option,
    required this.label,
    required this.current,
    required this.result,
    required this.saving,
    required this.onTap,
  });

  final MangaPluginRouteOptionDef option;
  final String label;
  final bool current;
  final MangaRouteProbeResult? result;
  final bool saving;
  final VoidCallback? onTap;

  Widget _details(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final subtitle = option.probeUri?.host ?? option.value;
    final markers = [if (current) '当前', if (result?.isRecommended == true) '最快'];
    // 按真实线路名、域名和测速结果排版。放不下时整块结果另起一行，保留状态码和完整域名。
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: CampusGap.medium,
      runSpacing: CampusGap.tight,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: CampusGap.hairline,
          children: [
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.tight,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                BalancedText(label, style: text.bodyLarge, expandWhenWrapped: true),
                if (markers.isNotEmpty)
                  DotSeparatedText(markers.join(' · '), style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
              ],
            ),
            if (subtitle != label) Text(subtitle, style: text.bodyMedium),
          ],
        ),
        if (option.probeUri == null)
          Text('手动', style: text.bodyMedium)
        else if (result case final probe?)
          if (probe.failureClass == EndpointFailureClass.localQueueExhausted)
            const Text('未测完')
          else
            MangaRouteHealthBadge(health: probe.health, rttMs: probe.rttMs, statusCode: probe.statusCode),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final radius = BorderRadius.circular(CampusGap.medium);
    final icon = current
        ? MediaQuery.highContrastOf(context) ? CampusIcons.check : CampusIcons.web
        : CampusIcons.swapDevice;
    return Semantics(
      button: true,
      selected: current,
      enabled: !current && onTap != null,
      child: Material(
        color: current ? campusSurfaceFill(context, selected: true, solid: true) : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: current ? palette.selectedEdge(width: 1) : BorderSide.none,
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: current ? null : onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
            padding: const EdgeInsets.all(CampusGap.medium),
            child: Row(
              spacing: CampusGap.small,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.only(top: campusLineInset(context, 20, style: Theme.of(context).textTheme.bodyLarge)),
                  child: saving
                      ? const CampusLoader(size: 20)
                      : CampusIcon(icon, size: 20, color: current ? palette.onSurfaceVariant : palette.primary),
                ),
                Expanded(child: _details(context)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
