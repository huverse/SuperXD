part of 'package:superxd/toolbox/manga/manga_settings_page.dart';

enum _StorageItem implements _Setting {
  usage('存储占用', '存储占用'),
  location('存储位置', '存储位置'),
  structure('存储位置', '目录结构', location),
  publicDirectory('存储位置', '启用公共下载目录', location),
  pickDirectory('存储位置', '选择外部存储目录', location),
  reset('存储位置', '恢复默认私有目录', location),
  local('存储占用', '本地漫画'),
  offline('存储占用', '离线章节'),
  pageCache('存储占用', '读图缓存'),
  coverCache('存储占用', '封面缓存'),
  autoBackup('存储占用', '自动备份'),
  database('存储占用', '数据库'),
  cacheLimit('缓存清理', '读图缓存上限'),
  archive('本地管理', '导入归档'),
  directory('本地管理', '导入文件夹'),
  scan('本地管理', '重新扫描本地目录'),
  backup('备份与侧车', '导入与备份');

  const _StorageItem(this.group, this.label, [this.parent]);
  final String group;
  @override
  final String label;
  final _StorageItem? parent;
}

class MangaStorageSettingsPage extends _SettingsPage {
  const MangaStorageSettingsPage({
    super.key,
    required super.runtime,
    required super.service,
    super.target,
    super.embedded,
    super.onSaved,
    this.focusLocation = false,
  });

  final bool focusLocation;

  @override
  State<MangaStorageSettingsPage> createState() => _StorageState();
}

typedef _StorageSettings = (MangaMaintenancePreferences, MangaStorageLocation, MangaModuleSettings);

class _StorageState extends _SettingsState<MangaStorageSettingsPage, _StorageSettings> {
  late final AppLifecycleListener _lifecycle;
  MangaStorageBreakdown? _usage;
  bool _measuring = false;
  bool _pending = false;
  int _measurementRevision = 0;

  @override
  Object? get initialItem => widget.focusLocation ? _StorageItem.location : null;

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

  @override
  void didUpdateWidget(MangaStorageSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.service, oldWidget.service)) return;
    oldWidget.service.removeListener(_measure);
    _measurementRevision++;
    _measuring = false;
    _usage = null;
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
    final revision = _measurementRevision;
    setState(() => _measuring = true);
    do {
      _pending = false;
      MangaStorageBreakdown? usage;
      try {
        usage = await workspace.storageBreakdown();
      } catch (error, stack) {
        campusLog('[Manga] action=storageBreakdown errorType=${error.runtimeType}\n$stack');
      }
      if (!mounted || revision != _measurementRevision) return;
      _usage = usage;
    } while (_pending);
    setState(() => _measuring = false);
  }

  Future<void> _clean(Future<int> Function() clear) async {
    final service = widget.service;
    try {
      final bytes = await clear();
      if (mounted && identical(widget.service, service)) showCampusToast(context, '已释放 ${mangaByteSize(bytes)}');
    } finally {
      if (mounted && identical(widget.service, service)) _measure();
    }
  }

  Future<void> _import(MangaImportKind kind) async {
    final service = widget.service;
    try {
      await importMangaFiles(context, service, kind, showProgress: true, serviceOf: () => widget.service);
    } catch (error, stack) {
      if (!mounted || !identical(widget.service, service)) rethrow;
      showMangaError(context, error, stack, message: kind.failure(error));
    }
  }

  Future<void> _scan(Future<MangaImportResult?> Function() task) async {
    final service = widget.service;
    final lock = service.lockRevision;
    final restore = service.restoreRevision;
    final result = await task();
    // 选择目录可能触发切后台锁定，锁屏上不透露书库数量。
    if (!mounted || !identical(widget.service, service) || result == null ||
        !mangaCanAct(context, service, restore, lockRevision: lock)) {
      return;
    }
    showMangaScanResult(context, result);
  }

  Future<void> _reset() async {
    final service = widget.service;
    final lock = service.lockRevision;
    final restore = service.restoreRevision;
    final confirmed = await showCampusConfirm(
      context,
      title: '恢复默认私有目录？',
      message: '仅解除目录绑定，不会删除外部目录里的本地漫画、已下载章节或备份文件。',
      action: '恢复默认',
    );
    if (!confirmed || !mounted || !identical(widget.service, service) ||
        !mangaCanAct(context, service, restore, lockRevision: lock)) {
      return;
    }
    await _scan(service.resetStorageLocation);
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
    return CampusSettingGroup(rows: [
      anchor(_StorageItem.location, CampusSettingRow(
        title: _StorageItem.location.label,
        icon: unavailable ? CampusIcons.warning : CampusIcons.folder,
        status: external ? path : '应用私有目录',
        statusWarning: unavailable,
        subtitleWarning: unavailable,
        subtitle: unavailable ? (canPick ? '授权已失效，请重新选择目录' : '授权已失效，请重新启用目录') : null,
      )),
      if (external)
        anchor(_StorageItem.structure, CampusSettingRow(
          title: _StorageItem.structure.label,
          icon: CampusIcons.folder,
          status: 'local/ · downloads/ · autobackup/',
        )),
      if (shortcut || !canPick)
        action(
          _StorageItem.publicDirectory,
          shortcut ? CampusIcons.installFile : CampusIcons.download,
          () => _scan(service.bindAppPublicStorage),
          title: shortcut ? _iosDirectory : null,
          subtitle: '$publicPath\n$usage',
          notify: false,
        ),
      if (canPick)
        action(
          _StorageItem.pickDirectory,
          external ? CampusIcons.swapDevice : CampusIcons.open,
          () => _scan(service.pickExternalStorage),
          title: shortcut ? _otherDirectory : external ? _changeDirectory : null,
          subtitle: usage,
          notify: false,
        ),
      if (external) action(_StorageItem.reset, CampusIcons.restore, _reset, notify: false),
    ]);
  }

  Widget _size(_StorageItem item, IconData icon, int? bytes, {String? tooltip, Future<int> Function()? clean}) {
    return anchor(item, CampusSettingRow(
      title: item.label,
      icon: icon,
      status: bytes == null ? '—' : mangaByteSize(bytes),
      busy: _busy == item.label,
      trailing: clean == null ? null : Tooltip(
        message: tooltip!,
        child: TextButton.icon(
          style: TextButton.styleFrom(
            minimumSize: const Size.square(kMinInteractiveDimension),
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.tight),
            textStyle: Theme.of(context).textTheme.bodyMedium,
          ),
          icon: const CampusIcon(CampusIcons.erase, size: 16),
          label: const Text('清理'),
          onPressed: saving ? null : () => run(() => _clean(clean), label: item.label, notify: false),
        ),
      ),
    ));
  }

  @override
  List<Widget> sections(_StorageSettings data) {
    final (prefs, location, settings) = data;
    return [
      anchor(_StorageItem.usage, _StorageUsage(usage: _usage, measuring: _measuring, retry: _measure)),
      const SizedBox(height: CampusGap.medium),
      _location(location),
      group(_StorageItem.local.group, [
        _size(_StorageItem.local, CampusIcons.library, _usage?.localBytes),
        _size(_StorageItem.offline, CampusIcons.download, _usage?.offlineBytes),
        _size(_StorageItem.pageCache, CampusIcons.images, _usage?.pageCacheBytes,
            tooltip: '清理读图页缓存', clean: workspace.clearPageCache),
        _size(_StorageItem.coverCache, CampusIcons.image, _usage?.coverCacheBytes,
            tooltip: '清理封面缓存', clean: workspace.clearCoverCache),
        _size(_StorageItem.autoBackup, CampusIcons.exportLogs, _usage?.backupBytes),
        _size(_StorageItem.database, CampusIcons.hanoi, _usage?.databaseBytes,
            tooltip: '回收数据库空间', clean: workspace.compactDatabase),
      ]),
      group(_StorageItem.cacheLimit.group, [
        choice(
          _StorageItem.cacheLimit,
          CampusIcons.images,
          settings.pageCacheLimitMb,
          {for (final mb in MangaModuleSettings.pageCacheLimitsMb) mb: mangaByteSize(mb << 20)},
          (mb) => save(settings.copyWith(pageCacheLimitMb: mb)),
        ),
      ]),
      group(_StorageItem.archive.group, [
        for (final (item, kind) in const [
          (_StorageItem.archive, MangaImportKind.archive),
          (_StorageItem.directory, MangaImportKind.directory),
        ])
          action(item, kind.icon, () => _import(kind), notify: false),
        action(_StorageItem.scan, CampusIcons.sync, () => _scan(widget.service.scanLocal), notify: false),
      ]),
      group(_StorageItem.backup.group, [
        action(_StorageItem.backup, CampusIcons.exportLogs,
            () => push(MangaBackupPage(runtime: widget.runtime, service: widget.service))),
        ...maintenanceRows(MangaMaintenanceGroup.backup, prefs, storageMode: location.mode),
      ]),
    ];
  }
}

class _StorageUsage extends StatelessWidget {
  const _StorageUsage({required this.usage, required this.measuring, required this.retry});

  final MangaStorageBreakdown? usage;
  final bool measuring;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final data = usage ?? const MangaStorageBreakdown();
    // 工作区已把暂存计入离线章节，图例和明细均使用同一份快照。
    final sizes = [
      data.localBytes + data.offlineBytes,
      data.pageCacheBytes + data.coverCacheBytes,
      data.backupBytes + data.databaseBytes,
    ];
    final colors = [palette.accentText, palette.attentionText, palette.onSurfaceVariant];
    const names = ['漫画内容', '缓存', '备份与数据库'];
    final labels = [
      for (final (index, name) in names.indexed) '$name ${usage == null ? '—' : mangaByteSize(sizes[index])}',
    ];
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.medium,
        children: [
          if (usage == null && !measuring)
            TextButton.icon(onPressed: retry, icon: const CampusIcon(CampusIcons.sync), label: const Text('统计失败，点击重试'))
          else
            Row(
              spacing: CampusGap.small,
              children: [
                Expanded(child: Text(usage == null ? '统计中' : '共 ${mangaByteSize(data.totalBytes)}', style: text.titleMedium)),
                if (measuring) const CampusLoader(size: 20),
              ],
            ),
          SizedBox(
            key: const ValueKey('manga-storage-usage'),
            height: 12,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: data.totalBytes == 0
                  ? ColoredBox(color: palette.outlineSubtle)
                  : LayoutBuilder(builder: (_, box) => _segments(sizes, colors, box.maxWidth)),
            ),
          ),
          LayoutBuilder(builder: (context, box) {
            const dot = 10.0;
            final style = text.bodyMedium?.copyWith(color: palette.onSurfaceVariant);
            final width = labels.fold<double>(0, (w, label) =>
                w + dot + CampusGap.small + campusTextWidth(context, label, style: style));
            final items = [
              for (final (index, label) in labels.indexed)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: CampusGap.small,
                  children: [
                    Container(width: dot, height: dot, decoration: BoxDecoration(shape: BoxShape.circle, color: colors[index])),
                    Flexible(child: BalancedText(label, style: style)),
                  ],
                ),
            ];
            return width + CampusGap.medium * (labels.length - 1) <= box.maxWidth
                ? Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: items)
                : Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: CampusGap.small, children: items);
          }),
        ],
      ),
    );
  }

  Widget _segments(List<int> sizes, List<Color> colors, double width) {
    final active = [for (final (index, bytes) in sizes.indexed) if (bytes > 0) index];
    final free = active.toSet();
    var remaining = width - CampusGap.hairline * (active.length - 1);
    var bytes = sizes.reduce((a, b) => a + b);
    // 只有按比例不足 4dp 的段才保底，其余按剩余容量重新分配。
    for (final index in active.toList()..sort((a, b) => sizes[a].compareTo(sizes[b]))) {
      if (sizes[index] * remaining / bytes >= CampusGap.tight) break;
      free.remove(index);
      remaining -= CampusGap.tight;
      bytes -= sizes[index];
    }
    return Row(
      spacing: CampusGap.hairline,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final index in active)
          SizedBox(
            key: ValueKey('manga-storage-segment-$index'),
            width: free.contains(index) ? sizes[index] * remaining / bytes : CampusGap.tight,
            child: ColoredBox(color: colors[index]),
          ),
      ],
    );
  }
}
