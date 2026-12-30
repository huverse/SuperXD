import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart' hide VideoTrack;

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/toolbox/cinema/cinema_playback_truth.dart';

// [人工决策-2026-11-21 19:50:59] 电影院的播放内核（用户选「安卓默认改用 ExoPlayer」并加「允许用户自己切换播放内核」，说按最佳实践做）：
// 11-21 真机对照（华为，硬解）：跳到没看过的位置 mpv 中位 7.1 秒、ExoPlayer 3.3 秒（6 次全快）；往前、往回小段拖动两边都在 1 秒内；
// 回到很早看过的位置 mpv 0.8 秒、ExoPlayer 2.8 秒（ExoPlayer 只留 backBuffer 那么长的回看）。mpv 慢在 FFmpeg 的 HLS 跳转按清单时间找分片、
// 再按分片里的时间戳往后读到目标（这类片源两者差十几秒，多读好几个分片）。按此：
// - 安卓默认系统播放器（video_player 的 ExoPlayer，回看缓冲 backBuffer），iOS 默认 mpv（系统播放器 AVPlayer 没在 iPhone 上验过）；
// - 播放页「播放内核」可以换，记在本机（设备级，清除数据时删）；换了立即在当前位置用新内核重开；
// - 系统播放器在出首帧之前打不开（格式不支持、初始化失败、首帧前报错）时，这一页自动退回 mpv 再开一次（日志记 engine_fallback）。
// [人工决策-2026-12-04 23:10:44] 用户报「手动切到 ExoPlayer 马上又自动换回 mpv」（原来手动换内核也会自动退回、不说一声），选「手动选的不换回」：
// - 在「播放内核」里手动选过之后，这一页不再自动换内核：系统播放器打不开就停在它、原地写打不开并给「改用 mpv」（点了同手动选 mpv、记在本机）；
// - 按默认或本机记下的选择进页面时照旧自动退回 mpv，但弹提示条说一句。同主流做法：用户明确选的设置不被自动推翻，自动兜底要让人知道。
// - 打不开的原因（平台异常的错误码与原话，地址打码）进错误记录，不开开发者模式也留证据（12-04 那份诊断包里只有异常类型，查不出为什么打不开）。
// 控件、手势、本机代理、换源与续播不变，只换底下的内核；两边按同一个 CinemaEngine 接口（字段名照 media_kit，播放页与控件只换类型）。

enum CinemaEngineKind {
  system,
  mpv;

  // 菜单里写的名字：安卓上系统播放器就是 ExoPlayer，iOS 与鸿蒙均写系统播放器。
  String get label => switch (this) {
    CinemaEngineKind.system => defaultTargetPlatform == TargetPlatform.iOS || campusIsOhos ? '系统播放器' : 'ExoPlayer',
    CinemaEngineKind.mpv => 'mpv',
  };
}

// 当前平台是否支持 libmpv（media_kit 原生加载器暂不支持 HarmonyOS）。
bool get cinemaSupportsMpv => !campusIsOhos;

// 当前平台可选的播放内核列表：HarmonyOS 仅提供系统播放器，其余平台支持系统播放器与 mpv。
List<CinemaEngineKind> get cinemaAvailableEngines =>
    cinemaSupportsMpv ? CinemaEngineKind.values : const [CinemaEngineKind.system];

// 没选过时用哪个：安卓与原生鸿蒙默认系统播放器，其余 mpv。
CinemaEngineKind get cinemaDefaultEngine => defaultTargetPlatform == TargetPlatform.android || campusIsOhos ? CinemaEngineKind.system : CinemaEngineKind.mpv;

// 本机记下的选择（CinemaService.enginePreference）→ 内核；没记过、认不出或当前平台不支持时用默认。
CinemaEngineKind cinemaEngineOf(String? saved) => cinemaAvailableEngines.where((kind) => kind.name == saved).firstOrNull ?? cinemaDefaultEngine;

// 动漫与普通影院独立保存。未选过和设备不支持的内核均遵循平台默认值。
CinemaEngineKind animePlaybackEngine(int saved) =>
    saved >= 0 && saved < CinemaEngineKind.values.length ? cinemaEngineOf(CinemaEngineKind.values[saved].name) : cinemaDefaultEngine;

// 测试用：换掉真的内核（真的要 libmpv 或系统播放器的原生实现），同 Flutter 的 debugDefaultTargetPlatformOverride。
@visibleForTesting
CinemaEngine Function(CinemaEngineKind kind)? debugCinemaEngineFactory;

CinemaEngine createCinemaEngine(CinemaEngineKind kind) => _createEngine(kind, anime: false);

// [人工决策-2026-12-24 17:20:00] 缓存、断流重连和变速保调仅用于动漫模式的 mpv。
CinemaEngine createAnimeCinemaEngine(CinemaEngineKind kind) => _createEngine(kind, anime: true);

CinemaEngine _createEngine(CinemaEngineKind kind, {required bool anime}) {
  final effective = cinemaAvailableEngines.contains(kind) ? kind : cinemaDefaultEngine;
  return debugCinemaEngineFactory?.call(effective) ??
      (effective == CinemaEngineKind.system ? CinemaSystemEngine() : CinemaMpvEngine(anime: anime));
}

// 系统播放器打不开（播放页据此退回 mpv 或原地报打不开）；message 是原因，只进日志、记之前打码。
class CinemaEngineException implements Exception {
  const CinemaEngineException(this.message);
  final String message;
  @override
  String toString() => 'CinemaEngineException: $message';
}

// 某一刻的状态（字段名与含义照 media_kit 的 PlayerState：音量 0–100，buffer 是往前缓冲到哪）。
class CinemaEngineState {
  const CinemaEngineState({this.position = Duration.zero, this.duration = Duration.zero, this.buffer = Duration.zero, this.playing = false, this.volume = 100, this.rate = 1, this.width, this.height});
  final Duration position;
  final Duration duration;
  final Duration buffer;
  final bool playing;
  final double volume;
  final double rate;
  final int? width;
  final int? height;
}

class CinemaEngineStreams {
  const CinemaEngineStreams({required this.position, required this.duration, required this.playing, required this.buffering, required this.completed, required this.error, required this.width, required this.height, this.renderedFrame});
  final Stream<Duration> position;
  final Stream<Duration> duration;
  final Stream<bool> playing;
  final Stream<bool> buffering;
  final Stream<bool> completed;
  final Stream<String> error;
  final Stream<int?> width;
  final Stream<int?> height;
  final Stream<bool>? renderedFrame;
}

abstract class CinemaEngine {
  CinemaEngineKind get kind;
  CinemaEngineState get state;
  CinemaEngineStreams get stream;
  // 正在放的媒体地址（播放页据此认事件是不是这一次交出去的，换集、重新载入时旧视频晚到的事件不算）。
  String? get currentUri;
  // 真实能本地跳转的缓存段（明确没有为空列表，读不到为 null，见 cinema_playback_truth.dart）。
  ValueListenable<List<(Duration, Duration)>?> get seekable;
  // 网络层最近的下载速率（字节每秒），问不到为空（系统播放器不报）；开发者模式下卡顿时记。
  int? get inputRate;
  // 打开一个媒体，start 大于零从那里开始；playlist 是 HLS 清单（本机代理的地址没有 .m3u8 后缀，系统播放器要明说）。
  Future<void> open(String uri, Map<String, String> headers, {Duration start = Duration.zero, bool playlist = false});
  Future<void> seek(Duration target);
  Future<void> playOrPause();
  Future<void> setRate(double rate);
  Future<void> setVolume(double volume);
  // 画面：fit 是铺法，ratio 不为空时按这个比例铺满（画面比例菜单）。
  Widget view({required BoxFit fit, double? ratio});
  // 开发者模式的跳转计时（命令交出前调，见 CinemaPlaybackTruth.begin）；换媒体时 resetSeeks 放弃还在等的。
  Future<CinemaSeekResult> beginSeek(Duration target);
  void resetSeeks();
  // 开发者模式首帧时记一次：哪个内核、解码器与版本。
  Future<String> describe();
  Future<void> dispose();
}

/// 正式内核分两步起播。准备时保持暂停，前台代次和媒体资格由页面复核。
abstract interface class CinemaPreparedEngine {
  Future<void> prepareMedia(
    String uri,
    Map<String, String> headers, {
    Duration start = Duration.zero,
    bool playlist = false,
    bool local = false,
  });
  Future<void> setPlaying(bool play);
}

/// 仅接收实际画面回执。没有该能力的内核由会话核对媒体时钟推进。
abstract interface class CinemaRenderedFrame {
  bool get hasRenderedFrame;
  /// 最近一次实际送显画面时的媒体位置；未送显或跳转失效后为空。
  Duration? get renderedFramePosition;
}

extension CinemaEnginePreparation on CinemaEngine {
  Future<void> prepareMedia(
    String uri,
    Map<String, String> headers, {
    Duration start = Duration.zero,
    bool playlist = false,
    bool local = false,
  }) {
    if (this case final CinemaPreparedEngine prepared) {
      return prepared.prepareMedia(uri, headers, start: start, playlist: playlist, local: local);
    }
    return local ? openLocal(uri, start: start) : open(uri, headers, start: start, playlist: playlist);
  }

  Future<void> setPlaying(bool play) {
    if (this case final CinemaPreparedEngine prepared) return prepared.setPlaying(play);
    return state.playing == play ? Future<void>.value() : playOrPause();
  }
}

// [人工决策-2026-12-23 19:05:06] 动漫模式按能力启用可选功能，普通影院沿用原接口和内核选择。
class CinemaEngineCapabilities {
  const CinemaEngineCapabilities({
    this.local = false,
    this.audioTracks = false,
    this.videoTracks = false,
    this.subtitleTracks = false,
    this.subtitleText = false,
    this.shaders = false,
    this.capture = false,
    this.systemSuperResolution = false,
  });

  final bool local;
  final bool audioTracks;
  final bool videoTracks;
  final bool subtitleTracks;
  final bool subtitleText;
  final bool shaders;
  final bool capture;
  // 鸿蒙系统超分的独立入口，接通原生能力前保持关闭。
  final bool systemSuperResolution;
}

class CinemaTrack {
  const CinemaTrack({required this.id, required this.label, this.selected = false});

  final String id;
  final String label;
  final bool selected;
}

String _trackLabel(String fallback, String? title, {String? language, int? height}) {
  final parts = {
    if (height != null && height > 0) '${height}p',
    if (title != null && title.trim().isNotEmpty) title.trim(),
    if (language != null && language.isNotEmpty && language != 'und') language,
  };
  return parts.isEmpty ? fallback : parts.join(' · ');
}

File _localFile(String path) {
  final file = File(path);
  // media_kit 会将文件地址按行写入临时播放列表，单个文件名不能跨行。
  if (!file.isAbsolute || path.contains(RegExp(r'[\x00\r\n]'))) throw const CinemaEngineException('无效的本地文件路径');
  return file;
}

mixin CinemaEngineExtras {
  CinemaEngineCapabilities get capabilities;
  Future<void> openLocal(String path, {Duration start = Duration.zero});
  Future<List<CinemaTrack>> audioTracks() async => const [];
  Future<List<CinemaTrack>> videoTracks() async => const [];
  Future<List<CinemaTrack>> subtitleTracks() async => const [];
  Future<void> selectAudioTrack(String id) async {}
  // null 恢复自动清晰度，字幕传 null 则关闭。
  Future<void> selectVideoTrack(String? id) async {}
  Future<void> selectSubtitleTrack(String? id) async {}
  Stream<String> takeSubtitleText() => const Stream.empty();
  Future<void> setSubtitleDelay(Duration delay) async {}
  Future<void> setShaders(List<String> paths) async {}
  Stream<void> get shaderErrors => const Stream.empty();
  Future<Uint8List?> capturePng() async => null;
}

// 旧的 implements CinemaEngine 仍能直接使用。可选方法只分派到声明过扩展的内核。
extension CinemaEngineFeatures on CinemaEngine {
  CinemaEngineExtras? get _extras => this is CinemaEngineExtras ? this as CinemaEngineExtras : null;
  CinemaEngineCapabilities get capabilities => _extras?.capabilities ?? const CinemaEngineCapabilities();
  Future<void> openLocal(String path, {Duration start = Duration.zero}) =>
      _extras?.openLocal(path, start: start) ?? open(_localFile(path).uri.toString(), const {}, start: start);
  Future<List<CinemaTrack>> audioTracks() async => await _extras?.audioTracks() ?? const [];
  Future<List<CinemaTrack>> videoTracks() async => await _extras?.videoTracks() ?? const [];
  Future<List<CinemaTrack>> subtitleTracks() async => await _extras?.subtitleTracks() ?? const [];
  Future<void> selectAudioTrack(String id) async => _extras?.selectAudioTrack(id);
  Future<void> selectVideoTrack(String? id) async => _extras?.selectVideoTrack(id);
  Future<void> selectSubtitleTrack(String? id) async => _extras?.selectSubtitleTrack(id);
  Stream<String> takeSubtitleText() => _extras?.takeSubtitleText() ?? const Stream.empty();
  Future<void> setSubtitleDelay(Duration delay) async => _extras?.setSubtitleDelay(delay);
  Future<void> setShaders(List<String> paths) async => _extras?.setShaders(paths);
  Stream<void> get shaderErrors => _extras?.shaderErrors ?? const Stream.empty();
  Future<Uint8List?> capturePng() async => _extras?.capturePng();
}

// libmpv 每个进程只要初始化一次。
var _mediaKitReady = false;

// mpv（media_kit）：原来的播放器，跳转与缓存的真实状态经 CinemaPlaybackTruth 问 libmpv。
class CinemaMpvEngine with CinemaEngineExtras implements CinemaEngine, CinemaPreparedEngine {
  factory CinemaMpvEngine({bool anime = false}) {
    if (!_mediaKitReady) {
      MediaKit.ensureInitialized();
      _mediaKitReady = true;
    }
    final player = Player();
    return CinemaMpvEngine._(player, VideoController(player), anime);
  }

  // 测试用：接一个已有的播放器（测试替身没有画面）。
  @visibleForTesting
  CinemaMpvEngine.wrap(Player player, {bool anime = false}) : this._(player, null, anime);

  CinemaMpvEngine._(this._player, this._video, this._anime) : _truth = CinemaPlaybackTruth(_player) {
    final source = _player.stream;
    stream = CinemaEngineStreams(position: source.position, duration: source.duration, playing: source.playing, buffering: source.buffering, completed: source.completed, error: source.error, width: source.width, height: source.height);
  }

  final Player _player;
  final VideoController? _video;
  final CinemaPlaybackTruth _truth;
  final bool _anime;
  Future<void>? _configured;
  bool _disposing = false;
  var _customSubtitles = false;
  // 自动模式也有正在解码的视频轨道，只有用户手动指定的清晰度才标选中。
  String? _manualVideoId;
  var _videoRevision = 0;

  NativePlayer? get _native => switch (_player.platform) {
    final NativePlayer native => native,
    _ => null,
  };

  @override
  CinemaEngineCapabilities get capabilities => CinemaEngineCapabilities(
    local: true,
    audioTracks: true,
    videoTracks: true,
    subtitleTracks: true,
    subtitleText: true,
    shaders: cinemaSupportsMpv && _native != null,
    capture: true,
  );

  @override
  Future<void> openLocal(String path, {Duration start = Duration.zero}) async =>
      open(_localFile(path).uri.toString(), const {}, start: start);

  // media_kit 在自动选轨时保留 auto，用 mpv 的当前轨道标识高亮实际选中项。
  Future<String> _selected(String type, String id) async {
    if (id != 'auto') return id;
    return await _native?.getProperty('current-tracks/$type/id') ?? id;
  }

  static bool _realTrack(String id) => id != 'auto' && id != 'no';

  @override
  Future<List<CinemaTrack>> audioTracks() async {
    final selected = await _selected('audio', _player.state.track.audio.id);
    return [
      for (final t in _player.state.tracks.audio)
        if (_realTrack(t.id))
          CinemaTrack(id: t.id, label: _trackLabel('音轨 ${t.id}', t.title, language: t.language), selected: t.id == selected),
    ];
  }

  @override
  Future<List<CinemaTrack>> subtitleTracks() async {
    final selected = await _selected('sub', _player.state.track.subtitle.id);
    return [
      for (final t in _player.state.tracks.subtitle)
        if (_realTrack(t.id))
          CinemaTrack(id: t.id, label: _trackLabel('字幕 ${t.id}', t.title, language: t.language), selected: t.id == selected),
    ];
  }

  @override
  Future<List<CinemaTrack>> videoTracks() async {
    return [
      for (final t in _player.state.tracks.video)
        if (_realTrack(t.id) && t.albumart != true && t.image != true)
          CinemaTrack(id: t.id, label: _trackLabel('视频 ${t.id}', t.title, height: t.h), selected: t.id == _manualVideoId),
    ];
  }

  @override
  Future<void> selectAudioTrack(String id) async =>
      _player.setAudioTrack(_player.state.tracks.audio.firstWhere((track) => track.id == id));

  @override
  Future<void> selectSubtitleTrack(String? id) async =>
      _player.setSubtitleTrack(id == null ? SubtitleTrack.no() : _player.state.tracks.subtitle.firstWhere((track) => track.id == id));

  @override
  Future<void> selectVideoTrack(String? id) async {
    final revision = ++_videoRevision;
    await _player.setVideoTrack(id == null ? VideoTrack.auto() : _player.state.tracks.video.firstWhere((track) => track.id == id));
    if (revision == _videoRevision) _manualVideoId = id;
  }

  // 首次构建 view 前由动漫播放器接管，普通影院仍用 Video 的字幕层。
  @override
  Stream<String> takeSubtitleText() {
    _customSubtitles = true;
    return _subtitleText();
  }

  Stream<String> _subtitleText() async* {
    String text(List<String> lines) => lines.where((line) => line.isNotEmpty).join('\n');
    yield text(_player.state.subtitle);
    yield* _player.stream.subtitle.map(text);
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async =>
      _native?.setProperty('sub-delay', (delay.inMilliseconds / 1000).toStringAsFixed(3));

  @override
  Future<Uint8List?> capturePng() => _player.screenshot(format: 'image/png');

  // mpv 按帧编译着色器，可能在挂载完成后才报错。只向动漫播放器通知失败，不传原始诊断文本。
  @override
  Stream<void> get shaderErrors => _player.stream.log.where((event) {
    if (event.level != 'error' && event.level != 'fatal') return false;
    if (!event.prefix.startsWith('vo/') && !event.prefix.startsWith('libmpv')) return false;
    final message = event.text.toLowerCase();
    return message.contains('shader') || message.contains('glsl');
  }).map<void>((_) {});

  @override
  Future<void> setShaders(List<String> paths) async {
    final native = _native;
    if (native == null || !cinemaSupportsMpv) throw const CinemaEngineException('当前内核不支持着色器');
    final separator = Platform.isWindows ? ';' : ':';
    for (final path in paths) {
      if (path.contains(separator) || !await _localFile(path).exists()) throw const CinemaEngineException('找不到着色器');
    }
    final value = paths.join(separator);
    await native.command(['change-list', 'glsl-shaders', paths.isEmpty ? 'clr' : 'set', value]);
    // media_kit 的 command 在 mpv 返回错误码时也可能正常完成，回读挂载列表再向上层报告。
    if (await native.getProperty('glsl-shaders') != value) throw const CinemaEngineException('着色器挂载失败');
  }

  @override
  CinemaEngineKind get kind => CinemaEngineKind.mpv;

  @override
  late final CinemaEngineStreams stream;

  @override
  CinemaEngineState get state {
    final value = _player.state;
    return CinemaEngineState(position: value.position, duration: value.duration, buffer: value.buffer, playing: value.playing, volume: value.volume, rate: value.rate, width: value.width, height: value.height);
  }

  @override
  String? get currentUri {
    final playlist = _player.state.playlist;
    return playlist.index >= 0 && playlist.index < playlist.medias.length ? playlist.medias[playlist.index].uri : null;
  }

  @override
  ValueListenable<List<(Duration, Duration)>?> get seekable => _truth.seekable;

  @override
  int? get inputRate => _truth.inputRate;

  Future<void> _configureAnime() async {
    final native = _native;
    if (native == null) return;
    Future<void> configure(String key, Future<void> Function() apply) async {
      if (_disposing) return;
      try {
        await apply();
      } catch (error, stack) {
        campusLog('[Anime] action=mpv_options option=$key errorType=${error.runtimeType}\n$stack');
      }
    }
    await configure('demuxer-cache-dir', () async {
      // media_kit 已开启 cache-on-disk，mpv 在临时目录自行管理缓存文件。
      final temp = await getTemporaryDirectory().timeout(const Duration(seconds: 2));
      if (!_disposing) await native.setProperty('demuxer-cache-dir', temp.path);
    });
    // 追加到流和 HLS 解复用器各自的选项，保留 media_kit 原有的 protocol_whitelist。
    const reconnect = 'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5';
    for (final key in ['stream-lavf-o', 'demuxer-lavf-o']) {
      await configure(key, () => native.command(['change-list', key, 'add', reconnect]));
    }
    await configure('af', () => native.setProperty('af', 'scaletempo2=max-speed=8'));
  }

  Future<void> _open(String uri, Map<String, String> headers, Duration start, {required bool play}) async {
    final revision = ++_videoRevision;
    _manualVideoId = null;
    if (_anime) await (_configured ??= _configureAnime());
    if (_disposing || revision != _videoRevision) return;
    final media = Media(uri, httpHeaders: headers, start: start > Duration.zero ? start : null);
    await _player.open(media, play: play);
  }

  @override
  Future<void> open(String uri, Map<String, String> headers, {Duration start = Duration.zero, bool playlist = false}) =>
      _open(uri, headers, start, play: true);

  @override
  Future<void> prepareMedia(
    String uri,
    Map<String, String> headers, {
    Duration start = Duration.zero,
    bool playlist = false,
    bool local = false,
  }) => _open(local ? _localFile(uri).uri.toString() : uri, headers, start, play: false);

  @override
  Future<void> setPlaying(bool play) => play ? _player.play() : _player.pause();

  @override
  Future<void> seek(Duration target) => _player.seek(target);

  @override
  Future<void> playOrPause() => _player.playOrPause();

  @override
  Future<void> setRate(double rate) => _player.setRate(rate);

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  @override
  Widget view({required BoxFit fit, double? ratio}) {
    final video = _video;
    if (video == null) return const ColoredBox(color: Colors.black);
    // 屏幕常亮由播放页统一管（两个内核一样，人工决策见 cinema_player_page.dart 的 _syncAwake），不用 Video 自带的那份。
    return Video(
      controller: video,
      controls: NoVideoControls,
      fit: fit,
      aspectRatio: ratio,
      fill: Colors.black,
      wakelock: false,
      subtitleViewConfiguration: _customSubtitles ? const SubtitleViewConfiguration(visible: false) : const SubtitleViewConfiguration(),
    );
  }

  @override
  Future<CinemaSeekResult> beginSeek(Duration target) => _truth.begin(target);

  @override
  void resetSeeks() => _truth.reset();

  @override
  Future<String> describe() async => 'engine=mpv ${await _truth.decoder()}';

  @override
  Future<void> dispose() async {
    _disposing = true;
    _truth.dispose();
    if (_configured != null) await _configured;
    await _player.dispose();
  }
}

// 系统播放器的请求头：video_player 只认首字母大写的 User-Agent（小写的会被当成普通头、UA 却用它自己的默认值），
// 片源的 CDN 按 UA 掐断非浏览器请求，所以把常见的两个改成标准写法，其余原样。
Map<String, String> cinemaSystemHeaders(Map<String, String> headers) => {
  for (final entry in headers.entries)
    switch (entry.key.toLowerCase()) {
      'user-agent' => 'User-Agent',
      'referer' => 'Referer',
      _ => entry.key,
    }: entry.value,
};

// 系统播放器（video_player：安卓 ExoPlayer、iOS AVPlayer）：每个媒体一个控制器，换媒体时丢掉旧的（旧的事件随之不再来）。
// 回看缓冲 backBuffer（ExoPlayer 默认不留看过的，真机回看 8 秒要 0.8 秒、不留要约 3 秒）；进度每 tick 问一次（video_player 自己半秒一次，进度条会一顿一顿）。
// 缓存段问不到（video_player 的 buffered 只给零到往前缓冲的末端），seekable 一直是读不到；跳转计时只有「目标处走起来」，没有原生恢复。
class CinemaSystemEngine with CinemaEngineExtras implements CinemaEngine, CinemaPreparedEngine {
  static const backBuffer = Duration(minutes: 2);
  static const tick = Duration(milliseconds: 250);

  final _positions = StreamController<(int, Duration)>.broadcast();
  final _durations = StreamController<(int, Duration)>.broadcast();
  final _playings = StreamController<(int, bool)>.broadcast();
  final _bufferings = StreamController<(int, bool)>.broadcast();
  final _completions = StreamController<(int, bool)>.broadcast();
  final _errors = StreamController<(int, String)>.broadcast();
  final _widths = StreamController<(int, int?)>.broadcast();
  final _heights = StreamController<(int, int?)>.broadcast();
  final _shown = ValueNotifier<VideoPlayerController?>(null);

  @override
  final ValueNotifier<List<(Duration, Duration)>?> seekable = ValueNotifier(null);

  @override
  int? get inputRate => null;

  VideoPlayerController? _controller;
  String? _manualVideoId;
  int _videoRevision = 0;
  // 各控制器还没回来的 play（释放前等它，见 _drop）。
  final _playing = Expando<Future<void>>();
  String? _uri;
  var _value = const VideoPlayerValue.uninitialized();
  var _position = Duration.zero;
  Timer? _poll;
  var _rate = 1.0;
  var _volume = 100.0;
  var _seekId = 0;
  int _mediaRevision = 0;
  var _seekRevision = 0, _playRevision = 0;
  var _pendingSeeks = 0;
  bool _wantsPlay = false, _completed = false;
  VideoPlayerController? _pendingRate;
  _SystemSeek? _pending;
  var _disposed = false;

  @override
  CinemaEngineKind get kind => CinemaEngineKind.system;

  @override
  CinemaEngineCapabilities get capabilities => CinemaEngineCapabilities(
    local: true,
    audioTracks: _controller?.isAudioTrackSupportAvailable() ?? false,
    videoTracks: _controller?.isVideoTrackSupportAvailable() ?? false,
  );

  @override
  Future<List<CinemaTrack>> audioTracks() async {
    final controller = _controller;
    if (controller == null || !capabilities.audioTracks) return const [];
    return [
      for (final t in await controller.getAudioTracks())
        CinemaTrack(id: t.id, label: _trackLabel('音轨 ${t.id}', t.label, language: t.language), selected: t.isSelected),
    ];
  }

  @override
  Future<List<CinemaTrack>> videoTracks() async {
    final controller = _controller;
    if (controller == null || !capabilities.videoTracks) return const [];
    return [
      for (final t in await controller.getVideoTracks())
        CinemaTrack(id: t.id, label: _trackLabel('视频 ${t.id}', t.label, height: t.height), selected: t.id == _manualVideoId),
    ];
  }

  @override
  Future<void> selectAudioTrack(String id) async {
    if (capabilities.audioTracks) await _controller?.selectAudioTrack(id);
  }

  @override
  Future<void> selectVideoTrack(String? id) async {
    final controller = _controller;
    if (controller == null || !capabilities.videoTracks) return;
    final revision = ++_videoRevision;
    final track = id == null ? null : (await controller.getVideoTracks()).firstWhere((track) => track.id == id);
    if (!identical(controller, _controller) || revision != _videoRevision) return;
    await controller.selectVideoTrack(track);
    if (identical(controller, _controller) && revision == _videoRevision) _manualVideoId = id;
  }

  // 旧控制器已移除监听器，异步广播队列里仍可能有换集前一刻的事件。
  Stream<T> _current<T>(StreamController<(int, T)> events) =>
      events.stream.where((event) => event.$1 == _mediaRevision).map((event) => event.$2);

  @override
  late final CinemaEngineStreams stream = CinemaEngineStreams(
    position: _current(_positions),
    duration: _current(_durations),
    playing: _current(_playings),
    buffering: _current(_bufferings),
    completed: _current(_completions),
    error: _current(_errors),
    width: _current(_widths),
    height: _current(_heights),
  );

  @override
  CinemaEngineState get state {
    final value = _value;
    final size = value.size;
    return CinemaEngineState(
      position: _position,
      duration: value.duration,
      buffer: value.buffered.isEmpty ? Duration.zero : value.buffered.last.end,
      playing: value.isPlaying,
      volume: _volume,
      rate: _rate,
      width: size.width > 0 ? size.width.round() : null,
      height: size.height > 0 ? size.height.round() : null,
    );
  }

  @override
  String? get currentUri => _uri;

  @override
  Future<void> open(String uri, Map<String, String> headers, {Duration start = Duration.zero, bool playlist = false}) =>
      _open(uri, headers, start, playlist: playlist, play: true);

  @override
  Future<void> openLocal(String path, {Duration start = Duration.zero}) =>
      _open(path, const {}, start, local: true, play: true);

  @override
  Future<void> prepareMedia(
    String uri,
    Map<String, String> headers, {
    Duration start = Duration.zero,
    bool playlist = false,
    bool local = false,
  }) => _open(uri, headers, start, playlist: playlist, local: local, play: false);

  Future<void> _open(
    String uri,
    Map<String, String> headers,
    Duration start, {
    required bool play,
    bool playlist = false,
    bool local = false,
  }) async {
    if (_disposed) throw const CinemaEngineException('播放器已关闭');
    _drop();
    final file = local ? _localFile(uri) : null;
    _uri = file?.uri.toString() ?? uri;
    // 受控准备由页面独占生命周期与常亮，禁用插件自带的前台自动恢复。静音预览保留插件默认行为。
    final options = VideoPlayerOptions(
      allowBackgroundPlayback: !play,
      preventsDisplaySleepDuringVideoPlayback: play,
      backBufferDurationMs: backBuffer.inMilliseconds,
    );
    final controller = _controller = file != null
        ? VideoPlayerController.file(file, videoPlayerOptions: options)
        : VideoPlayerController.networkUrl(
            Uri.parse(uri),
            formatHint: playlist ? VideoFormat.hls : null,
            httpHeaders: cinemaSystemHeaders(headers),
            videoPlayerOptions: options,
          );
    final opening = _playRevision;
    controller.addListener(_changed);
    try {
      await controller.initialize();
      if (!identical(_controller, controller)) return;
      await setRate(_rate);
      if (!identical(_controller, controller)) return;
      await controller.setVolume(_volume / 100);
      if (!identical(_controller, controller)) return;
      if (start > Duration.zero) await seek(start);
      if (!identical(_controller, controller)) return;
      if (play && opening == _playRevision) await setPlaying(true);
    } catch (error, stack) {
      campusLog('[CinemaPlayer] action=system_open errorType=${error.runtimeType}\n$stack');
      // 原因交给播放页打码后记（原话里可能有本机代理的口令与上游地址，见 cinemaLogSafe）。
      if (identical(_controller, controller)) throw CinemaEngineException(error is PlatformException ? '${error.code} ${error.message}' : '${error.runtimeType}');
      return;
    }
    if (!identical(_controller, controller) || _disposed) return;
    _shown.value = controller;
    _poll = Timer.periodic(tick, (_) => unawaited(_tick(controller)));
  }

  // video_player 的 play 先等平台调用，回来才起每 100 毫秒问一次位置的定时器；中间被 dispose 的话定时器照起、
  // 之后永远不取消（回调见已释放就返回），控制器一直留在内存里、一直定时唤醒（11-22 Codex 复核）。所以 play 都经这里记下，释放前等它回来（见 _drop）。
  Future<void> _play(VideoPlayerController controller, int revision) async {
    final previous = _playing[controller];
    if (previous != null) {
      await previous;
      if (revision != _playRevision || !identical(_controller, controller)) return;
    }
    // 在片尾调用插件的 play 会先异步跳回零。提前接管跳转，防止跳转期间暂停后仍执行 play。
    if (controller.value.position == controller.value.duration) {
      await seek(Duration.zero);
      if (revision != _playRevision || !identical(_controller, controller)) return;
    }
    // 显式 play 自带一次倍速写入，只有无 play 命令的网络恢复需要补发。
    _pendingRate = null;
    final operation = _playing[controller] = controller.play();
    try {
      await operation;
      // 回执晚于暂停时，插件仍会创建计时器。按最新意图关掉本次命令带回的计时器和音频。
      if (identical(controller, _controller) && revision != _playRevision && !_wantsPlay) {
        await controller.pause();
      }
    } finally {
      if (identical(_playing[controller], operation)) _playing[controller] = null;
    }
  }

  // 丢掉上一个媒体的控制器（不再听它的事件）；还有没回来的 play 时等它回来再释放（见 _play）。
  void _drop() {
    ++_mediaRevision;
    ++_playRevision;
    ++_seekRevision;
    _pendingSeeks = 0;
    _wantsPlay = false;
    _pendingRate = null;
    _completed = false;
    _poll?.cancel();
    _manualVideoId = null;
    _uri = null;
    final old = _controller;
    _controller = null;
    _shown.value = null;
    _value = const VideoPlayerValue.uninitialized();
    _position = Duration.zero;
    if (old == null) return;
    old.removeListener(_changed);
    if (old.value.isInitialized) {
      unawaited(old.pause().catchError((Object error, StackTrace stack) {
        campusLog('[CinemaPlayer] action=system_pause errorType=${error.runtimeType}\n$stack');
      }));
    }
    final playing = _playing[old] ?? Future<void>.value();
    unawaited(
      playing
          .then<void>((_) {}, onError: (Object _) {})
          .then((_) => old.dispose())
          .catchError((Object error, StackTrace stack) => campusLog('[CinemaPlayer] action=system_dispose errorType=${error.runtimeType}\n$stack')),
    );
  }

  void _changed() {
    final controller = _controller;
    if (controller == null || _disposed) return;
    final old = _value, value = _value = controller.value;
    if (value.duration != old.duration) _durations.add((_mediaRevision, value.duration));
    if (value.isPlaying != old.isPlaying) {
      _playings.add((_mediaRevision, value.isPlaying));
      if (value.isPlaying && _wantsPlay && identical(controller, _pendingRate)) {
        // video_player 在再缓冲时只记 Dart 值。先清标记，防止 setPlaybackSpeed 同步通知重入。
        _pendingRate = null;
        unawaited(controller.setPlaybackSpeed(_rate).catchError((Object error, StackTrace stack) {
          campusLog('[CinemaPlayer] action=resume_rate errorType=${error.runtimeType}\n$stack');
        }));
      }
    }
    if (value.isBuffering != old.isBuffering) _bufferings.add((_mediaRevision, value.isBuffering));
    if (value.size != old.size) {
      final size = state;
      _widths.add((_mediaRevision, size.width));
      _heights.add((_mediaRevision, size.height));
    }
    if (value.hasError && value.errorDescription != old.errorDescription) {
      _errors.add((_mediaRevision, value.errorDescription ?? '系统播放器出错'));
    }
    // seekTo 会在原生回执到达时同时改变位置和完播标记。只有最新跳转可以提交这两个值。
    if (_pendingSeeks == 0) {
      if (old.position != value.position) _moved(value.position);
      if (old.isCompleted != value.isCompleted) _complete(value.isCompleted);
    }
  }

  void _complete(bool completed) {
    if (completed == _completed) return;
    _completed = completed;
    _completions.add((_mediaRevision, completed));
  }

  Future<void> _tick(VideoPlayerController controller) async {
    final revision = _seekRevision;
    final Duration? position;
    try {
      position = await controller.position;
    } catch (error, stack) {
      // 换媒体或离开时控制器刚释放，最后一次问可能落空。
      if (identical(_controller, controller)) campusLog('[CinemaPlayer] action=system_position errorType=${error.runtimeType}\n$stack');
      return;
    }
    if (position != null && revision == _seekRevision && identical(_controller, controller)) _moved(position);
  }

  void _moved(Duration position) {
    if (position == _position) return;
    _position = position;
    _positions.add((_mediaRevision, position));
    final pending = _pending;
    if (pending != null && position >= pending.target + CinemaPlaybackTruth.playingLead && position <= pending.target + CinemaPlaybackTruth.playingWindow) {
      pending.playingMs ??= pending.watch.elapsedMilliseconds;
      pending.finish('ok');
    }
  }

  @override
  Future<void> seek(Duration target) async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    final revision = ++_seekRevision;
    ++_pendingSeeks;
    try {
      await controller.seekTo(target);
      if (!identical(controller, _controller)) return;
      if (revision != _seekRevision) {
        // 插件的迟到回执还会覆盖 controller.value。同步回已确认的位置，避免下次 play 误从片尾回零。
        controller.value = controller.value.copyWith(position: _position, isCompleted: _completed);
        return;
      }
      // 插件在 seekTo 返回时只将目标原样写回 value。真实落点向原生回读，或等后续位置事件。
      final position = await controller.position;
      if (revision != _seekRevision || !identical(controller, _controller)) return;
      ++_seekRevision;
      if (position == null) throw const CinemaEngineException('未收到播放器位置');
      final ended = controller.value.duration > Duration.zero && position >= controller.value.duration;
      controller.value = controller.value.copyWith(position: position, isCompleted: ended);
      _moved(position);
      _complete(ended);
    } finally {
      if (identical(controller, _controller)) --_pendingSeeks;
    }
  }

  @override
  Future<void> playOrPause() => setPlaying(!_value.isPlaying);

  @override
  Future<void> setPlaying(bool play) async {
    final controller = _controller;
    final revision = ++_playRevision;
    _wantsPlay = play;
    // 再缓冲时 isPlaying 已为 false，原生 playWhenReady 仍需显式撤销。
    if (controller == null || !controller.value.isInitialized || play && controller.value.isPlaying) return;
    try {
      if (play) {
        await _play(controller, revision);
      } else {
        await controller.pause();
      }
    } on PlatformException catch (error, stack) {
      if (!identical(_controller, controller) || revision != _playRevision) return;
      Error.throwWithStackTrace(CinemaEngineException('${error.code} ${error.message}'), stack);
    }
  }

  @override
  Future<void> setRate(double rate) async {
    _rate = rate;
    final controller = _controller;
    if (controller == null) return;
    _pendingRate = controller.value.isPlaying ? null : controller;
    await controller.setPlaybackSpeed(rate);
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume;
    await _controller?.setVolume(volume / 100);
  }

  @override
  Widget view({required BoxFit fit, double? ratio}) => ValueListenableBuilder<VideoPlayerController?>(
    valueListenable: _shown,
    builder: (context, controller, _) {
      if (controller == null) return const ColoredBox(color: Colors.black);
      final size = controller.value.size;
      final video = SizedBox(width: size.width, height: size.height, child: VideoPlayer(controller));
      return ColoredBox(
        color: Colors.black,
        child: ClipRect(
          child: ratio == null
              ? SizedBox.expand(child: FittedBox(fit: fit, child: video))
              : Center(child: AspectRatio(aspectRatio: ratio, child: FittedBox(fit: BoxFit.fill, child: video))),
        ),
      );
    },
  );

  // 跳转计时：发出时目标在往前缓冲里是 true、超过往前缓冲的末端是 false，往回的看不出（回看缓冲不报）记 null；只有「目标处走起来」。
  @override
  Future<CinemaSeekResult> beginSeek(Duration target) {
    _pending?.finish('superseded');
    final now = state;
    final cached = target >= now.position && target <= now.buffer ? true : (target > now.buffer ? false : null);
    final pending = _pending = _SystemSeek(id: ++_seekId, target: target, cached: cached);
    pending.timer = Timer(CinemaPlaybackTruth.seekLimit, () => pending.finish('timeout'));
    return pending.done.future;
  }

  @override
  void resetSeeks() => _pending?.finish('cancelled');

  @override
  Future<String> describe() async => 'engine=${defaultTargetPlatform == TargetPlatform.iOS ? 'avplayer' : campusIsOhos ? 'ohos_avplayer' : 'exoplayer'} backBufferMs=${backBuffer.inMilliseconds}';

  @override
  Future<void> dispose() async {
    _disposed = true;
    _pending?.finish('cancelled');
    _drop();
    _shown.dispose();
    seekable.dispose();
    for (final controller in [_positions, _durations, _playings, _bufferings, _completions, _errors, _widths, _heights]) {
      await controller.close();
    }
  }
}

class _SystemSeek {
  _SystemSeek({required this.id, required this.target, required this.cached});
  final int id;
  final Duration target;
  final bool? cached;
  final watch = Stopwatch()..start();
  final done = Completer<CinemaSeekResult>();
  Timer? timer;
  int? playingMs;

  void finish(String result) {
    timer?.cancel();
    if (!done.isCompleted) done.complete(CinemaSeekResult(id: id, target: target, cached: cached, result: result, restartMs: null, playingMs: playingMs));
  }
}
