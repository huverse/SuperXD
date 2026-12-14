import { common } from '@kit.AbilityKit';
import { unifiedDataChannel, uniformTypeDescriptor } from '@kit.ArkData';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult,
} from '@ohos/flutter_ohos';
import { nativeErrorCode } from './NativeError';

const TAG = 'SuperXdDrop';
const LIMIT = 20 * 1024 * 1024;

interface DropPayload {
  kind: string;
  text?: string;
  path?: string;
  mimeType?: string;
}

function encoded(payload: DropPayload): Map<string, Object> {
  const data = new Map<string, Object>();
  data.set('kind', payload.kind);
  if (payload.text) data.set('text', payload.text);
  if (payload.path) data.set('path', payload.path);
  if (payload.mimeType) data.set('mimeType', payload.mimeType);
  return data;
}

function clean(root: string): void {
  if (fileIo.accessSync(root)) fileIo.rmdirSync(root);
}

// 外部 URI 仅用于只读打开，目标文件名只保留安全扩展名。
async function copyFile(root: string, bundleName: string, uri: string, type: string,
  generation: number): Promise<DropPayload | null> {
  if (uri.length > 4096 || !/^file:\/\/[a-zA-Z0-9_.-]+\//.test(uri) ||
    uri.startsWith(`file://${bundleName}/`) || /[\x00-\x1f\\]/.test(uri) ||
    /(^|\/)\.\.(\/|$)/.test(decodeURIComponent(uri))) return null;
  const ext = uri.split(/[?#]/)[0].match(/\.[a-zA-Z0-9]{1,10}$/)?.[0].toLowerCase() ?? '';
  const path = root + '/drop-' + generation.toString() + ext;
  const source = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
  try {
    const stat = fileIo.statSync(source.fd);
    if (!stat.isFile() || stat.size > LIMIT) return null;
    fileIo.mkdirSync(root);
    const dest = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      const buffer = new ArrayBuffer(128 * 1024);
      let total = 0;
      while (true) {
        const count = await fileIo.read(source.fd, buffer);
        if (count === 0) break;
        total += count;
        if (total > LIMIT || count < 0) throw new Error('drop size');
        const written = await fileIo.write(dest.fd, buffer, { length: count });
        if (written !== count) throw new Error('drop write');
      }
      if (total !== stat.size) throw new Error('drop changed');
    } finally {
      fileIo.closeSync(dest);
    }
  } finally {
    fileIo.closeSync(source);
  }
  let mime = type === uniformTypeDescriptor.UniformDataType.IMAGE ? 'image/*' : type === uniformTypeDescriptor.UniformDataType.PDF ? 'application/pdf' : 'application/octet-stream';
  if (ext) {
    try {
      const id = uniformTypeDescriptor.getUniformDataTypeByFilenameExtension(ext);
      mime = uniformTypeDescriptor.getTypeDescriptor(id)?.mimeTypes?.[0] || mime;
    } catch (error) {
      hilog.warn(0, TAG, 'type code=%{public}d', nativeErrorCode(error));
    }
  }
  return { kind: 'file', path: path, mimeType: mime };
}

async function parseRecord(root: string, bundleName: string, record: unifiedDataChannel.UnifiedRecord,
  generation: number): Promise<DropPayload | null> {
  const type = record.getType();
  let raw: unifiedDataChannel.ValueType = undefined;
  try {
    raw = record.getValue();
  } catch (error) {
    // 旧式记录由相应的 UnifiedRecord 子类直接提供字段。
    hilog.warn(0, TAG, 'value code=%{public}d', nativeErrorCode(error));
  }
  const fields = typeof raw === 'object' && raw !== null ? raw as Record<string, Object> : null;
  if (type === uniformTypeDescriptor.UniformDataType.PLAIN_TEXT || type === uniformTypeDescriptor.UniformDataType.HYPERLINK) {
    const link = type === uniformTypeDescriptor.UniformDataType.HYPERLINK;
    const value = typeof raw === 'string' ? raw : link
      ? fields?.['url'] ?? (record as unifiedDataChannel.Hyperlink).url
      : fields?.['textContent'] ?? (record as unifiedDataChannel.PlainText).textContent;
    if (typeof value !== 'string') return null;
    const text = value.slice(0, 4096).replace(/[\x00-\x1f\x7f-\x9f]/g, '').trim();
    if (!text) return null;
    return { kind: link ? 'link' : 'text', text: text };
  }
  if (type !== uniformTypeDescriptor.UniformDataType.FILE_URI && type !== uniformTypeDescriptor.UniformDataType.FILE &&
    type !== uniformTypeDescriptor.UniformDataType.IMAGE && type !== uniformTypeDescriptor.UniformDataType.PDF) return null;
  const uri = typeof raw === 'string' ? raw : fields?.['oriUri'] ?? fields?.['imageUri'] ?? fields?.['uri'] ??
    (type === uniformTypeDescriptor.UniformDataType.IMAGE
      ? (record as unifiedDataChannel.Image).imageUri : (record as unifiedDataChannel.File).uri);
  if (typeof uri !== 'string') return null;
  const fileType = fields?.['fileType'];
  return copyFile(root, bundleName, uri, typeof fileType === 'string' ? fileType : type, generation);
}

export class SuperXdDropPlugin implements FlutterPlugin, MethodCallHandler {
  private static active: MethodChannel | null = null;
  private static pending: DropPayload | null = null;
  private static queue: Promise<void> = Promise.resolve();
  private static generation: number = 0;
  private channel: MethodChannel | null = null;

  static handleDropEvent(context: common.Context, event: DragEvent): void {
    // 同步取出记录，异步串行清理与复制。新的拖入使旧回调失效。
    const generation = ++SuperXdDropPlugin.generation;
    SuperXdDropPlugin.pending = null;
    let records: Array<unifiedDataChannel.UnifiedRecord> = [];
    try {
      records = event.getData().getRecords();
    } catch (error) {
      hilog.warn(0, TAG, 'read code=%{public}d', nativeErrorCode(error));
    }
    SuperXdDropPlugin.queue = SuperXdDropPlugin.queue.then(async () => {
      if (generation !== SuperXdDropPlugin.generation) return;
      const root = context.cacheDir + '/ohos_drop';
      const bundleName = context.applicationInfo?.name || 'com.superxd.superxd';
      clean(root);
      for (const record of records) {
        try {
          const payload = await parseRecord(root, bundleName, record, generation);
          if (generation !== SuperXdDropPlugin.generation) return;
          if (payload) {
            SuperXdDropPlugin.dispatchDrop(payload);
            return;
          }
        } catch (error) {
          hilog.warn(0, TAG, 'record code=%{public}d', nativeErrorCode(error));
          clean(root);
        }
      }
    }).catch((error: Error) => {
      hilog.warn(0, TAG, 'drop code=%{public}d', nativeErrorCode(error));
    });
  }

  static dispatchDrop(payload: DropPayload): void {
    const channel = SuperXdDropPlugin.active;
    if (!channel) {
      SuperXdDropPlugin.pending = payload;
      return;
    }
    try {
      channel.invokeMethod('onDrop', encoded(payload));
    } catch (error) {
      hilog.warn(0, TAG, 'dispatch code=%{public}d', nativeErrorCode(error));
    }
  }

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'superxd/ohos_drop');
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    if (SuperXdDropPlugin.active === this.channel) SuperXdDropPlugin.active = null;
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'takePending') {
      // Dart 安装监听后才开启直推，避免引擎已连接但应用未挂载时丢失。
      SuperXdDropPlugin.active = this.channel;
      const data = SuperXdDropPlugin.pending;
      SuperXdDropPlugin.pending = null;
      result.success(data ? encoded(data) : null);
    } else {
      result.notImplemented();
    }
  }
}
