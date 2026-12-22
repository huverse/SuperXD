part of 'package:superxd/toolbox/manga/manga_settings_page.dart';

class MangaStorageSettingsPage extends _SettingsPage {
  const MangaStorageSettingsPage({super.key, required super.runtime, required super.service});

  @override
  State<MangaStorageSettingsPage> createState() => _StorageState();
}

typedef _StorageSettings = (MangaMaintenancePreferences, MangaStorageLocation, MangaModuleSettings);

class _StorageState extends _SettingsState<MangaStorageSettingsPage, _StorageSettings> {
  late final AppLifecycleListener _lifecycle;
  MangaStorageBreakdown? _usage;
  bool _measuring = false;
  bool _pending = false;

  @override
  String get title => '数据与存储';

  @override
  Future<_StorageSettings> load() =>
      (workspace.maintenancePreferences(), widget.service.storageLocation(), workspace.moduleSettings()).wait;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _resume);
    _initial = readMangaData(load);
    widget.service.addListener(_measure);
    _measure();
  }

  // 系统设置可能撤销目录授权。选择器返回由当前操作统一回读，避免和新授权竞争。
  void _resume() {
    if (saving || ModalRoute.of(context)?.isCurrent != true) return;
    setState(() {
      _current = null;
      _initial = readMangaData(load);
    });
    _measure();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    widget.service.removeListener(_measure);
    super.dispose();
  }

  // 下载发布、导入、清理后重新计量。合并重叠的通知，文件统计不阻塞其余操作。
  void _measure() async {
    if (_measuring) {
      _pending = true;
      return;
    }
    setState(() => _measuring = true);
    do {
      _pending = false;
      try {
        _usage = await workspace.storageBreakdown();
      } catch (error, stack) {
        campusLog('[Manga] action=storageBreakdown errorType=${error.runtimeType}\n$stack');
        _usage = null;
      }
    } while (mounted && _pending);
    if (mounted) setState(() => _measuring = false);
  }

  Future<void> _clean(Future<int> Function() clear) async {
    try {
      final bytes = await clear();
      if (mounted) showCampusToast(context, '已释放 ${mangaByteSize(bytes)}');
    } finally {
      if (mounted) _measure();
    }
  }

  Future<void> _import(MangaImportKind kind) async {
    try {
      await importMangaFiles(context, widget.service, kind, showProgress: true);
    } catch (error, stack) {
      if (!mounted) rethrow;
      showMangaError(context, error, stack, message: kind.failure(error));
    }
  }

  Future<void> _scan(Future<MangaImportResult?> Function() task) async {
    final result = await task();
    if (!mounted || result == null) return;
    // 选择目录可能触发切后台锁定，锁屏上不透露书库数量。
    if (widget.service.mangaPinEnabled && !widget.service.mangaUnlocked) return;
    showMangaScanResult(context, result);
  }

  Future<void> _reset() async {
    final confirmed = await showCampusConfirm(
      context,
      title: '恢复默认私有目录？',
      message: '仅解除目录绑定，不会删除外部目录里的本地漫画、已下载章节或备份文件。',
      action: '恢复默认',
    );
    if (!confirmed || !mounted) return;
    await _scan(widget.service.resetStorageLocation);
  }

  Widget _location(MangaStorageLocation location) {
    final external = location.mode == MangaStorageMode.external;
    final shortcut = location.supportsAppDocumentsShortcut;
    final canPick = location.supportsCustomPicker;
    final unavailable = external && !location.available;
    const usage = '新导入和下载将写入所选目录。标准备份会另存未加密副本，可能含历史、追踪和笔记。';
    final publicPath = shortcut ? '我的 iPhone › SuperXD › Manga' : '文件管理 › 下载 › SuperXD';
    final path = location.displayPath.isEmpty ? '外部目录' : location.displayPath;
    final service = widget.service;
    return mangaSettingGroup(context, [
      MangaSettingRow(
        label: '存储位置',
        icon: unavailable ? CampusIcons.warning : CampusIcons.folder,
        summary: external ? path : '应用私有目录',
        wrapSummary: true,
        attention: unavailable,
        subtitle: unavailable ? (canPick ? '授权已失效，请重新选择目录' : '授权已失效，请重新启用目录') : null,
      ),
      if (external)
        const MangaSettingRow(
          label: '目录结构',
          icon: CampusIcons.hanoi,
          summary: 'local/ · downloads/ · autobackup/',
          wrapSummary: true,
        ),
      if (shortcut || !canPick)
        action(
          shortcut ? '使用「文件」App 目录' : '启用公共下载目录',
          shortcut ? CampusIcons.installFile : CampusIcons.download,
          () => _scan(service.bindAppPublicStorage),
          subtitle: '$publicPath\n$usage',
          notify: false,
        ),
      if (canPick)
        action(
          shortcut ? '选择其他目录' : external ? '更换存储目录' : '选择外部存储目录',
          external ? CampusIcons.swapDevice : CampusIcons.open,
          () => _scan(service.pickExternalStorage),
          subtitle: usage,
          notify: false,
        ),
      if (external) action('恢复默认私有目录', CampusIcons.restore, _reset, notify: false),
    ]);
  }

  Widget _size(String label, IconData icon, int? bytes) => MangaSettingRow(
    label: label,
    icon: icon,
    summary: bytes == null ? '—' : mangaByteSize(bytes),
    wrapSummary: true,
  );

  @override
  List<Widget> sections(_StorageSettings data) {
    final (prefs, location, settings) = data;
    final external = location.mode == MangaStorageMode.external;
    return [
      _location(location),
      group('存储占用', [
        _size('本地漫画', CampusIcons.library, _usage?.localBytes),
        _size('离线章节', CampusIcons.download, _usage?.offlineBytes),
        _size('读图缓存', CampusIcons.images, _usage?.pageCacheBytes),
        _size('封面缓存', CampusIcons.image, _usage?.coverCacheBytes),
        _size('自动备份', CampusIcons.exportLogs, _usage?.backupBytes),
        _size('数据库', CampusIcons.hanoi, _usage?.databaseBytes),
        if (_measuring)
          const MangaSettingRow(label: '统计中', icon: CampusIcons.boxes, trailing: CampusLoader(size: 22))
        else if (_usage == null)
          MangaSettingRow(label: '统计失败，点击重试', icon: CampusIcons.sync, onTap: _measure)
        else
          _size('总计', CampusIcons.boxes, _usage?.totalBytes),
      ]),
      group('缓存清理', [
        choice(
          '读图缓存上限',
          CampusIcons.images,
          settings.pageCacheLimitMb,
          {for (final mb in MangaModuleSettings.pageCacheLimitsMb) mb: '$mb MiB'},
          (mb) => save(settings.copyWith(pageCacheLimitMb: mb)),
        ),
        action('清理读图页缓存', CampusIcons.erase, () => _clean(workspace.clearPageCache), notify: false),
        action('清理封面缓存', CampusIcons.image, () => _clean(workspace.clearCoverCache), notify: false),
        action('回收数据库空间', CampusIcons.hanoi, () => _clean(workspace.compactDatabase), notify: false),
      ]),
      group('本地管理', [
        for (final kind in [MangaImportKind.archive, MangaImportKind.directory])
          action(kind.label, kind.icon, () => _import(kind), notify: false),
        action('重新扫描本地目录', CampusIcons.sync, () => _scan(widget.service.scanLocal), notify: false),
      ]),
      group('备份与侧车', [
        action('导入与备份', CampusIcons.exportLogs, () => push(MangaBackupPage(runtime: widget.runtime, service: widget.service))),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            toggle(
              external ? '自动备份并保存外部副本' : '自动私有备份',
              external ? CampusIcons.copy : CampusIcons.lock,
              prefs.autoBackup,
              (v) => saveMaintenance((latest) => latest.copyWith(autoBackup: v)),
            ),
            if (external)
              Padding(
                padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.medium),
                child: BalancedText(mangaBackupMirrorNotice, style: Theme.of(context).textTheme.bodyMedium),
              ),
          ],
        ),
        choice(
          '备份间隔',
          CampusIcons.schulte,
          prefs.backupIntervalHours,
          {for (final hours in MangaMaintenancePreferences.backupIntervals) hours: '$hours 小时'},
          (v) => saveMaintenance((latest) => latest.copyWith(backupIntervalHours: v)),
        ),
        choice(
          '保留份数',
          CampusIcons.hanoi,
          prefs.backupKeepCount,
          mangaBackupKeepOptions,
          (v) => saveMaintenance((latest) => latest.copyWith(backupKeepCount: v)),
        ),
      ]),
    ];
  }
}
