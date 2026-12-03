import 'dart:async';
import 'dart:collection';

import 'package:superxd/domain/campus_clock.dart';
import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/edu_plugin.dart';

part 'edu_distribution.dart';

class EduPlugins extends ChangeNotifier {
  EduPlugins({
    required this.storage,
    required this.read,
    required this.checkPackage,
    required this.bindingCount,
    required this.developerMode,
    required this.mutationLock,
    this.distribution,
  });
  final EduDistribution? distribution;
  Iterable<InstalledEduPlugin> get usable => installed.where(isAvailable);
  bool isAvailable(InstalledEduPlugin plugin) =>
      plugin.unreviewed ? enabled : distribution?.isAvailable(plugin) == true;
  bool consented(InstalledEduPlugin plugin) =>
      distribution?.consented(plugin) ?? false;
  final EduPluginStorage storage;
  final EduPluginReader read;
  final EduPluginChecker checkPackage;
  final Future<int> Function(String id) bindingCount;
  final bool Function() developerMode;
  final Lock mutationLock;
  final Map<String, InstalledEduPlugin> _installed = {};
  final Map<String, ListQueue<EduPluginLog>> _logs = {};
  final _configuration = _PluginPulse();
  Listenable get configurationChanges => _configuration;
  bool _loaded = false;
  bool _disposed = false;
  VoidCallback? onDispose;
  @override
  void dispose() {
    _disposed = true;
    distribution?.dispose();
    onDispose?.call();
    _logs.clear();
    _configuration.dispose();
    super.dispose();
  }

  bool get enabled => developerMode();
  Listenable get changes => this;
  List<InstalledEduPlugin> get installed => List.unmodifiable(
    _installed.values.toList()
      ..sort((a, b) => a.package.manifest.id.compareTo(b.package.manifest.id)),
  );
  InstalledEduPlugin? byId(String id) => _installed[id];
  List<EduPluginLog> logs(String id) =>
      List.unmodifiable(_logs[id] ?? const <EduPluginLog>[]);
  void record(String id, String level, String message) {
    if (_disposed || !enabled || !_installed.containsKey(id)) return;
    final list = _logs.putIfAbsent(id, ListQueue.new);
    list.add(EduPluginLog(DateTime.now().toUtc(), level, message));
    while (list.length > eduPluginLogLimit) {
      list.removeFirst();
    }
    notifyListeners();
  }

  void _distributionChanged(){if(!_disposed)notifyListeners();}

  void developerModeChanged() {
    if (!_disposed) {
      _configuration.pulse();
      notifyListeners();
    }
  }

  Future<void> load() => mutationLock.synchronized(() async {
    if (_loaded) return;
    for (final file in await storage.load()) {
      try {
        final package = read(file.bytes);
        _installed[package.manifest.id] = InstalledEduPlugin(
          package: package,
          installedAt: file.installedAt,
        );
      } catch (error, stack) {
        campusLog(
          '[EduPlugins] action=load errorType=${error.runtimeType}\n$stack',
        );
      }
    }
    await distribution?._load(this);
    _loaded = true;
    notifyListeners();
  });
  Future<EduPluginAction> install(List<int> bytes, String fileName) async {
    if (!enabled) return const EduPluginAction(error: '请先开启开发者模式');
    // Android 文件选择器可能按 MIME 类型给缓存副本改名。包格式由 read 校验。
    try {
      final package = read(bytes);
      await checkPackage(package);
      return await mutationLock.synchronized(() async {
        if (!enabled) return const EduPluginAction(error: '请先开启开发者模式');
        final old = _installed[package.manifest.id];
        if (old?.source == EduPluginSource.catalog) {
          return const EduPluginAction(error: '已安装同名签名插件，请先卸载');
        }
        if (old != null &&
            old.package.manifest.version.compareTo(package.manifest.version) ==
                0 &&
            old.package.digest != package.digest) {
          return const EduPluginAction(error: '同一版本的插件内容不能改变');
        }
        if (old == null &&
            _installed.values.where((p) => p.unreviewed).length >=
                eduPluginInstallLimit) {
          return const EduPluginAction(error: '本机插件已达到10个上限');
        }
        final installed = InstalledEduPlugin(
          package: package,
          installedAt: DateTime.now().toUtc(),
        );
        await storage.save(installed);
        _installed[package.manifest.id] = installed;
        _configuration.pulse();
        notifyListeners();
        return EduPluginAction(plugin: installed);
      });
    } catch (error, stack) {
      return _error('install', error, stack);
    }
  }

  Future<EduPluginAction> remove(String id) =>
      mutationLock.synchronized(() async {
        try {
          if (!_installed.containsKey(id)) {
            return const EduPluginAction(error: '找不到这个插件');
          }
          final count = await bindingCount(id);
          if (count > 0) {
            return EduPluginAction(
              accountsUsing: count,
              error: '有$count个账号在用，不能删除',
            );
          }
          final signed = !_installed[id]!.unreviewed;
          await distribution?._forget(id);
          if (signed) {
            await distribution!.storage.removeVersions(id);
            distribution!._versions.remove(id);
          } else {
            await storage.remove(id);
          }
          _installed.remove(id);
          _logs.remove(id);
          _configuration.pulse();
          notifyListeners();
          return const EduPluginAction();
        } catch (error, stack) {
          return _error('remove', error, stack);
        }
      });
  Future<EduPluginAction> check(String id) async {
    if (!enabled) return const EduPluginAction(error: '请先开启开发者模式');
    final plugin = _installed[id];
    if (plugin == null) return const EduPluginAction(error: '找不到这个插件');
    try {
      await checkPackage(plugin.package);
      return EduPluginAction(plugin: plugin);
    } catch (error, stack) {
      return _error('check', error, stack);
    }
  }

  EduPluginAction _error(String action, Object error, StackTrace stack) {
    campusLog(
      '[EduPlugins] action=$action errorType=${error.runtimeType}\n$stack',
    );
    return EduPluginAction(
      error: error is EduPluginInvalid ? error.message : '插件操作未完成，请检查插件后重试',
    );
  }
}

class _PluginPulse extends ChangeNotifier {
  void pulse() => notifyListeners();
}
