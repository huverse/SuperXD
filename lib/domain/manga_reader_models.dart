// 依 Mihon e4329370 (Apache-2.0) 的 viewer_flags 字段与阅读模式语义独立实现。
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';

enum MangaReaderOrientation {
  followDefault,
  free,
  portrait,
  landscape,
  lockedPortrait,
  lockedLandscape,
  reversePortrait,
}

enum MangaScaleMode { fitScreen, stretch, fitWidth, fitHeight, original, smartFit }

enum MangaZoomStart { automatic, left, right, center }

enum MangaDoublePageMode { never, always, wide }

enum MangaWidePageMode { none, split, splitReverse, rotateCw, rotateCcw }

enum MangaTapLayout { rightAndLeft, lShaped, edge, kindlish, disabled }

enum MangaReaderBackground { black, white, gray, auto }

enum MangaFilterBlend { srcOver, multiply, screen, overlay, darken, lighten }

enum MangaProgressPosition { horizontal, verticalLeft, verticalRight }

enum MangaImageDescrambleMode { grid, fixedTile, stripHorizontal, stripVertical }

enum MangaImageMapping { destToSrc, srcToDest }

enum MangaImageRemainder { keepTrailing, includeInLast }

enum MangaImageTransform { none, flipH, flipV, rot90, rot180, rot270 }

enum MangaShuffleAlgorithm { lcg32, xorshift32, mulberry32, md5Strip }

const _invalidLayout = FormatException('漫画页分块参数无效');

T _enumValue<T extends Enum>(List<T> values, Object? name) =>
    values.firstWhere((value) => value.name == name, orElse: () => throw _invalidLayout);

final class MangaSeedShuffle {
  MangaSeedShuffle._(this.algorithm, this.seed);

  final MangaShuffleAlgorithm algorithm;
  final Object seed;

  // 字符串只在当前清单内可见。离线清单和原生层共用规范化的 32 位初始状态。
  late final int normalizedSeed = seed is int && algorithm != MangaShuffleAlgorithm.md5Strip
      ? (seed as int) & 0xffffffff
      : ByteData.sublistView(Uint8List.fromList(md5.convert(utf8.encode(seed.toString())).bytes)).getUint32(0, Endian.little);
}

/// 声明只描述几何和块序，不接收图像、脚本或请求头。transform 总是按目标块编号。
/// 固定块的行列数必须等拿到图片头才能确定，开页前再与实际尺寸核对。
final class MangaImageDescrambleSpec {
  MangaImageDescrambleSpec._({
    required this.mode,
    required this.rows,
    required this.cols,
    required this.slices,
    required this.tileWidth,
    required this.tileHeight,
    required this.mapping,
    required this.remainder,
    required this.transforms,
    required this._perBlock,
    this.order,
    this.seedShuffle,
  });

  static const maxBlocks = 4096;
  final MangaImageDescrambleMode mode;
  final int rows;
  final int cols;
  final int slices;
  final int tileWidth;
  final int tileHeight;
  final MangaImageMapping mapping;
  final MangaImageRemainder remainder;
  final List<MangaImageTransform> transforms;
  final bool _perBlock;
  final List<int>? order;
  final MangaSeedShuffle? seedShuffle;

  factory MangaImageDescrambleSpec.fromJson(Object? input) {
    if (input is! Map<String, Object?>) throw _invalidLayout;
    final mode = _enumValue(MangaImageDescrambleMode.values, input['mode']);
    final grid = mode == MangaImageDescrambleMode.grid;
    final fixed = mode == MangaImageDescrambleMode.fixedTile;
    final strip = !grid && !fixed;
    final fields = {
      'mode', 'mapping', 'remainder', 'transform', 'order', 'seedShuffle',
      if (grid) ...['rows', 'cols'],
      if (fixed) ...['tileWidth', 'tileHeight'],
      if (strip) 'slices',
    };
    if (!input.keys.every(fields.contains) || input.containsKey('order') == input.containsKey('seedShuffle')) {
      throw _invalidLayout;
    }
    MangaSeedShuffle? shuffle;
    Map<String, Object?> nested = const {};
    if (input.containsKey('seedShuffle')) {
      final raw = input['seedShuffle'];
      final keys = {'seed', 'algorithm', if (grid) ...['rows', 'cols'], if (strip) 'sliceCount'};
      if (raw is! Map<String, Object?> || !raw.keys.every(keys.contains)) throw _invalidLayout;
      final seed = raw['seed'];
      if (seed is int) {
        if (seed < -9007199254740991 || seed > 9007199254740991) throw _invalidLayout;
      } else if (seed is! String || seed.isEmpty || seed.length > 256) {
        throw _invalidLayout;
      }
      shuffle = MangaSeedShuffle._(_enumValue(MangaShuffleAlgorithm.values, raw['algorithm']), seed!);
      nested = raw;
    }
    int dimension(String key, {int max = maxBlocks}) {
      final alternate = key == 'slices' ? 'sliceCount' : key;
      if (input.containsKey(key) && nested.containsKey(alternate) && input[key] != nested[alternate]) {
        throw _invalidLayout;
      }
      final value = input.containsKey(key) ? input[key] : nested[alternate];
      if (value is! int || value <= 0 || value > max) throw _invalidLayout;
      return value;
    }
    final rows = grid ? dimension('rows') : 0;
    final cols = grid ? dimension('cols') : 0;
    final slices = strip ? dimension('slices') : 0;
    var count = grid ? rows * cols : slices;
    if (count > maxBlocks) throw _invalidLayout;
    List<int>? order;
    if (shuffle == null) {
      final raw = input['order'];
      if (raw is! List<Object?> || raw.isEmpty || raw.length > maxBlocks) throw _invalidLayout;
      if (fixed) count = raw.length;
      if (raw.length != count) throw _invalidLayout;
      final used = Uint8List(count);
      for (final value in raw) {
        if (value is! int || value < 0 || value >= count || used[value] != 0) throw _invalidLayout;
        used[value] = 1;
      }
      order = List<int>.unmodifiable(raw);
    }
    final transform = input.containsKey('transform') ? input['transform'] : 'none';
    final multiple = transform is List<Object?>;
    if (multiple && (transform.isEmpty || transform.length > maxBlocks || count > 0 && transform.length != count)) {
      throw _invalidLayout;
    }
    return MangaImageDescrambleSpec._(
      mode: mode, rows: rows, cols: cols, slices: slices,
      tileWidth: fixed ? dimension('tileWidth', max: 1 << 20) : 0,
      tileHeight: fixed ? dimension('tileHeight', max: 1 << 20) : 0,
      order: order,
      seedShuffle: shuffle,
      mapping: input.containsKey('mapping')
          ? _enumValue(MangaImageMapping.values, input['mapping']) : MangaImageMapping.destToSrc,
      remainder: input.containsKey('remainder')
          ? _enumValue(MangaImageRemainder.values, input['remainder']) : MangaImageRemainder.keepTrailing,
      transforms: List.unmodifiable([
        for (final name in multiple ? transform : [transform]) _enumValue(MangaImageTransform.values, name),
      ]),
      perBlock: multiple,
    );
  }

  void validateDimensions(int width, int height) {
    if (width <= 0 || height <= 0 || rows > height || cols > width) throw _invalidLayout;
    if (mode == MangaImageDescrambleMode.fixedTile &&
        (width ~/ tileWidth > maxBlocks || height ~/ tileHeight > maxBlocks)) {
      throw _invalidLayout;
    }
    final count = switch (mode) {
      MangaImageDescrambleMode.grid => rows * cols,
      MangaImageDescrambleMode.fixedTile => (width ~/ tileWidth) * (height ~/ tileHeight),
      MangaImageDescrambleMode.stripHorizontal => slices <= height ? slices : 0,
      MangaImageDescrambleMode.stripVertical => slices <= width ? slices : 0,
    };
    if (count <= 0 || count > maxBlocks || order != null && order!.length != count ||
        _perBlock && transforms.length != count) {
      throw _invalidLayout;
    }
  }

  Map<String, Object> toJson({bool forStorage = false}) => {
    'mode': mode.name,
    if (rows != 0) ...{'rows': rows, 'cols': cols},
    if (slices != 0) 'slices': slices,
    if (tileWidth != 0) ...{'tileWidth': tileWidth, 'tileHeight': tileHeight},
    if (mapping != MangaImageMapping.destToSrc) 'mapping': mapping.name,
    if (remainder != MangaImageRemainder.keepTrailing) 'remainder': remainder.name,
    'order': ?order,
    if (seedShuffle case final shuffle?) 'seedShuffle': {
      'algorithm': forStorage && shuffle.algorithm == MangaShuffleAlgorithm.md5Strip
          ? MangaShuffleAlgorithm.lcg32.name : shuffle.algorithm.name,
      'seed': forStorage ? shuffle.normalizedSeed : shuffle.seed,
    },
    if (_perBlock) 'transform': [for (final value in transforms) value.name]
    else if (transforms.single != MangaImageTransform.none) 'transform': transforms.single.name,
  };
}

MangaReadingMode mangaViewerModeOf(int flags) {
  final value = flags & 7;
  return value < MangaReadingMode.values.length ? MangaReadingMode.values[value] : MangaReadingMode.followDefault;
}

MangaReaderOrientation mangaViewerOrientationOf(int flags) {
  final value = (flags & 0x38) >> 3;
  return value < MangaReaderOrientation.values.length
      ? MangaReaderOrientation.values[value]
      : MangaReaderOrientation.followDefault;
}

int withMangaViewerMode(int flags, MangaReadingMode mode) => (flags & ~7) | mode.index;

int withMangaViewerOrientation(int flags, MangaReaderOrientation orientation) =>
    (flags & ~0x38) | (orientation.index << 3);

final class MangaBookReaderSettings {
  const MangaBookReaderSettings({this.viewerFlags = 0, this.doublePageShift = false, this.autoScrollSeconds});

  final int viewerFlags;
  final bool doublePageShift;
  final int? autoScrollSeconds;
  MangaReadingMode get mode => mangaViewerModeOf(viewerFlags);
  MangaReaderOrientation get orientation => mangaViewerOrientationOf(viewerFlags);

  MangaBookReaderSettings copyWith({
    MangaReadingMode? mode,
    MangaReaderOrientation? orientation,
    bool? doublePageShift,
    int? autoScrollSeconds,
    bool resetAutoScroll = false,
  }) {
    var flags = viewerFlags;
    if (mode != null) flags = withMangaViewerMode(flags, mode);
    if (orientation != null) flags = withMangaViewerOrientation(flags, orientation);
    return MangaBookReaderSettings(
      viewerFlags: flags,
      doublePageShift: doublePageShift ?? this.doublePageShift,
      autoScrollSeconds: resetAutoScroll ? null : autoScrollSeconds ?? this.autoScrollSeconds,
    );
  }
}

final class MangaReaderPreferences {
  static const _unchanged = Object();

  const MangaReaderPreferences({
    this.mode = MangaReadingMode.rtl,
    this.orientation = MangaReaderOrientation.free,
    this.scaleMode = MangaScaleMode.fitScreen,
    this.zoomStart = MangaZoomStart.automatic,
    this.doublePageMode = MangaDoublePageMode.never,
    this.widePageMode = MangaWidePageMode.none,
    this.tapLayout = MangaTapLayout.rightAndLeft,
    this.background = MangaReaderBackground.black,
    this.filterBlend = MangaFilterBlend.srcOver,
    this.progressPosition = MangaProgressPosition.horizontal,
    this.invertTap = false,
    this.cropBorders = false,
    this.volumeKeys = false,
    this.invertVolume = false,
    this.keepScreenOn = true,
    this.fullscreen = true,
    this.incognito = false,
    this.lowMemory = false,
    this.autoScrollSeconds = 5,
    this.grayscale = false,
    this.invertColors = false,
    this.eInk = false,
    this.customBrightness = false,
    this.brightness = 0.5,
    this.filterColor = 0x00000000,
    this.showInfoBar = false,
    this.pageTransitions = true,
    this.doublePageCoverAlone = true,
    this.webtoonSidePadding = 0,
    this.webtoonAllowZoomOut = true,
    this.webtoonTapLayout,
    this.skipReadChapters = false,
    this.skipDuplicateChapters = false,
    this.skipFilteredChapters = true,
    this.longTapMenu = true,
    this.doubleTapZoom = true,
    this.navigatePan = true,
    this.doubleTapScale = 2.0,
    this.cutoutShortEdges = true,
  });

  final MangaReadingMode mode;
  final MangaReaderOrientation orientation;
  final MangaScaleMode scaleMode;
  final MangaZoomStart zoomStart;
  final MangaDoublePageMode doublePageMode;
  final MangaWidePageMode widePageMode;
  final MangaTapLayout tapLayout;
  final MangaReaderBackground background;
  final MangaFilterBlend filterBlend;
  final MangaProgressPosition progressPosition;
  final bool invertTap;
  final bool cropBorders;
  final bool volumeKeys;
  final bool invertVolume;
  final bool keepScreenOn;
  final bool fullscreen;
  final bool incognito;
  final bool lowMemory;
  final int autoScrollSeconds;
  final bool grayscale;
  final bool invertColors;
  final bool eInk;
  final bool customBrightness;
  final double brightness;
  final int filterColor;
  final bool showInfoBar;
  final bool pageTransitions;
  final bool doublePageCoverAlone;
  final int webtoonSidePadding;
  final bool webtoonAllowZoomOut;
  final MangaTapLayout? webtoonTapLayout;
  final bool skipReadChapters;
  final bool skipDuplicateChapters;
  final bool skipFilteredChapters;
  final bool longTapMenu;
  final bool doubleTapZoom;
  final bool navigatePan;
  final double doubleTapScale;
  final bool cutoutShortEdges;

  MangaReaderPreferences copyWith({
    MangaReadingMode? mode,
    MangaReaderOrientation? orientation,
    MangaScaleMode? scaleMode,
    MangaZoomStart? zoomStart,
    MangaDoublePageMode? doublePageMode,
    MangaWidePageMode? widePageMode,
    MangaTapLayout? tapLayout,
    MangaReaderBackground? background,
    MangaFilterBlend? filterBlend,
    MangaProgressPosition? progressPosition,
    bool? invertTap,
    bool? cropBorders,
    bool? volumeKeys,
    bool? invertVolume,
    bool? keepScreenOn,
    bool? fullscreen,
    bool? incognito,
    bool? lowMemory,
    int? autoScrollSeconds,
    bool? grayscale,
    bool? invertColors,
    bool? eInk,
    bool? customBrightness,
    double? brightness,
    int? filterColor,
    bool? showInfoBar,
    bool? pageTransitions,
    bool? doublePageCoverAlone,
    int? webtoonSidePadding,
    bool? webtoonAllowZoomOut,
    Object? webtoonTapLayout = _unchanged,
    bool? skipReadChapters,
    bool? skipDuplicateChapters,
    bool? skipFilteredChapters,
    bool? longTapMenu,
    bool? doubleTapZoom,
    bool? navigatePan,
    double? doubleTapScale,
    bool? cutoutShortEdges,
  }) => MangaReaderPreferences(
    mode: mode ?? this.mode,
    orientation: orientation ?? this.orientation,
    scaleMode: scaleMode ?? this.scaleMode,
    zoomStart: zoomStart ?? this.zoomStart,
    doublePageMode: doublePageMode ?? this.doublePageMode,
    widePageMode: widePageMode ?? this.widePageMode,
    tapLayout: tapLayout ?? this.tapLayout,
    background: background ?? this.background,
    filterBlend: filterBlend ?? this.filterBlend,
    progressPosition: progressPosition ?? this.progressPosition,
    invertTap: invertTap ?? this.invertTap,
    cropBorders: cropBorders ?? this.cropBorders,
    volumeKeys: volumeKeys ?? this.volumeKeys,
    invertVolume: invertVolume ?? this.invertVolume,
    keepScreenOn: keepScreenOn ?? this.keepScreenOn,
    fullscreen: fullscreen ?? this.fullscreen,
    incognito: incognito ?? this.incognito,
    lowMemory: lowMemory ?? this.lowMemory,
    autoScrollSeconds: autoScrollSeconds ?? this.autoScrollSeconds,
    grayscale: grayscale ?? this.grayscale,
    invertColors: invertColors ?? this.invertColors,
    eInk: eInk ?? this.eInk,
    customBrightness: customBrightness ?? this.customBrightness,
    brightness: brightness ?? this.brightness,
    filterColor: filterColor ?? this.filterColor,
    showInfoBar: showInfoBar ?? this.showInfoBar,
    pageTransitions: pageTransitions ?? this.pageTransitions,
    doublePageCoverAlone: doublePageCoverAlone ?? this.doublePageCoverAlone,
    webtoonSidePadding: webtoonSidePadding ?? this.webtoonSidePadding,
    webtoonAllowZoomOut: webtoonAllowZoomOut ?? this.webtoonAllowZoomOut,
    webtoonTapLayout: identical(webtoonTapLayout, _unchanged)
        ? this.webtoonTapLayout : webtoonTapLayout as MangaTapLayout?,
    skipReadChapters: skipReadChapters ?? this.skipReadChapters,
    skipDuplicateChapters: skipDuplicateChapters ?? this.skipDuplicateChapters,
    skipFilteredChapters: skipFilteredChapters ?? this.skipFilteredChapters,
    longTapMenu: longTapMenu ?? this.longTapMenu,
    doubleTapZoom: doubleTapZoom ?? this.doubleTapZoom,
    navigatePan: navigatePan ?? this.navigatePan,
    doubleTapScale: doubleTapScale ?? this.doubleTapScale,
    cutoutShortEdges: cutoutShortEdges ?? this.cutoutShortEdges,
  );

  Map<String, Object> toJson() => {
    'mode': mode.name,
    'orientation': orientation.name,
    'scaleMode': scaleMode.name,
    'zoomStart': zoomStart.name,
    'doublePageMode': doublePageMode.name,
    'widePageMode': widePageMode.name,
    'tapLayout': tapLayout.name,
    'background': background.name,
    'filterBlend': filterBlend.name,
    'progressPosition': progressPosition.name,
    'invertTap': invertTap,
    'cropBorders': cropBorders,
    'volumeKeys': volumeKeys,
    'invertVolume': invertVolume,
    'keepScreenOn': keepScreenOn,
    'fullscreen': fullscreen,
    'incognito': incognito,
    'lowMemory': lowMemory,
    'autoScrollSeconds': autoScrollSeconds,
    'grayscale': grayscale,
    'invertColors': invertColors,
    'eInk': eInk,
    'customBrightness': customBrightness,
    'brightness': brightness,
    'filterColor': filterColor,
    // 新增字段仅写入非默认值，保留旧侧车内容摘要。
    if (showInfoBar) 'showInfoBar': true,
    if (!pageTransitions) 'pageTransitions': false,
    if (!doublePageCoverAlone) 'doublePageCoverAlone': false,
    if (webtoonSidePadding != 0) 'webtoonSidePadding': webtoonSidePadding,
    if (!webtoonAllowZoomOut) 'webtoonAllowZoomOut': false,
    'webtoonTapLayout': ?webtoonTapLayout?.name,
    if (skipReadChapters) 'skipReadChapters': true,
    if (skipDuplicateChapters) 'skipDuplicateChapters': true,
    if (!skipFilteredChapters) 'skipFilteredChapters': false,
    if (!longTapMenu) 'longTapMenu': false,
    if (!doubleTapZoom) 'doubleTapZoom': false,
    if (!navigatePan) 'navigatePan': false,
    if (doubleTapScale != 2.0) 'doubleTapScale': doubleTapScale,
    if (!cutoutShortEdges) 'cutoutShortEdges': false,
  };

  factory MangaReaderPreferences.fromJson(Map<String, Object?> json) {
    const defaults = MangaReaderPreferences();
    T pick<T extends Enum>(String key, Iterable<T> values, T fallback) {
      for (final choice in values) {
        if (choice.name == json[key]) return choice;
      }
      return fallback;
    }

    bool flag(String key, bool fallback) => switch (json[key]) {
      bool value => value,
      _ => fallback,
    };
    int bounded(String key, int minimum, int maximum, int fallback) => switch (json[key]) {
      int value when value >= minimum && value <= maximum => value,
      _ => fallback,
    };
    return MangaReaderPreferences(
      // 只有单漫设置能跟随默认，全局偏好必须解析为实际模式与方向。
      mode: pick('mode', MangaReadingMode.values.skip(1), defaults.mode),
      orientation: pick('orientation', MangaReaderOrientation.values.skip(1), defaults.orientation),
      scaleMode: pick('scaleMode', MangaScaleMode.values, defaults.scaleMode),
      zoomStart: pick('zoomStart', MangaZoomStart.values, defaults.zoomStart),
      doublePageMode: pick('doublePageMode', MangaDoublePageMode.values, defaults.doublePageMode),
      widePageMode: pick('widePageMode', MangaWidePageMode.values, defaults.widePageMode),
      tapLayout: pick('tapLayout', MangaTapLayout.values, defaults.tapLayout),
      background: pick('background', MangaReaderBackground.values, defaults.background),
      filterBlend: pick('filterBlend', MangaFilterBlend.values, defaults.filterBlend),
      progressPosition: pick('progressPosition', MangaProgressPosition.values, defaults.progressPosition),
      invertTap: flag('invertTap', defaults.invertTap),
      cropBorders: flag('cropBorders', defaults.cropBorders),
      volumeKeys: flag('volumeKeys', defaults.volumeKeys),
      invertVolume: flag('invertVolume', defaults.invertVolume),
      keepScreenOn: flag('keepScreenOn', defaults.keepScreenOn),
      fullscreen: flag('fullscreen', defaults.fullscreen),
      incognito: flag('incognito', defaults.incognito),
      lowMemory: flag('lowMemory', defaults.lowMemory),
      autoScrollSeconds: bounded('autoScrollSeconds', 1, 120, defaults.autoScrollSeconds),
      grayscale: flag('grayscale', defaults.grayscale),
      invertColors: flag('invertColors', defaults.invertColors),
      eInk: flag('eInk', defaults.eInk),
      customBrightness: flag('customBrightness', defaults.customBrightness),
      brightness: switch (json['brightness']) {
        num value when value >= -1 && value <= 1 => value.toDouble(),
        _ => defaults.brightness,
      },
      filterColor: bounded('filterColor', 0, 0xffffffff, defaults.filterColor),
      showInfoBar: flag('showInfoBar', defaults.showInfoBar),
      pageTransitions: flag('pageTransitions', defaults.pageTransitions),
      doublePageCoverAlone: flag('doublePageCoverAlone', defaults.doublePageCoverAlone),
      webtoonSidePadding: bounded('webtoonSidePadding', 0, 25, defaults.webtoonSidePadding),
      webtoonAllowZoomOut: flag('webtoonAllowZoomOut', defaults.webtoonAllowZoomOut),
      webtoonTapLayout: MangaTapLayout.values.where((layout) => layout.name == json['webtoonTapLayout']).firstOrNull,
      skipReadChapters: flag('skipReadChapters', defaults.skipReadChapters),
      skipDuplicateChapters: flag('skipDuplicateChapters', defaults.skipDuplicateChapters),
      skipFilteredChapters: flag('skipFilteredChapters', defaults.skipFilteredChapters),
      longTapMenu: flag('longTapMenu', defaults.longTapMenu),
      doubleTapZoom: flag('doubleTapZoom', defaults.doubleTapZoom),
      navigatePan: flag('navigatePan', defaults.navigatePan),
      doubleTapScale: switch (json['doubleTapScale']) {
        num value when const [1.5, 2.0, 2.5, 3.0].contains(value) => value.toDouble(),
        _ => defaults.doubleTapScale,
      },
      cutoutShortEdges: flag('cutoutShortEdges', defaults.cutoutShortEdges),
    );
  }
}

int mangaMissingChapters(MangaChapterRecord a, MangaChapterRecord b) {
  final x = a.chapterNumber;
  final y = b.chapterNumber;
  if (a.data.volume != b.data.volume || !x.isFinite || !y.isFinite || x <= 0 || y <= 0) return 0;
  final difference = (x.floor() - y.floor()).abs();
  return difference > 0 ? difference - 1 : 0;
}

/// 精确锚点与 ReadingAnchor 一样，只保存原图归一化坐标，按原始页序提交。
final class MangaChapterAnchor {
  const MangaChapterAnchor({
    required this.pageIndex,
    required this.revision,
    required this.sequence,
    this.x = 0.5,
    this.y = 0,
    this.half,
  });

  final int pageIndex;
  final String revision;
  final int sequence;
  final double x;
  final double y;
  final PageHalf? half;
}

final class MangaReaderPageDescriptor {
  const MangaReaderPageDescriptor({required this.pageIndex, this.name = ''});

  final int pageIndex;
  final String name;
}

final class MangaReaderChapterSession {
  const MangaReaderChapterSession({
    required this.chapter,
    required this.pages,
    required this.revision,
    this.anchor,
    this.previous,
    this.next,
    this.offlineChapterIds = const {},
    this.missingBefore = 0,
    this.missingAfter = 0,
    this.onClose,
  });

  final MangaChapterRecord chapter;
  final List<MangaReaderPageDescriptor> pages;
  final String revision;
  final MangaChapterAnchor? anchor;
  final MangaChapterRecord? previous;
  final MangaChapterRecord? next;

  /// 当前章和相邻章的离线图标快照。切章仍须核对最新下载索引和文件。
  final Set<int> offlineChapterIds;
  final int missingBefore;
  final int missingAfter;

  /// 本章页面句柄全部归还后释放阅读租约，预读但未进入的章节也要释放。
  final Future<void> Function()? onClose;
}

final class MangaReaderProgressCommit {
  const MangaReaderProgressCommit({
    required this.chapterId,
    required this.anchor,
    required this.readAt,
    required this.readDuration,
    this.completed = false,
    this.incognito = false,
  });

  final int chapterId;
  final MangaChapterAnchor anchor;

  /// UTC 毫秒时间戳，时长是自上次成功提交之后累积的毫秒增量。
  final int readAt;
  final int readDuration;
  final bool completed;
  final bool incognito;
}

final class MangaReaderPageProbe {
  const MangaReaderPageProbe({
    required this.width,
    required this.height,
    this.exifOrientation = 1,
    this.mode = MangaDecodeMode.scanline,
  });

  final int width;
  final int height;
  final int exifOrientation;
  final MangaDecodeMode mode;
  bool get giant => width > 16384 || height > 16384 || width > 25000000 ~/ height;
  // 在线验图与阅读解码必须采用同一工作区上限。
  int get maxWorkingBytes => giant ? 8 << 20 : 128 << 20;
}

/// source 为包含保护边的解码区域，core 为绘制区域，两者均使用 EXIF 变换前的原图像素。
final class MangaReaderTileSpec {
  const MangaReaderTileSpec({required this.source, MangaRect? core, this.sampleSize = 1}) : core = core ?? source;

  final MangaRect source;
  final MangaRect core;
  final int sampleSize;

  int get outputWidth => (source.width + sampleSize - 1) ~/ sampleSize;
  int get outputHeight => (source.height + sampleSize - 1) ~/ sampleSize;
  int get byteLength => outputWidth * outputHeight * 4;

  @override
  int get hashCode => Object.hash(source, core, sampleSize);
  @override
  bool operator ==(Object other) =>
      other is MangaReaderTileSpec && source == other.source && core == other.core && sampleSize == other.sampleSize;
}

final class MangaReaderTilePixels {
  const MangaReaderTilePixels({required this.pixels, required this.width, required this.height, required this.stride});

  final Uint8List pixels;
  final int width;
  final int height;
  final int stride;
}

abstract interface class MangaReaderPageHandle {
  MangaReaderPageProbe get probe;
  Future<MangaReaderTilePixels> decodeTile(MangaReaderTileSpec spec, MangaRequest request);
  Future<void> close();
}
