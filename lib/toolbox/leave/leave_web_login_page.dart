import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/leave/leave_client.dart';

/// 内嵌超星 OA 网页登录：登录完成后点击右上角读取当前 Cookie。
/// 若部分 HttpOnly Cookie（如 vc3/_d）未暴露给 JS，可改用账号密码登录或手动粘贴。
class LeaveWebLoginPage extends StatefulWidget {
  const LeaveWebLoginPage({super.key});

  @override
  State<LeaveWebLoginPage> createState() => _LeaveWebLoginPageState();
}

class _LeaveWebLoginPageState extends State<LeaveWebLoginPage> {
  static final _entryUri = Uri.parse('https://office.chaoxing.com/');
  late final WebViewController _controller;
  bool _loading = true;
  bool _reading = false;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) setState(() => _loading = true);
          },
          onPageFinished: (_) {
            if (mounted) setState(() => _loading = false);
          },
        ),
      );
    unawaited(_controller.loadRequest(_entryUri));
  }

  Future<void> _captureCookie() async {
    if (_reading) return;
    setState(() => _reading = true);
    try {
      final raw = await _controller.runJavaScriptReturningResult('document.cookie');
      var text = raw.toString();
      if (text.startsWith('"') && text.endsWith('"')) {
        try {
          text = jsonDecode(text).toString();
        } catch (_) {
          text = text.substring(1, text.length - 1);
        }
      }
      final cleaned = leaveNormalizeCookieInput(text);
      if (!mounted) return;
      if (cleaned.isEmpty) {
        showCampusToast(context, '未读取到 Cookie，请确认已完成登录');
        return;
      }
      Navigator.of(context).pop(cleaned);
    } catch (_) {
      if (mounted) showCampusToast(context, '读取 Cookie 失败，请改用粘贴或密码登录');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        tooltip: '返回',
        icon: const CampusIcon(CampusIcons.back),
        onPressed: () => Navigator.of(context).pop(),
      ),
      title: const Text('网页登录超星 OA'),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: CampusGlassCircleButton(
            size: 44,
            label: '获取 Cookie',
            busy: _reading,
            icon: const CampusIcon(CampusIcons.check),
            onPressed: _reading ? null : _captureCookie,
          ),
        ),
      ],
    ),
    body: Stack(
      children: [
        WebViewWidget(controller: _controller, gestureRecognizers: const {Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new)}),
        if (_loading)
          const Positioned.fill(
            child: IgnorePointer(
              child: Center(child: CampusLoading(label: '正在加载超星 OA')),
            ),
          ),
      ],
    ),
  );
}
