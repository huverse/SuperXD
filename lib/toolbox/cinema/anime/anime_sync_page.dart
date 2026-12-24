import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_restore_guide.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

class AnimeSyncPage extends StatefulWidget {
  const AnimeSyncPage({super.key, required this.service, this.initialTab = AnimeSyncTab.bangumi});

  final AnimeService service;
  final AnimeSyncTab initialTab;

  @override
  State<AnimeSyncPage> createState() => _AnimeSyncPageState();
}

class _AnimeSyncPageState extends State<AnimeSyncPage> {
  late AnimeSyncTab _tab = widget.initialTab;
  late final _pages = PageController(initialPage: _tab.index);
  bool _busy = false;
  bool _reading = false;
  int _trackerGeneration = 0;
  late int _beforeDav;

  @override
  void initState() {
    super.initState();
    _beforeDav = widget.service.followRevision;
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  bool get _locked => _busy || _reading || AnimeRestoreGuide.activityOf(widget.service).value;

  void _select(AnimeSyncTab tab) {
    if (_locked || tab == _tab) return;
    FocusScope.of(context).unfocus();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pages.jumpToPage(tab.index);
    } else {
      unawaited(
        _pages.animateToPage(tab.index, duration: const Duration(milliseconds: 200), curve: Curves.easeOutCubic),
      );
    }
  }

  void _changed(int index) {
    if (_locked) {
      if (index != _tab.index) _pages.jumpToPage(_tab.index);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _tab = AnimeSyncTab.values[index];
      if (_tab == AnimeSyncTab.webDav) {
        _beforeDav = widget.service.followRevision;
      } else if (_beforeDav != widget.service.followRevision) {
        // WebDAV 恢复会改变追番与历史，必须丢弃先前的 Bangumi 预览。
        _trackerGeneration++;
      }
    });
  }

  void _setBusy(bool value) {
    if (mounted && _busy != value) setState(() => _busy = value);
  }

  void _setReading(bool value) {
    if (mounted && _reading != value) setState(() => _reading = value);
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: !_busy,
    onPopInvokedWithResult: (popped, _) {
      if (!popped && _busy) showCampusToast(context, '请等本次操作完成后再返回');
    },
    child: Scaffold(
      appBar: const CampusModuleBar(title: Text('动漫同步')),
      body: SafeArea(
        bottom: false,
        child: AnimeContent(
          width: AnimeWidth.list,
          child: ValueListenableBuilder(
            valueListenable: AnimeRestoreGuide.activityOf(widget.service),
            builder: (context, hydrating, _) => Column(
              children: [
                CampusTabs<AnimeSyncTab>(
                  values: AnimeSyncTab.values,
                  label: (tab) => tab == AnimeSyncTab.bangumi ? 'Bangumi' : 'WebDAV',
                  selected: _tab,
                  controller: _pages,
                  onSelected: _select,
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, box) => Column(
                      children: [
                        ConstrainedBox(
                          constraints: BoxConstraints(maxHeight: box.maxHeight * .42),
                          child: CampusScrollFade(
                            child: SingleChildScrollView(
                              primary: false,
                              padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                              child: CampusReloadGuard(
                                loading: _busy || _reading,
                                child: AnimeRestoreGuide(service: widget.service),
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: CampusReloadGuard(
                            loading: hydrating,
                            child: CampusSlideScope(
                              listenable: _pages,
                              child: PageView(
                                controller: _pages,
                                onPageChanged: _changed,
                                physics: _locked ? const NeverScrollableScrollPhysics() : null,
                                children: [
                                _Panel(
                                  active: _tab == AnimeSyncTab.bangumi,
                                  child: AnimeBangumiPanel(
                                    key: ValueKey(_trackerGeneration),
                                    service: widget.service,
                                    onBusy: _setBusy,
                                    onRead: _setReading,
                                  ),
                                ),
                                _Panel(
                                  active: _tab == AnimeSyncTab.webDav,
                                  child: AnimeWebDavPanel(service: widget.service, onBusy: _setBusy),
                                ),
                              ],
                            ),
                          ),
                        ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// 分栏滑出后保留未提交的表单，隐藏页不能重新获取键盘焦点。
class _Panel extends StatefulWidget {
  const _Panel({required this.active, required this.child});
  final bool active;
  final Widget child;

  @override
  State<_Panel> createState() => _PanelState();
}

class _PanelState extends State<_Panel> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ExcludeFocus(excluding: !widget.active, child: widget.child);
  }
}
