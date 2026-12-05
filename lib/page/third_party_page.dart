import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/page/licenses_page.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_transitions.dart';

List<String>? _cachedNoticeBlocks;

List<String> _splitNoticeBlocks(String text) {
  final blocks = <String>[];
  final majorSections = text.split(RegExp(r'\n{2,}(?=[一二三四五六七八九十]+、)'));
  for (final section in majorSections) {
    final trimmed = section.trimRight();
    if (trimmed.isEmpty) continue;
    // 第七节「许可证全文」占全篇逾七成篇幅（Apache 2.0、Mulan PSL v2 等英文全文），再按空行拆成小段懒加载。
    if (trimmed.startsWith('七、')) {
      for (final paragraph in trimmed.split(RegExp(r'\n{2,}'))) {
        final piece = paragraph.trimRight();
        if (piece.isNotEmpty) blocks.add(piece);
      }
    } else {
      blocks.add(trimmed);
    }
  }
  return List<String>.unmodifiable(blocks);
}

class ThirdPartyPage extends StatefulWidget {
  const ThirdPartyPage({super.key});
  @override
  State<ThirdPartyPage> createState() => _ThirdPartyPageState();
}

class _ThirdPartyPageState extends State<ThirdPartyPage> {
  late final Future<List<String>> _blocks = _cachedNoticeBlocks != null
      ? SynchronousFuture<List<String>>(_cachedNoticeBlocks!)
      : rootBundle.loadString('assets/third_party_notices.txt').then((raw) => _cachedNoticeBlocks = _splitNoticeBlocks(raw));
  ModalRoute<dynamic>? _route;
  Animation<double>? _routeAnimation;
  bool _transitionSettled = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of<dynamic>(context);
    final animation = route?.animation;
    if (route == _route && animation == _routeAnimation) return;
    _routeAnimation?.removeStatusListener(_onRouteStatus);
    _route = route;
    _routeAnimation = animation;
    final entering = route != null && !route.isFirst && (route.offstage || (animation != null && !animation.isCompleted));
    _transitionSettled = !entering;
    if (entering) animation?.addStatusListener(_onRouteStatus);
  }

  void _onRouteStatus(AnimationStatus status) {
    final route = _route;
    if (!_transitionSettled && route != null && !route.offstage && status == AnimationStatus.completed && mounted) {
      setState(() => _transitionSettled = true);
    }
  }

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_onRouteStatus);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        tooltip: '返回',
        onPressed: () => Navigator.pop(context),
        icon: const CampusIcon(CampusIcons.back),
      ),
      title: const Text('开源许可'),
    ),
    body: CampusScrollFade(child: SafeArea(
      bottom: false,
      child: FutureBuilder<List<String>>(
        future: _blocks,
        initialData: _cachedNoticeBlocks,
        builder: (context, snapshot) {
          if (snapshot.hasError) return const Center(child: Text('声明资源读取失败'));
          final blocks = snapshot.data;
          if (blocks == null) {
            return const Center(child: CampusLoading(label: '正在读取开源许可'));
          }
          // 按段落块交给 SelectionArea + ListView.builder 按需渲染轻量 Text，避免 25KB 全文塞进单个 SelectableText 造成进页与滚动光栅卡顿。
          return SelectionArea(
            child: ListView.builder(
              addRepaintBoundaries: false,
              scrollCacheExtent: ScrollCacheExtent.pixels(_transitionSettled ? 250 : 0),
              padding: campusScrollPadding(context, const EdgeInsets.all(16)),
              itemCount: blocks.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: OutlinedButton.icon(
                        onPressed: () => Navigator.push(context, CampusPageRoute<void>(name: 'CampusLicensesPage', builder: (context) => const CampusLicensesPage())),
                        icon: const CampusIcon(CampusIcons.info),
                        label: const Text('全部依赖许可'),
                      ),
                    ),
                  );
                }
                return Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Text(
                    blocks[index - 1],
                    style: const TextStyle(fontSize: 14, height: 1.6),
                  ),
                );
              },
            ),
          );
        },
      ),
    )),
  );
}
