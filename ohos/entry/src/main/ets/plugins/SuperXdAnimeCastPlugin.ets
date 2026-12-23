import { common } from '@kit.AbilityKit';
import { AVCastPickerState, avSession } from '@kit.AVSessionKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

import { nativeErrorCode } from './NativeError';
import { animePlaybackSpeed, isAnimeMediaLease, openAnimeOffline } from './SuperXdAnimeMediaPlugin';
import { SuperXdHostState } from './SuperXdHostState';

const TAG = 'SuperXdAnimeCast';
const PRIVATE = /[\x00-\x1f\x7f-\x9f]|:\/\/|cookie|token|authorization|bearer|password|secret|sessionid|(?:api|access)[_-]?key/i;
const warn = (error: Object): void => {
  hilog.warn(0, TAG, 'cast code=%{public}d', nativeErrorCode(error));
};

interface Playback {
  metadata: avSession.AVMetadata;
  position: number;
  updated: number;
  playing: boolean;
  rate: number;
  url: string;
}

interface CastRequest {
  owner: number;
  assetId: string;
  url: string;
  mediaUri: string;
}

// 公网只接收不带查询、片段和认证信息的普通域名。私有源必须走受控租约。
const publicMedia = (url: string): boolean => {
  const match = /^https:\/\/([a-zA-Z0-9.-]{1,253})(?::([1-9]\d{0,4}))?(\/[a-zA-Z0-9._~\/-]+)$/.exec(url);
  if (match === null || Number(match[2]) > 65535 || /\s|\/\.{1,2}(?:\/|$)/.test(url) || PRIVATE.test(match[3])) return false;
  const labels = match[1].toLowerCase().split('.');
  const suffix = labels[labels.length - 1];
  return labels.length >= 2 && labels.every((label: string) => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label)) &&
    /^[a-z]{2,63}$/.test(suffix) &&
    !['localhost', 'local', 'lan', 'internal', 'home', 'arpa', 'onion', 'localdomain'].includes(suffix);
};

const playback = (call: MethodCall): Playback => {
  const assetId = call.argument('assetId') as string;
  const title = call.argument('title') as string;
  const subtitle = call.argument('subtitle') as string;
  const duration = call.argument('duration') as number;
  const position = call.argument('position') as number;
  const playing = call.argument('playing') as boolean;
  const rate = call.argument('rate') as number;
  const url = call.argument('url') as string;
  if (typeof assetId !== 'string' || !/^[a-zA-Z0-9._:-]{1,128}$/.test(assetId) || PRIVATE.test(assetId) ||
    typeof title !== 'string' || !title.trim() || title.length > 160 || PRIVATE.test(title) ||
    typeof subtitle !== 'string' || subtitle.length > 96 || PRIVATE.test(subtitle) ||
    !Number.isSafeInteger(duration) || duration < 0 || !Number.isSafeInteger(position) || position < 0 ||
    typeof playing !== 'boolean' || !Number.isFinite(rate) || rate < 0.125 || rate > 3 ||
    typeof url !== 'string' || url.length > 4096) throw new Error('argument');
  return {
    metadata: { assetId: assetId, title: title, subtitle: subtitle, duration: duration },
    position: position, updated: Date.now(), playing: playing, rate: rate, url: url,
  };
};

// 避免投屏设备无响应时拖住下一次销毁和会话切换。
const bounded = async <T>(work: Promise<T>): Promise<T> => {
  let timer = -1;
  const timeout = new Promise<T>((_resolve, reject) => {
    timer = setTimeout(() => reject(new Error('timeout')), 5000);
  });
  try {
    return await Promise.race([work, timeout]);
  } finally {
    clearTimeout(timer);
  }
};

export class SuperXdAnimeCastPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private pending: Promise<void> = Promise.resolve();
  private session: avSession.AVSession | null = null;
  private sessionGeneration: number = 0;
  // 授权在切集时立即失效，原生连接仍要等串行清理时主动停止。
  private connecting: boolean = false;
  // 已通知 Flutter 静音。重选设备进入 connecting 时，上一台设备可能仍在投屏。
  private casting: boolean = false;
  private controller: avSession.AVCastController | null = null;
  private file: fileIo.File | null = null;
  private current: Playback | null = null;
  private owner: number = 0;
  private retired: number = 0;
  private filesDir: string = '';
  private requested: CastRequest | null = null;
  private picker: avSession.AVCastPickerHelper | null = null;
  private expires: number = -1;
  private readonly onBackground = (): void => this.abandon();

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.filesDir = binding.getApplicationContext().filesDir;
    SuperXdHostState.getInstance().addBackgroundListener(this.onBackground);
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'superxd/anime_cast');
    this.channel.setMethodCallHandler(this);
    this.retired = 0;
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    SuperXdHostState.getInstance().removeBackgroundListener(this.onBackground);
    this.cancelRequest();
    this.filesDir = '';
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.pending = this.pending.then(() => this.release()).catch(warn);
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (!['openCastPicker', 'updatePlayback', 'dispose'].includes(call.method)) {
      result.notImplemented();
      return;
    }
    const channel = this.channel;
    // 等待获取控制器或 prepare 时也要立即撤销旧授权，不能等串行队列排到切集。
    const request = this.requested;
    if (request !== null) {
      try {
        const owner = call.argument('sessionId') as number;
        if (owner > request.owner || (owner === request.owner && (call.method !== 'updatePlayback' ||
          request.assetId !== call.argument('assetId') || request.url !== call.argument('url')))) this.cancelRequest();
      } catch (error) {
        this.cancelRequest();
      }
    }
    this.pending = this.pending.then(async () => {
      if (channel === null || this.channel !== channel) return;
      let outcome = 'failed';
      try {
        outcome = await this.handle(call, channel);
      } catch (error) {
        warn(error);
      }
      // prepare 被重选打断后若已退到后台，新选择器可能提前返回，不能把静音留到下次播放。
      if (this.session === null && this.casting && this.channel === channel) await this.release();
      if (this.channel === channel) result.success(outcome);
    }).catch(warn);
  }

  private async handle(call: MethodCall, channel: MethodChannel): Promise<string> {
    const id = call.argument('sessionId') as number;
    if (!Number.isSafeInteger(id) || id < 1) return 'failed';
    if (call.method === 'dispose') {
      this.retired = Math.max(this.retired, id);
      if (id === this.owner) await this.release();
      return 'ok';
    }
    const host = SuperXdHostState.getInstance();
    const context = host.getAbilityContext();
    const pick = call.method === 'openCastPicker';
    if (pick && (deviceInfo.sdkApiVersion < 14 || !canIUse('SystemCapability.Multimedia.AVSession.AVCast'))) {
      return 'unsupported';
    }
    if (context === null || id <= this.retired || id < this.owner ||
      ((pick || id !== this.owner) && !host.isForeground())) return 'failed';
    const next = playback(call);
    let mediaUri = next.url;
    // 离线正片的后台进度同步不创建回环服务，只有用户本次打开投屏时才借用 MP4 根租约。
    if (pick && next.url.startsWith('/')) {
      mediaUri = call.argument('mediaUri') as string;
      if (!isAnimeMediaLease(mediaUri) || !mediaUri.endsWith('/0.mp4')) return 'failed';
    }
    const changed = this.current?.url !== next.url || this.current?.metadata.assetId !== next.metadata.assetId ||
      this.owner !== id;
    let opened: fileIo.File | null = null;
    if (changed && !isAnimeMediaLease(next.url) && !publicMedia(next.url)) {
      if (!next.url.startsWith('/')) return 'failed';
      opened = openAnimeOffline(next.url, this.filesDir);
    }
    try {
      if (changed) {
        await this.release();
        this.owner = id;
        this.file = opened;
      } else if (pick && this.connecting) {
        // outputDeviceChange 不带选择器标识，重选须隔离旧会话，但不能按同名路径重开文件。
        await this.release(false, true);
      }
      if (this.session === null) {
        this.current = null;
        await this.create(context, channel);
      }
      const session = this.session;
      if (session === null || this.channel !== channel) throw new Error('detached');
      await this.publish(session, next);
      if (pick && deviceInfo.sdkApiVersion >= 14) {
        if (!this.fileCurrent(next.url)) {
          // 保留本页的媒体身份，连续重选也不得从已被替换的路径重新取得描述符。
          await this.disconnect(true);
          this.closeFile();
          return 'failed';
        }
        if (!host.isForeground() || this.channel !== channel || host.getAbilityContext() !== context) {
          await this.release();
          return 'failed';
        }
        this.cancelRequest();
        const request: CastRequest = {
          owner: id, assetId: next.metadata.assetId, url: next.url, mediaUri: mediaUri,
        };
        this.requested = request;
        const picker = new avSession.AVCastPickerHelper(context);
        this.picker = picker;
        picker.on('pickerStateChange', (state: AVCastPickerState) => {
          if (state === AVCastPickerState.STATE_DISAPPEARING && this.requested === request &&
            !this.connecting) this.abandon();
        });
        this.expires = setTimeout(() => this.abandon(), 60000);
        await bounded(picker.select({ sessionType: 'video' }));
      }
      return 'ok';
    } catch (error) {
      warn(error);
      await this.release(true);
      return nativeErrorCode(error) === 801 ? 'unsupported' : 'failed';
    }
  }

  private abandon(): void {
    const request = this.requested;
    this.cancelRequest();
    if (request !== null && (this.connecting || this.controller === null)) {
      this.casting = false;
      this.channel?.invokeMethod('castEnded', request.owner);
    }
  }

  private cancelRequest(): void {
    this.requested = null;
    if (this.expires !== -1) clearTimeout(this.expires);
    this.expires = -1;
    try {
      if (deviceInfo.sdkApiVersion >= 14) this.picker?.off('pickerStateChange');
    } catch (error) {
      warn(error);
    }
    this.picker = null;
  }

  private authorized(request: CastRequest): boolean {
    return this.requested === request && this.owner === request.owner && this.current?.url === request.url &&
      this.current.metadata.assetId === request.assetId && this.channel !== null &&
      SuperXdHostState.getInstance().isForeground();
  }

  private async create(context: common.UIAbilityContext, channel: MethodChannel): Promise<void> {
    const creating = avSession.createAVSession(context, TAG, 'video');
    try {
      this.session = await bounded(creating);
    } catch (error) {
      // 超时后才创建成功的会话依然由本次请求负责销毁。
      creating.then((late: avSession.AVSession) => late.destroy()).catch(warn);
      throw error as Error;
    }
    const session = this.session;
    const generation = this.sessionGeneration;
    const current = (): boolean => this.session === session && this.sessionGeneration === generation &&
      this.channel === channel;
    if (this.channel !== channel) throw new Error('detached');
    const extras: Record<string, Object> = { 'requireAbilityList': ['url-cast'] };
    await bounded(session.setExtras(extras));
    session.on('outputDeviceChange', (state: avSession.ConnectionState, device: avSession.OutputDeviceInfo) => {
      if (!current()) return;
      const request = this.requested;
      const remote = device?.devices?.some((item: avSession.DeviceInfo) =>
        item.castCategory === avSession.AVCastCategory.CATEGORY_REMOTE);
      const connecting = state === avSession.ConnectionState.STATE_CONNECTING;
      const connected = remote && state === avSession.ConnectionState.STATE_CONNECTED;
      if ((connecting || connected) && request !== null && this.authorized(request)) this.connecting = true;
      if (connecting) return;
      if (!connected) this.abandon();
      this.pending = this.pending.then(async () => {
        if (!current()) return;
        if (!connected) {
          await this.disconnect(false);
          return;
        }
        if (request === null || !this.authorized(request)) return;
        try {
          const controller = await bounded(session.getAVCastController());
          if (!this.authorized(request)) return;
          const next = this.current;
          if (!controller || next === null || this.channel !== channel) throw new Error('controller');
          this.unlisten();
          this.controller = controller;
          controller.on('error', () => {
            this.pending = this.pending.then(async () => {
              if (current() && this.controller === controller) await this.disconnect(true);
            }).catch(warn);
          });
          await this.control(controller, null, next, request);
          if (!this.authorized(request)) {
            // 由队列中的下一条命令判定是重选同一成品，还是切集并归还描述符。
            await this.release(false, true);
            return;
          }
          this.connecting = false;
          this.cancelRequest();
          this.casting = true;
          this.channel?.invokeMethod('casting', this.owner);
        } catch (error) {
          warn(error);
          if (this.authorized(request)) await this.disconnect(true);
          else await this.release(false, true);
        }
      }).catch(warn);
    });
    await bounded(session.activate());
  }

  private async publish(session: avSession.AVSession, next: Playback): Promise<void> {
    const previous = this.current;
    const metadata = next.metadata;
    if (previous === null || previous.metadata.assetId !== metadata.assetId ||
      previous.metadata.title !== metadata.title || previous.metadata.subtitle !== metadata.subtitle ||
      previous.metadata.duration !== metadata.duration) await bounded(session.setAVMetadata(metadata));
    await bounded(session.setAVPlaybackState({
      state: next.playing ? avSession.PlaybackState.PLAYBACK_STATE_PLAY : avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
      position: { elapsedTime: next.position, updateTime: next.updated }, speed: next.rate,
    }));
    this.current = next;
    if (this.controller !== null && this.channel !== null) {
      try {
        await this.control(this.controller, previous, next);
      } catch (error) {
        warn(error);
        await this.disconnect(true);
      }
    }
  }

  private async control(controller: avSession.AVCastController, previous: Playback | null, next: Playback,
    request?: CastRequest): Promise<void> {
    if (request !== undefined) {
      const description: avSession.AVMediaDescription = {
        assetId: next.metadata.assetId, title: next.metadata.title, subtitle: next.metadata.subtitle,
        duration: next.metadata.duration, startPosition: next.position, mediaType: 'VIDEO', mediaUri: request.mediaUri,
      };
      if (!this.fileCurrent(request.url)) throw new Error('changed');
      if (this.file !== null) description.fdSrc = { fd: this.file.fd };
      // 同一 assetId 先 prepare，再 start。两步均带合法 mediaUri，离线文件另附只读描述符。
      const item: avSession.AVQueueItem = { itemId: 0, description: description };
      await bounded(controller.prepare(item));
      if (!this.authorized(request) || controller !== this.controller) return;
      if (!this.fileCurrent(request.url)) throw new Error('changed');
      await bounded(controller.start(item));
    } else if (previous !== null) {
      // 只下发用户跳转，不把每次进度刷新变成远端 seek。
      const expected = previous.position + (previous.playing ? (next.updated - previous.updated) * previous.rate : 0);
      if (Math.abs(next.position - expected) > 1500 || (!previous.playing && previous.position !== next.position)) {
        await bounded(controller.sendControlCommand({ command: 'seek', parameter: next.position }));
      }
    }
    if (request !== undefined ? !next.playing : previous?.playing !== next.playing) {
      await bounded(controller.sendControlCommand({ command: next.playing ? 'play' : 'pause' }));
    }
    if (request !== undefined ? next.rate !== 1 : previous?.rate !== next.rate) {
      await bounded(controller.sendControlCommand({ command: 'setSpeed', parameter: animePlaybackSpeed(next.rate) }));
    }
  }

  private unlisten(): void {
    try {
      this.controller?.off('error');
    } catch (error) {
      warn(error);
    }
    this.controller = null;
  }

  private async disconnect(failed: boolean, stop: boolean = false, keepMedia: boolean = false): Promise<void> {
    const session = this.session;
    const request = this.requested;
    const active = this.controller !== null;
    const notify = request !== null || (this.casting && !keepMedia);
    const shouldStop = (failed || stop) && (active || this.connecting);
    this.connecting = false;
    this.unlisten();
    this.cancelRequest();
    if (notify) {
      this.casting = false;
      this.channel?.invokeMethod(failed ? 'castFailed' : 'castEnded', request?.owner ?? this.owner);
    }
    if (shouldStop && session !== null) {
      try {
        await bounded(session.stopCasting());
      } catch (error) {
        warn(error);
      }
    }
  }

  // 持有原描述符期间，同一私有目录下删除重下的文件不会沿用原 inode。
  private fileCurrent(url: string): boolean {
    if (!url.startsWith('/')) return true;
    if (this.file === null) return false;
    try {
      const path = fileIo.lstatSync(url);
      return path.isFile() && !path.isSymbolicLink() && path.ino === fileIo.statSync(this.file.fd).ino;
    } catch (error) {
      warn(error);
      return false;
    }
  }

  private closeFile(): void {
    try {
      if (this.file !== null) fileIo.closeSync(this.file);
    } catch (error) {
      warn(error);
    }
    this.file = null;
  }

  private async release(failed: boolean = false, keepMedia: boolean = false): Promise<void> {
    const session = this.session;
    if (session !== null) {
      // 即使底层复用会话对象，也不能再接收本代的设备或控制器回调。
      this.sessionGeneration++;
      try {
        session.off('outputDeviceChange');
      } catch (error) {
        warn(error);
      }
    }
    await this.disconnect(failed, true, keepMedia);
    if (session !== null) {
      this.session = null;
      try {
        await bounded(session.deactivate());
      } catch (error) {
        warn(error);
      }
      try {
        await bounded(session.destroy());
      } catch (error) {
        warn(error);
      }
    }
    if (!keepMedia) {
      this.current = null;
      this.closeFile();
      this.owner = 0;
    }
  }
}
