import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/application/app_health.dart';
import 'package:superxd/application/edu_schools.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/page/edu_plugins_page.dart';
import 'package:superxd/page/school_pages.dart';
import 'package:superxd/application/app_updates.dart';
import 'package:superxd/domain/painting.dart';
import 'package:superxd/gateway/account_access.dart';
import 'package:superxd/local/developer_settings.dart';
import 'package:superxd/local/diagnostic_log.dart';
import 'package:superxd/page/about_page.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/page/account_dialogs.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, required this.gateway, required this.session, this.switching = false, this.schools, this.updates, this.health, this.developer, this.logs, this.paintings});
  final AccountAccess gateway;
  final AppSession session;
  final bool switching;
  // 学校注册表（设备级）；为空时（测试没给）不画「学校」字段，登录用内置学校。
  final EduSchools? schools;
  // 关于页要的应用更新、开发者模式与本机日志（设备级），没登录也能检查更新、开开发者模式。
  final AppUpdates? updates;
  final AppHealth? health;
  final DeveloperSettings? developer;
  final DiagnosticLog? logs;
  final PaintingGallery? paintings;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _account = TextEditingController();
  final _password = TextEditingController();
  late final int _generation;
  bool _remember = false;
  bool _obscure = true;
  String? _accountError;
  String? _passwordError;

  // [人工决策-2026-12-24 17:20:00] 记住账号默认关闭，点一下切换；仍由网关在认证成功后保存。
  void _chooseRemember(bool value) => setState(() => _remember = value);

  // 所选学校：默认上次选的（没选过是内置学校）；学校列表变了（删掉了所选的）回到默认。
  EduSchoolEntry? _school;

  // [人工决策-2026-12-02 21:49:40] 换成另一所学校时清空密码、取消「记住账号」，保留学号。
  // [人工决策-2026-12-24 17:20:00] 改址也要重新输入密码。插件更新后学校 ID 可能不变，也核对去向。
  bool _matchesSchool(EduSchoolEntry school) => _school?.profile.id == school.profile.id &&
      _school?.profile.origin == school.profile.origin && _school?.profile.adapterId == school.profile.adapterId;

  void _setSchool(EduSchoolEntry? next) {
    final changed = _school != null && (next == null || !_matchesSchool(next));
    _school = next;
    if (!changed) return;
    _password.clear();
    _remember = false;
  }

  void _schoolsChanged() {
    final schools = widget.schools;
    if (schools == null || !mounted) return;
    setState(() => _setSchool(schools.byId(_school?.profile.id) ?? schools.loginSchool));
  }

  Future<void> _pickSchool() async {
    final schools = widget.schools;
    if (schools == null || _busy) return;
    final picked = await pickSchool(context, schools, selected: _school?.profile.id);
    if (picked == null || !mounted) return;
    setState(() => _setSchool(picked));
    final error = await schools.rememberLoginSchool(picked.profile.id);
    if (error != null && mounted) showCampusToast(context, error);
  }

  Future<void> _editAddress(EduSchoolEntry school) async {
    final schools = widget.schools;
    if (schools == null || _busy) return;
    final saved = await showCampusDialog<EduSchoolEntry>(
      context: context,
      builder: (_) => _SchoolAddressDialog(schools: schools, school: school.profile),
    );
    if (!mounted || saved == null || saved.profile.id == school.profile.id) return;
    setState(() => _setSchool(saved));
    showCampusToast(context, '教务地址已更新，请重新登录');
  }

  bool _busy = false;
  bool _attemptStarted = false;

  @override
  void initState() {
    super.initState();
    _generation = widget.gateway.generation;
    final schools = widget.schools;
    if (schools != null) {
      _school = schools.loaded ? schools.loginSchool : null;
      schools.changes.addListener(_schoolsChanged);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || widget.switching) return;
      final message = widget.session.takeNotice();
      if (message != null) await _notice(message);
    });
  }

  @override
  void dispose() {
    widget.schools?.changes.removeListener(_schoolsChanged);
    _account.dispose();
    _password.dispose();
    if (_attemptStarted && _generation == widget.gateway.generation) {
      widget.gateway.cancelLogin().catchError((Object error, StackTrace stack) {
        campusLog('[LoginPage] action=cancel errorType=${error.runtimeType}\n$stack');
      });
    }
    super.dispose();
  }

  bool get _canLogin => _account.text.trim().isNotEmpty && _password.text.isNotEmpty && !_busy;

  // [人工决策-2026-10-19 17:55:48] 登录按钮常亮（用户选定，同淘宝、支付宝）：没填的项在输入框下原地写明，
  // 不再用置灰的按钮让人猜为什么点不了；学号、密码用浮动标签，接系统自动填充，键盘「下一项」「完成」直接登录。
  void _attempt() {
    if (_busy) return;
    final account = _account.text.trim().isEmpty, password = _password.text.isEmpty;
    if (account || password) {
      setState(() {
        _accountError = account ? '请输入学号' : null;
        _passwordError = password ? '请输入密码' : null;
      });
      return;
    }
    unawaited(_login());
  }

  Future<void> _notice(String message) async {
    if (mounted) await showCampusNotice(context, message);
  }

  // [人工决策-2026-12-24 17:20:00] 采用已核对的插件版本后，只对同一账号代次、同一所学校与地址重试一次。
  bool _canRetry(EduSchoolEntry school) {
    if (!mounted || _generation != widget.gateway.generation) return false;
    if (_matchesSchool(school) && _password.text.isNotEmpty) return true;
    showCampusToast(context, '学校信息已更改，请重新登录');
    return false;
  }

  Future<void> _login() async {
    if (!_canLogin) return;
    setState(() => _busy = true);
    _attemptStarted = true;
    final account = _account.text.trim(), password = _password.text, school = _school;
    try {
      var result = await widget.gateway.loginRemembered(account, password, remember: _remember, schoolId: school?.profile.id);
      if (!mounted) return;
      final plugins = widget.schools?.plugins;
      if (result.error?.code == GatewayCode.adapterConsentRequired && school != null && plugins != null) {
        if (!_canRetry(school)) return;
        final prepared = await showEduPluginConsent(context, plugins, school.profile.adapterId, school: school.profile);
        if (!mounted) return;
        if (!prepared || !_canRetry(school)) {
          _password.clear();
          return;
        }
        result = await widget.gateway.loginRemembered(account, password, remember: _remember, schoolId: school.profile.id);
      }
      if (!mounted) return;
      // 登录成功时让系统的自动填充（密码管理器）有机会记下这对账号密码；其余情况不保存。
      if (result.ok && result.needsInput == null) TextInput.finishAutofillContext();
      _password.clear();
      setState(() => _busy = false);
      if (result.needsInput != null) {
        final error = await handleLoginChallenge(context, widget.gateway, result);
        if (!mounted) return;
        if (error != null) await _notice(error);
      } else if (!result.ok) {
        await _notice(result.error?.message ?? '登录未完成');
      }
      // 成功仅由账号协调器发布新的generation，不由页面自行翻loggedIn。
    } catch (error, stack) {
      campusLog('[LoginPage] action=login errorType=${error.runtimeType}\n$stack');
      if (mounted) {
        _password.clear();
        await _notice('登录未完成，请重试；原账号数据未删除。');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CampusBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: widget.switching ? AppBar(leading: IconButton(tooltip: '返回', onPressed: () => context.pop(), icon: const CampusIcon(CampusIcons.back)), title: const Text('切换账号'), backgroundColor: Colors.transparent) : null,
        body: CampusScrollFade(child: SafeArea(
          bottom: false,
          child: LayoutBuilder(builder: (context, constraints) => SingleChildScrollView(
            padding: campusScrollPadding(context, const EdgeInsets.all(16)),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: (constraints.maxHeight - 32).clamp(0, double.infinity)),
              child: Column(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                const SizedBox(height: 32),
                CampusSurface(padding: const EdgeInsets.all(20), child: Column(children: [
                  Text('SuperXD', style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 32),
                  // [人工决策-2026-12-02 18:29:56] 卡片最上面是「学校」（用户看过效果图后选定）：样子同下拉字段、行尾「›」，点了推入选择学校页
                  // （page/school_pages.dart）；切换账号页同样有。学号和密码发到所选学校的教务。
                  if (_school case final school?) ...[
                    Row(children: [
                      Expanded(child: _SchoolField(name: school.profile.name, onTap: _busy ? null : () => unawaited(_pickSchool()))),
                      if (school.isCustom) IconButton(
                        tooltip: '修改教务地址',
                        onPressed: _busy ? null : () => unawaited(_editAddress(school)),
                        icon: const CampusIcon(CampusIcons.edit),
                      ),
                    ]),
                    SizedBox(height: campusFieldGap(context)),
                  ],
                  AutofillGroup(onDisposeAction: AutofillContextAction.cancel, child: Column(children: [
                    TextField(
                      controller: _account, enabled: !_busy, onChanged: (_) => setState(() => _accountError = null),
                      autofillHints: const [AutofillHints.username], textInputAction: TextInputAction.next, autocorrect: false, enableSuggestions: false,
                      style: const TextStyle(fontSize: CampusFontSize.body), decoration: InputDecoration(labelText: '学号', errorText: _accountError),
                    ),
                    SizedBox(height: campusFieldGap(context)),
                    TextField(
                      controller: _password, obscureText: _obscure, enabled: !_busy, onChanged: (_) => setState(() => _passwordError = null),
                      autofillHints: const [AutofillHints.password], textInputAction: TextInputAction.done, onSubmitted: (_) => _attempt(),
                      style: const TextStyle(fontSize: CampusFontSize.body),
                      decoration: InputDecoration(
                        labelText: '密码', errorText: _passwordError,
                        suffixIcon: IconButton(tooltip: _obscure ? '显示密码' : '隐藏密码', onPressed: () => setState(() => _obscure = !_obscure), icon: CampusIcon(_obscure ? CampusIcons.eye : CampusIcons.eyeClosed)),
                      ),
                    ),
                  ])),
                  // 文字也能切换，读屏只读勾选框的名字。
                  Row(children: [
                    SizedBox(width: 48, height: 48, child: Checkbox(key: const ValueKey('remember-account'), semanticLabel: '记住账号', value: _remember, onChanged: _busy ? null : (value) => _chooseRemember(value == true))),
                    ExcludeSemantics(child: GestureDetector(onTap: _busy ? null : () => _chooseRemember(!_remember), child: const Padding(padding: EdgeInsets.symmetric(vertical: 4), child: Text('记住账号', style: TextStyle(fontSize: CampusFontSize.secondary))))),
                  ]),
                  const SizedBox(height: CampusGap.small),
                  SizedBox(width: double.infinity, child: FilledButton(
                    style: campusProminent,
                    onPressed: _busy ? null : _attempt,
                    child: CampusBusyContent(busy: _busy, label: widget.switching ? '登录并切换' : '登录', busyLabel: widget.switching ? '正在登录并切换' : '正在登录', icon: const CampusIcon(CampusIcons.login)),
                  )),
                  // [人工决策-2026-12-24 17:20:00] 首启统一同意协议，登录与切换账号只保留查阅入口。
                  Wrap(alignment: WrapAlignment.center, spacing: CampusGap.small, runSpacing: CampusGap.small, children: [
                    TextButton.icon(style: campusLink, onPressed: _busy ? null : () => context.push('/legal/service'),
                      icon: const CampusIcon(CampusIcons.terms, size: 16), label: const Text('用户协议', style: TextStyle(fontSize: CampusFontSize.secondary))),
                    TextButton.icon(style: campusLink, onPressed: _busy ? null : () => context.push('/legal/privacy'),
                      icon: const CampusIcon(CampusIcons.privacy, size: 16), label: const Text('隐私政策', style: TextStyle(fontSize: CampusFontSize.secondary))),
                  ]),
                ])),
                // [人工决策-2026-10-21 23:48:00] 登录页加「关于」入口（用户要求未登录也能进开发者模式）：进的是同一个关于页，
                // 连点版本号开启、开着时有开发者选项，只有一种开启方式；未登录时也能检查更新、看协议。切换账号页不显示，同百宝箱。
                // [人工决策-2026-11-12 21:00:20] 游乐场自由模式免登录（用户选定），登录页同百宝箱给一个入口。
                // 三颗入口在屏幕最底；切换账号页没有它们，留同样的底边距，卡片仍在中间。
                if (widget.switching) const SizedBox(height: 32) else Padding(padding: const EdgeInsets.only(top: 16), child: Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
                  OutlinedButton.icon(onPressed: _busy ? null : () => context.push('/toolbox'), icon: const CampusIcon(CampusIcons.toolbox), label: const Text('百宝箱')),
                  // 11-16 起游乐场入口一直在（娱乐与积分的开关并进联网偏好，人工决策见 domain/leisure.dart）。
                  OutlinedButton.icon(onPressed: _busy ? null : () => context.push('/playground'), icon: const CampusIcon(CampusIcons.playground), label: const Text('游乐场')),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => Navigator.push(context, CampusPageRoute<void>(builder: (_) => AboutPage(updates: widget.updates, health: widget.health, developer: widget.developer, logs: widget.logs, paintings: widget.paintings))),
                    icon: const CampusIcon(CampusIcons.info),
                    label: const Text('关于'),
                  ),
                ])),
              ]),
            ),
          )),
        )),
      ),
    );
  }
}

// 「学校」字段：外观同带浮动标签的下拉字段（theme 的 CampusMenuField），行尾是「›」，因为点了推入一页而不是弹菜单。
class _SchoolField extends StatelessWidget {
  const _SchoolField({required this.name, required this.onTap});
  final String name;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final themedBorder = theme.inputDecorationTheme.enabledBorder;
    final radius = themedBorder is OutlineInputBorder ? themedBorder.borderRadius : BorderRadius.circular(CampusGap.medium);
    return Semantics(
      button: true,
      // 底色交给 Material，避免输入框盖住按压反馈。浮动标签仍能超出边框。
      child: Material(
        color: theme.inputDecorationTheme.fillColor ?? theme.colorScheme.surface,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: '学校',
              enabled: onTap != null,
              filled: false,
              suffixIcon: const CampusIcon(CampusIcons.next),
            ),
            child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium),
          ),
        ),
      ),
    );
  }
}

class _SchoolAddressDialog extends StatefulWidget {
  const _SchoolAddressDialog({required this.schools, required this.school});
  final EduSchools schools;
  final SchoolProfile school;

  @override
  State<_SchoolAddressDialog> createState() => _SchoolAddressDialogState();
}

class _SchoolAddressDialogState extends State<_SchoolAddressDialog> {
  late final _address = TextEditingController(text: widget.school.origin);
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    final result = await widget.schools.updateCustomAddress(widget.school.id, _address.text);
    if (!mounted) return;
    if (result.entry case final entry?) {
      Navigator.pop(context, entry);
    } else {
      setState(() {
        _saving = false;
        _error = result.error ?? result.errors.values.firstOrNull ?? '教务地址未能保存';
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: CampusGlassDialog(
      title: const Text('修改教务地址'),
      scrollable: true,
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        BalancedText('「${widget.school.name}」更换地址后需要重新登录。'),
        SizedBox(height: campusFieldGap(context)),
        TextField(
          controller: _address, autofocus: true, enabled: !_saving, keyboardType: TextInputType.url,
          autocorrect: false, enableSuggestions: false, textInputAction: TextInputAction.done,
          onSubmitted: (_) => unawaited(_save()),
          onChanged: (_) { if (_error != null) setState(() => _error = null); },
          decoration: InputDecoration(labelText: '教务地址', errorText: _error, errorMaxLines: 4),
        ),
      ]),
      actions: [
        TextButton.icon(onPressed: _saving ? null : () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.close), label: const Text('取消')),
        FilledButton(
          onPressed: _saving ? null : () => unawaited(_save()),
          child: CampusBusyContent(busy: _saving, label: '保存', busyLabel: '保存中', icon: const CampusIcon(CampusIcons.check)),
        ),
      ],
    ),
  );
}
