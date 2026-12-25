import { common } from '@kit.AbilityKit';
import { InstalledExtension } from '../../model/extensions/Registry';
import { SharedExtensions, sharedExtensions } from '../../model/extensions/SharedQueuePlatform';
import { storeIdFromAddress } from '../../model/extensions/StoreSource';
import { Palette } from '../../model/Theme';
import { InstallPrompt } from './InstallPrompt';

/**
 * 网页界面的安装入口：停在商店详情页时显示“安装到星域”。
 * 整个网页界面都挂着它，下载途中离开详情页，权限确认照样能弹出来。
 */
@Component
export struct StoreInstallBar {
  @Prop palette: Palette;
  @Prop @Watch('refresh') address: string = '';
  @Prop barVisible: boolean = false;
  @Prop bottomGap: number = 0;
  onToast: (text: string) => void = () => {};
  @State private installed: boolean = false;
  @State private busy: boolean = false;
  private shared?: SharedExtensions;

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (context) {
      this.shared = sharedExtensions(context);
      this.refresh();
    }
  }

  private refresh(): void {
    const id = storeIdFromAddress(this.address);
    this.installed = (this.shared?.store.readable() ?? []).some((item: InstalledExtension): boolean => item.id === id);
    this.busy = this.shared?.queue.isBusy(id) ?? false;
  }

  private install(): void {
    const id = storeIdFromAddress(this.address);
    if (id !== '') {
      void this.shared?.queue.start(id);
    }
  }

  build() {
    Column() {
      InstallPrompt({
        palette: this.palette,
        onToast: (text: string) => this.onToast(text),
        onChanged: () => this.refresh()
      });
      if (this.barVisible && storeIdFromAddress(this.address) !== '') {
        Row({ space: 8 }) {
          Text('星域扩展').fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.palette.text).layoutWeight(1);
          Button(this.installed ? '已安装' : this.busy ? '安装中…' : '安装到星域').height(40)
            .fontColor(Color.White).backgroundColor('#376BF0')
            .enabled(!this.installed && !this.busy).onClick(() => this.install());
        }.width('94%').constraintSize({ maxWidth: 460 }).padding({ left: 16, right: 10, top: 10, bottom: 10 })
          .borderRadius(20).backgroundColor(this.palette.surface)
          .shadow({ radius: 16, color: '#33000000', offsetY: 4 })
          .margin({ bottom: this.bottomGap });
      }
    }.width('100%').hitTestBehavior(HitTestMode.None);
  }
}
