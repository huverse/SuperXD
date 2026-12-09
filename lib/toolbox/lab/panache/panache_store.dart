import 'dart:convert';
import 'dart:io';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/lab/panache/panache_models.dart';

class PanacheWorkspaceState {
  const PanacheWorkspaceState({
    this.draft = '',
    this.settings = const PanacheSettings(),
    this.presets = const [],
  });

  final String draft;
  final PanacheSettings settings;
  final List<PanacheNamedPreset> presets;

  PanacheWorkspaceState copyWith({
    String? draft,
    PanacheSettings? settings,
    List<PanacheNamedPreset>? presets,
  }) => PanacheWorkspaceState(
    draft: draft ?? this.draft,
    settings: settings ?? this.settings,
    presets: presets ?? this.presets,
  );
}

// 本机工作台状态（草稿文本、当前排版参数与最多 20 组命名预设）：
// 存在 toolbox/panache_state.json（已排除出云备份与换机迁移），原子写回，坏文件当空状态。
abstract interface class PanacheStore {
  Future<PanacheWorkspaceState> load();
  Future<void> save(PanacheWorkspaceState state);
  Future<void> clear();
}

String encodePanacheWorkspace(PanacheWorkspaceState state) {
  final boundedDraft = state.draft.length > panacheMaxTextChars
      ? state.draft.substring(0, panacheMaxTextChars)
      : state.draft;
  return jsonEncode({
    'draft': boundedDraft,
    'settings': state.settings.toJson(),
    'presets': [for (final preset in state.presets.take(panachePresetLimit)) preset.toJson()],
  });
}

PanacheWorkspaceState decodePanacheWorkspace(String? raw) {
  const empty = PanacheWorkspaceState();
  if (raw == null || raw.isEmpty) return empty;
  try {
    final json = jsonDecode(raw);
    if (json is! Map) return empty;
    final draft = json['draft'] is String ? json['draft'] as String : '';
    final presets = <PanacheNamedPreset>[];
    if (json['presets'] is List) {
      for (final item in json['presets'] as List) {
        final parsed = PanacheNamedPreset.fromJson(item);
        if (parsed != null) presets.add(parsed);
        if (presets.length >= panachePresetLimit) break;
      }
    }
    return PanacheWorkspaceState(
      draft: draft.length > panacheMaxTextChars ? draft.substring(0, panacheMaxTextChars) : draft,
      settings: PanacheSettings.fromJson(json['settings']),
      presets: presets,
    );
  } on FormatException catch (error, stack) {
    campusLog('[Panache] action=read_store errorType=${error.runtimeType}\n$stack');
    return empty;
  }
}

class FilePanacheStore implements PanacheStore {
  FilePanacheStore(this._file);
  final File _file;

  @override
  Future<PanacheWorkspaceState> load() async {
    if (!await _file.exists()) return const PanacheWorkspaceState();
    try {
      return decodePanacheWorkspace(await _file.readAsString());
    } on FileSystemException catch (error, stack) {
      campusLog('[Panache] action=load_store errorType=${error.runtimeType}\n$stack');
      return const PanacheWorkspaceState();
    }
  }

  @override
  Future<void> save(PanacheWorkspaceState state) async {
    await _file.parent.create(recursive: true);
    final temp = File('${_file.path}.tmp');
    await temp.writeAsString(encodePanacheWorkspace(state));
    await temp.rename(_file.path);
  }

  @override
  Future<void> clear() async {
    for (final file in [_file, File('${_file.path}.tmp')]) {
      if (await file.exists()) await file.delete();
    }
  }
}

class MemoryPanacheStore implements PanacheStore {
  String? raw;

  @override
  Future<PanacheWorkspaceState> load() async => decodePanacheWorkspace(raw);

  @override
  Future<void> save(PanacheWorkspaceState state) async => raw = encodePanacheWorkspace(state);

  @override
  Future<void> clear() async => raw = null;
}
