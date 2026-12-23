import { webview } from '@kit.ArkWeb';

interface AnimeObserver {
  postMessage: (text: string) => void;
}

export interface AnimeResolveWindow {
  controller: webview.WebviewController;
  script: string;
  origins: Array<string>;
  proxy: AnimeObserver;
  ready: () => void;
  allows: (url: string) => boolean;
  intercept: (url: string, method: string) => boolean;
  cancel: () => void;
}

// ArkWeb 要求返回 null 才继续原请求。未授权地址和已捕获的媒体请求都以空响应截断。
const interceptResponse = (session: AnimeResolveWindow, request: WebResourceRequest): WebResourceResponse | null => {
  if (!session.intercept(request.getRequestUrl(), request.getRequestMethod())) return null;
  const response = new WebResourceResponse();
  response.setResponseCode(403);
  response.setReasonMessage('Forbidden');
  response.setResponseMimeType('text/plain');
  response.setResponseData('');
  return response;
};

@Builder
export function animeResolveDialog(session: AnimeResolveWindow) {
  Column() {
    Web({ src: '', controller: session.controller, incognitoMode: true })
      .width(1)
      .height(1)
      .opacity(0.01)
      .hitTestBehavior(HitTestMode.None)
      .focusable(false)
      .accessibilityLevel('no-hide-descendants')
      .javaScriptAccess(true)
      .fileAccess(false)
      .geolocationAccess(false)
      .databaseAccess(false)
      .domStorageAccess(false)
      .mixedMode(MixedMode.None)
      .cacheMode(CacheMode.Online)
      .mediaPlayGestureAccess(true)
      .allowWindowOpenMethod(false)
      .multiWindowAccess(false)
      .javaScriptProxy({
        object: session.proxy, name: 'SuperXdAnime', methodList: ['postMessage'], controller: session.controller
      })
      .runJavaScriptOnDocumentStart([{ script: session.script, scriptRules: session.origins }])
      .onControllerAttached(() => session.ready())
      .onLoadIntercept(event => !session.allows(event.data.getRequestUrl()))
      .onOverrideUrlLoading(request => !session.allows(request.getRequestUrl()))
      .onInterceptRequest(event => interceptResponse(session, event.request)!)
      .onPageBegin(event => {
        if (event.url !== '' && event.url !== 'about:blank' && !session.allows(event.url)) session.cancel();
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
      .onRenderExited(() => session.cancel())
    Row({ space: 16 }) {
      Text('正在解析视频').fontSize(16)
      Button('取消').onClick(() => session.cancel())
    }
    .padding(16)
  }
  .backgroundColor($r('sys.color.ohos_id_color_background'))
}
