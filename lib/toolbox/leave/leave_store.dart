import 'dart:convert';
import 'dart:io';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/leave/leave_models.dart';

class LeaveStateData {
  const LeaveStateData({
    this.settings = const LeaveSettings(),
    this.history = const [],
    this.cachedProfile = const LeaveSimulationProfile(),
  });

  final LeaveSettings settings;
  final List<LeaveHistoryRecord> history;
  final LeaveSimulationProfile cachedProfile;

  LeaveStateData copyWith({
    LeaveSettings? settings,
    List<LeaveHistoryRecord>? history,
    LeaveSimulationProfile? cachedProfile,
  }) => LeaveStateData(
    settings: settings ?? this.settings,
    history: history ?? this.history,
    cachedProfile: cachedProfile ?? this.cachedProfile,
  );
}

// 本机表单默认项与最多 30 条提交记录，存在 toolbox/leave_state.json（已排除出云备份与换机迁移）。
abstract interface class LeaveStore {
  Future<LeaveStateData> load();
  Future<void> save(LeaveStateData data);
  Future<void> destroy();
}

String encodeLeaveState(LeaveStateData data) => jsonEncode({
  'settings': data.settings.toJson(),
  'history': [for (final item in data.history.take(leaveHistoryLimit)) item.toJson()],
  'cachedProfile': data.cachedProfile.toJson(),
});

LeaveStateData decodeLeaveState(String? raw) {
  const empty = LeaveStateData();
  if (raw == null || raw.isEmpty) return empty;
  try {
    final json = jsonDecode(raw);
    if (json is! Map) return empty;
    final history = <LeaveHistoryRecord>[];
    if (json['history'] is List) {
      for (final item in json['history'] as List) {
        final parsed = LeaveHistoryRecord.fromJson(item);
        if (parsed != null) history.add(parsed);
        if (history.length >= leaveHistoryLimit) break;
      }
    }
    return LeaveStateData(
      settings: LeaveSettings.fromJson(json['settings']),
      history: history,
      cachedProfile: LeaveSimulationProfile.fromJson(json['cachedProfile']),
    );
  } on FormatException catch (error, stack) {
    campusLog('[Leave] action=decode_store errorType=${error.runtimeType}\n$stack');
    return empty;
  }
}

class FileLeaveStore implements LeaveStore {
  FileLeaveStore(this._file);
  final File _file;

  @override
  Future<LeaveStateData> load() async {
    if (!await _file.exists()) return const LeaveStateData();
    try {
      return decodeLeaveState(await _file.readAsString());
    } on FileSystemException catch (error, stack) {
      campusLog('[Leave] action=load_store errorType=${error.runtimeType}\n$stack');
      return const LeaveStateData();
    }
  }

  @override
  Future<void> save(LeaveStateData data) async {
    await _file.parent.create(recursive: true);
    final temp = File('${_file.path}.tmp');
    await temp.writeAsString(encodeLeaveState(data));
    await temp.rename(_file.path);
  }

  @override
  Future<void> destroy() async {
    for (final file in [_file, File('${_file.path}.tmp')]) {
      if (await file.exists()) await file.delete();
    }
  }
}

class MemoryLeaveStore implements LeaveStore {
  LeaveStateData data = const LeaveStateData();

  @override
  Future<LeaveStateData> load() async => data;

  @override
  Future<void> save(LeaveStateData value) async {
    data = value.copyWith(history: value.history.take(leaveHistoryLimit).toList());
  }

  @override
  Future<void> destroy() async {
    data = const LeaveStateData();
  }
}
