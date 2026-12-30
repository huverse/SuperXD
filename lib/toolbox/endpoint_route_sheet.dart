import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/glass_panel.dart';

Color _fill(CampusPalette p, Color tone, [bool pressed = false]) =>
    Color.alphaBlend(tone.withValues(alpha: pressed ? .16 : .08), p.surface);

TextStyle _style(BuildContext context, Color tone) {
  final ink = CampusPalette.of(context).onSurface;
  return Theme.of(context).textTheme.bodyMedium!.copyWith(
    fontSize: CampusFontSize.secondary, fontWeight: FontWeight.w600, height: 20 / 14,
    fontFeatures: const [FontFeature.tabularFigures()],
    color: MediaQuery.highContrastOf(context) ? ink : Color.lerp(tone, ink, .22),
  );
}

class EndpointTag extends StatelessWidget {
  const EndpointTag(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    return Container(
      decoration: BoxDecoration(color: _fill(p, p.onSurfaceVariant), borderRadius: BorderRadius.circular(6)),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: BalancedText(label, style: _style(context, p.onSurfaceVariant)),
    );
  }
}

/// 非测速的只读状态沿用健康胶囊的实底、图标和文字对比度。
class EndpointStatusPill extends StatelessWidget {
  const EndpointStatusPill(this.label, {super.key, required this.tone, required this.icon});
  final String label;
  final Color tone;
  final IconData icon;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: ShapeDecoration(color: _fill(CampusPalette.of(context), tone), shape: const StadiumBorder()),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(mainAxisSize: MainAxisSize.min, spacing: CampusGap.tight, children: [
        CampusIcon(icon, size: 14, color: tone),
        Flexible(child: BalancedText(label, style: _style(context, tone))),
      ]),
    ),
  );
}

class EndpointHealthPill extends StatefulWidget {
  const EndpointHealthPill(this.snapshot, {super.key, this.onTap, this.semanticsLabel});
  final EndpointCandidateSnapshot snapshot;
  final VoidCallback? onTap;
  final String? semanticsLabel;

  static String label(EndpointCandidateSnapshot s) => switch (s.status) {
    EndpointHealthStatus.unknown => s.isProbing ? '测速中' :
        s.failureClass == EndpointFailureClass.localQueueExhausted ? '未测完' : '未测速',
    EndpointHealthStatus.probing => '测速中',
    EndpointHealthStatus.available => s.rttMs == null ? '可用' : '${s.rttMs}ms',
    EndpointHealthStatus.challengeRequired => '需验证',
    EndpointHealthStatus.rateLimited => '限流',
    EndpointHealthStatus.timeout => '超时',
    EndpointHealthStatus.unreachable => '不可达',
    EndpointHealthStatus.blocked => '联网受限',
    EndpointHealthStatus.verificationFailed => '校验未通过',
    EndpointHealthStatus.rollbackRejected => '目录较旧',
  };

  // 可点读数在列表里用短标签，读屏和面板保留完整原因。
  static String _inlineLabel(EndpointCandidateSnapshot s) =>
      s.status == EndpointHealthStatus.verificationFailed ? '校验失败' : label(s);

  // 图源行按与实际胶囊相同的字形、间距和前导量宽。
  static double width(BuildContext context, EndpointCandidateSnapshot s) {
    final text = campusTextWidth(context, _inlineLabel(s), style: _style(context, CampusPalette.of(context).onSurfaceVariant));
    if (s.status == EndpointHealthStatus.unknown && !s.isProbing) return text + 18;
    return text + 12 + 8 + 14 + (_dot(s) ? 8 : 14);
  }

  // 重测保留旧读数，前导从 8dp 圆点改为 14dp 进度环。按四位毫秒和所有状态中最宽的组合预留。
  static double maxInlineWidth(BuildContext context) {
    var widest = kMinInteractiveDimension;
    for (final status in EndpointHealthStatus.values) {
      final measured = width(context, EndpointCandidateSnapshot(
        candidateId: '', label: '', host: '', status: status, isProbing: true, rttMs: 9999,
      ));
      if (measured > widest) widest = measured;
    }
    return widest;
  }

  static bool _dot(EndpointCandidateSnapshot s) =>
      !s.isProbing && s.status != EndpointHealthStatus.probing && s.status != EndpointHealthStatus.unknown &&
      (s.status == EndpointHealthStatus.available || s.isStale());

  @override
  State<EndpointHealthPill> createState() => _EndpointHealthPillState();
}

class _EndpointHealthPillState extends State<EndpointHealthPill> {
  bool _pressed = false;
  Timer? _expiry;

  @override
  void initState() {
    super.initState();
    _updateExpiry();
  }

  @override
  void didUpdateWidget(EndpointHealthPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.snapshot.probedAt != widget.snapshot.probedAt || (oldWidget.onTap == null) != (widget.onTap == null)) {
      _updateExpiry();
    }
  }

  void _updateExpiry() {
    // 弹层按组更新，列表仅为可见、有读数的胶囊安排一次失效。
    _expiry?.cancel();
    final at = widget.snapshot.probedAt;
    if (widget.onTap == null || at == null) return;
    final delay = at.add(EndpointCandidateSnapshot.ttl).difference(DateTime.now());
    if (delay > Duration.zero) _expiry = Timer(delay, () => setState(() {}));
  }

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context), s = widget.snapshot;
    final probing = s.isProbing || s.status == EndpointHealthStatus.probing;
    final plain = !probing && s.status == EndpointHealthStatus.unknown;
    final tone = probing || s.isStale() ? p.onSurfaceVariant : switch (s.status) {
      EndpointHealthStatus.available => s.isSlow ? p.attentionText : p.tagColors[2],
      EndpointHealthStatus.challengeRequired || EndpointHealthStatus.rateLimited ||
        EndpointHealthStatus.rollbackRejected => p.attentionText,
      EndpointHealthStatus.timeout || EndpointHealthStatus.unreachable || EndpointHealthStatus.verificationFailed => p.danger,
      _ => p.onSurfaceVariant,
    };
    final icon = switch (s.status) {
      EndpointHealthStatus.challengeRequired || EndpointHealthStatus.rollbackRejected => CampusIcons.shieldAlert,
      EndpointHealthStatus.rateLimited => CampusIcons.timer,
      EndpointHealthStatus.blocked => CampusIcons.cloudOff,
      _ => CampusIcons.failed,
    };
    final child = Container(
      decoration: plain ? null : ShapeDecoration(color: _fill(p, tone, _pressed), shape: const StadiumBorder()),
      padding: plain ? null : const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(mainAxisSize: MainAxisSize.min, spacing: 4, children: [
        if (probing) CampusLoader(size: 14, color: tone, delay: Duration.zero)
        else if (EndpointHealthPill._dot(s))
          Container(width: 8, height: 8, decoration: BoxDecoration(
            color: s.isStale() ? null : tone, shape: BoxShape.circle,
            border: s.isStale() ? Border.all(color: tone, width: 1.5) : null,
          ))
        else if (!plain) CampusIcon(icon, size: 14, color: tone),
        Flexible(child: BalancedText(widget.onTap == null ? EndpointHealthPill.label(s) : EndpointHealthPill._inlineLabel(s),
            style: _style(context, tone))),
        if (widget.onTap != null) CampusIcon(CampusIcons.next, size: 14, color: tone),
      ]),
    );
    if (widget.onTap == null) return child;
    return Semantics(
      container: true, button: true, label: widget.semanticsLabel,
      excludeSemantics: widget.semanticsLabel != null, onTap: widget.onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque, excludeFromSemantics: true, onTap: widget.onTap,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          child: Center(widthFactor: 1, heightFactor: 1, child: child),
        ),
      ),
    );
  }
}

Widget _heading(BuildContext context, String title, [String? subtitle]) {
  final text = Theme.of(context).textTheme;
  return Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
    child: Row(children: [
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Semantics(header: true, child: BalancedText(title, style: text.titleLarge)),
        if (subtitle != null) Text(subtitle, style: text.bodyMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
      ])),
      SizedBox.square(dimension: 48, child: IconButton(
        tooltip: '关闭', icon: const CampusIcon(CampusIcons.close, size: 20), onPressed: () => Navigator.maybePop(context),
      )),
    ]),
  );
}

typedef _Action = (String, IconData, VoidCallback?);

Widget _actions(List<_Action> actions, {bool prominent = false}) => LayoutBuilder(builder: (context, bounds) {
  final style = Theme.of(context).filledButtonTheme.style?.textStyle?.resolve({});
  final half = (bounds.maxWidth - 8) / 2;
  final pair = actions.length == 2 && actions.every((a) => campusTextWidth(context, a.$1, style: style) + 48 <= half);
  const button = ButtonStyle(padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 10, vertical: 7)));
  return Wrap(spacing: 8, runSpacing: 4, children: [
    for (final (index, (name, icon, tap)) in actions.indexed)
      SizedBox(width: pair ? half : bounds.maxWidth, child: index == (prominent ? 1 : 0)
          ? FilledButton.icon(style: prominent ? campusProminent.merge(button) : button, onPressed: tap,
              icon: CampusIcon(icon, size: 20), label: BalancedText(name))
          : TextButton.icon(style: button, onPressed: tap, icon: CampusIcon(icon, size: 20), label: BalancedText(name))),
  ]);
});

/// 系统返回和遮罩点击经 PopScope，向下拖动还要先于系统 BottomSheet 接管手势。
class EndpointSheetLock extends StatelessWidget {
  const EndpointSheetLock({super.key, required this.saving, required this.child, this.locked = false, this.onClosed});

  final bool saving, locked;
  final VoidCallback? onClosed;
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: !saving,
    onPopInvokedWithResult: (popped, _) { if (popped) onClosed?.call(); },
    child: GestureDetector(
      behavior: HitTestBehavior.opaque, excludeFromSemantics: true,
      onVerticalDragStart: saving ? (_) {} : null,
      child: AbsorbPointer(absorbing: saving || locked, child: child),
    ),
  );
}

/// 只消费当前快照。授权、探测任务及提交由调用方持有，显示面板不会触发联网。
class EndpointRouteSheet extends StatefulWidget {
  const EndpointRouteSheet({
    super.key, required this.subtitle, required this.groups, this.onProbe, this.onCancel, this.onReset,
    this.onProbeOne, this.onSelect, this.canProbe, this.saving = false, this.savingCandidate, this.probingCandidate,
    this.progress, this.header, this.footer, this.fixedFooter, this.diagnostic, this.onEdit, this.onVerify,
    this.locked = false, this.groupHeader, this.disabledReason, this.candidateNote,
    this.hasManualSelection, this.allowPinCurrent = false,
  });

  final String subtitle;
  final List<EndpointGroupSnapshot> groups;
  final VoidCallback? onProbe, onCancel, onReset, onEdit, onVerify;
  final void Function(String groupId, String candidateId)? onProbeOne, onSelect;
  final bool Function(String, String)? canProbe;
  final String? Function(String, String)? disabledReason;
  final List<String> Function(String, String)? candidateNote;
  // 手选可能因访问方式临时停用，保留撤销入口。自动所选线路也可以被用户固定。
  final bool? hasManualSelection;
  final bool saving, locked, allowPinCurrent;
  final (String, String)? savingCandidate, probingCandidate;
  final (int, int)? progress;
  final Widget? header, footer, fixedFooter;
  final Widget? Function(EndpointGroupSnapshot)? groupHeader;
  final String? diagnostic;

  @override
  State<EndpointRouteSheet> createState() => _EndpointRouteSheetState();
}

class _EndpointRouteSheetState extends State<EndpointRouteSheet> with WidgetsBindingObserver {
  Timer? _wakeup;
  bool get _saving => widget.saving || widget.savingCandidate != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(EndpointRouteSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.locked && !oldWidget.locked) oldWidget.onCancel?.call();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) widget.onCancel?.call();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _wakeup?.cancel();
    widget.onCancel?.call();
    super.dispose();
  }

  bool _probeBlocked(EndpointCandidateSnapshot current) {
    if (widget.probingCandidate != null) return true;
    if (widget.groups.first.scope != EndpointScope.animeBangumi) return current.cooling();
    return !widget.groups.any((g) => g.candidates.any((c) => !c.cooling() &&
        widget.canProbe?.call(g.groupId, c.candidateId) != false));
  }

  Widget _summary(EndpointGroupSnapshot group) {
    final text = Theme.of(context).textTheme;
    final current = group.candidates.where((c) => c.candidateId == group.currentCandidateId).firstOrNull
        ?? const EndpointCandidateSnapshot(candidateId: '', label: '自动', host: '');
    final mode = switch (group.selectionOrigin) {
      EndpointSelectionOrigin.auto => '自动',
      EndpointSelectionOrigin.manual => '手动选择',
      EndpointSelectionOrigin.autoSwitched => '刚刚自动切换',
    };
    final at = current.probedAt;
    final needsVerification = current.status == EndpointHealthStatus.challengeRequired;
    final details = current.cooling() ? '${formatCampusClock(current.retryAfter!)} 后可重试'
        : needsVerification ? '需要网页验证'
        : widget.diagnostic != null ? '只检查能否连上，不验证账号'
        : at == null ? mode : '${formatCampusRelative(at.toIso8601String())}测速 · $mode';
    final progress = widget.progress;
    final actions = <_Action>[
      if (widget.onVerify != null && needsVerification) ('进行验证', CampusIcons.shieldAlert, widget.onVerify),
      if (progress != null) ('停止 ${progress.$1}/${progress.$2}', CampusIcons.stop, widget.onCancel)
      else if (widget.onProbe != null)
        ('重新测速', CampusIcons.sync, _probeBlocked(current) ? null : widget.onProbe),
      if (!needsVerification || widget.onVerify == null)
        if (widget.onEdit != null) ('编辑图源', CampusIcons.edit, widget.onEdit)
        else if (widget.onReset != null &&
            (widget.hasManualSelection ?? widget.groups.any((g) => g.selectionOrigin == EndpointSelectionOrigin.manual)))
          ('恢复自动', CampusIcons.restore, widget.onReset),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text.rich(TextSpan(children: [
        if (widget.diagnostic == null)
          TextSpan(text: '当前 ', style: TextStyle(color: CampusPalette.of(context).onSurfaceVariant)),
        TextSpan(text: widget.diagnostic == null ? current.label : widget.subtitle),
        if (widget.diagnostic != '') TextSpan(text: ' · ${widget.diagnostic ?? EndpointHealthPill.label(current)}'),
      ]), style: text.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
      DotSeparatedText(details, style: text.bodyMedium),
      if (actions.isNotEmpty) _actions(actions),
    ]);
  }

  Widget _host(String host, TextStyle? style) => LayoutBuilder(builder: (context, bounds) => Text(
    campusTextWidth(context, host, style: style) > bounds.maxWidth ? host.replaceAll('.', '.\u200b') : host,
    semanticsLabel: host, style: style,
  ));

  Widget _candidate(EndpointGroupSnapshot group, EndpointCandidateSnapshot c) {
    final p = CampusPalette.of(context), text = Theme.of(context).textTheme;
    final key = (group.groupId, c.candidateId);
    final diagnostic = widget.diagnostic != null;
    final current = c.candidateId == group.currentCandidateId;
    final disabled = widget.disabledReason?.call(key.$1, key.$2);
    final manualOnly = disabled == null && widget.canProbe?.call(key.$1, key.$2) == false;
    final canPin = widget.allowPinCurrent && group.selectionOrigin != EndpointSelectionOrigin.manual;
    final selectable = !diagnostic && disabled == null && (!current || canPin) && widget.onSelect != null &&
        c.status != EndpointHealthStatus.verificationFailed;
    final selected = current && !diagnostic;
    final reason = disabled ?? switch (c.status) {
      EndpointHealthStatus.challengeRequired => '需要网页验证',
      EndpointHealthStatus.rateLimited => c.cooling() ? '${formatCampusClock(c.retryAfter!)} 后可重试' : '请求过于频繁',
      EndpointHealthStatus.timeout => '连接超时',
      EndpointHealthStatus.unreachable => '连接失败',
      EndpointHealthStatus.verificationFailed => group.scope == EndpointScope.pluginHub ? '已拒绝新目录' : '响应内容异常',
      EndpointHealthStatus.rollbackRejected => '仍用已核验目录',
      _ => null,
    };
    final evidence = switch (c.evidence) {
      EndpointEvidenceLevel.none => null,
      EndpointEvidenceLevel.connectivity => '仅连通',
      EndpointEvidenceLevel.protocolValid => '响应正常',
      EndpointEvidenceLevel.contentVerified => '已核验',
    };
    final tags = [
      if (selected) '当前',
      if (!diagnostic && disabled == null && c.isRecommended && c.status == EndpointHealthStatus.available &&
          !c.isStale() && c.evidence.index >= EndpointEvidenceLevel.protocolValid.index) '推荐',
      ?evidence,
    ];
    final color = selected ? p.accentText : p.outline;
    return Material(
      key: ValueKey(key), color: selected ? p.selectedFill : Colors.transparent,
      child: Row(children: [
        Expanded(child: Semantics(
          selected: selected, button: !diagnostic, enabled: selectable,
          child: InkWell(
            onTap: selectable ? () => widget.onSelect!(key.$1, key.$2) : null,
            child: Container(
              constraints: BoxConstraints(minHeight: tags.isEmpty ? 74 : 102),
              padding: const EdgeInsets.all(12),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: [
                if (!diagnostic)
                  widget.savingCandidate == key ? const CampusLoader(size: 20, delay: Duration.zero)
                      : Container(width: 20, height: 20, alignment: Alignment.center, decoration: BoxDecoration(
                          shape: BoxShape.circle, border: Border.all(color: color, width: 1.5)),
                        child: selected ? Container(width: 8, height: 8,
                            decoration: BoxDecoration(shape: BoxShape.circle, color: color)) : null),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 4, children: [
                  Wrap(alignment: WrapAlignment.spaceBetween, spacing: 8, runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center, children: [
                    c.label == c.host ? _host(c.host, text.bodyLarge) : BalancedText(c.label, style: text.bodyLarge),
                    if (manualOnly) Text('仅手动', style: text.bodyMedium) else EndpointHealthPill(c),
                  ]),
                  if (c.host.isNotEmpty && c.host != c.label) _host(c.host, text.bodyMedium),
                  if (disabled == null)
                    for (final note in widget.candidateNote?.call(key.$1, key.$2) ?? const <String>[])
                      BalancedText(note, style: text.bodyMedium),
                  if (reason != null)
                    BalancedText(disabled != null || c.statusCode == null ? reason : '$reason（${c.statusCode}）', style: text.bodyMedium),
                  if (tags.isNotEmpty) Wrap(spacing: 4, runSpacing: 4, children: [for (final t in tags) EndpointTag(t)]),
                ])),
              ]),
            ),
          ),
        )),
        if (widget.onProbeOne != null && !manualOnly)
          SizedBox.square(dimension: 48, child: IconButton(
            tooltip: '重新测速 ${c.label}',
            onPressed: _saving || c.isProbing || c.cooling() || disabled != null || widget.progress != null ||
                widget.probingCandidate == key ? null : () => widget.onProbeOne!(key.$1, key.$2),
            icon: widget.probingCandidate == key || c.isProbing && widget.progress == null
                ? const CampusLoader(size: 20, delay: Duration.zero)
                : const CampusIcon(CampusIcons.sync, size: 20),
          )),
      ]),
    );
  }

  Widget _group(EndpointGroupSnapshot group) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    if (widget.groupHeader?.call(group) case final header?) header
    else if (group.label.isNotEmpty && group.scope != EndpointScope.pluginHub && widget.diagnostic == null)
      Padding(padding: const EdgeInsets.only(top: 16, bottom: 8),
          child: Semantics(header: true, child: BalancedText(group.label, style: Theme.of(context).textTheme.titleMedium))),
    Material(
      color: campusSurfaceFill(context, solid: true), borderRadius: BorderRadius.circular(16), clipBehavior: Clip.antiAlias,
      child: Column(children: [
        for (final (index, c) in group.candidates.indexed) ...[
          if (index != 0) const Divider(height: 1),
          _candidate(group, c),
        ],
      ]),
    ),
  ]);

  @override
  Widget build(BuildContext context) {
    _wakeup?.cancel();
    final now = DateTime.now();
    final times = [
      for (final c in widget.groups.expand((g) => g.candidates)) ...[
        if (c.cooling()) c.retryAfter!,
        if (c.probedAt != null && !c.isStale(now)) c.probedAt!.add(EndpointCandidateSnapshot.ttl),
      ],
    ]..sort();
    if (times.isNotEmpty) _wakeup = Timer(times.first.difference(now), () => setState(() {}));
    final primary = widget.groups.where((g) => g.candidates.isNotEmpty).firstOrNull;
    return EndpointSheetLock(
      saving: _saving, locked: widget.locked, onClosed: widget.onCancel,
      child: CampusSheetPanel(
        initialMaxFraction: .78,
        child: CampusGlassScope(mode: CampusGlassMode.off, capped: false,
            child: GlassPanelScope(opaque: true, child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _heading(context, '线路与测速', widget.subtitle),
          if (primary != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: _summary(primary)),
          Flexible(child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (widget.header != null)
                Padding(padding: EdgeInsets.only(bottom: primary?.scope == EndpointScope.animeBangumi ? 0 : 8),
                    child: widget.header),
              for (final group in widget.groups) _group(group),
              if (widget.footer != null) Material(type: MaterialType.transparency, child: widget.footer),
            ]),
          )),
          if (widget.fixedFooter != null) ...[
            Divider(height: 1, color: CampusPalette.of(context).outlineSubtle),
            Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 10), child: widget.fixedFooter),
          ],
        ]))),
      ),
    );
  }
}

Future<bool> showCoverRelayConsentSheet(
  BuildContext context, {
  Future<bool?> Function(BuildContext, WidgetBuilder)? pushSheet,
}) async {
  Widget build(BuildContext context) => CampusSheetPanel(child: GlassPanelScope(opaque: true, child: Column(
    mainAxisSize: MainAxisSize.min, children: [
      _heading(context, '开启封面大陆中继？'),
      Flexible(child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
          const BalancedText('官方图床连不上时，由 wsrv.nl 代取公开封面。'),
          for (final (icon, heading, body) in [
            (CampusIcons.info, '对方会收到', '你的 IP 地址和公开图片路径'),
            (CampusIcons.privacy, '不会发送', '账号凭据、私服封面和漫画正文'),
          ]) Row(spacing: 8, crossAxisAlignment: CrossAxisAlignment.start, children: [
            CampusIcon(icon, size: 20, color: CampusPalette.of(context).onSurfaceVariant),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(heading, style: Theme.of(context).textTheme.titleMedium),
              BalancedText(body, style: Theme.of(context).textTheme.bodyMedium),
            ])),
          ]),
          _actions([
            ('取消', CampusIcons.close, () => Navigator.pop(context, false)),
            ('开启', CampusIcons.image, () => Navigator.pop(context, true)),
          ], prominent: true),
        ]),
      )),
    ],
  )));
  return await (pushSheet == null ? showCampusSheet<bool>(context: context, builder: build) : pushSheet(context, build)) == true;
}
