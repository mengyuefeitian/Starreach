// 标签页里的扩展：给每个网页组件准备注入脚本、桥和资源服务，并把标签页的变化告诉扩展。
// 没有可以运行的扩展时，网页组件得到空的脚本列表，不注册桥，也不提供扩展地址。
//
// 注入内容、桥和资源服务的变化，对已经打开的网页都要刷新后才生效；会话在停用时立即结束。
import { common } from '@kit.AbilityKit';
import { taskpool, util } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { i18n } from '@kit.LocalizationKit';
import { isWebAddress } from '../BrowserPolicy';
import { BRIDGE_METHODS, EXTENSION_BRIDGE, Session, Sessions } from './Bridge';
import { buildInjection, InjectionSource } from './Injection';
import { ContentScript, contentReach, matchesPattern, Reach } from './MatchPattern';
import { TabInfo } from './Messaging';
import { TabsWork } from './NativeHandlers';
import { logFailure } from './PackagePlatform';
import { moduleScriptsTask } from './PackageTasksPlatform';
import { PagePackage, readPageManifest, readPagePackage } from './PagePackagePlatform';
import { PreparedFiles } from './PreparedFiles';
import { InstalledExtension } from './Registry';
import { ExpectedPage, EXTENSION_SCHEME, ModuleUrls } from './Resources';
import { Bells, createModuleUrls, createPreparedFiles, interceptExtension, serveExtension } from './SchemePlatform';
import { OpenLimit, TabAccess, tabAccess, tabEvents, TabState, visibleTabs } from './TabEvents';

const MODULES_KEY = 'modules:';
const MAX_MODULE_CHECKS = 3;

// isWatched：有启用的扩展，要知道网页里有没有输入。这个标签页里没有扩展脚本时也一样，见 TabDiscard.ets
export type ShowScripts = (scripts: ScriptItem[], isWatched: boolean) => void;

// 扩展要打开的网页没有打开：own 是扩展自己的页面，还不支持；full 是标签页已满；often 是一分钟内打开得太多
export type OpenRefusal = 'own' | 'full' | 'often';

// 界面上的标签页
export interface TabSource {
  states: () => TabState[];
  // 返回新标签页的编号，-1 表示没有打开。地址为 http、https，或为空
  open: (url: string, active: boolean) => number;
  // 要告诉用户
  refused: (reason: OpenRefusal) => void;
}

export interface TabViewsWork {
  context: common.UIAbilityContext;
  sessions: Sessions;
  // 垫片的内容
  shim: () => string;
  // 注册给网页的对象，方法见 Bridge.ets
  bridge: (webId: string, controller: webview.WebviewController) => object;
  bells: (webId: string) => Bells;
  // 可以运行、没有在更新的扩展
  runnable: () => InstalledExtension[];
  // 有启用的扩展，正在更新的也算
  isEnabled: () => boolean;
  emit: (id: string, event: string, data: string) => void;
  // 扩展有没有订阅标签页事件
  isHeard: (id: string) => boolean;
  saved: (key: string) => string;
  save: (key: string, value: string) => void;
}

interface Injected {
  from: PagePackage;
  item: ScriptItem;
}

interface TabView {
  webId: string;
  // 见 Injection.ets 的 pass
  pass: string;
  tabId: number;
  incognito: boolean;
  show: ShowScripts;
  injected: Injected[];
  isWatched: boolean;
  modules: ModuleUrls;
  prepared: PreparedFiles;
  controller: webview.WebviewController | undefined;
  // 桥在网页组件上；资源服务装上后不再去掉，停用的扩展由它自己拒绝
  hasBridge: boolean;
  isServing: boolean;
}

interface SavedModules {
  version: string;
  paths: string[];
}

function newWebId(): string {
  return 'tab:' + util.generateRandomUUID(false);
}

function newMark(): string {
  return util.generateRandomUUID(false).replace(/-/g, '');
}

export class TabViews implements TabsWork {
  readonly matches: (pattern: string, url: string) => boolean = matchesPattern;
  private readonly work: TabViewsWork;
  private views: TabView[] = [];
  private packages: PagePackage[] = [];
  // 正在检查模块，或读不出来的扩展。文件替换后重新开始
  private skipped: Map<string, string> = new Map();
  // 检查模块失败的次数。偶然的失败在下次刷新时再试，总是失败的不能每开一个标签页就试一次
  private readonly failures: Map<string, number> = new Map();
  private readonly opens: OpenLimit = new OpenLimit((): number => Date.now());
  private source: TabSource | undefined = undefined;
  private known: TabState[] | undefined = undefined;
  private readonly accesses: Map<string, TabAccess> = new Map();

  constructor(work: TabViewsWork) {
    this.work = work;
  }

  // ---- 网页组件 ----
  // 组件建立时调用。show 在返回之前就可能被调用，脚本从下一次加载网页开始生效
  add(tabId: number, incognito: boolean, show: ShowScripts): TabView {
    const view: TabView = {
      webId: newWebId(), pass: newMark(), tabId: tabId, incognito: incognito, show: show, injected: [], isWatched: false, modules: createModuleUrls(),
      prepared: createPreparedFiles(), controller: undefined, hasBridge: false, isServing: false
    };
    this.work.sessions.addWeb(view.webId, tabId, incognito);
    this.views = this.views.concat([view]);
    this.refresh();
    return view;
  }

  // 在 onControllerAttached 里、加载网页之前调用
  attach(view: TabView, controller: webview.WebviewController): void {
    if (view.controller !== controller) {
      view.controller = controller;
      view.hasBridge = false;
      view.isServing = false;
    }
    this.serve(view);
  }

  // 渲染进程退出后，同一个组件也可能重新加载
  restart(view: TabView): void {
    if (this.views.indexOf(view) >= 0) {
      this.work.sessions.addWeb(view.webId, view.tabId, view.incognito);
      view.injected = [];
      view.prepared.clear();
      view.modules.clear();
      this.inject(view);
    }
  }

  remove(view: TabView): void {
    this.views = this.views.filter((item: TabView): boolean => item !== view);
    this.work.sessions.closeWeb(view.webId);
    view.prepared.clear();
    view.modules.clear();
    this.disconnect(view);
  }

  // 桥连着整个运行层，网页组件关闭后不能再留着它
  private disconnect(view: TabView): void {
    if (view.controller !== undefined && view.hasBridge) {
      try {
        view.controller.deleteJavaScriptRegister(EXTENSION_BRIDGE);
      } catch (error) {
        logFailure('disconnecting a closed tab from the extensions', error as Error);
      }
    }
    view.hasBridge = false;
    view.controller = undefined;
  }

  // 每个请求都会问，返回 null 时照常进行
  intercept(view: TabView, request: WebResourceRequest): WebResourceResponse | null {
    return view.injected.length === 0 && !view.isServing ? null : interceptExtension(request, {
      context: this.work.context, bells: this.work.bells(view.webId), modules: view.modules, prepared: view.prepared,
      incognito: view.incognito,
      manifest: (id: string): string | undefined =>
        this.packages.find((item: PagePackage): boolean => item.id === id)?.manifest
    });
  }

  // 登记表变了，或文件替换之前和之后
  refresh(): void {
    const runnable = this.work.runnable();
    const isCurrent = (item: PagePackage): boolean => runnable.some((one: InstalledExtension): boolean =>
      one.id === item.id && one.info.version === item.version);
    this.packages.filter((item: PagePackage): boolean => !isCurrent(item))
      .forEach((item: PagePackage): void => this.work.sessions.closeExtension(item.id));
    this.packages = this.packages.filter(isCurrent);
    this.skipped.forEach((version: string, id: string): void => {
      if (!runnable.some((one: InstalledExtension): boolean => one.id === id && one.info.version === version)) {
        this.skipped.delete(id);
      }
    });
    this.accesses.clear();
    if (this.views.length > 0) {
      runnable.forEach((item: InstalledExtension): void => this.load(item));
    }
    this.views.forEach((view: TabView): void => this.inject(view));
    this.remember();
  }

  // 握手时的内容，没有时返回 undefined
  startText(id: string): string | undefined {
    return this.packages.find((item: PagePackage): boolean => item.id === id)?.start;
  }

  // 页面脚本能不能在这个地址握手。扩展已停用或还没读出来时返回空，都不能握手
  reach(id: string, url: string): Reach {
    const known = this.packages.find((item: PagePackage): boolean => item.id === id);
    return contentReach(known?.sources.map((source: InjectionSource): ContentScript => source.script) ?? [], url);
  }

  // 只有 isModuleScript 认出的脚本才发，其余的返回空
  moduleUrl(session: Session, path: string): string {
    const view = this.views.find((item: TabView): boolean => item.webId === session.webId);
    const known = this.packages.find((item: PagePackage): boolean => item.id === session.extensionId);
    return view === undefined || known === undefined || known.modules.indexOf(path) < 0 ? '' :
      view.modules.issue(session.extensionId, path, session.url);
  }

  // 扩展已删除，或文件已替换
  forget(id: string): void {
    this.work.save(MODULES_KEY + id, '');
    this.failures.delete(id);
    this.skipped.delete(id);
  }

  private load(item: InstalledExtension): void {
    if (this.skipped.has(item.id) || this.packages.some((known: PagePackage): boolean => known.id === item.id)) {
      return;
    }
    const modules = this.savedModules(item);
    if (modules === undefined) {
      this.skipped.set(item.id, item.info.version);
      void this.findModules(item);
      return;
    }
    try {
      this.packages = this.packages.concat([readPagePackage(item.id, item.info.version, this.folder(item.id),
        i18n.System.getPreferredLanguageList(), modules)]);
    } catch (error) {
      this.skipped.set(item.id, item.info.version);
      logFailure('reading the page scripts of an extension', error as Error);
    }
  }

  private async findModules(item: InstalledExtension): Promise<void> {
    try {
      const paths = await taskpool.execute(moduleScriptsTask, this.folder(item.id)) as string[];
      // 期间更新、停用过的话，skipped 里已经不是这一次
      if (this.skipped.get(item.id) === item.info.version) {
        const saved: SavedModules = { version: item.info.version, paths: paths };
        this.work.save(MODULES_KEY + item.id, JSON.stringify(saved));
        this.skipped.delete(item.id);
        this.refresh();
      }
    } catch (error) {
      logFailure('checking the modules of an extension', error as Error);
      const failed = (this.failures.get(item.id) ?? 0) + 1;
      this.failures.set(item.id, failed);
      if (failed < MAX_MODULE_CHECKS && this.skipped.get(item.id) === item.info.version) {
        this.skipped.delete(item.id);
      }
    }
  }

  private savedModules(item: InstalledExtension): string[] | undefined {
    try {
      const saved = JSON.parse(this.work.saved(MODULES_KEY + item.id)) as SavedModules;
      return saved.version === item.info.version && Array.isArray(saved.paths) ? saved.paths : undefined;
    } catch {
      return undefined;
    }
  }

  private folder(id: string): string {
    return this.work.context.filesDir + '/extensions/' + id;
  }

  // 没有变化的扩展保留原来的密钥和脚本，不重新登记
  private inject(view: TabView): void {
    const allowed = this.work.runnable().filter((item: InstalledExtension): boolean => !view.incognito || item.incognito);
    const wanted = this.packages.filter((item: PagePackage): boolean => item.sources.length > 0 &&
      allowed.some((one: InstalledExtension): boolean => one.id === item.id));
    const next: Injected[] = [];
    for (const item of wanted) {
      const before = view.injected.find((one: Injected): boolean => one.from === item);
      const made: Injected = before ?? { from: item, item: this.script(view, item) };
      next.push(made);
    }
    const isSame = next.length === view.injected.length &&
      next.every((one: Injected, at: number): boolean => one === view.injected[at]);
    // 停用、更新、删除，或关闭了无痕开关：准备好的文件和一次性地址都作废
    view.injected.filter((one: Injected): boolean => next.indexOf(one) < 0).forEach((one: Injected): void => {
      view.prepared.clear(one.from.id);
      view.modules.clear(one.from.id);
    });
    const isWatched = this.work.isEnabled();
    if (!isSame || isWatched !== view.isWatched) {
      view.injected = next;
      view.isWatched = isWatched;
      view.show(next.map((one: Injected): ScriptItem => one.item), isWatched);
    }
    this.serve(view);
  }

  private script(view: TabView, item: PagePackage): ScriptItem {
    const made: ScriptItem = {
      script: buildInjection(item.sources, this.work.shim(), this.work.sessions.grant(view.webId, item.id), newMark(),
        view.pass),
      scriptRules: ['*']
    };
    return made;
  }

  private serve(view: TabView): void {
    const isNeeded = view.injected.length > 0;
    if (view.controller === undefined) {
      return;
    }
    try {
      if (isNeeded && !view.hasBridge) {
        view.controller.registerJavaScriptProxy(this.work.bridge(view.webId, view.controller), EXTENSION_BRIDGE,
          BRIDGE_METHODS);
        view.hasBridge = true;
      } else if (!isNeeded && view.hasBridge) {
        view.controller.deleteJavaScriptRegister(EXTENSION_BRIDGE);
        view.hasBridge = false;
      }
      if (isNeeded && !view.isServing) {
        // 标签页里不打开扩展自己的页面，所以不登记 id，也不会声明 pages
        serveExtension(view.controller, {
          context: this.work.context, bells: this.work.bells(view.webId), pages: new ExpectedPage(), modules: view.modules,
          isModule: (id: string, path: string): boolean => this.packages.some((item: PagePackage): boolean =>
            item.id === id && item.modules.indexOf(path) >= 0),
          prepared: view.prepared
        });
        view.isServing = true;
      }
    } catch (error) {
      logFailure('connecting a tab to the extensions', error as Error);
    }
  }

  // ---- 标签页接口 ----
  // 界面出现时调用
  use(source: TabSource): void {
    this.source = source;
    this.known = undefined;
    this.remember();
  }

  // 有扩展能运行时才比较标签页的变化，第一次变化也要有得比。已经记下的不更新，免得漏报
  private remember(): void {
    if (this.work.runnable().length === 0) {
      this.known = undefined;
    } else if (this.known === undefined) {
      this.known = this.source?.states();
    }
  }

  // 新界面可能先于旧界面销毁出现，只去掉自己
  drop(source: TabSource): void {
    if (this.source === source) {
      this.source = undefined;
      this.known = undefined;
    }
  }

  // 标签页的任何变化。加载进度变化时也会调用，没有扩展时马上返回
  tabsChanged(): void {
    const runnable = this.work.runnable();
    if (this.source === undefined || runnable.length === 0) {
      this.known = undefined;
      return;
    }
    const before = this.known;
    const after = this.source.states();
    this.known = after;
    if (before === undefined) {
      return;
    }
    for (const item of runnable.filter((one: InstalledExtension): boolean => this.work.isHeard(one.id))) {
      const access = this.access(item);
      for (const event of tabEvents(visibleTabs(before, access, matchesPattern), visibleTabs(after, access, matchesPattern))) {
        this.work.emit(item.id, event.name, event.data);
      }
    }
  }

  list(id: string): TabInfo[] {
    const item = this.work.runnable().find((one: InstalledExtension): boolean => one.id === id);
    return item === undefined || this.source === undefined ? [] :
      visibleTabs(this.source.states(), this.access(item), matchesPattern);
  }

  tab(id: string, tabId: number): TabInfo | undefined {
    return this.list(id).find((item: TabInfo): boolean => item.id === tabId);
  }

  // 没有打开时返回 undefined。扩展自己的页面在第 3 步支持
  async create(id: string, url: string, active: boolean): Promise<TabInfo | undefined> {
    const isOwnPage = url.startsWith(EXTENSION_SCHEME + ':');
    if (this.source === undefined || (url !== '' && !isOwnPage && !isWebAddress(url))) {
      return undefined;
    }
    if (!this.opens.take(id)) {
      if (this.opens.tells(id)) {
        this.source.refused('often');
      }
      return undefined;
    }
    if (isOwnPage) {
      this.source.refused('own');
      return undefined;
    }
    const tabId = this.source.open(url, active);
    if (tabId < 0) {
      this.source.refused('full');
      return undefined;
    }
    const found = this.tab(id, tabId);
    const plain: TabInfo = { id: tabId, active: active };
    return found ?? plain;
  }

  private access(item: InstalledExtension): TabAccess {
    const known = this.accesses.get(item.id);
    if (known !== undefined) {
      return known;
    }
    let manifest = '';
    try {
      manifest = readPageManifest(this.folder(item.id));
    } catch (error) {
      logFailure('reading the manifest of an extension', error as Error);
    }
    const access = tabAccess(manifest, item.incognito);
    this.accesses.set(item.id, access);
    return access;
  }
}

/** 一个标签页网页组件。只在调试版里建立。 */
export class ExtensionTab {
  private readonly views: TabViews;
  private readonly sessions: Sessions;
  private readonly view: TabView;

  constructor(views: TabViews, sessions: Sessions, tabId: number, incognito: boolean, show: ShowScripts) {
    this.views = views;
    this.sessions = sessions;
    this.view = views.add(tabId, incognito, show);
  }

  attached(controller: webview.WebviewController): void {
    this.views.attach(this.view, controller);
  }

  starting(url: string): void {
    this.sessions.starting(this.view.webId, url);
  }

  navigated(url: string): void {
    this.sessions.navigated(this.view.webId, url, false);
  }

  // 每个请求都会问，返回 null 时照常进行
  intercept(request: WebResourceRequest): WebResourceResponse | null {
    return this.views.intercept(this.view, request);
  }

  // 主页面的跳转没有换成新文档：失败、停止，或变成下载。地址为空时表示全部
  abandoned(url: string): void {
    this.sessions.abandoned(this.view.webId, url);
  }

  rendererExited(): void {
    this.views.restart(this.view);
  }

  closed(): void {
    this.views.remove(this.view);
  }
}
