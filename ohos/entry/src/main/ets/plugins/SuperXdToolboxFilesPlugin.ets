import { nativeErrorCode } from './NativeError';
import { common, Want, wantConstant } from '@kit.AbilityKit';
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

  private async ensureDownloadDirUri(abilityCtx: common.UIAbilityContext): Promise<string> {
    if (this.downloadDirUri !== null) {
      return this.downloadDirUri;
    }
    const docPicker = new picker.DocumentViewPicker(abilityCtx);
    const opts = new picker.DocumentSaveOptions();
    opts.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
    const uris = await docPicker.save(opts);
    if (uris.length === 0) {
      throw new Error('DocumentViewPicker DOWNLOAD returned empty URI list');
    }
    this.downloadDirUri = uris[0];
    return uris[0];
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
