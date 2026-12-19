import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

import { nativeErrorCode } from './NativeError';
import { SuperXdHostState } from './SuperXdHostState';

const TAG = 'SuperXdMangaFilesPlugin';
const MAX_BYTES = 2 * 1024 * 1024 * 1024;
const MAX_FILES = 5000;
const MAX_DEPTH = 3;
const MANGA_FILE = /^(?:comicinfo\.xml|details\.json|cover\..+|.+\.(?:cbz|zip|cbr|rar|cb7|7z|cbt|tar|epub|jpg|jpeg|png|webp|avif|jp2|j2k|jxl))$/i;

interface PickedItem {
  path: string;
  name: string;
  root: string;
  fileCount?: number;
}

const safeName = (raw: string): string => {
  const name = raw.replace(/[\/\\:*?"<>|\x00-\x1f\x7f-\x9f]/g, '').trim();
  return name.startsWith('.') ? '' : name;
};

const uniqueName = (name: string, names: Set<string>): string => {
  if (!name) throw new Error('name');
  const dot = name.lastIndexOf('.');
  const stem = dot < 0 ? name : name.substring(0, dot);
  const extension = dot < 0 ? '' : name.substring(dot);
  let candidate = name;
  for (let index = 2; names.has(candidate.toLowerCase()); index++) {
    candidate = stem + ' (' + index.toString() + ')' + extension;
  }
  names.add(candidate.toLowerCase());
  return candidate;
};

// Dart 释放正常会话。下次导入时只回收异常退出后遗留的过期目录。
const cleanStale = async (parent: string): Promise<void> => {
  const cutoff = Date.now() / 1000 - 86400;
  const entries = await fileIo.listFile(parent, { listNum: MAX_FILES });
  for (const entry of entries) {
    if (!/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/i.test(entry)) continue;
    const path = parent + '/' + entry;
    try {
      const stat = await fileIo.lstat(path);
      if (stat.isDirectory() && !stat.isSymbolicLink() && stat.mtime < cutoff) await fileIo.rmdir(path);
    } catch (error) {
      hilog.warn(0, TAG, 'cleanup code=%{public}d', nativeErrorCode(error));
    }
  }
};

class PickSession {
  cancelled: boolean = false;
  private readonly buffer: ArrayBuffer = new ArrayBuffer(64 * 1024);
  private total: number = 0;
  private count: number = 0;
  // 每个文件最多带三层目录，另给无关条目设遍历预算，防止一次列出无限个文件名。
  private remainingEntries: number = (MAX_DEPTH + 1) * MAX_FILES;

  checkActive(): void {
    if (this.cancelled) throw new Error('detached');
  }

  private async copyFile(source: string, target: string): Promise<void> {
    this.checkActive();
    if (this.count >= MAX_FILES) throw new Error('files');
    const input = await fileIo.open(source, fileIo.OpenMode.READ_ONLY | fileIo.OpenMode.NOFOLLOW);
    try {
      const stat = await fileIo.stat(input.fd);
      if (!stat.isFile() || stat.size > MAX_BYTES - this.total) throw new Error('size');
      const output = await fileIo.open(target, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
      try {
        const start = this.total;
        while (true) {
          this.checkActive();
          const length = await fileIo.read(input.fd, this.buffer);
          if (length === 0) break;
          if (length < 0 || length > MAX_BYTES - this.total) throw new Error('size');
          const written = await fileIo.write(output.fd, this.buffer, { length: length });
          if (written !== length) throw new Error('write');
          this.total += length;
        }
        if (stat.size > 0 && this.total - start !== stat.size) throw new Error('changed');
        this.count++;
      } finally {
        await fileIo.close(output);
      }
    } finally {
      await fileIo.close(input);
    }
  }

  private async copyTree(source: string, target: string, depth: number): Promise<void> {
    this.checkActive();
    const entries = await fileIo.listFile(source, { listNum: this.remainingEntries + 1 });
    this.remainingEntries -= entries.length;
    if (this.remainingEntries < 0) throw new Error('entries');
    await fileIo.mkdir(target);
    const names = new Set<string>();
    for (const entry of entries) {
      this.checkActive();
      const clean = safeName(entry);
      if (!clean || entry.includes('/')) continue;
      const path = source + '/' + entry;
      const stat = await fileIo.lstat(path);
      if (stat.isSymbolicLink()) continue;
      if (stat.isDirectory() && depth < MAX_DEPTH) {
        await this.copyTree(path, target + '/' + uniqueName(clean, names), depth + 1);
      } else if (stat.isFile() && MANGA_FILE.test(clean)) {
        await this.copyFile(path, target + '/' + uniqueName(clean, names));
      }
    }
  }

  async copy(uris: string[], root: string, directory: boolean): Promise<PickedItem | PickedItem[]> {
    const names = new Set<string>();
    const files: PickedItem[] = [];
    for (const uri of uris) {
      const document = new fileUri.FileUri(uri);
      const name = uniqueName(safeName(document.name), names);
      const path = root + '/' + name;
      if (directory) {
        const stat = await fileIo.lstat(document.path);
        if (!stat.isDirectory() || stat.isSymbolicLink()) throw new Error('folder');
        await this.copyTree(document.path, path, 0);
        const folder: PickedItem = { path: path, name: name, root: root, fileCount: this.count };
        return folder;
      }
      await this.copyFile(uri, path);
      files.push({ path: path, name: name, root: root });
    }
    return files;
  }
}

export class SuperXdMangaFilesPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private pending: PickSession | null = null;
  private cacheDir: string = '';

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.cacheDir = binding.getApplicationContext().cacheDir;
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'superxd/manga_files');
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    if (this.pending) this.pending.cancelled = true;
    this.pending = null;
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    const directory = call.method === 'pickDirectory';
    if (!directory && call.method !== 'pickFiles') {
      result.notImplemented();
      return;
    }
    const context = SuperXdHostState.getInstance().getAbilityContext();
    if (this.pending || !context || !this.channel) {
      result.error('BUSY', '文件选择器忙碌中', null);
      return;
    }
    if (directory && !canIUse('SystemCapability.FileManagement.UserFileService.FolderSelection')) {
      result.error('FOLDER_UNSUPPORTED', '此设备不支持文件夹，请改选归档', null);
      return;
    }
    const session = new PickSession();
    this.pending = session;
    this.pick(context, session, directory, !directory && call.argument('multiple') === true, result);
  }

  private async pick(context: common.UIAbilityContext, session: PickSession, directory: boolean,
    multiple: boolean, result: MethodResult): Promise<void> {
    let root = '';
    try {
      const options = new picker.DocumentSelectOptions();
      if (directory) options.selectMode = picker.DocumentSelectMode.FOLDER;
      // API 20 及以下系统选择器一次最多勾选 500 个文件。
      const limit = multiple ? (deviceInfo.sdkApiVersion >= 21 ? MAX_FILES : 500) : 1;
      options.maxSelectNumber = limit;
      const uris = await new picker.DocumentViewPicker(context).select(options);
      session.checkActive();
      if (uris.length === 0) {
        const empty: PickedItem[] = [];
        result.success(directory ? null : empty);
        return;
      }
      if (uris.length > limit) throw new Error('selection');
      const parent = this.cacheDir + '/manga_pick';
      if (await fileIo.access(parent)) {
        const stat = await fileIo.lstat(parent);
        if (!stat.isDirectory() || stat.isSymbolicLink()) throw new Error('cache');
        await cleanStale(parent);
      } else {
        await fileIo.mkdir(parent);
      }
      const path = parent + '/' + util.generateRandomUUID(true);
      await fileIo.mkdir(path);
      root = path;
      const outcome = await session.copy(uris, root, directory);
      session.checkActive();
      result.success(outcome);
    } catch (error) {
      if (root) {
        try {
          await fileIo.rmdir(root);
        } catch (failure) {
          hilog.warn(0, TAG, 'cleanup code=%{public}d', nativeErrorCode(failure));
        }
      }
      if (!session.cancelled) {
        const code = nativeErrorCode(error);
        hilog.warn(0, TAG, 'pick code=%{public}d', code);
        if (directory && code === 801) {
          result.error('FOLDER_UNSUPPORTED', '此设备不支持文件夹，请改选归档', null);
        } else {
          result.error('PICK_FAILED', '文件读取失败', null);
        }
      }
    } finally {
      if (this.pending === session) this.pending = null;
    }
  }
}
