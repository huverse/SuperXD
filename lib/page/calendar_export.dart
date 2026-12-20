import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/course_occurrence.dart';
import 'package:superxd/domain/ical.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/week.dart';
import 'package:superxd/page/schedule_calendar.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';

// 把一份日历文件交给日历应用；测试注入假实现。
typedef CalendarOpener = Future<void> Function(String fileName, String content);

const _channel = MethodChannel('superxd/calendar_export');

// 写进缓存下的固定文件夹，由原生侧以“打开”交给日历应用导入（日历的导入入口不接分享），没有可导入的应用时退回系统分享。
// 接收方可能延迟读取。只清理上一份日历，不动同一只读授权根内的图片子目录。
Future<File> _writeCalendarFile(String fileName, String content) async {
  final folder = Directory(path.join((await getTemporaryDirectory()).path, 'calendar_export'));
  if (await FileSystemEntity.isLink(folder.path)) throw const FileSystemException('导出目录异常');
  await folder.create(recursive: true);
  await for (final entry in folder.list(followLinks: false)) {
    if (entry is File && entry.path.endsWith('.ics')) await entry.delete();
  }
  final file = File(path.join(folder.path, fileName));
  await file.create(exclusive: true);
  await file.writeAsString(content, flush: true);
  return file;
}

Future<void> openCalendarFile(String fileName, String content) async {
  final file = await _writeCalendarFile(fileName, content);
  final target = await _channel.invokeMethod<String>('open', {'path': file.path});
  campusLog('[CalendarExport] action=open target=$target');
}

// 只在用户主动选「分享日历文件」之后挂载，普通日历导入不注册。
Future<void> shareCalendarFile(BuildContext context, String fileName, String content) async {
  final file = await _writeCalendarFile(fileName, content);
  if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) return;
  const mime = 'text/calendar';
  const title = 'SuperXD 课表';
  await showCampusSheet<void>(
    context: context,
    builder: (context) => CampusKnockShareScope(
      payloadKey: file.path,
      onActivate: () => CampusOhosShare.setKnockFile(title: title, path: file.path, mimeType: mime),
      child: CampusSheetPanel(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(fileName, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: CampusGap.medium),
        const Text('文件含课程、教师和上课地点。支持碰一碰或隔空传送。'),
        const SizedBox(height: CampusGap.large),
        FilledButton.icon(
          icon: const CampusIcon(CampusIcons.share),
          label: const Text('系统分享'),
          onPressed: () async {
            final ok = await CampusOhosShare.shareFile(title: title, path: file.path, mimeType: mime);
            if (!ok && context.mounted) showCampusToast(context, '系统分享未完成');
          },
        ),
      ])),
    ),
  );
}

// 导出一个学期的全部上课时段为 .ics 并交给日历。缺开学日、缺作息或没有可导出的时段时说明原因，不导出。
// 作息里找不到的节次不猜时刻；交出后用户已在日历应用里，所以导出前先说明有几个时段不会导出、由用户决定是否继续。
Future<void> exportTermCalendar(BuildContext context, {
  required TermRef term,
  required String? termStartDate,
  required List<BellPeriod> bells,
  required List<CourseRecord> courses,
  required CalendarOpener open,
}) async {
  final result = await _prepareCalendar(context, termStartDate, bells, courses);
  if (result == null || !context.mounted) return;
  await _openIcal(context, term, result, open);
}

Future<CourseOccurrences?> _prepareCalendar(BuildContext context, String? termStartDate,
    List<BellPeriod> bells, List<CourseRecord> courses, {bool writing = false}) async {
  Future<CourseOccurrences?> notice(String text) async {
    if (context.mounted) await showCampusNotice(context, text);
    return null;
  }

  if (termStartDate == null || termStartDate.isEmpty) return notice('请先设置开学日。');
  if (courses.isEmpty) return notice('这个学期没有课程。');
  final result = courseOccurrences(
    courses: courses,
    termStartDate: termStartDate,
    bells: bells,
    from: weekRange(termStartDate, 1).start,
    to: weekRange(termStartDate, maxCourseWeek(courses)).end,
  );
  final action = writing ? '写入' : '导出';
  // 全部节次都匹配不上也会返回 bells。写入时区分这两种情况，文件导出沿用原提示。
  if (result.gap == OccurrenceGap.bells && (!writing || bells.isEmpty)) {
    return notice('缺少作息时间，同步作息后才能$action。');
  }
  if (result.items.isEmpty) return notice('课程节次都不在作息时间里，无法$action。');
  if (result.items.length > icalEventLimit) return notice('上课次数超过 $icalEventLimit 次，无法$action。');
  if (result.unresolved > 0) {
    final proceed = await showCampusConfirm(context, title: '部分时段不会$action', message: '有 ${result.unresolved} 个时段的节次不在作息时间里，无法确定上课时间。', action: '继续$action');
    if (!proceed || !context.mounted) return null;
  }
  return result;
}

Future<void> _openIcal(BuildContext context, TermRef term, CourseOccurrences result, CalendarOpener open) async {
  final label = term.label.isEmpty ? term.key : term.label;
  final fileName = 'SuperXD_课表_${label.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_')}.ics';
  try {
    await open(fileName, buildIcal(term: term, occurrences: result.items, stamp: DateTime.now()));
  } catch (error, stack) {
    campusLog('[CalendarExport] action=open errorType=${error.runtimeType}\n$stack');
    if (context.mounted) await showCampusNotice(context, '无法打开日历，请稍后再试。');
    return;
  }
  campusLog('[CalendarExport] action=export events=${result.items.length} unresolved=${result.unresolved}');
}

class OhosCalendarSyncResult {
  const OhosCalendarSyncResult({required this.ok, this.written = 0, this.removed = 0, this.permissionDenied = false});

  final bool ok;
  final int written;
  final int removed;
  final bool permissionDenied;
}

typedef OhosCalendarSyncer = Future<OhosCalendarSyncResult> Function(Map<String, Object> arguments);

Future<OhosCalendarSyncResult> _syncCalendar(Map<String, Object> arguments) async {
  final reply = await _channel.invokeMapMethod<String, Object?>('syncTerm', arguments);
  return OhosCalendarSyncResult(
    ok: reply?['ok'] == true,
    written: reply?['written'] as int? ?? 0,
    removed: reply?['removed'] as int? ?? 0,
    permissionDenied: reply?['reason'] == 'permission_denied',
  );
}

Future<void> syncTermToOhosCalendar(BuildContext context, {
  required TermRef term,
  required String? termStartDate,
  required List<BellPeriod> bells,
  required List<CourseRecord> courses,
  int reminderMinutes = 15,
  OhosCalendarSyncer? sync,
  CalendarOpener? fallbackOpen,
}) async {
  final result = await _prepareCalendar(context, termStartDate, bells, courses, writing: true);
  if (result == null || !context.mounted || termStartDate == null) return;
  final events = [
    for (final item in result.items) {
      'title': item.course.courseName,
      'location': item.meeting.place,
      'description': [
        if (item.course.teacherName.isNotEmpty) '教师：${item.course.teacherName}',
        '第${weekIndex(termStartDate, item.date)}周',
        item.periods,
      ].join(' · '),
      // courseOccurrences 已经用 campusMoment 按校园时区换算成 UTC 绝对时刻。
      'startTime': item.start.millisecondsSinceEpoch,
      'endTime': item.end.millisecondsSinceEpoch,
    },
  ];
  OhosCalendarSyncResult response;
  try {
    response = await showCampusWaiting(context, label: '正在写入系统日历', operation: () => (sync ?? _syncCalendar)({
      'termKey': term.key,
      'termLabel': term.label,
      'reminderMinutes': reminderMinutes,
      'events': events,
    }));
  } catch (error, stack) {
    campusLog('[CalendarExport] action=sync errorType=${error.runtimeType}\n$stack');
    response = const OhosCalendarSyncResult(ok: false);
  }
  if (!context.mounted) return;
  if (response.ok) {
    final reminder = reminderMinutes > 0 ? '，课前 $reminderMinutes 分钟提醒' : '';
    showCampusToast(context, '已写入系统日历（${response.written} 节$reminder）');
    return;
  }
  final export = await showCampusConfirm(context,
    title: response.permissionDenied ? '未获日历权限' : '写入系统日历未完成',
    message: response.permissionDenied ? '可以导出日历文件，手动导入课程。' : '日程可能不完整。请重新写入，或导出日历文件。',
    action: '导出 .ics 文件',
  );
  if (export && context.mounted) await _openIcal(context, term, result, fallbackOpen ?? openCalendarFile);
}
