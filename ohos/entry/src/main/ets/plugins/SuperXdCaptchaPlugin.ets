import { Captcha, CaptchaConfiguration, CaptchaListener, CloseType, Theme } from '@yidun/captcha';
import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { SuperXdHostState } from './SuperXdHostState';

const LOAD_MS = 15000;
const INTERACTION_MS = 120000;

// 胖乖按需验证。只把通过后的 validate 交给发起它的调用，不记录验证码、错误原文或业务参数。
export class SuperXdCaptchaPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private readonly host: SuperXdHostState = SuperXdHostState.getInstance();
  private pending: MethodResult | null = null;
  private timer: number = -1;
  private readonly onBackground = (): void => this.cancel();

  getUniqueClassName(): string {
    return 'SuperXdCaptcha';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'superxd/pangguai_captcha');
    this.channel.setMethodCallHandler(this);
    this.host.addBackgroundListener(this.onBackground);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.host.removeBackgroundListener(this.onBackground);
    this.cancel();
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'verify') {
      result.notImplemented();
      return;
    }
    const id = call.argument('captchaId') as string | null;
    if (typeof id !== 'string' || id.trim().length === 0) {
      result.error('ARGUMENT', 'captchaId', null);
      return;
    }
    this.cancel();
    const win = this.host.getMainWindow();
    if (!this.channel || !win || !this.host.isForeground()) {
      result.error('NO_CONTEXT', '验证需要前台窗口', null);
      return;
    }
    this.pending = result;
    try {
      let shown = false;
      const listener: CaptchaListener = {
        onCaptchaShow: (): void => {
          if (this.pending !== result || shown) return;
          shown = true;
          this.arm(result, INTERACTION_MS);
        },
        onValidate: (passed: string, validate: string, _message: string, _type: string, _error: string): void => {
          // 失败时 SDK 会换题。只接受明确通过且非空的结果，成功窗口由 SDK 自行关闭。
          if (passed === 'true' && typeof validate === 'string' && validate.length > 0) {
            this.finish(result, this.host.isForeground() ? validate : null);
          }
        },
        onClose: (reason: CloseType): void => {
          if (reason !== CloseType.VERIFY_SUCCESS_CLOSE) this.finish(result, null);
        },
        onError: (code: number, _message: string): void => {
          this.finish(result, null, Number.isInteger(code) ? 'CAPTCHA_' + code : 'CAPTCHA_ERROR', true);
        }
      };
      const config = new CaptchaConfiguration();
      config.setCanUpload(false);
      config.setIsDebug(false);
      config.setProtocol('https');
      config.setCaptchaId(id);
      config.setMobileTimeout(LOAD_MS);
      config.setTheme((call.argument('dark') as boolean | null) === true ? Theme.DARK : Theme.LIGHT);
      config.setListener(listener);
      this.arm(result, LOAD_MS);
      const sdk = Captcha.getInstance();
      sdk.init(win.getUIContext(), config);
      if (this.pending === result) sdk.showCaptcha();
    } catch (_) {
      this.finish(result, null, 'CAPTCHA_INIT', true);
    }
  }

  private arm(result: MethodResult, timeout: number): void {
    clearTimeout(this.timer);
    const id = setTimeout(() => {
      if (this.timer === id) this.finish(result, null, 'CAPTCHA_TIMEOUT', true);
    }, timeout);
    this.timer = id;
  }

  private cancel(): void {
    if (this.pending) this.finish(this.pending, null, '', true);
  }

  private finish(result: MethodResult, value: string | null, error: string = '', dismiss: boolean = false): void {
    if (this.pending !== result) return;
    // SDK 为单例，先释放请求再收窗，避免同步 onClose 重复答复。旧回调不能关闭新窗口。
    this.pending = null;
    clearTimeout(this.timer);
    this.timer = -1;
    if (dismiss) {
      try {
        Captcha.getInstance().closeCaptcha();
      } catch (_) {
        // 窗口在退后台或销毁时可能已被系统收起，仍须答复 Dart。
      }
    }
    if (error.length > 0) {
      result.error(error, '人机验证未完成', null);
    } else {
      result.success(value);
    }
  }
}
