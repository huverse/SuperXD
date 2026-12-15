import { nativeErrorCode } from './NativeError';
import { abilityAccessCtrl, bundleManager, Permissions } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { access, ble, constant } from '@kit.ConnectivityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  EventChannel,
  EventSink,
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
  StreamHandler,
} from '@ohos/flutter_ohos';
import { SuperXdHostState } from './SuperXdHostState';

const TAG = 'SuperXdZhuliBle';
const METHOD_CHANNEL = 'superxd/ohos_zhuli_ble';
const EVENT_CHANNEL = 'superxd/ohos_zhuli_ble_events';

const SERVICE_UUID = '0000ff12-0000-1000-8000-00805f9b34fb';
const WRITE_UUID = '0000ff01-0000-1000-8000-00805f9b34fb';
const NOTIFY_UUID = '0000ff02-0000-1000-8000-00805f9b34fb';

const PERM_BLUETOOTH: Permissions = 'ohos.permission.ACCESS_BLUETOOTH';

/**
 * HarmonyOS ConnectivityKit BLE bridge (`superxd/ohos_zhuli_ble`) for Zhuli
 * campus shower controllers: scans by broadcast name or MAC, connects GATT
 * client, subscribes to `ff02` notifications, and writes command frames to
 * `ff01`.
 */
export class SuperXdZhuliBlePlugin implements FlutterPlugin, MethodCallHandler, StreamHandler {
  private methodChannel: MethodChannel | null = null;
  private eventChannel: EventChannel | null = null;
  private sink: EventSink | null = null;

  private attempt: number = 0;
  private cancelPending: (() => void) | null = null;
  private client: ble.GattClientDevice | null = null;
  private writeChar: ble.BLECharacteristic | null = null;
  private notifyChar: ble.BLECharacteristic | null = null;
  private connected: boolean = false;
  private stateCallback: ((state: ble.BLEConnectionChangeState) => void) | null = null;
  private charCallback: ((char: ble.BLECharacteristic) => void) | null = null;

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.methodChannel = new MethodChannel(binding.getBinaryMessenger(), METHOD_CHANNEL);
    this.methodChannel.setMethodCallHandler(this);
    this.eventChannel = new EventChannel(binding.getBinaryMessenger(), EVENT_CHANNEL);
    this.eventChannel.setStreamHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.disconnect();
    this.methodChannel?.setMethodCallHandler(null);
    this.methodChannel = null;
    this.eventChannel?.setStreamHandler(null);
    this.eventChannel = null;
    this.sink = null;
  }

  onListen(_args: Object, events: EventSink): void {
    this.sink = events;
  }

  onCancel(_args: Object): void {
    this.sink = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'checkPermission': {
        const ask = (call.argument('ask') as boolean | null) ?? false;
        this.checkPermission(ask, result);
        break;
      }
      case 'state':
        this.getState(result);
        break;
      case 'scanAndConnect': {
        const bleName = (call.argument('bleName') as string | null) ?? '';
        const bleMac = (call.argument('bleMac') as string | null) ?? '';
        const timeoutMs = (call.argument('timeoutMs') as number | null) ?? 5000;
        this.scanAndConnect(bleName, bleMac, timeoutMs, result);
        break;
      }
      case 'write': {
        const hex = (call.argument('hex') as string | null) ?? '';
        const withResponse = (call.argument('withResponse') as boolean | null) ?? true;
        this.writeFrame(hex, withResponse, result);
        break;
      }
      case 'disconnect':
        this.disconnect();
        result.success(null);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  private async checkPermission(ask: boolean, result: MethodResult): Promise<void> {
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const bundleInfo = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const tokenId = bundleInfo.appInfo.accessTokenId;
      const grant = atManager.checkAccessTokenSync(tokenId, PERM_BLUETOOTH);
      if (grant === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        result.success(true);
        return;
      }
      if (!ask) {
        result.success(false);
        return;
      }
      const context = SuperXdHostState.getInstance().getAbilityContext();
      if (context === null) {
        result.success(false);
        return;
      }
      const req = await atManager.requestPermissionsFromUser(context, [PERM_BLUETOOTH]);
      result.success(req.authResults.length > 0 && req.authResults[0] === 0);
    } catch (err) {
      hilog.warn(0x0000, TAG, 'checkPermission failed code=%{public}d', nativeErrorCode(err));
      result.success(false);
    }
  }

  private getState(result: MethodResult): void {
    if (!canIUse('SystemCapability.Communication.Bluetooth.Core')) {
      result.success('unsupported');
      return;
    }
    try {
      const st = access.getState();
      if (st === access.BluetoothState.STATE_ON) {
        result.success('on');
      } else if (st === access.BluetoothState.STATE_OFF || st === access.BluetoothState.STATE_TURNING_OFF) {
        result.success('off');
      } else if (st === access.BluetoothState.STATE_TURNING_ON) {
        result.success('turning_on');
      } else {
        result.success('unknown');
      }
    } catch (err) {
      const e = err as BusinessError;
      if (e.code === 201) {
        result.success('unauthorized');
      } else {
        hilog.warn(0x0000, TAG, 'getState failed code=%{public}d', e.code ?? -1);
        result.success('unknown');
      }
    }
  }

  private async scanAndConnect(bleName: string, bleMac: string, timeoutMs: number, result: MethodResult): Promise<void> {
    this.disconnect();
    const attempt = this.attempt;
    const targetMac = bleMac.trim().toUpperCase();
    const targetName = bleName.trim();
    let seenCount = 0;

    const fail = (code: string): void => {
      const out = new Map<string, Object>();
      out.set('ok', false);
      out.set('code', code);
      out.set('seen', seenCount);
      result.success(out);
    };
    const succeed = (writeWithResponse: boolean): void => {
      if (attempt !== this.attempt) {
        fail('connect_failed');
        return;
      }
      const out = new Map<string, Object>();
      out.set('ok', true);
      out.set('writeWithResponse', writeWithResponse);
      out.set('seen', seenCount);
      result.success(out);
    };

    if (targetName.length === 0 && targetMac.length === 0) {
      fail('not_found');
      return;
    }
    if (targetMac.length > 0) {
      try {
        succeed(await this.openGatt(targetMac, 2000));
        return;
      } catch (_) {
        if (attempt !== this.attempt) {
          fail('connect_failed');
          return;
        }
        this.cleanupClient();
      }
    }

    let match: ScanMatchResult;
    try {
      match = await this.scanForTarget(targetName, targetMac, Math.max(1500, timeoutMs));
    } catch (err) {
      hilog.warn(0x0000, TAG, 'scan error code=%{public}d', nativeErrorCode(err));
      fail('not_found');
      return;
    }
    seenCount = match.seen;
    const deviceId = match.deviceId;
    if (deviceId === null || attempt !== this.attempt) {
      fail('not_found');
      return;
    }

    // Allow the radio to settle only after a scan.
    await this.delay(200);
    if (attempt !== this.attempt) {
      fail('connect_failed');
      return;
    }
    try {
      succeed(await this.openGatt(deviceId, 6000));
    } catch (err) {
      if (attempt === this.attempt) {
        this.cleanupClient();
      }
      fail(err instanceof Error ? err.message : 'connect_failed');
    }
  }

  private scanForTarget(
    targetName: string,
    targetMac: string,
    timeoutMs: number,
  ): Promise<ScanMatchResult> {
    // HarmonyOS 6 rejects empty filters. The service filter admits rotated addresses
    // and shortened local names, but a service alone never identifies the target.
    const filters: Array<ble.ScanFilter> = [];
    if (targetName.length > 0) {
      filters.push({ name: targetName });
    }
    if (targetMac.length > 0) {
      filters.push({ deviceId: targetMac });
    }
    filters.push({ serviceUuid: SERVICE_UUID });
    const options: ble.ScanOptions = {
      interval: 0,
      dutyMode: ble.ScanDuty.SCAN_MODE_LOW_LATENCY,
      matchMode: ble.MatchMode.MATCH_MODE_AGGRESSIVE,
    };
    const scanner = ble.createBleScanner();
    return new Promise<ScanMatchResult>((resolve) => {
      const seen = new Set<string>();
      let finished = false;
      let starting = true;
      const stop = async (): Promise<void> => {
        try {
          await scanner.stopScan();
        } catch (err) {
          hilog.warn(0x0000, TAG, 'stopScan failed code=%{public}d', nativeErrorCode(err));
        }
      };
      const finish = (deviceId: string | null): void => {
        if (finished) {
          return;
        }
        finished = true;
        this.cancelPending = null;
        clearTimeout(timerId);
        try {
          scanner.off('BLEDeviceFind', onDeviceFind);
        } catch (_) {
        }
        if (!starting) {
          stop();
        }
        resolve({ deviceId, seen: seen.size });
      };
      const onDeviceFind = (report: ble.ScanReport): void => {
        if (finished) {
          return;
        }
        for (const item of report.scanResult) {
          seen.add(item.deviceId);
          if ((targetMac.length > 0 && item.deviceId.toUpperCase() === targetMac) ||
            (targetName.length > 0 &&
              (item.deviceName === targetName || this.parseAdvLocalName(item.data) === targetName))) {
            finish(item.deviceId);
            return;
          }
        }
      };

      const start = async (): Promise<void> => {
        try {
          scanner.on('BLEDeviceFind', onDeviceFind);
          await scanner.startScan(filters, options);
        } catch (err) {
          hilog.warn(0x0000, TAG, 'startScan failed code=%{public}d', nativeErrorCode(err));
          finish(null);
        } finally {
          starting = false;
          // A report or cancellation can arrive before startScan resolves.
          if (finished) {
            stop();
          }
        }
      };
      const timerId = setTimeout(() => finish(null), timeoutMs);
      this.cancelPending = () => finish(null);
      start();
    });
  }

  private async openGatt(deviceId: string, timeoutMs: number): Promise<boolean> {
    const client = ble.createGattClientDevice(deviceId);
    this.client = client;

    await new Promise<void>((resolve, reject) => {
      let settled = false;
      const fail = (code: string): void => {
        if (!settled) {
          settled = true;
          this.cancelPending = null;
          clearTimeout(timerId);
          reject(new Error(code));
        }
      };
      const timerId = setTimeout(() => fail('connect_timeout'), timeoutMs);
      this.cancelPending = () => fail('connect_failed');

      const onState = (change: ble.BLEConnectionChangeState): void => {
        if (this.client !== client) {
          return;
        }
        if (change.state === constant.ProfileConnectionState.STATE_CONNECTED) {
          this.connected = true;
          if (!settled) {
            settled = true;
            this.cancelPending = null;
            clearTimeout(timerId);
            resolve();
          }
        } else if (change.state === constant.ProfileConnectionState.STATE_DISCONNECTED) {
          const wasConnected = this.connected;
          this.connected = false;
          if (!settled) {
            fail('connect_failed');
          } else if (wasConnected) {
            const event = new Map<string, Object>();
            event.set('type', 'disconnected');
            this.sink?.success(event);
          }
        }
      };

      this.stateCallback = onState;
      try {
        client.on('BLEConnectionStateChange', onState);
        client.connect();
      } catch (_) {
        fail('connect_failed');
      }
    });

    const services = await client.getServices();
    if (this.client !== client || !this.connected) {
      throw new Error('connect_failed');
    }
    let writeChar: ble.BLECharacteristic | null = null;
    let notifyChar: ble.BLECharacteristic | null = null;
    for (let i = 0; i < services.length; i++) {
      const svc = services[i];
      if (svc.serviceUuid.toLowerCase() !== SERVICE_UUID) {
        continue;
      }
      for (let j = 0; j < svc.characteristics.length; j++) {
        const ch = svc.characteristics[j];
        const uuid = ch.characteristicUuid.toLowerCase();
        if (uuid === WRITE_UUID) {
          writeChar = ch;
        } else if (uuid === NOTIFY_UUID) {
          notifyChar = ch;
        }
      }
    }

    if (writeChar === null || notifyChar === null) {
      throw new Error('unknown_device');
    }
    this.writeChar = writeChar;
    this.notifyChar = notifyChar;

    const onCharChange = (ch: ble.BLECharacteristic): void => {
      if (this.client !== client || ch.characteristicUuid.toLowerCase() !== NOTIFY_UUID) {
        return;
      }
      const hex = this.bufferToHex(ch.characteristicValue);
      const event = new Map<string, Object>();
      event.set('type', 'frame');
      event.set('hex', hex);
      this.sink?.success(event);
    };
    this.charCallback = onCharChange;
    client.on('BLECharacteristicChange', onCharChange);
    await client.setCharacteristicChangeNotification(notifyChar, true);

    if (this.client !== client || !this.connected) {
      throw new Error('connect_failed');
    }
    return writeChar.properties?.write !== false;
  }

  private async writeFrame(hex: string, withResponse: boolean, result: MethodResult): Promise<void> {
    const client = this.client;
    const writeChar = this.writeChar;
    if (client === null || writeChar === null || !this.connected) {
      result.error('DISCONNECTED', '设备已断开', null);
      return;
    }
    try {
      const payload: ble.BLECharacteristic = {
        serviceUuid: writeChar.serviceUuid,
        characteristicUuid: writeChar.characteristicUuid,
        characteristicValue: this.hexToBuffer(hex),
        descriptors: [],
      };
      const writeType = withResponse ? ble.GattWriteType.WRITE : ble.GattWriteType.WRITE_NO_RESPONSE;
      await client.writeCharacteristicValue(payload, writeType);
      result.success(null);
    } catch (err) {
      const e = err as BusinessError;
      result.error('WRITE_FAILED', e.message ?? 'write failed', null);
    }
  }

  private disconnect(): void {
    this.attempt++;
    this.cancelPending?.();
    this.cleanupClient();
  }

  private cleanupClient(): void {
    this.connected = false;
    const client = this.client;
    this.client = null;
    this.writeChar = null;
    this.notifyChar = null;
    if (client === null) {
      return;
    }
    try {
      if (this.charCallback !== null) {
        client.off('BLECharacteristicChange', this.charCallback);
      }
    } catch (_) {
    }
    try {
      if (this.stateCallback !== null) {
        client.off('BLEConnectionStateChange', this.stateCallback);
      }
    } catch (_) {
    }
    this.charCallback = null;
    this.stateCallback = null;
    try {
      client.disconnect();
    } catch (_) {
    }
    try {
      client.close();
    } catch (_) {
    }
  }

  private delay(ms: number): Promise<void> {
    return new Promise<void>((resolve) => {
      const finish = (): void => {
        clearTimeout(timerId);
        this.cancelPending = null;
        resolve();
      };
      const timerId = setTimeout(finish, ms);
      this.cancelPending = finish;
    });
  }

  private parseAdvLocalName(buf: ArrayBuffer): string {
    const bytes = new Uint8Array(buf);
    let offset = 0;
    while (offset < bytes.length) {
      const len = bytes[offset];
      if (len === 0 || offset + len >= bytes.length) {
        break;
      }
      const adType = bytes[offset + 1];
      if (adType === 0x09 || adType === 0x08) {
        let out = '';
        for (let i = offset + 2; i <= offset + len; i++) {
          const code = bytes[i];
          if (code >= 0x20 && code <= 0x7e) {
            out += String.fromCharCode(code);
          }
        }
        return out;
      }
      offset += len + 1;
    }
    return '';
  }

  private bufferToHex(buf: ArrayBuffer): string {
    const bytes = new Uint8Array(buf);
    let out = '';
    for (let i = 0; i < bytes.length; i++) {
      out += bytes[i].toString(16).padStart(2, '0');
    }
    return out.toUpperCase();
  }

  private hexToBuffer(hex: string): ArrayBuffer {
    const len = Math.floor(hex.length / 2);
    const out = new Uint8Array(len);
    for (let i = 0; i < len; i++) {
      out[i] = parseInt(hex.substring(i * 2, i * 2 + 2), 16);
    }
    return out.buffer;
  }
}

interface ScanMatchResult {
  deviceId: string | null;
  seen: number;
}
