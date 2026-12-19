import { webview } from '@kit.ArkWeb';

export interface MangaChallengeWindow {
  controller: webview.WebviewController;
  ready: () => void;
  allows: (url: string, mainFrame: boolean) => boolean;
  finish: (confirmed: boolean) => void;
}

// 空白组件挂载并核实无痕模式后，才由插件发起首次导航。
@Builder
export function mangaChallengeDialog(session: MangaChallengeWindow) {
  Column() {
    Web({ src: '', controller: session.controller, incognitoMode: true })
      .layoutWeight(1)
      .width('100%')
      .javaScriptAccess(true)
      .fileAccess(false)
      .geolocationAccess(false)
      .databaseAccess(false)
      .domStorageAccess(true)
      .mixedMode(MixedMode.None)
      .cacheMode(CacheMode.Online)
      .allowWindowOpenMethod(false)
      .multiWindowAccess(false)
      .onControllerAttached(() => session.ready())
      .onLoadIntercept(event => !session.allows(event.data.getRequestUrl(), event.data.isMainFrame()))
      .onOverrideUrlLoading(request => !session.allows(request.getRequestUrl(), request.isMainFrame()))
      .onPageBegin(event => {
        if (event.url !== '' && event.url !== 'about:blank' && !session.allows(event.url, true)) session.finish(false);
      })
      .onPermissionRequest(event => event.request.deny())
      .onShowFileSelector(event => {
        event.result.handleFileList([]);
        return true;
      })
      .onContextMenuShow(event => {
        event.result.closeContextMenu();
        return true;
      })
      .onConsole(() => true)
      .onRenderExited(() => session.finish(false))
    Row() {
      Button('取消').onClick(() => session.finish(false))
      Button('完成验证').onClick(() => session.finish(true))
    }
    .width('100%')
    .justifyContent(FlexAlign.SpaceAround)
  }
  .width('100%')
  .height('90%')
  .backgroundColor($r('sys.color.ohos_id_color_background'))
}
