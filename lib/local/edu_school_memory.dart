import 'dart:convert';
import 'dart:io';

import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/school_profile.dart';

// 自填学校和最近选校属于设备配置，保留在备份中；数量和文件大小都有上限。
const eduSchoolFileLimit = 128 * 1024;

class FileEduSchoolMemory implements EduSchoolMemory {
  FileEduSchoolMemory._(this._file, this._state);
  final File _file;
  EduSchoolMemoryState _state;
  final _saveLock = Lock();

  static Future<FileEduSchoolMemory> open(File file) async {
    var state = const EduSchoolMemoryState();
    try {
      if (await file.exists()) {
        final bytes = <int>[];
        await for (final chunk in file.openRead()) {
          if (bytes.length + chunk.length > eduSchoolFileLimit) {
            throw const FormatException('school file limit');
          }
          bytes.addAll(chunk);
        }
        final decoded = jsonDecode(utf8.decode(bytes));
        if (decoded is! Map ||
            decoded['version'] != 1 ||
            decoded['custom'] is! List) {
          throw const FormatException('invalid school file');
        }
        final schools = <SchoolProfile>[];
        final ids = <String>{};
        for (final value in decoded['custom'] as List) {
          final school = _readSchool(value);
          if (school == null ||
              schools.length >= customSchoolLimit ||
              !ids.add(school.id)) {
            campusLog('[EduSchools] action=read_item errorType=INVALID_SCHOOL');
          } else {
            schools.add(school);
          }
        }
        final selected = decoded['lastSelectedSchoolId'];
        state = EduSchoolMemoryState(
          custom: List.unmodifiable(schools),
          lastSelectedSchoolId: selected is String && selected.length <= 105
              ? selected
              : null,
        );
      }
    } catch (error, stack) {
      campusLog(
        '[EduSchools] action=read errorType=${error.runtimeType}\n$stack',
      );
    }
    return FileEduSchoolMemory._(file, state);
  }

  static SchoolProfile? _readSchool(Object? value) {
    if (value is! Map ||
        value['id'] is! String ||
        value['name'] is! String ||
        value['adapterId'] is! String ||
        value['origin'] is! String) {
      return null;
    }
    final checked = checkCustomSchool(
      value['adapterId'] as String,
      value['name'] as String,
      value['origin'] as String,
      systems: [
        ?storedSchoolSystem(value['adapterId'] as String),
      ],
    );
    final school = checked.normalized;
    return school != null && school.id == value['id'] ? school : null;
  }

  @override
  Future<EduSchoolMemoryState> load() async => _state;

  @override
  Future<void> save(EduSchoolMemoryState state) =>
      _saveLock.synchronized(() async {
        if (state.custom.length > customSchoolLimit) {
          throw ArgumentError('school count limit');
        }
        final snapshot = EduSchoolMemoryState(
          custom: List.unmodifiable(state.custom),
          lastSelectedSchoolId: state.lastSelectedSchoolId,
        );
        final bytes = utf8.encode(
          jsonEncode({
            'version': 1,
            'custom': [
              for (final school in snapshot.custom)
                {
                  'id': school.id,
                  'name': school.name,
                  'adapterId': school.adapterId,
                  'origin': school.origin,
                },
            ],
            'lastSelectedSchoolId': snapshot.lastSelectedSchoolId,
          }),
        );
        if (bytes.length > eduSchoolFileLimit) {
          throw ArgumentError('school file limit');
        }
        await _file.parent.create(recursive: true);
        final temporary = File('${_file.path}.tmp');
        await temporary.writeAsBytes(bytes, flush: true);
        await temporary.rename(_file.path);
        _state = snapshot;
      });
}
