import { blockSiteNavigation } from '../model/SitePermissions';
import { clearAdSlots, scanAdSlots } from '../model/AdProtection';
import { shouldAcceptAdBlockReport } from '../model/AdBlockStats';
import { isChallengeHttpError, isSpeculative, shouldDisplayHttpError, transientErrorDelayMs, externalAppName } from '../model/BrowserCompatibility';
import { image } from '@kit.ImageKit';
import { mergeLoadProgress, WebTouchTracker } from '../model/WebInteraction';
import { webview } from '@kit.ArkWeb';
import { certificateExceptions, certificateRejected, ConnectionSignal,
  sameSecureOrigin } from '../model/SiteConnection';
import { BrowserTab } from '../model/BrowserData';
import { Arrival, INPUT_BRIDGE, INPUT_WATCH, MEDIA_WATCH, PageWork, UNLOAD_WATCH } from '../model/TabDiscard';
import { isWebAddress } from '../model/BrowserPolicy';
import { ThreatMatch } from '../model/ThreatPolicy';
import { Field, originOf, parseField } from '../model/PasswordPolicy';
import { parseBridgeMessage, Submitted } from '../model/PasswordPrompt';
import { detectionScript } from '../model/PasswordScripts';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import BuildProfile from 'BuildProfile';
import { extensionRuntime } from '../model/extensions/ExtensionRuntimePlatform';
import { ExtensionTab } from '../model/extensions/TabViewsPlatform';

const FRAME_NAME_LENGTH = 20;
const PASSWORD_BRIDGE: string = 'starreachPasswordBridge';

// 网页只能调用这两个方法；没有本页令牌的调用一律丢弃。
class PasswordBridge {
  private onSubmit: (raw: string) => void;
  private onField: (token: string, field: Field | undefined) => void;

  constructor(onSubmit: (raw: string) => void, onField: (token: string, field: Field | undefined) => void) {
    this.onSubmit = onSubmit;
    this.onField = onField;
  }

  submit(raw: string): void {
    this.onSubmit(raw);
  }

  // 全零表示当前没有聚焦可填充的输入框
  field(token: string, left: number, top: number, width: number, height: number): void {
    this.onField(token, parseField(left, top, width, height));
  }
}

// 网页里有什么会丢失，只进不出。网页也能自己调用，最多让自己多保留一会儿
class InputBridge {
  // 组件已经被替换时没有
  private readonly work: () => PageWork | undefined;

  // 这样的网页只保留几个，多了一个就要再检查。不等到下次打开网页：那时内存最紧张
  private readonly onMarked: () => void;

  constructor(work: () => PageWork | undefined, onMarked: () => void) {
    this.work = work;
    this.onMarked = onMarked;
  }

  edited(): void {
    this.work()?.edited();
  }

  warned(): void {
    const work = this.work();
    if (work) {
      work.warned();
      this.onMarked();
    }
  }

  played(frame: string, isPartway: boolean): void {
    const work = this.work();
    if (!work) {
      return;
    }
    work.played(String(frame).slice(0, FRAME_NAME_LENGTH), isPartway === true);
    if (isPartway === true) {
      this.onMarked();
    }
  }
}

const INPUT_SCRIPT: ScriptItem = { script: INPUT_WATCH, scriptRules: ['*'] };
const UNLOAD_SCRIPT: ScriptItem = { script: UNLOAD_WATCH, scriptRules: ['*'] };
const MEDIA_SCRIPT: ScriptItem = { script: MEDIA_WATCH, scriptRules: ['*'] };
// 恢复之后这么久还没有打开任何网页，就按地址打开
const RESTORE_TIMEOUT_MS = 3000;

@Component
export struct WebPane {
  @ObjectLink tab: BrowserTab;
  @Prop javaScriptEnabled: boolean = true;
  @Prop adRulesEnabled: boolean = false;
  @State private navigationJavaScript: boolean = true;
  siteAllows: (address: string, kind: string) => boolean = (_, kind) => kind === 'javascript';
  strictHttp: (address: string) => boolean = () => false;
  checkThreat: (address: string) => ThreatMatch | undefined = () => undefined;
  onThreatBlocked: (tab: BrowserTab, address: string, match: ThreatMatch) => void = () => {};
  checkUserBlock: (address: string) => string = () => '';
  onUserBlocked: (tab: BrowserTab, address: string, domain: string) => void = () => {};
  onPopupBlocked: (tab: BrowserTab, address: string) => void = () => {};
  onNewWindow: (tab: BrowserTab, event: OnWindowNewEvent, committed: string) => void = (_, event) => event.handler.setWebController(null);
  private committedAddress: string = '';
  private beganAddress: string = '';
  // 现在是历史里的第几项，不清楚时为 -1
  private entryIndex: number = -1;
  onWindowExit: (tab: BrowserTab) => void = () => {};
  onExternalApp: (tab: BrowserTab, address: string) => void = () => {};
  @Prop passwordMode: string = 'local';
  onPasswordSubmit: (tab: BrowserTab, origin: string, submitted: Submitted) => void = () => {};
  onPasswordField: (tabId: number, field: Field | undefined) => void = () => {};
  // 令牌 -> 签发时的页面来源
  private passwordTokens: Map<string, string> = new Map();
  private passwordBridge: PasswordBridge = new PasswordBridge(() => {}, () => {});

  // 按顺序在网页脚本之前运行
  @State private documentScripts: ScriptItem[] = [];
  @State private hasExtensionScripts: boolean = false;
  // 有启用的扩展，要知道网页里有没有输入
  private isWatching: boolean = false;
  private extensions?: ExtensionTab;
  // 创建时的控制器。标签页换了控制器之后，这个组件迟到的事件不能再改标签页
  private ownController?: webview.WebviewController;
  private hasNavigated: boolean = false;
  private restoreTimer: number = -1;

  private isStale(): boolean {
    return this.tab.controller !== this.ownController;
  }

  aboutToAppear(): void {
    this.ownController = this.tab.controller;
    if (BuildProfile.DEBUG) {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
      this.extensions = context && extensionRuntime(context).openTab(this.tab.id, this.tab.privateMode,
        (scripts: ScriptItem[], isWatched: boolean): void => { this.showScripts(scripts, isWatched); });
    }
    this.passwordBridge = new PasswordBridge(raw => this.receivePassword(raw), (token, field) => {
      // 换页后旧页面的令牌仍在表里，来源要和当前地址一致
      if (this.passwordTokens.get(token) === originOf(this.tab.address)) {
        this.onPasswordField(this.tab.id, field);
      }
    });
  }

  private receivePassword(raw: string): void {
    this.passwordTokens.forEach((origin: string, token: string) => {
      const submitted = parseBridgeMessage(raw, token);
      if (submitted) {
        this.onPasswordSubmit(this.tab, origin, submitted);
      }
    });
  }

  private injectPasswordScript(address: string): void {
    const origin = originOf(address);
    if (this.passwordMode === 'system' || this.tab.privateMode || !origin ||
      certificateExceptions.covers(address)) {
      return;
    }
    const token = util.generateRandomUUID();
    this.passwordTokens.set(token, origin);
    // 单页应用重复触发时旧令牌仍在用，只保留最近几个
    if (this.passwordTokens.size > 8) {
      this.passwordTokens.delete(this.passwordTokens.keys().next().value);
    }
    void this.tab.controller.runJavaScript(detectionScript(PASSWORD_BRIDGE, token, origin)).catch(() => {});
  }

  private startNavigation(request: WebResourceRequest): boolean {
    if (this.isStale()) {
      return true;
    }
    this.hasNavigated = this.hasNavigated || request.isMainFrame();
    const isBlocked = this.interceptNavigation(request);
    if (!isBlocked && request.isMainFrame()) {
      // 停止之后马上又打开别的网页：之后的 onLoadFinished 不能算到新的跳转上
      if (this.tab.loadStopped) {
        this.tab.loadStopped = false;
        this.extensions?.abandoned('');
      }
      this.extensions?.starting(request.getRequestUrl());
      this.tab.work.starting(request.getRequestMethod() === 'POST');
    }
    return isBlocked;
  }

  private interceptNavigation(request: WebResourceRequest): boolean {
    if (!request.isMainFrame()) {
      return false;
    }
    const destination = request.getRequestUrl();
    if (!isWebAddress(destination)) {
      // 网页本身打不开这类链接；用户点出来的才询问是否交给其他应用
      if (request.isRequestGesture() && externalAppName(destination)) {
        this.onExternalApp(this.tab, destination);
      }
      return !(this.tab.pendingWindow && destination === 'about:blank');
    }
    const source = this.committedAddress;
    const threat = this.checkThreat(destination);
    if (threat) {
      this.onThreatBlocked(this.tab, destination, threat);
      return true;
    }
    const userBlockedDomain = this.checkUserBlock(destination);
    if (userBlockedDomain) {
      this.onUserBlocked(this.tab, destination, userBlockedDomain);
      return true;
    }
    if (/^http:\/\//i.test(destination) && (this.strictHttp(source) || this.strictHttp(destination))) {
      return this.denySiteNavigation();
    }
    if (request.getRequestMethod() === 'GET' && blockSiteNavigation(source, destination,
      request.isRequestGesture(), request.isRedirect(), this.siteAllows(source, 'popup'))) {
      this.onPopupBlocked(this.tab, source || destination);
      return this.denySiteNavigation();
    }
    this.navigationJavaScript = this.siteAllows(destination, 'javascript');
    try {
      this.tab.controller.enableAdsBlock(this.adRulesEnabled && !this.siteAllows(destination, 'ads'));
    } catch {
      // Advertising filters can be unavailable on some ArkWeb versions.
    }
    return false;
  }
  private denySiteNavigation(): boolean {
    if (this.committedAddress) {
      this.tab.address = this.committedAddress;
    }
    this.tab.progress = 100;
    this.onChanged();
    return true;
  }

  @Prop fullscreen: boolean = false;
  @Prop pageDark: boolean = false;
  @Prop forceDark: boolean = false;
  @Prop @Watch('applyContentProtection') trackingProtection: boolean = true;
  @Prop @Watch('updateAdSlotScan') activePage: boolean = false;
  @Prop @Watch('adBlockingChanged') adBlocking: boolean = false;
  @Prop @Watch('resetAdSlotScan') genericAdSlots: boolean = false;
  @Prop @Watch('resetAdSlotScan') supplementalAdSlots: boolean = false;
  private adScanTimer: number = -1;
  private pendingErrorTimer: number = -1;

  private clearPendingError(): void {
    if (this.pendingErrorTimer !== -1) {
      clearTimeout(this.pendingErrorTimer);
      this.pendingErrorTimer = -1;
    }
  }

  private schedulePageError(message: string, networkCode: number, rejected: boolean, delayMs: number): void {
    this.clearPendingError();
    const version = this.tab.navigationVersion;
    const address = this.tab.address;
    const apply = (): void => {
      this.pendingErrorTimer = -1;
      if (this.tab.navigationVersion !== version || this.tab.address !== address || this.tab.error) {
        return;
      }
      this.tab.networkError = networkCode;
      this.tab.connectionSignal = rejected ? ConnectionSignal.Rejected : ConnectionSignal.Unconfirmed;
      this.tab.error = message;
      this.tab.progress = 100;
      this.onChanged();
    };
    if (delayMs > 0) {
      this.pendingErrorTimer = setTimeout(apply, delayMs);
    } else {
      apply();
    }
  }

  private adBlockingChanged(): void {
    this.applyContentProtection();
    this.updateAdSlotScan();
    if (!this.adBlocking && this.tab.attached && (this.genericAdSlots || this.supplementalAdSlots)) {
      void this.tab.controller.runJavaScript(clearAdSlots).catch(() => {});
    }
  }

  private resetAdSlotScan(): void {
    if (this.tab.attached) {
      void this.tab.controller.runJavaScript(clearAdSlots).catch(() => {});
    }
    this.updateAdSlotScan();
  }

  private updateAdSlotScan(): void {
    this.stopAdSlotScan();
    if (this.activePage && this.adBlocking && this.tab.attached && (this.genericAdSlots || this.supplementalAdSlots)) {
      this.countAdSlots();
      this.adScanTimer = setInterval(() => this.countAdSlots(), 1250);
    }
  }

  private stopAdSlotScan(): void {
    if (this.adScanTimer !== -1) {
      clearInterval(this.adScanTimer);
      this.adScanTimer = -1;
    }
  }

  aboutToDisappear(): void {
    this.extensions?.closed();
    this.stopAdSlotScan();
    this.clearPendingError();
    clearTimeout(this.restoreTimer);
  }

  private countAdSlots(): void {
    if (this.tab.progress < 100 || this.tab.error || !isWebAddress(this.tab.address)) {
      return;
    }
    const version = this.tab.navigationVersion;
    const address = this.tab.address;
    const generic = this.genericAdSlots;
    const supplemental = this.supplementalAdSlots;
    if (!generic && !supplemental) {
      return;
    }
    void this.tab.controller.runJavaScript(scanAdSlots(generic, supplemental)).then(result => {
      if (this.tab.navigationVersion !== version || !this.adBlocking || this.tab.address !== address ||
        this.genericAdSlots !== generic || this.supplementalAdSlots !== supplemental) {
        return;
      }
      const count = Number(result);
      if (Number.isSafeInteger(count) && count > this.tab.adsHidden && count <= 10000) {
        const delta = count - this.tab.adsHidden;
        this.tab.adsHidden = count;
        this.onAdSlotsHidden(this.tab, address, delta);
      }
    }).catch(() => {});
  }

  private applyContentProtection(): void {
    if (!this.tab.attached) {
      return;
    }
    try {
      this.tab.controller.enableIntelligentTrackingPrevention(this.trackingProtection);
    } catch {
      // The device may not support this ArkWeb feature.
    }
    try {
      this.tab.controller.enableAdsBlock(this.adBlocking);
      this.tab.adFilterActive = this.tab.controller.isAdsBlockEnabled();
    } catch {
      this.tab.adFilterActive = false;
      // Keep browsing available on devices without ad filtering support.
    }
  }

  onFullscreenEnter: (tab: BrowserTab, handler: FullScreenExitHandler) => void = () => {};
  onFullscreenExit: (tab: BrowserTab) => void = () => {};
  onFavicon: (tab: BrowserTab, address: string, pixels: image.PixelMap) => void = () => {};
  onAdsBlocked: (tab: BrowserTab, details: AdsBlockedDetails) => void = () => {};
  onAdSlotsHidden: (tab: BrowserTab, address: string, count: number) => void = () => {};
  onLoaded: (tab: BrowserTab) => void = () => {};
  // 可能有内容会丢失的网页多了一个
  onMarked: () => void = () => {};
  onChanged: () => void = () => {};
  onHistoryChanged: (tabId: number, canBack: boolean, canForward: boolean) => void = () => {};
  onScrollPosition: (tab: BrowserTab, y: number) => void = () => {};
  onNavigating: (tab: BrowserTab) => void = () => {};
  onPageGesture: (tab: BrowserTab) => void = () => {};
  private readonly touches: WebTouchTracker = new WebTouchTracker();
  private webX: number = 0;
  private webY: number = 0;
  onLinkMenu: (tab: BrowserTab, url: string, x: number, y: number) => boolean = () => false;
  onFileSelector: (tab: BrowserTab, event: OnShowFileSelectorEvent) => boolean = () => false;
  onMediaAccess: (tab: BrowserTab, request: PermissionRequest) => void = (_, request) => request.deny();
  onLocationAccess: (tab: BrowserTab, event: OnGeolocationShowEvent) => void =
    (_, event) => event.geolocation.invoke(event.origin, false, false);
  onDownloadBegin: (tab: BrowserTab, item: webview.WebDownloadItem) => void = (_, item) => item.cancel();
  onDownloadChange: (item: webview.WebDownloadItem, status: string) => void = () => {};
  private readonly downloadDelegate: webview.WebDownloadDelegate = new webview.WebDownloadDelegate();

  private reportAdsBlocked(details: AdsBlockedDetails): void {
    if (!shouldAcceptAdBlockReport(this.adBlocking, details.url, this.tab.address, this.tab.progress < 100)) {
      return;
    }
    const batch = Array.from(new Set(details.adsBlocked.filter(address => !!address)));
    if (batch.length) {
      const reportUrl = isWebAddress(details.url) ? details.url : this.tab.address;
      this.onAdsBlocked(this.tab, { url: reportUrl, adsBlocked: batch });
    }
  }

  // 没有启用扩展时，网页里什么都不加。脚本和桥的变化从下一个网页开始生效，
  // 现在的网页里有没有输入就不知道了，当作有，保留到换网页为止
  private showScripts(scripts: ScriptItem[], isWatched: boolean): void {
    this.hasExtensionScripts = scripts.length > 0;
    this.documentScripts = isWatched ? [INPUT_SCRIPT].concat(scripts, [UNLOAD_SCRIPT, MEDIA_SCRIPT]) : [];
    if (isWatched === this.isWatching) {
      return;
    }
    this.isWatching = isWatched;
    if (!this.tab.attached || this.isStale()) {
      return;
    }
    this.tab.work.edited();
    if (isWatched) {
      this.watchInput();
    } else {
      this.unwatchInput();
    }
  }

  private unwatchInput(): void {
    try {
      this.tab.controller.deleteJavaScriptRegister(INPUT_BRIDGE);
    } catch {
      // 留着也没有脚本会用它
    }
  }

  private watchInput(): void {
    try {
      this.tab.controller.registerJavaScriptProxy(new InputBridge(
        (): PageWork | undefined => this.isStale() ? undefined : this.tab.work,
        (): void => this.onMarked()), INPUT_BRIDGE, ['edited', 'warned', 'played']);
    } catch {
      // 不知道有没有输入，就当作有
      this.tab.work.unwatched();
    }
  }

  // 恢复被丢弃的网页，网页会重新加载
  private restore(): void {
    const state = this.tab.savedState;
    this.tab.savedState = undefined;
    if (!this.tab.isRestoring) {
      return;
    }
    try {
      if (!state) {
        throw new Error('No saved state');
      }
      // 恢复时不一定有 onLoadIntercept，而新网页的握手可能比换网页的通知早到，见 Bridge.ets 的 starting
      this.extensions?.starting(this.tab.address);
      this.tab.work.starting(false);
      this.tab.controller.restoreWebState(state);
      this.restoreTimer = setTimeout((): void => {
        if (!this.hasNavigated && !this.isStale()) {
          this.tab.controller.loadUrl(this.tab.address);
        }
      }, RESTORE_TIMEOUT_MS);
    } catch {
      this.tab.controller.loadUrl(this.tab.address);
    }
  }

  private registerDownloads(): void {
    this.downloadDelegate.onBeforeDownload(item => {
      this.extensions?.abandoned(item.getUrl());
      this.onDownloadBegin(this.tab, item);
    });
    this.downloadDelegate.onDownloadUpdated(item => this.onDownloadChange(item, 'active'));
    this.downloadDelegate.onDownloadFinish(item => this.onDownloadChange(item, 'done'));
    this.downloadDelegate.onDownloadFailed(item => this.onDownloadChange(item, 'failed'));
    this.tab.controller.setDownloadDelegate(this.downloadDelegate);
  }

  // 系统把刷新和后退都报告成已有的一项，但只有刷新时位置不变（模拟器上确认过）。
  // pushState 和子框架也会改变位置，所以每次都要记下来
  private arrivedBy(type: WebNavigationType, entry: number): Arrival {
    const isSame = entry >= 0 && entry === this.entryIndex;
    this.entryIndex = entry;
    if (type === WebNavigationType.MAIN_FRAME_NEW_ENTRY) {
      return 'new';
    }
    return isSame && type === WebNavigationType.MAIN_FRAME_EXISTING_ENTRY ? 'reloaded' : 'returning';
  }

  private updateNavigation(): void {
    try {
      this.tab.canBack = this.tab.controller.accessBackward();
      this.tab.canForward = this.tab.controller.accessForward();
      const entries = this.tab.controller.getBackForwardEntries();
      this.tab.canBack = this.tab.canBack || entries.currentIndex > 0;
      this.tab.canForward = this.tab.canForward || (entries.currentIndex >= 0 && entries.currentIndex + 1 < entries.size);
    } catch {
      this.tab.canBack = false;
      this.tab.canForward = false;
    }
    this.onHistoryChanged(this.tab.id, this.tab.canBack, this.tab.canForward);
    this.onChanged();
  }

  private isCurrentPage(address: string): boolean {
    try {
      return isWebAddress(address) && this.tab.controller.getUrl() === address;
    } catch {
      return false;
    }
  }

  private updateConnection(): void {
    try {
      const level = this.tab.controller.getSecurityLevel();
      if (level === webview.SecurityLevel.SECURE) {
        this.tab.connectionSignal = ConnectionSignal.Verified;
      } else if (level === webview.SecurityLevel.WARNING) {
        this.tab.connectionSignal = ConnectionSignal.Warning;
      } else if (level === webview.SecurityLevel.DANGEROUS) {
        this.tab.connectionSignal = ConnectionSignal.Rejected;
      } else {
        this.tab.connectionSignal = ConnectionSignal.Unconfirmed;
      }
    } catch {
      this.tab.connectionSignal = ConnectionSignal.Unconfirmed;
    }
    this.tab.certificateExcepted = !this.tab.privateMode && certificateExceptions.covers(this.tab.address);
    if (this.tab.certificateExcepted) {
      this.tab.connectionSignal = ConnectionSignal.Rejected;
    }
  }

  // 引擎按主机记住放行过的证书，之后不再询问；清掉它，每次都由 certificateExceptions 决定
  private forgetEngineCertificates(): void {
    try {
      this.tab.controller.clearSslCache();
    } catch (error) {
      console.error('Starreach clearSslCache: ' + JSON.stringify(error));
    }
  }

  private trackTouch(event: TouchEvent): void {
    const point = event.changedTouches[0];
    if (!point || event.type === TouchType.Cancel || event.touches.length > 1) {
      this.touches.cancel();
      return;
    }
    if (event.type === TouchType.Down) {
      this.touches.start(point.screenX, point.screenY, Date.now());
    } else if (event.type === TouchType.Move) {
      this.touches.move(point.screenX, point.screenY);
    } else if (event.type === TouchType.Up) {
      const gesture = this.touches.finish(point.screenX, point.screenY, Date.now());
      if (gesture === 'tap') {
        const controller = this.tab.controller;
        const address = this.tab.address;
        setTimeout(() => {
          try {
            if (this.tab.controller === controller && this.tab.address === address &&
              controller.getLastHitTest().type === webview.WebHitTestType.Unknown) {
              this.onPageGesture(this.tab);
            }
          } catch {
            // The target can disappear during a navigation.
          }
        }, 30);
      }
    }
  }

  private handleMediaAccess(request: PermissionRequest): void {
    this.onMediaAccess(this.tab, request);
  }

  build() {
    Web({ src: this.tab.pendingWindow || this.tab.isRestoring ? '' : this.tab.source, controller: this.tab.controller, incognitoMode: this.tab.privateMode, renderMode: RenderMode.ASYNC_RENDER })
      // 自动填充按钮按这个控件的位置换算
      .id('web_' + this.tab.id)
      .width('100%')
      .height('100%')
      .expandSafeArea([SafeAreaType.SYSTEM], this.fullscreen ?
        [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END] : [SafeAreaEdge.BOTTOM])
      .darkMode(this.pageDark ? WebDarkMode.On : WebDarkMode.Off)
      .forceDarkAccess(this.pageDark && this.forceDark)
      .zoomAccess(true)
      .forceEnableZoom(true)
      .enableAutoFill(this.passwordMode === 'system' && !this.tab.privateMode &&
        !this.tab.certificateExcepted && !certificateExceptions.covers(this.tab.address))
      .javaScriptProxy({ object: this.passwordBridge, name: PASSWORD_BRIDGE, methodList: ['submit', 'field'], controller: this.tab.controller })
      .runJavaScriptOnDocumentStart(this.documentScripts)
      // 滚动条会盖住网页右边约 28 像素，扩展的悬浮按钮在那里点不到
      .verticalScrollBarAccess(!this.hasExtensionScripts)
      .javaScriptAccess(this.javaScriptEnabled && this.navigationJavaScript)
      .domStorageAccess(true)
      .geolocationAccess(true)
      .cacheMode(CacheMode.Default)
      .fileAccess(false)
      .mixedMode(MixedMode.None)
      .multiWindowAccess(true)
      .allowWindowOpenMethod(true)
      .onWindowNew(event => this.onNewWindow(this.tab, event, this.committedAddress))
      .onWindowExit(() => { if (this.tab.pendingWindow) { this.onWindowExit(this.tab); } })
      .onControllerAttached(() => {
        if (this.isStale()) {
          return;
        }
        this.tab.attached = true;
        this.applyContentProtection();
        this.updateAdSlotScan();
        this.registerDownloads();
        this.extensions?.attached(this.tab.controller);
        if (this.isWatching) {
          this.watchInput();
        }
        this.restore();
      })
      .onAudioStateChanged((event: OnAudioStateChangedEvent): void => {
        if (!this.isStale()) {
          this.tab.work.sound(event.playing);
        }
      })
      .onLoadIntercept((event: OnLoadInterceptEvent): boolean => this.startNavigation(event.data))
      // 网页的每个请求都会调用，没有扩展时马上返回。不能只在需要时用 attributeModifier 装上：
      // 那样装的回调能收到请求，但应答的响应头会丢失（模拟器上确认过）。
      // 正式版没有扩展，传入 undefined 时系统不装回调，请求不用经过这里
      .onInterceptRequest((BuildProfile.DEBUG ? (event: OnInterceptRequestEvent): WebResourceResponse | null =>
        this.extensions?.intercept(event.request) ?? null : undefined) as
        Callback<OnInterceptRequestEvent, WebResourceResponse>)
      .onAreaChange((_, area) => {
        this.webX = Number(area.globalPosition.x);
        this.webY = Number(area.globalPosition.y);
      })
      .onContextMenuShow((event: OnContextMenuShowEvent): boolean => {
        const address = event.param.getLinkUrl();
        const context = this.getUIContext();
        const x = this.webX + context.px2vp(Math.max(0, event.param.x()));
        const y = this.webY + context.px2vp(Math.max(0, event.param.y()));
        if (!address || !isWebAddress(address) || !this.onLinkMenu(this.tab, address, x, y)) {
          return false;
        }
        event.result.closeContextMenu();
        return true;
      })
      .onTouch((event: TouchEvent) => this.trackTouch(event))
      .onScroll((event: OnScrollEvent): void => this.onScrollPosition(this.tab, event.yOffset))
      .onFullScreenEnter(event => this.onFullscreenEnter(this.tab, event.handler))
      .onFullScreenExit(() => this.onFullscreenExit(this.tab))
      .onPageBegin((event: OnPageBeginEvent): void => {
        if (this.isStale()) {
          return;
        }
        this.hasNavigated = true;
        this.beganAddress = event.url;
        this.clearPendingError();
        this.tab.navigationVersion++;
        this.tab.adReportReady = false;
        this.tab.adsBlocked = 0;
        this.tab.adsHidden = 0;
        if (isWebAddress(event.url)) {
          this.tab.address = event.url;
          this.tab.title = event.url;
        }
        this.tab.error = '';
        this.tab.networkError = 0;
        this.tab.connectionSignal = ConnectionSignal.Unconfirmed;
        this.tab.rendererExited = false;
        this.tab.loadStopped = false;
        this.tab.progress = 0;
        this.onPasswordField(this.tab.id, undefined);
        this.onNavigating(this.tab);
        this.updateNavigation();
      })
      .onProgressChange((event: OnProgressChangeEvent): void => {
        if (this.isStale()) {
          return;
        }
        this.tab.progress = mergeLoadProgress(this.tab.progress, event.newProgress);
        this.onChanged();
      })
      .onPageVisible(() => {
        if (!this.isStale()) {
          this.updateNavigation();
        }
      })
      .onRefreshAccessedHistory(() => {
        if (!this.isStale()) {
          this.updateNavigation();
        }
      })
      .onLoadFinished((event: OnLoadFinishedEvent): void => {
        if (this.isStale()) {
          return;
        }
        if (this.tab.loadStopped) {
          // 只认用户点的停止：换成另一个跳转和 pushState 时也有这个通知，204 因此分辨不出来
          this.extensions?.abandoned('');
        }
        if (this.isCurrentPage(event.url)) {
          this.clearPendingError();
          this.tab.progress = 100;
          this.onChanged();
        }
      })
      .onPageEnd((event: OnPageEndEvent): void => {
        if (this.isStale()) {
          return;
        }
        this.forgetEngineCertificates();
        if (this.tab.error) {
          this.tab.progress = 100;
        } else if (this.isCurrentPage(event.url)) {
          this.clearPendingError();
          this.tab.adReportReady = true;
          this.tab.progress = 100;
          this.tab.address = event.url;
          try {
            this.tab.title = this.tab.controller.getTitle() || event.url;
          } catch {
            this.tab.title = event.url;
          }
          this.updateConnection();
          this.onLoaded(this.tab);
          this.injectPasswordScript(event.url);
          if (this.adBlocking && this.activePage) {
            this.countAdSlots();
          }
        } else if (event.url === this.beganAddress) {
          // 网页在加载时已经用 pushState 换了地址，但这里报告的仍是开始时的地址
          this.tab.adReportReady = true;
          this.onChanged();
        }
        this.updateNavigation();
      })
      .onNavigationEntryCommitted((event: LoadCommittedDetails): void => {
        if (this.isStale()) {
          return;
        }
        let entry = -1;
        let size = 0;
        try {
          const entries = this.tab.controller.getBackForwardEntries();
          entry = entries.currentIndex;
          size = entries.size;
        } catch {
          // 不知道位置，当作后退
        }
        const arrival = this.arrivedBy(event.navigationType, entry);
        if (event.isMainFrame && !event.isSameDocument) {
          this.extensions?.navigated(event.url);
          this.hasNavigated = true;
          // 网页脚本关闭，或没有启用扩展时，看不到有没有输入
          this.tab.work.committed(arrival, this.javaScriptEnabled && this.navigationJavaScript && this.isWatching,
            size === 1);
        }
        if (event.isMainFrame) {
          this.updateNavigation();
          this.clearPendingError();
          this.committedAddress = event.url;
        }
        if (event.isMainFrame && event.isSameDocument && !this.tab.error && this.isCurrentPage(event.url)) {
          this.tab.address = event.url;
          this.updateConnection();
          this.onLoaded(this.tab);
        }
      })
      .onFaviconReceived(event => {
        const address = this.isStale() ? '' : this.tab.controller.getUrl();
        if (address === this.tab.address && isWebAddress(address)) {
          this.onFavicon(this.tab, address, event.favicon);
        } else {
          void event.favicon.release().catch(() => {});
        }
      })
      .onTitleReceive((event: OnTitleReceiveEvent): void => {
        if (this.isStale()) {
          return;
        }
        this.tab.title = event.title || this.tab.address;
        this.onChanged();
      })
      .onErrorReceive((event: OnErrorReceiveEvent): void => {
        if (event.request.isMainFrame() && !isSpeculative(event.request.getRequestHeader())) {
          this.extensions?.abandoned(event.request.getRequestUrl());
        }
        if (this.isStale()) {
          return;
        }
        if (event.request.isMainFrame() && !this.tab.error &&
          shouldDisplayHttpError(true, event.request.getRequestUrl(), this.tab.address, event.request.getRequestHeader())) {
          const code = event.error.getErrorCode();
          const rejected = certificateRejected(code);
          // 同一网址的证书错误，证书回调记下的信息要留着给警告页用
          if (!rejected || this.tab.certificateUrl !== event.request.getRequestUrl()) {
            this.tab.certificateUrl = '';
          }
          const message = rejected ? '连接不安全' : code === -105 ? '找不到网站' : code === -101 ? '连接被重置' :
            (code === -7 || code === -118) ? '连接超时' : code === -106 ? '网络未连接' : '无法打开网页';
          this.schedulePageError(message, code, rejected, transientErrorDelayMs(false, code));
        }
      })
      .onHttpErrorReceive((event: OnHttpErrorReceiveEvent): void => {
        if (this.isStale()) {
          return;
        }
        if (event.request.isMainFrame() && !this.tab.error &&
          shouldDisplayHttpError(true, event.request.getRequestUrl(), this.tab.address, event.request.getRequestHeader())) {
          const status = event.response.getResponseCode();
          if (isChallengeHttpError(status, event.response.getResponseHeader(), event.response.getResponseMimeType())) {
            this.clearPendingError();
            return;
          }
          this.schedulePageError('网站返回错误 ' + status, 0, false, transientErrorDelayMs(true, status));
        }
      })
      .onSslErrorEvent((event: SslErrorEvent): void => {
        if (this.isStale()) {
          event.handler.handleCancel();
          return;
        }
        const chain = event.certChainData;
        const certificate = chain && chain.length > 0 ? chain[0].join(',') : '';
        // 子资源和内嵌框架只跟着用户放行的那个页面走，别的网站引用它时照样拦截
        if (!this.tab.privateMode && (event.isMainFrame || sameSecureOrigin(this.tab.address, event.url)) &&
          certificateExceptions.allows(event.url, event.error, certificate)) {
          event.handler.handleConfirm();
          this.forgetEngineCertificates();
          return;
        }
        event.handler.handleCancel();
        if (event.isMainFrame) {
          // 拿不到证书时不给放行按钮
          this.tab.certificateUrl = certificate && !this.tab.privateMode ? event.url : '';
          this.tab.certificateError = event.error;
          this.tab.certificate = certificate;
          this.tab.connectionSignal = ConnectionSignal.Rejected;
          this.tab.error = '连接不安全';
          this.tab.progress = 100;
          this.onChanged();
        }
      })
      .onRenderExited(() => {
        if (this.isStale()) {
          return;
        }
        this.extensions?.rendererExited();
        this.onPasswordField(this.tab.id, undefined);
        this.stopAdSlotScan();
        this.clearPendingError();
        this.tab.navigationVersion++;
        this.tab.adFilterActive = false;
        this.tab.adsBlocked = 0;
        this.tab.adsHidden = 0;
        this.onFullscreenExit(this.tab);
        this.tab.connectionSignal = ConnectionSignal.Unconfirmed;
        this.tab.rendererExited = true;
        this.tab.attached = false;
        this.tab.canBack = false;
        this.tab.canForward = false;
        this.tab.error = '网页暂不可用';
        this.tab.progress = 100;
        this.onChanged();
      })
      .onShowFileSelector(event => this.onFileSelector(this.tab, event))
      .onPermissionRequest((event: OnPermissionRequestEvent): void => this.handleMediaAccess(event.request))
      .onAdsBlocked(details => {
        if (!this.isStale()) {
          this.reportAdsBlocked(details);
        }
      })
      .onGeolocationShow((event: OnGeolocationShowEvent): void => this.onLocationAccess(this.tab, event));
  }
}
