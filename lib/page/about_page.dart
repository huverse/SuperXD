import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:superxd/application/app_health.dart';
import 'package:superxd/application/app_updates.dart';
import 'package:superxd/domain/app_update.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/painting.dart';
import 'package:superxd/local/developer_settings.dart';
import 'package:superxd/local/diagnostic_log.dart';
import 'package:superxd/page/app_update_dialog.dart';
import 'package:superxd/page/app_feedback_dialog.dart';
import 'package:superxd/page/developer_page.dart';
import 'package:superxd/page/licenses_page.dart';
import 'package:superxd/page/paintings_page.dart';
import 'package:superxd/page/third_party_page.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';

const sourceRepositoryUrl = 'https://github.com/huverse/SuperXD';

PackageInfo? _cachedPackageInfo;

// 启动时顺手读好一次安装包信息，打开关于页首帧就能直接画出版本号、不再跳变。
Future<void> warmPackageInfo() async {
  try {
    _cachedPackageInfo = await PackageInfo.fromPlatform();
  } catch (_) {}
}

// [人工决策-2026-10-05 01:28:53] “我的”只留“关于”一个入口：版本、用户协议、隐私政策、开源许可（原“开源与第三方声明”并入）、源代码与反馈都在关于页。
class AboutPage extends StatefulWidget {
  const AboutPage({super.key, this.packageInfo, this.openUrl, this.updates, this.health, this.developer, this.logs, this.paintings});
  // 测试注入版本信息与打开链接，默认读安装包、交给系统浏览器。
  final Future<PackageInfo>? packageInfo;
  final Future<bool> Function(Uri url)? openUrl;
  // 应用内更新；没配中转或不是发布渠道的构建为空，不显示检查更新。
  final AppUpdates? updates;
  // 新版本反馈（装了这个版本 14 天内、没交过才显示，人工决策见 domain/app_health.dart）；没配中转为空。
  final AppHealth? health;
  // 开发者模式与本机日志（设备级）；为空时连点版本号不开启开发者模式。
  final DeveloperSettings? developer;
  final DiagnosticLog? logs;
  // 开屏画作；为空（测试）时不显示「开屏画作」。
  final PaintingGallery? paintings;

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  late final Future<PackageInfo> _info = widget.packageInfo ??
      (_cachedPackageInfo != null ? SynchronousFuture<PackageInfo>(_cachedPackageInfo!) : PackageInfo.fromPlatform());

  @override
  void initState() {
    super.initState();
    // 只有真实运行（未注入测试 packageInfo）时在进入关于页停稳后顺手预热开源声明文本，避免单元测试假时钟留下挂起任务。
    if (widget.packageInfo == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await waitForCampusRouteSettle(context);
        if (!mounted) return;
        unawaited(warmThirdPartyNotices());
      });
    }
  }

  Future<void> _open(String url) async {
    var opened = false;
    try {
      opened = await (widget.openUrl ?? (uri) => launchUrl(uri, mode: LaunchMode.externalApplication))(Uri.parse(url));
    } catch (error, stack) {
      campusLog('[About] action=openUrl errorType=${error.runtimeType}\n$stack');
    }
    if (!opened && mounted) await showCampusNotice(context, '没有可打开链接的浏览器。\n$url');
  }

  Future<void> _feedback(AppHealth health) async {
    if (await showAppFeedback(context, health) == true && mounted) showCampusToast(context, '收到了，谢谢');
  }

  // 手动检查：已查到新版或正在下载时直接打开更新弹窗；否则先查，查到再弹，查不到在行尾说明。
  Future<void> _checkUpdate(AppUpdates updates) async {
    if (updates.urgency == AppUpdateUrgency.none) await updates.check();
    if (!mounted) return;
    if (updates.urgency != AppUpdateUrgency.none) {
      await showAppUpdateDialog(context, updates, openUrl: widget.openUrl);
    } else if (updates.phase == AppUpdatePhase.failed) {
      await showCampusNotice(context, updates.error ?? '检查更新没完成，请稍后再试');
    }
  }

  // 连点版本号 7 次开启开发者模式（同 Android 系统的开发者选项，开工前已向用户说明的默认做法）：两次点按隔 2 秒以上重新数，
  // 第 4 次起提示还差几次，第 7 次先说明会记什么、确认了才开；已经开着时点一下提示一次。开启后本页多一项「开发者选项」。
  int _taps = 0;
  DateTime? _lastTap;
  Future<void> _tapVersion() async {
    final developer = widget.developer;
    if (developer == null) return;
    if (developer.enabled) {
      showCampusToast(context, '已处于开发者模式');
      return;
    }
    final now = DateTime.now(), last = _lastTap;
    _taps = last != null && now.difference(last) < const Duration(seconds: 2) ? _taps + 1 : 1;
    _lastTap = now;
    if (_taps < 7) {
      if (_taps >= 4) showCampusToast(context, '再点 ${7 - _taps} 次进入开发者模式');
      return;
    }
    _taps = 0;
    final agreed = await showCampusConfirm(
      context,
      title: '开启开发者模式',
      // 长文案：开启前写明本机日志记什么、存多久（隐私政策第十三节）。
      message: '运行日志（页面切换、请求接口与耗时、卡顿与内存）写进本机，最多 7 天、20MB，不自动上传；不记密码、Cookie、链接与请求内容。',
      action: '开启',
    );
    if (!agreed || !mounted) return;
    await developer.setEnabled(true);
    if (mounted) showCampusToast(context, '已开启开发者模式');
  }

  // 行尾只读状态，不用主色。
  String? _updateStatus(AppUpdates updates) => switch (updates.phase) {
    AppUpdatePhase.checking => '正在检查…',
    AppUpdatePhase.upToDate => '已是最新版本',
    AppUpdatePhase.downloading => '正在下载 ${(updates.progress * 100).floor()}%',
    AppUpdatePhase.verifying => '正在核对',
    _ when updates.urgency != AppUpdateUrgency.none => '新版本 ${updates.release!.versionName}',
    AppUpdatePhase.failed => '检查失败',
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    const rowPadding = EdgeInsets.symmetric(horizontal: 20);
    Widget row(IconData icon, String title, VoidCallback onTap, {bool external = false}) => ListTile(
      contentPadding: rowPadding, leading: CampusIcon(icon), title: Text(title), onTap: onTap,
      trailing: CampusIcon(external ? CampusIcons.open : CampusIcons.next),
    );
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)),
        title: const Text('关于'),
      ),
      body: CampusScrollFade(child: SafeArea(bottom: false, child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: ListView(
        padding: campusScrollPadding(context, const EdgeInsets.all(16)),
        children: [
          Padding(padding: const EdgeInsets.symmetric(vertical: 24), child: FutureBuilder<PackageInfo>(
            future: _info,
            initialData: widget.packageInfo == null ? _cachedPackageInfo : null,
            builder: (context, snapshot) {
              final info = snapshot.data;
              return Column(children: [
                // [人工决策-2026-10-19 18:51:59] 名称上方放应用图标（用户从只有名称、应用图标、XD 字标三种实物中选定，同 iOS、鸿蒙的关于页）。
                // 原创图标搭配主题文字，深色下也能看清应用名和渠道后缀。
                ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: Image.asset(
                    'assets/app_icon.webp',
                    width: 80,
                    height: 80,
                    cacheWidth: (80 * MediaQuery.devicePixelRatioOf(context)).round(),
                    semanticLabel: '应用图标',
                  ),
                ),
                const SizedBox(height: 16),
                Text(info?.appName ?? 'SuperXD', textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineMedium),
                const SizedBox(height: 8),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _tapVersion,
                  child: Text(
                    info == null ? ' ' : '版本 ${info.version}（${info.buildNumber}）',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
                  ),
                ),
              ]);
            },
          )),
          if (widget.updates case final updates?) ...[
            CampusSurface(padding: EdgeInsets.zero, child: ListenableBuilder(
              listenable: updates,
              builder: (context, _) {
                final status = _updateStatus(updates);
                return ListTile(
                  contentPadding: rowPadding, leading: const CampusIcon(CampusIcons.sync), title: const Text('检查更新'),
                  onTap: updates.phase == AppUpdatePhase.checking ? null : () => _checkUpdate(updates),
                  trailing: status == null ? const CampusIcon(CampusIcons.next) : Text(status, style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant)),
                );
              },
            )),
            const SizedBox(height: 16),
          ],
          if (widget.health case final health?)
            ListenableBuilder(
              listenable: health,
              builder: (context, _) => health.feedbackOpen
                  ? Padding(padding: const EdgeInsets.only(bottom: 16), child: CampusSurface(padding: EdgeInsets.zero, child: row(CampusIcons.thumbsUp, '新版本反馈', () => _feedback(health))))
                  : const SizedBox.shrink(),
            ),
          CampusSurface(padding: EdgeInsets.zero, child: Column(children: [
            row(CampusIcons.terms, '用户协议', () => context.push('/legal/service')),
            row(CampusIcons.privacy, '隐私政策', () => context.push('/legal/privacy')),
          ])),
          const SizedBox(height: 16),
          // 开屏画作：看全部画作、存原图到相册（人工决策见 painting_splash.dart）。
          if (widget.paintings case final paintings? when paintings.paintings.isNotEmpty) ...[
            CampusSurface(padding: EdgeInsets.zero, child: row(CampusIcons.images, '开屏画作', () => Navigator.push(context, CampusPageRoute<void>(name: 'PaintingsPage', builder: (context) => PaintingsPage(gallery: paintings))))),
            const SizedBox(height: 16),
          ],
          CampusSurface(padding: EdgeInsets.zero, child: Column(children: [
            row(CampusIcons.info, '开源许可', () => Navigator.push(context, CampusPageRoute<void>(name: 'ThirdPartyPage', builder: (context) => const ThirdPartyPage()))),
            row(CampusIcons.sourceCode, '源代码', () => _open(sourceRepositoryUrl), external: true),
            row(CampusIcons.feedback, '反馈问题', () => _open('$sourceRepositoryUrl/issues'), external: true),
          ])),
          if (widget.developer case final developer?)
            if (widget.logs case final logs?)
              ListenableBuilder(
                listenable: developer,
                builder: (context, _) => developer.enabled
                    ? Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: CampusSurface(padding: EdgeInsets.zero, child: row(
                          CampusIcons.developer,
                          '开发者选项',
                          () => Navigator.push(context, CampusPageRoute<void>(name: 'DeveloperPage', builder: (context) => DeveloperPage(developer: developer, logs: logs))),
                        )),
                      )
                    : const SizedBox.shrink(),
              ),
          const GalaxyousAttribution(),
        ],
      ))))),
    );
  }
}
