import { GlassSymbol } from './GlassChrome';
import { lightIconFilter } from '../model/Theme';
import { advanceDisplayProgress } from '../model/WebInteraction';

@Component
export struct LoadIndicator {
  @Prop @Watch('sync') progress: number = 100;
  @Prop @Watch('sync') interrupted: boolean = false;
  @Prop @Watch('reset') address: string = '';
  @Prop accent: ResourceColor = '#376BF0';
  @Prop track: ResourceColor = '#A8B5DF';
  @State private displayed: number = 0;
  @State private visible: boolean = false;
  @State private trackWidth: number = 0;
  private ticker: number = -1;
  private finishTimer: number = -1;

  aboutToAppear(): void {
    this.sync();
  }

  aboutToDisappear(): void {
    this.stopTimers();
  }

  private stopTimers(): void {
    clearInterval(this.ticker);
    clearTimeout(this.finishTimer);
    this.ticker = -1;
    this.finishTimer = -1;
  }

  private reset(): void {
    this.stopTimers();
    this.displayed = 0;
    this.visible = false;
    this.sync();
  }

  private sync(): void {
    if (this.interrupted) {
      this.stopTimers();
      this.visible = false;
      return;
    }
    if (this.progress < 100) {
      if (this.finishTimer !== -1) {
        this.reset();
        return;
      }
      if (!this.visible) {
        this.displayed = 0;
        this.visible = true;
      }
      if (this.ticker === -1) {
        this.ticker = setInterval(() => {
          this.displayed = advanceDisplayProgress(this.displayed, this.progress);
        }, 120);
      }
    } else if (this.visible) {
      this.stopTimers();
      this.displayed = 100;
      this.finishTimer = setTimeout(() => {
        this.visible = false;
        this.finishTimer = -1;
      }, 220);
    }
  }

  build() {
    Stack({ alignContent: Alignment.BottomStart }) {
      if (this.visible && this.trackWidth > 0) {
        Row().width(this.trackWidth).height(2).borderRadius(1).backgroundColor(this.track);
        Row().width(this.trackWidth * this.displayed / 100).height(2).borderRadius(1)
          .backgroundColor(this.accent).animation({ duration: 180, curve: Curve.Linear });
        Circle().width(5).height(5).fill('#F7FBFF').stroke(this.accent).strokeWidth(1)
          .shadow({ radius: 5, color: this.accent, offsetY: 0 })
          .translate({ x: (this.trackWidth - 5) * this.displayed / 100 })
          .animation({ duration: 180, curve: Curve.Linear });
      }
    }.width('100%').height(6).padding({ left: 24, right: 24 })
      .onSizeChange((_, size) => { this.trackWidth = Math.max(0, Number(size.width) - 48); })
      .hitTestBehavior(HitTestMode.None)
      .accessibilityLevel(this.visible ? 'yes' : 'no')
      .accessibilityText('网页加载进度 ' + Math.round(this.displayed) + '%');
  }
}

@Component
export struct LoadAction {
  @Prop progress: number = 100;
  @Prop attached: boolean = false;
  @Prop dark: boolean = false;
  @Prop glass: boolean = false;
  onTap: () => void = () => {};

  build() {
    Button({ type: ButtonType.Normal }) {
      if (this.glass) {
        GlassSymbol({ symbol: this.progress < 100 ? $r('sys.symbol.xmark') : $r('sys.symbol.arrow_clockwise') });
      } else {
        Image(this.progress < 100 ? $r('app.media.ic_close') : $r('app.media.ic_refresh'))
          .width(21).height(21).colorFilter(this.dark ? lightIconFilter : undefined).accessibilityLevel('no');
      }
    }.width(48).height(48).padding(0).borderRadius(14).backgroundColor(Color.Transparent)
      .opacity(this.attached ? 1 : 0.42).enabled(this.attached)
      .accessibilityText(this.progress < 100 ? '停止加载' : '刷新网页').onClick(this.onTap);
  }
}
