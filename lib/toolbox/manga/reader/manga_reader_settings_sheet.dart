import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_smart_reach.dart' show CampusPrivacyGuard;
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_setting_controls.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_layout.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_sheet.dart';

const mangaReaderModeItems = [
  CampusMenuItem(value: MangaReadingMode.followDefault, label: '跟随默认', icon: CampusIcons.restore),
  CampusMenuItem(value: MangaReadingMode.ltr, label: '从左到右', icon: CampusIcons.next),
  CampusMenuItem(value: MangaReadingMode.rtl, label: '从右到左', icon: CampusIcons.previous),
  CampusMenuItem(value: MangaReadingMode.vertical, label: '竖向翻页', icon: CampusIcons.expand),
  CampusMenuItem(value: MangaReadingMode.webtoon, label: '条漫', icon: CampusIcons.image),
  CampusMenuItem(value: MangaReadingMode.continuousVertical, label: '连续竖向', icon: CampusIcons.images),
];

// [人工决策-2026-12-22 18:33:18] 方向菜单按窗口请求合并横屏和竖屏的重复项。
// 仅映射选中态，保留旧全局偏好和 viewerFlags，窗口租约见 display_orientation.dart。
MangaReaderOrientation mangaReaderOrientationChoice(MangaReaderOrientation value) => switch (value) {
  MangaReaderOrientation.lockedPortrait => MangaReaderOrientation.portrait,
  MangaReaderOrientation.lockedLandscape => MangaReaderOrientation.landscape,
  _ => value,
};

const mangaReaderOrientationItems = [
  CampusMenuItem(value: MangaReaderOrientation.followDefault, label: '跟随默认', icon: CampusIcons.restore),
  CampusMenuItem(value: MangaReaderOrientation.free, label: '自由旋转', icon: CampusIcons.sync),
  CampusMenuItem(value: MangaReaderOrientation.portrait, label: '竖屏', icon: CampusIcons.phone),
  CampusMenuItem(value: MangaReaderOrientation.landscape, label: '横屏', icon: CampusIcons.fullscreen),
  CampusMenuItem(value: MangaReaderOrientation.reversePortrait, label: '反向竖屏', icon: CampusIcons.arrange),
];

/// 只有菜单会捕获这层主题。阅读栏与设置里的触发控件仍按各自的窗口坐标排版。
class MangaReaderMenuScope extends StatelessWidget {
  const MangaReaderMenuScope({super.key, required this.controller, required this.child});

  final MangaReaderController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) => _MenuTheme(controller: controller, anchor: context, child: child);
}

class _MenuTheme extends InheritedTheme {
  const _MenuTheme({required this.controller, required this.anchor, required super.child});

  final MangaReaderController controller;
  final BuildContext anchor;

  @override
  bool updateShouldNotify(_MenuTheme oldWidget) => oldWidget.controller != controller;

  @override
  Widget wrap(BuildContext context, Widget child) {
    final media = MediaQuery.of(context);
    final hinge = mangaReaderHinge(media);
    // showCampusMenu 挂在根导航器，使用全局锚点。只收窄菜单边界，不平移坐标原点。
    if (hinge != null && anchor.mounted) {
      final box = anchor.findRenderObject() as RenderBox?;
      if (box != null && box.attached && box.hasSize) {
        final x = box.localToGlobal(box.size.center(Offset.zero)).dx;
        final padding = x <= hinge.left
            ? media.padding.copyWith(right: media.size.width - hinge.left)
            : media.padding.copyWith(left: hinge.right);
        child = MediaQuery(data: media.copyWith(padding: padding), child: child);
      }
    }
    return controller.requiresPrivacy ? CampusPrivacyGuard(child: child) : child;
  }
}

Future<void> showMangaReaderSettings(
  BuildContext context,
  MangaReaderController controller, {
  required ValueChanged<bool> onDisplayPreview,
  Size Function()? canvasSize,
}) async {
  try {
    await showCampusSheet<void>(
      context: context,
      // 保留点击外部收起，不给画布预览叠加底色。
      modalBarrierColor: Colors.transparent,
      builder: (_) => MangaReaderSheet(
        controller: controller,
        child: MangaReaderMenuScope(
          controller: controller,
          child: _ReaderSettings(controller, onDisplayPreview, canvasSize),
        ),
      ),
    );
  } finally {
    if (context.mounted) onDisplayPreview(false);
  }
}

enum MangaReaderSettingsSection {
  mode('默认阅读'),
  general('显示与交互'),
  webtoon('条漫与连续竖向'),
  chapters('章节导航'),
  display('色彩与显示');

  const MangaReaderSettingsSection(this.label);
  final String label;
}

/// 每个全局控件的搜索标识、分组和名称。收起的控件沿 parent 定位到实际可见的开关。
enum MangaReaderSetting {
  mode(MangaReaderSettingsSection.mode, '默认阅读模式'),
  orientation(MangaReaderSettingsSection.mode, '默认屏幕方向'),
  doublePageMode(MangaReaderSettingsSection.mode, '双页模式'),
  doublePageCoverAlone(MangaReaderSettingsSection.mode, '双页封面独立单页'),
  widePageMode(MangaReaderSettingsSection.mode, '宽图处理'),
  scaleMode(MangaReaderSettingsSection.mode, '缩放模式'),
  zoomStart(MangaReaderSettingsSection.mode, '缩放起点'),
  navigatePan(MangaReaderSettingsSection.mode, '缩放后先平移'),
  cropBorders(MangaReaderSettingsSection.mode, '自动裁边'),

  tapLayout(MangaReaderSettingsSection.general, '点击热区'),
  invertTap(MangaReaderSettingsSection.general, '反转点击热区', tapLayout),
  showInfoBar(MangaReaderSettingsSection.general, '始终显示底部信息栏'),
  pageTransitions(MangaReaderSettingsSection.general, '翻页过渡动画'),
  cutoutShortEdges(MangaReaderSettingsSection.general, '刘海屏铺满显示'),
  longTapMenu(MangaReaderSettingsSection.general, '长按图片菜单'),
  doubleTapZoom(MangaReaderSettingsSection.general, '双击缩放'),
  doubleTapScale(MangaReaderSettingsSection.general, '双击缩放倍率', doubleTapZoom),
  progressPosition(MangaReaderSettingsSection.general, '进度条位置'),
  volumeKeys(MangaReaderSettingsSection.general, '音量键翻页'),
  invertVolume(MangaReaderSettingsSection.general, '反转音量键', volumeKeys),
  keepScreenOn(MangaReaderSettingsSection.general, '屏幕常亮'),
  fullscreen(MangaReaderSettingsSection.general, '沉浸全屏'),
  lowMemory(MangaReaderSettingsSection.general, '低内存模式'),
  autoScrollSeconds(MangaReaderSettingsSection.general, '自动滚动默认间隔'),

  webtoonSidePadding(MangaReaderSettingsSection.webtoon, '左右留白边距'),
  webtoonAllowZoomOut(MangaReaderSettingsSection.webtoon, '允许双指缩出'),
  webtoonTapLayout(MangaReaderSettingsSection.webtoon, '独立点击热区'),

  skipReadChapters(MangaReaderSettingsSection.chapters, '跳过已读章节'),
  skipDuplicateChapters(MangaReaderSettingsSection.chapters, '跳过重复话号章节'),
  skipFilteredChapters(MangaReaderSettingsSection.chapters, '跳过筛选隐藏章节'),

  grayscale(MangaReaderSettingsSection.display, '灰阶'),
  invertColors(MangaReaderSettingsSection.display, '反色'),
  customBrightness(MangaReaderSettingsSection.display, '自定义亮度'),
  brightness(MangaReaderSettingsSection.display, '亮度', customBrightness),
  background(MangaReaderSettingsSection.display, '阅读背景'),
  eInk(MangaReaderSettingsSection.display, '墨水屏翻页刷新'),
  filterColor(MangaReaderSettingsSection.display, '颜色滤镜'),
  filterBlend(MangaReaderSettingsSection.display, '颜色混合', filterColor),
  opacity(MangaReaderSettingsSection.display, '不透明度', filterColor),
  red(MangaReaderSettingsSection.display, '红', filterColor),
  green(MangaReaderSettingsSection.display, '绿', filterColor),
  blue(MangaReaderSettingsSection.display, '蓝', filterColor);

  const MangaReaderSetting(this.section, this.label, [this.parent]);

  final MangaReaderSettingsSection section;
  final String label;
  final MangaReaderSetting? parent;
}

enum _Section {
  mode('模式'),
  general('通用'),
  display('滤镜与显示');

  const _Section(this.label);
  final String label;
}

class _ReaderSettings extends StatefulWidget {
  const _ReaderSettings(this.controller, this.onDisplayPreview, this.canvasSize);
  final MangaReaderController controller;
  final ValueChanged<bool> onDisplayPreview;
  final Size Function()? canvasSize;

  @override
  State<_ReaderSettings> createState() => _ReaderSettingsState();
}

class _ReaderSettingsState extends State<_ReaderSettings> {
  _Section _section = _Section.mode;
  MangaReaderController get _reader => widget.controller;
  Record get _settings => (_reader.preferences, _reader.book);
  late Record _last;

  @override
  void initState() {
    super.initState();
    _last = _settings;
    _reader.addListener(_changed);
  }

  @override
  void didUpdateWidget(_ReaderSettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == _reader) return;
    oldWidget.controller.removeListener(_changed);
    _last = _settings;
    _reader.addListener(_changed);
  }

  void _changed() {
    // 预取和瓦片上传也会通知，只有设置变化时才重建表单。
    final next = _settings;
    if (_last != next) setState(() => _last = next);
  }

  @override
  void dispose() {
    _reader.removeListener(_changed);
    super.dispose();
  }

  Widget _group(MangaReaderSettingsSection section) => MangaReaderSettingsGroup(
    preferences: _reader.preferences,
    controller: _reader,
    canvasSize: widget.canvasSize,
    onChanged: (value) {
      // 热区预览要能看清整张画布，收起面板后再切换。
      if (_reader.changesTapZone(value)) Navigator.pop(context);
      _reader.updatePreferences(value);
    },
    section: section,
  );

  @override
  Widget build(BuildContext context) => MangaSheet(
    title: '阅读设置',
    initialMaxFraction: _section == _Section.display ? 0 : .62,
    // 阅读画布会在纯白和纯黑之间变化。给表单和分段控件垫卡片底色，保留上方原色预览。
    child: CampusSurface(
      padding: const EdgeInsets.fromLTRB(CampusGap.small, CampusGap.small, CampusGap.small, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.3,
            child: CampusSegmented<_Section>(
              values: _Section.values,
              label: (value) => value.label,
              selected: _section,
              onSelected: (value) {
                setState(() => _section = value);
                widget.onDisplayPreview(value == _Section.display);
              },
            ),
          ),
          const SizedBox(height: CampusGap.small),
          Flexible(
            child: CampusScrollFade(
              key: PageStorageKey(_section),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(CampusGap.small, 0, CampusGap.small, CampusGap.large),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: switch (_section) {
                    _Section.mode => [
                      _group(MangaReaderSettingsSection.mode),
                      if (_reader.continuous) ...[
                        MangaDateHeader(MangaReaderSettingsSection.webtoon.label),
                        _group(MangaReaderSettingsSection.webtoon),
                      ],
                    ],
                    _Section.general => [
                      _group(MangaReaderSettingsSection.general),
                      MangaDateHeader(MangaReaderSettingsSection.chapters.label),
                      _group(MangaReaderSettingsSection.chapters),
                    ],
                    _Section.display => [_group(MangaReaderSettingsSection.display)],
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

// [人工决策-2026-12-30 22:20:15] 阅读器按实际模式显示适用项，滤镜用半高预览。全局设置保留全部选项。
/// 全局设置和阅读器共用同一组偏好控件。只有阅读时显示逐书选项和热区预览。
class MangaReaderSettingsGroup extends StatelessWidget {
  const MangaReaderSettingsGroup({
    super.key,
    required this.preferences,
    required this.onChanged,
    required this.section,
    this.anchor,
    this.controller,
    this.canvasSize,
  });

  final MangaReaderPreferences preferences;
  final ValueChanged<MangaReaderPreferences> onChanged;
  final MangaReaderSettingsSection section;
  final Widget Function(MangaReaderSetting item, Widget child)? anchor;
  final MangaReaderController? controller;
  final Size Function()? canvasSize;
  MangaReaderPreferences get _prefs => preferences;

  @override
  Widget build(BuildContext context) {
    final rows = switch (section) {
      MangaReaderSettingsSection.mode => _mode(context),
      MangaReaderSettingsSection.general => _general(context),
      MangaReaderSettingsSection.webtoon => _webtoon(),
      MangaReaderSettingsSection.chapters => _chapters(),
      MangaReaderSettingsSection.display => _display(context),
    };
    if (controller == null) return CampusSettingGroup(rows: rows);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
  }

  Widget _anchor(MangaReaderSetting item, Widget row) {
    assert(item.section == section);
    return anchor?.call(item, row) ?? row;
  }

  Widget _field<T>(MangaReaderSetting item, T value, List<CampusMenuItem<T>> items, ValueChanged<T> change) {
    if (controller != null) return _bookField(item.label, value, items, change);
    final icon = items.where((option) => option.value == value).firstOrNull?.icon;
    return _anchor(item, mangaSettingChoice(
      item.label,
      icon ?? CampusIcons.settings,
      value,
      {for (final option in items) option.value: option.label},
      change,
      icons: {for (final option in items) option.value: option.icon},
    ));
  }

  Widget _bookField<T>(String label, T value, List<CampusMenuItem<T>> items, ValueChanged<T> change) => LayoutBuilder(
    builder: (context, bounds) {
      final current = items.where((item) => item.value == value).firstOrNull;
      // 下拉框是单行，扣除左侧留白、描边间隙和箭头触区。长值改用可换行的设置行。
      const reserved = CampusGap.large + CampusGap.small + kMinInteractiveDimension;
      final style = Theme.of(context).textTheme.titleMedium;
      final compact = items.any((item) => campusTextWidth(context, item.label, style: style) + reserved > bounds.maxWidth);
      if (current != null && compact) {
        return MangaSettingRow(
          icon: current.icon ?? CampusIcons.settings,
          label: label,
          summary: current.label,
          wrapSummary: true,
          trailing: const CampusIcon(CampusIcons.expand, size: 20),
          onTap: () async {
            final next = await showCampusMenu(context, items: items, selected: value, matchWidth: true);
            if (context.mounted && next != null && next != value) change(next);
          },
        );
      }
      return Padding(
        padding: EdgeInsets.only(top: campusFieldGap(context)),
        child: CampusMenuField<T>(label: label, value: value, items: items, onChanged: change),
      );
    },
  );

  Widget _options<T>(MangaReaderSetting item, T value, IconData icon, Map<T, String> labels, ValueChanged<T> change) {
    if (controller == null) return _anchor(item, mangaSettingChoice(item.label, icon, value, labels, change));
    return _bookField(
      item.label,
      value,
      [for (final option in labels.entries) CampusMenuItem(value: option.key, label: option.value, icon: icon)],
      change,
    );
  }

  Widget _toggle(MangaReaderSetting item, IconData icon, bool value, ValueChanged<bool> change, {Widget? sample}) {
    if (controller != null) return _bookToggle(item.label, icon, value, change, sample: sample);
    return _anchor(item, mangaSettingToggle(item.label, icon, value, change, sample: sample));
  }

  Widget _bookToggle(String label, IconData icon, bool value, ValueChanged<bool> change, {Widget? sample}) => CampusSwitchTile(
    title: sample == null
        ? BalancedText(label)
        : Row(
            spacing: CampusGap.small,
            children: [Flexible(child: BalancedText(label)), sample],
          ),
    leading: CampusIcon(icon),
    value: value,
    contentPadding: EdgeInsets.zero,
    onChanged: change,
  );

  Widget _range(MangaReaderSetting item, String display, double value, ValueChanged<double> change) {
    if (controller != null) return _bookRange(item.label, display, value, change);
    final icon = switch (item) {
      MangaReaderSetting.autoScrollSeconds => CampusIcons.timer,
      MangaReaderSetting.brightness => CampusIcons.brightness,
      _ => CampusIcons.palette,
    };
    return _anchor(item, Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CampusSettingRow(title: item.label, icon: icon, status: display),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
          child: CampusSlider(value: value, label: item.label, onChanged: change),
        ),
      ],
    ));
  }

  Widget _bookRange(String label, String display, double value, ValueChanged<double> change) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: CampusGap.small,
        runSpacing: CampusGap.tight,
        children: [
          BalancedText(label),
          Text(display, style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
        ],
      ),
      CampusSlider(value: value, label: label, onChanged: change),
    ],
  );

  bool _paired(BuildContext context, MangaReaderController reader) {
    // 面板由根导航器托管，转屏后重新取阅读画布扣除短边留白的尺寸。
    final window = MediaQuery.sizeOf(context);
    return MangaReaderLayout.usesDoublePages(reader, canvasSize?.call() ?? window);
  }

  List<Widget> _mode(BuildContext context) => [
    if (controller case final reader?) ...[
      const MangaDateHeader('本书设置'),
      _bookField('本书模式', reader.book.mode, mangaReaderModeItems, (v) => reader.updateBook(reader.book.copyWith(mode: v))),
      _bookField(
        '本书方向',
        mangaReaderOrientationChoice(reader.book.orientation),
        mangaReaderOrientationItems,
        (v) => reader.updateBook(reader.book.copyWith(orientation: v)),
      ),
      if (_paired(context, reader))
        _bookToggle('本书双页纠偏', CampusIcons.images, reader.book.doublePageShift, (v) => reader.updateBook(reader.book.copyWith(doublePageShift: v))),
      _bookToggle(
        '本书单设滚动间隔',
        CampusIcons.schulte,
        reader.book.autoScrollSeconds != null,
        (v) => reader.updateBook(reader.book.copyWith(autoScrollSeconds: _prefs.autoScrollSeconds, resetAutoScroll: !v)),
      ),
      if (reader.book.autoScrollSeconds case final seconds?)
        _interval(seconds, (v) => reader.updateBook(reader.book.copyWith(autoScrollSeconds: v)), book: true),
      const MangaDateHeader('全局默认'),
    ],
    _field(
      MangaReaderSetting.mode,
      _prefs.mode,
      mangaReaderModeItems.skip(1).toList(),
      (v) => onChanged(_prefs.copyWith(mode: v)),
    ),
    _field(
      MangaReaderSetting.orientation,
      mangaReaderOrientationChoice(_prefs.orientation),
      mangaReaderOrientationItems.skip(1).toList(),
      (v) => onChanged(_prefs.copyWith(orientation: v)),
    ),
    if (controller?.continuous != true) ...[
      _options(MangaReaderSetting.doublePageMode, _prefs.doublePageMode, CampusIcons.images, const {
        MangaDoublePageMode.never: '关闭',
        MangaDoublePageMode.always: '始终',
        MangaDoublePageMode.wide: '仅宽屏',
      }, (v) => onChanged(_prefs.copyWith(doublePageMode: v))),
      _toggle(
        MangaReaderSetting.doublePageCoverAlone,
        CampusIcons.course,
        _prefs.doublePageCoverAlone,
        (v) => onChanged(_prefs.copyWith(doublePageCoverAlone: v)),
      ),
    ],
    _options(MangaReaderSetting.widePageMode, _prefs.widePageMode, CampusIcons.image, const {
      MangaWidePageMode.none: '原图',
      MangaWidePageMode.split: '先左后右',
      MangaWidePageMode.splitReverse: '先右后左',
      MangaWidePageMode.rotateCw: '顺时针旋转',
      MangaWidePageMode.rotateCcw: '逆时针旋转',
    }, (v) => onChanged(_prefs.copyWith(widePageMode: v))),
    if (controller?.continuous != true) ...[
      _options(MangaReaderSetting.scaleMode, _prefs.scaleMode, CampusIcons.fullscreen, const {
        MangaScaleMode.fitScreen: '适应屏幕',
        MangaScaleMode.stretch: '拉伸填满',
        MangaScaleMode.fitWidth: '适应宽度',
        MangaScaleMode.fitHeight: '适应高度',
        MangaScaleMode.original: '原始尺寸',
        MangaScaleMode.smartFit: '智能适应',
      }, (v) => onChanged(_prefs.copyWith(scaleMode: v))),
      _options(MangaReaderSetting.zoomStart, _prefs.zoomStart, CampusIcons.jumpToday, const {
        MangaZoomStart.automatic: '自动',
        MangaZoomStart.left: '左侧',
        MangaZoomStart.right: '右侧',
        MangaZoomStart.center: '居中',
      }, (v) => onChanged(_prefs.copyWith(zoomStart: v))),
      _toggle(MangaReaderSetting.navigatePan, CampusIcons.arrange, _prefs.navigatePan,
          (v) => onChanged(_prefs.copyWith(navigatePan: v))),
    ],
    _toggle(
      MangaReaderSetting.cropBorders,
      CampusIcons.fullscreen,
      _prefs.cropBorders,
      (v) => onChanged(_prefs.copyWith(cropBorders: v)),
    ),
  ];

  Widget _interval(int seconds, ValueChanged<int> change, {bool book = false}) {
    void setInterval(double value) {
      final next = (value * 119).round() + 1;
      if (next != seconds) change(next);
    }

    final ratio = (seconds - 1) / 119;
    return book
        ? _bookRange('本书滚动间隔', '$seconds 秒', ratio, setInterval)
        : _range(MangaReaderSetting.autoScrollSeconds, '$seconds 秒', ratio, setInterval);
  }

  static const _tapLayouts = {
    MangaTapLayout.rightAndLeft: '左右分区',
    MangaTapLayout.lShaped: 'L 形',
    MangaTapLayout.edge: '边缘',
    MangaTapLayout.kindlish: '类 Kindle',
    MangaTapLayout.disabled: '关闭',
  };

  List<Widget> _general(BuildContext context) => [
    if (controller case final reader?)
      FilledButton.tonalIcon(
        onPressed: () {
          Navigator.pop(context);
          reader.showTapZonePreview();
        },
        icon: const CampusIcon(CampusIcons.eye),
        label: const Text('预览热区'),
      ),
    _options(MangaReaderSetting.tapLayout, _prefs.tapLayout, CampusIcons.services, _tapLayouts,
        (v) => onChanged(_prefs.copyWith(tapLayout: v))),
    if (controller != null
        ? controller!.tapLayout != MangaTapLayout.disabled
        : _prefs.tapLayout != MangaTapLayout.disabled || (_prefs.webtoonTapLayout ?? _prefs.tapLayout) != MangaTapLayout.disabled)
      _toggle(MangaReaderSetting.invertTap, CampusIcons.arrange, _prefs.invertTap,
          (v) => onChanged(_prefs.copyWith(invertTap: v))),
    _toggle(MangaReaderSetting.showInfoBar, CampusIcons.info, _prefs.showInfoBar,
        (v) => onChanged(_prefs.copyWith(showInfoBar: v))),
    _toggle(MangaReaderSetting.pageTransitions, CampusIcons.images, _prefs.pageTransitions,
        (v) => onChanged(_prefs.copyWith(pageTransitions: v))),
    _toggle(MangaReaderSetting.cutoutShortEdges, CampusIcons.fullscreen, _prefs.cutoutShortEdges,
        (v) => onChanged(_prefs.copyWith(cutoutShortEdges: v))),
    _toggle(MangaReaderSetting.longTapMenu, CampusIcons.image, _prefs.longTapMenu,
        (v) => onChanged(_prefs.copyWith(longTapMenu: v))),
    _toggle(MangaReaderSetting.doubleTapZoom, CampusIcons.fullscreen, _prefs.doubleTapZoom,
        (v) => onChanged(_prefs.copyWith(doubleTapZoom: v))),
    if (_prefs.doubleTapZoom)
      _options(MangaReaderSetting.doubleTapScale, _prefs.doubleTapScale, CampusIcons.fullscreen, {
        1.5: '1.5×',
        2.0: '2.0×',
        2.5: '2.5×',
        3.0: '3.0×',
      }, (v) => onChanged(_prefs.copyWith(doubleTapScale: v))),
    _options(MangaReaderSetting.progressPosition, _prefs.progressPosition, CampusIcons.filter, const {
      MangaProgressPosition.horizontal: '底部',
      MangaProgressPosition.verticalLeft: '左侧',
      MangaProgressPosition.verticalRight: '右侧',
    }, (v) => onChanged(_prefs.copyWith(progressPosition: v))),
    _toggle(MangaReaderSetting.volumeKeys, CampusIcons.phone, _prefs.volumeKeys,
        (v) => onChanged(_prefs.copyWith(volumeKeys: v))),
    if (_prefs.volumeKeys)
      _toggle(
        MangaReaderSetting.invertVolume,
        CampusIcons.arrange,
        _prefs.invertVolume,
        (v) => onChanged(_prefs.copyWith(invertVolume: v)),
      ),
    _toggle(MangaReaderSetting.keepScreenOn, CampusIcons.lights, _prefs.keepScreenOn,
        (v) => onChanged(_prefs.copyWith(keepScreenOn: v))),
    _toggle(MangaReaderSetting.fullscreen, CampusIcons.fullscreen, _prefs.fullscreen,
        (v) => onChanged(_prefs.copyWith(fullscreen: v))),
    _toggle(MangaReaderSetting.lowMemory, CampusIcons.hanoi, _prefs.lowMemory,
        (v) => onChanged(_prefs.copyWith(lowMemory: v))),
    _interval(_prefs.autoScrollSeconds, (v) => onChanged(_prefs.copyWith(autoScrollSeconds: v))),
  ];

  List<Widget> _webtoon() => [
    _options(MangaReaderSetting.webtoonSidePadding, _prefs.webtoonSidePadding, CampusIcons.aspectRatio, {
      for (var padding = 0; padding <= 25; padding += 5) padding: '$padding%',
      if (_prefs.webtoonSidePadding % 5 != 0) _prefs.webtoonSidePadding: '${_prefs.webtoonSidePadding}%',
    }, (v) => onChanged(_prefs.copyWith(webtoonSidePadding: v))),
    _toggle(MangaReaderSetting.webtoonAllowZoomOut, CampusIcons.exitFullscreen, _prefs.webtoonAllowZoomOut,
        (v) => onChanged(_prefs.copyWith(webtoonAllowZoomOut: v))),
    // 菜单以 null 表示取消，使用记录承载「跟随默认」的空值。
    _options(MangaReaderSetting.webtoonTapLayout, (_prefs.webtoonTapLayout,), CampusIcons.services, {
      (null,): '跟随默认',
      for (final option in _tapLayouts.entries) (option.key,): option.value,
    }, (v) => onChanged(_prefs.copyWith(webtoonTapLayout: v.$1))),
  ];

  List<Widget> _chapters() => [
    _toggle(MangaReaderSetting.skipReadChapters, CampusIcons.check, _prefs.skipReadChapters,
        (v) => onChanged(_prefs.copyWith(skipReadChapters: v))),
    _toggle(MangaReaderSetting.skipDuplicateChapters, CampusIcons.copy, _prefs.skipDuplicateChapters,
        (v) => onChanged(_prefs.copyWith(skipDuplicateChapters: v))),
    _toggle(MangaReaderSetting.skipFilteredChapters, CampusIcons.filter, _prefs.skipFilteredChapters,
        (v) => onChanged(_prefs.copyWith(skipFilteredChapters: v))),
  ];

  Widget _channel(MangaReaderSetting item, int shift) {
    final intensity = (_prefs.filterColor >> shift) & 255;
    return _range(item, '$intensity', intensity / 255, (value) {
      final channel = (value * 255).round();
      final color = (_prefs.filterColor & ~(255 << shift)) | (channel << shift);
      if (color != _prefs.filterColor) onChanged(_prefs.copyWith(filterColor: color));
    });
  }

  Widget _brightness() {
    // 兼容旧设置中的 -100%，整数百分比让滑杆能准确回到系统亮度。
    final percent = (_prefs.brightness * 100).round().clamp(-75, 100);
    return _range(MangaReaderSetting.brightness, '$percent%', (percent + 75) / 175, (v) {
      final value = ((v * 175).round() - 75) / 100;
      if (value != _prefs.brightness) onChanged(_prefs.copyWith(brightness: value));
    });
  }

  bool get _filterEnabled => _prefs.filterColor >> 24 != 0;

  List<Widget> _display(BuildContext context) => [
    _toggle(MangaReaderSetting.grayscale, CampusIcons.image, _prefs.grayscale,
        (v) => onChanged(_prefs.copyWith(grayscale: v))),
    _toggle(MangaReaderSetting.invertColors, CampusIcons.palette, _prefs.invertColors,
        (v) => onChanged(_prefs.copyWith(invertColors: v))),
    _toggle(
      MangaReaderSetting.customBrightness,
      CampusIcons.lights,
      _prefs.customBrightness,
      (v) => onChanged(_prefs.copyWith(customBrightness: v)),
    ),
    if (_prefs.customBrightness) _brightness(),
    _options(MangaReaderSetting.background, _prefs.background, CampusIcons.palette, const {
      MangaReaderBackground.black: '黑色',
      MangaReaderBackground.white: '白色',
      MangaReaderBackground.gray: '灰色',
      MangaReaderBackground.auto: '跟随主题',
    }, (v) => onChanged(_prefs.copyWith(background: v))),
    _toggle(MangaReaderSetting.eInk, CampusIcons.sync, _prefs.eInk, (v) => onChanged(_prefs.copyWith(eInk: v))),
    _toggle(
      MangaReaderSetting.filterColor,
      CampusIcons.palette,
      _filterEnabled,
      (enabled) {
        final rgb = _prefs.filterColor & 0xffffff;
        onChanged(_prefs.copyWith(filterColor: enabled ? 0x33000000 | (rgb == 0 ? 0xffcc88 : rgb) : rgb));
      },
      sample: !_filterEnabled ? null : Container(
        key: const ValueKey('manga-reader-filter-swatch'),
        width: CampusGap.section,
        height: CampusGap.section,
        decoration: BoxDecoration(
          color: Color(_prefs.filterColor),
          shape: BoxShape.circle,
          border: Border.all(color: CampusPalette.of(context).outline),
        ),
      ),
    ),
    if (_filterEnabled) ...[
      _options(MangaReaderSetting.filterBlend, _prefs.filterBlend, CampusIcons.palette, const {
        MangaFilterBlend.srcOver: '正常',
        MangaFilterBlend.multiply: '正片叠底',
        MangaFilterBlend.screen: '滤色',
        MangaFilterBlend.overlay: '叠加',
        MangaFilterBlend.darken: '变暗',
        MangaFilterBlend.lighten: '变亮',
      }, (v) => onChanged(_prefs.copyWith(filterBlend: v))),
      if (controller != null) const SizedBox(height: CampusGap.large),
      _channel(MangaReaderSetting.opacity, 24),
      _channel(MangaReaderSetting.red, 16),
      _channel(MangaReaderSetting.green, 8),
      _channel(MangaReaderSetting.blue, 0),
    ],
  ];
}
