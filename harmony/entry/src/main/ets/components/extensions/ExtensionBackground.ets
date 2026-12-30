import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { ExtensionRuntime, extensionRuntime, ShowPages } from '../../model/extensions/ExtensionRuntimePlatform';
import { HostedPage } from '../../model/extensions/Lifecycle';
import { sameAddress } from '../../model/extensions/Resources';
import { TabState } from '../../model/extensions/TabEvents';
import { OpenRefusal, TabSource } from '../../model/extensions/TabViewsPlatform';
import { BrowserTab } from '../../model/BrowserData';

const START_DELAY_MS = 600;
const REFUSALS: Record<OpenRefusal, string> = {
  'own': '暂不支持打开扩展自己的页面，设置请在扩展详情里打开',
  'full': '标签页已满，扩展的网页没有打开',
  'often': '扩展打开的网页太多，已停止打开'
};
// 真机验证过的放法：Visibility.None 不加载网页，离屏节点的计时器会变慢
const WEB_SIZE = 100;

// 被系统结束的不算出错：内存不够时回收，或关闭标签页时一起结束
function isCrash(event: OnRenderExitedEvent): boolean {
  return event.renderExitReason !== RenderExitReason.ProcessAbnormalTermination &&
    event.renderExitReason !== RenderExitReason.ProcessWasKilled;
}

/** 空白的对照网页，用来分辨是某个后台没有反应，还是共用的渲染进程没有反应。 */
@Component
struct ControlWeb {
  @Require webId: string;
  @Require runtime: ExtensionRuntime;
  private readonly controller: webview.WebviewController = new webview.WebviewController();

  build() {
    Web({ src: 'about:blank', controller: this.controller })
      .focusable(false)
      .onControllerAttached(() => this.runtime.attachControl(this.webId, this.controller))
      .onRenderExited((event: OnRenderExitedEvent): void => this.runtime.exited(this.webId, isCrash(event)))
      .width(WEB_SIZE).height(WEB_SIZE);
  }
}

/** 一个不显示的扩展网页。只用一次，重建时换新的组件。 */
@Component
struct HostedWeb {
  @Require page: HostedPage;
  @Require runtime: ExtensionRuntime;
  private readonly controller: webview.WebviewController = new webview.WebviewController();
  private opened: boolean = false;

  // 主页面只能是应用打开的那一个
  private blocks(request: WebResourceRequest): boolean {
    return request.isMainFrame() && (this.opened || !sameAddress(request.getRequestUrl(), this.page.address));
  }

  private failedLoading(request: WebResourceRequest): void {
    if (request.isMainFrame() && sameAddress(request.getRequestUrl(), this.page.address)) {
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
      .onInterceptRequest((event: OnInterceptRequestEvent): WebResourceResponse | null =>
        this.runtime.intercept(this.page.webId, event.request))
      .onNavigationEntryCommitted((details: LoadCommittedDetails): void => {
        if (details.isMainFrame) {
          this.runtime.committed(this.page.webId);
        }
      })
      .onPageBegin((event: OnPageBeginEvent): void => {
        this.opened = this.opened || sameAddress(event.url, this.page.address);
      })
      .onErrorReceive((event: OnErrorReceiveEvent): void => this.failedLoading(event.request))
      .onHttpErrorReceive((event: OnHttpErrorReceiveEvent): void => this.failedLoading(event.request))
      .onRenderExited((event: OnRenderExitedEvent): void => this.runtime.exited(this.page.webId, isCrash(event)))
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
  // 扩展能查看和打开标签页
  @Link @Watch('tabsChanged') tabs: BrowserTab[];
  @Link @Watch('tabsChanged') active: number;
  // 返回新标签页的编号，-1 表示没有打开
  openTab: (address: string, active: boolean) => number = () => -1;
  onToast: (text: string) => void = () => {};
  @StorageProp('browserForegroundTick') @Watch('returned') private foregroundTick: number = 0;
  @State private pages: HostedPage[] = [];
  // 对照网页，没有或只有一个
  @State private controls: string[] = [];
  private runtime?: ExtensionRuntime;
  private readonly show: ShowPages = (pages: HostedPage[], control: string): void => {
    this.pages = pages;
    this.controls = control === '' ? [] : [control];
  };

  private readonly source: TabSource = {
    states: (): TabState[] => this.tabs.map((tab: BrowserTab): TabState => {
      const state: TabState = {
        id: tab.id, active: tab.id === this.active, incognito: tab.privateMode,
        loading: tab.source !== '' && tab.progress < 100 && tab.error === '', url: tab.address, title: tab.title
      };
      return state;
    }),
    open: (url: string, active: boolean): number => this.openTab(url, active),
    refused: (reason: OpenRefusal): void => this.onToast(REFUSALS[reason])
  };

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (context) {
      const runtime = extensionRuntime(context);
      this.runtime = runtime;
      runtime.tabs.use(this.source);
      // 等首屏出来再启动
      setTimeout(() => {
        if (this.runtime) {
          void runtime.begin(this.show);
        }
      }, START_DELAY_MS);
    }
  }

  aboutToDisappear(): void {
    this.runtime?.tabs.drop(this.source);
    this.runtime?.end(this.show);
    this.runtime = undefined;
  }

  private tabsChanged(): void {
    this.runtime?.tabs.tabsChanged();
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
        ForEach(this.controls, (webId: string) => {
          ControlWeb({ webId: webId, runtime: this.runtime });
        }, (webId: string) => webId);
      }
    }.visibility(Visibility.Hidden).hitTestBehavior(HitTestMode.None).accessibilityLevel('no-hide-descendants');
  }
}
