import BuildProfile from 'BuildProfile';
import { ExtensionBackground } from './extensions/ExtensionBackground';
import { ExtensionCenter } from './extensions/ExtensionCenter';
import { STORE_HOST } from '../model/extensions/StoreSource';
import { StoreInstallBar } from './extensions/StoreInstallBar';
import { bookmarkFolders, BookmarkFolderChoice, removeBookmarkFolder } from '../model/BookmarkFolders';
import { suggestBookmarks, suggestHistory } from '../model/AddressSuggestions';
import { PasswordEvents, PasswordLayer, FieldAnchor } from './PasswordLayer';
import { needsModeNotice, originOf, PageRef, parseSaveMode, Field } from '../model/PasswordPolicy';
import { PermissionFilterChip } from './PermissionFilterChip';
import { AdRuleLibrary, AdRuleRow } from '../model/AdRuleLibrary';
import { SitePermission, blockSitePopup, filterSitePermissions, findSiteDecision, isCrossSitePopup, siteContentAllowed, upsertSitePermission } from '../model/SitePermissions';
import { fileIo, picker } from '@kit.CoreFileKit';
import { abilityAccessCtrl, common, defaultAppManager, Permissions } from '@kit.AbilityKit';
import { BrowserImages } from '../model/BrowserImages';
import { LoadAction, LoadIndicator } from './LoadIndicator';
import { CompactCheckRow } from './CompactCheckRow';
import { PreferenceChoice } from './PreferenceChoice';
import {
  addUserAgent, bindHostUserAgent, editUserAgent, rebindUserAgent, replaceHostBinding, cleanUserAgent, CustomUserAgent, externalAppName, HostUserAgent, hostUserAgentUpdates,
  normalizeHost, sharesSiteIcon, parseHostUserAgents, parseUserAgentList, removeUserAgent, unbindHost, unbindUserAgent, userAgentFor, withDefaultHost
} from '../model/BrowserCompatibility';
import { certificateExceptions, certificateReason, ConnectionSignal, ConnectionState,
  siteConnection } from '../model/SiteConnection';
import { SiteBadge, connectionStyle } from './SiteBadge';
import { webview } from '@kit.ArkWeb';
import { hidebug } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { ConfigurationConstant } from '@kit.AbilityKit';
import { deviceInfo, pasteboard } from '@kit.BasicServicesKit';
import { url, util } from '@kit.ArkTS';
import { BrowserData, BrowserTab, PageRecord, Shortcut, shortcuts } from '../model/BrowserData';
import { isWebAddress, resolveAddress } from '../model/BrowserPolicy';
import { translationReport, TranslationReport } from '../model/extensions/Builtin';
import { followPage, restoreScript, SentCount, translatePage } from '../model/PageTranslation';
import { requestTranslations } from '../model/TranslationRequest';
import { Palette, dark, light, lightIconFilter } from '../model/Theme';
import { countTabs, ToolbarScroll } from '../model/BrowserChrome';
import { canAddTab, expiredTabIds, newestFirst, nextTabActivation, retainRecentTabs, restoreTabs, serializeTabs, tabExpiryDays } from '../model/TabSession';
import { IDLE_CHECK, LiveTab, MAX_STATE_BYTES, PageWork, TabKeeper, tabLimit } from '../model/TabDiscard';
import { ExtensionRuntime, extensionRuntime } from '../model/extensions/ExtensionRuntimePlatform';
import { glassMenuOptions, settingsGlass } from '../model/ChromeMaterial';
import { GlassAction, GlassSurface, GlassSymbol, GlassToolbar } from './GlassChrome';
import { icons } from '../model/Icons';
import { WebPane } from './WebPane';
import { UserAgentManager } from './UserAgentManager';
import { HostUserAgentEditor, UserAgentChoice } from './HostUserAgentEditor';
import { SafeAreaBackdrop } from './SafeAreaBackdrop';
import { IncognitoHome } from './IncognitoHome';
import { LegalBlock } from '../model/LegalDocument';
import { LegalDocumentView, loadLegalBlocks } from './LegalDocumentView';
import { ThreatLibrary, ThreatRuleRow } from '../model/ThreatLibrary';
import { ThreatMatch } from '../model/ThreatPolicy';
import { sharedExtensions } from '../model/extensions/SharedQueuePlatform';
import { ThreatWarningPage } from './ThreatWarningPage';
import { UserBlockRule, UserBlocklistStore, normalizeBlockDomain } from '../model/UserBlocklist';
import { adBlockSummary, AdBlockKind, AdBlockStatsSnapshot, AdBlockTotals, AdSiteCount, parseAdBlockStats, recordAdBlockEvent, serializeAdBlockStats, siteAdBlockTotal, totalAdBlocks } from '../model/AdBlockStats';

let webEngineReady: boolean = false;
let nativeUserAgent: string = '';

class Destination {
  view: string;
  icon: string;
  title: string;
  constructor(view: string, icon: string, title: string) {
    this.view = view;
    this.icon = icon;
    this.title = title;
  }
}
const WEB_TOOLBAR_HEIGHT = 58;
const WEB_TOOLBAR_MARGIN = 4;

interface ExternalLink {
  tabId: number;
  address: string;
  // 发起请求时的网页地址；页面一变提示就作废
  page: string;
}
const HIDDEN_GLASS_OPACITY = 0.01;
// 首页向上滚：按钮快碰到状态栏时垫一条底色，滚过壁纸后换成页面底色
const HOME_SCROLL_COVER = 8;
const HOME_HERO_COVER = 160;
const HOME_HERO_SHADE = '#0B1B55';
const WEB_CHROME_ANIMATION_MS = 250;
// 译文显示期间，每隔这么久检查一次网页有没有新内容
const TRANSLATION_FOLLOW_MS = 1500;
// 标签页顶部悬浮控件占用的高度，列表用同样的起始偏移让首行不被挡住
const TABS_HEADER_HEIGHT = 60;
// 平板顶部标签行高度，左上角 logo 方块与它等高
const WIDE_TAB_ROW_HEIGHT = 48;

const destinations: Destination[] = [
  new Destination('home', 'home', '首页'), new Destination('tabs', 'tabs', '标签页'),
  new Destination('profile', 'user', '我的')
];

const sitePermissionKinds: string[] = ['location', 'camera', 'microphone', 'sensor', 'upload'];
const siteContentKinds: string[] = ['javascript', 'popup', 'ads', 'insecure'];
const sitePermissionFilters: string[] = ['all', 'allow', 'block', 'ask'];

class BrowserDownload {
  id: string;
  name: string;
  path: string;
  status: string = 'active';
  percent: number = 0;
  constructor(id: string, name: string, path: string) {
    this.id = id;
    this.name = name;
    this.path = path;
  }
}

@Component
export struct Browser {
  registerBack: (handler?: () => boolean) => void = () => {};
  onSignOut: () => void = () => {};
  onRequestProfile: () => void = () => {};
  @Prop accountName: string = '';
  @Prop @Watch('accountAvatarChanged') accountAvatar: string = '';
  @Prop profilePending: boolean = false;
  @State private avatarFailed: boolean = false;
  @State private clearHistory: boolean = false;
  @State private clearCache: boolean = false;
  @State private clearCookies: boolean = false;
  @State private clearSiteStorage: boolean = false;
  @State private clearingData: boolean = false;
  @StorageLink('pendingBrowserLink') @Watch('openPendingBrowserLink') private pendingBrowserLink: string = '';
  @StorageLink('browserForegroundTick') @Watch('refreshDefaultBrowser') private browserForegroundTick: number = 0;
  @State private defaultBrowserStatus: string = '在系统设置中选择';
  @State private legalTitle: string = '';
  @State private legalBlocks: LegalBlock[] = [];
  @StorageLink('browserPreviewTick') @Watch('saveActivePreview') private browserPreviewTick: number = 0;
  @StorageLink('keyboardVisible') private keyboardVisible: boolean = false;
  @StorageLink('systemDark') private systemDark: boolean = false;
  @State private theme: string = 'light';
  @State private engine: string = 'baidu';
  @State private uaProfile: string = 'system';
  @State private customUa: string = '';
  @State private uaDraft: string = '';
  @State private uaTitleDraft: string = '';
  @State private uaList: CustomUserAgent[] = [];
  @State private hostUaList: HostUserAgent[] = [];
  // UA 编辑框正在修改的自定义 UA / 域名；空串表示新增
  private editingUa: string = '';
  private editingHost: string = '';
  @State private externalLink: ExternalLink | undefined = undefined;
  @State private linkAddress: string = '';
  @State private linkMenuX: number = 12;
  @State private linkMenuY: number = 12;
  @State private linkMenuWidth: number = 320;
  @State private linkSelection: boolean = false;
  private viewportWidth: number = 0;
  private viewportHeight: number = 0;
  private viewportX: number = 0;
  private viewportY: number = 0;
  @State private recommendations: boolean = true;
  @State private forceDarkWeb: boolean = false;
  // 平板布局按设备类型判断，不看窗口宽度
  @State private wide: boolean = deviceInfo.deviceType === 'tablet';
  @State private suggestionLeft: number = 0;
  @State private suggestionTop: number = 0;
  @State private suggestionWidth: number = 0;
  @State private screen: string = 'home';
  // 扩展中心的详情页打开时为真，返回键先关它
  @State private extensionDetailOpen: boolean = false;
  // 正在二次确认放行证书错误的网址
  @State private certificateConfirm: string = '';
  @State private extensionSettingsOpen: boolean = false;
  @State private passwordMode: string = 'local';
  // 网页里正聚焦的可填充输入框
  @State private passwordField: FieldAnchor | undefined = undefined;
  @State private passwordsOpen: boolean = false;
  private passwordEvents: PasswordEvents = new PasswordEvents();
  @State private panel: string = '';
  // 标签页 id 与导航版本；换页后自动失效
  @State private translatedPages: string[] = [];
  private translatingPages: string[] = [];
  // 调试版交给扩展翻译：标签页编号 -> 点菜单时的网页
  private readonly translatorPages: Map<number, string> = new Map();
  @State private tabs: BrowserTab[] = [new BrowserTab(1, false)];
  @State private active: number = 1;
  @State private privateList: boolean = false;
  @State private query: string = '';
  @State private tabSearchVisible: boolean = false;
  @State private filter: string = '';
  @State private name: string = '';
  @State private address: string = '';
  @State private folder: string = '';
  @State private history: PageRecord[] = [];
  @State private privateHistory: PageRecord[] = [];
  @State private faviconRevision: number = 0;
  private images?: BrowserImages;
  private normalIconGeneration: number = 0;
  private privateIconGeneration: number = 0;
  private previewTimer: number = -1;
  private deferredRuleTimer: number = -1;
  @State private bookmarks: PageRecord[] = [];
  @State private bookmarkFolder: string = '';
  @State private creatingBookmarkFolder: boolean = false;
  @State private folderName: string = '';
  @State private deleteFolderContents: boolean = false;
  private editingFolderId: string = '';
  @State private folderParent: string = '';
  @State private bookmarkPickerTarget: string = '';
  @State private bookmarkPickerQuery: string = '';
  private editingBookmarkId: string = '';
  private lastBookmarkFolder: string = '';
  @State private sites: Shortcut[] = shortcuts.slice();
  @State private problem: string = '';
  @State private ascending: boolean = false;
  @State private chromeHidden: boolean = false;
  @State private webCanGoBack: boolean = false;
  @State private webCanGoForward: boolean = false;
  @State private fullscreenTab: number = 0;
  private fullscreenHandler?: FullScreenExitHandler;
  private fullscreenWindowQueue: Promise<void> = Promise.resolve();
  private previousOrientation?: window.Orientation;
  private previousFullScreenLayout: boolean = false;
  private readonly previewRequests: Map<number, number> = new Map();
  private previewSequence: number = 0;
  @State private downloads: BrowserDownload[] = [];
  private savingDownload: boolean = false;
  @State private expiryDays: number = 7;
  @State private expiryDraft: string = '';
  @State private editingExpiry: boolean = false;
  private expiryTimer: number = -1;
  @State private askCamera: boolean = true;
  @State private askMicrophone: boolean = true;
  @State private askLocation: boolean = true;
  @State private askSensors: boolean = true;
  @State private allowUploads: boolean = true;
  private sitePermissionPending: boolean = false;
  // 正在询问权限、询问是否保存密码的标签页，0 表示没有
  private askingTab: number = 0;
  private passwordTab: number = 0;
  // 下载的编号 -> 标签页
  private readonly downloadTabs: Map<string, number> = new Map();
  private extensionRuntime?: ExtensionRuntime;
  // 只在扩展启用时生效，见 TabDiscard.ets
  private readonly keeper: TabKeeper = new TabKeeper({
    asking: (): void => this.tabs.forEach((tab: BrowserTab): void => tab.work.asking()),
    limit: (): number => this.liveLimit(),
    isOn: (): boolean => this.extensionRuntime?.isOn() === true,
    tabs: (): LiveTab[] => this.tabs.map((tab: BrowserTab): LiveTab => this.liveTab(tab)),
    active: (): number => this.active,
    isIdle: (id: number): Promise<boolean> => this.isIdle(id),
    discard: (id: number): void => this.discard(id),
    later: (run: () => void, ms: number): (() => void) => {
      const timer = setTimeout(run, ms);
      return (): void => clearTimeout(timer);
    }
  });
  @State private sitePermissions: SitePermission[] = [];
  @State private visiblePermissionRules: SitePermission[] = [];
  @State private permissionKind: string = 'camera';
  @State private permissionFilter: string = 'all';
  @State private newPermissionSite: string = '';
  @State private addingPermissionSite: boolean = false;
  @State private cookiePolicy: string = 'thirdParty';
  @State private trackingProtection: boolean = true;
  @State private adBlocking: boolean = true;
  @State private adRules: AdRuleRow[] = [];
  @State private adRulesBusy: boolean = false;
  @State private adRulesStatus: string = '';
  @State private adRuleControlRevision: number = 0;
  private adRuleLibrary?: AdRuleLibrary;
  @State private threatProtection: boolean = true;
  @State private threatRules: ThreatRuleRow[] = [];
  @State private threatRulesBusy: boolean = false;
  @State private threatRulesStatus: string = '';
  private threatLibrary?: ThreatLibrary;
  @State private userBlockRules: UserBlockRule[] = [];
  @State private newUserBlockDomain: string = '';
  private userBlocklistStore?: UserBlocklistStore;
  private readonly popupBurstTimestamps: Map<string, number[]> = new Map();
  @State private adStatsTotals: AdBlockTotals = new AdBlockTotals();
  @State private adSiteCounts: AdSiteCount[] = [];
  private adStatsUpdatedAt: number = 0;
  private adStatsSaveTimer: number = -1;
  @State private floatingToolbar: boolean = true;
  private readonly toolbarScroll: ToolbarScroll = new ToolbarScroll(10);
  private ignoreChromeScrollUntil: number = 0;
  private readonly returnViews: string[] = [];
  private nextId: number = 2;
  private lastOrdinaryTab: number = 1;
  private lastSession: string = '';
  private data?: BrowserData;

  aboutToAppear(): void {
    this.registerBack(() => {
      if (!this.panel && this.screen === 'home') {
        return false;
      }
      this.back();
      return true;
    });
    const context = this.getUIContext().getHostContext();
    if (!context) {
      return;
    }
    if (BuildProfile.DEBUG) {
      // 等首屏出来再恢复上次中断的扩展安装；在此之前点安装会先触发它
      setTimeout(() => { void sharedExtensions(context as common.UIAbilityContext).recovered(); }, 500);
      this.extensionRuntime = extensionRuntime(context as common.UIAbilityContext);
      this.extensionRuntime.onRunnable = (): void => {
        this.keeper.soon();
        this.releaseTranslations();
      };
      this.extensionRuntime.onTranslation = (tabId: number, state: string): void => this.showTranslation(tabId, state);
    }
    try {
      this.data = new BrowserData(context);
      try { this.images = new BrowserImages(context.filesDir); } catch { /* Browsing can run without thumbnails. */ }
      this.restoreUserAgent();
      if (!this.applyUserAgent(this.uaProfile, this.customUa) && this.uaProfile !== 'system') {
        this.toast('已保存的 UA 暂时无法应用');
      }
      this.restoreHostUserAgents();
      try {
        const saved = JSON.parse(this.data.read('downloads', '[]')) as BrowserDownload[];
        this.downloads = saved.filter(item => item.status === 'done' &&
          item.path.startsWith(context.filesDir + '/Download/星域/') && this.downloadExists(item.path));
      } catch {
        this.downloads = [];
      }
      this.askCamera = this.data.read('site_camera_ask', 'true') === 'true';
      this.askMicrophone = this.data.read('site_microphone_ask', 'true') === 'true';
      this.askLocation = this.data.read('site_location_ask', 'true') === 'true';
      this.askSensors = this.data.read('site_sensor_ask', 'true') === 'true';
      this.allowUploads = this.data.read('site_upload_allow', 'true') === 'true';
      try {
        const saved = JSON.parse(this.data.read('site_permission_rules', '[]')) as SitePermission[];
        this.sitePermissions = saved.filter(rule => rule && (siteContentKinds.includes(rule.kind) ? this.contentOrigin(rule.origin) : this.secureOrigin(rule.origin)) === rule.origin &&
          !!rule.origin && (sitePermissionKinds.includes(rule.kind) || siteContentKinds.includes(rule.kind)) &&
          ['ask', 'allow', 'block'].includes(rule.decision));
      } catch {
        this.sitePermissions = [];
      }
      this.trackingProtection = this.data.read('tracking_protection', 'true') === 'true';
      this.threatProtection = this.data.read('threat_protection', 'true') === 'true';
      try {
        this.threatLibrary = new ThreatLibrary(context);
        this.threatRules = this.threatLibrary.rows();
      } catch {
        this.threatRulesStatus = '本地安全规则暂时无法加载';
      }
      try {
        this.userBlocklistStore = new UserBlocklistStore(context);
        this.userBlockRules = this.userBlocklistStore.rules();
      } catch {
        this.userBlockRules = [];
      }
      this.adBlocking = this.data.read('ad_blocking', 'true') === 'true';
      try {
        const restoredStats = parseAdBlockStats(this.data.read('ad_block_stats', ''));
        this.adStatsTotals = restoredStats.totals;
        this.adSiteCounts = restoredStats.sites;
        this.adStatsUpdatedAt = restoredStats.updatedAt;
      } catch {
        this.adStatsTotals = new AdBlockTotals();
        this.adSiteCounts = [];
        this.adStatsUpdatedAt = 0;
      }
      try {
        this.adRuleLibrary = new AdRuleLibrary(context);
        this.adRules = this.adRuleLibrary.rows();
        // Applied asynchronously right after first frame to avoid blocking cold launch.
      } catch {
        this.adRulesStatus = '本地规则暂时无法加载';
      }
      this.expiryDays = tabExpiryDays(this.data.read('tab_expiry_days', '7')) ?? 7;
      const policy = this.data.read('cookie_policy', 'thirdParty');
      this.cookiePolicy = policy === 'all' || policy === 'none' ? policy : 'thirdParty';
      if (!this.applyCookiePolicy(this.cookiePolicy)) {
        this.toast('无法应用 Cookie 设置');
      }
      this.restoreSession();
      this.expiryTimer = setInterval(() => this.expireTabs(this.active), 60_000);
      this.floatingToolbar = this.data.read('toolbar_mode',
        this.data.read('immersive', 'true') === 'false' ? 'fixed' : 'floating') !== 'fixed';
      this.theme = this.data.read('theme', 'light');
      this.engine = this.data.read('engine', 'baidu');
      this.recommendations = this.data.read('recommendations', 'true') === 'true';
      this.forceDarkWeb = this.data.read('force_dark_web', 'false') === 'true';
      this.history = JSON.parse(this.data.read('history', '[]')) as PageRecord[];
      this.privateHistory = JSON.parse(this.data.read('private_history', '[]')) as PageRecord[];
      this.bookmarks = JSON.parse(this.data.read('bookmarks', '[]')) as PageRecord[];
      this.lastBookmarkFolder = this.data.read('last_bookmark_folder', '');
      this.sites = JSON.parse(this.data.read('sites', JSON.stringify(shortcuts))) as Shortcut[];
      this.loadPasswordMode();
      this.applyTheme(this.theme);
      this.openPendingBrowserLink();
      setTimeout(() => this.showModeNotice(), 500);
      this.refreshDefaultBrowser();
      this.deferredRuleTimer = setTimeout(() => {
        this.deferredRuleTimer = -1;
        if (this.adBlocking && this.adRuleLibrary) {
          try {
            this.adRuleLibrary.apply();
            this.adRules = this.adRuleLibrary.rows();
          } catch {
            this.adRulesStatus = '本地规则暂时无法加载';
          }
        }
        if (this.threatLibrary) {
          const tab = this.selected();
          const priorityUrl = tab && tab.address ? tab.address : '';
          void this.threatLibrary.loadCachedAsync(priorityUrl).then(match => {
            this.threatRules = this.threatLibrary?.rows() ?? [];
            if (match && this.threatProtection && tab && tab.address === priorityUrl && !tab.blockedThreatUrl) {
              this.applyThreatBlock(tab, priorityUrl, match);
              this.changed();
            }
          }).catch(() => {});
        }
      }, 80);
    } catch {
      this.toast('无法读取本地浏览数据');
    }
  }

  aboutToDisappear(): void {
    if (this.extensionRuntime) {
      this.extensionRuntime.onRunnable = (): void => {};
      this.extensionRuntime.onTranslation = (): void => {};
    }
    this.keeper.stop();
    this.exitWebFullscreen();
    this.registerBack();
    clearInterval(this.expiryTimer);
    clearTimeout(this.previewTimer);
    clearTimeout(this.deferredRuleTimer);
    this.flushAdStatsSave();
    this.previewRequests.clear();
  }

  private openPendingBrowserLink(): void {
    const address = this.pendingBrowserLink;
    if (!this.data || !isWebAddress(address)) {
      return;
    }
    this.pendingBrowserLink = '';
    this.createTab(false);
    this.go(address);
  }

  private refreshDefaultBrowser(): void {
    void defaultAppManager.isDefaultApplication(defaultAppManager.ApplicationType.BROWSER)
      .then(value => { this.defaultBrowserStatus = value ? '已设为默认' : '未设为默认'; })
      .catch(() => { this.defaultBrowserStatus = '在系统设置中选择'; });
  }

  private openDefaultBrowserSettings(): void {
    this.choose('defaultBrowser');
    this.refreshDefaultBrowser();
  }

  private launchSystemSettings(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context) {
      return;
    }
    void context.startAbility({
      bundleName: 'com.huawei.hmos.settings',
      abilityName: 'com.huawei.hmos.settings.MainAbility',
      uri: 'application_and_service_settings'
    }).catch(() => {
      void context.startAbility({
        bundleName: 'com.huawei.hmos.settings',
        abilityName: 'com.huawei.hmos.settings.MainAbility'
      }).catch(() => this.toast('请在设置 > 应用和元服务 > 浏览器 > 默认浏览器中设置'));
    });
  }

  private applyTheme(value: string): void {
    this.theme = value;
    const context = this.getUIContext().getHostContext();
    context?.getApplicationContext().setColorMode(value === 'auto' ?
      ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET :
      value === 'dark' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK :
      ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
  }

  private palette(): Palette {
    return this.theme === 'dark' || (this.theme === 'auto' && this.systemDark) ? dark : light;
  }

  private selected(): BrowserTab {
    return this.tabs.find(tab => tab.id === this.active) ?? this.tabs[0];
  }

  // 直接问内核当前地址。站内跳转提交后 WebPane 也会更新 tab.address，问不到时用它
  private pageAddress(): string {
    const tab = this.selected();
    try {
      return tab.controller.getUrl();
    } catch {
      return tab.address;
    }
  }

  private toast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message });
  }

  private loadPasswordMode(): void {
    this.passwordMode = parseSaveMode(this.data?.read('password_save_mode', '') ?? '');
  }

  // 启动完成后再提示；出错也不能影响启动
  private showModeNotice(): void {
    try {
      const saved = this.data?.read('password_save_mode', '') ?? '';
      const answer = (mode: string) => {
        if (mode) {
          this.setPasswordMode(mode);
        }
        this.save('password_mode_notice', 'shown');
      };
      const hasOldData = this.history.length + this.bookmarks.length > 0;
      if (!needsModeNotice(saved, this.data?.read('password_mode_notice', '') ?? '', hasOldData)) {
        answer('');
        return;
      }
      this.getUIContext().showAlertDialog({
        title: '密码改为本地保存',
        message: '星域现在默认把网站密码加密保存在本机。之前保存在系统密码保险箱里的密码不会迁移，如需继续使用请改选系统密码保险箱。',
        autoCancel: false,
        primaryButton: { value: '使用系统密码保险箱', action: () => answer('system') },
        secondaryButton: { value: '知道了', action: () => answer('local') }
      });
    } catch (error) {
      console.error('password notice failed');
    }
  }

  private setPasswordMode(mode: string): void {
    this.passwordMode = parseSaveMode(mode);
    this.save('password_save_mode', this.passwordMode);
  }

  private passwordNeverList(): string[] {
    try {
      return JSON.parse(this.data?.read('password_never', '[]') ?? '[]') as string[];
    } catch {
      return [];
    }
  }

  private setPasswordField(tabId: number, field: Field | undefined): void {
    if (field && tabId !== this.active) return;
    if (field) {
      this.passwordField = new FieldAnchor(tabId, field);
    } else if (this.passwordField?.tabId === tabId) {
      this.passwordField = undefined;
    }
  }

  private passwordPage(): PageRef {
    if (this.screen !== 'web') {
      return { tabId: 0, origin: '', version: 0 };
    }
    const tab = this.selected();
    return { tabId: tab.id, origin: originOf(tab.address), version: tab.navigationVersion };
  }

  private async fillPassword(tabId: number, script: string): Promise<string> {
    const tab = this.tabs.find(item => item.id === tabId);
    if (!tab?.attached) {
      return 'no_field';
    }
    // 填进去的内容还没有提交
    tab.work.edited();
    return tab.controller.runJavaScript(script);
  }

  private save(key: string, value: string): void {
    try {
      this.data?.write(key, value).catch(() => this.toast('无法保存本地浏览数据'));
    } catch {
      this.toast('无法保存本地浏览数据');
    }
  }

  private restoreUserAgent(): void {
    try {
      const stored = JSON.parse(this.data?.read('user_agent', '["system",""]') ?? '["system",""]') as string[];
      this.uaProfile = stored[0] || 'system';
      this.customUa = cleanUserAgent(stored[1] || '');
    } catch {
      this.uaProfile = 'system';
      this.customUa = '';
    }
    this.uaList = parseUserAgentList(this.data?.read('user_agent_list', '') ?? '', this.customUa);
  }

  private applyUserAgent(profile: string, custom: string): boolean {
    try {
      if (!webEngineReady) {
        webview.WebviewController.initializeWebEngine();
        webEngineReady = true;
      }
      if (!nativeUserAgent) {
        nativeUserAgent = webview.WebviewController.getDefaultUserAgent();
      }
      if (!nativeUserAgent) {
        return false;
      }
      webview.WebviewController.setAppCustomUserAgent(userAgentFor(profile, custom, nativeUserAgent));
      return true;
    } catch {
      return false;
    }
  }

  private selectUserAgent(profile: string, ua: string = ''): boolean {
    const custom = profile === 'custom' ? cleanUserAgent(ua) : this.customUa;
    if (profile === 'custom' && !custom) {
      this.problem = '请输入 1–512 个可打印 ASCII 字符的 UA';
      return false;
    }
    if (!this.applyUserAgent(profile, custom)) {
      this.toast('当前无法应用此 UA');
      return false;
    }
    this.uaProfile = profile;
    this.customUa = custom;
    this.save('user_agent', JSON.stringify([profile, custom]));
    this.panel = '';
    this.toast('UA 已更新，已打开的网页可刷新');
    return true;
  }

  private restoreHostUserAgents(): void {
    const list = parseHostUserAgents(this.data?.read('user_agent_hosts', '[]') ?? '[]');
    if (!this.applyHostUserAgents([], list) && list.length > 0) {
      this.toast('按域名设置的 UA 暂时无法应用');
    }
    this.hostUaList = list;
  }

  private applyHostUserAgents(previous: HostUserAgent[], next: HostUserAgent[]): boolean {
    try {
      // 启动时先应用过默认 UA，这里的内核和原始 UA 已经就绪
      if (!nativeUserAgent) {
        return false;
      }
      const before = BuildProfile.DEBUG ? withDefaultHost(previous, STORE_HOST) : previous;
      const after = BuildProfile.DEBUG ? withDefaultHost(next, STORE_HOST) : next;
      for (const item of hostUserAgentUpdates(before, after, nativeUserAgent)) {
        webview.WebviewController.setUserAgentForHosts(item.ua, item.hosts);
      }
      return true;
    } catch {
      return false;
    }
  }

  private saveHostUserAgents(next: HostUserAgent[]): HostUserAgent[] | undefined {
    if (!this.applyHostUserAgents(this.hostUaList, next)) {
      this.toast('当前无法应用此 UA');
      return undefined;
    }
    const removed = this.hostUaList.filter(item => !next.some(other => other.host === item.host));
    this.hostUaList = next;
    this.save('user_agent_hosts', JSON.stringify(next));
    if (this.images) {
      for (const item of removed) {
        this.images.remove(this.images.hostIconName(item.host));
      }
    }
    this.adoptHostIcons(this.screen === 'web' && !this.selected().privateMode ? this.selected().address : '');
    this.faviconRevision++;
    this.toast('已保存，刷新网页后生效');
    return next;
  }

  private bindHost(host: string, choice: UserAgentChoice): HostUserAgent[] | undefined {
    const next = this.editingHost ?
      replaceHostBinding(this.hostUaList, this.editingHost, host, choice.profile, choice.ua) :
      bindHostUserAgent(this.hostUaList, host, choice.profile, choice.ua);
    return next === this.hostUaList ? undefined : this.saveHostUserAgents(next);
  }

  private userAgentChoices(): UserAgentChoice[] {
    const presets: UserAgentChoice[] = [
      { profile: 'system', ua: '', label: 'ArkWeb 默认' },
      { profile: 'chrome', ua: '', label: 'Chrome 手机版' },
      { profile: 'edge', ua: '', label: 'Edge 手机版' }
    ];
    return presets.concat(this.uaList.map((item): UserAgentChoice => {
      return { profile: 'custom', ua: item.ua, label: item.title };
    }));
  }

  private addCustomUa(): boolean {
    const ua = cleanUserAgent(this.uaDraft);
    if (!ua) {
      this.problem = '请输入 1–512 个可打印 ASCII 字符的 UA';
      return false;
    }
    const next = addUserAgent(this.uaList, this.uaTitleDraft, ua);
    if (next === this.uaList) {
      this.problem = '自定义 UA 已达上限，请先删除不用的';
      return false;
    }
    if (!this.selectUserAgent('custom', ua)) {
      return false;
    }
    this.uaList = next;
    this.save('user_agent_list', JSON.stringify(next));
    return true;
  }

  private saveCustomUa(): boolean {
    const previous = this.editingUa;
    const ua = cleanUserAgent(this.uaDraft);
    const next = editUserAgent(this.uaList, previous, this.uaTitleDraft, ua);
    if (next === this.uaList) {
      this.problem = ua ? '已经有相同内容的自定义 UA' : '请输入 1–512 个可打印 ASCII 字符的 UA';
      return false;
    }
    if (ua !== previous) {
      // 正在使用或绑定到网站的，跟着换成新内容；两步都成功才算数
      const before = this.hostUaList;
      const bindings = rebindUserAgent(before, previous, ua);
      const rebound = bindings.some((item, index) => item !== before[index]);
      if (rebound && !this.saveHostUserAgents(bindings)) {
        return false;
      }
      if (this.uaProfile === 'custom' && this.customUa === previous && !this.selectUserAgent('custom', ua)) {
        if (rebound) {
          this.saveHostUserAgents(before);
        }
        return false;
      }
    }
    this.uaList = next;
    this.save('user_agent_list', JSON.stringify(next));
    return true;
  }

  private removeCustomUa(ua: string): void {
    // 删掉正在使用的那一项时，先把引擎切回默认 UA
    if (this.uaProfile === 'custom' && this.customUa === ua && !this.selectUserAgent('system')) {
      return;
    }
    const bindings = unbindUserAgent(this.hostUaList, ua);
    if (bindings.length !== this.hostUaList.length && !this.saveHostUserAgents(bindings)) {
      return;
    }
    this.uaList = removeUserAgent(this.uaList, ua);
    this.save('user_agent_list', JSON.stringify(this.uaList));
    this.panel = '';
    this.toast('已删除自定义 UA');
  }

  private userAgentLabel(): string {
    if (this.uaProfile === 'custom') {
      return this.uaList.find(item => item.ua === this.customUa)?.title ?? '自定义 UA';
    }
    return this.uaProfile === 'chrome' ? 'Chrome 手机版' : this.uaProfile === 'edge' ? 'Edge 手机版' : 'ArkWeb 默认';
  }

  private showUserAgent(): void {
    this.problem = '';
    this.panel = 'userAgent';
  }

  private showLinkMenu(tab: BrowserTab, address: string, x: number, y: number): boolean {
    if (this.active !== tab.id || this.screen !== 'web' || this.panel) {
      return false;
    }
    this.linkAddress = address;
    this.linkSelection = false;
    this.linkMenuWidth = Math.min(360, Math.max(0, this.viewportWidth - 24));
    this.linkMenuX = Math.max(12, Math.min(x - this.viewportX, this.viewportWidth - this.linkMenuWidth - 12));
    const anchor = y - this.viewportY;
    this.linkMenuY = Math.max(12, anchor + 224 <= this.viewportHeight ? anchor :
      Math.min(anchor - 212, this.viewportHeight - 224));
    this.panel = 'link';
    return true;
  }

  private openLinkInNewTab(background: boolean = false): void {
    const address = this.linkAddress;
    if (!isWebAddress(address)) {
      this.panel = '';
      return;
    }
    const tab = new BrowserTab(this.nextId++, this.selected().privateMode);
    tab.address = address;
    tab.title = address;
    this.addTab(tab);
    if (background && this.tabs.some(item => item.id === this.active)) {
      this.panel = '';
      this.persistSession();
    } else {
      this.activate(tab);
    }
  }

  // 扩展要求打开网页，地址为空时是新标签页。返回标签页的编号，-1 表示标签页已满：不能为它关掉用户的标签页
  private openExtensionTab(address: string, active: boolean): number {
    const blank = address === '' ? this.tabs.find(item => !item.privateMode && item.address === '') : undefined;
    const tab = blank ?? new BrowserTab(this.nextId++, false);
    if (!blank) {
      tab.address = address;
      tab.title = address === '' ? tab.title : address;
      tab.aboveToolbar = address !== '';
      if (!canAddTab(this.tabs, tab)) {
        return -1;
      }
      this.addTab(tab);
    }
    if (active) {
      this.activate(tab);
    } else {
      this.persistSession();
    }
    return tab.id;
  }

  private recentCrossSitePopups(sourceKey: string, now: number): number {
    const list = (this.popupBurstTimestamps.get(sourceKey) ?? []).filter(time => now - time < 20_000);
    if (list.length) {
      this.popupBurstTimestamps.set(sourceKey, list);
    } else {
      this.popupBurstTimestamps.delete(sourceKey);
    }
    return list.length;
  }

  private recordCrossSitePopup(sourceKey: string, now: number): void {
    const list = (this.popupBurstTimestamps.get(sourceKey) ?? []).filter(time => now - time < 20_000);
    list.push(now);
    this.popupBurstTimestamps.set(sourceKey, list);
  }

  private askExternalApp(tab: BrowserTab, address: string): void {
    if (this.active === tab.id && this.screen === 'web') {
      this.externalLink = { tabId: tab.id, address, page: tab.address };
    }
  }

  private externalLinkVisible(): boolean {
    const tab = this.selected();
    const link = this.externalLink;
    return !!link && link.tabId === this.active && link.page === tab.address && !tab.error && !tab.blockedThreatUrl &&
      this.screen === 'web' && this.fullscreenTab === 0 && !this.panel;
  }

  private externalLinkDetail(): string {
    const link = this.externalLink;
    if (!link) {
      return '';
    }
    const scheme = link.address.slice(0, link.address.indexOf(':') + 1);
    const host = originOf(link.page).replace(/^https?:\/\//, '');
    return externalAppName(link.address) + '（' + scheme + '）' + (host ? ' · 来自 ' + host : '') +
      (this.selected().privateMode ? ' · 将离开无痕模式' : '');
  }

  private openExternalLink(address: string): void {
    this.externalLink = undefined;
    if (!address) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    const failed = () => this.toast('没有可以打开此链接的应用');
    try {
      context?.openLink(address).catch(failed);
    } catch {
      failed();
    }
  }

  private openSiteWindow(source: BrowserTab, event: OnWindowNewEvent, committed: string): void {
    const target = event.targetUrl || 'about:blank';
    if (event.isUserTrigger && externalAppName(target)) {
      event.handler.setWebController(null);
      this.askExternalApp(source, target);
      return;
    }
    if (this.active !== source.id || this.screen !== 'web' ||
      (!isWebAddress(target) && !(event.isUserTrigger && target === 'about:blank'))) {
      event.handler.setWebController(null);
      return;
    }
    const now = Date.now();
    const sourceKey = this.contentOrigin(committed) || committed || ('tab:' + source.id);
    const allowPopups = this.allowSiteContent(committed, 'popup');
    const userBlocked = isWebAddress(target) && !!this.userBlocklistStore?.matchedDomain(target);
    const threatBlocked = isWebAddress(target) && this.threatProtection && !!this.threatLibrary?.match(target);
    const crossSite = isCrossSitePopup(committed, target);
    const recentCount = crossSite ? this.recentCrossSitePopups(sourceKey, now) : 0;
    if (userBlocked || blockSitePopup(committed, target, event.isUserTrigger, allowPopups,
      this.adBlocking && !this.allowSiteContent(committed, 'ads'), threatBlocked, recentCount)) {
      if (crossSite) {
        this.recordCrossSitePopup(sourceKey, now);
      }
      const kind: AdBlockKind = userBlocked ? 'custom' : threatBlocked ? 'threats' : 'popups';
      this.recordBlockStat(source, committed || target, kind, 1);
      event.handler.setWebController(null);
      this.toast(userBlocked ? '已拦截自定义屏蔽域名' : threatBlocked ? '已拦截恶意弹窗' : '已拦截弹出广告窗口');
      return;
    }
    if (crossSite && !allowPopups) {
      this.recordCrossSitePopup(sourceKey, now);
    }
    const tab = new BrowserTab(this.nextId++, source.privateMode);
    tab.address = target;
    tab.title = target;
    tab.source = target;
    tab.pendingWindow = true;
    tab.openerId = source.id;
    try {
      event.handler.setWebController(tab.controller);
    } catch {
      event.handler.setWebController(null);
      return;
    }
    this.addTab(tab);
    this.activate(tab);
  }

  private enterWebFullscreen(tab: BrowserTab, handler: FullScreenExitHandler): void {
    if (this.screen !== 'web' || tab.id !== this.active) {
      handler.exitFullScreen();
      return;
    }
    this.panel = '';
    this.fullscreenHandler = handler;
    this.fullscreenTab = tab.id;
    this.updateFullscreenWindow();
  }

  private finishWebFullscreen(tabId: number): void {
    if (this.fullscreenTab !== tabId) {
      return;
    }
    this.fullscreenHandler = undefined;
    this.fullscreenTab = 0;
    this.resetChrome();
    this.updateFullscreenWindow();
  }

  private exitWebFullscreen(): void {
    const handler = this.fullscreenHandler;
    if (!handler) {
      return;
    }
    const tabId = this.fullscreenTab;
    try {
      handler.exitFullScreen();
    } catch {
      // ArkWeb may already have released the player.
    } finally {
      this.finishWebFullscreen(tabId);
    }
  }

  private updateFullscreenWindow(): void {
    const context = this.getUIContext().getHostContext();
    if (!context) {
      return;
    }
    this.fullscreenWindowQueue = this.fullscreenWindowQueue.then(async () => {
      const main = await window.getLastWindow(context);
      if (this.fullscreenTab !== 0) {
        if (this.previousOrientation === undefined) {
          this.previousOrientation = main.getPreferredOrientation();
          this.previousFullScreenLayout = main.getWindowProperties().isLayoutFullScreen;
        }
        await main.setWindowLayoutFullScreen(true).catch(() => {});
        await main.setWindowSystemBarEnable([]).catch(() => {});
        await main.setPreferredOrientation(window.Orientation.AUTO_ROTATION);
      } else {
        const previousOrientation = this.previousOrientation;
        if (previousOrientation === undefined) {
          return;
        }
        await main.setPreferredOrientation(previousOrientation).catch(() => {});
        await main.setWindowSystemBarEnable(['status', 'navigation']).catch(() => {});
        await main.setWindowLayoutFullScreen(this.previousFullScreenLayout);
        this.previousOrientation = undefined;
      }
    }).catch(() => {});
  }

  private webTopInset(): number {
    if (this.fullscreenTab !== 0 || this.screen !== 'web' || !this.floatingToolbar || (this.keyboardVisible && !this.wide) || (this.chromeHidden && !this.selected().error)) {
      return 0;
    }
    return this.wide ? 116 : 68;
  }

  // 高度不随工具栏的显示变化，网页不会来回跳
  private toolbarInset(tab: BrowserTab): number {
    return tab.aboveToolbar && this.floatingToolbar && !this.wide && !this.keyboardVisible && this.fullscreenTab === 0 ?
      WEB_TOOLBAR_MARGIN + WEB_TOOLBAR_HEIGHT + 8 + this.navInset() : 0;
  }

  private restoreSession(): void {
    this.lastSession = this.data?.read('tab_session', '') ?? '';
    const session = restoreTabs(this.lastSession, isWebAddress);
    if (!session) {
      return;
    }
    this.tabs = session.tabs.map((saved): BrowserTab => {
      const tab = new BrowserTab(saved.id, saved.privateMode === true);
      tab.address = saved.address;
      tab.lastUsedAt = saved.lastUsedAt ?? Date.now();
      tab.title = saved.title;
      tab.preview = saved.preview ?? '';
      tab.previewAddress = tab.address;
      return tab;
    });
    this.nextId = this.tabs.reduce((next, tab) => Math.max(next, tab.id + 1), 2);
    if (!this.tabs.some(tab => !tab.privateMode)) {
      this.tabs = [...this.tabs, new BrowserTab(this.nextId++, false)];
    }
    this.lastOrdinaryTab = session.lastOrdinary ?? this.tabs.find(tab => !tab.privateMode)!.id;
    this.expireTabs(session.selected, false);
    this.images?.prunePreviews(new Set(this.tabs.map(tab => tab.preview)));
    this.activate(this.tabs.find(tab => tab.id === session.selected) ?? this.tabs[0]);
  }

  private persistSession(): Promise<boolean> {
    const ordinary = this.tabs.filter(tab => !tab.privateMode);
    if (!ordinary.some(tab => tab.id === this.lastOrdinaryTab)) {
      this.lastOrdinaryTab = ordinary[0].id;
    }
    const snapshot = serializeTabs(this.tabs, this.active, this.lastOrdinaryTab);
    if (!this.data || snapshot === this.lastSession) {
      return Promise.resolve(this.data !== undefined);
    }
    try {
      this.lastSession = snapshot;
      return this.data.write('tab_session', snapshot).then(() => true).catch(() => {
        this.sessionWriteFailed(snapshot);
        return false;
      });
    } catch {
      this.sessionWriteFailed(snapshot);
      return Promise.resolve(false);
    }
  }

  private sessionWriteFailed(snapshot: string): void {
    if (this.lastSession === snapshot) {
      this.lastSession = '';
    }
    this.toast('无法保存标签页');
  }

  private saveActivePreview(): void {
    this.captureVisibleTab();
  }

  private schedulePreview(): void {
    clearTimeout(this.previewTimer);
    this.previewTimer = setTimeout(() => this.captureVisibleTab(), 440);
  }

  private tabPreviewUri(tab: BrowserTab): string {
    return tab.previewAddress === tab.address ? this.images?.uri(tab.preview) ?? '' : '';
  }

  private captureVisibleTab(): void {
    const images = this.images;
    if (!images || this.screen !== 'web' || this.fullscreenTab !== 0) {
      return;
    }
    const tab = this.selected();
    if (!tab.attached || tab.error || tab.progress < 100) {
      return;
    }
    try {
      const surfaceId = tab.controller.getSurfaceId();
      if (!surfaceId) {
        return;
      }
      const request = ++this.previewSequence;
      const address = tab.address;
      const controller = tab.controller;
      const name = 'preview-' + tab.id + '-' + util.generateRandomUUID() + '.jpg';
      this.previewRequests.set(tab.id, request);
      void image.createPixelMapFromSurface(surfaceId).then(async preview => {
        let retained = false;
        try {
          const size = (await preview.getImageInfo()).size;
          const scale = Math.min(1, 840 / size.width, 1680 / size.height);
          if (scale < 1) {
            await preview.scale(scale, scale);
          }
          await images.write(name, preview, true);
          if (this.previewRequests.get(tab.id) === request && tab.controller === controller && tab.address === address) {
            const previous = tab.preview;
            tab.preview = name;
            tab.previewAddress = address;
            this.changed();
            retained = true;
            if (await this.persistSession()) {
              images.remove(previous);
            }
          }
        } catch {
          // The previously saved snapshot remains available if capture fails.
        } finally {
          if (!retained) {
            images.remove(name);
          }
          void preview.release().catch(() => {});
        }
      }).catch(() => {});
    } catch {
      // ArkWeb may recycle the surface during navigation.
    }
  }

  private releaseTabPreview(id: number): void {
    // 所有移除标签的路径都会经过这里
    this.passwordEvents.tabClosed(id);
    this.setPasswordField(id, undefined);
    this.previewRequests.delete(id);
    this.images?.remove(this.tabs.find(tab => tab.id === id)?.preview ?? '');
  }

  private addTab(tab: BrowserTab): void {
    this.trimTabs([...this.tabs, tab]);
  }

  private trimTabs(candidates: BrowserTab[], selected: number = 0): void {
    const retained = retainRecentTabs(candidates, selected);
    this.tabs.filter(item => !retained.some(kept => kept.id === item.id))
      .forEach(item => this.releaseTabPreview(item.id));
    this.tabs = retained;
  }

  private startDownload(tab: BrowserTab, item: webview.WebDownloadItem): void {
    const context = this.getUIContext().getHostContext();
    if (!context || this.active !== tab.id || this.screen !== 'web') {
      item.cancel();
      return;
    }
    const suggested = item.getSuggestedFileName().replace(/[\/\\\x00-\x1f\x7f]/g, '_').trim().slice(0, 75);
    const name = !suggested || suggested === '.' || suggested === '..' ? '下载文件' : suggested;
    const directory = context.filesDir + '/Download/星域/' + util.generateRandomUUID();
    const record = new BrowserDownload(item.getGuid(), name, directory + '/' + name);
    try {
      fileIo.mkdirSync(directory, true);
      this.downloads = [record, ...this.downloads];
      this.downloadTabs.set(record.id, tab.id);
      item.start(record.path);
      this.toast('已开始下载');
    } catch {
      record.status = 'failed';
      this.downloadTabs.delete(record.id);
      this.downloads = [record, ...this.downloads.filter(download => download.id !== record.id)];
      item.cancel();
      this.toast('无法开始下载');
    }
  }

  private downloadExists(path: string): boolean {
    try {
      return fileIo.statSync(path).isFile();
    } catch {
      return false;
    }
  }

  private updateDownload(item: webview.WebDownloadItem, status: string): void {
    const record = this.downloads.find(download => download.id === item.getGuid());
    if (!record || record.status !== 'active') {
      return;
    }
    record.status = status === 'done' && !this.downloadExists(record.path) ? 'failed' : status;
    record.percent = Math.max(0, Math.min(100, item.getPercentComplete()));
    this.downloads = this.downloads.slice();
    if (record.status !== 'active') {
      this.downloadTabs.delete(record.id);
    }
    if (record.status === 'done') {
      this.save('downloads', JSON.stringify(this.downloads.filter(download => download.status === 'done')));
      this.toast('下载完成，可在下载管理中保存到文件');
    } else if (record.status === 'failed') {
      try { fileIo.rmdirSync(record.path.substring(0, record.path.lastIndexOf('/'))); } catch { }
      this.toast('下载失败');
    }
  }

  private async exportDownload(record: BrowserDownload): Promise<void> {
    const context = this.getUIContext().getHostContext();
    if (!context || this.savingDownload || record.status !== 'done') {
      return;
    }
    this.savingDownload = true;
    try {
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [record.name];
      const uris = await new picker.DocumentViewPicker(context).save(options);
      if (!uris.length) {
        return;
      }
      const destination = await fileIo.open(uris[0], fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try {
        await fileIo.copyFile(record.path, destination.fd);
      } finally {
        await fileIo.close(destination);
      }
      this.toast('已保存到文件');
    } catch {
      this.toast('保存失败，请重新选择文件位置');
    } finally {
      this.savingDownload = false;
    }
  }

  private secureOrigin(address: string): string {
    return isWebAddress(address) && /^https:\/\//i.test(address) ? url.URL.parseURL(address).origin : '';
  }

  private contentOrigin(address: string): string {
    return isWebAddress(address) ? url.URL.parseURL(address).origin : '';
  }

  private allowSiteContent(address: string, kind: string): boolean {
    return siteContentAllowed(this.sitePermissions, this.contentOrigin(address), kind);
  }

  private siteContentExceptionSummary(kind: string): string {
    const count = this.sitePermissions.filter(rule => rule.kind === kind).length;
    return count ? ' · ' + count + ' 个例外' : '';
  }

  private siteRuleText(kind: string, decision: string): string {
    if (kind === 'insecure') {
      return decision === 'block' ? '额外阻止 HTTP' : '标准防护';
    }
    return this.permissionStatus(decision);
  }

  private permissionLabel(kind: string): string {
    switch (kind) {
      case 'camera': return '摄像头';
      case 'microphone': return '麦克风';
      case 'location': return '位置信息';
      case 'sensor': return '运动传感器';
      case 'upload': return '文件上传';
      case 'javascript': return 'JavaScript';
      case 'popup': return '弹出窗口和异常重定向';
      case 'ads': return '侵入性广告';
      case 'insecure': return '不安全的内容';
      default: return '按站点查看';
    }
  }

  private permissionStatus(decision: string): string {
    return decision === 'allow' ? '允许' : decision === 'block' ? '阻止' : decision === 'ask' ? '待确认' : '全部';
  }

  private refreshPermissionRows(): void {
    this.visiblePermissionRules = filterSitePermissions(this.sitePermissions, this.permissionKind, this.permissionFilter);
  }

  private selectPermissionFilter(filter: string): void {
    this.permissionFilter = filter;
    this.refreshPermissionRows();
  }

  private openSitePermission(kind: string): void {
    this.permissionKind = kind;
    this.addingPermissionSite = false;
    this.selectPermissionFilter('all');
    this.choose('sitePermissionDetail');
  }

  private updateSitePermission(origin: string, kind: string, decision: string): void {
    this.sitePermissions = upsertSitePermission(this.sitePermissions, new SitePermission(origin, kind, decision));
    this.refreshPermissionRows();
    this.save('site_permission_rules', JSON.stringify(this.sitePermissions));
  }

  private defaultSiteDecision(kind: string): string {
    if (kind === 'upload') {
      return this.allowUploads ? 'allow' : 'block';
    }
    const ask = kind === 'camera' ? this.askCamera : kind === 'microphone' ? this.askMicrophone :
      kind === 'sensor' ? this.askSensors : this.askLocation;
    return ask ? 'ask' : 'block';
  }

  private siteDecision(origin: string, kind: string): string {
    const decision = findSiteDecision(this.sitePermissions, origin, kind);
    return decision === 'ask' ? this.defaultSiteDecision(kind) : decision;
  }

  private async requestSiteAccess(tab: BrowserTab, origin: string, kinds: string[]): Promise<string[]> {
    const context = this.getUIContext().getHostContext();
    const address = tab.address;
    const controller = tab.controller;
    const version = tab.navigationVersion;
    const requestedOrigin = this.secureOrigin(origin);
    const currentOrigin = this.secureOrigin(address);
    const isCurrent = (): boolean => this.active === tab.id && this.screen === 'web' &&
      tab.address === address && tab.controller === controller && tab.navigationVersion === version && !tab.error;
    if (!context || !isCurrent() || !requestedOrigin || !(currentOrigin === requestedOrigin) || !kinds.length) {
      return [];
    }
    if (!tab.privateMode) {
      kinds.forEach(kind => {
        if (!this.sitePermissions.some(rule => rule.origin === requestedOrigin && rule.kind === kind)) {
          this.updateSitePermission(requestedOrigin, kind, 'ask');
        }
      });
    }
    const candidate = kinds.filter(kind => this.siteDecision(requestedOrigin, kind) !== 'block');
    if (this.sitePermissionPending || !candidate.length) {
      return [];
    }
    this.sitePermissionPending = true;
    this.askingTab = tab.id;
    try {
      const asking = candidate.filter(kind => tab.privateMode || this.siteDecision(requestedOrigin, kind) !== 'allow');
      let selected = candidate;
      if (asking.length) {
        const choice = await this.getUIContext().getPromptAction().showDialog({
          title: '允许网站访问' + asking.map(kind => this.permissionLabel(kind)).join('和') + '？',
          message: requestedOrigin,
          buttons: [
            { text: '阻止', color: this.palette().text },
            { text: tab.privateMode ? '本次允许' : '允许此网站', color: '#376BF0' }
          ]
        });
        if (!isCurrent()) {
          return [];
        }
        if (choice.index === 0) {
          if (!tab.privateMode) {
            asking.forEach(kind => this.updateSitePermission(requestedOrigin, kind, 'block'));
          }
        }
        if (choice.index !== 1) {
          selected = candidate.filter(kind => !asking.includes(kind));
        }
      }
      if (!selected.length) {
        return [];
      }
      const permissions: Permissions[] = [];
      selected.forEach(kind => {
        if (kind === 'camera') {
          permissions.push('ohos.permission.CAMERA');
        } else if (kind === 'microphone') {
          permissions.push('ohos.permission.MICROPHONE');
        } else if (kind === 'location') {
          permissions.push('ohos.permission.APPROXIMATELY_LOCATION', 'ohos.permission.LOCATION');
        }
      });
      const accessManager = abilityAccessCtrl.createAtManager();
      const result = permissions.length ? await accessManager.requestPermissionsFromUser(context, permissions) : undefined;
      const authResults = result?.authResults ?? [];
      if (!isCurrent() || authResults.length !== permissions.length) {
        return [];
      }
      const granted = selected.filter(kind => {
        if (this.siteDecision(requestedOrigin, kind) === 'block') {
          return false;
        }
        if (kind === 'sensor') {
          const token = context.applicationInfo.accessTokenId;
          return accessManager.checkAccessTokenSync(token, 'ohos.permission.ACCELEROMETER') === 0 &&
            accessManager.checkAccessTokenSync(token, 'ohos.permission.GYROSCOPE') === 0;
        }
        if (kind === 'location') {
          return authResults[permissions.indexOf('ohos.permission.APPROXIMATELY_LOCATION')] === 0 &&
            authResults[permissions.indexOf('ohos.permission.LOCATION')] === 0;
        }
        const required: Permissions = kind === 'camera' ? 'ohos.permission.CAMERA' : 'ohos.permission.MICROPHONE';
        return authResults[permissions.indexOf(required)] === 0;
      });
      if (!tab.privateMode) {
        granted.filter(kind => asking.includes(kind))
          .forEach(kind => this.updateSitePermission(requestedOrigin, kind, 'allow'));
      }
      return granted;
    } catch {
      return [];
    } finally {
      this.sitePermissionPending = false;
      this.askingTab = 0;
    }
  }

  private async handleMediaAccess(tab: BrowserTab, request: PermissionRequest): Promise<void> {
    const resources = request.getAccessibleResource();
    const kinds: string[] = [];
    if (resources.includes(ProtectedResourceType.VIDEO_CAPTURE)) {
      kinds.push('camera');
    }
    if (resources.includes(ProtectedResourceType.AUDIO_CAPTURE)) {
      kinds.push('microphone');
    }
    if (resources.includes(ProtectedResourceType.SENSOR)) {
      kinds.push('sensor');
    }
    const permitted = await this.requestSiteAccess(tab, request.getOrigin(), kinds);
    const allowed = resources.filter(resource =>
      (resource === ProtectedResourceType.VIDEO_CAPTURE && permitted.includes('camera')) ||
      (resource === ProtectedResourceType.AUDIO_CAPTURE && permitted.includes('microphone')) ||
      (resource === ProtectedResourceType.SENSOR && permitted.includes('sensor')));
    try {
      if (allowed.length) {
        request.grant(allowed);
        // 可能正在录音录像或通话
        if (permitted.includes('camera') || permitted.includes('microphone')) {
          tab.work.edited();
        }
      } else {
        request.deny();
      }
    } catch {
      // The page may have dismissed this request while the system dialog was open.
    }
  }

  private async handleLocationAccess(tab: BrowserTab, event: OnGeolocationShowEvent): Promise<void> {
    const permitted = await this.requestSiteAccess(tab, event.origin, ['location']);
    try {
      event.geolocation.invoke(event.origin, permitted.includes('location'), false);
    } catch {
      // The page may have dismissed this request while the system dialog was open.
    }
  }

  private handleFileSelector(tab: BrowserTab, event: OnShowFileSelectorEvent): boolean {
    let address = '';
    try {
      address = tab.controller.getUrl();
    } catch {
      // Reject callbacks that cannot be associated with an active page.
    }
    if (!isWebAddress(address) || this.active !== tab.id || this.screen !== 'web' || tab.error) {
      event.result.handleFileList([]);
      return true;
    }
    const origin = this.secureOrigin(address);
    if (origin && !tab.privateMode && !this.sitePermissions.some(rule => rule.origin === origin && rule.kind === 'upload')) {
      this.updateSitePermission(origin, 'upload', 'ask');
    }
    if ((origin ? this.siteDecision(origin, 'upload') : this.defaultSiteDecision('upload')) === 'block') {
      event.result.handleFileList([]);
      return true;
    }
    // 很多网站的选择框没有放进网页，网页里收不到选好文件的事件
    tab.work.edited();
    return false; // ArkWeb opens its native picker and the user chooses the files.
  }

  private addSitePermission(decision: string): void {
    const value = this.newPermissionSite.trim();
    const address = value.includes('://') ? value : 'https://' + value;
    const content = siteContentKinds.includes(this.permissionKind);
    const origin = content ? this.contentOrigin(address) : this.secureOrigin(address);
    if (!origin) {
      this.toast(content ? '请填写有效的 HTTP(S) 站点地址' : '请填写有效的 HTTPS 站点地址');
      return;
    }
    this.updateSitePermission(origin, this.permissionKind, decision);
    this.addingPermissionSite = false;
    this.newPermissionSite = '';
    this.selectPermissionFilter('all');
  }

  private setDefaultSitePermission(kind: string, ask: boolean): void {
    if (kind === 'camera') {
      this.askCamera = ask;
      this.save('site_camera_ask', ask.toString());
    } else if (kind === 'microphone') {
      this.askMicrophone = ask;
      this.save('site_microphone_ask', ask.toString());
    } else if (kind === 'sensor') {
      this.askSensors = ask;
      this.save('site_sensor_ask', ask.toString());
    } else if (kind === 'upload') {
      this.allowUploads = ask;
      this.save('site_upload_allow', ask.toString());
    } else {
      this.askLocation = ask;
      this.save('site_location_ask', ask.toString());
    }
  }

  private deleteSitePermission(item: SitePermission): void {
    this.sitePermissions = this.sitePermissions.filter(rule => rule.origin !== item.origin || rule.kind !== item.kind);
    this.refreshPermissionRows();
    this.save('site_permission_rules', JSON.stringify(this.sitePermissions));
  }

  private expireTabs(active: number, persist: boolean = true): void {
    const expired = new Set(expiredTabIds(this.tabs, active, this.expiryDays, Date.now()));
    if (expired.size === 0) {
      return;
    }
    expired.forEach(id => this.releaseTabPreview(id));
    this.tabs = this.tabs.filter(tab => !expired.has(tab.id));
    if (!this.tabs.some(tab => !tab.privateMode)) {
      this.tabs = [...this.tabs, new BrowserTab(this.nextId++, false)];
    }
    if (persist) {
      void this.persistSession();
    }
  }

  private setExpiryDays(days: number): void {
    this.expiryDays = days;
    this.save('tab_expiry_days', days.toString());
    this.expireTabs(this.active);
    this.editingExpiry = false;
    this.panel = '';
  }

  private activate(tab: BrowserTab): void {
    tab.lastUsedAt = nextTabActivation(this.tabs, Date.now());
    if (tab.id !== this.active) {
      this.externalLink = undefined;
      this.captureVisibleTab();
    }
    this.exitWebFullscreen();
    this.returnViews.length = 0;
    this.tabSearchVisible = false;
    this.resetChrome();
    this.active = tab.id;
    this.webCanGoBack = tab.canBack || (tab.openedFromHome && !!tab.address);
    this.webCanGoForward = tab.canForward;
    this.privateList = tab.privateMode;
    if (tab.address && !tab.source) {
      tab.progress = 0;
      tab.source = tab.address;
      this.changed();
    }
    this.changed();
    this.screen = tab.source ? 'web' : 'home';
    this.panel = '';
    if (!tab.privateMode) {
      this.lastOrdinaryTab = tab.id;
    }
    this.persistSession();
    this.keeper.soon();
  }

  private liveLimit(): number {
    try {
      return tabLimit(Number(hidebug.getSystemMemInfo().availableMem));
    } catch {
      return tabLimit(0);
    }
  }

  private liveTab(tab: BrowserTab): LiveTab {
    let hasMedia = false;
    try {
      hasMedia = tab.attached && tab.controller.getMediaPlaybackState() === webview.MediaPlaybackState.PLAYING;
    } catch {
      // 没有网页，也就没有媒体
    }
    const live: LiveTab = {
      id: tab.id, lastUsedAt: tab.lastUsedAt, isLive: tab.source !== '',
      version: tab.rendererVersion + ':' + tab.navigationVersion, openerId: tab.openerId,
      hasUnsaved: tab.work.hasUnsaved || tab.work.isHolding,
      isPosted: tab.work.isPosted, isPlaying: tab.work.isPlaying(hasMedia),
      isDownloading: Array.from(this.downloadTabs.values()).includes(tab.id),
      hasPrompt: this.askingTab === tab.id || this.passwordTab === tab.id || this.externalLink?.tabId === tab.id ||
        tab.blockedThreatUrl !== '',
      isBusy: tab.work.isBusy(tab.progress), canReload: isWebAddress(tab.address),
      isWarned: tab.work.isWarned, hasPlayed: tab.work.hasPlayed()
    };
    return live;
  }

  private async isIdle(id: number): Promise<boolean> {
    const tab = this.tabs.find(item => item.id === id);
    if (!tab) {
      return false;
    }
    // 渲染进程已经退出的网页没有内容可丢
    if (tab.rendererExited) {
      return true;
    }
    // 显示的不是标签页的地址：正在打开别的网页，或没有打开成功
    if (!tab.attached || tab.controller.getUrl() !== tab.address) {
      return false;
    }
    const work = tab.work;
    const version = tab.navigationVersion;
    const answer = await tab.controller.runJavaScript(IDLE_CHECK);
    if (tab.navigationVersion !== version) {
      return false;
    }
    if (answer === '0') {
      // 一定要保留，不占可能有内容的网页的位置
      work.held();
    } else if (answer === '2') {
      // 能不能丢弃还要看这样的网页有几个
      work.warned();
    }
    return answer === '1' || answer === '2';
  }

  // 去掉网页组件，标签页的编号、地址、标题和预览图都不变。切回去时由 activate 恢复
  private discard(id: number): void {
    const tab = this.tabs.find(item => item.id === id);
    if (!tab) {
      return;
    }
    tab.savedState = undefined;
    try {
      const state = tab.rendererExited ? undefined : tab.controller.serializeWebState();
      tab.savedState = state && state.length > 0 && state.length <= MAX_STATE_BYTES ? state : undefined;
    } catch {
      // 按地址重新打开
    }
    tab.isRestoring = tab.savedState !== undefined;
    if (!tab.isRestoring) {
      tab.canBack = false;
      tab.canForward = false;
    }
    this.setPasswordField(id, undefined);
    tab.source = '';
    tab.attached = false;
    tab.pendingWindow = false;
    tab.openerId = 0;
    tab.work = new PageWork();
    tab.error = '';
    tab.networkError = 0;
    tab.rendererExited = false;
    tab.progress = 100;
    tab.controller = new webview.WebviewController();
    tab.rendererVersion++;
    this.changed();
  }

  // 普通链接用 _blank 打开的网页与原来的网页没有联系，两边都可以丢弃
  private checkOpener(tab: BrowserTab): void {
    if (tab.openerId === 0 || !tab.attached) {
      return;
    }
    const controller = tab.controller;
    void controller.runJavaScript('!!window.opener').then(result => {
      if (tab.controller === controller && result === 'false') {
        tab.openerId = 0;
      }
    }).catch(() => {});
  }

  private createTab(privateMode: boolean): void {
    const blank = this.tabs.find(tab => tab.privateMode === privateMode && tab.address === '');
    if (blank) {
      this.activate(blank);
      return;
    }
    const tab = new BrowserTab(this.nextId++, privateMode);
    this.addTab(tab);
    this.activate(tab);
  }

  private ordinarySelection(): BrowserTab {
    return this.tabs.find(tab => !tab.privateMode && tab.id === this.lastOrdinaryTab) ??
      this.tabs.find(tab => !tab.privateMode)!;
  }

  private closeTab(tab: BrowserTab): void {
    this.releaseTabPreview(tab.id);
    this.tabs = this.tabs.filter(item => item.id !== tab.id);
    if (!this.tabs.some(item => !item.privateMode)) {
      this.tabs = [...this.tabs, new BrowserTab(this.nextId++, false)];
    }
    if (tab.id === this.active) {
      const replacement = this.tabs.filter(item => item.privateMode === tab.privateMode).pop() ??
        this.ordinarySelection();
      if (this.screen === 'tabs') {
        this.active = replacement.id;
        this.privateList = replacement.privateMode;
        if (!replacement.privateMode) {
          this.lastOrdinaryTab = replacement.id;
        }
      } else {
        this.activate(replacement);
      }
    }
    this.persistSession();
  }

  private setToolbarMode(floating: boolean): void {
    this.floatingToolbar = floating;
    this.resetChrome();
    this.save('toolbar_mode', floating ? 'floating' : 'fixed');
    this.panel = '';
  }

  private animateWebChrome(hidden: boolean): void {
    this.ignoreChromeScrollUntil = Date.now() + WEB_CHROME_ANIMATION_MS;
    this.getUIContext().animateTo({ duration: WEB_CHROME_ANIMATION_MS, curve: Curve.Friction }, () => {
      this.chromeHidden = hidden;
    });
  }

  private resetChrome(): void {
    this.toolbarScroll.reset();
    this.ignoreChromeScrollUntil = 0;
    this.chromeHidden = false;
  }

  private hideChrome(): void {
    if (!this.floatingToolbar || this.screen !== 'web' || this.selected().error) {
      return;
    }
    this.panel = '';
    this.animateWebChrome(true);
  }

  private handlePageGesture(tab: BrowserTab): void {
    if (this.fullscreenTab === 0 && this.floatingToolbar && this.active === tab.id && this.screen === 'web' &&
      !this.panel && !this.keyboardVisible && !tab.error && this.chromeHidden) {
      this.resetChrome();
    }
  }

  private trackWebScroll(tab: BrowserTab, y: number): void {
    if (this.active === tab.id && this.screen === 'web' && tab.progress === 100 && !tab.error) {
      this.schedulePreview();
    }
    if (this.fullscreenTab !== 0 || !this.floatingToolbar || this.active !== tab.id || this.screen !== 'web' || this.panel || this.keyboardVisible || tab.error) {
      return;
    }
    if (Date.now() < this.ignoreChromeScrollUntil) {
      // Viewport reflow can clamp ArkWeb's scroll offset without a new gesture.
      this.toolbarScroll.rebase(y);
      return;
    }
    const hidden = this.toolbarScroll.next(y, this.chromeHidden);
    if (hidden !== this.chromeHidden) {
      this.animateWebChrome(hidden);
    }
  }

  private tabCount(): number {
    return countTabs(this.tabs, this.screen === 'tabs' ? this.privateList : this.selected().privateMode);
  }

  private go(value: string): void {
    const address = resolveAddress(value, this.engine);
    if (!address) {
      this.problem = '请输入有效的 HTTP(S) 网址或搜索词';
      return;
    }
    this.returnViews.length = 0;
    this.resetChrome();
    const tab = this.selected();
    if (/^http:\/\//i.test(address) &&
      [tab.address, address].some(value =>
        findSiteDecision(this.sitePermissions, this.contentOrigin(value), 'insecure') === 'block')) {
      this.toast('已按站点设置阻止 HTTP 导航');
      return;
    }
    const userBlockedDomain = this.userBlocklistStore?.matchedDomain(address) ?? '';
    if (userBlockedDomain) {
      this.recordBlockStat(tab, address, 'custom', 1);
      this.toast('已拦截自定义屏蔽域名：' + userBlockedDomain);
      return;
    }
    const threat = this.threatProtection ? this.threatLibrary?.match(address) : undefined;
    if (threat) {
      this.applyThreatBlock(tab, address, threat);
      this.screen = 'web';
      this.panel = '';
      this.changed();
      return;
    }
    this.clearThreatBlock(tab);
    const openingBlank = tab.address === '';
    tab.lastUsedAt = nextTabActivation(this.tabs, Date.now());
    tab.connectionSignal = ConnectionSignal.Unconfirmed;
    tab.address = address;
    tab.aboveToolbar = false;
    if (openingBlank) {
      tab.openedFromHome = true;
      this.webCanGoBack = true;
      this.trimTabs(this.tabs, tab.id);
    }
    tab.error = '';
    tab.loadStopped = false;
    tab.progress = 0;
    if (tab.rendererExited) {
      tab.controller = new webview.WebviewController();
      tab.work = new PageWork();
      tab.pendingWindow = false;
      tab.rendererVersion++;
      tab.rendererExited = false;
      tab.canBack = false;
      tab.canForward = false;
    }
    if (!tab.attached) {
      tab.savedState = undefined;
      tab.isRestoring = false;
      tab.source = address;
    } else {
      try {
        tab.controller.loadUrl(address);
      } catch {
        tab.error = '无法打开网页';
        tab.progress = 100;
      }
    }
    this.screen = 'web';
    this.panel = '';
    this.changed();
    this.persistSession();
    this.keeper.soon();
  }

  private changed(): void {
    this.tabs = this.tabs.slice();
  }

  private loaded(tab: BrowserTab): void {
    if (!this.tabs.some(item => item.id === tab.id)) {
      return;
    }
    this.checkOpener(tab);
    if (!this.clearingData || !this.clearHistory) {
      const items = tab.privateMode ? this.privateHistory : this.history;
      const updated = [new PageRecord(tab.address, tab.title), ...items.filter(item => item.address !== tab.address)]
        .slice(0, 300);
      if (tab.privateMode) {
        this.privateHistory = updated;
      } else {
        this.history = updated;
      }
      this.save(tab.privateMode ? 'private_history' : 'history', JSON.stringify(updated));
      if (items.length >= 300) {
        this.pruneHistoryIcons(tab.privateMode);
      }
    }
    if (tab.id === this.active && this.screen === 'web') {
      this.schedulePreview();
    }
    this.persistSession();
  }

  private saveFavicon(tab: BrowserTab, address: string, pixels: image.PixelMap): void {
    const images = this.images;
    const name = images?.faviconName(address, tab.privateMode) ?? '';
    if (!images || !name) {
      void pixels.release().catch(() => {});
      return;
    }
    const generation = tab.privateMode ? this.privateIconGeneration : this.normalIconGeneration;
    void (async (): Promise<void> => {
      try {
        const size = (await pixels.getImageInfo()).size;
        const scale = Math.min(1, 96 / Math.max(size.width, size.height));
        if (scale < 1) {
          await pixels.scale(scale, scale);
        }
        await images.write(name, pixels, false, () => generation ===
          (tab.privateMode ? this.privateIconGeneration : this.normalIconGeneration));
        const host = normalizeHost(address);
        if (!tab.privateMode) {
          this.hostUaList.filter(item => sharesSiteIcon(item.host, host))
            .forEach(item => images.copy(name, images.hostIconName(item.host)));
        }
        this.faviconRevision++;
      } catch {
        // Preserve the last known favicon.
      } finally {
        void pixels.release().catch(() => {});
      }
    })();
  }

  private pruneHistoryIcons(privateMode: boolean): void {
    const images = this.images;
    if (!images) {
      return;
    }
    if (!privateMode) {
      this.adoptHostIcons();
    }
    const history = privateMode ? this.privateHistory : this.history;
    images.pruneIcons(new Set(history.map(item => images.faviconName(item.address, privateMode))), privateMode);
    this.faviconRevision++;
  }

  private cachedFavicon(address: string, privateMode: boolean, revision: number): string {
    if (revision < 0 || !this.images || !isWebAddress(address)) {
      return '';
    }
    return this.images.uri(this.images.faviconName(address, privateMode));
  }

  // 已经缓存过图标的网站（当前页或历史记录），复制一份给网站 UA 列表
  private adoptHostIcons(address: string = ''): void {
    const images = this.images;
    if (!images) {
      return;
    }
    this.hostUaList.forEach(binding => {
      const name = images.hostIconName(binding.host);
      if (images.uri(name)) {
        return;
      }
      const visited = this.history.find(item => sharesSiteIcon(binding.host, normalizeHost(item.address)))?.address ?? '';
      const source = [address, visited, 'https://' + binding.host, 'http://' + binding.host]
        .find(item => sharesSiteIcon(binding.host, normalizeHost(item)) && !!images.uri(images.faviconName(item, false)));
      if (source) {
        images.copy(images.faviconName(source, false), name);
      }
    });
  }

  private hostIcon(host: string, revision: number): string {
    return (revision < 0 ? '' : this.images?.uri(this.images.hostIconName(host))) ||
      this.cachedFavicon('https://' + host, false, revision) || this.cachedFavicon('http://' + host, false, revision);
  }

  private historyIcon(address: string, revision: number): string {
    return this.cachedFavicon(address, this.selected().privateMode, revision);
  }

  private returnTabToHome(tab: BrowserTab): void {
    tab.address = '';
    tab.source = '';
    tab.title = '新标签页';
    tab.error = '';
    tab.networkError = 0;
    tab.progress = 100;
    tab.loadStopped = false;
    tab.canBack = false;
    tab.canForward = false;
    tab.openedFromHome = false;
    tab.attached = false;
    tab.pendingWindow = false;
    tab.savedState = undefined;
    tab.isRestoring = false;
    tab.openerId = 0;
    tab.work = new PageWork();
    tab.connectionSignal = ConnectionSignal.Unconfirmed;
    this.clearThreatBlock(tab);
    tab.controller = new webview.WebviewController();
    tab.rendererVersion++;
    this.webCanGoBack = false;
    this.webCanGoForward = false;
    this.screen = 'home';
    this.panel = '';
    this.resetChrome();
    this.changed();
    void this.persistSession();
  }

  private navigate(command: string): boolean {
    if (this.inlineSearch()) {
      this.panel = '';
    }
    const tab = this.selected();
    if (!tab.attached) {
      if (command === 'back' && tab.openedFromHome) {
        this.returnTabToHome(tab);
        return true;
      }
      // 渲染进程退出后，与错误页上的“重新加载”相同
      if (command === 'refresh' && tab.rendererExited) {
        this.go(tab.address);
        return true;
      }
      return false;
    }
    const previousProgress = tab.progress;
    const previousError = tab.error;
    const previousSignal = tab.connectionSignal;
    try {
      if (command === 'back' || command === 'forward') {
        const step = command === 'back' ? -1 : 1;
        if (!tab.controller.accessStep(step)) {
          const entries = tab.controller.getBackForwardEntries();
          const target = entries.currentIndex + step;
          if (entries.currentIndex < 0 || target < 0 || target >= entries.size) {
            if (command === 'back' && tab.openedFromHome) {
              this.returnTabToHome(tab);
              return true;
            }
            return false;
          }
        }
        tab.connectionSignal = ConnectionSignal.Unconfirmed;
        tab.controller.backOrForward(step);
      } else if (command === 'refresh') {
        if (tab.progress < 100) {
          tab.controller.stop();
          tab.loadStopped = true;
          tab.progress = 100;
        } else {
          tab.error = '';
          tab.connectionSignal = ConnectionSignal.Unconfirmed;
          tab.progress = 0;
          tab.controller.refresh();
          tab.loadStopped = false;
        }
      } else {
        return false;
      }
      this.changed();
      return true;
    } catch {
      tab.progress = previousProgress;
      tab.error = previousError;
      tab.connectionSignal = previousSignal;
      this.changed();
      this.toast('网页暂不可用');
      return false;
    }
  }

  private choose(view: string): void {
    if (view === 'tabs') {
      this.privateList = this.selected().privateMode;
      this.expireTabs(this.active);
    }
    if (view !== 'menu') {
      this.captureVisibleTab();
    }
    if (view === 'home' || view === 'tabs' || view === 'profile') {
      this.returnViews.length = 0;
    } else if (view !== 'menu' && view !== this.screen) {
      this.returnViews.push(this.screen);
    }
    this.resetChrome();
    this.tabSearchVisible = false;
    this.filter = '';
    this.problem = '';
    this.panel = view === 'menu' ? 'menu' : '';
    if (view !== 'menu') {
      this.screen = view;
    }
    if (view === 'bookmarks') {
      this.folder = '';
    }
  }

  private search(): void {
    this.query = '';
    this.problem = '';
    if (this.wide) {
      this.measureAddressBar();
    }
    this.panel = 'search';
  }

  // 平板直接在地址栏里输入，不弹整页搜索
  private inlineSearch(): boolean {
    return this.wide && this.panel === 'search';
  }

  // 记录地址栏位置，下拉记录贴着它的下沿
  private measureAddressBar(): void {
    const rect = this.getUIContext().getComponentUtils().getRectangleById('address-bar');
    this.suggestionLeft = this.getUIContext().px2vp(rect.windowOffset.x) - this.viewportX;
    this.suggestionTop = this.getUIContext().px2vp(rect.windowOffset.y + rect.size.height) - this.viewportY + 4;
    this.suggestionWidth = this.getUIContext().px2vp(rect.size.width);
  }

  private matchingBookmarks(): PageRecord[] {
    return suggestBookmarks(this.bookmarks, this.query);
  }

  private matchingHistory(): PageRecord[] {
    return suggestHistory(this.history, this.matchingBookmarks(), this.query);
  }

  private openForm(form: string): void {
    this.name = '';
    this.address = '';
    this.problem = '';
    this.panel = form;
  }

  private saveForm(): void {
    const title = this.name.trim();
    if (!title) {
      this.problem = '请输入名称';
      return;
    }
    const address = this.address.trim();
    if (!isWebAddress(address) || this.sites.some(site => site.address === address) || this.sites.length >= 19) {
      this.problem = '请输入未添加的完整 HTTP(S) 网址，最多 19 个快捷网站';
      return;
    }
    this.sites = [...this.sites, new Shortcut(title, address, '#5978CB', title.slice(0, 1))];
    this.save('sites', JSON.stringify(this.sites));
    this.panel = '';
  }

  private toggleBookmark(): void {
    const tab = this.selected();
    if (!isWebAddress(tab.address) || tab.error || tab.progress < 100) {
      this.toast('请先打开网页');
      return;
    }
    if (this.isBookmarked()) {
      this.bookmarks = this.bookmarks.filter(item => item.address !== tab.address);
      this.save('bookmarks', JSON.stringify(this.bookmarks));
      this.toast('已取消收藏');
      return;
    }
    this.editingBookmarkId = '';
    this.creatingBookmarkFolder = false;
    this.name = tab.title.trim() || tab.address;
    this.address = tab.address;
    this.bookmarkFolder = this.validBookmarkFolder(this.lastBookmarkFolder);
    this.problem = '';
    this.panel = 'addBookmark';
  }

  private validBookmarkFolder(id: string): string {
    return bookmarkFolders(this.bookmarks).some(choice => choice.id === id) ? id : '';
  }

  private bookmarkFolderLabel(id: string): string {
    return bookmarkFolders(this.bookmarks).find(choice => choice.id === id)?.label ?? '全部书签';
  }

  private openBookmarkFolderPicker(target: string): void {
    this.bookmarkPickerQuery = '';
    this.bookmarkPickerTarget = target;
  }

  private selectedBookmarkPickerFolder(): string {
    return this.bookmarkPickerTarget === 'parent' ? this.folderParent :
      this.bookmarkPickerTarget === 'browse' ? this.folder : this.bookmarkFolder;
  }

  private selectBookmarkPickerFolder(id: string): void {
    if (this.bookmarkPickerTarget === 'parent') {
      this.folderParent = id;
    } else if (this.bookmarkPickerTarget === 'browse') {
      this.folder = id;
      this.filter = '';
    } else {
      this.bookmarkFolder = id;
    }
    this.bookmarkPickerTarget = '';
  }

  private visibleBookmarkFolders(): BookmarkFolderChoice[] {
    const query = this.bookmarkPickerQuery.trim().toLowerCase();
    return bookmarkFolders(this.bookmarks).filter(choice => !query || choice.label.toLowerCase().includes(query));
  }

  private startFolderFromPicker(): void {
    const browsing = this.bookmarkPickerTarget === 'browse';
    this.bookmarkPickerTarget = '';
    this.beginBookmarkFolder(browsing);
  }

  private beginBookmarkFolder(standalone: boolean = false): void {
    this.folderParent = this.validBookmarkFolder(standalone ? this.folder : this.bookmarkFolder);
    this.folderName = '';
    this.problem = '';
    this.creatingBookmarkFolder = !standalone;
    if (standalone) {
      this.panel = 'folder';
    }
  }

  private saveBookmarkFolder(): void {
    const title = this.folderName.trim();
    if (!title) {
      this.problem = '请输入文件夹名称';
      return;
    }
    const parent = this.validBookmarkFolder(this.folderParent);
    if (this.bookmarks.some(item => !item.address && item.parent === parent && item.title === title)) {
      this.problem = '这个位置已有同名文件夹';
      return;
    }
    const id = util.generateRandomUUID();
    this.bookmarks = [...this.bookmarks, new PageRecord('', title, Date.now(), id, parent)];
    this.save('bookmarks', JSON.stringify(this.bookmarks));
    if (this.creatingBookmarkFolder) {
      this.bookmarkFolder = id;
      this.creatingBookmarkFolder = false;
      this.problem = '';
    } else {
      this.panel = '';
      this.toast('已创建文件夹');
    }
  }

  private openFolderEdit(record: PageRecord, deleting: boolean): void {
    const folder = this.bookmarks.find(item => item.id === record.id && !item.address);
    if (!folder) {
      return;
    }
    this.editingFolderId = folder.id;
    this.folderName = folder.title;
    this.creatingBookmarkFolder = false;
    this.deleteFolderContents = false;
    this.problem = '';
    this.panel = deleting ? 'deleteFolder' : 'renameFolder';
  }

  private saveFolderName(): void {
    const folder = this.bookmarks.find(item => item.id === this.editingFolderId && !item.address);
    const title = this.folderName.trim();
    if (!folder || !title) {
      this.problem = folder ? '请输入文件夹名称' : '这个文件夹已删除';
      return;
    }
    if (title !== folder.title && this.bookmarks.some(item => !item.address && item.id !== folder.id &&
      item.parent === folder.parent && item.title === title)) {
      this.problem = '这个位置已有同名文件夹';
      return;
    }
    this.bookmarks = this.bookmarks.map(item => item.id === folder.id ?
      new PageRecord('', title, folder.time, folder.id, folder.parent) : item);
    this.save('bookmarks', JSON.stringify(this.bookmarks));
    this.panel = '';
  }

  private confirmFolderDeletion(): void {
    const folder = this.bookmarks.find(item => item.id === this.editingFolderId && !item.address);
    if (!folder) {
      this.panel = '';
      return;
    }
    const parent = this.validBookmarkFolder(folder.parent);
    this.bookmarks = removeBookmarkFolder(this.bookmarks, folder.id, this.deleteFolderContents,
      (item: PageRecord, destination: string) => new PageRecord(item.address, item.title, item.time, item.id, destination));
    if (this.folder && !this.validBookmarkFolder(this.folder)) {
      this.folder = parent;
    }
    if (this.lastBookmarkFolder && !this.validBookmarkFolder(this.lastBookmarkFolder)) {
      this.lastBookmarkFolder = parent;
      this.save('last_bookmark_folder', parent);
    }
    this.save('bookmarks', JSON.stringify(this.bookmarks));
    this.panel = '';
    this.toast('已删除文件夹');
  }

  private inBookmarkEditor(): boolean {
    return ['addBookmark', 'editBookmark', 'moveBookmark', 'folder', 'renameFolder', 'deleteFolder'].includes(this.panel);
  }

  private dismissBookmarkEditor(): void {
    if (this.creatingBookmarkFolder) {
      this.creatingBookmarkFolder = false;
      this.problem = '';
    } else {
      this.panel = '';
    }
  }

  private openBookmarkEditor(record: PageRecord, moving: boolean): void {
    const current = this.bookmarks.find(item => item.id === record.id && !!item.address);
    if (!current) {
      return;
    }
    this.editingBookmarkId = current.id;
    this.creatingBookmarkFolder = false;
    this.name = current.title;
    this.address = current.address;
    this.bookmarkFolder = this.validBookmarkFolder(current.parent);
    this.problem = '';
    this.panel = moving ? 'moveBookmark' : 'editBookmark';
  }

  private saveBookmark(): void {
    const title = this.name.trim();
    const address = this.address.trim();
    const original = this.bookmarks.find(item => item.id === this.editingBookmarkId && !!item.address);
    const parent = this.validBookmarkFolder(this.bookmarkFolder);
    if (this.editingBookmarkId && !original) {
      this.problem = '这个书签已删除';
      return;
    }
    if (this.panel === 'moveBookmark' && original) {
      this.bookmarks = this.bookmarks.map(item => item.id === original.id ?
        new PageRecord(original.address, original.title, original.time, original.id, parent) : item);
    } else {
      if (!title) {
        this.problem = '请输入书签名称';
        return;
      }
      if (!isWebAddress(address)) {
        this.problem = '请输入完整的 HTTP(S) 网址';
        return;
      }
      if (this.bookmarks.some(item => item.id !== original?.id && item.address === address)) {
        this.problem = '这个网址已收藏';
        return;
      }
      if (original) {
        this.bookmarks = this.bookmarks.map(item => item.id === original.id ?
          new PageRecord(address, title, original.time, original.id, parent) : item);
      } else {
        this.bookmarks = [...this.bookmarks, new PageRecord(address, title, Date.now(), util.generateRandomUUID(), parent)];
        this.lastBookmarkFolder = parent;
        this.save('last_bookmark_folder', parent);
      }
    }
    this.save('bookmarks', JSON.stringify(this.bookmarks));
    this.toast(this.panel === 'moveBookmark' ? '已移动书签' : original ? '已保存修改' : '已添加书签');
    this.panel = '';
  }

  @Builder
  bookmarkDestination() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.folder')).fontSize(19).fontColor([this.palette().accent]).accessibilityLevel('no');
        Text(this.bookmarkFolderLabel(this.creatingBookmarkFolder || this.panel === 'folder' ?
          this.folderParent : this.bookmarkFolder)).layoutWeight(1).fontSize(15).fontColor(this.palette().text)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([this.palette().secondary])
          .accessibilityLevel('no');
      }.width('100%');
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 12, right: 12 }).borderRadius(12)
      .backgroundColor(this.palette().selected).accessibilityText('选择文件夹')
      .onClick(() => this.openBookmarkFolderPicker(this.creatingBookmarkFolder || this.panel === 'folder' ?
        'parent' : 'destination'));
  }

  @Builder
  bookmarkFolderPicker() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        this.iconButton('back', '返回', () => { this.bookmarkPickerTarget = ''; });
        Text(this.bookmarkPickerTarget === 'parent' ? '选择上级目录' :
          this.bookmarkPickerTarget === 'browse' ? '书签目录' : '选择文件夹')
          .fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.palette().text).layoutWeight(1);
      }.width('100%').height(52).padding({ left: 8, right: 16 });
      List() {
        ListItemGroup() {
          if (this.bookmarkPickerTarget !== 'parent') {
            ListItem() {
              Button({ type: ButtonType.Normal }) {
                Row({ space: 14 }) {
                  SymbolGlyph($r('sys.symbol.plus')).fontSize(22).fontColor([this.palette().accent])
                    .accessibilityLevel('no');
                  Text('新建文件夹').fontSize(16).fontColor(this.palette().text);
                }.width('100%');
              }.width('100%').height(54).padding({ left: 16, right: 16 })
                .backgroundColor(Color.Transparent).onClick(() => this.startFolderFromPicker());
            }
          }
          ForEach(this.visibleBookmarkFolders(), (choice: BookmarkFolderChoice) => {
            ListItem() {
              Button({ type: ButtonType.Normal }) {
                Row({ space: 14 }) {
                  SymbolGlyph($r('sys.symbol.folder')).fontSize(22).fontColor([this.palette().accent])
                    .accessibilityLevel('no');
                  Text(choice.title).layoutWeight(1).fontSize(16).fontColor(this.palette().text)
                    .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
                  if (choice.id === this.selectedBookmarkPickerFolder()) {
                    SymbolGlyph($r('sys.symbol.checkmark')).fontSize(20).fontColor([this.palette().accent])
                      .accessibilityLevel('no');
                  }
                }.width('100%');
              }.width('100%').constraintSize({ minHeight: 54 })
                .padding({ left: 16 + Math.min(choice.depth, 7) * 22, right: 16, top: 6, bottom: 6 })
                .backgroundColor(Color.Transparent).accessibilityText(choice.label)
                .accessibilitySelected(choice.id === this.selectedBookmarkPickerFolder())
                .onClick(() => this.selectBookmarkPickerFolder(choice.id));
            }
          }, (choice: BookmarkFolderChoice) => choice.id + ':' + (choice.id === this.selectedBookmarkPickerFolder()));
          if (!this.visibleBookmarkFolders().length) {
            ListItem() {
              Text('没有匹配的文件夹').width('100%').padding(16).fontSize(15).fontColor(this.palette().secondary);
            }
          }
        }.backgroundColor(this.palette().surface).borderRadius(16).clip(true)
          .divider({ color: this.palette().background, strokeWidth: 1, startMargin: 52 });
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).width('100%').constraintSize({ maxWidth: 720 }).layoutWeight(1)
        .padding({ left: 12, right: 12 }).scrollBar(BarState.Auto);
      TextInput({ placeholder: '搜索文件夹', text: this.bookmarkPickerQuery }).height(46).borderRadius(24)
        .width('100%').constraintSize({ maxWidth: 696 }).backgroundColor(this.palette().surface)
        .fontColor(this.palette().text).placeholderColor(this.palette().secondary).enterKeyType(EnterKeyType.Search)
        .onChange(value => { this.bookmarkPickerQuery = value; });
    }.width('100%').height('100%').padding({ left: 8, right: 8, bottom: 12 }).backgroundColor(this.palette().background);
  }

  @Builder
  bookmarkEditor() {
    Stack({ alignContent: Alignment.Center }) {
      Scroll() {
        Column({ space: 10 }) {
          Row() {
            Text(this.panel === 'renameFolder' ? '重命名文件夹' : this.panel === 'deleteFolder' ? '删除文件夹' :
              this.creatingBookmarkFolder || this.panel === 'folder' ? '新建文件夹' :
              this.panel === 'moveBookmark' ? '移动书签' : this.panel === 'editBookmark' ? '编辑书签' : '添加书签')
              .fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.palette().text).layoutWeight(1);
            this.iconButton('close', '关闭', () => this.dismissBookmarkEditor());
          }.width('100%');
          if (this.panel === 'deleteFolder') {
            Text(this.folderName).width('100%').fontSize(16).fontColor(this.palette().text);
            Text('选择如何处理其中的书签和子文件夹')
              .width('100%').fontSize(13).fontColor(this.palette().secondary);
            Row({ space: 8 }) {
              Radio({ value: 'keep', group: 'deleteBookmarkFolder' }).checked(!this.deleteFolderContents)
                .width(28).height(28).onChange(value => { if (value) { this.deleteFolderContents = false; } });
              Text('移到上级目录').fontSize(16).fontColor(this.palette().text).layoutWeight(1);
            }.width('100%').height(48).onClick(() => { this.deleteFolderContents = false; });
            Row({ space: 8 }) {
              Radio({ value: 'delete', group: 'deleteBookmarkFolder' }).checked(this.deleteFolderContents)
                .width(28).height(28).onChange(value => { if (value) { this.deleteFolderContents = true; } });
              Text('连同内容一起删除').fontSize(16).fontColor(this.palette().text).layoutWeight(1);
            }.width('100%').height(48).onClick(() => { this.deleteFolderContents = true; });
          } else if (this.creatingBookmarkFolder || this.panel === 'folder' || this.panel === 'renameFolder') {
            TextInput({ placeholder: '文件夹名称', text: this.folderName }).height(46)
              .accessibilityText('文件夹名称').fontColor(this.palette().text).onChange(value => { this.folderName = value; });
            if (this.panel !== 'renameFolder') {
              Text('创建位置').fontSize(14).fontColor(this.palette().secondary).width('100%');
              this.bookmarkDestination();
            }
          } else {
            if (this.panel === 'moveBookmark') {
              Text(this.name).fontSize(16).fontColor(this.palette().text).width('100%').maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            } else {
              Text('名称').fontSize(14).fontColor(this.palette().secondary).width('100%');
              TextInput({ placeholder: '书签名称', text: this.name }).height(46)
                .accessibilityText('书签名称').fontColor(this.palette().text).onChange(value => { this.name = value; });
              Text('网址').fontSize(14).fontColor(this.palette().secondary).width('100%');
              TextInput({ placeholder: 'https://', text: this.address }).height(46).type(InputType.URL)
                .accessibilityText('书签网址').fontColor(this.palette().text).onChange(value => { this.address = value; });
            }
            Text(this.panel === 'moveBookmark' ? '移动到' : '保存到')
              .fontSize(14).fontColor(this.palette().secondary).width('100%');
            this.bookmarkDestination();

          }
          if (this.problem) {
            Text(this.problem).fontSize(13).fontColor(this.palette().text).width('100%');
          }
          Button(this.panel === 'renameFolder' ? '保存名称' : this.panel === 'deleteFolder' ?
            (this.deleteFolderContents ? '删除文件夹及内容' : '删除文件夹并移出内容') :
            this.creatingBookmarkFolder || this.panel === 'folder' ? '创建文件夹' :
            this.panel === 'moveBookmark' ? '移动到此处' : '保存书签')
            .width('100%').height(46).backgroundColor('#376BF0').fontColor(Color.White)
            .onClick(() => {
              if (this.panel === 'renameFolder') {
                this.saveFolderName();
              } else if (this.panel === 'deleteFolder') {
                this.confirmFolderDeletion();
              } else if (this.creatingBookmarkFolder || this.panel === 'folder') {
                this.saveBookmarkFolder();
              } else {
                this.saveBookmark();
              }
            });
        }.width('100%').padding(18);
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).width('100%').constraintSize({ maxWidth: 440, maxHeight: 460 }).borderRadius(20)
        .backgroundColor(this.palette().surface).scrollBar(BarState.Auto);
    }.width('100%').height('100%').padding({ left: 16, right: 16 }).hitTestBehavior(HitTestMode.None);
  }

  @Builder
  bookmarkActions(record: PageRecord) {
    Menu() {
      MenuItem({ content: '编辑书签' }).onClick(() => this.openBookmarkEditor(record, false));
      MenuItem({ content: '移动到文件夹' }).onClick(() => this.openBookmarkEditor(record, true));
    }
  }

  @Builder
  bookmarkFolderActions(record: PageRecord) {
    Menu() {
      MenuItem({ content: '重命名文件夹' }).onClick(() => this.openFolderEdit(record, false));
      MenuItem({ content: '删除文件夹' }).onClick(() => this.openFolderEdit(record, true));
    }
  }

  private matches(text: string): boolean {
    return text.toLowerCase().includes(this.filter.trim().toLowerCase());
  }

  private records(bookmark: boolean): PageRecord[] {
    const results = (bookmark ? this.bookmarks.filter(item => item.parent === this.folder) : (this.selected().privateMode ? this.privateHistory : this.history))
      .filter(item => this.matches(item.title + ' ' + item.address));
    return this.ascending ? results.sort((a, b) => a.title.localeCompare(b.title)) : results;
  }

  private removeRecord(record: PageRecord, bookmark: boolean): void {
    if (bookmark && !record.address) {
      this.openFolderEdit(record, true);
      return;
    }
    if (bookmark) {
      this.bookmarks = this.bookmarks.filter(item => item.id !== record.id);
      this.save('bookmarks', JSON.stringify(this.bookmarks));
    } else {
      if (this.selected().privateMode) {
        this.privateHistory = this.privateHistory.filter(item => item.id !== record.id);
        this.save('private_history', JSON.stringify(this.privateHistory));
      } else {
        this.history = this.history.filter(item => item.id !== record.id);
        this.save('history', JSON.stringify(this.history));
      }
    }
  }

  private back(): void {
    if (this.fullscreenHandler) {
      this.exitWebFullscreen();
    } else if (this.bookmarkPickerTarget) {
      this.bookmarkPickerTarget = '';
    } else if (this.panel) {
      if (this.inBookmarkEditor()) {
        this.dismissBookmarkEditor();
      } else {
        this.panel = '';
      }
    } else if (this.screen === 'extensions' && this.extensionSettingsOpen) {
      this.extensionSettingsOpen = false;
    } else if (this.screen === 'extensions' && this.extensionDetailOpen) {
      this.extensionDetailOpen = false;
    } else if (this.screen === 'bookmarks' && this.folder) {
      this.folder = this.bookmarks.find(item => item.id === this.folder)?.parent ?? '';
      this.filter = '';
    } else if (this.screen === 'tabs') {
      if (this.tabSearchVisible) {
        this.tabSearchVisible = false;
        this.filter = '';
      } else {
        this.activate(this.selected());
      }
    } else if (this.returnViews.length > 0) {
      this.screen = this.returnViews.pop() ?? 'home';
      this.filter = '';
      this.resetChrome();
    } else if (this.screen === 'web') {
      if (!this.navigate('back')) {
        this.resetChrome();
      }
    } else {
      this.choose('home');
    }
  }

  private statusInset(): number {
    return this.getUIContext().px2vp(this.statusBarPx);
  }

  // 内容延伸到屏幕底边，列表末尾和底部按钮要自己让出导航条
  private navInset(): number {
    return this.getUIContext().px2vp(this.navBarPx);
  }

  // 状态栏和导航条后面的颜色，要和当前页面贴边处一致
  private edgeColor(): string {
    if (this.fullscreenTab !== 0) {
      return '#000000';
    }
    if (this.incognitoHomeActive()) {
      return '#0C0D14';
    }
    if (this.screen === 'web') {
      if (this.selected().blockedThreatUrl || this.selected().error) {
        return this.palette().background;
      }
      return this.palette() === dark ? '#13151A' : '#FFFFFF';
    }
    if (this.screen === 'clearData') {
      return this.palette() === dark ? '#101827' : '#F5F7FB';
    }
    return this.palette().background;
  }

  // 深色底和首页壁纸上用白色状态栏文字
  private lightStatusContent(): boolean {
    // 搜索页和书签目录会用页面底色盖住下面的首页
    const covered = (this.panel === 'search' && !this.wide) || !!this.bookmarkPickerTarget;
    return this.fullscreenTab !== 0 || this.palette() === dark ||
      (!covered && (this.incognitoHomeActive() || (this.homeHeroImmersive() && this.homeCover < 2)));
  }

  // 宽屏顶部有标签栏和工具栏，无痕首页有自己的底色，都保持原布局
  private homeHeroImmersive(): boolean {
    return this.screen === 'home' && !this.wide && !this.selected().privateMode;
  }

  private incognitoHomeActive(): boolean {
    return this.screen === 'home' && this.selected().privateMode;
  }

  @Builder
  icon(name: string, size: number = 21, forceLight: boolean = false) {
    Image(icons.get(name) ?? $r('app.media.ic_globe')).width(size).height(size)
      .colorFilter(forceLight || this.palette() === dark ? lightIconFilter : undefined).accessibilityLevel('no');
  }

  @Builder
  iconButton(name: string, label: string, action: () => void, enabled: boolean = true, floating: boolean = false) {
    if (floating && enabled) {
      GlassAction({ dark: this.palette() === dark, label: label,
        icon: icons.get(name) ?? $r('app.media.ic_globe'), onTap: action });
    } else {
      Button({ type: ButtonType.Normal }) {
        this.icon(name);
      }.width(48).height(48).padding(0).borderRadius(14).backgroundColor(Color.Transparent)
        .opacity(enabled ? 1 : 0.42).enabled(enabled).accessibilityText(label).onClick(action);
    }
  }

  @Builder
  floatingNavGlyph(item: Destination, active: boolean, tint: ResourceColor) {
    if (item.view === 'tabs') {
      Stack() {
        SymbolGlyph($r('sys.symbol.square'))
          .fontSize(22)
          .fontColor([tint])
          .renderingStrategy(SymbolRenderingStrategy.SINGLE)
          .accessibilityLevel('no');
        Text(this.tabCount() > 99 ? '99+' : this.tabCount().toString())
          .fontSize(this.tabCount() > 99 ? 6 : 8)
          .fontWeight(FontWeight.Bold)
          .fontColor(tint);
      }
    } else if (item.view === 'home') {
      SymbolGlyph(active ? $r('sys.symbol.house_fill') : $r('sys.symbol.house'))
        .fontSize(22)
        .fontColor([tint])
        .renderingStrategy(SymbolRenderingStrategy.SINGLE)
        .accessibilityLevel('no');
    } else {
      SymbolGlyph(active ? $r('sys.symbol.person_crop_circle_fill_1') : $r('sys.symbol.person'))
        .fontSize(22)
        .fontColor([tint])
        .renderingStrategy(SymbolRenderingStrategy.SINGLE)
        .accessibilityLevel('no');
    }
  }

  private floatingNavTint(active: boolean, forceDark: boolean): ResourceColor {
    if (active) {
      return forceDark || this.palette() === dark ? '#409CFF' : '#0A59F7';
    }
    return forceDark || this.palette() === dark ? '#D9FFFFFF' : '#475569';
  }

  @Builder
  navItem(item: Destination, onGlass: boolean = false, forceDark: boolean = false) {
    Button({ type: onGlass ? ButtonType.Capsule : ButtonType.Normal, stateEffect: true }) {
      if (onGlass) {
        Column({ space: 3 }) {
          this.floatingNavGlyph(item, this.screen === item.view, this.floatingNavTint(this.screen === item.view, forceDark));
          Text(item.title).fontSize(10)
            .fontWeight(this.screen === item.view ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(this.floatingNavTint(this.screen === item.view, forceDark));
        }.justifyContent(FlexAlign.Center);
      } else {
        Column({ space: 3 }) {
          this.navigationIcon(item, 21, forceDark);
          Text(item.title).fontSize(10)
            .fontWeight(this.screen === item.view ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(this.palette().text);
        };
      }
    }.layoutWeight(1).height(onGlass ? 50 : 54)
      .borderRadius(onGlass ? 25 : 12)
      .backgroundColor(onGlass ? Color.Transparent : (this.screen === item.view ? this.palette().selected : Color.Transparent))
      .accessibilityText(item.view === 'tabs' ? '标签页，' + this.tabCount() + ' 个' : item.title)
      .accessibilitySelected(this.screen === item.view)
      .onClick(() => this.choose(item.view));
  }

  private currentConnection(): ConnectionState {
    const tab = this.selected();
    // 放行过的页面一直标为不安全，不等它加载完
    const excepted = !tab.privateMode && certificateExceptions.covers(tab.address);
    return siteConnection(tab.address, excepted ? ConnectionSignal.Rejected : tab.connectionSignal);
  }

  @Builder
  addressBar(editable: boolean = true) {
    Stack({ alignContent: Alignment.BottomStart }) {
      if (editable && this.inlineSearch()) {
        Row({ space: 9 }) {
          this.icon('search', 18);
          TextInput({ placeholder: '搜索或输入网址', text: this.query })
            .id('address-input').layoutWeight(1).height(44).padding({ left: 0, right: 0 }).fontSize(14)
            .fontColor(this.palette().text).placeholderColor(this.palette().secondary)
            .backgroundColor(Color.Transparent).enterKeyType(EnterKeyType.Go)
            .onAppear(() => { this.getUIContext().getFocusController().requestFocus('address-input'); })
            .onChange(value => { this.query = value; this.problem = ''; })
            .onSubmit(() => this.go(this.query));
          Button('取消', { type: ButtonType.Normal }).height(44).padding({ left: 8, right: 8 }).fontSize(14)
            .fontColor(this.palette().accent).backgroundColor(Color.Transparent)
            .accessibilityText('取消搜索').onClick(() => { this.panel = ''; });
        }.width('100%').height(48).padding({ left: 14, right: 6 });
      } else {
        Row({ space: 4 }) {
          if (this.screen === 'web') {
            Row() {
              SiteBadge({ dark: this.palette() === dark, state: this.currentConnection(), onOpen: () => { this.panel = 'site'; } });
            }.bindPopup(this.panel === 'site', this.sitePopupOptions());
          }
          Button({ type: ButtonType.Normal }) {
            Row({ space: 9 }) {
              if (this.screen !== 'web') {
                this.icon('search', 18);
              }
              Text(this.screen === 'web' ? this.selected().address : '搜索或输入网址')
                .fontColor(this.palette().secondary).fontSize(14).maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1);
            }.width('100%').padding({ left: this.screen === 'web' ? 0 : 14, right: 14 });
          }.layoutWeight(1).height(48).padding(0).borderRadius(24).backgroundColor(Color.Transparent)
            .accessibilityText('搜索或输入网址').onClick(() => this.search())
            .priorityGesture(LongPressGesture().onAction(() => this.copyCurrentAddress()));
        }.width('100%').height(48).padding({ left: this.screen === 'web' ? 5 : 0 });
      }
      if (this.screen === 'web') {
        LoadIndicator({ progress: this.selected().progress, interrupted: this.selected().loadStopped || !!this.selected().error,
          address: this.selected().id + ':' + this.selected().address,
          accent: this.palette().accent, track: this.palette().selected });
      }
    }.id(editable ? 'address-bar' : 'home-search')
      .onAreaChange(() => {
        if (editable && this.inlineSearch()) {
          this.measureAddressBar();
        }
      }).height(48).layoutWeight(1).backgroundColor(this.palette().surface).borderRadius(24).clip(true)
      .border({ width: this.screen === 'web' && !this.floatingToolbar ? 1 : 0, color: this.palette().secondary });
  }

  @Builder
  navigationIcon(item: Destination, size: number, forceDark: boolean = false) {
    if (item.view === 'tabs') {
      this.tabIcon(size, false, forceDark);
    } else {
      this.icon(item.icon, size, forceDark);
    }
  }

  @Builder
  tabIcon(size: number = 23, glass: boolean = false, forceDark: boolean = false) {
    Stack() {
      if (glass) {
        GlassSymbol({ symbol: $r('sys.symbol.square'), glyphSize: size + 1 });
      } else {
        this.icon('tabs', size, forceDark);
      }
      Text(this.tabCount() > 99 ? '99+' : this.tabCount().toString()).fontSize(this.tabCount() > 99 ? 6 : 8)
        .fontWeight(FontWeight.Bold).fontColor(glass ? $r('sys.color.font_primary') : forceDark ? '#F1F5F9' : this.palette().text).margin({ top: glass ? 0 : 5 });
    }
  }

  @Builder
  tabButton(glass: boolean = false) {
    Button({ type: ButtonType.Normal }) {
      Stack() {
        this.tabIcon(23, glass);
      }.width('100%').height('100%').borderRadius(14);
    }.width(48).height(48).padding(0).borderRadius(14).backgroundColor(Color.Transparent)
      .accessibilityText('标签页，' + this.tabCount() + ' 个').onClick(() => this.choose('tabs'));
  }

  private isBookmarked(): boolean {
    return this.bookmarks.some(item => item.address === this.selected().address && item.address !== '');
  }

  @Builder
  bookmarkButton(glass: boolean = false) {
    Button({ type: ButtonType.Normal }) {
      Stack() {
        if (glass && this.isBookmarked()) {
          // 图标压在固定的选中底色上，不能用会随材质反色的系统色
          SymbolGlyph($r('sys.symbol.bookmark_fill')).fontSize(22).fontColor([this.palette().text])
            .renderingStrategy(SymbolRenderingStrategy.SINGLE).accessibilityLevel('no');
        } else if (glass) {
          GlassSymbol({ symbol: $r('sys.symbol.bookmark') });
        } else if (this.isBookmarked()) {
          Image($r('app.media.ic_bookmark_saved')).width(21).height(21).accessibilityLevel('no');
        } else {
          this.icon('bookmark');
        }
      }.width('100%').height('100%').borderRadius(14)
        .backgroundColor(this.isBookmarked() ? this.palette().selected : Color.Transparent);
    }.width(48).height(48).padding(0).borderRadius(14).backgroundColor(Color.Transparent)
      .accessibilityText(this.isBookmarked() ? '取消收藏' : '添加书签')
      .accessibilitySelected(this.isBookmarked()).onClick(() => this.toggleBookmark())
      // 设置等页面背后可能还开着网页，不能隔着页面改它的书签
      .opacity(this.screen === 'web' ? 1 : 0.42).enabled(this.screen === 'web');
  }

  @Builder
  historyControls(glass: boolean = false) {
    Button({ type: ButtonType.Normal }) {
      if (glass) {
        GlassSymbol({ symbol: $r('sys.symbol.chevron_left') });
      } else {
        this.icon('back');
      }
    }.width(48).height(48).padding(0).backgroundColor(Color.Transparent)
      .opacity(this.webCanGoBack ? 1 : 0.42).enabled(this.webCanGoBack)
      .accessibilityText('后退').onClick(() => this.navigate('back'));
    Button({ type: ButtonType.Normal }) {
      if (glass) {
        GlassSymbol({ symbol: $r('sys.symbol.chevron_right') });
      } else {
        this.icon('forward');
      }
    }.width(48).height(48).padding(0).backgroundColor(Color.Transparent)
      .opacity(this.webCanGoForward ? 1 : 0.42).enabled(this.webCanGoForward)
      .accessibilityText('前进').onClick(() => this.navigate('forward'));
  }

  private tabCountLabel(): string {
    return this.tabCount() > 99 ? '99+' : this.tabCount().toString();
  }

  @Builder
  homeButton() {
    Button({ type: ButtonType.Normal }) {
      this.icon('home');
    }.width(48).height(48).padding(0).borderRadius(14).backgroundColor(Color.Transparent)
      .accessibilityText('主页').onClick(() => this.createTab(this.selected().privateMode));
  }

  // 网页里弹出网页菜单，其他页面打开应用菜单
  @Builder
  moreButton(floating: boolean = false) {
    if (this.screen === 'web') {
      Stack() {
        if (floating) {
          Button({ type: ButtonType.Normal }) {
            GlassSymbol({ symbol: $r('sys.symbol.ellipsis_circle') });
          }.width(48).height(48).padding(0).backgroundColor(Color.Transparent)
            .accessibilityText('更多功能').onClick(() => { this.panel = 'webMenu'; });
        } else {
          this.iconButton('more', '更多功能', () => { this.panel = 'webMenu'; });
        }
      }.width(48).height(48).bindMenu(this.panel === 'webMenu', this.webMenu(), glassMenuOptions(this.palette() === dark,
        () => { if (this.panel === 'webMenu') { this.panel = ''; } }))
        .bindPopup(this.settingsPopupVisible('userAgent'), this.settingsPopupOptions('userAgent'));
    } else {
      this.iconButton('more', '更多功能', () => this.choose('menu'));
    }
  }

  @Builder
  wideChrome() {
    Column() {
      Row({ space: 8 }) {
        Stack() {
          Image($r('app.media.home_brand')).width(36).height(32).objectFit(ImageFit.Contain).accessibilityText('星域');
        }.width(WIDE_TAB_ROW_HEIGHT).height(WIDE_TAB_ROW_HEIGHT).borderRadius(12)
          .backgroundColor(this.palette().surface);
        Row() {
          this.desktopTabs();
        }.layoutWeight(1);
      }.width('100%').height(WIDE_TAB_ROW_HEIGHT);
      Row({ space: 2 }) {
        this.homeButton();
        this.historyControls();
        LoadAction({ progress: this.selected().progress, attached: this.selected().attached || this.selected().rendererExited,
          dark: this.palette() === dark, onTap: () => this.navigate('refresh') });
        this.bookmarkButton();
        Row() {
          this.addressBar();
        }.layoutWeight(1).padding({ left: 6, right: 6 });
        this.moreButton();
      }.width('100%').height(56);
    }.width('100%');
  }

  @Builder
  browserControls(floating: boolean = false) {
    Row() {
      this.historyControls(floating);
      LoadAction({ progress: this.selected().progress, attached: this.selected().attached || this.selected().rendererExited,
        dark: this.palette() === dark, glass: floating, onTap: () => this.navigate('refresh') });
      this.tabButton(floating);
      this.bookmarkButton(floating);
      this.moreButton(floating);
    }.width('100%').height(floating ? WEB_TOOLBAR_HEIGHT : '100%')
      .justifyContent(FlexAlign.SpaceEvenly);
  }

  @Builder
  desktopTabs() {
    Row({ space: 8 }) {
      Scroll() {
        Row({ space: 4 }) {
          ForEach(this.tabs.filter(tab => tab.privateMode === this.selected().privateMode), (tab: BrowserTab) => {
            Row() {
              Button(tab.title).type(ButtonType.Normal).fontSize(13).fontColor(this.palette().text)
                .backgroundColor(Color.Transparent).layoutWeight(1).height(48)
                .onClick(() => this.activate(tab));
              this.iconButton('close', '关闭 ' + tab.title, () => this.closeTab(tab));
            }.width(190).borderRadius(9).backgroundColor(tab.id === this.active ? this.palette().selected : this.palette().surface);
          }, (tab: BrowserTab) => tab.id + ':' + tab.title);
        }.padding({ left: 8 });
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
        .layoutWeight(1).align(Alignment.Start);
      GlassAction({ dark: this.palette() === dark, label: '标签页，' + this.tabCount() + ' 个', badge: this.tabCountLabel(),
        onTap: () => this.choose('tabs') });
      GlassAction({ dark: this.palette() === dark, label: '新建标签页并打开主页', symbol: $r('sys.symbol.plus'),
        onTap: () => this.createTab(this.selected().privateMode) });
    }.height(48).width('100%').padding({ right: 8 });
  }

  @Builder
  titleBar(title: string, actionIcon: string = '', actionLabel: string = '', action: () => void = () => {}) {
    Row() {
      this.iconButton('back', '返回', () => this.back());
      Text(title).fontSize(22).fontWeight(FontWeight.Bold).fontColor(this.palette().text).layoutWeight(1);
      if (actionIcon) {
        this.iconButton(actionIcon, actionLabel, action);
      }
    }.height(54).width('100%').padding({ right: 8 });
  }

  @Builder
  home() {
    if (this.selected().privateMode) {
      IncognitoHome({
        wide: this.wide,
        trackingProtection: this.trackingProtection,
        onSearch: () => this.search(),
        onExit: () => this.activate(this.ordinarySelection()),
        onOpenPrivacy: () => this.choose('privacy')
      });
    } else {
      Stack({ alignContent: Alignment.Top }) {
      Scroll(this.homeScroller) {
        Column({ space: 12 }) {
          Stack() {
            Image($r('app.media.wallpaper')).width('100%').height('100%').objectFit(ImageFit.Cover)
              .accessibilityLevel('no');
            Column({ space: 10 }) {
              if (!this.wide) {
                Row() {
                  Blank();
                  this.tabButton();
                  this.iconButton('more', '更多功能', () => this.choose('menu'));
                }.width('100%');
              }
              Row({ space: 10 }) {
                Image($r('app.media.home_brand')).width(this.wide ? 72 : 60).height(this.wide ? 60 : 52).objectFit(ImageFit.Contain)
                  .accessibilityLevel('no');
                Text('星域').fontSize(this.wide ? 43 : 32).fontWeight(FontWeight.Bold).fontColor(Color.White);
              }
              Text('鸿蒙原生浏览器').fontSize(14).fontColor('#EDF2FF');
              Row() { this.addressBar(false); }.width('100%').constraintSize({ maxWidth: 660 }).margin({ top: 8 });
            }.width('100%').padding({ left: 16, right: 16, bottom: 16, top: this.wide ? 20 : this.statusInset() });
          }.height(this.wide ? 230 : 218 + this.statusInset()).width('100%');
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.sites, (site: Shortcut) => {
              Button({ type: ButtonType.Normal }) {
                Column({ space: 4 }) {
                  Text(site.mark).fontSize(14).fontWeight(FontWeight.Bold).fontColor(Color.White).textAlign(TextAlign.Center)
                    .width(this.wide ? 49 : 42).height(this.wide ? 49 : 42).backgroundColor(site.color).borderRadius(13);
                  Text(site.title).fontSize(10).fontColor(this.palette().text).maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis });
                }
              }.width(this.wide ? '10%' : '20%').height(64).padding(0).backgroundColor(Color.Transparent)
                .accessibilityText(site.title).onClick(() => this.go(site.address))
                .gesture(LongPressGesture().onAction(() => {
                  this.getUIContext().getPromptAction().showDialog({
                    title: '移除快捷网站', message: site.title, buttons: [
                      { text: '取消', color: this.palette().text }, { text: '移除', color: this.palette().accent }
                    ]
                  }).then(result => {
                    if (result.index === 1) {
                      this.sites = this.sites.filter(item => item.address !== site.address);
                      this.save('sites', JSON.stringify(this.sites));
                    }
                  }).catch(() => {});
                }));
            }, (site: Shortcut) => site.address);
            if (this.sites.length < 19) {
              Column({ space: 3 }) {
                GlassAction({ dark: this.palette() === dark, label: '添加快捷网站', symbol: $r('sys.symbol.plus'),
                  onTap: () => this.openForm('shortcut') });
                Text('添加').fontSize(10).fontColor(this.palette().text).accessibilityLevel('no');
              }.width(this.wide ? '10%' : '20%').height(64).justifyContent(FlexAlign.Center);
            }
          }.width('100%').padding({ left: 12, right: 12 });
          if (this.recommendations) {
            Column({ space: 8 }) {
              Text('推荐网站').fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.palette().text).width('100%');
              Button({ type: ButtonType.Normal }) {
                Stack({ alignContent: Alignment.BottomStart }) {
                  Image($r('app.media.mountain')).width('100%').height('100%').objectFit(ImageFit.Cover)
                    .accessibilityLevel('no');
                  Column({ space: 4 }) {
                    Text('HarmonyOS 开发者').fontSize(17).fontWeight(FontWeight.Bold).fontColor(Color.White).width('100%');
                    Text('探索鸿蒙应用开发指南').fontSize(12).fontColor('#EDF2FF').width('100%');
                  }.width('100%').padding(12).backgroundColor('#C0111A32');
                }.width('100%').height('100%').borderRadius(12).clip(true);
              }.type(ButtonType.Normal).width('100%').height(this.wide ? 172 : 130).padding(0)
                .backgroundColor(Color.Transparent).onClick(() => this.go('https://developer.huawei.com/consumer/cn/'));
              this.listAction('globe', 'ArkWeb 使用指南', 'HarmonyOS 开发者文档',
                () => this.go('https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/web-incognito-mode/'),
                this.cachedFavicon('https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/web-incognito-mode/', false, this.faviconRevision));
            }.width('100%').padding(12).backgroundColor(this.palette().surface).borderRadius(18);
          }
          if (this.wide) {
            Column({ space: 8 }) {
              Text('快捷功能').fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.palette().text).width('100%');
              Row() {
                this.navItem(new Destination('profile', 'user', '我的'));
                this.navItem(new Destination('downloads', 'download', '下载'));
                this.navItem(new Destination('privacy', 'shield', '隐私'));
                this.navItem(new Destination('settings', 'settings', '设置'));
              }.width('100%');
            }.width('100%').padding(12).backgroundColor(this.palette().surface).borderRadius(18);
          }
          if (this.wide || this.history.length) {
            Column({ space: 8 }) {
              Text('继续浏览').fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.palette().text).width('100%');
              if (!this.history.length) {
                Text('访问过的普通网页将显示在这里').fontSize(14).fontColor(this.palette().secondary).width('100%');
              }
              ForEach(this.history.slice(0, 5), (item: PageRecord) => {
                this.listAction('globe', item.title, item.address, () => this.go(item.address),
                  this.cachedFavicon(item.address, false, this.faviconRevision));
              }, (item: PageRecord) => item.id + ':' + this.cachedFavicon(item.address, false, this.faviconRevision));
            }.width('100%').padding(14).backgroundColor(this.palette().surface).borderRadius(18);
          }
        }.width('100%').padding({ bottom: this.wide ? 16 : 84 });
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(this.navInset()).width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top)
        .onAppear(() => { this.homeCover = 0; })
        .onDidScroll(() => {
          const offset = this.homeScroller.currentOffset().yOffset;
          this.homeCover = offset > HOME_HERO_COVER ? 2 : offset > HOME_SCROLL_COVER ? 1 : 0;
        });
      // 正文和按钮不和时间电量叠在一起
      if (this.homeCover > 0 && this.homeHeroImmersive()) {
        Row().width('100%').height(this.statusInset())
          .backgroundColor(this.homeCover === 1 ? HOME_HERO_SHADE : this.palette().background);
      }
      }.width('100%').height('100%');
    }
  }

  @Builder
  listAction(iconName: string, title: string, detail: string, action: () => void, siteIcon: string = '') {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 10 }) {
        Stack() {
          if (siteIcon) {
            Image(siteIcon).width(20).height(20).borderRadius(4).objectFit(ImageFit.Contain).accessibilityLevel('no');
          } else {
            this.icon(iconName, 19);
          }
        }.width(34).height(34).borderRadius(10).backgroundColor(this.palette().selected);
        Column({ space: 3 }) {
          Text(title).width('100%').fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.palette().text)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          if (detail) {
            Text(detail).width('100%').fontSize(12).fontColor(this.palette().secondary)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          }
        }.layoutWeight(1);
        this.icon('chevron', 15);
      }.width('100%').padding({ left: 8, right: 8 });
    }.width('100%').constraintSize({ minHeight: 52 }).backgroundColor(this.palette().surface).borderRadius(12)
      .onClick(action);
  }

  @Builder
  empty(iconName: string, title: string, detail: string) {
    Column({ space: 10 }) {
      this.icon(iconName, 38);
      Text(title).fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.palette().text);
      Text(detail).fontSize(14).fontColor(this.palette().secondary).textAlign(TextAlign.Center);
    }.width('100%').padding({ left: 18, right: 18, top: 24, bottom: 24 })
      .backgroundColor(this.palette().surface).borderRadius(18);
  }

  @Builder
  filterInput(placeholder: string) {
    TextInput({ placeholder, text: this.filter }).height(48).layoutWeight(1)
      .fontColor(this.palette().text).placeholderColor(this.palette().secondary)
      .backgroundColor(this.palette().surface).onChange(value => { this.filter = value; });
  }

  @Builder
  library(bookmark: boolean) {
    Column() {
      this.titleBar(bookmark ? '书签' : this.selected().privateMode ? '无痕历史记录' : '历史记录', bookmark ? 'plus' : 'trash',
        bookmark ? '新建文件夹' : '清除历史记录',
        () => { if (bookmark) { this.beginBookmarkFolder(true); } else { this.panel = 'clear'; } });
      Column({ space: 12 }) {
        if (bookmark) {
          Button(this.bookmarkFolderLabel(this.folder), { type: ButtonType.Normal })
            .fontSize(14).fontColor(this.palette().secondary).width('100%').height(44)
            .backgroundColor(this.palette().surface).borderRadius(12).accessibilityText('查看书签目录')
            .onClick(() => this.openBookmarkFolderPicker('browse'));
        }
        Row({ space: 8 }) {
          this.filterInput(bookmark ? '搜索书签' : '搜索历史记录');
          Button(this.ascending ? '名称排序' : '默认排序').height(48)
            .backgroundColor(this.palette().surface).fontColor(this.palette().text)
            .onClick(() => { this.ascending = !this.ascending; });
        }.width('100%');
        Scroll() {
          Column({ space: 8 }) {
            if (!this.records(bookmark).length) {
              this.empty(bookmark ? 'bookmark' : 'history', this.filter ? '没有匹配结果' :
                bookmark ? '暂无书签' : '没有浏览记录',
                bookmark ? '添加网页或新建文件夹' : '新访问的网页将显示在对应模式的历史中');
            }
            ForEach(this.records(bookmark), (record: PageRecord) => {
              Row() {
                if (bookmark && record.address) {
                  Column() {
                    this.listAction('bookmark', record.title, record.address, () => this.go(record.address));
                  }.layoutWeight(1).bindContextMenu(this.bookmarkActions(record), ResponseType.LongPress);
                } else if (bookmark) {
                  Column() {
                    this.listAction('folder', record.title, '文件夹', () => {
                      this.folder = record.id;
                      this.filter = '';
                    });
                  }.layoutWeight(1).bindContextMenu(this.bookmarkFolderActions(record), ResponseType.LongPress);
                } else {
                  Column() {
                    this.listAction('history', record.title,
                      new Date(record.time).toLocaleDateString() + ' · ' + record.address,
                      () => this.go(record.address), this.historyIcon(record.address, this.faviconRevision));
                  }.layoutWeight(1);
                }
                this.iconButton('close', '删除 ' + record.title, () => this.removeRecord(record, bookmark));
              }.width('100%').backgroundColor(this.palette().surface).borderRadius(12);
            }, (record: PageRecord) => record.id + ':' + record.time + ':' + record.title + ':' + record.address);
          }.width('100%');
        }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(12 + this.navInset()).layoutWeight(1).width('100%').align(Alignment.Top);
      }.layoutWeight(1).padding({ left: 14, right: 14, bottom: 0 }).constraintSize({ maxWidth: 980 }).width('100%');
    }.width('100%').height('100%');
  }

  @Builder
  tabManagerAction(icon: Resource, title: string, action: () => void) {
    Button({ type: ButtonType.Normal }) {
      Column({ space: 2 }) {
        SymbolGlyph(icon).fontSize(20).fontColor([this.palette().text]).accessibilityLevel('no');
        Text(title).fontSize(11).fontColor(this.palette().secondary);
      }.justifyContent(FlexAlign.Center);
    }.layoutWeight(1).height(48).padding(0).borderRadius(12).backgroundColor(Color.Transparent)
      .accessibilityText(title).onClick(action);
  }

  @Builder
  tabManagerActions() {
    Stack({ alignContent: Alignment.Top }) {
      Row().width('100%').height('100%').backgroundColor(this.palette().surface)
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM]).hitTestBehavior(HitTestMode.None);
      Row() {
        this.tabManagerAction($r('sys.symbol.trash'), '全部关闭', () => { this.panel = 'closeTabs'; });
        this.tabManagerAction($r('sys.symbol.plus'), '新建标签', () => this.createTab(this.privateList));
        this.tabManagerAction($r('sys.symbol.chevron_left'), '返回', () => this.back());
      }.width('100%').height(48).constraintSize({ maxWidth: 620 });
    }.width('100%').height(48 + this.navInset());
  }

  private readonly tabScroller: Scroller = new Scroller();
  private readonly homeScroller: Scroller = new Scroller();
  // 0 未滚动，1 仍在壁纸上，2 已滚过壁纸
  @State private homeCover: number = 0;
  @StorageProp('statusBarHeight') private statusBarPx: number = 0;
  @StorageProp('navigationBarHeight') private navBarPx: number = 0;

  private visibleTabs(): BrowserTab[] {
    return newestFirst(this.tabs.filter(tab => tab.privateMode === this.privateList &&
      this.matches(tab.title + ' ' + tab.address)));
  }

  private locateActiveTab(): void {
    const index = this.visibleTabs().findIndex(tab => tab.id === this.active);
    this.tabScroller.scrollToIndex(Math.max(0, index), false, ScrollAlign.AUTO);
  }

  @Builder
  tabModeButton(label: string, privateMode: boolean) {
    Button(label + ' · ' + this.tabs.filter(tab => tab.privateMode === privateMode).length)
      .layoutWeight(1).height(42).fontSize(15)
      .fontWeight(this.privateList === privateMode ? FontWeight.Bold : FontWeight.Medium)
      .responseRegion({ x: 0, y: -3, width: '100%', height: 48 })
      .backgroundColor(this.privateList !== privateMode ? Color.Transparent :
        this.palette() === dark ? '#38FFFFFF' : '#24376BF0')
      .fontColor($r('sys.color.font_primary'))
      .accessibilitySelected(this.privateList === privateMode)
      .onClick(() => { this.privateList = privateMode; this.locateActiveTab(); });
  }

  @Builder
  tabModeSwitch() {
    Row({ space: 2 }) {
      this.tabModeButton('普通', false);
      this.tabModeButton('无痕', true);
    }.width('100%').height('100%').padding({ left: 3, right: 3 });
  }

  // 浮在标签列表上方，自身不带底色，让卡片从光感材质后面穿过。
  @Builder
  tabsHeader() {
    Row({ space: 8 }) {
      if (this.tabSearchVisible) {
        Stack() {
          GlassSurface({ dark: this.palette() === dark, radius: 24 });
          TextInput({ placeholder: '搜索标签页', text: this.filter }).width('100%').height(48)
            .fontColor($r('sys.color.font_primary')).backgroundColor(Color.Transparent).defaultFocus(true)
            .enterKeyType(EnterKeyType.Search).onChange(value => { this.filter = value; });
        }.layoutWeight(1).height(48);
        GlassAction({ dark: this.palette() === dark, label: '关闭标签页搜索', symbol: $r('sys.symbol.xmark'),
          onTap: () => { this.tabSearchVisible = false; this.filter = ''; } });
      } else {
        Column() {
          GlassSurface({ dark: this.palette() === dark, radius: 24 }) {
            this.tabModeSwitch();
          }
        }.layoutWeight(1).height(48);
        GlassAction({ dark: this.palette() === dark, label: '搜索标签页', symbol: $r('sys.symbol.magnifyingglass'),
          onTap: () => { this.tabSearchVisible = true; } });
      }
    }.width('100%').height(TABS_HEADER_HEIGHT).padding({ left: 12, right: 12 })
      .hitTestBehavior(HitTestMode.None);
  }

  @Builder
  tabsPage() {
    Column() {
      Stack({ alignContent: Alignment.Top }) {
        Column() {
        Grid(this.tabScroller) {
            ForEach(this.visibleTabs(),
              (tab: BrowserTab) => {
                GridItem() {
                Column() {
                  Row() {
                    Text(tab.title).fontSize(13).fontColor(this.palette().text).maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1);
                    this.iconButton('close', '关闭 ' + tab.title, () => this.closeTab(tab));
                  }.width('100%').padding({ left: 8 });
                  Button({ type: ButtonType.Normal }) {
                    if (this.tabPreviewUri(tab)) {
                      Image(this.tabPreviewUri(tab)).width('100%').height('100%')
                        .objectFit(ImageFit.Cover).accessibilityLevel('no');
                    } else if (!tab.address && tab.privateMode) {
                      Column({ space: 8 }) {
                        Stack() {
                          Stack()
                            .width(42).height(42).borderRadius(13)
                            .backgroundColor('#1AFFFFFF')
                            .border({ width: 0.5, color: '#33FFFFFF' })
                            .shadow({ radius: 14, color: '#666366F1', offsetX: 0, offsetY: 4 });
                          Image($r('app.media.ic_incognito')).width(24).height(24)
                            .colorFilter(lightIconFilter).accessibilityLevel('no');
                        }
                        Text('无痕浏览').fontSize(13).fontWeight(FontWeight.Bold).fontColor('#F8FAFC');
                        Row() {
                          Row().width(8).height(8).borderRadius(4).backgroundColor('#4DFFFFFF');
                          Row().width('55%').height(4).borderRadius(2).backgroundColor('#33FFFFFF').margin({ left: 6 });
                        }
                        .width('78%').height(20).padding({ left: 8, right: 8 }).borderRadius(10)
                        .backgroundColor('#12FFFFFF').border({ width: 0.5, color: '#24FFFFFF' });
                        Column({ space: 5 }) {
                          Row({ space: 5 }) {
                            Row().layoutWeight(1).height(20).borderRadius(6).backgroundColor('#10FFFFFF');
                            Row().layoutWeight(1).height(20).borderRadius(6).backgroundColor('#10FFFFFF');
                          }.width('78%');
                          Row({ space: 5 }) {
                            Row().layoutWeight(1).height(20).borderRadius(6).backgroundColor('#10FFFFFF');
                            Row().layoutWeight(1).height(20).borderRadius(6).backgroundColor('#10FFFFFF');
                          }.width('78%');
                        }.margin({ top: 4 });
                      }
                      .width('100%').height('100%').justifyContent(FlexAlign.Center)
                      .linearGradient({
                        angle: 180,
                        colors: [['#0C0D14', 0], ['#141524', 0.55], ['#0D0E17', 1]]
                      });
                    } else if (!tab.address) {
                      Column() {
                        Stack({ alignContent: Alignment.Center }) {
                          Image($r('app.media.wallpaper')).width('100%').height('100%')
                            .objectFit(ImageFit.Cover).accessibilityLevel('no');
                          Column({ space: 5 }) {
                            Row({ space: 6 }) {
                              Image($r('app.media.home_brand')).width(22).height(20)
                                .objectFit(ImageFit.Contain).accessibilityLevel('no');
                              Text('星域').fontSize(15).fontWeight(FontWeight.Bold).fontColor(Color.White);
                            }
                            Row({ space: 5 }) {
                              SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(9).fontColor(['#64748B'])
                                .accessibilityLevel('no');
                              Text('搜索或输入网址').fontSize(9).fontColor('#475569').maxLines(1);
                            }
                            .width('78%').height(20).padding({ left: 8, right: 8 }).borderRadius(10)
                            .backgroundColor('#E6FFFFFF');
                          }
                          .width('100%').height('100%').justifyContent(FlexAlign.Center)
                          .backgroundColor('#330C1224');
                        }.width('100%').height('62%');
                        Column({ space: 8 }) {
                          Row({ space: 8 }) {
                            Row().width(16).height(16).borderRadius(5).backgroundColor('#3B82F6');
                            Row().width(16).height(16).borderRadius(5).backgroundColor('#10B981');
                            Row().width(16).height(16).borderRadius(5).backgroundColor('#F59E0B');
                            Row().width(16).height(16).borderRadius(5).backgroundColor('#8B5CF6');
                          }.justifyContent(FlexAlign.Center).width('100%');
                          Row().width('68%').height(14).borderRadius(5)
                            .backgroundColor(this.palette() === dark ? '#24FFFFFF' : '#14172A5E');
                        }
                        .width('100%').height('38%').justifyContent(FlexAlign.Center)
                        .backgroundColor(this.palette().surface);
                      }.width('100%').height('100%');
                    } else {
                      Column({ space: 8 }) {
                        if (this.cachedFavicon(tab.address, tab.privateMode, this.faviconRevision)) {
                          Image(this.cachedFavicon(tab.address, tab.privateMode, this.faviconRevision))
                            .width(34).height(34).borderRadius(8).objectFit(ImageFit.Contain)
                            .accessibilityLevel('no');
                        } else {
                          this.icon('globe', 34);
                        }
                        Text(tab.title).fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.palette().text)
                          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.Center)
                          .padding({ left: 10, right: 10 });
                      }.width('100%').height('100%').justifyContent(FlexAlign.Center);
                    }
                  }.width('100%').height(this.wide ? 180 : 196).padding(0)
                    .backgroundColor(this.palette().selected).borderRadius(12).clip(true).accessibilityText(tab.title)
                    .onClick(() => this.activate(tab));
                }.width('100%').padding(4)
                  .backgroundColor(this.palette().surface).borderRadius(14)
                  .border({ width: 1, color: tab.id === this.active ? this.palette().accent : Color.Transparent });
                }
              }, (tab: BrowserTab) => tab.id + ':' + tab.title);
        }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).columnsTemplate(this.wide ? '1fr 1fr 1fr 1fr' : '1fr 1fr')
          .columnsGap(8).rowsGap(10).layoutWeight(1).width('100%')
          .contentStartOffset(TABS_HEADER_HEIGHT)
          .onAppear(() => this.locateActiveTab());
        }.width('100%').height('100%').padding({ left: 12, right: 4 });
        this.tabsHeader();
      }.layoutWeight(1).width('100%');
      this.tabManagerActions();
    }.width('100%').height('100%');
  }

  private accountAvatarChanged(): void {
    this.avatarFailed = false;
  }

  private async clearSelectedBrowsingData(): Promise<void> {
    if (this.clearingData || (!this.clearHistory && !this.clearCache && !this.clearCookies && !this.clearSiteStorage)) {
      return;
    }
    this.clearingData = true;
    const failed: string[] = [];
    try {
      if (this.clearHistory) {
        try {
          if (!this.data) {
            throw new Error('Browser storage unavailable');
          }
          await Promise.all([this.data.write('history', '[]'), this.data.write('private_history', '[]')]);
          this.adoptHostIcons();
          this.history = [];
          this.privateHistory = [];
          this.normalIconGeneration++;
          this.privateIconGeneration++;
          this.pruneHistoryIcons(false);
          this.pruneHistoryIcons(true);
          this.clearHistory = false;
        } catch {
          failed.push('浏览历史');
        }
      }
      if (this.clearCache) {
        try {
          webview.WebviewController.removeAllCache(true);
          this.clearCache = false;
        } catch {
          failed.push('缓存');
        }
      }
      if (this.clearCookies) {
        try {
          webview.WebCookieManager.clearAllCookiesSync(false);
          this.clearCookies = false;
        } catch {
          failed.push('Cookie');
        }
      }
      if (this.clearSiteStorage) {
        try {
          webview.WebStorage.deleteAllData(false);
          this.clearSiteStorage = false;
        } catch {
          failed.push('网站本地存储');
        }
      }
      this.toast(failed.length ? '未能清除：' + failed.join('、') : '已清除所选浏览数据');
    } finally {
      this.clearingData = false;
    }
  }

  private selectedDataCount(): number {
    return Number(this.clearHistory) + Number(this.clearCache) + Number(this.clearCookies) + Number(this.clearSiteStorage);
  }

  private async confirmBrowsingDataRemoval(): Promise<void> {
    const items: string[] = [];
    if (this.clearHistory) { items.push('浏览历史'); }
    if (this.clearCache) { items.push('缓存的图片和文件'); }
    if (this.clearCookies) { items.push('Cookie'); }
    if (this.clearSiteStorage) { items.push('网站本地存储'); }
    if (!items.length || this.clearingData) {
      return;
    }
    try {
      const choice = await this.getUIContext().getPromptAction().showDialog({
        title: '清除所选数据？',
        message: items.join('、') + (this.clearCookies ? '。清除 Cookie 后，网站可能要求重新登录。' : '。'),
        buttons: [
          { text: '清除', color: this.palette() === dark ? '#FF9DB2' : '#A32845' },
          { text: '取消', color: this.palette().text }
        ]
      });
      if (choice.index === 0 && this.screen === 'clearData') {
        await this.clearSelectedBrowsingData();
      }
    } catch {
      // Dismissing the system dialog leaves the selection unchanged.
    }
  }

  @Builder
  clearDataPage() {
    this.titleBar('清除浏览数据');
    Scroll() {
      Column({ space: 14 }) {
        Column({ space: 8 }) {
          Row({ space: 10 }) {
            Stack() {
              SymbolGlyph($r('sys.symbol.trash'))
                .fontSize(20)
                .fontColor([this.palette() === dark ? '#FDA4AF' : '#BE123C'])
                .renderingStrategy(SymbolRenderingStrategy.SINGLE)
                .accessibilityLevel('no');
            }
            .width(40)
            .height(40)
            .borderRadius(12)
            .backgroundColor(this.palette() === dark ? '#2AF43F5E' : '#16E11D48');
            Column({ space: 2 }) {
              Text('释放设备存储与隐私痕迹')
                .fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.palette().text);
              Text('勾选需要移除的数据项，清除前会再次确认')
                .fontSize(12).fontColor(this.palette().secondary);
            }.layoutWeight(1).alignItems(HorizontalAlign.Start);
          }.width('100%');
        }
        .width('100%')
        .padding(16)
        .borderRadius(20)
        .linearGradient({
          angle: 145,
          colors: this.palette() === dark
            ? [['#251926', 0], ['#191E30', 1]]
            : [['#FFF5F7', 0], ['#FFFFFF', 1]]
        })
        .border({ width: 0.5, color: this.palette() === dark ? '#26FDA4AF' : '#1AE11D48' });

        Column() {
          CompactCheckRow({ label: '浏览历史', detail: '清除普通与无痕历史记录', checked: this.clearHistory,
            disabled: this.clearingData, foreground: this.palette().text, secondary: this.palette().secondary,
            onCheckedChange: checked => { this.clearHistory = checked; } });
          Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
            .margin({ left: 48, right: 16 });
          CompactCheckRow({ label: '缓存的图片和文件', detail: '释放网页资源占用的空间', checked: this.clearCache,
            disabled: this.clearingData, foreground: this.palette().text, secondary: this.palette().secondary,
            onCheckedChange: checked => { this.clearCache = checked; } });
          Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
            .margin({ left: 48, right: 16 });
          CompactCheckRow({ label: 'Cookie', detail: '网站可能要求重新登录', checked: this.clearCookies,
            disabled: this.clearingData, foreground: this.palette().text, secondary: this.palette().secondary,
            onCheckedChange: checked => { this.clearCookies = checked; } });
          Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
            .margin({ left: 48, right: 16 });
          CompactCheckRow({ label: '网站本地存储', detail: '清除网站在设备上保存的设置和数据', checked: this.clearSiteStorage,
            disabled: this.clearingData, foreground: this.palette().text, secondary: this.palette().secondary,
            onCheckedChange: checked => { this.clearSiteStorage = checked; } });
        }
        .width('100%')
        .backgroundColor(this.palette().surface)
        .borderRadius(20)
        .clip(true)
        .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });

        Text('关闭标签页与清除浏览历史互不影响；已保存的书签和下载文件不会被移除。')
          .fontSize(12).lineHeight(18).fontColor(this.palette().secondary)
          .padding({ left: 6, right: 6 });
      }.width('100%').constraintSize({ maxWidth: 680 }).padding({ left: 16, right: 16, top: 8, bottom: 20 });
    }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top);
    Row({ space: 12 }) {
      Text('已选 ' + this.selectedDataCount() + ' 项').fontSize(14)
        .fontWeight(FontWeight.Medium).fontColor(this.palette().secondary).layoutWeight(1);
      Button(this.clearingData ? '正在清除…' : '清除所选数据', { type: ButtonType.Normal, stateEffect: true })
        .constraintSize({ minHeight: 48, minWidth: 144 }).padding({ left: 18, right: 18 }).borderRadius(24)
        .backgroundColor(this.selectedDataCount() === 0 ? this.palette().surface :
          this.palette() === dark ? '#E11D48' : '#BE123C')
        .fontColor(this.selectedDataCount() === 0 ? this.palette().secondary : Color.White)
        .fontWeight(FontWeight.Medium)
        .enabled(!this.clearingData && this.selectedDataCount() > 0)
        .onClick(() => { void this.confirmBrowsingDataRemoval(); });
    }.width('100%').constraintSize({ maxWidth: 680 }).padding({ left: 16, right: 16, top: 10, bottom: 18 + this.navInset() });
  }

  @Builder
  accountCard() {
    Column({ space: 14 }) {
      Row({ space: 14 }) {
        Stack() {
          Image($r('app.media.ic_user')).width(24).height(24)
            .colorFilter(this.palette() === dark ? lightIconFilter : undefined).accessibilityLevel('no');
          if (this.accountAvatar && !this.avatarFailed) {
            Image(this.accountAvatar).width(52).height(52).borderRadius(26).objectFit(ImageFit.Cover)
              .accessibilityLevel('no').onError(() => { this.avatarFailed = true; });
          }
        }
        .width(52).height(52).borderRadius(26)
        .backgroundColor(this.palette() === dark ? '#26376BF0' : '#DDE7FC')
        .border({ width: 1.5, color: this.palette() === dark ? '#408AAFFF' : '#33376BF0' });
        Column({ space: 4 }) {
          Text(this.accountName || '华为账号').fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.palette().text)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%');
          Row({ space: 6 }) {
            Circle().width(6).height(6).fill('#10B981').accessibilityLevel('no');
            Text(this.accountName ? '华为账号 · 已登录' : '已登录星域')
              .fontSize(12).fontColor(this.palette().secondary);
          };
        }.layoutWeight(1).alignItems(HorizontalAlign.Start);
      }.width('100%');
      if (!this.accountName || !this.accountAvatar || this.avatarFailed) {
        Button(this.profilePending ? '正在获取资料…' : '获取头像和昵称', { type: ButtonType.Normal })
          .height(40).width('100%').borderRadius(12)
          .backgroundColor(this.palette() === dark ? '#283B66' : '#E6EEFF')
          .fontSize(13).fontWeight(FontWeight.Medium)
          .fontColor(this.palette() === dark ? '#CFE0FF' : '#2E5AD1')
          .enabled(!this.profilePending)
          .onClick(() => { this.avatarFailed = false; this.onRequestProfile(); });
      }
    }
    .width('100%')
    .padding(16)
    .borderRadius(20)
    .linearGradient({
      angle: 145,
      colors: this.palette() === dark
        ? [['#202F52', 0], ['#19243F', 1]]
        : [['#FFFFFF', 0], ['#EEF3FF', 1]]
    })
    .border({ width: 0.5, color: this.palette() === dark ? '#24FFFFFF' : '#14172A5E' });
  }

  @Builder
  settingsHeading(label: string) {
    Text(label).width('100%').fontSize(12).fontWeight(FontWeight.Medium)
      .fontColor(this.palette().secondary).padding({ left: 12, top: 14, bottom: 6 });
  }

  @Builder
  quickTile(iconName: string, label: string, bg: ResourceColor, iconTint: ResourceColor, action: () => void) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Column({ space: 7 }) {
        Stack() {
          Image(icons.get(iconName) ?? $r('app.media.ic_globe'))
            .width(20)
            .height(20)
            .colorFilter(this.palette() === dark ? lightIconFilter : undefined)
            .accessibilityLevel('no');
        }
        .width(42)
        .height(42)
        .borderRadius(14)
        .backgroundColor(bg)
        .border({ width: 0.5, color: iconTint });
        Text(label)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.palette().text)
          .maxLines(1);
      }.width('100%').padding({ top: 10, bottom: 10 });
    }
    .layoutWeight(1)
    .padding(0)
    .borderRadius(14)
    .backgroundColor(Color.Transparent)
    .accessibilityText(label)
    .onClick(action);
  }

  @Builder
  profile() {
    Column() {
      this.titleBar('我的', 'more', '更多功能', () => this.choose('menu'));
      Scroll() {
        Column({ space: 14 }) {
          this.accountCard();

          // 快捷入口卡片
          Row({ space: 4 }) {
            this.quickTile('star', '书签',
              this.palette() === dark ? '#29F59E0B' : '#18F59E0B',
              this.palette() === dark ? '#40FCD34D' : '#33D97706',
              () => this.choose('bookmarks'));
            this.quickTile('history', '历史',
              this.palette() === dark ? '#296366F1' : '#186366F1',
              this.palette() === dark ? '#40A5B4FC' : '#334F46E5',
              () => this.choose('history'));
            this.quickTile('download', '下载',
              this.palette() === dark ? '#2906B6D4' : '#1806B6D4',
              this.palette() === dark ? '#4067E8F9' : '#330891B2',
              () => this.choose('downloads'));
            this.quickTile('incognito', '无痕',
              this.palette() === dark ? '#298B5CF6' : '#188B5CF6',
              this.palette() === dark ? '#40C4B5FD' : '#337C3AED',
              () => this.createTab(true));
          }
          .width('100%')
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(20)
          .backgroundColor(this.palette().surface)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });

          // 核心设置组
          Column() {
            PreferenceChoice({
              label: '浏览器设置',
              subtitle: '主题、搜索引擎与页面导航',
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.gearshape'),
              iconBg: this.palette() === dark ? '#293B82F6' : '#18376BF0',
              iconColor: this.palette() === dark ? '#93C5FD' : '#2563EB',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => this.choose('settings')
            });
            Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
              .margin({ left: 60, right: 14 });
            PreferenceChoice({
              label: '隐私与安全',
              subtitle: '网站权限与浏览历史',
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.shield_checkered'),
              iconBg: this.palette() === dark ? '#296366F1' : '#186366F1',
              iconColor: this.palette() === dark ? '#A5B4FC' : '#4F46E5',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => this.choose('privacy')
            });
            Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
              .margin({ left: 60, right: 14 });
            PreferenceChoice({
              label: '下载管理',
              subtitle: '查看已下载与导出文件',
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.folder'),
              iconBg: this.palette() === dark ? '#2906B6D4' : '#1806B6D4',
              iconColor: this.palette() === dark ? '#67E8F9' : '#0891B2',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => this.choose('downloads')
            });
          }
          .width('100%')
          .borderRadius(20)
          .clip(true)
          .backgroundColor(this.palette().surface)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });

          // 服务与关于组
          Column() {
            PreferenceChoice({
              label: '多设备同步',
              detail: '尚未接入',
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.arrow_clockwise'),
              iconBg: this.palette() === dark ? '#2910B981' : '#1810B981',
              iconColor: this.palette() === dark ? '#6EE7B7' : '#059669',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => this.choose('sync')
            });
            Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
              .margin({ left: 60, right: 14 });
            PreferenceChoice({
              label: '关于星域',
              detail: '1.12.23',
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.info_circle'),
              iconBg: this.palette() === dark ? '#2964748B' : '#1864748B',
              iconColor: this.palette() === dark ? '#CBD5E1' : '#475569',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => this.choose('about')
            });
          }
          .width('100%')
          .borderRadius(20)
          .clip(true)
          .backgroundColor(this.palette().surface)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });

          // 独立退出登录组
          Stack() {
            PreferenceChoice({
              label: '退出登录',
              subtitle: '结束当前浏览会话',
              grouped: true,
              danger: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.person'),
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => { this.panel = 'signOut'; }
            });
          }
          .width('100%')
          .borderRadius(20)
          .clip(true)
          .backgroundColor(this.palette().surface)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' })
          .bindPopup(this.settingsPopupVisible('signOut'), this.settingsPopupOptions('signOut'));
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 6, bottom: this.wide ? 24 : 96 })
        .constraintSize({ maxWidth: 680 });
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(this.navInset()).width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top);
    }.width('100%').height('100%');
  }

  @Builder
  protectionSwitch(label: string, icon: Resource, value: boolean, change: (enabled: boolean) => void,
    subtitle: string = '', iconBg?: ResourceColor, iconColor?: ResourceColor) {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph(icon)
          .fontSize(18)
          .fontColor([iconColor ?? (this.palette() === dark ? '#A5B4FC' : '#376BF0')])
          .renderingStrategy(SymbolRenderingStrategy.SINGLE)
          .accessibilityLevel('no');
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(iconBg ?? (this.palette() === dark ? '#293B82F6' : '#18376BF0'));
      Column({ space: 2 }) {
        Text(label).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.palette().text);
        if (subtitle) {
          Text(subtitle).fontSize(12).fontColor(this.palette().secondary).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start);
      Toggle({ type: ToggleType.Switch, isOn: value })
        .selectedColor('#376BF0')
        .accessibilityText(label)
        .onChange(change);
    }
    .width('100%')
    .constraintSize({ minHeight: subtitle ? 58 : 52 })
    .padding({ left: 14, right: 14, top: 8, bottom: 8 });
  }

  @Builder
  settings() {
    Column() {
      this.titleBar('设置');
      List({ space: 6 }) {
        ListItem() {
          this.accountCard();
        }.padding({ top: 4, bottom: 6 });
        ListItemGroup({ header: this.settingsHeading('外观与导航') }) {
          ListItem() {
            PreferenceChoice({ label: '外观主题', detail: this.theme === 'auto' ? '跟随系统' : this.theme === 'dark' ? '深色' : '浅色',
              subtitle: '浅色、深色或跟随系统',
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.gearshape'),
              iconBg: this.palette() === dark ? '#296366F1' : '#186366F1',
              iconColor: this.palette() === dark ? '#A5B4FC' : '#4F46E5',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => { this.panel = 'theme'; }
            });
          }.bindPopup(this.settingsPopupVisible('theme'), this.settingsPopupOptions('theme'))
          ListItem() {
            Row({ space: 12 }) {
              Stack() {
                SymbolGlyph($r('sys.symbol.shield_checkered'))
                  .fontSize(18)
                  .fontColor([this.palette() === dark ? '#C4B5FD' : '#6D28D9'])
                  .renderingStrategy(SymbolRenderingStrategy.SINGLE)
                  .accessibilityLevel('no');
              }
              .width(34).height(34).borderRadius(10)
              .backgroundColor(this.palette() === dark ? '#298B5CF6' : '#188B5CF6');
              Column({ space: 2 }) {
                Text('自适应网页深色').fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.palette().text);
                Text('深色主题下自动适配浅色网站').fontSize(12).fontColor(this.palette().secondary);
              }.layoutWeight(1).alignItems(HorizontalAlign.Start);
              Toggle({ type: ToggleType.Switch, isOn: this.forceDarkWeb }).accessibilityText('自适应网页深色')
                .selectedColor('#376BF0')
                .onChange(value => {
                  this.forceDarkWeb = value;
                  this.save('force_dark_web', value.toString());
                });
            }.width('100%').constraintSize({ minHeight: 56 }).padding({ left: 14, right: 14, top: 8, bottom: 8 });
          }
          ListItem() {
            PreferenceChoice({ label: '页面导航菜单', detail: this.floatingToolbar ? '悬浮' : '固定',
              subtitle: this.floatingToolbar ? '滚动网页时自动收起' : '网页工具栏始终显示',
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.square'),
              iconBg: this.palette() === dark ? '#293B82F6' : '#18376BF0',
              iconColor: this.palette() === dark ? '#93C5FD' : '#2563EB',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => { this.panel = 'toolbar'; }
            });
          }.bindPopup(this.settingsPopupVisible('toolbar'), this.settingsPopupOptions('toolbar'))
          ListItem() {
            PreferenceChoice({
              label: '自动关闭标签页',
              detail: this.expiryDays + ' 天',
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.clock'),
              iconBg: this.palette() === dark ? '#298B5CF6' : '#188B5CF6',
              iconColor: this.palette() === dark ? '#C4B5FD' : '#7C3AED',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => {
                this.editingExpiry = false;
                this.panel = 'tabExpiry';
              }
            });
          }.bindPopup(this.settingsPopupVisible('tabExpiry'), this.settingsPopupOptions('tabExpiry'))
          ListItem() {
            Row({ space: 12 }) {
              Stack() {
                SymbolGlyph($r('sys.symbol.house'))
                  .fontSize(18)
                  .fontColor([this.palette() === dark ? '#FCD34D' : '#D97706'])
                  .renderingStrategy(SymbolRenderingStrategy.SINGLE)
                  .accessibilityLevel('no');
              }
              .width(34).height(34).borderRadius(10)
              .backgroundColor(this.palette() === dark ? '#29F59E0B' : '#18F59E0B');
              Column({ space: 2 }) {
                Text('首页推荐').fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.palette().text);
                Text('在首页显示推荐网站卡片').fontSize(12).fontColor(this.palette().secondary);
              }.layoutWeight(1).alignItems(HorizontalAlign.Start);
              Toggle({ type: ToggleType.Switch, isOn: this.recommendations }).accessibilityText('首页推荐')
                .selectedColor('#376BF0')
                .onChange(value => {
                  this.recommendations = value;
                  this.save('recommendations', value.toString());
                });
            }.width('100%').constraintSize({ minHeight: 56 }).padding({ left: 14, right: 14, top: 8, bottom: 8 });
          }
        }
        .backgroundColor(this.palette().surface)
        .borderRadius(20)
        .clip(true)
        .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' })
        .divider({ strokeWidth: 0.5, color: this.palette() === dark ? '#1AFFFFFF' : '#14172A5E', startMargin: 60, endMargin: 14 });

        ListItemGroup({ header: this.settingsHeading('网页与搜索') }) {
          ListItem() {
            PreferenceChoice({
              label: '默认浏览器',
              detail: this.defaultBrowserStatus,
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.globe_and_keyboard'),
              iconBg: this.palette() === dark ? '#2906B6D4' : '#1806B6D4',
              iconColor: this.palette() === dark ? '#67E8F9' : '#0891B2',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => this.openDefaultBrowserSettings()
            });
          }
          ListItem() {
            PreferenceChoice({
              label: '默认搜索引擎',
              detail: this.engine === 'baidu' ? '百度' : 'Bing',
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.magnifyingglass'),
              iconBg: this.palette() === dark ? '#2914B8A6' : '#1814B8A6',
              iconColor: this.palette() === dark ? '#5EEAD4' : '#0D9488',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => { this.panel = 'engine'; }
            });
          }.bindPopup(this.settingsPopupVisible('engine'), this.settingsPopupOptions('engine'))
          ListItem() {
            PreferenceChoice({
              label: '浏览器 UA',
              detail: this.userAgentLabel(),
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.code'),
              iconBg: this.palette() === dark ? '#2964748B' : '#1864748B',
              iconColor: this.palette() === dark ? '#CBD5E1' : '#475569',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => this.choose('userAgentSettings')
            });
          }
        }
        .backgroundColor(this.palette().surface)
        .borderRadius(20)
        .clip(true)
        .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' })
        .divider({ strokeWidth: 0.5, color: this.palette() === dark ? '#1AFFFFFF' : '#14172A5E', startMargin: 60, endMargin: 14 });

        ListItemGroup({ header: this.settingsHeading('账号与应用') }) {
          ListItem() {
            PreferenceChoice({
              label: '密码与自动填充',
              detail: this.passwordMode === 'system' ? '系统密码保险箱' : (this.passwordMode === 'arcanekey' ? '星枢令' : '本地保存'),
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.key'),
              iconBg: this.palette() === dark ? '#29F59E0B' : '#18F59E0B',
              iconColor: this.palette() === dark ? '#FCD34D' : '#B45309',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => { this.passwordsOpen = true; }
            });
          }
          ListItem() {
            PreferenceChoice({
              label: '多设备同步',
              detail: '尚未接入',
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.arrow_clockwise'),
              iconBg: this.palette() === dark ? '#2910B981' : '#1810B981',
              iconColor: this.palette() === dark ? '#6EE7B7' : '#059669',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => this.choose('sync')
            });
          }
          ListItem() {
            PreferenceChoice({
              label: '关于星域',
              detail: '1.12.23',
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.info_circle'),
              iconBg: this.palette() === dark ? '#293B82F6' : '#18376BF0',
              iconColor: this.palette() === dark ? '#93C5FD' : '#2563EB',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => this.choose('about')
            });
          }
        }
        .backgroundColor(this.palette().surface)
        .borderRadius(20)
        .clip(true)
        .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' })
        .divider({ strokeWidth: 0.5, color: this.palette() === dark ? '#1AFFFFFF' : '#14172A5E', startMargin: 60, endMargin: 14 });

        ListItemGroup() {
          ListItem() {
            PreferenceChoice({
              label: '退出登录',
              subtitle: '结束当前浏览会话',
              grouped: true,
              danger: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.person'),
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => { this.panel = 'signOut'; }
            });
          }.bindPopup(this.settingsPopupVisible('signOut'), this.settingsPopupOptions('signOut'))
        }
        .margin({ top: 14 })
        .backgroundColor(this.palette().surface)
        .borderRadius(20)
        .clip(true)
        .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(24 + this.navInset())
      .width('100%')
      .constraintSize({ maxWidth: 680 })
      .layoutWeight(1)
      .padding({ left: 16, right: 16, bottom: 0 })
      .scrollBar(BarState.Off);
    }.width('100%').height('100%');
  }

  private recordBlockedAds(tab: BrowserTab, details: AdsBlockedDetails): void {
    const count = details.adsBlocked.length;
    if (!count) {
      return;
    }
    const reportUrl = isWebAddress(details.url) ? details.url : tab.address;
    tab.adsBlocked += count;
    this.recordBlockStat(tab, reportUrl, 'requests', count);
  }

  private accumulateAdSite(tab: BrowserTab, address: string, requests: number, slots: number): void {
    if (requests > 0) {
      this.recordBlockStat(tab, address, 'requests', requests);
    }
    if (slots > 0) {
      this.recordBlockStat(tab, address, 'slots', slots);
    }
  }

  private recordBlockStat(tab: BrowserTab, address: string, kind: AdBlockKind, count: number): void {
    if (count <= 0) {
      return;
    }
    const current = new AdBlockStatsSnapshot(1, this.adStatsUpdatedAt, this.adStatsTotals, this.adSiteCounts);
    const next = recordAdBlockEvent(current, kind, address, count, tab.privateMode, Date.now());
    this.adStatsTotals = next.totals;
    this.adSiteCounts = next.sites;
    this.adStatsUpdatedAt = next.updatedAt;
    this.scheduleAdStatsSave();
    this.changed();
  }

  private scheduleAdStatsSave(): void {
    if (this.adStatsSaveTimer !== -1) {
      return;
    }
    this.adStatsSaveTimer = setTimeout(() => {
      this.adStatsSaveTimer = -1;
      this.persistAdStats();
    }, 500);
  }

  private flushAdStatsSave(): void {
    if (this.adStatsSaveTimer !== -1) {
      clearTimeout(this.adStatsSaveTimer);
      this.adStatsSaveTimer = -1;
      this.persistAdStats();
    }
  }

  private persistAdStats(): void {
    const snapshot = new AdBlockStatsSnapshot(1, this.adStatsUpdatedAt, this.adStatsTotals, this.adSiteCounts);
    this.save('ad_block_stats', serializeAdBlockStats(snapshot));
  }

  private hasAdRule(id: string): boolean {
    return this.adRules.some(rule => rule.id === id && rule.enabled);
  }

  private async changeAdRule(id: string, enabled: boolean): Promise<void> {
    if (this.adRulesBusy || !this.adRuleLibrary) {
      return;
    }
    this.adRulesBusy = true;
    this.adRulesStatus = '';
    try {
      await this.adRuleLibrary.toggle(id, enabled);
      this.adRulesStatus = '规则已应用，刷新已打开的网页可查看效果';
    } catch {
      this.adRuleControlRevision++;
      this.adRulesStatus = '未能更改规则，可重试';
    } finally {
      this.adRules = this.adRuleLibrary.rows();
      this.adRulesBusy = false;
    }
  }

  private async updateAdRules(): Promise<void> {
    if (this.adRulesBusy || !this.adRuleLibrary) {
      return;
    }
    this.adRulesBusy = true;
    this.adRulesStatus = '';
    try {
      const failed = await this.adRuleLibrary.update();
      this.adRulesStatus = failed ? failed + ' 套规则更新失败，继续使用已有版本' : '规则已更新';
    } catch {
      this.adRulesStatus = '暂时无法应用更新，可重试';
    } finally {
      this.adRules = this.adRuleLibrary.rows();
      this.adRulesBusy = false;
    }
  }

  private clearThreatBlock(tab: BrowserTab): void {
    tab.blockedThreatUrl = '';
    tab.blockedThreatDomain = '';
    tab.blockedThreatSource = '';
    tab.blockedThreatCategory = '';
    tab.blockedThreatRule = '';
  }

  private applyThreatBlock(tab: BrowserTab, address: string, match: ThreatMatch): void {
    const isNewBlock = tab.blockedThreatUrl !== address;
    tab.blockedThreatUrl = address;
    tab.blockedThreatDomain = match.domain;
    tab.blockedThreatSource = match.sourceTitle;
    tab.blockedThreatCategory = match.category;
    tab.blockedThreatRule = match.matchedRule;
    tab.progress = 100;
    if (isNewBlock) {
      this.recordBlockStat(tab, address, 'threats', 1);
    }
  }

  private goBackFromThreat(): void {
    const tab = this.selected();
    this.clearThreatBlock(tab);
    if (tab.attached && tab.canBack) {
      this.changed();
      return;
    }
    if (!tab.source) {
      this.screen = 'home';
    }
    this.changed();
  }

  private proceedPastThreat(): void {
    const tab = this.selected();
    const target = tab.blockedThreatUrl;
    const rule = tab.blockedThreatRule;
    const host = tab.blockedThreatDomain;
    if (host) {
      this.threatLibrary?.allowSessionHost(host);
    }
    if (rule) {
      this.threatLibrary?.allowSessionHost(rule);
    }
    this.clearThreatBlock(tab);
    if (target) {
      this.go(target);
    } else {
      this.changed();
    }
  }

  private proceedPastCertificate(): void {
    const tab = this.selected();
    const url = tab.certificateUrl;
    if (!url) {
      return;
    }
    certificateExceptions.allow(url, tab.certificateError, tab.certificate);
    tab.certificateUrl = '';
    // 地址没变时，靠它让 Web 组件在加载前关掉自动填充
    tab.certificateExcepted = true;
    this.certificateConfirm = '';
    this.go(url);
  }

  // 二次确认只对这一个标签页、这个网址和这张证书有效
  private certificateKey(): string {
    const tab = this.selected();
    return tab.id + ' ' + tab.certificateUrl + ' ' + tab.certificate;
  }

  // 读 @State 的 threatRules：直接问 threatLibrary 的话，数字变了界面不会重画
  private threatRuleTotal(): number {
    return this.threatRules.reduce((total: number, rule: ThreatRuleRow): number =>
      rule.enabled ? total + rule.count : total, 0);
  }

  private toggleThreatRule(id: string, enabled: boolean): void {
    if (!this.threatLibrary) {
      return;
    }
    const loaded = this.threatLibrary.toggle(id, enabled);
    this.threatRules = this.threatLibrary.rows();
    // 启用后索引在后台建好，条数要再刷一次
    void loaded.then(() => {
      this.threatRules = this.threatLibrary?.rows() ?? [];
    }).catch(() => {});
  }

  private currentSiteHost(): string {
    return normalizeBlockDomain(this.selected().address);
  }

  private isCurrentSiteUserBlocked(): boolean {
    const address = this.selected().address;
    return !!address && !!this.userBlocklistStore?.isBlocked(address);
  }

  private toggleCurrentSiteUserBlock(enabled: boolean): void {
    const tab = this.selected();
    const host = normalizeBlockDomain(tab.address);
    if (!host || !this.userBlocklistStore) {
      return;
    }
    if (enabled) {
      this.userBlocklistStore.add(host);
      this.userBlockRules = this.userBlocklistStore.rules();
      this.panel = '';
      try {
        if (tab.attached) {
          tab.controller.stop();
        }
      } catch {
        // Ignore stop errors if the tab is tearing down.
      }
      if (tab.pendingWindow) {
        this.closeTab(tab);
        this.toast('已加入拦截列表并关闭弹窗：' + host);
      } else {
        tab.loadStopped = true;
        tab.progress = 100;
        this.changed();
        this.toast('已加入拦截列表：' + host);
      }
    } else {
      const matched = this.userBlocklistStore.matchedDomain(tab.address) || host;
      this.userBlocklistStore.remove(matched);
      this.userBlockRules = this.userBlocklistStore.rules();
      this.toast('已移出拦截列表：' + matched);
    }
  }

  private addUserBlockRule(): void {
    if (!this.userBlocklistStore) {
      return;
    }
    const added = this.userBlocklistStore.add(this.newUserBlockDomain);
    if (!added) {
      this.toast('请输入有效的域名或网址');
      return;
    }
    this.userBlockRules = this.userBlocklistStore.rules();
    this.newUserBlockDomain = '';
    this.toast('已添加拦截域名：' + added.domain);
  }

  private toggleUserBlockRule(domain: string, enabled: boolean): void {
    if (!this.userBlocklistStore) {
      return;
    }
    this.userBlocklistStore.toggle(domain, enabled);
    this.userBlockRules = this.userBlocklistStore.rules();
  }

  private removeUserBlockRule(domain: string): void {
    if (!this.userBlocklistStore) {
      return;
    }
    this.userBlocklistStore.remove(domain);
    this.userBlockRules = this.userBlocklistStore.rules();
  }

  @Builder
  userBlocklistPage() {
    Column({ space: 10 }) {
      this.titleBar('自定义拦截列表');
      Scroll() {
        Column({ space: 14 }) {
          Column({ space: 10 }) {
            Row({ space: 10 }) {
              Stack() {
                SymbolGlyph($r('sys.symbol.shield_checkered'))
                  .fontSize(22)
                  .fontColor([this.palette() === dark ? '#FDA4AF' : '#E11D48'])
                  .renderingStrategy(SymbolRenderingStrategy.SINGLE)
                  .accessibilityLevel('no');
              }
              .width(42)
              .height(42)
              .borderRadius(13)
              .backgroundColor(this.palette() === dark ? '#2AF43F5E' : '#16E11D48');
              Column({ space: 2 }) {
                Text((this.userBlocklistStore?.count() ?? 0) + ' 个已启用域名')
                  .fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.palette().text);
                Text('独立本地 JSON 存储，不随云端规则更新被覆盖')
                  .fontSize(12).fontColor(this.palette().secondary);
              }.layoutWeight(1).alignItems(HorizontalAlign.Start);
            }.width('100%');
            Row({ space: 8 }) {
              TextInput({ placeholder: '粘贴广告网址或域名，如 ads.example', text: this.newUserBlockDomain })
                .layoutWeight(1).height(42).borderRadius(12)
                .fontColor(this.palette().text).placeholderColor(this.palette().secondary)
                .backgroundColor(this.palette().background)
                .enterKeyType(EnterKeyType.Done)
                .onChange(value => { this.newUserBlockDomain = value; })
                .onSubmit(() => this.addUserBlockRule());
              Button('添加', { type: ButtonType.Normal, stateEffect: true })
                .height(42).padding({ left: 16, right: 16 }).borderRadius(12)
                .backgroundColor('#376BF0').fontColor(Color.White)
                .fontSize(14).fontWeight(FontWeight.Medium)
                .onClick(() => this.addUserBlockRule());
            }.width('100%');
          }
          .width('100%')
          .padding(16)
          .borderRadius(20)
          .backgroundColor(this.palette().surface)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });

          if (!this.userBlockRules.length) {
            this.empty('shield', '暂无自定义拦截域名', '在网页地址栏左侧弹窗点击「加入广告拦截列表」，或在此粘贴域名');
          } else {
            Column() {
              ForEach(this.userBlockRules, (rule: UserBlockRule, index: number) => {
                Column() {
                  if (index > 0) {
                    Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
                      .margin({ left: 16, right: 16 });
                  }
                  Row({ space: 10 }) {
                    Column({ space: 2 }) {
                      Text(rule.domain).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.palette().text)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                      Text('拦截自身及子域名 · ' + new Date(rule.createdAt).toLocaleDateString())
                        .fontSize(11).fontColor(this.palette().secondary);
                    }.layoutWeight(1).alignItems(HorizontalAlign.Start);
                    Toggle({ type: ToggleType.Switch, isOn: rule.enabled })
                      .selectedColor('#376BF0')
                      .accessibilityText(rule.domain)
                      .onChange(value => this.toggleUserBlockRule(rule.domain, value));
                    this.iconButton('close', '删除 ' + rule.domain, () => this.removeUserBlockRule(rule.domain));
                  }.width('100%').padding({ left: 16, right: 6, top: 10, bottom: 10 });
                }
              }, (rule: UserBlockRule) => rule.domain + ':' + rule.enabled + ':' + rule.createdAt);
            }
            .width('100%')
            .backgroundColor(this.palette().surface)
            .borderRadius(20)
            .clip(true)
            .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });
          }
        }
        .width('100%')
        .constraintSize({ maxWidth: 680 })
        .padding({ left: 16, right: 16, top: 6, bottom: 28 });
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(this.navInset()).width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top);
    }.width('100%').height('100%');
  }

  private async updateThreatRules(): Promise<void> {
    if (this.threatRulesBusy || !this.threatLibrary) {
      return;
    }
    this.threatRulesBusy = true;
    this.threatRulesStatus = '';
    try {
      const failed = await this.threatLibrary.update();
      this.threatRulesStatus = failed ? failed + ' 套规则更新失败，继续使用本地缓存' : '安全规则已更新';
    } catch {
      this.threatRulesStatus = '暂时无法连接更新源，可稍后重试';
    } finally {
      this.threatRules = this.threatLibrary.rows();
      this.threatRulesBusy = false;
    }
  }

  @Builder
  threatRuleSettings() {
    Column({ space: 10 }) {
      this.titleBar('恶意网站规则');
      Scroll() {
        Column({ space: 14 }) {
          Column({ space: 12 }) {
            Row({ space: 12 }) {
              Stack() {
                SymbolGlyph($r('sys.symbol.shield_checkered'))
                  .fontSize(22)
                  .fontColor([this.threatProtection ? (this.palette() === dark ? '#FDA4AF' : '#E11D48') : this.palette().secondary])
                  .renderingStrategy(SymbolRenderingStrategy.SINGLE)
                  .accessibilityLevel('no');
              }
              .width(44)
              .height(44)
              .borderRadius(14)
              .backgroundColor(this.threatProtection ?
                (this.palette() === dark ? '#2AF43F5E' : '#16E11D48') : this.palette().selected);
              Column({ space: 3 }) {
                Text(this.threatRuleTotal() + ' 条本地安全规则')
                  .fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.palette().text);
                Text(this.threatRulesBusy ? '正在拉取最新规则…' : this.threatRulesStatus ||
                  (this.threatProtection ? '本地离线匹配，不上传访问网址' : '恶意网站拦截总开关已关闭'))
                  .fontSize(12).fontColor(this.palette().secondary);
              }.layoutWeight(1).alignItems(HorizontalAlign.Start);
            }.width('100%');
            Button(this.threatRulesBusy ? '正在更新…' : '手动更新规则库', { type: ButtonType.Normal, stateEffect: true })
              .width('100%').height(42).borderRadius(21)
              .backgroundColor('#376BF0').fontColor(Color.White)
              .fontSize(14).fontWeight(FontWeight.Medium)
              .enabled(!this.threatRulesBusy && this.threatRules.length > 0)
              .onClick(() => { void this.updateThreatRules(); });
          }
          .width('100%')
          .padding(16)
          .borderRadius(20)
          .linearGradient({
            angle: 150,
            colors: this.palette() === dark
              ? [['#251822', 0], ['#192136', 1]]
              : [['#FFF5F7', 0], ['#FFFFFF', 1]]
          })
          .border({ width: 0.5, color: this.palette() === dark ? '#24FFFFFF' : '#14172A5E' });

          Column() {
            ForEach(this.threatRules, (rule: ThreatRuleRow, index: number) => {
              Column() {
                if (index > 0) {
                  Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
                    .margin({ left: 16, right: 16 });
                }
                Row({ space: 12 }) {
                  Column({ space: 5 }) {
                    Text(rule.title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.palette().text);
                    Text(rule.description).fontSize(13).lineHeight(19).fontColor(this.palette().secondary);
                    Row({ space: 6 }) {
                      Text(rule.usingSeed ? '内置精简 · ' + rule.count + ' 条' : '完整库 · ' + rule.count + ' 条')
                        .fontSize(11).fontWeight(FontWeight.Medium)
                        .fontColor(rule.usingSeed ? (this.palette() === dark ? '#FCD34D' : '#D97706') :
                          (this.palette() === dark ? '#6EE7B7' : '#059669'))
                        .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                        .borderRadius(99)
                        .backgroundColor(rule.usingSeed ?
                          (this.palette() === dark ? '#24F59E0B' : '#14F59E0B') :
                          (this.palette() === dark ? '#2410B981' : '#1410B981'));
                      if (rule.checked > 0) {
                        Text(new Date(rule.checked).toLocaleDateString()).fontSize(11)
                          .fontColor(this.palette().secondary);
                      }
                    }
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start);
                  Toggle({ type: ToggleType.Switch, isOn: rule.enabled })
                    .selectedColor('#376BF0')
                    .accessibilityText(rule.title).enabled(!this.threatRulesBusy)
                    .onChange(value => this.toggleThreatRule(rule.id, value));
                }.width('100%').padding({ left: 16, right: 16, top: 14, bottom: 14 });
              }
            }, (rule: ThreatRuleRow) => rule.id + ':' + rule.enabled + ':' + rule.count + ':' + rule.checked + ':' + rule.usingSeed);
          }
          .width('100%')
          .backgroundColor(this.palette().surface)
          .borderRadius(20)
          .clip(true)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });
        }
        .width('100%')
        .constraintSize({ maxWidth: 680 })
        .padding({ left: 16, right: 16, top: 6, bottom: 28 });
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(this.navInset()).width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top);
    }.width('100%').height('100%');
  }

  @Builder
  adRuleSettings() {
    Column({ space: 10 }) {
      this.titleBar('广告拦截规则');
      Scroll() {
        Column({ space: 14 }) {
          Column({ space: 12 }) {
            Row({ space: 12 }) {
              Stack() {
                SymbolGlyph($r('sys.symbol.puzzle'))
                  .fontSize(22)
                  .fontColor([this.palette() === dark ? '#C4B5FD' : '#7C3AED'])
                  .renderingStrategy(SymbolRenderingStrategy.SINGLE)
                  .accessibilityLevel('no');
              }
              .width(44)
              .height(44)
              .borderRadius(14)
              .backgroundColor(this.palette() === dark ? '#298B5CF6' : '#168B5CF6');
              Column({ space: 3 }) {
                Text(this.adRules.filter(rule => rule.enabled).length + ' 套规则已启用')
                  .fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.palette().text);
                Text(this.adRulesBusy ? '正在处理规则…' : this.adRulesStatus ||
                  (this.adBlocking ? '普通与无痕标签共用广告过滤规则' : '广告拦截总开关已关闭'))
                  .fontSize(12).fontColor(this.palette().secondary);
              }.layoutWeight(1).alignItems(HorizontalAlign.Start);
            }.width('100%');
            Button(this.adRulesBusy ? '正在更新…' : '手动更新全部规则', { type: ButtonType.Normal, stateEffect: true })
              .width('100%').height(42).borderRadius(21)
              .backgroundColor('#376BF0').fontColor(Color.White)
              .fontSize(14).fontWeight(FontWeight.Medium)
              .enabled(!this.adRulesBusy && this.adRules.length > 0)
              .onClick(() => { void this.updateAdRules(); });
          }
          .width('100%')
          .padding(16)
          .borderRadius(20)
          .linearGradient({
            angle: 150,
            colors: this.palette() === dark
              ? [['#211C38', 0], ['#192136', 1]]
              : [['#F5F3FF', 0], ['#FFFFFF', 1]]
          })
          .border({ width: 0.5, color: this.palette() === dark ? '#24FFFFFF' : '#14172A5E' });

          Column() {
            ForEach(this.adRules, (rule: AdRuleRow, index: number) => {
              Column() {
                if (index > 0) {
                  Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
                    .margin({ left: 16, right: 16 });
                }
                Row({ space: 12 }) {
                  Column({ space: 4 }) {
                    Text(rule.title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.palette().text);
                    Text(rule.description).fontSize(13).fontColor(this.palette().secondary);
                    Text(rule.version ? '版本 ' + rule.version + (rule.updated ? ' · ' + rule.updated : '') : '首次开启时下载')
                      .fontSize(12).fontColor(this.palette().secondary);
                    if (rule.checked) {
                      Text('检查于 ' + new Date(rule.checked).toLocaleString()).fontSize(11)
                        .fontColor(this.palette().secondary);
                    }
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start);
                  Toggle({ type: ToggleType.Switch, isOn: rule.enabled })
                    .selectedColor('#376BF0')
                    .accessibilityText(rule.title).enabled(!this.adRulesBusy)
                    .onChange(value => { void this.changeAdRule(rule.id, value); });
                }.width('100%').padding({ left: 16, right: 16, top: 14, bottom: 14 });
              }
            }, (rule: AdRuleRow) => rule.id + ':' + rule.enabled + ':' + rule.version + ':' + rule.checked + ':' + this.adRuleControlRevision);
          }
          .width('100%')
          .backgroundColor(this.palette().surface)
          .borderRadius(20)
          .clip(true)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });
        }
        .width('100%')
        .constraintSize({ maxWidth: 680 })
        .padding({ left: 16, right: 16, top: 6, bottom: 28 });
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(this.navInset()).width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top);
    }.width('100%').height('100%');
  }

  private totalAdRequests(): number {
    return this.adStatsTotals.requests;
  }

  private totalAdSlots(): number {
    return this.adStatsTotals.slots;
  }

  private totalAdBlockCount(): number {
    return totalAdBlocks(this.adStatsTotals);
  }

  private siteBreakdownText(item: AdSiteCount): string {
    const parts: string[] = [];
    if (item.requests > 0) { parts.push('资源 ' + item.requests); }
    if (item.slots > 0) { parts.push('广告位 ' + item.slots); }
    if (item.popups > 0) { parts.push('弹窗 ' + item.popups); }
    if (item.threats > 0) { parts.push('恶意 ' + item.threats); }
    if (item.custom > 0) { parts.push('自定义 ' + item.custom); }
    return parts.join(' · ');
  }

  @Builder
  adStatTile(label: string, value: number, tint: ResourceColor) {
    Column({ space: 4 }) {
      Text(value.toString())
        .fontSize(20).fontWeight(FontWeight.Bold)
        .fontColor(tint);
      Text(label).fontSize(12).fontColor(this.palette().secondary);
    }
    .layoutWeight(1)
    .padding({ left: 10, right: 10, top: 12, bottom: 12 })
    .borderRadius(16)
    .backgroundColor(this.palette().surface)
    .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });
  }

  @Builder
  adReport() {
    Column({ space: 10 }) {
      this.titleBar('广告拦截统计');
      Scroll() {
        Column({ space: 14 }) {
          Column({ space: 6 }) {
            Text(this.totalAdBlockCount().toString())
              .fontSize(36).fontWeight(FontWeight.Bold)
              .fontColor(this.palette() === dark ? '#A5B4FC' : '#376BF0');
            Text('累计已拦截次数').fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.palette().text);
            Text('永久保留（卸载重装除外）· 含普通与无痕浏览')
              .fontSize(12).fontColor(this.palette().secondary);
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 20, bottom: 18 })
          .borderRadius(20)
          .backgroundColor(this.palette().surface)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });

          Row({ space: 8 }) {
            this.adStatTile('广告资源', this.adStatsTotals.requests, this.palette() === dark ? '#A5B4FC' : '#376BF0');
            this.adStatTile('广告位', this.adStatsTotals.slots, this.palette() === dark ? '#C4B5FD' : '#7C3AED');
            this.adStatTile('弹窗拦截', this.adStatsTotals.popups, this.palette() === dark ? '#FCD34D' : '#D97706');
          }.width('100%');

          Row({ space: 8 }) {
            this.adStatTile('恶意网站', this.adStatsTotals.threats, this.palette() === dark ? '#FDA4AF' : '#E11D48');
            this.adStatTile('自定义列表', this.adStatsTotals.custom, this.palette() === dark ? '#6EE7B7' : '#059669');
          }.width('100%');

          Text('按网站统计 · 无痕模式仅计入上方总数，不记录域名')
            .fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.palette().secondary)
            .width('100%').padding({ left: 6 });

          if (!this.adSiteCounts.length) {
            this.empty('shield', '暂无网站明细', '浏览网页时的广告资源、广告位、弹窗、恶意网站与自定义拦截将永久累计');
          } else {
            Column() {
              ForEach(this.adSiteCounts, (item: AdSiteCount, index: number) => {
                Column() {
                  if (index > 0) {
                    Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
                      .margin({ left: 16, right: 16 });
                  }
                  Row({ space: 12 }) {
                    Column({ space: 3 }) {
                      Text(item.host).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.palette().text)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                      Text(this.siteBreakdownText(item)).fontSize(12).fontColor(this.palette().secondary)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                    }.layoutWeight(1).alignItems(HorizontalAlign.Start);
                    Text(siteAdBlockTotal(item) + ' 次').fontSize(14).fontWeight(FontWeight.Medium)
                      .fontColor(this.palette() === dark ? '#A5B4FC' : '#376BF0');
                  }.width('100%').constraintSize({ minHeight: 58 }).padding({ left: 16, right: 16, top: 8, bottom: 8 });
                }
              }, (item: AdSiteCount) => item.host + ':' + siteAdBlockTotal(item));
            }
            .width('100%')
            .backgroundColor(this.palette().surface)
            .borderRadius(20)
            .clip(true)
            .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });
          }
        }
        .width('100%')
        .constraintSize({ maxWidth: 680 })
        .padding({ left: 16, right: 16, top: 6, bottom: 28 });
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(this.navInset()).width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top);
    }.width('100%').height('100%');
  }

  private cookiePolicyLabel(policy: string): string {
    if (policy === 'all') {
      return '阻止所有读取 Cookie';
    }
    if (policy === 'none') {
      return '不阻止读取 Cookie';
    }
    return '阻止第三方读取 Cookie';
  }

  private applyCookiePolicy(policy: string): boolean {
    try {
      webview.WebCookieManager.putAcceptCookieEnabled(policy !== 'all');
      webview.WebCookieManager.putAcceptThirdPartyCookieEnabled(policy === 'none');
      return true;
    } catch {
      return false;
    }
  }

  private setCookiePolicy(policy: string): void {
    if (!this.applyCookiePolicy(policy)) {
      this.applyCookiePolicy(this.cookiePolicy);
      this.toast('无法更改 Cookie 设置');
      return;
    }
    this.cookiePolicy = policy;
    this.save('cookie_policy', policy);
    this.panel = '';
  }

  private activeProtectionCount(): number {
    return (this.trackingProtection ? 1 : 0) + (this.threatProtection ? 1 : 0) + (this.adBlocking ? 1 : 0);
  }

  @Builder
  privacySettings() {
    this.titleBar('隐私与安全');
    List({ space: 6 }) {
      ListItem() {
        Column({ space: 10 }) {
          Row({ space: 12 }) {
            Stack() {
              SymbolGlyph($r('sys.symbol.shield_checkered'))
                .fontSize(26)
                .fontColor([this.activeProtectionCount() >= 2 ?
                  (this.palette() === dark ? '#6EE7B7' : '#059669') :
                  (this.palette() === dark ? '#FCD34D' : '#D97706')])
                .renderingStrategy(SymbolRenderingStrategy.SINGLE)
                .accessibilityLevel('no');
            }
            .width(50)
            .height(50)
            .borderRadius(16)
            .backgroundColor(this.activeProtectionCount() >= 2 ?
              (this.palette() === dark ? '#2410B981' : '#1410B981') :
              (this.palette() === dark ? '#24F59E0B' : '#14F59E0B'));
            Column({ space: 3 }) {
              Text(this.activeProtectionCount() === 3 ? '全部核心防护已开启' :
                '已开启 ' + this.activeProtectionCount() + ' / 3 项核心防护')
                .fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.palette().text);
              Text('拦截追踪器、恶意网站与侵入性广告')
                .fontSize(12).fontColor(this.palette().secondary);
            }.layoutWeight(1).alignItems(HorizontalAlign.Start);
          }.width('100%');
        }
        .width('100%')
        .padding(16)
        .borderRadius(20)
        .linearGradient({
          angle: 145,
          colors: this.palette() === dark
            ? [['#14292B', 0], ['#19243F', 1]]
            : [['#ECFDF5', 0], ['#FFFFFF', 1]]
        })
        .border({ width: 0.5, color: this.palette() === dark ? '#24FFFFFF' : '#12172A5E' })
        .margin({ top: 4, bottom: 4 });
      }

      ListItemGroup({ header: this.settingsHeading('实时防护') }) {
        ListItem() {
          this.protectionSwitch('阻止跟踪', $r('sys.symbol.shield_checkered'), this.trackingProtection, value => {
            this.trackingProtection = value;
            this.save('tracking_protection', value.toString());
          }, '减少跨站脚本与追踪请求',
            this.palette() === dark ? '#296366F1' : '#186366F1',
            this.palette() === dark ? '#A5B4FC' : '#4F46E5');
        }
        ListItem() {
          this.protectionSwitch('恶意网站拦截', $r('sys.symbol.shield_checkered'), this.threatProtection, value => {
            this.threatProtection = value;
            this.save('threat_protection', value.toString());
          }, '本地离线识别疑似恶意与钓鱼域名',
            this.palette() === dark ? '#2AF43F5E' : '#16E11D48',
            this.palette() === dark ? '#FDA4AF' : '#E11D48');
        }
        ListItem() {
          this.protectionSwitch('广告拦截', $r('sys.symbol.puzzle'), this.adBlocking, value => {
            if (value) {
              try {
                this.adRuleLibrary?.apply();
              } catch {
                this.toast('暂时无法应用广告规则');
              }
            }
            this.adBlocking = value;
            this.save('ad_blocking', value.toString());
          }, '拦截广告资源并隐藏常见广告位',
            this.palette() === dark ? '#298B5CF6' : '#188B5CF6',
            this.palette() === dark ? '#C4B5FD' : '#7C3AED');
        }
      }
      .backgroundColor(this.palette().surface)
      .borderRadius(20)
      .clip(true)
      .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' })
      .divider({ strokeWidth: 0.5, color: this.palette() === dark ? '#1AFFFFFF' : '#14172A5E', startMargin: 60, endMargin: 14 });

      ListItemGroup({ header: this.settingsHeading('规则与统计') }) {
        ListItem() {
          PreferenceChoice({
            label: '自定义拦截列表',
            subtitle: '本地独立 JSON · 支持从地址栏一键加入',
            detail: (this.userBlocklistStore?.count() ?? 0) > 0 ? (this.userBlocklistStore?.count() ?? 0) + ' 个' : '',
            grouped: true,
            dark: this.palette() === dark,
            icon: $r('sys.symbol.shield_checkered'),
            iconBg: this.palette() === dark ? '#2AF43F5E' : '#16E11D48',
            iconColor: this.palette() === dark ? '#FDA4AF' : '#E11D48',
            foreground: this.palette().text,
            secondary: this.palette().secondary,
            onTap: () => this.choose('userBlocklist')
          });
        }
        ListItem() {
          PreferenceChoice({
            label: '恶意网站规则',
            subtitle: '本地缓存与手动更新',
            detail: this.threatRuleTotal() + ' 条',
            grouped: true,
            dark: this.palette() === dark,
            icon: $r('sys.symbol.list_bullet'),
            iconBg: this.palette() === dark ? '#2AF43F5E' : '#16E11D48',
            iconColor: this.palette() === dark ? '#FDA4AF' : '#E11D48',
            foreground: this.palette().text,
            secondary: this.palette().secondary,
            onTap: () => this.choose('threatRules')
          });
        }
        ListItem() {
          PreferenceChoice({
            label: '广告拦截规则',
            subtitle: '订阅规则与更新管理',
            detail: this.adRules.filter(rule => rule.enabled).length + ' 套',
            grouped: true,
            dark: this.palette() === dark,
            icon: $r('sys.symbol.list_bullet'),
            iconBg: this.palette() === dark ? '#298B5CF6' : '#188B5CF6',
            iconColor: this.palette() === dark ? '#C4B5FD' : '#7C3AED',
            foreground: this.palette().text,
            secondary: this.palette().secondary,
            onTap: () => this.choose('adRules')
          });
        }
        ListItem() {
          PreferenceChoice({
            label: '广告拦截统计',
            subtitle: '累计拦截汇总（含普通与无痕）',
            detail: this.totalAdBlockCount() > 0 ? this.totalAdBlockCount() + ' 次' : '',
            grouped: true,
            dark: this.palette() === dark,
            icon: $r('sys.symbol.puzzle'),
            iconBg: this.palette() === dark ? '#293B82F6' : '#18376BF0',
            iconColor: this.palette() === dark ? '#93C5FD' : '#2563EB',
            foreground: this.palette().text,
            secondary: this.palette().secondary,
            onTap: () => this.choose('adReport')
          });
        }
      }
      .backgroundColor(this.palette().surface)
      .borderRadius(20)
      .clip(true)
      .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' })
      .divider({ strokeWidth: 0.5, color: this.palette() === dark ? '#1AFFFFFF' : '#14172A5E', startMargin: 60, endMargin: 14 });

      ListItemGroup({ header: this.settingsHeading('站点与数据') }) {
        ListItem() {
          PreferenceChoice({
            label: 'Cookie 安全',
            detail: this.cookiePolicyLabel(this.cookiePolicy),
            grouped: true,
            dark: this.palette() === dark,
            icon: $r('sys.symbol.lock'),
            iconBg: this.palette() === dark ? '#2906B6D4' : '#1806B6D4',
            iconColor: this.palette() === dark ? '#67E8F9' : '#0891B2',
            foreground: this.palette().text,
            secondary: this.palette().secondary,
            onTap: () => { this.panel = 'cookiePolicy'; }
          });
        }.bindPopup(this.settingsPopupVisible('cookiePolicy'), this.settingsPopupOptions('cookiePolicy'))
        ListItem() {
          PreferenceChoice({
            label: '网站设置',
            subtitle: '摄像头、麦克风、定位与内容权限',
            detail: this.sitePermissions.length ? this.sitePermissions.length + ' 条' : '',
            grouped: true,
            dark: this.palette() === dark,
            icon: $r('sys.symbol.shield_checkered'),
            iconBg: this.palette() === dark ? '#2910B981' : '#1810B981',
            iconColor: this.palette() === dark ? '#6EE7B7' : '#059669',
            foreground: this.palette().text,
            secondary: this.palette().secondary,
            onTap: () => this.choose('sitePermissions')
          });
        }
        ListItem() {
          PreferenceChoice({
            label: '清除浏览数据',
            subtitle: '历史记录、缓存、Cookie 与站点存储',
            grouped: true,
            danger: true,
            dark: this.palette() === dark,
            icon: $r('sys.symbol.trash'),
            foreground: this.palette().text,
            secondary: this.palette().secondary,
            onTap: () => this.choose('clearData')
          });
        }
      }
      .backgroundColor(this.palette().surface)
      .borderRadius(20)
      .clip(true)
      .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' })
      .divider({ strokeWidth: 0.5, color: this.palette() === dark ? '#1AFFFFFF' : '#14172A5E', startMargin: 60, endMargin: 14 });
    }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(24 + this.navInset())
    .width('100%')
    .constraintSize({ maxWidth: 680 })
    .layoutWeight(1)
    .padding({ left: 16, right: 16, bottom: 0 })
    .scrollBar(BarState.Off);
  }

  @Builder
  aboutInfoRow(label: string, value: string) {
    Row() {
      Text(label).fontSize(15).fontColor(this.palette().text).layoutWeight(1);
      Text(value).fontSize(14).fontColor(this.palette().secondary).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis });
    }.width('100%').constraintSize({ minHeight: 50 }).padding({ left: 16, right: 16 });
  }

  private copyContactText(label: string, value: string): void {
    pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, value))
      .then(() => this.toast('已复制' + label))
      .catch(() => this.toast('无法复制' + label));
  }

  private openLegalDoc(privacy: boolean): void {
    try {
      const blocks = loadLegalBlocks(this.getUIContext().getHostContext(), privacy);
      if (!blocks.length) {
        throw new Error('Empty legal document');
      }
      this.legalBlocks = blocks;
      this.legalTitle = privacy ? '隐私政策' : '许可协议';
      this.choose('legal');
    } catch {
      this.toast('暂时无法读取协议，请重试');
    }
  }

  @Builder
  aboutActionRow(label: string, value: string, action: () => void) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Row({ space: 8 }) {
        Text(label).fontSize(15).fontColor(this.palette().text).layoutWeight(1);
        if (value) {
          Text(value).fontSize(14).fontColor(this.palette().secondary).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
        }
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([this.palette().secondary])
          .accessibilityLevel('no');
      }.width('100%').constraintSize({ minHeight: 50 }).padding({ left: 16, right: 16 });
    }
    .width('100%')
    .padding(0)
    .backgroundColor(Color.Transparent)
    .accessibilityText(value ? label + ' ' + value : label)
    .onClick(action);
  }

  @Builder
  aboutPage() {
    Column() {
      this.titleBar('关于星域');
      Scroll() {
        Column({ space: 18 }) {
          Column({ space: 12 }) {
            Stack() {
              Image($r('app.media.app_icon'))
                .width(84)
                .height(84)
                .borderRadius(22)
                .objectFit(ImageFit.Cover)
                .accessibilityLevel('no');
            }
            .borderRadius(22)
            .shadow({ radius: 22, color: this.palette() === dark ? '#55376BF0' : '#28376BF0', offsetX: 0, offsetY: 8 })
            .border({ width: 0.5, color: this.palette() === dark ? '#2EFFFFFF' : '#14172A5E' })
            .margin({ top: 18 });

            Text('星域 Starreach')
              .fontSize(24)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.palette().text);

            Text('版本 1.12.23')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.palette().accent)
              .padding({ left: 12, right: 12, top: 4, bottom: 4 })
              .borderRadius(99)
              .backgroundColor(this.palette() === dark ? '#24376BF0' : '#14376BF0');

            Text('面向 HarmonyOS 手机与平板的原生浏览器')
              .fontSize(13)
              .fontColor(this.palette().secondary)
              .textAlign(TextAlign.Center);
          }.width('100%').alignItems(HorizontalAlign.Center).padding({ bottom: 6 });

          Column() {
            this.aboutInfoRow('浏览器内核', 'ArkWeb');
            Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
              .margin({ left: 16, right: 16 });
            this.aboutInfoRow('应用包名', 'com.starreach.app');
            Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
              .margin({ left: 16, right: 16 });
            this.aboutInfoRow('适配形态', '手机 / 平板（按设备类型）');
          }
          .width('100%')
          .borderRadius(20)
          .clip(true)
          .backgroundColor(this.palette().surface)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });

          Column() {
            this.aboutActionRow('官网', 'www.xiaoanhome.xyz', () => this.go('https://www.xiaoanhome.xyz'));
            Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
              .margin({ left: 16, right: 16 });
            this.aboutActionRow('联系邮箱', 'mengyuefeitian@live.cn', () => this.copyContactText('联系邮箱', 'mengyuefeitian@live.cn'));
            Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
              .margin({ left: 16, right: 16 });
            this.aboutActionRow('客服微信', 'xiaoanhome925', () => this.copyContactText('客服微信', 'xiaoanhome925'));
          }
          .width('100%')
          .borderRadius(20)
          .clip(true)
          .backgroundColor(this.palette().surface)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });

          Column() {
            this.aboutActionRow('隐私政策', '', () => this.openLegalDoc(true));
            Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
              .margin({ left: 16, right: 16 });
            this.aboutActionRow('许可协议', '', () => this.openLegalDoc(false));
          }
          .width('100%')
          .borderRadius(20)
          .clip(true)
          .backgroundColor(this.palette().surface)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });

          Text('基于 ArkUI 与 ArkWeb 构建 · 浏览数据默认保存在本机')
            .fontSize(12)
            .fontColor(this.palette().secondary)
            .textAlign(TextAlign.Center)
            .padding({ top: 6 });
        }
        .width('100%')
        .constraintSize({ maxWidth: 620 })
        .padding({ left: 16, right: 16, bottom: 32 });
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(this.navInset()).width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top);
    }.width('100%').height('100%');
  }

  @Builder
  secondaryPage() {
    Column() {
      if (this.screen === 'downloads') {
        this.titleBar('下载管理');
        if (!this.downloads.length) {
          this.empty('download', '没有下载记录', '');
        } else {
          List({ space: 8 }) {
            ForEach(this.downloads, (record: BrowserDownload) => {
              ListItem() {
                this.listAction('download', record.name, record.status === 'done' ? '保存到文件' :
                  record.status === 'failed' ? '下载失败' : '正在下载 · ' + record.percent + '%',
                  () => { void this.exportDownload(record); });
              }
            }, (record: BrowserDownload) => record.id + ':' + record.status + ':' + record.percent);
          }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(this.navInset()).layoutWeight(1).width('100%').constraintSize({ maxWidth: 820 }).padding({ left: 14, right: 14 });
        }
      } else if (this.screen === 'clearData') {
        this.clearDataPage();
      } else if (this.screen === 'userBlocklist') {
        this.userBlocklistPage();
      } else if (this.screen === 'threatRules') {
        this.threatRuleSettings();
      } else if (this.screen === 'adRules') {
        this.adRuleSettings();
      } else if (this.screen === 'adReport') {
        this.adReport();
      } else if (this.screen === 'privacy') {
        this.privacySettings();
      } else if (this.screen === 'sync') {
        this.titleBar('多设备同步');
        this.empty('sync', '尚未接入同步服务', '书签和浏览历史保存在此设备');
      } else if (this.screen === 'extensions') {
        // 扩展里的页面只有这一个返回；标题按当前页面换（按值传给 @Builder 的文字不会自己刷新）
        if (this.extensionSettingsOpen) {
          this.titleBar('扩展设置');
        } else if (this.extensionDetailOpen) {
          this.titleBar('扩展详情');
        } else {
          this.titleBar('扩展中心');
        }
        if (BuildProfile.DEBUG) {
          ExtensionCenter({
            palette: this.palette(), dark: this.palette() === dark, onToast: text => this.toast(text),
            detailOpen: $extensionDetailOpen, settingsOpen: $extensionSettingsOpen
          }).width('100%').layoutWeight(1);
        } else {
          this.empty('extension', '扩展暂不可用', '当前版本未接入浏览器扩展');
        }
      } else if (this.screen === 'legal') {
        LegalDocumentView({
          title: this.legalTitle,
          blocks: this.legalBlocks,
          palette: this.palette(),
          onBack: () => this.back()
        });
      } else {
        this.aboutPage();
      }
    }.width('100%').height('100%');
  }

  private permissionIcon(kind: string): Resource {
    switch (kind) {
      case 'camera': return $r('sys.symbol.camera');
      case 'microphone': return $r('sys.symbol.mic');
      case 'location': return $r('sys.symbol.globe_and_keyboard');
      case 'sensor': return $r('sys.symbol.waveform');
      case 'upload': return $r('sys.symbol.folder');
      case 'javascript': return $r('sys.symbol.gearshape');
      case 'popup': return $r('sys.symbol.square');
      case 'ads': return $r('sys.symbol.puzzle');
      case 'insecure': return $r('sys.symbol.lock');
      default: return $r('sys.symbol.shield_checkered');
    }
  }

  @Builder
  sitePermissionsPage() {
    Column() {
      this.titleBar('网站设置');
      List({ space: 6 }) {
        ListItemGroup() {
          ListItem() {
            PreferenceChoice({
              label: '按站点查看',
              subtitle: '集中管理已保存的站点权限记录',
              detail: this.sitePermissions.length + ' 条',
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.globe_and_keyboard'),
              iconBg: this.palette() === dark ? '#293B82F6' : '#18376BF0',
              iconColor: this.palette() === dark ? '#93C5FD' : '#2563EB',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => this.openSitePermission('site')
            });
          }
        }
        .margin({ top: 4 })
        .backgroundColor(this.palette().surface)
        .borderRadius(20)
        .clip(true)
        .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });

        ListItemGroup({ header: this.settingsHeading('设备权限') }) {
          ForEach(sitePermissionKinds, (kind: string) => {
            ListItem() {
              PreferenceChoice({
                label: this.permissionLabel(kind),
                grouped: true,
                dark: this.palette() === dark,
                icon: this.permissionIcon(kind),
                iconBg: this.palette() === dark ? '#2910B981' : '#1810B981',
                iconColor: this.palette() === dark ? '#6EE7B7' : '#059669',
                detail: this.defaultSiteDecision(kind) === 'ask' ? '先询问' : this.defaultSiteDecision(kind) === 'block' ?
                  '默认阻止' : '打开系统选择器',
                foreground: this.palette().text,
                secondary: this.palette().secondary,
                onTap: () => this.openSitePermission(kind)
              });
            }
          }, (kind: string) => kind + ':' + this.defaultSiteDecision(kind));
        }
        .backgroundColor(this.palette().surface)
        .borderRadius(20)
        .clip(true)
        .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' })
        .divider({ strokeWidth: 0.5, color: this.palette() === dark ? '#1AFFFFFF' : '#14172A5E', startMargin: 60, endMargin: 14 });

        ListItemGroup({ header: this.settingsHeading('网页内容') }) {
          ForEach(siteContentKinds, (kind: string) => {
            ListItem() {
              PreferenceChoice({
                label: this.permissionLabel(kind),
                grouped: true,
                dark: this.palette() === dark,
                icon: this.permissionIcon(kind),
                iconBg: this.palette() === dark ? '#296366F1' : '#186366F1',
                iconColor: this.palette() === dark ? '#A5B4FC' : '#4F46E5',
                detail: (kind === 'javascript' ? '默认允许' : kind === 'ads' && !this.adBlocking ? '全局过滤已关闭' : '默认阻止') +
                  this.siteContentExceptionSummary(kind),
                foreground: this.palette().text,
                secondary: this.palette().secondary,
                onTap: () => this.openSitePermission(kind)
              });
            }
          }, (kind: string) => kind + ':' + this.adBlocking + this.siteContentExceptionSummary(kind));
        }
        .backgroundColor(this.palette().surface)
        .borderRadius(20)
        .clip(true)
        .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' })
        .divider({ strokeWidth: 0.5, color: this.palette() === dark ? '#1AFFFFFF' : '#14172A5E', startMargin: 60, endMargin: 14 });

        ListItem() {
          Text('通知、剪贴板、NFC、USB、串口和文件修改暂无法通过 ArkWeb 配置站点授权。')
            .width('100%').fontSize(12).lineHeight(18).fontColor(this.palette().secondary)
            .padding({ left: 8, right: 8, top: 8, bottom: 16 });
        }
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(16 + this.navInset())
      .width('100%')
      .constraintSize({ maxWidth: 680 })
      .layoutWeight(1)
      .padding({ left: 16, right: 16, bottom: 0 })
      .scrollBar(BarState.Off);
    }.width('100%').height('100%');
  }

  @Builder
  sitePermissionDetail() {
    Column({ space: 8 }) {
      this.titleBar(this.permissionLabel(this.permissionKind));
      List({ space: 12 }) {
        if (siteContentKinds.includes(this.permissionKind)) {
          ListItem() {
            Text(this.permissionKind === 'javascript' ? '默认允许。关闭后，相关网页可能需要重新加载。' :
              this.permissionKind === 'popup' ? '默认阻止自动弹窗及非主动的跨站 HTTPS 降级跳转，保留主动点击和服务器跳转。' :
              this.permissionKind === 'ads' ? '默认拦截。允许的站点可跳过过滤，效果在重新加载时更新。' :
              'HTTPS 混合内容始终阻止；证书错误默认阻止，可在警告页手动放行。可为站点额外阻止向 HTTP 的页面导航。')
              .fontSize(13).lineHeight(20).fontColor(this.palette().secondary).width('100%')
              .padding({ left: 14, right: 14, top: 12, bottom: 12 })
              .borderRadius(16)
              .backgroundColor(this.palette().surface)
              .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });
          }
        } else if (this.permissionKind !== 'site') {
          ListItem() {
            Row({ space: 12 }) {
              Column({ space: 3 }) {
                Text(this.permissionKind === 'upload' ? '允许打开文件选择器' : '未配置的站点先询问')
                  .fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.palette().text);
                Text(this.permissionKind === 'upload' ? '文件由你在系统选择器中选取' : '关闭后默认阻止新请求')
                  .fontSize(12).fontColor(this.palette().secondary);
              }.layoutWeight(1).alignItems(HorizontalAlign.Start);
              Toggle({ type: ToggleType.Switch, isOn: this.defaultSiteDecision(this.permissionKind) !== 'block' })
                .selectedColor('#376BF0')
                .accessibilityText('默认权限').onChange(value => this.setDefaultSitePermission(this.permissionKind, value));
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            .backgroundColor(this.palette().surface)
            .borderRadius(20)
            .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });
          }
        }
        ListItem() {
          Row({ space: 4 }) {
            ForEach(sitePermissionFilters, (filter: string) => {
              PermissionFilterChip({ label: this.permissionStatus(filter), selected: this.permissionFilter === filter,
                foreground: this.palette().text, highlight: this.palette().selected,
                onTap: () => this.selectPermissionFilter(filter) });
            }, (filter: string) => filter);
          }
          .width('100%')
          .padding(4)
          .backgroundColor(this.palette().surface)
          .borderRadius(16)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });
        }
        if (this.permissionKind !== 'site') {
          ListItem() {
            if (this.addingPermissionSite) {
              Column({ space: 10 }) {
                TextInput({ text: this.newPermissionSite, placeholder: '例如 https://example.com' }).height(46)
                  .type(InputType.URL).borderRadius(12).onChange(value => { this.newPermissionSite = value; });
                Row({ space: 6 }) {
                  PermissionFilterChip({ label: this.permissionKind === 'insecure' ? '标准防护' : '添加为允许', foreground: this.palette().text,
                    onTap: () => this.addSitePermission('allow') });
                  PermissionFilterChip({ label: this.permissionKind === 'insecure' ? '阻止 HTTP' : '添加为阻止', foreground: this.palette().text,
                    onTap: () => this.addSitePermission('block') });
                  PermissionFilterChip({ label: '取消', foreground: this.palette().secondary,
                    onTap: () => { this.addingPermissionSite = false; } });
                }.width('100%');
              }
              .width('100%')
              .padding(12)
              .backgroundColor(this.palette().surface)
              .borderRadius(20)
              .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });
            } else {
              Button('添加站点', { type: ButtonType.Normal, stateEffect: true })
                .height(46).width('100%').borderRadius(23)
                .fontSize(15).fontWeight(FontWeight.Medium)
                .fontColor(Color.White).backgroundColor('#376BF0')
                .onClick(() => { this.newPermissionSite = ''; this.addingPermissionSite = true; });
            }
          }
        }
        if (!this.visiblePermissionRules.length) {
          ListItem() {
            this.empty('globe', '没有符合条件的站点', '可切换筛选条件或手动添加站点规则');
          }
        }
        ForEach(this.visiblePermissionRules, (item: SitePermission) => {
          ListItem() {
            Column({ space: 8 }) {
              Text(item.origin).width('100%').fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.palette().text)
                .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
              Text(this.permissionLabel(item.kind) + ' · ' + this.siteRuleText(item.kind, item.decision))
                .width('100%').fontSize(12).fontColor(this.palette().secondary);
              Row({ space: 6 }) {
                PermissionFilterChip({ label: item.kind === 'insecure' ? '标准防护' : '允许', selected: item.decision === 'allow',
                  foreground: this.palette().text, highlight: this.palette().selected,
                  onTap: () => this.updateSitePermission(item.origin, item.kind, 'allow') });
                PermissionFilterChip({ label: item.kind === 'insecure' ? '阻止 HTTP' : '阻止', selected: item.decision === 'block',
                  foreground: this.palette().text, highlight: this.palette().selected,
                  onTap: () => this.updateSitePermission(item.origin, item.kind, 'block') });
                PermissionFilterChip({ label: '删除', foreground: this.palette().secondary,
                  onTap: () => this.deleteSitePermission(item) });
              }.width('100%');
            }
            .width('100%')
            .padding(14)
            .borderRadius(20)
            .backgroundColor(this.palette().surface)
            .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });
          }
        }, (item: SitePermission) => item.origin + '|' + item.kind + '|' + item.decision);
        if (this.permissionKind !== 'site') {
          ListItem() {
            Text('更改从下一次请求起生效。停止网页正在使用的设备，需要关闭或刷新该网页。')
              .fontSize(12).lineHeight(18).fontColor(this.palette().secondary).width('100%')
              .padding({ left: 6, right: 6, bottom: 16 });
          }
        }
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(16 + this.navInset())
      .width('100%')
      .constraintSize({ maxWidth: 680 })
      .layoutWeight(1)
      .padding({ left: 16, right: 16, top: 4, bottom: 0 })
      .scrollBar(BarState.Off);
    }.width('100%').height('100%');
  }

  @Builder
  userAgentPage() {
    Column() {
      this.titleBar('浏览器 UA');
      List({ space: 12 }) {
        ListItemGroup() {
          ListItem() {
            PreferenceChoice({ label: '默认 UA', detail: this.userAgentLabel(),
              subtitle: '没有单独设置的网站使用',
              grouped: true,
              dark: this.palette() === dark,
              icon: $r('sys.symbol.code'),
              iconBg: this.palette() === dark ? '#2964748B' : '#1864748B',
              iconColor: this.palette() === dark ? '#CBD5E1' : '#475569',
              foreground: this.palette().text,
              secondary: this.palette().secondary,
              onTap: () => { this.panel = 'uaDefault'; }
            });
          }.bindPopup(this.settingsPopupVisible('uaDefault'), this.settingsPopupOptions('uaDefault'))
        }
        .margin({ top: 4 })
        .backgroundColor(this.palette().surface)
        .borderRadius(20)
        .clip(true)
        .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });

        ListItem() {
          UserAgentManager({
            palette: this.palette(),
            dark: this.palette() === dark,
            choices: this.userAgentChoices(),
            customs: this.uaList,
            bindings: this.hostUaList,
            icons: this.hostUaList.map(item => this.hostIcon(item.host, this.faviconRevision)),
            onEditCustom: ua => { this.openUaDialog(false, ua); },
            onRemoveCustom: ua => this.removeCustomUa(ua),
            onEditSite: host => { this.openUaDialog(true, host); },
            onRemoveSite: host => { this.saveHostUserAgents(unbindHost(this.hostUaList, host)); }
          });
        }
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(16 + this.navInset())
      .width('100%')
      .constraintSize({ maxWidth: 680 })
      .layoutWeight(1)
      .padding({ left: 16, right: 16 })
      .scrollBar(BarState.Off);
    }.width('100%').height('100%');
  }

  @Builder
  content() {
    if (this.screen === 'home') {
      this.home();
    } else if (this.screen === 'tabs') {
      this.tabsPage();
    } else if (this.screen === 'bookmarks' || this.screen === 'history') {
      this.library(this.screen === 'bookmarks');
    } else if (this.screen === 'profile') {
      this.profile();
    } else if (this.screen === 'settings') {
      this.settings();
    } else if (this.screen === 'userAgentSettings') {
      this.userAgentPage();
    } else if (this.screen === 'sitePermissions') {
      this.sitePermissionsPage();
    } else if (this.screen === 'sitePermissionDetail') {
      this.sitePermissionDetail();
    } else if (this.screen === 'defaultBrowser') {
      this.defaultBrowserPage();
    } else {
      this.secondaryPage();
    }
  }

  @Builder
  webError() {
    Stack() {
      Row().width('100%').height('100%').backgroundColor(this.palette().background)
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM]).hitTestBehavior(HitTestMode.None);
      Column({ space: 14 }) {
        this.icon(this.selected().error === '连接不安全' ? 'lock' : 'alert', 42);
        Text(this.selected().error).fontSize(22).fontWeight(FontWeight.Bold).fontColor(this.palette().text);
        Text(this.selected().error === '连接不安全' ? (this.selected().certificateUrl ?
          certificateReason(this.selected().certificateError) : '证书验证失败，请核对网址后重试。') :
          this.selected().error === '网站返回错误 503' ? '网站暂时无法提供服务，请稍后重试。' :
          this.selected().error.startsWith('网站返回错误 ') ? '网站返回了错误响应，请稍后重试。' :
          '请检查网络连接后重试。')
          .fontSize(14).fontColor(this.palette().secondary).textAlign(TextAlign.Center);
        if (this.selected().error === '连接不安全' && this.selected().privateMode) {
          Text('无痕标签不能继续访问，如需访问请在普通标签中打开。').fontSize(13)
            .fontColor(this.palette().secondary).textAlign(TextAlign.Center);
        }
        if (this.selected().networkError !== 0) {
          Text('ArkWeb 错误码 ' + this.selected().networkError).fontSize(12).fontColor(this.palette().secondary);
        }
        Button('重新加载').height(48).backgroundColor('#376BF0').fontColor(Color.White)
          .onClick(() => {
            if (!this.navigate('refresh')) {
              this.go(this.selected().address);
            }
          });
        Button('返回首页').height(48).backgroundColor(Color.Transparent).fontColor(this.palette().text)
          .onClick(() => this.choose('home'));
        if (this.selected().error === '连接不安全' && this.selected().certificateUrl) {
          if (this.certificateConfirm !== this.certificateKey()) {
            Button('了解风险，仍要继续访问').height(44).fontSize(14).backgroundColor(Color.Transparent)
              .fontColor(this.palette().secondary)
              .onClick(() => { this.certificateConfirm = this.certificateKey(); });
          } else {
            Text(this.selected().certificateUrl).fontSize(13).fontColor(this.palette().text)
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.Center);
            Text('继续访问后，他人可能看到或篡改你与该网站之间的内容，请不要输入密码或付款信息。放行只在本次运行有效。')
              .fontSize(13).lineHeight(20).fontColor(this.palette().secondary).textAlign(TextAlign.Center);
            Button('仍要访问（仅本次）').height(44).fontSize(14).backgroundColor(Color.Transparent)
              .border({ width: 1, color: this.palette() === dark ? '#66FB7185' : '#55BE123C' })
              .fontColor(this.palette() === dark ? '#FDA4AF' : '#BE123C')
              .onClick(() => this.proceedPastCertificate());
          }
        }
      }.justifyContent(FlexAlign.Center).width('100%').height('100%').padding({ left: 28, right: 28 });
    }.width('100%').height('100%');
  }

  // @Builder 按值传参不会刷新，用输入内容作键重建这一行
  @Builder
  searchSuggestion() {
    ForEach([this.query], (value: string) => {
      this.listAction('search', '访问或搜索', value, () => this.go(value));
    }, (value: string) => value);
  }

  @Builder
  addressSuggestions() {
    Column() {
      Row().width('100%').height(this.suggestionTop).hitTestBehavior(HitTestMode.None);
      Stack({ alignContent: Alignment.TopStart }) {
        Stack().width('100%').height('100%').onClick(() => { this.panel = ''; });
        Scroll() {
          Column() {
            if (this.problem) {
              Text(this.problem).fontSize(13).fontColor(this.palette() === dark ? '#FF9DB2' : '#A32845')
                .width('100%').padding({ left: 14, right: 14, top: 8, bottom: 8 });
            }
            if (this.query.trim()) {
              this.searchSuggestion();
            }
            ForEach(this.matchingBookmarks(), (item: PageRecord) => {
              this.listAction('bookmark', item.title, item.address, () => this.go(item.address));
            }, (item: PageRecord) => item.id);
            if (!this.selected().privateMode) {
              ForEach(this.matchingHistory(), (item: PageRecord) => {
                this.listAction('history', item.title, item.address, () => this.go(item.address));
              }, (item: PageRecord) => item.id);
            }
          }.width('100%').borderRadius(18).clip(true).backgroundColor(this.palette().surface);
        }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).width(this.suggestionWidth).constraintSize({ maxHeight: 360 }).scrollBar(BarState.Off)
          .margin({ left: this.suggestionLeft }).borderRadius(18)
          .shadow({ radius: 16, color: '#33000000', offsetY: 6 });
      }.width('100%').layoutWeight(1);
    }.width('100%').height('100%').hitTestBehavior(HitTestMode.None);
  }

  @Builder
  searchOverlay() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass'))
            .fontSize(18)
            .fontColor([this.palette().secondary])
            .renderingStrategy(SymbolRenderingStrategy.SINGLE)
            .accessibilityLevel('no');
          TextInput({ placeholder: '搜索或输入网址', text: this.query })
            .layoutWeight(1)
            .height(44)
            .padding({ left: 0, right: 0 })
            .fontSize(15)
            .fontColor(this.palette().text)
            .placeholderColor(this.palette().secondary)
            .backgroundColor(Color.Transparent)
            // defaultFocus 只在页面首次显示时生效，搜索层要自己请求焦点才会弹键盘
            .id('search-input')
            .onAppear(() => { this.getUIContext().getFocusController().requestFocus('search-input'); })
            .enterKeyType(EnterKeyType.Go)
            .onChange(value => { this.query = value; this.problem = ''; })
            .onSubmit(() => this.go(this.query));
          if (this.query.length > 0) {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.xmark'))
                .fontSize(13)
                .fontColor([this.palette().secondary])
                .renderingStrategy(SymbolRenderingStrategy.SINGLE)
                .accessibilityLevel('no');
            }
            .width(28)
            .height(28)
            .padding(0)
            .backgroundColor(this.palette().selected)
            .accessibilityText('清空输入')
            .onClick(() => { this.query = ''; this.problem = ''; });
          }
        }
        .layoutWeight(1)
        .height(48)
        .padding({ left: 14, right: this.query.length > 0 ? 10 : 14 })
        .borderRadius(24)
        .backgroundColor(this.palette().surface)
        .border({
          width: 1,
          color: this.query.trim()
            ? (this.palette() === dark ? '#558AAFFF' : '#40376BF0')
            : (this.palette() === dark ? '#20FFFFFF' : '#12172A5E')
        });

        Button('取消', { type: ButtonType.Normal })
          .height(48)
          .padding({ left: 8, right: 4 })
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.palette().accent)
          .backgroundColor(Color.Transparent)
          .accessibilityText('取消搜索')
          .onClick(() => { this.panel = ''; });
      }.width('100%');

      if (this.problem) {
        Text(this.problem)
          .fontSize(13)
          .fontColor(this.palette() === dark ? '#FF9DB2' : '#A32845')
          .width('100%')
          .padding({ left: 14, right: 14, top: 8, bottom: 8 })
          .borderRadius(12)
          .backgroundColor(this.palette() === dark ? '#26F43F5E' : '#14E11D48');
      }

      if (this.query.trim()) {
        Column() {
          this.searchSuggestion();
        }
        .width('100%')
        .borderRadius(18)
        .clip(true)
        .backgroundColor(this.palette().surface)
        .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });
      }

      List({ space: 10 }) {
        if (this.matchingBookmarks().length > 0) {
          ListItemGroup() {
            ForEach(this.matchingBookmarks(), (item: PageRecord) => {
              ListItem() {
                this.listAction('bookmark', item.title, item.address, () => this.go(item.address));
              }
            }, (item: PageRecord) => item.id);
          }
          .backgroundColor(this.palette().surface)
          .borderRadius(18)
          .clip(true)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' })
          .divider({ strokeWidth: 0.5, color: this.palette() === dark ? '#1AFFFFFF' : '#14172A5E', startMargin: 54, endMargin: 12 });
        }
        if (!this.selected().privateMode) {
          ListItemGroup() {
            ForEach(this.matchingHistory(), (item: PageRecord) => {
              ListItem() {
                this.listAction('history', item.title, item.address, () => this.go(item.address));
              }
            }, (item: PageRecord) => item.id);
          }
          .backgroundColor(this.palette().surface)
          .borderRadius(18)
          .clip(true)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' })
          .divider({ strokeWidth: 0.5, color: this.palette() === dark ? '#1AFFFFFF' : '#14172A5E', startMargin: 54, endMargin: 12 });
        }
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(12 + this.navInset())
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off);
    }.width('100%').height(LayoutPolicy.matchParent).constraintSize({ maxWidth: 850 }).padding({ left: 14, right: 14, top: 10, bottom: 0 })
      .backgroundColor(this.palette().background)
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.BOTTOM]);
  }

  private copyCurrentAddress(): void {
    const address = this.screen === 'web' ? this.selected().address : '';
    if (!isWebAddress(address)) {
      return;
    }
    pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, address))
      .then(() => this.toast('已复制网页地址')).catch(() => this.toast('无法复制网页地址'));
  }

  @Builder
  linkMenuAction(label: string, action: () => void) {
    Button({ type: ButtonType.Normal }) {
      Text(label).fontSize(14).fontColor(this.palette().text).width('100%');
    }.width('100%').height(40).padding({ left: 14, right: 14 })
      .backgroundColor(Color.Transparent).onClick(action);
  }

  @Builder
  linkContextMenu() {
    Stack().width('100%').height('100%').backdropBlur(14).backgroundColor('#55000000')
      .onClick(() => { this.panel = ''; });
    Scroll() {
      Column({ space: 6 }) {
        Text(this.linkAddress).fontSize(12).fontColor(this.palette().text)
          .width('100%').height(this.linkSelection ? 76 : 38).padding({ left: 12, right: 12 })
          .textAlign(TextAlign.Center).maxLines(this.linkSelection ? 4 : 1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .copyOption(this.linkSelection ? CopyOptions.LocalDevice : CopyOptions.None)
          .borderRadius(19).backgroundColor(this.palette().surface);
        if (!this.linkSelection) {
          Column() {
            this.linkMenuAction('后台打开', () => this.openLinkInNewTab(true));
            Divider().color(this.palette().selected);
            this.linkMenuAction('新标签页打开', () => this.openLinkInNewTab());
            Divider().color(this.palette().selected);
            this.linkMenuAction('复制链接', () => {
              const address = this.linkAddress;
              this.panel = '';
              pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, address))
                .then(() => this.toast('已复制链接')).catch(() => this.toast('无法复制链接'));
            });
            Divider().color(this.palette().selected);
            this.linkMenuAction('自由复制', () => { this.linkSelection = true; });
          }.width('100%').constraintSize({ maxWidth: 200 }).borderRadius(18)
            .backgroundColor(this.palette().surface).clip(true);
        }
      }.width(this.linkMenuWidth).alignItems(HorizontalAlign.Start)
    }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).width(this.linkMenuWidth).scrollBar(BarState.Off)
      .constraintSize({ maxHeight: Math.max(0, this.viewportHeight - this.linkMenuY - 12) })
      .position({ x: this.linkMenuX, y: this.linkMenuY });
  }

  private pageKey(tab: BrowserTab): string {
    return tab.id + ':' + tab.navigationVersion;
  }

  private translationLabel(): string {
    return this.translatedPages.includes(this.pageKey(this.selected())) ? '显示原文' : '翻译此页（必应）';
  }

  // 调试版里只有启用了自带的翻译扩展才有这一项
  private translationOffered(): boolean {
    return !BuildProfile.DEBUG || this.extensionRuntime?.translates(this.selected().privateMode) === true;
  }

  private async clickTranslator(tab: BrowserTab, page: string): Promise<void> {
    const controller = tab.controller;
    const isCurrent = (): boolean => this.tabs.some(item => item.id === tab.id) && tab.attached &&
      tab.controller === controller && this.pageKey(tab) === page;
    this.translatorPages.set(tab.id, page);
    if (!this.translatedPages.includes(page)) {
      this.toast('正在翻译…');
    }
    if (await this.extensionRuntime?.clickTranslator(tab.id, tab.privateMode, isCurrent) !== true && isCurrent()) {
      this.toast('翻译失败，请稍后重试');
    }
  }

  // 扩展停用后改不回网页里的译文，告诉用户刷新
  private releaseTranslations(): void {
    let left = false;
    this.translatorPages.forEach((page: string, tabId: number) => {
      const tab = this.tabs.find(item => item.id === tabId);
      if (!tab || this.pageKey(tab) !== page || this.extensionRuntime?.translates(tab.privateMode) === true) {
        return;
      }
      this.translatorPages.delete(tabId);
      this.translatedPages = this.translatedPages.filter(item => item !== page);
      left = true;
    });
    if (left) {
      this.toast('刷新网页可恢复原文');
    }
  }

  // 扩展报告的状态只对点过菜单、还没换页的网页有效。自动翻译没点菜单，记在标签页当前的网页上
  private showTranslation(tabId: number, state: string): void {
    const tab = this.tabs.find(item => item.id === tabId);
    const report: TranslationReport | undefined = translationReport(state);
    if (!tab || !report) {
      return;
    }
    if (report.automatic && tab.attached) {
      this.translatorPages.set(tabId, this.pageKey(tab));
    }
    if (this.translatorPages.get(tabId) !== this.pageKey(tab)) {
      return;
    }
    const page = this.pageKey(tab);
    if (report.translated !== undefined) {
      this.translatedPages = this.translatedPages.filter(item => item !== page)
        .concat(report.translated ? [page] : []);
    }
    // 网页上没有译文了，停用扩展时不用提示它
    if (!/(^|:)(translating|busy)$/.test(state) && !this.translatedPages.includes(page)) {
      this.translatorPages.delete(tabId);
    }
    if (report.message) {
      this.toast(report.message);
    }
  }

  private async toggleTranslation(): Promise<void> {
    this.panel = '';
    const tab = this.selected();
    const page = this.pageKey(tab);
    if (!tab.attached || tab.error || !isWebAddress(tab.address)) {
      this.toast('请先打开网页');
      return;
    }
    if (!this.allowSiteContent(tab.address, 'javascript')) {
      this.toast('此网站已禁用 JavaScript，无法翻译');
      return;
    }
    if (BuildProfile.DEBUG) {
      await this.clickTranslator(tab, page);
      return;
    }
    const controller = tab.controller;
    const run = (script: string): Promise<string> => controller.runJavaScript(script);
    const isCurrent = (): boolean => this.tabs.some(item => item.id === tab.id) && tab.attached && tab.controller === controller &&
      this.pageKey(tab) === page;
    // 跟进循环持有翻译中标记直到结束，所以这里不会同时跑两个循环
    let added = false;
    let following = false;
    try {
      if (this.translatedPages.includes(page)) {
        await run(restoreScript());
        this.translatedPages = this.translatedPages.filter(item => item !== page);
        return;
      }
      if (this.translatingPages.includes(page)) {
        this.toast('正在翻译…');
        return;
      }
      this.translatingPages = this.translatingPages.concat(page);
      added = true;
      this.toast('正在翻译…');
      const sent: SentCount = { chars: 0 };
      const result = await translatePage(run, requestTranslations, isCurrent, sent);
      if (result === 'done' || result === 'truncated' || result === 'partial') {
        this.translatedPages = this.translatedPages.concat(page);
        this.toast(result === 'done' ? '已翻译为中文' :
          result === 'truncated' ? '页面内容过长，部分内容未翻译' : '部分内容翻译失败');
        following = true;
        this.followTranslation(tab, page, run, sent, isCurrent);
      } else if (result !== 'stale') {
        this.toast(result === 'empty' ? '没有可翻译的英文内容' :
          result === 'toolong' ? '页面内容过长，无法翻译' : '翻译失败，请稍后重试');
      }
    } catch {
      if (isCurrent()) {
        this.toast('无法翻译此网页');
      }
    } finally {
      if (added && !following) {
        this.translatingPages = this.translatingPages.filter(item => item !== page);
      }
    }
  }

  // 显示译文期间跟进网页新增的英文；不提示。切到别的标签时暂停，显示原文或换页后停止
  private async followTranslation(tab: BrowserTab, page: string, run: (script: string) => Promise<string>,
    sent: SentCount, isCurrent: () => boolean): Promise<void> {
    try {
      await followPage(run, requestTranslations, isCurrent,
        (): boolean => this.translatedPages.includes(page),
        (): boolean => this.selected().id === tab.id,
        (): Promise<void> => new Promise<void>(resolve => setTimeout(resolve, TRANSLATION_FOLLOW_MS)), sent);
    } catch {
      // 网页已关闭或脚本出错时静默结束
    } finally {
      this.translatingPages = this.translatingPages.filter(item => item !== page);
    }
  }

  @Builder
  webMenu() {
    Menu() {
      MenuItem({ content: '书签' }).onClick(() => this.choose('bookmarks'));
      MenuItem({ content: '历史记录' }).onClick(() => this.choose('history'));
      MenuItem({ content: '新建无痕标签' }).onClick(() => this.createTab(true));
      MenuItem({ content: '主页' }).onClick(() => this.createTab(this.selected().privateMode));
      MenuItem({ content: '复制网页链接' }).onClick(() => { this.panel = ''; this.copyCurrentAddress(); });
      if (this.translationOffered()) {
        MenuItem({ content: this.translationLabel() }).onClick(() => { this.toggleTranslation(); });
      }
      MenuItem({ content: '下载管理' }).onClick(() => this.choose('downloads'));
      MenuItem({ content: '浏览器 UA' }).onClick(() => this.showUserAgent());
      MenuItem({ content: '设置' }).onClick(() => this.choose('settings'));
      if (this.floatingToolbar && !this.selected().error) {
        MenuItem({ content: '隐藏网页工具栏' }).onClick(() => this.hideChrome());
      }
    }
  }

  private settingsPopupVisible(group: string): boolean {
    return this.panel === group;
  }

  private isSettingsPopup(): boolean {
    return this.settingsPopupVisible('theme') || this.settingsPopupVisible('toolbar') ||
      this.settingsPopupVisible('tabExpiry') || this.settingsPopupVisible('engine') || this.settingsPopupVisible('userAgent') ||
      this.settingsPopupVisible('cookiePolicy') || this.settingsPopupVisible('signOut') || this.settingsPopupVisible('uaDefault');
  }

  private settingsPopupOptions(group: string): CustomPopupOptions {
    return {
      builder: this.settingsPopupContent.bind(this),
      placement: Placement.BottomRight,
      enableArrow: false,
      targetSpace: 6,
      radius: 18,
      width: this.viewportWidth > 0 ? Math.min(284, this.viewportWidth - 24) : 284,
      focusable: true,
      keyboardAvoidMode: KeyboardAvoidMode.DEFAULT,
      mask: true,
      systemMaterial: settingsGlass,
      popupColor: settingsGlass ? Color.Transparent : this.palette().surface,
      backgroundBlurStyle: BlurStyle.NONE,
      onStateChange: event => {
        if (!event.isVisible && this.settingsPopupVisible(group)) {
          this.panel = '';
        }
      }
    };
  }

  private sitePopupOptions(): CustomPopupOptions {
    const options = this.settingsPopupOptions('site');
    options.builder = this.sitePopupContent.bind(this);
    options.placement = Placement.BottomLeft;
    options.width = this.viewportWidth > 0 ? Math.min(320, this.viewportWidth - 24) : 320;
    options.mask = false;
    return options;
  }

  @Builder
  sitePopupContent() {
    Column({ space: 9 }) {
      Row() {
        Text('网站信息').fontSize(17).fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary')).layoutWeight(1);
        this.iconButton('close', '关闭网站信息', () => { this.panel = ''; });
      }.width('100%');
      Text(this.selected().address).fontSize(13).fontColor($r('sys.color.font_secondary'))
        .width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).copyOption(CopyOptions.LocalDevice);
      Row({ space: 7 }) {
        Image(connectionStyle(this.currentConnection()).icon).width(18).height(18).accessibilityLevel('no');
        Text(connectionStyle(this.currentConnection()).title).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('sys.color.font_primary'));
      }.width('100%');
      Text(connectionStyle(this.currentConnection()).detail).fontSize(13)
        .fontColor($r('sys.color.font_secondary')).width('100%').lineHeight(19);
      Divider().opacity(0.25);
      Text(this.adBlocking && !this.allowSiteContent(this.selected().address, 'ads') ? (this.selected().adFilterActive ?
        adBlockSummary(this.selected().adsBlocked, this.selected().adsHidden,
          this.selected().adReportReady || this.selected().loadStopped || !!this.selected().error) :
        '请求拦截不可用 · 隐藏 ' + this.selected().adsHidden + ' 个广告位') : '广告拦截已关闭')
        .fontSize(13).fontColor($r('sys.color.font_secondary')).width('100%');
      if (this.currentSiteHost()) {
        Divider().opacity(0.25);
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text('加入广告拦截列表').fontSize(14).fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.font_primary'));
            Text(this.currentSiteHost() + (this.selected().pendingWindow ? ' · 开启后自动关闭弹窗' : ''))
              .fontSize(12).fontColor($r('sys.color.font_secondary'))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          }.layoutWeight(1).alignItems(HorizontalAlign.Start);
          Toggle({ type: ToggleType.Switch, isOn: this.isCurrentSiteUserBlocked() })
            .selectedColor('#E11D48')
            .accessibilityText('加入广告拦截列表')
            .onChange(value => {
              if (value !== this.isCurrentSiteUserBlocked()) {
                this.toggleCurrentSiteUserBlock(value);
              }
            });
        }.width('100%').padding({ top: 2 });
      }
    }.width('100%').padding({ left: 15, right: 12, top: 8, bottom: 15 });
  }

  @Builder
  settingsPopupChoice(label: string, selected: boolean, action: () => void) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 8 }) {
        Text(label).fontSize(15).fontColor($r('sys.color.font_primary')).layoutWeight(1);
        if (selected) {
          SymbolGlyph($r('sys.symbol.checkmark')).fontSize(17).fontColor([$r('sys.color.icon_primary')])
            .accessibilityLevel('no');
        }
      }.width('100%').padding({ left: 14, right: 14 });
    }.width('100%').constraintSize({ minHeight: 46 }).padding(0).borderRadius(10).backgroundColor(Color.Transparent)
      .accessibilityText(label).accessibilitySelected(selected).onClick(action);
  }

  @Builder
  customUaChoices() {
    if (this.uaList.length > 0) {
      Scroll() {
        Column({ space: 2 }) {
          ForEach(this.uaList, (item: CustomUserAgent) => {
            Row() {
              Column() {
                this.settingsPopupChoice(item.title, this.uaProfile === 'custom' && this.customUa === item.ua,
                  () => { this.selectUserAgent('custom', item.ua); });
              }.layoutWeight(1);
              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.xmark')).fontSize(14).fontColor([$r('sys.color.icon_secondary')]);
              }.width(44).height(44).backgroundColor(Color.Transparent)
                .accessibilityText('删除 ' + item.title).onClick(() => this.removeCustomUa(item.ua));
            }.width('100%');
          }, (item: CustomUserAgent) => item.title + '\n' + item.ua);
        }.width('100%');
      }.width('100%').constraintSize({ maxHeight: 192 }).align(Alignment.Top)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true });
    }
  }

  @Builder
  settingsPopupContent() {
    Column({ space: 2 }) {
      Text(this.sheetTitle()).fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('sys.color.font_primary'))
        .width('100%').padding({ left: 14, right: 14, top: 10, bottom: 6 }).opacity(0.75);
      Divider().color($r('sys.color.font_primary')).opacity(0.13).margin({ left: 14, right: 14 });
      if (this.panel === 'theme') {
        this.settingsPopupChoice('浅色', this.theme === 'light', () => this.setTheme('light'));
        this.settingsPopupChoice('深色', this.theme === 'dark', () => this.setTheme('dark'));
        this.settingsPopupChoice('跟随系统', this.theme === 'auto', () => this.setTheme('auto'));
      } else if (this.panel === 'toolbar') {
        this.settingsPopupChoice('悬浮', this.floatingToolbar, () => this.setToolbarMode(true));
        this.settingsPopupChoice('固定', !this.floatingToolbar, () => this.setToolbarMode(false));
      } else if (this.panel === 'tabExpiry') {
        if (this.editingExpiry) {
          TextInput({ text: this.expiryDraft, placeholder: '输入 1–3650 天' }).type(InputType.Number)
            .maxLength(4).margin({ left: 10, right: 10, top: 4 }).onChange(value => { this.expiryDraft = value; });
          this.settingsPopupChoice('保存', false, () => {
            const days = tabExpiryDays(this.expiryDraft);
            if (days !== undefined) {
              this.setExpiryDays(days);
            } else {
              this.toast('请输入 1–3650 之间的整数');
            }
          });
        } else {
          this.settingsPopupChoice('7 天', this.expiryDays === 7, () => this.setExpiryDays(7));
          this.settingsPopupChoice('15 天', this.expiryDays === 15, () => this.setExpiryDays(15));
          this.settingsPopupChoice('30 天', this.expiryDays === 30, () => this.setExpiryDays(30));
          this.settingsPopupChoice('自定义天数', ![7, 15, 30].includes(this.expiryDays), () => {
            this.expiryDraft = this.expiryDays.toString();
            this.editingExpiry = true;
          });
        }
      } else if (this.panel === 'engine') {
        this.settingsPopupChoice('百度', this.engine === 'baidu', () => this.setEngine('baidu'));
        this.settingsPopupChoice('Bing', this.engine === 'bing', () => this.setEngine('bing'));
      } else if (this.panel === 'uaDefault') {
        Scroll() {
          Column({ space: 2 }) {
            ForEach(this.userAgentChoices(), (choice: UserAgentChoice) => {
              this.settingsPopupChoice(choice.label, this.uaProfile === choice.profile &&
                (choice.profile !== 'custom' || this.customUa === choice.ua),
                () => { this.selectUserAgent(choice.profile, choice.ua); });
            }, (choice: UserAgentChoice) => choice.profile + '\n' + choice.label + '\n' + choice.ua);
          }.width('100%');
        }.width('100%').constraintSize({ maxHeight: 300 }).align(Alignment.Top)
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true });
      } else if (this.panel === 'userAgent') {
        this.settingsPopupChoice('ArkWeb 默认', this.uaProfile === 'system', () => this.selectUserAgent('system'));
        this.settingsPopupChoice('Chrome 手机版', this.uaProfile === 'chrome', () => this.selectUserAgent('chrome'));
        this.settingsPopupChoice('Edge 手机版', this.uaProfile === 'edge', () => this.selectUserAgent('edge'));
        this.customUaChoices();
        this.settingsPopupChoice('添加自定义 UA', false, () => { this.openUaDialog(false); });
        if (this.screen === 'web') {
          this.settingsPopupChoice('为此网站设置 UA', false, () => { this.openUaDialog(true); });
        }
        this.settingsPopupChoice('管理 UA', false, () => this.choose('userAgentSettings'));
      } else if (this.panel === 'cookiePolicy') {
        this.settingsPopupChoice(this.cookiePolicyLabel('thirdParty'), this.cookiePolicy === 'thirdParty',
          () => this.setCookiePolicy('thirdParty'));
        this.settingsPopupChoice(this.cookiePolicyLabel('all'), this.cookiePolicy === 'all',
          () => this.setCookiePolicy('all'));
        this.settingsPopupChoice(this.cookiePolicyLabel('none'), this.cookiePolicy === 'none',
          () => this.setCookiePolicy('none'));
      } else if (this.panel === 'signOut') {
        Text('退出星域并关闭当前会话中的标签页？').fontSize(14)
          .fontColor($r('sys.color.font_primary')).width('100%').padding({ left: 14, right: 14, top: 10 });
        Row({ space: 4 }) {
          Button('取消').height(44).layoutWeight(1).backgroundColor(Color.Transparent)
            .fontColor($r('sys.color.font_primary')).onClick(() => { this.panel = ''; });
          Button('退出登录').height(44).layoutWeight(1).backgroundColor(Color.Transparent)
            .fontColor($r('sys.color.font_primary')).onClick(() => this.confirm());
        }.width('100%').padding({ left: 10, right: 10 });
      }
    }.width('100%').padding({ left: 4, right: 4, bottom: 6 });
  }

  private openUaDialog(byHost: boolean, target: string = ''): void {
    // 编辑框用空域名表示“从设置打开”，网页上识别不出域名时不能落到那里
    if (byHost && this.screen === 'web' && !normalizeHost(this.selected().address)) {
      this.toast('此网站暂不支持单独设置 UA');
      return;
    }
    this.editingUa = byHost ? '' : target;
    this.editingHost = byHost ? target : '';
    this.uaDraft = this.editingUa;
    this.uaTitleDraft = this.uaList.find(item => item.ua === this.editingUa)?.title ?? '';
    this.problem = '';
    this.panel = byHost ? 'uaHost' : 'uaCustom';
  }

  private inUaEditor(): boolean {
    return this.panel === 'uaHost' || this.panel === 'uaCustom';
  }

  private closeUaEditor(): void {
    this.problem = '';
    this.panel = '';
  }

  private uaEditorTitle(): string {
    if (this.panel === 'uaCustom') {
      return this.editingUa ? '修改自定义 UA' : '添加自定义 UA';
    }
    return this.editingHost ? '修改网站 UA' : this.screen === 'web' ? '此网站的 UA' : '添加网站 UA';
  }

  // 与书签编辑框同一种卡片
  @Builder
  uaEditor() {
    Stack({ alignContent: this.keyboardVisible ? Alignment.Top : Alignment.Center }) {
      Scroll() {
        Column({ space: 10 }) {
          Row() {
            Text(this.uaEditorTitle()).fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.palette().text)
              .layoutWeight(1);
            this.iconButton('close', '关闭', () => this.closeUaEditor());
          }.width('100%');
          if (this.panel === 'uaHost') {
            this.hostUaEditor();
          } else {
            this.customUaEditor();
          }
        }.width('100%').padding(18);
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).width('100%')
        .constraintSize({ maxWidth: 440, maxHeight: 460 }).borderRadius(20)
        .backgroundColor(this.palette().surface).scrollBar(BarState.Auto);
    }.width('100%').height('100%').padding({ left: 16, right: 16, top: 8 }).hitTestBehavior(HitTestMode.None);
  }

  @Builder
  hostUaEditor() {
    HostUserAgentEditor({
      palette: this.palette(),
      bindings: this.hostUaList,
      choices: this.userAgentChoices(),
      siteHost: this.screen === 'web' ? normalizeHost(this.selected().address) : '',
      editHost: this.editingHost,
      onBind: (host, choice) => this.bindHost(host, choice),
      onUnbind: host => this.saveHostUserAgents(unbindHost(this.hostUaList, host)),
      onClose: () => this.closeUaEditor()
    });
  }

  @Builder
  customUaEditor() {
    Text('名称').fontSize(14).fontColor(this.palette().secondary).width('100%');
    TextInput({ placeholder: '可不填', text: this.uaTitleDraft }).height(46).maxLength(20)
      .accessibilityText('UA 名称').fontColor(this.palette().text)
      .onChange(value => { this.uaTitleDraft = value; });
    Text('UA 内容').fontSize(14).fontColor(this.palette().secondary).width('100%');
    TextArea({ placeholder: 'Mozilla/5.0 …', text: this.uaDraft }).height(96).maxLength(512)
      .accessibilityText('UA 内容').fontColor(this.palette().text)
      .onChange(value => { this.uaDraft = value; this.problem = ''; });
    if (this.problem) {
      Text(this.problem).fontSize(13).fontColor(this.palette().text).width('100%');
    }
    Button(this.editingUa ? '保存' : '添加并使用').width('100%').height(46)
      .backgroundColor('#376BF0').fontColor(Color.White)
      .onClick(() => {
        if (this.editingUa ? this.saveCustomUa() : this.addCustomUa()) {
          this.closeUaEditor();
        }
      });
  }

  @Builder
  sheetContents() {
    if (this.panel === 'menu') {
      // 顶部 4 格快捷入口
      Row({ space: 4 }) {
        this.quickTile('star', '书签',
          this.palette() === dark ? '#29F59E0B' : '#18F59E0B',
          this.palette() === dark ? '#40FCD34D' : '#33D97706',
          () => this.choose('bookmarks'));
        this.quickTile('history', '历史',
          this.palette() === dark ? '#296366F1' : '#186366F1',
          this.palette() === dark ? '#40A5B4FC' : '#334F46E5',
          () => this.choose('history'));
        this.quickTile('download', '下载',
          this.palette() === dark ? '#2906B6D4' : '#1806B6D4',
          this.palette() === dark ? '#4067E8F9' : '#330891B2',
          () => this.choose('downloads'));
        this.quickTile('incognito', '无痕',
          this.palette() === dark ? '#298B5CF6' : '#188B5CF6',
          this.palette() === dark ? '#40C4B5FD' : '#337C3AED',
          () => this.createTab(true));
      }
      .width('100%')
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
      .borderRadius(18)
      .backgroundColor(this.palette() === dark ? '#1EFFFFFF' : '#0B172A5E')
      .border({ width: 0.5, color: this.palette() === dark ? '#1AFFFFFF' : '#10172A5E' });

      if (this.screen === 'web') {
        Column() {
          if (this.floatingToolbar && !this.selected().error) {
            this.listAction('chevron', '隐藏网页工具栏', '反向滑动或按返回键可恢复', () => this.hideChrome());
            Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
              .margin({ left: 54, right: 12 });
          }
          this.listAction('plus', '主页', '', () => this.createTab(this.selected().privateMode));
          Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
            .margin({ left: 54, right: 12 });
          this.listAction('info', '网站信息', this.selected().address, () => { this.panel = 'site'; });
          Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
            .margin({ left: 54, right: 12 });
          this.listAction('share', '复制网页链接', '', () => { this.panel = ''; this.copyCurrentAddress(); });
          if (this.translationOffered()) {
            Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
              .margin({ left: 54, right: 12 });
            this.listAction('globe', this.translationLabel(), '', () => { this.toggleTranslation(); });
          }
        }
        .width('100%')
        .borderRadius(18)
        .clip(true)
        .backgroundColor(this.palette() === dark ? '#18FFFFFF' : '#FFFFFFFF')
        .border({ width: 0.5, color: this.palette() === dark ? '#1AFFFFFF' : '#10172A5E' });
      }

      // 分组菜单项
      Column() {
        PreferenceChoice({
          label: '隐私与安全',
          grouped: true,
          dark: this.palette() === dark,
          icon: $r('sys.symbol.shield_checkered'),
          iconBg: this.palette() === dark ? '#296366F1' : '#186366F1',
          iconColor: this.palette() === dark ? '#A5B4FC' : '#4F46E5',
          foreground: this.palette().text,
          secondary: this.palette().secondary,
          onTap: () => this.choose('privacy')
        });
        Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
          .margin({ left: 60, right: 14 });
        PreferenceChoice({
          label: '扩展中心',
          detail: BuildProfile.DEBUG ? '管理浏览器扩展' : '暂不可用',
          grouped: true,
          dark: this.palette() === dark,
          icon: $r('sys.symbol.puzzle'),
          iconBg: this.palette() === dark ? '#298B5CF6' : '#188B5CF6',
          iconColor: this.palette() === dark ? '#C4B5FD' : '#7C3AED',
          foreground: this.palette().text,
          secondary: this.palette().secondary,
          onTap: () => this.choose('extensions')
        });
        Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
          .margin({ left: 60, right: 14 });
        PreferenceChoice({
          label: '多设备同步',
          detail: '尚未接入',
          grouped: true,
          dark: this.palette() === dark,
          icon: $r('sys.symbol.arrow_clockwise'),
          iconBg: this.palette() === dark ? '#2910B981' : '#1810B981',
          iconColor: this.palette() === dark ? '#6EE7B7' : '#059669',
          foreground: this.palette().text,
          secondary: this.palette().secondary,
          onTap: () => this.choose('sync')
        });
        Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
          .margin({ left: 60, right: 14 });
        PreferenceChoice({
          label: '设置',
          grouped: true,
          dark: this.palette() === dark,
          icon: $r('sys.symbol.gearshape'),
          iconBg: this.palette() === dark ? '#293B82F6' : '#18376BF0',
          iconColor: this.palette() === dark ? '#93C5FD' : '#2563EB',
          foreground: this.palette().text,
          secondary: this.palette().secondary,
          onTap: () => this.choose('settings')
        });
        Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
          .margin({ left: 60, right: 14 });
        PreferenceChoice({
          label: '关于星域',
          detail: '1.12.23',
          grouped: true,
          dark: this.palette() === dark,
          icon: $r('sys.symbol.info_circle'),
          iconBg: this.palette() === dark ? '#2964748B' : '#1864748B',
          iconColor: this.palette() === dark ? '#CBD5E1' : '#475569',
          foreground: this.palette().text,
          secondary: this.palette().secondary,
          onTap: () => this.choose('about')
        });
      }
      .width('100%')
      .borderRadius(18)
      .clip(true)
      .backgroundColor(this.palette() === dark ? '#14FFFFFF' : '#FFFFFFFF')
      .border({ width: 0.5, color: this.palette() === dark ? '#1AFFFFFF' : '#10172A5E' });
    } else if (this.panel === 'shortcut') {
      TextInput({ placeholder: '名称', text: this.name }).height(48).maxLength(40).fontColor(this.palette().text)
        .backgroundColor(this.palette().toolbar).onChange(value => { this.name = value; });
      if (this.panel === 'shortcut') {
        TextInput({ placeholder: 'https://', text: this.address }).height(48).fontColor(this.palette().text)
          .backgroundColor(this.palette().toolbar).onChange(value => { this.address = value; });
      }
      if (this.problem) {
        Text(this.problem).fontColor(this.palette().text).width('100%');
      }
      Button('添加').height(48).width('100%').backgroundColor('#376BF0')
        .fontColor(Color.White).onClick(() => this.saveForm());
    } else {
      Text(this.panel === 'clear' ? '清除当前模式的浏览历史？' : '关闭当前模式下的所有标签页？')
        .fontSize(14).fontColor(this.palette().text).width('100%');
      Row({ space: 8 }) {
        Button('取消').height(48).layoutWeight(1).backgroundColor(this.palette().toolbar)
          .fontColor(this.palette().text).onClick(() => { this.panel = ''; });
        Button('确认').height(48).layoutWeight(1).backgroundColor('#376BF0').fontColor(Color.White)
          .onClick(() => this.confirm());
      }.width('100%');
    }
  }

  private setTheme(value: string): void {
    this.applyTheme(value);
    this.save('theme', value);
    this.panel = '';
  }

  private setEngine(value: string): void {
    this.engine = value;
    this.save('engine', value);
    this.panel = '';
  }

  private confirm(): void {
    const type = this.panel;
    this.panel = '';
    if (type === 'clear') {
      if (this.selected().privateMode) {
        this.privateHistory = [];
        this.privateIconGeneration++;
        this.pruneHistoryIcons(true);
        this.save('private_history', '[]');
      } else {
        this.adoptHostIcons();
        this.history = [];
        this.normalIconGeneration++;
        this.pruneHistoryIcons(false);
        this.save('history', '[]');
      }
    } else if (type === 'closeTabs') {
      this.tabs.filter(tab => tab.privateMode === this.privateList).forEach(tab => this.releaseTabPreview(tab.id));
      this.tabs = this.tabs.filter(tab => tab.privateMode !== this.privateList);
      const ordinary = new BrowserTab(this.nextId++, false);
      if (!this.tabs.some(tab => !tab.privateMode)) {
        this.tabs = [...this.tabs, ordinary];
      }
      this.activate(this.ordinarySelection());
    } else if (type === 'signOut') {
      this.onSignOut();
    }
  }

  private sheetTitle(): string {
    const titles = new Map<string, string>([
      ['menu', '更多功能'],
      ['theme', '外观主题'],
      ['toolbar', '页面导航菜单'],
      ['engine', '默认搜索引擎'],
      ['userAgent', '浏览器 UA'],
      ['uaDefault', '默认 UA'],
      ['shortcut', '添加快捷网站'],
      ['folder', '新建文件夹'],
      ['site', '网站信息'],
      ['tabExpiry', '自动关闭标签页'],
      ['cookiePolicy', 'Cookie 安全'],
      ['clear', '清除浏览历史'],
      ['closeTabs', '关闭标签页'],
      ['signOut', '退出登录'],
    ]);
    return titles.get(this.panel) ?? '';
  }

  @Builder
  fixedBrowserControls() {
    Stack({ alignContent: Alignment.Top }) {
      Row().width('100%').height('100%')
        .backgroundColor(this.palette() === dark ? '#13151A' : Color.White)
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
        .hitTestBehavior(HitTestMode.None);
      Row() {
        this.browserControls();
      }.width('100%').height(48);
    }.width('100%').height(48 + this.navInset());
  }

  @Builder
  floatingAddress() {
    Column() {
      if (this.wide) {
        this.wideChrome();
      } else {
        Row({ space: 8 }) {
          this.addressBar();
          this.iconButton('plus', '新建标签页并打开主页', () => this.createTab(this.selected().privateMode), true, true);
        }.height(56).width('100%').padding({ left: 6, right: 6 });
      }
    }.width('100%').padding({ left: 10, right: 10, top: 6, bottom: 4 })
      .backgroundColor(Color.Transparent);
  }

  @Builder
  defaultBrowserStepRow(step: string, title: string, detail: string) {
    Row({ space: 12 }) {
      Stack() {
        Text(step).fontSize(13).fontWeight(FontWeight.Bold)
          .fontColor(this.palette() === dark ? '#A5B4FC' : '#376BF0');
      }
      .width(26).height(26).borderRadius(13)
      .backgroundColor(this.palette() === dark ? '#26376BF0' : '#16376BF0');
      Column({ space: 2 }) {
        Text(title).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.palette().text)
          .width('100%');
        Text(detail).fontSize(12).fontColor(this.palette().secondary)
          .width('100%');
      }.layoutWeight(1).alignItems(HorizontalAlign.Start);
    }.width('100%').constraintSize({ minHeight: 54 }).padding({ left: 16, right: 16, top: 8, bottom: 8 });
  }

  @Builder
  defaultBrowserPage() {
    Column() {
      this.titleBar('默认浏览器');
      Scroll() {
        Column({ space: 16 }) {
          Column({ space: 12 }) {
            Stack() {
              Image($r('app.media.app_icon'))
                .width(72).height(72).borderRadius(20).objectFit(ImageFit.Cover)
                .accessibilityLevel('no');
            }
            .borderRadius(20)
            .shadow({
              radius: 20,
              color: this.defaultBrowserStatus === '已设为默认' ? '#4010B981' : '#33376BF0',
              offsetX: 0,
              offsetY: 8
            })
            .border({ width: 0.5, color: this.palette() === dark ? '#2EFFFFFF' : '#14172A5E' })
            .margin({ top: 10 });

            Row({ space: 6 }) {
              Circle().width(7).height(7)
                .fill(this.defaultBrowserStatus === '已设为默认' ? '#10B981' :
                  this.defaultBrowserStatus === '未设为默认' ? '#F59E0B' : this.palette().secondary)
                .accessibilityLevel('no');
              Text(this.defaultBrowserStatus === '已设为默认' ? '已设为默认浏览器' : this.defaultBrowserStatus)
                .fontSize(13).fontWeight(FontWeight.Medium)
                .fontColor(this.defaultBrowserStatus === '已设为默认' ?
                  (this.palette() === dark ? '#6EE7B7' : '#059669') :
                  this.defaultBrowserStatus === '未设为默认' ?
                  (this.palette() === dark ? '#FCD34D' : '#D97706') : this.palette().secondary);
            }
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .borderRadius(99)
            .backgroundColor(this.defaultBrowserStatus === '已设为默认' ?
              (this.palette() === dark ? '#2410B981' : '#1410B981') :
              this.defaultBrowserStatus === '未设为默认' ?
              (this.palette() === dark ? '#24F59E0B' : '#14F59E0B') : this.palette().selected);

            Text(this.defaultBrowserStatus === '已设为默认' ?
              '外部网页链接将优先使用星域打开' : '将星域设为默认浏览器，点击链接可直接打开')
              .fontSize(13).fontColor(this.palette().secondary).textAlign(TextAlign.Center)
              .lineHeight(20).padding({ left: 8, right: 8 });
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: 20 })
          .borderRadius(22)
          .linearGradient({
            angle: 160,
            colors: this.palette() === dark
              ? [['#1D2948', 0], ['#151F37', 1]]
              : [['#FFFFFF', 0], ['#EEF3FF', 1]]
          })
          .border({ width: 0.5, color: this.palette() === dark ? '#24FFFFFF' : '#12172A5E' })
          .alignItems(HorizontalAlign.Center);

          Column() {
            Text('如何修改默认浏览器')
              .fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.palette().secondary)
              .width('100%').padding({ left: 16, right: 16, top: 14, bottom: 6 });
            this.defaultBrowserStepRow('1', '进入「应用和元服务」', '点击下方按钮直达系统设置二级页');
            Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
              .margin({ left: 54, right: 16 });
            this.defaultBrowserStepRow('2', '找到并打开「浏览器」', '在应用和元服务列表中点开「浏览器」');
            Divider().color(this.palette() === dark ? '#1AFFFFFF' : '#14172A5E').strokeWidth(0.5)
              .margin({ left: 54, right: 16 });
            this.defaultBrowserStepRow('3', '进入「默认浏览器」并选择星域', '切回本应用后将自动刷新状态');
          }
          .width('100%')
          .padding({ bottom: 8 })
          .borderRadius(20)
          .clip(true)
          .backgroundColor(this.palette().surface)
          .border({ width: 0.5, color: this.palette() === dark ? '#1EFFFFFF' : '#10172A5E' });

          Button(this.defaultBrowserStatus === '已设为默认' ? '前往应用和元服务' : '前往应用和元服务设置',
            { type: ButtonType.Normal, stateEffect: true })
            .width('100%').height(48).borderRadius(24)
            .backgroundColor('#376BF0').fontColor(Color.White)
            .fontSize(15).fontWeight(FontWeight.Medium)
            .shadow({ radius: 14, color: '#33376BF0', offsetX: 0, offsetY: 6 })
            .onClick(() => this.launchSystemSettings());

          Text('完整路径：设置 > 应用和元服务 > 浏览器 > 默认浏览器。')
            .fontSize(12).lineHeight(18).fontColor(this.palette().secondary)
            .textAlign(TextAlign.Center).padding({ left: 8, right: 8 });
        }
        .width('100%').constraintSize({ maxWidth: 620 })
        .padding({ left: 16, right: 16, top: 8, bottom: 32 });
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(this.navInset()).width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top);
    }.width('100%').height('100%');
  }

  @Builder
  externalAppPrompt() {
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text('此网站请求打开 App').fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.palette().text);
        Text(this.externalLinkDetail()).fontSize(13).fontColor(this.palette().secondary)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
      }.alignItems(HorizontalAlign.Start).layoutWeight(1);
      Button('打开').height(40).backgroundColor(this.palette().selected).fontColor(this.palette().text)
        .onClick(() => this.openExternalLink(this.externalLink?.address ?? ''));
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([this.palette().secondary]);
      }.width(40).height(40).backgroundColor(Color.Transparent).accessibilityText('关闭')
        .onClick(() => { this.externalLink = undefined; });
    }.width('94%').constraintSize({ maxWidth: 460 }).padding({ left: 16, right: 8, top: 10, bottom: 10 })
      .borderRadius(20).backgroundColor(this.palette().surface)
      .shadow({ radius: 16, color: '#33000000', offsetY: 4 })
      .margin({ bottom: this.wide ? 24 : WEB_TOOLBAR_MARGIN + WEB_TOOLBAR_HEIGHT + 12 });
  }

  @Builder
  floatingNavigation() {
    Stack() {
      GlassSurface({ dark: this.incognitoHomeActive() || this.palette() === dark }) {
        Row({ space: 2 }) {
          ForEach(destinations, (item: Destination) => {
            this.navItem(item, true, this.incognitoHomeActive());
          }, (item: Destination) => item.view);
        }.width('100%').height('100%').padding({ left: 10, right: 10 }).alignItems(VerticalAlign.Center);
      };
    }.width(248).height(58).margin({ bottom: WEB_TOOLBAR_MARGIN + 10 });
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (BuildProfile.DEBUG) {
        ExtensionBackground({
          tabs: this.tabs, active: this.active,
          openTab: (address: string, active: boolean): number => this.openExtensionTab(address, active),
          onToast: (text: string): void => this.toast(text)
        });
      }
      SafeAreaBackdrop({ paint: this.edgeColor(), lightContent: this.lightStatusContent() });
      Column() {
        if (this.wide && this.screen !== 'web' && this.screen !== 'tabs') {
          Column() {
            this.wideChrome();
          }.width('100%').padding({ left: 10, right: 10, top: 6, bottom: 4 })
            // 无痕主页底色很深，浅色主题的深色图标需要自己的底
            .backgroundColor(this.palette().toolbar);
        } else if (this.screen === 'web' && !this.floatingToolbar && this.fullscreenTab === 0) {
          this.floatingAddress();
        }
        if (this.webTopInset() > 0) {
          Blank().height(this.webTopInset());
        }
        Row() {
          Stack({ alignContent: Alignment.Top }) {
            ForEach(this.tabs.filter(tab => tab.source), (tab: BrowserTab) => {
              WebPane({ tab: tab, fullscreen: this.fullscreenTab === tab.id, pageDark: this.palette() === dark, forceDark: this.forceDarkWeb && this.palette() === dark,
                trackingProtection: this.trackingProtection,
                passwordMode: this.passwordMode,
                onPasswordSubmit: (item, origin, submitted) => this.passwordEvents.submit(item.id, origin, submitted),
                onPasswordField: (tabId, field) => {
                  this.setPasswordField(tabId, field);
                },
                javaScriptEnabled: this.allowSiteContent(tab.address, 'javascript'),
                adRulesEnabled: this.adBlocking && this.adRules.some(rule => rule.enabled),
                adBlocking: this.adBlocking && this.adRules.some(rule => rule.enabled) &&
                  !this.allowSiteContent(tab.address, 'ads'),
                siteAllows: (address, kind) => this.allowSiteContent(address, kind),
                strictHttp: address => findSiteDecision(this.sitePermissions, this.contentOrigin(address), 'insecure') === 'block',
                checkThreat: address => this.threatProtection ? this.threatLibrary?.match(address) : undefined,
                onThreatBlocked: (item, address, match) => {
                  this.applyThreatBlock(item, address, match);
                  this.changed();
                },
                checkUserBlock: address => this.userBlocklistStore?.matchedDomain(address) ?? '',
                onUserBlocked: (item, address, domain) => {
                  this.recordBlockStat(item, address, 'custom', 1);
                  this.toast('已拦截自定义屏蔽域名：' + domain);
                  if (item.pendingWindow) {
                    this.closeTab(item);
                  }
                },
                onPopupBlocked: (item, address) => this.recordBlockStat(item, address, 'popups', 1),
                onNewWindow: (item, event, committed) => this.openSiteWindow(item, event, committed),
                onWindowExit: item => this.closeTab(item),
                onExternalApp: (item, address) => this.askExternalApp(item, address),
                genericAdSlots: this.hasAdRule('easylist') && !this.hasAdRule('acceptable'),
                supplementalAdSlots: this.hasAdRule('local'),
                activePage: this.screen === 'web' && tab.id === this.active,
                onAdSlotsHidden: (item, address, count) => this.accumulateAdSite(item, address, 0, count),
                onAdsBlocked: (item, details) => this.recordBlockedAds(item, details),
                onChanged: () => this.changed(), onLoaded: item => this.loaded(item),
                onMarked: (): void => this.keeper.marked(),
                onFavicon: (item, address, pixels) => this.saveFavicon(item, address, pixels),
                onHistoryChanged: (id, canBack, canForward) => {
                  if (id === this.active) {
                    const current = this.selected();
                    this.webCanGoBack = canBack || (current.openedFromHome && !!current.source);
                    this.webCanGoForward = canForward;
                  }
                },
                onScrollPosition: (item, y) => this.trackWebScroll(item, y),
                onPageGesture: item => this.handlePageGesture(item),
                onLinkMenu: (item, address, x, y) => this.showLinkMenu(item, address, x, y),
                onFullscreenEnter: (item, handler) => this.enterWebFullscreen(item, handler),
                onFullscreenExit: item => this.finishWebFullscreen(item.id),
                onNavigating: item => {
                  if (this.externalLink?.tabId === item.id) {
                    this.externalLink = undefined;
                  }
                  if (item.id === this.active) {
                    this.exitWebFullscreen();
                    this.resetChrome();
                  }
                },
                onFileSelector: (item, event) => this.handleFileSelector(item, event),
                onMediaAccess: (item, request) => { void this.handleMediaAccess(item, request); },
                onLocationAccess: (item, event) => { void this.handleLocationAccess(item, event); },
                onDownloadBegin: (item, download) => this.startDownload(item, download),
                onDownloadChange: (download, status) => this.updateDownload(download, status)
              }).padding({ bottom: this.toolbarInset(tab) })
                .visibility(this.screen === 'web' && tab.id === this.active ? Visibility.Visible : Visibility.None);
            }, (tab: BrowserTab) => tab.id + ':' + tab.rendererVersion);
            if (this.screen !== 'web') {
              this.content();
            } else if (this.selected().blockedThreatUrl) {
              ThreatWarningPage({
                dark: this.palette() === dark,
                blockedUrl: this.selected().blockedThreatUrl,
                domain: this.selected().blockedThreatDomain,
                sourceTitle: this.selected().blockedThreatSource,
                category: this.selected().blockedThreatCategory,
                matchedRule: this.selected().blockedThreatRule,
                toolbarHeight: this.floatingToolbar && !this.wide ? WEB_TOOLBAR_MARGIN + WEB_TOOLBAR_HEIGHT + 8 : 0,
                onGoBack: () => this.goBackFromThreat(),
                onProceed: () => this.proceedPastThreat()
              });
            } else if (this.selected().error) {
              this.webError();
            }
          }.layoutWeight(1).height('100%');
        }.width('100%').layoutWeight(1);
        if (this.fullscreenTab === 0) {
          if (!this.wide && this.screen === 'web' && !this.floatingToolbar &&
            (!this.keyboardVisible || this.settingsPopupVisible('userAgent'))) {
            this.fixedBrowserControls();
          }
        }
      }.width('100%').height(LayoutPolicy.matchParent)
        .accessibilityLevel((this.panel && !this.inlineSearch()) || this.bookmarkPickerTarget ? 'no-hide-descendants' : 'auto')
        // 首页壁纸穿透到状态栏。expandSafeArea 只扩大容器的绘制区域，子组件要跟着上移得用布局安全区
        .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], this.homeHeroImmersive()
          ? [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM] : [LayoutSafeAreaEdge.BOTTOM]);
      if (!this.wide && (this.screen === 'home' || this.screen === 'profile') && !this.panel) {
        this.floatingNavigation();
      }
      if (this.fullscreenTab === 0 && this.screen === 'web' && this.floatingToolbar &&
        (!this.keyboardVisible || this.wide || this.settingsPopupVisible('userAgent'))) {
        Stack({ alignContent: Alignment.Top }) {
          Column() {
            this.floatingAddress();
          }.width('100%').translate({ y: this.chromeHidden && !this.selected().error ? (this.wide ? -108 : -64) : 0 })
            .opacity(this.chromeHidden && !this.selected().error ? 0 : 1)
            .hitTestBehavior(this.chromeHidden && !this.selected().error ? HitTestMode.None : HitTestMode.Default)
            .accessibilityLevel((this.panel && !this.inlineSearch()) || this.bookmarkPickerTarget ||
              (this.chromeHidden && !this.selected().error) ? 'no-hide-descendants' : 'auto');
        }.width('100%').height('100%').hitTestBehavior(HitTestMode.None);
        if (!this.wide) {
          Stack() {
            GlassToolbar({ dark: this.palette() === dark }) {
              this.browserControls(true);
            };
          }.width('94%').height(WEB_TOOLBAR_HEIGHT).constraintSize({ maxWidth: 460 }).margin({ bottom: WEB_TOOLBAR_MARGIN })
            // 隐藏时留在原位且保留极低透明度：移出屏幕或全透明后，材质再次出现会先按主题色画、过一会儿才反色
            .opacity(this.chromeHidden && !this.selected().error ? HIDDEN_GLASS_OPACITY : 1)
            .hitTestBehavior(this.chromeHidden && !this.selected().error ? HitTestMode.None : HitTestMode.Default)
            .enabled(!(this.chromeHidden && !this.selected().error))
            .accessibilityLevel(this.panel || this.bookmarkPickerTarget || (this.chromeHidden && !this.selected().error) ? 'no-hide-descendants' : 'auto');
        }
      }
      if (BuildProfile.DEBUG && this.screen === 'web') {
        StoreInstallBar({
          palette: this.palette(),
          address: this.pageAddress(),
          barVisible: this.fullscreenTab === 0 && !this.panel && !this.selected().error &&
            !this.selected().blockedThreatUrl && !this.keyboardVisible && !this.externalLinkVisible(),
          bottomGap: this.wide ? 24 : WEB_TOOLBAR_MARGIN + WEB_TOOLBAR_HEIGHT + 12,
          onToast: (text: string) => this.toast(text)
        });
      }
      if (this.externalLinkVisible()) {
        this.externalAppPrompt();
      }
      PasswordLayer({
        mode: this.passwordMode,
        anchor: this.screen === 'web' && this.fullscreenTab === 0 && !this.panel &&
          !this.selected().error && !this.selected().blockedThreatUrl &&
          this.passwordField?.tabId === this.active ? this.passwordField : undefined,
        visibleTab: this.screen === 'web' && this.fullscreenTab === 0 ? this.active : 0,
        pageOrigin: this.selected().privateMode ? '' : originOf(this.selected().address),
        dark: this.palette() === dark,
        open: $passwordsOpen,
        events: this.passwordEvents,
        neverList: () => this.passwordNeverList(),
        saveNeverList: origins => this.save('password_never', JSON.stringify(origins)),
        onModeChange: mode => this.setPasswordMode(mode),
        onPending: tabId => { this.passwordTab = tabId; },
        page: () => this.passwordPage(),
        fill: (tabId, script) => this.fillPassword(tabId, script)
      });
      if (this.bookmarkPickerTarget) {
        Stack() {
          Stack().width('100%').height('100%').backgroundColor(this.palette().background)
            .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]).accessibilityLevel('no');
          this.bookmarkFolderPicker();
        }.width('100%').height('100%');
      } else if (this.isSettingsPopup()) {
        Stack().width('100%').height('100%').backdropBlur(12).backgroundColor('#30000000')
          .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
          .hitTestBehavior(HitTestMode.None).accessibilityLevel('no');
      } else if (this.panel === 'link') {
        this.linkContextMenu();
      } else if (this.inlineSearch()) {
        this.addressSuggestions();
      } else if (this.panel && this.panel !== 'webMenu' && this.panel !== 'site') {
        Stack().width('100%').height('100%').backdropBlur(this.panel === 'menu' ? 16 : 0)
          .backgroundColor(this.panel === 'search' ? this.palette().background :
            this.panel === 'menu' ? '#70070B18' : '#660D1733')
          .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]).onClick(() => {
            if (this.inBookmarkEditor()) {
              this.dismissBookmarkEditor();
            } else {
              this.panel = '';
            }
          });
        if (this.panel === 'search') {
          this.searchOverlay();
        } else if (this.inBookmarkEditor()) {
          this.bookmarkEditor();
        } else if (this.inUaEditor()) {
          this.uaEditor();
        } else {
          Column({ space: 10 }) {
            if (this.panel === 'menu') {
              Row() {
                Blank();
                Row().width(36).height(4).borderRadius(2)
                  .backgroundColor(this.palette() === dark ? '#40FFFFFF' : '#260F172A');
                Blank();
              }.width('100%').padding({ top: 2, bottom: 2 }).accessibilityLevel('no');
            }
            Row() {
              Text(this.sheetTitle()).fontSize(this.panel === 'menu' ? 18 : 20).fontWeight(FontWeight.Bold)
                .fontColor(this.palette().text).layoutWeight(1).padding({ left: this.panel === 'menu' ? 4 : 0 });
              this.iconButton('close', '关闭', () => { this.panel = ''; });
            }.width('100%');
            Scroll() {
              Column({ space: 10 }) {
                this.sheetContents();
              }.width('100%');
            }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).width('100%').scrollBar(BarState.Off)
              .constraintSize({ maxHeight: this.panel === 'menu' ? 480 : 290 });
          }
          .width('100%')
          .constraintSize({ maxWidth: 580 })
          .padding({ left: 16, right: 16, top: this.panel === 'menu' ? 10 : 14, bottom: 20 })
          .borderRadius({ topLeft: 28, topRight: 28 })
          .backgroundColor(this.palette() === dark ? '#161F38' : '#F6F8FF')
          .border({ width: { top: 0.5 }, color: this.palette() === dark ? '#26FFFFFF' : '#140F172A' })
          // 弹层底色铺到导航条下面
          .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM]);
        }
      }
    }.width('100%').height('100%').backgroundColor(this.fullscreenTab !== 0 ? Color.Black : (this.incognitoHomeActive() ?
      '#0C0D14' : this.screen === 'web' ?
      (this.palette() === dark ? '#13151A' : Color.White) : this.screen === 'clearData' ? (this.palette() === dark ? '#101827' : '#F5F7FB') : this.palette().background))
      .onAreaChange((oldArea, newArea) => {
        this.viewportWidth = Number(newArea.width);
        this.viewportHeight = Number(newArea.height);
        this.viewportX = Number(newArea.globalPosition.x);
        this.viewportY = Number(newArea.globalPosition.y);
      });
  }
}
