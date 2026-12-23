import 'dart:async';

import 'package:flutter/widgets.dart';

import 'package:superxd/domain/anime_plugin_models.dart';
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
  final _pending = <String, Uri>{};
  final _timers = <String, Timer>{};
  final _active = <String, Uri>{};
  CampusPageRoute<void>? _route;
  AnimeService? _service;

  @override
  Stream<Uri> get callbacks => port.callbacks.where(_forward);

  @override
  Future<Uri?> takePendingCallback() async {
    final uri = await port.takePendingCallback();
    return uri != null && _forward(uri, cold: true) ? uri : null;
  }

  bool _forward(Uri uri, {bool cold = false}) {
    if (_disposed) return false;
    final kind = uri.scheme;
    if (kind == 'superxd-manga') return true;
    if (kind == 'superxd-plugins' ? parseAnimeAddRepoLink(uri) == null : parseAnimeBangumiCallback('$uri') == null) {
      return false;
    }
    // 每类只留最新一份。后到的冷启动副本不能挤掉热启动授权。
    if (cold && (_active.containsKey(kind) || _pending.containsKey(kind)) ||
        _active[kind] == uri || _pending[kind] == uri) {
      return false;
    }
    _pending[kind] = uri;
    _timers.remove(kind)?.cancel();
    _timers[kind] = Timer(const Duration(minutes: 10), () => _forget(kind));
    resume();
    return false;
  }

  void _forget(String kind) {
    _pending.remove(kind);
    _timers.remove(kind)?.cancel();
  }

  void resume() {
    if (_disposed) return;
    if (!_enabled) {
      _dismiss();
      return;
    }
    if (_pending.isEmpty || !canOpen()) return;
    for (final kind in _pending.keys.toList()) {
      if (!_active.containsKey(kind)) unawaited(_run(kind, _pending[kind]!));
    }
  }

  void _notice(String message) {
    if (!_allowed()) return;
    final context = navigatorContext();
    if (context != null && context.mounted) showCampusToast(context, message);
  }

  Future<void> _run(String kind, Uri uri) async {
    _active[kind] = uri;
    AnimeService? service;
    final repo = parseAnimeAddRepoLink(uri);
    try {
      final open = runtime.openAnimeGatewayWorkspace;
      if (open == null) throw StateError('动漫库未配置');
      service = AnimeService(workspace: await open(), bindUi: runtime.bindAnimeUi);
      if (!_allowed() || _pending[kind] != uri) return;
      _forget(kind);
      if (repo != null) {
        await _openRepo(service, repo);
      } else {
        final tracker = service.ports.tracking;
        if (tracker == null || runtime.network?.allows(NetworkService.animeTracker) == false) {
          _notice('请检查动漫追踪联网权限');
          return;
        }
        await tracker.completeOAuth(uri);
        _authRevision.value++;
        _notice('动漫 Bangumi 已连接');
      }
    } catch (error, stack) {
      if (_pending[kind] == uri) _forget(kind);
      campusLog('[AnimeLinks] action=consume errorType=${error.runtimeType}\n$stack');
      _notice(repo == null ? 'Bangumi 授权未完成，请重新发起' : '无法打开动漫扩展仓库');
    } finally {
      await service?.close();
      _active.remove(kind);
      resume();
    }
  }

  Future<void> _openRepo(AnimeService service, AnimeAddRepoLink repo) async {
    if (service.ports.extensions == null) throw StateError('缺少扩展管理');
    final context = navigatorContext();
    if (context == null || !context.mounted) return;
    _service = service;
    final route = _route = CampusPageRoute<void>(
      builder: (_) => AnimeExtensionsPage(service: service, initialLink: repo, canContinue: _allowed),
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
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _pending.clear();
  }
}
