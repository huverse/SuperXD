import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_prose.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_account_sheet.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_activity_card.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_controller.dart';
import 'package:superxd/toolbox/toolbox_image.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_service.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_course_page.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_credential_pack.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_face_sheet.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_group_page.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_history_page.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_models.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_qrcode.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_settings_sheet.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_share_page.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_store.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

// 扫别人的代签码：扫到就导入，导入前把「本机会保存对方的账号与凭据」说清楚。
// 抽成独立函数便于测试直接驱动这条流程（菜单在测试环境里的定位不可靠）。
Future<void> importChaoxingTicket(
  BuildContext context, {
  required ChaoxingController controller,
  ToolboxQrScan? scan,
}) async {
  if (scan == null) {
    await showCampusNotice(context, '当前版本不能扫码，请让对方出示代签码后再试');
    return;
  }
  final raw = await scan(
    context,
    '把对方的代签二维码放入框内',
    (value) => decodeChaoxingPackTicket(value) == null ? chaoxingNotPackTicketMessage : null,
  );
  if (raw == null || !context.mounted) return;
  final agreed = await showCampusConfirm(
    context,
    title: '导入代签账号',
    // 长文案：导入代签账号的授权说明。
    message: '导入后本机会保存对方的手机号、登录凭据、设备码、账号设备标识与机型、附带的人脸照片记录，用来替他签到；对方改了密码时可以重新登录修复。你可以在账号菜单里随时删掉。',
    action: '导入',
  );
  if (!agreed || !context.mounted) return;
  try {
    final record = await controller.importCredentialTicket(raw);
    if (context.mounted) showCampusToast(context, '已导入 ${record.name}');
  } on ChaoxingFailure catch (failure) {
    if (context.mounted) await showCampusNotice(context, failure.message);
  } catch (failure, stack) {
    campusLog('[Chaoxing] action=import errorType=${failure.runtimeType}\n$stack');
    if (context.mounted) await showCampusNotice(context, '导入没完成，请稍后重试');
  }
}

// 首次登录前的第三方说明；条款版本变了要重新征得同意（第 2 版加了设备信息上传与 OAID，第 3 版加了地图页「定位到我」按需申请定位权限，第 4 版改为打开位置签到就申请定位权限）。
// [人工决策-2026-10-18 13:07:53] 第 5 版：推断正在上的课会读本应用课表，原来的「本功能与教务账号无关」不再严格成立，
// 改写成只在本机读本应用课表比对课名与时间、不发给任何人、不读教务密码；升版本让已同意过的人重新确认（用户选定）。
// [人工决策-2026-11-24 13:24:06] 第 6 版：用户要求面向用户的文字一起重写得简洁（见 lib/page/legal_page.dart 同一时刻那条），
// 第 4 条改正为网页版高德与系统定位（11-10 起已是网页版，旧文还写高德 SDK 与高德定位，与隐私政策不符）；升版本让已同意过的人重新确认。
// 同意记录按工具 id 存，清除数据时框架按同一个 id 撤掉。
const chaoxingConsentService = ChaoxingService.serviceId;
// [人工决策-2026-12-01 21:45:28] 用户同意同步设备信息与分享格式；说明新增按账号保存标识/机型、设备码冲突恢复和学习通新线路，再次同意后才联网。
const chaoxingConsentVersion = 'chaoxing-sign-7';

class ChaoxingPage extends StatefulWidget {
  const ChaoxingPage({super.key, required this.runtime});
  final ToolboxRuntime runtime;
  @override
  State<ChaoxingPage> createState() => _ChaoxingPageState();
}

class _ChaoxingPageState extends State<ChaoxingPage> {
  // 账号闭环要等运行时打开本机库之后才能建，所以先为空。
  ChaoxingController? _controller;
  ChaoxingService? _service;
  String? _startError;
  // 下拉刷新进行中：这时只有顶部的下拉指示在转，列表里不再另显示加载。
  bool _pulling = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      await widget.runtime.initialize();
      // 学习通的服务由本工具自己打开（框架只给目录与公共能力）。
      final service = await widget.runtime.service<ChaoxingService>(ChaoxingService.serviceId);
      _service = service;
      final controller = ChaoxingController(
        accounts: service.accounts,
        hub: service.hub,
        filePublisher: service.filePublisher,
        timetable: widget.runtime.campusTimetable,
      );
      if (!mounted) {
        controller.dispose();
        return;
      }
      // 本机已有学习通账号、但还没同意过当前版本的说明（比如新加了设备信息上传）时，先重新征得同意再联网；
      // 不同意就退出这个工具，已存的账号原样保留。
      if ((await service.accounts.list()).isNotEmpty && !await _grantConsent(updated: true)) {
        controller.dispose();
        if (mounted) Navigator.of(context).maybePop();
        return;
      }
      if (!mounted) {
        controller.dispose();
        return;
      }
      setState(() => _controller = controller);
      await controller.initialize();
    } catch (failure, stack) {
      campusLog('[Chaoxing] action=start errorType=${failure.runtimeType}\n$stack');
      if (mounted) setState(() => _startError = '学习通签到暂时打不开，请稍后重试');
    }
  }

  Future<bool> _grantConsent({bool updated = false}) async {
    final store = widget.runtime.store;
    if (await store.consent(chaoxingConsentService, chaoxingConsentVersion)) return true;
    if (!mounted) return false;
    await waitForCampusRouteSettle(context);
    if (!mounted) return false;
    // [人工决策-2026-10-19 17:55:48] 说明的文字不变，按存在哪、发给谁、设备信息、地图与定位、读本应用课表拆成分点（用户选定）；
    // 只改排版，同意版本不升，不用重新征得同意。11-24 第 6 版起文字照上面那条重写，分点不变。
    final agreed = await showCampusDialog<bool>(
      context: context,
      builder: (context) => CampusGlassDialog(
        title: Text(updated ? '学习通签到的说明更新了' : '登录学习通'),
        content: const SingleChildScrollView(child: CampusProse(
          // 长文案：学习通签到的同意说明。
          '1. 学习通账号和密码存在本机的系统安全存储，用来登录超星学习通（chaoxing.com）并提交签到。\n'
          '2. 签到时的位置、照片和账号信息发给学习通。\n'
          '3. 登录时加密发送设备信息，读取 OAID 算设备码。每个账号保存设备标识和机型，代签码会带上；设备码冲突时换成固定随机码再试一次，可能被标为更换设备。请求发给学习通 chaoxing.com 和 data-xxt.aichaoxing.com。\n'
          '4. 位置签到用网页版高德地图选点。打开位置签到时申请定位权限，由手机系统定位取当前位置作默认选点，不发给高德；不授权也能手动选。\n'
          '5. 推断正在上的课时，在本机读本应用里当前教务账号的课表，不发给任何人，也不读教务密码。',
          gap: 6,
        )),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(updated ? '同意' : '同意并登录')),
        ],
      ),
    ) == true;
    if (!agreed || !mounted) return false;
    await store.grantConsent(chaoxingConsentService, chaoxingConsentVersion);
    return true;
  }

  // 返回登录失败的原因（交给表单原地显示）；登录成功或没同意说明时返回空。
  Future<String?> _signIn(String phoneNumber, String password) async {
    final controller = _controller;
    if (controller == null || !await _grantConsent()) return null;
    final message = await controller.signIn(phoneNumber, password);
    if (message == null && mounted) showCampusToast(context, '已登录');
    return message;
  }

  Future<void> _pull(ChaoxingController controller) async {
    setState(() => _pulling = true);
    try {
      await controller.refresh();
    } finally {
      if (mounted) setState(() => _pulling = false);
    }
  }

  ChaoxingSignLauncher _launcher(ChaoxingController controller) => ChaoxingSignLauncher(
    controller: controller,
    scanQrCode: widget.runtime.scanQrCode,
    watchQrCode: widget.runtime.watchQrCode,
    pickImage: widget.runtime.pickImage,
    pickImages: widget.runtime.pickImages,
  );

  Future<void> _accountMenu(BuildContext anchor) async {
    final controller = _controller;
    final record = controller?.current;
    if (controller == null || record == null) return;
    // 代签要靠自建中转转交凭据包，没配中转时不显示这两项。
    final canDelegate = _service?.hub?.available ?? false;
    final action = await showCampusMenu<String>(
      anchor,
      items: [
        if (controller.accountList.length > 1)
          const CampusMenuItem(value: 'switch', label: '切换账号', icon: CampusIcons.switchAccount),
        if (controller.accountList.length > 1)
          const CampusMenuItem(value: 'accounts', label: '账号管理', icon: CampusIcons.edit),
        const CampusMenuItem(value: 'signIn', label: '登录其他账号', icon: CampusIcons.add),
        const CampusMenuItem(value: 'faces', label: '人脸照片', icon: CampusIcons.scanFace),
        const CampusMenuItem(value: 'settings', label: '签到设置', icon: CampusIcons.settings),
        if (canDelegate)
          const CampusMenuItem(value: 'ticket', label: '出示我的代签码', icon: CampusIcons.qrCode),
        if (canDelegate)
          const CampusMenuItem(value: 'import', label: '扫别人的代签码', icon: CampusIcons.scan),
        const CampusMenuItem(value: 'signOut', label: '退出登录', icon: CampusIcons.logout),
        CampusMenuItem(value: 'remove', label: '删除该账号', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'switch':
        await _pickAccount(controller);
      case 'accounts':
        await showChaoxingAccountSheet(context, controller: controller);
      case 'signIn':
        await _addAccount();
      case 'faces':
        await showChaoxingFaceSheet(context, controller: controller, record: record, pickImage: widget.runtime.pickImage);
      case 'settings':
        await showChaoxingSettingsSheet(context, controller: controller);
      case 'ticket':
        await showChaoxingTicketPage(context, controller: controller);
      case 'import':
        await _importTicket(controller);
      case 'signOut':
        await _signOut(controller);
      case 'remove':
        await _removeAccount(controller, record);
    }
  }

  // 退出登录：与删除不同，账号数据都保留（确认文案说清楚区别）。
  Future<void> _signOut(ChaoxingController controller) async {
    final agreed = await showCampusConfirm(
      context,
      title: '退出登录？',
      message: '账号与设置留在本机，下次直接用',
      action: '退出登录',
    );
    if (!agreed || !mounted) return;
    await controller.signOut();
  }

  Future<void> _importTicket(ChaoxingController controller) =>
      importChaoxingTicket(context, controller: controller, scan: widget.runtime.scanQrCode);

  // 扫课堂签到二维码直接打开那场签到（参考项目 1.19.2）：码里带活动号，课程列表里找不到这门课也能签；
  // 二维码签到在弹层里照常连续扫码（同参考项目，不拿这一次扫到的码直接提交）。
  Future<void> _scanSign(ChaoxingController controller) async {
    final scan = widget.runtime.scanQrCode;
    if (scan == null) {
      await showCampusNotice(context, '当前版本不能扫码');
      return;
    }
    final raw = await scan(context, '扫老师的课堂签到二维码', (value) => chaoxingParseQrCode(value)?.activeId == null ? '这不是课堂签到二维码' : null);
    if (raw == null || !mounted) return;
    try {
      final activity = await showCampusWaiting(context, label: '正在打开这场签到', operation: () => controller.scannedActivity(chaoxingParseQrCode(raw)!));
      if (!mounted) return;
      await _launcher(controller).open(context, activity);
    } on ChaoxingFailure catch (failure) {
      if (mounted) showCampusToast(context, failure.message);
    } catch (failure, stack) {
      campusLog('[Chaoxing] action=scan_sign errorType=${failure.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '这场签到没打开，请稍后重试');
    }
  }

  Future<void> _pickAccount(ChaoxingController controller) async {
    await showCampusSheet<void>(
      context: context,
      builder: (context) => CampusSheetPanel(
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 4, 12, 4),
                child: Row(
                  children: [
                    Expanded(child: Text('切换账号', style: Theme.of(context).textTheme.titleLarge)),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.pop(context),
                      icon: const CampusIcon(CampusIcons.close),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                  children: [
                    for (final item in controller.accountList)
                      // 滚动区内每行自带透明 Material，防止选中底色与点击水波纹画到弹层外层 Material 上溢出盖住固定标题栏。
                      Material(
                        type: MaterialType.transparency,
                        child: ListTile(
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                          title: Text(item.displayName, style: const TextStyle(fontSize: 16)),
                          subtitle: DotSeparatedText(
                            [
                              item.schoolName.isEmpty ? '学习通' : item.schoolName,
                              chaoxingMaskedPhone(item.phoneNumber),
                              ?controller.ownerLabelOf(item),
                              ?item.sessionLabel,
                              ?item.deviceCodeLabel,
                            ].join(' · '),
                            style: const TextStyle(fontSize: 14),
                          ),
                          // 当前账号这一行着选中色，不另画对号（人工决策见 theme/campus_glass_controls.dart 的 CampusGlassChip）。
                          selected: item.phoneNumber == controller.current?.phoneNumber,
                          selectedTileColor: CampusPalette.of(context).surfaceSelected,
                          selectedColor: CampusPalette.of(context).onSurface,
                          onTap: () {
                            Navigator.pop(context);
                            controller.select(item).catchError((Object error, StackTrace stack) {
                              campusLog('[Chaoxing] action=select errorType=${error.runtimeType}\n$stack');
                            });
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // 登录其他账号：弹层开着等登录结果（按钮原地显示「登录中」），成功才关、失败把原因写在弹层里；
  // 以前点了登录弹层就关，之后几十秒看不到进度，失败的原因落到首页、旁边的「重试」重拉的是列表。
  Future<void> _addAccount() async {
    var open = true;
    await showCampusSheet<void>(
      context: context,
      builder: (sheet) => ChaoxingLoginForm(
        compact: true,
        onSubmit: (phoneNumber, password) async {
          final message = await _signIn(phoneNumber, password);
          if (message == null && open && sheet.mounted) Navigator.pop(sheet);
          // 登录途中弹层被划掉了：原因改用提示条告诉用户，不悄悄丢掉。
          if (message != null && !open && mounted) showCampusToast(context, message);
          return message;
        },
      ),
    );
    open = false;
  }

  Future<void> _removeAccount(ChaoxingController controller, ChaoxingAccountRecord record) async {
    final agreed = await showCampusConfirm(
      context,
      title: '删除${record.name}？',
      message: '会删除本机保存的账号、密码与人脸照片记录，不影响学习通上的数据。',
      action: '删除',
      destructive: true,
    );
    if (!agreed || !mounted) return;
    await controller.removeAccount(record);
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      appBar: AppBar(
        title: const Text('学习通签到'),
        leading: IconButton(
          tooltip: '返回',
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              Navigator.pop(context);
            }
          },
          icon: const CampusIcon(CampusIcons.back),
        ),
        actions: [
          // 登录后才有：扫码要用当前账号读活动详情。
          if (controller != null)
            ListenableBuilder(
              listenable: controller,
              builder: (context, _) => controller.status == ChaoxingStatus.ready
                  // 顶栏操作同应用其他页：玻璃圆钮（theme 的 CampusGlassCircleButton）。
                  ? Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: CampusGlassCircleButton(
                        label: '扫签到二维码',
                        size: 44,
                        onPressed: () => unawaited(_scanSign(controller)),
                        icon: const CampusIcon(CampusIcons.scan),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
        ],
      ),
      body: switch ((controller, _startError)) {
        // 读取、登录与列表三态之间淡出淡入（同成绩页切换），不整页突变；内容区没有玻璃，可以整体改不透明度。
        (final ChaoxingController value, _) => ListenableBuilder(
          listenable: value,
          builder: (context, _) => AnimatedSwitcher(
            duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 250),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            child: KeyedSubtree(
              key: ValueKey(value.status),
              child: switch (value.status) {
                ChaoxingStatus.loading => const CampusLoading(label: '正在读取账号…'),
                ChaoxingStatus.signedOut => ChaoxingLoginForm(onSubmit: _signIn),
                ChaoxingStatus.ready => _readyBody(context, value),
              },
            ),
          ),
        ),
        (null, final String message) => CampusLoadError(
          message: message,
          onRetry: () {
            setState(() => _startError = null);
            _start();
          },
        ),
        _ => const CampusLoading(label: '正在准备…'),
      },
    );
  }

  Widget _readyBody(BuildContext context, ChaoxingController controller) {
    final palette = CampusPalette.of(context);
    final launcher = _launcher(controller);
    final inferred = {for (final activity in controller.lessonActivities) activity.activeId};
    final ongoing = [for (final activity in controller.activities) if (!inferred.contains(activity.activeId)) activity];
    return CampusScrollFade(
      child: CustomScrollView(
        slivers: [
          // 下拉刷新签到列表（同私信页的曲线动效指示器）。
          CampusRefreshControl(onRefresh: () => _pull(controller)),
          SliverPadding(
            padding: campusScrollPadding(context, const EdgeInsets.fromLTRB(16, 8, 16, 32)),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
          CampusSurface(
            child: Row(
              children: [
                // 头像位一开始就占好：照片地址要等后台刷新用户信息才到（慢时十几秒），以前到了才插进来，名字被挤得跳一下。
                // 先放占位图标，照片加载好再淡入盖上；没有照片或加载失败就留着占位（头像只是装饰）。
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: ClipOval(
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          const Center(child: CampusIcon(CampusIcons.account)),
                          if (controller.currentPhoto.isNotEmpty)
                            // 经请求内核取、按 44dp 解码（见 toolbox_image.dart）。
                            Image(
                              image: ToolboxRemoteImage(controller.currentPhoto, module: 'chaoxing_image', side: (44 * MediaQuery.devicePixelRatioOf(context)).ceil()),
                              fit: BoxFit.cover,
                              frameBuilder: (_, child, frame, synchronous) => synchronous
                                  ? child
                                  : AnimatedOpacity(
                                      opacity: frame == null ? 0 : 1,
                                      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200),
                                      child: child,
                                    ),
                              errorBuilder: (_, _, _) => const SizedBox.shrink(),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        controller.current?.displayName ?? '学习通账号',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: palette.onSurface),
                      ),
                      const SizedBox(height: 4),
                      DotSeparatedText(
                        [
                          if ((controller.current?.schoolName ?? '').isNotEmpty) controller.current!.schoolName,
                          chaoxingMaskedPhone(controller.current?.phoneNumber ?? ''),
                        ].join(' · '),
                        style: TextStyle(fontSize: 14, color: palette.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                // 菜单按 anchor 控件的矩形定位，必须把按钮自己的 context 传进去；
                // 传整页的 context 会让菜单算成「从整页弹出」，落到屏幕左下角。
                Builder(
                  builder: (menuAnchor) => IconButton(
                    tooltip: '账号操作',
                    onPressed: () => _accountMenu(menuAnchor),
                    icon: const CampusIcon(CampusIcons.manage),
                  ),
                ),
              ],
            ),
          ),
          if (controller.error != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: Text(controller.error!, style: TextStyle(fontSize: 14, color: palette.danger))),
                OutlinedButton.icon(
                  onPressed: controller.busy
                      ? null
                      : () => controller.refresh().catchError((Object error, StackTrace stack) {
                        campusLog('[Chaoxing] action=retry errorType=${error.runtimeType}\n$stack');
                      }),
                  icon: const CampusIcon(CampusIcons.sync),
                  label: const Text('重试'),
                ),
              ],
            ),
          ],
          if (controller.lessonActivities.isNotEmpty) ...[
            ChaoxingSectionTitle('可能正在签到（按${controller.lessonPlan?.used?.label ?? '课表'}）'),
            for (final activity in controller.lessonActivities)
              ChaoxingActivityCard(
                key: ValueKey('lesson-${activity.activeId}'),
                activity: activity,
                onSign: () => launcher.open(context, activity),
              ),
          ],
          // [人工决策-2026-10-17 16:16:34] 刷新只留下拉一个入口，同一时刻只转一个加载动画（用户反馈下拉时三个动画同时转、标题右边的刷新按钮与下拉重复）：
          // 下拉时只有顶部指示，已有的列表与「没有活动」照常显示；列表还没读到过（刚打开、切了账号、改了单位或客户端、上次没读成）
          // 且不是下拉时，才在这里显示加载；读取失败时上面有原因与「重试」，这里不写「没有活动」。签完后的刷新静默进行。
          const ChaoxingSectionTitle('进行中的签到'),
          // 课表推断里已经列出的不在这里重复；本账号在本应用里签过的标「已签到」，照样能点进去给别的账号签。
          if (ongoing.isNotEmpty)
            for (final activity in ongoing)
              ChaoxingActivityCard(
                key: ValueKey(activity.activeId),
                activity: activity,
                signed: controller.signedHere(activity),
                onSign: () => launcher.open(context, activity),
              )
          else if (controller.activitiesLoaded)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                controller.lessonActivities.isEmpty ? '现在没有可签到的活动' : '其余课程现在没有可签到的活动',
                style: TextStyle(fontSize: 14, color: palette.onSurfaceVariant),
              ),
            )
          else if (controller.loadingActivities && !_pulling)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: CampusLoading(label: '正在读取签到活动…', inline: true),
            ),
          const SizedBox(height: 4),
          // 找不到要签的那场时的三个去处：已结束的、群聊里发的、按课程翻。
          // [人工决策-2026-10-14 14:46:17] 原来「往期、按课程、群聊」一行放不下前两个，第一行右侧空着、群聊落到第二行右边；
          // 用户选群聊排第二，与往期同一行左起并排，按课程在下一行左边；按钮叫「群聊签到」（同「往期签到」；默认字体下屏宽约 361dp 起
          // 与「往期签到（三位数）」并排，原文字要约 399dp；群聊页标题仍是「群聊里的签到」）；放不下两个时照常一行一个。
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => showChaoxingHistoryPage(context, launcher: launcher),
                icon: const CampusIcon(CampusIcons.history),
                label: Text('往期签到（${controller.pastActivities.length}）'),
              ),
              OutlinedButton.icon(
                onPressed: controller.busy ? null : () => showChaoxingGroupPage(context, launcher: launcher),
                icon: const CampusIcon(CampusIcons.messages),
                label: const Text('群聊签到'),
              ),
              OutlinedButton.icon(
                onPressed: () => showChaoxingCoursePage(context, launcher: launcher),
                icon: const CampusIcon(CampusIcons.course),
                label: Text('按课程查看（${controller.courseGroups().length}）'),
              ),
            ],
          ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

// 登录表单：整页登录与「登录其他账号」弹层共用（compact 是弹层里的排版）。onSubmit 返回失败原因，表单原地显示；
// 登录进行中按钮原地显示「登录中」。
class ChaoxingLoginForm extends StatefulWidget {
  const ChaoxingLoginForm({super.key, required this.onSubmit, this.compact = false});
  final Future<String?> Function(String phoneNumber, String password) onSubmit;
  final bool compact;
  @override
  State<ChaoxingLoginForm> createState() => _ChaoxingLoginFormState();
}

class _ChaoxingLoginFormState extends State<ChaoxingLoginForm> {
  final _phone = TextEditingController();
  final _password = TextEditingController();
  bool _obscure = true;
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _phone.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final phoneNumber = _phone.text.trim();
    final password = _password.text;
    if (phoneNumber.isEmpty || password.isEmpty) {
      setState(() => _error = '请填写手机号与密码');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    String? message;
    try {
      message = await widget.onSubmit(phoneNumber, password);
    } catch (error, stack) {
      campusLog('[Chaoxing] action=sign_in errorType=${error.runtimeType}\n$stack');
      message = '登录未完成，请检查网络后重试';
    }
    if (!mounted) return;
    if (message == null) TextInput.finishAutofillContext();
    setState(() {
      _submitting = false;
      _error = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final fields = AutofillGroup(onDisposeAction: AutofillContextAction.cancel, child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 接系统自动填充（密码管理器），键盘「下一项」跳到密码、「完成」直接登录。
        TextField(
          controller: _phone,
          keyboardType: TextInputType.phone,
          autofillHints: const [AutofillHints.telephoneNumber, AutofillHints.username],
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(labelText: '学习通手机号'),
        ),
        SizedBox(height: campusFieldGap(context)),
        TextField(
          controller: _password,
          obscureText: _obscure,
          autofillHints: const [AutofillHints.password],
          textInputAction: TextInputAction.done,
          onSubmitted: (_) {
            if (!_submitting) unawaited(_submit());
          },
          decoration: InputDecoration(
            labelText: '密码',
            helperText: '8-16 位，与学习通登录一致',
            suffixIcon: IconButton(
              tooltip: _obscure ? '显示密码' : '隐藏密码',
              onPressed: () => setState(() => _obscure = !_obscure),
              icon: CampusIcon(_obscure ? CampusIcons.eye : CampusIcons.eyeClosed),
            ),
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: TextStyle(fontSize: 14, color: palette.danger)),
        ],
        const SizedBox(height: 20),
        FilledButton(
          style: campusProminent,
          onPressed: _submitting ? null : () => unawaited(_submit()),
          child: CampusBusyContent(
            busy: _submitting,
            label: '登录',
            busyLabel: '登录中',
            icon: const CampusIcon(CampusIcons.login),
          ),
        ),
      ],
    ));
    if (widget.compact) {
      return CampusSheetPanel(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('登录学习通账号', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 16),
              fields,
            ],
          ),
        ),
      );
    }
    return CampusScrollFade(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 32),
        children: [
          // 只留用户真正关心的一句，360dp 宽也是一行；以前两句在末尾折出孤字「关。」。
          Text(
            '账号只保存在本机，与教务账号无关。',
            style: TextStyle(fontSize: 14, color: palette.onSurfaceVariant),
          ),
          const SizedBox(height: 24),
          fields,
        ],
      ),
    );
  }
}
