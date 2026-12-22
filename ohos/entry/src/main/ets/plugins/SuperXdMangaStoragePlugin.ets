import { util } from '@kit.ArkTS';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

import { nativeErrorCode } from './NativeError';
import { SuperXdHostState } from './SuperXdHostState';

const TAG = 'SuperXdMangaStorage';
const DISPLAY_PATH = '下载 › SuperXD › Manga';
const ROOTS = ['local', 'downloads', 'autobackup'];
const MAX_FILES = 10000;
const MAX_BYTES = 2 * 1024 * 1024 * 1024;
const MAX_DEPTH = 16;
const CONFIG = 'external_storage.json';
const STORAGE_CONFLICT = new Error('conflict');
const STORAGE_UNCONFIRMED = new Error('unconfirmed');

interface Binding {
  uri: string;
  bindingId: string;
  displayPath: string;
}

interface Location {
  mode: string;
  available: boolean;
  displayPath: string;
  supportsCustomPicker: boolean;
  supportsAppDocumentsShortcut: boolean;
  bindingId: string | null;
  error: string | null;
}

interface Entry {
  name: string;
  relativePath: string[];
  isDirectory: boolean;
  size: number;
  modifiedMs: number;
}

const location = (uri: string | null, available: boolean = true): Location => {
  const external = uri !== null || !available;
  return {
    mode: external ? 'external' : 'private',
    available: available,
    displayPath: external ? DISPLAY_PATH : '',
    supportsCustomPicker: false,
    supportsAppDocumentsShortcut: false,
    bindingId: uri ? uri + '/Manga' : null,
    error: available ? null : '目录授权已失效，请重新选择',
  };
};

const validSegment = (name: string): boolean => typeof name === 'string' && name.length > 0 &&
  name !== '.' && name !== '..' && !/[\/\\\x00-\x1f\x7f-\x9f\ud800-\udfff]/u.test(name);

const relativePath = (call: MethodCall): string[] => {
  const segments = call.argument('relativePath') as string[];
  if (!Array.isArray(segments) || segments.length > MAX_DEPTH || !ROOTS.includes(segments[0]) || !segments.every(validSegment)) {
    throw new Error('path');
  }
  if (call.method === 'deleteEntry' &&
    (segments.length < 2 || (segments[0] !== 'downloads' && segments[0] !== 'autobackup'))) throw new Error('delete');
  return segments;
};

// 只有明确不存在才能按缺失处理。失权、链接或 I/O 失败不能让对账误删登记。
const inspect = async (path: string): Promise<fileIo.Stat | null> => {
  try {
    const stat = await fileIo.lstat(path);
    if (stat.isSymbolicLink() || (!stat.isDirectory() && !stat.isFile())) throw new Error('type');
    return stat;
  } catch (error) {
    if (nativeErrorCode(error) === 13900002) return null;
    throw error as Error;
  }
};

const directory = async (path: string, create: boolean): Promise<boolean> => {
  const stat = await inspect(path);
  if (stat === null) {
    if (!create) return false;
    await fileIo.mkdir(path);
    return true;
  }
  if (!stat.isDirectory()) throw new Error('directory');
  return true;
};

const parents = async (root: string, segments: string[], create: boolean): Promise<boolean> => {
  let path = root;
  for (let index = 0; index < segments.length - 1; index++) {
    path += '/' + segments[index];
    if (!await directory(path, create)) return false;
  }
  return true;
};

const modified = (stat: fileIo.Stat): number => {
  const nanos = stat.mtimeNs;
  return nanos === undefined ? Math.floor(stat.mtime * 1000) : Number(nanos / 1000000n);
};

const fileSize = (stat: fileIo.Stat): number =>
  Number.isSafeInteger(stat.size) && stat.size >= 0 ? stat.size : -1;

const sameItem = (staged: fileIo.Stat, current: fileIo.Stat | null): boolean =>
  current !== null && staged.ino > 0 && current.ino === staged.ino &&
  current.isDirectory() === staged.isDirectory() && current.size === staged.size &&
  current.mtime === staged.mtime && current.mtimeNs === staged.mtimeNs;

const entry = (relative: string[], stat: fileIo.Stat): Entry => {
  return {
    name: relative[relative.length - 1],
    relativePath: relative,
    isDirectory: stat.isDirectory(),
    size: stat.isDirectory() ? 0 : fileSize(stat),
    modifiedMs: modified(stat),
  };
};

const hash = (value: string): string => {
  if (canIUse('SystemCapability.Security.CryptoFramework.MessageDigest')) {
    const digest = cryptoFramework.createMd('SHA256');
    digest.updateSync({ data: new util.TextEncoder().encodeInto(value) });
    let output = '';
    for (const byte of digest.digestSync().data) output += byte.toString(16).padStart(2, '0');
    return output;
  }
  // 没有摘要能力时禁用命中，每次生成独立缓存，仍交给同一个工作区 LRU 回收。
  return (util.generateRandomUUID(true) + util.generateRandomUUID(true)).replace(/-/g, '');
};

class Transfer {
  private buffer: ArrayBuffer | null = null;
  private remaining: number = MAX_FILES;
  readonly active: () => boolean;
  published: boolean = false;

  constructor(active: () => boolean) {
    this.active = active;
  }

  private async removeTemporary(path: string, folder: boolean): Promise<void> {
    if (folder) await fileIo.rmdir(path);
    else await fileIo.unlink(path);
  }

  // 仅当原位已空、目标确为同一暂存项时，才能按已移动但回执丢失处理。
  private async checkFailedMove(temporary: string, target: string, staged: fileIo.Stat): Promise<boolean> {
    try {
      const destination = await inspect(target);
      const current = await inspect(temporary);
      if (current === null && sameItem(staged, destination)) return true;
      if (destination !== null || !sameItem(staged, current)) throw STORAGE_UNCONFIRMED;
      await this.removeTemporary(temporary, staged.isDirectory());
      return false;
    } catch (failure) {
      hilog.warn(0, TAG, 'checkMove code=%{public}d', nativeErrorCode(failure));
      throw STORAGE_UNCONFIRMED;
    }
  }

  // 临时项与目标放在同一目录。先关闭文件再改名，失败只回收本次创建的临时项。
  async publish(target: string, folder: boolean, replace: boolean,
    write: (temporary: string) => Promise<void>): Promise<void> {
    const temporary = target.substring(0, target.lastIndexOf('/')) + '/.manga-' + util.generateRandomUUID(true);
    if (await inspect(temporary)) throw new Error('temporary');
    if ((await inspect(target)) && !replace) throw STORAGE_CONFLICT;
    let staged: fileIo.Stat | null = null;
    try {
      await write(temporary);
      const original = replace ? null : await inspect(temporary);
      if (!replace && (!original || original.isDirectory() !== folder)) throw new Error('temporary');
      const occupied = await inspect(target);
      staged = original;
      if (occupied && !replace) throw STORAGE_CONFLICT;
      // 外部文件用拒绝覆盖模式，堵住最后一次判空与改名之间的同名竞态。
      if (!replace && !folder) await fileIo.moveFile(temporary, target, 1);
      else await fileIo.rename(temporary, target);
      this.published = true;
    } catch (error) {
      const code = nativeErrorCode(error);
      const conflict = error === STORAGE_CONFLICT ||
        (staged !== null && (code === 13900015 || (folder && code === 13900032)));
      if (staged !== null && !conflict) {
        this.published = await this.checkFailedMove(temporary, target, staged);
        throw error as Error;
      }
      try {
        const current = await inspect(temporary);
        if (staged && !sameItem(staged, current)) throw STORAGE_UNCONFIRMED;
        if (current) await this.removeTemporary(temporary, folder);
      } catch (failure) {
        hilog.warn(0, TAG, 'cleanup code=%{public}d', nativeErrorCode(failure));
        if (conflict) throw STORAGE_UNCONFIRMED;
      }
      if (conflict) throw STORAGE_CONFLICT;
      throw error as Error;
    }
  }

  async copy(source: string, target: string, stat: fileIo.Stat): Promise<void> {
    if (!stat.isFile() || fileSize(stat) < 0 || stat.size > MAX_BYTES) throw new Error('file');
    // 同一图册逐页复用缓冲区，纯枚举、计量和逐章核对不分配。
    if (this.buffer === null) this.buffer = new ArrayBuffer(64 * 1024);
    const buffer = this.buffer;
    const input = await fileIo.open(source, fileIo.OpenMode.READ_ONLY | fileIo.OpenMode.NOFOLLOW);
    try {
      const before = await fileIo.stat(input.fd);
      if (!before.isFile() || before.ino !== stat.ino || before.size !== stat.size ||
        modified(before) !== modified(stat)) throw new Error('source');
      const output = await fileIo.open(target, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.NOFOLLOW);
      try {
        let total = 0;
        while (true) {
          if (!this.active()) throw new Error('detached');
          const length = await fileIo.read(input.fd, buffer);
          if (length === 0) break;
          total += length;
          if (length < 0 || total > stat.size) throw new Error('size');
          if (await fileIo.write(output.fd, buffer, { length: length }) !== length) throw new Error('write');
        }
        const after = await fileIo.stat(input.fd);
        if (total !== stat.size || after.size !== total || modified(after) !== modified(stat)) throw new Error('changed');
      } finally {
        await fileIo.close(output);
      }
    } finally {
      await fileIo.close(input);
    }
  }

  // 同一遍历器负责清单、计量、目录导入与删除前检查。只有清单可按深度截断。
  async walk(path: string, segments: string[], depth: number, entries: Entry[] | null = null,
    destination: string | null = null, deleting: boolean = false): Promise<number> {
    const names = await fileIo.listFile(path, { listNum: this.remaining + 1 });
    this.remaining -= names.length;
    if (this.remaining < 0) throw new Error('entries');
    let total = 0;
    for (const name of names) {
      if (!this.active()) throw new Error('detached');
      if (!validSegment(name)) throw new Error('name');
      const child = path + '/' + name;
      const stat = await fileIo.lstat(child);
      if (stat.isSymbolicLink() || (!stat.isDirectory() && !stat.isFile())) {
        if (deleting || destination !== null) throw new Error('type');
        continue;
      }
      const relative = segments.concat(name);
      if (entries !== null) entries.push(entry(relative, stat));
      if (stat.isDirectory()) {
        if (depth <= 1) {
          if (entries === null) throw new Error('depth');
          continue;
        }
        const next = destination === null ? null : destination + '/' + name;
        if (next !== null) await fileIo.mkdir(next);
        total += await this.walk(child, relative, depth - 1, entries, next, deleting);
      } else if (destination !== null) {
        await this.copy(child, destination + '/' + name, stat);
      } else if (entries === null && !deleting) {
        if (fileSize(stat) < 0) throw new Error('size');
        total += stat.size;
      }
    }
    return total;
  }
}

export class SuperXdMangaStoragePlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private files: string = '';
  private cache: string = '';
  private bundle: string = '';
  private pending: Promise<void> = Promise.resolve();

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    const context = binding.getApplicationContext();
    this.files = context.filesDir;
    this.cache = context.cacheDir;
    this.bundle = context.applicationInfo.name;
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'superxd/manga_storage');
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    // 解绑与读写串行，避免同一引擎交错提交不同绑定的操作。
    const channel = this.channel;
    const active = (): boolean => channel !== null && channel === this.channel;
    this.pending = this.pending.then(async () => {
      if (!active()) return;
      const transfer = new Transfer(active);
      try {
        const response = await this.run(call, transfer);
        if (!active()) return;
        if (response === undefined) result.notImplemented();
        else result.success(response);
      } catch (error) {
        if (!active()) return;
        if (error === STORAGE_CONFLICT) {
          result.error('STORAGE_CONFLICT', '外部目录已有同名文件', null);
          return;
        }
        hilog.warn(0, TAG, 'operation code=%{public}d', nativeErrorCode(error));
        if (error === STORAGE_UNCONFIRMED) {
          result.error('STORAGE_UNCONFIRMED', '请检查外部目录是否有额外副本', null);
          return;
        }
        if (!transfer.published && (call.method === 'writeFile' || call.method === 'writeDirectory')) {
          result.error('STORAGE_NOT_PUBLISHED', '外部目录未写入', null);
          return;
        }
        result.error('MANGA_STORAGE', '外部存储目录不可用，请检查授权', null);
      }
    });
  }

  private base(): string {
    return this.files + '/toolbox/manga';
  }

  private async config(create: boolean): Promise<string | null> {
    if (!await parents(this.files, ['toolbox', 'manga', CONFIG], create)) return null;
    const path = this.base() + '/' + CONFIG;
    const stat = await inspect(path);
    if (stat && !stat.isFile()) throw new Error('config');
    return stat || create ? path : null;
  }

  private async readUri(): Promise<string | null> {
    const config = await this.config(false);
    if (config === null) return null;
    const binding = JSON.parse(await fileIo.readText(config, { length: 8192 })) as Binding;
    if (typeof binding.uri !== 'string' || binding.bindingId !== binding.uri + '/Manga') throw new Error('binding');
    return binding.uri;
  }

  private async root(uri: string, create: boolean): Promise<string> {
    // 仅信任 DOWNLOAD 模式返回的应用专属下载目录，配置不得把根重定向到任意文件夹。
    if (!uri.startsWith('file://docs/') || /[?#]/.test(uri)) throw new Error('uri');
    const download = new fileUri.FileUri(uri).path;
    if (!download.startsWith('/') || !download.endsWith('/Download/' + this.bundle) ||
      !download.substring(1).split('/').every(validSegment) ||
      !await directory(download, false)) throw new Error('download');
    const path = download + '/Manga';
    if (!await directory(path, create) || !await fileIo.access(path, fileIo.AccessModeType.READ_WRITE)) {
      throw new Error('permission');
    }
    return path;
  }

  private async bind(transfer: Transfer): Promise<Location | null> {
    const context = SuperXdHostState.getInstance().getAbilityContext();
    if (!context) throw new Error('foreground');
    const options = new picker.DocumentSaveOptions();
    options.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
    const uris = await new picker.DocumentViewPicker(context).save(options);
    if (uris.length === 0) return null;
    if (!transfer.active()) throw new Error('detached');
    const uri = uris[0].replace(/\/+$/, '');
    const root = await this.root(uri, true);
    for (const name of ROOTS) await directory(root + '/' + name, true);
    const config = await this.config(true);
    if (!config) throw new Error('config');
    const binding: Binding = { uri: uri, bindingId: uri + '/Manga', displayPath: DISPLAY_PATH };
    await transfer.publish(config, false, true, async (temporary: string) => {
      const output = await fileIo.open(temporary, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.NOFOLLOW);
      try {
        const text = JSON.stringify(binding);
        if (await fileIo.write(output.fd, text) !== new util.TextEncoder().encodeInto(text).length) throw new Error('config');
        if (!transfer.active()) throw new Error('detached');
      } finally {
        await fileIo.close(output);
      }
    });
    return location(uri);
  }

  private async current(): Promise<Location> {
    let uri: string | null = null;
    try {
      uri = await this.readUri();
      if (uri !== null) await this.root(uri, false);
      return location(uri);
    } catch (error) {
      hilog.warn(0, TAG, 'location code=%{public}d', nativeErrorCode(error));
      return location(uri, false);
    }
  }

  private async write(call: MethodCall, segments: string[], root: string, transfer: Transfer): Promise<void> {
    const source = call.argument('sourcePath') as string;
    const folder = call.method === 'writeDirectory';
    const base = source.startsWith(this.base() + '/') ? this.base() : this.cache;
    if (!source.startsWith(base + '/') || segments.length < 2) throw new Error('source');
    const parts = source.substring(base.length + 1).split('/');
    if (parts.length < 2 || !parts.every(validSegment)) throw new Error('source');
    // 私有数据库、凭据、脚本及其它工具的暂存文件不能经此通道导出。
    if (segments[0] === 'autobackup') {
      if (folder || parts.length !== 2 || !source.endsWith('.tachibk') || !segments[segments.length - 1].endsWith('.tachibk') ||
        (!(base === this.base() && parts[0] === 'autobackup') && !parts[0].startsWith('manga_temp_'))) throw new Error('backup');
    } else if (base !== this.base() ||
      (segments[0] === 'local' ? parts[0] !== 'local_import' : !['staging', 'offline'].includes(parts[0]))) {
      throw new Error('source');
    }
    if (!await parents(base, parts, false)) throw new Error('source');
    const stat = await inspect(source);
    if (!stat || stat.isDirectory() !== folder) throw new Error('source');
    await parents(root, segments, true);
    await transfer.publish(root + '/' + segments.join('/'), folder, false, async (temporary: string) => {
      if (folder) {
        await fileIo.mkdir(temporary);
        await transfer.walk(source, [], MAX_DEPTH, null, temporary);
      } else {
        await transfer.copy(source, temporary, stat);
      }
    });
  }

  private async materialize(call: MethodCall, path: string, stat: fileIo.Stat, transfer: Transfer,
    allowReuse: boolean): Promise<string> {
    const cache = this.cache + '/manga_ext_cache';
    const target = call.argument('cachePath') as string;
    const name = target.substring(cache.length + 1);
    if (!target.startsWith(cache + '/') || !/^[a-f0-9]{64}(\.[A-Za-z0-9]{1,10})?$/.test(name)) throw new Error('cache');
    const size = call.argument('expectedSize') as number | null;
    const time = call.argument('expectedModifiedMs') as number | null;
    if (!stat.isFile() || fileSize(stat) < 0 || stat.size > MAX_BYTES || (size != null && size !== stat.size) ||
      (time != null && time !== modified(stat))) throw new Error('changed');
    await directory(cache, true);
    const key = hash(path + ':' + stat.size.toString() + ':' + modified(stat).toString());
    const output = cache + '/' + key + name.substring(64);
    const previous = await inspect(output);
    if (allowReuse && previous?.isFile() && previous.size === stat.size) return output;
    await transfer.publish(output, false, true, (temporary: string) => transfer.copy(path, temporary, stat));
    return output;
  }

  private async run(call: MethodCall, transfer: Transfer): Promise<Object | null | undefined> {
    switch (call.method) {
      case 'currentLocation':
        return this.current();
      case 'bindAppPublicDirectory':
      case 'pickExternalDirectory':
        return this.bind(transfer);
      case 'clearExternalDirectory': {
        // DOWNLOAD 没有单独的持久授权句柄，只丢弃应用私有绑定。
        const config = await this.config(false);
        if (config !== null) await fileIo.unlink(config);
        return null;
      }
    }
    const segments = relativePath(call);
    const uri = await this.readUri();
    if (uri === null) throw new Error('unbound');
    const root = await this.root(uri, false);
    if (call.method === 'writeFile' || call.method === 'writeDirectory') {
      await this.write(call, segments, root, transfer);
      return null;
    }
    const path = root + '/' + segments.join('/');
    const stat = await parents(root, segments, false) ? await inspect(path) : null;
    switch (call.method) {
      case 'exists':
        return stat !== null;
      case 'statEntry':
        return stat === null ? null : entry(segments, stat);
      case 'copyToCache':
        if (stat === null) throw new Error('missing');
        // 轮转前按哈希核实外部备份。即使大小与时间相同也须重新取原件。
        return this.materialize(call, path, stat, transfer, segments[0] !== 'autobackup');
      case 'listEntries': {
        const depth = (call.argument('maxDepth') as number | null) ?? 3;
        if (!Number.isInteger(depth) || depth < 1 || depth > MAX_DEPTH) throw new Error('depth');
        const entries: Entry[] = [];
        if (stat !== null) await transfer.walk(path, segments, depth, entries);
        return entries;
      }
      case 'measureBytes':
        if (stat === null) return 0;
        if (stat.isFile() && fileSize(stat) < 0) throw new Error('size');
        return stat.isFile() ? stat.size : transfer.walk(path, segments, MAX_DEPTH);
      case 'deleteEntry':
        if (stat?.isDirectory()) {
          if (segments[0] === 'autobackup') throw new Error('backup');
          await transfer.walk(path, segments, MAX_DEPTH, null, null, true);
          // CoreFileKit 的 rmdir 连子项一起删除，不能借此清理可能已被其他进程写入的空父目录。
          if (!transfer.active() || (await inspect(path))?.ino !== stat.ino) throw new Error('changed');
          await fileIo.rmdir(path);
        } else if (stat?.isFile()) {
          await fileIo.unlink(path);
        }
        return null;
      default:
        return undefined;
    }
  }
}
