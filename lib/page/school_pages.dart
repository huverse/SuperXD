import 'dart:async';

import 'package:flutter/foundation.dart';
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
// [人工决策-2026-12-03 22:47:01] 选择学校的分组与原地下载（P4，用户看过效果图 mock/p4_row1.png 后选推荐）：分「这台手机上可用」
// 「需要下载」「暂不可用」三组（只有一组时不写组名）；目录里的配置型学校写「SuperXD 收录」（目录维护者的显示名，统一归目录维护者
// 是 edu_schools.dart 的 21:45:17 那条），签名插件的学校多一行维护者与审核，要下载的带大小，暂不可用的写原因、点不了；
// 点要下载的学校就在那一行原地显示进度与取消，下好先弹授权说明，同意后直接选中回到登录页，不同意留在本页（插件不删，登录前还会问）；
// 这一页开着时每所学校留在第一次出现的组里、按第一次出现的先后排，下载好那一行原地变样、不跳组。页底「教务插件」入口见 edu_plugins_page.dart 文件头。
Future<EduSchoolEntry?> pickSchool(BuildContext context, EduSchools schools, {String? selected}) =>
    Navigator.of(context).push(CampusPageRoute<EduSchoolEntry>(name: 'SchoolPickerPage', builder: (_) => SchoolPickerPage(schools: schools, selected: selected)));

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
  // 这一页开着时每所学校第一次出现的先后与组（人工决策见文件头 12-03 22:47:01）。
  final _seen = <String, (int, EduSchoolAvailability)>{};
  List<EduSchoolEntry>? _cachedSchools;
  String? _cachedQuery;
  List<EduSchoolEntry> _cachedFound = const [];
  List<(String, List<EduSchoolEntry>)> _cachedGroups = const [];

  static bool _sameEntry(EduSchoolEntry a, EduSchoolEntry b) =>
      identical(a, b) ||
      (a.profile == b.profile &&
          a.availability == b.availability &&
          a.source == b.source &&
          a.downloadBytes == b.downloadBytes &&
          a.downloadName == b.downloadName &&
          a.unreviewed == b.unreviewed &&
          a.isCustom == b.isCustom &&
          a.directoryMaintainer == b.directoryMaintainer &&
          listEquals(a.maintainers, b.maintainers));

  static bool _sameSchools(List<EduSchoolEntry>? a, List<EduSchoolEntry> b) {
    if (identical(a, b)) return true;
    if (a == null || a.length != b.length) return false;
    for (var index = 0; index < a.length; index++) {
      if (!_sameEntry(a[index], b[index])) return false;
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    // 打开时距上次超过一小时就检查目录（间隔由编排判断）；等这一帧建好再发，「开始检查」的通知不落在构建期间。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(widget.schools.plugins?.distribution?.refresh(fromPage: true));
    });
  }

  @override
  void didUpdateWidget(SchoolPickerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.schools != widget.schools) {
      _cachedSchools = null;
      _cachedQuery = null;
    }
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final added = await Navigator.of(context).push(CampusPageRoute<EduSchoolEntry>(name: 'SchoolAddPage', builder: (_) => SchoolAddPage(schools: widget.schools)));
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

  // 点要下载的学校：下好插件先弹授权说明，同意了直接选中回到登录页；没同意、失败（原样写原因）或自己取消都留在本页。
  // 装着旧版而新版才收录这所学校时，新版多要权限（或旧版没同意过）就成了待同意的候选：已有和目录一致的候选直接问，下好才成候选的接着问，
  // 同意时由编排下载换上（外部审查 1.1，12-04：原来点了只是再下一遍、静默留在「需要下载」）。
  Future<void> _download(EduSchoolEntry entry) async {
    final plugins = widget.schools.plugins;
    final distribution = plugins?.distribution;
    if (plugins == null || distribution == null) return;
    final id = entry.profile.adapterId;
    if (eduCandidate(plugins, id) == null) {
      final result = await distribution.install(id);
      if (!mounted) return;
      final plugin = result.plugin;
      if (plugin == null && eduCandidate(plugins, id) == null) return showEduPluginFailure(context, result);
      if (plugin != null && plugins.consented(plugin)) return _pick(entry);
    }
    if (!mounted || !await showEduPluginConsent(context, plugins, id, school: entry.profile)) return;
    _pick(entry);
  }

  void _pick(EduSchoolEntry entry) {
    final picked = widget.schools.byId(entry.profile.id);
    if (mounted && picked?.availability == EduSchoolAvailability.available) Navigator.pop(context, picked);
  }

  // 暂不可用的原因：目录里的版本要新版应用；装着的签名插件下架了或要新版应用；自己添加的学校所用的插件删掉了（外部审查 2.2）。
  String _reason(EduSchoolEntry entry) {
    final plugins = widget.schools.plugins;
    final installed = plugins?.byId(entry.profile.adapterId);
    if (entry.isCustom && entry.downloadName == null && installed == null) return '插件已删除';
    if (entry.downloadName != null || plugins == null || installed == null) return '需要新版应用';
    return eduUnavailableReason(plugins, installed) ?? '需要新版应用';
  }

  // 学校下面的几行（每行一句「甲 · 乙」）：教务系统与来源；签名插件的学校再写维护者与审核，要下载的带上大小。
  List<String> _lines(EduSchoolEntry entry) {
    final system = entry.system.displayName;
    if (entry.availability == EduSchoolAvailability.incompatible) return ['$system · ${_reason(entry)}'];
    if (entry.isCustom) return ['$system · 自己添加 · ${entry.addressHostPort}'];
    if (entry.source == SchoolSource.builtin) return ['$system · 内置'];
    if (entry.directoryMaintainer) return ['$system · SuperXD 收录'];
    if (entry.unreviewed) return ['$system · 插件'];
    final bytes = entry.downloadBytes;
    return [bytes == null ? system : '$system · ${eduSize(bytes)}', eduMaintainedLine(entry.maintainers)];
  }

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final schools = widget.schools;
    final plugins = schools.plugins;
    final distribution = plugins?.distribution;
    Widget row(EduSchoolEntry entry) {
      final download = entry.availability == EduSchoolAvailability.downloadRequired;
      final id = entry.profile.adapterId;
      final received = download ? distribution?.received(id) : null;
      final start = download && received == null ? () => unawaited(_download(entry)) : null;
      return _SchoolRow(
        key: ValueKey(entry.profile.id),
        entry: entry,
        lines: _lines(entry),
        selected: entry.profile.id == widget.selected,
        removing: _removing.contains(entry.profile.id),
        progress: received == null ? null : EduDownloadProgress(received: received, total: entry.downloadBytes ?? 0, onCancel: () => distribution!.cancel(id)),
        onTap: switch (entry.availability) {
          EduSchoolAvailability.available => () => Navigator.pop(context, entry),
          EduSchoolAvailability.downloadRequired => start,
          EduSchoolAvailability.incompatible => null,
        },
        onDownload: start,
        onManage: entry.isCustom ? (anchor) => _manage(anchor, entry) : null,
      );
    }
    return Scaffold(
      appBar: AppBar(leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)), title: const Text('选择学校')),
      body: CampusScrollFade(child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: ListenableBuilder(
        listenable: Listenable.merge([schools.changes, _query]),
        builder: (context, _) {
          final allSchools = schools.schools;
          final query = _query.text.trim();
          if (query != _cachedQuery || !_sameSchools(_cachedSchools, allSchools)) {
            for (final entry in allSchools) {
              _seen.putIfAbsent(entry.profile.id, () => (_seen.length, entry.availability));
            }
            final searched = schools.search(query);
            final grouped = {for (final availability in EduSchoolAvailability.values) availability: <EduSchoolEntry>[]};
            for (final entry in searched) {
              grouped[_seen[entry.profile.id]!.$2]!.add(entry);
            }
            _cachedSchools = allSchools;
            _cachedQuery = query;
            _cachedFound = searched;
            _cachedGroups = [
              for (final (availability, title) in const [(EduSchoolAvailability.available, '这台手机上可用'), (EduSchoolAvailability.downloadRequired, '需要下载'), (EduSchoolAvailability.incompatible, '暂不可用')])
                if (grouped[availability]!.isNotEmpty) (title, grouped[availability]!..sort((a, b) => _seen[a.profile.id]!.$1 - _seen[b.profile.id]!.$1)),
            ];
          }
          final found = _cachedFound;
          final groups = _cachedGroups;
          final addable = schools.addableSystems.isNotEmpty;
          final browse = eduPluginsVisible(plugins);
          return CustomScrollView(slivers: [
            SliverPadding(
              padding: const EdgeInsets.all(CampusGap.large),
              sliver: SliverMainAxisGroup(slivers: [
                SliverToBoxAdapter(child: CampusSearchField(controller: _query, hint: '搜索校名或首字母')),
                const SliverToBoxAdapter(child: SizedBox(height: CampusGap.large)),
                if (found.isEmpty)
                  SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8), child: Text('没有找到「$query」', style: TextStyle(fontSize: CampusFontSize.secondary, color: colors.onSurfaceVariant)))),
                for (final (index, (title, entries)) in groups.indexed) ...[
                  if (index > 0) const SliverToBoxAdapter(child: SizedBox(height: CampusGap.large)),
                  // 只有一组时不写组名（没有目录与签名插件时就是 P2 的样子）。
                  if (groups.length > 1) SliverToBoxAdapter(child: EduGroupTitle(title)),
                  // 目录最多 3000 所学校：按需建，下载进度每来一块只重建看得见的几行。
                  CampusSliverCard(sliver: SliverList.builder(itemCount: entries.length, itemBuilder: (_, index) => CampusCardRow(first: index == 0, last: index == entries.length - 1, child: row(entries[index])))),
                ],
                if (addable || browse) ...[
                  const SliverToBoxAdapter(child: SizedBox(height: CampusGap.large)),
                  SliverToBoxAdapter(child: CampusSurface(padding: const EdgeInsets.symmetric(vertical: 8), child: Column(children: [
                    if (addable) ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                      leading: const CampusIcon(CampusIcons.add),
                      title: const Text('添加学校'),
                      subtitle: Text('选教务系统，填学校的教务地址', style: TextStyle(fontSize: CampusFontSize.secondary, color: colors.onSurfaceVariant)),
                      trailing: const CampusIcon(CampusIcons.next),
                      onTap: _add,
                    ),
                    if (browse) ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                      leading: const CampusIcon(CampusIcons.puzzle),
                      title: const Text('教务插件'),
                      trailing: const CampusIcon(CampusIcons.next),
                      onTap: () => unawaited(Navigator.of(context).push(CampusPageRoute<void>(name: 'EduPluginsPage', builder: (_) => EduPluginsPage(plugins: plugins!)))),
                    ),
                  ]))),
                ],
              ]),
            ),
            const CampusScrollTail(),
          ]);
        },
      )))),
    );
  }
}

class _SchoolRow extends StatelessWidget {
  const _SchoolRow({super.key, required this.entry, required this.lines, required this.selected, required this.removing, required this.onTap, this.progress, this.onDownload, this.onManage});
  final EduSchoolEntry entry;
  final List<String> lines;
  final bool selected;
  final bool removing;
  final VoidCallback? onTap;
  final Widget? progress;
  final VoidCallback? onDownload;
  final void Function(BuildContext anchor)? onManage;

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final manage = onManage;
    final download = onDownload;
    final disabled = entry.availability == EduSchoolAvailability.incompatible;
    final secondary = TextStyle(fontSize: CampusFontSize.secondary, color: colors.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Material(type: MaterialType.transparency, child: ListTile(
        selected: selected,
        tileColor: selected ? colors.selectedFill : null,
        selectedTileColor: colors.selectedFill,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        title: Text(entry.profile.name, style: TextStyle(color: disabled ? colors.onSurfaceVariant : selected ? colors.primary : colors.onSurface, fontWeight: selected ? FontWeight.w600 : null)),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final (index, line) in lines.indexed) ...[
            if (index > 0) const SizedBox(height: CampusGap.hairline),
            DotSeparatedText(line, style: secondary),
          ],
          if (entry.unreviewed) ...[const SizedBox(height: CampusGap.hairline), unreviewedPluginLine()],
          ?progress,
        ]),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          // [人工决策-2026-12-03 17:58:14] 当前所选不再画对勾（用户看效果图时说对勾有点冗余，改 12-02 18:29:56 那条的「加对勾」）：
          // 浅激活色底加主色加粗已经表明选中，读屏照旧念已选中（ListTile.selected）；高对比度下浅底不够明显才补对勾，同选择标签 CampusGlassChip。
          if (selected && MediaQuery.highContrastOf(context)) CampusIcon(CampusIcons.check, color: colors.primary),
          if (removing)
            Semantics(label: '正在删除', child: const SizedBox.square(dimension: 48, child: Center(child: CampusLoader(size: 24))))
          else if (manage != null)
            Builder(builder: (anchor) => IconButton(tooltip: '更多', onPressed: () => manage(anchor), icon: CampusIcon(CampusIcons.manage, color: colors.onSurfaceVariant)))
          else if (download != null)
            IconButton(tooltip: '下载', onPressed: download, icon: CampusIcon(CampusIcons.download, color: colors.primary)),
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
