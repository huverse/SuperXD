import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart' show ImageSource;
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/leave/leave_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

enum LeaveSimulationLoginTarget { leave, chaoxing }

/// 一键填充未登录时的共享引导弹窗（模拟页覆盖 WebView 时关闭玻璃层确保正常绘制）。
Future<LeaveSimulationLoginTarget?> showLeaveLoginRequiredDialog(
  BuildContext context, {
  bool overWebView = false,
}) => showCampusDialog<LeaveSimulationLoginTarget>(
  context: context,
  glassPanel: !overWebView,
  builder: (dialogContext) => CampusGlassDialog(
    solid: overWebView,
    title: const Text('此操作需登录'),
    content: const Text('一键填充基础信息需先登录超星学习通账号，请选择登录方式。'),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(dialogContext).pop(),
        child: const Text('取消'),
      ),
      TextButton(
        onPressed: () => Navigator.of(dialogContext).pop(LeaveSimulationLoginTarget.chaoxing),
        child: const Text('学习通签到登录'),
      ),
      FilledButton(
        onPressed: () => Navigator.of(dialogContext).pop(LeaveSimulationLoginTarget.leave),
        child: const Text('前往登录'),
      ),
    ],
  ),
);

/// 静态模拟请假页面（纯本地预览，不调用真实提交接口）。
class LeaveSimulationPage extends StatefulWidget {
  const LeaveSimulationPage({
    super.key,
    required this.runtime,
    required this.loadProfile,
    this.autoFillOnLoad = false,
  });
  final ToolboxRuntime runtime;
  final Future<LeaveAutoFillResult> Function() loadProfile;
  final bool autoFillOnLoad;

  @override
  State<LeaveSimulationPage> createState() => _LeaveSimulationPageState();
}

class _LeaveSimulationPageState extends State<LeaveSimulationPage> {
  static const _assetBase = 'assets/leave_simulation';
  WebViewController? _controller;
  bool _loading = true;
  bool _autoFilling = false;
  bool _didAutoFillOnLoad = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_initWebView());
  }

  Future<void> _initWebView() async {
    try {
      final results = await Future.wait([
        rootBundle.loadString('$_assetBase/index.html'),
        rootBundle.loadString('$_assetBase/simulation.css'),
        rootBundle.loadString('$_assetBase/simulation.js'),
      ]);
      var html = results[0];
      final css = results[1];
      final js = results[2];
      html = html.replaceFirst(
        '<link rel="stylesheet" href="./simulation.css">',
        '<style>\n$css\n</style>',
      );
      html = html.replaceFirst(
        '<script src="./simulation.js"></script>',
        '<script>\n$js\n</script>',
      );

      final controller = WebViewController();
      await controller.setBackgroundColor(Colors.white);
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await controller.addJavaScriptChannel(
        'LeaveAutoFill',
        onMessageReceived: (message) {
          if (message.message == 'fill') {
            unawaited(_handleAutoFill());
          }
        },
      );
      await controller.setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) {
            if (mounted) {
              setState(() => _loading = false);
              unawaited(_onPageReady());
            }
          },
        ),
      );

      final platform = controller.platform;
      if (platform is AndroidWebViewController) {
        await platform.setOnShowFileSelector(_pickFileForWebView);
      }

      if (!mounted) return;
      _controller = controller;
      setState(() => _error = null);
      await controller.loadHtmlString(html, baseUrl: 'https://localhost/leave-simulation/');
    } catch (error, stack) {
      campusLog('[Leave] action=init_simulation errorType=${error.runtimeType}\n$stack');
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '模拟页面加载失败，请重试';
        });
      }
    }
  }

  Future<List<String>> _pickFileForWebView(FileSelectorParams params) async {
    final pickImage = widget.runtime.pickImage;
    if (pickImage == null) return const [];
    try {
      final picked = await pickImage(source: ImageSource.gallery, maxSide: 1280, quality: 88);
      if (picked == null) return const [];
      try {
        return [Uri.file(picked.path).toString()];
      } finally {
        // 留给 WebView 异步读取后清理，不在此处立即删原路径。
      }
    } catch (error, stack) {
      campusLog('[Leave] action=sim_pick_image errorType=${error.runtimeType}\n$stack');
      return const [];
    }
  }

  Future<void> _onPageReady() async {
    final controller = _controller;
    if (controller == null || !mounted) return;
    if (widget.autoFillOnLoad && !_didAutoFillOnLoad) {
      _didAutoFillOnLoad = true;
      await _handleAutoFill();
    }
  }

  Future<void> _handleAutoFill() async {
    final controller = _controller;
    if (_autoFilling || controller == null) return;
    _autoFilling = true;
    try {
      await controller.runJavaScript(
        'if (window.__setLeaveAutoFillBusy) window.__setLeaveAutoFillBusy(true);',
      );
      final result = await widget.loadProfile();
      if (!mounted) return;
      switch (result.status) {
        case LeaveAutoFillStatus.loginRequired:
          await controller.runJavaScript(
            'if (window.__setLeaveAutoFillBusy) window.__setLeaveAutoFillBusy(false);',
          );
          if (!mounted) return;
          final target = await showLeaveLoginRequiredDialog(context, overWebView: true);
          if (target != null && mounted) {
            Navigator.of(context).pop(target);
          }
        case LeaveAutoFillStatus.full || LeaveAutoFillStatus.degraded:
          if (result.profile.hasAnyField) {
            await controller.runJavaScript(
              'if (window.__applyLeaveBasicProfile) window.__applyLeaveBasicProfile(${jsonEncode(result.profile.toJsPayload())}, ${jsonEncode(result.notice ?? '')});',
            );
          } else {
            await controller.runJavaScript(
              'if (window.__onLeaveAutoFillError) window.__onLeaveAutoFillError(${jsonEncode(result.notice ?? 'OA 学籍拉取失败，请重新登录或手动填写')});',
            );
          }
      }
    } on LeaveException catch (e) {
      if (mounted) {
        await controller.runJavaScript(
          'if (window.__onLeaveAutoFillError) window.__onLeaveAutoFillError(${jsonEncode(e.message)});',
        );
      }
    } catch (error, stack) {
      campusLog('[Leave] action=sim_autofill errorType=${error.runtimeType}\n$stack');
      if (mounted) {
        await controller.runJavaScript(
          "if (window.__onLeaveAutoFillError) window.__onLeaveAutoFillError(${jsonEncode('获取账号信息失败，请重试')});",
        );
      }
    } finally {
      _autoFilling = false;
    }
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    await _initWebView();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.white,
    body: AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
        systemNavigationBarColor: Colors.white,
        systemNavigationBarIconBrightness: Brightness.dark,
      ),
      child: SafeArea(
        child: _error != null
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!),
                    const SizedBox(height: CampusGap.medium),
                    FilledButton(onPressed: _reload, child: const Text('重试')),
                  ],
                ),
              )
            : Stack(
                children: [
                  if (_controller case final controller?)
                    WebViewWidget(controller: controller, gestureRecognizers: const {Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new)}),
                  if (_loading)
                    const Positioned.fill(
                      child: IgnorePointer(
                        child: Center(child: CampusLoading(label: '正在加载模拟页面')),
                      ),
                    ),
                ],
              ),
      ),
    ),
  );
}
