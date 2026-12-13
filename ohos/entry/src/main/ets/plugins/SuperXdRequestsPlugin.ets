import { Want } from '@kit.AbilityKit';
import { systemShare } from '@kit.ShareKit';
import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { SuperXdHostState } from './SuperXdHostState';

export const SHARE_TYPE = 'com.superxd.superxd.exchange';

// Only hold a single external request in memory. It cannot survive an account change or backgrounding.
export class SuperXdRequestsPlugin implements FlutterPlugin, MethodCallHandler {
  private static channel: MethodChannel | null = null;
  private static ready: boolean = false;
  private static generation: number = 0;
  private static pending: string | null = null;
  private static expires: number = 0;
  private static answer: ((text: string) => void) | null = null;
  private static serial: number = 0;
  private static timer: number = -1;
  private own: MethodChannel | null = null;

  static async incoming(want: Want): Promise<void> {
    if (want.action !== 'ohos.want.action.sendData') return;
    const seq = ++SuperXdRequestsPlugin.generation;
    try {
      const data = await systemShare.getSharedData(want);
      const records = data.getRecords();
      if (seq !== SuperXdRequestsPlugin.generation || records.length !== 1 || records[0].utd !== SHARE_TYPE) return;
      const text = records[0].content;
      if (!text || text.length > 92160 || !/^SXD1[CFN]:/.test(text)) return;
      SuperXdRequestsPlugin.queue(text, null);
    } catch (_) {
      // Never log external input.
    }
  }

  static queryCourse(): Promise<string> {
    return new Promise<string>((resolve) => {
      SuperXdRequestsPlugin.queue('course', resolve);
    });
  }

  private static queue(value: string, answer: ((text: string) => void) | null): void {
    const self = SuperXdRequestsPlugin;
    if (self.expires !== 0) {
      answer?.('');
      return;
    }
    self.serial++;
    self.pending = value;
    self.answer = answer;
    self.expires = Date.now() + 30000;
    self.timer = setTimeout(() => self.clear(), 30000);
    self.deliver();
  }

  private static deliver(): void {
    const self = SuperXdRequestsPlugin;
    const channel = self.channel;
    if (!self.ready || !channel || !self.pending || !SuperXdHostState.getInstance().isForeground()) return;
    const text = self.pending;
    const serial = self.serial;
    const expires = self.expires;
    self.pending = null;
    const finish = (value: string): void => {
      if (serial === self.serial && self.expires === expires && self.channel === channel) self.clear(value);
    };
    const callback: MethodResult = {
      success: (data: Object): void => finish(typeof data === 'string' ? data : ''),
      error: (): void => finish(''),
      notImplemented: (): void => finish('')
    };
    if (Date.now() >= expires) {
      finish('');
      return;
    }
    const args = new Map<string, Object>();
    args.set('value', text);
    args.set('expires', expires);
    try {
      channel.invokeMethod('receive', args, callback);
    } catch (_) {
      finish('');
    }
  }

  private static clear(text: string = ''): void {
    const self = SuperXdRequestsPlugin;
    clearTimeout(self.timer);
    self.generation++;
    const reply = self.answer;
    self.answer = null;
    self.pending = null;
    reply?.(Date.now() < self.expires && SuperXdHostState.getInstance().isForeground() ? text : '');
    self.expires = 0;
  }

  private readonly hide = (): void => SuperXdRequestsPlugin.clear();
  private readonly show = (): void => SuperXdRequestsPlugin.deliver();

  getUniqueClassName(): string { return 'SuperXdRequests'; }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.own = new MethodChannel(binding.getBinaryMessenger(), 'superxd/ohos_requests');
    this.own.setMethodCallHandler(this);
    SuperXdRequestsPlugin.channel = this.own;
    SuperXdRequestsPlugin.ready = false;
    SuperXdHostState.getInstance().addBackgroundListener(this.hide);
    SuperXdHostState.getInstance().addForegroundListener(this.show);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    SuperXdHostState.getInstance().removeBackgroundListener(this.hide);
    SuperXdHostState.getInstance().removeForegroundListener(this.show);
    if (SuperXdRequestsPlugin.channel === this.own) {
      SuperXdRequestsPlugin.clear();
      SuperXdRequestsPlugin.channel = null;
      SuperXdRequestsPlugin.ready = false;
    }
    this.own?.setMethodCallHandler(null);
    this.own = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'ready') {
      SuperXdRequestsPlugin.ready = true;
      SuperXdRequestsPlugin.deliver();
    } else if (call.method === 'detach') {
      SuperXdRequestsPlugin.ready = false;
      SuperXdRequestsPlugin.clear();
    } else {
      result.notImplemented();
      return;
    }
    result.success(null);
  }
}
