// 本地密码的全部界面：保存提示、填充入口和管理面板。浏览器主界面只传入页面状态。
import { common, ApplicationStateChangeCallback } from '@kit.AbilityKit';
import { CredentialMeta, matchCredentials, Matches, originOf, PageRef, samePage } from '../model/PasswordPolicy';
import { decidePrompt, fitsSecret, PromptKind, Submitted } from '../model/PasswordPrompt';
import { fillScript } from '../model/PasswordScripts';
import { listCredentials, readSecret, removeCredential, saveCredential, updateCredential } from '../model/PasswordVault';
import { verifyOwner } from '../model/PasswordAuth';

const PROMPT_TIMEOUT_MS: number = 120_000;
const UNREADABLE: string = '无法读取已保存的密码';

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
  @Prop fieldVisible: boolean = false;
  @Prop pageOrigin: string = '';
  @Prop textColor: string = '#111827';
  @Prop secondaryColor: string = '#64748B';
  @Prop surface: string = '#FFFFFF';
  @Prop bottomInset: number = 96;
  @Link @Watch('managerChanged') open: boolean;
  events: PasswordEvents = new PasswordEvents();
  neverList: () => string[] = () => [];
  saveNeverList: (origins: string[]) => void = () => {};
  onModeChange: (mode: string) => void = () => {};
  page: () => PageRef = () => ({ tabId: 0, origin: '', version: 0 });
  // 填入指定标签；返回脚本结果
  fill: (tabId: number, script: string) => Promise<string> = async () => 'no_field';

  @State private prompt: Prompt | undefined = undefined;
  @State private items: CredentialMeta[] = [];
  @State private never: string[] = [];
  @State private loadFailed: boolean = false;
  @State private editor: Editor | undefined = undefined;
  @State private choices: CredentialMeta[] = [];
  @State private relatedChoices: CredentialMeta[] = [];
  @State private fillOpen: boolean = false;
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
  }

  private async consider(tabId: number, origin: string, submitted: Submitted): Promise<void> {
    // 后台标签不弹提示，免得盖住当前页面或顶掉正在等待的提示
    if (this.page().tabId !== tabId || this.neverList().includes(origin)) {
      return;
    }
    try {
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
      this.dismiss();
      const next = new Prompt();
      next.tabId = tabId;
      next.origin = origin;
      next.username = submitted.username;
      next.password = submitted.password;
      next.update = kind === 'update';
      next.usernames = stored.map(item => item.username);
      this.prompt = next;
      this.promptTimer = setTimeout(() => this.dismiss(), PROMPT_TIMEOUT_MS);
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

  private neverForSite(): void {
    const origin = this.prompt?.origin;
    if (origin) {
      this.saveNeverList(this.neverList().filter(item => item !== origin).concat(origin));
    }
    this.dismiss();
  }

  private async reload(): Promise<void> {
    this.never = this.neverList();
    try {
      const items = await listCredentials();
      this.items = items.sort((a, b) => a.origin.localeCompare(b.origin) || a.username.localeCompare(b.username));
      this.loadFailed = false;
    } catch {
      this.loadFailed = true;
    }
  }

  private managerChanged(): void {
    this.editor = undefined;
    if (this.open) {
      void this.reload();
    }
  }

  private async openFill(): Promise<void> {
    const target = this.page();
    if (!target.origin) {
      this.toast('此页面不支持填充');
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

  private async fillWith(item: CredentialMeta): Promise<void> {
    const target = this.fillTarget;
    this.fillOpen = false;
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

  @Builder
  private field(label: string, value: string, enabled: boolean, onChange: (value: string) => void,
    secret: boolean) {
    Column({ space: 4 }) {
      Text(label).fontSize(12).fontColor(this.secondaryColor);
      TextInput({ text: value }).fontColor(this.textColor).enabled(enabled).enableAutoFill(false)
        .type(secret ? InputType.Password : InputType.Normal).onChange(onChange);
    }.alignItems(HorizontalAlign.Start).width('100%');
  }

  @Builder
  private modeRow(mode: string, title: string, detail: string) {
    Row({ space: 10 }) {
      Radio({ value: mode, group: 'passwordMode' }).checked(this.mode === mode).hitTestBehavior(HitTestMode.None);
      Column({ space: 2 }) {
        Text(title).fontSize(15).fontColor(this.textColor);
        Text(detail).fontSize(12).fontColor(this.secondaryColor);
      }.alignItems(HorizontalAlign.Start).layoutWeight(1);
    }.width('100%').padding({ top: 8, bottom: 8 })
    .onClick(() => {
      if (this.mode !== mode) {
        this.onModeChange(mode);
        this.toast('已保存的密码不会自动迁移');
      }
    });
  }

  @Builder
  private managerSheet() {
    Scroll() {
      Column({ space: 8 }) {
        if (this.editor) {
          this.field('网址', this.editor.site, this.editor.id === '', value => { this.editor!.site = value; }, false);
          this.field('账号', this.editor.username, true, value => { this.editor!.username = value; }, false);
          this.field('密码', this.editor.password, true, value => { this.editor!.password = value; }, true);
          Button('保存').width('100%').onClick(() => { void this.commitEditor(); });
          if (this.editor.id) {
            Button('删除').width('100%').backgroundColor('#E5484D')
              .onClick(() => this.confirmDelete(this.editor!.id));
          }
          Button('返回').width('100%').buttonStyle(ButtonStyleMode.TEXTUAL).onClick(() => { this.editor = undefined; });
        } else {
          Text('保存位置').fontSize(13).fontColor(this.secondaryColor).width('100%');
          this.modeRow('local', '仅本地保存', '加密保存在本机，卸载应用后清除');
          this.modeRow('system', '系统密码保险箱', '由系统提示保存和填充');
          Row() {
            Text('本机已保存').fontSize(13).fontColor(this.secondaryColor).layoutWeight(1);
            Button('添加').buttonStyle(ButtonStyleMode.TEXTUAL).onClick(() => this.add());
          }.width('100%');
          if (this.loadFailed) {
            Text(UNREADABLE).fontSize(14).fontColor('#E5484D');
          } else if (this.items.length === 0) {
            Text('还没有保存的密码').fontSize(14).fontColor(this.secondaryColor).padding(16);
          }
          ForEach(this.items, (item: CredentialMeta) => {
            Row() {
              Column({ space: 2 }) {
                Text(item.origin.replace('https://', '')).fontSize(15).fontColor(this.textColor);
                Text(item.username).fontSize(12).fontColor(this.secondaryColor);
              }.alignItems(HorizontalAlign.Start).layoutWeight(1).padding({ top: 8, bottom: 8 })
              .onClick(() => { void this.edit(item); });
              // 删除不需要验证身份：没设锁屏密码的人也要能清掉
              Button('删除').buttonStyle(ButtonStyleMode.TEXTUAL).onClick(() => this.confirmDelete(item.id));
            }.width('100%');
          }, (item: CredentialMeta) => item.id + ':' + item.updatedAt);
          if (this.never.length > 0) {
            Text('不再询问的网站').fontSize(13).fontColor(this.secondaryColor).width('100%').margin({ top: 12 });
          }
          ForEach(this.never, (origin: string) => {
            Row() {
              Text(origin.replace('https://', '')).fontSize(14).fontColor(this.textColor).layoutWeight(1);
              Button('恢复').buttonStyle(ButtonStyleMode.TEXTUAL).onClick(() => {
                this.saveNeverList(this.neverList().filter(item => item !== origin));
                this.never = this.neverList();
              });
            }.width('100%');
          }, (origin: string) => origin);
        }
      }.padding({ left: 20, right: 20, bottom: 32 });
    }.width('100%').height('100%').align(Alignment.Top);
  }

  @Builder
  private fillSheet() {
    Scroll() {
      Column({ space: 4 }) {
        ForEach(this.choices, (item: CredentialMeta) => {
          Button(item.username).width('100%').onClick(() => { void this.fillWith(item); });
        }, (item: CredentialMeta) => item.id);
        if (this.relatedChoices.length > 0) {
          Text('其他相关网址').fontSize(13).fontColor(this.secondaryColor).width('100%').margin({ top: 12 });
        }
        ForEach(this.relatedChoices, (item: CredentialMeta) => {
          Button(`${item.username} · ${item.origin.replace('https://', '')}`).width('100%')
            .buttonStyle(ButtonStyleMode.NORMAL).onClick(() => this.confirmRelated(item));
        }, (item: CredentialMeta) => item.id);
      }.padding({ left: 20, right: 20, bottom: 32 });
    }.width('100%').height('100%').align(Alignment.Top);
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column().width(0).height(0)
        .bindSheet($$this.open, this.managerSheet(), {
          title: { title: '密码' }, height: SheetSize.LARGE, backgroundColor: this.surface,
          onDisappear: () => { this.open = false; }
        });
      Column().width(0).height(0)
        .bindSheet($$this.fillOpen, this.fillSheet(), {
          title: { title: '选择账号' }, height: SheetSize.MEDIUM, backgroundColor: this.surface,
          onDisappear: () => { this.fillOpen = false; }
        });
      if (this.prompt && this.prompt.tabId === this.visibleTab) {
        Column({ space: 8 }) {
          Text(this.prompt.update ? '更新已保存的密码？' : '保存密码？').fontSize(16).fontWeight(FontWeight.Bold)
            .fontColor(this.textColor);
          Text(this.prompt.origin.replace('https://', '')).fontSize(12).fontColor(this.secondaryColor);
          TextInput({ text: this.prompt.username, placeholder: '账号' }).fontColor(this.textColor)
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
        }.alignItems(HorizontalAlign.Start).padding(16).borderRadius(20).backgroundColor(this.surface)
        .shadow({ radius: 16, color: '#33000000' }).width('94%').constraintSize({ maxWidth: 460 })
        .margin({ bottom: this.bottomInset });
      } else if (this.fieldVisible && this.mode === 'local') {
        Button('填充密码').height(36).shadow({ radius: 8, color: '#33000000' })
          .margin({ bottom: this.bottomInset })
          .onClick(() => { void this.openFill(); });
      }
    }.width('100%').height('100%').hitTestBehavior(HitTestMode.None);
  }
}
