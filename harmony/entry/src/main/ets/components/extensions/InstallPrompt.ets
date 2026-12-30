import { common } from '@kit.AbilityKit';
import { AccessQuestion, QueuePage } from '../../model/extensions/InstallQueue';
import { noKeyAdvice } from '../../model/extensions/ExtensionCard';
import { SharedExtensions, sharedExtensions } from '../../model/extensions/SharedQueuePlatform';
import { Palette } from '../../model/Theme';

/**
 * 安装队列的界面端：显示结果提示和安装前的权限确认。本身不占位置。
 * 队列只认一个界面端，同一时刻只能挂载一个。
 */
@Component
export struct InstallPrompt {
  @Prop palette: Palette;
  onToast: (text: string) => void = () => {};
  // 安装进度有变化
  onChanged: () => void = () => {};
  @State private asking: AccessQuestion | undefined = undefined;
  @State private sheetOpen: boolean = false;
  private shared?: SharedExtensions;
  // 页面挂上之前打不开确认框
  private mounted: boolean = false;
  private readonly page: QueuePage = {
    changed: (): void => {
      this.onChanged();
      this.askNext();
    },
    notice: (text: string): void => this.onToast(text)
  };

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context) {
      return;
    }
    const shared = sharedExtensions(context);
    this.shared = shared;
    shared.queue.attach(this.page);
  }

  // 只断开显示：安装和待确认的权限留在队列里，下次挂载时接着处理
  aboutToDisappear(): void {
    this.shared?.queue.detach(this.page);
    this.mounted = false;
  }

  // 上一个确认框完全关闭后才换下一个，免得连点时误装没看过的扩展
  private askNext(): void {
    if (this.mounted && this.asking === undefined) {
      this.asking = this.shared?.queue.next();
      this.sheetOpen = this.asking !== undefined;
    }
  }

  @Builder
  private accessSheet() {
    Column({ space: 14 }) {
      if (this.asking) {
        Text(this.asking.name).width('100%').fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.palette.text);
        Text('版本 ' + this.asking.version + (this.asking.moreAccess ? ' · 新版本需要更多权限' : ''))
          .width('100%').fontSize(13).fontColor(this.palette.secondary);
        if (noKeyAdvice(this.asking.id) !== '') {
          Text(noKeyAdvice(this.asking.id)).width('100%').fontSize(14).lineHeight(21).fontColor('#D93055');
        }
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
        // 权限多时要让人看得出下面还有
        .edgeEffect(EdgeEffect.Spring).scrollBar(BarState.On);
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
    Column()
      .width(0).height(0)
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
