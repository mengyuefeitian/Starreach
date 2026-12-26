// 本地密码的全部界面：保存提示、填充入口和管理面板。浏览器主界面只传入页面状态。
import { common, ApplicationStateChangeCallback } from '@kit.AbilityKit';
import {
  anchorButton, Area, CredentialMeta, Field, matchCredentials, Matches, originOf, PageRef, Point, samePage, Size
} from '../model/PasswordPolicy';
import { decidePrompt, fitsSecret, PromptKind, Submitted } from '../model/PasswordPrompt';
import { fillScript } from '../model/PasswordScripts';
import { listCredentials, readSecret, removeCredential, saveCredential, updateCredential } from '../model/PasswordVault';
import { verifyOwner } from '../model/PasswordAuth';
import {
  configOf, copyAliases, copyStamp, decideShared, SharedConfig, SharedEntry, sharedEntries, sharedMatches, SharedMeta, SharedPrompt,
  shareOrigin, staleDigests
} from '../model/SharedPolicy';
import {
  listDigests, listShared, matchingAccounts, readShared, readSharedConfig, rememberDigest, removeDigests,
  removeShared, SaveResult, savePending, serialized, SharedRead
} from '../model/SharedVault';
import { dark, light, Palette } from '../model/Theme';
import { VaultRow } from './VaultRow';

const PROMPT_TIMEOUT_MS: number = 120_000;
const FILL_WIDTH: number = 96;
const FILL_HEIGHT: number = 36;
const LAYER_ID: string = 'passwordLayer';
const UNREADABLE: string = '无法读取已保存的密码';
const NOT_SHARED: string = '请打开星枢令，开启安全验证和“星域安全联动”';
const QUOTA_FULL: string = '星枢令非会员最多保存 5 条密码，这个账号无法保存到星枢令。切换为“本地保存”后会存到本机，之后的保存和填充也使用本机。';

// 某个标签里正聚焦的可填充输入框
export class FieldAnchor {
  tabId: number;
  field: Field;

  constructor(tabId: number, field: Field) {
    this.tabId = tabId;
    this.field = field;
  }
}

export class PasswordEvents {
  submit: (tabId: number, origin: string, submitted: Submitted) => void = () => {};
  tabClosed: (tabId: number) => void = () => {};
}

class Prompt {
  tabId: number = 0;
  origin: string = '';
  username: string = '';
  password: string = '';
  update: boolean = false;
  // 该网址下已保存的账号，用户改账号时据此区分保存和更新
  usernames: string[] = [];
}

class Editor {
  id: string = '';
  site: string = '';
  username: string = '';
  password: string = '';
}

@Component
export struct PasswordLayer {
  @Prop @Watch('modeChanged') mode: string = 'local';
  // 当前正在显示网页的标签；不在网页或全屏时为 0
  @Prop visibleTab: number = 0;
  @Prop @Watch('placeFill') anchor: FieldAnchor | undefined = undefined;
  @State private fillAt: Point | undefined = undefined;
  @Prop pageOrigin: string = '';
  @Prop dark: boolean = false;
  @Prop bottomInset: number = 96;
  @Link @Watch('managerChanged') open: boolean;
  events: PasswordEvents = new PasswordEvents();
  neverList: () => string[] = () => [];
  saveNeverList: (origins: string[]) => void = () => {};
  onModeChange: (mode: string) => void = () => {};
  page: () => PageRef = () => ({ tabId: 0, origin: '', version: 0 });
  // 填入指定标签；返回脚本结果
  fill: (tabId: number, script: string) => Promise<string> = async () => 'no_field';

  // 正在等用户决定的标签页，0 表示没有
  onPending: (tabId: number) => void = () => {};
  @State private prompt: Prompt | undefined = undefined;
  @State private items: CredentialMeta[] = [];
  @State private never: string[] = [];
  @State private loadFailed: boolean = false;
  @State private editor: Editor | undefined = undefined;
  @State private choices: CredentialMeta[] = [];
  @State private relatedChoices: CredentialMeta[] = [];
  @State private fillOpen: boolean = false;
  // 共享区里的待收录和副本数量，用于管理面板
  @State private pendingShared: SharedEntry[] = [];
  @State private sharedCopies: string[] = [];
  @State private digestCount: number = 0;
  private filling: boolean = false;
  private modeChoice: number = 0;
  private promptTimer: number = -1;
  // 写入还没结束时忽略重复点按
  private saving: boolean = false;
  private fillTarget: PageRef = { tabId: 0, origin: '', version: 0 };
  // 切到后台就收起明文密码和账号选择
  private appState: ApplicationStateChangeCallback = {
    onApplicationForeground: () => {},
    onApplicationBackground: () => {
      // 正在新增的条目保留：用户可能切出去复制密码
      if (this.editor?.id) {
        this.editor = undefined;
      }
      this.fillOpen = false;
    }
  };

  aboutToAppear(): void {
    this.events.submit = (tabId, origin, submitted) => { void this.consider(tabId, origin, submitted); };
    this.events.tabClosed = tabId => {
      if (this.prompt?.tabId === tabId) {
        this.dismiss();
      }
    };
    this.applicationContext()?.on('applicationStateChange', this.appState);
  }

  private applicationContext(): common.ApplicationContext | undefined {
    return (this.getUIContext().getHostContext() as common.UIAbilityContext | undefined)?.getApplicationContext();
  }

  aboutToDisappear(): void {
    this.applicationContext()?.off('applicationStateChange', this.appState);
    this.dismiss();
  }

  private modeChanged(): void {
    this.dismiss();
  }

  // 返回是否通过；取消不提示
  private async verified(): Promise<boolean> {
    const result = await verifyOwner();
    if (result !== 'ok' && result !== 'canceled') {
      this.toast(result === 'pin' ? '请先在系统设置中设置锁屏密码' : '未通过身份验证');
    }
    return result === 'ok';
  }

  private toast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message });
  }

  private dismiss(): void {
    clearTimeout(this.promptTimer);
    this.prompt = undefined;
    this.onPending(0);
  }

  private show(tabId: number, origin: string, submitted: Submitted, update: boolean, usernames: string[]): void {
    this.dismiss();
    const next = new Prompt();
    next.tabId = tabId;
    next.origin = origin;
    next.username = submitted.username;
    next.password = submitted.password;
    next.update = update;
    next.usernames = usernames;
    this.prompt = next;
    this.onPending(tabId);
    this.promptTimer = setTimeout(() => this.dismiss(), PROMPT_TIMEOUT_MS);
  }

  // 共享密码不验证读不到明文，用本机摘要判断密码有没有变
  private async considerShared(tabId: number, origin: string, submitted: Submitted): Promise<void> {
    const metas: SharedMeta[] = await listShared();
    const list: SharedEntry[] = sharedEntries(metas);
    // 只有配置可读、列表完整读出时，共享区里没有的账号才算真的没有了
    const known: string[] = await serialized<string[]>(async (): Promise<string[]> => {
      if (configOf(metas)) {
        await removeDigests(staleDigests(await listDigests(), list));
      }
      return matchingAccounts(origin, submitted.password);
    });
    const kind: SharedPrompt = decideShared(false, origin, submitted, list, this.neverList(), known);
    if (kind !== 'none' && this.page().tabId === tabId && this.mode === 'arcanekey') {
      this.show(tabId, origin, submitted, kind === 'update',
        list.filter(item => item.origin === origin).map(item => item.username));
    }
  }

  private async consider(tabId: number, origin: string, submitted: Submitted): Promise<void> {
    // 后台标签不弹提示，免得盖住当前页面或顶掉正在等待的提示
    if (this.page().tabId !== tabId || this.neverList().includes(origin)) {
      return;
    }
    try {
      if (this.mode === 'arcanekey') {
        await this.considerShared(tabId, origin, submitted);
        return;
      }
      const stored = (await listCredentials()).filter(item => item.origin === origin);
      const same = stored.filter(item => submitted.username === '' || item.username === submitted.username);
      const known: Submitted[] = [];
      for (const item of same) {
        known.push(await readSecret(item.id));
      }
      const kind: PromptKind = decidePrompt(this.mode, false, origin, submitted, known, this.neverList());
      if (kind === 'none' || this.page().tabId !== tabId) {
        return;
      }
      this.show(tabId, origin, submitted, kind === 'update', stored.map(item => item.username));
    } catch {
      this.toast(UNREADABLE);
    }
  }

  private async confirmSave(): Promise<void> {
    const current = this.prompt;
    if (!current || this.saving) {
      return;
    }
    const submitted: Submitted = { username: current.username.trim(), password: current.password };
    if (!fitsSecret(submitted)) {
      this.toast(submitted.username ? '账号或密码过长' : '请填写账号');
      return;
    }
    if (this.mode === 'arcanekey') {
      await this.confirmShared(current, submitted);
      return;
    }
    this.saving = true;
    try {
      await saveCredential(current.origin, submitted);
      // 写入期间可能已经换成了另一个网站的提示
      if (this.prompt === current) {
        this.dismiss();
      }
      this.toast(current.update ? '密码已更新' : '密码已保存');
    } catch {
      this.toast('保存失败，请重试');
    } finally {
      this.saving = false;
    }
  }

  // 摘要只影响下次是否提示，记不下来不能盖掉已经成功的保存或填充
  private async remember(origin: string, username: string, password: string, pending: string,
    base: string): Promise<void> {
    try {
      await serialized<void>(() => rememberDigest(origin, username, password, pending, base));
    } catch {
      console.error('digest not saved');
    }
  }

  // 写入待收录。读不到配置或验证没过时保留提示，绝不改存到本地
  private async confirmShared(current: Prompt, submitted: Submitted): Promise<void> {
    if (shareOrigin(current.origin) !== current.origin) {
      this.toast('星枢令不支持这个网址');
      return;
    }
    this.saving = true;
    // 验证期间不让提示超时
    clearTimeout(this.promptTimer);
    try {
      const config: SharedConfig | null = await readSharedConfig();
      if (!config) {
        this.toast(NOT_SHARED);
        return;
      }
      const saved: SaveResult = await savePending(config, current.origin, submitted);
      const outcome: string = saved.outcome;
      if (outcome === 'full') {
        this.offerLocalSave(current.origin, submitted);
        if (this.prompt === current) {
          this.dismiss();
        }
        return;
      }
      if (outcome === 'canceled' || outcome === 'failed') {
        if (outcome === 'failed') {
          this.toast('未通过身份验证');
        }
        return;
      }
      if (this.prompt === current) {
        this.dismiss();
      }
      this.toast(outcome === 'same' ? '密码没有变化' : '已保存，打开星枢令后收录');
      await this.remember(current.origin, submitted.username, submitted.password, saved.alias, saved.base);
    } catch {
      this.toast('保存失败，请重试');
    } finally {
      this.saving = false;
      if (this.prompt === current) {
        this.promptTimer = setTimeout(() => this.dismiss(), PROMPT_TIMEOUT_MS);
      }
    }
  }

  // 默认切回本地保存；用户不选就什么都不存
  private offerLocalSave(origin: string, submitted: Submitted): void {
    this.getUIContext().showAlertDialog({
      title: '额度已满',
      message: QUOTA_FULL,
      autoCancel: false,
      primaryButton: { value: '暂不保存', action: () => {} },
      secondaryButton: {
        value: '保存到本地', defaultFocus: true, style: DialogButtonStyle.HIGHLIGHT, action: () => {
          // 存下来了才切换；没存下来就再问一次，密码不能丢
          void saveCredential(origin, submitted).then(() => {
            this.onModeChange('local');
            this.toast('已切换为本地保存，密码已保存');
          }).catch(() => {
            this.toast('保存失败，请重试');
            this.offerLocalSave(origin, submitted);
          });
        }
      }
    });
  }

  private neverForSite(): void {
    const origin = this.prompt?.origin;
    if (origin) {
      this.saveNeverList(this.neverList().filter(item => item !== origin).concat(origin));
    }
    this.dismiss();
  }

  private async reload(): Promise<void> {
    this.never = this.neverList();
    // 不等共享区：读它慢或失败都不耽误本地列表
    void this.reloadShared();
    try {
      const items = await listCredentials();
      this.items = items.sort((a, b) => a.origin.localeCompare(b.origin) || a.username.localeCompare(b.username));
      this.loadFailed = false;
    } catch {
      this.loadFailed = true;
    }
  }

  private async reloadShared(): Promise<void> {
    // 单独读：共享区读不了时也要能清掉本机摘要
    try {
      this.digestCount = (await listDigests()).length;
    } catch {
      this.digestCount = 0;
    }
    try {
      const metas: SharedMeta[] = await listShared();
      this.pendingShared = sharedEntries(metas).filter(item => item.pending);
      this.sharedCopies = copyAliases(metas);
    } catch {
      this.pendingShared = [];
      this.sharedCopies = [];
      if (this.mode === 'arcanekey') {
        this.toast('无法读取星枢令的共享数据');
      }
    }
  }

  private async discard(aliases: string[], digests: boolean): Promise<void> {
    try {
      for (const alias of aliases) {
        await removeShared(alias);
      }
      if (digests) {
        await serialized<void>(async (): Promise<void> => removeDigests((await listDigests()).map(item => item.id)));
      }
    } catch {
      this.toast('清除失败，请重试');
    }
    await this.reloadShared();
  }

  private confirmClear(title: string, message: string, aliases: string[], digests: boolean): void {
    this.getUIContext().showAlertDialog({
      title: title,
      message: message,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '清除', fontColor: '#E5484D', action: () => { void this.discard(aliases, digests); } }
    });
  }

  private managerChanged(): void {
    this.editor = undefined;
    if (this.open) {
      void this.reload();
    }
  }

  // 网页控件和本层都按窗口坐标量，键盘顶起页面时两者一起移动
  private placeFill(): void {
    if (!this.anchor) {
      this.fillAt = undefined;
      return;
    }
    const context: UIContext = this.getUIContext();
    const web = context.getComponentUtils().getRectangleById('web_' + this.anchor.tabId);
    const layer = context.getComponentUtils().getRectangleById(LAYER_ID);
    // 刚切回标签时网页控件可能还没排版，等下一次上报
    if (web.size.width <= 0) {
      this.fillAt = undefined;
      return;
    }
    const area: Area = {
      x: context.px2vp(web.windowOffset.x - layer.windowOffset.x),
      y: context.px2vp(web.windowOffset.y - layer.windowOffset.y),
      width: context.px2vp(web.size.width),
      height: context.px2vp(web.size.height)
    };
    const size: Size = { width: FILL_WIDTH, height: FILL_HEIGHT };
    this.fillAt = anchorButton(this.anchor.field, area, size);
  }

  private async openFill(): Promise<void> {
    const target = this.page();
    if (!target.origin) {
      this.toast('此页面不支持填充');
      return;
    }
    if (this.mode === 'arcanekey') {
      await this.openSharedFill(target);
      return;
    }
    if (!(await this.verified())) {
      return;
    }
    try {
      const found: Matches = matchCredentials(await listCredentials(), target.origin);
      if (!samePage(target, this.page())) {
        this.toast('页面已跳转，未填充');
        return;
      }
      this.fillTarget = target;
      if (found.exact.length + found.related.length === 0) {
        this.toast('没有保存此网站的账号');
        return;
      }
      this.choices = found.exact;
      this.relatedChoices = found.related;
      this.fillOpen = true;
    } catch {
      this.toast(UNREADABLE);
    }
  }

  // 网站和账号名不验证即可列出，读密码时再验证
  private async openSharedFill(target: PageRef): Promise<void> {
    try {
      if (!(await readSharedConfig())) {
        this.toast(NOT_SHARED);
        return;
      }
      const found: Matches = sharedMatches(sharedEntries(await listShared()), target.origin, matchCredentials);
      if (!samePage(target, this.page())) {
        this.toast('页面已跳转，未填充');
        return;
      }
      this.fillTarget = target;
      if (found.exact.length + found.related.length === 0) {
        this.toast('没有保存此网站的账号');
        return;
      }
      this.choices = found.exact;
      this.relatedChoices = found.related;
      this.fillOpen = true;
    } catch {
      this.toast('无法读取星枢令的共享数据');
    }
  }

  private async fillShared(item: CredentialMeta, target: PageRef): Promise<void> {
    if (this.filling) {
      return;
    }
    this.filling = true;
    try {
      const config: SharedConfig | null = await readSharedConfig();
      if (!config) {
        this.toast(NOT_SHARED);
        return;
      }
      const read: SharedRead = await readShared(item.id, config);
      const secret = read.secret;
      if (read.status !== 'ok' || !secret) {
        if (read.status !== 'canceled') {
          this.toast('未通过身份验证');
        }
        return;
      }
      // 验证期间页面或保存位置变了就丢弃
      if (!samePage(target, this.page()) || this.mode !== 'arcanekey') {
        this.toast('页面已跳转，未填充');
        return;
      }
      // 脚本只认 https 页面；来源用当前页面的，相关网址已由用户确认过
      const result = await this.fill(target.tabId, fillScript(target.origin, secret.username, secret.password));
      if (!result.includes('filled')) {
        this.toast(result.includes('origin_mismatch') ? '页面已跳转，未填充' : '没有找到密码输入框');
        return;
      }
      // 摘要按条目自己的网址记；相关网址和 http 记录不记
      if (item.origin === target.origin) {
        const pending: string = item.id.startsWith('sr_') ? item.id : '';
        await this.remember(item.origin, secret.username, secret.password, pending,
          pending ? copyStamp(await listShared(), item.origin, secret.username) : '');
      }
    } catch {
      this.toast('无法读取星枢令中的密码');
    } finally {
      this.filling = false;
    }
  }

  private async fillWith(item: CredentialMeta): Promise<void> {
    const target = this.fillTarget;
    this.fillOpen = false;
    if (this.mode === 'arcanekey') {
      await this.fillShared(item, target);
      return;
    }
    try {
      const secret = await readSecret(item.id);
      if (!samePage(target, this.page())) {
        this.toast('页面已跳转，未填充');
        return;
      }
      const result = await this.fill(target.tabId, fillScript(target.origin, secret.username, secret.password));
      if (!result.includes('filled')) {
        this.toast(result.includes('origin_mismatch') ? '页面已跳转，未填充' : '没有找到密码输入框');
      }
    } catch {
      this.toast(UNREADABLE);
    }
  }

  private confirmRelated(item: CredentialMeta): void {
    this.getUIContext().showAlertDialog({
      title: '填充到不同的网址？',
      message: `这条密码保存于 ${item.origin}，当前页面是 ${this.fillTarget.origin}。`,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '仍要填充', action: () => { void this.fillWith(item); } }
    });
  }

  private async edit(item: CredentialMeta): Promise<void> {
    if (!(await this.verified())) {
      return;
    }
    try {
      const secret = await readSecret(item.id);
      const next = new Editor();
      next.id = item.id;
      next.site = item.origin;
      next.username = secret.username;
      next.password = secret.password;
      this.editor = next;
    } catch {
      this.toast(UNREADABLE);
    }
  }

  private add(): void {
    const next = new Editor();
    next.site = this.pageOrigin;
    this.editor = next;
  }

  private async commitEditor(): Promise<void> {
    const current = this.editor;
    if (!current || this.saving) {
      return;
    }
    const origin = originOf(current.site.includes('://') ? current.site.trim() : 'https://' + current.site.trim());
    const submitted: Submitted = { username: current.username.trim(), password: current.password };
    if (!origin || !fitsSecret(submitted)) {
      this.toast(!origin ? '请填写 https 网址' : '账号和密码都要填写，且不能过长');
      return;
    }
    this.saving = true;
    try {
      if (!current.id) {
        await saveCredential(origin, submitted);
      } else if (!(await updateCredential(current.id, origin, submitted))) {
        this.toast('该网址已有同名账号');
        return;
      }
      if (this.editor === current) {
        this.editor = undefined;
      }
      await this.reload();
    } catch {
      this.toast('保存失败，请重试');
    } finally {
      this.saving = false;
    }
  }

  private confirmDelete(id: string): void {
    this.getUIContext().showAlertDialog({
      title: '删除这条密码？',
      message: '删除后无法找回。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '删除', fontColor: '#E5484D', action: () => {
          void removeCredential(id).then(() => {
            this.editor = undefined;
            return this.reload();
          }).catch(() => this.toast('删除失败，请重试'));
        }
      }
    });
  }

  private palette(): Palette {
    return this.dark ? dark : light;
  }

  private cardBorder(): string {
    return this.dark ? '#1EFFFFFF' : '#10172A5E';
  }

  @Builder
  private heading(title: string) {
    Text(title).fontSize(13).fontColor(this.palette().secondary).width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 4 });
  }

  @Builder
  private field(label: string, value: string, enabled: boolean, onChange: (value: string) => void,
    secret: boolean) {
    Column({ space: 6 }) {
      Text(label).fontSize(12).fontColor(this.palette().secondary);
      TextInput({ text: value }).fontColor(this.palette().text).backgroundColor(this.palette().background)
        .borderRadius(12).enabled(enabled).enableAutoFill(false)
        .type(secret ? InputType.Password : InputType.Normal).onChange(onChange);
    }.alignItems(HorizontalAlign.Start).width('100%');
  }

  private async chooseMode(mode: string): Promise<void> {
    const choice = ++this.modeChoice;
    if (this.mode === mode) {
      return;
    }
    if (mode === 'arcanekey') {
      let ready: boolean = false;
      try {
        ready = (await readSharedConfig()) !== null;
      } catch {
        ready = false;
      }
      // 等待期间又点了别的选项
      if (choice !== this.modeChoice) {
        return;
      }
      if (!ready) {
        this.toast(NOT_SHARED);
        return;
      }
    }
    this.onModeChange(mode);
    this.toast('已保存的密码不会自动迁移');
  }

  @Builder
  private editorView() {
    Column({ space: 12 }) {
      Column({ space: 14 }) {
        this.field('网址', this.editor!.site, this.editor!.id === '', value => { this.editor!.site = value; }, false);
        this.field('账号', this.editor!.username, true, value => { this.editor!.username = value; }, false);
        this.field('密码', this.editor!.password, true, value => { this.editor!.password = value; }, true);
      }.width('100%').padding(16).borderRadius(20).backgroundColor(this.palette().surface)
      .border({ width: 0.5, color: this.cardBorder() });
      Button('保存').width('100%').height(44).backgroundColor(this.palette().accent)
        .fontColor(this.dark ? '#111A32' : '#FFFFFF').onClick(() => { void this.commitEditor(); });
      if (this.editor!.id) {
        Button('删除').width('100%').height(44).backgroundColor(this.palette().surface)
          .fontColor(this.dark ? '#FF8FA3' : '#D93055').onClick(() => this.confirmDelete(this.editor!.id));
      }
      Button('返回').width('100%').buttonStyle(ButtonStyleMode.TEXTUAL).fontColor(this.palette().secondary)
        .onClick(() => { this.editor = undefined; });
    }.width('100%');
  }

  @Builder
  private locationCard() {
    Column() {
      this.heading('保存位置');
      VaultRow({
        title: '本地保存', detail: '加密保存在本机，卸载应用后清除', dark: this.dark, palette: this.palette(),
        symbol: $r('sys.symbol.lock'), tint: this.dark ? '#9BB8FF' : '#2E5AD1',
        trailing: this.mode === 'local' ? 'on' : 'off', onTap: () => { void this.chooseMode('local'); }
      });
      VaultRow({
        title: '星枢令', detail: '填充和保存到星枢令，需开启“星域安全联动”', dark: this.dark, palette: this.palette(),
        image: $r('app.media.arcanekey_logo'), divided: true,
        trailing: this.mode === 'arcanekey' ? 'on' : 'off', onTap: () => { void this.chooseMode('arcanekey'); }
      });
      VaultRow({
        title: '系统密码保险箱', detail: '由系统提示保存和填充', dark: this.dark, palette: this.palette(),
        symbol: $r('sys.symbol.key'), tint: this.dark ? '#FCD34D' : '#B45309', divided: true,
        trailing: this.mode === 'system' ? 'on' : 'off', onTap: () => { void this.chooseMode('system'); }
      });
    }.width('100%').borderRadius(20).backgroundColor(this.palette().surface).clip(true)
    .border({ width: 0.5, color: this.cardBorder() });
  }

  @Builder
  private savedCard() {
    Column() {
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text('本机已保存').fontSize(13).fontColor(this.palette().secondary);
          if (this.mode === 'arcanekey') {
            Text('“添加”的密码只存本机').fontSize(11).fontColor(this.palette().secondary).opacity(0.8);
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start);
        Button('添加').height(30).fontSize(13).fontColor(this.palette().accent)
          .backgroundColor(this.dark ? '#26376BF0' : '#E3EBFF').padding({ left: 14, right: 14 })
          .onClick(() => this.add());
      }.width('100%').padding({ left: 14, right: 14, top: 10, bottom: 4 });
      if (this.loadFailed) {
        Text(UNREADABLE).fontSize(14).fontColor('#E5484D').padding(20);
      } else if (this.items.length === 0) {
        Text('还没有保存的密码').fontSize(13).fontColor(this.palette().secondary).padding(20);
      }
      ForEach(this.items, (item: CredentialMeta, index: number) => {
        VaultRow({
          title: item.origin.replace('https://', ''), detail: item.username, dark: this.dark, palette: this.palette(),
          symbol: $r('sys.symbol.worldclock'), tint: this.dark ? '#CBD5E1' : '#475569', divided: index > 0,
          trailing: 'delete', onTap: () => { void this.edit(item); },
          // 删除不需要验证身份：没设锁屏密码的人也要能清掉
          onTrailing: () => this.confirmDelete(item.id)
        });
      }, (item: CredentialMeta, index: number) => item.id + ':' + item.updatedAt + ':' + this.dark + ':' + (index === 0));
    }.width('100%').borderRadius(20).backgroundColor(this.palette().surface).clip(true)
    .border({ width: 0.5, color: this.cardBorder() });
  }

  @Builder
  private managerSheet() {
    Scroll() {
      Column({ space: 12 }) {
        if (this.editor) {
          this.editorView();
        } else {
          this.locationCard();
          if (this.pendingShared.length > 0) {
            Column() {
              this.heading('等待星枢令收录');
              ForEach(this.pendingShared, (item: SharedEntry, index: number) => {
                VaultRow({
                  title: item.origin.replace('https://', ''), detail: item.username || '（无账号）', dark: this.dark,
                  palette: this.palette(), image: $r('app.media.arcanekey_logo'), divided: index > 0,
                  trailing: 'action', actionLabel: '撤销',
                  onTrailing: () => this.confirmClear('撤销这条密码？', '它还没有存入星枢令，撤销后无法找回。', [item.id], false)
                });
              }, (item: SharedEntry, index: number) => item.id + ':' + this.dark + ':' + (index === 0));
            }.width('100%').borderRadius(20).backgroundColor(this.palette().surface).clip(true)
            .border({ width: 0.5, color: this.cardBorder() });
          }
          this.savedCard();
          if (this.never.length > 0) {
            Column() {
              this.heading('不再询问的网站');
              ForEach(this.never, (origin: string, index: number) => {
                VaultRow({
                  title: origin.replace('https://', ''), dark: this.dark, palette: this.palette(), divided: index > 0,
                  symbol: $r('sys.symbol.worldclock'), tint: this.dark ? '#CBD5E1' : '#475569',
                  trailing: 'action', actionLabel: '恢复',
                  onTrailing: () => {
                    this.saveNeverList(this.neverList().filter(item => item !== origin));
                    this.never = this.neverList();
                  }
                });
              }, (origin: string, index: number) => origin + ':' + this.dark + ':' + (index === 0));
            }.width('100%').borderRadius(20).backgroundColor(this.palette().surface).clip(true)
            .border({ width: 0.5, color: this.cardBorder() });
          }
          if (this.sharedCopies.length > 0 || this.digestCount > 0) {
            Column() {
              VaultRow({
                title: '清除来自星枢令的共享数据', detail: '清除共享副本和本机密码摘要', dark: this.dark,
                palette: this.palette(), symbol: $r('sys.symbol.trash'), tint: this.dark ? '#FF8FA3' : '#D93055',
                danger: true,
                onTap: () => this.confirmClear('清除星枢令的共享副本？',
                  '清除供星域填充的副本和本机的密码摘要，星枢令里的密码不受影响；星枢令仍开启共享时会重新提供。',
                  this.sharedCopies, true)
              });
            }.width('100%').borderRadius(20).backgroundColor(this.palette().surface).clip(true)
            .border({ width: 0.5, color: this.cardBorder() });
          }
        }
      }.padding({ left: 16, right: 16, top: 4, bottom: 32 });
    }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).width('100%').height('100%').align(Alignment.Top);
  }

  @Builder
  private fillSheet() {
    Scroll() {
      Column({ space: 12 }) {
        if (this.choices.length > 0) {
          Column() {
            ForEach(this.choices, (item: CredentialMeta, index: number) => {
              VaultRow({
                title: (item.username || '（无账号）') + (item.id.startsWith('sr_') ? '（待收录）' : ''),
                detail: item.origin.replace('https://', ''), dark: this.dark, palette: this.palette(), divided: index > 0,
                symbol: $r('sys.symbol.key'), tint: this.dark ? '#9BB8FF' : '#2E5AD1',
                onTap: () => { void this.fillWith(item); }
              });
            }, (item: CredentialMeta, index: number) => item.id + ':' + this.dark + ':' + (index === 0));
          }.width('100%').borderRadius(20).backgroundColor(this.palette().surface).clip(true)
          .border({ width: 0.5, color: this.cardBorder() });
        }
        if (this.relatedChoices.length > 0) {
          Column() {
            this.heading('其他相关网址');
            ForEach(this.relatedChoices, (item: CredentialMeta, index: number) => {
              VaultRow({
                title: item.username || '（无账号）', detail: item.origin.replace('https://', ''), dark: this.dark,
                palette: this.palette(), divided: index > 0,
                symbol: $r('sys.symbol.worldclock'), tint: this.dark ? '#CBD5E1' : '#475569',
                onTap: () => this.confirmRelated(item)
              });
            }, (item: CredentialMeta, index: number) => item.id + ':' + this.dark + ':' + (index === 0));
          }.width('100%').borderRadius(20).backgroundColor(this.palette().surface).clip(true)
          .border({ width: 0.5, color: this.cardBorder() });
        }
      }.padding({ left: 16, right: 16, top: 4, bottom: 32 });
    }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).width('100%').height('100%').align(Alignment.Top);
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column().width(0).height(0)
        .bindSheet($$this.open, this.managerSheet(), {
          title: { title: '密码与自动填充' }, height: SheetSize.LARGE, backgroundColor: this.palette().background,
          onDisappear: () => { this.open = false; }
        });
      Column().width(0).height(0)
        .bindSheet($$this.fillOpen, this.fillSheet(), {
          title: { title: '选择账号' }, height: SheetSize.MEDIUM, backgroundColor: this.palette().background,
          onDisappear: () => { this.fillOpen = false; }
        });
      if (this.prompt && this.prompt.tabId === this.visibleTab) {
        Column({ space: 8 }) {
          Text(this.mode === 'arcanekey' ? '保存到星枢令？' : (this.prompt.update ? '更新已保存的密码？' : '保存密码？')).fontSize(16).fontWeight(FontWeight.Bold)
            .fontColor(this.palette().text);
          Text(this.prompt.origin.replace('https://', '')).fontSize(12).fontColor(this.palette().secondary);
          TextInput({ text: this.prompt.username, placeholder: '账号' }).fontColor(this.palette().text)
            .enableAutoFill(false).onChange(value => {
            this.prompt!.username = value;
            this.prompt!.update = this.prompt!.usernames.includes(value.trim());
          });
          Row({ space: 8 }) {
            Button('此网站不再询问').buttonStyle(ButtonStyleMode.TEXTUAL).onClick(() => this.neverForSite());
            Blank();
            Button('暂不').buttonStyle(ButtonStyleMode.NORMAL).onClick(() => this.dismiss());
            Button(this.prompt.update ? '更新' : '保存').onClick(() => { void this.confirmSave(); });
          }.width('100%');
        }.alignItems(HorizontalAlign.Start).padding(16).borderRadius(20).backgroundColor(this.palette().surface)
        .shadow({ radius: 16, color: '#33000000' }).width('94%').constraintSize({ maxWidth: 460 })
        .margin({ bottom: this.bottomInset });
      } else if (this.fillAt && !this.fillOpen && this.mode !== 'system') {
        // 不抢焦点：抢走的话网页输入框失焦，按钮会在点击生效前消失
        Button('自动填充').width(FILL_WIDTH).height(FILL_HEIGHT).shadow({ radius: 8, color: '#33000000' })
          .focusable(false)
          .position({ x: this.fillAt.x, y: this.fillAt.y })
          .onClick(() => { void this.openFill(); });
      }
    }.id(LAYER_ID).width('100%').height('100%').hitTestBehavior(HitTestMode.None);
  }
}
