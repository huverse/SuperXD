import { webview } from '@kit.ArkWeb';

interface AnimeObserver {
  sessionId: () => string;
  postMessage: (text: string) => void;
}

export interface AnimeResolveWindow {
  controller: webview.WebviewController;
  interactive: boolean;
  script: string;
  proxy: AnimeObserver;
  ready: () => void;
  allows: (url: string, mainFrame: boolean) => boolean;
  intercept: (url: string, method: string, headers: Array<Header>, mainFrame: boolean) => boolean;
  blank: () => void;
  cancel: () => void;
  confirm: () => void;
  exited: () => void;
}

// ArkWeb 返回 null 才继续原请求。被拦截的地址和已取得的媒体请求不再产生流量。
const interceptResponse = (session: AnimeResolveWindow, request: WebResourceRequest): WebResourceResponse | null => {
  if (!session.intercept(request.getRequestUrl(), request.getRequestMethod(),
    request.getRequestHeader(), request.isMainFrame())) return null;
  const response = new WebResourceResponse();
  response.setResponseCode(204);
  response.setReasonMessage('No Content');
  response.setResponseMimeType('text/plain');
  response.setResponseData('');
  return response;
};

// [人工决策-2026-12-24 17:20:00] 只有用户验证才显示对话框和图片。普通取流挂到不可交互的透明浮层。
// javaScriptProxy 注册到所有框架。验证窗口不给网页可调用的方法，也不注入观察脚本。
@Builder
export function animeResolveDialog(session: AnimeResolveWindow) {
  Column() {
    Web({ src: '', controller: session.controller, incognitoMode: true })
      .layoutWeight(1)
      .width('100%')
      .focusable(session.interactive)
      .javaScriptAccess(true)
      .fileAccess(false)
      .geolocationAccess(false)
      .databaseAccess(false)
      .domStorageAccess(true)
      .mixedMode(MixedMode.Compatible)
      .cacheMode(CacheMode.Online)
      .mediaPlayGestureAccess(false)
      .imageAccess(session.interactive)
      .onlineImageAccess(session.interactive)
      .allowWindowOpenMethod(false)
      .multiWindowAccess(false)
      .javaScriptProxy({
        object: session.proxy, name: 'SuperXdAnime', controller: session.controller,
        methodList: session.interactive ? [] : ['sessionId', 'postMessage']
      })
      .runJavaScriptOnDocumentStart(session.interactive ? [] : [{ script: session.script, scriptRules: ['*'] }])
      .onControllerAttached(() => session.ready())
      .onLoadIntercept(event => !session.allows(event.data.getRequestUrl(), event.data.isMainFrame()))
      .onOverrideUrlLoading(request => !session.allows(request.getRequestUrl(), request.isMainFrame()))
      .onInterceptRequest(event => interceptResponse(session, event.request)!)
      .onPageBegin(event => {
        if (event.url && !session.allows(event.url, true)) session.cancel();
      })
      .onPageEnd(event => {
        if (event.url === 'about:blank') session.blank();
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
      .onAlert(event => {
        event.result.handleCancel();
        return true;
      })
      .onConfirm(event => {
        event.result.handleCancel();
        return true;
      })
      .onPrompt(event => {
        event.result.handleCancel();
        return true;
      })
      .onBeforeUnload(event => {
        event.result.handleConfirm();
        return true;
      })
      .onHttpAuthRequest(event => {
        event.handler.cancel();
        return true;
      })
      .onConsole(() => true)
      .onRenderExited(() => session.exited())
    if (session.interactive) {
      Row() {
        Button('取消').onClick(() => session.cancel())
        Button('完成验证').onClick(() => session.confirm())
      }
      .width('100%')
      .padding(12)
      .justifyContent(FlexAlign.SpaceAround)
    }
  }
  .width(session.interactive ? '100%' : 1)
  .height(session.interactive ? '90%' : 1)
  .opacity(session.interactive ? 1 : 0)
  .hitTestBehavior(session.interactive ? HitTestMode.Default : HitTestMode.None)
  .accessibilityLevel(session.interactive ? 'auto' : 'no-hide-descendants')
  .backgroundColor($r('sys.color.ohos_id_color_background'))
}
