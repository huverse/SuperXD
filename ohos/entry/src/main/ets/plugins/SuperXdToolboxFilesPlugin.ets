import { common, Want, wantConstant } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { filePreview } from '@kit.PreviewKit';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';

import { nativeErrorCode } from './NativeError';
import { SuperXdHostState } from './SuperXdHostState';

const TAG = 'SuperXdToolboxFiles';
const CHANNEL_NAME = 'superxd/toolbox_files';

const EXTENSIONS: Record<string, string> = {
  'video/mp4': 'mp4',
  'video/webm': 'webm',
  'video/quicktime': 'mov',
  'video/x-matroska': 'mkv',
  'video/x-msvideo': 'avi',
  'image/jpeg': 'jpg',
  'image/png': 'png',
  'image/webp': 'webp',
  'image/gif': 'gif',
  'audio/mpeg': 'mp3',
  'audio/mp4': 'm4a',
  'audio/aac': 'aac',
  'audio/ogg': 'ogg',
  'audio/wav': 'wav',
  'application/pdf': 'pdf',
  'application/zip': 'zip',
  'application/x-tachibk': 'tachibk',
  'application/x-sxdsidecar': 'sxdsidecar',
};

const EXTERNAL_MIMES = new Set<string>([
  'image/jpeg',
  'image/png',
  'image/webp',
  'application/pdf',
  'application/zip',
  'application/x-tachibk',
  'application/x-sxdsidecar',
]);

const UUID_REGEX = /^[a-f0-9-]{36}$/;
const ANIME_SOURCE = /^toolbox\/anime\/(downloads\/[a-f0-9]{64}\/(video\.mp4|subtitle\.(srt|vtt|ass))|cache\/export_[A-Za-z0-9]{6}\/((backup|hls)\.zip|danmaku\.(json|xml)))$/;
const ANIME_NAME = /^Anime_[a-f0-9]{32}\.[a-z0-9]+$/;
const ANIME_TEMP_NAME = /^\.anime-[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/;
const ANIME_TEMP_LIMIT = 32;
const ANIME_TEMP_PREFS = 'superxd_anime_export';
// Flutter 引擎重开时旧插件可能仍在复制，所有前台实例共享在途集合。
const activeAnimeFiles = new Set<string>();
const ANIME_EXTENSIONS: Record<string, string> = {
  'video/mp4': 'mp4',
  'application/zip': 'zip',
  'application/json': 'json',
  'application/xml': 'xml',
  'application/x-subrip': 'srt',
  'text/vtt': 'vtt',
  'text/x-ssa': 'ass',
};
const PUBLISH_NAME_REGEX = /^SuperXD_[a-f0-9-]{36}\.(mp4|webm|mov|mkv|avi|jpg|png|webp|gif|mp3|m4a|aac|ogg|wav)$/;
const EXTERNAL_NAME_REGEX = /^[^./\\:\x00-\x1F][^/\\:\x00-\x1F]{0,63}$/;

function normalizePath(p: string): string {
  const parts = p.split('/');
  const stack: Array<string> = [];
  for (let i = 0; i < parts.length; i++) {
    const seg = parts[i];
    if (seg === '' || seg === '.') {
      continue;
    }
    if (seg === '..') {
      if (stack.length > 0) {
        stack.pop();
      }
      continue;
    }
    stack.push(seg);
  }
  return '/' + stack.join('/');
}

function extensionOf(filename: string): string {
  const dot = filename.lastIndexOf('.');
  return dot >= 0 ? filename.slice(dot + 1).toLowerCase() : '';
}

const animeFileIdentity = (directory: string, stat: fileIo.Stat): string => {
  if (!stat.isFile() || stat.isSymbolicLink() || stat.ino <= 0) return '';
  return directory + '/' + stat.uid.toString() + ':' + stat.ino.toString();
};

// 只重建本次获权目录内的路径。已发布、已消失或被替换的文件只撤登记，失权或删除失败留待下次。
const finishAnimeFile = async (store: preferences.Preferences, directory: string,
  filename: string, identity: string, published: boolean): Promise<void> => {
  try {
    if (!published) {
      const path = directory + '/' + filename;
      try {
        if (animeFileIdentity(directory, await fileIo.lstat(path)) === identity) await fileIo.unlink(path);
      } catch (error) {
        if (nativeErrorCode(error) !== 13900002) throw error as Error;
      }
    }
    store.deleteSync(filename);
    await store.flush();
  } catch (error) {
    hilog.warn(0, TAG, 'discardAnime code=%{public}d', nativeErrorCode(error));
  }
};

const recoverAnimeFiles = async (context: common.Context, directory: string): Promise<void> => {
  const store = preferences.getPreferencesSync(context, { name: ANIME_TEMP_PREFS });
  for (const filename of Object.keys(store.getAllSync())) {
    if (!ANIME_TEMP_NAME.test(filename) || activeAnimeFiles.has(filename)) continue;
    const identity = store.getSync(filename, '');
    if (typeof identity !== 'string' || identity.slice(0, identity.lastIndexOf('/')) !== directory) continue;
    activeAnimeFiles.add(filename);
    try {
      await finishAnimeFile(store, directory, filename, identity, false);
    } finally {
      activeAnimeFiles.delete(filename);
    }
  }
};

/**
 * HarmonyOS file export & native PreviewKit bridge (`superxd/toolbox_files`):
 * - Strict sandbox path/MIME validation mirroring Android ToolboxFileExporter.kt
 * - Zero-permission export to Download/com.superxd.superxd/ via
 *   DocumentViewPicker(DOWNLOAD)
 * - In-place high-resolution preview via @kit.PreviewKit with viewData fallback
 */
export class SuperXdToolboxFilesPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private appContext: common.Context | null = null;
  private downloadDirUri: string | null = null;

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.appContext = binding.getApplicationContext();
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.appContext = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'publish':
        this.handlePublish(call, result);
        break;
      case 'publishExternal':
        this.handlePublishExternal(call, result);
        break;
      case 'publishAnime':
        this.handlePublishAnime(call, result);
        break;
      case 'open':
        this.handleOpen(call, result);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  private handlePublish(call: MethodCall, result: MethodResult): void {
    const ctx = this.appContext;
    const sourceRaw = call.argument('source') as string | null;
    const id = call.argument('id') as string | null;
    const filename = call.argument('filename') as string | null;
    const mime = call.argument('mimeType') as string | null;
    if (ctx === null || sourceRaw === null || id === null || filename === null || mime === null) {
      result.error('FILE_OPERATION', '文件操作参数不完整', null);
      return;
    }
    const source = normalizePath(sourceRaw);
    const allowedRoot = normalizePath(`${ctx.filesDir}/toolbox/downloads`);
    if (
      !source.startsWith(allowedRoot + '/') ||
      !UUID_REGEX.test(id) ||
      !PUBLISH_NAME_REGEX.test(filename) ||
      !filename.startsWith(`SuperXD_${id}.`) ||
      EXTENSIONS[mime] !== extensionOf(filename)
    ) {
      result.error('FILE_OPERATION', '文件校验未通过', null);
      return;
    }
    this.exportToDownloadDir(source, filename, result);
  }

  private handlePublishExternal(call: MethodCall, result: MethodResult): void {
    const ctx = this.appContext;
    const sourceRaw = call.argument('source') as string | null;
    const filename = call.argument('filename') as string | null;
    const mime = call.argument('mimeType') as string | null;
    if (ctx === null || sourceRaw === null || filename === null || mime === null) {
      result.error('FILE_OPERATION', '文件操作参数不完整', null);
      return;
    }
    const source = normalizePath(sourceRaw);
    const cacheRoot = normalizePath(ctx.cacheDir);
    if (
      !source.startsWith(cacheRoot + '/') ||
      !EXTERNAL_NAME_REGEX.test(filename) ||
      !filename.includes('.') ||
      !EXTERNAL_MIMES.has(mime) ||
      EXTENSIONS[mime] !== extensionOf(filename)
    ) {
      result.error('FILE_OPERATION', '文件校验未通过', null);
      return;
    }
    this.exportToDownloadDir(source, filename, result);
  }

  private async handlePublishAnime(call: MethodCall, result: MethodResult): Promise<void> {
    const context = this.appContext;
    const ability = SuperXdHostState.getInstance().getAbilityContext();
    const source = call.argument('source') as string | null;
    const filename = call.argument('filename') as string | null;
    const mime = call.argument('mimeType') as string | null;
    if (!context || !ability || typeof source !== 'string' || typeof filename !== 'string' || typeof mime !== 'string' ||
      !source.startsWith(context.filesDir + '/') || !ANIME_SOURCE.test(source.slice(context.filesDir.length + 1)) ||
      !ANIME_NAME.test(filename) || extensionOf(source) !== extensionOf(filename) || ANIME_EXTENSIONS[mime] !== extensionOf(filename)) {
      result.error('FILE_OPERATION', '文件校验未通过', null);
      return;
    }
    try {
      const directory = await this.ensureDownloadDirUri(ability);
      if (this.appContext !== context) throw new Error('detached');
      const targetUri = directory + '/' + filename;
      const target = new fileUri.FileUri(targetUri).path;
      await this.copyAnime(context, source, target);
      result.success(targetUri);
    } catch (error) {
      hilog.error(0, TAG, 'publishAnime code=%{public}d', nativeErrorCode(error));
      result.error('SAVE_FAILED', '保存失败，请重试', null);
    }
  }

  // 目录逐级拒绝符号链接。开文件后复查身份，异步复制并关闭两个句柄后才发布。
  private async copyAnime(context: common.Context, source: string, target: string): Promise<void> {
    const root = context.filesDir;
    const parts = source.slice(root.length + 1).split('/');
    let parent = root;
    for (let index = 0; index < parts.length - 1; index++) {
      parent += '/' + parts[index];
      const directory = await fileIo.lstat(parent);
      if (directory.isSymbolicLink() || !directory.isDirectory()) throw new Error('directory');
    }
    const original = await fileIo.lstat(source);
    if (original.isSymbolicLink() || !original.isFile() || original.size <= 0) throw new Error('source');
    const directory = target.substring(0, target.lastIndexOf('/'));
    const filename = '.anime-' + util.generateRandomUUID(true);
    const temporary = directory + '/' + filename;
    if (!ANIME_TEMP_NAME.test(filename) || activeAnimeFiles.has(filename)) throw new Error('temporary');
    let store: preferences.Preferences | null = null;
    let identity = '';
    activeAnimeFiles.add(filename);
    try {
      store = preferences.getPreferencesSync(context, { name: ANIME_TEMP_PREFS });
      if (store.hasSync(filename) || Object.keys(store.getAllSync()).length >= ANIME_TEMP_LIMIT) {
        throw new Error('temporary');
      }
      const input = await fileIo.open(source, fileIo.OpenMode.READ_ONLY | fileIo.OpenMode.NOFOLLOW);
      try {
        const opened = await fileIo.stat(input.fd);
        if (opened.ino !== original.ino || opened.size !== original.size || !opened.isFile()) throw new Error('changed');
        try {
          await fileIo.lstat(temporary);
          throw new Error('occupied');
        } catch (error) {
          if (nativeErrorCode(error) !== 13900002) throw error as Error;
        }
        const output = await fileIo.open(temporary, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.NOFOLLOW);
        try {
          const created = await fileIo.stat(output.fd);
          if (created.size !== 0) throw new Error('occupied');
          identity = animeFileIdentity(directory, created);
          if (!identity || Object.keys(store.getAllSync()).length >= ANIME_TEMP_LIMIT) throw new Error('temporary');
          // 暂存归属落盘后才开始大文件复制，异常退出后不依赖原引擎或 Dart 缓存。
          store.putSync(filename, identity);
          await store.flush();
          await fileIo.copyFile(input.fd, output.fd);
          if ((await fileIo.stat(output.fd)).size !== original.size) throw new Error('size');
        } finally {
          await fileIo.close(output);
        }
      } finally {
        await fileIo.close(input);
      }
      if (animeFileIdentity(directory, await fileIo.lstat(temporary)) !== identity) throw new Error('changed');
      await fileIo.moveFile(temporary, target, 1);
      await finishAnimeFile(store, directory, filename, identity, true);
    } catch (error) {
      if (store && identity) await finishAnimeFile(store, directory, filename, identity, false);
      throw error as Error;
    } finally {
      activeAnimeFiles.delete(filename);
    }
  }

  private async ensureDownloadDirUri(abilityCtx: common.UIAbilityContext): Promise<string> {
    if (this.downloadDirUri === null) {
      const docPicker = new picker.DocumentViewPicker(abilityCtx);
      const opts = new picker.DocumentSaveOptions();
      opts.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
      const uris = await docPicker.save(opts);
      if (uris.length === 0) {
        throw new Error('DocumentViewPicker DOWNLOAD returned empty URI list');
      }
      this.downloadDirUri = uris[0];
    }
    const directory = this.downloadDirUri;
    if (this.appContext) {
      try {
        await recoverAnimeFiles(this.appContext, new fileUri.FileUri(directory).path);
      } catch (error) {
        hilog.warn(0, TAG, 'recoverAnime code=%{public}d', nativeErrorCode(error));
      }
    }
    return directory;
  }

  private exportToDownloadDir(sourcePath: string, filename: string, result: MethodResult): void {
    const abilityCtx = SuperXdHostState.getInstance().getAbilityContext();
    if (abilityCtx === null) {
      result.error('SAVE_FAILED', '保存失败，请重试', null);
      return;
    }
    if (!fileIo.accessSync(sourcePath)) {
      result.error('FILE_OPERATION', '源文件不存在', null);
      return;
    }
    this.ensureDownloadDirUri(abilityCtx).then((dirUri: string) => {
      const targetUri = `${dirUri}/${encodeURIComponent(filename)}`;
      const targetPath = new fileUri.FileUri(targetUri).path;
      const srcFile = fileIo.openSync(sourcePath, fileIo.OpenMode.READ_ONLY);
      const dstFile = fileIo.openSync(
        targetPath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC
      );
      try {
        fileIo.copyFileSync(srcFile.fd, dstFile.fd);
      } finally {
        fileIo.closeSync(srcFile);
        fileIo.closeSync(dstFile);
      }
      result.success(targetUri);
    }).catch((err: Object) => {
      hilog.error(0x0000, TAG, 'exportToDownloadDir failed code=%{public}d', nativeErrorCode(err));
      result.error('SAVE_FAILED', '保存失败，请重试', null);
    });
  }

  private async handleOpen(call: MethodCall, result: MethodResult): Promise<void> {
    const abilityCtx = SuperXdHostState.getInstance().getAbilityContext();
    const rawUri = call.argument('uri') as string | null;
    const mimeType = (call.argument('mimeType') as string | null) ?? '*/*';
    if (abilityCtx === null || rawUri === null || rawUri.length === 0) {
      result.error('FILE_OPERATION', '无法打开文件', null);
      return;
    }
    const targetUri = rawUri.startsWith('file://') ? rawUri : fileUri.getUriFromPath(rawUri);
    try {
      if (await filePreview.canPreview(abilityCtx, targetUri)) {
        const previewInfo: filePreview.PreviewInfo = {
          title: decodeURIComponent(targetUri.slice(targetUri.lastIndexOf('/') + 1)),
          uri: targetUri,
          mimeType: mimeType,
        };
        await filePreview.openPreview(abilityCtx, previewInfo);
        result.success(null);
        return;
      }
      hilog.warn(0x0000, TAG, 'PreviewKit unsupported, falling back to viewData');
    } catch (err) {
      hilog.warn(0x0000, TAG, 'PreviewKit failed code=%{public}d, falling back to viewData', nativeErrorCode(err));
    }

    try {
      const want: Want = {
        action: 'ohos.want.action.viewData',
        uri: targetUri,
        type: mimeType,
        flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION,
      };
      await abilityCtx.startAbility(want);
      result.success(null);
    } catch (err) {
      hilog.error(0x0000, TAG, 'open failed code=%{public}d', nativeErrorCode(err));
      result.error('FILE_OPERATION', '文件打开失败', null);
    }
  }
}
