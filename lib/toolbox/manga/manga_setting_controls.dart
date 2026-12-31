import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/native_glass.dart';

/// 整行只有一个读屏开关，尾部保留平台的滑动操作。
Widget mangaSettingToggle(
  String label, IconData icon, bool value, ValueChanged<bool>? change, {
  String? subtitle, bool subtitleWarning = false, Widget? sample,
}) => MergeSemantics(
  child: Semantics(
    toggled: value,
    child: CampusSettingRow(
      icon: icon,
      title: label,
      subtitle: subtitle,
      subtitleWarning: subtitleWarning,
      onTap: change == null ? null : () => change(!value),
      trailing: ExcludeSemantics(
        child: Builder(builder: (context) {
          final color = CampusPalette.of(context).accent;
          return Row(
            mainAxisSize: MainAxisSize.min,
            spacing: CampusGap.small,
            children: [
              ?sample,
              if (campusIos)
                CupertinoSwitch(value: value, onChanged: change, activeTrackColor: color)
              else
                Switch(value: value, onChanged: change, activeTrackColor: color, activeThumbColor: Colors.white),
            ],
          );
        }),
      ),
    ),
  ),
);

/// 设置页在弹层打开期间保留所属详情，返回前重新核对工作区和解锁状态。
class MangaSettingMenuScope extends InheritedWidget {
  const MangaSettingMenuScope({super.key, required this.choose, required super.child});

  final Future<T?> Function<T>(Future<T?> Function() open) choose;

  @override
  bool updateShouldNotify(MangaSettingMenuScope oldWidget) => choose != oldWidget.choose;
}

/// 以行尾箭头作为菜单锚点，右半屏菜单紧贴当前值。
Widget mangaSettingChoice<V>(
  String label, IconData icon, V value, Map<V, String> options, ValueChanged<V>? change, {
  Map<V, IconData?>? icons,
  String? subtitle,
}) => _Choice<V>(
  key: ValueKey(label),
  label: label,
  icon: icon,
  value: value,
  options: options,
  change: change,
  icons: icons,
  subtitle: subtitle,
);

class _Choice<V> extends StatefulWidget {
  const _Choice({
    super.key,
    required this.label,
    required this.icon,
    required this.value,
    required this.options,
    required this.change,
    this.icons,
    this.subtitle,
  });

  final String label;
  final IconData icon;
  final V value;
  final Map<V, String> options;
  final ValueChanged<V>? change;
  final Map<V, IconData?>? icons;
  final String? subtitle;

  @override
  State<_Choice<V>> createState() => _ChoiceState<V>();
}

class _ChoiceState<V> extends State<_Choice<V>> {
  final _anchor = GlobalKey();

  Future<void> _open() async {
    final target = _anchor.currentContext;
    if (target == null) return;
    final scope = context.getInheritedWidgetOfExactType<MangaSettingMenuScope>();
    Future<V?> open() => showCampusMenu<V>(
      target,
      selected: widget.value,
      items: [
        for (final item in widget.options.entries)
          CampusMenuItem(value: item.key, label: item.value, icon: widget.icons?[item.key]),
      ],
    );
    final result = await (scope == null ? open() : scope.choose<V>(open));
    if (mounted && result != null && result != widget.value && widget.options.containsKey(result)) {
      widget.change?.call(result);
    }
  }

  @override
  Widget build(BuildContext context) => CampusSettingRow(
    title: widget.label,
    icon: widget.icon,
    subtitle: widget.subtitle,
    status: widget.options[widget.value],
    trailing: SizedBox(
      key: _anchor,
      height: kMinInteractiveDimension,
      child: Center(
        widthFactor: 1,
        child: CampusIcon(CampusIcons.expand, size: 20, color: CampusPalette.of(context).onSurfaceVariant),
      ),
    ),
    onTap: widget.change == null ? null : _open,
  );
}
