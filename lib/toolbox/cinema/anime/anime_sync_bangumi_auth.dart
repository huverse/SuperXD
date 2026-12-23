import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';

/// 令牌和回调地址只在本次输入期间保留，授权事务由动漫工作区管理。
class AnimeBangumiAuth extends StatefulWidget {
  const AnimeBangumiAuth({
    super.key,
    required this.onConnect,
    required this.onBegin,
    required this.onComplete,
    required this.onBusy,
    this.enabled = true,
    this.openBrowser,
  });

  final Future<void> Function(String token) onConnect;
  final Future<Uri> Function(String clientId) onBegin;
  final Future<void> Function(Uri callback) onComplete;
  final ValueChanged<bool> onBusy;
  final bool enabled;
  final Future<bool> Function(Uri uri)? openBrowser;

  @override
  State<AnimeBangumiAuth> createState() => _AnimeBangumiAuthState();
}

enum _Method { pat, pkce }

enum _Action { connect, begin, complete }

class _AnimeBangumiAuthState extends State<AnimeBangumiAuth> {
  static const _redirect = 'superxd-anime://oauth/bangumi';
  final _token = TextEditingController();
  final _clientId = TextEditingController();
  final _callback = TextEditingController();
  _Method _method = _Method.pat;
  _Action? _busy;
  bool _started = false;

  @override
  void dispose() {
    _token.dispose();
    _clientId.dispose();
    _callback.dispose();
    super.dispose();
  }

  void _switch(_Method next) {
    if (!widget.enabled || _busy != null || next == _method) return;
    FocusScope.of(context).unfocus();
    _token.clear();
    _callback.clear();
    setState(() => _method = next);
  }

  Future<void> _submit(_Action action) async {
    if (!widget.enabled || _busy != null) return;
    FocusScope.of(context).unfocus();
    final token = _token.text.trim();
    final id = _clientId.text.trim();
    final raw = _callback.text.trim();
    final callback = raw.length <= 8192 ? Uri.tryParse(raw) : null;
    if (action == _Action.connect && token.isEmpty) {
      showCampusToast(context, '请填写个人访问令牌');
      return;
    }
    if (action == _Action.begin && id.isEmpty) {
      showCampusToast(context, '请填写客户端 ID');
      return;
    }
    // 回调只可兑换一次，明显不完整的粘贴先在输入处提示，避免消耗授权。
    if (action == _Action.complete &&
        (callback == null || !raw.startsWith('$_redirect?') || callback.hasFragment || callback.query.isEmpty)) {
      showCampusToast(context, '请粘贴完整回调地址');
      return;
    }
    setState(() => _busy = action);
    widget.onBusy(true);
    _token.clear();
    _callback.clear();
    try {
      switch (action) {
        case _Action.connect:
          await widget.onConnect(token);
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
        _Action.connect => '绑定失败，请检查令牌和网络',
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
      key: ValueKey(action),
      controller: controller,
      enabled: widget.enabled && _busy == null,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      autocorrect: false,
      obscureText: action != _Action.begin,
      decoration: InputDecoration(labelText: label),
      onSubmitted: (_) => _submit(action),
    ),
  );

  Widget _button(_Action action, IconData icon, String label) {
    final busy = _busy == action;
    return FilledButton.icon(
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
          Text('仅向 Bangumi 验证，凭据保存在本机安全存储中。', style: secondary),
          const SizedBox(height: CampusGap.medium),
          CampusSegmented<_Method>(
            values: _Method.values,
            label: (method) => method == _Method.pat ? 'PAT' : 'PKCE',
            selected: _method,
            onSelected: widget.enabled && _busy == null ? _switch : null,
          ),
          if (_method == _Method.pat) ...[
            _field('个人访问令牌', _token, _Action.connect),
            _button(_Action.connect, CampusIcons.key, '验证并绑定'),
          ] else ...[
            const SizedBox(height: CampusGap.medium),
            Text('应用注册时的回调地址', style: secondary),
            SelectableText(_redirect, style: secondary),
            _field('客户端 ID', _clientId, _Action.begin),
            _button(_Action.begin, CampusIcons.open, _started ? '重新授权' : '浏览器授权'),
            const SizedBox(height: CampusGap.large),
            Text('授权后请在 10 分钟内粘贴完整回调地址。', style: secondary),
            _field('回调地址', _callback, _Action.complete),
            _button(_Action.complete, CampusIcons.check, '完成授权'),
          ],
        ],
      ),
    );
  }
}
