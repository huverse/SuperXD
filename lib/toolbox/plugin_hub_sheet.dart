import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/theme/campus_field_table.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';

typedef PluginCatalogInfo = ({int? version, int? count, String? fingerprint, String? keyId});

// 只有来自已验签目录的数量才可信。缺失缓存保留本机固定公钥和刷新入口。
class PluginRepoSheet extends StatefulWidget {
  const PluginRepoSheet({
    super.key, required this.repoId, required this.url, required this.name, required this.trust,
    required this.initial, required this.refresh, required this.active, required this.service,
    required this.pushSheet, required this.classifyFailure, this.routes, this.probe, this.remove,
  });

  final String repoId, name, trust;
  final Uri url;
  final PluginCatalogInfo initial;
  final Future<PluginCatalogInfo> Function(bool Function() current) refresh;
  final EndpointFailureClass Function(Object) classifyFailure;
  final Future<void> Function(BuildContext, WidgetBuilder) pushSheet;
  final bool Function() active;
  final Listenable service;
  final EndpointRoutePort? routes;
  final PluginCatalogProbe? probe;
  final void Function(BuildContext)? remove;

  @override
  State<PluginRepoSheet> createState() => _PluginRepoSheetState();
}

class _PluginRepoSheetState extends State<PluginRepoSheet> {
  late PluginCatalogInfo _data = widget.initial;
  bool _expanded = false, _busy = false;
  ({PluginCatalogStatus? history, EndpointFailureClass failure})? _lastRefresh;
  PluginCatalogStatus? get _history => switch (widget.routes) {
    PluginHubCatalogHistory history => history.catalogStatus(widget.url),
    _ => null,
  };
  DateTime? _success;
  bool _current(BuildContext sheet) => mounted && sheet.mounted &&
      ModalRoute.isCurrentOf(sheet) == true && widget.active();

  Future<void> _refresh(BuildContext sheet) async {
    if (_busy || !_current(sheet)) return;
    final before = _history;
    setState(() => _busy = true);
    try {
      final data = await widget.refresh(() => _current(sheet));
      if (!sheet.mounted || !_current(sheet)) return;
      _data = data;
      _lastRefresh = (history: _history, failure: EndpointFailureClass.none);
      _success = DateTime.now().toUtc();
      showCampusToast(sheet, '目录已刷新');
    } catch (error, stack) {
      campusLog('[PluginHub] action=refresh errorType=${error.runtimeType}\n$stack');
      if (sheet.mounted && _current(sheet)) {
        // 第三方仓库没有镜像历史。本次未派发时也不能沿用上一次的验签错误。
        final history = _history;
        final failure = history != null && history != before && history.failure != EndpointFailureClass.none
            ? history.failure : widget.classifyFailure(error);
        _lastRefresh = (history: history, failure: failure);
        showCampusToast(sheet, '刷新目录失败');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy(String fingerprint) async {
    if (!mounted || _busy || !_current(context) || fingerprint != _data.fingerprint) return;
    try {
      await Clipboard.setData(ClipboardData(text: fingerprint));
      if (mounted && _current(context)) showCampusToast(context, '已复制公钥指纹');
    } catch (error, stack) {
      campusLog('[PluginHub] action=copy errorType=${error.runtimeType}\n$stack');
      if (mounted && _current(context)) showCampusToast(context, '复制公钥指纹失败');
    }
  }

  Widget? _failure(PluginCatalogStatus? status) {
    final last = _lastRefresh;
    final failure = last != null && last.history == status ? last.failure : status?.failure;
    if (failure == null || failure == EndpointFailureClass.none) return null;
    final palette = CampusPalette.of(context);
    final invalid = failure == EndpointFailureClass.signatureOrHashInvalid || failure == EndpointFailureClass.corruptContent;
    final reason = switch (failure) {
      EndpointFailureClass.timeout => status?.failure == failure ? '${status!.mirror.label} 超时' : '连接超时',
      EndpointFailureClass.rollbackDetected => '目录较旧',
      EndpointFailureClass.rateLimited => '请求过于频繁',
      EndpointFailureClass.policyDenied => '联网受限',
      _ => '请核对签名和网络',
    };
    final keep = _data.count == null ? '' : '，仍用已核验目录';
    return BalancedText(invalid ? '校验未通过，已拒绝新目录' : '本次刷新失败：$reason$keep',
        style: TextStyle(color: invalid ? palette.danger : palette.attentionText));
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
    stream: widget.routes?.changes,
    builder: (context, _) {
      final routes = _data.count == null ? null : widget.routes;
      final status = _history;
      final success = status?.success ?? _success;
      final current = routes?.mirrorSnapshot;
      final row = current?.candidates.where((r) => r.candidateId == current.currentCandidateId).firstOrNull;
      final danger = CampusPalette.of(context).danger;
      final body = SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 8, children: [
          Row(children: [
            Expanded(child: BalancedText(widget.name, style: Theme.of(context).textTheme.titleLarge)),
            IconButton(tooltip: '关闭', onPressed: _busy ? null : () => Navigator.maybePop(context),
                icon: const CampusIcon(CampusIcons.close)),
          ]),
          Align(alignment: Alignment.centerLeft, child: EndpointTag(widget.trust)),
          CampusFieldTable(rows: [
            if (_data.version case final version?) ('目录版本', 'v$version'),
            ('扩展数量', _data.count == null ? '未知' : '${_data.count}个'),
            ('上次成功', success == null ? '暂无记录' : formatCampusRelative(success.toIso8601String())),
          ]),
          ?_failure(status),
          if (row != null && routes != null)
            Material(
              borderRadius: BorderRadius.circular(16), color: campusSurfaceFill(context, solid: true),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: _busy ? null : () {
                  if (_current(context)) widget.pushSheet(context, (_) => _MirrorSheet(widget, routes, _refresh));
                },
                child: Padding(padding: const EdgeInsets.all(12), child: Row(spacing: 8, children: [
                  const CampusIcon(CampusIcons.speed, size: 20), const Text('下载线路'),
                  Expanded(child: Align(alignment: Alignment.centerRight,
                      child: DotSeparatedText('${row.label} · ${EndpointHealthPill.label(row)}'))),
                  const CampusIcon(CampusIcons.next, size: 20),
                ])),
              ),
            ),
          _refreshButton(_busy, () => _refresh(context)),
          TextButton.icon(
            onPressed: () => setState(() => _expanded = !_expanded),
            icon: CampusIcon(_expanded ? CampusIcons.collapse : CampusIcons.expand), label: const Text('公钥指纹'),
          ),
          if (_expanded) ...[
            SelectableText(widget.url.toString(), textDirection: TextDirection.ltr),
            if (_data.keyId case final id?) Text('密钥 ID  $id'),
            if (_data.fingerprint case final fp?) ...[
              SelectableText(fp, textDirection: TextDirection.ltr),
              TextButton.icon(onPressed: () => _copy(fp), icon: const CampusIcon(CampusIcons.copy), label: const Text('复制指纹')),
            ] else const Text('刷新仓库后可查看签名公钥'),
          ],
          if (widget.remove case final remove?) ...[
            const Divider(height: 1),
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: danger, iconColor: danger),
              onPressed: _busy ? null : () { if (_current(context)) remove(context); },
              icon: const CampusIcon(CampusIcons.delete), label: const Text('移除仓库'),
            ),
          ],
        ]),
      );
      return EndpointSheetLock(
        saving: _busy,
        child: CampusSheetPanel(child: GlassPanelScope(opaque: true, child: body)),
      );
    },
  );
}

Widget _refreshButton(bool busy, VoidCallback? refresh) => FilledButton.tonal(
  onPressed: busy ? null : refresh,
  child: CampusBusyContent(busy: busy, label: '刷新目录', busyLabel: '正在刷新', icon: const CampusIcon(CampusIcons.sync)),
);

class _MirrorSheet extends StatefulWidget {
  const _MirrorSheet(this.repo, this.routes, this.refresh);
  final PluginRepoSheet repo;
  final EndpointRoutePort routes;
  final Future<void> Function(BuildContext) refresh;

  @override
  State<_MirrorSheet> createState() => _MirrorSheetState();
}

class _MirrorSheetState extends State<_MirrorSheet> {
  final _pending = <String?, Completer<void>>{};
  (String, String)? _target;
  int _done = 0;
  bool _saving = false, _refreshing = false;

  void _cancel() {
    for (final stop in _pending.values) {
      if (!stop.isCompleted) stop.complete();
    }
  }

  Future<void> _probe([String? candidate]) async {
    if (!mounted || !widget.repo.active() || _saving || _refreshing || _pending.containsKey(null) ||
        _pending.containsKey(candidate) || candidate == null && _pending.isNotEmpty) {
      return;
    }
    final stop = Completer<void>();
    setState(() {
      _done = 0;
      _pending[candidate] = stop;
    });
    try {
      await Future.wait([
        for (final id in EndpointHubMirrorId.values)
          if (candidate == null || candidate == id.name)
            widget.repo.probe!.probeCatalog(widget.repo.repoId, id, stop.future).whenComplete(() {
              if (mounted && !stop.isCompleted) setState(() => _done++);
            }),
      ]);
    } catch (error, stack) {
      campusLog('[PluginHub] action=probe errorType=${error.runtimeType}\n$stack');
      if (mounted && widget.repo.active() && !stop.isCompleted) showCampusToast(context, '测速失败');
    } finally {
      if (mounted) setState(() => _pending.remove(candidate));
    }
  }

  Future<void> _select(String? candidate) async {
    if (!mounted || !widget.repo.active() || _saving || _refreshing) return;
    _cancel();
    setState(() {
      _saving = true;
      _target = candidate == null ? null : ('mirrors', candidate);
    });
    try {
      await widget.routes.selectMirror(candidate == null ? null : EndpointHubMirrorId.values.byName(candidate));
    } catch (error, stack) {
      campusLog('[PluginHub] action=select errorType=${error.runtimeType}\n$stack');
      if (mounted && widget.repo.active()) showCampusToast(context, '保存下载线路失败');
    } finally {
      if (mounted) setState(() { _saving = false; _target = null; });
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.repo.service,
    builder: (context, _) => StreamBuilder<void>(
      stream: widget.routes.changes,
      builder: (context, _) => EndpointRouteSheet(
        subtitle: 'SuperXD 插件中心', groups: [widget.routes.mirrorSnapshot],
        locked: !widget.repo.active(), saving: _saving || _refreshing, savingCandidate: _target,
        onSelect: (_, candidate) => _select(candidate), onReset: () => _select(null),
        onProbe: widget.repo.probe == null ? null : _probe, onCancel: _cancel,
        onProbeOne: widget.repo.probe == null ? null : (_, candidate) => _probe(candidate),
        probingCandidate: _pending.isEmpty || _pending.containsKey(null) ? null : ('mirrors', _pending.keys.first!),
        progress: _pending.containsKey(null) ? (_done, EndpointHubMirrorId.values.length) : null,
        header: Container(
          decoration: BoxDecoration(color: campusSurfaceFill(context, solid: true), borderRadius: BorderRadius.circular(16)),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 4, children: [
            const Row(spacing: 8, children: [CampusIcon(CampusIcons.privacy, size: 18), EndpointTag('已固定公钥')]),
            Row(spacing: 8, children: [
              Text('规范地址', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant)),
              Expanded(child: Text('${widget.repo.url.host}/…', maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurface))),
            ]),
            Row(spacing: 8, children: [
              Text('指纹', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant)),
              Expanded(child: Text('C97F…BA6E', maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: CampusPalette.of(context).onSurface, fontFeatures: const [FontFeature.tabularFigures()]))),
            ]),
          ]),
        ),
        footer: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: _refreshButton(_refreshing, _pending.isNotEmpty || _saving ? null : () async {
            if (!mounted || !widget.repo.active() || _refreshing || _saving) return;
            setState(() => _refreshing = true);
            await widget.refresh(context);
            if (mounted) setState(() => _refreshing = false);
          }),
        ),
        fixedFooter: const BalancedText('线路只影响下载，签名始终按固定公钥核对'),
      ),
    ),
  );
}
