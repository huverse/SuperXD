// 依 Mihon e4329370 (Apache-2.0) 的 viewer_flags 字段与阅读模式语义独立实现。
import 'dart:typed_data';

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
