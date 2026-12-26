// 扩展启用时，每个打开着的网页都多占内存，太多时应用会被系统结束。所以只保留一定数量的网页，
// 超出时丢弃最久没用的：标签页还在，切回去时恢复。会丢失用户内容的网页不丢弃，宁可超出。

export const LIVE_TAB_LIMIT = 10;
// 切换标签页后等一下再检查，让刚离开的网页先存好预览图，也避免连续切换时反复检查
const CHECK_DELAY_MS = 1500;
const ANSWER_TIMEOUT_MS = 2000;

export interface LiveTab {
  id: number;
  lastUsedAt: number;
  // 有网页组件
  isLive: boolean;
  // 换了网页或组件后不同
  version: string;
  // 用 window.open 打开它、两边还能互相操作的标签页，0 表示没有
  openerId: number;
  // 用户输入过、选过文件，或允许过录音录像，之后没有换过网页
  hasUnsaved: boolean;
  // 网页由 POST 请求得到，不能重新请求
  isPosted: boolean;
  isPlaying: boolean;
  isDownloading: boolean;
  hasPrompt: boolean;
}

function isLinked(tab: LiveTab, live: LiveTab[]): boolean {
  return live.some((item: LiveTab): boolean => item.id !== tab.id && (item.id === tab.openerId || item.openerId === tab.id));
}

// 可以丢弃的标签页，最久没用的在前。没有超出时为空
export function discardable(tabs: LiveTab[], active: number, limit: number): number[] {
  const live = tabs.filter((tab: LiveTab): boolean => tab.isLive);
  if (live.length <= limit) {
    return [];
  }
  return live.filter((tab: LiveTab): boolean => tab.id !== active && !tab.hasUnsaved && !tab.isPosted && !tab.isPlaying &&
    !tab.isDownloading && !tab.hasPrompt && !isLinked(tab, live))
    .sort((a: LiveTab, b: LiveTab): number => a.lastUsedAt - b.lastUsedAt || a.id - b.id)
    .map((tab: LiveTab): number => tab.id);
}

export interface KeeperWork {
  limit: number;
  // 有启用的扩展
  isOn: () => boolean;
  tabs: () => LiveTab[];
  active: () => number;
  // 网页有回应。弹出了对话框或没有反应的网页不回应，不能丢弃
  isIdle: (id: number) => Promise<boolean>;
  discard: (id: number) => void;
  later: (run: () => void, ms: number) => () => void;
}

export class TabKeeper {
  private readonly work: KeeperWork;
  private running: Promise<void> | undefined = undefined;
  private isAgain: boolean = false;
  private cancel: () => void = () => {};

  constructor(work: KeeperWork) {
    this.work = work;
  }

  soon(): void {
    this.cancel();
    this.cancel = this.work.later((): void => { void this.check(); }, CHECK_DELAY_MS);
  }

  stop(): void {
    this.cancel();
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
      const kept: Set<number> = new Set();
      let id = this.next(kept);
      while (id !== undefined) {
        const version = this.version(id);
        // 等待期间用户可能切过去、输入或换了网页，要再看一次
        if (await this.answers(id) && this.version(id) === version && this.next(kept) === id) {
          this.work.discard(id);
        }
        kept.add(id);
        id = this.next(kept);
      }
    } while (this.isAgain);
  }

  private next(kept: Set<number>): number | undefined {
    return this.work.isOn() ? discardable(this.work.tabs(), this.work.active(), this.work.limit)
      .find((id: number): boolean => !kept.has(id)) : undefined;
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

// ---- 用户输入 ----
export const INPUT_BRIDGE = 'starreachInput';
// 在每个框架的网页脚本之前运行。网页自己填写的内容不算
export const INPUT_WATCH = `(() => {
  const bridge = window.${INPUT_BRIDGE};
  if (!bridge) return;
  let isDone = false;
  const seen = event => {
    if (isDone || !event.isTrusted) return;
    isDone = true;
    bridge.edited();
  };
  window.addEventListener('input', seen, true);
  window.addEventListener('change', seen, true);
  window.addEventListener('paste', seen, true);
  window.addEventListener('drop', seen, true);
})()`;
