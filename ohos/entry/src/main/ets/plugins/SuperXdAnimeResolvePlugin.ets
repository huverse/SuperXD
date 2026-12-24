import { AbilityConstant, Want } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { ComponentContent, OverlayManager, PromptAction, UIContext, window } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { systemDateTime } from '@kit.BasicServicesKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { connection } from '@kit.NetworkKit';
import { AbilityAware, AbilityPluginBinding, FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler,
  MethodChannel, MethodResult, NewWantListener } from '@ohos/flutter_ohos';

import { animeResolveDialog, AnimeResolveWindow } from '../pages/AnimeResolveDialog';
import { SuperXdHostState } from './SuperXdHostState';
import { SuperXdMangaChallengePlugin } from './SuperXdMangaChallengePlugin';

const MAX_MANIFEST = 2 * 1024 * 1024;
const LABEL = /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/;
const UNSAFE_URL = /[\s\\\x00-\x1f\x7f]|%(?![\da-f]{2})|%(?:0[\da-f]|1[\da-f]|7f|5c)/i;
const AUTHORITY = /^(https?):\/\/(\[[A-Fa-f0-9:.]{2,45}\]|[a-zA-Z0-9.-]{1,253})(?::([1-9][0-9]{0,4}))?(?:[/?#]|$)/;
const PRINTABLE = /^[\x20-\x7e]+$/;

const ipv4Parts = (host: string): Array<number> => {
  const parts = host.split('.');
  if (parts.length !== 4 ||
    !parts.every((part: string) => /^(?:0|[1-9][0-9]{0,2})$/.test(part) && Number(part) <= 255)) return [];
  return parts.map((part: string) => Number(part));
};

const publicIPv4 = (first: number, second: number, resolved: boolean): boolean => {
  return first !== 0 && first !== 10 && first !== 127 && first < 224 &&
    !(first === 169 && second === 254) && !(first === 172 && second >= 16 && second <= 31) &&
    !(first === 192 && second === 168) && !(first === 100 && second >= 64 && second <= 127) &&
    !(!resolved && first === 198 && (second === 18 || second === 19));
};

// 与 campusPublicPeer 一致，仅 DNS 结果接受代理的 fake-ip。映射地址和 NAT64 仍检查内嵌 IPv4。
const publicAddress = (host: string, resolved: boolean = false): boolean => {
  if (!host.includes(':')) {
    const parts = ipv4Parts(host);
    return parts.length === 4 && publicIPv4(parts[0], parts[1], resolved);
  }
  let literal = host;
  if (literal.includes('.')) {
    const colon = literal.lastIndexOf(':');
    const parts = ipv4Parts(literal.slice(colon + 1));
    if (!parts.length) return false;
    literal = literal.slice(0, colon + 1) + (parts[0] * 256 + parts[1]).toString(16) + ':' +
      (parts[2] * 256 + parts[3]).toString(16);
  }
  const halves = literal.split('::');
  if (halves.length > 2) return false;
  const left = halves[0] ? halves[0].split(':') : [];
  const right = halves[1] ? halves[1].split(':') : [];
  const missing = 8 - left.length - right.length;
  if (halves.length === 1 ? missing !== 0 : missing <= 0) return false;
  for (let index = 0; index < missing; index++) left.push('0');
  const words = left.concat(right);
  if (!words.every((word: string) => /^[0-9a-f]{1,4}$/i.test(word))) return false;
  const values = words.map((word: string) => Number.parseInt(word, 16));
  const mapped = values[5] === 0xffff && values.slice(0, 5).every((part: number) => part === 0);
  const nat64 = values[0] === 0x64 && values[1] === 0xff9b && values.slice(2, 6).every((part: number) => part === 0);
  if (mapped || nat64) {
    return publicIPv4(values[6] >> 8, values[6] & 255, false);
  }
  return (values[0] & 0xe000) === 0x2000 || (resolved && (values[0] & 0xff00) === 0xfc00);
};

const validHost = (host: string): boolean => {
  if (typeof host !== 'string' || host.length > 253) return false;
  if (host.includes(':') || /^[0-9.]+$/.test(host)) return publicAddress(host);
  const labels = host.split('.');
  const suffix = labels[labels.length - 1];
  return labels.length > 1 && labels.every((label: string) => LABEL.test(label)) && /^[a-z]/.test(suffix) &&
    !['localhost', 'local', 'internal', 'lan', 'localdomain', 'home', 'arpa', 'onion'].includes(suffix);
};

// [人工决策-2026-12-24 17:20:00] 入口核对番源。第三方播放器、跳转和媒体允许公网地址及非默认端口。
const publicHost = (url: string, allowHttp: boolean = true): string => {
  if (typeof url !== 'string' || url.length > 8192 || UNSAFE_URL.test(url)) return '';
  const match = AUTHORITY.exec(url);
  if (!match || (!allowHttp && match[1] === 'http') || Number(match[3]) > 65535) return '';
  const host = match[2].toLowerCase();
  if (host.startsWith('[')) {
    const literal = host.slice(1, -1);
    return literal.includes(':') && publicAddress(literal) ? literal : '';
  }
  return validHost(host) ? host : '';
};

const originOf = (url: string): string => url.split(/[/?#]/, 3).join('/').toLowerCase();

const publicTarget = async (url: string): Promise<boolean> => {
  const host = publicHost(url);
  if (!host) return false;
  if (publicAddress(host)) return true;
  const addresses = await connection.getAddressesByName(host);
  return addresses.length > 0 && addresses.every((item: connection.NetAddress) => publicAddress(item.address, true));
};

const cleanHeader = (value: string, max: number): string =>
  typeof value === 'string' && value.length <= max && PRINTABLE.test(value) ? value.trim() : '';

const cookiesFor = (url: string): string => {
  try {
    return cleanHeader(webview.WebCookieManager.fetchCookieSync(url, true), 8192);
  } catch (_) {
    // 未设置 Cookie 的媒体在部分系统上返回 17100002。
    return '';
  }
};

interface ResolveRequest {
  sessionId: string;
  sourceId: string;
  target: string;
  agent: string;
  cookie: string;
  headers: Array<webview.WebHeader>;
  interactive: boolean;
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
  userAgent?: string;
  referer?: string;
  origin?: string;
  cookie?: string;
}

interface ObserverMessage extends Candidate {
  sessionId: string;
}

interface ResolveResult {
  sessionId: string;
  status: string;
  candidates: Array<Candidate>;
  cookie?: string;
  userAgent?: string;
}

const outcome = (sessionId: string, status: string, candidate?: Candidate): ResolveResult => {
  return { sessionId: sessionId, status: status, candidates: candidate ? [candidate] : [] };
};

// [人工决策-2026-12-24 17:20:00] 模板仅由 Dart 宿主传入。每个文档取本轮编号，复用时不叠加旧脚本。
const requestFor = (call: MethodCall, id: string): ResolveRequest | null => {
  const interactive = call.method === 'verifySource';
  const target = call.argument(interactive ? 'url' : 'episodePageUrl') as string;
  const timeout = call.argument('timeoutMs') as number;
  const host = publicHost(target);
  if (!host || !Number.isInteger(timeout) || timeout < 1 || timeout > (interactive ? 300000 : 60000)) return null;
  const request: ResolveRequest = {
    sessionId: id, sourceId: '', target: target, interactive: interactive, agent: '', cookie: '', headers: [],
    script: '', allowHttpMedia: true, deadline: Date.now() + timeout
  };
  if (interactive) return request;
  const hosts = call.argument('allowedHosts') as Array<string>;
  const sourceId = call.argument('sourceId') as string | null;
  const agent = call.argument('userAgent') as string | null;
  const cookie = call.argument('cookie') as string | null;
  const referer = call.argument('referer') as string | null;
  const legacy = call.argument('useLegacyIframeParser') as boolean;
  const template = call.argument('observerScript') as string;
  if (!Array.isArray(hosts) || hosts.length < 1 || hosts.length > 16 || !hosts.every(validHost) ||
    !hosts.includes(host) || typeof legacy !== 'boolean' ||
    (sourceId != null && (typeof sourceId !== 'string' || sourceId.length > 1024)) ||
    (agent != null && !cleanHeader(agent, 512)) || (cookie != null && !cleanHeader(cookie, 8192)) ||
    (referer != null && !publicHost(referer)) || typeof template !== 'string' || template.length > 65536 ||
    !template.includes("'__ANIME_SESSION__'") || !template.includes('__ANIME_HTTP__')) return null;
  if (referer) request.headers.push({ headerKey: 'Referer', headerValue: referer });
  request.sourceId = sourceId ?? '';
  request.agent = agent ?? '';
  request.cookie = cookie ?? '';
  request.allowHttpMedia = call.argument('allowHttpMedia') !== false;
  if (!request.allowHttpMedia && target.startsWith('http://')) return null;
  request.script = template.replace("'__ANIME_SESSION__'", 'window.SuperXdAnime.sessionId()')
    .replace('__ANIME_LEGACY__', legacy ? 'true' : 'false')
    .replace('__ANIME_HTTP__', request.allowHttpMedia ? 'true' : 'false');
  return request;
};

const candidateFor = (text: string, request: ResolveRequest): Candidate | null => {
  if (typeof text !== 'string' || text.length > MAX_MANIFEST * 2 + 32768) return null;
  const message = JSON.parse(text) as ObserverMessage;
  if (!message || message.sessionId !== request.sessionId || !publicHost(message.url, request.allowHttpMedia) ||
    !['fetch', 'xhr', 'dom', 'iframe'].includes(message.discoveredBy) ||
    !['hls', 'mp4', 'other', 'unknown'].includes(message.format)) return null;
  const candidate: Candidate = {
    url: message.url, httpMethod: message.httpMethod, format: message.format, discoveredBy: message.discoveredBy
  };
  if (message.httpMethod === 'GET') return candidate;
  const body = message.manifestBody;
  if (message.httpMethod !== 'POST' || message.format !== 'hls' || !['fetch', 'xhr'].includes(message.discoveredBy) ||
    typeof body !== 'string' || body.length > MAX_MANIFEST || !/^\uFEFF?#EXTM3U(?:\r?\n|$)/.test(body) ||
    new util.TextEncoder().encodeInto(body).length > MAX_MANIFEST) return null;
  candidate.manifestBody = body;
  return candidate;
};

const header = (headers: Array<Header>, name: string): string =>
  headers.find((item: Header) => item.headerKey.toLowerCase() === name)?.headerValue ?? '';

const mediaFormat = (url: string, headers: Array<Header>): string => {
  const path = url.split(/[?#]/, 1)[0].toLowerCase();
  const mime = header(headers, 'content-type').split(';', 1)[0].trim().toLowerCase();
  if (path.endsWith('.m3u8') || mime === 'application/vnd.apple.mpegurl' || mime === 'application/x-mpegurl') return 'hls';
  if (path.endsWith('.mp4') || mime === 'video/mp4') return 'mp4';
  if (mime.startsWith('video/') || /^bytes=/i.test(header(headers, 'range'))) return 'other';
  return '';
};

// ArkWeb 只按无痕标志区分数据。漫画接管前销毁闲置实例，异常只影响本次交接。
let privateWebBusy = false;
let idleBrowser: ResolveBrowser | null = null;

const discardIdle = (): boolean => {
  const browser = idleBrowser;
  idleBrowser = null;
  return browser?.dispose() ?? true;
};

export class GuardedMangaChallengePlugin extends SuperXdMangaChallengePlugin {
  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'open') {
      super.onMethodCall(call, result);
      return;
    }
    if (privateWebBusy || !discardIdle()) {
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

// [人工决策-2026-12-24 17:20:00] 同番源连续换集只停页并导航至空白。跨源、验证、切后台和内核异常销毁。
class ResolveBrowser {
  private readonly main: window.Window;
  private readonly origin: string;
  private readonly sourceId: string;
  private readonly script: string;
  private readonly agent: string;
  private readonly cookie: string;
  private readonly controller = new webview.WebviewController();
  private session: ResolveSession | null = null;
  private dialogs: PromptAction | null = null;
  private overlay: OverlayManager | null = null;
  private content: ComponentContent<AnimeResolveWindow> | null = null;
  private attached: boolean = false;
  private disappeared: boolean = false;
  private previousThirdParty: boolean | null = null;
  private blank: (() => void) | null = null;
  private broken: boolean = false;

  constructor(main: window.Window, request: ResolveRequest) {
    this.main = main;
    this.origin = originOf(request.target);
    this.sourceId = request.sourceId;
    this.script = request.script;
    this.agent = request.agent;
    this.cookie = request.cookie;
  }

  matches(main: window.Window, request: ResolveRequest): boolean {
    return this.attached && !this.broken && !request.interactive && this.main === main &&
      this.origin === originOf(request.target) && this.sourceId === request.sourceId &&
      this.agent === request.agent && this.script === request.script && this.cookie === request.cookie;
  }

  open(session: ResolveSession): void {
    this.session = session;
    if (this.attached) {
      this.load(false);
      return;
    }
    let ui: UIContext;
    try {
      ui = this.main.getUIContext();
    } catch (_) {
      session.finish('error');
      return;
    }
    const view: AnimeResolveWindow = {
      controller: this.controller,
      interactive: session.request.interactive,
      script: this.script,
      proxy: {
        sessionId: (): string => this.session?.request.sessionId ?? '',
        postMessage: (text: string): void => this.message(text)
      },
      allows: (url: string, mainFrame: boolean): boolean => this.allows(url, mainFrame),
      intercept: (url: string, method: string, headers: Array<Header>, mainFrame: boolean): boolean =>
        this.intercept(url, method, headers, mainFrame),
      ready: (): void => this.ready(),
      blank: (): void => this.blank?.(),
      cancel: (): void => this.session?.finish('cancelled'),
      confirm: (): void => this.confirm(),
      exited: (): void => {
        this.broken = true;
        this.blank?.();
        this.session?.finish('error');
      }
    };
    this.content = new ComponentContent<AnimeResolveWindow>(ui, wrapBuilder(animeResolveDialog), view);
    if (view.interactive) {
      this.dialogs = ui.getPromptAction();
      this.dialogs.openCustomDialog(this.content, {
        autoCancel: false,
        onWillDismiss: view.cancel,
        onDidDisappear: (): void => {
          this.disappeared = true;
          view.cancel();
        }
      }).catch(() => view.exited());
    } else {
      this.overlay = ui.getOverlayManager();
      this.overlay.addComponentContent(this.content);
    }
  }

  private ready(): void {
    const session = this.session;
    if (this.attached || !session?.current()) return;
    try {
      if (!this.controller.isIncognitoMode()) {
        session.finish('unsupported');
        return;
      }
      this.attached = true;
      if (!clearPrivateData()) {
        session.finish('error');
        return;
      }
      if (!session.request.interactive) {
        this.controller.enableSafeBrowsing(false);
        this.controller.setAudioMuted(true);
      }
      if (this.agent) this.controller.setCustomUserAgent(this.agent);
      this.load(true);
    } catch (_) {
      session.finish('error');
    }
  }

  private load(initial: boolean): void {
    const session = this.session;
    if (!session?.current()) return;
    const request = session.request;
    try {
      this.previousThirdParty = webview.WebCookieManager.isThirdPartyCookieAllowed();
      webview.WebCookieManager.putAcceptThirdPartyCookieEnabled(true);
      if (initial && request.cookie) {
        const flags = request.target.startsWith('https://') ? '; Path=/; Secure; HttpOnly' : '; Path=/; HttpOnly';
        for (const pair of request.cookie.split(';')) {
          if (pair.trim().indexOf('=') <= 0) continue;
          webview.WebCookieManager.configCookieSync(request.target, pair.trim() + flags, true, true);
        }
      }
      this.controller.loadUrl(request.target, request.headers);
    } catch (_) {
      session.finish('error');
    }
  }

  private allows(url: string, mainFrame: boolean = true): boolean {
    if (url === 'about:blank') return true;
    if (!this.attached || !this.session?.current()) return false;
    if (!mainFrame && (url.startsWith('blob:') || url.startsWith('data:') || url === 'about:srcdoc')) return true;
    return publicHost(url).length > 0;
  }

  private message(text: string): void {
    const session = this.session;
    if (!this.attached || !session?.current() || session.request.interactive) return;
    try {
      const frame = this.controller.getLastJavascriptProxyCallingFrameUrl();
      if (!publicHost(frame)) return;
      const candidate = candidateFor(text, session.request);
      // 不采信网页构造的凭据或头。取实际消息框架作为请求来源。
      if (candidate) this.found(candidate, frame, originOf(frame), this.agent);
    } catch (_) {
      // 网页发来的无效消息不结束当前观察，也不回显正文。
    }
  }

  private intercept(url: string, method: string, headers: Array<Header>, mainFrame: boolean): boolean {
    if (!this.allows(url, mainFrame)) return true;
    const session = this.session;
    if (!session || session.request.interactive || !url.startsWith('http')) return false;
    if (/\/devtools-detector(?:\.min)?\.js(?:[?#]|$)/i.test(url)) return true;
    if (method !== 'GET') return false;
    const format = mediaFormat(url, headers);
    if (!format) return false;
    if (!publicHost(url, session.request.allowHttpMedia)) return true;
    this.found({ url: url, httpMethod: 'GET', format: format, discoveredBy: 'intercept' },
      header(headers, 'referer'), header(headers, 'origin'), header(headers, 'user-agent'));
    return true;
  }

  private userAgent(): string {
    try {
      return this.agent || cleanHeader(this.controller.getUserAgent(), 512);
    } catch (_) {
      return '';
    }
  }

  private found(candidate: Candidate, referer: string, origin: string, agent: string): void {
    const session = this.session;
    if (!session?.current()) return;
    candidate.referer = (publicHost(referer) ? referer : session.request.target).split('#', 1)[0];
    candidate.origin = originOf(publicHost(origin) ? origin : candidate.referer);
    candidate.userAgent = cleanHeader(agent, 512) || this.userAgent();
    const cookie = cookiesFor(candidate.url);
    if (cookie) candidate.cookie = cookie;
    session.finish('found', candidate);
  }

  // 只有用户点击「完成验证」才读取原目标的无痕 Cookie，网页脚本、导航和关闭事件均不能代为完成。
  private confirm(): void {
    const session = this.session;
    if (!this.attached || !session?.current() || !session.request.interactive) return;
    try {
      const result = outcome(session.request.sessionId, 'found');
      result.cookie = cookiesFor(session.request.target);
      result.userAgent = this.userAgent();
      session.complete(result);
    } catch (_) {
      session.finish('error');
    }
  }

  private async reset(): Promise<boolean> {
    let timer = -1;
    try {
      const reset = new Promise<boolean>((resolve) => {
        this.blank = (): void => resolve(true);
        timer = setTimeout(() => resolve(false), 400);
      });
      this.controller.loadUrl('about:blank');
      if (!(await reset) || this.broken) return false;
      this.controller.clearHistory();
      return true;
    } catch (_) {
      return false;
    } finally {
      this.blank = null;
      clearTimeout(timer);
    }
  }

  private restoreCookiePolicy(): void {
    if (this.previousThirdParty === null) return;
    webview.WebCookieManager.putAcceptThirdPartyCookieEnabled(this.previousThirdParty);
    this.previousThirdParty = null;
  }

  async release(reuse: () => boolean): Promise<boolean> {
    // 等当前同步 JS 代理或请求拦截回调返回，避免在内核回调中重入收窗。
    await Promise.resolve();
    this.session = null;
    let released = true;
    if (this.attached) {
      try {
        this.controller.stop();
        if (reuse() && this.overlay && !this.broken && await this.reset()) {
          const host = SuperXdHostState.getInstance();
          if (reuse() && host.isForeground() && host.getMainWindow() === this.main) {
            this.restoreCookiePolicy();
            idleBrowser = this;
            return true;
          }
        }
      } catch (_) {
        // 无法复位就销毁组件，下次重新创建。
        this.broken = true;
      }
    }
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
    return this.dispose() && released;
  }

  dispose(): boolean {
    let released = true;
    if (this.attached && this.overlay) {
      try {
        this.controller.deleteJavaScriptRegister('SuperXdAnime');
      } catch (_) {
        if (!this.broken) released = false;
      }
    }
    if (this.content) {
      try {
        this.overlay?.removeComponentContent(this.content);
      } catch (_) {
        released = false;
      }
      try {
        this.content.dispose();
      } catch (_) {
        released = false;
      }
    }
    try {
      this.restoreCookiePolicy();
    } catch (_) {
      released = false;
    }
    if (this.attached && !clearPrivateData()) released = false;
    this.attached = false;
    this.content = null;
    this.overlay = null;
    this.dialogs = null;
    return released;
  }
}

class ResolveSession {
  readonly request: ResolveRequest;
  private readonly result: MethodResult;
  private cancelReply: MethodResult | null = null;
  private readonly host: SuperXdHostState = SuperXdHostState.getInstance();
  private readonly main: window.Window;
  private readonly timer: number;
  private readonly closed: (session: ResolveSession, value: ResolveResult) => void;
  private browser: ResolveBrowser | null = null;
  private cancelled: boolean = false;
  closing: boolean = false;

  constructor(request: ResolveRequest, main: window.Window, result: MethodResult,
    closed: (session: ResolveSession, value: ResolveResult) => void) {
    this.request = request;
    this.main = main;
    this.result = result;
    this.closed = closed;
    this.timer = setTimeout(() => this.finish('timedOut'), Math.max(0, request.deadline - Date.now()));
  }

  complete(value: ResolveResult): void {
    if (this.closing) return;
    this.closing = true;
    clearTimeout(this.timer);
    this.closed(this, value);
  }

  finish(status: string, candidate?: Candidate): void {
    if (status === 'cancelled') this.cancelled = true;
    this.complete(outcome(this.request.sessionId, status, candidate));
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

  current(): boolean {
    if (this.closing) return false;
    if (!this.host.isForeground() || this.host.getMainWindow() !== this.main) this.finish('cancelled');
    else if (Date.now() >= this.request.deadline) this.finish('timedOut');
    return !this.closing;
  }

  open(): void {
    if (!this.current()) return;
    publicTarget(this.request.target).then((allowed: boolean) => {
      if (!this.current()) return;
      if (!allowed) {
        this.finish('blocked');
        return;
      }
      if (idleBrowser && !idleBrowser.matches(this.main, this.request) && !discardIdle()) {
        this.finish('error');
        return;
      }
      this.browser = idleBrowser ?? new ResolveBrowser(this.main, this.request);
      idleBrowser = null;
      this.browser.open(this);
    }).catch(() => this.finish('error'));
  }

  async release(value: ResolveResult): Promise<boolean> {
    if (!this.browser) return true;
    return this.browser.release(() => value.status === 'found' && !this.request.interactive && !this.cancelled);
  }
}

interface PendingRule {
  raw: string;
  deadline: number;
}

// [人工决策-2026-12-24 17:20:00] 保留大小写及转义原文，由 Dart 解析和显示导入卡。未就绪只存四条、十分钟。
class AnimeLinks implements MethodCallHandler {
  private channel: MethodChannel | null = null;
  private ready: boolean = false;
  private pending: Array<PendingRule> = [];
  private timer: number = -1;

  attach(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'superxd/anime_links');
    this.channel.setMethodCallHandler(this);
  }

  detach(): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.ready = false;
    this.clearPending();
  }

  consume(want: Want): void {
    const raw = want.uri;
    if (typeof raw !== 'string' || !raw.startsWith('kazumi://')) return;
    want.uri = '';
    if (want.action !== 'ohos.want.action.viewData' || raw.length > 131072) return;
    if (this.ready && this.channel) {
      this.channel.invokeMethod('callback', raw);
      return;
    }
    this.updatePending(raw);
  }

  private clearPending(): void {
    if (this.timer !== -1) clearTimeout(this.timer);
    this.timer = -1;
    this.pending = [];
  }

  private updatePending(raw?: string): void {
    if (this.timer !== -1) clearTimeout(this.timer);
    this.timer = -1;
    const now = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
    this.pending = this.pending.filter((item: PendingRule) => item.deadline > now);
    if (raw && !this.pending.some((item: PendingRule) => item.raw === raw)) {
      if (this.pending.length >= 4) this.pending.shift();
      this.pending.push({ raw: raw, deadline: now + 600000 });
    }
    if (this.pending.length > 0) this.timer = setTimeout(() => this.updatePending(), this.pending[0].deadline - now);
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'takePending') {
      result.notImplemented();
      return;
    }
    const now = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
    const links = this.pending.filter((item: PendingRule) => item.deadline > now).map((item: PendingRule) => item.raw);
    this.clearPending();
    this.ready = true;
    result.success(links);
  }
}

// [人工决策-2026-12-24 17:20:00] 仅为已发布到本应用专属下载目录的本次成品改名。独占移动防止覆盖。
const renameAnimeExport = async (call: MethodCall, bundle: string): Promise<boolean> => {
  const uri = call.argument('uri') as string;
  const previous = call.argument('filename') as string;
  const name = call.argument('displayName') as string;
  if (!bundle || typeof uri !== 'string' || typeof previous !== 'string' || typeof name !== 'string' ||
    !uri.startsWith('file://docs/') || /[?#\\]/.test(uri) ||
    !/^Anime_[a-f0-9]{32}\.(mp4|zip|srt|vtt|ass|xml|json)$/.test(previous) ||
    name.length > 128 || !name.includes(' - ') || name.startsWith('.') ||
    /[/\\:*?"<>|#%\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069]/.test(name) ||
    !name.endsWith(previous.slice(previous.lastIndexOf('.')))) return false;
  const source = new fileUri.FileUri(uri).path;
  if (!source.endsWith('/Download/' + bundle + '/' + previous) || !source.startsWith('/') ||
    source.slice(1).split('/').some((part: string) => !part || part === '.' || part === '..')) return false;
  const folder = source.slice(0, source.lastIndexOf('/'));
  const root = await fileIo.lstat(folder);
  if (root.isSymbolicLink() || !root.isDirectory()) return false;
  const path = folder + '/' + name;
  const dot = path.lastIndexOf('.');
  const target = await fileIo.access(path) ? path.slice(0, dot) + ' (' + previous.slice(6, 14) + ')' + path.slice(dot) : path;
  const original = await fileIo.lstat(source);
  if (original.isSymbolicLink() || !original.isFile() || original.size <= 0) return false;
  await fileIo.moveFile(source, target, 1);
  return true;
};

export class SuperXdAnimeResolvePlugin implements FlutterPlugin, MethodCallHandler, AbilityAware, NewWantListener {
  private channel: MethodChannel | null = null;
  private readonly links = new AnimeLinks();
  private ability: AbilityPluginBinding | null = null;
  private readonly host: SuperXdHostState = SuperXdHostState.getInstance();
  private active: ResolveSession | null = null;
  private waiting: ResolveSession | null = null;
  private readonly onBackground = (): void => {
    this.waiting?.finish('cancelled');
    this.active?.finish('cancelled');
    discardIdle();
  };

  getUniqueClassName(): string {
    return 'SuperXdAnimeResolvePlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'superxd/anime_resolve');
    this.channel.setMethodCallHandler(this);
    this.links.attach(binding);
    this.host.addBackgroundListener(this.onBackground);
  }

  onAttachedToAbility(binding: AbilityPluginBinding): void {
    this.ability = binding;
    this.links.consume(binding.getAbility().launchWant);
    binding.addOnNewWantListener(this);
  }

  onNewWant(want: Want, _launchParams: AbilityConstant.LaunchParam): void {
    this.links.consume(want);
  }

  onDetachedFromAbility(): void {
    this.ability?.removeOnNewWantListener(this);
    this.ability = null;
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.onDetachedFromAbility();
    this.links.detach();
    this.host.removeBackgroundListener(this.onBackground);
    this.onBackground();
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'renameExport') {
      const context = this.host.getAbilityContext();
      if (!context) {
        result.success(false);
        return;
      }
      renameAnimeExport(call, context.applicationInfo.name).then(
        (renamed: boolean) => result.success(renamed), () => result.success(false));
      return;
    }
    if (call.method !== 'resolve' && call.method !== 'verifySource' && call.method !== 'cancel') {
      result.notImplemented();
      return;
    }
    let rawId = '';
    try {
      rawId = call.argument('sessionId') as string;
    } catch (_) {
      result.success(outcome('', 'blocked'));
      return;
    }
    const id = typeof rawId === 'string' && /^[0-9a-f]{32}$/.test(rawId) ? rawId : '';
    if (call.method === 'cancel') {
      if (this.active?.request.sessionId === id) this.active.cancel(result);
      else if (this.waiting?.request.sessionId === id) this.waiting.cancel(result);
      else result.success(null);
      return;
    }
    const main = this.host.getMainWindow();
    if (!id || !main || !this.channel || !this.host.isForeground() || this.waiting ||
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
        privateWebBusy = false;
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
    session.release(value).then(done, () => done(false));
  }
}
