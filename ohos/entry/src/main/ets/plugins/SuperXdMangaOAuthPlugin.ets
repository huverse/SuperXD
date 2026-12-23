import { Want } from '@kit.AbilityKit';
import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

const repoPrefix = 'superxd-plugins://add-repo?';
const animePrefix = 'superxd-anime://oauth/bangumi?';

// 入队前排除私网字面量和路径混淆。Dart 再按模块核对仓库地址与签名。
const validRepo = (value: string): boolean => {
  if (value.length > 2048 || /[\\?#\s]|%(?![a-f0-9]{2})|%(?:0.|1.|7f|25|2e|2f|5c)|\/\.{1,2}(?:\/|$)/i.test(value)) return false;
  const match = /^https:\/\/([a-zA-Z0-9.-]{1,253})(?::([1-9][0-9]{0,4}))?(?:\/|$)/.exec(value);
  if (!match || (match[2] !== undefined && Number(match[2]) > 65535)) return false;
  const host = match[1].toLowerCase();
  return /\.[a-z][a-z0-9-]*$/.test(host) && !/\.(?:local|localhost|lan|internal)$/.test(host) &&
    host.split('.').every((label: string) => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label));
};

const validCallback = (value: string): boolean => {
  if (value.length > 8192) return false;
  if (value.startsWith('superxd-manga:')) {
    return /^superxd-manga:\/\/(?:oauth\/(?:bangumi|mangabaka|anilist|myanimelist|shikimori)[?#]|add-repo\?)[^\x00-\x20\x7f]+$/.test(value);
  }
  const repo = value.startsWith(repoPrefix);
  if (repo ? value.length > 4096 : !value.startsWith(animePrefix)) return false;
  if (/[^\x21-\x7e]|[#\\]/.test(value)) return false;
  const parts = value.slice(repo ? repoPrefix.length : animePrefix.length).split('&');
  if (parts.length < 2 || parts.length > 3) return false;
  const fields = new Map<string, string>();
  for (const part of parts) {
    const index = part.indexOf('=');
    const key = part.slice(0, index);
    if (index <= 0 || fields.has(key)) return false;
    try {
      const field = decodeURIComponent(part.slice(index + 1).replace(/\+/g, ' '));
      if (!field || /[^\x21-\x7e]|\\/.test(field)) return false;
      fields.set(key, field);
    } catch (_) {
      return false;
    }
  }
  if (repo) {
    const module = fields.get('module');
    return (module === 'anime' || module === 'manga') && validRepo(fields.get('url') ?? '') &&
      (fields.size === 2 || /^[a-fA-F0-9]{64}$/.test(fields.get('fingerprint') ?? ''));
  }
  return fields.has('code') && /^[a-zA-Z0-9_-]+$/.test(fields.get('state') ?? '') &&
    (fields.size === 2 || fields.get('iss') === 'https://bgm.tv');
};

// 仅由前台 EntryAbility 持有。先收 Want 再注册插件，等待 Dart 取走一次后才推送。
export class SuperXdMangaOAuthPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private ready: boolean = false;
  private pending: string | null = null;
  private timer: number = -1;

  consume(want: Want): boolean {
    const value = want.uri;
    if (typeof value !== 'string' || !/^superxd-(?:manga|plugins|anime):/i.test(value)) return false;
    // 不让框架转发授权或仓库链接，也不接受附带的路由或快捷入口。
    want.uri = '';
    want.parameters = {};
    if (want.action !== 'ohos.want.action.viewData' || !validCallback(value)) return true;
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
