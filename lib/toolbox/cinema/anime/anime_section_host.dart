import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/toolbox_mode_strip.dart';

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

/// 五栏顶栏下始终保留正文。无痕要等偏好保存，下载筛选只在本次动漫会话生效。
class AnimeModeStrip extends StatefulWidget {
  const AnimeModeStrip({super.key, required this.service, required this.child});

  final AnimeService service;
  final Widget child;

  @override
  State<AnimeModeStrip> createState() => _AnimeModeStripState();
}

class _AnimeModeStripState extends State<AnimeModeStrip> {
  bool _saving = false;

  @override
  void didUpdateWidget(AnimeModeStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) _saving = false;
  }

  Future<void> _closeIncognito() async {
    final service = widget.service;
    if (_saving || service.busy || !service.settings.incognito) return;
    final generation = service.dataGeneration;
    setState(() => _saving = true);
    final saved = await service.setIncognito(false);
    if (!mounted || widget.service != service) return;
    setState(() => _saving = false);
    if (!saved && generation == service.dataGeneration) showCampusToast(context, '关闭无痕模式失败');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.service,
    child: widget.child,
    builder: (context, child) => ToolboxModeStrip(
      keyPrefix: 'anime-mode',
      incognito: widget.service.settings.incognito,
      downloadedOnly: widget.service.onlyDownloaded,
      closingIncognito: _saving,
      onCloseIncognito: _closeIncognito,
      onCloseDownloaded: () => widget.service.setOnlyDownloaded(false),
      child: child!,
    ),
  );
}
