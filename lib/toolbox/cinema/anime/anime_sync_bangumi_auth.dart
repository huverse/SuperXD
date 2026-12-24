import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';

/// 令牌和回调地址只在本次输入期间保留，授权事务由动漫工作区管理。
class AnimeBangumiAuth extends StatefulWidget {
  const AnimeBangumiAuth({
    super.key,
    required this.onConnect,
    this.onConnectShared,
    required this.onBegin,
    required this.onComplete,
    required this.onBusy,
    this.enabled = true,
    this.openBrowser,
  });

  final Future<void> Function(String token) onConnect;
  final Future<void> Function(String token, String username)? onConnectShared;
  final Future<Uri> Function(String clientId) onBegin;
  final Future<void> Function(Uri callback) onComplete;
  final ValueChanged<bool> onBusy;
  final bool enabled;
  final Future<bool> Function(Uri uri)? openBrowser;

  @override
  State<AnimeBangumiAuth> createState() => _AnimeBangumiAuthState();
}

enum _Action { connect, begin, complete }

class _AnimeBangumiAuthState extends State<AnimeBangumiAuth> {
  final _token = TextEditingController();
  final _username = TextEditingController();
  final _clientId = TextEditingController();
  final _callback = TextEditingController();
  bool _useToken = false;
  bool _manualCallback = false;
  _Action? _busy;
  bool _started = false;
  bool _linked = false;

  @override
  void dispose() {
    _token.dispose();
    _username.dispose();
    _clientId.dispose();
    _callback.dispose();
    super.dispose();
  }

  void _switch() {
    if (!widget.enabled || _busy != null) return;
    FocusScope.of(context).unfocus();
    _token.clear();
    _username.clear();
    _linked = false;
    _callback.clear();
    setState(() => _useToken = !_useToken);
  }

  Future<void> _submit(_Action action) async {
    if (!widget.enabled || _busy != null) return;
    FocusScope.of(context).unfocus();
    final token = _token.text.trim();
    final username = _username.text.trim();
    final id = _clientId.text.trim();
    final raw = _callback.text.trim();
    final callback = parseAnimeBangumiCallback(raw);
    if (action == _Action.connect && token.isEmpty) {
      showCampusToast(context, '请填写个人访问令牌');
      return;
    }
    if (_linked && !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(username)) {
      showCampusToast(context, '请填写漫画追踪使用的 Bangumi 用户名');
      return;
    }
    if (action == _Action.begin && id.isEmpty) {
      showCampusToast(context, '请填写客户端 ID');
      return;
    }
    // 回调只可兑换一次，明显不完整的粘贴先在输入处提示，避免消耗授权。
    if (action == _Action.complete && callback == null) {
      showCampusToast(context, '请粘贴完整回调地址');
      return;
    }
    setState(() => _busy = action);
    widget.onBusy(true);
    _token.clear();
    _username.clear();
    _callback.clear();
    try {
      switch (action) {
        case _Action.connect:
          if (_linked) {
            await widget.onConnectShared!(token, username);
          } else {
            await widget.onConnect(token);
          }
        case _Action.begin:
          _started = false;
          final uri = await widget.onBegin(id);
          if (!mounted) return;
          if (uri.scheme != 'https' || uri.authority != 'bgm.tv' || uri.path != '/oauth/authorize') {
            throw const FormatException('授权地址无效');
          }
          final opened = await (widget.openBrowser?.call(uri) ?? launchUrl(uri, mode: LaunchMode.externalApplication));
          if (!opened) throw StateError('无法打开浏览器');
          _started = true;
        case _Action.complete:
          _started = false;
          await widget.onComplete(callback!);
      }
    } catch (error, stack) {
      campusLog('[Anime] action=bangumi_${action.name} errorType=${error.runtimeType}\n$stack');
      if (!mounted) return;
      showCampusToast(context, switch (action) {
        _Action.connect => _linked ? '绑定失败，请核对账号、令牌和网络' : '绑定失败，请检查令牌和网络',
        _Action.begin => '请检查客户端 ID、网络和浏览器',
        _Action.complete => '未完成绑定，请重新发起授权',
      });
    } finally {
      if (mounted) {
        setState(() => _busy = null);
        widget.onBusy(false);
      }
    }
  }

  Widget _field(String label, TextEditingController controller, _Action action) => Padding(
    padding: EdgeInsets.only(top: campusFieldGap(context), bottom: CampusGap.medium),
    child: TextField(
      key: ValueKey(controller),
      controller: controller,
      enabled: widget.enabled && _busy == null,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      autocorrect: false,
      obscureText: action != _Action.begin && controller != _username,
      decoration: InputDecoration(labelText: label),
      onSubmitted: (_) => _submit(action),
    ),
  );

  Widget _button(_Action action, IconData icon, String label) {
    final busy = _busy == action;
    return FilledButton.icon(
      style: action == _Action.complete
          ? null
          : campusProminent.copyWith(minimumSize: const WidgetStatePropertyAll(Size(48, 52))),
      onPressed: widget.enabled && _busy == null ? () => _submit(action) : null,
      icon: busy ? CampusProgressRing(size: 22, child: CampusIcon(icon, size: 14)) : CampusIcon(icon),
      label: Text(busy ? (action == _Action.begin ? '正在打开' : '正在验证') : label),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final secondary = text.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant);
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('绑定 Bangumi', style: text.titleMedium),
          const SizedBox(height: CampusGap.small),
          BalancedText('仅向 Bangumi 验证，凭据保存在本机安全存储中。', style: secondary),
          const SizedBox(height: CampusGap.medium),
          if (_useToken) ...[
            if (widget.onConnectShared != null)
              CampusGlassScope(
                mode: CampusGlassMode.off,
                capped: false,
                child: CampusReloadGuard(
                  loading: !widget.enabled || _busy != null,
                  child: CampusSwitchTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const CampusIcon(CampusIcons.sync),
                    title: const BalancedText('与漫画同账号联合追踪'),
                    value: _linked,
                    onChanged: (linked) => setState(() {
                      _username.clear();
                      _linked = linked;
                    }),
                  ),
                ),
              ),
            if (_linked) ...[
              BalancedText('用漫画的 Bangumi 账号单独授权，凭据和同步范围各自独立。', style: secondary),
              _field('Bangumi 用户名', _username, _Action.connect),
            ],
            _field('个人访问令牌', _token, _Action.connect),
            _button(_Action.connect, CampusIcons.key, '验证并绑定'),
          ] else ...[
            Text('应用注册时的回调地址', style: secondary),
            SelectableText(animeBangumiRedirect, style: secondary),
            _field('客户端 ID', _clientId, _Action.begin),
            _button(_Action.begin, CampusIcons.open, _started ? '重新授权' : '用系统浏览器登录'),
            TextButton.icon(
              icon: CampusIcon(_manualCallback ? CampusIcons.collapse : CampusIcons.expand),
              label: const Text('未自动返回'),
              onPressed: !widget.enabled || _busy != null
                  ? null
                  : () => setState(() {
                      _callback.clear();
                      _manualCallback = !_manualCallback;
                    }),
            ),
            if (_manualCallback) ...[
              BalancedText('在 10 分钟内粘贴完整回调地址。', style: secondary),
              _field('回调地址', _callback, _Action.complete),
              _button(_Action.complete, CampusIcons.check, '完成授权'),
            ],
          ],
          const SizedBox(height: CampusGap.small),
          OutlinedButton.icon(
            onPressed: widget.enabled && _busy == null ? _switch : null,
            icon: CampusIcon(_useToken ? CampusIcons.back : CampusIcons.key),
            label: Text(_useToken ? '返回系统登录' : '其他方式'),
          ),
        ],
      ),
    );
  }
}
