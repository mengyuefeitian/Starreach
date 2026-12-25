import { common } from '@kit.AbilityKit';
import { fileUri } from '@kit.CoreFileKit';
import { AccessQuestion, QueuePage } from '../../model/extensions/InstallQueue';
import { InstalledExtension } from '../../model/extensions/Registry';
import { SharedExtensions, sharedExtensions } from '../../model/extensions/SharedQueuePlatform';
import { catalog, CatalogEntry } from '../../model/extensions/StoreSource';
import { Palette } from '../../model/Theme';
import { VaultRow } from '../VaultRow';

/** 扩展中心：已安装的扩展、推荐列表和安装前的权限确认。 */
@Component
export struct ExtensionCenter {
  @Prop palette: Palette;
  @Prop dark: boolean = false;
  onToast: (text: string) => void = () => {};
  @StorageProp('navigationBarHeight') private navBarPx: number = 0;
  @State private installed: InstalledExtension[] = [];
  @State private unreadable: boolean = false;
  // 列表内容不变也要重画时加一：安装进度变化，或开关没有存进去要拨回原位
  @State private revision: number = 0;
  @State private asking: AccessQuestion | undefined = undefined;
  @State private sheetOpen: boolean = false;
  private shared?: SharedExtensions;
  // 页面挂上之前打不开确认框
  private mounted: boolean = false;
  private readonly page: QueuePage = {
    changed: (): void => this.refresh(),
    notice: (text: string): void => this.onToast(text)
  };

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context) {
      this.unreadable = true;
      return;
    }
    const shared = sharedExtensions(context);
    this.shared = shared;
    shared.queue.attach(this.page);
    this.refresh();
    // 清理会恢复上次中断的更新，列表可能随之变化
    void shared.installer.cleanUp().then(() => this.refresh());
  }

  // 只断开显示：安装和待确认的权限留在队列里，重新打开时接着处理
  aboutToDisappear(): void {
    this.shared?.queue.detach(this.page);
  }

  private refresh(): void {
    const list = this.shared?.store.readable();
    this.unreadable = list === undefined;
    this.installed = list ?? [];
    this.revision++;
    this.askNext();
  }

  // 上一个确认框完全关闭后才换下一个，免得连点时误装没看过的扩展
  private askNext(): void {
    if (this.mounted && this.asking === undefined) {
      this.asking = this.shared?.queue.next();
      this.sheetOpen = this.asking !== undefined;
    }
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

  private setSwitch(id: string, key: 'enabled' | 'incognito', value: boolean): void {
    if (!this.shared?.queue.setSwitch(id, key, value)) {
      this.refresh();
    }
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
        symbol: $r('sys.symbol.puzzle'), siteIcon: this.iconUri(item), tint: this.symbolTint()
      });
      this.switchRow('启用', item.enabled, item.info.name, (value: boolean) => this.setSwitch(item.id, 'enabled', value));
      this.switchRow('无痕标签中启用', item.incognito, item.info.name,
        (value: boolean) => this.setSwitch(item.id, 'incognito', value));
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
    }.width('100%').borderRadius(20).backgroundColor(this.palette.surface).clip(true)
    .border({ width: 0.5, color: this.cardBorder() });
  }

  @Builder
  private catalogCard() {
    Column() {
      ForEach(catalog(), (item: CatalogEntry, index: number) => {
        VaultRow({
          title: item.name, detail: item.summary + '\n' + item.support, dark: this.dark, palette: this.palette,
          symbol: $r('sys.symbol.puzzle'), tint: this.symbolTint(), divided: index > 0, trailing: 'action',
          actionLabel: this.isInstalled(item.id) ? '已安装' : this.isBusy(item.id) ? '安装中…' : '获取',
          actionEnabled: !this.isInstalled(item.id) && !this.isBusy(item.id),
          onTrailing: () => this.start(item.id)
        });
      }, (item: CatalogEntry) => item.id + ':' + this.dark + ':' + this.revision);
    }.width('100%').borderRadius(20).backgroundColor(this.palette.surface).clip(true)
    .border({ width: 0.5, color: this.cardBorder() });
  }

  @Builder
  private accessSheet() {
    Column({ space: 14 }) {
      if (this.asking) {
        Text(this.asking.name).width('100%').fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.palette.text);
        Text('版本 ' + this.asking.version + (this.asking.update ? ' · 新版本需要更多权限' : ''))
          .width('100%').fontSize(13).fontColor(this.palette.secondary);
        Scroll() {
          Column({ space: 10 }) {
            if (this.asking.lines.length === 0) {
              Text('没有申请特殊权限').width('100%').fontSize(15).fontColor(this.palette.text);
            }
            ForEach(this.asking.lines, (line: string) => {
              Text(line).width('100%').fontSize(15).lineHeight(22).fontColor(this.palette.text);
            }, (line: string) => line);
          }.width('100%').padding(14);
        }.width('100%').constraintSize({ maxHeight: 280 }).borderRadius(16).backgroundColor(this.palette.surface)
        .edgeEffect(EdgeEffect.Spring);
        Row({ space: 12 }) {
          Button('取消').layoutWeight(1).height(46).fontColor(this.palette.text).backgroundColor(this.palette.selected)
            .onClick(() => this.answer(false));
          Button('安装').layoutWeight(1).height(46).fontColor(Color.White).backgroundColor('#376BF0')
            .onClick(() => this.answer(true));
        }.width('100%');
      }
    }.width('100%').padding({ left: 16, right: 16, top: 4, bottom: 24 });
  }

  private answer(accepted: boolean): void {
    const id = this.asking?.id ?? '';
    void (accepted ? this.shared?.queue.confirm(id) : this.shared?.queue.cancel(id));
    this.sheetOpen = false;
  }

  build() {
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
    .width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top)
    .onAppear(() => {
      this.mounted = true;
      this.askNext();
    })
    .bindSheet($$this.sheetOpen, this.accessSheet(), {
      title: { title: '扩展权限' }, height: SheetSize.FIT_CONTENT, backgroundColor: this.palette.background,
      // 用户下滑、点遮罩、按返回或点关闭，都算取消
      onWillDismiss: (action: DismissSheetAction) => {
        void this.shared?.queue.cancel(this.asking?.id ?? '');
        action.dismiss();
      },
      onDisappear: () => {
        this.sheetOpen = false;
        this.asking = undefined;
        this.askNext();
      }
    });
  }
}
