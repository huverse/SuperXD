import 'package:flutter/widgets.dart';

import 'package:superxd/application/campus_reminders.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/page/evaluation_page.dart';
import 'package:superxd/page/grades_page.dart';
import 'package:superxd/page/schedule_page.dart';
import 'package:superxd/social/social_service.dart';
import 'package:superxd/theme/campus_icons.dart';

// 学业页面共用的接线（路由给）：当前账号的网关、代次核对与会话失效、回今天页同步、去登录，以及课前提醒与私信。
// [人工决策-2026-12-05 14:02:06] 课表与成绩的视图状态（所看范围/日期/月周、学年/模式/筛选/排序）只随当前会话代次保存在内存里：
// 同一会话内返回再进入首帧即原位还原，切换或退出账号时随新路由代次新建 AcademicHost 自动丢弃（不跨账号保留，见 [人工决策-2026-09-24 20:40:27]）。
class AcademicHost {
  AcademicHost({
    required this.gateway,
    required this.isAccountCurrent,
    required this.onSessionExpired,
    required this.requestSync,
    required this.requestLogin,
    this.reminders,
    this.social,
    ScheduleViewMemory? scheduleMemory,
    GradesViewMemory? gradesMemory,
  }) : scheduleMemory = scheduleMemory ?? ScheduleViewMemory(),
       gradesMemory = gradesMemory ?? GradesViewMemory();
  final CampusGateway gateway;
  final bool Function() isAccountCurrent;
  final Future<void> Function() onSessionExpired;
  // 回到今天页打开同步范围（year 是要同步的学年，为空按今天页默认）。
  final void Function(String? year) requestSync;
  final VoidCallback requestLogin;
  final CampusReminders? reminders;
  final SocialService? social;
  final ScheduleViewMemory scheduleMemory;
  final GradesViewMemory gradesMemory;
}

// 学业功能登记（[人工决策-2026-11-16 17:26:21] 学业功能注册表，用户选定架构推荐方案）：学业页的入口与路由都从这里生成（同百宝箱的 toolboxCatalog），
// 加一项教务数据的页面只在这里登记一次，不用再改学业页与 router.dart；这类数据怎么同步登记在 application/campus_sync.dart 的 campusSyncSteps。
// id 就是路径（/schedule、/grades、/evaluation），发出后不改（同步记录的「查看课表」等按路径打开）。
class AcademicFeature {
  const AcademicFeature({required this.id, required this.title, required this.icon, required this.builder, this.visible});
  final String id, title;
  final IconData icon;
  final Widget Function(BuildContext context, AcademicHost host) builder;
  final bool Function(CampusGateway gateway)? visible;
  String get path => '/$id';
  bool isVisible(CampusGateway gateway) => visible?.call(gateway) ?? true;
}

final academicFeatures = <AcademicFeature>[
  AcademicFeature(id: 'schedule', title: '课表', icon: CampusIcons.todaySelected, builder: (context, host) => SchedulePage(gateway: host.gateway, reminders: host.reminders, social: host.social, onSync: host.requestSync, memory: host.scheduleMemory)),
  AcademicFeature(id: 'grades', title: '成绩', icon: CampusIcons.grades, builder: (context, host) => GradesPage(gateway: host.gateway, isAccountCurrent: host.isAccountCurrent, onLoginRequired: host.requestLogin, memory: host.gradesMemory)),
  AcademicFeature(
    id: 'evaluation',
    title: '教学评价',
    icon: CampusIcons.evaluation,
    visible: (gateway) => gateway.canEvaluate,
    builder: (context, host) => EvaluationPage(gateway: host.gateway, isAccountCurrent: host.isAccountCurrent, onSessionExpired: host.onSessionExpired),
  ),
];
