// 扩展启用时，每个打开着的网页都多占内存，太多时应用会被系统结束。所以只保留一定数量的网页，
// 超出时丢弃最久没用的：标签页还在，切回去时恢复。会丢失用户内容的网页不丢弃，宁可超出。
// 只是可能有内容的（isWarned、hasPlayed）只保留最近用过的几个。

const LIVE_TAB_LIMIT = 10;
// 内存紧张时少留几个。TED、必应这样的网页每个多占约 170 MB，10 个网页时系统日志里的可用内存最低只有约 800 MB，
// 600 MB 就开始结束应用。这里读到的数比系统日志里的多约 300 MB，打开新网页时还会一下子少 100 多 MB，所以要早一点
const SHORT_TAB_LIMIT = 5;
const SHORT_MEMORY_KB = 2000 * 1024;
// 最近用过的几个不丢弃：不能丢弃的网页很多时，来回切换的两个网页不会每次都重新加载
const RECENT_KEPT = 3;
const WARNED_KEPT = 3;
const PLAYED_KEPT = 2;
// 系统建议恢复的状态不超过这个大小，再大可能出错。网页能用 pushState 把它变得很大
export const MAX_STATE_BYTES = 512 * 1024;
// 一直加载不完的网页、没有结果的提交，过了这么久就不再当作正在进行
const LOADING_MS = 60000;
const SENDING_MS = 300000;
// 两首歌之间、缓冲时没有声音
const SILENCE_MS = 60000;
// 切换标签页后等一下再检查，让刚离开的网页先存好预览图，也避免连续切换时反复检查
const CHECK_DELAY_MS = 1500;
const ANSWER_TIMEOUT_MS = 2000;
// 一个网页里最多记住这么多个有媒体的框架
const FRAMES_KEPT = 32;

export interface LiveTab {
  id: number;
  lastUsedAt: number;
  // 有网页组件
  isLive: boolean;
  // 换了网页或组件后不同
  version: string;
  // 用 window.open 打开它、两边还能互相操作的标签页，0 表示没有
  openerId: number;
  // 用户输入过、选过文件，或允许过录音录像
  hasUnsaved: boolean;
  // 网页由 POST 请求得到，不能重新请求
  isPosted: boolean;
  isPlaying: boolean;
  isDownloading: boolean;
  hasPrompt: boolean;
  // 正在加载，或正在提交
  isBusy: boolean;
  // 能按地址重新打开。about:blank 里由别的网页写入的内容不能
  canReload: boolean;
  // 登记了 beforeunload，用户也操作过。TED、必应、GitHub 点一下就是这样，不一定有内容
  isWarned: boolean;
  // 视频或音频播放到一半
  hasPlayed: boolean;
}

function isLinked(tab: LiveTab, live: LiveTab[]): boolean {
  return live.some((item: LiveTab): boolean => item.id !== tab.id && (item.id === tab.openerId || item.openerId === tab.id));
}

// availableKb：系统可用的内存。不知道时当作紧张，会丢失内容的网页反正不丢弃
export function tabLimit(availableKb: number): number {
  return availableKb > SHORT_MEMORY_KB ? LIVE_TAB_LIMIT : SHORT_TAB_LIMIT;
}

// 一定要保留。正在播放的另算
function isHeld(tab: LiveTab, live: LiveTab[]): boolean {
  return tab.hasUnsaved || tab.isPosted || tab.isDownloading || tab.hasPrompt || tab.isBusy || !tab.canReload || isLinked(tab, live);
}

// 只是可能有内容的，最近用过的几个占着位置，不丢弃。loose：没有别的理由保留的，最久没用的在前
function placed(loose: LiveTab[]): LiveTab[] {
  return loose.filter((tab: LiveTab): boolean => tab.hasPlayed).slice(-PLAYED_KEPT)
    .concat(loose.filter((tab: LiveTab): boolean => tab.isWarned).slice(-WARNED_KEPT));
}

function byUse(tabs: LiveTab[]): LiveTab[] {
  return tabs.filter((tab: LiveTab): boolean => tab.isLive)
    .sort((a: LiveTab, b: LiveTab): number => a.lastUsedAt - b.lastUsedAt || a.id - b.id);
}

// 占着位置的标签页
export function placeHolders(tabs: LiveTab[]): number[] {
  const live = byUse(tabs);
  return placed(live.filter((tab: LiveTab): boolean => !isHeld(tab, live))).map((tab: LiveTab): number => tab.id);
}

// 可以丢弃的标签页，最久没用的在前。没有超出时为空
export function discardable(tabs: LiveTab[], active: number, limit: number): number[] {
  const live = byUse(tabs);
  if (live.length <= limit) {
    return [];
  }
  // 正在用的、最近用过的和正在播放的也占数量：这些网页大多很大，另算时加起来仍会让内存不够
  const loose = live.filter((tab: LiveTab): boolean => !isHeld(tab, live));
  const places = placed(loose);
  const recent = live.slice(-RECENT_KEPT);
  return loose.filter((tab: LiveTab): boolean => tab.id !== active && !tab.isPlaying && !recent.includes(tab) &&
    !places.includes(tab))
    .map((tab: LiveTab): number => tab.id);
}

export interface KeeperWork {
  // 又要开始问了，上次网页回答的不再算
  asking: () => void;
  limit: () => number;
  // 有启用的扩展
  isOn: () => boolean;
  tabs: () => LiveTab[];
  active: () => number;
  // 网页有回应，也没有说不能丢弃。弹出了对话框或没有反应的网页不回应，不能丢弃。
  // 网页自己说的理由要记下来，tabs 之后返回的内容里要有
  isIdle: (id: number) => Promise<boolean>;
  discard: (id: number) => void;
  later: (run: () => void, ms: number) => () => void;
}

export class TabKeeper {
  private readonly work: KeeperWork;
  private running: Promise<void> | undefined = undefined;
  private isAgain: boolean = false;
  private cancel: () => void = () => {};
  private isWaiting: boolean = false;

  constructor(work: KeeperWork) {
    this.work = work;
  }

  soon(): void {
    this.stop();
    this.isWaiting = true;
    this.cancel = this.work.later((): void => {
      this.isWaiting = false;
      void this.check();
    }, CHECK_DELAY_MS);
  }

  // 网页报告了什么。已经安排了检查时不重新计时：网页能不停地报告，那样就一直不检查，所有标签页都丢弃不了
  marked(): void {
    if (!this.isWaiting) {
      this.soon();
    }
  }

  stop(): void {
    this.cancel();
    this.isWaiting = false;
  }

  check(): Promise<void> {
    if (this.running !== undefined) {
      this.isAgain = true;
      return this.running;
    }
    this.running = this.run().finally((): void => { this.running = undefined; });
    return this.running;
  }

  private async run(): Promise<void> {
    do {
      this.isAgain = false;
      this.work.asking();
      const kept: Set<number> = new Set();
      const asked: Set<number> = new Set();
      let id = this.next(kept);
      while (id !== undefined) {
        const isWeak = this.isWeak(id);
        const holder = isWeak ? this.holder(asked) : undefined;
        if (holder !== undefined) {
          // 空白框架里的编辑器问了才知道。有的话一定要保留，不占位置，这个标签页也许就留得下
          asked.add(holder);
          await this.answers(holder);
        } else {
          const version = this.version(id);
          // 等待期间用户可能切过去、输入或换了网页，要再看一次
          const isFree = await this.answers(id) && this.version(id) === version && this.next(kept) === id;
          // 问了才知道它也可能有内容时，先问占着位置的，再回来
          if (!isFree || isWeak || !this.isWeak(id)) {
            kept.add(id);
            if (isFree) {
              this.work.discard(id);
            }
          }
        }
        id = this.next(kept);
      }
    } while (this.isAgain);
  }

  private next(kept: Set<number>): number | undefined {
    return this.work.isOn() ? discardable(this.work.tabs(), this.work.active(), this.work.limit())
      .find((id: number): boolean => !kept.has(id)) : undefined;
  }

  private isWeak(id: number): boolean {
    return this.work.tabs().some((tab: LiveTab): boolean => tab.id === id && (tab.isWarned || tab.hasPlayed));
  }

  private holder(asked: Set<number>): number | undefined {
    return placeHolders(this.work.tabs()).find((id: number): boolean => !asked.has(id));
  }

  private version(id: number): string {
    return this.work.tabs().find((tab: LiveTab): boolean => tab.id === id)?.version ?? '';
  }

  private answers(id: number): Promise<boolean> {
    return new Promise<boolean>((resolve: (value: boolean) => void): void => {
      const cancel = this.work.later((): void => resolve(false), ANSWER_TIMEOUT_MS);
      const done = (value: boolean): void => {
        cancel();
        resolve(value);
      };
      this.work.isIdle(id).then(done, (): void => done(false));
    });
  }
}

// ---- 网页里有什么会丢失 ----
// 主页面怎样换了网页：打开新的一项；刷新，之前输入的内容不会回来；后退、前进、从丢弃恢复，或不清楚，内容可能回来
export type Arrival = 'new' | 'reloaded' | 'returning';

// 每个网页组件一份，丢弃或换组件时换新的。拿不准时当作有，多留一个网页好过丢掉用户的内容
export class PageWork {
  hasUnsaved: boolean = false;
  // 网页自己回答不能丢弃。只算到下次再问：空白框架里的编辑器可能只是临时的
  isHolding: boolean = false;
  isPosted: boolean = false;
  isWarned: boolean = false;
  private readonly now: () => number;
  // 这个组件里有过这样的网页。后退回去时，网页可能带着之前的内容，但不会再有输入事件
  private hadUnsaved: boolean = false;
  private hadPosted: boolean = false;
  private hadWarned: boolean = false;
  // 有播放到一半的媒体的框架
  private readonly frames: Set<string> = new Set();
  private cannotWatch: boolean = false;
  private isPosting: boolean = false;
  private startedAt: number = 0;
  private isAudible: boolean = false;
  private soundAt: number = 0;

  constructor(now: () => number = (): number => Date.now()) {
    this.now = now;
  }

  edited(): void {
    this.hasUnsaved = true;
    this.hadUnsaved = true;
  }

  held(): void {
    this.isHolding = true;
  }

  asking(): void {
    this.isHolding = false;
  }

  warned(): void {
    this.isWarned = true;
    this.hadWarned = true;
  }

  played(frame: string, isPartway: boolean): void {
    if (!isPartway) {
      this.frames.delete(frame);
    } else if (this.frames.size < FRAMES_KEPT) {
      this.frames.add(frame);
    }
  }

  hasPlayed(): boolean {
    return this.frames.size > 0;
  }

  // 不能知道有没有输入
  unwatched(): void {
    this.cannotWatch = true;
    this.hasUnsaved = true;
  }

  // 主页面开始跳转，每次重定向也算
  starting(isPost: boolean): void {
    this.isPosting = isPost;
    this.startedAt = this.now();
  }

  // 主页面换了网页。isWatchable：监听输入的脚本能运行；isOnly：历史里只有这一项
  committed(arrival: Arrival, isWatchable: boolean, isOnly: boolean = false): void {
    const isReturning = arrival === 'returning';
    // 刷新 POST 得到的网页，还是 POST 得到的
    this.isPosted = this.isPosting || (isReturning && this.hadPosted) || (arrival === 'reloaded' && this.isPosted);
    this.hadPosted = this.hadPosted || this.isPosted;
    this.isPosting = false;
    if (arrival === 'reloaded' && isOnly) {
      // 没有别的网页可以后退回去
      this.hadUnsaved = false;
      this.hadWarned = false;
    }
    this.isWarned = isReturning && this.hadWarned;
    this.isHolding = false;
    this.frames.clear();
    // 没有监听的网页可能有过输入，后退回去时也要当作有
    this.hadUnsaved = this.hadUnsaved || !isWatchable;
    this.hasUnsaved = this.cannotWatch || !isWatchable || (isReturning && this.hadUnsaved);
  }

  isBusy(progress: number): boolean {
    const passed = this.now() - this.startedAt;
    return (this.isPosting && passed < SENDING_MS) || (progress < 100 && passed < LOADING_MS);
  }

  sound(isAudible: boolean): void {
    this.isAudible = isAudible;
    this.soundAt = this.now();
  }

  // hasMedia：系统说有媒体正在播放，可能没有声音
  isPlaying(hasMedia: boolean): boolean {
    if (hasMedia || this.isAudible) {
      this.soundAt = this.now();
    }
    return this.now() - this.soundAt < SILENCE_MS;
  }
}

// 丢弃之前问网页。返回 0 不能丢弃，1 可以，2 是用户操作过而且登记了 beforeunload；弹出了对话框或没有反应时没有回答。
// 主页面里没有运行过 INPUT_WATCH 的不能丢弃：打开时还没有启用扩展，不知道有没有输入。
// 这里还要查两种别处看不到的：
// - 登记了 beforeunload 的网页，用户后来有没有操作过。拖动、网页拦下的触摸没有 click，UNLOAD_WATCH 收不到。
//   用 onbeforeunload 属性或标签写的，也只能在这里看到。
// - 空白框架（about:blank）里的编辑器。系统不在那里运行 INPUT_WATCH（模拟器上确认过），有能编辑的内容就当作改过。
const WATCHED = 'starreachWatched';
const WARNS = 'starreachWarns';
export const IDLE_CHECK = `(() => {
  const editable = 'textarea,select,input:not([type=hidden]),[contenteditable]:not([contenteditable=false])';
  let isWarned = false;
  const holds = view => {
    try {
      if ((typeof view.onbeforeunload === 'function' || view.${WARNS}) &&
        view.navigator?.userActivation?.hasBeenActive !== false) isWarned = true;
      if (view !== window && !view.${WATCHED} && view.document &&
        (view.document.designMode === 'on' || view.document.querySelector(editable))) return true;
      for (let i = 0; i < view.length; i++) if (holds(view[i])) return true;
    } catch {}
    return false;
  };
  return !window.${WATCHED} || holds(window) ? 0 : isWarned ? 2 : 1;
})()`;

// ---- 用户输入 ----
// 下面几个脚本只在有启用的扩展时注入。扩展停用后桥就没有了，已经打开的网页还留着脚本，所以调用桥时不能抛错
export const INPUT_BRIDGE = 'starreachInput';
// 在每个框架的网页脚本之前运行。网页自己填写的内容不算
export const INPUT_WATCH = `(() => {
  const bridge = window.${INPUT_BRIDGE};
  if (!bridge) return;
  Reflect.defineProperty(window, '${WATCHED}', { __proto__: null, value: true, configurable: true });
  let isDone = false;
  const edits = {
    __proto__: null,
    // 不输入文字的快捷键、方向键不算。手机键盘的按键没有名字
    keydown: event => (event.key?.length === 1 && (event.ctrlKey === event.altKey || !event.ctrlKey) && !event.metaKey) ||
      ['Unidentified', 'Process', 'Backspace', 'Delete', 'Enter'].includes(event.key),
    // 画板、签名
    pointermove: event => event.buttons > 0 && /^canvas$/i.test(event.composedPath()[0]?.tagName)
  };
  const seen = event => {
    if (isDone || !event.isTrusted || (edits[event.type] && !edits[event.type](event))) return;
    isDone = true;
    try { bridge.edited(); } catch {}
  };
  for (const name of ['input', 'change', 'paste', 'drop', 'beforeinput', 'compositionstart', 'keydown', 'pointermove'])
    window.addEventListener(name, seen, true);
})()`;

// 网页登记了 beforeunload，表示离开时可能丢失内容。只是可能，所以与输入分开报告。
// - 用户点过或按过键才算，与浏览器自己的规则相同。很多网站（TED、必应）在每个网页都登记，只为统计，都算上就丢弃不了。
// - 放在扩展的脚本之后：扩展用的是改写之前的 addEventListener，沉浸式翻译在每个网页登记的不算。
export const UNLOAD_WATCH = `(() => {
  const bridge = window.${INPUT_BRIDGE};
  if (!bridge) return;
  let isAsked = false, isDone = false;
  const target = EventTarget.prototype, apply = Reflect.apply;
  const report = () => {
    if (isDone) return;
    isDone = true;
    try { bridge.warned(); } catch {}
  };
  const used = event => { if (isAsked && event.isTrusted) report(); };
  window.addEventListener('click', used, true);
  window.addEventListener('keydown', used, true);
  target.addEventListener = new Proxy(target.addEventListener, {
    __proto__: null,
    apply: (add, self, given) => {
      if (given[0] === 'beforeunload') {
        isAsked = true;
        Reflect.defineProperty(window, '${WARNS}', { __proto__: null, value: true, configurable: true });
        if (navigator.userActivation?.hasBeenActive !== false) report();
      }
      return apply(add, self, given);
    }
  });
})()`;

// 播放到一半的视频和音频，丢弃后会从头开始。
// - 播放超过几秒、没有播放完才算；没有声音的循环播放多半是装饰，不算。
// - 没有声音的，用户操作过这个框架才算：自动播放的多半是广告，不能占掉用户在看的视频的位置。
// - 在每个框架里运行，各自报告自己的，别的网站的框架也一样。
// - 没有放进网页的 Audio 不经过窗口，调用 play 时才知道。放在 shadow root 里又不是由脚本开始播放的看不到。
export const MEDIA_WATCH = `(() => {
  const bridge = window.${INPUT_BRIDGE};
  if (!bridge) return;
  const START_SECONDS = 3;
  const frame = Math.random().toString(36).slice(2);
  const met = new WeakSet(), placed = new WeakSet(), partway = new Set();
  let isReported = false;
  const tell = value => {
    if (value === isReported) return;
    isReported = value;
    try { bridge.played(frame, value); } catch {}
  };
  const isDecoration = media => media.muted && (media.loop || navigator.userActivation?.hasBeenActive === false);
  const look = event => {
    const media = event.target;
    if (media.isConnected) placed.add(media);
    if (media.currentTime > START_SECONDS && !media.ended && media.played.length > 0 && !isDecoration(media)) partway.add(media);
    else partway.delete(media);
    // 从网页里去掉的，用户已经看不到
    for (const item of partway) if (!item.isConnected && placed.has(item)) partway.delete(item);
    tell(partway.size > 0);
  };
  const meet = media => {
    if (!(media instanceof HTMLMediaElement) || met.has(media)) return;
    met.add(media);
    for (const name of ['playing', 'timeupdate', 'pause', 'seeked', 'emptied', 'ended']) media.addEventListener(name, look);
  };
  for (const name of ['play', 'playing', 'timeupdate']) window.addEventListener(name, event => meet(event.target), true);
  window.addEventListener('pagehide', () => tell(false));
  window.addEventListener('pageshow', () => tell(partway.size > 0));
  const proto = HTMLMediaElement.prototype, apply = Reflect.apply;
  proto.play = new Proxy(proto.play, {
    __proto__: null,
    apply: (play, self, given) => {
      meet(self);
      return apply(play, self, given);
    }
  });
})()`;
