import { window } from '@kit.ArkUI';

// 铺在状态栏和底部导航条后面的底色；页面内容仍留在安全区内
@Component
export struct SafeAreaBackdrop {
  @Prop paint: string = '';
  @Prop @Watch('applyTone') lightContent: boolean = false;

  aboutToAppear(): void {
    this.applyTone();
  }

  private applyTone(): void {
    const context = this.getUIContext().getHostContext();
    if (!context) {
      return;
    }
    window.getLastWindow(context).then(main => main.setWindowSystemBarProperties({
      statusBarContentColor: this.lightContent ? '#FFFFFF' : '#000000'
    })).catch(() => {
      // 设置失败时沿用系统默认的状态栏文字颜色
    });
  }

  build() {
    Row().width('100%').height('100%').backgroundColor(this.paint)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .hitTestBehavior(HitTestMode.None).accessibilityLevel('no');
  }
}
