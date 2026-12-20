import { Want } from '@kit.AbilityKit';
import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

// 仅由前台 EntryAbility 持有。先收 Want 再注册插件，等待 Dart 取走一次后才推送。
export class SuperXdMangaOAuthPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private ready: boolean = false;
  private pending: string | null = null;
  private timer: number = -1;

  consume(want: Want): boolean {
    const value = want.uri;
    if (typeof value !== 'string' || !value.startsWith('superxd-manga:')) return false;
    // 不让框架转发授权或仓库链接，也不接受附带的路由或快捷入口。
    want.uri = '';
    want.parameters = {};
    if (want.action !== 'ohos.want.action.viewData' || value.length > 8192 ||
      !/^superxd-manga:\/\/(?:oauth\/(?:bangumi|mangabaka|anilist|myanimelist|shikimori)[?#]|add-repo\?)[^\x00-\x20\x7f]+$/.test(value)) return true;
    if (this.ready && this.channel !== null) {
      this.channel.invokeMethod('callback', value);
    } else {
      this.clearPending();
      this.pending = value;
      this.timer = setTimeout(() => this.clearPending(), 600000);
    }
    return true;
  }

  private clearPending(): void {
    if (this.timer !== -1) clearTimeout(this.timer);
    this.timer = -1;
    this.pending = null;
  }

  getUniqueClassName(): string {
    return 'SuperXdMangaOAuthPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'superxd/manga_oauth');
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.ready = false;
    this.clearPending();
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'takePending') {
      result.notImplemented();
      return;
    }
    const value = this.pending;
    this.clearPending();
    this.ready = true;
    result.success(value);
  }
}
