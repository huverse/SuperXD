part of 'package:superxd/toolbox/manga/manga_settings_page.dart';

class MangaStorageSettingsPage extends _SettingsPage {
  const MangaStorageSettingsPage({super.key, required super.runtime, required super.service});

  @override
  State<MangaStorageSettingsPage> createState() => _StorageState();
}

class _StorageState extends _SettingsState<MangaStorageSettingsPage, MangaMaintenancePreferences> {
  MangaStorageBreakdown? _usage;
  bool _measuring = false;
  bool _pending = false;

  @override
  String get title => '数据与存储';

  @override
  Future<MangaMaintenancePreferences> load() => workspace.maintenancePreferences();

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_measure);
    _measure();
  }

  @override
  void dispose() {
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

  Future<void> _scan() async {
    final result = await workspace.scanLocal();
    if (!mounted) return;
    final skipped = result.skipped == 0 ? '' : '，跳过 ${result.skipped} 项';
    showCampusToast(context, '共 ${result.mangaCount} 本，${result.chapterCount} 章$skipped');
  }

  Widget _size(String label, IconData icon, int? bytes) =>
      MangaSettingRow(label: label, icon: icon, summary: bytes == null ? '—' : mangaByteSize(bytes));

  @override
  List<Widget> sections(MangaMaintenancePreferences prefs) => [
    group('存储占用', [
      _size('本地漫画', CampusIcons.library, _usage?.localBytes),
      _size('离线章节', CampusIcons.download, _usage?.offlineBytes),
      _size('封面缓存', CampusIcons.image, _usage?.coverCacheBytes),
      _size('读图缓存', CampusIcons.images, _usage?.pageCacheBytes),
      _size('自动备份', CampusIcons.exportLogs, _usage?.backupBytes),
      if (_measuring)
        const MangaSettingRow(label: '统计中', icon: CampusIcons.boxes, trailing: CampusLoader(size: 22))
      else if (_usage == null)
        MangaSettingRow(label: '统计失败，点击重试', icon: CampusIcons.sync, onTap: _measure)
      else
        _size('总计', CampusIcons.boxes, _usage?.totalBytes),
    ]),
    group('缓存清理', [
      action('清理读图页缓存', CampusIcons.erase, () => _clean(workspace.clearPageCache), notify: false),
      action('清理孤立封面缓存', CampusIcons.image, () => _clean(workspace.clearOrphanCovers), notify: false),
    ]),
    group('本地管理', [
      for (final kind in [MangaImportKind.archive, MangaImportKind.directory])
        action(kind.label, kind.icon, () => _import(kind), notify: false),
      action('重新扫描本地目录', CampusIcons.sync, _scan),
    ]),
    group('备份与侧车', [
      action('导入与备份', CampusIcons.exportLogs, () => push(MangaBackupPage(runtime: widget.runtime, service: widget.service))),
      toggle('自动私有备份', CampusIcons.lock, prefs.autoBackup, (v) => saveMaintenance(prefs.copyWith(autoBackup: v))),
      choice(
        '备份间隔',
        CampusIcons.schulte,
        prefs.backupIntervalHours,
        {for (final hours in MangaMaintenancePreferences.backupIntervals) hours: '$hours 小时'},
        (v) => saveMaintenance(prefs.copyWith(backupIntervalHours: v)),
      ),
      choice(
        '保留份数',
        CampusIcons.hanoi,
        prefs.backupKeepCount,
        {for (final count in mangaBackupKeepOptions) count: '$count 份'},
        (v) => saveMaintenance(prefs.copyWith(backupKeepCount: v)),
      ),
    ]),
  ];
}
