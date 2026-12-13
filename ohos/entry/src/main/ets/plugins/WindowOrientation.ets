import { display, window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { nativeErrorCode } from './NativeError';

// [人工决策-2026-12-13 16:09:16] 手机全屏默认竖向，横片全屏例外。平板、展开的折叠屏、
// 2in1 和分屏或浮窗跟随系统。窗口重建时保留当前影片方向，退出播放器再恢复。
export class WindowOrientation {
  private main: window.Window | null = null;
  private landscape: boolean = false;
  private foldable: boolean = false;
  private pending: Promise<void> = Promise.resolve();
  private readonly changed = (): void => {
    this.update();
  };

  attach(main: window.Window | null): void {
    if (this.main === main) {
      return;
    }
    if (this.main !== null) {
      try {
        this.main.off('windowStatusChange', this.changed);
      } catch (err) {
        hilog.warn(0x0000, 'Orientation', 'detach window code=%{public}d', nativeErrorCode(err));
      }
      if (this.foldable) {
        try {
          display.off('foldStatusChange', this.changed);
        } catch (err) {
          hilog.warn(0x0000, 'Orientation', 'detach fold code=%{public}d', nativeErrorCode(err));
        }
      }
    }
    this.main = main;
    this.foldable = false;
    if (main === null) {
      return;
    }
    try {
      main.on('windowStatusChange', this.changed);
    } catch (err) {
      hilog.warn(0x0000, 'Orientation', 'watch window code=%{public}d', nativeErrorCode(err));
    }
    try {
      this.foldable = display.isFoldable();
      if (this.foldable) {
        display.on('foldStatusChange', this.changed);
      }
    } catch (err) {
      hilog.warn(0x0000, 'Orientation', 'watch fold code=%{public}d', nativeErrorCode(err));
    }
    this.update();
  }

  setCinemaLandscape(landscape: boolean): Promise<void> {
    this.landscape = landscape;
    return this.update();
  }

  private preferred(main: window.Window): window.Orientation {
    if (deviceInfo.deviceType !== 'phone') {
      return window.Orientation.AUTO_ROTATION_RESTRICTED;
    }
    const status = main.getWindowStatus();
    if (status === window.WindowStatusType.FLOATING || status === window.WindowStatusType.SPLIT_SCREEN) {
      return window.Orientation.AUTO_ROTATION_RESTRICTED;
    }
    if (this.foldable) {
      const fold = display.getFoldStatus();
      if (fold !== display.FoldStatus.FOLD_STATUS_FOLDED && fold !== display.FoldStatus.FOLD_STATUS_UNKNOWN) {
        return window.Orientation.AUTO_ROTATION_RESTRICTED;
      }
    }
    return this.landscape ? window.Orientation.AUTO_ROTATION_LANDSCAPE : window.Orientation.PORTRAIT;
  }

  // 窗口变化和快速退出全屏可能交错。只能按序设置，并在真正执行时重新读取设备形态。
  private update(): Promise<void> {
    const main = this.main;
    this.pending = this.pending.then(async () => {
      if (main === null || main !== this.main) {
        return;
      }
      const direction = this.preferred(main);
      if (main.getPreferredOrientation() !== direction) {
        await main.setPreferredOrientation(direction);
      }
    }).catch((err: Object) => {
      hilog.warn(0x0000, 'Orientation', 'apply code=%{public}d', nativeErrorCode(err));
    });
    return this.pending;
  }
}
