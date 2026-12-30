import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  EventChannel, EventSink, FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel,
  MethodResult, StreamHandler, SurfaceTextureEntry, TextureRegistry,
} from '@ohos/flutter_ohos';

import { nativeErrorCode } from './NativeError';

// 只接收 AnimeMediaGateway 发出的根资源。分片和密钥地址不允许单独传给播放器或投屏。
export const isAnimeMediaLease = (url: string): boolean => {
  if (typeof url !== 'string' || url.length > 128 || /\s/.test(url)) return false;
  const match = /^http:\/\/127\.0\.0\.1:([1-9]\d{0,4})\/[\w-]{22}\/[\w-]{22}\/0\.([a-zA-Z0-9]{2,4})$/.exec(url);
  return match !== null && Number(match[1]) <= 65535 &&
    ['mp4', 'm3u8', 'm4s', 'mp3', 'aac', 'm4a', 'webm', 'mkv', 'flv', 'ts', 'vtt', 'ac3', 'mov', 'bin']
      .includes(match[2].toLowerCase());
};

// 只开放已发布成品。下载目录里另有临时文件、密钥和元数据，均不能由调用方指定。
export const openAnimeOffline = (path: string, filesDir: string): fileIo.File => {
  if (typeof path !== 'string' || path.length > 1024 || /\s/.test(path)) throw new Error('path');
  const absolute = path.startsWith('file:///') ? path.substring(7) : path;
  const prefix = filesDir + '/toolbox/anime/downloads/';
  if (!filesDir || !absolute.startsWith(prefix) || !/^[0-9a-f]{64}\/video\.mp4$/.test(absolute.substring(prefix.length))) {
    throw new Error('path');
  }
  let parent = filesDir;
  for (const name of ['toolbox', 'anime', 'downloads', absolute.substring(prefix.length, prefix.length + 64)]) {
    parent += '/' + name;
    const directory = fileIo.lstatSync(parent);
    if (!directory.isDirectory() || directory.isSymbolicLink()) throw new Error('directory');
  }
  const before = fileIo.lstatSync(absolute);
  if (!before.isFile() || before.isSymbolicLink()) throw new Error('file');
  const file = fileIo.openSync(absolute, fileIo.OpenMode.READ_ONLY | fileIo.OpenMode.NOFOLLOW);
  try {
    const current = fileIo.statSync(file.fd);
    if (!current.isFile() || current.ino !== before.ino) throw new Error('changed');
    return file;
  } catch (error) {
    fileIo.closeSync(file);
    throw error as Error;
  }
};

interface SpeedLevel {
  rate: number;
  speed: media.PlaybackSpeed;
}

// 旧版 AVPlayer 与投屏控制器共用离散档位。枚举值不按倍速大小排列。
const SPEED_LEVELS: SpeedLevel[] = [
  { rate: 0.125, speed: media.PlaybackSpeed.SPEED_FORWARD_0_125_X },
  { rate: 0.25, speed: media.PlaybackSpeed.SPEED_FORWARD_0_25_X },
  { rate: 0.5, speed: media.PlaybackSpeed.SPEED_FORWARD_0_50_X },
  { rate: 0.75, speed: media.PlaybackSpeed.SPEED_FORWARD_0_75_X },
  { rate: 1, speed: media.PlaybackSpeed.SPEED_FORWARD_1_00_X },
  { rate: 1.25, speed: media.PlaybackSpeed.SPEED_FORWARD_1_25_X },
  { rate: 1.5, speed: media.PlaybackSpeed.SPEED_FORWARD_1_50_X },
  { rate: 1.75, speed: media.PlaybackSpeed.SPEED_FORWARD_1_75_X },
  { rate: 2, speed: media.PlaybackSpeed.SPEED_FORWARD_2_00_X },
  { rate: 3, speed: media.PlaybackSpeed.SPEED_FORWARD_3_00_X },
];

const nearestSpeedLevel = (rate: number): SpeedLevel => {
  for (let index = 1; index < SPEED_LEVELS.length; index++) {
    const previous = SPEED_LEVELS[index - 1];
    if (rate < (previous.rate + SPEED_LEVELS[index].rate) / 2) return previous;
  }
  return SPEED_LEVELS[SPEED_LEVELS.length - 1];
};

export const animePlaybackSpeed = (rate: number): media.PlaybackSpeed => nearestSpeedLevel(rate).speed;

interface RateReply {
  appliedRate: number;
}

const TAG = 'SuperXdAnimeMedia';
const METHOD_CHANNEL = 'superxd/anime_ohos_media';
const EVENT_CHANNEL = 'superxd/anime_ohos_media/events';

const unsupported = (error: Object): boolean => [801, 5400102, 5410003, 5410004].includes(nativeErrorCode(error));

const warn = (action: string, error: Object): void => {
  hilog.warn(0, TAG, 'action=%{public}s code=%{public}d', action, nativeErrorCode(error));
};

const numberArgument = (call: MethodCall, key: string, min: number, max: number, integer: boolean = true): number => {
  const value = call.argument(key) as number;
  if (!Number.isFinite(value) || (integer && !Number.isSafeInteger(value)) || value < min || value > max) {
    throw new Error('argument');
  }
  return value;
};

interface AudioTrack {
  index: number;
  label: string;
  selected: boolean;
}

interface ResolutionAttempt {
  rejected?: number;
  terminalCode?: number;
  timer?: number;
}

class ResolutionStrategyRejected extends Error {}

interface MediaEvent {
  id?: number;
  textureId?: number;
  position?: number;
  duration?: number;
  width?: number;
  height?: number;
  playing?: boolean;
  renderedFrame?: boolean;
  renderedPosition?: number | null;
  buffering?: boolean;
  completed?: boolean;
  superResolutionSupported?: boolean;
  superResolutionEnabled?: boolean;
  audioTracks?: AudioTrack[];
  error?: boolean;
}

const releasePlayer = async (player: media.AVPlayer): Promise<void> => {
  let timer = -1;
  try {
    const limit = new Promise<void>((_, reject) => {
      timer = setTimeout(() => reject(new Error('release')), 3000);
    });
    await Promise.race([player.release(), limit]);
  } catch (error) {
    warn('release', error);
  } finally {
    clearTimeout(timer);
  }
};

// 切源期间旧路和候选路并存。每路独占纹理和 FD，过期回调不能操作新实例。
class AnimeMediaSession {
  private readonly id: number;
  private readonly texture: SurfaceTextureEntry;
  private readonly emit: (data: MediaEvent) => void;
  private readonly url: string;
  private readonly filesDir: string;
  private player: media.AVPlayer | null = null;
  private file: fileIo.File | null = null;
  private cancelOpen: ((error: Error) => void) | null = null;
  private releasing: Promise<void> = Promise.resolve();
  private recovery: Promise<void> = Promise.resolve();
  private recovering = false;
  private closed = false;
  private failed = false;
  private supported = false;
  private attempt: ResolutionAttempt | null = null;
  private enabled = false;
  private playRevision = 0;
  private wantsPlay = false;
  private renderedPosition: number | null = null;
  private lastPosition = 0;
  private lastKernelTime = 0;
  private rate = 1;
  private volume = 1;
  private tracks: AudioTrack[] = [];

  constructor(id: number, texture: SurfaceTextureEntry, url: string, filesDir: string,
    emit: (data: MediaEvent) => void) {
    this.id = id;
    this.texture = texture;
    this.url = url;
    this.filesDir = filesDir;
    this.emit = emit;
    // API 26 前 createMediaSourceWithUrl 的 FD 只支持本地清单，独立 MP4 使用 AVPlayer.url。
    this.supported = deviceInfo.sdkApiVersion >= 18;
  }

  private send(data: MediaEvent): void {
    if (this.closed) return;
    data.id = this.id;
    this.emit(data);
  }

  private async releaseCurrent(): Promise<void> {
    this.clearAttempt();
    const player = this.player;
    this.player = null;
    if (player) this.releasing = releasePlayer(player);
    await this.releasing;
    const file = this.file;
    this.file = null;
    if (file) {
      try {
        fileIo.closeSync(file);
      } catch (error) {
        warn('close', error);
      }
    }
  }

  async dispose(): Promise<void> {
    if (this.closed) return;
    this.closed = true;
    this.cancelOpen?.(new Error('cancelled'));
    await this.releaseCurrent();
    try {
      this.texture.release();
    } catch (error) {
      warn('texture', error);
    }
  }

  private async source(player: media.AVPlayer, initialized: Promise<void>): Promise<void> {
    let source: media.MediaSource | undefined;
    if (isAnimeMediaLease(this.url)) {
      source = media.createMediaSourceWithUrl(this.url);
    } else {
      this.file = openAnimeOffline(this.url, this.filesDir);
      if (deviceInfo.sdkApiVersion >= 26 && this.supported) {
        source = media.createMediaSourceWithFd({ fd: this.file.fd });
      }
    }
    const strategy: media.PlaybackStrategy = { showFirstFrameOnPrepare: true };
    if (deviceInfo.sdkApiVersion >= 18 && this.supported) {
      strategy.enableSuperResolution = true;
      player.on('superResolutionChanged', (enabled: boolean) => {
        if (this.player !== player || !this.supported) return;
        this.enabled = enabled;
        this.send({ superResolutionEnabled: enabled });
      });
    }
    if (!source) {
      if (!this.file) throw new Error('source');
      player.url = 'fd://' + this.file.fd;
      await initialized;
    }
    try {
      if (source) await player.setMediaSource(source, strategy);
      else if (this.player === player && this.supported) await player.setPlaybackStrategy(strategy);
    } catch (error) {
      if (this.supported && unsupported(error)) throw new ResolutionStrategyRejected();
      throw error as Error;
    }
  }

  private async readTracks(player: media.AVPlayer): Promise<void> {
    const tracks: AudioTrack[] = [];
    try {
      const descriptions = await player.getTrackDescription();
      const selected = await player.getSelectedTracks();
      for (const info of descriptions) {
        if (info[media.MediaDescriptionKey.MD_KEY_TRACK_TYPE] !== media.MediaType.MEDIA_TYPE_AUD) continue;
        const index = info[media.MediaDescriptionKey.MD_KEY_TRACK_INDEX] as number;
        const language = info[media.MediaDescriptionKey.MD_KEY_LANGUAGE] as string;
        if (!Number.isSafeInteger(index) || index < 0 || tracks.length >= 64) continue;
        const label = typeof language === 'string' && /^[a-zA-Z-]{2,16}$/.test(language) ?
          language : '音轨 ' + (tracks.length + 1);
        tracks.push({ index: index, label: label, selected: selected.includes(index) });
      }
    } catch (error) {
      warn('tracks', error);
    }
    if (this.player === player) this.tracks = tracks;
  }

  private listen(player: media.AVPlayer): void {
    player.on('error', (error: BusinessError) => {
      if (this.player !== player) return;
      warn('playback', error);
      const attempt = this.attempt;
      if (attempt) {
        const code = nativeErrorCode(error);
        if (!unsupported(error) || (attempt.terminalCode !== undefined && attempt.terminalCode !== code)) {
          this.clearAttempt();
        } else if (player.state === 'error') {
          // 播放态的同码告警不能留给稍后的网络或解码终止事件。
          attempt.terminalCode = code;
        }
      }
      this.checkFailure(player);
    });
    const reportPosition = (position: number): void => {
      if (this.player !== player || !Number.isSafeInteger(position) || position < 0) return;
      this.lastPosition = position;
      if (Number.isSafeInteger(player.currentTime) && player.currentTime >= 0) {
        this.lastKernelTime = player.currentTime;
      }
      this.send({ position: position });
    };
    player.on('timeUpdate', reportPosition);
    // 暂停时没有连续走时。seekDone 的参数只是请求值，实际落点须回读当前内核。
    player.on('seekDone', () => {
      if (this.player !== player) return;
      reportPosition(player.currentTime);
    });
    player.on('durationUpdate', (duration: number) => {
      if (this.player === player && duration > 0) this.send({ duration: duration });
    });
    player.on('startRenderFrame', () => {
      if (this.player !== player) return;
      const kernel = Number.isSafeInteger(player.currentTime) && player.currentTime >= 0
        ? player.currentTime
        : this.lastPosition;
      const at = kernel !== this.lastKernelTime ? kernel : this.lastPosition;
      this.renderedPosition = at;
      this.send({ renderedFrame: true, renderedPosition: at });
    });
    player.on('videoSizeChange', (width: number, height: number) => {
      if (this.player === player) this.send({ width: width, height: height });
    });
    player.on('bufferingUpdate', (type: media.BufferingInfoType) => {
      if (this.player !== player) return;
      if (type === media.BufferingInfoType.BUFFERING_START) this.send({ buffering: true });
      if (type === media.BufferingInfoType.BUFFERING_END) this.send({ buffering: false });
    });
    player.on('trackChange', (index: number, selected: boolean) => {
      if (this.player !== player || !selected || !this.tracks.some(track => track.index === index)) return;
      for (const track of this.tracks) track.selected = track.index === index;
      this.send({ audioTracks: this.tracks });
    });
  }

  private async prepare(): Promise<void> {
    const player = await media.createAVPlayer();
    if (this.closed) {
      await releasePlayer(player);
      throw new Error('cancelled');
    }
    this.player = player;
    this.renderedPosition = null;
    this.lastPosition = 0;
    this.lastKernelTime = 0;
    this.listen(player);
    const initialized = new Promise<void>((resolve) => {
      player.on('stateChange', (state: media.AVPlayerState) => {
        if (this.player !== player) return;
        if (state === 'initialized') resolve();
        if (state === 'error') this.checkFailure(player);
        if (state === 'playing' || state === 'paused' || state === 'completed') {
          if (this.attempt?.rejected !== undefined) this.clearAttempt();
          if (state === 'playing' && !this.wantsPlay) {
            // 有的设备先返回 play，再异步进入 playing。旧起播不能回写最新意图。
            player.pause().catch((error: Error) => warn('pause_late', error));
            return;
          }
          if (state === 'completed') this.wantsPlay = false;
          this.send({ playing: state === 'playing', completed: state === 'completed', buffering: false });
        }
      });
    });
    await Promise.all([initialized, this.source(player, initialized)]);
    if (this.player !== player) throw new Error('cancelled');
    player.surfaceId = this.texture.getSurfaceId().toString();
    await player.prepare();
    if (this.player !== player) throw new Error('cancelled');
    await this.readTracks(player);
  }

  private async openOnce(): Promise<void> {
    if (this.closed) throw new Error('cancelled');
    let timer = -1;
    const abort = new Promise<void>((_, reject) => {
      this.cancelOpen = reject;
      timer = setTimeout(() => reject(new Error('timeout')), 20000);
    });
    try {
      await Promise.race([abort, this.prepare()]);
    } finally {
      clearTimeout(timer);
      this.cancelOpen = null;
    }
  }

  async open(): Promise<MediaEvent> {
    try {
      await this.openOnce();
    } catch (error) {
      if (this.closed || !(error instanceof ResolutionStrategyRejected)) throw error as Error;
      // 初始化失败的 AVPlayer 不能直接重设数据源。释放后仅用普通策略重开一次。
      this.supported = false;
      this.enabled = false;
      await this.releaseCurrent();
      await this.openOnce();
    }
    const player = this.player;
    if (this.closed || !player) throw new Error('cancelled');
    return {
      id: this.id, textureId: this.texture.getTextureId(), position: 0, duration: Math.max(0, player.duration),
      width: player.width, height: player.height, renderedFrame: this.renderedPosition !== null,
      renderedPosition: this.renderedPosition, playing: false, buffering: false, completed: false,
      superResolutionSupported: this.supported, superResolutionEnabled: this.enabled, audioTracks: this.tracks
    };
  }

  private setRate(player: media.AVPlayer, rate: number): void {
    if (deviceInfo.sdkApiVersion >= 20) {
      player.setPlaybackRate(rate);
      this.rate = rate;
    } else {
      const level = nearestSpeedLevel(rate);
      player.setSpeed(level.speed);
      this.rate = level.rate;
    }
  }

  private async startPlayback(player: media.AVPlayer): Promise<void> {
    if (player.state === 'playing') return;
    await player.play();
    if (this.player === player && !this.wantsPlay && this.player.state === 'playing') await player.pause();
  }

  private async restorePlayback(): Promise<void> {
    const revision = this.playRevision;
    const position = this.lastPosition;
    await this.releaseCurrent();
    const state = await this.open();
    const player = this.player;
    if (this.closed || !player) return;
    this.setRate(player, this.rate);
    player.setVolume(this.volume);
    if (position > 0) {
      this.renderedPosition = null;
      player.seek(position);
    }
    if (revision === this.playRevision && this.wantsPlay) await this.startPlayback(player);
    if (this.player !== player) return;
    state.position = position;
    state.playing = this.wantsPlay && player.state === 'playing';
    state.renderedFrame = this.renderedPosition !== null;
    state.renderedPosition = this.renderedPosition;
    this.send(state);
  }

  private clearAttempt(): void {
    const timer = this.attempt?.timer;
    if (timer !== undefined) clearTimeout(timer);
    this.attempt = null;
  }

  private failPlayback(): void {
    if (this.failed || this.closed) return;
    this.failed = true;
    this.wantsPlay = false;
    this.releaseCurrent().catch((error: Error) => warn('release', error));
    this.send({ error: true, playing: false, buffering: false });
  }

  // AVPlayer 的 error 通知可能只是告警。只有真实终止且本次超分拒绝码与通知相符才重建。
  private checkFailure(player: media.AVPlayer): void {
    if (this.player !== player) return;
    const terminal = player.state === 'error';
    if (this.cancelOpen) {
      if (terminal) this.cancelOpen(new Error('player'));
      return;
    }
    const attempt = this.attempt;
    if (!attempt) {
      if (terminal) this.failPlayback();
      return;
    }
    // 命令回执、错误码和状态可能乱序，短暂等待后丢弃未配对的回执。
    if (attempt.timer === undefined) {
      attempt.timer = setTimeout(() => {
        if (this.attempt !== attempt || this.player !== player) return;
        this.clearAttempt();
        if (player.state === 'error') this.failPlayback();
      }, 250);
    }
    if (!terminal || attempt.rejected === undefined || attempt.terminalCode === undefined) return;
    if (attempt.rejected !== attempt.terminalCode || this.recovering) {
      this.failPlayback();
      return;
    }
    this.recovering = true;
    this.recovery = this.restorePlayback().catch((error: Error) => {
      warn('recover', error);
      this.failPlayback();
    }).finally(() => {
      this.recovering = false;
      this.recovery = Promise.resolve();
    });
  }

  private async resolution(player: media.AVPlayer, call: MethodCall): Promise<void> {
    if (deviceInfo.sdkApiVersion >= 18 && this.supported) {
      this.clearAttempt();
      const attempt: ResolutionAttempt = {};
      this.attempt = attempt;
      try {
        if (call.method === 'setSuperResolution') {
          const enabled = call.argument('enabled') as boolean;
          if (typeof enabled !== 'boolean') throw new Error('enabled');
          await player.setSuperResolution(enabled);
        } else {
          const width = numberArgument(call, 'width', 1, 65535);
          const height = numberArgument(call, 'height', 1, 65535);
          await player.setVideoWindowSize(Math.min(1920, Math.max(320, width)), Math.min(1080, Math.max(320, height)));
        }
      } catch (error) {
        if (!unsupported(error)) throw error as Error;
        if (this.player !== player) return;
        this.supported = false;
        this.enabled = false;
        this.send({ superResolutionSupported: false, superResolutionEnabled: false });
        attempt.rejected = nativeErrorCode(error);
      } finally {
        if (this.attempt === attempt) {
          if (attempt.rejected === undefined) this.clearAttempt();
          this.checkFailure(player);
        }
      }
    } else {
      this.send({ superResolutionSupported: false, superResolutionEnabled: false });
    }
  }

  async command(call: MethodCall): Promise<RateReply | null> {
    // 按收到命令的顺序登记，重建结束时只有最新意图可以操作新实例。
    const playback = call.method === 'play' || call.method === 'pause';
    if (playback) {
      this.playRevision++;
      this.wantsPlay = call.method === 'play';
    }
    const revision = this.playRevision;
    await this.recovery;
    if (playback && revision !== this.playRevision) return null;
    const player = this.player;
    if (!player || this.closed || this.cancelOpen) throw new Error('inactive');
    switch (call.method) {
      case 'play':
        await this.startPlayback(player);
        break;
      case 'pause':
        if (player.state === 'playing') await player.pause();
        break;
      case 'seek': {
        const target = numberArgument(call, 'position', 0, 2147483647);
        if (target > 0) {
          this.renderedPosition = null;
          this.send({ renderedFrame: false, renderedPosition: null });
        }
        player.seek(target, media.SeekMode.SEEK_CLOSEST);
        break;
      }
      case 'setRate':
        this.setRate(player, numberArgument(call, 'rate', 0.125, 4, false));
        return { appliedRate: this.rate };
      case 'setVolume':
        const volume = numberArgument(call, 'volume', 0, 1, false);
        player.setVolume(volume);
        this.volume = volume;
        break;
      case 'selectAudioTrack':
        const index = numberArgument(call, 'index', 0, 2147483647);
        if (!this.tracks.some(track => track.index === index)) throw new Error('track');
        await player.selectTrack(index);
        break;
      case 'setSuperResolution':
      case 'setVideoWindowSize':
        await this.resolution(player, call);
        break;
      default:
        throw new Error('method');
    }
    return null;
  }
}

export class SuperXdAnimeMediaPlugin implements FlutterPlugin, MethodCallHandler, StreamHandler {
  private channel: MethodChannel | null = null;
  private events: EventChannel | null = null;
  private sink: EventSink | null = null;
  private registry: TextureRegistry | null = null;
  private filesDir = '';
  private readonly sessions = new Map<number, AnimeMediaSession>();

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.registry = binding.getTextureRegistry();
    this.filesDir = binding.getApplicationContext().filesDir;
    this.channel = new MethodChannel(binding.getBinaryMessenger(), METHOD_CHANNEL);
    this.channel.setMethodCallHandler(this);
    this.events = new EventChannel(binding.getBinaryMessenger(), EVENT_CHANNEL);
    this.events.setStreamHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.sink = null;
    this.registry = null;
    this.channel?.setMethodCallHandler(null);
    _binding.getBinaryMessenger().setMessageHandler(EVENT_CHANNEL, null);
    this.channel = null;
    this.events = null;
    this.sessions.forEach((session: AnimeMediaSession) => {
      session.dispose().catch((error: Error) => warn('detach', error));
    });
    this.sessions.clear();
  }

  onListen(_args: Object, events: EventSink): void {
    this.sink = events;
  }

  onCancel(_args: Object): void {
    this.sink = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    this.handle(call).then((value) => result.success(value), (error: Error) => {
      warn('command', error);
      result.error('ANIME_MEDIA', '动漫播放器暂不可用', null);
    });
  }

  private async handle(call: MethodCall): Promise<Object | null> {
    const id = numberArgument(call, 'id', 0, Number.MAX_SAFE_INTEGER);
    const current = this.sessions.get(id);
    if (call.method === 'dispose') {
      this.sessions.delete(id);
      if (current) await current.dispose();
      return null;
    }
    if (call.method !== 'create') {
      if (!current) throw new Error('inactive');
      return current.command(call);
    }
    const registry = this.registry;
    const url = call.argument('url') as string;
    if (!registry || current || typeof url !== 'string' || this.sessions.size >= 8) throw new Error('create');
    // Flutter OHOS 的 createSurfaceTexture 已弃用且不设置 surfaceId。用 registerTexture 注册真实原生表面。
    const texture = registry.registerTexture(registry.getTextureId());
    const session = new AnimeMediaSession(id, texture, url, this.filesDir, (data) => this.sink?.success(data));
    this.sessions.set(id, session);
    try {
      return await session.open();
    } catch (error) {
      if (this.sessions.get(id) === session) this.sessions.delete(id);
      await session.dispose();
      throw error as Error;
    }
  }
}
