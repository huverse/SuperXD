import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/application/quick_nav.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/page/quick_entry.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_glass_material.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';

// 编辑侧栏的常用（人工决策见 side_drawer.dart 的 SideDrawerPanel）：上面是常用，勾着、按住右边把手拖动排序；下面按分组列其余的，勾上接到常用末尾。
// 点了就存（同开屏画作的播放顺序页）。此刻看不见的（灰度关了、锁着）不列出来，存的时候原样留在末尾，看得见了还在常用里。
// 勾上、取消时那一行滑到新位置、中间的让开或补上，分组空了标题淡出（theme 的 CampusMove，11-23 用户录屏指出一下子跳过去）。
class QuickEditPage extends StatefulWidget {
  const QuickEditPage({super.key, required this.catalog, required this.nav});
  final QuickCatalog catalog;
  final QuickNav nav;

  @override
  State<QuickEditPage> createState() => _QuickEditPageState();
}

class _QuickEditPageState extends State<QuickEditPage> {
  late List<QuickEntry> _entries;
  late List<String> _saved;
  late Map<String, QuickEntry> _byId;
  late List<QuickEntry> _pinned;
  late Set<String> _groups;
  final _changes = <StreamSubscription<void>>[];
  final _moves = GlobalKey<CampusMoveScopeState>();

  @override
  void initState() {
    super.initState();
    _readCatalog(widget.catalog.entries());
    for (final changes in widget.catalog.changes) {
      _changes.add(changes.listen((_) {
        if (!mounted) return;
        final entries = widget.catalog.entries();
        if (entries.length != _byId.length || entries.any((entry) => !_byId.containsKey(entry.id))) {
          setState(() => _readCatalog(entries));
        }
      }));
    }
  }

  // 编辑期间也可能收回开关。以最新保存的顺序重新筛选，暂不可见的常用项仍随下次保存保留。
  void _readCatalog(List<QuickEntry> entries) {
    _entries = entries;
    _saved = widget.nav.prefs.pinned ?? widget.catalog.defaults;
    _byId = {for (final entry in entries) entry.id: entry};
    _pinned = [for (final id in _saved) ?_byId[id]];
    _groups = {for (final entry in _entries) entry.group};
  }

  @override
  void dispose() {
    for (final subscription in _changes) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }

  Future<void> _save() async {
    try {
      await widget.nav.pin([for (final entry in _pinned) entry.id, for (final id in _saved) if (!_byId.containsKey(id)) id]);
    } catch (error, stack) {
      campusLog('[QuickNav] action=pin errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '保存失败，请重试');
    }
  }

  void _toggle(QuickEntry entry) {
    if (_byId[entry.id] != entry) return;
    _moves.currentState!.move(() => setState(() {
      if (!_pinned.remove(entry)) _pinned.add(entry);
    }));
    unawaited(_save());
  }

  @override
  Widget build(BuildContext context) {
    final others = <String, List<QuickEntry>>{for (final group in _groups) group: []};
    for (final entry in _entries) {
      if (!_pinned.contains(entry)) others[entry.group]!.add(entry);
    }
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)),
        title: const Text('常用'),
      ),
      body: CampusScrollFade(child: SafeArea(bottom: false, child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: CampusMoveScope(key: _moves, child: CustomScrollView(slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.large, 0),
          sliver: SliverToBoxAdapter(child: _Heading('常用')),
        ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
          sliver: SliverReorderableList(
            key: ObjectKey(_pinned),
            itemCount: _pinned.length,
            // 拖起的卡片保持圆角，投影只画在卡片本身（让出下边距），同开屏画作的播放顺序页。
            proxyDecorator: (child, index, animation) => Stack(children: [
              Positioned.fill(bottom: CampusGap.small, child: FadeTransition(
                opacity: animation,
                child: DecoratedBox(decoration: BoxDecoration(borderRadius: BorderRadius.circular(24), boxShadow: campusFloatingShadow)),
              )),
              child,
            ]),
            onReorderItem: (oldIndex, newIndex) {
              setState(() => _pinned.insert(newIndex, _pinned.removeAt(oldIndex)));
              unawaited(_save());
            },
            itemBuilder: (context, index) => CampusMove(key: ValueKey(_pinned[index].id), id: _pinned[index].id, child: _Row(entry: _pinned[index], pinned: true, index: index, onToggle: _toggle)),
          ),
        ),
        SliverPadding(
          padding: campusScrollPadding(context, const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large)),
          sliver: SliverList.list(children: [
            for (final MapEntry(key: group, value: members) in others.entries) ...[
              // 分组空了标题留在树里、不占位置，再有条目时从原处淡入。
              CampusMove(key: ValueKey(('group', group)), id: ('group', group), present: members.isNotEmpty, child: _Heading(group)),
              for (final entry in members) CampusMove(key: ValueKey(entry.id), id: entry.id, child: _Row(entry: entry, pinned: false, onToggle: _toggle)),
            ],
          ]),
        ),
      ])))))),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(CampusGap.tight, CampusGap.large, CampusGap.tight, CampusGap.small),
    child: Semantics(header: true, child: Text(label, style: TextStyle(fontSize: CampusFontSize.secondary, color: CampusPalette.of(context).onSurfaceVariant))),
  );
}

class _Row extends StatelessWidget {
  const _Row({required this.entry, required this.pinned, required this.onToggle, this.index});
  final QuickEntry entry;
  final bool pinned;
  final ValueChanged<QuickEntry> onToggle;
  // 常用里的第几个（有它才有拖动把手）。
  final int? index;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final index = this.index;
    return Padding(
      padding: const EdgeInsets.only(bottom: CampusGap.small),
      child: CampusSurface(
        padding: const EdgeInsets.fromLTRB(CampusGap.tight, CampusGap.tight, CampusGap.tight, CampusGap.tight),
        onTap: () => onToggle(entry),
        child: Row(children: [
          Semantics(label: '把「${entry.title}」放进常用', child: Checkbox(value: pinned, onChanged: (_) => onToggle(entry))),
          CampusIcon(entry.icon, size: 20, color: palette.onSurfaceVariant),
          const SizedBox(width: CampusGap.medium),
          Expanded(child: Text(entry.title, style: TextStyle(fontSize: CampusFontSize.body, color: palette.onSurface))),
          // 拖动把手只是按住拖的把手，不是按钮：读屏给标签，不伪装成可点的按钮。
          if (index != null)
            ReorderableDragStartListener(
              index: index,
              child: Semantics(label: '按住拖动排序', child: const Padding(padding: EdgeInsets.all(CampusGap.medium), child: CampusIcon(CampusIcons.dragHandle))),
            )
          else
            const SizedBox(width: 48),
        ]),
      ),
    );
  }
}
