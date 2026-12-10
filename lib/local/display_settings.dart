import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/local/font_packs.dart';
import 'package:superxd/local/wallpaper_store.dart';

// wallpaperDirectory 为 null 时不支持自定义壁纸（测试与内存实例）。
// fontPacks 为 null 时不管字体包（测试与内存实例）：字体包里的字体当作已经装好，字体由调用方自己注册。
class DisplaySettings extends ChangeNotifier {
  DisplaySettings.memory({Directory? wallpaperDirectory, this.fontPacks})
    : _database = null,
      _wallpaper = wallpaperDirectory == null ? null : WallpaperStore(wallpaperDirectory) {
    _persisted = _snapshot();
    _watchFontPacks();
  }
  DisplaySettings._(
    this._database,
    this._wallpaper,
    this.fontPacks,
    this._textSize,
    this._paletteId,
    this._fontId,
    this._themeMode,
    this._glassMode,
    this._wallpaperFile,
    this._wallpaperTone,
    this._wallpaperBlur,
    this._wallpaperFade,
    this._classNowCollapsed,
    this._todayScheduleMode,
  ) {
    _persisted = _snapshot();
    _watchFontPacks();
  }
  final Database? _database;
  final WallpaperStore? _wallpaper;
  // 要下载的字体（字体包，人工决策见 domain/font_pack.dart）的本机文件与下载状态，界面页经它显示进度、取消与删除。
  final FontPackLibrary? fontPacks;
  final Lock _saveLock = Lock();
  double _textSize = 0;
  String _paletteId = defaultPaletteId;
  String _fontId = defaultFontId;
  ThemeMode _themeMode = ThemeMode.system;
  String _glassMode = 'auto';
  String? _wallpaperFile;
  String? _wallpaperTone;
  int _wallpaperBlur = defaultWallpaperBlur;
  int _wallpaperFade = 0;
  bool _classNowCollapsed = false;
  String _todayScheduleMode = defaultTodayScheduleMode;
  // 今天页的此刻卡收成一条（用户收起后一直保持，[人工决策] 在 page/today_page.dart 的 _ClassNow）：只是这一块的样子，
  // 改它不通知整个应用重建（同 wallpaperLook），页面单独听；落库同在保存锁里的整份快照。
  late final classNowCollapsed = ValueNotifier<bool>(_classNowCollapsed);
  // [人工决策-2026-12-09 23:09:51] 今天页展示模式（'daily' 日程卡片 / 'week' 垂直周课表）按设备持久保存，
  // 只由今天页单独监听、不触发全应用重建，同 classNowCollapsed 在保存锁内合并整份快照。
  late final todayScheduleMode = ValueNotifier<String>(_todayScheduleMode);
  // 壁纸模糊与淡化的当前外观。拖动滑杆时 previewWallpaper 只改它、不落库，背景单独监听它实时重画，
  // 不重建整个应用；落库后同步为已保存的值。
  late final wallpaperLook = ValueNotifier<({int blur, int fade})>((blur: _wallpaperBlur, fade: _wallpaperFade));
  ThemeMode get themeMode => _themeMode;
  // 字号：为空是跟随系统，否则是字号条上选的实际显示大小（标准字号的倍数，同一个数在每台手机上一样大），人工决策见 textSizeMin。
  double? get textSize => _textSize == 0 ? null : _textSize;
  String get paletteId => _paletteId;
  // 选的字体（保存的设置）；fontInUse 是界面实际用的：选的是字体包而还没装好（升级上来、正在下、文件坏了）时先用默认字体，选择照旧保留。
  String get fontId => _fontId;
  String get fontInUse => fontReady(_fontId) ? _fontId : defaultFontId;
  bool fontReady(String id) {
    final packs = fontPacks;
    return packs == null || !packs.contains(id) || packs.ready(id);
  }
  // 为空是系统字体（交给平台默认：iOS 西文 SF、中文苹方；安卓是系统的默认字体）。
  String? get fontFamily => fontInUse == systemFont ? null : fontFamilies[fontInUse]!;
  String get glassMode => _glassMode;
  bool get supportsWallpaper => _wallpaper != null;
  File? get wallpaperFile => _wallpaperFile == null ? null : _wallpaper?.file(_wallpaperFile!);
  // 色调网格由 theme/wallpaper_tone.dart 编码，这里只原样保存。
  String? get wallpaperTone => _wallpaperTone;
  int get wallpaperBlur => _wallpaperBlur;
  int get wallpaperFade => _wallpaperFade;
  // [人工决策-2026-10-27 21:20:28] 字号改成字号条（用户要求）：条上的数是实际显示大小（100% 是标准），同一个数在每台手机上一样大，
  // 默认跟随系统、拖动后改用自己选的大小（用户选定，同 iOS「仅限此应用」的文字大小；没选「仍是系统字号上的倍数」「固定大小、完全不看系统」）；
  // 最小 100%，跟随系统时系统字号比标准还小也按 100%（用户选定，同项目「文字最小 14px」）；每 5% 一档，最大 200%。
  // 老设置在 v8 换算成看起来不变的值：原来的「标准」跟随系统，较大及以上换成当时的实际大小（系统字号 × 原倍数）。
  // [人工决策-2026-10-28 00:18:15] 最小改为 80%（用户要求，取代上一条的「最小 100%」）：可以拖到比标准小，跟随系统时系统字号比 80% 还小也按 80%；
  // 「文字最小 14px」指标准字号下的设计尺寸，用户自己调小时按比例缩小。推荐范围仍从标准 100% 标起（见 page/text_size_range.dart）。
  // [人工决策-2026-10-31 21:04:58] 用户要「默认大小必须是课表学期视图的左侧栏」，选「跟随系统但不超左侧栏」（未选「只保证标准 100%」「默认改成固定 100%」）：
  // 仍默认跟随系统，但系统字号再大也只放到这台手机的推荐上限 followLimit（推荐上限同时改成左侧栏还放得下的最大字号，见 text_size_range.dart），
  // 同 iOS 应用给系统字号设上限；想更大在字号条上自己拖。followLimit 由组合根按页面规则量好传进来（本层不认识页面）。
  static const textSizeMin = .8;
  static const textSizeMax = 2.0;
  static const textSizeStep = .05;
  static double effectiveTextSize(double? chosen, double system, {required double followLimit}) => chosen ?? math.max(textSizeMin, math.min(system, followLimit));
  static double snapTextSize(double value) => (value.clamp(textSizeMin, textSizeMax) / textSizeStep).round() * 5 / 100;
  static bool knownTextSize(double value) => value == 0 || value >= textSizeMin && value <= textSizeMax;
  // [人工决策-2026-10-27 20:11:01] 删掉苔灰配色（用户要求），剩雾蓝、藕粉、暮紫、燕麦四套；存着苔灰的在 v7 升级时换成默认的雾蓝，
  // 好友分享的界面配置里是苔灰时按不支持的配色跳过。
  static const paletteIds = ['mist', 'rose', 'dusk', 'oat'];
  // [人工决策-2026-10-22 21:44:49] 默认配色由苔灰改为雾蓝（用户要求）：只改默认值、不动已存的设置——新装与从没存过显示设置的升级后是雾蓝，
  // 存过任何一项显示设置的（整份快照连当时的苔灰一起存了）保持原样（用户选定，未选「只给新装」「苔灰的全换成雾蓝」）。苔灰本身已在 10-27 删掉（见上一条）。
  // 启动窗口底色（android res 的 launch_background）跟着默认配色走。
  static const defaultPaletteId = 'mist';
  // off 关闭（实色）：11-16 加，人工决策见 theme/campus_glass_tier.dart。
  static const glassModes = ['auto', 'full', 'reduced', 'off'];
  static const todayScheduleModes = ['daily', 'week'];
  static const defaultTodayScheduleMode = 'daily';
  // 壁纸模糊与淡化为 0–100 的连续量（v6 起；此前是三档下标，升级时按原效果换算）；默认轻度模糊、不额外淡化。
  static const wallpaperMax = 100;
  static const defaultWallpaperBlur = 27;
  static const wallpaperMaxBytes = WallpaperStore.maxBytes;
  static const fontFamilies = {
    'maple': 'Maple Mono NF CN',
    'serif': 'Noto Serif SC',
  };
  // [人工决策-2026-10-26 21:40:32] iOS 可用系统字体（西文 SF、中文苹方），字体列表多一项「系统字体」；安卓没有这一项（这半句已被下面 2026-11-11 那条取代）。
  // [人工决策-2026-10-27 20:11:01] iOS 默认字体改回 Maple（用户要求，取代上一条的「iOS 新装默认系统字体」），系统字体仍可选；
  // iOS 上存着系统字体的在 v7 升级时一次性换成 Maple（用户选定：iOS 测试包 10-26 才有，存着的系统字体基本是默认值、分不清谁主动选的；未选「只改默认值」），
  // 之后再选系统字体的不再改动。
  // [人工决策-2026-11-11 13:04:38] 安卓也开放「系统字体」（用户 2026-11-10 追加的决定，取代 10-26 那条里「安卓没有这一项」的半句；iOS 部分与 10-27 默认 Maple 不变）：
  // 默认仍是 Maple；安卓的系统字体是系统设置里的默认字体（国产系统多是厂商字体），好友分享的界面配置里是系统字体时安卓也认。
  static const systemFont = 'system';
  static bool get supportsSystemFont => defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.android || campusIsOhos;
  static const defaultFontId = 'maple';
  static bool knownFont(String id) => fontFamilies.containsKey(id) || id == systemFont && supportsSystemFont;

  // systemTextScale 是这时的系统字号，只在 v8 换算老字号时用；默认读窗口的。
  // fontPacks 给了时，选的是字体包就在这里（首帧之前）核对本机文件并注册好，缺了或坏了先用默认字体（见 fontInUse）。
  static Future<DisplaySettings> open({String? databasePath, Directory? wallpaperDirectory, double? systemTextScale, FontPackLibrary? fontPacks}) async {
    final system = systemTextScale ?? ui.PlatformDispatcher.instance.textScaleFactor;
    // 单实例并回滚遗留的事务：退出再进入时接回旧引擎留下的连接（人工决策见 account_store.dart 的 open）。
    final targetPath = databasePath ?? path.join(await getDatabasesPath(), 'display_settings.db');
    final db = await databaseFactory.openDatabase(
      targetPath,
      options: OpenDatabaseOptions(version: 10, rollbackActiveTransactionOnOpen: true,
      onConfigure: (db) async {
        if (!campusIsOhos && targetPath != inMemoryDatabasePath && !targetPath.startsWith(':memory:')) {
          await db.rawQuery('PRAGMA journal_mode = WAL');
          await db.execute('PRAGMA synchronous = NORMAL');
        }
      },
      onCreate: (db, _) async {
        await db.execute(
          "CREATE TABLE display_settings (id INTEGER PRIMARY KEY CHECK(id=1), text_scale REAL NOT NULL, palette_id TEXT NOT NULL DEFAULT '$defaultPaletteId', font_id TEXT NOT NULL DEFAULT 'maple', theme_mode TEXT NOT NULL DEFAULT 'system', glass_mode TEXT NOT NULL DEFAULT 'auto', wallpaper_file TEXT, wallpaper_tone TEXT, wallpaper_blur INTEGER NOT NULL DEFAULT $defaultWallpaperBlur, wallpaper_fade INTEGER NOT NULL DEFAULT 0, class_now_collapsed INTEGER NOT NULL DEFAULT 0, today_schedule_mode TEXT NOT NULL DEFAULT '$defaultTodayScheduleMode')",
        );
      },
      onUpgrade: (db, oldVersion, _) async {
        if (oldVersion < 2) {
          await db.execute(
            "ALTER TABLE display_settings ADD COLUMN palette_id TEXT NOT NULL DEFAULT 'sage'",
          );
          await db.execute(
            "ALTER TABLE display_settings ADD COLUMN font_id TEXT NOT NULL DEFAULT 'maple'",
          );
        }
        if (oldVersion < 3) {
          await db.execute(
            "ALTER TABLE display_settings ADD COLUMN theme_mode TEXT NOT NULL DEFAULT 'system'",
          );
        }
        if (oldVersion < 4) {
          await db.execute(
            "ALTER TABLE display_settings ADD COLUMN glass_mode TEXT NOT NULL DEFAULT 'auto'",
          );
        }
        if (oldVersion < 5) {
          await db.execute('ALTER TABLE display_settings ADD COLUMN wallpaper_file TEXT');
          await db.execute('ALTER TABLE display_settings ADD COLUMN wallpaper_tone TEXT');
          await db.execute('ALTER TABLE display_settings ADD COLUMN wallpaper_blur INTEGER NOT NULL DEFAULT 1');
          await db.execute('ALTER TABLE display_settings ADD COLUMN wallpaper_fade INTEGER NOT NULL DEFAULT 0');
        }
        if (oldVersion < 6) {
          // 三档下标换成连续量，观感基本不变：模糊 sigma 0/8/20、淡化“下限之上再加 .2/.4”按常见下限约 .4 换算的百分比。
          await db.execute(
            'UPDATE display_settings SET wallpaper_blur = CASE wallpaper_blur WHEN 0 THEN 0 WHEN 2 THEN 67 ELSE $defaultWallpaperBlur END, '
            'wallpaper_fade = CASE wallpaper_fade WHEN 1 THEN 33 WHEN 2 THEN 67 ELSE 0 END',
          );
        }
        if (oldVersion < 7) {
          // 苔灰删掉后换成默认的雾蓝；iOS 上存着的系统字体一次性换成 Maple（安卓存不进系统字体，这句不影响安卓），人工决策见常量处。
          await db.execute("UPDATE display_settings SET palette_id = '$defaultPaletteId' WHERE palette_id = 'sage'");
          await db.execute("UPDATE display_settings SET font_id = 'maple' WHERE font_id = '$systemFont'");
        }
        if (oldVersion < 8) {
          // 字号从「系统字号上的倍数」改成实际显示大小（0 是跟随系统），看起来不变：原来的标准跟随系统，较大及以上换成系统字号 × 原倍数（人工决策见 textSizeMin）。
          await db.execute('UPDATE display_settings SET text_scale = CASE WHEN text_scale <= 1 THEN 0 ELSE MIN($textSizeMax, MAX($textSizeMin, ROUND(text_scale * $system * 20) / 20.0)) END');
        }
        if (oldVersion < 9) {
          await db.execute('ALTER TABLE display_settings ADD COLUMN class_now_collapsed INTEGER NOT NULL DEFAULT 0');
        }
        if (oldVersion < 10) {
          await db.execute("ALTER TABLE display_settings ADD COLUMN today_schedule_mode TEXT NOT NULL DEFAULT '$defaultTodayScheduleMode'");
        }
      },
    ));
    final rows = await db.query('display_settings', where: 'id = 1', limit: 1);
    final row = rows.firstOrNull;
    final scale = row?['text_scale'];
    final palette = row?['palette_id'];
    final font = row?['font_id'];
    final mode = row?['theme_mode'];
    final glass = row?['glass_mode'];
    final wallpaper = wallpaperDirectory == null ? null : WallpaperStore(wallpaperDirectory);
    final file = row?['wallpaper_file'], tone = row?['wallpaper_tone'];
    final blur = row?['wallpaper_blur'], fade = row?['wallpaper_fade'], collapsed = row?['class_now_collapsed'], scheduleMode = row?['today_schedule_mode'];
    // 文件被外部删除、或缺少色调网格时按未设置处理，落库并清掉残留文件。
    final hasWallpaper = wallpaper != null && file is String && tone is String && await wallpaper.file(file).exists();
    final fontId = font is String && knownFont(font) ? font : defaultFontId;
    await fontPacks?.open(fontId);
    final settings = DisplaySettings._(
      db,
      wallpaper,
      fontPacks,
      scale is num && knownTextSize(scale.toDouble()) ? (scale == 0 ? 0.0 : snapTextSize(scale.toDouble())) : 0.0,
      palette is String && paletteIds.contains(palette) ? palette : defaultPaletteId,
      fontId,
      ThemeMode.values.where((value) => value.name == mode).firstOrNull ??
          ThemeMode.system,
      glass is String && glassModes.contains(glass) ? glass : 'auto',
      hasWallpaper ? file : null,
      hasWallpaper ? tone : null,
      blur is int && blur >= 0 && blur <= wallpaperMax ? blur : defaultWallpaperBlur,
      fade is int && fade >= 0 && fade <= wallpaperMax ? fade : 0,
      collapsed == 1,
      scheduleMode is String && todayScheduleModes.contains(scheduleMode) ? scheduleMode : defaultTodayScheduleMode,
    );
    if (file != null && !hasWallpaper) {
      await db.update('display_settings', {'wallpaper_file': null, 'wallpaper_tone': null}, where: 'id = 1');
    }
    // 启动时清理异常中断留下的旧文件；清理失败不影响启动。
    await wallpaper?.prune(settings._wallpaperFile).catchError((Object error, StackTrace stack) {
      campusLog('[DisplaySettings] action=prune_wallpaper errorType=${error.runtimeType}\n$stack');
    });
    return settings;
  }

  // 为空回到跟随系统；否则按 5% 一档取整，夹在 100%–200%。
  Future<void> setTextSize(double? value) {
    if (value != null && !value.isFinite) throw ArgumentError.value(value, 'textSize');
    return _save(textSize: value == null ? 0 : snapTextSize(value));
  }

  Future<void> setPalette(String value) {
    if (!paletteIds.contains(value)) {
      throw ArgumentError.value(value, 'palette');
    }
    return _save(paletteId: value);
  }

  Future<void> setFont(String value) {
    if (!knownFont(value)) {
      throw ArgumentError.value(value, 'font');
    }
    return _save(fontId: value);
  }

  // 界面页点选字体：字体包里的先下载、核对、注册好再换上（进度在界面页原地显示，可取消）；换成别的字体时作罢正在下的包，
  // 下载期间又点了别的，下完也不再换过去。下载失败或取消时选择不变。
  String? _choosing;
  Future<void> chooseFont(String value) async {
    if (!knownFont(value)) throw ArgumentError.value(value, 'font');
    _choosing = value;
    _cancelPacksBut(value);
    final packs = fontPacks;
    if (packs != null && packs.contains(value) && !packs.ready(value) && !await packs.install(value)) return;
    if (_choosing != value) return;
    _choosing = null;
    await setFont(value);
  }

  // 选着的字体包还没装好时下载并装上（升级上来原先选着衬线的、套用了好友配置的），装好界面就换过去；失败只留在状态里，下次启动再试。
  // 组合根在同意协议与政策之后调；没配中转（下不了）时什么也不做。
  Future<void> ensureFontPack() async {
    final packs = fontPacks, id = _fontId;
    if (packs == null || !packs.contains(id) || packs.ready(id) || !packs.downloadable) return;
    await packs.install(id);
  }

  // 删除下载的字体包（界面页⋯菜单里确认后）：正在用它就先换回默认字体，再删文件；之后这一项回到未下载，可以再下。
  Future<void> deleteFontPack(String id) async {
    final packs = fontPacks!;
    if (_choosing == id) _choosing = null;
    if (_fontId == id) await setFont(defaultFontId);
    await packs.delete(id);
  }

  void _cancelPacksBut(String id) {
    for (final pack in fontPacks?.packs.keys ?? const <String>[]) {
      if (pack != id) fontPacks!.cancel(pack);
    }
  }

  // 字体包装好或删掉时，正在用的字体变了才通知（下载进度每变一次都通知字体包，不让整个应用跟着重建）。
  String? _shownFont;
  void _watchFontPacks() {
    _shownFont = fontInUse;
    fontPacks?.addListener(_onFontPacks);
  }

  void _onFontPacks() {
    if (fontInUse == _shownFont) return;
    _shownFont = fontInUse;
    notifyListeners();
  }

  // [人工决策-2026-09-27 18:22:49] 新旧安装默认跟随系统，可手动浅色/深色；模式属于设备，和配色字体字号锁内合并持久化，切账号保留。
  Future<void> setThemeMode(ThemeMode value) => _save(themeMode: value);

  Future<void> setGlassMode(String value) {
    if (!glassModes.contains(value)) throw ArgumentError.value(value, 'glass');
    return _save(glassMode: value);
  }

  // 拖动中的实时预览：只改 wallpaperLook，不落库、不通知整个应用；停手后用 setWallpaperLook 保存。
  void previewWallpaper({int? blur, int? fade}) {
    final next = (blur: blur ?? wallpaperLook.value.blur, fade: fade ?? wallpaperLook.value.fade);
    _checkLook(next);
    wallpaperLook.value = next;
  }

  // 保存壁纸模糊与淡化（0–100）。外观立即更新，落库在保存锁内排队完成；落库后不回写外观，
  // 否则保存期间继续拖动的预览会被拽回刚保存的旧值。
  Future<void> setWallpaperLook({required int blur, required int fade}) {
    final look = (blur: blur, fade: fade);
    _checkLook(look);
    wallpaperLook.value = look;
    return _save(wallpaperBlur: blur, wallpaperFade: fade);
  }

  // 此刻卡收起或展开：外观立即更新，落库在保存锁内排队（见 classNowCollapsed）。
  Future<void> setClassNowCollapsed(bool value) {
    classNowCollapsed.value = value;
    _apply(classNowCollapsed: value);
    return _saveLock.synchronized(_persist);
  }

  // 今天页课表展示模式（'daily' / 'week'）：外观立即更新，落库在保存锁内排队（见 todayScheduleMode）。
  Future<void> setTodayScheduleMode(String value) {
    if (!todayScheduleModes.contains(value)) throw ArgumentError.value(value, 'todayScheduleMode');
    todayScheduleMode.value = value;
    _apply(todayScheduleMode: value);
    return _saveLock.synchronized(_persist);
  }

  void _checkLook(({int blur, int fade}) look) {
    if (look.blur < 0 || look.blur > wallpaperMax || look.fade < 0 || look.fade > wallpaperMax) throw ArgumentError.value(look, 'look');
  }

  // 复制图片、落库、删旧文件在同一把锁内完成，连续换图不会删掉刚导入的文件。
  Future<void> setWallpaper(String source, String tone) {
    final wallpaper = _wallpaper;
    if (wallpaper == null) throw StateError('不支持自定义壁纸');
    return _saveLock.synchronized(() async {
      final name = await wallpaper.import(source);
      _apply(wallpaperFile: name, wallpaperTone: tone);
      await _persist();
      await wallpaper.prune(name);
    });
  }

  Future<void> clearWallpaper() {
    _apply(clearWallpaper: true);
    return _saveLock.synchronized(() async {
      await _persist();
      await _wallpaper?.prune(null);
    });
  }

  late ({
    double textSize,
    String paletteId,
    String fontId,
    ThemeMode themeMode,
    String glassMode,
    String? wallpaperFile,
    String? wallpaperTone,
    int wallpaperBlur,
    int wallpaperFade,
    bool classNowCollapsed,
    String todayScheduleMode,
  }) _persisted;

  ({
    double textSize,
    String paletteId,
    String fontId,
    ThemeMode themeMode,
    String glassMode,
    String? wallpaperFile,
    String? wallpaperTone,
    int wallpaperBlur,
    int wallpaperFade,
    bool classNowCollapsed,
    String todayScheduleMode,
  }) _snapshot() => (
    textSize: _textSize,
    paletteId: _paletteId,
    fontId: _fontId,
    themeMode: _themeMode,
    glassMode: _glassMode,
    wallpaperFile: _wallpaperFile,
    wallpaperTone: _wallpaperTone,
    wallpaperBlur: _wallpaperBlur,
    wallpaperFade: _wallpaperFade,
    classNowCollapsed: _classNowCollapsed,
    todayScheduleMode: _todayScheduleMode,
  );

  // [人工决策-2026-09-25 17:43:48] 配色/字体/字号属于设备，切账号保留；锁内合并完整快照，防快速切换覆盖其他设置。
  // 内存态与监听通知先同步更新（冷启动后数据库线程忙时点选项也第一帧立即生效），完整快照落库在 _saveLock 内串行合并完成。
  Future<void> _save({
    double? textSize,
    String? paletteId,
    String? fontId,
    ThemeMode? themeMode,
    String? glassMode,
    int? wallpaperBlur,
    int? wallpaperFade,
  }) {
    _apply(
      textSize: textSize,
      paletteId: paletteId,
      fontId: fontId,
      themeMode: themeMode,
      glassMode: glassMode,
      wallpaperBlur: wallpaperBlur,
      wallpaperFade: wallpaperFade,
    );
    return _saveLock.synchronized(_persist);
  }

  void _apply({
    double? textSize,
    String? paletteId,
    String? fontId,
    ThemeMode? themeMode,
    String? glassMode,
    String? wallpaperFile,
    String? wallpaperTone,
    int? wallpaperBlur,
    int? wallpaperFade,
    bool? classNowCollapsed,
    String? todayScheduleMode,
    bool clearWallpaper = false,
  }) {
    final nextTextSize = textSize ?? _textSize,
        nextPalette = paletteId ?? _paletteId,
        nextFont = fontId ?? _fontId,
        nextMode = themeMode ?? _themeMode,
        nextGlass = glassMode ?? _glassMode,
        nextFile = clearWallpaper ? null : wallpaperFile ?? _wallpaperFile,
        nextTone = clearWallpaper ? null : wallpaperTone ?? _wallpaperTone,
        nextBlur = wallpaperBlur ?? _wallpaperBlur,
        nextFade = wallpaperFade ?? _wallpaperFade,
        nextCollapsed = classNowCollapsed ?? _classNowCollapsed,
        nextScheduleMode = todayScheduleMode ?? _todayScheduleMode;
    // 只有今天页局部偏好变了时只落库、不通知整个应用（见 classNowCollapsed、todayScheduleMode）。
    final appearance = nextTextSize != _textSize ||
        nextPalette != _paletteId ||
        nextFont != _fontId ||
        nextMode != _themeMode ||
        nextGlass != _glassMode ||
        nextFile != _wallpaperFile ||
        nextTone != _wallpaperTone ||
        nextBlur != _wallpaperBlur ||
        nextFade != _wallpaperFade;
    if (!appearance && nextCollapsed == _classNowCollapsed && nextScheduleMode == _todayScheduleMode) return;
    _textSize = nextTextSize;
    _paletteId = nextPalette;
    _fontId = nextFont;
    _themeMode = nextMode;
    _glassMode = nextGlass;
    _wallpaperFile = nextFile;
    _wallpaperTone = nextTone;
    _wallpaperBlur = nextBlur;
    _wallpaperFade = nextFade;
    _classNowCollapsed = nextCollapsed;
    _todayScheduleMode = nextScheduleMode;
    if (!appearance) return;
    _shownFont = fontInUse;
    notifyListeners();
  }

  // 把最新完整快照写入数据库，调用方须已持有 _saveLock；并发连改已被上一轮顺带落库时不重复写。
  Future<void> _persist() async {
    final target = _snapshot();
    if (target == _persisted) return;
    try {
      await _database?.insert('display_settings', {
        'id': 1,
        'text_scale': target.textSize,
        'palette_id': target.paletteId,
        'font_id': target.fontId,
        'theme_mode': target.themeMode.name,
        'glass_mode': target.glassMode,
        'wallpaper_file': target.wallpaperFile,
        'wallpaper_tone': target.wallpaperTone,
        'wallpaper_blur': target.wallpaperBlur,
        'wallpaper_fade': target.wallpaperFade,
        'class_now_collapsed': target.classNowCollapsed ? 1 : 0,
        'today_schedule_mode': target.todayScheduleMode,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      _persisted = target;
    } catch (_) {
      if (_snapshot() == target) {
        _textSize = _persisted.textSize;
        _paletteId = _persisted.paletteId;
        _fontId = _persisted.fontId;
        _themeMode = _persisted.themeMode;
        _glassMode = _persisted.glassMode;
        _wallpaperFile = _persisted.wallpaperFile;
        _wallpaperTone = _persisted.wallpaperTone;
        _wallpaperBlur = _persisted.wallpaperBlur;
        _wallpaperFade = _persisted.wallpaperFade;
        _classNowCollapsed = _persisted.classNowCollapsed;
        _todayScheduleMode = _persisted.todayScheduleMode;
        classNowCollapsed.value = _persisted.classNowCollapsed;
        todayScheduleMode.value = _persisted.todayScheduleMode;
        wallpaperLook.value = (blur: _persisted.wallpaperBlur, fade: _persisted.wallpaperFade);
        _shownFont = fontInUse;
        notifyListeners();
      }
      rethrow;
    }
  }
  Future<void> close() async {
    await _database?.close();
    dispose();
  }

  @override
  void dispose() {
    fontPacks?.removeListener(_onFontPacks);
    wallpaperLook.dispose();
    classNowCollapsed.dispose();
    todayScheduleMode.dispose();
    super.dispose();
  }
}

class DisplayScope extends InheritedNotifier<DisplaySettings> {
  const DisplayScope({
    super.key,
    required DisplaySettings settings,
    required super.child,
  }) : super(notifier: settings);
  static DisplaySettings of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DisplayScope>()!.notifier!;
  // 只取、不跟着外观变化重建（页面只听其中某一项时用，如今天页的此刻卡听 classNowCollapsed）；没有时为空（测试）。
  static DisplaySettings? read(BuildContext context) => context.getInheritedWidgetOfExactType<DisplayScope>()?.notifier;
}

// [人工决策-2026-10-23 16:48:13] 改应用字号时连续过渡（用户反馈从大字号切到小字号整页跳动、按钮变形，要「流畅优雅的自然变形」）：
// 以前新字号在一帧里整体生效，内容一下变矮、滚动位置被截断，按钮里的文字瞬间变小而勾号让位动画还按旧尺寸在播。
// 现在把字号在 duration 内平滑插值，全应用的文字、按钮、卡片跟着一起连续缩放（同 iOS 改文字大小时界面连续变化）；
// 界面页另用 theme 的 CampusAnchoredScrollController 让点的那一项停在手指下。减少动画时直接换。
// 字号条上选的大小（为空跟随系统，最小 80%，跟随时最多到 followLimit）按线性缩放交给全应用，人工决策见 DisplaySettings.textSizeMin。
class CampusTextScale extends StatelessWidget {
  const CampusTextScale({super.key, required this.textSize, required this.followLimit, required this.child});
  final double? textSize;
  final double followLimit;
  final Widget child;
  static const duration = Duration(milliseconds: 280);

  // 系统字号（标准字号的倍数）：这下面的 MediaQuery 已换成字号条的大小，界面页要系统本来的从这里取。
  static double systemOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_SystemTextScale>()?.value ?? MediaQuery.textScalerOf(context).scale(14) / 14;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final system = media.textScaler.scale(14) / 14;
    return _SystemTextScale(
      value: system,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: DisplaySettings.effectiveTextSize(textSize, system, followLimit: followLimit)),
        duration: media.disableAnimations ? Duration.zero : duration,
        curve: Curves.easeInOutCubic,
        builder: (context, value, child) => MediaQuery(data: media.copyWith(textScaler: TextScaler.linear(value)), child: child!),
        child: child,
      ),
    );
  }
}

class _SystemTextScale extends InheritedWidget {
  const _SystemTextScale({required this.value, required super.child});
  final double value;
  @override
  bool updateShouldNotify(_SystemTextScale oldWidget) => oldWidget.value != value;
}
