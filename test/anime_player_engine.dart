import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as kit;
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';


void main() => registerEngineTests();

void registerEngineTests() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('共享播放内核扩展', () {
    const start = Duration(milliseconds: 16789);
    final local = File('片段 1.mp4').absolute;

    test('原接口保留默认空能力，本地文件转义后交给原 open', () async {
      final legacy = _LegacyEngine();
      final CinemaEngine engine = legacy;
      expect(engine.capabilities.shaders, isFalse);
      expect(await engine.capturePng(), isNull);
      expect(await engine.audioTracks(), isEmpty);
      await engine.openLocal(local.path, start: start);
      expect(legacy.opened, (local.uri.toString(), start));
    });

    test('本地入口拒绝远端地址和相对路径', () async {
      final CinemaEngine engine = CinemaSystemEngine();
      addTearDown(engine.dispose);
      for (final path in ['https://invalid.example/movie.mp4', '../movie.mp4', '/bad\u0000file', '/bad\nfile']) {
        await expectLater(engine.openLocal(path), throwsA(isA<CinemaEngineException>()));
      }
      expect(engine.currentUri, isNull);
    });

    test('系统播放器缺少的能力为空操作，鸿蒙未接通原生超分时不展示', () async {
      final CinemaEngine engine = CinemaSystemEngine();
      addTearDown(engine.dispose);
      expect(engine.capabilities.local, isTrue);
      expect(engine.capabilities.shaders, isFalse);
      expect(engine.capabilities.systemSuperResolution, isFalse);
      expect(engine.capabilities.subtitleTracks, isFalse);
      expect(await engine.subtitleTracks(), isEmpty);
      await engine.selectSubtitleTrack('1');
      await engine.setShaders(['missing.glsl']);
      expect(await engine.capturePng(), isNull);
    });

    test('系统内核离线按文件类型起播、保留毫秒进度、按平台能力选轨', () async {
      final old = VideoPlayerPlatform.instance;
      addTearDown(() => VideoPlayerPlatform.instance = old);
      final platform = _SystemPlatform();
      VideoPlayerPlatform.instance = platform;
      final CinemaEngine engine = CinemaSystemEngine();
      try {
        await engine.openLocal(local.path, start: start);
        expect(platform.source?.sourceType, DataSourceType.file);
        expect(platform.source?.uri, local.uri.toString());
        expect(engine.currentUri, local.uri.toString());
        expect(platform.start, start);
        expect(engine.state.position, start);
        expect(engine.capabilities.audioTracks, isTrue);
        expect((await engine.audioTracks()).single.label, '日语 · ja');
        expect((await engine.videoTracks()).single.label, '720p');
        expect((await engine.videoTracks()).single.selected, isFalse, reason: '自动解码的轨道仍可手选');
        await engine.selectAudioTrack('a');
        await engine.selectVideoTrack('v');
        expect((platform.audio, platform.video), ('a', 'v'));
        expect((await engine.videoTracks()).single.selected, isTrue);
        await engine.selectVideoTrack(null);
        expect(platform.video, isNull);
        expect((await engine.videoTracks()).single.selected, isFalse);
        await engine.selectVideoTrack('v');
        await engine.openLocal(local.path);
        expect((await engine.videoTracks()).single.selected, isFalse, reason: '重新打开媒体恢复自动');
      } finally {
        await engine.dispose();
        await platform.released.future.timeout(const Duration(seconds: 2));
      }
    });

    group('mpv', () {
      late _MpvPlatform platform;
      late CinemaEngine engine;

      setUp(() {
        platform = _MpvPlatform();
        engine = CinemaMpvEngine.wrap(kit.Player(platformPlayer: platform));
        addTearDown(engine.dispose);
      });

      test('离线以本地文件起播，无网络请求头', () async {
        await engine.openLocal(local.path, start: start);
        expect(platform.opened?.uri, local.path);
        expect(platform.opened?.httpHeaders, isEmpty);
        expect(platform.opened?.start, start);
        expect(platform.commands, isEmpty);
        expect(platform.properties, isNot(contains('demuxer-cache-dir')));
        expect(platform.properties, isNot(contains('af')));
      });

      test('动漫 mpv 首次打开前设置临时目录和变速保调，追加重连选项只执行一轮', () async {
        const paths = MethodChannel('plugins.flutter.io/path_provider');
        final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(paths, (_) async => Directory.systemTemp.path);
        addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
        final anime = _MpvPlatform();
        final player = CinemaMpvEngine.wrap(kit.Player(platformPlayer: anime), anime: true);
        addTearDown(player.dispose);
        await player.open('https://cdn.example.test/stream.m3u8', const {}, playlist: true);
        expect(anime.properties['demuxer-cache-dir'], Directory.systemTemp.path);
        expect(anime.properties['af'], 'scaletempo2=max-speed=8');
        await player.openLocal(local.path);
        expect(anime.commands, [
          for (final key in ['stream-lavf-o', 'demuxer-lavf-o'])
            ['change-list', key, 'add', 'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5'],
        ]);
      });

      test('动漫 mpv 取缓存目录期间离开，不再打开迟到的媒体', () async {
        const paths = MethodChannel('plugins.flutter.io/path_provider');
        final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final directory = Completer<String>();
        messenger.setMockMethodCallHandler(paths, (_) => directory.future);
        addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
        final anime = _MpvPlatform();
        final player = CinemaMpvEngine.wrap(kit.Player(platformPlayer: anime), anime: true);
        final opening = player.openLocal(local.path);
        final closing = player.dispose();
        directory.complete(Directory.systemTemp.path);
        await Future.wait([opening, closing]);
        expect(anime.opened, isNull);
        expect(anime.commands, isEmpty);
      });

      test('动漫 mpv 部分选项不可用时继续保调和起播', () async {
        const paths = MethodChannel('plugins.flutter.io/path_provider');
        final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(paths, (_) async => Directory.systemTemp.path);
        addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
        final anime = _MpvPlatform()..failStreamOption = true;
        final player = CinemaMpvEngine.wrap(kit.Player(platformPlayer: anime), anime: true);
        addTearDown(player.dispose);
        await player.openLocal(local.path);
        expect(anime.opened?.uri, local.path);
        expect(anime.properties['af'], 'scaletempo2=max-speed=8');
        expect(anime.properties['demuxer-lavf-o'], contains('reconnect=1'));
      });

      test('排除虚拟轨与封面，选音轨、字幕、清晰度，关闭字幕与恢复自动', () async {
        expect(engine.capabilities.subtitleTracks, isTrue);
        expect((await engine.audioTracks()).single.selected, isTrue);
        expect((await engine.videoTracks()).single.label, '1080p');
        expect((await engine.subtitleTracks()).single.label, '中文 · zh');
        await engine.selectAudioTrack('1');
        await engine.selectVideoTrack('2');
        await engine.selectSubtitleTrack('3');
        expect((platform.audio, platform.video, platform.subtitle), ('1', '2', '3'));
        await engine.selectVideoTrack(null);
        await engine.selectSubtitleTrack(null);
        expect((platform.video, platform.subtitle), ('auto', 'no'));
        await expectLater(engine.selectAudioTrack('4'), throwsStateError);
      });

      test('接管内嵌字幕先发当前内容，双语换行并可负偏移', () async {
        expect(await engine.takeSubtitleText().first, '字幕甲\n字幕乙');
        await engine.setSubtitleDelay(const Duration(milliseconds: -32));
        expect(platform.properties['sub-delay'], '-0.032');
      });

      test('自动解码的画质仍可选中，恢复自动和打开新媒体清除手选状态', () async {
        platform.properties['current-tracks/video/id'] = '2';
        expect((await engine.videoTracks()).single.selected, isFalse);
        await engine.selectVideoTrack('2');
        expect((await engine.videoTracks()).single.selected, isTrue);
        await engine.selectVideoTrack(null);
        expect((await engine.videoTracks()).single.selected, isFalse);
        await engine.selectVideoTrack('2');
        await engine.openLocal(local.path);
        expect((await engine.videoTracks()).single.selected, isFalse);
      });

      test('截图请求 PNG 编码并交回原字节', () async {
        expect(engine.capabilities.capture, isTrue);
        expect(await engine.capturePng(), [137, 80, 78, 71]);
        expect(platform.format, 'image/png');
      });

      test('挂载多文件着色器与清空都传完整参数，回读不符报告失败', () async {
        final paths = [
          for (final name in ['Clamp_Highlights', 'Restore_CNN_S'])
            File('assets/shaders/anime4k/Anime4K_$name.glsl').absolute.path,
        ];
        expect(engine.capabilities.shaders, isTrue);
        await engine.setShaders(paths);
        expect(platform.lastCommand, ['change-list', 'glsl-shaders', 'set', paths.join(Platform.isWindows ? ';' : ':')]);
        await engine.setShaders([]);
        expect(platform.lastCommand, ['change-list', 'glsl-shaders', 'clr', '']);
        platform.ignoreCommand = true;
        await expectLater(engine.setShaders(paths), throwsA(isA<CinemaEngineException>()));
      });

      test('仅转发 GPU 着色器错误，忽略其他日志', () async {
        var errors = 0;
        final sub = engine.shaderErrors.listen((_) => errors++);
        final log = platform._streams.log;
        log(const kit.PlayerLog(prefix: 'vo/gpu', level: 'info', text: 'GLSL'));
        log(const kit.PlayerLog(prefix: 'vd', level: 'error', text: 'shader'));
        log(const kit.PlayerLog(prefix: 'vo/gpu', level: 'error', text: 'Shader compilation failed'));
        await Future<void>.delayed(Duration.zero);
        await sub.cancel();
        expect(errors, 1);
      });

      test('鸿蒙缺少 mpv 能力，即使直接传了该内核也不能发出命令', () async {
        final old = debugCampusOsOverride;
        debugCampusOsOverride = CampusOs.ohos;
        addTearDown(() => debugCampusOsOverride = old);
        expect(engine.capabilities.shaders, isFalse);
        await expectLater(engine.setShaders([]), throwsA(isA<CinemaEngineException>()));
        expect(platform.lastCommand, isNull);
      });
    });
  });
}

class _LegacyEngine extends Fake implements CinemaEngine {
  (String, Duration)? opened;

  @override
  Future<void> open(String uri, Map<String, String> headers, {Duration start = Duration.zero, bool playlist = false}) async {
    opened = (uri, start);
  }
}

class _MpvStreams extends kit.PlatformPlayer {
  _MpvStreams() : super(configuration: const kit.PlayerConfiguration());

  void log(kit.PlayerLog event) => logController.add(event);
}

class _MpvPlatform extends Fake implements kit.NativePlayer {
  final _streams = _MpvStreams();
  final properties = {'current-tracks/audio/id': '1'};
  kit.Media? opened;
  String? audio, video, subtitle, format;
  List<String>? lastCommand;
  final commands = <List<String>>[];
  bool ignoreCommand = false;
  bool failStreamOption = false;

  @override
  kit.PlayerStream get stream => _streams.stream;

  @override
  kit.PlayerState get state => kit.PlayerState(
    subtitle: const ['字幕甲', '字幕乙'],
    tracks: const kit.Tracks(
      audio: [kit.AudioTrack('auto', null, null), kit.AudioTrack('1', '原声', 'ja')],
      video: [kit.VideoTrack('2', null, null, h: 1080), kit.VideoTrack('4', null, null, albumart: true)],
      subtitle: [kit.SubtitleTrack('no', null, null), kit.SubtitleTrack('3', '中文', 'zh')],
    ),
  );

  @override
  Future<void> open(kit.Playable playable, {bool play = true, bool synchronized = true}) async => opened = playable as kit.Media;
  @override
  Future<void> setAudioTrack(kit.AudioTrack track, {bool synchronized = true}) async => audio = track.id;
  @override
  Future<void> setVideoTrack(kit.VideoTrack track, {bool synchronized = true}) async => video = track.id;
  @override
  Future<void> setSubtitleTrack(kit.SubtitleTrack track, {bool synchronized = true}) async => subtitle = track.id;
  @override
  Future<void> observeProperty(String property, Future<void> Function(String) listener, {bool waitForInitialization = true}) async {}
  @override
  Future<void> setProperty(String property, String value, {bool waitForInitialization = true}) async => properties[property] = value;
  @override
  Future<String> getProperty(String property, {bool waitForInitialization = true}) async => properties[property] ?? '';
  @override
  Future<void> command(List<String> command, {bool waitForInitialization = true}) async {
    lastCommand = command;
    commands.add(command);
    if (failStreamOption && command[1] == 'stream-lavf-o') throw UnsupportedError('stream-lavf-o');
    if (!ignoreCommand) properties[command[1]] = command.last;
  }
  @override
  Future<Uint8List?> screenshot({String? format, bool synchronized = true, bool includeLibassSubtitles = false}) async {
    this.format = format;
    return Uint8List.fromList([137, 80, 78, 71]);
  }
  @override
  Future<void> dispose({bool synchronized = true}) => _streams.dispose();
}

class _SystemPlatform extends VideoPlayerPlatform {
  final _events = <int, StreamController<VideoEvent>>{};
  int _id = 0;
  final released = Completer<void>();
  DataSource? source;
  String? audio, video;
  Duration? start;

  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    source = options.dataSource;
    final id = ++_id;
    _events[id] = StreamController<VideoEvent>()
      ..add(VideoEvent(eventType: VideoEventType.initialized, duration: const Duration(minutes: 5)));
    return id;
  }
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId]!.stream;
  @override
  Future<void> play(int playerId) async {}
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async => start = position;
  @override
  Future<Duration> getPosition(int playerId) async => start ?? Duration.zero;
  @override
  bool isAudioTrackSupportAvailable() => true;
  @override
  bool isVideoTrackSupportAvailable() => true;
  @override
  Future<List<VideoAudioTrack>> getAudioTracks(int playerId) async => const [
    VideoAudioTrack(id: 'a', label: '日语', language: 'ja', isSelected: true),
  ];
  @override
  Future<List<VideoTrack>> getVideoTracks(int playerId) async => const [
    VideoTrack(id: 'v', height: 720, label: '720p', isSelected: true),
  ];
  @override
  Future<void> selectAudioTrack(int playerId, String trackId) async => audio = trackId;
  @override
  Future<void> selectVideoTrack(int playerId, VideoTrack? track) async => video = track?.id;
  @override
  Future<void> dispose(int playerId) async {
    await _events.remove(playerId)!.close();
    if (_events.isEmpty && !released.isCompleted) released.complete();
  }
}
