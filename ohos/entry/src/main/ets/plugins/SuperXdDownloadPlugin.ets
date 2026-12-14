import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { deviceInfo, request } from '@kit.BasicServicesKit';
import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { nativeErrorCode } from './NativeError';

class DownloadJob {
  task: request.agent.Task;
  hops: number;
  location: string = '';
  status: number = 0;
  lastProgress: number = 0;
  finishing: boolean = false;
  startRequested: boolean = false;
  startFailed: boolean = false;

  constructor(task: request.agent.Task, hops: number) {
    this.task = task;
    this.hops = hops;
  }
}

// The system owns the transfer. Only the opaque task handle and hop count are persisted here.
export class SuperXdDownloadPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private context: common.Context | null = null;
  private store: preferences.Preferences | null = null;
  private jobs: Map<string, DownloadJob> = new Map();
  private pending: Promise<void> = Promise.resolve();

  getUniqueClassName(): string { return 'SuperXdDownload'; }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.context = binding.getApplicationContext();
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'superxd/ohos_download');
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.jobs.forEach((job: DownloadJob) => this.detach(job));
    this.jobs.clear();
    this.context = null;
    this.store = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    this.pending = this.pending.then(async () => {
      result.success(await this.execute(call));
    }).catch((error: Error) => {
      if (call.method === 'pause' || call.method === 'resume') {
        result.success(false);
      } else {
        result.error('TRANSFER_FAILED', '系统下载任务未完成', nativeErrorCode(error));
      }
    });
  }

  private async execute(call: MethodCall): Promise<Object | null> {
    const id = call.argument('id') as string;
    if (!this.context || !/^[a-f0-9-]{36}$/.test(id)) throw new Error('invalid id');
    if (!this.store) this.store = preferences.getPreferencesSync(this.context, { name: 'superxd_transfers' });
    const handle = this.store.getSync(id, '') as string;
    const tid = handle.split(':')[0];
    if (call.method === 'enqueue') {
      if (tid) throw new Error('duplicate task');
      await this.create(id, call.argument('url') as string, 0);
      return null;
    }
    if (!tid) return null;
    if (call.method === 'cancel' || call.method === 'forget') {
      await this.remove(id, tid);
      return null;
    }
    try {
      if (call.method === 'lookup') {
        let info = await request.agent.show(tid);
        const state = this.state(info.progress);
        if (!this.jobs.has(id) && (state === 'running' || state === 'waiting' || state === 'paused')) {
          const task = await request.agent.getTask(this.context, tid);
          if (!this.channel) throw new Error('detached');
          const job = new DownloadJob(task, Number(handle.split(':')[1]) || 0);
          try {
            this.watch(id, job);
          } catch (error) {
            // 部分注册失败不能让后续对账误以为监听齐全。保留系统任务和已下载文件。
            this.jobs.delete(id);
            this.detach(job);
            throw error as Error;
          }
          // 监听注册期间状态可能已变，不能沿用第一次查询结果。
          info = await request.agent.show(tid);
        }
        const attached = this.jobs.get(id);
        // 进程可能在保存 tid 后、首次 start 之前退出。只启动原任务一次，不创建新任务或恢复已暂停任务。
        if (info.progress.state === request.agent.State.INITIALIZED && attached && !attached.startRequested && !attached.finishing) {
          attached.startRequested = true;
          try {
            await attached.task.start();
          } catch (_) {
            // 此时任务可能已暂停或已在运行。复查也失败时保留标记，下次仍以系统状态为准。
            attached.startFailed = true;
          }
          info = await request.agent.show(tid);
        }
        if (info.progress.state === request.agent.State.INITIALIZED && attached?.startFailed) {
          return this.update(id, info.progress, 'failed');
        }
        return this.update(id, info.progress);
      }
      const job = this.jobs.get(id);
      if (!job || job.finishing) return false;
      if (call.method === 'pause') {
        await job.task.pause();
        return (await request.agent.show(tid)).progress.state === request.agent.State.PAUSED;
      }
      if (call.method === 'resume') {
        await job.task.resume();
        return true;
      }
      return null;
    } catch (error) {
      if (nativeErrorCode(error) !== 21900006) throw error as Error;
      await this.remove(id, tid);
      return null;
    }
  }

  private async create(id: string, url: string, hops: number): Promise<void> {
    if (!this.context || !this.store || !url.startsWith('https://') || url.length > 8192 || hops > 4) {
      throw new Error('invalid transfer');
    }
    const config: request.agent.Config = {
      action: request.agent.Action.DOWNLOAD, mode: request.agent.Mode.BACKGROUND,
      url, method: 'GET', retry: false, redirect: false, overwrite: true, gauge: true,
      saveas: this.context.filesDir + '/toolbox/downloads/' + id + '.part',
      title: 'SuperXD', description: '百宝箱下载', metered: true, roaming: false
    };
    if (deviceInfo.sdkApiVersion >= 20) config.timeout = { connectionTimeout: 30, totalTimeout: 86400 };
    const task = await request.agent.create(this.context, config);
    try {
      if (!this.store || !this.channel) throw new Error('detached');
      this.store.putSync(id, task.tid + ':' + hops);
      this.store.flushSync();
      const job = new DownloadJob(task, hops);
      this.watch(id, job);
      job.startRequested = true;
      await task.start();
    } catch (error) {
      await this.remove(id, task.tid);
      throw error as Error;
    }
  }

  private watch(id: string, job: DownloadJob): void {
    this.jobs.set(id, job);
    const task = job.task;
    task.on('response', (response: request.agent.HttpResponse) => {
      job.status = response.statusCode;
      if (job.status >= 300 && job.status < 400) {
        job.location = response.headers.get('location')?.[0] ?? response.headers.get('Location')?.[0] ?? '';
      }
    });
    task.on('progress', (progress: request.agent.Progress) => {
      if (job.finishing || this.jobs.get(id) !== job || Date.now() - job.lastProgress < 300) return;
      job.lastProgress = Date.now();
      if (this.state(progress) === 'running') this.send(this.update(id, progress));
    });
    task.on('pause', (progress: request.agent.Progress) => {
      if (this.jobs.get(id) === job) this.send(this.update(id, progress));
    });
    const finish = (progress: request.agent.Progress): void => {
      if (this.jobs.get(id) !== job || job.finishing) return;
      job.finishing = true;
      this.pending = this.pending.then(async () => {
        if (this.jobs.get(id) !== job) return;
        if (job.status >= 300 && job.status < 400) {
          const next = await this.redirect(job);
          if (this.jobs.get(id) !== job) return;
          await this.remove(id, task.tid);
          if (next) {
            await this.create(id, next, job.hops + 1);
            return;
          }
          this.send(this.update(id, progress, 'failed'));
          return;
        }
        this.send(this.update(id, progress));
      }).catch(() => this.send(this.update(id, progress, 'failed')));
    };
    task.on('completed', finish);
    task.on('failed', finish);
    task.on('remove', finish);
  }

  private redirect(job: DownloadJob): Promise<string> {
    if (!job.location || job.location.length > 8192 || job.hops >= 4) return Promise.resolve('');
    return new Promise<string>((resolve) => {
      const timer = setTimeout(() => resolve(''), 3000);
      const done = (text: string): void => { clearTimeout(timer); resolve(text); };
      const args = new Map<string, Object>();
      args.set('base', job.task.config.url);
      args.set('location', job.location);
      const callback: MethodResult = {
        success: (value: Object): void => done(typeof value === 'string' ? value : ''),
        error: (): void => done(''),
        notImplemented: (): void => done('')
      };
      this.channel?.invokeMethod('redirect', args, callback);
    });
  }

  private state(p: request.agent.Progress): string {
    switch (p.state) {
      case request.agent.State.INITIALIZED:
      case request.agent.State.WAITING: return 'waiting';
      case request.agent.State.RUNNING: return 'running';
      case request.agent.State.COMPLETED: return 'complete';
      case request.agent.State.PAUSED: return 'paused';
      case request.agent.State.STOPPED:
      case request.agent.State.REMOVED: return 'cancelled';
      default: return 'failed';
    }
  }

  private update(id: string, progress: request.agent.Progress, state: string = ''): Map<string, Object> {
    const data = new Map<string, Object>();
    data.set('id', id);
    data.set('state', state || this.state(progress));
    data.set('size', progress.sizes[0] ?? -1);
    data.set('done', progress.processed);
    return data;
  }

  private send(data: Map<string, Object>): void {
    this.channel?.invokeMethod('update', data);
  }

  private detach(job: DownloadJob): void {
    try {
      job.task.off('progress');
      job.task.off('pause');
      job.task.off('completed');
      job.task.off('failed');
      job.task.off('response');
      job.task.off('remove');
    } catch (_) {
      // The service also releases callbacks when the task is removed.
    }
  }

  private async remove(id: string, tid: string): Promise<void> {
    const job = this.jobs.get(id);
    if (job) {
      this.jobs.delete(id);
      this.detach(job);
    }
    try {
      await request.agent.remove(tid);
    } catch (error) {
      if (nativeErrorCode(error) !== 21900006) throw error as Error;
    }
    this.store?.deleteSync(id);
    this.store?.flushSync();
  }
}
