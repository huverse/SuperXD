import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:superxd/domain/anime_plugin_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

/// 冷启动地址只能取一次。原通道先分流，漫画继续使用自己的功能开关和密码锁。
final class AnimeLinkInbox implements MangaOAuthCallbackPort {
  AnimeLinkInbox({required this.port, required this.runtime, required this.navigatorContext, required this.canOpen});

  final MangaOAuthCallbackPort port;
  final ToolboxRuntime runtime;
  final BuildContext? Function() navigatorContext;
  final bool Function() canOpen;

  // 设备级授权跨页面生效。只通知已经打开的面板回读本机状态，不传递任何授权信息。
  static final _authRevision = ValueNotifier<int>(0);
  static Listenable get authorizationChanges => _authRevision;

  bool _disposed = false;
  bool get _enabled => runtime.features?.isOn(animeFlag) ?? animeFlag.fallback;
  bool _allowed() => !_disposed && _enabled && canOpen();
  static const _maxPendingPerKind = 8;
  final _pending = <Uri, Timer>{};
  AnimeOAuthAttempt? _attempt;
  final _active = <String, Uri>{};
  CampusPageRoute<void>? _route;
  AnimeService? _service;

  @override
  Stream<Uri> get callbacks => port.callbacks.where(_forward);

  // [人工决策-2026-12-24 17:20:00] 原生交付原文。Base64 是大小写敏感的，
  // 不能用 Uri.parse 把双斜线之后的载荷当成主机名。系统唤起只预填导入卡片。
  static const _rules = MethodChannel('superxd/anime_links');
  static AnimeLinkInbox? _listener;
  static final _payload = RegExp(r'^[a-zA-Z0-9_+/=-]+$');
  Timer? _rulesTimeout;
  Completer<List<Object?>?>? _rulesPending;

  void _receiveRule(Object? value) {
    if (_disposed || value is! String || value.length > 131072 || !value.startsWith('kazumi://')) return;
    try {
      final data = Uri.decodeComponent(value.substring('kazumi://'.length));
      if (!_payload.hasMatch(data)) return;
      _queue(Uri(scheme: 'kazumi', pathSegments: [data]));
    } on ArgumentError {
      // 无效的百分号转义。
      return;
    } on FormatException {
      // 非法系统链接可能包含敏感内容，不记录原文。
      return;
    }
  }

  Future<void> _listenRules() async {
    _listener = this;
    _rules.setMethodCallHandler((call) async {
      if (call.method == 'callback') _receiveRule(call.arguments);
    });
    final done = _rulesPending = Completer<List<Object?>?>();
    _rulesTimeout?.cancel();
    _rulesTimeout = Timer(const Duration(seconds: 3), () {
      if (!done.isCompleted) done.completeError(TimeoutException('takePending', const Duration(seconds: 3)));
    });
    unawaited(_rules.invokeListMethod<Object?>('takePending').then(
      (value) {
        if (!done.isCompleted) done.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (!done.isCompleted) done.completeError(error, stack);
      },
    ));
    try {
      final pending = await done.future;
      if (_listener == this && pending != null) {
        for (final raw in pending.take(4)) {
          _receiveRule(raw);
        }
      }
    } on MissingPluginException {
      // 桌面和旧宿主仍可手动粘贴规则。
    } catch (error, stack) {
      if (!_disposed) {
        campusLog('[AnimeLinks] action=takePending errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (identical(_rulesPending, done)) {
        _rulesTimeout?.cancel();
        _rulesTimeout = null;
        _rulesPending = null;
      }
    }
  }

  @override
  Future<Uri?> takePendingCallback() async {
    if (!_disposed && _listener != this) unawaited(_listenRules());
    final uri = await port.takePendingCallback();
    return uri != null && _forward(uri) ? uri : null;
  }

  bool _forward(Uri uri) {
    if (_disposed) return false;
    final kind = uri.scheme;
    if (kind == 'superxd-manga') return true;
    if (kind == 'superxd-plugins' ? parseAnimeAddRepoLink(uri) == null : parseAnimeBangumiCallback('$uri') == null) {
      return false;
    }
    _queue(uri);
    return false;
  }

  void _queue(Uri uri) {
    final kind = uri.scheme;
    // 同一用途串行交付。重复或迟到的链接既不能替换已排队的回调，也不能延长它的有效期。
    if (_active[_purpose(uri)] == uri || _pending.containsKey(uri) ||
        _pending.keys.where((item) => item.scheme == kind).length >= _maxPendingPerKind) {
      return;
    }
    _pending[uri] = Timer(const Duration(minutes: 10), () => _forget(uri));
    resume();
  }

  void _forget(Uri uri) => _pending.remove(uri)?.cancel();

  void resume() {
    if (_disposed) return;
    if (!_enabled) {
      _attempt?.cancel();
      _dismiss();
      return;
    }
    if (_pending.isEmpty || !canOpen()) return;
    for (final uri in _pending.keys.toList()) {
      // 加仓与规则都占用同一个扩展页面，不能并行压入并覆盖彼此的撤回句柄。
      if (!_active.containsKey(_purpose(uri))) unawaited(_run(uri));
    }
  }

  void _notice(String message) {
    if (!_allowed()) return;
    final context = navigatorContext();
    if (context != null && context.mounted) showCampusToast(context, message);
  }

  String _purpose(Uri uri) => uri.scheme == 'kazumi' ? 'superxd-plugins' : uri.scheme;

  Future<void> _run(Uri uri) async {
    final kind = _purpose(uri);
    _active[kind] = uri;
    AnimeService? service;
    final repo = parseAnimeAddRepoLink(uri);
    final rule = uri.scheme == 'kazumi' ? 'kazumi://${uri.pathSegments.single}' : null;
    final attempt = repo == null && rule == null ? AnimeOAuthAttempt(() => !_disposed && _enabled) : null;
    if (attempt != null) _attempt = attempt;
    try {
      final open = runtime.openAnimeGatewayWorkspace;
      if (open == null) throw StateError('动漫库未配置');
      service = AnimeService(workspace: await open(), bindUi: runtime.bindAnimeUi);
      if (attempt?.active == false) _forget(uri);
      if (!_allowed() || !_pending.containsKey(uri)) return;
      _forget(uri);
      if (repo != null || rule != null) {
        await _openExtensions(service, repo, rule);
      } else {
        final tracker = service.ports.tracking;
        if (tracker == null || runtime.network?.allows(NetworkService.animeTracker) == false) {
          _notice('请检查动漫追踪联网权限');
          return;
        }
        if (!await tracker.completeSystemOAuth(uri, attempt!) || !attempt.active) return;
        _authRevision.value++;
        _notice('动漫 Bangumi 已连接');
      }
    } catch (error, stack) {
      _forget(uri);
      if (attempt?.active == false) return;
      campusLog('[AnimeLinks] action=consume errorType=${error.runtimeType}\n$stack');
      _notice(attempt != null ? 'Bangumi 授权未完成，请重新发起' : '无法打开动漫扩展');
    } finally {
      if (attempt != null) _attempt = null;
      await service?.close();
      _active.remove(kind);
      resume();
    }
  }

  Future<void> _openExtensions(AnimeService service, AnimeAddRepoLink? repo, String? rule) async {
    if (service.ports.extensions == null) throw StateError('缺少扩展管理');
    final context = navigatorContext();
    if (context == null || !context.mounted) return;
    _service = service;
    final route = _route = CampusPageRoute<void>(
      builder: (_) => AnimeExtensionsPage(service: service, initialLink: repo, initialKazumi: rule, canContinue: _allowed),
    );
    final workspace = service.workspace;
    final resets = workspace is AnimeWorkspaceResets ? (workspace as AnimeWorkspaceResets).externalClears.listen((_) {
      _dismiss();
    }) : null;
    try {
      // 账号切换会直接销毁导航器，只有 completed 一定随路由释放而完成。
      unawaited(service.pushPage(context, route));
      await route.completed;
    } finally {
      _route = null;
      _service = null;
      await resets?.cancel();
    }
  }

  void _dismiss() {
    final route = _route;
    if (route == null || !route.isActive) return;
    // 只撤回当前工作区的确认层和页面，其他功能已经推入的页面保留。
    route.navigator?.popUntil((item) => item == route || item.settings is Page || item is CampusPageRoute);
    _service?.dismissPages();
  }

  void dispose() {
    _disposed = true;
    _rulesTimeout?.cancel();
    _rulesTimeout = null;
    if (_rulesPending != null && !_rulesPending!.isCompleted) {
      _rulesPending!.complete(null);
    }
    _rulesPending = null;
    if (_listener == this) {
      _rules.setMethodCallHandler(null);
      _listener = null;
    }
    _attempt?.cancel();
    for (final timer in _pending.values) {
      timer.cancel();
    }
    _pending.clear();
  }
}
