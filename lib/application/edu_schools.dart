import 'package:flutter/foundation.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/application/edu_plugins.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/domain/account.dart';
import 'package:superxd/domain/edu_adapter.dart';

typedef SchoolBindingCount = Future<int> Function(String schoolId);

// [人工决策-2026-12-02 18:29:56] 自填学校仅保存在设备，地址不可修改；有账号使用时不删除。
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
    if (plugins?.enabled ?? false)
      ...plugins!.installed.map((item) => item.package.manifest.system),
  ];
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
  EduSchoolEntry get loginSchool =>
      byId(_state.lastSelectedSchoolId) ?? schools.first;
  List<SchoolProfile> get profiles =>
      List.unmodifiable(schools.map((entry) => entry.profile));

  List<EduSchoolEntry> get schools {
    EduSchoolEntry entry(SchoolProfile profile, SchoolSource source) =>
        EduSchoolEntry(
          profile: profile,
          source: source,
          unreviewed: plugins?.byId(profile.adapterId)?.unreviewed ?? false,
          system: systems.firstWhere(
            (system) => system.adapterId == profile.adapterId,
          ),
        );
    final custom =
        _state.custom
            .where(
              (profile) => systems.any(
                (system) => system.adapterId == profile.adapterId,
              ),
            )
            .map((profile) => entry(profile, SchoolSource.custom))
            .toList()
          ..sort((a, b) {
            final compared = a.profile.name.compareTo(b.profile.name);
            return compared != 0
                ? compared
                : a.profile.id.compareTo(b.profile.id);
          });
    return List.unmodifiable([
      ...builtins.map((profile) => entry(profile, SchoolSource.builtin)),
      if (plugins?.enabled ?? false)
        for (final plugin in plugins!.installed)
          ...plugin.package.manifest.schools.map(
            (profile) => entry(profile, SchoolSource.plugin),
          ),
      ...custom,
    ]);
  }

  Future<void> load() => _loading ??= _lock.synchronized(() async {
    final saved = await memory.load();
    final custom = <SchoolProfile>[];
    for (final profile in saved.custom) {
      final checked = checkCustomSchool(
        profile.adapterId,
        profile.name,
        profile.origin,
        systems: [
          ?storedSchoolSystem(profile.adapterId),
        ],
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
    return List.unmodifiable(
      schools.where(
        (entry) => [
          entry.profile.name,
          ...entry.profile.aliases,
          entry.addressHostPort,
        ].any((value) => value.toLowerCase().contains(needle)),
      ),
    );
  }

  EduSchoolEntry? byId(String? id) => id == null
      ? null
      : schools.where((entry) => entry.profile.id == id).firstOrNull;

  SchoolCheckResult check(String adapterId, String name, String address) {
    final checked = checkCustomSchool(
      adapterId,
      name,
      address,
      systems: systems,
    );
    final profile = checked.normalized;
    if (profile != null &&
        profiles.any(
          (school) =>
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

  // [人工决策-2026-12-02 21:56:38] P2审查R2：删除与绑定互斥；先删除的登录不落库，先绑定的学校不能删。
  // 组合根给删除和账号激活同一把锁；后台与前台另由HeadlessClaim保证只有一份引擎持有账号库。
  Future<T> withSchoolBinding<T>(
    SchoolProfile school,
    Future<T> Function() action,
  ) => _lock.synchronized(() async {
    final current = byId(school.id)?.profile;
    if (!_loaded ||
        current == null ||
        current.adapterId != school.adapterId ||
        normalizeEduOrigin(current.origin) !=
            normalizeEduOrigin(school.origin)) {
      throw const EduAdapterException(EduFailure.unavailable, '这所学校已被删除，请重新选择');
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
