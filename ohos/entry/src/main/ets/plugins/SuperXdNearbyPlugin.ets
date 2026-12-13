import { abilityAccessCtrl, Permissions } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { access, ble, constant } from '@kit.ConnectivityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { nativeErrorCode } from './NativeError';
import { SuperXdHostState } from './SuperXdHostState';

const TAG = 'SuperXdNearby';
const PERMISSION: Permissions = 'ohos.permission.ACCESS_BLUETOOTH';

function warn(error: Object): void {
  hilog.warn(0x0000, TAG, 'Bluetooth operation failed code=%{public}d', nativeErrorCode(error));
}

function cleanup(action: () => void): void {
  try {
    action();
  } catch (error) {
    warn(error as Object);
  }
}

// Only one central connection per session. Never reuse characteristics or the MTU across connections.
class NearbyConnection {
  readonly client: ble.GattClientDevice;
  readonly peer: string;
  presence: ble.BLECharacteristic | null = null;
  inbox: ble.BLECharacteristic | null = null;
  writable: number = 20;
  private closed: boolean = false;
  private cancel: (() => void) | null = null;

  constructor(peer: string) {
    this.peer = peer;
    this.client = ble.createGattClientDevice(peer);
  }

  async open(service: string, presence: string, inbox: string, writing: boolean): Promise<number> {
    await new Promise<void>((resolve, reject) => {
      const timer = setTimeout(() => this.close(), 10000);
      this.cancel = (): void => {
        clearTimeout(timer);
        reject(new Error('disconnected'));
      };
      this.client.on('BLEConnectionStateChange', (change: ble.BLEConnectionChangeState) => {
        if (change.state === constant.ProfileConnectionState.STATE_CONNECTED && !this.closed) {
          this.cancel = null;
          clearTimeout(timer);
          resolve();
        } else if (change.state === constant.ProfileConnectionState.STATE_DISCONNECTED) {
          this.close();
        }
      });
      this.client.connect();
    });
    if (this.closed) throw new Error('disconnected');
    const services = await this.client.getServices();
    for (const item of services) {
      if (item.serviceUuid.toLowerCase() !== service) continue;
      for (const c of item.characteristics) {
        if (c.characteristicUuid.toLowerCase() === presence) this.presence = c;
        if (c.characteristicUuid.toLowerCase() === inbox) this.inbox = c;
      }
    }
    if (this.closed || !this.presence || !this.inbox) throw new Error('missing characteristics');
    if (writing) {
      await new Promise<void>((resolve) => {
        let settled = false;
        const finish = (mtu: number): void => {
          if (settled) return;
          settled = true;
          clearTimeout(timer);
          this.writable = mtu >= 23 && mtu <= 517 ? Math.min(512, mtu - 3) : 20;
          resolve();
        };
        const timer = setTimeout(() => finish(23), 1500);
        try {
          this.client.on('BLEMtuChange', finish);
          this.client.setBLEMtuSize(517);
        } catch (_) {
          finish(23);
        }
      });
    }
    if (this.closed) throw new Error('disconnected');
    return this.writable;
  }

  close(): void {
    if (this.closed) return;
    this.closed = true;
    this.cancel?.();
    this.cancel = null;
    cleanup(() => this.client.off('BLEConnectionStateChange'));
    cleanup(() => this.client.off('BLEMtuChange'));
    cleanup(() => this.client.disconnect());
    cleanup(() => this.client.close());
  }
}

export class SuperXdNearbyPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private session: number = -1;
  private service: string = '';
  private marker: string = '';
  private inbox: string = '';
  private scanner: ble.BleScanner | null = null;
  private advertising: number = -1;
  private server: ble.GattServer | null = null;
  private connection: NearbyConnection | null = null;
  private readonly host = SuperXdHostState.getInstance();
  private watching: boolean = false;
  private readonly background = (): void => this.interrupt('hidden');
  private readonly stateChanged = (state: access.BluetoothState): void => {
    if (state !== access.BluetoothState.STATE_ON) this.interrupt('bluetoothOff');
  };

  getUniqueClassName(): string {
    return TAG;
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'superxd/ohos_nearby');
    this.channel.setMethodCallHandler(this);
    this.host.addBackgroundListener(this.background);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.host.removeBackgroundListener(this.background);
    this.stop();
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    this.handle(call).then((value: Object | null) => result.success(value)).catch((error: Error) => {
      warn(error);
      const code = nativeErrorCode(error);
      // A dropped connection or generic stack error cannot prove that the recipient rejected the message.
      result.error(call.method === 'write' && code === 2901001 ? 'rejected' : 'failed', 'BLE', null);
    });
  }

  private async handle(call: MethodCall): Promise<Object | null> {
    const session = call.argument('session') as number;
    if (call.method === 'start') {
      this.stop();
      this.session = session;
      this.service = (call.argument('service') as string).toLowerCase();
      this.marker = (call.argument('presence') as string).toLowerCase();
      this.inbox = (call.argument('inbox') as string).toLowerCase();
      try {
        const state = await this.start(session);
        if (session === this.session && state !== 'ready') this.stop();
        return state;
      } catch (error) {
        if (session === this.session) this.stop();
        const code = nativeErrorCode(error);
        if (code === 201) return 'denied';
        if (code === 801) return 'unsupported';
        warn(error as Object);
        return 'failed';
      }
    }
    if (session !== this.session) {
      if (call.method === 'stop' || call.method === 'disconnect') return null;
      throw new Error('inactive session');
    }
    if (call.method === 'stop') {
      this.stop();
      return null;
    }
    const peer = call.argument('peer') as string;
    if (call.method === 'connect') {
      this.connection?.close();
      const connection = new NearbyConnection(peer);
      this.connection = connection;
      return await connection.open(this.service, this.marker, this.inbox, call.argument('writing') === true);
    }
    const active = this.connection;
    if (!active || active.peer !== peer) throw new Error('inactive peer');
    if (call.method === 'disconnect') {
      active.close();
      this.connection = null;
      return null;
    }
    if (call.method === 'read' && active.presence) {
      const value = await active.client.readCharacteristicValue(active.presence);
      return new Uint8Array(value.characteristicValue);
    }
    if (call.method === 'write' && active.inbox) {
      const bytes = call.argument('bytes') as Uint8Array;
      if (bytes.length < 1 || bytes.length > active.writable) throw new Error('invalid frame');
      active.inbox.characteristicValue = bytes.slice().buffer as ArrayBuffer;
      await active.client.writeCharacteristicValue(active.inbox, ble.GattWriteType.WRITE);
      return null;
    }
    throw new Error('invalid operation');
  }

  private async start(session: number): Promise<string> {
    if (!canIUse('SystemCapability.Communication.Bluetooth.Core')) return 'unsupported';
    const context = this.host.getAbilityContext();
    if (!context || !this.host.isForeground()) return 'failed';
    const permission = abilityAccessCtrl.createAtManager();
    if (permission.checkAccessTokenSync(context.applicationInfo.accessTokenId, PERMISSION) !== abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
      const answer = await permission.requestPermissionsFromUser(context, [PERMISSION]);
      if (answer.authResults[0] !== 0) return 'denied';
    }
    if (session !== this.session || !this.host.isForeground()) return 'failed';
    if (access.getState() !== access.BluetoothState.STATE_ON) return 'bluetoothOff';
    access.on('stateChange', this.stateChanged);
    this.watching = true;
    const server = ble.createGattServer();
    this.server = server;
    const marker: ble.BLECharacteristic = {
      serviceUuid: this.service, characteristicUuid: this.marker, characteristicValue: new ArrayBuffer(0),
      descriptors: [], properties: { read: true, write: false }
    };
    const inbox: ble.BLECharacteristic = {
      serviceUuid: this.service, characteristicUuid: this.inbox, characteristicValue: new ArrayBuffer(0),
      descriptors: [], properties: { read: false, write: true, writeNoResponse: false }
    };
    if (deviceInfo.sdkApiVersion >= 20) {
      marker.permissions = { read: true, write: false };
      inbox.permissions = { read: false, write: true };
    }
    server.on('characteristicRead', (req: ble.CharacteristicReadRequest) => {
      if (server === this.server) this.readMarker(server, req);
    });
    server.on('characteristicWrite', (req: ble.CharacteristicWriteRequest) => {
      if (server === this.server) this.receive(server, req);
    });
    server.on('connectionStateChange', (info: ble.BLEConnectionChangeState) => {
      if (server === this.server && info.state === constant.ProfileConnectionState.STATE_DISCONNECTED) {
        this.notify('disconnected', info.deviceId);
      }
    });
    server.addService({ serviceUuid: this.service, isPrimary: true, characteristics: [marker, inbox] });
    const id = await ble.startAdvertising({
      advertisingSettings: { connectable: true },
      advertisingData: { serviceUuids: [this.service], manufactureData: [], serviceData: [], includeDeviceName: false }
    });
    if (session !== this.session) {
      await ble.stopAdvertising(id);
      return 'failed';
    }
    this.advertising = id;
    // Use a separate scanner so leaving this screen never stops a campus appliance scan.
    const scanner = ble.createBleScanner();
    this.scanner = scanner;
    scanner.on('BLEDeviceFind', (report: ble.ScanReport) => {
      if (this.scanner !== scanner) return;
      for (const item of report.scanResult) this.notify('seen', item.deviceId);
    });
    await scanner.startScan([{ serviceUuid: this.service }], { interval: 0, dutyMode: ble.ScanDuty.SCAN_MODE_BALANCED });
    if (this.scanner !== scanner) {
      await scanner.stopScan();
      return 'failed';
    }
    return 'ready';
  }

  private notify(method: string, peer: string, bytes?: Uint8Array, reply?: (value: Object | null) => void): void {
    const args = new Map<string, Object>();
    args.set('session', this.session);
    args.set('peer', peer);
    if (bytes) args.set('bytes', bytes);
    if (!reply) {
      cleanup(() => this.channel?.invokeMethod(method, args));
      return;
    }
    let done = false;
    const finish = (value: Object | null): void => {
      if (done) return;
      done = true;
      clearTimeout(timer);
      reply(value);
    };
    const timer = setTimeout(() => finish(null), 9000);
    const callback: MethodResult = {
      success: (value: Object): void => finish(value),
      error: (): void => finish(null),
      notImplemented: (): void => finish(null)
    };
    try {
      this.channel?.invokeMethod(method, args, callback);
    } catch (_) {
      finish(null);
    }
  }

  private respond(server: ble.GattServer, deviceId: string, transId: number, offset: number, status: number,
    value: ArrayBuffer = new ArrayBuffer(0)): void {
    if (this.server !== server) return;
    cleanup(() => server.sendResponse({ deviceId, transId, offset, status, value }));
  }

  private readMarker(server: ble.GattServer, req: ble.CharacteristicReadRequest): void {
    if (req.serviceUuid.toLowerCase() !== this.service || req.characteristicUuid.toLowerCase() !== this.marker) {
      this.respond(server, req.deviceId, req.transId, req.offset, 2);
      return;
    }
    this.notify('presence', req.deviceId, undefined, (value: Object | null) => {
      if (!(value instanceof Uint8Array) || req.offset < 0 || req.offset > value.length) {
        this.respond(server, req.deviceId, req.transId, req.offset, 7);
        return;
      }
      this.respond(server, req.deviceId, req.transId, req.offset, 0, value.slice(req.offset).buffer as ArrayBuffer);
    });
  }

  private receive(server: ble.GattServer, req: ble.CharacteristicWriteRequest): void {
    const valid = req.serviceUuid.toLowerCase() === this.service && req.characteristicUuid.toLowerCase() === this.inbox;
    if (!valid || req.offset !== 0 || req.isPrepared || !req.needRsp || req.value.byteLength > 512 || req.value.byteLength === 0) {
      if (valid) this.notify('disconnected', req.deviceId);
      if (req.needRsp) this.respond(server, req.deviceId, req.transId, req.offset, valid ? 7 : 3);
      return;
    }
    this.notify('frame', req.deviceId, new Uint8Array(req.value), (ok: Object | null) => {
      this.respond(server, req.deviceId, req.transId, 0, ok === true ? 0 : 14);
    });
  }

  private interrupt(reason: string): void {
    if (this.session < 0) return;
    this.notify(reason, '');
    this.stop();
  }

  private stop(): void {
    this.session = -1;
    this.connection?.close();
    this.connection = null;
    if (this.watching) cleanup(() => access.off('stateChange', this.stateChanged));
    this.watching = false;
    const scanner = this.scanner;
    this.scanner = null;
    if (scanner) {
      cleanup(() => scanner.off('BLEDeviceFind'));
      cleanup(() => { scanner.stopScan().catch((error: Error) => warn(error)); });
    }
    if (this.advertising >= 0) {
      cleanup(() => { ble.stopAdvertising(this.advertising).catch((error: Error) => warn(error)); });
      this.advertising = -1;
    }
    const server = this.server;
    this.server = null;
    if (server) cleanup(() => server.close());
  }
}
