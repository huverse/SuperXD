import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import 'package:superxd/application/edu_plugins.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/theme/campus_field_table.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';

// [人工决策-2026-12-03 17:58:14] 开发者模式的「教务插件」（用户看过效果图 mock/p3_row1–3.png 后选「按最佳实践、照建议做」）：
// 开发者选项里一张卡进入；列表每行写教务系统与版本，未审核用提醒色加图标；页底「从文件安装」，选文件前先说明本机插件未审核、
// 登录时能拿到学号和密码（装前不列地址，P4 签名下载时再做「装前列出地址」）；详情页写权限（能连的地址、能读的 cookie）与信息，
// 自检通过只写「插件本身检查通过 · 没有联网」，不说学校能用；删除单独一组红字，先确认；运行日志只在内存里。
// 选中学校不再画对勾，见 school_pages.dart 的 _SchoolRow。

// 组合根套在 MaterialApp.builder 里：开发者选项从这里取插件编排，不经关于页一层层传。
class EduPluginsScope extends InheritedWidget {
  const EduPluginsScope({super.key, required this.plugins, required super.child});
  final EduPlugins? plugins;

  static EduPlugins? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<EduPluginsScope>()?.plugins;

  @override
  bool updateShouldNotify(EduPluginsScope oldWidget) => !identical(plugins, oldWidget.plugins);
}

// 选到的插件包：先看大小再读，免得把大文件整个读进内存；用完 discard 删掉选文件时复制的副本（同 image_copy_pick.dart）。
typedef PickedPluginFile = ({String name, int length, Future<List<int>> Function() read, Future<void> Function() discard});
typedef PluginFilePicker = Future<PickedPluginFile?> Function();

// .sxdedu 是自己的扩展名，系统认不出类型，按类型过滤反而选不到；不过滤，是不是插件包由编排读包时核对。
// 安卓的 file_selector 把选中的文件复制进本应用缓存（扩展名按类型改，.sxdedu 会变成 .bin），iOS 复制进临时目录：
// 两端的副本都是我们的，用完就删，不然每选一次缓存里多一份；别的平台给的是用户的原文件，不删。
Future<PickedPluginFile?> pickPluginFile() async {
  final file = await openFile();
  if (file == null) return null;
  Future<void> discard() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      final copy = File(file.path);
      await copy.delete();
      // 安卓每份副本单放一个缓存目录：删完文件把这个空目录也删掉（不递归，非空就不动）。
      if (Platform.isAndroid) await copy.parent.delete();
    } catch (error, stack) {
      campusLog('[EduPlugins] action=discard errorType=${error.runtimeType}\n$stack');
    }
  }
  return (name: file.name, length: await file.length(), read: file.readAsBytes, discard: discard);
}

TextStyle _secondary(BuildContext context) => TextStyle(fontSize: CampusFontSize.secondary, color: CampusPalette.of(context).onSurfaceVariant);

// 未审核是只读状态：提醒色加图标，不用主色。
class _Unreviewed extends StatelessWidget {
  const _Unreviewed(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      CampusIcon(CampusIcons.warning, size: 16, color: colors.attentionText),
      const SizedBox(width: CampusGap.small),
      Flexible(child: Text(text, style: TextStyle(fontSize: CampusFontSize.secondary, color: colors.attentionText))),
    ]);
  }
}

// 学校列表也用：插件来的学校多一行。
Widget unreviewedPluginLine() => const _Unreviewed('本机插件，未审核');

PreferredSizeWidget _bar(BuildContext context, String title) => AppBar(
  leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)),
  title: Text(title),
);

class EduPluginsPage extends StatefulWidget {
  const EduPluginsPage({super.key, required this.plugins, this.pickFile = pickPluginFile});
  final EduPlugins plugins;
  final PluginFilePicker pickFile;

  @override
  State<EduPluginsPage> createState() => _EduPluginsPageState();
}

class _EduPluginsPageState extends State<EduPluginsPage> {
  bool _installing = false;

  Future<void> _open(String id) async {
    final removed = await Navigator.push<bool>(context, CampusPageRoute(builder: (_) => EduPluginDetailPage(plugins: widget.plugins, id: id)));
    if (removed == true && mounted) showCampusToast(context, '已删除');
  }

  Future<void> _install() async {
    if (_installing) return;
    final agreed = await showCampusConfirm(context, title: '安装本机插件', action: '选择文件',
      // 长文案：安装本机插件的授权说明，插件能拿到学号和密码。
      message: '本机插件没有经过审核。用它登录时，学号和密码会交给插件，由它发到插件声明的地址。只装你信任的插件。');
    if (!agreed || !mounted) return;
    final PickedPluginFile? picked;
    try {
      picked = await widget.pickFile();
    } catch (error, stack) {
      campusLog('[EduPlugins] action=pick errorType=${error.runtimeType}\n$stack');
      if (mounted) await showCampusNotice(context, '没能打开文件，请重试');
      return;
    }
    if (picked == null) return;
    if (!mounted || picked.length > eduPluginPackageLimit) {
      unawaited(picked.discard());
      if (mounted) await showCampusNotice(context, '插件包不能超过1MiB');
      return;
    }
    setState(() => _installing = true);
    EduPluginAction result;
    try {
      result = await widget.plugins.install(await picked.read(), picked.name);
    } catch (error, stack) {
      campusLog('[EduPlugins] action=read errorType=${error.runtimeType}\n$stack');
      result = const EduPluginAction(error: '没能读取这个文件，请重试');
    } finally {
      unawaited(picked.discard());
    }
    if (!mounted) return;
    setState(() => _installing = false);
    if (result.plugin case final plugin?) {
      unawaited(_open(plugin.package.manifest.id));
    } else {
      await showCampusNotice(context, result.error ?? '插件操作未完成，请检查插件后重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    return Scaffold(
      appBar: _bar(context, '教务插件'),
      body: Column(children: [
        Expanded(child: CampusScrollFade(child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: ListenableBuilder(
          listenable: widget.plugins.changes,
          builder: (context, _) {
            final installed = widget.plugins.installed;
            return ListView(padding: const EdgeInsets.all(16), children: [
              if (installed.isEmpty)
                Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8), child: Text('还没有本机插件', style: _secondary(context)))
              else
                CampusSurface(padding: const EdgeInsets.symmetric(vertical: 8), child: Column(children: [
                  for (final plugin in installed) ListTile(
                    key: ValueKey(plugin.package.manifest.id),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                    leading: CampusIcon(CampusIcons.puzzle, color: colors.primary),
                    title: Text(plugin.package.manifest.name),
                    subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      DotSeparatedText('${plugin.package.manifest.systemName} · ${plugin.package.manifest.version}', style: _secondary(context)),
                      if (plugin.unreviewed) ...[const SizedBox(height: CampusGap.hairline), const _Unreviewed('未审核')],
                    ]),
                    trailing: const CampusIcon(CampusIcons.next),
                    onTap: () => unawaited(_open(plugin.package.manifest.id)),
                  ),
                ])),
            ]);
          },
        ))))),
        CampusToastAnchor(child: SafeArea(top: false, child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: SizedBox(width: double.infinity, child: FilledButton(
            style: campusProminent,
            onPressed: _installing ? null : () => unawaited(_install()),
            child: CampusBusyContent(busy: _installing, label: '从文件安装', busyLabel: '正在安装', icon: const CampusIcon(CampusIcons.open)),
          )),
        ))),
      ]),
    );
  }
}

// 能连的地址写给人看（12-03 审查 R4：原样写出协议、端口与来源里的路径，不只写主机名）：$school 是所选学校的教务地址，
// 路径前缀 / 是这个地址下的全部路径；宿主的放行规则见 edu/script_http.dart（来源的路径与前缀都要满足）。
String _originLabel(String origin) => origin == r'$school' ? '所选学校的教务地址' : origin;

String _networkDetail(EduPluginNetwork network) => [
  network.pathPrefix == '/' ? '这个地址下的全部路径' : '只限 ${network.pathPrefix} 开头的路径',
  (network.methods.toList()..sort()).join('、'),
  [for (final purpose in ['auth', 'query']) if (network.purposes.contains(purpose)) purpose == 'auth' ? '登录' : '查询'].join('、'),
].join(' · ');

class EduPluginDetailPage extends StatefulWidget {
  const EduPluginDetailPage({super.key, required this.plugins, required this.id});
  final EduPlugins plugins;
  final String id;

  @override
  State<EduPluginDetailPage> createState() => _EduPluginDetailPageState();
}

class _EduPluginDetailPageState extends State<EduPluginDetailPage> {
  bool _checking = false;
  EduPluginAction? _checked;
  bool _removing = false;

  Future<void> _check() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _checked = null;
    });
    final result = await widget.plugins.check(widget.id);
    if (!mounted) return;
    setState(() {
      _checking = false;
      _checked = result;
    });
  }

  Future<void> _remove(String name) async {
    if (_removing) return;
    // 插件名放正文：弹窗标题不做均衡换行，长名字会在标题里折出孤字（正文做）。
    final confirmed = await showCampusConfirm(context, title: '删除插件？', message: '「$name」只从这台手机上删除，已同步的课表和成绩不删。', action: '删除', destructive: true);
    if (!confirmed || !mounted) return;
    setState(() => _removing = true);
    final result = await widget.plugins.remove(widget.id);
    if (!mounted) return;
    setState(() => _removing = false);
    if (result.ok) {
      Navigator.pop(context, true);
    } else {
      await showCampusNotice(context, result.error ?? '插件操作未完成，请检查插件后重试');
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: widget.plugins.changes, builder: (context, _) {
    final plugin = widget.plugins.byId(widget.id);
    if (plugin == null) return Scaffold(appBar: _bar(context, '教务插件'));
    final manifest = plugin.package.manifest;
    final colors = CampusPalette.of(context);
    final description = manifest.json['description'] as String? ?? '';
    final verified = manifest.json['verified'] as String? ?? '';
    final maintainers = [for (final item in manifest.json['maintainers'] as List? ?? const []) if (item is Map && item['name'] is String) item['name'] as String];
    final checked = _checked;
    return Scaffold(
      appBar: _bar(context, manifest.name),
      body: CampusScrollFade(child: SafeArea(bottom: false, child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: ListView(
        padding: campusScrollPadding(context, const EdgeInsets.all(16)),
        children: [
          CampusSurface(padding: const EdgeInsets.all(20), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(manifest.name, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: CampusGap.tight),
            DotSeparatedText('${manifest.systemName} · 版本 ${manifest.version}', style: _secondary(context)),
            if (plugin.unreviewed) ...[const SizedBox(height: CampusGap.small), const _Unreviewed('本机安装，未审核')],
            if (description.isNotEmpty) ...[const SizedBox(height: CampusGap.medium), BalancedText(description, style: TextStyle(fontSize: CampusFontSize.body, color: colors.onSurface))],
          ])),
          const SizedBox(height: CampusGap.large),
          _SectionTitle('权限'),
          CampusSurface(padding: const EdgeInsets.symmetric(vertical: 8), child: Column(children: [
            for (final network in manifest.network) ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              leading: CampusIcon(CampusIcons.web, color: colors.onSurfaceVariant),
              title: Text(_originLabel(network.origin)),
              subtitle: DotSeparatedText(_networkDetail(network), style: _secondary(context)),
            ),
            if (manifest.readCookies.isNotEmpty) ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              leading: CampusIcon(CampusIcons.key, color: colors.onSurfaceVariant),
              title: const Text('读取 cookie'),
              subtitle: Text((manifest.readCookies.toList()..sort()).join('、'), style: _secondary(context)),
            ),
          ])),
          const SizedBox(height: CampusGap.large),
          _SectionTitle('信息'),
          CampusSurface(padding: const EdgeInsets.all(20), child: CampusFieldTable(rows: [
            ('许可', manifest.json['license'] as String? ?? ''),
            ('维护者', maintainers.join('、')),
            ('源代码', manifest.json['repository'] as String? ?? ''),
            ('自带学校', manifest.schools.isNotEmpty ? '${manifest.schools.length} 所' : manifest.customAddress ? '没有，可以自己添加学校' : '没有'),
            ('作者说明', verified),
            ('安装时间', formatCampusRelative(plugin.installedAt.toIso8601String())),
            ('插件 ID', manifest.id),
          ])),
          const SizedBox(height: CampusGap.large),
          CampusSurface(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton(onPressed: _checking ? null : () => unawaited(_check()), child: CampusBusyContent(busy: _checking, label: '自检', busyLabel: '自检中', icon: const CampusIcon(CampusIcons.check))),
              OutlinedButton.icon(
                onPressed: () => unawaited(Navigator.push(context, CampusPageRoute<void>(builder: (_) => EduPluginLogsPage(plugins: widget.plugins, id: widget.id)))),
                icon: const CampusIcon(CampusIcons.logs),
                label: const Text('运行日志'),
              ),
            ]),
            if (checked != null) ...[
              const SizedBox(height: CampusGap.medium),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                CampusIcon(checked.ok ? CampusIcons.success : CampusIcons.warning, size: 18, color: checked.ok ? colors.onSurfaceVariant : colors.danger),
                const SizedBox(width: CampusGap.small),
                Expanded(child: checked.ok
                  ? DotSeparatedText('插件本身检查通过 · 没有联网', style: _secondary(context))
                  : BalancedText(checked.error ?? '', style: TextStyle(fontSize: CampusFontSize.secondary, color: colors.danger))),
              ]),
            ],
          ])),
          const SizedBox(height: CampusGap.large),
          CampusSurface(padding: const EdgeInsets.symmetric(vertical: 8), child: ListTile(
            // 删除带图标（12-03 审查：可点的一律带图标，同应用账号页的注销）；删除中图标换成转圈。
            title: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              _removing ? const SizedBox.square(dimension: 20, child: CampusLoader(size: 20)) : CampusIcon(CampusIcons.delete, color: colors.danger),
              const SizedBox(width: CampusGap.small),
              Text(_removing ? '正在删除' : '删除插件', style: TextStyle(color: colors.danger)),
            ]),
            onTap: _removing ? null : () => unawaited(_remove(manifest.name)),
          )),
        ],
      ))))),
    );
  });
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
    child: Semantics(header: true, child: Text(text, style: Theme.of(context).textTheme.titleMedium)),
  );
}

// 运行日志：最新的在上，只在内存里（每个插件最近 eduPluginLogLimit 条，关闭应用即清）。
class EduPluginLogsPage extends StatelessWidget {
  const EduPluginLogsPage({super.key, required this.plugins, required this.id});
  final EduPlugins plugins;
  final String id;

  static const _levels = {'debug': '调试', 'info': '信息', 'warn': '警告'};

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    return Scaffold(
      appBar: _bar(context, '运行日志'),
      body: CampusScrollFade(child: SafeArea(bottom: false, child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: ListenableBuilder(
        listenable: plugins.changes,
        builder: (context, _) {
          final logs = plugins.logs(id).reversed.toList();
          return ListView(padding: campusScrollPadding(context, const EdgeInsets.all(16)), children: [
            if (logs.isEmpty)
              Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8), child: Text('还没有日志', style: _secondary(context)))
            else
              CampusSurface(padding: const EdgeInsets.symmetric(vertical: 8), child: SelectionArea(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final log in logs) Padding(padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  DotSeparatedText('${formatCampusClock(log.at, seconds: true)} · ${_levels[log.level] ?? log.level}', style: TextStyle(fontSize: CampusFontSize.secondary, color: log.level == 'warn' ? colors.attentionText : colors.onSurfaceVariant)),
                  const SizedBox(height: CampusGap.hairline),
                  BalancedText(log.message, style: TextStyle(fontSize: CampusFontSize.body, color: colors.onSurface)),
                ])),
              ]))),
          ]);
        },
      ))))),
    );
  }
}
