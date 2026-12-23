import { Want } from '@kit.AbilityKit';
import { systemDateTime } from '@kit.BasicServicesKit';
import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

const repoPrefix = 'superxd-plugins://add-repo?';
const animePrefix = 'superxd-anime://oauth/bangumi?';
const elapsed = (): number => systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);

// 入队前排除私网字面量和路径混淆。Dart 再按模块核对仓库地址与签名。
const validRepo = (value: string): boolean => {
  if (value.length > 2048 || /[\\?#\s]|%(?![a-f0-9]{2})|%(?:0.|1.|7f|25|2e|2f|5c)|\/\.{1,2}(?:\/|$)/i.test(value)) return false;
  const match = /^https:\/\/([a-zA-Z0-9.-]{1,253})(?::([1-9][0-9]{0,4}))?(?:\/|$)/.exec(value);
  if (!match || (match[2] !== undefined && Number(match[2]) > 65535)) return false;
  const host = match[1].toLowerCase();
  return /\.[a-z][a-z0-9-]*$/.test(host) && !/\.(?:local|localhost|lan|internal)$/.test(host) &&
    host.split('.').every((label: string) => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label));
};

interface PendingLink {
  kind: string;
  value: string;
  deadline: number;
}

const callbackKind = (value: string): string | null => {
  if (value.length > 8192) return null;
  if (value.startsWith('superxd-manga:')) {
    if (!/^superxd-manga:\/\/(?:oauth\/(?:bangumi|mangabaka|anilist|myanimelist|shikimori)[?#]|add-repo\?)[^\x00-\x20\x7f]+$/.test(value)) return null;
    return value.startsWith('superxd-manga://oauth/') ? 'manga-auth' : 'manga-repo';
  }
  const repo = value.startsWith(repoPrefix);
  if (repo ? value.length > 4096 : !value.startsWith(animePrefix)) return null;
  if (/[^\x21-\x7e]|[#\\]/.test(value)) return null;
  const parts = value.slice(repo ? repoPrefix.length : animePrefix.length).split('&');
  if (parts.length < 2 || parts.length > 3) return null;
  const fields = new Map<string, string>();
  for (const part of parts) {
    const index = part.indexOf('=');
    const key = part.slice(0, index);
    if (index <= 0 || fields.has(key)) return null;
    try {
      const field = decodeURIComponent(part.slice(index + 1).replace(/\+/g, ' '));
      if (!field || /[^\x21-\x7e]|\\/.test(field)) return null;
      fields.set(key, field);
    } catch (_) {
      return null;
    }
  }
  if (repo) {
    const module = fields.get('module');
    if ((module !== 'anime' && module !== 'manga') || !validRepo(fields.get('url') ?? '') ||
      (fields.size === 3 && !/^[a-fA-F0-9]{64}$/.test(fields.get('fingerprint') ?? ''))) return null;
    return module + '-repo';
  }
  if (!fields.has('code') || !/^[a-zA-Z0-9_-]+$/.test(fields.get('state') ?? '') ||
    (fields.size === 3 && fields.get('iss') !== 'https://bgm.tv')) return null;
  return 'anime-auth';
};

// 仅由前台 EntryAbility 持有。先收 Want 再注册插件，等待 Dart 取走一次后才推送。
export class SuperXdMangaOAuthPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private ready: boolean = false;
  private pending: PendingLink[] = [];
  private timer: number = -1;

  consume(want: Want): boolean {
    const value = want.uri;
    if (typeof value !== 'string' || !/^superxd-(?:manga|plugins|anime):/i.test(value)) return false;
    // 不让框架转发授权或仓库链接，也不接受附带的路由或快捷入口。
    want.uri = '';
    want.parameters = {};
    if (want.action !== 'ohos.want.action.viewData') return true;
    const kind = callbackKind(value);
    if (kind === null) return true;
    if (this.ready && this.channel !== null) {
      this.channel.invokeMethod('callback', value);
    } else {
      this.updatePending({ kind: kind, value: value, deadline: elapsed() + 600000 });
    }
    return true;
  }

  // 各类链接独立限额，重复项不续期，挂起期间错过的到期清理在领取时复核。
  private updatePending(item?: PendingLink): void {
    if (this.timer !== -1) clearTimeout(this.timer);
    this.timer = -1;
    const now = elapsed();
    this.pending = this.pending.filter((entry: PendingLink) => entry.deadline > now);
    if (item !== undefined && !this.pending.some((entry: PendingLink) => entry.value === item.value)) {
      const sameKind = this.pending.filter((entry: PendingLink) => entry.kind === item.kind);
      if (sameKind.length >= 4) this.pending.splice(this.pending.indexOf(sameKind[0]), 1);
      this.pending.push(item);
    }
    if (this.pending.length > 0) {
      this.timer = setTimeout(() => this.updatePending(), this.pending[0].deadline - now);
    }
  }

  private clearPending(): void {
    if (this.timer !== -1) clearTimeout(this.timer);
    this.timer = -1;
    this.pending = [];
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
    const now = elapsed();
    const values = this.pending.filter((entry: PendingLink) => entry.deadline > now).map((entry: PendingLink) => entry.value);
    this.clearPending();
    this.ready = true;
    result.success(values);
  }
}
