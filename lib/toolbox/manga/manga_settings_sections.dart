part of 'package:superxd/toolbox/manga/manga_settings_page.dart';

enum _Item implements _Setting {
  portrait(_Section.library, '网格布局', '竖屏列数'),
  landscape(_Section.library, '网格布局', '横屏列数'),
  unread(_Section.library, '卡片与顶栏', '未读角标'),
  downloaded(_Section.library, '卡片与顶栏', '已下载角标'),
  local(_Section.library, '卡片与顶栏', '本地角标'),
  language(_Section.library, '卡片与顶栏', '语言角标'),
  resume(_Section.library, '卡片与顶栏', '快捷续读按钮'),
  tabs(_Section.library, '卡片与顶栏', '显示分类标签栏'),
  count(_Section.library, '卡片与顶栏', '显示藏书数量'),
  category(_Section.library, '收藏与更新', '默认入架分类'),
  smartUpdate(_Section.library, '收藏与更新', '智能周期跳过'),
  skipCompleted(_Section.library, '收藏与更新', '跳过已完结'),
  skipUnread(_Section.library, '收藏与更新', '跳过有未读章'),
  skipUnstarted(_Section.library, '收藏与更新', '跳过未开始阅读'),
  refreshMetadata(_Section.library, '收藏与更新', '同步刷新元数据'),
  libraryExcluded(_Section.library, '收藏与更新', '排除分类'),
  quota(_Section.download, '下载队列', '配额上限'),
  downloadConcurrency(_Section.download, '下载队列', '最大并发数'),
  retries(_Section.download, '下载队列', '失败重试次数'),
  downloadWifi(_Section.download, '下载队列', '仅 Wi-Fi 下载'),
  cbz(_Section.download, '下载队列', '保存为 CBZ'),
  deleteAfterRead(_Section.download, '离线清理', '读后删除'),
  delay(_Section.download, '离线清理', '延迟时间', deleteAfterRead),
  downloadExcluded(_Section.download, '自动更新与下载', '排除分类'),
  repositories(_Section.browse, '图源', '管理扩展仓库'),
  languages(_Section.browse, '图源', '默认图源语言'),
  fastest(_Section.browse, '图源', '自动切至最快线路'),
  relay(_Section.browse, '图源', '封面大陆中继', repositories),
  rating(_Section.browse, '图源', '内容分级上限'),
  globalConcurrency(_Section.browse, '全局搜索', '全局搜源并发数'),
  trackers(_Section.tracking, '账号', '管理追踪账号'),
  incognito(_Section.privacy, '隐私', '无痕模式'),
  secure(_Section.privacy, '隐私', '防截屏策略'),
  pin(_Section.privacy, '漫画独立密码锁', '设置密码'),
  lockTimeout(_Section.privacy, '漫画独立密码锁', '切后台自动锁定', pin),
  disablePin(_Section.privacy, '漫画独立密码锁', '关闭密码锁', pin),
  clearSessions(_Section.advanced, '会话与书架', '清除全部图源验证会话'),
  resetFilters(_Section.advanced, '会话与书架', '重置书架筛选与排序'),
  rebuildSearch(_Section.advanced, '本机索引', '重建中文与拼音搜索索引'),
  rebuildSummaries(_Section.advanced, '本机索引', '重建书架章节统计摘要'),
  clearData(_Section.advanced, '清除数据', '清除全部漫画数据');

  const _Item(this.section, this.group, this.label, [this.parent]);

  final _Section section;
  final String group;
  @override
  final String label;
  final _Item? parent;
}

Map<int, String> _categoryLabels(List<MangaCategory> categories) => {
  for (final c in categories) c.id: c.isDefault ? '默认' : c.name,
};

Map<int, String> _numbers(int first, int last, [String unit = '']) => {
  for (var n = first; n <= last; n++) n: '$n$unit',
};

class MangaLibrarySettingsPage extends _SettingsPage {
  const MangaLibrarySettingsPage({
    super.key,
    required super.runtime,
    required super.service,
    super.target,
    super.embedded,
    super.onSaved,
  });

  @override
  State<MangaLibrarySettingsPage> createState() => _LibrarySettingsState();
}

typedef _LibraryData = (MangaModuleSettings, MangaUpdatePreferences, List<MangaCategory>);

class _LibrarySettingsState extends _SettingsState<MangaLibrarySettingsPage, _LibraryData> {
  @override
  String get title => '书架';

  @override
  Future<_LibraryData> load() => (workspace.moduleSettings(), workspace.updatePreferences(), workspace.categories()).wait;

  Future<void> _update(MangaUpdatePreferences value) => run(() => workspace.saveUpdatePreferences(value), notify: false);

  @override
  List<Widget> sections(_LibraryData data) {
    final (s, update, categories) = data;
    final labels = _categoryLabels(categories);
    final id = labels.containsKey(s.defaultCategoryId) ? s.defaultCategoryId! : -1;
    return [
      group(_Item.portrait.group, [
        choice(_Item.portrait, CampusIcons.phone, s.portraitColumns, {0: '自动', ..._numbers(2, 6, ' 列')},
            (v) => save(s.copyWith(portraitColumns: v))),
        choice(_Item.landscape, CampusIcons.fullscreen, s.landscapeColumns, {0: '自动', ..._numbers(3, 7, ' 列')},
            (v) => save(s.copyWith(landscapeColumns: v))),
      ]),
      group(_Item.unread.group, [
        toggle(_Item.unread, CampusIcons.bookmark, s.showUnreadBadge, (v) => save(s.copyWith(showUnreadBadge: v))),
        toggle(_Item.downloaded, CampusIcons.download, s.showDownloadedBadge, (v) => save(s.copyWith(showDownloadedBadge: v))),
        toggle(_Item.local, CampusIcons.folder, s.showLocalBadge, (v) => save(s.copyWith(showLocalBadge: v))),
        toggle(_Item.language, CampusIcons.web, s.showLanguageBadge, (v) => save(s.copyWith(showLanguageBadge: v))),
        toggle(_Item.resume, CampusIcons.resume, s.showContinueButton, (v) => save(s.copyWith(showContinueButton: v))),
        toggle(_Item.tabs, CampusIcons.tags, s.showCategoryTabs, (v) => save(s.copyWith(showCategoryTabs: v))),
        toggle(_Item.count, CampusIcons.library, s.showLibraryCount, (v) => save(s.copyWith(showLibraryCount: v))),
      ]),
      group(_Item.category.group, [
        choice(_Item.category, CampusIcons.tag, id, {...labels, -1: '每次询问'},
            (v) => save(s.copyWith(defaultCategoryId: v < 0 ? null : v))),
        toggle(_Item.smartUpdate, CampusIcons.pendingSync, update.smartUpdate, (v) => _update(update.copyWith(smartUpdate: v))),
        toggle(_Item.skipCompleted, CampusIcons.success, update.skipCompleted, (v) => _update(update.copyWith(skipCompleted: v))),
        toggle(_Item.skipUnread, CampusIcons.bookmark, update.skipUnread, (v) => _update(update.copyWith(skipUnread: v))),
        toggle(_Item.skipUnstarted, CampusIcons.course, update.skipUnstarted, (v) => _update(update.copyWith(skipUnstarted: v))),
        toggle(_Item.refreshMetadata, CampusIcons.sync, update.refreshMetadata, (v) => _update(update.copyWith(refreshMetadata: v))),
        multi(_Item.libraryExcluded, CampusIcons.tags, labels, update.excludedCategoryIds, (v) => _update(update.copyWith(excludedCategoryIds: v))),
      ]),
    ];
  }
}

class MangaReaderGlobalSettingsPage extends _SettingsPage {
  const MangaReaderGlobalSettingsPage({
    super.key,
    required super.runtime,
    required super.service,
    super.target,
    super.embedded,
    super.onSaved,
  });

  @override
  State<MangaReaderGlobalSettingsPage> createState() => _ReaderGlobalState();
}

class _ReaderGlobalState extends _SettingsState<MangaReaderGlobalSettingsPage, MangaReaderPreferences> {
  @override
  String get title => '阅读器';

  @override
  Future<MangaReaderPreferences> load() => workspace.readerPreferences();

  Object? _write;
  @override
  bool get saving => _write != null;

  @override
  void didUpdateWidget(MangaReaderGlobalSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service)) _write = null;
  }

  // 滑杆使用最新草稿绘制。前一笔写入完成时合并期间的拖动，只追加最后一次取值。
  Future<void> _change(MangaReaderPreferences value) async {
    if (!mounted) return;
    setState(() => _current = value);
    if (saving) return;
    final operation = _write = Object();
    _setWriting(true);
    final service = widget.service;
    final revision = service.readerRevision;
    bool current() => mounted && identical(_write, operation);
    try {
      while (current()) {
        final next = _current!;
        await service.saveReaderSettings(next, expectedReaderRevision: revision);
        if (identical(next, _current)) break;
      }
      if (current()) widget.onSaved?.call();
    } catch (error, stack) {
      if (mounted && current()) {
        _current = null;
        _initial = null;
        showMangaError(context, error, stack, message: '阅读设置未保存，请重试');
      } else {
        campusLog('[Manga] action=saveReaderSettings errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (current()) {
        setState(() => _write = null);
        _setWriting(false);
      }
    }
  }

  @override
  List<Widget> sections(MangaReaderPreferences data) => [
    for (final section in MangaReaderSettingsSection.values) ...[
      MangaDateHeader(section.label),
      MangaReaderSettingsGroup(section: section, preferences: data, onChanged: _change, anchor: anchor),
    ],
  ];
}

class MangaDownloadSettingsPage extends _SettingsPage {
  const MangaDownloadSettingsPage({
    super.key,
    required super.runtime,
    required super.service,
    super.target,
    super.embedded,
    super.onSaved,
    this.focusQuota = false,
  });

  final bool focusQuota;

  @override
  State<MangaDownloadSettingsPage> createState() => _DownloadSettingsState();
}

typedef _DownloadData = (
  MangaModuleSettings,
  MangaDownloadPreferences,
  MangaMaintenancePreferences,
  List<MangaCategory>,
  MangaDownloadQuotaUsage?,
);

class _DownloadSettingsState extends _SettingsState<MangaDownloadSettingsPage, _DownloadData> {
  @override
  String get title => '下载';

  @override
  Object? get initialItem => widget.focusQuota ? _Item.quota : null;

  Future<MangaDownloadQuotaUsage?> _usage() async {
    try {
      return await workspace.downloadQuota();
    } catch (error, stack) {
      campusLog('[Manga] action=downloadQuota errorType=${error.runtimeType}\n$stack');
      return null;
    }
  }

  @override
  Future<_DownloadData> load() => (
    workspace.moduleSettings(),
    workspace.downloadPreferences(),
    workspace.maintenancePreferences(),
    workspace.categories(),
    _usage(),
  ).wait;

  Future<void> _download(MangaDownloadPreferences value, {bool confirm = false}) => run(() async {
    final service = widget.service;
    if (confirm) {
      final current = _guardSettings(service);
      final agreed = await confirmMangaDeleteAfterRead(context);
      if (!agreed || !current()) return;
    }
    await service.workspace.saveDownloadPreferences(value);
  }, notify: false);

  @override
  List<Widget> sections(_DownloadData data) {
    final (s, p, m, categories, usage) = data;
    final headroom = mangaByteSize(MangaDownloadPreferences.headroomBytes);
    return [
      group(_Item.quota.group, [
        choice(
          _Item.quota,
          CampusIcons.boxes,
          p.quotaBytes,
          mangaQuotaOptions,
          (v) => _download(p.copyWith(quotaBytes: v)),
          subtitle: usage == null
              ? '暂时无法读取占用 · 保留余量 $headroom'
              : '暂存 ${mangaByteSize(usage.stagingBytes)} · 下载预留 ${mangaByteSize(usage.reservedBytes)} · 保留余量 $headroom',
        ),
        choice(_Item.downloadConcurrency, CampusIcons.hanoi, s.downloadConcurrency, _numbers(1, MangaModuleSettings.maxConcurrency),
            (v) => save(s.copyWith(downloadConcurrency: v))),
        choice(_Item.retries, CampusIcons.restore, s.downloadRetries, _numbers(0, 3, ' 次'), (v) => save(s.copyWith(downloadRetries: v))),
        toggle(_Item.downloadWifi, CampusIcons.web, s.downloadWifiOnly, (v) => save(s.copyWith(downloadWifiOnly: v))),
        toggle(_Item.cbz, CampusIcons.exportLogs, p.saveAsCbz, (v) => _download(p.copyWith(saveAsCbz: v))),
      ]),
      group(_Item.deleteAfterRead.group, [
        toggle(_Item.deleteAfterRead, CampusIcons.delete, p.deleteAfterRead, (v) => _download(p.copyWith(deleteAfterRead: v), confirm: v)),
        if (p.deleteAfterRead)
          choice(_Item.delay, CampusIcons.timer, s.deleteReadDelayHours, const {0: '立即', 1: '1 小时', 24: '24 小时'},
              (v) => save(s.copyWith(deleteReadDelayHours: v))),
      ]),
      group(_Item.downloadExcluded.group, [
        ...maintenanceRows(MangaMaintenanceGroup.update, m),
        multi(_Item.downloadExcluded, CampusIcons.tags, _categoryLabels(categories), s.autoDownloadExcludedCategories,
            (v) => save(s.copyWith(autoDownloadExcludedCategories: v))),
      ]),
    ];
  }
}

class MangaBrowseSettingsPage extends _SettingsPage {
  const MangaBrowseSettingsPage({
    super.key,
    required super.runtime,
    required super.service,
    super.target,
    super.embedded,
    super.onSaved,
  });

  @override
  State<MangaBrowseSettingsPage> createState() => _BrowseSettingsState();
}

typedef _BrowseData = (MangaModuleSettings, MangaUpdatePreferences, List<MangaInstalledPluginSummary>);

class _BrowseSettingsState extends _SettingsState<MangaBrowseSettingsPage, _BrowseData> with MangaCoverRelayObserver<MangaBrowseSettingsPage> {
  @override
  MangaService get relayService => widget.service;

  @override
  String get title => '浏览与图源';

  @override
  Future<_BrowseData> load() {
    beginRelayEligibilityRead();
    return (widget.service.readCoverSettings(), workspace.updatePreferences(), workspace.installedPlugins()).wait;
  }

  @override
  List<Widget> sections(_BrowseData data) {
    final (s, update, plugins) = data;
    final service = widget.service;
    final eligible = relayEligibilityCurrent && plugins.any((plugin) => plugin.enabled && !plugin.corrupted && !plugin.revoked &&
        plugin.manifest.sources.any((source) => source.allowsCoverRelay && source.rating.index <= update.maxContentRating.index));
    final relay = service.coverRelay.value;
    final selected = s.defaultSourceLanguages.map(mangaLanguageCode).toSet();
    final languages = {
      'zh', 'zh-hant', 'ja', 'en', 'ko',
      for (final plugin in plugins)
        if (!plugin.corrupted && !plugin.revoked)
          for (final source in plugin.manifest.sources) mangaLanguageCode(source.language),
      ...selected,
    }.toList()..sort();
    return [
      group(_Item.repositories.group, [
        action(_Item.repositories, CampusIcons.puzzle, () => push(MangaRepositoriesPage(runtime: widget.runtime, service: widget.service))),
        multi(_Item.languages, CampusIcons.web, {for (final lang in languages) lang: mangaLanguageLabel(lang)},
            selected, (v) => save(s.copyWith(defaultSourceLanguages: v)), emptyLabel: '全部语言'),
        toggle(
          _Item.fastest, CampusIcons.speed, s.autoSwitchFastestRoute,
          (v) => save(s.copyWith(autoSwitchFastestRoute: v)),
          subtitle: '测速或线路失败时切换，可切回',
        ),
        // 卸载或停用最后一个合格图源后仍能撤回已有授权。
        if (relay == null)
          anchor(_Item.relay, CampusLoadError(
            message: '无法核对封面中继设置',
            onRetry: service.reloadCoverRelay,
          ))
        else if (eligible || relay)
          toggle(_Item.relay, CampusIcons.image, relay, (v) {
            if (!mounted || !identical(widget.service, service) || v && (!eligible || !relayEligibilityCurrent)) return;
            unawaited(run(() => toggleMangaCoverRelay(context, service, v), notify: false));
          }, subtitle: '官方图床连不上时使用'),
        choice(_Item.rating, CampusIcons.privacy, update.maxContentRating, {
          for (final rating in ContentRating.values) rating: mangaRatingLabel(rating),
        }, (v) => run(() => workspace.saveUpdatePreferences(update.copyWith(maxContentRating: v)))),
      ]),
      group(_Item.globalConcurrency.group, [
        choice(_Item.globalConcurrency, CampusIcons.search, s.globalSearchConcurrency, _numbers(1, MangaModuleSettings.maxConcurrency),
            (v) => save(s.copyWith(globalSearchConcurrency: v))),
      ]),
    ];
  }
}

class MangaRepositoriesPage extends _SettingsPage {
  const MangaRepositoriesPage({super.key, required super.runtime, required super.service});

  @override
  State<MangaRepositoriesPage> createState() => _RepositoriesState();
}

class _RepositoriesState extends State<MangaRepositoriesPage> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: mangaAppBar(context, '管理扩展仓库', onBack: () => Navigator.pop(context), incognito: false),
    body: CampusScrollFade(
      child: SafeArea(
        bottom: false,
        child: MangaExtensionsPage.repositories(
          runtime: widget.runtime, service: widget.service, controller: _scroll, detailBuilder: MangaDetailPage.new,
        ),
      ),
    ),
  );
}

class MangaTrackerSettingsPage extends _SettingsPage {
  const MangaTrackerSettingsPage({
    super.key,
    required super.runtime,
    required super.service,
    super.target,
    super.embedded,
    super.onSaved,
  });

  @override
  State<MangaTrackerSettingsPage> createState() => _TrackerSettingsState();
}

class _TrackerSettingsState extends _SettingsState<MangaTrackerSettingsPage, MangaMaintenancePreferences> {
  @override
  String get title => '追踪';

  @override
  Future<MangaMaintenancePreferences> load() => workspace.maintenancePreferences();

  @override
  List<Widget> sections(MangaMaintenancePreferences p) => [
    group('进度同步', maintenanceRows(MangaMaintenanceGroup.tracking, p)),
    group(_Item.trackers.group, [
      action(_Item.trackers, CampusIcons.account,
          () => push(MangaTrackersPage(runtime: widget.runtime, service: widget.service)),
          subtitle: mangaTrackerSummary),
    ]),
  ];
}

class MangaSecuritySettingsPage extends _SettingsPage {
  const MangaSecuritySettingsPage({
    super.key,
    required super.runtime,
    required super.service,
    super.target,
    super.embedded,
    super.onSaved,
  });

  @override
  State<MangaSecuritySettingsPage> createState() => _SecurityState();
}

typedef _SecurityData = (MangaModuleSettings, MangaReaderPreferences, bool);

class _SecurityState extends _SettingsState<MangaSecuritySettingsPage, _SecurityData> {
  @override
  String get title => '安全与隐私';

  @override
  Future<_SecurityData> load() => (workspace.moduleSettings(), workspace.readerPreferences(), workspace.hasMangaPin()).wait;

  Future<String?> _ask(String title, {bool verify = false, String? confirm}) => requestMangaPin(
    context, widget.service, title: title, verify: verify, confirm: confirm, display: widget.runtime.displayOrientation,
  );

  Future<void> _pin({required bool enabled, bool disable = false}) async {
    final service = widget.service;
    final current = _guardSettings(service);
    if (!current()) return;
    if (enabled) {
      final value = await _ask('验证当前密码', verify: true);
      if (!mounted || !current() || value == null) return;
    }
    if (disable) {
      final agreed = await showCampusConfirm(context, title: '关闭漫画密码锁？', message: '下次打开漫画时无需验证密码。', action: '关闭', destructive: true);
      if (!agreed || !current()) return;
      await service.workspace.clearMangaPin(current: current);
      if (!current()) return;
      service.mangaPinEnabled = false;
    } else {
      final next = await _ask('设置新密码');
      if (!current() || next == null) return;
      final confirmed = await _ask('再次输入新密码', confirm: next);
      if (!current() || confirmed == null) return;
      await service.workspace.setMangaPin(confirmed);
      // 设置成功即收紧保护，即使写入期间已切入后台。
      service.mangaPinEnabled = true;
    }
    if (!mounted || !current()) return;
    showCampusToast(context, disable ? '漫画密码锁已关闭' : enabled ? '漫画密码已修改' : '漫画密码锁已开启');
  }

  @override
  List<Widget> sections(_SecurityData data) {
    final (s, reader, enabled) = data;
    return [
      group(_Item.incognito.group, [
        toggle(_Item.incognito, CampusIcons.hatGlasses, reader.incognito,
            (v) => run(() => widget.service.setIncognito(v), notify: false)),
        if (campusIos)
          anchor(_Item.secure, const CampusSettingRow(
            title: _iosCapture, icon: CampusIcons.privacy, subtitle: 'iOS 不支持阻止系统截屏',
          ))
        else
          choice(_Item.secure, CampusIcons.privacy, s.secureScreenMode, const {
            MangaSecureScreenMode.off: '关闭',
            MangaSecureScreenMode.incognito: '仅无痕与凭据页',
            MangaSecureScreenMode.always: '漫画全程开启',
          }, (v) => run(() => widget.service.setSecureScreenMode(v), notify: false)),
      ]),
      if (!campusIos && s.secureScreenMode == MangaSecureScreenMode.off)
        Padding(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.large, 0),
          child: Text(
            '密码与凭据页仍受保护。',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant),
          ),
        ),
      group(_Item.pin.group, [
        action(_Item.pin, CampusIcons.key, () => _pin(enabled: enabled),
            title: enabled ? _changePin : _Item.pin.label, summary: '4–6 位数字'),
        if (enabled) ...[
          choice(_Item.lockTimeout, CampusIcons.timer, s.lockTimeoutMinutes, const {
            0: '立即', 1: '1 分钟', 5: '5 分钟', 10: '10 分钟', 30: '30 分钟',
          }, (v) => save(s.copyWith(lockTimeoutMinutes: v))),
          action(_Item.disablePin, CampusIcons.unlock, () => _pin(enabled: true, disable: true)),
        ],
      ]),
    ];
  }
}

// 原生弹窗可以跨过后台锁屏，重新解锁也不能沿用旧确认。
Future<void> confirmMangaClearData(
  BuildContext context,
  MangaService service,
  ToolboxRuntime runtime,
  Future<void> Function() clear,
) async {
  final lock = service.lockRevision;
  final restore = service.restoreRevision;
  bool current() => context.mounted && service.mangaUnlocked &&
      mangaCanAct(context, service, restore, lockRevision: lock);
  if (!current()) return;
  final module = runtime.module(MangaService.serviceId);
  if (module == null || module.openService == null) {
    showCampusToast(context, '无法确认清除范围，请从百宝箱重新打开漫画');
    return;
  }
  final agreed = await showCampusConfirm(
    context,
    title: '清除漫画数据？',
    message: '会删除本机保存的${toolboxClearedData(module)}；已保存到相册或下载目录的文件保留。',
    action: '清除',
    destructive: true,
  );
  if (agreed && current()) await clear();
}

class MangaAdvancedSettingsPage extends _SettingsPage {
  const MangaAdvancedSettingsPage({
    super.key,
    required super.runtime,
    required super.service,
    super.target,
    super.embedded,
    super.onSaved,
    required this.onClearData,
  });

  final Future<void> Function(BuildContext) onClearData;

  @override
  State<MangaAdvancedSettingsPage> createState() => _AdvancedState();
}

class _AdvancedState extends _SettingsState<MangaAdvancedSettingsPage, MangaLibraryPreferences> {
  @override
  String get title => '高级';

  @override
  Future<MangaLibraryPreferences> load() => workspace.preferences();

  Future<void> _confirm(String label, String detail, Future<String> Function(MangaService) task) async {
    final service = widget.service;
    final current = _guardSettings(service);
    if (!current()) return;
    final ok = await showCampusConfirm(context, title: '$label？', message: detail, action: '确认', destructive: true);
    if (!ok || !current()) return;
    final result = await task(service);
    if (mounted && current()) showCampusToast(context, result);
  }

  Future<void> _clear() {
    final service = widget.service;
    final runtime = widget.runtime;
    return confirmMangaClearData(context, service, runtime, () async {
      if (!mounted || !identical(widget.service, service) || !identical(widget.runtime, runtime)) return;
      await widget.onClearData(context);
    });
  }

  Future<void> _rebuild(Future<int> Function() task) async {
    final count = await task();
    if (mounted) showCampusToast(context, '已重建 $count 本');
  }

  @override
  List<Widget> sections(MangaLibraryPreferences p) => [
    group(_Item.clearSessions.group, [
      action(_Item.clearSessions, CampusIcons.erase, () => _confirm('清除全部验证会话', '下次访问图源时可能需要重新验证。', (service) async {
        final count = await service.workspace.clearAllSourceSessions();
        return '已清除 $count 个验证会话';
      })),
      action(_Item.resetFilters, CampusIcons.restore, () => _confirm('重置书架筛选与排序', '保留封面布局和仅限已下载设置。', (service) async {
        await service.editLibraryPreferences((latest) => clearMangaFilters(latest, resetSorting: true));
        service.resetLibraryFilters();
        return '已重置书架筛选与排序';
      }), notify: false),
    ]),
    group(_Item.rebuildSearch.group, [
      action(_Item.rebuildSearch, CampusIcons.search, () => _rebuild(workspace.rebuildSearchIndex)),
      action(_Item.rebuildSummaries, CampusIcons.hanoi, () => _rebuild(workspace.rebuildLibrarySummaries)),
    ]),
    group(_Item.clearData.group, [
      anchor(_Item.clearData, CampusSettingRow(
        title: _Item.clearData.label,
        icon: CampusIcons.delete,
        destructive: true,
        onTap: _clear,
        trailing: CampusIcon(CampusIcons.warning, color: CampusPalette.of(context).danger),
      )),
    ]),
  ];
}
