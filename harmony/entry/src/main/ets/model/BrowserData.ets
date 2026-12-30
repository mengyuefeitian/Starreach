import { PageWork } from './TabDiscard';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { ConnectionSignal } from './SiteConnection';

@Observed
export class BrowserTab {
  id: number;
  privateMode: boolean;
  constructor(id: number, privateMode: boolean) {
    this.id = id;
    this.privateMode = privateMode;
  }
  lastUsedAt: number = Date.now();
  preview: string = '';
  previewAddress: string = '';

  controller: webview.WebviewController = new webview.WebviewController();
  source: string = '';
  pendingWindow: boolean = false;
  address: string = '';
  title: string = '新标签页';
  progress: number = 100;
  loadStopped: boolean = false;
  error: string = '';
  networkError: number = 0;
  connectionSignal: ConnectionSignal = ConnectionSignal.Unconfirmed;
  attached: boolean = false;
  rendererExited: boolean = false;
  rendererVersion: number = 0;
  navigationVersion: number = 0;
  adsBlocked: number = 0;
  adsHidden: number = 0;
  adFilterActive: boolean = false;
  // 系统在网页加载结束时才报告拦截数
  adReportReady: boolean = false;
  // 扩展打开的网页（例如引导页）常把按钮放在最底部，要停在悬浮工具栏上面
  aboveToolbar: boolean = false;
  canBack: boolean = false;
  canForward: boolean = false;
  openedFromHome: boolean = false;
  // 太多网页时丢弃用，见 TabDiscard.ets。网页的历史只留在内存里，savedState 为空时按地址打开
  savedState: Uint8Array | undefined = undefined;
  isRestoring: boolean = false;
  // 打开它的标签页；网页没有 window.opener 时改为 0
  openerId: number = 0;
  work: PageWork = new PageWork();
  blockedThreatUrl: string = '';
  blockedThreatDomain: string = '';
  blockedThreatSource: string = '';
  blockedThreatCategory: string = '';
  blockedThreatRule: string = '';
  // 证书验证失败的网址和当时的证书，警告页上放行时用
  certificateUrl: string = '';
  certificateError: number = 0;
  certificate: string = '';
  // 当前网站放行过证书错误
  certificateExcepted: boolean = false;
}

export class PageRecord {
  address: string;
  title: string;
  time: number;
  id: string;
  parent: string;
  constructor(address: string, title: string, time: number = Date.now(), id: string = address, parent: string = '') {
    this.address = address;
    this.title = title;
    this.time = time;
    this.id = id;
    this.parent = parent;
  }
}

export class Shortcut {
  title: string;
  address: string;
  color: string;
  mark: string;
  constructor(title: string, address: string, color: string, mark: string) {
    this.title = title;
    this.address = address;
    this.color = color;
    this.mark = mark;
  }
}

export const shortcuts: Shortcut[] = [
  new Shortcut('华为官网', 'https://www.huawei.com', '#D93236', '华'),
  new Shortcut('B站', 'https://www.bilibili.com', '#E75B9E', 'B站'),
  new Shortcut('微博', 'https://weibo.com', '#A76800', '微博'),
  new Shortcut('知乎', 'https://www.zhihu.com', '#1976F3', '知'),
  new Shortcut('百度', 'https://www.baidu.com', '#315EFB', '百'),
  new Shortcut('京东', 'https://www.jd.com', '#E63B38', 'JD'),
  new Shortcut('淘宝', 'https://www.taobao.com', '#C84A00', '淘'),
  new Shortcut('网易云', 'https://music.163.com', '#D7314D', '♫'),
  new Shortcut('腾讯新闻', 'https://news.qq.com', '#187971', '讯')
];

export class BrowserData {
  private storage: preferences.Preferences;
  private readonly filesDir: string;
  constructor(context: common.Context) {
    this.storage = preferences.getPreferencesSync(context, { name: 'browser' });
    this.filesDir = context.filesDir;
  }

  private recordPath(key: string): string {
    return key === 'tab_session' || key === 'history' || key === 'private_history' || key === 'ad_block_stats' ?
      this.filesDir + '/starreach-' + key + '.json' : '';
  }

  read(key: string, fallback: string): string {
    const path = this.recordPath(key);
    if (path && fileIo.accessSync(path)) {
      return fileIo.readTextSync(path);
    }
    return this.storage.getSync(key, fallback) as string;
  }

  async write(key: string, value: string): Promise<void> {
    const path = this.recordPath(key);
    if (path) {
      const temporary = path + '.tmp';
      const data = new util.TextEncoder().encodeInto(value);
      const file = fileIo.openSync(temporary, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try {
        if (fileIo.writeSync(file.fd, data.buffer) !== data.byteLength) {
          throw new Error('Incomplete browser record write');
        }
      } finally {
        fileIo.closeSync(file);
      }
      fileIo.renameSync(temporary, path);
      if (this.storage.hasSync(key)) {
        this.storage.deleteSync(key);
        await this.storage.flush();
      }
      return;
    }
    this.storage.putSync(key, value);
    await this.storage.flush();
  }
}
