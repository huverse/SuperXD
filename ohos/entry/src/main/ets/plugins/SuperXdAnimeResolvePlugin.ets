import { util } from '@kit.ArkTS';
import { ComponentContent, PromptAction, window } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

import { animeResolveDialog, AnimeResolveWindow } from '../pages/AnimeResolveDialog';
import { SuperXdHostState } from './SuperXdHostState';
import { SuperXdMangaChallengePlugin } from './SuperXdMangaChallengePlugin';

const SCRIPT_SHA256 = 'f759153f9abbdb597d37679c8d3744de95d15a55af31f088f2e7ba5cc62ffb75';
const MAX_MANIFEST = 2 * 1024 * 1024;
const LABEL = /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/;
const UNSAFE_URL = /[\s\\\x00-\x1f\x7f]|%(?![\da-f]{2})|%(?:0[\da-f]|1[\da-f]|7f|5c)/i;

const validHost = (host: string): boolean => {
  if (typeof host !== 'string' || host.length > 253 || !host.includes('.')) return false;
  const labels = host.split('.');
  const suffix = labels[labels.length - 1];
  return labels.every((label: string) => LABEL.test(label)) && /^[a-z]/.test(suffix) &&
    !['localhost', 'local', 'internal', 'lan', 'localdomain', 'home', 'arpa', 'onion'].includes(suffix);
};

const allowedUrl = (url: string, hosts: Array<string>, allowHttpMedia: boolean = false): boolean => {
  if (typeof url !== 'string' || url.length > 8192 || UNSAFE_URL.test(url)) return false;
  if (allowHttpMedia && url.startsWith('http://')) {
    const direct = /^http:\/\/([a-zA-Z0-9.-]{1,253})(?::80)?\/[^?#]*\.(?:m3u8|mp4)(?:[?#]|$)/i.exec(url);
    return direct !== null && hosts.includes(direct[1].toLowerCase());
  }
  const match = /^https:\/\/([a-zA-Z0-9.-]{1,253})(?::443)?(?:[/?#]|$)/.exec(url);
  return match !== null && hosts.includes(match[1].toLowerCase());
};

interface ResolveRequest {
  sessionId: string;
  target: string;
  hosts: Array<string>;
  agent: string;
  headers: Array<webview.WebHeader>;
  legacy: boolean;
  allowHttpMedia: boolean;
  script: string;
  deadline: number;
}

interface Candidate {
  url: string;
  httpMethod: string;
  format: string;
  discoveredBy: string;
  manifestBody?: string;
}

interface ObserverMessage extends Candidate {
  sessionId: string;
}

interface ResolveResult {
  sessionId: string;
  status: string;
  candidates: Array<Candidate>;
}

const outcome = (sessionId: string, status: string, candidate?: Candidate): ResolveResult => {
  return { sessionId: sessionId, status: status, candidates: candidate ? [candidate] : [] };
};

// [人工决策-2026-12-23 19:05:06] 只允许随宿主发布的观察脚本。先核对完整模板，再填入限定字符的参数。
const requestFor = (call: MethodCall, id: string): ResolveRequest | null => {
  const start = Date.now();
  const target = call.argument('episodePageUrl') as string;
  const hosts = call.argument('allowedHosts') as Array<string>;
  const agent = call.argument('userAgent') as string | null;
  const referer = call.argument('referer') as string | null;
  const legacy = call.argument('useLegacyIframeParser') as boolean;
  const allowHttpMedia = call.argument('allowHttpMedia') === true;
  const timeout = call.argument('timeoutMs') as number;
  const template = call.argument('observerScript') as string;
  if (!Array.isArray(hosts) || hosts.length < 1 || hosts.length > 16 ||
    !hosts.every(validHost) || !allowedUrl(target, hosts) || typeof legacy !== 'boolean' ||
    !Number.isInteger(timeout) || timeout < 1 || timeout > 60000 ||
    (agent != null && (typeof agent !== 'string' || !/^[\x20-\x7e]{1,512}$/.test(agent) || !agent.trim())) ||
    (referer != null && !allowedUrl(referer, hosts)) || typeof template !== 'string' || template.length > 65536) {
    return null;
  }
  const digest = cryptoFramework.createMd('SHA256');
  digest.updateSync({ data: new util.TextEncoder().encodeInto(template) });
  let hash = '';
  for (const byte of digest.digestSync().data) hash += byte.toString(16).padStart(2, '0');
  if (hash !== SCRIPT_SHA256) return null;
  const headers: Array<webview.WebHeader> = [];
  if (referer) headers.push({ headerKey: 'Referer', headerValue: referer });
  return {
    sessionId: id, target: target, hosts: hosts, agent: agent ?? '', headers: headers, legacy: legacy,
    allowHttpMedia: allowHttpMedia,
    script: template.replace('__ANIME_SESSION__', id).replace('__ANIME_LEGACY__', legacy ? 'true' : 'false')
      .replace('__ANIME_HTTP__', allowHttpMedia ? 'true' : 'false'),
    deadline: start + timeout
  };
};

const candidateFor = (text: string, request: ResolveRequest): Candidate | null => {
  if (typeof text !== 'string' || text.length > MAX_MANIFEST * 2 + 32768) return null;
  const message = JSON.parse(text) as ObserverMessage;
  if (!message || message.sessionId !== request.sessionId ||
    !allowedUrl(message.url, request.hosts, request.allowHttpMedia && message.httpMethod === 'GET') ||
    !['fetch', 'xhr', 'dom', 'iframe'].includes(message.discoveredBy) ||
    (message.discoveredBy === 'iframe' && !request.legacy) ||
    !['hls', 'mp4', 'other', 'unknown'].includes(message.format)) return null;
  const candidate: Candidate = {
    url: message.url, httpMethod: message.httpMethod, format: message.format, discoveredBy: message.discoveredBy
  };
  if (message.httpMethod === 'GET') return candidate;
  const body = message.manifestBody;
  if (message.httpMethod !== 'POST' || message.format !== 'hls' || !['fetch', 'xhr'].includes(message.discoveredBy) ||
    typeof body !== 'string' || body.length > MAX_MANIFEST || !/^\uFEFF?#EXTM3U(?:\r?\n|$)/.test(body) ||
    new util.TextEncoder().encodeInto(body).length > MAX_MANIFEST) return null;
  candidate.format = 'hls';
  candidate.manifestBody = body;
  return candidate;
};

// ArkWeb 只按无痕标志区分数据。两种窗口在清理、销毁和返回结果之间也不得重叠。
let privateWebBusy = false;
let mangaCleanupUncertain = false;

export class GuardedMangaChallengePlugin extends SuperXdMangaChallengePlugin {
  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'open') {
      super.onMethodCall(call, result);
      return;
    }
    if (privateWebBusy) {
      result.error('BUSY', '请稍后打开验证窗口', null);
      return;
    }
    privateWebBusy = true;
    const guarded: MethodResult = {
      success: (value: Object | null): void => {
        privateWebBusy = false;
        result.success(value);
      },
      error: (code: string, message: string, details: Object | null): void => {
        // 漫画桥不区分建窗失败和销毁失败。保留原有漫画行为，本进程不再向动漫交接。
        if (code === 'UNAVAILABLE') mangaCleanupUncertain = true;
        privateWebBusy = false;
        result.error(code, message, details);
      },
      notImplemented: (): void => {
        privateWebBusy = false;
        result.notImplemented();
      }
    };
    try {
      super.onMethodCall(call, guarded);
    } catch (_) {
      guarded.error('UNAVAILABLE', '当前环境不支持隔离验证', null);
    }
  }
}

const clearPrivateData = (): boolean => {
  let cleared = true;
  try {
    webview.WebCookieManager.clearAllCookiesSync(true);
  } catch (_) {
    cleared = false;
  }
  try {
    webview.WebStorage.deleteAllData(true);
  } catch (_) {
    cleared = false;
  }
  return cleared;
};

class ResolveSession {
  readonly request: ResolveRequest;
  private readonly result: MethodResult;
  private cancelReply: MethodResult | null = null;
  private readonly host: SuperXdHostState = SuperXdHostState.getInstance();
  private readonly main: window.Window;
  private readonly timer: number;
  private readonly complete: (session: ResolveSession, value: ResolveResult) => void;
  private controller: webview.WebviewController | null = null;
  private dialogs: PromptAction | null = null;
  private content: ComponentContent<AnimeResolveWindow> | null = null;
  private mounted: boolean = false;
  private attached: boolean = false;
  private disappeared: boolean = false;
  private cancelled: boolean = false;
  closing: boolean = false;

  constructor(request: ResolveRequest, main: window.Window, result: MethodResult,
    complete: (session: ResolveSession, value: ResolveResult) => void) {
    this.request = request;
    this.main = main;
    this.result = result;
    this.complete = complete;
    this.timer = setTimeout(() => this.finish('timedOut'), Math.max(0, request.deadline - Date.now()));
  }

  finish(status: string, candidate?: Candidate): void {
    if (status === 'cancelled') this.cancelled = true;
    if (this.closing) return;
    this.closing = true;
    clearTimeout(this.timer);
    this.complete(this, outcome(this.request.sessionId, status, candidate));
  }

  cancel(result: MethodResult): void {
    if (this.cancelReply) {
      result.success(null);
      return;
    }
    this.cancelReply = result;
    this.finish('cancelled');
  }

  reply(value: ResolveResult): void {
    this.result.success(value.status === 'found' && this.cancelled ? outcome(this.request.sessionId, 'cancelled') : value);
    this.cancelReply?.success(null);
    this.cancelReply = null;
  }

  private current(): boolean {
    if (this.closing) return false;
    if (!this.host.isForeground() || this.host.getMainWindow() !== this.main) this.finish('cancelled');
    else if (Date.now() >= this.request.deadline) this.finish('timedOut');
    return !this.closing;
  }

  open(): void {
    if (!this.current()) return;
    try {
      const ui = this.main.getUIContext();
      this.dialogs = ui.getPromptAction();
      const controller = new webview.WebviewController();
      this.controller = controller;
      const request = this.request;
      const allows = (url: string): boolean => this.attached && this.current() && allowedUrl(url, request.hosts);
      const session: AnimeResolveWindow = {
        controller: controller,
        script: request.script,
        origins: request.hosts.map((host: string) => 'https://' + host),
        proxy: {
          postMessage: (text: string): void => {
            if (!this.attached || !this.current()) return;
            try {
              // javascriptProxy 向所有框架注册，注入范围不能替代对实际发送框架的核对。
              if (!allows(controller.getLastJavascriptProxyCallingFrameUrl())) return;
              const candidate = candidateFor(text, request);
              if (candidate && this.current()) this.finish('found', candidate);
            } catch (_) {
              // 网页发来的无效消息不结束当前观察，也不回显正文。
            }
          }
        },
        allows: allows,
        intercept: (url: string, method: string): boolean => {
          if (!allows(url)) return true;
          const match = /^https:\/\/[^/?#]+\/[^?#]*\.(m3u8|mp4)(?:[?#]|$)/i.exec(url);
          if (method !== 'GET' || !match) return false;
          this.finish('found', {
            url: url, httpMethod: 'GET', format: match[1].toLowerCase() === 'mp4' ? 'mp4' : 'hls',
            discoveredBy: 'intercept'
          });
          return true;
        },
        cancel: (): void => {
          // 主动收窗也会触发 onDidDisappear，已命中的结果不被自己的收窗回调覆盖。
          if (!this.closing) this.finish('cancelled');
        },
        ready: (): void => {
          if (this.mounted || !this.current()) return;
          this.mounted = true;
          try {
            if (!controller.isIncognitoMode()) {
              this.finish('unsupported');
              return;
            }
            this.attached = true;
            if (!clearPrivateData()) {
              this.finish('error');
              return;
            }
            if (request.agent) controller.setCustomUserAgent(request.agent);
            if (this.current()) controller.loadUrl(request.target, request.headers);
          } catch (_) {
            this.finish('error');
          }
        }
      };
      this.content = new ComponentContent<AnimeResolveWindow>(ui, wrapBuilder(animeResolveDialog), session);
      // 先绑定回调。即使开窗回执未到，也能在取消、超时或后台切换时立刻收窗。
      this.dialogs.openCustomDialog(this.content, {
        autoCancel: false,
        onWillDismiss: session.cancel,
        onDidDisappear: (): void => {
          this.disappeared = true;
          session.cancel();
        }
      }).catch(() => this.finish('error'));
    } catch (_) {
      this.finish('error');
    }
  }

  async release(): Promise<boolean> {
    // 等当前同步的 JS 代理或请求拦截回调返回，避免在内核回调中重入收窗。
    await Promise.resolve();
    let released = true;
    if (this.mounted) {
      try {
        this.controller?.deleteJavaScriptRegister('SuperXdAnime');
      } catch (_) {
        if (!this.disappeared) released = false;
      }
    }
    if (this.attached) {
      try {
        this.controller?.stop();
      } catch (_) {
        if (!this.disappeared) released = false;
      }
    }
    // 系统先行销毁时重复收窗会报 103303，仍须释放组件并清理无痕数据。
    if (this.content && this.dialogs && !this.disappeared) {
      let timer = -1;
      try {
        const limit = new Promise<void>((_, reject) => {
          timer = setTimeout(() => reject(new Error('close')), 1500);
        });
        await Promise.race([this.dialogs.closeCustomDialog(this.content), limit]);
      } catch (_) {
        released = false;
      } finally {
        clearTimeout(timer);
      }
    }
    if (this.content) {
      try {
        this.content.dispose();
      } catch (_) {
        released = false;
      }
    }
    this.controller = null;
    this.content = null;
    this.dialogs = null;
    if (this.attached && !clearPrivateData()) released = false;
    return released;
  }
}

export class SuperXdAnimeResolvePlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private readonly host: SuperXdHostState = SuperXdHostState.getInstance();
  private active: ResolveSession | null = null;
  private waiting: ResolveSession | null = null;
  private readonly onBackground = (): void => {
    this.waiting?.finish('cancelled');
    this.active?.finish('cancelled');
  };

  getUniqueClassName(): string {
    return 'SuperXdAnimeResolvePlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'superxd/anime_resolve');
    this.channel.setMethodCallHandler(this);
    this.host.addBackgroundListener(this.onBackground);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.host.removeBackgroundListener(this.onBackground);
    this.onBackground();
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'resolve' && call.method !== 'cancel') {
      result.notImplemented();
      return;
    }
    const rawId = call.argument('sessionId') as string;
    const id = typeof rawId === 'string' && /^[0-9a-f]{32}$/.test(rawId) ? rawId : '';
    if (call.method === 'cancel') {
      if (this.active?.request.sessionId === id) this.active.cancel(result);
      else if (this.waiting?.request.sessionId === id) this.waiting.cancel(result);
      else result.success(null);
      return;
    }
    const main = this.host.getMainWindow();
    if (!id || !main || !this.channel || !this.host.isForeground() || this.waiting || mangaCleanupUncertain ||
      (privateWebBusy && !this.active?.closing) || this.active?.request.sessionId === id) {
      result.success(outcome(id, 'blocked'));
      return;
    }
    try {
      const request = requestFor(call, id);
      if (!request) {
        result.success(outcome(id, 'blocked'));
        return;
      }
      const session = new ResolveSession(request, main, result, (closed, value) => this.closed(closed, value));
      if (this.active) {
        // 换集时 Dart 已取消上一轮。等待旧窗口卸载也占用本轮总预算。
        this.waiting = session;
      } else {
        privateWebBusy = true;
        this.active = session;
        session.open();
      }
    } catch (_) {
      result.success(outcome(id, 'error'));
    }
  }

  private closed(session: ResolveSession, value: ResolveResult): void {
    if (session === this.waiting) {
      this.waiting = null;
      session.reply(value);
      return;
    }
    const done = (released: boolean): void => {
      this.active = null;
      if (!released) {
        // 无法确认彻底销毁时不再复用本进程的无痕区。
        this.waiting?.finish('error');
        session.reply(outcome(session.request.sessionId, 'error'));
        return;
      }
      this.active = this.waiting;
      this.waiting = null;
      if (this.active) this.active.open();
      else privateWebBusy = false;
      session.reply(value);
    };
    session.release().then(done, () => done(false));
  }
}
