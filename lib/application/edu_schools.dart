import 'package:flutter/foundation.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/application/edu_plugins.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/domain/account.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/edu_plugin.dart';

typedef SchoolBindingCount = Future<int> Function(String schoolId);

// [人工决策-2026-12-02 18:29:56] 自填学校仅保存在设备，有账号使用时不删除。改址见 updateCustomAddress。
class EduSchools extends ChangeNotifier {
  EduSchools({
    required this.memory,
    required List<SchoolProfile> builtins,
    required this.bindingCount,
    List<EduSystemInfo> systems = builtinEduSystems,
    Lock? mutationLock,
    this.plugins,
  }) : builtins = List.unmodifiable(builtins),
       _systems = List.unmodifiable(systems),
       _lock = mutationLock ?? Lock();
  final EduSchoolMemory memory;
  final List<SchoolProfile> builtins;
  final SchoolBindingCount bindingCount;
  final List<EduSystemInfo> _systems;
  final EduPlugins? plugins;
  List<EduSystemInfo> get systems => [
    ..._systems,
    if (plugins != null)
      ...plugins!.usable.map((item) => item.package.manifest.system),
  ];
  List<EduSchoolEntry>? _entries;
  Map<String, EduSchoolEntry>? _byId;
  List<List<String>>? _terms;
  @override
  void notifyListeners() {
    _entries = null;
    _byId = null;
    _terms = null;
    super.notifyListeners();
  }

  void pluginsChanged() => notifyListeners();
  @override
  void dispose() {
    plugins?.removeListener(pluginsChanged);
    plugins?.dispose();
    super.dispose();
  }

  final Lock _lock;
  EduSchoolMemoryState _state = const EduSchoolMemoryState();
  Future<void>? _loading;
  bool _loaded = false;

  bool get loaded => _loaded;
  Listenable get changes => this;
  List<EduSystemInfo> get addableSystems => List.unmodifiable(
    systems.where((system) => system.supportsCustomAddress),
  );
  EduSchoolEntry get loginSchool {
    final selected = byId(_state.lastSelectedSchoolId);
    return selected != null &&
            selected.availability == EduSchoolAvailability.available
        ? selected
        : schools.firstWhere(
            (entry) => entry.availability == EduSchoolAvailability.available,
            orElse: () => schools.first,
          );
  }
  List<SchoolProfile> get profiles => List.unmodifiable(
    schools
        .where((entry) => entry.availability == EduSchoolAvailability.available)
        .map((entry) => entry.profile),
  );

  List<EduSchoolEntry> get schools => _entries ??= _buildEntries();
  List<EduSchoolEntry> _buildEntries() {
    final systemMap = {for (final item in systems) item.adapterId: item};
    final distribution = plugins?.distribution, catalog = distribution?.catalog;
    final listed = {
      ...?distribution?.retained,
      for (final school in catalog?.schools ?? const <EduCatalogSchool>[])
        school.profile.id: school,
    };
    final result = <String, EduSchoolEntry>{};
    void add(
      SchoolProfile profile,
      SchoolSource source, {
      EduCatalogPlugin? remote,
    }) {
      final installed = plugins?.byId(profile.adapterId),
          system = systemMap[profile.adapterId];
      if (source != SchoolSource.custom &&
          system == null &&
          remote == null &&
          installed == null) {
        return;
      }
      final catalogPlugin =
          remote ??
          catalog?.current[profile.adapterId] ??
          catalog?.plugins.where((p) => p.id == profile.adapterId).firstOrNull;
      final config = profile.id.startsWith('catalog:');
      final local = installed?.unreviewed == true;
      final needs =
          source != SchoolSource.custom &&
          remote != null &&
          (installed == null ||
              plugins?.isAvailable(installed) != true ||
              !installed.package.manifest.schools.any(
                (s) => s.id == profile.id,
              ));
      final review = source == SchoolSource.custom
          ? EduSchoolReview.custom
          : local
          ? EduSchoolReview.unreviewed
          : config || remote != null || installed != null
          ? EduSchoolReview.reviewed
          : EduSchoolReview.builtin;
      final maintainers = installed != null
          ? [
              for (final m
                  in installed.package.manifest.json['maintainers'] as List)
                m['name'] as String,
            ]
          : remote?.maintainers ??
                (source == SchoolSource.custom || config
                    ? const <String>[]
                    : const ['SuperXD']);
      final systemLabel = catalogPlugin?.systemName ?? profile.adapterId;
      result.putIfAbsent(
        profile.id,
        () => EduSchoolEntry(
          profile: profile,
          source: source,
          system:
              system ??
              installed?.package.manifest.system ??
              EduSystemInfo(
                adapterId: profile.adapterId,
                displayName: systemLabel,
                fullName: systemLabel,
                supportsCustomAddress: false,
                addressExample: '',
              ),
          unreviewed: local,
          // [人工决策-2026-12-03 21:45:17] 配置型学校统一归目录维护者，界面给出显示名。
          directoryMaintainer: config,
          review: review,
          maintainers: maintainers,
          initials: listed[profile.id]?.initials,
          availability: source == SchoolSource.custom
              ? (system != null
                    ? EduSchoolAvailability.available
                    : EduSchoolAvailability.incompatible)
              : installed != null &&
                    !plugins!.isAvailable(installed) &&
                    remote == null
              ? EduSchoolAvailability.incompatible
              : !needs
              ? EduSchoolAvailability.available
              : remote.compatible(distribution!.appBuild)
              ? EduSchoolAvailability.downloadRequired
              : EduSchoolAvailability.incompatible,
          downloadName: needs ? remote.name : null,
          downloadBytes: needs ? remote.size : null,
        ),
      );
    }

    for (final school in builtins) {
      add(school, SchoolSource.builtin);
    }
    // [人工决策-2026-12-24 17:20:00] 关闭开发者模式仍可选择本机插件提供的学校。
    for (final plugin in plugins?.installed ?? const <InstalledEduPlugin>[]) {
      for (final school in plugin.package.manifest.schools) {
        add(
          school,
          SchoolSource.plugin,
          remote: plugin.unreviewed
              ? null
              : catalog?.current[plugin.package.manifest.id],
        );
      }
    }
    for (final school in listed.values) {
      add(
        school.profile,
        SchoolSource.plugin,
        remote: catalog?.current[school.profile.adapterId],
      );
    }
    final custom = _state.custom.toList()
      ..sort((a, b) {
        final order = a.name.compareTo(b.name);
        return order == 0 ? a.id.compareTo(b.id) : order;
      });
    for (final school in custom) {
      add(school, SchoolSource.custom);
    }
    return List.unmodifiable(result.values);
  }

  Future<void> load() => _loading ??= _lock.synchronized(() async {
    final saved = await memory.load();
    final custom = <SchoolProfile>[];
    for (final profile in saved.custom) {
      final checked = checkCustomSchool(
        profile.adapterId,
        profile.name,
        profile.origin,
        systems: [?storedSchoolSystem(profile.adapterId)],
      ).normalized;
      if (checked == null ||
          checked.id != profile.id ||
          custom.length >= customSchoolLimit ||
          [...builtins, ...custom].any(
            (value) =>
                value.adapterId == checked.adapterId &&
                normalizeEduOrigin(value.origin) == checked.origin,
          )) {
        campusLog('[EduSchools] action=load_item errorType=INVALID_SCHOOL');
      } else {
        custom.add(checked);
      }
    }
    _state = EduSchoolMemoryState(
      custom: List.unmodifiable(custom),
      lastSelectedSchoolId: saved.lastSelectedSchoolId,
    );
    _loaded = true;
    notifyListeners();
  });

  List<EduSchoolEntry> search(String query) {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return schools;
    final list = schools;
    final terms = _terms ??= [
      for (final entry in list)
        [
          entry.profile.name,
          ...entry.profile.aliases,
          ?entry.initials,
          entry.addressHostPort,
        ].map((s) => s.toLowerCase()).toList(),
    ];
    return [
      for (var i = 0; i < list.length; i++)
        if (terms[i].any((term) => term.contains(needle))) list[i],
    ];
  }

  EduSchoolEntry? byId(String? id) =>
      (_byId ??= {for (final entry in schools) entry.profile.id: entry})[id];

  List<EduSchoolEntry> alternativeAdapters(SchoolProfile school) => schools
      .where(
        (s) =>
            s.profile.origin == school.origin &&
            s.profile.adapterId != school.adapterId &&
            s.availability == EduSchoolAvailability.available,
      )
      .toList();

  EduAccountAdapterInfo accountInfo(
    AccountAdapterBinding binding,
    SchoolProfile school,
  ) {
    final plugin = plugins?.byId(binding.adapterId);
    final entry = byId(binding.schoolId),
        builtin = binding.adapterId.startsWith('builtin.');
    final source = plugin?.source;
    return EduAccountAdapterInfo(
      school: entry?.profile ?? school,
      adapterName:
          plugin?.package.manifest.name ??
          entry?.system.displayName ??
          binding.adapterId,
      binding: binding,
      source: source,
      review: builtin
          ? EduSchoolReview.builtin
          : source == EduPluginSource.catalog
          ? EduSchoolReview.reviewed
          : source == EduPluginSource.local
          ? EduSchoolReview.unreviewed
          : null,
      alternatives: alternativeAdapters(school),
      canRollback:
          plugins?.distribution?.canRollback(binding.adapterId) ?? false,
    );
  }

  SchoolCheckResult check(
    String adapterId,
    String name,
    String address, {
    String? editingId,
  }) {
    final checked = checkCustomSchool(
      adapterId,
      name,
      address,
      systems: systems,
    );
    final profile = checked.normalized;
    if (profile != null &&
        [...profiles, ..._state.custom].any(
          (school) =>
              school.id != editingId &&
              school.adapterId == adapterId &&
              normalizeEduOrigin(school.origin) == profile.origin,
        )) {
      return const SchoolCheckResult(errors: {'address': '这所学校已经在列表里'});
    }
    return checked;
  }

  Future<SchoolAddResult> addCustom(
    String adapterId,
    String name,
    String address,
  ) => _lock.synchronized(() async {
    if (!_loaded) return const SchoolAddResult(error: '学校列表尚未加载');
    final checked = check(adapterId, name, address);
    final profile = checked.normalized;
    if (profile == null) return SchoolAddResult(errors: checked.errors);
    if (_state.custom.length >= customSchoolLimit) {
      return const SchoolAddResult(error: '自己添加的学校已达到20所上限');
    }
    if (!await _save(
      EduSchoolMemoryState(
        custom: List.unmodifiable([..._state.custom, profile]),
        lastSelectedSchoolId: _state.lastSelectedSchoolId,
      ),
    )) {
      return const SchoolAddResult(error: '学校配置未能保存，请重试');
    }
    return SchoolAddResult(entry: byId(profile.id));
  });

  // [人工决策-2026-12-24 17:20:00] 允许在用的自填学校改址。新来源重新登录，
  // 按规范化地址生成新学校 ID，旧账号库、凭据和绑定均留在旧来源。
  Future<SchoolAddResult> updateCustomAddress(
    String id,
    String address,
  ) => _lock.synchronized(() async {
    if (!_loaded) return const SchoolAddResult(error: '学校列表尚未加载');
    final entry = byId(id);
    if (entry == null) return const SchoolAddResult(error: '找不到这所学校');
    if (!entry.isCustom) return const SchoolAddResult(error: '只能修改自己添加的学校');
    final checked = check(
      entry.profile.adapterId,
      entry.profile.name,
      address,
      editingId: id,
    );
    final profile = checked.normalized;
    if (profile == null) return SchoolAddResult(errors: checked.errors);
    if (profile.id == id) return SchoolAddResult(entry: entry);
    if (!await _save(
      EduSchoolMemoryState(
        custom: List.unmodifiable(
          _state.custom.map((school) => school.id == id ? profile : school),
        ),
        lastSelectedSchoolId: _state.lastSelectedSchoolId == id
            ? profile.id
            : _state.lastSelectedSchoolId,
      ),
    )) {
      return const SchoolAddResult(error: '学校配置未能保存，请重试');
    }
    return SchoolAddResult(entry: byId(profile.id));
  });

  // [人工决策-2026-12-02 21:56:38] P2审查R2：删除与绑定互斥；先删除的登录不落库，先绑定的学校不能删。
  // 组合根给删除和账号激活同一把锁；后台与前台另由HeadlessClaim保证只有一份引擎持有账号库。
  Future<T> withSchoolBinding<T>(
    SchoolProfile school,
    Future<T> Function() action,
  ) => _lock.synchronized(() async {
    final current = byId(school.id)?.profile;
    if (!_loaded ||
        byId(school.id)?.availability != EduSchoolAvailability.available ||
        current == null ||
        current.adapterId != school.adapterId ||
        normalizeEduOrigin(current.origin) !=
            normalizeEduOrigin(school.origin)) {
      throw const EduAdapterException(EduFailure.unavailable, '学校已变更或不可用，请重新选择');
    }
    final distribution = plugins?.distribution;
    if (school.id.startsWith('catalog:') && distribution != null) {
      final listed = distribution.catalog?.schools
          .where((s) => s.profile.id == school.id)
          .firstOrNull;
      if (listed != null) await distribution.retain(listed);
    }
    return action();
  });

  Future<SchoolRemoveResult> removeCustom(
    String id,
  ) => _lock.synchronized(() async {
    if (!_loaded) return const SchoolRemoveResult(error: '学校列表尚未加载');
    final entry = byId(id);
    if (entry == null) return const SchoolRemoveResult(error: '找不到这所学校');
    if (!entry.isCustom) return const SchoolRemoveResult(error: '内置学校不能删除');
    final int count;
    try {
      count = await bindingCount(id);
    } catch (error, stack) {
      campusLog(
        '[EduSchools] action=check_usage errorType=${error.runtimeType}\n$stack',
      );
      return const SchoolRemoveResult(error: '无法核对使用中的账号，请重试');
    }
    if (count > 0) {
      return SchoolRemoveResult(
        accountsUsing: count,
        error: '有$count个账号在用，不能删除',
      );
    }
    if (!await _save(
      EduSchoolMemoryState(
        custom: List.unmodifiable(
          _state.custom.where((profile) => profile.id != id),
        ),
        lastSelectedSchoolId: _state.lastSelectedSchoolId == id
            ? null
            : _state.lastSelectedSchoolId,
      ),
    )) {
      return const SchoolRemoveResult(error: '学校配置未能保存，请重试');
    }
    return const SchoolRemoveResult(removed: true);
  });

  Future<String?> rememberLoginSchool(String id) =>
      _lock.synchronized(() async {
        if (!_loaded) return '学校列表尚未加载';
        if (byId(id) == null) return '找不到这所学校';
        if (_state.lastSelectedSchoolId == id) return null;
        return await _save(
              EduSchoolMemoryState(
                custom: _state.custom,
                lastSelectedSchoolId: id,
              ),
            )
            ? null
            : '学校配置未能保存，请重试';
      });

  Future<bool> _save(EduSchoolMemoryState state) async {
    try {
      await memory.save(state);
      _state = state;
      notifyListeners();
      return true;
    } catch (error, stack) {
      campusLog(
        '[EduSchools] action=save errorType=${error.runtimeType}\n$stack',
      );
      return false;
    }
  }
}

class EduAccountAdapterInfo {
  const EduAccountAdapterInfo({
    required this.school,
    required this.adapterName,
    required this.binding,
    required this.source,
    required this.review,
    required this.alternatives,
    required this.canRollback,
  });
  final SchoolProfile school;
  final String adapterName;
  final AccountAdapterBinding binding;
  final EduPluginSource? source;
  final EduSchoolReview? review;
  final List<EduSchoolEntry> alternatives;
  final bool canRollback;
}
