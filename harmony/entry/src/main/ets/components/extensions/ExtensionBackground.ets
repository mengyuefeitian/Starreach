import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { ExtensionRuntime, extensionRuntime } from '../../model/extensions/ExtensionRuntimePlatform';
import { HostedPage } from '../../model/extensions/Lifecycle';

const START_DELAY_MS = 600;
// 真机验证过的放法：Visibility.None 不加载网页，离屏节点的计时器会变慢
const WEB_SIZE = 100;

/** 一个不显示的扩展网页。只用一次，重建时换新的组件。 */
@Component
struct HostedWeb {
  @Require page: HostedPage;
  @Require runtime: ExtensionRuntime;
  private readonly controller: webview.WebviewController = new webview.WebviewController();
  private opened: boolean = false;

  // 主页面只能是应用打开的那一个
  private blocks(request: WebResourceRequest): boolean {
    return request.isMainFrame() && (this.opened || request.getRequestUrl() !== this.page.address);
  }

  private failedLoading(request: WebResourceRequest): void {
    if (request.isMainFrame() && request.getRequestUrl() === this.page.address) {
      this.runtime.failed(this.page.webId);
    }
  }

  build() {
    Web({ src: '', controller: this.controller })
      .domStorageAccess(true)
      .geolocationAccess(false)
      .mediaPlayGestureAccess(false)
      .allowWindowOpenMethod(false)
      .focusable(false)
      .onControllerAttached(() => this.runtime.attach(this.page, this.controller))
      .onLoadIntercept((event: OnLoadInterceptEvent): boolean => this.blocks(event.data))
      .onPageBegin((event: OnPageBeginEvent): void => {
        this.opened = this.opened || event.url === this.page.address;
      })
      .onErrorReceive((event: OnErrorReceiveEvent): void => this.failedLoading(event.request))
      .onHttpErrorReceive((event: OnHttpErrorReceiveEvent): void => this.failedLoading(event.request))
      .onRenderExited((): void => this.runtime.failed(this.page.webId))
      .onWindowExit((): void => { void this.runtime.closedItself(this.page); })
      // 用户看不到这个网页，不能让它弹出系统对话框
      .onAlert((event: OnAlertEvent): boolean => {
        event.result.handleCancel();
        return true;
      })
      .onConfirm((event: OnConfirmEvent): boolean => {
        event.result.handleCancel();
        return true;
      })
      .onPrompt((event: OnPromptEvent): boolean => {
        event.result.handleCancel();
        return true;
      })
      .onPermissionRequest((event: OnPermissionRequestEvent): void => event.request.deny())
      .width(WEB_SIZE).height(WEB_SIZE);
  }
}

/** 扩展的后台和 offscreen 文档，放在界面最底层，不可见也不能点。没有启用的扩展时里面是空的。 */
@Component
export struct ExtensionBackground {
  @StorageProp('browserForegroundTick') @Watch('returned') private foregroundTick: number = 0;
  @State private pages: HostedPage[] = [];
  private runtime?: ExtensionRuntime;
  private readonly show: (pages: HostedPage[]) => void = (pages: HostedPage[]): void => {
    this.pages = pages;
  };

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (context) {
      const runtime = extensionRuntime(context);
      this.runtime = runtime;
      // 等首屏出来再启动
      setTimeout(() => {
        if (this.runtime) {
          void runtime.begin(this.show);
        }
      }, START_DELAY_MS);
    }
  }

  aboutToDisappear(): void {
    this.runtime?.end(this.show);
    this.runtime = undefined;
  }

  private returned(): void {
    this.runtime?.foreground();
  }

  build() {
    Stack() {
      if (this.runtime) {
        ForEach(this.pages, (page: HostedPage) => {
          HostedWeb({ page: page, runtime: this.runtime });
        }, (page: HostedPage) => page.webId);
      }
    }.visibility(Visibility.Hidden).hitTestBehavior(HitTestMode.None).accessibilityLevel('no-hide-descendants');
  }
}
