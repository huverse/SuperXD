import { ComponentContent, PromptAction, window } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

import { mangaChallengeDialog, MangaChallengeWindow } from '../pages/MangaChallengeDialog';
import { SuperXdHostState } from './SuperXdHostState';

const HOST_PATTERN = /^[a-z0-9.-]{1,253}$/;
const CONTROL_PATTERN = /[\x00-\x1f\x7f]/;

const validHost = (host: string): boolean =>
  HOST_PATTERN.test(host) && !host.startsWith('.') && !host.endsWith('.') && !host.includes('..');

// [人工决策-2026-12-24 17:20:00] 保留完整查询与片段，顶层仍只认授权 HTTPS 原始主机与端口。
const origin = (value: string, subresource: boolean = false): string => {
  if ((!subresource && value.length > 8192) || /[\\\x00-\x20\x7f]/.test(value)) return '';
  const match = /^https?:\/\/([a-zA-Z0-9.-]{1,253})(?::([1-9][0-9]{0,4}))?(?:[/?#]|$)/.exec(value);
  if (!match) return '';
  const secure = value.startsWith('https:');
  if (!secure && !subresource) return '';
  const host = match[1].toLowerCase();
  if (!validHost(host)) return '';
  const port = match[2] === undefined ? (secure ? 443 : 80) : Number(match[2]);
  if (port > 65535) return '';
  return host + ':' + port.toString();
};

const clearPrivateData = (): void => {
  try {
    webview.WebCookieManager.clearAllCookiesSync(true);
  } finally {
    webview.WebStorage.deleteAllData(true);
  }
};

interface ChallengeResult {
  completed: boolean;
  cookies?: Record<string, string>;
  userAgent?: string;
}

export class SuperXdMangaChallengePlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private readonly host: SuperXdHostState = SuperXdHostState.getInstance();
  private cancel: (() => void) | null = null;

  getUniqueClassName(): string {
    return 'SuperXdMangaChallengePlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'superxd/manga_challenge');
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.cancel?.();
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'open') {
      result.notImplemented();
      return;
    }
    const target = call.argument('targetUrl') as string | null;
    const rawHosts = call.argument('allowedHosts') as Array<string> | null;
    const site = typeof target === 'string' ? origin(target) : '';
    const hosts: Array<string> = [];
    if (Array.isArray(rawHosts)) {
      for (const item of rawHosts) {
        if (typeof item !== 'string') continue;
        const clean = item.trim().toLowerCase();
        if (validHost(clean) && !hosts.includes(clean)) hosts.push(clean);
      }
    }
    if (!target || !site || hosts.length < 1 || hosts.length > 16 ||
      !hosts.includes(site.split(':')[0])) {
      result.error('ARGUMENT', '图源地址不可用', null);
      return;
    }
    const main = this.host.getMainWindow();
    if (!main || !this.channel || !this.host.isForeground() || this.cancel !== null) {
      result.error('BUSY', '请从前台打开验证窗口', null);
      return;
    }
    this.open(main, target, site, hosts).then((outcome: ChallengeResult) => {
      result.success(outcome);
    }, () => {
      result.error('UNAVAILABLE', '当前环境不支持隔离验证', null);
    });
  }

  private async open(main: window.Window, target: string, site: string, hosts: Array<string>): Promise<ChallengeResult> {
    let dialogs: PromptAction | null = null;
    let restoreCookiePolicy = false;
    const controller = new webview.WebviewController();
    let content: ComponentContent<MangaChallengeWindow> | null = null;
    let closing = false;
    let mounted = false;
    let attached = false;
    let unavailable = false;
    let complete: ((value: ChallengeResult) => void) | null = null;
    const closed = new Promise<ChallengeResult>((resolve) => {
      complete = resolve;
    });
    const allowsMain = (destination: string): boolean => {
      if (destination.length === 0) return false;
      if (destination === site) return true;
      const parts = destination.split(':');
      return parts.length === 2 && parts[1] === '443' && hosts.includes(parts[0]);
    };
    const captureSession = (): ChallengeResult => {
      const cookies: Record<string, string> = {};
      let total = 0;
      const siteParts = site.split(':');
      for (const host of hosts) {
        const probe = host === siteParts[0] && siteParts[1] !== '443'
          ? 'https://' + host + ':' + siteParts[1] + '/'
          : 'https://' + host + '/';
        let raw = '';
        try {
          raw = webview.WebCookieManager.fetchCookieSync(probe, true).trim();
        } catch (_) {
          raw = '';
        }
        if (raw.length === 0 || raw.length > 4096 || CONTROL_PATTERN.test(raw)) continue;
        if (total + raw.length > 16384) break;
        cookies[host] = raw;
        total += raw.length;
      }
      let ua = '';
      try {
        ua = controller.getUserAgent().trim();
      } catch (_) {
        ua = '';
      }
      const outcome: ChallengeResult = { completed: true, cookies: cookies };
      if (ua.length > 0 && ua.length <= 512 && !CONTROL_PATTERN.test(ua)) {
        outcome.userAgent = ua;
      }
      return outcome;
    };
    const finish = (confirmed: boolean): void => {
      if (closing) return;
      closing = true;
      try {
        if (confirmed && attached && this.host.isForeground() && this.host.getMainWindow() === main &&
          allowsMain(origin(controller.getUrl()))) {
          complete?.(captureSession());
        } else {
          complete?.({ completed: false });
        }
      } catch (_) {
        complete?.({ completed: false });
      }
    };
    // [人工决策-2026-12-24 17:20:00] 切到验证器时保留会话，不更改主窗隐私状态。
    // 若切后台恰好发生在 Web 挂载前，回到前台补发首次导航，已有页面不重载。
    const loadWhenReady = (): void => {
      if (!mounted || closing || attached || !this.host.isForeground()) return;
      try {
        if (this.host.getMainWindow() !== main || !controller.isIncognitoMode()) throw new Error('incognito');
        attached = true;
        clearPrivateData();
        // ArkWeb 的开关由进程共享，只在本次验证期间开启。
        if (!webview.WebCookieManager.isThirdPartyCookieAllowed()) {
          restoreCookiePolicy = true;
          webview.WebCookieManager.putAcceptThirdPartyCookieEnabled(true);
        }
        controller.loadUrl(target);
      } catch (_) {
        unavailable = true;
        finish(false);
      }
    };
    this.cancel = (): void => finish(false);
    const timer = setTimeout(() => finish(false), 180000);
    this.host.addForegroundListener(loadWhenReady);
    try {
      const ui = main.getUIContext();
      dialogs = ui.getPromptAction();
      const session: MangaChallengeWindow = {
        controller: controller,
        ready: (): void => {
          mounted = true;
          loadWhenReady();
        },
        allows: (url: string, mainFrame: boolean): boolean => {
          if (closing || !attached) return false;
          if (mainFrame) return allowsMain(origin(url));
          return url === 'about:blank' || url === 'about:srcdoc' || url.startsWith('data:') ||
            url.startsWith('blob:') || origin(url, true).length > 0;
        },
        openPopup: (url: string, userTrigger: boolean): void => {
          if (!userTrigger || closing || !attached || !this.host.isForeground() || !allowsMain(origin(url))) return;
          try {
            controller.loadUrl(url);
          } catch (_) {
            finish(false);
          }
        },
        finish: finish
      };
      content = new ComponentContent<MangaChallengeWindow>(ui, wrapBuilder(mangaChallengeDialog), session);
      // 即使系统未回传开窗结果，超时及引擎解绑仍可结束会话。
      dialogs.openCustomDialog(content, {
        autoCancel: false,
        onWillDismiss: () => finish(false),
        onDidDisappear: () => finish(false)
      }).catch(() => {
        if (closing) return;
        unavailable = true;
        finish(false);
      });
      const outcome = await closed;
      if (unavailable) throw new Error('incognito');
      return outcome;
    } catch (_) {
      // 丢弃系统返回的原始地址与异常详情，统一告知 Flutter 验证环境不可用。
      throw new Error('unavailable');
    } finally {
      clearTimeout(timer);
      closing = true;
      this.host.removeForegroundListener(loadWhenReady);
      // 即使系统已收窗或内核已退出，也逐项释放。清理失败不能报告验证完成。
      let released = true;
      if (attached) {
        try {
          controller.stop();
        } catch (_) {
          released = false;
        }
      }
      if (content && dialogs) {
        let closeTimer = -1;
        try {
          const limit = new Promise<void>((_, reject) => {
            closeTimer = setTimeout(() => reject(new Error('close')), 1500);
          });
          await Promise.race([dialogs.closeCustomDialog(content), limit]);
        } catch (_) {
          released = false;
        } finally {
          clearTimeout(closeTimer);
        }
        try {
          content.dispose();
        } catch (_) {
          released = false;
        }
      }
      if (attached) {
        try {
          clearPrivateData();
        } catch (_) {
          released = false;
        }
      }
      if (restoreCookiePolicy) {
        try {
          webview.WebCookieManager.putAcceptThirdPartyCookieEnabled(false);
        } catch (_) {
          released = false;
        }
      }
      this.cancel = null;
      if (!released) throw new Error('cleanup');
    }
  }
}
