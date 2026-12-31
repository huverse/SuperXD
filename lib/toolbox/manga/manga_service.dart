import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:synchronized/synchronized.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/toolbox/download/channel_file_publisher.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_module.dart';

// 测试或无宿主时视为取消选择，避免在移动端退回会整包读入的通用插件。
final class _NoFilePicker implements MangaFilePickerPort {
  const _NoFilePicker();

  @override
  Future<List<MangaPickedFile>> pickFiles({bool multiple = false}) async => const [];

  @override
  Future<MangaPickedDirectory?> pickDirectory() async => null;
}

/// 停用报错且会话清理未确认，保留原始错误和停用回读结果。
final class MangaDisableFailure implements Exception {
  const MangaDisableFailure(this.cause, {required this.disabled});
  final Object cause;
  final bool disabled;
}

final class MangaProtectionSaved implements Exception {
  const MangaProtectionSaved(this.cause);
  final Object cause;
}

/// 百宝箱持有工作区，切换教务账号或退出漫画页面不关闭它。
class MangaService extends ChangeNotifier implements ToolboxService {
  MangaService({
    required this.workspace,
    required this._publisher,
    this.challengeBridge,
    MangaFilePickerPort? filePicker,
  }) : filePicker = filePicker ?? const _NoFilePicker();

  static const serviceId = 'manga';

  static Future<MangaService> open(
    ToolboxServiceContext context,
    MangaWorkspaceFactory? openWorkspace, {
    MangaChallengeBridgePort? challengeBridge,
    MangaFilePickerPort? filePicker,
  }) async {
    if (openWorkspace == null) throw const ToolboxException('漫画服务尚未配置');
    final workspace = await openWorkspace(
      Directory(path.join(context.base.path, serviceId)),
      cacheDirectory: await getTemporaryDirectory(),
    );
    return MangaService(
      workspace: workspace,
      publisher: context.downloads.publisher,
      challengeBridge: challengeBridge,
      filePicker: filePicker,
    );
  }

  final MangaWorkspacePort workspace;
  final MangaFilePickerPort filePicker;
  final MangaChallengeBridgePort? challengeBridge;
  final ToolboxFilePublisher _publisher;

  // 每次进入漫画时从安全库重新核对。设置页写成功后更新，切到后台时可以同步遮住内容。
  bool mangaPinEnabled = false;
  MangaSecureScreenMode secureScreenMode = MangaSecureScreenMode.incognito;
  bool confirmedIncognito = false;

  // 回读失败只作废尚未推入的导航。已打开的阅读器在同一书库、同一模式核对成功后可继续提交。
  int _readerRevision = 0;
  int get readerRevision => _readerRevision;
  bool _readerIncognito = false;

  void _trackReaderMode(bool incognito) {
    if (_readerIncognito == incognito) return;
    _readerIncognito = incognito;
    _readerRevision++;
  }

  void confirmReaderMode(bool incognito) {
    confirmedIncognito = incognito;
    _trackReaderMode(incognito);
  }

  int _navigationRevision = 0;
  int get navigationRevision => _navigationRevision;
  int _pendingPrivacy = 0;
  final _unknownPrivacy = <Object>{};
  bool get applyingPrivacy => _pendingPrivacy != 0 || _unknownPrivacy.isNotEmpty;
  Completer<void>? _recovery;
  Future<void>? get privacyRecovery => _recovery?.future;

  void reportPrivacy(Object owner, {required bool confirmed}) {
    if (confirmed) {
      if (_unknownPrivacy.remove(owner) && _unknownPrivacy.isEmpty) {
        _recovery?.complete();
        _recovery = null;
      }
    } else if (_unknownPrivacy.add(owner)) {
      _recovery ??= Completer<void>();
      _navigationRevision++;
    }
  }

  final _access = <Object, bool>{};
  bool get mangaUnlocked => _shutdown == null && _access.isNotEmpty && !_access.containsValue(false);
  final _authorization = StreamController<String>.broadcast(sync: true);
  Stream<String> get authorizationChanges => _authorization.stream;
  void authorizationChanged(String id) => _authorization.add(id);

  // 原生确认可能比锁屏遮罩更晚返回。重新解锁也不沿用锁定前的批量授权。
  final _lockRevision = ValueNotifier(0);
  int get lockRevision => _lockRevision.value;
  int? _hiddenLock;
  bool get lockedByBackground => _hiddenLock == lockRevision;
  ValueListenable<int> get lockChanges => _lockRevision;
  ValueChanged<bool>? _onUnlock;
  Completer<bool>? _pendingUnlock;

  // 验证窗口返回时 PIN 可能还在等待输入。只保留解锁信号，会话留在原调用栈，超时即放弃。
  Future<bool> waitForChallengeUnlock() {
    if (_shutdown != null || !_access.containsValue(false)) return Future.value(mangaUnlocked);
    final pending = _pendingUnlock ??= Completer<bool>();
    return pending.future.timeout(const Duration(minutes: 3), onTimeout: () {
      if (identical(pending, _pendingUnlock)) _finishUnlock(false);
      return false;
    });
  }

  void _finishUnlock(bool unlocked) {
    _pendingUnlock?.complete(unlocked);
    _pendingUnlock = null;
  }

  // 漫画首页、收到的书单搜源和仓库链接可能同时在栈中，离页时移除本入口。
  void reportAccess(Object owner, {required bool? unlocked, bool hidden = false}) {
    if (unlocked == null) {
      if (_access.remove(owner) != null && _access.isEmpty) _readerRevision++;
    } else {
      final locking = !unlocked && mangaPinEnabled && mangaUnlocked;
      _access[owner] = unlocked;
      if (locking) {
        _hiddenLock = hidden ? lockRevision + 1 : null;
        _lockRevision.value++;
      }
    }
    if (!_access.containsValue(false)) {
      _finishUnlock(mangaUnlocked);
      _onUnlock?.call(_access.isNotEmpty);
    }
  }

  // 模式与书架、阅读器各自共用一份偏好。串行读改写，旧面板不能复写另一入口刚切换的模式。
  final _preferenceLock = Lock();
  final _privacyGuards = <Future<bool> Function(), VoidCallback>{};
  bool _writingPrivacy = false;
  bool get writingPrivacy => _writingPrivacy;

  VoidCallback registerPrivacyGuard(Future<bool> Function() confirmed, VoidCallback beforeWrite) {
    _privacyGuards[confirmed] = beforeWrite;
    return () => _privacyGuards.remove(confirmed);
  }

  // 附属清理可能慢于数据库提交。提前遮住尚未受保护的窗口，普通刷新不能以旧值撤掉遮罩。
  void _beforePrivacyWrite() {
    _writingPrivacy = true;
    for (final prepare in _privacyGuards.values) {
      prepare();
    }
  }

  // 从用户意图开始阻止旧续读，即使偏好锁仍由上一笔持有。排队期间不能由前一笔提前放行。
  Future<T> _transition<T>(Future<T> Function() operation) async {
    _navigationRevision++;
    _pendingPrivacy++;
    try {
      return await operation();
    } finally {
      _pendingPrivacy--;
    }
  }

  Future<void> _confirmPrivacy({bool restored = false}) async {
    // refresh 同步发起各守卫的权威回读。任一窗口尚未核对，都不能宣布切换完成。
    _writingPrivacy = false;
    _refresh(restored: restored);
    final applied = await Future.wait([for (final guard in _privacyGuards.keys) guard()]);
    if (applied.contains(false)) throw StateError('窗口保护未确认');
  }

  Future<T> _edit<T>(Future<T> Function(void Function() check) write, {
    bool needsUnlock = true,
    bool privacy = false,
  }) {
    final restore = restoreRevision;
    final lock = lockRevision;
    void check() {
      if (_shutdown != null || restoreRevision != restore ||
          needsUnlock && (lockRevision != lock || mangaPinEnabled && !mangaUnlocked)) {
        throw StateError('漫画工作区已切换或锁定');
      }
    }
    Future<T> edit() => _preferenceLock.synchronized(() {
      check();
      return write(check);
    });
    return privacy ? _transition(edit) : edit();
  }

  Future<void> _writeMode(MangaReaderPreferences next) async {
    _beforePrivacyWrite();
    try {
      await workspace.saveReaderPreferences(next);
    } finally {
      await _confirmPrivacy();
    }
  }

  Future<void> setIncognito(bool value) {
    _trackReaderMode(value);
    return _edit((check) async {
      final latest = await workspace.readerPreferences();
      check();
      await _writeMode(latest.copyWith(incognito: value));
      check();
    }, privacy: true);
  }

  Future<void> setSecureScreenMode(MangaSecureScreenMode mode) =>
      _saveModuleSettings((latest) => latest.copyWith(secureScreenMode: mode), privacy: true);

  int _coverRelayRevision = 0;
  int get coverRelayRevision => _coverRelayRevision;
  int _relayRead = 0;
  bool? _lastRelay;
  final _relay = ValueNotifier<bool?>(null);
  ValueListenable<bool?> get coverRelay => _relay;

  void _confirmCoverRelay(bool enabled) {
    final changed = _lastRelay != null && _lastRelay != enabled;
    _lastRelay = enabled;
    if (_shutdown == null) _relay.value = enabled;
    if (changed) {
      _coverRelayRevision++;
      refresh();
    }
  }

  // 恢复前台时数据库可能已经提交，不能等排程收尾才读。丢弃早于最新提交或回读的结果。
  Future<MangaModuleSettings> readCoverSettings() async {
    final read = ++_relayRead;
    try {
      final settings = await workspace.moduleSettings();
      if (read == _relayRead) _confirmCoverRelay(settings.coverRelayEnabled);
      return settings;
    } catch (_) {
      if (read == _relayRead && _shutdown == null) _relay.value = null;
      rethrow;
    }
  }

  Future<void> reloadCoverRelay() async {
    try {
      await readCoverSettings();
    } catch (error, stack) {
      campusLog('[Manga] action=readCoverRelay errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<void> setCoverRelayEnabled(bool enabled, {bool consented = false}) =>
      _saveModuleSettings((latest) {
        final allowed = latest.coverRelayConsentGiven || enabled && consented;
        if (enabled && !allowed) throw StateError('请先确认封面中继授权');
        return latest.copyWith(coverRelayEnabled: enabled, coverRelayConsentGiven: allowed);
      });

  // 普通设置面板可能早于安全设置，禁止用旧副本覆盖防截屏策略、封面中继开关或同意记录。
  Future<void> saveModuleSettings(MangaModuleSettings settings) =>
      _saveModuleSettings((latest) => settings.copyWith(
        secureScreenMode: latest.secureScreenMode,
        coverRelayEnabled: latest.coverRelayEnabled,
        coverRelayConsentGiven: latest.coverRelayConsentGiven,
      ));

  Future<void> _saveModuleSettings(
    MangaModuleSettings Function(MangaModuleSettings) edit, {
    bool privacy = false,
  }) => _edit((check) async {
    final latest = await readCoverSettings();
    check();
    _lastRelay ??= latest.coverRelayEnabled;
    final next = edit(latest);
    if (privacy) _beforePrivacyWrite();
    try {
      await workspace.saveModuleSettings(next);
      _relayRead++;
      _confirmCoverRelay(next.coverRelayEnabled);
    } catch (error, stack) {
      // SQLite 提交后，缓存驱逐或队列调整仍可能失败。先按库中策略核对所有窗口，禁止重放写入。
      try {
        try {
          secureScreenMode = (await readCoverSettings()).secureScreenMode;
        } finally {
          await _confirmPrivacy();
        }
      } catch (_) {
        campusLog('[Manga] action=saveModuleSettings errorType=${error.runtimeType}\n$stack');
        rethrow;
      }
      if (privacy && secureScreenMode == next.secureScreenMode) {
        Error.throwWithStackTrace(MangaProtectionSaved(error), stack);
      }
      rethrow;
    }
    if (privacy) {
      await _confirmPrivacy();
      check();
    }
  }, privacy: privacy);

  // 阅读器切换无痕时立即进入同一写队列，其他延迟的偏好保存始终合并最新模式。
  Future<void> saveReaderSettings(
    MangaReaderPreferences settings, {
    bool changeMode = false,
    int? expectedReaderRevision,
  }) {
    if (changeMode) _trackReaderMode(settings.incognito);
    return _edit((check) async {
      if (expectedReaderRevision != null && readerRevision != expectedReaderRevision) {
        throw StateError('漫画工作区已切换或锁定');
      }
      if (changeMode) return _writeMode(settings);
      final latest = await workspace.readerPreferences();
      check();
      await workspace.saveReaderPreferences(settings.copyWith(incognito: latest.incognito));
    }, needsUnlock: changeMode, privacy: changeMode);
  }

  // 本书阅读设置共用偏好与恢复锁，防止恢复事务尚未返回时防抖写入覆盖恢复结果。
  Future<void> saveBookReaderSettings(
    int mangaId,
    MangaBookReaderSettings settings, {
    int? expectedReaderRevision,
  }) => _edit((check) async {
    if (expectedReaderRevision != null && readerRevision != expectedReaderRevision) {
      throw StateError('漫画工作区已切换或锁定');
    }
    await workspace.saveBookReaderSettings(mangaId, settings);
  }, needsUnlock: false);

  // 标准备份、侧车和远端合并都可能替换阅读偏好。完成核对前不开放恢复后的书库。
  Future<T> restorePreferences<T>(Future<T> Function() restore, {bool Function(T)? changed}) => _edit((check) async {
    final T result;
    try {
      result = await restore();
    } catch (error, stack) {
      // 恢复失败也可能已经切库，旧书号、草稿和授权不能继续使用。
      campusLog('[Manga] action=restorePreferences errorType=${error.runtimeType}\n$stack');
      await _confirmPrivacy(restored: true);
      rethrow;
    }
    if (changed?.call(result) ?? true) await _confirmPrivacy(restored: true);
    return result;
  }, privacy: true);

  Future<MangaLibraryPreferences> editLibraryPreferences(
    MangaLibraryPreferences Function(MangaLibraryPreferences latest) edit,
  ) => _edit((check) async {
    final latest = await workspace.preferences();
    check();
    final next = edit(latest);
    await workspace.savePreferences(next);
    if (next.downloadedOnly != latest.downloadedOnly) refresh();
    return next;
  });

  Future<void> setDownloadedOnly(bool value) async {
    await _transition(() => editLibraryPreferences((latest) => latest.copyWith(downloadedOnly: value)));
  }

  Future<void>? _shutdown;
  Future<void>? _clearing;
  Completer<void>? _publishing;

  final _oauth = StreamController<MangaOAuthEvent>.broadcast();
  Stream<MangaOAuthEvent> get oauthEvents => _oauth.stream;

  Future<String?> _completeOAuth(MangaTrackerProvider provider, Uri uri) async {
    if (_shutdown != null) return null;
    _oauth.add((provider: provider, busy: true, connected: null));
    bool? connected;
    try {
      await workspace.completeTrackerOAuth(provider, uri, fromDeepLink: true);
      connected = true;
    } catch (error, stack) {
      if (error is MangaRemoteException && error.code == MangaErrorCode.cancelled) return null;
      campusLog('[Manga] action=oauth errorType=${error.runtimeType}\n$stack');
      connected = false;
    } finally {
      if (_shutdown == null) _oauth.add((provider: provider, busy: false, connected: connected));
    }
    // 深链可能在漫画页面创建前或自动锁定后到达。仍向授权页发送结果，
    // 但锁定或无法核对时不把追踪服务名称显示在全局提示条。
    if (_shutdown != null || _access.containsValue(false)) return null;
    if (_access.isEmpty) {
      try {
        if (await workspace.hasMangaPin()) return null;
      } catch (error, stack) {
        campusLog('[Manga] action=oauthPrivacy errorType=${error.runtimeType}\n$stack');
        return null;
      }
    }
    return connected ? '${provider.displayName} 已连接' : '${provider.displayName} 授权未完成，请重新发起';
  }

  int _libraryFilterRevision = 0;
  int get libraryFilterRevision => _libraryFilterRevision;

  void resetLibraryFilters() {
    _libraryFilterRevision++;
    refresh();
  }

  int _restoreRevision = 0;
  int get restoreRevision => _restoreRevision;

  int _extensionRevision = 0;
  int get extensionRevision => _extensionRevision;

  // 仓库写入失败前可能已吊销个别扩展，单包也可能已生效才在清会话时失败。
  // 发起写入后统一按本机结果回读，批量操作只在整批收尾时通知一次。
  Future<void> changeExtension(Future<void> Function() write) async {
    try {
      await write();
    } finally {
      refreshExtensions();
    }
  }

  void refreshExtensions() {
    _extensionRevision++;
    refresh();
  }

  final _checkingExtensions = ValueNotifier(false);
  ValueListenable<bool> get checkingExtensions => _checkingExtensions;
  bool get canCheckExtensions => workspace is MangaExtensionUpdatePort;
  bool _checkedOnOpen = false;
  bool _checkInterrupted = false;
  bool _hadFailedChecks = false;

  bool canBatchUpdate(MangaExtensionRepoSummary repo) => !_checkInterrupted && repo.batchEligible;

  // [人工决策-2026-12-24 17:20:00] 每次打开工作区至多自动核对一次已安装扩展的目录，手动可随时查全部。
  Future<MangaExtensionCheck?> checkExtensionUpdates({bool automatic = false}) async {
    final port = workspace;
    if (port is! MangaExtensionUpdatePort || _shutdown != null || _checkingExtensions.value ||
        _updatingAll.value != null || _togglingAll.value != null) {
      return null;
    }
    if (automatic && (_checkedOnOpen || !mangaUnlocked)) return null;
    _checkedOnOpen = true;
    _checkingExtensions.value = true;
    var reload = _checkInterrupted || _hadFailedChecks;
    try {
      final result = await (port as MangaExtensionUpdatePort).checkExtensionUpdates(automatic: automatic);
      _checkInterrupted = false;
      _hadFailedChecks = result.failed > 0;
      // 支持仓库级核验时，检查首次成功或失败后恢复，即使版本未变也可能新获批更资格。
      reload = reload || result.changed || _hadFailedChecks ||
          result.total > 0 && port is MangaExtensionReviewPort;
      return result;
    } catch (error, stack) {
      reload = _checkInterrupted = true;
      if (!automatic) rethrow;
      campusLog('[Manga] action=checkExtensions errorType=${error.runtimeType}\n$stack');
      return null;
    } finally {
      if (_shutdown == null) {
        _checkingExtensions.value = false;
        if (reload) refreshExtensions();
      }
    }
  }

  // 工作区共享同一批次，逐项进度不触发整个书库重读。
  final _updatingAll = ValueNotifier<({int done, int total})?>(null);
  ValueListenable<({int done, int total})?> get extensionUpdates => _updatingAll;

  final _togglingAll = ValueNotifier<({bool enabled, int done, int total})?>(null);
  ValueListenable<({bool enabled, int done, int total})?> get extensionToggles => _togglingAll;

  Future<void> installCatalogPlugin(String repoId, MangaCatalogPlugin plugin, {bool batch = false}) {
    final port = workspace;
    if (port is MangaExtensionReviewPort) {
      return (port as MangaExtensionReviewPort).installCatalogPlugin(repoId, plugin, batch: batch);
    }
    return port.installPlugin(repoId, plugin.id, expectedVersion: plugin.version);
  }

  Future<void> reviewPlugin(MangaInstalledPluginSummary installed, {required bool rollback}) {
    final port = workspace;
    if (port is MangaExtensionReviewPort) {
      return (port as MangaExtensionReviewPort).reviewPlugin(installed, rollback: rollback);
    }
    return rollback
        ? port.rollbackPlugin(installed.id)
        : port.approvePluginUpgrade(installed.id, expectedVersion: installed.pendingUpgrade?.version);
  }

  Future<void> updateExtensions(List<({String repoId, MangaCatalogPlugin plugin})> offers) async {
    if (_shutdown != null || _checkingExtensions.value || _checkInterrupted ||
        _updatingAll.value != null || _togglingAll.value != null || offers.isEmpty) {
      return;
    }
    final revision = (lockRevision, restoreRevision);
    _updatingAll.value = (done: 0, total: offers.length);
    try {
      for (final (index, offer) in offers.indexed) {
        if (_shutdown != null || revision != (lockRevision, restoreRevision)) break;
        try {
          await installCatalogPlugin(offer.repoId, offer.plugin, batch: true);
        } catch (error, stack) {
          // 单个仓库失败不阻断其他扩展。批次结束后按本机版本与待审版本核对结果。
          campusLog('[Manga] action=updateExtension errorType=${error.runtimeType}\n$stack');
        }
        if (_shutdown == null) _updatingAll.value = (done: index + 1, total: offers.length);
      }
    } finally {
      if (_shutdown == null) {
        _updatingAll.value = null;
        refreshExtensions();
      }
    }
  }

  void clearExtensionVerification(MangaInstalledPluginSummary plugin) {
    for (final source in plugin.manifest.sources) {
      setNeedsVerification(source.instanceId, false);
    }
  }

  // 停用后的首次核对也可能失败，图源与扩展下次回读仍要对齐内存标记。
  Future<List<MangaInstalledPluginSummary>> installedExtensions() async {
    final plugins = await workspace.installedPlugins();
    if (_needsVerification.isNotEmpty) {
      for (final plugin in plugins) {
        if (!plugin.enabled && !plugin.corrupted) clearExtensionVerification(plugin);
      }
    }
    return plugins;
  }

  // 网关先提交停用，再逐源清会话。只在写入报错时补读，整批失败项共用一次核对。
  Future<Set<String>?> _checkDisabled(Set<String> ids) async {
    if (ids.isEmpty || _shutdown != null) return const {};
    try {
      return {
        for (final plugin in await installedExtensions())
          if (ids.contains(plugin.id) && !plugin.enabled && !plugin.corrupted) plugin.id,
      };
    } catch (error, stack) {
      campusLog('[Manga] action=checkDisabled errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }

  Future<void> disableExtension(MangaInstalledPluginSummary plugin) async {
    try {
      await workspace.setPluginEnabled(plugin.id, false, expectedVersion: plugin.manifest.version);
      clearExtensionVerification(plugin);
    } catch (error, stack) {
      final disabled = await _checkDisabled({plugin.id});
      if (disabled != null && disabled.isEmpty) rethrow;
      Error.throwWithStackTrace(MangaDisableFailure(error, disabled: disabled != null), stack);
    }
  }

  /// 返回清会话失败或尚未核实的扩展编号，交给批末目录核对停用结果。
  Future<Set<String>> setExtensionsEnabled(
    List<MangaInstalledPluginSummary> plugins, {
    required bool enabled,
  }) async {
    if (_shutdown != null || _checkingExtensions.value ||
        _updatingAll.value != null || _togglingAll.value != null || plugins.isEmpty) {
      return const {};
    }
    final failedDisables = <String>{};
    _togglingAll.value = (enabled: enabled, done: 0, total: plugins.length);
    try {
      for (final (index, plugin) in plugins.indexed) {
        if (_shutdown != null) break;
        try {
          await workspace.setPluginEnabled(plugin.id, enabled, expectedVersion: plugin.manifest.version);
          if (!enabled) clearExtensionVerification(plugin);
        } catch (error, stack) {
          // 单个扩展失败不阻断其余项。批次结束后按本机状态核对结果。
          if (!enabled) failedDisables.add(plugin.id);
          campusLog('[Manga] action=toggleExtension errorType=${error.runtimeType}\n$stack');
        }
        if (_shutdown == null) _togglingAll.value = (enabled: enabled, done: index + 1, total: plugins.length);
      }
      return await _checkDisabled(failedDisables) ?? failedDisables;
    } finally {
      if (_shutdown == null) {
        _togglingAll.value = null;
        refreshExtensions();
      }
    }
  }

  // 只记最近收到验证要求的图源编号。重试时重新取请求，不留验证地址、凭据或脚本句柄。
  final _needsVerification = <String>{};
  bool needsVerification(String id) => _needsVerification.contains(id);

  void setNeedsVerification(String id, bool required) {
    _needsVerification.remove(id);
    if (!required) return;
    if (_needsVerification.length >= 64) _needsVerification.remove(_needsVerification.first);
    _needsVerification.add(id);
  }

  int _offlineRefreshEpoch = 0;
  int get offlineRefreshEpoch => _offlineRefreshEpoch;

  int _activeOfflineDeletes = 0;
  bool get hasActiveOfflineDelete => _activeOfflineDeletes > 0;
  final _offlineDeleteEnded = <VoidCallback>[];

  VoidCallback addOfflineDeleteEndedListener(VoidCallback listener) {
    _offlineDeleteEnded.add(listener);
    return () => _offlineDeleteEnded.remove(listener);
  }

  void refresh({bool restored = false}) {
    _refresh(restored: restored);
    if (restored && _privacyGuards.isNotEmpty) {
      unawaited(_transition(() => _confirmPrivacy()).catchError((Object error, StackTrace stack) {
        campusLog('[Manga] action=restorePrivacy errorType=${error.runtimeType}\n$stack');
      }));
    }
  }

  void _refresh({required bool restored}) {
    if (restored) {
      _navigationRevision++;
      _restoreRevision++;
      _readerRevision++;
    }
    if (_shutdown == null) notifyListeners();
  }

  /// 离线章节删除收尾显式通知书库刷新，同时推进离线刷新代次避免首页下载流重复刷新。
  void refreshOffline() {
    _offlineRefreshEpoch++;
    refresh();
    if (_shutdown == null) {
      for (final listener in List<VoidCallback>.of(_offlineDeleteEnded)) {
        listener();
      }
    }
  }

  void beginOfflineDelete() {
    _activeOfflineDeletes++;
  }

  /// 队列经异步广播与 Stream.multi 转交事件，先在删除作用域内让已入队快照进入首页监听链，
  /// 结束后统一发布一次离线刷新，避免多选逐章刷新、无关业务刷新误抵消或首页重复刷新。
  Future<void> endOfflineDelete({
    required bool Function() shouldRefresh,
    bool yieldEvent = true,
  }) async {
    try {
      if (yieldEvent && _shutdown == null && shouldRefresh()) {
        await Future<void>.delayed(Duration.zero);
      }
    } finally {
      if (_activeOfflineDeletes > 0) _activeOfflineDeletes--;
      final refreshed = _shutdown == null && shouldRefresh();
      if (refreshed) {
        refreshOffline();
      } else if (_shutdown == null && _activeOfflineDeletes == 0) {
        for (final listener in List<VoidCallback>.of(_offlineDeleteEnded)) {
          listener();
        }
      }
    }
  }

  Future<MangaStorageLocation> storageLocation() => workspace.storageLocation();

  Future<MangaImportResult?> pickExternalStorage() => _bindStorage(workspace.pickExternalStorage);
  Future<MangaImportResult?> bindAppPublicStorage() => _bindStorage(workspace.bindAppPublicStorage);

  Future<MangaImportResult?> _bindStorage(Future<MangaStorageLocation?> Function() bind) async {
    final location = await bind();
    if (location == null) return null;
    if (!location.available) {
      refresh();
      return null;
    }
    return scanLocal();
  }

  Future<MangaImportResult> resetStorageLocation() async {
    await workspace.resetStorageLocation();
    return scanLocal();
  }

  Future<MangaImportResult> scanLocal() async {
    try {
      return await workspace.scanLocal();
    } finally {
      // 绑定与索引分两步完成。扫描失败也要让书架和存储统计回读已生效的目录。
      refresh();
    }
  }

  Future<int> syncSourceManga(
    String instanceId,
    MangaRemoteMangaItem item, {
    required bool favorite,
  }) async {
    final id = await workspace.syncSourceManga(
      instanceId,
      item,
      favorite: favorite,
    );
    refresh();
    return id;
  }

  // 阅读详情与下载管理各自订阅。页进度不使书架、历史重复查询。
  Stream<List<MangaDownloadTask>> watchDownloads() =>
      workspace.watchDownloads();

  /// 系统选择的备份和私有备份共用同一套预检副本生命周期。
  Future<MangaRestoreSummary?> restoreBackup(
    MangaBackupPlan backup,
    Future<bool> Function() confirm,
  ) async {
    try {
      if (!await confirm()) return null;
      return await restorePreferences(() => workspace.restoreBackup(backup));
    } finally {
      try {
        await workspace.discardBackup(backup);
      } catch (error, stack) {
        campusLog(
          '[Manga] action=discardBackup errorType=${error.runtimeType}\n$stack',
        );
      }
    }
  }

  Future<Uri?> exportBackup(MangaExportOptions options) async {
    late final Future<void> Function() finish;
    return _withExport(
      () async {
        final staged = await workspace.stageBackupDelivery(options);
        finish = staged.finish;
        return staged.file;
      },
      _publisher.publishExternal,
      extension: '.tachibk',
      afterDelivery: () => finish(),
      recordExport: workspace.recordBackupExport,
    );
  }

  Future<Uri?> exportSidecar(
    File standardBackupFile, {
    String? passphrase,
    bool useSyncKey = false,
  }) => _withExport(
    () => workspace.exportSidecar(
      standardBackupFile,
      passphrase: passphrase,
      useSyncKey: useSyncKey,
    ),
    _publisher.publishExternal,
    extension: '.sxdsidecar',
    recordExport: workspace.recordSidecarExport,
  );

  Future<Uri?> exportReaderPage(int chapterId, int pageIndex) => _withExport(
    () => workspace.stageReaderPageForExport(chapterId, pageIndex),
    _publisher.publishExternal,
  );

  Future<bool> shareReaderPage(int chapterId, int pageIndex) => _withExport(
    () => workspace.stageReaderPageForExport(chapterId, pageIndex),
    ChannelFilePublisher.shareImage,
  );

  Future<T> _withExport<T>(
    Future<File> Function() stage,
    Future<T> Function({required String source, required String filename, required String mimeType}) deliver, {
    String? extension,
    Future<void> Function()? afterDelivery,
    Future<void> Function()? recordExport,
  }) async {
    if (_shutdown != null) throw const ToolboxException('漫画服务已关闭');
    if (_publishing != null) throw const ToolboxException('已有文件正在导出');
    final pending = _publishing = Completer<void>();
    try {
      final file = await stage();
      final T result;
      try {
        // 页图后缀由工作区探测原始内容后生成，不沿用归档里的文件名。
        final suffixType = extension ?? path.extension(file.path);
        final mime = switch (suffixType) {
          '.tachibk' => 'application/x-tachibk',
          '.sxdsidecar' => 'application/x-sxdsidecar',
          '.jpg' => 'image/jpeg',
          '.png' => 'image/png',
          '.webp' => 'image/webp',
          _ => throw const ToolboxException('不支持导出此图片格式'),
        };
        // 原生按文件名判重。即使用户回调了系统时间，也不能把旧文件当成本次导出。
        final utc = DateTime.now().toUtc().toIso8601String();
        final stamp = utc.split('.').first.replaceAll(':', '');
        final suffix = const Uuid().v4().substring(0, 8);
        result = await deliver(
          source: file.path,
          filename: 'SuperXD-${stamp}Z-$suffix$suffixType',
          mimeType: mime,
        );
      } finally {
        try {
          if (afterDelivery != null) await afterDelivery();
        } catch (error, stack) {
          // 不让复核失败覆盖系统交付的异常，也必须收回临时文件。
          campusLog('[Manga] action=finish_export errorType=${error.runtimeType}\n$stack');
        }
        try {
          if (await file.exists()) await file.delete();
        } catch (error, stack) {
          // 已发布的结果仍然有效，关闭工作区时还会回收临时目录。
          campusLog(
            '[Manga] action=cleanup_export errorType=${error.runtimeType}\n$stack',
          );
        }
      }
      // 只有系统确认交付才记时。关闭工作区也要等记时收尾，记录失败不推翻已交付的文件。
      if (result != null && recordExport != null) {
        try {
          await recordExport();
        } catch (error, stack) {
          campusLog('[Manga] action=recordExport errorType=${error.runtimeType}\n$stack');
        }
      }
      return result;
    } finally {
      _publishing = null;
      pending.complete();
    }
  }

  @override
  Future<void> close() => _shutdown ??= _finish(clear: false);

  @override
  Future<void> clearData() {
    if (_shutdown != null && _clearing == null) {
      return Future.error(const ToolboxException('漫画服务已关闭，未清除数据'));
    }
    return _clearing ??= _shutdown = _finish(clear: true);
  }

  Future<void> _finish({required bool clear}) async {
    _readerRevision++;
    _finishUnlock(false);
    // 工作区关闭时会回收缓存，先等原生完成读取。
    await _publishing?.future;
    await _oauth.close();
    try {
      if (clear) {
        await Future.wait([ChannelFilePublisher.clearSharedImage(), workspace.clearData()]);
      } else {
        await workspace.close();
      }
    } finally {
      await _authorization.close();
      _lockRevision.dispose();
      _relay.dispose();
      _checkingExtensions.dispose();
      _updatingAll.dispose();
      _togglingAll.dispose();
      dispose();
    }
  }
}

typedef MangaOAuthEvent = ({MangaTrackerProvider provider, bool busy, bool? connected});

/// 跟随设备级百宝箱存活。只在确有回调时按需打开漫画工作区，前后台切换先暂存再校验。
final class MangaOAuthInbox {
  MangaOAuthInbox({required this.canConsume, required this.openService, required this.onResult, this.onAddRepo});

  final bool Function() canConsume;
  final Future<MangaService> Function() openService;
  final ValueChanged<String> onResult;
  final Future<void> Function(MangaAddRepoLink link)? onAddRepo;
  StreamSubscription<Uri>? _subscription;
  // 系统可能先投递热启动事件再交付冷启动地址，不能让旧地址替换新一轮授权。
  final _pending = <Uri, ({MangaTrackerProvider? provider, MangaAddRepoLink? repo})>{};
  Uri? _showingRepo;
  MangaService? _waitingForUnlock;
  Timer? _expiry;
  bool _running = false;

  Future<void> listen(MangaOAuthCallbackPort port) async {
    _subscription = port.callbacks.listen(_receive, onError: _failed);
    try {
      final pending = await port.takePendingCallback();
      if (pending != null) _receive(pending);
    } catch (error, stack) {
      _failed(error, stack);
    }
  }

  void _failed(Object error, StackTrace stack) {
    campusLog('[Manga] action=oauthCallback errorType=${error.runtimeType}\n$stack');
  }

  void _receive(Uri uri) {
    if (_subscription == null || _showingRepo == uri || _pending.containsKey(uri)) return;
    final provider = MangaTrackerProvider.callbackProvider(uri);
    final repo = provider == null && onAddRepo != null ? parseMangaAddRepoLink(uri) : null;
    if (provider == null && repo == null) return;
    if (_pending.length >= 16) _pending.remove(_pending.keys.first);
    _pending[uri] = (provider: provider, repo: repo);
    _expiry ??= Timer(const Duration(minutes: 10), _clear);
    resume();
  }

  void resume() {
    if (!_running && _waitingForUnlock == null && _pending.isNotEmpty && canConsume()) unawaited(_drain());
  }

  Future<void> _drain() async {
    _running = true;
    try {
      while (_subscription != null && _pending.isNotEmpty && canConsume()) {
        final uri = _pending.keys.first;
        final service = await openService();
        if (_subscription == null || !canConsume()) break;
        if (_pending[uri]?.repo case final repo?) {
          // 已有漫画页面被后台锁遮住时复用原解锁界面，退出密码页即取消这次预览。
          if (service._access.containsValue(false)) {
            _waitingForUnlock = service;
            service._onUnlock = (unlocked) {
              service._onUnlock = null;
              _waitingForUnlock = null;
              if (!unlocked) {
                _pending.remove(uri);
                if (_pending.isEmpty) _clear();
              }
              resume();
            };
            break;
          }
          // 冷、热启动可能重复投递同一地址。用户关闭确认前只展示一次。
          _pending.remove(uri);
          _showingRepo = uri;
          await onAddRepo!(repo);
          _showingRepo = null;
          continue;
        }
        final provider = _pending.remove(uri)?.provider;
        if (provider == null) continue;
        final message = await service._completeOAuth(provider, uri);
        if (_subscription != null && message != null && canConsume()) onResult(message);
      }
    } catch (error, stack) {
      _clear();
      _failed(error, stack);
    } finally {
      _showingRepo = null;
      _running = false;
      if (_pending.isEmpty) _clear();
    }
  }

  void _clear() {
    _waitingForUnlock?._onUnlock = null;
    _waitingForUnlock = null;
    _expiry?.cancel();
    _expiry = null;
    _pending.clear();
  }

  void dispose() {
    final subscription = _subscription;
    _subscription = null;
    _clear();
    unawaited(subscription?.cancel().catchError(_failed));
  }
}
