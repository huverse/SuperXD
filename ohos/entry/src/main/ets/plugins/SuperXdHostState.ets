import { common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';

/**
 * Shared ability/window state owned by EntryAbility so SuperXD's ArkTS plugins
 * can safely reach UIAbilityContext, main Window, and UIContext without races.
 */
export class SuperXdHostState {
  private static instance: SuperXdHostState = new SuperXdHostState();
  private abilityContext: common.UIAbilityContext | null = null;
  private mainWindow: window.Window | null = null;
  private foreground: boolean = true;
  private foregroundListeners: Array<() => void> = [];

  static getInstance(): SuperXdHostState {
    return SuperXdHostState.instance;
  }

  setAbilityContext(context: common.UIAbilityContext | null): void {
    this.abilityContext = context;
  }

  getAbilityContext(): common.UIAbilityContext | null {
    return this.abilityContext;
  }

  setMainWindow(win: window.Window | null): void {
    this.mainWindow = win;
  }

  getMainWindow(): window.Window | null {
    return this.mainWindow;
  }

  isForeground(): boolean {
    return this.foreground;
  }

  setForeground(active: boolean): void {
    this.foreground = active;
    if (active) {
      for (let i = 0; i < this.foregroundListeners.length; i++) {
        this.foregroundListeners[i]();
      }
    }
  }

  addForegroundListener(listener: () => void): void {
    this.foregroundListeners.push(listener);
  }

  removeForegroundListener(listener: () => void): void {
    const idx = this.foregroundListeners.indexOf(listener);
    if (idx >= 0) {
      this.foregroundListeners.splice(idx, 1);
    }
  }
}
