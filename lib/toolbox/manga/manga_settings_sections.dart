part of 'package:superxd/toolbox/manga/manga_settings_page.dart';

Map<int, String> _categoryLabels(List<MangaCategory> categories) => {
  for (final c in categories) c.id: c.isDefault ? '默认' : c.name,
};

Map<int, String> _numbers(int first, int last, [String unit = '']) => {
  for (var n = first; n <= last; n++) n: '$n$unit',
};

class MangaLibrarySettingsPage extends _SettingsPage {
  const MangaLibrarySettingsPage({super.key, required super.runtime, required super.service});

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
      group('网格布局', [
        choice('竖屏列数', CampusIcons.phone, s.portraitColumns, {0: '自动', ..._numbers(2, 6, ' 列')},
            (v) => save(s.copyWith(portraitColumns: v))),
        choice('横屏列数', CampusIcons.fullscreen, s.landscapeColumns, {0: '自动', ..._numbers(3, 7, ' 列')},
            (v) => save(s.copyWith(landscapeColumns: v))),
      ]),
      group('卡片与顶栏', [
        toggle('未读角标', CampusIcons.bookmark, s.showUnreadBadge, (v) => save(s.copyWith(showUnreadBadge: v))),
        toggle('已下载角标', CampusIcons.download, s.showDownloadedBadge, (v) => save(s.copyWith(showDownloadedBadge: v))),
        toggle('本地角标', CampusIcons.folder, s.showLocalBadge, (v) => save(s.copyWith(showLocalBadge: v))),
        toggle('语言角标', CampusIcons.web, s.showLanguageBadge, (v) => save(s.copyWith(showLanguageBadge: v))),
        toggle('快捷续读按钮', CampusIcons.resume, s.showContinueButton, (v) => save(s.copyWith(showContinueButton: v))),
        toggle('显示分类标签栏', CampusIcons.tags, s.showCategoryTabs, (v) => save(s.copyWith(showCategoryTabs: v))),
        toggle('显示藏书数量', CampusIcons.library, s.showLibraryCount, (v) => save(s.copyWith(showLibraryCount: v))),
      ]),
      group('收藏与更新', [
        choice('默认入架分类', CampusIcons.tag, id, {...labels, -1: '每次询问'},
            (v) => save(s.copyWith(defaultCategoryId: v < 0 ? null : v))),
        toggle('智能周期跳过', CampusIcons.pendingSync, update.smartUpdate, (v) => _update(update.copyWith(smartUpdate: v))),
        toggle('跳过已完结', CampusIcons.success, update.skipCompleted, (v) => _update(update.copyWith(skipCompleted: v))),
        toggle('跳过有未读章', CampusIcons.bookmark, update.skipUnread, (v) => _update(update.copyWith(skipUnread: v))),
        toggle('跳过未开始阅读', CampusIcons.course, update.skipUnstarted, (v) => _update(update.copyWith(skipUnstarted: v))),
        toggle('同步刷新元数据', CampusIcons.sync, update.refreshMetadata, (v) => _update(update.copyWith(refreshMetadata: v))),
        multi('排除分类', CampusIcons.tags, labels, update.excludedCategoryIds, (v) => _update(update.copyWith(excludedCategoryIds: v))),
      ]),
    ];
  }
}

class MangaReaderGlobalSettingsPage extends _SettingsPage {
  const MangaReaderGlobalSettingsPage({super.key, required super.runtime, required super.service});

  @override
  State<MangaReaderGlobalSettingsPage> createState() => _ReaderGlobalState();
}

class _ReaderGlobalState extends _SettingsState<MangaReaderGlobalSettingsPage, MangaReaderPreferences> {
  @override
  String get title => '阅读器';

  @override
  Future<MangaReaderPreferences> load() => workspace.readerPreferences();

  bool _writing = false;
  @override
  bool get saving => _writing;

  // 滑杆使用最新草稿绘制。前一笔写入完成时合并期间的拖动，只追加最后一次取值。
  Future<void> _change(MangaReaderPreferences value) async {
    if (!mounted) return;
    setState(() => _current = value);
    if (_writing) return;
    _writing = true;
    final service = widget.service;
    try {
      while (true) {
        final next = _current!;
        await service.saveReaderSettings(next);
        if (identical(next, _current)) break;
      }
    } catch (error, stack) {
      _current = null;
      _initial = null;
      if (mounted) {
        showMangaError(context, error, stack, message: '阅读设置未保存，请重试');
      } else {
        campusLog('[Manga] action=saveReaderSettings errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  @override
  List<Widget> sections(MangaReaderPreferences data) => [
    for (final section in MangaReaderSettingsSection.values) ...[
      MangaDateHeader(section.label),
      CampusSurface(
        padding: EdgeInsets.zero,
        child: MangaReaderSettingsGroup(section: section, preferences: data, onChanged: _change),
      ),
    ],
  ];
}

class MangaDownloadSettingsPage extends _SettingsPage {
  const MangaDownloadSettingsPage({super.key, required super.runtime, required super.service});

  @override
  State<MangaDownloadSettingsPage> createState() => _DownloadSettingsState();
}

typedef _DownloadData = (
  MangaModuleSettings,
  MangaDownloadPreferences,
  MangaMaintenancePreferences,
  List<MangaCategory>,
);

class _DownloadSettingsState extends _SettingsState<MangaDownloadSettingsPage, _DownloadData> {
  @override
  String get title => '下载';

  @override
  Future<_DownloadData> load() => (
    workspace.moduleSettings(),
    workspace.downloadPreferences(),
    workspace.maintenancePreferences(),
    workspace.categories(),
  ).wait;

  Future<void> _download(MangaDownloadPreferences value, {bool confirm = false}) => run(() async {
    if (confirm) {
      final agreed = await confirmMangaDeleteAfterRead(context);
      if (!mounted || !agreed) return;
    }
    await workspace.saveDownloadPreferences(value);
  }, notify: false);

  @override
  List<Widget> sections(_DownloadData data) {
    final (s, p, m, categories) = data;
    return [
      group('下载队列', [
        choice('配额上限', CampusIcons.boxes, p.quotaBytes, mangaQuotaOptions, (v) => _download(p.copyWith(quotaBytes: v))),
        choice('最大并发数', CampusIcons.hanoi, s.downloadConcurrency, _numbers(1, MangaModuleSettings.maxConcurrency),
            (v) => save(s.copyWith(downloadConcurrency: v))),
        choice('失败重试次数', CampusIcons.restore, s.downloadRetries, _numbers(0, 3, ' 次'), (v) => save(s.copyWith(downloadRetries: v))),
        toggle('仅 Wi-Fi 下载', CampusIcons.web, s.downloadWifiOnly, (v) => save(s.copyWith(downloadWifiOnly: v))),
        toggle('保存为 CBZ', CampusIcons.exportLogs, p.saveAsCbz, (v) => _download(p.copyWith(saveAsCbz: v))),
      ]),
      group('离线清理', [
        toggle('读后删除', CampusIcons.delete, p.deleteAfterRead, (v) => _download(p.copyWith(deleteAfterRead: v), confirm: v)),
        if (p.deleteAfterRead)
          choice('延迟时间', CampusIcons.timer, s.deleteReadDelayHours, const {0: '立即', 1: '1 小时', 24: '24 小时'},
              (v) => save(s.copyWith(deleteReadDelayHours: v))),
      ]),
      group('自动更新与下载', [
        toggle('自动更新书架', CampusIcons.sync, m.autoUpdate, (v) => saveMaintenance(
          (latest) => latest.copyWith(autoUpdate: v, autoDownloadNewChapters: v && latest.autoDownloadNewChapters),
        )),
        if (m.autoUpdate)
          choice('更新间隔', CampusIcons.schulte, m.updateIntervalHours, {
            for (final hours in MangaMaintenancePreferences.updateIntervals) hours: '$hours 小时',
          }, (v) => saveMaintenance((latest) => latest.copyWith(updateIntervalHours: v))),
        toggle(
          '新章自动下载',
          CampusIcons.download,
          m.autoDownloadNewChapters,
          (v) => saveMaintenance((latest) {
            // 已在其他入口关闭自动更新时，不用旧页面状态重新打开。
            final update = latest.autoUpdate || (v && !m.autoUpdate);
            return latest.copyWith(autoUpdate: update, autoDownloadNewChapters: v && update);
          }),
          subtitle: m.autoUpdate ? null : '将同时开启自动更新书架',
        ),
        multi('排除分类', CampusIcons.tags, _categoryLabels(categories), s.autoDownloadExcludedCategories,
            (v) => save(s.copyWith(autoDownloadExcludedCategories: v))),
      ]),
    ];
  }
}

class MangaBrowseSettingsPage extends _SettingsPage {
  const MangaBrowseSettingsPage({super.key, required super.runtime, required super.service});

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
    final eligible = relayEligibilityCurrent && plugins.any((plugin) => plugin.enabled && !plugin.corrupted && !plugin.revoked &&
        plugin.manifest.sources.any((source) => source.allowsCoverRelay && source.rating.index <= update.maxContentRating.index));
    final selected = s.defaultSourceLanguages.map(mangaLanguageCode).toSet();
    final languages = {
      'zh', 'zh-hant', 'ja', 'en', 'ko',
      for (final plugin in plugins)
        if (!plugin.corrupted && !plugin.revoked)
          for (final source in plugin.manifest.sources) mangaLanguageCode(source.language),
      ...selected,
    }.toList()..sort();
    return [
      group('图源', [
        action('管理扩展仓库', CampusIcons.puzzle, () => push(MangaRepositoriesPage(runtime: widget.runtime, service: widget.service))),
        multi('默认图源语言', CampusIcons.web, {for (final lang in languages) lang: mangaLanguageLabel(lang)},
            selected, (v) => save(s.copyWith(defaultSourceLanguages: v)), emptyLabel: '全部语言'),
        CampusSwitchTile(
          title: const BalancedText('自动切至最快线路'),
          subtitle: const Text('测速或当前线路失败时自动切换，并提示可切回'),
          leading: CampusIcon(CampusIcons.speed, color: CampusPalette.of(context).primary),
          value: s.autoSwitchFastestRoute,
          onChanged: (v) => save(s.copyWith(autoSwitchFastestRoute: v)),
        ),
        // 卸载或停用最后一个合格图源后仍能撤回已有授权。
        if (eligible || widget.service.coverRelay.value != false) relaySwitch(
          (v) => run(() => toggleMangaCoverRelay(context, widget.service, v), notify: false), inSettings: true,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
          child: mangaRatingField(context, update.maxContentRating,
              (v) => run(() => workspace.saveUpdatePreferences(update.copyWith(maxContentRating: v)))),
        ),
      ]),
      group('全局搜索', [
        choice('全局搜源并发数', CampusIcons.search, s.globalSearchConcurrency, _numbers(1, MangaModuleSettings.maxConcurrency),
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
  const MangaTrackerSettingsPage({super.key, required super.runtime, required super.service});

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
    group('进度同步', [
      toggle('读完自动同步进度', CampusIcons.sync, p.autoTrack, (v) => saveMaintenance((latest) => latest.copyWith(autoTrack: v))),
      toggle('仅 Wi-Fi 同步', CampusIcons.web, p.wifiOnly, (v) => saveMaintenance((latest) => latest.copyWith(wifiOnly: v))),
    ]),
    Padding(
      padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.large, 0),
      child: Text(
        '书架更新与 WebDAV 自动同步也在任务启动时检查 Wi-Fi。',
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant),
      ),
    ),
    group('账号', [
      action('管理追踪账号', CampusIcons.account,
          () => push(MangaTrackersPage(runtime: widget.runtime, service: widget.service)),
          subtitle: mangaTrackerSummary),
    ]),
  ];
}

class MangaSecuritySettingsPage extends _SettingsPage {
  const MangaSecuritySettingsPage({super.key, required super.runtime, required super.service});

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
      group('隐私', [
        toggle('无痕模式', CampusIcons.hatGlasses, reader.incognito,
            (v) => run(() => widget.service.setIncognito(v), notify: false)),
        if (campusIos)
          const MangaSettingRow(label: '防截屏', icon: CampusIcons.privacy, subtitle: 'iOS 不支持阻止系统截屏')
        else
          choice('防截屏策略', CampusIcons.privacy, s.secureScreenMode, const {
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
      group('漫画独立密码锁', [
        action(enabled ? '修改密码' : '设置密码', CampusIcons.key, () => _pin(enabled: enabled), summary: '4–6 位数字'),
        if (enabled) ...[
          choice('切后台自动锁定', CampusIcons.timer, s.lockTimeoutMinutes, const {
            0: '立即', 1: '1 分钟', 5: '5 分钟', 10: '10 分钟', 30: '30 分钟',
          }, (v) => save(s.copyWith(lockTimeoutMinutes: v))),
          action('关闭密码锁', CampusIcons.unlock, () => _pin(enabled: true, disable: true)),
        ],
      ]),
    ];
  }
}

// 更多与高级设置共用确认。原生弹窗可以跨过后台锁屏，重新解锁也不能沿用旧确认。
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
  const MangaAdvancedSettingsPage({super.key, required super.runtime, required super.service, required this.onClearData});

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
    group('会话与书架', [
      action('清除全部图源验证会话', CampusIcons.erase, () => _confirm('清除全部验证会话', '下次访问图源时可能需要重新验证。', (service) async {
        final count = await service.workspace.clearAllSourceSessions();
        return '已清除 $count 个验证会话';
      })),
      action('重置书架筛选与排序', CampusIcons.restore, () => _confirm('重置书架筛选与排序', '保留封面布局和仅限已下载设置。', (service) async {
        await service.editLibraryPreferences((latest) => clearMangaFilters(latest, resetSorting: true));
        service.resetLibraryFilters();
        return '已重置书架筛选与排序';
      }), notify: false),
    ]),
    group('本机索引', [
      action('重建中文与拼音搜索索引', CampusIcons.search, () => _rebuild(workspace.rebuildSearchIndex)),
      action('重建书架章节统计摘要', CampusIcons.hanoi, () => _rebuild(workspace.rebuildLibrarySummaries)),
    ]),
    group('清除数据', [
      MangaSettingRow(
        label: '清除全部漫画数据',
        icon: CampusIcons.delete,
        onTap: _clear,
        trailing: CampusIcon(CampusIcons.warning, color: CampusPalette.of(context).danger),
      ),
    ]),
  ];
}
