import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_controller.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_location.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_map_page.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_models.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_store.dart';

// 收藏位置的管理弹层：在地图上添加、改名与删除（签到弹层里只管选，这里管维护）。
// [人工决策-2026-10-15 19:42:58] 用户选了补齐参考项目：这里可以主动在地图上添加收藏（取代 10-08「收藏只走签到成功后的询问」）；
// 地图用不了（安装包没带高德 Web 端 key 与安全密钥）时没有这个入口。
Future<void> showChaoxingLocationSheet(BuildContext context, {required ChaoxingController controller}) =>
    showCampusSheet<void>(context: context, builder: (context) => _ChaoxingLocationSheet(controller: controller));

class _ChaoxingLocationSheet extends StatefulWidget {
  const _ChaoxingLocationSheet({required this.controller});
  final ChaoxingController controller;
  @override
  State<_ChaoxingLocationSheet> createState() => _ChaoxingLocationSheetState();
}

class _ChaoxingLocationSheetState extends State<_ChaoxingLocationSheet> {
  bool _working = false;

  Future<void> _rename(ChaoxingSavedLocation saved) async {
    final controller = TextEditingController(text: saved.label);
    final label = await showCampusDialog<String>(
      context: context,
      builder: (dialog) => CampusGlassDialog(
        title: const Text('改收藏名'),
        content: TextField(controller: controller, autofocus: true, decoration: const InputDecoration(labelText: '名字')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialog, controller.text.trim()), child: const Text('保存')),
        ],
      ),
    );
    controller.dispose();
    if (label == null || label.isEmpty || label == saved.label || !mounted) return;
    await _run(() => widget.controller.renameLocation(saved.id, label), '改名没完成，请重试');
  }

  Future<void> _remove(ChaoxingSavedLocation saved) async {
    final agreed = await showCampusConfirm(
      context,
      title: '删除这个收藏位置？',
      message: '只删本机的收藏，不影响签到。',
      action: '删除',
      destructive: true,
    );
    if (!agreed || !mounted) return;
    await _run(() => widget.controller.forgetLocation(saved.id), '删除没完成，请重试');
  }

  Future<void> _menu(BuildContext anchor, ChaoxingSavedLocation saved) async {
    final action = await showCampusMenu<String>(anchor, items: const [
      CampusMenuItem(value: 'rename', label: '改名', icon: CampusIcons.edit),
      CampusMenuItem(value: 'remove', label: '删除', icon: CampusIcons.delete, destructive: true),
    ]);
    if (!mounted) return;
    if (action == 'rename') await _rename(saved);
    if (action == 'remove') await _remove(saved);
  }

  // 全屏地图选点并起名，从最近的收藏处开始（没有收藏时是全国视角，点「定位到我」）。
  Future<void> _add() async {
    final ChaoxingLocation? picked;
    try {
      picked = await openChaoxingMapPicker(context, initial: widget.controller.locations.firstOrNull?.location, favorite: true);
    } catch (error, stack) {
      campusLog('[Chaoxing] action=add_location_map errorType=${error.runtimeType}\n$stack');
      if (mounted) await showCampusNotice(context, '地图没打开，请重试');
      return;
    }
    if (picked == null || !mounted) return;
    final chosen = picked;
    await _run(() => widget.controller.saveLocation(chosen.address, chosen), '收藏没完成，请重试');
  }

  Future<void> _run(Future<void> Function() action, String fallback) async {
    setState(() => _working = true);
    try {
      await action();
    } on ChaoxingFailure catch (failure) {
      if (mounted) await showCampusNotice(context, failure.message);
    } catch (failure, stack) {
      campusLog('[Chaoxing] action=location_sheet errorType=${failure.runtimeType}\n$stack');
      if (mounted) await showCampusNotice(context, fallback);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final saved = widget.controller.locations;
    final addButton = Align(
      alignment: AlignmentDirectional.centerStart,
      child: OutlinedButton.icon(
        onPressed: _working || saved.length >= ChaoxingStore.locationLimit ? null : _add,
        icon: const CampusIcon(CampusIcons.addPlace),
        label: Text(saved.length >= ChaoxingStore.locationLimit ? '最多 ${ChaoxingStore.locationLimit} 个收藏' : '在地图上添加'),
      ),
    );
    return CampusSheetPanel(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 12, 4),
            child: Row(
              children: [
                Expanded(child: Text('收藏的位置', style: Theme.of(context).textTheme.titleLarge)),
                IconButton(tooltip: '关闭', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.close)),
              ],
            ),
          ),
          Flexible(
            child: saved.isEmpty
                ? SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            '还没有收藏位置',
                            style: TextStyle(fontSize: 14, color: palette.onSurfaceVariant),
                          ),
                        ),
                        if (chaoxingMapAvailable) ...[
                          const SizedBox(height: 4),
                          addButton,
                        ],
                      ],
                    ),
                  )
                : ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
                    itemCount: saved.length + (chaoxingMapAvailable ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index == saved.length) {
                        return Padding(padding: const EdgeInsets.only(top: 4), child: addButton);
                      }
                      final item = saved[index];
                      // 同课程管理卡片：整卡点按改名，删除收进右上⋯（警示色并确认）。
                      return CampusSurface(
                        key: ValueKey(item.id),
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
                        radius: 16,
                        onTap: _working ? null : () => _rename(item),
                        child: Row(
                          children: [
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(item.label, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: palette.onSurface)),
                                    DotSeparatedText(
                                      '${item.location.address} · ${item.location.formattedLatitude}, ${item.location.formattedLongitude}',
                                      style: TextStyle(fontSize: 14, color: palette.onSurfaceVariant),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            Builder(
                              builder: (anchor) => IconButton(
                                tooltip: '收藏位置操作',
                                onPressed: _working ? null : () => _menu(anchor, item),
                                icon: const CampusIcon(CampusIcons.manage),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
