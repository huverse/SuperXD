import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart' show mangaIconTarget;
import 'package:superxd/toolbox/manga/manga_service.dart';

/// 阅读器切换系统栏时保留下层页面的安全区，窗口变化后重新采样。
class MangaStableInsets extends StatefulWidget {
  const MangaStableInsets({super.key, required this.child});

  final Widget child;

  @override
  State<MangaStableInsets> createState() => _MangaStableInsetsState();
}

class _MangaStableInsetsState extends State<MangaStableInsets> {
  Size? _size;
  double _top = 0;
  double _bottom = 0;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    if (_size != media.size) {
      _size = media.size;
      _top = _bottom = 0;
    }
    _top = math.max(_top, math.max(media.padding.top, media.viewPadding.top));
    var data = media;
    if (media.viewInsets.bottom == 0) {
      _bottom = math.max(_bottom, math.max(media.padding.bottom, media.viewPadding.bottom));
      if (_top != media.padding.top || _bottom != media.padding.bottom) {
        data = media.copyWith(padding: media.padding.copyWith(top: _top, bottom: _bottom));
      }
    }
    // 始终保留同一层 MediaQuery，避免系统栏或键盘切换时重建整个页面状态。
    return MediaQuery(data: data, child: widget.child);
  }
}

String mangaUpdateSummary(MangaLibraryUpdateResult result) =>
    '${result.cancelled ? "已取消，" : ""}更新 ${result.updated} 本，跳过 ${result.skipped} 本，失败 ${result.failed} 本';

String mangaScanSummary(MangaImportResult result) {
  final skipped = result.skipped == 0 ? '' : '，跳过 ${result.skipped} 项';
  return '共 ${result.mangaCount} 本，${result.chapterCount} 章$skipped';
}

void showMangaScanResult(BuildContext context, MangaImportResult result) {
  showCampusToast(context, mangaScanSummary(result));
}

String mangaRemoteError(Object? error, String fallback) {
  if (error is MangaDisableFailure) {
    return error.disabled ? '扩展已停用，验证会话清理失败' : '停用和验证会话清理结果待核对';
  }
  if (error is! MangaRemoteException) return fallback;
  final retryAt = error.retryAt;
  final message = retryAt != null ? mangaRetryMessage(retryAt) : mangaSourceError(error.code, fallback);
  return _withHttpStatus(error, message);
}

// [人工决策-2026-12-24 17:20:00] 展示实际状态码和标准原因。服务端自定义原因和异常原文可能夹带凭据。
String _withHttpStatus(Object error, String message) {
  final status = error is MangaRemoteException ? error.statusCode : null;
  if (status == null || status < 100 || status > 599) return message;
  const reasons = {
    200: 'OK', 206: 'Partial Content',
    301: 'Moved Permanently', 302: 'Found', 303: 'See Other', 304: 'Not Modified',
    307: 'Temporary Redirect', 308: 'Permanent Redirect',
    400: 'Bad Request', 401: 'Unauthorized', 402: 'Payment Required', 403: 'Forbidden', 404: 'Not Found',
    405: 'Method Not Allowed', 406: 'Not Acceptable', 407: 'Proxy Authentication Required', 408: 'Request Timeout',
    409: 'Conflict', 410: 'Gone', 411: 'Length Required', 412: 'Precondition Failed', 413: 'Content Too Large',
    414: 'URI Too Long', 415: 'Unsupported Media Type', 416: 'Range Not Satisfiable', 421: 'Misdirected Request',
    422: 'Unprocessable Content', 423: 'Locked', 429: 'Too Many Requests', 451: 'Unavailable For Legal Reasons',
    500: 'Internal Server Error', 501: 'Not Implemented', 502: 'Bad Gateway', 503: 'Service Unavailable',
    504: 'Gateway Timeout', 505: 'HTTP Version Not Supported', 507: 'Insufficient Storage',
  };
  final reason = reasons[status];
  final suffix = reason == null ? '（HTTP $status）' : '（HTTP $status $reason）';
  return message.endsWith(suffix) ? message : '$message$suffix';
}

// 追踪服务的授权错误需保留当前步骤的提示，不能套用图源配置文案或回显回调地址。
String mangaTrackerError(Object? error, String fallback) {
  if (error is! MangaRemoteException) return fallback;
  if (error.retryAt case final until?) {
    return '追踪服务限流，请在${formatCampusRelative(until.toUtc().toIso8601String())}后重试';
  }
  return switch (error.code) {
    MangaErrorCode.corrupt => '追踪数据异常，请检查账号或记录',
    MangaErrorCode.timeout || MangaErrorCode.cancelled || MangaErrorCode.conflict => mangaSourceError(error.code, fallback),
    MangaErrorCode.writeUnknown => '推送结果待核对，请先拉取',
    _ => fallback,
  };
}

String mangaSourceError(MangaErrorCode code, String fallback) => switch (code) {
  MangaErrorCode.cancelled => '操作已取消',
  MangaErrorCode.hostExited => '扩展运行环境不可用',
  MangaErrorCode.conflict => '数据已变更，请重新核对',
  MangaErrorCode.unauthorized => '认证失败，请检查凭据',
  MangaErrorCode.restricted => '请检查联网设置与图源权限',
  MangaErrorCode.sourceMissing => '请重新配置图源',
  MangaErrorCode.externalStorageUnavailable => '外部存储目录不可用，请检查授权',
  MangaErrorCode.unsupported => '图源不支持此操作',
  MangaErrorCode.timeout => '连接超时，请重试',
  MangaErrorCode.rateLimited => '请求过多，请稍后重试',
  MangaErrorCode.noSpace => '离线配额或设备空间不足',
  MangaErrorCode.budgetExceeded => '已超出大小或数量限制',
  MangaErrorCode.challengeRequired => '图源要求额外验证',
  MangaErrorCode.writeUnknown => '保存结果未知，请先核对图源配置',
  MangaErrorCode.corrupt => '图源内容不完整或格式异常',
  _ => fallback,
};

void showMangaError(
  BuildContext context,
  Object error,
  StackTrace stack, {
  String message = '操作失败，请重试',
}) {
  // 不展示异常原文，避免泄露导入路径、备份数据或凭据。
  campusLog('[Manga] action=operation errorType=${error.runtimeType}\n$stack');
  if (context.mounted) showCampusToast(context, _withHttpStatus(error, message));
}

/// 绑定发起请求时的工作区和图源。只有验证窗口返回后允许在原页面重新解锁一次。
final class MangaInteraction {
  MangaInteraction(this._serviceOf, this.instanceId, {this.matches, this.source, this.newServer = false})
      : service = _serviceOf() {
    _restore = service.restoreRevision;
    _extension = service.extensionRevision;
    _lock = service.lockRevision;
  }

  final MangaService Function() _serviceOf;
  final MangaService service;
  final String instanceId;
  final MangaSourceDescriptor? source;
  final bool newServer;
  final bool Function()? matches;
  late final int _restore;
  late final int _extension;
  late int _lock;

  bool _sameOwner(BuildContext context) => context.mounted && identical(service, _serviceOf()) &&
      service.restoreRevision == _restore && service.extensionRevision == _extension &&
      ModalRoute.isCurrentOf(context) == true && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  bool current(BuildContext context) => _sameOwner(context) && service.lockRevision == _lock &&
      service.mangaUnlocked && !service.applyingPrivacy && (matches?.call() ?? true);

  Future<MangaSourceDescriptor?> _source() async {
    final sources = await service.workspace.allSources();
    return sources.where((s) => s.instanceId == instanceId).firstOrNull;
  }
}

/// 两个入口共用工作区的授权状态。切回前台时即使旧操作已失去界面权限，也要按存储重新展示。
mixin MangaCoverRelayObserver<W extends StatefulWidget> on State<W> {
  MangaService get relayService;
  late final AppLifecycleListener _lifecycle;
  late MangaService _observed;
  int? _extension;

  void beginRelayEligibilityRead() => _extension = relayService.extensionRevision;
  bool get relayEligibilityCurrent => _extension == relayService.extensionRevision;

  @override
  void initState() {
    super.initState();
    _observe();
    _lifecycle = AppLifecycleListener(onResume: _reloadRelay);
  }

  void _observe() {
    _observed = relayService;
    _observed.coverRelay.addListener(_relayChanged);
    _observed.addListener(_invalidateEligibility);
  }

  void _stopObserving() {
    _observed.coverRelay.removeListener(_relayChanged);
    _observed.removeListener(_invalidateEligibility);
    _extension = null;
  }

  void _invalidateEligibility() {
    if (_extension != null && !relayEligibilityCurrent) setState(() => _extension = null);
  }

  void _relayChanged() => setState(() {});

  void _reloadRelay() => unawaited(_observed.reloadCoverRelay());

  @override
  void didUpdateWidget(W oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(_observed, relayService)) return;
    _stopObserving();
    _observe();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _stopObserving();
    super.dispose();
  }

  Widget relaySwitch(ValueChanged<bool> onChanged) {
    final enabled = _observed.coverRelay.value;
    if (enabled == null) return CampusLoadError(message: '无法核对封面中继设置', onRetry: _reloadRelay);
    return CampusSwitchTile(
      title: Text('封面大陆中继', style: Theme.of(context).textTheme.bodyLarge),
      contentPadding: EdgeInsets.zero,
      value: enabled, onChanged: (value) {
        if (!value || relayEligibilityCurrent) onChanged(value);
      },
    );
  }
}

Future<bool> toggleMangaCoverRelay(BuildContext context, MangaService service, bool enabled, {bool prompt = false}) async {
  final lock = service.lockRevision, restore = service.restoreRevision, extension = service.extensionRevision;
  bool current() => context.mounted && service.lockRevision == lock && service.restoreRevision == restore &&
      (!enabled || extension == service.extensionRevision) &&
      !service.applyingPrivacy && (!service.mangaPinEnabled || service.mangaUnlocked) &&
      ModalRoute.isCurrentOf(context) == true && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  try {
    var consented = false;
    if (enabled && (prompt || !(await service.readCoverSettings()).coverRelayConsentGiven)) {
      if (!context.mounted || !current()) return false;
      consented = await showCoverRelayConsentSheet(context);
      if (!consented) return false;
    }
    if (!current()) return false;
    await service.setCoverRelayEnabled(enabled, consented: consented);
    return true;
  } catch (error, stack) {
    campusLog('[Manga] action=coverRelay errorType=${error.runtimeType}\n$stack');
    if (context.mounted && current()) {
      showCampusToast(context, service.coverRelay.value == enabled ? '中继设置已保存，后续处理失败' : '保存失败，请核对中继设置');
    }
    return false;
  }
}

/// 只供用户正在操作的前台页面调用。完成后保存白名单域名会话并立即清理隔离窗口。
Future<bool> confirmMangaInteraction(
  BuildContext context,
  MangaInteraction access,
  DisplayOrientationPort? display,
  MangaChallengeRequest request, {
  VoidCallback? onUnlocked,
  VoidCallback? onSessionSaved,
  ValueChanged<MangaChallengeSession>? stageSession,
}) async {
  final service = access.service;
  final bridge = service.challengeBridge;
  bool current() => access.current(context);
  if (bridge == null || request.sourceId != access.instanceId || !current()) return false;
  final owner = Object();
  var protected = false;
  try {
    // 新建自托管服务还没有目录记录，只允许本次生成的未占用编号。
    final source = access.source ?? await access._source();
    if (!current()) return false;
    if (access.newServer) {
      if (source != null) return false;
    } else if (source == null || !source.enabled || source.sourceId.isLocal || source.instanceId != access.instanceId) {
      return false;
    }
    // [人工决策-2026-12-24 17:20:00] 前台直接打开验证页，由用户在窗口内完成。宿主不支持防截屏也可继续。
    if (display != null) {
      try {
        await display.setPrivacyCaptureSuppressed(owner, true);
        protected = true;
      } catch (error, stack) {
        campusLog('[Manga] action=challengePrivacy errorType=${error.runtimeType}\n$stack');
      }
    }
    if (!current()) return false;
    final outcome = await bridge.open(request);
    if (!outcome.completed) return false;
    // Android 的 onActivityResult 可能先于宿主 onResume 到达。先回前台并核对授权，再写会话或重放。
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      final resumed = Completer<void>();
      final listener = AppLifecycleListener(onResume: () {
        if (!resumed.isCompleted) resumed.complete();
      });
      try {
        await resumed.future.timeout(const Duration(seconds: 3));
      } finally {
        listener.dispose();
      }
    }
    if (!context.mounted || !access._sameOwner(context)) return false;
    final lock = service.lockRevision;
    if (!service.mangaUnlocked || lock != access._lock) {
      if (!await service.waitForChallengeUnlock() || !context.mounted || !access._sameOwner(context) ||
          !service.mangaUnlocked || service.lockRevision != lock) {
        return false;
      }
      access._lock = lock;
      // 让根遮罩先退场，阅读器的 TickerMode 和在屏列表也随之恢复。
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!context.mounted || !access._sameOwner(context) || !service.mangaUnlocked ||
        service.lockRevision != access._lock) {
      return false;
    }
    onUnlocked?.call();
    if (!current()) return false;
    final latest = await access._source();
    if (!current() || latest?.enabled != source?.enabled || latest?.sourceId != source?.sourceId ||
        latest?.kind != source?.kind || latest?.pluginId != source?.pluginId || latest?.remoteKind != source?.remoteKind) {
      return false;
    }
    if (outcome.session case final session?) {
      if (stageSession != null) {
        stageSession(session);
      } else {
        await service.workspace.saveSourceSession(access.instanceId, session);
        onSessionSaved?.call();
      }
    }
  } catch (error, stack) {
    if (context.mounted && current()) {
      showMangaError(context, error, stack, message: mangaRemoteError(error, '无法打开验证页'));
    } else {
      campusLog('[Manga] action=challenge errorType=${error.runtimeType}\n$stack');
    }
    return false;
  } finally {
    try {
      if (protected) await display?.setPrivacyCaptureSuppressed(owner, false);
    } catch (error, stack) {
      campusLog('[Manga] action=releasePrivacy errorType=${error.runtimeType}\n$stack');
    }
  }
  return current();
}

Future<T> mangaManualRead<T>(
  BuildContext context,
  MangaInteraction access,
  DisplayOrientationPort? display,
  Future<T> Function() read, {
  VoidCallback? onUnlocked,
  VoidCallback? onSessionSaved,
  ValueChanged<MangaChallengeSession>? stageSession,
  ValueChanged<bool>? onVerifying,
}) async {
  try {
    return await read();
  } on MangaRemoteException catch (error) {
    final request = error.challenge;
    if (request == null || !context.mounted) rethrow;
    onVerifying?.call(true);
    try {
      if (!await confirmMangaInteraction(
        context, access, display, request, onUnlocked: onUnlocked, onSessionSaved: onSessionSaved,
        stageSession: stageSession,
      ) || !context.mounted || !access.current(context)) {
        rethrow;
      }
    } finally {
      onVerifying?.call(false);
    }
    return request.retry(read);
  }
}

/// 在首帧前关闭系统恢复快照，含敏感信息的路由完全离屏后才解除。
Future<T?> pushMangaPrivate<T>(BuildContext context, DisplayOrientationPort? display, Widget child) async {
  final owner = Object();
  try {
    await display?.setPrivacyCaptureSuppressed(owner, true);
    if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) return null;
    final route = CampusPageRoute<T>(builder: (_) => CampusPrivacyGuard(child: child));
    final result = await Navigator.push(context, route);
    await route.completed;
    return result;
  } finally {
    await display?.setPrivacyCaptureSuppressed(owner, false);
  }
}

class MangaSheet extends StatelessWidget {
  const MangaSheet({
    super.key,
    required this.title,
    this.leading,
    this.trailing,
    required this.child,
    this.initialMaxFraction = .62,
  });

  final String title;
  final Widget? leading;
  final Widget? trailing;
  final Widget child;
  final double initialMaxFraction;

  @override
  Widget build(BuildContext context) => CampusSheetPanel(
    initialMaxFraction: initialMaxFraction,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            CampusGap.large,
            CampusGap.tight,
            CampusGap.small,
            CampusGap.small,
          ),
          child: Row(
            children: [
              if (leading case final icon?) ...[icon, const SizedBox(width: CampusGap.medium)],
              Expanded(
                child: trailing != null
                    ? BalancedText(title, style: Theme.of(context).textTheme.titleLarge)
                    : Text(
                        title,
                        style: Theme.of(context).textTheme.titleLarge,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
              ),
              ?trailing,
              IconButton(
                constraints: mangaIconTarget,
                tooltip: '关闭',
                onPressed: () => Navigator.maybePop(context),
                icon: const CampusIcon(CampusIcons.close),
              ),
            ],
          ),
        ),
        // 弹层已有玻璃，开关只画实色轨道。
        Flexible(child: CampusGlassScope(mode: CampusGlassMode.off, capped: false, child: child)),
      ],
    ),
  );
}

/// 目录和搜源只接受工作区核验后的缩略图。已有书库封面时不发起解析。
class MangaRemoteCover extends StatefulWidget {
  const MangaRemoteCover({
    super.key,
    required this.service,
    this.localPath,
    this.instanceId,
    this.remote,
    this.cacheScope,
    this.revision,
    this.onRelayCandidateChanged,
    this.paused = false,
    this.builder,
  });

  final MangaService service;
  final String? localPath;
  final String? instanceId;
  final MangaRemoteCoverRef? remote;
  final State<StatefulWidget>? cacheScope;
  final int? revision;
  final ValueChanged<bool>? onRelayCandidateChanged;
  final bool paused;
  final Widget Function(String? path, Uint8List? preview)? builder;

  @override
  State<MangaRemoteCover> createState() => _MangaRemoteCoverState();
}

class _MangaRemoteCoverState extends State<MangaRemoteCover> {
  // 目录与搜源离页后释放路径，键为图源、地址、请求头与解密声明的摘要。磁盘淘汰和清理由工作区核对。
  static const _maxPaths = 256;
  static final _paths = Expando<LinkedHashMap<Record, String>>();
  Record? _identity;
  MangaRemoteCoverRef? _lastRef;
  String? _lastSource, _digest;

  Record? _key() {
    final remote = widget.remote, id = widget.instanceId;
    if (widget.localPath != null || remote == null || id == null) return null;
    final revision = switch (widget.service.workspace) {
      MangaEndpointPort port => port.coverRevision(id),
      _ => 0,
    };
    if (_lastRef != remote || _lastSource != id) {
      _lastSource = id;
      _lastRef = remote;
      _digest = remote.cacheKey(id);
    }
    return (_digest, revision, widget.service.coverRelayRevision, widget.revision);
  }

  Completer<void>? _cancel;
  String? _path;
  Uint8List? _preview;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(MangaRemoteCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.service.workspace != oldWidget.service.workspace || widget.cacheScope != oldWidget.cacheScope ||
        widget.localPath != oldWidget.localPath || widget.instanceId != oldWidget.instanceId ||
        widget.paused != oldWidget.paused || _identity != _key()) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    _cancel?.complete();
    _cancel = null;
    // 离屏重建、换图或命中书库封面后，旧失败不再参与整页判断。
    widget.onRelayCandidateChanged?.call(false);
    _path = widget.localPath;
    _preview = null;
    final remote = widget.remote;
    final instanceId = widget.instanceId;
    final key = _identity = _key();
    if (key == null || remote == null || instanceId == null) return;
    final workspace = widget.service.workspace;
    final paths = _paths[widget.cacheScope ?? workspace] ??= LinkedHashMap<Record, String>();
    if (paths.remove(key) case final cached?) _path = paths[key] = cached;
    if (widget.paused) return;
    final cancel = _cancel = Completer<void>();
    String? path;
    Uint8List? preview;
    var relayAvailable = false;
    try {
      path = await workspace.resolveRemoteCover(
        instanceId, remote, cancel: cancel.future, onPreview: (bytes) => preview = bytes,
        onRelayAvailable: () => relayAvailable = true,
      );
    } catch (error, stack) {
      if (!cancel.isCompleted) campusLog('[Manga] action=resolveCover errorType=${error.runtimeType}\n$stack');
    }
    if (cancel.isCompleted || !mounted) return;
    _cancel = null;
    if (key != _key()) return;
    if (relayAvailable && path == null && preview == null) widget.onRelayCandidateChanged?.call(true);
    paths.remove(key);
    if (path != null) {
      paths[key] = path;
      if (paths.length > _maxPaths) paths.remove(paths.keys.first);
    }
    if (_path != path || preview != null) {
      setState(() {
        _path = path;
        _preview = preview;
      });
    }
  }

  @override
  void dispose() {
    _cancel?.complete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder?.call(_path, _preview) ?? MangaCover(path: _path, preview: _preview);
}

/// 只读工作区生成的本机封面。备份里的远端缩略图不会触发联网。
class MangaCover extends StatefulWidget {
  const MangaCover({super.key, required this.path, this.preview, this.fallback, this.fit = BoxFit.cover});

  final String? path;
  final Uint8List? preview;
  final Widget? fallback;
  final BoxFit fit;

  @override
  State<MangaCover> createState() => _MangaCoverState();
}

class _MangaCoverState extends State<MangaCover> {
  // 封面文件名含内容摘要。只登记正在展示的尺寸，像素始终归 Flutter 的 ImageCache 管。
  static final _visible = <String, Map<Object, _BoundedCoverImage>>{};
  final _owner = Object();

  void _release(String? path) {
    final sizes = _visible[path];
    sizes?.remove(_owner);
    if (sizes != null && sizes.isEmpty) _visible.remove(path);
  }

  @override
  void didUpdateWidget(MangaCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) _release(oldWidget.path);
    if (oldWidget.preview != widget.preview) _evict(oldWidget.preview);
  }

  @override
  void dispose() {
    _release(widget.path);
    _evict(widget.preview);
    super.dispose();
  }

  // 无痕缩略图不进路径缓存，离屏也释放 Flutter 中对应的图像。
  void _evict(Uint8List? preview) {
    if (preview != null) PaintingBinding.instance.imageCache.evict(MemoryImage(preview));
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final fit = widget.fit;
    final placeholder =
        widget.fallback ??
        Center(
          child: CampusIcon(CampusIcons.manga, color: palette.onSurfaceVariant),
        );
    if (widget.preview case final bytes?) {
      return Image.memory(
        bytes, width: double.infinity, height: double.infinity, fit: fit,
        excludeFromSemantics: true, errorBuilder: (_, _, _) => placeholder,
      );
    }
    final file = widget.path;
    return ColoredBox(
      color: fit == BoxFit.contain ? Colors.transparent : palette.surfaceSelected,
      child: file == null
          ? placeholder
          : LayoutBuilder(
              builder: (context, bounds) {
                final scale = MediaQuery.devicePixelRatioOf(context);
                // 同时限制宽和高，避免长图作为封面时解码完整页。
                final provider = _BoundedCoverImage(
                  FileImage(File(file)),
                  width: (bounds.maxWidth * scale).clamp(1, 1024).ceil(),
                  height: (bounds.maxHeight * scale).clamp(1, 1536).ceil(),
                );
                Widget image(_BoundedCoverImage source, {ImageFrameBuilder? frameBuilder}) => Image(
                  image: source,
                  width: double.infinity,
                  height: double.infinity,
                  fit: fit,
                  excludeFromSemantics: true,
                  frameBuilder: frameBuilder,
                  errorBuilder: (context, error, stack) => placeholder,
                );
                return image(provider, frameBuilder: (context, child, frame, _) {
                  if (frame != null) {
                    (_visible[file] ??= {})[_owner] = provider;
                    return child;
                  }
                  // 详情与书架的目标尺寸不同，高清帧就绪前同步复用书架已绘制的缩略图。
                  final preview = _visible[file]?.values.firstOrNull;
                  return preview == null || preview == provider ? child : image(preview);
                });
              },
            ),
    );
  }
}

// 旧库可能保有超预算原图。先检查编码尺寸，不能靠 ResizeImage 的输出尺寸约束解码器临时内存。
class _BoundedCoverImage extends ResizeImage {
  const _BoundedCoverImage(
    super.imageProvider, {
    required super.width,
    required super.height,
  }) : super(policy: ResizeImagePolicy.fit);

  @override
  ImageStreamCompleter loadImage(
    ResizeImageKey key,
    ImageDecoderCallback decode,
  ) => super.loadImage(key, (
    ui.ImmutableBuffer buffer, {
    ui.TargetImageSizeCallback? getTargetSize,
  }) {
    return decode(
      buffer,
      getTargetSize: (width, height) {
        if (MangaReaderPageProbe(width: width, height: height).giant) {
          throw const FormatException('请重新生成漫画封面');
        }
        final size = getTargetSize!(width, height);
        return ui.TargetImageSize(
          width: size.width == 0 ? 1 : size.width,
          height: size.height == 0 ? 1 : size.height,
        );
      },
    );
  });
}

List<Widget> mangaSelectionActions({
  required bool allSelected,
  required bool enabled,
  required VoidCallback onToggleAll,
  required VoidCallback onInvert,
}) => [
  CampusGlassCircleButton(
    size: 44,
    label: allSelected ? '取消全选' : '全选',
    active: allSelected,
    icon: const CampusIcon(CampusIcons.success),
    onPressed: enabled ? onToggleAll : null,
  ),
  CampusGlassCircleButton(
    size: 44,
    label: '反选',
    icon: const CampusIcon(CampusIcons.invertSelection),
    onPressed: enabled ? onInvert : null,
  ),
];

Widget mangaAction(String label, IconData icon, VoidCallback? onPressed, {bool primary = false, bool busy = false}) {
  final glyph = busy ? const CampusLoader(size: 20) : CampusIcon(icon);
  return primary
      ? FilledButton.icon(onPressed: onPressed, icon: glyph, label: Text(label))
      : OutlinedButton.icon(onPressed: onPressed, icon: glyph, label: Text(label));
}

String mangaLanguageCode(String language) => switch (language.toLowerCase()) {
  'zh-cn' || 'zh-hans' => 'zh',
  'zh-tw' || 'zh-hant' => 'zh-hant',
  final code => code,
};

String mangaLanguageLabel(String language) => switch (mangaLanguageCode(language)) {
  'zh' => '中文',
  'zh-hant' => '繁体中文',
  'en' => '英语',
  'ko' => '韩语',
  'ja' => '日语',
  'all' => '多语言',
  _ => language,
};

String mangaShortLanguageLabel(String language) => switch (mangaLanguageCode(language)) {
  'zh' => '中',
  'zh-hant' || 'zh-hk' => '繁',
  'en' => '英',
  'ja' => '日',
  'ko' => '韩',
  _ => language.toUpperCase(),
};

String mangaStatusLabel(MangaStatus status) => switch (status) {
  MangaStatus.unknown => '未知',
  MangaStatus.ongoing => '连载中',
  MangaStatus.completed => '已完结',
  MangaStatus.licensed => '已授权',
  MangaStatus.publishingFinished => '出版完结',
  MangaStatus.cancelled => '已取消',
  MangaStatus.onHiatus => '休刊',
  MangaStatus.dropped => '停更',
  MangaStatus.upcoming => '即将连载',
};

String mangaRatingLabel(ContentRating rating) => switch (rating) {
  ContentRating.everyone => '全年龄',
  ContentRating.teen => '青少年',
  ContentRating.mature => '成熟向',
  ContentRating.adults => '仅限成人',
};

Widget mangaRatingField(BuildContext context, ContentRating rating, ValueChanged<ContentRating>? save) => Padding(
  padding: EdgeInsets.only(top: campusFieldGap(context)),
  child: CampusMenuField<ContentRating>(
    label: '内容分级上限',
    value: rating,
    items: [for (final value in ContentRating.values) CampusMenuItem(value: value, label: mangaRatingLabel(value))],
    // [人工决策-2026-12-24 17:20:00] 调整分级后直接保存。
    onChanged: save,
  ),
);

/// 管理与书目工具共用的本机数据入口。联网由页面中的显式操作发起。
class MangaToolPage<T extends Object> extends StatelessWidget {
  const MangaToolPage({
    super.key,
    required this.title,
    required this.future,
    required this.retry,
    required this.content,
    this.saving = false,
    this.onBack,
    this.embedded = false,
    this.maxWidth = 720,
  });

  final String title;
  final Future<T> future;
  final VoidCallback retry;
  final Widget Function(T) content;
  final bool saving;
  final VoidCallback? onBack;
  final bool embedded;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final body = CampusScrollFade(
      child: SafeArea(
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: FutureBuilder<T>(
              future: future,
              builder: (context, snapshot) {
                final loading = snapshot.connectionState != ConnectionState.done;
                if (!loading && snapshot.hasError) {
                  return Center(
                    child: CampusLoadError(message: mangaRemoteError(snapshot.error, '读取失败'), onRetry: retry),
                  );
                }
                final data = snapshot.data;
                if (data == null) return const Center(child: CampusLoading(label: '读取中'));
                return CampusReloadGuard(
                  loading: loading,
                  // 滚动渐隐会建立离屏层，避免开关在其中再采样背景。
                  child: CampusGlassScope(mode: CampusGlassMode.off, capped: false, child: content(data)),
                );
              },
            ),
          ),
        ),
      ),
    );
    return PopScope(
      canPop: !saving,
      child: embedded ? body : Scaffold(
        appBar: AppBar(
          title: Text(title),
          leading: IconButton(
            constraints: mangaIconTarget,
            tooltip: '返回',
            onPressed: saving ? null : onBack ?? () => Navigator.pop(context),
            icon: const CampusIcon(CampusIcons.back),
          ),
        ),
        body: body,
      ),
    );
  }
}

Future<T> readMangaData<T>(Future<T> Function() read) async {
  try {
    return await read();
  } catch (error, stack) {
    campusLog('[Manga] action=read errorType=${error.runtimeType}\n$stack');
    rethrow;
  }
}

List<MangaPluginPreferenceDef> mangaFilterFields(List<MangaPluginFilterDef> filters) => [
  for (final field in filters)
    MangaPluginPreferenceDef(
      id: field.id,
      label: field.label,
      options: field.options,
      optionLabels: field.optionLabels,
      hint: field.hint,
      type: switch (field.type) {
        MangaPluginFilterType.text => MangaPluginPreferenceType.text,
        MangaPluginFilterType.toggle => MangaPluginPreferenceType.toggle,
        _ => MangaPluginPreferenceType.choice,
      },
    ),
];

/// 可选项只翻译显示名，表单始终持有图源声明的值。
Widget mangaSourceInput(
  BuildContext context,
  MangaPluginPreferenceDef field,
  Map<String, String> values,
  StateSetter update, {
  required bool filters,
  required bool incognito,
}) {
  final value = values[field.id] ?? '';
  void change(String next) {
    if (filters && next.isEmpty) {
      values.remove(field.id);
    } else {
      values[field.id] = next;
    }
  }
  void select(String next) => update(() => change(next));
  final label = field.sensitive ? '${field.label}（敏感）' : field.label;
  final input = switch (field.type) {
    MangaPluginPreferenceType.toggle when filters => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.tight,
      children: [
        Text(label, style: Theme.of(context).textTheme.titleMedium),
        CampusSegmented<String>(
          values: const ['', 'true', 'false'],
          selected: value,
          label: (v) => switch (v) {
            'true' => '开',
            'false' => '关',
            _ => '不限',
          },
          onSelected: select,
        ),
      ],
    ),
    MangaPluginPreferenceType.toggle => CampusSwitchTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      value: value == 'true',
      onChanged: (v) => select(v.toString()),
    ),
    MangaPluginPreferenceType.choice => CampusMenuField(
      value: value,
      label: label,
      items: [
        if (filters) const CampusMenuItem(value: '', label: '不限'),
        for (final choice in field.options) CampusMenuItem(value: choice, label: field.labelOf(choice)),
      ],
      onChanged: select,
    ),
    MangaPluginPreferenceType.text => TextFormField(
      initialValue: value,
      obscureText: field.sensitive,
      enableIMEPersonalizedLearning: !incognito && !field.sensitive,
      enableSuggestions: false,
      autocorrect: false,
      decoration: InputDecoration(labelText: label),
      onChanged: change,
    ),
  };
  return Padding(
    padding: EdgeInsets.only(top: campusFieldGap(context)),
    child: field.hint.isEmpty
        ? input
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: CampusGap.tight,
            children: [
              input,
              Text(
                field.hint,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant),
              ),
            ],
          ),
  );
}

/// 声明式偏好和筛选项共用表单。关闭动画完成前调用方继续阻止系统采集恢复快照。
Future<Map<String, String>?> showMangaSourceForm(
  BuildContext context,
  String name,
  List<MangaPluginPreferenceDef> fields,
  Map<String, String> initial, {
  required bool incognito,
  bool filters = false,
}) async {
  final values = <String, String>{};
  for (final field in fields) {
    final value = initial[field.id];
    if (!filters) {
      values[field.id] = value ?? field.defaultValue;
    } else if (value != null && value.isNotEmpty && field.accepts(value)) {
      values[field.id] = value;
    }
  }
  ModalRoute<Object?>? route;
  final result = await showCampusSheet<Map<String, String>>(
    context: context,
    builder: (sheet) {
      route = ModalRoute.of(sheet);
      return StatefulBuilder(
        builder: (context, update) {
          return CampusPrivacyGuard(
            enabled: !filters,
            child: MangaSheet(
              title: name,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final field in fields)
                      mangaSourceInput(context, field, values, update, filters: filters, incognito: incognito),
                    const SizedBox(height: CampusGap.medium),
                    if (!filters) const Text('普通偏好可供扩展读取。更改后会取消未完成的下载。'),
                    FilledButton.icon(
                      onPressed: () {
                        if (fields.any((field) {
                          final value = values[field.id];
                          if (value == null) return !filters;
                          return !field.accepts(value) || filters && value.length > MangaPluginFilterDef.maxTextLength;
                        })) {
                          showCampusToast(context, '请检查填写的内容');
                          return;
                        }
                        Navigator.pop(context, values);
                      },
                      icon: const CampusIcon(CampusIcons.check),
                      label: Text(filters ? '应用筛选' : '保存'),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    },
  );
  await route?.completed;
  return result;
}

/// 系统选择器和授权回执可能先于宿主恢复。等待只恢复可见性，操作仍须单独复核。
Future<bool> waitMangaForeground(BuildContext context, MangaService service) async {
  final route = ModalRoute.of(context);
  if (route == null || !route.isCurrent) return false;
  if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
    final resumed = Completer<void>();
    final listener = AppLifecycleListener(onResume: () {
      if (!resumed.isCompleted) resumed.complete();
    });
    try {
      await Future.any([resumed.future, route.popped]).timeout(const Duration(minutes: 3));
    } on TimeoutException {
      return false;
    } finally {
      listener.dispose();
    }
  }
  if (!context.mounted || !route.isCurrent) return false;
  if (service.mangaPinEnabled && !service.mangaUnlocked && !await service.waitForChallengeUnlock()) return false;
  return context.mounted && route.isCurrent && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
}

/// 空串专指用本机同步密钥，取消返回 null。等待弹层彻底退出才解除保护。
Future<String?> showMangaSecretSheet(
  BuildContext context, {
  required String title,
  required String label,
  String? hint,
  DisplayOrientationPort? display,
  bool allowSyncKey = false,
  bool Function(BuildContext sheet)? canSubmit,
}) async {
  final owner = Object();
  ModalRoute<Object?>? route;
  var secret = '';
  try {
    await display?.setPrivacyCaptureSuppressed(owner, true);
    if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) return null;
    final result = await showCampusSheet<String>(
      context: context,
      builder: (sheet) {
        route = ModalRoute.of(sheet);
        return CampusPrivacyGuard(
          child: MangaSheet(
            title: title,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(CampusGap.large),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (hint != null) BalancedText(hint),
                  SizedBox(height: campusFieldGap(sheet)),
                  TextField(
                    obscureText: true,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    autocorrect: false,
                    decoration: InputDecoration(labelText: label),
                    onChanged: (text) => secret = text,
                  ),
                  const SizedBox(height: CampusGap.medium),
                  mangaAction(allowSyncKey ? '使用口令' : '导入', CampusIcons.key, () {
                    if (secret.trim().isEmpty) {
                      showCampusToast(sheet, '请填写$label');
                    } else if (canSubmit?.call(sheet) ?? true) {
                      Navigator.pop(sheet, secret);
                    }
                  }, primary: true),
                  if (allowSyncKey) mangaAction('使用同步密钥', CampusIcons.lock, () => Navigator.pop(sheet, '')),
                ],
              ),
            ),
          ),
        );
      },
    );
    await route?.completed;
    return result;
  } finally {
    secret = '';
    await display?.setPrivacyCaptureSuppressed(owner, false);
  }
}
