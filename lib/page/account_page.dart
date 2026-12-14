import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/app_session.dart';
import 'package:superxd/application/edu_schools.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/page/account_dialogs.dart';
import 'package:superxd/page/edu_plugins_page.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';

// 账号卡副标题：学号与班级（同微信“我”页的微信号），多账号时好区分；姓名未知时标题已是学号，只写班级。
// [人工决策-2026-10-18 15:18:41] 账号卡加学号 · 班级（用户从走查清单选定）。
// [人工决策-2026-10-18 17:35:23] 学号 · 班级只在账号页写，“我的”页头像卡只写姓名、点进来再看（用户截图反馈，改上一条的“我的页也写”）。
String accountDetail(SessionView? account) => account == null ? '' : [if (account.name.isNotEmpty) account.loginId, account.className].where((part) => part.isNotEmpty).join(' · ');

// 账号卡标题：姓名加次要色副标题，“我的”页（只传姓名）与账号页共用。
// [人工决策-2026-12-02 18:29:56] 账号页的账号卡在姓名下多一行学校名（能选学校以后，同一学号可能在两所学校各有一个账号），学号 · 班级在它下面。
class AccountTitle extends StatelessWidget {
  const AccountTitle({super.key, required this.name, this.detail = '', this.school = ''});
  final String name;
  final String detail;
  final String school;

  @override
  Widget build(BuildContext context) {
    final secondary = TextStyle(fontSize: 14, color: CampusPalette.of(context).onSurfaceVariant);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(name.isEmpty ? '我的账号' : name, style: Theme.of(context).textTheme.titleLarge),
      if (school.isNotEmpty) ...[const SizedBox(height: 2), Text(school, style: secondary)],
      if (detail.isNotEmpty) ...[const SizedBox(height: 2), DotSeparatedText(detail, style: secondary)],
    ]);
  }
}

// [人工决策-2026-10-05 01:28:53] 账号操作收进“我的”头像卡进入的账号页（同 iOS Apple ID）：记住账号、切换账号、导入旧版本数据一组，退出登录单独一组、红字放最底。
class AccountPage extends StatefulWidget {
  const AccountPage({super.key, required this.session, required this.name, this.schools});
  final AppSession session;
  final String name;
  // 学校注册表（组合根给）：「适配」一组从它取当前适配、同一来源的别的适配与插件编排；没给时不画那一组。
  final EduSchools? schools;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  bool _busy = false;
  bool? _remembered;
  // [人工决策-2026-10-19 17:55:48] 「导入旧版本数据」只在本机检测到可导入的旧数据时显示（用户选定；位置仍按 10-05 那条，在这一组里）。
  bool _legacy = false;

  @override
  void initState() {
    super.initState();
    _remembered = widget.session.gateway.peekRemembered();
    _load();
  }

  Future<void> _load() async {
    var remembered = false, legacy = false;
    try { remembered = await widget.session.gateway.isRemembered(); }
    catch (error, stack) { campusLog('[RememberAccount] action=read errorType=${error.runtimeType}\n$stack'); }
    try { legacy = (await widget.session.gateway.legacyImportState()).available; }
    catch (error, stack) { campusLog('[LegacyImport] action=state errorType=${error.runtimeType}\n$stack'); }
    if (mounted && (_remembered != remembered || _legacy != legacy)) {
      setState(() { _remembered = remembered; _legacy = legacy; });
    }
  }

  Future<void> _changePassword() async {
    final gateway = widget.session.gateway;
    final generation = gateway.generation;
    final changed = await showCampusDialog<bool>(
      context: context,
      builder: (_) => ChangeEduPasswordDialog(gateway: gateway, generation: generation),
    );
    if (!mounted || generation != gateway.generation || changed != true) return;
    showCampusToast(context, '教务密码已修改');
    if (gateway.takeAccountNotice() case final notice?) {
      await showCampusNotice(context, notice);
      if (mounted) await _load();
    }
  }

  Future<void> _forget() async {
    final confirmed = await showCampusConfirm(context, title: '关闭记住账号？', message: '将删除此账号保存的自动登录凭据。课表和历史数据保持不变。', action: '关闭并清除', destructive: true);
    if (!mounted || !confirmed) return;
    setState(() => _busy = true);
    try { await showCampusWaiting(context, label: '正在清除记住账号凭据', operation: widget.session.gateway.forgetCredential); if (mounted) setState(() => _remembered = false); }
    catch (error, stack) {
      campusLog('[RememberAccount] errorType=${error.runtimeType}\n$stack');
      if (mounted) await showCampusNotice(context, '自动登录凭据未能清除，请重试。');
    } finally { if (mounted) setState(() => _busy = false); }
  }

  // 交互核对（开启记住账号、换一个适配）遇到 ADAPTER_CONSENT_REQUIRED：插件还没同意（P3 升级来的旧插件）或有待同意的新版本，
  // 先弹授权说明；同意后只在页面还在、账号代次没变时让调用方用同一个密码重试一次（同登录页，12-04 审查 R2）。
  // 返回空是这里弹不了（没有插件编排），照常写原因；真是可以重试；假是没同意或账号已变，停下不再提示。
  Future<bool?> _consent(String adapterId, SchoolProfile? school, int generation) async {
    final plugins = widget.schools?.plugins;
    if (plugins == null) return null;
    if (!mounted) return false;
    final agreed = await showEduPluginConsent(context, plugins, adapterId, school: school);
    return agreed && mounted && widget.session.gateway.generation == generation;
  }

  // 关闭后重新开启：输密码，后台登录一次核对（要验证码就弹），通过才保存；只核对不切换，停在本页（人工决策见 AccountGateway.rememberWithPassword）。
  Future<void> _remember() async {
    final password = await askRememberPassword(context);
    if (!mounted || password == null) return;
    final gateway = widget.session.gateway;
    final generation = gateway.generation;
    Future<GatewayResult<LoginView>> check() => showCampusWaiting(context, label: '正在核对密码', operation: () => gateway.rememberWithPassword(password));
    setState(() => _busy = true);
    try {
      var result = await check();
      if (!mounted) return;
      if (result.error?.code == GatewayCode.adapterConsentRequired) {
        final binding = gateway.activeAdapterBinding;
        final retry = binding == null ? null : await _consent(binding.adapterId, gateway.activeSchool, generation);
        if (retry == false || !mounted) return;
        if (retry == true) result = await check();
        if (!mounted) return;
      }
      if (result.needsInput != null) {
        final error = await handleLoginChallenge(context, gateway, result);
        if (!mounted) return;
        if (error != null) return await showCampusNotice(context, error);
      } else if (!result.ok) {
        return await showCampusNotice(context, result.error?.message ?? '记住账号未开启，请重试。');
      }
      // 验证码弹窗取消也是空结果，以安全存储里有没有为准。
      final remembered = await gateway.isRemembered();
      if (!mounted) return;
      setState(() => _remembered = remembered);
      if (remembered) showCampusToast(context, '已开启记住账号');
    } catch (error, stack) {
      campusLog('[RememberAccount] action=enable errorType=${error.runtimeType}\n$stack');
      if (mounted) await showCampusNotice(context, '记住账号未开启，请重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // 换一个适配（规范 14.4）：同一来源地址的另一个学校配置，账号与本机数据不动；换了要用教务密码重新登录一次，
  // 换到没同意过的插件先看授权说明、同意了用同一个密码再试一次（同登录页）；成功后账号代次变了，整个账号应用重建。
  Future<void> _changeAdapter(EduSchools schools, EduAccountAdapterInfo info) async {
    final target = await showCampusSheet<EduSchoolEntry>(context: context, builder: (_) => CampusSheetPanel(child: _AdapterSheet(schools: schools, info: info)));
    if (target == null || !mounted) return;
    final password = await askEduPassword(context, title: '重新登录', message: '换成「${_adapterLabel(schools, target).$1}」要重新登录一次，本机的课表和成绩不动。', action: '登录');
    if (password == null || !mounted) return;
    final gateway = widget.session.gateway;
    final generation = gateway.generation;
    Future<GatewayResult<LoginView>> change() => showCampusWaiting(context, label: '正在登录', operation: () => gateway.changeAdapter(target.profile.id, password, expectedGeneration: generation));
    setState(() => _busy = true);
    try {
      var result = await change();
      if (!mounted) return;
      if (result.error?.code == GatewayCode.adapterConsentRequired) {
        final retry = await _consent(target.profile.adapterId, target.profile, generation);
        if (retry == false || !mounted) return;
        if (retry == true) result = await change();
        if (!mounted) return;
      }
      if (result.needsInput != null) {
        final error = await handleLoginChallenge(context, gateway, result);
        if (mounted && error != null) await showCampusNotice(context, error);
      } else if (!result.ok) {
        await showCampusNotice(context, result.error?.message ?? '没能换成这个适配，请重试');
      }
    } catch (error, stack) {
      campusLog('[AccountPage] action=change_adapter errorType=${error.runtimeType}\n$stack');
      if (mounted) await showCampusNotice(context, '没能换成这个适配，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // [人工决策-2026-12-03 22:47:01] 教务账号页的「适配」一组（P4，用户看过效果图 mock/p4_row3.png 后选推荐）：当前适配一行（插件写教务系统、
  // 版本与审核，点进插件详情；内置写「内置 · 跟着应用更新」、只读），同一来源还有别的适配时「换一个适配」，有上一版时「回滚到 x.y.z」（先确认），
  // 最后是「教务插件」入口（显隐同选择学校页，见 edu_plugins_page.dart 文件头）；没有绑定信息的账号只有入口，什么都没有就不画这一组。
  // [人工决策-2026-12-04 14:28:38] 已装的版本和账号在用的不一样时（新版装好了，账号要等下一轮同步才换，见 lib/gateway/CLAUDE.md 关键规则）
  // 改上一条的写法（用户看过效果图 mock/acct_version_compare.png 后选方案 A）：版本下面一行灰字「下次同步换成 x」（主版本不同再写要重新登录）；
  // 上一版正是账号在用的那版时，「回滚到」写成「继续用 x」，确认框写下次同步不换；上一版更新时写「换成 x」（eduRollbackLabel）。
  List<Widget> _adapterRows(EduSchools schools) {
    final colors = CampusPalette.of(context);
    final secondary = TextStyle(fontSize: CampusFontSize.secondary, color: colors.onSurfaceVariant);
    final gateway = widget.session.gateway;
    final binding = gateway.activeAdapterBinding, school = gateway.activeSchool;
    final info = binding == null || school == null ? null : schools.accountInfo(binding, school);
    final plugins = schools.plugins;
    final plugin = info == null ? null : plugins?.byId(info.binding.adapterId);
    final previous = info != null && info.canRollback ? plugins?.distribution?.previousVersion(info.binding.adapterId) : null;
    final installedVersion = plugin?.package.manifest.version;
    final pending = info != null && installedVersion != null && installedVersion.toString() != info.binding.adapterVersion ? installedVersion : null;
    final keep = pending != null && previous?.toString() == info!.binding.adapterVersion;
    const rowPadding = EdgeInsets.symmetric(horizontal: 20);
    void push(String name, Widget page) => unawaited(Navigator.of(context).push(CampusPageRoute<void>(name: name, builder: (_) => page)));
    return [
      if (info != null) ListTile(
        contentPadding: rowPadding,
        leading: const CampusIcon(CampusIcons.academic),
        title: Text(info.adapterName),
        subtitle: info.review == EduSchoolReview.builtin
          ? DotSeparatedText('内置 · 跟着应用更新', style: secondary)
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              DotSeparatedText([?plugin?.package.manifest.systemName, info.binding.adapterVersion, if (info.review == EduSchoolReview.reviewed) '已审核'].join(' · '), style: secondary),
              if (pending != null) ...[
                const SizedBox(height: CampusGap.hairline),
                Text(info.binding.adapterVersion.split('.').first == '${pending.major}' ? '下次同步换成 $pending' : '下次同步换成 $pending，要重新登录', style: secondary),
              ],
              if (info.review == EduSchoolReview.unreviewed) ...[const SizedBox(height: CampusGap.hairline), const EduAttention('本机安装，未审核')],
              if (plugin == null) ...[const SizedBox(height: CampusGap.hairline), const EduAttention('不可用')]
              else if (eduUnavailableReason(plugins!, plugin) case final reason?) ...[const SizedBox(height: CampusGap.hairline), EduAttention(reason)],
            ]),
        trailing: plugin == null ? null : const CampusIcon(CampusIcons.next),
        enabled: !_busy,
        onTap: plugin == null ? null : () => push('EduPluginDetailPage', EduPluginDetailPage(plugins: plugins!, id: plugin.package.manifest.id)),
      ),
      if (info != null && info.alternatives.isNotEmpty)
        ListTile(contentPadding: rowPadding, leading: const CampusIcon(CampusIcons.swapDevice), trailing: const CampusIcon(CampusIcons.next), title: const Text('换一个适配'), enabled: !_busy, onTap: () => unawaited(_changeAdapter(schools, info))),
      if (info != null && previous != null)
        ListTile(contentPadding: rowPadding, leading: const CampusIcon(CampusIcons.restore), title: Text(keep ? '继续用 $previous' : eduRollbackLabel(previous, installedVersion!)), enabled: !_busy, onTap: () => unawaited(rollbackEduPlugin(context, plugins!, info.binding.adapterId, keep: keep))),
      if (eduPluginsVisible(plugins))
        ListTile(contentPadding: rowPadding, leading: const CampusIcon(CampusIcons.puzzle), trailing: const CampusIcon(CampusIcons.next), title: const Text('教务插件'), enabled: !_busy, onTap: () => push('EduPluginsPage', EduPluginsPage(plugins: plugins!))),
    ];
  }

  Future<void> _logout() async {
    final confirmed = await showCampusConfirm(context, title: '退出登录？', message: '清除本机登录态和此账号保存的自动登录凭据，当前课表和自定义修改保留。', action: '退出', destructive: true);
    if (!mounted || !confirmed) return;
    setState(() => _busy = true);
    try {
      await showCampusWaiting(context, label: '正在退出账号', operation: widget.session.gateway.logout);
    } catch (error, stack) {
      campusLog('[AccountPage] action=logout errorType=${error.runtimeType}\n$stack');
      if (mounted) await showCampusNotice(context, '退出未完成，请重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final remembered = _remembered;
    const rowPadding = EdgeInsets.symmetric(horizontal: 20);
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)),
        // 标题写「教务账号」（11-17 设计审查：有了应用账号后只写「账号」分不清是哪个）。
        title: const Text('教务账号'),
      ),
      body: CampusScrollFade(child: SafeArea(bottom: false, child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: ListView(
        padding: campusScrollPadding(context, const EdgeInsets.all(16)),
        children: [
          CampusSurface(padding: const EdgeInsets.all(20), child: Row(children: [
            CircleAvatar(radius: 28, backgroundColor: colors.surfaceSelected, child: CampusIcon(CampusIcons.account, color: colors.primary, size: 28)),
            const SizedBox(width: 16),
            Expanded(child: AccountTitle(name: widget.name, detail: accountDetail(widget.session.gateway.activeSession), school: widget.session.gateway.activeSchool?.name ?? '')),
          ])),
          const SizedBox(height: 16),
          // 多行卡片去掉横向内边距，行自带 20 边距：按下变暗时整行铺满卡片宽度，同 iOS 分组列表。
          CampusSurface(padding: const EdgeInsets.symmetric(vertical: 8), child: Column(children: [
            // 记住账号：开着时点按关闭（删凭据）；关着时点按输密码核对后开启。
            ListTile(
              contentPadding: rowPadding, leading: const CampusIcon(CampusIcons.lock), title: const BalancedText('记住账号'),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(switch (remembered) { null => '', true => '已开启', false => '未开启' }, style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant)),
                if (remembered != null) ...[const SizedBox(width: 4), const CampusIcon(CampusIcons.next)],
              ]),
              enabled: !_busy, onTap: switch (remembered) { null => null, true => _forget, false => _remember },
            ),
            if (widget.session.gateway.canChangePassword)
              ListTile(
                contentPadding: rowPadding, leading: const CampusIcon(CampusIcons.lock),
                trailing: const CampusIcon(CampusIcons.next), title: const Text('修改教务密码'),
                enabled: !_busy, onTap: _changePassword,
              ),
            ListTile(contentPadding: rowPadding, leading: const CampusIcon(CampusIcons.switchAccount), trailing: const CampusIcon(CampusIcons.next), title: const Text('切换账号'), enabled: !_busy, onTap: () => context.push('/switch-account')),
            // 读到有旧数据才展开这一行，导入后收起（不在到达时突然把下面的内容顶下去）。
            AnimatedSize(
              duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              child: !_legacy ? const SizedBox(width: double.infinity) : ListTile(contentPadding: rowPadding, leading: const CampusIcon(CampusIcons.download), trailing: const CampusIcon(CampusIcons.next), title: const Text('导入旧版本数据'), enabled: !_busy, onTap: () async {
                await showLegacyImport(context, widget.session);
                if (mounted) await _load();
              }),
            ),
          ])),
          if (widget.schools case final schools?) ListenableBuilder(listenable: schools.changes, builder: (context, _) {
            final rows = _adapterRows(schools);
            if (rows.isEmpty) return const SizedBox.shrink();
            return Padding(padding: const EdgeInsets.only(top: CampusGap.large), child: CampusSurface(padding: const EdgeInsets.symmetric(vertical: 8), child: Column(children: rows)));
          }),
          // 应用账号不在这页（人工决策见「我的」页 MinePage 的 11-19 13:09:34 那条，取代 11-13 23:07:30 这页单独一组应用账号）。
          const SizedBox(height: 16),
          CampusSurface(padding: const EdgeInsets.symmetric(vertical: 8), child: ListTile(
            contentPadding: rowPadding, enabled: !_busy, onTap: _logout,
            title: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              CampusIcon(CampusIcons.logout, color: colors.danger), const SizedBox(width: 8),
              Text('退出登录', style: TextStyle(color: colors.danger)),
            ]),
          )),
        ],
      ))))),
    );
  }
}

// 换适配弹层里的一项：插件写插件名，下面写教务系统、维护者与审核；内置的写教务系统，下面写来源（内置、自己添加、SuperXD 收录）。
(String, String) _adapterLabel(EduSchools schools, EduSchoolEntry entry) {
  final plugin = schools.plugins?.byId(entry.profile.adapterId);
  if (plugin == null) return (entry.system.displayName, entry.isCustom ? '自己添加' : entry.directoryMaintainer ? 'SuperXD 收录' : '内置');
  final manifest = plugin.package.manifest;
  return (manifest.name, plugin.unreviewed ? '${manifest.systemName} · 本机插件，未审核' : '${manifest.systemName} · ${eduMaintainedLine(entry.maintainers)}');
}

// 换一个适配：上面一句写换了要重新登录、本机数据不动；当前这个浅激活色底、点不了，点别的交回那所学校配置（同选择学校页的选中样子，不画对勾）。
class _AdapterSheet extends StatelessWidget {
  const _AdapterSheet({required this.schools, required this.info});
  final EduSchools schools;
  final EduAccountAdapterInfo info;

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final secondary = TextStyle(fontSize: CampusFontSize.secondary, color: colors.onSurfaceVariant);
    final system = schools.plugins?.byId(info.binding.adapterId)?.package.manifest.systemName ?? schools.byId(info.binding.schoolId)?.system.displayName;
    Widget option(String title, String detail, EduSchoolEntry? entry) => Material(type: MaterialType.transparency, child: ListTile(
      selected: entry == null,
      tileColor: entry == null ? colors.selectedFill : null,
      selectedTileColor: colors.selectedFill,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      title: Text(title, style: TextStyle(color: entry == null ? colors.primary : colors.onSurface, fontWeight: entry == null ? FontWeight.w600 : null)),
      subtitle: DotSeparatedText(detail, style: secondary),
      onTap: entry == null ? null : () => Navigator.pop(context, entry),
    ));
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 12, 12, 20),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Semantics(header: true, child: Text('换一个适配', style: Theme.of(context).textTheme.titleLarge))),
          IconButton(tooltip: '关闭', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.close)),
        ]),
        Padding(padding: const EdgeInsets.only(right: 12, bottom: 8), child: BalancedText('换了要重新登录，本机的课表和成绩不动。', style: secondary)),
        Flexible(child: SingleChildScrollView(padding: const EdgeInsets.only(right: 12), child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          option(info.adapterName, [?system, '正在用'].join(' · '), null),
          for (final entry in info.alternatives)
            () {
              final (title, detail) = _adapterLabel(schools, entry);
              return option(title, detail, entry);
            }(),
        ]))),
      ]),
    );
  }
}
