// 扩展的运行层：整个应用唯一的会话、路由和桥，以及后台、offscreen 和定时器的原生部分。
// 第一次显示 ExtensionBackground 或网页时建立；没有启用的扩展时不建立任何网页组件。标签页部分见 TabViewsPlatform.ets。
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { preferences } from '@kit.ArkData';
import { i18n } from '@kit.LocalizationKit';
import { AlarmClock } from './Alarms';
import {
  BACKGROUND_FILE, backgroundPage, backgroundScript, besideScript, importedScripts, SHIM_FILE, WORKER_FILE
} from './BackgroundPage';
import { Args, Bridge, BRIDGE_METHODS, EXTENSION_BRIDGE, Outcome, Raw, Session, Sessions } from './Bridge';
import { BUILTIN_TRANSLATOR_ID } from './InstallFlow';
import { connectStorageEvents, extensionStorage } from './ExtensionStoragePlatform';
import { ExtensionNetwork } from './FetchPlatform';
import { buildPageShim } from './Injection';
import { HostedPage, PageHost, PageKind } from './Lifecycle';
import { Bell, Mailbox } from './Mailbox';
import { defaultLocale, optionsPage } from './Manifest';
import { Reach } from './MatchPattern';
import { Router, TabInfo } from './Messaging';
import { AlarmInfo, ContextInfo, Handler, NativeHandlers } from './NativeHandlers';
import { logFailure } from './PackagePlatform';
import { readPageManifest } from './PagePackagePlatform';
import { contentType, ExpectedPage, extensionUrl, pageAddress, parseExtensionUrl } from './Resources';
import { Quota } from './Quota';
import {
  Bells, createModuleUrls, createPreparedFiles, ExtensionIntercepting, interceptExtension, readManifestText, readPackaged, serveExtension
} from './SchemePlatform';
import { ExtensionWatcher, SharedExtensions, sharedExtensions } from './SharedQueuePlatform';
import { SettingsHost } from './SettingsPage';
import { localeFolders, startData } from './ShimData';
import { canRun, InstalledExtension } from './Registry';
import { ExtensionTab, ShowScripts, TabViews } from './TabViewsPlatform';

const STORE_NAME = 'extension_runtime';
const VERSION_KEY = 'version:';
const ALARMS_KEY = 'alarms';
const MAX_LOCALE_BYTES = 1024 * 1024;
const MAX_SCRIPT_BYTES = 32 * 1024 * 1024;
const ON_ALARM = 'alarms.onAlarm';
const ON_CLICKED = 'action.onClicked';

// action.onClicked 的标签页，另带点击时的主框架文档
interface ClickedTab extends TabInfo {
  documentId: string;
}

interface TitleReport {
  tabId?: number;
  title?: string;
}

// 要建立的网页组件，以及对照网页的 webId（为空时不需要）
export type ShowPages = (pages: HostedPage[], control: string) => void;

interface WorkerOptions {
  script: string;
  scope: string;
  imported: string[];
  isNew: boolean;
  isModule: boolean;
}

// 注册给网页的对象。约定见 Bridge.ets：每个方法第一行同步取调用方地址
class PageBridge {
  private readonly bridge: Bridge;
  private readonly webId: string;
  private readonly controller: webview.WebviewController;

  constructor(bridge: Bridge, webId: string, controller: webview.WebviewController) {
    this.bridge = bridge;
    this.webId = webId;
    this.controller = controller;
  }

  open(key: Raw): string {
    const frameUrl = this.frameUrl();
    return this.bridge.open(this.webId, frameUrl, key);
  }

  moduleUrl(token: Raw, path: Raw): string {
    const frameUrl = this.frameUrl();
    return this.bridge.moduleUrl(this.webId, frameUrl, token, path);
  }

  call(token: Raw, method: Raw, args: Raw, data: Raw): string {
    const frameUrl = this.frameUrl();
    return this.bridge.call(this.webId, frameUrl, token, method, args, data);
  }

  take(token: Raw): string {
    const frameUrl = this.frameUrl();
    return this.bridge.take(this.webId, frameUrl, token);
  }

  renewBell(token: Raw): string {
    const frameUrl = this.frameUrl();
    return this.bridge.renewBell(this.webId, frameUrl, token);
  }

  private frameUrl(): string {
    try {
      return this.controller.getLastJavascriptProxyCallingFrameUrl();
    } catch {
      return '';
    }
  }
}

function random(): string {
  return util.generateRandomUUID(false).replace(/-/g, '');
}

function later(run: () => void, ms: number): () => void {
  const timer = setTimeout(run, ms);
  return (): void => clearTimeout(timer);
}

export class ExtensionRuntime implements ExtensionWatcher {
  readonly sessions: Sessions;
  readonly router: Router;
  readonly bridge: Bridge;
  readonly tabs: TabViews;
  private readonly context: common.UIAbilityContext;
  private readonly shared: SharedExtensions;
  private readonly host: PageHost;
  private readonly settings: SettingsHost;
  private readonly alarms: AlarmClock;
  private readonly network: ExtensionNetwork;
  private readonly storage: preferences.Preferences | undefined;
  private readonly controllers: Map<string, webview.WebviewController> = new Map();
  private readonly expected: Map<string, ExpectedPage> = new Map();
  private readonly intercepting: Map<string, ExtensionIntercepting> = new Map();
  // 每次启动后台时重新读取，握手时直接使用
  private readonly startTexts: Map<string, string> = new Map();
  private readonly builtIn: Map<string, string> = new Map();
  private view: ShowPages | undefined = undefined;
  // 恢复检查已完成，view 可以显示后台
  private isShowing: boolean = false;
  private control: string = '';
  // 可以运行、没有在更新的扩展
  private runnable: InstalledExtension[] = [];
  // 有启用的扩展，包括正在更新的
  private hasEnabled: boolean = false;
  // 可以运行的扩展可能变了
  onRunnable: () => void = () => {};
  // 自带翻译扩展报告的状态，内容见 Builtin.ets 的 translationReport
  onTranslation: (tabId: number, state: string) => void = () => {};
  // 后台还没有开始启动时，等着给它发消息的标签页
  private starting: (() => void)[] = [];

  constructor(context: common.UIAbilityContext) {
    this.context = context;
    this.shared = sharedExtensions(context);
    this.storage = this.openStorage();
    const data = extensionStorage(context);
    this.router = new Router({
      wake: (id: string): Promise<void> => this.wake(id),
      tab: (id: string, tabId: number): TabInfo | undefined => this.tabs.tab(id, tabId),
      later: later
    });
    this.network = new ExtensionNetwork(context, (token: string, type: string, id: string, text: string): boolean =>
      this.router.push(token, type, id, text), (token: string): Promise<void> | undefined => this.bridge.drained(token));
    this.sessions = new Sessions(random, (session: Session): void => {
      this.bridge.ended(session.token);
      this.router.leave(session.token);
      this.network.proxy.closed(session.token);
      this.host.sessionEnded(session.token);
    }, (id: string, url: string): Reach => this.tabs.reach(id, url));
    this.alarms = new AlarmClock({
      now: (): number => Date.now(),
      later: later,
      save: (text: string): void => this.save(ALARMS_KEY, text),
      isReady: (id: string): boolean => this.host.isReady(id),
      fire: (id: string, alarm: AlarmInfo): void => {
        this.router.emit(id, ON_ALARM, JSON.stringify([alarm]), false);
      }
    }, this.saved(ALARMS_KEY));
    this.host = new PageHost({
      background: (id: string): Promise<HostedPage | undefined> => this.backgroundOf(id),
      offscreen: (id: string, url: string): Promise<HostedPage> => this.offscreenOf(id, url),
      show: (pages: HostedPage[], control: string): void => this.show(pages, control),
      closeWeb: (webId: string): void => this.closeWeb(webId),
      closeExtension: (id: string): void => this.sessions.closeExtension(id),
      ended: (id: string): void => {
        data.endSession(id);
        this.startTexts.delete(id);
        this.network.forget(id);
      },
      alive: (webId: string): Promise<void> => this.isAlive(webId),
      seen: (id: string): string => this.saved(VERSION_KEY + id),
      remember: (id: string, version: string): void => this.save(VERSION_KEY + id, version),
      emit: (id: string, event: string, text: string): void => this.router.emit(id, event, text, false),
      started: (): void => this.alarms.check(),
      changed: (): void => this.shared.queue.changed(),
      now: (): number => Date.now(),
      later: later
    });
    this.settings = new SettingsHost({
      isRunnable: (id: string): boolean => this.runnable.some((item: InstalledExtension): boolean => item.id === id),
      build: (id: string, url: string): Promise<HostedPage> => this.pageOf(id, url, 'options'),
      close: (webId: string): void => {
        // 桥连着整个运行层，网页组件关闭后不能再留着它
        try {
          this.controllers.get(webId)?.deleteJavaScriptRegister(EXTENSION_BRIDGE);
        } catch (error) {
          logFailure('disconnecting a settings page', error as Error);
        }
        this.closeWeb(webId);
      }
    });
    this.tabs = new TabViews({
      context: context, sessions: this.sessions,
      shim: (): string => this.rawFile('shim.js'),
      bridge: (webId: string, controller: webview.WebviewController): object => new PageBridge(this.bridge, webId, controller),
      bells: (webId: string): Bells => this.bells(webId),
      runnable: (): InstalledExtension[] => this.runnable,
      isEnabled: (): boolean => this.hasEnabled,
      emit: (id: string, event: string, text: string): void => this.router.emit(id, event, text, false),
      isHeard: (id: string): boolean => this.router.isHeard(id, 'tabs.'),
      saved: (key: string): string => this.saved(key),
      save: (key: string, value: string): void => this.save(key, value)
    });
    const others: Map<string, Handler> = new Map();
    others.set('page.ready', async (session: Session): Promise<Outcome> => {
      const done: Outcome = { ok: true, code: '', error: '', data: '' };
      // 只认主文档，它的子框架也可能是本扩展的页面
      if (session.frameId === 0) {
        this.host.ready(session.webId, session.token);
      }
      return done;
    });
    others.set('action.setTitle', async (session: Session, method: string, args: Args, data: string): Promise<Outcome> => {
      const done: Outcome = { ok: true, code: '', error: '', data: '' };
      // 其他扩展没有工具栏按钮，忽略
      if (session.extensionId !== BUILTIN_TRANSLATOR_ID || session.caller !== 'extension') {
        return done;
      }
      try {
        const report = JSON.parse(data) as TitleReport;
        if (typeof report.tabId === 'number' && typeof report.title === 'string') {
          this.onTranslation(report.tabId, report.title);
        }
      } catch (error) {
        logFailure('reading a translation report', error as Error);
      }
      return done;
    });
    const handlers = new NativeHandlers({
      storage: (session: Session, method: string, args: Args, text: string): Promise<Outcome> =>
        data.handle(session, method, args, text),
      contexts: (id: string): ContextInfo[] => this.contexts(id),
      offscreen: this.host,
      tabs: this.tabs,
      alarms: this.alarms,
      network: this.network.proxy,
      others: others,
      now: (): number => Date.now()
    });
    this.bridge = new Bridge(this.sessions, this.router, {
      mailbox: (overflowed: () => void): Mailbox => new Mailbox(random, overflowed), quota: new Quota(),
      reset: (token: string): void => {
        logFailure('collecting extension messages', new Error('a page left too many'));
        this.network.proxy.closed(token);
      },
      startData: (id: string): string => this.startText(id),
      // 一次性地址只给网页里的页面脚本用
      moduleUrl: (session: Session, path: string): string =>
        session.caller === 'page' ? this.tabs.moduleUrl(session, path) : '',
      handle: (session: Session, method: string, args: Args, text: string): Promise<Outcome> =>
        handlers.handle(session, method, args, text)
    });
    connectStorageEvents((id: string, event: string, text: string, toPages: boolean, from: Session): void =>
      this.router.emit(id, event, text, toPages, from));
    this.shared.watcher = this;
  }

  // 界面出现时调用。网页组件不能换界面，旧界面还在时先让它全部移除，再在新界面重新建立
  async begin(show: ShowPages): Promise<void> {
    this.leave();
    this.view = show;
    await this.shared.recovered();
    if (this.view === show) {
      this.isShowing = true;
      this.changed();
      this.alarms.check();
      const waiting = this.starting;
      this.starting = [];
      waiting.forEach((resolve: () => void): void => resolve());
    }
  }

  // 恢复上次的标签页时，页面脚本可能先于后台发消息
  private async wake(id: string): Promise<void> {
    if (!this.isShowing) {
      await new Promise<void>((resolve: () => void): void => { this.starting.push(resolve); });
    }
    await this.host.wake(id);
  }

  // 标签页的网页组件建立时调用，同步准备好注入脚本
  openTab(tabId: number, incognito: boolean, show: ShowScripts): ExtensionTab {
    if (this.shared.store.read().some(canRun)) {
      // 上次中断的更新要先恢复，其中恢复文件的部分是同步做完的
      void this.shared.recovered();
    }
    this.readRunnable();
    return new ExtensionTab(this.tabs, this.sessions, tabId, incognito, show);
  }

  // 新界面可能先于旧界面销毁出现，只停自己
  end(show: ShowPages): void {
    if (this.view === show) {
      this.leave();
    }
  }

  private leave(): void {
    this.isShowing = false;
    this.alarms.pause();
    this.host.shutdown();
    this.settings.shutdown();
    this.view = undefined;
  }

  private show(pages: HostedPage[], control: string): void {
    if (control !== this.control) {
      this.controllers.delete(this.control);
      this.control = control;
    }
    this.view?.(pages, control);
  }

  foreground(): void {
    if (this.isShowing) {
      this.host.check();
      this.alarms.check();
    }
  }

  hold(id: string): void {
    this.host.stop(id);
    this.readRunnable();
    this.tabs.refresh();
    this.settings.stop(id);
  }

  release(id: string, done: boolean): void {
    if (done) {
      this.alarms.forget(id);
      this.tabs.forget(id);
    }
    if (!this.shared.store.has(id)) {
      this.save(VERSION_KEY + id, '');
    }
    this.changed();
  }

  changed(): void {
    const list = this.readRunnable();
    if (list === undefined) {
      return;
    }
    list.filter((item: InstalledExtension): boolean => !item.incognito)
      .forEach((item: InstalledExtension): void => this.sessions.closeIncognito(item.id));
    if (this.isShowing) {
      this.host.sync(this.runnable);
    }
    this.settings.sync();
    this.tabs.refresh();
  }

  // 返回整个登记表。读不出来时保持现状，不能当作全部停用
  private readRunnable(): InstalledExtension[] | undefined {
    const list = this.shared.store.readable();
    if (list !== undefined) {
      this.hasEnabled = list.some(canRun);
      this.runnable = list.filter((item: InstalledExtension): boolean =>
        canRun(item) && this.shared.held.indexOf(item.id) < 0);
      this.onRunnable();
    }
    return list;
  }

  // 有可以运行的扩展
  isOn(): boolean {
    return this.runnable.length > 0;
  }

  // 自带的翻译扩展能在这类标签页里运行
  translates(incognito: boolean): boolean {
    return this.runnable.some((item: InstalledExtension): boolean =>
      item.id === BUILTIN_TRANSLATOR_ID && (!incognito || item.incognito));
  }

  // 菜单点击交给自带的翻译扩展。isCurrent：点菜单时的网页是否还在。后台没有起来时返回 false
  async clickTranslator(tabId: number, incognito: boolean, isCurrent: () => boolean): Promise<boolean> {
    if (!this.translates(incognito)) {
      return false;
    }
    // 点击时就记下是哪个文档：之后换了页，扩展的消息到不了新网页
    const documents = this.router.documentsIn(BUILTIN_TRANSLATOR_ID, tabId);
    try {
      await this.wake(BUILTIN_TRANSLATOR_ID);
    } catch (error) {
      logFailure('starting the translator', error as Error);
      return false;
    }
    if (!isCurrent()) {
      return true;
    }
    // 启用扩展之前打开的网页里没有内容脚本
    if (documents.length === 0) {
      this.onTranslation(tabId, 'unready');
      return true;
    }
    // 正在换页：新旧网页的脚本都在，分不清点的是哪一个
    if (documents.length > 1) {
      this.onTranslation(tabId, 'loading');
      return true;
    }
    if (!this.translates(incognito) || !this.router.isHeard(BUILTIN_TRANSLATOR_ID, ON_CLICKED)) {
      return false;
    }
    const tab: TabInfo = this.tabs.tab(BUILTIN_TRANSLATOR_ID, tabId) ?? { id: tabId };
    const clicked: ClickedTab = { id: tabId, index: tab.index, windowId: tab.windowId, active: tab.active,
      incognito: tab.incognito, status: tab.status, url: tab.url, title: tab.title, documentId: documents[0] };
    this.router.emit(BUILTIN_TRANSLATOR_ID, ON_CLICKED, JSON.stringify([clicked]), false);
    return true;
  }

  isStopped(id: string): boolean {
    return this.host.isStopped(id);
  }

  // ---- 设置页 ----
  // 扩展声明的设置页地址，没有时返回空
  settingsAddress(id: string): string {
    try {
      const page = optionsPage(readPageManifest(this.folder(id)));
      return page === '' ? '' : pageAddress(extensionUrl(id, '') + page);
    } catch (error) {
      logFailure('reading the settings page of an extension', error as Error);
      return '';
    }
  }

  // 只给扩展中心用。ended 在页面被结束时调用，关闭时传同一个
  async openSettings(url: string, ended: () => void): Promise<HostedPage | undefined> {
    await this.shared.recovered();
    this.readRunnable();
    return this.settings.open(parseExtensionUrl(url)?.id ?? '', url, ended);
  }

  closeSettings(ended: () => void): void {
    this.settings.close(ended);
  }

  // 页面关闭了自己
  endSettings(webId: string): void {
    this.settings.end(webId);
  }

  private closeWeb(webId: string): void {
    this.controllers.delete(webId);
    this.intercepting.get(webId)?.prepared.clear();
    this.intercepting.delete(webId);
    this.expected.get(webId)?.cancel();
    this.expected.delete(webId);
    this.sessions.closeWeb(webId);
  }

  // 在 onControllerAttached 里调用，网页组件的 src 为空。桥和资源服务都要先于加载装好
  attach(page: HostedPage, controller: webview.WebviewController): void {
    // 组件建好之前，设置页可能已经关闭
    if (page.kind === 'options' && !this.settings.has(page.webId)) {
      return;
    }
    try {
      controller.registerJavaScriptProxy(new PageBridge(this.bridge, page.webId, controller), EXTENSION_BRIDGE,
        BRIDGE_METHODS);
      const expected = new ExpectedPage();
      const prepared = createPreparedFiles();
      const modules = createModuleUrls();
      const bells = this.bells(page.webId);
      this.intercepting.set(page.webId, {
        context: this.context, bells: bells, modules: modules, prepared: prepared, incognito: false,
        manifest: (): string | undefined => undefined
      });
      serveExtension(controller, {
        context: this.context, bells: bells, pages: expected, modules: modules, prepared: prepared,
        // 扩展自己的页面里，脚本不改
        isModule: (): boolean => false,
        id: page.id, files: page.files, preface: page.preface
      });
      this.controllers.set(page.webId, controller);
      this.expected.set(page.webId, expected);
      expected.expect(page.address);
      controller.loadUrl(page.address);
    } catch (error) {
      logFailure('opening an extension page', error as Error);
      this.failed(page.webId);
    }
  }

  private bells(webId: string): Bells {
    const bells: Bells = {
      connect: (extensionId: string, frameUrl: string, number: string, bell: Bell): boolean =>
        this.bridge.connectBell(webId, extensionId, frameUrl, number, bell),
      stopped: (number: string): void => this.bridge.stoppedBell(webId, number),
      refused: (number: string): void => this.bridge.refusedBell(webId, number),
      isFree: (number: string): boolean => this.bridge.isFreeBell(webId, number)
    };
    return bells;
  }

  // 对照网页是空白的，不注册桥
  attachControl(webId: string, controller: webview.WebviewController): void {
    if (webId === this.control) {
      this.controllers.set(webId, controller);
    }
  }

  // 每个请求都会问，返回 null 时照常进行
  intercept(webId: string, request: WebResourceRequest): WebResourceResponse | null {
    const work = this.intercepting.get(webId);
    return work === undefined ? null : interceptExtension(request, work);
  }

  // 主页面已显示，之后的请求都带有页面地址
  committed(webId: string): void {
    this.expected.get(webId)?.committed();
  }

  failed(webId: string): void {
    if (!this.settings.end(webId)) {
      this.host.failed(webId);
    }
  }

  exited(webId: string, isCrash: boolean): void {
    if (!this.settings.end(webId)) {
      this.host.exited(webId, isCrash);
    }
  }

  // 离屏文档自己调用 window.close
  async closedItself(page: HostedPage): Promise<void> {
    if (page.kind === 'offscreen') {
      this.failed(page.webId);
    }
  }

  private async backgroundOf(id: string): Promise<HostedPage | undefined> {
    const folder = this.folder(id);
    const manifest = await readManifestText(folder);
    if (manifest === undefined) {
      throw new Error('Unreadable manifest');
    }
    await this.prepareStart(id, folder, manifest);
    const background = backgroundScript(manifest);
    const script = background === undefined ? '' : extensionUrl(id, background.path);
    if (background === undefined || parseExtensionUrl(script) === undefined) {
      return undefined;
    }
    const imported = background.isModule ? [] : (await this.imports(folder, background.path))
      .map((path: string): string => extensionUrl(id, path));
    const options: WorkerOptions = {
      script: script, scope: extensionUrl(id, ''), imported: imported,
      isNew: this.saved(VERSION_KEY + id) !== this.version(id), isModule: background.isModule
    };
    const path = besideScript(background.path, BACKGROUND_FILE);
    const files: Map<string, string> = new Map();
    files.set(WORKER_FILE, '(' + this.rawFile('worker.js') + '\n)(' + JSON.stringify(options) + ')');
    files.set(path, backgroundPage([extensionUrl(id, SHIM_FILE), extensionUrl(id, WORKER_FILE)].concat(imported),
      script, background.isModule));
    return this.hosted(id, 'background', extensionUrl(id, path), '', files);
  }

  private offscreenOf(id: string, url: string): Promise<HostedPage> {
    return this.pageOf(id, url, 'offscreen');
  }

  // offscreen 文档和设置页：应用打开的、扩展包里的一个网页
  private async pageOf(id: string, url: string, kind: 'offscreen' | 'options'): Promise<HostedPage> {
    const address = pageAddress(url);
    const parsed = parseExtensionUrl(address);
    // 文件不存在时系统也会显示一个空页面，会被当成加载成功，所以先检查
    if (parsed === undefined || parsed.id !== id || parsed.token !== '' || contentType(parsed.path) !== 'text/html' ||
      await readPackaged(this.folder(id), parsed.path, MAX_SCRIPT_BYTES) === undefined) {
      throw new Error('The extension page cannot be opened');
    }
    // 没有后台在运行过的扩展，握手内容还没有读
    if (!this.startTexts.has(id) && this.tabs.startText(id) === undefined) {
      const manifest = await readManifestText(this.folder(id));
      if (manifest === undefined) {
        throw new Error('Unreadable manifest');
      }
      await this.prepareStart(id, this.folder(id), manifest);
    }
    return this.hosted(id, kind, address,
      '<!DOCTYPE html><script src="' + extensionUrl(id, SHIM_FILE) + '"></script>', new Map());
  }

  // 应用自己打开的页面，地址已知，不用等平台的跳转通知：它可能晚于页面握手到达
  private hosted(id: string, kind: PageKind, address: string, preface: string, files: Map<string, string>): HostedPage {
    const webId = kind + ':' + random();
    this.sessions.addWeb(webId, -1, false);
    this.sessions.navigated(webId, address, true);
    files.set(SHIM_FILE, buildPageShim(this.rawFile('shim.js'), this.rawFile('network.js'), this.sessions.grant(webId, id),
      kind === 'options' ? '' : kind));
    const page: HostedPage = {
      webId: webId, id: id, kind: kind, address: address, preface: preface, files: files
    };
    return page;
  }

  private async prepareStart(id: string, folder: string, manifest: string): Promise<void> {
    const languages = i18n.System.getPreferredLanguageList();
    const locales: string[] = [];
    for (const name of localeFolders(languages, defaultLocale(manifest))) {
      const text = await readPackaged(folder, '_locales/' + name + '/messages.json', MAX_LOCALE_BYTES);
      if (text !== undefined) {
        locales.push(text);
      }
    }
    // 扩展自己的页面用不到 modules，网页用的是 TabViews 准备的那一份
    this.startTexts.set(id, startData(id, manifest, locales, languages, []));
  }

  // 被引入的文件自己也可以引入，先执行最里层的
  private async imports(folder: string, path: string, known: string[] = []): Promise<string[]> {
    const source = await readPackaged(folder, path, MAX_SCRIPT_BYTES);
    const found: string[] = [];
    for (const file of source === undefined ? [] : importedScripts(source, path)) {
      if (known.indexOf(file) >= 0 || file === path) {
        continue;
      }
      known.push(file);
      const inner = await this.imports(folder, file, known);
      inner.concat([file]).forEach((one: string): void => { found.push(one); });
    }
    return found;
  }

  private startText(id: string): string {
    const text = this.tabs.startText(id) ?? this.startTexts.get(id);
    if (text === undefined) {
      throw new Error('The extension is not running');
    }
    return text;
  }

  private contexts(id: string): ContextInfo[] {
    return this.host.pages().filter((page: HostedPage): boolean => page.id === id).map((page: HostedPage): ContextInfo => {
      const isDocument = page.kind === 'offscreen';
      const context: ContextInfo = {
        contextId: page.webId, contextType: isDocument ? 'OFFSCREEN_DOCUMENT' : 'BACKGROUND',
        documentUrl: isDocument ? page.address : undefined,
        documentOrigin: isDocument ? extensionUrl(id, '').slice(0, -1) : undefined,
        tabId: -1, frameId: isDocument ? 0 : -1, windowId: -1, incognito: false
      };
      return context;
    });
  }

  private async isAlive(webId: string): Promise<void> {
    const controller = this.controllers.get(webId);
    if (controller === undefined) {
      throw new Error('No web view');
    }
    await controller.runJavaScript('1');
  }

  private version(id: string): string {
    return this.shared.store.read().find((item: InstalledExtension): boolean => item.id === id)?.info.version ?? '';
  }

  private folder(id: string): string {
    return this.context.filesDir + '/extensions/' + id;
  }

  private rawFile(name: string): string {
    const known = this.builtIn.get(name);
    if (known !== undefined) {
      return known;
    }
    const bytes = this.context.resourceManager.getRawFileContentSync('extension/' + name);
    const text = util.TextDecoder.create('utf-8').decodeToString(bytes);
    this.builtIn.set(name, text);
    return text;
  }

  private openStorage(): preferences.Preferences | undefined {
    try {
      return preferences.getPreferencesSync(this.context, { name: STORE_NAME });
    } catch (error) {
      logFailure('opening the extension runtime data', error as Error);
      return undefined;
    }
  }

  private saved(key: string): string {
    try {
      const value = this.storage?.getSync(key, '');
      return typeof value === 'string' ? value : '';
    } catch (error) {
      logFailure('reading the extension runtime data', error as Error);
      return '';
    }
  }

  // 空文字表示删除。没存进去时只影响下次启动，不打断运行
  private save(key: string, value: string): void {
    if (this.storage === undefined) {
      return;
    }
    try {
      if (value === '') {
        this.storage.deleteSync(key);
      } else {
        this.storage.putSync(key, value);
      }
      this.storage.flush().catch((error: Error): void => logFailure('saving the extension runtime data', error));
    } catch (error) {
      logFailure('saving the extension runtime data', error as Error);
    }
  }
}

let runtime: ExtensionRuntime | undefined = undefined;

export function extensionRuntime(context: common.UIAbilityContext): ExtensionRuntime {
  if (runtime === undefined) {
    runtime = new ExtensionRuntime(context);
  }
  return runtime;
}
