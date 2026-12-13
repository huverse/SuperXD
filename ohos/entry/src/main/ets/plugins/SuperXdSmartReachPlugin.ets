import { nativeErrorCode } from './NativeError';
import { deviceInfo } from '@kit.BasicServicesKit';
import { motion } from '@kit.MultimodalAwarenessKit';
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

const TAG = 'SuperXdSmartReach';
const METHOD_CHANNEL = 'superxd/smart_reach';
const EVENT_CHANNEL = 'superxd/smart_reach_events';

/**
 * HarmonyOS Smart Reach (智感握姿) bridge via @kit.MultimodalAwarenessKit:
 * - Uses canIUse('SystemCapability.MultimodalAwareness.Motion') + error 801
 *   safe fallback for devices without grip sensors.
 * - Subscribes holdingHandChanged (API 20+) with fallback to operatingHandChanged
 *   (API 15+), emitting normalized strings: 'left' | 'right' | 'both' | 'none'.
 */
export class SuperXdSmartReachPlugin implements FlutterPlugin, MethodCallHandler, StreamHandler {
  private methodChannel: MethodChannel | null = null;
  private eventChannel: EventChannel | null = null;
  private sink: EventSink | null = null;
  private listeningHolding: boolean = false;
  private listeningOperating: boolean = false;
  private lastHand: string = 'none';

  private readonly onHoldingChanged = (status: motion.HoldingHandStatus): void => {
    let hand = 'none';
    if (status === motion.HoldingHandStatus.LEFT_HAND_HELD) {
      hand = 'left';
    } else if (status === motion.HoldingHandStatus.RIGHT_HAND_HELD) {
      hand = 'right';
    } else if (status === motion.HoldingHandStatus.BOTH_HANDS_HELD) {
      hand = 'both';
    }
    this.emit(hand);
  };

  private readonly onOperatingChanged = (status: motion.OperatingHandStatus): void => {
    let hand = 'none';
    if (status === motion.OperatingHandStatus.LEFT_HAND_OPERATED) {
      hand = 'left';
    } else if (status === motion.OperatingHandStatus.RIGHT_HAND_OPERATED) {
      hand = 'right';
    }
    this.emit(hand);
  };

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
    this.stopListening();
    this.methodChannel?.setMethodCallHandler(null);
    this.eventChannel?.setStreamHandler(null);
    this.methodChannel = null;
    this.eventChannel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'isSupported':
        result.success(this.isSupported());
        break;
      case 'currentHand':
        result.success(this.lastHand);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  onListen(_args: Object, events: EventSink): void {
    this.sink = events;
    this.startListening();
  }

  onCancel(_args: Object): void {
    this.stopListening();
    this.sink = null;
  }

  private isSupported(): boolean {
    try {
      return canIUse('SystemCapability.MultimodalAwareness.Motion') && deviceInfo.sdkApiVersion >= 15;
    } catch (_) {
      return false;
    }
  }

  private startListening(): void {
    if (!this.isSupported()) {
      return;
    }
    if (deviceInfo.sdkApiVersion >= 20) {
      try {
        motion.on('holdingHandChanged', this.onHoldingChanged);
        this.listeningHolding = true;
        return;
      } catch (err) {
        hilog.warn(0x0000, TAG, 'holdingHandChanged unavailable code=%{public}d', nativeErrorCode(err));
      }
    }
    try {
      motion.on('operatingHandChanged', this.onOperatingChanged);
      this.listeningOperating = true;
    } catch (err) {
      hilog.warn(0x0000, TAG, 'operatingHandChanged unavailable code=%{public}d', nativeErrorCode(err));
    }
  }

  private stopListening(): void {
    if (this.listeningHolding) {
      this.listeningHolding = false;
      try {
        motion.off('holdingHandChanged', this.onHoldingChanged);
      } catch (_) {
      }
    }
    if (this.listeningOperating) {
      this.listeningOperating = false;
      try {
        motion.off('operatingHandChanged', this.onOperatingChanged);
      } catch (_) {
      }
    }
  }

  private emit(hand: string): void {
    if (hand === this.lastHand) {
      return;
    }
    this.lastHand = hand;
    this.sink?.success(hand);
  }
}
