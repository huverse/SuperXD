import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

enum AnimeSection { discover, timeline, follow, history, more }

/// 目标页与路由共用的入口参数，页面无需反向导入路由实现。
enum AnimeDetailTab { overview, episodes, reviews, characters, relations, staff }

enum AnimeExtensionsTab { installed, repositories, rules }

enum AnimeSyncTab { bangumi, webDav }

enum AnimeSettingsSection { browse, player, picture, danmaku, downloads, network, sync, reminders, privacy }

abstract interface class AnimeSectionHost {
  /// 多选结束时传 null，恢复底栏。
  void setReplacement(Widget? bar);
  void select(AnimeSection section);
  VoidCallback get switchToNormal;
  ValueListenable<bool> get onlyDownloaded;
  void setOnlyDownloaded(bool value);
}

abstract interface class AnimeSectionHandle {
  /// 先退多选，再退原地搜索。没有消费返回时交还给壳。
  bool handleBack();
  void scrollToTop();
}
