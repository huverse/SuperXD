import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/diagnostic_upload.dart';
import 'package:superxd/local/developer_settings.dart';
import 'package:superxd/domain/festival.dart';
import 'package:superxd/local/diagnostic_log.dart';
import 'package:superxd/page/festival/festival_catalog.dart';
import 'package:superxd/page/festival/festival_reward.dart';
import 'package:superxd/page/festival/festival_stage.dart';
import 'package:superxd/page/edu_plugins_page.dart';
import 'package:superxd/page/qr_scan_page.dart';
import 'package:superxd/page/shell_page.dart';
import 'package:superxd/theme/campus_field_table.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/native_glass.dart';

// 导出日志包的结果：安卓存进 Download/SuperXD，iOS 与原生鸿蒙经系统面板/文件选择器导出（取消也算没完成）。
String _exportedText(String? filename) => filename == null ? '导出没完成，请重试' : defaultTargetPlatform == TargetPlatform.iOS || campusIsOhos ? '已导出：$filename' : '已保存到 Download/SuperXD：$filename';

// 上传诊断包前的确认（人工决策见 domain/diagnostic_upload.dart）：每次都问，写明传什么、传到哪、保留多久、会不会记到应用账号下、怎么提前删。
// 长文案：诊断包每次上传前的确认（人工决策见 domain/diagnostic_upload.dart）。
const _uploadNotice = '把与「导出日志」相同的日志包（本机日志、运行环境与字号状态）在本机加密后传到开发者的中转服务器，只有开发者能解开，'
    '$diagnosticUploadKeepDays 天后自动删除。传完会给你一个诊断编号，把它告诉开发者。登录着应用账号时还会记在账号下，可在应用账号页删除；没登录的要提前删除，凭编号联系开发者。';

// 运行环境各项的显示名（键见组合根 app_diagnostics.dart 的 appEnvironment）。
const _environmentLabels = {'version': '版本', 'build': '构建号', 'flavor': '渠道', 'os': '系统', 'sdk': 'API 级别', 'device': '机型', 'abi': '处理器架构'};

// 开发者选项：只在开发者模式开着时从「关于」进来。日志的查看、导出与清除，性能浮层，运行环境；关掉开发者模式即删开发者模式日志。
// 电脑端拷出本机日志目录的命令：Android 用 adb pull，鸿蒙调试版把沙箱路径映射成 hdc file recv 的外部路径。
String developerPullLogsCommand(String path, {bool? isOhos}) {
  if (isOhos ?? campusIsOhos) {
    const sandboxPrefix = '/data/storage/el2/base/';
    final externalPath = path.startsWith(sandboxPrefix)
        ? '/data/app/el2/100/base/com.superxd.superxd/${path.substring(sandboxPrefix.length)}'
        : path;
    return 'hdc file recv $externalPath .';
  }
  return 'adb pull $path';
}

class DeveloperPage extends StatefulWidget {
  const DeveloperPage({super.key, required this.developer, required this.logs});
  final DeveloperSettings developer;
  final DiagnosticLog logs;

  @override
  State<DeveloperPage> createState() => _DeveloperPageState();
}

class _DeveloperPageState extends State<DeveloperPage> {
  late Future<int> _size = widget.logs.totalBytes();
  bool _exporting = false;
  // 上传诊断包：传的过程在按钮上原地显示（加密中、上传中百分比），传完按钮换成诊断编号、点了复制。
  bool _uploading = false;
  double? _sent;
  String? _diagnosticId;

  void _refreshSize() => setState(() {
    _size = widget.logs.totalBytes();
  });

  Future<void> _turnOff() async {
    // 装了本机教务插件时一并说明会停用（插件页的人工决策见 edu_plugins_page.dart 文件头；签名发布的不跟开发者模式）。
    final plugins = EduPluginsScope.of(context)?.installed.any((plugin) => plugin.unreviewed) ?? false;
    final agreed = await showCampusConfirm(context, title: '关闭开发者模式', message: plugins ? '删除开发者模式日志，错误记录保留；本机教务插件会停用' : '删除开发者模式日志，错误记录保留', action: '关闭', destructive: true);
    if (!agreed || !mounted) return;
    await widget.developer.setEnabled(false);
    await widget.logs.clearDiagnostics();
    if (mounted) Navigator.pop(context);
  }

  Future<void> _export() async {
    setState(() => _exporting = true);
    String? filename;
    try {
      filename = await widget.logs.export();
    } catch (error, stack) {
      campusLog('[Developer] action=export errorType=${error.runtimeType}\n$stack');
    }
    if (!mounted) return;
    setState(() => _exporting = false);
    showCampusToast(context, _exportedText(filename));
  }

  Future<void> _upload() async {
    final agreed = await showCampusConfirm(context, title: '上传诊断包', message: _uploadNotice, action: '上传');
    if (!agreed || !mounted) return;
    setState(() {
      _uploading = true;
      _sent = null;
    });
    String? failure;
    DiagnosticReceipt? receipt;
    try {
      receipt = await widget.logs.upload(onProgress: (sent) {
        if (!mounted) return;
        final prevPct = _sent == null ? -1 : (_sent!.clamp(0.0, .99) * 100).floor();
        final nextPct = (sent.clamp(0.0, .99) * 100).floor();
        if (nextPct != prevPct) setState(() => _sent = sent);
      });
    } on DiagnosticUploadException catch (error) {
      failure = error.message;
    } catch (error, stack) {
      campusLog('[Developer] action=upload errorType=${error.runtimeType}\n$stack');
      failure = '上传没完成，请重试';
    }
    if (!mounted) return;
    setState(() {
      _uploading = false;
      _diagnosticId = receipt?.id;
    });
    // 登录着应用账号时已认领到账号下（人工决策见 domain/diagnostic_upload.dart），在应用账号页「我上传的诊断包」能看到、删除。
    showCampusToast(context, failure ?? (receipt!.claimed ? '已上传并记在应用账号下，把诊断编号告诉开发者' : '已上传，把诊断编号告诉开发者'));
  }

  Future<void> _copyDiagnosticId() async {
    await Clipboard.setData(ClipboardData(text: _diagnosticId!));
    if (mounted) showCampusToast(context, '已复制诊断编号');
  }

  // 加密时还没有进度；发完还要等服务器存好才算传完，所以最多写到 99%。
  String get _uploadLabel => switch (_sent) {
    null => '加密中',
    final sent => '上传中 ${(sent.clamp(0, .99) * 100).floor()}%',
  };

  // 诊断摘要（运行环境加最近的几种错误，已掩码）复制成纯文字，粘贴进聊天或 Issue，不用传整个日志包。
  Future<void> _copySummary() async {
    final text = await widget.logs.summary();
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) showCampusToast(context, '已复制诊断摘要');
  }

  Future<void> _more(BuildContext anchor) async {
    final choice = await showCampusMenu<String>(anchor, items: const [CampusMenuItem(value: 'clear', label: '清除日志', icon: CampusIcons.delete, destructive: true)]);
    if (choice != 'clear' || !mounted) return;
    final agreed = await showCampusConfirm(context, title: '清除日志', message: '删除本机的全部日志，包括错误记录。', action: '清除', destructive: true);
    if (!agreed || !mounted) return;
    await widget.logs.clear();
    if (!mounted) return;
    _refreshSize();
    showCampusToast(context, '已清除日志');
  }

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final secondary = TextStyle(fontSize: 14, color: colors.onSurfaceVariant);
    final command = developerPullLogsCommand(widget.logs.directory.path);
    final environment = [for (final MapEntry(:key, :value) in widget.logs.environment.entries) (_environmentLabels[key] ?? key, value)];
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)),
        title: const Text('开发者选项'),
      ),
      body: CampusScrollFade(child: SafeArea(bottom: false, child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: ListenableBuilder(
        listenable: widget.developer,
        builder: (context, _) => ListView(
          padding: campusScrollPadding(context, const EdgeInsets.all(16)),
          children: [
            CampusSurface(padding: EdgeInsets.zero, child: CampusSwitchTile(
              title: const Text('开发者模式'),
              subtitle: const Text('日志只存本机'),
              value: widget.developer.enabled,
              onChanged: (value) {
                if (!value) _turnOff();
              },
            )),
            const SizedBox(height: 16),
            CampusSurface(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text('日志', style: Theme.of(context).textTheme.titleMedium)),
                Builder(builder: (anchor) => IconButton(tooltip: '更多操作', onPressed: () => _more(anchor), icon: const CampusIcon(CampusIcons.manage))),
              ]),
              FutureBuilder<int>(future: _size, builder: (context, snapshot) => Text(
                // 不到 1MB 按 KB 写，免得几 KB 的日志显示成「0.0 MB」像是没有。
                switch (snapshot.data) {
                  null => ' ',
                  final bytes when bytes < 1024 * 1024 => '本机共 ${(bytes / 1024).ceil()} KB',
                  final bytes => '本机共 ${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB',
                },
                style: secondary,
              )),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                OutlinedButton.icon(
                  onPressed: () async {
                    await Navigator.push(context, CampusPageRoute<void>(name: 'DeveloperLogPage', builder: (_) => DeveloperLogPage(logs: widget.logs)));
                    if (mounted) _refreshSize();
                  },
                  icon: const CampusIcon(CampusIcons.logs),
                  label: const Text('查看日志'),
                ),
                OutlinedButton.icon(onPressed: _copySummary, icon: const CampusIcon(CampusIcons.copy), label: const Text('复制摘要')),
                FilledButton(
                  style: campusProminent,
                  onPressed: _exporting ? null : _export,
                  child: CampusBusyContent(busy: _exporting, label: '导出日志', busyLabel: '导出中', icon: const CampusIcon(CampusIcons.exportLogs)),
                ),
                // 没配中转的构建没有上传的去处，不出现这个按钮。
                if (widget.logs.canUpload)
                  switch (_diagnosticId) {
                    null => OutlinedButton(
                      onPressed: _uploading ? null : _upload,
                      child: CampusBusyContent(busy: _uploading, label: '上传诊断包', busyLabel: _uploadLabel, icon: const CampusIcon(CampusIcons.send)),
                    ),
                    final id => OutlinedButton.icon(onPressed: _copyDiagnosticId, icon: const CampusIcon(CampusIcons.copy), label: Text('诊断编号 $id')),
                  },
              ]),
              const SizedBox(height: 16),
              // 连上电脑直接拷出整个日志目录（应用专属外部目录，不需要权限，也不用先在手机上导出）。
              Text('连电脑拷出', style: secondary),
              Row(children: [
                Expanded(child: SelectableText(command, style: TextStyle(fontSize: 14, fontFamily: 'monospace', color: colors.onSurface))),
                IconButton(
                  tooltip: '复制命令',
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: command));
                    if (context.mounted) showCampusToast(context, '已复制');
                  },
                  icon: const CampusIcon(CampusIcons.copy),
                ),
              ]),
            ])),
            if (EduPluginsScope.of(context) case final plugins?) ...[
              const SizedBox(height: CampusGap.large),
              ListenableBuilder(listenable: plugins.changes, builder: (context, _) => CampusSurface(padding: EdgeInsets.zero, child: ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                leading: CampusIcon(CampusIcons.puzzle, color: colors.primary),
                title: const Text('教务插件'),
                subtitle: Text(switch (plugins.installed.where((plugin) => plugin.unreviewed).length) { 0 => '从文件安装本机插件', final count => '本机安装 $count 个' }, style: secondary),
                trailing: const CampusIcon(CampusIcons.next),
                onTap: () => unawaited(Navigator.push(context, CampusPageRoute<void>(name: 'EduPluginsPage', builder: (_) => EduPluginsPage(plugins: plugins)))),
              ))),
            ],
            const SizedBox(height: 16),
            CampusSurface(padding: EdgeInsets.zero, child: CampusSwitchTile(
              title: const Text('性能浮层'),
              value: widget.developer.performanceOverlay,
              onChanged: (value) => widget.developer.setPerformanceOverlay(value),
            )),
            if (environment.isNotEmpty) ...[
              const SizedBox(height: 16),
              CampusSurface(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('运行环境', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                CampusFieldTable(rows: environment),
              ])),
            ],
            const SizedBox(height: 16),
            // 节日预览（人工决策见 domain/festival.dart）：维护者验收每一次节日的动画与红包揭晓，不看日期、不抽签、不记播过。
            // 红包用合成的口令与二维码，按钮照常去拉起支付宝（顺便在设备上验应用链接）。
            CampusSurface(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('节日预览', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final scene in festivalCatalog)
                  OutlinedButton.icon(onPressed: () => showFestivalCelebration(context, scene), icon: const CampusIcon(CampusIcons.celebrate), label: Text(scene.occasion.name)),
                for (final (kind, label, content) in [(FestivalPrizeKind.password, '红包 · 口令', '88662027'), (FestivalPrizeKind.qrCode, '红包 · 二维码', 'https://qr.alipay.com/superxd-preview')])
                  OutlinedButton.icon(
                    onPressed: () => showFestivalReward(context, title: '节日快乐', prize: FestivalPrize(occasion: 'preview', kind: kind, content: content, note: '预览用的合成奖品', wonAt: DateTime.now().toUtc())),
                    icon: const CampusIcon(CampusIcons.gift),
                    label: DotSeparatedText(label),
                  ),
              ]),
            ])),
            if (campusIsOhos) ...[
              const SizedBox(height: 16),
              CampusSurface(padding: EdgeInsets.zero, child: Column(mainAxisSize: MainAxisSize.min, children: [
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                  leading: const CampusIcon(CampusIcons.palette),
                  title: const Text('鸿蒙底栏对比'),
                  subtitle: const Text('HdsTabs 原生沉浸光感 vs 自绘果冻底栏'),
                  trailing: const CampusIcon(CampusIcons.next),
                  onTap: () => unawaited(Navigator.push(context, CampusPageRoute<void>(name: 'OhosTabBarComparePage', builder: (_) => const _OhosTabBarComparePage()))),
                ),
                const Divider(height: 1, indent: 20, endIndent: 20),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                  leading: const CampusIcon(CampusIcons.today),
                  title: const Text('添加课表桌面卡片'),
                  subtitle: const Text('拉起系统卡片加桌页'),
                  trailing: const CampusIcon(CampusIcons.next),
                  onTap: () async {
                    final ok = await CampusOhosWidget.openFormManager();
                    if (!ok && context.mounted) showCampusToast(context, '请长按桌面图标添加今日课表卡片');
                  },
                ),
              ])),
            ],
          ],
        ),
      ))))),
    );
  }
}

// 查看页的一行：时刻、全文与出现次数（「错误」按种类汇总时大于 1）。
typedef _LogEntry = ({DateTime time, String text, int count});

// FutureBuilder 换请求时沿用上次的快照。按切段代次隔离，快速切回也要等新列表。
class _LogSnapshot {
  _LogSnapshot(this.segmentRevision, this.records);

  final int segmentRevision;
  final List<_LogEntry> records;
  final expanded = <_LogEntry>{};
}

// 查看日志：最新的在上，可在「全部」（开发者模式日志）与「错误」（平时也记的错误记录，按种类汇总、写出现几次）之间切换、按内容搜索；点一条展开全文，可复制。
class DeveloperLogPage extends StatefulWidget {
  const DeveloperLogPage({super.key, required this.logs});
  final DiagnosticLog logs;

  @override
  State<DeveloperLogPage> createState() => _DeveloperLogPageState();
}

class _DeveloperLogPageState extends State<DeveloperLogPage> {
  final _search = TextEditingController();
  bool _errorsOnly = false;
  int _segmentRevision = 0;
  late Future<_LogSnapshot> _records = _load();

  Future<_LogSnapshot> _load() async {
    final revision = _segmentRevision;
    final records = _errorsOnly
        ? [for (final kind in await widget.logs.errorKinds()) (time: kind.last, text: kind.text, count: kind.count)]
        : [for (final record in await widget.logs.recent(errorsOnly: false)) (time: record.time, text: record.text, count: 1)];
    return _LogSnapshot(revision, records);
  }

  void _reload([bool? errorsOnly]) => setState(() {
    if (errorsOnly != null && errorsOnly != _errorsOnly) {
      _errorsOnly = errorsOnly;
      _segmentRevision++;
    }
    _records = _load();
  });

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String _time(DateTime time) {
    final local = campusInstant(time);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${local.month}月${local.day}日 ${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_LogSnapshot>(
    future: _records,
    builder: _scaffold,
  );

  Widget _scaffold(BuildContext context, AsyncSnapshot<_LogSnapshot> snapshot) {
    final reading = snapshot.connectionState != ConnectionState.done;
    final data = snapshot.data?.segmentRevision == _segmentRevision ? snapshot.data : null;
    final colors = CampusPalette.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)),
        title: const Text('日志'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: CampusRefreshButton(
              label: '刷新',
              busy: reading && data != null,
              onPressed: reading ? null : _reload,
            ),
          ),
        ],
      ),
      body: SafeArea(bottom: false, child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: CampusSegmented<bool>(
            values: const [false, true],
            label: (errorsOnly) => errorsOnly ? '错误' : '全部',
            selected: _errorsOnly,
            onSelected: _reload,
          ),
        ),
        Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4), child: CampusSearchField(controller: _search, hint: '搜索模块或内容')),
        Expanded(child: ListenableBuilder(
          listenable: _search,
          builder: (context, _) {
            if (!reading && snapshot.hasError) return CampusLoadError(message: '日志读取没完成', onRetry: _reload);
            if (data == null) return const Center(child: CampusLoading(label: '正在读取'));
            final query = _search.text.trim();
            // 不分大小写的正则直接找：每按一个键都要把上千条（不少带堆栈）过一遍，比逐条转小写再找快一倍以上，没找到时快得更多。
            final pattern = query.isEmpty ? null : RegExp(RegExp.escape(query), caseSensitive: false);
            final records = data.records;
            final shown = pattern == null ? records : [for (final record in records) if (pattern.hasMatch(record.text)) record];
            if (shown.isEmpty) return Center(child: Text(records.isEmpty ? '还没有日志' : '没有匹配的日志', style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant)));
            return CampusReloadGuard(loading: reading, child: CampusScrollFade(child: ListView.builder(
              padding: campusScrollPadding(context, const EdgeInsets.fromLTRB(16, 8, 16, 16)),
              itemCount: shown.length,
              itemBuilder: (context, index) {
                final record = shown[index];
                final open = data.expanded.contains(record);
                return InkWell(
                  borderRadius: BorderRadius.circular(CampusGap.medium),
                  onTap: () => setState(() {
                    if (!data.expanded.remove(record)) data.expanded.add(record);
                  }),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        DotSeparatedText(record.count > 1 ? '共 ${record.count} 次 · 最近 ${_time(record.time)}' : _time(record.time), style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant)),
                        open
                            ? SelectableText(record.text, style: TextStyle(fontSize: 14, fontFamily: 'monospace', color: colors.onSurface))
                            : Text(record.text, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontFamily: 'monospace', color: colors.onSurface)),
                      ])),
                      if (open)
                        IconButton(
                          tooltip: '复制这条',
                          onPressed: () async {
                            await Clipboard.setData(ClipboardData(text: '${record.time.toIso8601String()} ${record.text}'));
                            if (context.mounted) showCampusToast(context, '已复制');
                          },
                          icon: const CampusIcon(CampusIcons.copy),
                        )
                      else
                        Padding(padding: const EdgeInsets.all(12), child: CampusIcon(CampusIcons.expand, size: 20, color: colors.onSurfaceVariant)),
                    ]),
                  ),
                );
              },
            )));
          },
        )),
      ])))),
    );
  }
}

// [人工决策-2026-10-21 23:48:00] 悬浮按钮打标记（用户选定，同 DoKit、vConsole 的悬浮入口）：开发者模式下浮在所有页面上的小按钮，
// 可拖到屏幕任一处、松手贴到最近的左右边（让开系统的边缘返回手势区）；点开是开发者工具：在日志里标记「这里出问题了」（记当前页面路径与可选的一句说明），
// 以及查看日志、导出、开发者选项。只在开发者模式开着时出现，关掉即消失。
class DeveloperOverlay extends StatefulWidget {
  const DeveloperOverlay({super.key, required this.developer, required this.logs, required this.navigator, required this.location, required this.child});
  final DeveloperSettings developer;
  final DiagnosticLog logs;
  // 弹工具面板、推页面用的根导航器（悬浮按钮在导航器之外）。
  final GlobalKey<NavigatorState> navigator;
  // 当前路由路径（标记时记下）。
  final String Function() location;
  final Widget child;

  @override
  State<DeveloperOverlay> createState() => _DeveloperOverlayState();
}

class _DeveloperOverlayState extends State<DeveloperOverlay> {
  // 圆钮看着 44，触区按规范至少 48：贴边与拖动的范围按 48 的实际占位算。
  static const _size = 48.0;
  Offset? _position;
  // 按钮在导航器之外，自带一层 Overlay（圆钮的 Tooltip 要它）；这层与外面的 Stack 一直在，开关开发者模式只重画按钮，
  // 不改页面的父级结构，否则整个导航器会被重建、页面状态全丢。没开时这层什么都不画，点按穿透到下面的页面。
  late final _entry = OverlayEntry(builder: _button);

  @override
  void initState() {
    super.initState();
    widget.developer.addListener(_entry.markNeedsBuild);
  }

  @override
  void dispose() {
    widget.developer.removeListener(_entry.markNeedsBuild);
    _entry
      ..remove()
      ..dispose();
    super.dispose();
  }

  void _open() {
    final context = widget.navigator.currentContext;
    if (context == null) return;
    showCampusSheet<void>(context: context, builder: (_) => CampusSheetPanel(child: _DeveloperTools(developer: widget.developer, logs: widget.logs, navigator: widget.navigator, path: widget.location())));
  }

  Widget _button(BuildContext context) => !widget.developer.enabled ? const SizedBox.shrink() : LayoutBuilder(builder: (context, constraints) {
    final padding = MediaQuery.paddingOf(context);
    // 左右让开系统手势区：全面屏的边缘返回手势在这一窄条里优先，按钮贴太近时一拖就成了返回（模拟器上拖它把应用退出了）。
    final gestures = MediaQuery.systemGestureInsetsOf(context);
    final leftEdge = 8 + gestures.left, rightEdge = constraints.maxWidth - _size - 8 - gestures.right;
    double clampX(double x) => x.clamp(leftEdge, rightEdge);
    double clampY(double y) => y.clamp(padding.top + 8, constraints.maxHeight - padding.bottom - _size - 8);
    // 默认贴右边、在屏幕高度六成处，避开顶栏操作与底栏。
    final position = _position ?? Offset(rightEdge, constraints.maxHeight * .6);
    // 位移累加在最新的位置上：一帧里会来好几个移动事件，拿这一帧开始时的位置去加，按钮只跟上手指的几分之一（模拟器上拖不动）。
    void move(Offset Function(Offset current) next) {
      _position = next(_position ?? position);
      _entry.markNeedsBuild();
    }

    return Stack(children: [
      // 性能浮层也画在这层里，不用 MaterialApp 的 showPerformanceOverlay：那个开关会在整个页面外面加一层 Stack，
      // 页面换了父级要整个重建（入场淡入重放一次、悬浮按钮回到默认位置）。浮层不接点按，点按照样落到下面的页面。
      if (widget.developer.performanceOverlay) Positioned(top: 0, left: 0, right: 0, child: PerformanceOverlay.allEnabled()),
      Positioned(
        left: clampX(position.dx),
        top: clampY(position.dy),
        child: GestureDetector(
          // 从按下处算位移（默认从认出拖动时算，会丢掉开头那一小段），按钮一直跟在手指下面。
          dragStartBehavior: DragStartBehavior.down,
          onPanUpdate: (details) => move((current) => Offset(clampX(current.dx + details.delta.dx), clampY(current.dy + details.delta.dy))),
          onPanEnd: (_) => move((current) => Offset(current.dx + _size / 2 < constraints.maxWidth / 2 ? leftEdge : rightEdge, clampY(current.dy))),
          // 悬浮入口位于根 Navigator 之上的独立 Overlay：使用轻量高透磨砂实色圆钮并独立重绘边界，绝不在此处挂载无分组 BackdropFilter，
          // 避免开启开发者模式后全应用任意页面每一帧动画都被迫额外结算一次整屏背景帧缓冲。
          child: _DeveloperFloatingButton(onPressed: _open),
        ),
      ),
    ]);
  });

  @override
  Widget build(BuildContext context) => Stack(children: [
    widget.child,
    Positioned.fill(child: Overlay(initialEntries: [_entry])),
  ]);
}

class _DeveloperFloatingButton extends StatelessWidget {
  const _DeveloperFloatingButton({required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final fill = palette.glassFallback.withValues(alpha: palette.isDark ? .92 : .94);
    final border = palette.isDark
        ? Colors.white.withValues(alpha: .16)
        : palette.primary.withValues(alpha: .18);
    return RepaintBoundary(
      child: Semantics(
        button: true,
        label: '开发者工具',
        child: Tooltip(
          message: '开发者工具',
          excludeFromSemantics: true,
          child: SizedBox.square(
            dimension: 48,
            child: Center(
              child: SizedBox.square(
                dimension: 44,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: fill,
                    shape: BoxShape.circle,
                    border: Border.all(color: border),
                    boxShadow: const [
                      BoxShadow(color: Color(0x1F000000), blurRadius: 12, offset: Offset(0, 4)),
                    ],
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: onPressed,
                      child: Center(
                        child: IconTheme.merge(
                          data: IconThemeData(color: palette.onSurface, size: 22),
                          child: const CampusIcon(CampusIcons.developer),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DeveloperTools extends StatefulWidget {
  const _DeveloperTools({required this.developer, required this.logs, required this.navigator, required this.path});
  final DeveloperSettings developer;
  final DiagnosticLog logs;
  final GlobalKey<NavigatorState> navigator;
  final String path;

  @override
  State<_DeveloperTools> createState() => _DeveloperToolsState();
}

class _DeveloperToolsState extends State<_DeveloperTools> {
  final _note = TextEditingController();
  bool _exporting = false;
  bool _marking = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  // 标记写成一条 [Mark] 日志并立即落盘，事后按它定位出问题的那一段；说明是本人写的，落盘时同样掩码。
  // 落盘要几十毫秒，弹层退场时还算挂着：连点两下会走两遍、第二遍把底下的页面也关掉，所以标记中不再响应。
  Future<void> _mark() async {
    if (_marking) return;
    _marking = true;
    final note = _note.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    campusLog('[Mark] action=mark path=${widget.path}${note.isEmpty ? '' : ' note=$note'}');
    await widget.logs.flush();
    if (!mounted) return;
    Navigator.pop(context);
    final root = widget.navigator.currentContext;
    if (root != null && root.mounted) showCampusToast(root, '已标记');
  }

  void _push(String name, Widget page) {
    Navigator.pop(context);
    widget.navigator.currentState?.push(CampusPageRoute<void>(name: name, builder: (_) => page));
  }

  Future<void> _export() async {
    setState(() => _exporting = true);
    String? filename;
    try {
      filename = await widget.logs.export();
    } catch (error, stack) {
      campusLog('[Developer] action=export errorType=${error.runtimeType}\n$stack');
    }
    if (!mounted) return;
    setState(() => _exporting = false);
    showCampusToast(context, _exportedText(filename));
  }

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 8, 0),
          child: Row(
            children: [
              Expanded(child: Text('开发者工具', style: Theme.of(context).textTheme.titleMedium)),
              IconButton(tooltip: '关闭', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.close)),
            ],
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('当前页面 ${widget.path}', style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant)),
              SizedBox(height: campusFieldGap(context)),
              TextField(controller: _note, maxLength: 100, style: const TextStyle(fontSize: 16), decoration: const InputDecoration(labelText: '说明（可不填）', counterText: '')),
              const SizedBox(height: 12),
              FilledButton.icon(style: campusProminent, onPressed: _mark, icon: const CampusIcon(CampusIcons.pin), label: const Text('标记这里')),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                OutlinedButton.icon(onPressed: () => _push('DeveloperLogPage', DeveloperLogPage(logs: widget.logs)), icon: const CampusIcon(CampusIcons.logs), label: const Text('查看日志')),
                OutlinedButton(
                  onPressed: _exporting ? null : _export,
                  child: CampusBusyContent(busy: _exporting, label: '导出日志', busyLabel: '导出中', icon: const CampusIcon(CampusIcons.exportLogs)),
                ),
                OutlinedButton.icon(onPressed: () => _push('DeveloperPage', DeveloperPage(developer: widget.developer, logs: widget.logs)), icon: const CampusIcon(CampusIcons.developer), label: const Text('开发者选项')),
              ]),
            ]),
          ),
        ),
      ],
    );
  }
}

// 鸿蒙 26 真机底栏 A/B 对比页（开发者选项内，仅鸿蒙可见）：同屏同背景对比外挂原生 HdsTabs 与自绘 DragNavigationBar。
class _OhosTabBarComparePage extends StatefulWidget {
  const _OhosTabBarComparePage();

  @override
  State<_OhosTabBarComparePage> createState() => _OhosTabBarComparePageState();
}

class _OhosTabBarComparePageState extends State<_OhosTabBarComparePage> {
  static const _labels = ['今天', '服务', '消息', '我的'];
  static const _icons = [CampusIcons.today, CampusIcons.services, CampusIcons.messages, CampusIcons.account];
  static const _selectedIcons = [CampusIcons.todaySelected, CampusIcons.servicesSelected, CampusIcons.messagesSelected, CampusIcons.accountSelected];

  bool _useNativeHds = true;
  bool _privacyOn = false;
  int _selected = 0;
  double _nativeHeight = NativeTabBar.hdsHeight;
  String? _probeStatus;

  @override
  void initState() {
    super.initState();
    CampusSmartReach.retain();
  }

  @override
  void dispose() {
    CampusSmartReach.release();
    super.dispose();
  }

  Future<void> _testScanKit() async {
    final code = await Navigator.push<String>(
      context,
      CampusPageRoute<String>(name: 'QrScanPage', builder: (_) => QrScanPage(hint: '对准任意二维码测试原生 ScanKit', accept: (_) => null)),
    );
    if (!mounted) return;
    setState(() => _probeStatus = code == null ? 'ScanKit 已取消' : 'ScanKit 识别成功（${code.length} 字符）');
  }

  Future<void> _testShareKit() async {
    final ok = await CampusOhosShare.shareText(title: 'SuperXD 原生鸿蒙', text: 'https://github.com/huverse/SuperXD', description: 'ShareKit 原生分享测试');
    if (mounted) setState(() => _probeStatus = ok ? 'ShareKit 面板已拉起' : 'ShareKit 分享未完成');
  }

  String _handLabel(SmartReachHand hand) => switch (hand) {
    SmartReachHand.left => '左手握持',
    SmartReachHand.right => '右手握持',
    SmartReachHand.both => '双手握持',
    SmartReachHand.unknown => '等待感知',
  };

  static Future<void> _shareDemo() => CampusOhosShare.setKnockText(
    title: 'SuperXD 原生鸿蒙',
    text: 'https://github.com/huverse/SuperXD',
    description: '碰一碰或隔空传送分享 SuperXD',
  );

  @override
  Widget build(BuildContext context) => CampusKnockShareScope(onActivate: _shareDemo, child: _content(context));

  Widget _content(BuildContext context) {
    final palette = CampusPalette.of(context);
    final reserved = CampusFloatingBar.reservedOf(context, nativeHeight: _useNativeHds ? _nativeHeight : null);
    return CampusPrivacyGuard(
      enabled: _privacyOn,
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)),
          title: const Text('鸿蒙原生能力验证'),
        ),
        body: Stack(
          children: [
            Positioned.fill(
              child: CampusScrollFade(
                child: ListView(
                  padding: EdgeInsets.fromLTRB(16, 12, 16, reserved),
                  children: [
                    CampusSegmented<bool>(
                      values: const [true, false],
                      label: (value) => value ? '原生 HdsTabs' : '自绘果冻栏',
                      selected: _useNativeHds,
                      onSelected: (value) => setState(() => _useNativeHds = value),
                    ),
                    const SizedBox(height: 16),
                    CampusSurface(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('原生套件联调', style: Theme.of(context).textTheme.titleMedium),
                          const SizedBox(height: 8),
                          ValueListenableBuilder<SmartReachHand>(
                            valueListenable: CampusSmartReach.hand,
                            builder: (context, hand, _) => DotSeparatedText(
                              '智感握姿 · ${_handLabel(hand)}',
                              style: TextStyle(fontSize: 14, color: palette.onSurfaceVariant),
                            ),
                          ),
                          if (_probeStatus case final status?) ...[
                            const SizedBox(height: 6),
                            Text(status, style: TextStyle(fontSize: 14, color: palette.primary)),
                          ],
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              OutlinedButton.icon(onPressed: _testScanKit, icon: const CampusIcon(CampusIcons.scan), label: const Text('ScanKit 扫码')),
                              OutlinedButton.icon(onPressed: _testShareKit, icon: const CampusIcon(CampusIcons.share), label: const Text('ShareKit 分享')),
                              OutlinedButton.icon(
                                onPressed: () => setState(() {
                                  _privacyOn = !_privacyOn;
                                  _probeStatus = _privacyOn ? '已开防截屏隐私窗' : '已关防截屏隐私窗';
                                }),
                                icon: const CampusIcon(CampusIcons.privacy),
                                label: Text(_privacyOn ? '关防截屏' : '开防截屏'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    for (var i = 0; i < 6; i++) ...[
                      CampusSurface(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            DotSeparatedText('${_labels[_selected]} · 卡片 ${i + 1}', style: Theme.of(context).textTheme.titleMedium),
                            const SizedBox(height: 6),
                            Text(
                              _useNativeHds ? '原生沉浸光感与左右跟手，滚屏验透底模糊' : '自绘果冻弹性与流光，滚屏对比手感',
                              style: TextStyle(fontSize: 14, color: palette.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                  ],
                ),
              ),
            ),
            if (_useNativeHds)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: _nativeHeight,
                child: NativeTabBar(
                  selected: _selected,
                  tint: palette.primary,
                  items: [
                    for (var i = 0; i < _labels.length; i++)
                      NativeTabItem(
                        title: _labels[i],
                        icon: _icons[i],
                        selectedIcon: _selectedIcons[i],
                        badge: i == 2 ? 3 : 0,
                        dot: i == 3,
                      ),
                  ],
                  onSelected: (index) => setState(() => _selected = index),
                  onHeight: (height) {
                    if (mounted && (height - _nativeHeight).abs() > 0.5) {
                      setState(() => _nativeHeight = height);
                    }
                  },
                ),
              )
            else
              CampusFloatingBar(
                count: _labels.length,
                keyboard: MediaQuery.viewInsetsOf(context).bottom > 0,
                child: DragNavigationBar(
                  selected: _selected,
                  badges: const [0, 0, 3, 0],
                  dots: const [false, false, false, true],
                  onSelected: (index) => setState(() => _selected = index),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
