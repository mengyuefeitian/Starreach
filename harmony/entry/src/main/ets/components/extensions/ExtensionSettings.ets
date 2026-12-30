import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { ExtensionRuntime, extensionRuntime } from '../../model/extensions/ExtensionRuntimePlatform';
import { HostedPage } from '../../model/extensions/Lifecycle';
import { isForeignDocument, sameAddress, settingsNavigation } from '../../model/extensions/Resources';
import { noKeyAdvice } from '../../model/extensions/ExtensionCard';
import { Palette } from '../../model/Theme';

// 页面一加载就重新加载自己时不能一直换网页组件
const REOPEN_WINDOW_MS = 10000;
const MAX_REOPENS = 5;
const FORBIDDEN = 403;

/** 设置页的网页组件。只用一次，重新打开时换新的组件。跳转限制在本扩展的地址里。 */
@Component
struct SettingsWeb {
  @Require page: HostedPage;
  @Require runtime: ExtensionRuntime;
  reopen: (url: string) => void = () => {};
  openOutside: (url: string) => void = () => {};
  onClose: () => void = () => {};
  private readonly controller: webview.WebviewController = new webview.WebviewController();
  private opened: boolean = false;

  private blocks(request: WebResourceRequest): boolean {
    // 子框架里的网页没有扩展身份，拿不到密钥
    if (!request.isMainFrame()) {
      return false;
    }
    const url = request.getRequestUrl();
    const way = settingsNavigation(url, this.page.address, this.page.id, this.opened);
    if (way === 'reopen') {
      this.reopen(url);
    } else if (way === 'tab') {
      this.openOutside(url);
    }
    return way !== 'load';
  }

  private intercept(request: WebResourceRequest): WebResourceResponse | null {
    const destination = request.getRequestHeader()
      .find((header: Header): boolean => header.headerKey.toLowerCase() === 'sec-fetch-dest')?.headerValue ?? '';
    if (isForeignDocument(destination, request.getRequestUrl(), this.page.id)) {
      const refusal = new WebResourceResponse();
      refusal.setResponseCode(FORBIDDEN);
      refusal.setReasonMessage('Refused');
      refusal.setResponseMimeType('text/plain');
      refusal.setResponseData('');
      refusal.setResponseIsReady(true);
      return refusal;
    }
    return this.runtime.intercept(this.page.webId, request);
  }

  // 重新加载没有经过 onLoadIntercept 时，声明已经用掉，会被拒绝
  private refused(request: WebResourceRequest): void {
    if (request.isMainFrame() && sameAddress(request.getRequestUrl(), this.page.address)) {
      if (this.opened) {
        this.reopen(this.page.address);
      } else {
        this.runtime.failed(this.page.webId);
      }
    }
  }

  build() {
    Web({ src: '', controller: this.controller })
      .domStorageAccess(true)
      .geolocationAccess(false)
      .allowWindowOpenMethod(false)
      .onControllerAttached(() => this.runtime.attach(this.page, this.controller))
      .onLoadIntercept((event: OnLoadInterceptEvent): boolean => this.blocks(event.data))
      .onInterceptRequest((event: OnInterceptRequestEvent): WebResourceResponse | null => this.intercept(event.request))
      .onNavigationEntryCommitted((details: LoadCommittedDetails): void => {
        if (details.isMainFrame) {
          this.runtime.committed(this.page.webId);
        }
      })
      .onPageBegin((event: OnPageBeginEvent): void => {
        if (sameAddress(event.url, this.page.address)) {
          this.opened = true;
        } else if (this.opened) {
          // 前面两道都没拦住的跳转
          this.onClose();
        }
      })
      .onErrorReceive((event: OnErrorReceiveEvent): void => {
        if (!this.opened) {
          this.refused(event.request);
        }
      })
      .onHttpErrorReceive((event: OnHttpErrorReceiveEvent): void => this.refused(event.request))
      .onRenderExited((): void => this.runtime.exited(this.page.webId, false))
      .onWindowExit((): void => this.runtime.endSettings(this.page.webId))
      .onPermissionRequest((event: OnPermissionRequestEvent): void => event.request.deny())
      .width('100%').height('100%');
  }
}

/** 扩展自己的设置页，在扩展中心里显示。组件消失时页面随之结束。 */
@Component
export struct ExtensionSettings {
  @Prop palette: Palette;
  @Prop dark: boolean = false;
  @Require extensionId: string;
  @Require name: string;
  @Require address: string;
  onClose: () => void = () => {};
  onToast: (text: string) => void = () => {};
  @StorageProp('navigationBarHeight') private navBarPx: number = 0;
  // 没有或只有一个
  @State private pages: HostedPage[] = [];
  private runtime?: ExtensionRuntime;
  private reopened: number[] = [];
  // 第几次打开，被后一次取代的结果不算失败
  private turn: number = 0;
  private readonly ended: () => void = (): void => this.onClose();

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (context) {
      this.runtime = extensionRuntime(context);
      void this.open(this.address);
    }
  }

  aboutToDisappear(): void {
    this.runtime?.closeSettings(this.ended);
    this.runtime = undefined;
  }

  private async open(url: string): Promise<void> {
    const runtime = this.runtime;
    if (!runtime) {
      return;
    }
    const turn = ++this.turn;
    const page = await runtime.openSettings(url, this.ended);
    // 期间已经离开，刚打开的页面没有人用
    if (this.runtime !== runtime) {
      runtime.closeSettings(this.ended);
      return;
    }
    if (turn !== this.turn) {
      return;
    }
    if (page === undefined) {
      this.onToast('设置页打不开');
      this.onClose();
      return;
    }
    this.pages = [page];
  }

  private reopen(url: string): void {
    const now = Date.now();
    this.reopened = this.reopened.filter((time: number): boolean => now - time < REOPEN_WINDOW_MS);
    if (this.reopened.length < MAX_REOPENS) {
      this.reopened.push(now);
      void this.open(url);
    }
  }

  // 外部链接用普通标签页打开，和扩展调用 tabs.create 一样
  private openOutside(url: string): void {
    void this.runtime?.tabs.create(this.extensionId, url, true);
  }

  build() {
    Column() {
      Row({ space: 12 }) {
        Button('返回').height(34).fontSize(14).fontColor(this.palette.accent)
          .backgroundColor(this.dark ? '#26376BF0' : '#E3EBFF').accessibilityText('返回扩展详情')
          .onClick(() => this.onClose());
        Text(this.name + ' 设置').fontSize(17).fontWeight(FontWeight.Medium).fontColor(this.palette.text)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1);
      }.width('100%').padding({ left: 16, right: 16, top: 4, bottom: 8 });
      // 密钥就是在这个页面里填的
      if (noKeyAdvice(this.extensionId) !== '') {
        Text(noKeyAdvice(this.extensionId)).width('100%').fontSize(13).lineHeight(19)
          .fontColor(this.dark ? '#FF8FA3' : '#D93055').padding({ left: 16, right: 16, bottom: 8 });
      }
      Stack() {
        ForEach(this.pages, (page: HostedPage) => {
          SettingsWeb({
            page: page, runtime: this.runtime,
            reopen: (url: string): void => this.reopen(url),
            openOutside: (url: string): void => this.openOutside(url),
            onClose: (): void => this.onClose()
          });
        }, (page: HostedPage) => page.webId);
      }.width('100%').layoutWeight(1);
    }.width('100%').height('100%').padding({ bottom: this.getUIContext().px2vp(this.navBarPx) });
  }
}
