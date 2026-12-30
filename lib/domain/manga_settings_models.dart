import 'package:superxd/domain/manga_models.dart';

enum MangaSecureScreenMode { off, incognito, always }

const _unchanged = Object();

/// 整个漫画工作区共用的本机设置，不随侧车或 WebDAV 快照交换。
final class MangaModuleSettings {
  const MangaModuleSettings({
    this.portraitColumns = 0,
    this.landscapeColumns = 0,
    this.showUnreadBadge = true,
    this.showDownloadedBadge = true,
    this.showLocalBadge = true,
    this.showLanguageBadge = false,
    this.showContinueButton = false,
    this.showCategoryTabs = true,
    this.showLibraryCount = true,
    this.defaultCategoryId,
    this.downloadConcurrency = 2,
    this.downloadRetries = 1,
    this.downloadWifiOnly = false,
    this.pageCacheLimitMb = defaultPageCacheLimitMb,
    this.deleteReadDelayHours = 0,
    this.autoDownloadExcludedCategories = const {},
    this.defaultSourceLanguages = const {},
    this.globalSearchConcurrency = 4,
    this.autoSwitchFastestRoute = false,
    this.coverRelayEnabled = false,
    this.coverRelayConsentGiven = false,
    this.secureScreenMode = MangaSecureScreenMode.incognito,
    this.lockTimeoutMinutes = 0,
  });

  final int portraitColumns;
  final int landscapeColumns;
  final bool showUnreadBadge;
  final bool showDownloadedBadge;
  final bool showLocalBadge;
  final bool showLanguageBadge;
  final bool showContinueButton;
  final bool showCategoryTabs;
  final bool showLibraryCount;

  /// null 表示有自定义分类时询问，0 表示默认分类。
  final int? defaultCategoryId;
  // [人工决策-2026-12-24 17:20:00] 搜源和章节下载共用用户可调范围，传输层另按主机限流。
  static const maxConcurrency = 8;
  final int downloadConcurrency;
  final int downloadRetries;
  final bool downloadWifiOnly;
  static const defaultPageCacheLimitMb = 128;
  static const pageCacheLimitsMb = {64, defaultPageCacheLimitMb, 256, 512};
  final int pageCacheLimitMb;
  int get pageCacheLimitBytes => pageCacheLimitMb << 20;
  final int deleteReadDelayHours;
  final Set<int> autoDownloadExcludedCategories;
  final Set<String> defaultSourceLanguages;
  final int globalSearchConcurrency;
  final bool autoSwitchFastestRoute;
  // [人工决策-2026-12-30 14:11:11] 漫画公开封面仅可选用 wsrv.nl，默认关闭，首次单独确认。开关和同意记录只留本机。
  final bool coverRelayEnabled;
  final bool coverRelayConsentGiven;
  final MangaSecureScreenMode secureScreenMode;
  final int lockTimeoutMinutes;

  MangaModuleSettings copyWith({
    int? portraitColumns,
    int? landscapeColumns,
    bool? showUnreadBadge,
    bool? showDownloadedBadge,
    bool? showLocalBadge,
    bool? showLanguageBadge,
    bool? showContinueButton,
    bool? showCategoryTabs,
    bool? showLibraryCount,
    Object? defaultCategoryId = _unchanged,
    int? downloadConcurrency,
    int? downloadRetries,
    bool? downloadWifiOnly,
    int? pageCacheLimitMb,
    int? deleteReadDelayHours,
    Set<int>? autoDownloadExcludedCategories,
    Set<String>? defaultSourceLanguages,
    int? globalSearchConcurrency,
    bool? autoSwitchFastestRoute,
    bool? coverRelayEnabled,
    bool? coverRelayConsentGiven,
    MangaSecureScreenMode? secureScreenMode,
    int? lockTimeoutMinutes,
  }) => MangaModuleSettings(
    portraitColumns: portraitColumns ?? this.portraitColumns,
    landscapeColumns: landscapeColumns ?? this.landscapeColumns,
    showUnreadBadge: showUnreadBadge ?? this.showUnreadBadge,
    showDownloadedBadge: showDownloadedBadge ?? this.showDownloadedBadge,
    showLocalBadge: showLocalBadge ?? this.showLocalBadge,
    showLanguageBadge: showLanguageBadge ?? this.showLanguageBadge,
    showContinueButton: showContinueButton ?? this.showContinueButton,
    showCategoryTabs: showCategoryTabs ?? this.showCategoryTabs,
    showLibraryCount: showLibraryCount ?? this.showLibraryCount,
    defaultCategoryId: identical(defaultCategoryId, _unchanged) ? this.defaultCategoryId : defaultCategoryId as int?,
    downloadConcurrency: downloadConcurrency ?? this.downloadConcurrency,
    downloadRetries: downloadRetries ?? this.downloadRetries,
    downloadWifiOnly: downloadWifiOnly ?? this.downloadWifiOnly,
    pageCacheLimitMb: pageCacheLimitMb ?? this.pageCacheLimitMb,
    deleteReadDelayHours: deleteReadDelayHours ?? this.deleteReadDelayHours,
    autoDownloadExcludedCategories: autoDownloadExcludedCategories ?? this.autoDownloadExcludedCategories,
    defaultSourceLanguages: defaultSourceLanguages ?? this.defaultSourceLanguages,
    globalSearchConcurrency: globalSearchConcurrency ?? this.globalSearchConcurrency,
    autoSwitchFastestRoute: autoSwitchFastestRoute ?? this.autoSwitchFastestRoute,
    coverRelayEnabled: coverRelayEnabled ?? this.coverRelayEnabled,
    coverRelayConsentGiven: coverRelayConsentGiven ?? this.coverRelayConsentGiven,
    secureScreenMode: secureScreenMode ?? this.secureScreenMode,
    lockTimeoutMinutes: lockTimeoutMinutes ?? this.lockTimeoutMinutes,
  );

  Record get _options => (
    portraitColumns, landscapeColumns, showUnreadBadge, showDownloadedBadge, showLocalBadge,
    showLanguageBadge, showContinueButton, showCategoryTabs, showLibraryCount, defaultCategoryId,
    downloadConcurrency, downloadRetries, downloadWifiOnly, pageCacheLimitMb, deleteReadDelayHours,
    globalSearchConcurrency, autoSwitchFastestRoute, coverRelayEnabled, coverRelayConsentGiven,
    secureScreenMode, lockTimeoutMinutes,
  );

  @override
  bool operator ==(Object other) => identical(this, other) || other is MangaModuleSettings &&
      _options == other._options &&
      autoDownloadExcludedCategories.length == other.autoDownloadExcludedCategories.length &&
      autoDownloadExcludedCategories.containsAll(other.autoDownloadExcludedCategories) &&
      defaultSourceLanguages.length == other.defaultSourceLanguages.length &&
      defaultSourceLanguages.containsAll(other.defaultSourceLanguages);

  @override
  int get hashCode => Object.hash(_options, Object.hashAllUnordered(autoDownloadExcludedCategories),
      Object.hashAllUnordered(defaultSourceLanguages));

  Map<String, Object> toJson() => {
    'portraitColumns': portraitColumns,
    'landscapeColumns': landscapeColumns,
    'showUnreadBadge': showUnreadBadge,
    'showDownloadedBadge': showDownloadedBadge,
    'showLocalBadge': showLocalBadge,
    'showLanguageBadge': showLanguageBadge,
    'showContinueButton': showContinueButton,
    'showCategoryTabs': showCategoryTabs,
    'showLibraryCount': showLibraryCount,
    'defaultCategoryId': ?defaultCategoryId,
    'downloadConcurrency': downloadConcurrency,
    'downloadRetries': downloadRetries,
    'downloadWifiOnly': downloadWifiOnly,
    'pageCacheLimitMb': pageCacheLimitMb,
    'deleteReadDelayHours': deleteReadDelayHours,
    'autoDownloadExcludedCategories': autoDownloadExcludedCategories.toList()..sort(),
    'defaultSourceLanguages': defaultSourceLanguages.toList()..sort(),
    'globalSearchConcurrency': globalSearchConcurrency,
    'autoSwitchFastestRoute': autoSwitchFastestRoute,
    'coverRelayEnabled': coverRelayEnabled,
    'coverRelayConsentGiven': coverRelayConsentGiven,
    'secureScreenMode': secureScreenMode.name,
    'lockTimeoutMinutes': lockTimeoutMinutes,
  };

  factory MangaModuleSettings.fromJson(Object? json) {
    const defaults = MangaModuleSettings();
    if (json is! Map<String, Object?>) return defaults;
    int choice(String key, Set<int> options, int fallback) => switch (json[key]) {
      int value when options.contains(value) => value,
      _ => fallback,
    };
    int concurrency(String key, int fallback) => switch (json[key]) {
      int value when value >= 1 && value <= maxConcurrency => value,
      _ => fallback,
    };
    bool flag(String key, bool fallback) => switch (json[key]) {
      bool value => value,
      _ => fallback,
    };
    Iterable<T> values<T>(String key) => switch (json[key]) {
      List<Object?> list => list.whereType<T>(),
      _ => Iterable<T>.empty(),
    };

    final consent = flag('coverRelayConsentGiven', false);
    return MangaModuleSettings(
      portraitColumns: choice('portraitColumns', const {0, 2, 3, 4, 5, 6}, defaults.portraitColumns),
      landscapeColumns: choice('landscapeColumns', const {0, 3, 4, 5, 6, 7}, defaults.landscapeColumns),
      showUnreadBadge: flag('showUnreadBadge', defaults.showUnreadBadge),
      showDownloadedBadge: flag('showDownloadedBadge', defaults.showDownloadedBadge),
      showLocalBadge: flag('showLocalBadge', defaults.showLocalBadge),
      showLanguageBadge: flag('showLanguageBadge', defaults.showLanguageBadge),
      showContinueButton: flag('showContinueButton', defaults.showContinueButton),
      showCategoryTabs: flag('showCategoryTabs', defaults.showCategoryTabs),
      showLibraryCount: flag('showLibraryCount', defaults.showLibraryCount),
      defaultCategoryId: switch (json['defaultCategoryId']) {
        int value when value >= 0 => value,
        _ => defaults.defaultCategoryId,
      },
      downloadConcurrency: concurrency('downloadConcurrency', defaults.downloadConcurrency),
      downloadRetries: choice('downloadRetries', const {0, 1, 2, 3}, defaults.downloadRetries),
      downloadWifiOnly: flag('downloadWifiOnly', defaults.downloadWifiOnly),
      pageCacheLimitMb: choice('pageCacheLimitMb', pageCacheLimitsMb, defaultPageCacheLimitMb),
      deleteReadDelayHours: choice('deleteReadDelayHours', const {0, 1, 24}, defaults.deleteReadDelayHours),
      autoDownloadExcludedCategories: Set.unmodifiable(
        values<int>('autoDownloadExcludedCategories').where((id) => id >= 0),
      ),
      defaultSourceLanguages: Set.unmodifiable(
        values<String>('defaultSourceLanguages').where((code) => code.trim().isNotEmpty && code.length <= 24),
      ),
      globalSearchConcurrency: concurrency('globalSearchConcurrency', defaults.globalSearchConcurrency),
      autoSwitchFastestRoute: flag('autoSwitchFastestRoute', defaults.autoSwitchFastestRoute),
      coverRelayEnabled: consent && flag('coverRelayEnabled', false),
      coverRelayConsentGiven: consent,
      secureScreenMode: MangaSecureScreenMode.values.firstWhere(
        (mode) => mode.name == json['secureScreenMode'],
        orElse: () => defaults.secureScreenMode,
      ),
      lockTimeoutMinutes: choice('lockTimeoutMinutes', const {0, 1, 5, 10, 30}, defaults.lockTimeoutMinutes),
    );
  }
}

final class MangaStorageBreakdown {
  const MangaStorageBreakdown({
    this.localBytes = 0,
    this.offlineBytes = 0,
    this.coverCacheBytes = 0,
    this.pageCacheBytes = 0,
    this.backupBytes = 0,
    this.databaseBytes = 0,
  });

  final int localBytes;
  final int offlineBytes;
  final int coverCacheBytes;
  final int pageCacheBytes;
  final int backupBytes;
  final int databaseBytes;
  int get totalBytes => localBytes + offlineBytes + coverCacheBytes + pageCacheBytes + backupBytes + databaseBytes;
}

final class MangaCatalogFilter {
  const MangaCatalogFilter({this.status, this.sort = '', this.tags = const {}})
      : assert(sort == '' || sort == 'popular' || sort == 'latest' || sort == 'title');

  static const maxTags = 12;
  static const maxTagCharacters = 256;

  final MangaStatus? status;
  final String sort;
  final Set<String> tags;

  MangaCatalogFilter copyWith({
    Object? status = _unchanged,
    String? sort,
    Set<String>? tags,
  }) => MangaCatalogFilter(
    status: identical(status, _unchanged) ? this.status : status as MangaStatus?,
    sort: sort ?? this.sort,
    tags: tags ?? this.tags,
  );
}
