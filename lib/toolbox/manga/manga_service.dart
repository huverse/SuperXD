import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_module.dart';

/// 百宝箱持有工作区，切换教务账号或退出漫画页面不关闭它。
class MangaService extends ChangeNotifier implements ToolboxService {
  MangaService({required this.workspace, required this._publisher});

  static const serviceId = 'manga';

  static Future<MangaService> open(
    ToolboxServiceContext context,
    MangaWorkspaceFactory? openWorkspace,
  ) async {
    if (openWorkspace == null) throw const ToolboxException('漫画服务尚未配置');
    final workspace = await openWorkspace(
      Directory(path.join(context.base.path, serviceId)),
      cacheDirectory: await getTemporaryDirectory(),
    );
    return MangaService(
      workspace: workspace,
      publisher: context.downloads.publisher,
    );
  }

  final MangaWorkspacePort workspace;
  final ToolboxFilePublisher _publisher;
  Future<void>? _shutdown;
  Future<void>? _clearing;
  Completer<void>? _publishing;

  int _restoreRevision = 0;
  int get restoreRevision => _restoreRevision;

  void refresh({bool restored = false}) {
    if (restored) _restoreRevision++;
    if (_shutdown == null) notifyListeners();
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
      final result = await workspace.restoreBackup(backup);
      refresh(restored: true);
      return result;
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

  Future<Uri?> exportBackup(MangaExportOptions options) =>
      _publish(() => workspace.exportBackup(options), extension: '.tachibk');

  Future<Uri?> exportSidecar(
    File standardBackupFile, {
    String? passphrase,
    bool useSyncKey = false,
  }) => _publish(
    () => workspace.exportSidecar(
      standardBackupFile,
      passphrase: passphrase,
      useSyncKey: useSyncKey,
    ),
    extension: '.sxdsidecar',
  );

  Future<Uri?> exportReaderPage(int chapterId, int pageIndex) =>
      _publish(() => workspace.stageReaderPageForExport(chapterId, pageIndex));

  Future<Uri?> _publish(
    Future<File> Function() stage, {
    String? extension,
  }) async {
    if (_shutdown != null) throw const ToolboxException('漫画服务已关闭');
    if (_publishing != null) throw const ToolboxException('已有文件正在导出');
    final pending = _publishing = Completer<void>();
    try {
      final file = await stage();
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
        return await _publisher.publishExternal(
          source: file.path,
          filename: 'SuperXD-${stamp}Z-$suffix$suffixType',
          mimeType: mime,
        );
      } finally {
        try {
          if (await file.exists()) await file.delete();
        } catch (error, stack) {
          // 已发布的结果仍然有效，关闭工作区时还会回收临时目录。
          campusLog(
            '[Manga] action=cleanup_export errorType=${error.runtimeType}\n$stack',
          );
        }
      }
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
    // 工作区关闭时会回收缓存，先等原生完成读取。
    await _publishing?.future;
    try {
      if (clear) {
        await workspace.clearData();
      } else {
        await workspace.close();
      }
    } finally {
      dispose();
    }
  }
}
