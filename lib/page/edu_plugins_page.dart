import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:superxd/application/edu_plugins.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/ohos_selector_copy.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/theme/campus_field_table.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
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
// 选中学校不再画对勾，见 school_pages.dart 的 _SchoolRow。12-03 22:47:01 起与签名插件合成一页，见下一条。
// [人工决策-2026-12-03 22:47:01] P4 合成一页「教务插件」（用户看过效果图 mock/p4_row1–4.png 后三项都选推荐，改上一条「只在开发者模式」）：
// 普通用户看签名发布的插件，分「已安装」「可下载」两组，状态写待同意、待更新、已下架，有待办时「更新」放在文字下面，下载在那一行原地显示进度与取消；
// 开发者模式再多出本机插件、页底「从文件安装」、详情里的自检与运行日志。入口不放「我的」（那页只留四项，见 section_pages.dart 的 11-19 13:09:34），
// 放选择学校页底部、教务账号页与开发者选项三处；没装插件、目录里没有、也没开开发者模式时前两处不显示（eduPluginsVisible）。
// 签名插件下载装好后、登录与换适配遇到没同意的版本、新版本要的权限变多时，都弹同一个授权说明（showEduPluginConsent）。
// [人工决策-2026-12-04 15:27:04] P5 投稿入口（用户看过效果图 mock/contrib_compare.png、contrib_narrow_compare.png、contrib_icon_compare.png
// 后选方案 1 并换图标）：开发者模式下列表末尾单独一张卡「写一个插件」，代码图标、行尾外链图标（同关于页「源代码」），打开适配仓库的教程；
// 页底仍只有「从文件安装」一个主按钮，它的图标从外链箭头换成文件（CampusIcons.installFile），免得和真正跳出应用的那一行混淆。
// 不并排放进页底：360dp 加 1.3 倍字号时两个按钮的字都折出单字。

// 适配仓库的教程（spec 第 2 节第 27 条）：路径由适配仓库固定不改。
const eduPluginTutorialUrl = 'https://github.com/huverse/superxd-edu-plugins/blob/main/docs/tutorial.md';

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
// 鸿蒙选中的文件也会在临时目录留下副本。三端的副本都是我们的，用完就删，不然每选一次缓存里多一份；别的平台给的是用户的原文件，不删。
Future<PickedPluginFile?> pickPluginFile() async {
  final file = await openFile();
  if (file == null) return null;
  Future<void> discard() async {
    if (campusIsOhos) {
      if (file.path.isNotEmpty) await discardOhosSelectorCopy(file.path, await getTemporaryDirectory());
      return;
    }
    if (!campusIsAndroid && !campusIsIos) return;
    try {
      final copy = File(file.path);
      await copy.delete();
      // 安卓每份副本单放一个缓存目录：删完文件把这个空目录也删掉（不递归，非空就不动）。
      if (campusIsAndroid) await copy.parent.delete();
    } catch (error, stack) {
      campusLog('[EduPlugins] action=discard errorType=${error.runtimeType}\n$stack');
    }
  }
  try {
    return (name: file.name, length: await file.length(), read: file.readAsBytes, discard: discard);
  } catch (_) {
    await discard();
    rethrow;
  }
}

TextStyle _secondary(BuildContext context) => TextStyle(fontSize: CampusFontSize.secondary, color: CampusPalette.of(context).onSurfaceVariant);

// 未审核、已下架、需要新版应用是只读状态：提醒色加图标，不用主色（教务账号页也用）。
class EduAttention extends StatelessWidget {
  const EduAttention(this.text, {super.key});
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
Widget unreviewedPluginLine() => const EduAttention('本机插件，未审核');

PreferredSizeWidget _bar(BuildContext context, String title) => AppBar(
  leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)),
  title: Text(title),
);

// 分组的组名（选择学校页也用）：次要色小字，读屏是小节标题。
class EduGroupTitle extends StatelessWidget {
  const EduGroupTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
    child: Semantics(header: true, child: Text(text, style: _secondary(context))),
  );
}

// 大小写给人看：插件包最大 1MiB（eduPluginPackageLimit）、多数只有几十到几百 KB，不满 1MB 按 KB 写（向上取整，不写成 0 KB），满了按 MB 写一位小数。
String eduSize(int bytes) => bytes < 1048576 ? '${(bytes / 1024).ceil()} KB' : '${(bytes / 1048576).toStringAsFixed(1)} MB';

List<String> _maintainers(EduPluginManifest manifest) => [
  for (final item in manifest.json['maintainers'] as List? ?? const []) if (item is Map && item['name'] is String) item['name'] as String,
];

// 签名发布的写「某某维护 · 已审核」（选择学校页也用）。
String eduMaintainedLine(List<String> maintainers) => [if (maintainers.isNotEmpty) '${maintainers.join('、')}维护', '已审核'].join(' · ');

// 三处入口（选择学校页、教务账号页、开发者选项）里前两处的显隐：装着签名插件、目录里有插件或开着开发者模式（能从文件装）才有可看的；
// 本机插件跟着开发者模式，关着时不算。
bool eduPluginsVisible(EduPlugins? plugins) =>
    plugins != null && (plugins.enabled || plugins.installed.any((plugin) => !plugin.unreviewed) || (plugins.distribution?.catalog?.current.isNotEmpty ?? false));

// 装着却用不了的原因（只读）：签名插件的这个版本下架了，或要新版应用；本机插件跟着开发者模式（插件页只在开着时列出它们，教务账号页会写）。
String? eduUnavailableReason(EduPlugins plugins, InstalledEduPlugin plugin) {
  if (plugins.isAvailable(plugin)) return null;
  if (plugin.unreviewed) return '开发者模式关着，已停用';
  return plugin.package.manifest.minAppBuild > (plugins.distribution?.appBuild ?? 0) ? '需要新版应用' : '已下架';
}

// 原地下载（同界面页的字体包）：进度条加取消，下面一行写收到多少；总量取目录里的大小。
class EduDownloadProgress extends StatelessWidget {
  const EduDownloadProgress({super.key, required this.received, required this.total, required this.onCancel});
  final int received;
  final int total;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
    const SizedBox(height: CampusGap.small),
    Row(children: [
      Expanded(child: LinearProgressIndicator(value: total > 0 ? (received / total).clamp(0.0, 1.0) : null, borderRadius: BorderRadius.circular(4))),
      IconButton(tooltip: '取消下载', onPressed: onCancel, icon: const CampusIcon(CampusIcons.close)),
    ]),
    Text('正在下载 ${eduSize(received)} / ${eduSize(total)}', style: _secondary(context).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
  ]);
}

// 能连的地址写给人看（12-03 审查 R4：原样写出协议、端口与来源里的路径，不只写主机名）：$school 是所选学校的教务地址，
// 路径前缀 / 是这个地址下的全部路径；宿主的放行规则见 edu/script_http.dart（来源的路径与前缀都要满足）。
String _originLabel(String origin) => origin == r'$school' ? '所选学校的教务地址' : origin;

String _pathLabel(String prefix) => prefix == '/' ? '这个地址下的全部路径' : '只限 $prefix 开头的路径';

String _networkDetail(EduPluginNetwork network) => [
  _pathLabel(network.pathPrefix),
  (network.methods.toList()..sort()).join('、'),
  [for (final purpose in ['auth', 'query']) if (network.purposes.contains(purpose)) purpose == 'auth' ? '登录' : '查询'].join('、'),
].join(' · ');

// 新版本比已同意的多要了什么：「多连 1 个地址」「多读 1 个 cookie」。
String _addedLabel(EduPluginScope added) => [
  if (added.addresses.isNotEmpty) '多连 ${added.addresses.length} 个地址',
  if (added.cookies.isNotEmpty) '多读 ${added.cookies.length} 个 cookie',
].join('、');

// 待同意的候选：新版本已下好核过、多要了权限（已装的没同意过时就是全部权限），等用户同意才换上；notice 给的摘要和已装的不同就是候选
// （编排在目录换了版本时丢掉过时的）。主版本更新在后台也记成候选，没多要权限的不算待同意，照常下载换上（整合时 Gemini 审查指出）。
EduPluginNotice? eduCandidate(EduPlugins plugins, String id) {
  final notice = plugins.distribution?.notice(id);
  return notice != null && notice.digest != plugins.byId(id)?.package.digest && !notice.added.isEmpty ? notice : null;
}

// 自己点了取消的下载不再弹窗（编排按取消的时机回「下载已取消」或「包：下载已取消」）；别的失败原样写编排给的原因。
Future<void> showEduPluginFailure(BuildContext context, EduPluginAction result) async {
  if (result.ok || (result.error?.endsWith('下载已取消') ?? false) || !context.mounted) return;
  await showCampusNotice(context, result.error!);
}

// 授权说明（规范第 13 节第 3 条与 14.4）：签名与本机插件第一次用、新版本要的权限变多时，先列出能连的地址（原样写协议、端口与路径）
// 与能读的 cookie，写明学号和密码会交给插件；同意按这次给人看的 digest 记下（EduDistribution.agree），权限变多的新版本同意时
// 编排重新下载、核对后才换上。返回同意成了没有，失败原样写编排给的原因。school 是所选学校（插件写 $school 时并列它的地址）；
// optional 为真（插件中心与详情页点的更新）时写明不同意就继续用旧版；登录时不写这句（不同意这次就登录不了）。
Future<bool> showEduPluginConsent(BuildContext context, EduPlugins plugins, String id, {SchoolProfile? school, bool optional = false, String? action}) async {
  final notice = plugins.distribution?.notice(id);
  if (notice == null) return false;
  return await showCampusSheet<bool>(
    context: context,
    builder: (_) => CampusSheetPanel(child: _ConsentSheet(plugins: plugins, notice: notice, school: school, optional: optional, action: action)),
  ) ?? false;
}

class _ConsentSheet extends StatefulWidget {
  const _ConsentSheet({required this.plugins, required this.notice, required this.school, required this.optional, required this.action});
  final EduPlugins plugins;
  final EduPluginNotice notice;
  final SchoolProfile? school;
  final bool optional;
  final String? action;

  @override
  State<_ConsentSheet> createState() => _ConsentSheetState();
}

class _ConsentSheetState extends State<_ConsentSheet> {
  bool _busy = false;
  // 弹出时给人看的样子定下来：同意后新版本换上、已装的包变了，弹层退场前也不改成「第一次用」的写法。
  late final InstalledEduPlugin? _installed = widget.plugins.byId(widget.notice.id);
  late final bool _update = _installed != null && _installed.package.digest != widget.notice.digest;
  // 新版本（候选）的名字、版本与大小取目录当前那一项：候选的哈希一定是它（目录换了编排就丢掉候选）；第一次用取已装的包。
  late final EduCatalogPlugin? _next = _update ? widget.plugins.distribution?.catalog?.current[widget.notice.id] : null;
  // 已装的版本没同意过（装好关掉了说明、期间出了新版）：候选的「新增」是对空同意集算的，按第一次用写——写明学号和密码交给插件、
  // 不逐条标新增，也不写继续用旧版（旧版没同意过，谈不上继续用；外部审查 2.3，12-04）。
  late final bool _firstUse = _installed == null || !widget.plugins.consented(_installed);

  // 权限变多的新版本同意后由编排重新下载、核对：下载中在按钮的位置原地显示进度与取消（12-04 审查 R4），这时不让关弹层；
  // 自己取消的不弹窗、留在这里，按钮恢复成「同意并更新」，旧版与它的上一版照旧可用。
  Future<void> _agree() async {
    if (_busy) return;
    setState(() => _busy = true);
    final result = await widget.plugins.distribution!.agree(widget.notice.id, widget.notice.digest);
    if (!mounted) return;
    setState(() => _busy = false);
    if (result.error?.endsWith('下载已取消') ?? false) return;
    if (!result.ok) await showCampusNotice(context, result.error!);
    if (mounted) Navigator.pop(context, result.ok);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: widget.plugins.changes, builder: (context, _) {
    final colors = CampusPalette.of(context);
    final notice = widget.notice;
    final update = _update, next = _next;
    final manifest = _installed?.package.manifest;
    final version = next?.version ?? manifest?.version;
    final distribution = widget.plugins.distribution;
    final received = _busy ? distribution?.received(notice.id) : null;
    final secondary = _secondary(context);
    final body = TextStyle(fontSize: CampusFontSize.body, color: colors.onSurface);
    final added = _addedLabel(notice.added);
    int rank((String, String) address) => address.$1 == r'$school' ? 0 : 1;
    final addresses = notice.scope.addresses.toList()..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : '${a.$1} ${a.$2}'.compareTo('${b.$1} ${b.$2}'));
    final cookies = notice.scope.cookies.toList()..sort();
    // 地址原样写（协议、端口与路径），单独一行用普通 Text：网址只在 // 后面折，不按「甲 · 乙」均衡折断主机名；
    // 「新增」写在地址下面一行，不占行尾（占了行尾网址可用的宽度变窄，会在主机名中间折断）。
    Widget item(IconData icon, String title, List<String> lines, {required bool isNew}) => ListTile(
      contentPadding: EdgeInsets.zero,
      leading: CampusIcon(icon, color: colors.onSurfaceVariant),
      title: Text(title),
      subtitle: lines.isEmpty && !isNew ? null : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (isNew) Text('新增', style: TextStyle(fontSize: CampusFontSize.secondary, fontWeight: FontWeight.w600, color: colors.attentionText)),
        for (final line in lines) Text(line, style: secondary),
      ]),
    );
    return PopScope(
      canPop: !_busy,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 12, 12, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Semantics(header: true, child: Text('授权说明', style: Theme.of(context).textTheme.titleLarge))),
            IconButton(tooltip: '关闭', onPressed: _busy ? null : () => Navigator.pop(context, false), icon: const CampusIcon(CampusIcons.close)),
          ]),
          Flexible(child: SingleChildScrollView(padding: const EdgeInsets.only(right: 12), child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(next?.name ?? manifest?.name ?? notice.id, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: CampusGap.tight),
            if (version != null) DotSeparatedText('${next?.systemName ?? manifest?.systemName ?? ''} · 版本 $version', style: secondary),
            const SizedBox(height: CampusGap.hairline),
            // 本机插件同样写维护者（12-04 审查 R3：签名与本机插件都要告诉用户由谁维护），下面再写未审核。
            if (notice.reviewed)
              DotSeparatedText(eduMaintainedLine(notice.maintainers), style: secondary)
            else ...[
              if (notice.maintainers.isNotEmpty) BalancedText('${notice.maintainers.join('、')}维护', style: secondary),
              const EduAttention('本机安装，未审核'),
            ],
            const SizedBox(height: CampusGap.medium),
            if (update && !_firstUse && added.isNotEmpty) ...[
              Text('新版本要$added。', style: body),
              if (widget.optional && manifest != null) Text('不同意就继续用 ${manifest.version}。', style: body),
            ] else
              BalancedText('登录时，学号和密码会交给这个插件，由它发到下面的地址。', style: body),
            const SizedBox(height: CampusGap.medium),
            Text('能连的地址', style: secondary),
            for (final address in addresses) item(CampusIcons.web, _originLabel(address.$1), [
              if (address.$1 == r'$school' && widget.school != null) widget.school!.origin,
              _pathLabel(address.$2),
            ], isNew: !_firstUse && notice.added.addresses.contains(address)),
            if (cookies.isNotEmpty) ...[
              const SizedBox(height: CampusGap.small),
              Text('能读的 cookie', style: secondary),
              for (final cookie in cookies) item(CampusIcons.key, cookie, const [], isNew: !_firstUse && notice.added.cookies.contains(cookie)),
            ],
          ]))),
          const SizedBox(height: CampusGap.medium),
          // 进度比按钮高一截：按钮与进度互换时弹层平滑长高、缩回，不突然跳。
          AnimatedSize(
            duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            child: Padding(
              padding: const EdgeInsets.only(right: 12),
              child: received != null
                ? EduDownloadProgress(received: received, total: next?.size ?? 0, onCancel: () => distribution!.cancel(notice.id))
                : FilledButton(
                    style: campusProminent,
                    onPressed: _busy ? null : () => unawaited(_agree()),
                    child: CampusBusyContent(busy: _busy, label: widget.action ?? (update ? '同意并更新' : '同意并继续'), busyLabel: update ? '正在更新' : '正在保存', icon: const CampusIcon(CampusIcons.check)),
                  ),
            ),
          ),
        ]),
      ),
    );
  });
}

// 更新一个插件（插件中心的「更新」与详情页共用）：待同意的先看授权说明，同意了编排重新下载、核对后换上；待更新（主版本变了）的先下载，
// 权限没变多直接换上，变多了编排记成候选、接着问。换上主版本不同的新版后，用它的账号要重新登录（P3 的绑定规则）。
// 待更新而后台已下好多要权限的候选时直接问，不先再下一遍（外部审查 2.3，12-04）。
Future<void> updateEduPlugin(BuildContext context, EduPlugins plugins, String id) async {
  final distribution = plugins.distribution!;
  final before = plugins.byId(id)?.package.manifest.version;
  if (distribution.pending(id) == EduUpdatePending.update && eduCandidate(plugins, id) == null) {
    final result = await distribution.install(id);
    if (!context.mounted) return;
    if (!result.ok) return showEduPluginFailure(context, result);
    if (result.plugin == null && !await showEduPluginConsent(context, plugins, id, optional: true)) return;
  } else if (!await showEduPluginConsent(context, plugins, id, optional: true)) {
    return;
  }
  final after = plugins.byId(id)?.package.manifest.version;
  if (!context.mounted || before == null || after == null || after.compareTo(before) <= 0) return;
  showCampusToast(context, after.major == before.major ? '已更新到 $after' : '已更新到 $after，需要重新登录');
}

// [人工决策-2026-12-04 14:28:38] 换到上一版的文案按方向写（用户看过效果图 mock/acct_version_compare.png 与 acct_version_after_compare.png 后选定）：
// 上一版比现在的旧写「回滚到 x」，比现在的新（回滚过一次、新版成了上一版）写「换成 x」；插件详情与教务账号页一样。
String eduRollbackLabel(EduPluginVersion previous, EduPluginVersion current) => previous.compareTo(current) > 0 ? '换成 $previous' : '回滚到 $previous';

// 换到上一版（插件详情与教务账号页共用，规范 14.4）：两份对调，现在这一版留在手机上、能再换回来；主版本不同时照绑定规则要重新登录，先写明。
// keep 为真是教务账号页的「继续用」（上一版正是账号在用的那版，新版还没换上）：说的是下次同步不换，账号不用重新登录。
Future<void> rollbackEduPlugin(BuildContext context, EduPlugins plugins, String id, {bool keep = false}) async {
  final distribution = plugins.distribution!;
  final current = plugins.byId(id)?.package.manifest.version;
  final previous = distribution.previousVersion(id);
  if (current == null || previous == null) return;
  final newer = previous.compareTo(current) > 0;
  final confirmed = keep
    ? await showCampusConfirm(context, title: '继续用 $previous？', action: '继续用', message: '下次同步不换成 $current。$current 留在手机上，以后还能换上。')
    : await showCampusConfirm(context, title: '${eduRollbackLabel(previous, current)}？', action: newer ? '换成' : '回滚',
        message: previous.major == current.major ? '$current 留在手机上，可以再换回来。' : '${newer ? '换成' : '换回'}后要重新登录；$current 留在手机上，可以再换回来。');
  if (!confirmed || !context.mounted) return;
  final result = await showCampusWaiting(context, label: keep || newer ? '正在切换' : '正在回滚', operation: () => distribution.rollback(id));
  if (!context.mounted) return;
  if (result.plugin case final plugin?) {
    final version = plugin.package.manifest.version;
    showCampusToast(context, keep ? '下次同步继续用 $version' : newer ? '已换成 $version' : '已换回 $version');
  } else {
    await showCampusNotice(context, result.error ?? '插件操作未完成，请检查插件后重试');
  }
}

class EduPluginsPage extends StatefulWidget {
  const EduPluginsPage({super.key, required this.plugins, this.pickFile = pickPluginFile, this.openUrl});
  final EduPlugins plugins;
  final PluginFilePicker pickFile;
  // 打开外链（测试注入）；不给用系统浏览器。
  final Future<bool> Function(Uri uri)? openUrl;

  @override
  State<EduPluginsPage> createState() => _EduPluginsPageState();
}

class _EduPluginsPageState extends State<EduPluginsPage> {
  bool _installing = false;
  // 这一页打开期间每个插件第一次出现在哪一组（真为「可下载」）：下载装好时那一行原地变样，不跳到「已安装」（同选择学校页）。
  final _downloadGroup = <String, bool>{};

  @override
  void initState() {
    super.initState();
    // 打开时距上次超过一小时就检查目录（间隔由编排判断）；等这一帧建好再发，「开始检查」的通知不落在构建期间。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(widget.plugins.distribution?.refresh(fromPage: true));
    });
  }

  Future<void> _open(String id) async {
    final removed = await Navigator.push<bool>(context, CampusPageRoute(name: 'EduPluginDetailPage', builder: (_) => EduPluginDetailPage(plugins: widget.plugins, id: id)));
    if (removed != true || !mounted) return;
    // 删掉的签名插件回到「可下载」末尾（在详情页删的，不算原地变化）。
    setState(() => _downloadGroup.remove(id));
    showCampusToast(context, '已删除');
  }

  Future<void> _download(String id) async {
    final result = await widget.plugins.distribution!.install(id);
    if (!mounted) return;
    final plugin = result.plugin;
    if (plugin == null) return showEduPluginFailure(context, result);
    // 装好先列出它要连的地址（上面 17:58:14 那条留给 P4 的「装前列出地址」）：不同意也留着，用它登录前还会再问。
    if (!widget.plugins.consented(plugin)) await showEduPluginConsent(context, widget.plugins, id, action: '同意');
  }

  // 打开教程（同关于页的外链）：打不开写出地址，用户可以自己抄。
  Future<void> _openTutorial() async {
    var opened = false;
    try {
      opened = await (widget.openUrl ?? (uri) => launchUrl(uri, mode: LaunchMode.externalApplication))(Uri.parse(eduPluginTutorialUrl));
    } catch (error, stack) {
      campusLog('[EduPlugins] action=open_tutorial errorType=${error.runtimeType}\n$stack');
    }
    if (!opened && mounted) await showCampusNotice(context, '没有可打开链接的浏览器。\n$eduPluginTutorialUrl');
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

  // 只交给系统固定的公开教程，不拼学校、安装状态、权限或本机插件数据。
  static Future<void> _shareTutorial() => CampusOhosShare.setKnockLink(
    title: 'SuperXD 教务插件适配教程',
    url: eduPluginTutorialUrl,
  );

  @override
  Widget build(BuildContext context) => CampusKnockShareScope(
    onActivate: _shareTutorial,
    child: _list(),
  );

  Widget _list() => ListenableBuilder(listenable: widget.plugins.changes, builder: (context, _) {
    final plugins = widget.plugins;
    final distribution = plugins.distribution;
    final developer = plugins.enabled;
    final catalog = distribution?.catalog;
    for (final plugin in plugins.installed) {
      if (!plugin.unreviewed || developer) _downloadGroup.putIfAbsent(plugin.package.manifest.id, () => false);
    }
    for (final item in distribution?.discoverable ?? const <EduCatalogPlugin>[]) {
      _downloadGroup.putIfAbsent(item.id, () => true);
    }
    // 每一行画什么：装着的画已装的（本机插件只在开发者模式下），没装而目录里有的画可下载的。
    final installedRows = <Object>[], downloadRows = <Object>[];
    for (final MapEntry(key: id, value: download) in _downloadGroup.entries) {
      final row = switch (plugins.byId(id)) {
        final installed? => !installed.unreviewed || developer ? installed : null,
        null => catalog?.current[id],
      };
      if (row != null) (download ? downloadRows : installedRows).add(row);
    }
    final groups = [('已安装', installedRows), ('可下载', downloadRows)].where((group) => group.$2.isNotEmpty).toList();
    // 页底没有「从文件安装」时列表画到屏幕底，末尾留出手势条（campusScrollPadding 的同一件事）。
    final inset = developer ? 0.0 : MediaQuery.paddingOf(context).bottom;
    // 插件最多两百来个（目录 200、签名 20、本机 10），按需建：下载进度每来一块只重建看得见的几行。
    Widget card(List<Object> rows) => CampusSliverCard(sliver: SliverList.builder(itemCount: rows.length, itemBuilder: (_, index) => CampusCardRow(
      first: index == 0,
      last: index == rows.length - 1,
      child: switch (rows[index]) {
        final InstalledEduPlugin plugin => _InstalledRow(
          key: ValueKey(plugin.package.manifest.id),
          plugins: plugins,
          plugin: plugin,
          onTap: () => unawaited(_open(plugin.package.manifest.id)),
          onUpdate: () => unawaited(updateEduPlugin(context, plugins, plugin.package.manifest.id)),
        ),
        final EduCatalogPlugin item => _CatalogRow(key: ValueKey(item.id), distribution: distribution!, item: item, onDownload: () => unawaited(_download(item.id))),
        _ => const SizedBox.shrink(),
      },
    )));
    final list = CampusScrollFade(child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: CustomScrollView(slivers: [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(CampusGap.large, CampusGap.large, CampusGap.large, CampusGap.large + inset),
        sliver: SliverMainAxisGroup(slivers: [
          if (groups.isEmpty) SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8), child: Text('还没有教务插件', style: _secondary(context)))),
          for (final (index, (title, rows)) in groups.indexed) ...[
            if (index > 0) const SliverToBoxAdapter(child: SizedBox(height: CampusGap.large)),
            // 只有一组时不写组名：行里的状态与按钮已经说明了。
            if (groups.length > 1) SliverToBoxAdapter(child: EduGroupTitle(title)),
            card(rows),
          ],
          // 投稿入口只在开发者模式下（人工决策见文件头 12-04 15:27:04）。
          if (developer) ...[
            const SliverToBoxAdapter(child: SizedBox(height: CampusGap.large)),
            SliverToBoxAdapter(child: CampusSurface(padding: const EdgeInsets.symmetric(vertical: 8), child: ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              leading: const CampusIcon(CampusIcons.sourceCode),
              title: const Text('写一个插件'),
              trailing: const CampusIcon(CampusIcons.open),
              onTap: () => unawaited(_openTutorial()),
            ))),
          ],
          if (distribution != null) SliverToBoxAdapter(child: _CatalogStatus(distribution: distribution, developer: developer)),
        ]),
      ),
    ]))));
    if (!developer) return Scaffold(appBar: _bar(context, '教务插件'), body: list);
    return Scaffold(
      appBar: _bar(context, '教务插件'),
      body: Column(children: [
        Expanded(child: list),
        CampusToastAnchor(child: SafeArea(top: false, child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: SizedBox(width: double.infinity, child: FilledButton(
            style: campusProminent,
            onPressed: _installing ? null : () => unawaited(_install()),
            child: CampusBusyContent(busy: _installing, label: '从文件安装', busyLabel: '正在安装', icon: const CampusIcon(CampusIcons.installFile)),
          )),
        ))),
      ]),
    );
  });
}

// 已装的一行：教务系统与版本；签名的写维护者与审核，本机的写未审核；用不了写原因；有新版本写待同意或待更新、下面给「更新」，下载中原地显示进度。
class _InstalledRow extends StatelessWidget {
  const _InstalledRow({super.key, required this.plugins, required this.plugin, required this.onTap, required this.onUpdate});
  final EduPlugins plugins;
  final InstalledEduPlugin plugin;
  final VoidCallback onTap;
  final VoidCallback onUpdate;

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final secondary = _secondary(context);
    final manifest = plugin.package.manifest;
    final distribution = plugins.distribution;
    final pending = distribution?.pending(manifest.id);
    final next = distribution?.catalog?.current[manifest.id];
    final received = distribution?.received(manifest.id);
    final reason = eduUnavailableReason(plugins, plugin);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      leading: CampusIcon(CampusIcons.puzzle, color: colors.primary),
      title: Text(manifest.name),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        DotSeparatedText('${manifest.systemName} · ${manifest.version}', style: secondary),
        const SizedBox(height: CampusGap.hairline),
        if (plugin.unreviewed) const EduAttention('本机安装，未审核') else DotSeparatedText(eduMaintainedLine(_maintainers(manifest)), style: secondary),
        if (reason != null) ...[const SizedBox(height: CampusGap.hairline), EduAttention(reason)],
        if (pending != null && next != null) ...[
          const SizedBox(height: CampusGap.hairline),
          DotSeparatedText('新版本 ${next.version} · ${pending == EduUpdatePending.consent ? '待同意' : '待更新'}', style: secondary),
        ],
        if (received != null && next != null)
          EduDownloadProgress(received: received, total: next.size, onCancel: () => distribution!.cancel(manifest.id))
        else if (pending != null) ...[
          // 有待办时操作放在文字下面（同字体包的「重试」），不和文字抢一行的宽度。
          const SizedBox(height: CampusGap.small),
          Align(alignment: AlignmentDirectional.centerStart, child: FilledButton.icon(onPressed: onUpdate, icon: const CampusIcon(CampusIcons.sync), label: const Text('更新'))),
        ],
      ]),
      trailing: const CampusIcon(CampusIcons.next),
      onTap: onTap,
    );
  }
}

// 目录里还没装的一行：教务系统与大小、维护者与审核；点了或点下载按钮就在这一行原地下载；要新版应用的点不了。
class _CatalogRow extends StatelessWidget {
  const _CatalogRow({super.key, required this.distribution, required this.item, required this.onDownload});
  final EduDistribution distribution;
  final EduCatalogPlugin item;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final secondary = _secondary(context);
    final received = distribution.received(item.id);
    final compatible = item.compatible(distribution.appBuild);
    final ready = received == null && compatible;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      leading: CampusIcon(CampusIcons.puzzle, color: compatible ? colors.primary : colors.onSurfaceVariant),
      title: Text(item.name, style: compatible ? null : TextStyle(color: colors.onSurfaceVariant)),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        DotSeparatedText('${item.systemName} · ${eduSize(item.size)}', style: secondary),
        const SizedBox(height: CampusGap.hairline),
        DotSeparatedText(eduMaintainedLine(item.maintainers), style: secondary),
        if (!compatible) ...[const SizedBox(height: CampusGap.hairline), const EduAttention('需要新版应用')],
        if (received != null) EduDownloadProgress(received: received, total: item.size, onCancel: () => distribution.cancel(item.id)),
      ]),
      trailing: ready ? IconButton(tooltip: '下载', onPressed: onDownload, icon: CampusIcon(CampusIcons.download, color: colors.primary)) : null,
      onTap: ready ? onDownload : null,
    );
  }
}

// 目录状态（只读的一行小字）：正在检查、上次检查的时刻；没检查成写一句，原因只在开发者模式下写（读取失败照旧用上次验过签的目录）。
class _CatalogStatus extends StatelessWidget {
  const _CatalogStatus({required this.distribution, required this.developer});
  final EduDistribution distribution;
  final bool developer;

  @override
  Widget build(BuildContext context) {
    final secondary = _secondary(context);
    final last = distribution.lastRefresh;
    final error = distribution.refreshError;
    final lines = [
      if (distribution.refreshing) Text('正在检查插件目录', style: secondary) else if (last != null) Text('${formatCampusRelative(last.toIso8601String())} 检查过插件目录', style: secondary),
      if (!distribution.refreshing && error != null) ...[const EduAttention('没能检查插件目录'), if (developer) BalancedText(error, style: secondary)],
    ];
    if (lines.isEmpty) return const SizedBox.shrink();
    return Padding(padding: const EdgeInsets.fromLTRB(4, CampusGap.medium, 4, 0), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: lines));
  }
}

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
    final plugins = widget.plugins;
    final plugin = plugins.byId(widget.id);
    if (plugin == null) return Scaffold(appBar: _bar(context, '教务插件'));
    final manifest = plugin.package.manifest;
    final colors = CampusPalette.of(context);
    final secondary = _secondary(context);
    final distribution = plugins.distribution;
    final description = manifest.json['description'] as String? ?? '';
    final verified = manifest.json['verified'] as String? ?? '';
    final pending = distribution?.pending(widget.id);
    final next = distribution?.catalog?.current[widget.id];
    final received = distribution?.received(widget.id);
    final previous = distribution?.previousVersion(widget.id);
    final rollbackTo = distribution?.canRollback(widget.id) ?? false ? previous : null;
    // 已装的版本没同意过时，候选的「新增」是对空同意集算的，不写多要了什么（同授权说明的第一次用，外部审查 2.3）。
    final added = pending == EduUpdatePending.consent && plugins.consented(plugin) ? _addedLabel(distribution?.notice(widget.id)?.added ?? const EduPluginScope({}, {})) : '';
    final reason = eduUnavailableReason(plugins, plugin);
    final developer = plugins.enabled;
    final checked = _checked;
    return Scaffold(
      appBar: _bar(context, manifest.name),
      body: CampusScrollFade(child: SafeArea(bottom: false, child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: ListView(
        padding: campusScrollPadding(context, const EdgeInsets.all(16)),
        children: [
          CampusSurface(padding: const EdgeInsets.all(20), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(manifest.name, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: CampusGap.tight),
            DotSeparatedText('${manifest.systemName} · 版本 ${manifest.version}', style: secondary),
            if (plugin.unreviewed) ...[const SizedBox(height: CampusGap.small), const EduAttention('本机安装，未审核')],
            if (reason != null) ...[const SizedBox(height: CampusGap.small), EduAttention(reason)],
            if (description.isNotEmpty) ...[const SizedBox(height: CampusGap.medium), BalancedText(description, style: TextStyle(fontSize: CampusFontSize.body, color: colors.onSurface))],
          ])),
          // 有新版本：待同意的写多要了什么、点了先看授权说明；待更新（主版本变了）的写换上后要重新登录；下载中原地显示进度。
          if (next != null && (pending != null || received != null)) ...[
            const SizedBox(height: CampusGap.large),
            CampusSurface(padding: const EdgeInsets.all(20), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('新版本 ${next.version}', style: Theme.of(context).textTheme.titleMedium),
              if (pending != null) ...[
                const SizedBox(height: CampusGap.tight),
                Text(switch (pending) {
                  EduUpdatePending.consent => added.isEmpty ? '同意后才换上。' : '要$added，同意后才换上。',
                  EduUpdatePending.update => '换上后要重新登录。',
                }, style: secondary),
              ],
              if (received != null)
                EduDownloadProgress(received: received, total: next.size, onCancel: () => distribution!.cancel(widget.id))
              else ...[
                const SizedBox(height: CampusGap.medium),
                FilledButton.icon(
                  style: campusProminent,
                  onPressed: () => unawaited(updateEduPlugin(context, plugins, widget.id)),
                  icon: const CampusIcon(CampusIcons.sync),
                  label: Text(pending == EduUpdatePending.consent ? '查看并更新' : '更新'),
                ),
              ],
            ])),
          ],
          const SizedBox(height: CampusGap.large),
          _SectionTitle('权限'),
          CampusSurface(padding: const EdgeInsets.symmetric(vertical: 8), child: Column(children: [
            for (final network in manifest.network) ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              leading: CampusIcon(CampusIcons.web, color: colors.onSurfaceVariant),
              title: Text(_originLabel(network.origin)),
              subtitle: DotSeparatedText(_networkDetail(network), style: secondary),
            ),
            if (manifest.readCookies.isNotEmpty) ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              leading: CampusIcon(CampusIcons.key, color: colors.onSurfaceVariant),
              title: const Text('读取 cookie'),
              subtitle: Text((manifest.readCookies.toList()..sort()).join('、'), style: secondary),
            ),
          ])),
          const SizedBox(height: CampusGap.large),
          _SectionTitle('信息'),
          CampusSurface(padding: const EdgeInsets.all(20), child: CampusFieldTable(rows: [
            ('来源', plugin.unreviewed ? '从文件安装' : '签名发布，已审核'),
            ('维护者', _maintainers(manifest).join('、')),
            ('许可', manifest.json['license'] as String? ?? ''),
            ('源代码', manifest.json['repository'] as String? ?? ''),
            ('自带学校', manifest.schools.isNotEmpty ? '${manifest.schools.length} 所' : manifest.customAddress ? '没有，可以自己添加学校' : '没有'),
            ('作者说明', verified),
            ('安装时间', formatCampusRelative(plugin.installedAt.toIso8601String())),
            ('上一版本', previous?.toString() ?? ''),
            ('插件 ID', manifest.id),
          ])),
          // 回滚给所有人；自检与运行日志只在开发者模式下。
          if (rollbackTo != null || developer) ...[
            const SizedBox(height: CampusGap.large),
            CampusSurface(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (rollbackTo != null) OutlinedButton.icon(
                  onPressed: () => unawaited(rollbackEduPlugin(context, plugins, widget.id)),
                  icon: const CampusIcon(CampusIcons.restore),
                  label: Text(eduRollbackLabel(rollbackTo, manifest.version)),
                ),
                if (developer) ...[
                  OutlinedButton(onPressed: _checking ? null : () => unawaited(_check()), child: CampusBusyContent(busy: _checking, label: '自检', busyLabel: '自检中', icon: const CampusIcon(CampusIcons.check))),
                  OutlinedButton.icon(
                    onPressed: () => unawaited(Navigator.push(context, CampusPageRoute<void>(name: 'EduPluginLogsPage', builder: (_) => EduPluginLogsPage(plugins: plugins, id: widget.id)))),
                    icon: const CampusIcon(CampusIcons.logs),
                    label: const Text('运行日志'),
                  ),
                ],
              ]),
              if (checked != null) ...[
                const SizedBox(height: CampusGap.medium),
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  CampusIcon(checked.ok ? CampusIcons.success : CampusIcons.warning, size: 18, color: checked.ok ? colors.onSurfaceVariant : colors.danger),
                  const SizedBox(width: CampusGap.small),
                  Expanded(child: checked.ok
                    ? DotSeparatedText('插件本身检查通过 · 没有联网', style: secondary)
                    : BalancedText(checked.error ?? '', style: TextStyle(fontSize: CampusFontSize.secondary, color: colors.danger))),
                ]),
              ],
            ])),
          ],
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
          return SelectionArea(child: CustomScrollView(slivers: [
            SliverPadding(
              padding: const EdgeInsets.all(16),
              sliver: logs.isEmpty
                  ? SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8), child: Text('还没有日志', style: _secondary(context))))
                  : CampusSliverCard(sliver: SliverList.builder(
                      addRepaintBoundaries: false,
                      itemCount: logs.length,
                      itemBuilder: (context, index) {
                        final log = logs[index];
                        return CampusCardRow(
                          first: index == 0,
                          last: index == logs.length - 1,
                          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            DotSeparatedText('${formatCampusClock(log.at, seconds: true)} · ${_levels[log.level] ?? log.level}', style: TextStyle(fontSize: CampusFontSize.secondary, color: log.level == 'warn' ? colors.attentionText : colors.onSurfaceVariant)),
                            const SizedBox(height: CampusGap.hairline),
                            BalancedText(log.message, style: TextStyle(fontSize: CampusFontSize.body, color: colors.onSurface)),
                          ])),
                        );
                      },
                    )),
            ),
            const CampusScrollTail(),
          ]));
        },
      ))))),
    );
  }
}
