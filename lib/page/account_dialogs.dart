import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/app_session.dart';
import 'package:superxd/gateway/account_access.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/gateway_code.dart';
import 'package:superxd/theme/campus_tokens.dart';

Future<void> showLegacyImport(BuildContext context, AppSession session, {bool automatic = false}) async {
  final accounts = session.gateway;
  final generation = accounts.generation;
  final identity = accounts.activeIdentity;
  if (identity == null || accounts.activeSession == null) return;
  bool active() => context.mounted && accounts.generation == generation;
  try {
    final state = await accounts.legacyImportState();
    if (!context.mounted || !active() || (automatic && state.deferred)) return;
    if (!state.available) {
      if (!automatic) await showCampusNotice(context, '没有可导入的未归属旧数据。');
      return;
    }
    // [人工决策-2026-09-24 20:40:27] 旧库没有可信账号归属；本人确认后仅导入一次，不导入旧会话，不自动认领。
    final confirmed = await showCampusConfirm(
      context,
      barrierDismissible: false,
      title: state.resumable ? '继续导入旧数据？' : '确认旧数据归属',
      // 长文案：旧数据归属确认。
      message: '当前账号：${identity.loginId}\n\n旧版本未记录每条缓存的账号归属，可能包含以前使用过的其他账号数据。只有确认全部旧数据属于此账号时才导入。\n\n课表、成绩、开学日、作息和历史版本会迁入这个账号，已有当前课表不被覆盖；合并后每学期最多保留100个历史版本，超限旧版本会清理；旧登录态不迁入，原文件保留。\n\n不能确认时请选择「暂不导入」，不影响正常使用。',
      cancel: '暂不导入',
      action: '确认属于我并导入',
    );
    if (!active()) return;
    if (!confirmed) {
      await accounts.deferLegacyImport();
      return;
    }
    // 操作与状态存储在应用层；完成后会话代次变化，原确认页面随路由一起销毁。
    if (!context.mounted) return;
    await showCampusWaiting(context, label: '正在导入已确认归属的数据', operation: session.importLegacy);
  } catch (error, stack) {
    campusLog('[AccountImport] errorType=${error.runtimeType}\n$stack');
    if (context.mounted && active()) await showCampusNotice(context, '旧数据导入未完成，原文件保留，请重试。');
  }
}

class LegacyImportGate extends StatefulWidget {
  const LegacyImportGate({super.key, required this.session, required this.child});
  final AppSession session;
  final Widget child;

  @override
  State<LegacyImportGate> createState() => _LegacyImportGateState();
}

class _LegacyImportGateState extends State<LegacyImportGate> {
  @override
  void initState() {
    super.initState();
    widget.session.addListener(_noticeChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await _showNotice();
      if (mounted) await showLegacyImport(context, widget.session, automatic: true);
    });
  }

  void _noticeChanged() {
    if (widget.session.pendingNotice == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _showNotice(); });
  }

  Future<void> _showNotice() async {
    final message = widget.session.takeNotice();
    if (message != null && mounted) await showCampusNotice(context, message);
  }

  @override
  void dispose() {
    widget.session.removeListener(_noticeChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// 开启记住账号时要密码：学号就是当前账号，只输密码；返回空表示取消。
Future<String?> askRememberPassword(BuildContext context) => askEduPassword(context, title: '开启记住账号', message: '输入当前账号的教务密码，核对通过后保存在本机安全存储，以后自动登录。', action: '开启');

// 当前账号再输一次教务密码（开启记住账号、换一个适配）：学号就是当前账号，只输密码；返回空表示取消。
Future<String?> askEduPassword(BuildContext context, {required String title, required String message, required String action}) =>
    showCampusDialog<String>(context: context, builder: (context) => _PasswordDialog(title: title, message: message, action: action));

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({required this.title, required this.message, required this.action});
  final String title;
  final String message;
  final String action;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _password = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (_password.text.isNotEmpty) Navigator.pop(context, _password.text);
  }

  @override
  Widget build(BuildContext context) => CampusGlassDialog(
    scrollable: true,
    title: Text(widget.title),
    content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(widget.message, style: const TextStyle(fontSize: 14)),
      SizedBox(height: campusFieldGap(context)),
      TextField(
        controller: _password,
        obscureText: true,
        autofocus: true,
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => _submit(),
        decoration: const InputDecoration(labelText: '教务密码'),
      ),
    ]),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
      FilledButton(onPressed: _password.text.isEmpty ? null : _submit, child: Text(widget.action)),
    ],
  );
}

// 教务登录的验证码弹窗：登录页与账号页开启记住账号共用。通过后自己关（返回空）；出错带原因关，取消时撤掉这次登录尝试。
class LoginCaptchaDialog extends StatefulWidget {
  const LoginCaptchaDialog({super.key, required this.gateway, required this.captcha});
  final AccountAccess gateway;
  final CaptchaView captcha;

  @override
  State<LoginCaptchaDialog> createState() => _LoginCaptchaDialogState();
}

class _LoginCaptchaDialogState extends State<LoginCaptchaDialog> {
  late CaptchaView _captcha = widget.captcha;
  late Uint8List _imageBytes = base64Decode(_captcha.imageBase64);
  final _code = TextEditingController();
  bool _busy = false;
  bool _refreshing = false;
  bool _continued = false;

  void _updateCaptcha(CaptchaView next) {
    _captcha = next;
    _imageBytes = base64Decode(next.imageBase64);
    _code.clear();
  }

  @override
  void didUpdateWidget(LoginCaptchaDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.captcha.imageBase64 != widget.captcha.imageBase64 && _captcha == oldWidget.captcha) {
      _captcha = widget.captcha;
      _imageBytes = base64Decode(_captcha.imageBase64);
    }
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() { _busy = true; _refreshing = true; });
    try {
      final result = await widget.gateway.refreshLoginCaptcha();
      if (!mounted) return;
      if (!result.ok || result.data == null) {
        Navigator.pop(context, result.error?.message ?? '验证码刷新失败');
        return;
      }
      setState(() => _updateCaptcha(result.data!));
    } catch (error, stack) {
      campusLog('[CaptchaDialog] action=refresh errorType=${error.runtimeType}\n$stack');
      if (mounted) Navigator.pop(context, '验证码刷新失败，请重新登录');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    if (_busy || _code.text.trim().isEmpty) return;
    setState(() { _busy = true; _refreshing = false; });
    try {
      final result = await widget.gateway.submitLoginCaptcha(_code.text.trim());
      if (!mounted) return;
      if (result.needsInput == 'captcha' && result.data?.captcha != null) {
        setState(() => _updateCaptcha(result.data!.captcha!));
      } else if (result.needsInput == 'passwordChange') {
        _continued = true;
        final error = await handleLoginChallenge(context, widget.gateway, result);
        if (mounted) Navigator.pop(context, error);
      } else {
        // 登录成功时账号代次变化会连弹窗一起换掉；只核对密码（开启记住账号）不换代次，要自己关。
        Navigator.pop(context, result.ok ? null : result.error?.message ?? '登录未完成');
      }
    } catch (error, stack) {
      campusLog('[CaptchaDialog] action=submit errorType=${error.runtimeType}\n$stack');
      if (mounted) Navigator.pop(context, '验证码提交未完成，请重新登录');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<String>(
    onPopInvokedWithResult: (didPop, result) {
      if (didPop && !_continued) {
        widget.gateway.cancelLogin().catchError((Object error, StackTrace stack) {
          campusLog('[CaptchaDialog] action=cancel errorType=${error.runtimeType}\n$stack');
        });
      }
    },
    child: CampusGlassDialog(
      solid: true,
      title: const Text('验证码'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        GestureDetector(onTap: _busy ? null : _refresh, child: Image.memory(_imageBytes, height: 64, cacheHeight: (64 * MediaQuery.devicePixelRatioOf(context)).round(), gaplessPlayback: true)),
        TextButton(onPressed: _busy ? null : _refresh, child: CampusBusyContent(busy: _busy && _refreshing, label: '刷新验证码', busyLabel: '刷新中', icon: const CampusIcon(CampusIcons.sync))),
        const SizedBox(height: 8),
        Text(_captcha.hint, style: const TextStyle(fontSize: 14)),
        const SizedBox(height: 8),
        TextField(controller: _code, enabled: !_busy, onChanged: (_) => setState(() {}), style: const TextStyle(fontSize: 16), decoration: const InputDecoration(hintText: '验证码')),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: _busy || _code.text.trim().isEmpty ? null : _submit, child: CampusBusyContent(busy: _busy && !_refreshing, label: '确定', busyLabel: '验证中')),
      ],
    ),
  );
}

Future<String?> handleLoginChallenge(BuildContext context, AccountAccess gateway, GatewayResult<LoginView> result) async {
  final view = result.data;
  final dialog = switch (result.needsInput) {
    'captcha' when view?.captcha != null => LoginCaptchaDialog(gateway: gateway, captcha: view!.captcha!),
    'passwordChange' when view?.passwordChange != null => ForcePasswordChangeDialog(gateway: gateway, view: view!.passwordChange!),
    _ => null,
  };
  if (dialog == null) {
    await gateway.cancelLogin();
    return '登录未完成，请重新登录';
  }
  return showCampusDialog<String>(context: context, barrierDismissible: false, builder: (_) => dialog);
}

class ForcePasswordChangeDialog extends StatelessWidget {
  const ForcePasswordChangeDialog({super.key, required this.gateway, required this.view});
  final AccountAccess gateway;
  final PasswordChangeView view;

  @override
  Widget build(BuildContext context) => _ChangeForm(gateway: gateway, forced: view, generation: gateway.generation);
}

class ChangeEduPasswordDialog extends StatelessWidget {
  const ChangeEduPasswordDialog({super.key, required this.gateway, required this.generation});
  final AccountAccess gateway;
  final int generation;

  @override
  Widget build(BuildContext context) => _ChangeForm(gateway: gateway, generation: generation);
}

class _ChangeForm extends StatefulWidget {
  const _ChangeForm({required this.gateway, required this.generation, this.forced});
  final AccountAccess gateway;
  final int generation;
  final PasswordChangeView? forced;

  @override
  State<_ChangeForm> createState() => _ChangeFormState();
}

class _ChangeFormState extends State<_ChangeForm> {
  final _old = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _code = TextEditingController();
  final _visible = <TextEditingController>{};
  bool _busy = false, _refreshing = false, _finished = false;
  Uint8List? _image;
  String? _error, _prompt;

  bool get _forced => widget.forced != null;
  PasswordPolicy get _policy => widget.forced?.policy ?? widget.gateway.passwordChangePolicy;
  String? get _validation {
    if (_image != null) return null;
    if (_password.text.isEmpty) return null;
    final reason = _policy.validate(_password.text, oldPassword: _forced ? null : _old.text);
    if (reason != null) return reason;
    if (_confirm.text.isNotEmpty && _confirm.text != _password.text) return '两次输入的新密码不一致';
    return null;
  }

  bool get _valid => _image != null ? _code.text.trim().isNotEmpty :
      (_forced || _old.text.isNotEmpty) && _password.text.isNotEmpty && _confirm.text.isNotEmpty && _validation == null;

  @override
  void dispose() {
    for (final controller in [_old, _password, _confirm, _code]) { controller.dispose(); }
    super.dispose();
  }

  void _updateImage(CaptchaView image) {
    _image = base64Decode(image.imageBase64);
    _code.clear();
  }

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() { _busy = _refreshing = true; });
    try {
      final result = await widget.gateway.refreshPasswordChangeCaptcha();
      if (!mounted || _finished) return;
      setState(() {
        if (result.ok && result.data != null) {
          _updateImage(result.data!);
        } else {
          _image = null;
          _error = result.error?.message ?? '验证码刷新失败，请重试';
        }
      });
    } catch (error, stack) {
      campusLog('[ChangePasswordDialog] action=refresh errorType=${error.runtimeType}\n$stack');
      if (mounted && !_finished) {
        setState(() {
          _image = null;
          _error = '验证码刷新失败，请重试';
        });
      }
    } finally {
      if (mounted) setState(() { _busy = _refreshing = false; });
    }
  }

  Future<void> _submit() async {
    if (!_valid || _busy) return;
    final gateway = widget.gateway;
    setState(() { _busy = true; _error = null; });
    try {
      if (_forced) {
        final result = await gateway.submitLoginPasswordChange(_password.text);
        if (!mounted || _finished) return;
        if (result.error?.code == GatewayCode.passwordPolicyInvalid) {
          setState(() => _error = result.error!.message);
          return;
        }
        if (result.needsInput != null) {
          final error = await handleLoginChallenge(context, gateway, result);
          if (!mounted || _finished) return;
          _finished = true;
          Navigator.pop(context, error);
          return;
        }
        _finished = true;
        Navigator.pop(context, result.ok ? null : result.error?.message ?? '登录未完成');
        return;
      }
      final result = _image == null
          ? await gateway.changeEduPassword(oldPassword: _old.text, newPassword: _password.text, expectedGeneration: widget.generation)
          : await gateway.submitPasswordChangeCaptcha(_code.text.trim());
      if (!mounted || _finished) return;
      if (result.ok && result.needsInput == null) {
        _finished = true;
        Navigator.pop(context, true);
        return;
      }
      setState(() {
        final captcha = result.data?.captcha;
        if (result.needsInput == 'captcha' && captcha != null) {
          _prompt = result.data!.prompt;
          _updateImage(captcha);
        } else {
          _image = null;
          _error = result.error?.message ?? '教务密码修改失败';
        }
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(TextEditingController controller, String label) {
    final visible = _visible.contains(controller);
    return Padding(
      padding: EdgeInsets.only(top: campusFieldGap(context)),
      child: TextField(
        controller: controller, enabled: !_busy, obscureText: !visible,
        autocorrect: false, enableSuggestions: false,
        onChanged: (_) => setState(() => _error = null),
        decoration: InputDecoration(labelText: label, suffixIcon: IconButton(
          tooltip: visible ? '隐藏密码' : '显示密码',
          icon: CampusIcon(visible ? CampusIcons.eyeClosed : CampusIcons.eye),
          onPressed: () => setState(() {
            if (visible) { _visible.remove(controller); } else { _visible.add(controller); }
          }),
        )),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    onPopInvokedWithResult: (didPop, result) {
      if (didPop && !_finished && widget.gateway.generation == widget.generation) {
        _finished = true;
        unawaited(_forced ? widget.gateway.cancelLogin() : widget.gateway.cancelPasswordChange());
      }
    },
    child: CampusGlassDialog(
      solid: true, scrollable: true, title: const Text('修改教务密码'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_image case final bytes?) ...[
          Text(_prompt!),
          GestureDetector(onTap: _busy ? null : _refresh, child: Image.memory(bytes, height: 64, gaplessPlayback: true)),
          TextButton(onPressed: _busy ? null : _refresh, child: CampusBusyContent(
            busy: _refreshing, label: '刷新验证码', busyLabel: '刷新中', icon: const CampusIcon(CampusIcons.sync))),
          SizedBox(height: campusFieldGap(context)),
          TextField(controller: _code, enabled: !_busy, onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: '验证码'), onSubmitted: (_) => _submit()),
        ] else ...[
          if (widget.forced case final view?) Text(view.prompt),
          Text(_policy.summary, style: const TextStyle(fontSize: CampusFontSize.secondary)),
          if (!_forced) _field(_old, '原密码'),
          _field(_password, '新密码'),
          _field(_confirm, '确认新密码'),
        ],
        if ((_error ?? _validation) case final message?) ...[
          const SizedBox(height: CampusGap.small),
          Text(message, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ],
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: _busy || !_valid ? null : _submit, child: CampusBusyContent(
          busy: _busy && !_refreshing, label: _forced ? '确定并登录' : '确认修改', busyLabel: '修改中')),
      ],
    ),
  );
}
