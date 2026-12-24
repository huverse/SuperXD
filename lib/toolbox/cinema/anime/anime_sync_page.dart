import 'package:flutter/material.dart';

import 'package:superxd/theme/animated_branches.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav.dart';

class AnimeSyncPage extends StatefulWidget {
  const AnimeSyncPage({super.key, required this.service, this.initialTab = AnimeSyncTab.bangumi});

  final AnimeService service;
  final AnimeSyncTab initialTab;

  @override
  State<AnimeSyncPage> createState() => _AnimeSyncPageState();
}

class _AnimeSyncPageState extends State<AnimeSyncPage> {
  late AnimeSyncTab _tab = widget.initialTab;
  bool _busy = false;
  bool _reading = false;
  late bool _visitedDav = widget.initialTab == AnimeSyncTab.webDav;
  int _trackerGeneration = 0;
  late int _beforeDav;

  @override
  void initState() {
    super.initState();
    _beforeDav = widget.service.followRevision;
  }

  void _select(AnimeSyncTab tab) {
    if (_busy || _reading || tab == _tab) return;
    FocusScope.of(context).unfocus();
    setState(() {
      if (tab == AnimeSyncTab.webDav) {
        _beforeDav = widget.service.followRevision;
      } else if (_beforeDav != widget.service.followRevision) {
        // WebDAV 可能改变本机追番、无痕和历史，不能保留另一份已经过期的预览。
        _trackerGeneration++;
      }
      _tab = tab;
      _visitedDav = true;
    });
  }

  void _setBusy(bool value) {
    if (mounted && _busy != value) setState(() => _busy = value);
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    // 允许离开只读预览。已确认的写入等待收尾，避免返回设置清空后旧进度再落库。
    canPop: !_busy,
    onPopInvokedWithResult: (popped, _) {
      if (!popped && _busy) showCampusToast(context, '请等本次操作完成后再返回');
    },
    child: _body(),
  );

  Widget _body() => Scaffold(
    appBar: AppBar(title: const Text('动漫同步')),
    body: SafeArea(
      bottom: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                child: CampusSegmented<AnimeSyncTab>(
                  values: AnimeSyncTab.values,
                  label: (tab) => tab == AnimeSyncTab.bangumi ? 'Bangumi' : 'WebDAV',
                  selected: _tab,
                  onSelected: _busy || _reading ? null : _select,
                ),
              ),
              Expanded(
                child: AnimatedBranches(
                  index: _tab.index,
                  children: [
                    ExcludeFocus(
                      excluding: _tab != AnimeSyncTab.bangumi,
                      child: AnimeBangumiPanel(
                        key: ValueKey(_trackerGeneration),
                        service: widget.service,
                        onBusy: _setBusy,
                        onRead: (value) => setState(() => _reading = value),
                      ),
                    ),
                    if (_visitedDav)
                      ExcludeFocus(
                        excluding: _tab != AnimeSyncTab.webDav,
                        child: AnimeWebDavPanel(service: widget.service, onBusy: _setBusy),
                      )
                    else
                      const SizedBox.shrink(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
