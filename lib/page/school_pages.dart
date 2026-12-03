import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/application/edu_schools.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/page/edu_plugins_page.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';

// [人工决策-2026-12-02 18:29:56] 选择学校与添加学校（用户看过效果图后说「可以」，见 docs/edu_plugins/platform.md 的 P2）：
// 登录页的「学校」字段推入选择学校页：搜索框、学校列表（下面一行写教务系统、内置还是自己添加，自己添加的写地址；当前所选浅激活色底加对勾；
// 自己添加的行尾 ⋯ 里删除，还有账号在用时不删、原样说明原因），最下面「添加学校」推入添加页：选教务系统、学校名称、教务地址，
// 一句授权说明，底部「添加」，错误在输入框下原地写。地址就是账号身份的来源，加了不能改，要换就删了重加。
// 选中的学校交回调用方；加好的学校直接当作选中交回。
// 12-03 起当前所选的对勾只在高对比度下画，插件来的学校多一行「本机插件，未审核」，见 _SchoolRow 上的人工决策。
Future<EduSchoolEntry?> pickSchool(BuildContext context, EduSchools schools, {String? selected}) =>
    Navigator.of(context).push(CampusPageRoute<EduSchoolEntry>(builder: (_) => SchoolPickerPage(schools: schools, selected: selected)));

// 学校下面那一行：教务系统 · 来源（内置、自己添加、插件）· 自己添加的地址。
String schoolDetail(EduSchoolEntry entry) => [entry.system.displayName, ...switch (entry.source) {
  SchoolSource.builtin => ['内置'],
  SchoolSource.custom => ['自己添加', entry.addressHostPort],
  SchoolSource.plugin => ['插件'],
}].join(' · ');

class SchoolPickerPage extends StatefulWidget {
  const SchoolPickerPage({super.key, required this.schools, this.selected});
  final EduSchools schools;
  final String? selected;

  @override
  State<SchoolPickerPage> createState() => _SchoolPickerPageState();
}

class _SchoolPickerPageState extends State<SchoolPickerPage> {
  final _query = TextEditingController();
  // 正在删除的学校：那一行原地转圈、点不了，删完再恢复（P2 审查 R3）。
  final _removing = <String>{};

  @override
  void initState() {
    super.initState();
    widget.schools.changes.addListener(_changed);
    _query.addListener(_changed);
  }

  @override
  void dispose() {
    widget.schools.changes.removeListener(_changed);
    _query.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _add() async {
    final added = await Navigator.of(context).push(CampusPageRoute<EduSchoolEntry>(builder: (_) => SchoolAddPage(schools: widget.schools)));
    if (added != null && mounted) Navigator.pop(context, added);
  }

  Future<void> _manage(BuildContext anchor, EduSchoolEntry entry) async {
    final action = await showCampusMenu<String>(anchor, items: const [CampusMenuItem(value: 'delete', label: '删除', icon: CampusIcons.delete, destructive: true)]);
    if (action != 'delete' || !mounted) return;
    final confirmed = await showCampusConfirm(context, title: '删除「${entry.profile.name}」？', message: '只删除这台手机上的学校配置。', action: '删除', destructive: true);
    if (!confirmed || !mounted || _removing.contains(entry.profile.id)) return;
    setState(() => _removing.add(entry.profile.id));
    final result = await widget.schools.removeCustom(entry.profile.id);
    if (!mounted) return;
    setState(() => _removing.remove(entry.profile.id));
    if (result.removed) {
      showCampusToast(context, '已删除');
    } else {
      await showCampusNotice(context, result.error ?? '没能删除，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final query = _query.text.trim();
    final found = widget.schools.search(query);
    final addable = widget.schools.addableSystems.isNotEmpty;
    return Scaffold(
      appBar: AppBar(leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)), title: const Text('选择学校')),
      body: CampusScrollFade(child: SafeArea(bottom: false, child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: ListView(
        padding: campusScrollPadding(context, const EdgeInsets.all(16)),
        children: [
          CampusSearchField(controller: _query, hint: '搜索学校名称或简称'),
          const SizedBox(height: CampusGap.large),
          if (found.isEmpty)
            Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8), child: Text('没有找到「$query」', style: TextStyle(fontSize: CampusFontSize.secondary, color: colors.onSurfaceVariant)))
          else
            CampusSurface(padding: const EdgeInsets.symmetric(vertical: 8), child: Column(children: [
              for (final entry in found) _SchoolRow(
                key: ValueKey(entry.profile.id),
                entry: entry,
                selected: entry.profile.id == widget.selected,
                removing: _removing.contains(entry.profile.id),
                onTap: () => Navigator.pop(context, entry),
                onManage: entry.isCustom ? (anchor) => _manage(anchor, entry) : null,
              ),
            ])),
          if (addable) ...[
            const SizedBox(height: CampusGap.large),
            CampusSurface(padding: const EdgeInsets.symmetric(vertical: 8), child: ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              leading: const CampusIcon(CampusIcons.add),
              title: const Text('添加学校'),
              subtitle: Text('选教务系统，填学校的教务地址', style: TextStyle(fontSize: CampusFontSize.secondary, color: colors.onSurfaceVariant)),
              trailing: const CampusIcon(CampusIcons.next),
              onTap: _add,
            )),
          ],
        ],
      ))))),
    );
  }
}

class _SchoolRow extends StatelessWidget {
  const _SchoolRow({super.key, required this.entry, required this.selected, required this.removing, required this.onTap, this.onManage});
  final EduSchoolEntry entry;
  final bool selected;
  final bool removing;
  final VoidCallback onTap;
  final void Function(BuildContext anchor)? onManage;

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final manage = onManage;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Material(type: MaterialType.transparency, child: ListTile(
        selected: selected,
        tileColor: selected ? colors.selectedFill : null,
        selectedTileColor: colors.selectedFill,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        title: Text(entry.profile.name, style: TextStyle(color: selected ? colors.primary : colors.onSurface, fontWeight: selected ? FontWeight.w600 : null)),
        subtitle: entry.unreviewed
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              DotSeparatedText(schoolDetail(entry), style: TextStyle(fontSize: CampusFontSize.secondary, color: colors.onSurfaceVariant)),
              const SizedBox(height: CampusGap.hairline),
              unreviewedPluginLine(),
            ])
          : DotSeparatedText(schoolDetail(entry), style: TextStyle(fontSize: CampusFontSize.secondary, color: colors.onSurfaceVariant)),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          // [人工决策-2026-12-03 17:58:14] 当前所选不再画对勾（用户看效果图时说对勾有点冗余，改 12-02 18:29:56 那条的「加对勾」）：
          // 浅激活色底加主色加粗已经表明选中，读屏照旧念已选中（ListTile.selected）；高对比度下浅底不够明显才补对勾，同选择标签 CampusGlassChip。
          if (selected && MediaQuery.highContrastOf(context)) CampusIcon(CampusIcons.check, color: colors.primary),
          if (removing)
            Semantics(label: '正在删除', child: const SizedBox.square(dimension: 48, child: Center(child: CampusLoader(size: 24))))
          else if (manage != null)
            Builder(builder: (anchor) => IconButton(tooltip: '更多', onPressed: () => manage(anchor), icon: CampusIcon(CampusIcons.manage, color: colors.onSurfaceVariant))),
        ]),
        onTap: removing ? null : onTap,
      )),
    );
  }
}

class SchoolAddPage extends StatefulWidget {
  const SchoolAddPage({super.key, required this.schools});
  final EduSchools schools;

  @override
  State<SchoolAddPage> createState() => _SchoolAddPageState();
}

class _SchoolAddPageState extends State<SchoolAddPage> {
  final _name = TextEditingController();
  final _address = TextEditingController();
  late String _system = widget.schools.addableSystems.first.adapterId;
  Map<String, String> _errors = const {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.schools.changes.addListener(_systemsChanged);
  }

  @override
  void dispose() {
    widget.schools.changes.removeListener(_systemsChanged);
    _name.dispose();
    _address.dispose();
    super.dispose();
  }

  // 选着的教务系统没了（12-03 审查 R3：在这页开着时经悬浮工具关掉开发者模式、或删掉了这个插件）：改回第一个并说一声，已填的名称与地址留着。
  void _systemsChanged() {
    if (!mounted) return;
    final systems = widget.schools.addableSystems;
    if (systems.any((system) => system.adapterId == _system)) return;
    setState(() => _system = systems.first.adapterId);
    showCampusToast(context, '所选的教务插件不能用了，已改回「${systems.first.fullName}」');
  }

  // 输入框下的错误写全、均衡折行（同主题默认的错误样式）：窄屏下「…教务地址」不截断，也不剩一个「址」单独成行（12-02 模拟器与排版扫描）。
  Widget? _fieldError(BuildContext context, String? message) {
    if (message == null) return null;
    final theme = Theme.of(context);
    return BalancedText(message, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error));
  }

  bool _unreviewed(String adapterId) => widget.schools.plugins?.byId(adapterId)?.unreviewed ?? false;

  // 添加页的说明行：图标对齐第一行文字，文字均衡折行；lines 是接在下面的地址，一行一个。
  Widget _note(IconData icon, Color color, String text, {List<String> lines = const []}) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Padding(padding: const EdgeInsets.only(top: 2), child: CampusIcon(icon, size: 18, color: color)),
    const SizedBox(width: CampusGap.small),
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      BalancedText(text, style: TextStyle(fontSize: CampusFontSize.secondary, color: color)),
      for (final line in lines) Padding(padding: const EdgeInsets.only(top: CampusGap.tight), child: Text(line, style: TextStyle(fontSize: CampusFontSize.secondary, color: color))),
    ])),
  ]);

  // 账号去向（12-03 审查 R4：按教务系统的来源写）：内置的直接发到填的地址；插件的先交给插件，再由它发到清单声明的地址，
  // 也就是填的这个地址（清单写了 $school 才算）与插件写死的固定地址，固定地址逐个列出（同插件详情的权限）。
  List<Widget> _destination(CampusPalette colors) {
    final id = _info.adapterId;
    final manifest = widget.schools.plugins?.byId(id)?.package.manifest;
    if (manifest == null) return [_note(CampusIcons.info, colors.onSurfaceVariant, '学号和密码会直接发到这个地址，请只填学校官方的教务系统。')];
    final school = manifest.network.any((network) => network.origin == r'$school');
    final fixed = {for (final network in manifest.network) if (network.origin != r'$school') network.origin}.toList();
    final where = school ? (fixed.isEmpty ? '这个地址。' : '这个地址，以及：') : '这些地址：';
    return [
      // 长文案：插件能拿到学号和密码、会发到哪里，是账号授权说明，不能省。
      _note(CampusIcons.warning, colors.attentionText, '${_unreviewed(id) ? '这个教务系统来自未审核的本机插件，' : ''}学号和密码会先交给插件，再由它发到$where', lines: fixed),
      if (school) ...[
        const SizedBox(height: CampusGap.small),
        _note(CampusIcons.info, colors.onSurfaceVariant, '请只填学校官方的教务系统。'),
      ],
    ];
  }

  // 选着的系统刚没了、监听还没改回时也不出错：找不到先按第一个画。
  EduSystemInfo get _info {
    final systems = widget.schools.addableSystems;
    return systems.firstWhere((system) => system.adapterId == _system, orElse: () => systems.first);
  }

  Future<void> _submit() async {
    if (_busy) return;
    final checked = widget.schools.check(_system, _name.text, _address.text);
    if (!checked.ok) {
      setState(() => _errors = checked.errors);
      if (checked.errors['adapterId'] case final error?) await showCampusNotice(context, error);
      return;
    }
    setState(() {
      _errors = const {};
      _busy = true;
    });
    final result = await widget.schools.addCustom(_system, _name.text, _address.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _errors = result.errors;
    });
    if (result.entry case final entry?) {
      Navigator.pop(context, entry);
    } else if (result.error case final error?) {
      await showCampusNotice(context, error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final systems = widget.schools.addableSystems;
    return Scaffold(
      appBar: AppBar(leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)), title: const Text('添加学校')),
      body: Column(children: [
        Expanded(child: CampusScrollFade(child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            CampusSurface(padding: const EdgeInsets.all(20), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              CampusMenuField<String>(
                label: '教务系统',
                value: _info.adapterId,
                items: [for (final system in systems) CampusMenuItem(value: system.adapterId, label: _unreviewed(system.adapterId) ? '${system.fullName}（本机插件）' : system.fullName)],
                onChanged: _busy ? null : (value) => setState(() => _system = value),
              ),
              SizedBox(height: campusFieldGap(context)),
              TextField(
                controller: _name, enabled: !_busy, textInputAction: TextInputAction.next,
                onChanged: (_) => setState(() => _errors = {..._errors}..remove('name')),
                style: const TextStyle(fontSize: CampusFontSize.body),
                decoration: InputDecoration(labelText: '学校名称', error: _fieldError(context, _errors['name'])),
              ),
              SizedBox(height: campusFieldGap(context)),
              TextField(
                controller: _address, enabled: !_busy, keyboardType: TextInputType.url, autocorrect: false, enableSuggestions: false,
                textInputAction: TextInputAction.done, onSubmitted: (_) => unawaited(_submit()),
                onChanged: (_) => setState(() => _errors = {..._errors}..remove('address')),
                style: const TextStyle(fontSize: CampusFontSize.body),
                decoration: InputDecoration(labelText: '教务地址', hintText: _info.addressExample, error: _fieldError(context, _errors['address'])),
              ),
              const SizedBox(height: CampusGap.medium),
              // 账号授权说明：学号和密码发到哪里，地址只能由用户自己确认；插件的写明先交给插件（人工决策见 edu_plugins_page.dart 文件头）。
              ..._destination(colors),
            ])),
          ],
        ))))),
        CampusToastAnchor(child: SafeArea(top: false, child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: SizedBox(width: double.infinity, child: FilledButton(
            style: campusProminent,
            onPressed: _busy ? null : () => unawaited(_submit()),
            child: CampusBusyContent(busy: _busy, label: '添加', busyLabel: '正在添加', icon: const CampusIcon(CampusIcons.add)),
          )),
        ))),
      ]),
    );
  }
}
