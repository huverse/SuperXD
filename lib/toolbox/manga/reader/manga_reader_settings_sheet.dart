import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';

const mangaReaderModeItems = [
  CampusMenuItem(value: MangaReadingMode.followDefault, label: '跟随默认', icon: CampusIcons.restore),
  CampusMenuItem(value: MangaReadingMode.ltr, label: '从左到右', icon: CampusIcons.next),
  CampusMenuItem(value: MangaReadingMode.rtl, label: '从右到左', icon: CampusIcons.previous),
  CampusMenuItem(value: MangaReadingMode.vertical, label: '竖向翻页', icon: CampusIcons.expand),
  CampusMenuItem(value: MangaReadingMode.webtoon, label: '条漫', icon: CampusIcons.image),
  CampusMenuItem(value: MangaReadingMode.continuousVertical, label: '连续竖向', icon: CampusIcons.images),
];

const mangaReaderOrientationItems = [
  CampusMenuItem(value: MangaReaderOrientation.followDefault, label: '跟随默认', icon: CampusIcons.restore),
  CampusMenuItem(value: MangaReaderOrientation.free, label: '自由旋转', icon: CampusIcons.sync),
  CampusMenuItem(value: MangaReaderOrientation.portrait, label: '竖屏', icon: CampusIcons.phone),
  CampusMenuItem(value: MangaReaderOrientation.landscape, label: '横屏', icon: CampusIcons.fullscreen),
  CampusMenuItem(value: MangaReaderOrientation.lockedPortrait, label: '锁定竖屏', icon: CampusIcons.lock),
  CampusMenuItem(value: MangaReaderOrientation.lockedLandscape, label: '锁定横屏', icon: CampusIcons.lock),
  CampusMenuItem(value: MangaReaderOrientation.reversePortrait, label: '反向竖屏', icon: CampusIcons.arrange),
];

Future<void> showMangaReaderSettings(BuildContext context, MangaReaderController controller) => showCampusSheet<void>(
  context: context,
  // 滤镜、背景与亮度在画布上即时预览。
  modalBarrierColor: Colors.black12,
  builder: (_) => _ReaderSettings(controller),
);

enum _Section {
  mode('模式'),
  general('通用'),
  display('滤镜与显示');

  const _Section(this.label);
  final String label;
}

class _ReaderSettings extends StatefulWidget {
  const _ReaderSettings(this.controller);
  final MangaReaderController controller;

  @override
  State<_ReaderSettings> createState() => _ReaderSettingsState();
}

class _ReaderSettingsState extends State<_ReaderSettings> {
  _Section _section = _Section.mode;
  MangaReaderController get _reader => widget.controller;
  MangaReaderPreferences get _prefs => _reader.preferences;
  MangaBookReaderSettings get _book => _reader.book;

  Widget _field<T>(String label, T value, List<CampusMenuItem<T>> items, ValueChanged<T> change) => Padding(
    padding: EdgeInsets.only(top: campusFieldGap(context)),
    child: CampusMenuField<T>(label: label, value: value, items: items, onChanged: change),
  );

  Widget _options<T>(String label, T value, IconData icon, Map<T, String> labels, ValueChanged<T> change) => _field(
    label,
    value,
    [for (final option in labels.entries) CampusMenuItem(value: option.key, label: option.value, icon: icon)],
    change,
  );

  Widget _toggle(String label, IconData icon, bool value, ValueChanged<bool> change) => CampusSwitchTile(
    title: Text(label),
    leading: CampusIcon(icon),
    value: value,
    contentPadding: EdgeInsets.zero,
    onChanged: change,
  );

  Widget _range(String label, String display, double value, ValueChanged<double> change) => Column(
    children: [
      Row(
        children: [
          Expanded(child: Text(label)),
          Text(display),
        ],
      ),
      CampusSlider(value: value, label: label, onChanged: change),
    ],
  );

  List<Widget> _mode() => [
    _field('本书模式', _book.mode, mangaReaderModeItems, (v) => _reader.updateBook(_book.copyWith(mode: v))),
    _field('本书方向', _book.orientation, mangaReaderOrientationItems, (v) => _reader.updateBook(_book.copyWith(orientation: v))),
    _options('双页模式', _prefs.doublePageMode, CampusIcons.images, const {
      MangaDoublePageMode.never: '关闭',
      MangaDoublePageMode.always: '始终',
      MangaDoublePageMode.wide: '仅宽屏',
    }, (v) => _reader.updatePreferences(_prefs.copyWith(doublePageMode: v))),
    if (_prefs.doublePageMode != MangaDoublePageMode.never)
      _toggle('本书双页纠偏', CampusIcons.images, _book.doublePageShift, (v) => _reader.updateBook(_book.copyWith(doublePageShift: v))),
    _options('宽图处理', _prefs.widePageMode, CampusIcons.image, const {
      MangaWidePageMode.none: '原图',
      MangaWidePageMode.split: '先左后右',
      MangaWidePageMode.splitReverse: '先右后左',
      MangaWidePageMode.rotateCw: '顺时针旋转',
      MangaWidePageMode.rotateCcw: '逆时针旋转',
    }, (v) => _reader.updatePreferences(_prefs.copyWith(widePageMode: v))),
    _options('缩放模式', _prefs.scaleMode, CampusIcons.fullscreen, const {
      MangaScaleMode.fitScreen: '适应屏幕',
      MangaScaleMode.stretch: '拉伸填满',
      MangaScaleMode.fitWidth: '适应宽度',
      MangaScaleMode.fitHeight: '适应高度',
      MangaScaleMode.original: '原始尺寸',
      MangaScaleMode.smartFit: '智能适应',
    }, (v) => _reader.updatePreferences(_prefs.copyWith(scaleMode: v))),
    _options('缩放起点', _prefs.zoomStart, CampusIcons.jumpToday, const {
      MangaZoomStart.automatic: '自动',
      MangaZoomStart.left: '左侧',
      MangaZoomStart.right: '右侧',
      MangaZoomStart.center: '居中',
    }, (v) => _reader.updatePreferences(_prefs.copyWith(zoomStart: v))),
    _toggle(
      '自动裁边',
      CampusIcons.fullscreen,
      _prefs.cropBorders,
      (v) => _reader.updatePreferences(_prefs.copyWith(cropBorders: v)),
    ),
    _field(
      '默认模式',
      _prefs.mode,
      mangaReaderModeItems.skip(1).toList(),
      (v) => _reader.updatePreferences(_prefs.copyWith(mode: v)),
    ),
    _field(
      '默认方向',
      _prefs.orientation,
      mangaReaderOrientationItems.skip(1).toList(),
      (v) => _reader.updatePreferences(_prefs.copyWith(orientation: v)),
    ),
  ];

  Widget _interval(String title, int seconds, ValueChanged<int> change) =>
      _range(title, '$seconds 秒', (seconds - 1) / 119, (value) {
        final next = (value * 119).round() + 1;
        if (next != seconds) change(next);
      });

  List<Widget> _general() => [
    _toggle('隐身阅读', CampusIcons.eyeClosed, _reader.incognito, _reader.setIncognito),
    _options('进度条位置', _prefs.progressPosition, CampusIcons.filter, const {
      MangaProgressPosition.horizontal: '底部',
      MangaProgressPosition.verticalLeft: '左侧',
      MangaProgressPosition.verticalRight: '右侧',
    }, (v) => _reader.updatePreferences(_prefs.copyWith(progressPosition: v))),
    _options('点击热区', _prefs.tapLayout, CampusIcons.services, const {
      MangaTapLayout.rightAndLeft: '左右分区',
      MangaTapLayout.lShaped: 'L 形',
      MangaTapLayout.edge: '边缘',
      MangaTapLayout.kindlish: '类 Kindle',
      MangaTapLayout.disabled: '关闭',
    }, (v) => _reader.updatePreferences(_prefs.copyWith(tapLayout: v))),
    if (_prefs.tapLayout != MangaTapLayout.disabled)
      _toggle('反转点击热区', CampusIcons.arrange, _prefs.invertTap, (v) => _reader.updatePreferences(_prefs.copyWith(invertTap: v))),
    _toggle('音量键翻页', CampusIcons.phone, _prefs.volumeKeys, (v) => _reader.updatePreferences(_prefs.copyWith(volumeKeys: v))),
    if (_prefs.volumeKeys)
      _toggle(
        '反转音量键',
        CampusIcons.arrange,
        _prefs.invertVolume,
        (v) => _reader.updatePreferences(_prefs.copyWith(invertVolume: v)),
      ),
    _toggle('屏幕常亮', CampusIcons.lights, _prefs.keepScreenOn, (v) => _reader.updatePreferences(_prefs.copyWith(keepScreenOn: v))),
    _toggle('沉浸全屏', CampusIcons.fullscreen, _prefs.fullscreen, (v) => _reader.updatePreferences(_prefs.copyWith(fullscreen: v))),
    _toggle('低内存模式', CampusIcons.hanoi, _prefs.lowMemory, (v) => _reader.updatePreferences(_prefs.copyWith(lowMemory: v))),
    _toggle(
      '本书单设滚动间隔',
      CampusIcons.schulte,
      _book.autoScrollSeconds != null,
      (v) => _reader.updateBook(_book.copyWith(autoScrollSeconds: _prefs.autoScrollSeconds, resetAutoScroll: !v)),
    ),
    if (_book.autoScrollSeconds case final seconds?)
      _interval('本书滚动间隔', seconds, (v) => _reader.updateBook(_book.copyWith(autoScrollSeconds: v))),
    _interval('默认滚动间隔', _prefs.autoScrollSeconds, (v) => _reader.updatePreferences(_prefs.copyWith(autoScrollSeconds: v))),
  ];

  Widget _channel(String name, int shift) {
    final intensity = (_prefs.filterColor >> shift) & 255;
    return _range(name, '$intensity', intensity / 255, (value) {
      final channel = (value * 255).round();
      final color = (_prefs.filterColor & ~(255 << shift)) | (channel << shift);
      if (color != _prefs.filterColor) _reader.updatePreferences(_prefs.copyWith(filterColor: color));
    });
  }

  List<Widget> _display() => [
    _toggle('灰阶', CampusIcons.image, _prefs.grayscale, (v) => _reader.updatePreferences(_prefs.copyWith(grayscale: v))),
    _toggle('反色', CampusIcons.palette, _prefs.invertColors, (v) => _reader.updatePreferences(_prefs.copyWith(invertColors: v))),
    _toggle(
      '自定义亮度',
      CampusIcons.lights,
      _prefs.customBrightness,
      (v) => _reader.updatePreferences(_prefs.copyWith(customBrightness: v)),
    ),
    if (_prefs.customBrightness)
      _range('亮度', '${(_prefs.brightness * 100).round()}%', (_prefs.brightness + 1) / 2, (v) {
        _reader.updatePreferences(_prefs.copyWith(brightness: v * 2 - 1));
      }),
    _options('阅读背景', _prefs.background, CampusIcons.palette, const {
      MangaReaderBackground.black: '黑色',
      MangaReaderBackground.white: '白色',
      MangaReaderBackground.gray: '灰色',
      MangaReaderBackground.auto: '跟随主题',
    }, (v) => _reader.updatePreferences(_prefs.copyWith(background: v))),
    _toggle('墨水屏翻页刷新', CampusIcons.sync, _prefs.eInk, (v) => _reader.updatePreferences(_prefs.copyWith(eInk: v))),
    _options('颜色混合', _prefs.filterBlend, CampusIcons.palette, const {
      MangaFilterBlend.srcOver: '正常',
      MangaFilterBlend.multiply: '正片叠底',
      MangaFilterBlend.screen: '滤色',
      MangaFilterBlend.overlay: '叠加',
      MangaFilterBlend.darken: '变暗',
      MangaFilterBlend.lighten: '变亮',
    }, (v) => _reader.updatePreferences(_prefs.copyWith(filterBlend: v))),
    const SizedBox(height: CampusGap.large),
    _channel('不透明度', 24),
    _channel('红', 16),
    _channel('绿', 8),
    _channel('蓝', 0),
  ];

  @override
  Widget build(BuildContext context) => MangaSheet(
    title: '阅读设置',
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CampusSegmented<_Section>(
            values: _Section.values,
            label: (value) => value.label,
            selected: _section,
            onSelected: (value) => setState(() => _section = value),
          ),
          Flexible(
            child: ListenableBuilder(
              listenable: _reader,
              builder: (context, child) => SingleChildScrollView(
                key: PageStorageKey(_section),
                padding: const EdgeInsets.only(bottom: CampusGap.large),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: switch (_section) {
                    _Section.mode => _mode(),
                    _Section.general => _general(),
                    _Section.display => _display(),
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
