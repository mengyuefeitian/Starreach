import { common } from '@kit.AbilityKit';
import { fileUri } from '@kit.CoreFileKit';
import { incognitoLines, riskLines } from '../../model/extensions/Manifest';
import { canRun, ExtensionSwitch, InstalledExtension, needsConsent } from '../../model/extensions/Registry';
import { BUILTIN_TRANSLATOR_NOTICE } from '../../model/extensions/Builtin';
import { BUILTIN_TRANSLATOR_ID } from '../../model/extensions/InstallFlow';
import { extensionRuntime } from '../../model/extensions/ExtensionRuntimePlatform';
import { SharedExtensions, sharedExtensions } from '../../model/extensions/SharedQueuePlatform';
import { catalog, CatalogEntry, storeIdFromAddress } from '../../model/extensions/StoreSource';
import { cardFromInstalled, cardFromStore, ExtensionCard } from '../../model/extensions/ExtensionCard';
import { fallbackItems, labelled, StoreItem, storeMark, unmarked } from '../../model/extensions/StoreCatalog';
import { loadCatalog, loadDetail } from '../../model/extensions/StoreCatalogPlatform';
import { Palette } from '../../model/Theme';
import { VaultRow } from '../VaultRow';
import { ExtensionDetail } from './ExtensionDetail';
import { ExtensionSettings } from './ExtensionSettings';
import { InstallPrompt } from './InstallPrompt';

/** 扩展中心：已安装的扩展、推荐列表和商店链接安装。 */
@Component
export struct ExtensionCenter {
  @Prop palette: Palette;
  @Prop dark: boolean = false;
  onToast: (text: string) => void = () => {};
  // 详情页打开时为真，由 Browser 的返回键先关详情
  @Link detailOpen: boolean;
  // 扩展的设置页打开时为真，返回键先关它
  @Link settingsOpen: boolean;
  // 详情里的扩展可以打开的设置页地址，没有时为空
  @State private settingsAddress: string = '';
  @StorageProp('navigationBarHeight') private navBarPx: number = 0;
  @State private installed: InstalledExtension[] = [];
  @State private unreadable: boolean = false;
  // 列表内容不变也要重画时加一：安装进度变化，或开关没有存进去要拨回原位
  @State private revision: number = 0;
  @State private link: string = '';
  // 正在查看详情的扩展 ID，空字符串表示列表
  @State private detailId: string = '';
  @State private detailBusy: boolean = false;
  // 粘贴的链接对应扩展的状态，同时是按钮文字
  @State private linkState: string = '安装';
  // 推荐列表：先用内置列表，联网取到后替换
  @State private recommended: StoreItem[] = labelled(fallbackItems());
  // 打开商店扩展的详情后取到的完整信息
  @State private storeDetail: StoreItem | undefined = undefined;
  private shared?: SharedExtensions;
  aboutToAppear(): void {
    // 从别的页面回来时清掉详情状态，返回键只在这里之后才起作用
    this.detailOpen = false;
    this.settingsOpen = false;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context) {
      this.unreadable = true;
      return;
    }
    const shared = sharedExtensions(context);
    this.shared = shared;
    this.refresh();
    void loadCatalog(context).then((items: StoreItem[]) => {
      this.recommended = items;
      this.refresh();
    });
    // 启动时的恢复会处理上次中断的更新，列表可能随之变化
    void shared.recovered().then(() => this.refresh());
  }

  private refresh(): void {
    const list = this.shared?.store.readable();
    this.unreadable = list === undefined;
    this.installed = list ?? [];
    this.revision++;
    this.updateLink();
    this.detailBusy = this.isBusy(this.detailId);
    if (this.detailId !== '' && this.detailCard() === undefined) {
      this.closeDetail();
    }
    this.readSettings();
  }

  private readSettings(): void {
    const item = this.installedItem(this.detailId);
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    this.settingsAddress = context && item !== undefined && canRun(item) ?
      extensionRuntime(context).settingsAddress(item.id) : '';
    if (this.settingsAddress === '') {
      this.settingsOpen = false;
    }
  }

  private openDetail(id: string): void {
    this.detailId = id;
    this.detailBusy = this.isBusy(id);
    this.detailOpen = true;
    this.storeDetail = undefined;
    this.readSettings();
    if (this.installedItem(id) === undefined) {
      void loadDetail(id).then((detail: StoreItem | undefined) => {
        if (detail !== undefined && this.detailId === id) {
          this.storeDetail = detail;
        }
      });
    }
  }

  private confirmDetailRemove(): void {
    const item = this.installedItem(this.detailId);
    if (item !== undefined) {
      this.confirmRemove(item);
    }
  }

  private closeDetail(): void {
    this.detailId = '';
    this.detailOpen = false;
    this.settingsOpen = false;
    this.storeDetail = undefined;
  }

  private installedItem(id: string): InstalledExtension | undefined {
    return this.installed.find((item: InstalledExtension): boolean => item.id === id);
  }

  private catalogEntry(id: string): CatalogEntry | undefined {
    return catalog().find((entry: CatalogEntry): boolean => entry.id === id);
  }

  private detailCard(): ExtensionCard | undefined {
    const item = this.installedItem(this.detailId);
    if (item !== undefined) {
      return cardFromInstalled(item, this.iconUri(item), this.catalogEntry(item.id), item.id === BUILTIN_TRANSLATOR_ID);
    }
    const found = this.storeItem(this.detailId);
    return found === undefined ? undefined : cardFromStore(found, this.knownUnrunnable(found.id));
  }

  private storeItem(id: string): StoreItem | undefined {
    if (this.storeDetail !== undefined && this.storeDetail.id === id) {
      return this.storeDetail;
    }
    return this.recommended.find((item: StoreItem): boolean => item.id === id);
  }

  // 应用已经知道它不能运行的扩展
  private knownUnrunnable(id: string): boolean {
    return this.catalogEntry(id)?.support === '暂不可运行';
  }

  private storeLine(item: StoreItem): string {
    const support = cardFromStore(item, this.knownUnrunnable(item.id)).support;
    return item.summary === '' ? support : item.summary + '\n' + support;
  }

  private isBusy(id: string): boolean {
    return this.shared?.queue.isBusy(id) ?? false;
  }

  private isInstalled(id: string): boolean {
    return this.installed.some((item: InstalledExtension): boolean => item.id === id);
  }

  private start(id: string): void {
    void this.shared?.queue.start(id);
  }

  private updateLink(): void {
    const id = storeIdFromAddress(this.link);
    this.linkState = this.isInstalled(id) ? '已安装' : this.isBusy(id) ? '安装中…' : '安装';
  }

  private installLink(): void {
    const id = storeIdFromAddress(this.link);
    if (id === '') {
      this.onToast('请粘贴 Edge 商店的扩展详情页链接');
    } else if (!this.isInstalled(id)) {
      this.start(id);
    }
  }

  private setSwitch(id: string, key: ExtensionSwitch, value: boolean): void {
    if (id === BUILTIN_TRANSLATOR_ID && key === 'enabled' && value) {
      // 每次启用都告知上传。先把开关拨回关闭，同意后才打开
      this.refresh();
      this.confirmUpload(id);
      return;
    }
    if (!this.shared?.queue.setSwitch(id, key, value)) {
      this.refresh();
    }
  }

  private confirmUpload(id: string): void {
    this.getUIContext().showAlertDialog({
      title: '启用微软翻译？',
      message: BUILTIN_TRANSLATOR_NOTICE,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '同意并启用', action: () => { this.shared?.queue.consent(id); } }
    });
  }

  private confirmRemove(item: InstalledExtension): void {
    this.getUIContext().showAlertDialog({
      title: '删除“' + item.info.name + '”？',
      message: '删除后需要重新获取才能使用。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '删除', fontColor: '#E5484D', action: () => { void this.shared?.queue.remove(item.id); }
      }
    });
  }

  // 旧版本装的扩展没有看过这项说明
  private confirmRisk(item: InstalledExtension): void {
    this.getUIContext().showAlertDialog({
      title: '运行“' + item.info.name + '”？',
      message: riskLines(item.info).join('\n'),
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '同意并运行', action: () => this.setSwitch(item.id, 'riskAccepted', true) }
    });
  }

  private iconUri(item: InstalledExtension): string {
    const path = this.shared?.installer.iconPath(item.id, item.info.icon) ?? '';
    try {
      return path === '' ? '' : fileUri.getUriFromPath(path);
    } catch {
      return '';
    }
  }

  private cardBorder(): string {
    return this.dark ? '#1EFFFFFF' : '#10172A5E';
  }

  private symbolTint(): string {
    return this.dark ? '#9BB8FF' : '#2E5AD1';
  }

  @Builder
  private heading(title: string) {
    Text(title).fontSize(13).fontColor(this.palette.secondary).width('100%').padding({ left: 14, right: 14, top: 8 });
  }

  @Builder
  private note(text: string) {
    Text(text).width('100%').fontSize(13).fontColor(this.palette.secondary).textAlign(TextAlign.Center).padding(20)
      .borderRadius(20).backgroundColor(this.palette.surface).border({ width: 0.5, color: this.cardBorder() });
  }

  @Builder
  private switchRow(label: string, value: boolean, name: string, change: (value: boolean) => void) {
    Row({ space: 12 }) {
      Text(label).fontSize(15).fontColor(this.palette.text).layoutWeight(1);
      Toggle({ type: ToggleType.Switch, isOn: value }).selectedColor('#376BF0')
        .accessibilityText(name + '，' + label).onChange(change);
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 14, right: 14 });
  }

  @Builder
  private installedCard(item: InstalledExtension) {
    Column() {
      VaultRow({
        title: item.info.name, detail: '版本 ' + item.info.version, dark: this.dark, palette: this.palette,
        symbol: $r('sys.symbol.puzzle'), siteIcon: this.iconUri(item), tint: this.symbolTint(),
        onTap: () => this.openDetail(item.id)
      });
      if (this.shared?.watcher?.isStopped(item.id)) {
        Text('后台多次出错，已暂停。过一段时间（最长 1 小时）回到星域会再试，也可以关闭“启用”再打开').width('100%').fontSize(13)
          .fontColor(this.dark ? '#FF8FA3' : '#D93055').padding({ left: 14, right: 14, top: 2, bottom: 4 });
      }
      if (item.enabled && needsConsent(item)) {
        Row({ space: 10 }) {
          Text('还没有运行，需要先查看风险说明').layoutWeight(1).fontSize(13).fontColor(this.dark ? '#FF8FA3' : '#D93055');
          Button('查看').height(34).fontSize(13).fontColor(this.palette.accent)
            .backgroundColor(this.dark ? '#26376BF0' : '#E3EBFF').accessibilityText('查看 ' + item.info.name + ' 的风险说明')
            .onClick(() => this.confirmRisk(item));
        }.width('100%').padding({ left: 14, right: 14, top: 2, bottom: 4 });
      }
      this.switchRow('启用', item.enabled, item.info.name, (value: boolean) => this.setSwitch(item.id, 'enabled', value));
      this.switchRow('无痕标签中启用', item.incognito, item.info.name,
        (value: boolean) => this.setSwitch(item.id, 'incognito', value));
      if (item.incognito && incognitoLines(item.info).length > 0) {
        Text(incognitoLines(item.info).join('\n')).width('100%').fontSize(13).fontColor(this.dark ? '#FF8FA3' : '#D93055')
          .padding({ left: 14, right: 14, bottom: 4 });
      }
      if (item.id !== BUILTIN_TRANSLATOR_ID) {
        Row({ space: 10 }) {
          Button(this.isBusy(item.id) ? '正在更新…' : '检查更新').height(34).fontSize(13).layoutWeight(1)
            .fontColor(this.palette.accent).backgroundColor(this.dark ? '#26376BF0' : '#E3EBFF')
            .enabled(!this.isBusy(item.id)).accessibilityText('检查更新 ' + item.info.name)
            .onClick(() => this.start(item.id));
          Button('删除').height(34).fontSize(13).layoutWeight(1)
            .fontColor(this.dark ? '#FF8FA3' : '#D93055').backgroundColor(this.dark ? '#2EF43F5E' : '#18E11D48')
            .enabled(!this.isBusy(item.id)).accessibilityText('删除 ' + item.info.name)
            .onClick(() => this.confirmRemove(item));
        }.width('100%').padding({ left: 14, right: 14, top: 6, bottom: 14 });
      } else {
        Row().height(10);
      }
    }.width('100%').borderRadius(20).backgroundColor(this.palette.surface).clip(true)
    .border({ width: 0.5, color: this.cardBorder() });
  }

  @Builder
  private catalogCard() {
    Column() {
      ForEach(this.recommended, (item: StoreItem, index: number) => {
        VaultRow({
          title: unmarked(item.name), titleMark: storeMark(item.name), detail: this.storeLine(item), dark: this.dark, palette: this.palette,
          symbol: $r('sys.symbol.puzzle'), siteIcon: item.iconUri, tint: this.symbolTint(), divided: index > 0, trailing: 'action',
          actionLabel: this.isInstalled(item.id) ? '已安装' : this.isBusy(item.id) ? '安装中…' : '获取',
          actionEnabled: !this.isInstalled(item.id) && !this.isBusy(item.id),
          onTap: () => this.openDetail(item.id),
          onTrailing: () => this.start(item.id)
        });
      }, (item: StoreItem) => item.id + ':' + this.dark + ':' + this.revision);
    }.width('100%').borderRadius(20).backgroundColor(this.palette.surface).clip(true)
    .border({ width: 0.5, color: this.cardBorder() });
  }

  @Builder
  private linkCard() {
    Row({ space: 10 }) {
      TextInput({ placeholder: '粘贴商店链接安装', text: this.link }).height(40).fontSize(14).layoutWeight(1)
        .fontColor(this.palette.text).placeholderColor(this.palette.secondary).type(InputType.URL)
        .onChange((value: string) => {
          this.link = value;
          this.updateLink();
        });
      Button(this.linkState).height(34).fontSize(13).fontColor(this.palette.accent)
        .backgroundColor(this.dark ? '#26376BF0' : '#E3EBFF')
        .enabled(this.link !== '' && this.linkState === '安装').onClick(() => this.installLink());
    }.width('100%').padding(10).borderRadius(20).backgroundColor(this.palette.surface)
    .border({ width: 0.5, color: this.cardBorder() });
  }

  build() {
    Stack() {
      InstallPrompt({
        palette: this.palette,
        onToast: (text: string) => this.onToast(text),
        onChanged: () => this.refresh()
      });
      this.pageBody();
    }.width('100%').height('100%');
  }

  @Builder
  private pageBody() {
    Stack() {
      // 列表一直留着，从详情返回时还停在原来的位置
      Column() {
        // 输入框固定在标题栏下面：放在列表末尾时，键盘弹起会把整页顶到状态栏下
        Column() {
          this.linkCard();
        }.width('100%').constraintSize({ maxWidth: 680 }).padding({ left: 16, right: 16, top: 4, bottom: 8 });
        this.extensionList();
      }.width('100%').height('100%')
      .visibility(this.detailOpen && this.detailCard() !== undefined ? Visibility.Hidden : Visibility.Visible);
      if (this.detailOpen && this.settingsOpen && this.settingsAddress !== '') {
        ExtensionSettings({
          palette: this.palette, dark: this.dark, extensionId: this.detailId,
          address: this.settingsAddress,
          onClose: () => { this.settingsOpen = false; }, onToast: (text: string) => this.onToast(text)
        }).width('100%').height('100%');
      } else if (this.detailOpen && this.detailCard() !== undefined) {
        ExtensionDetail({
          palette: this.palette, dark: this.dark, card: this.detailCard() as ExtensionCard,
          installed: this.installedItem(this.detailId), busy: this.detailBusy,
          onInstall: () => this.start(this.detailId),
          onToggle: (value: boolean) => this.setSwitch(this.detailId, 'enabled', value),
          onRemove: () => this.confirmDetailRemove(), hasSettings: this.settingsAddress !== '',
          onSettings: () => { this.settingsOpen = true; }
        }).width('100%').height('100%');
      }
    }.width('100%').layoutWeight(1);
  }

  @Builder
  private extensionList() {
    Scroll() {
      Column({ space: 12 }) {
        this.heading('已安装');
        if (this.unreadable) {
          this.note('无法读取扩展列表');
        } else if (this.installed.length === 0) {
          this.note('还没有安装扩展');
        }
        ForEach(this.installed, (item: InstalledExtension) => {
          this.installedCard(item);
        }, (item: InstalledExtension) => item.id + ':' + this.dark + ':' + this.revision);
        this.heading('推荐');
        this.catalogCard();
      }.width('100%').constraintSize({ maxWidth: 680 }).padding({ left: 16, right: 16, top: 4, bottom: 16 });
    }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(this.getUIContext().px2vp(this.navBarPx))
    .width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top);
  }
}
