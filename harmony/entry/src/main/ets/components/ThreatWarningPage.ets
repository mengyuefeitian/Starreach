@Component
export struct ThreatWarningPage {
  @StorageProp('navigationBarHeight') private navBarPx: number = 0;
  @Prop dark: boolean = false;
  @Prop blockedUrl: string = '';
  @Prop domain: string = '';
  @Prop sourceTitle: string = '';
  @Prop category: string = '疑似恶意/钓鱼网站';
  @Prop matchedRule: string = '';
  // 悬浮工具栏占掉的高度，内容要能滚到它上面
  @Prop toolbarHeight: number = 0;
  @State private detailsExpanded: boolean = false;
  private readonly scroller: Scroller = new Scroller();
  onGoBack: () => void = () => {};
  onProceed: () => void = () => {};

  private surfaceBg(): ResourceColor {
    return this.dark ? '#18FFFFFF' : '#CCFFFFFF';
  }

  private cardBorder(): ResourceColor {
    return this.dark ? '#26FFFFFF' : '#18E11D48';
  }

  private primaryText(): ResourceColor {
    return this.dark ? '#F8FAFC' : '#171D33';
  }

  private secondaryText(): ResourceColor {
    return this.dark ? '#B8C1D9' : '#4E5876';
  }

  @Builder
  detailRow(label: string, value: string, monospace: boolean = false) {
    Column({ space: 3 }) {
      Text(label)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.secondaryText())
        .width('100%');
      Text(value)
        .fontSize(monospace ? 13 : 14)
        .fontWeight(monospace ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.primaryText())
        .width('100%')
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis });
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: 10, bottom: 10 });
  }

  build() {
    Scroll(this.scroller) {
      Column({ space: 18 }) {
        // Shield halo badge
        Stack({ alignContent: Alignment.Center }) {
          Circle()
            .width(104)
            .height(104)
            .fill(this.dark ? '#24F43F5E' : '#18E11D48')
            .border({ width: 1, color: this.dark ? '#40FB7185' : '#2BE11D48' })
            .accessibilityLevel('no');
          Circle()
            .width(74)
            .height(74)
            .fill(this.dark ? '#38F43F5E' : '#26E11D48')
            .shadow({ radius: 26, color: this.dark ? '#66F43F5E' : '#38E11D48', offsetX: 0, offsetY: 10 })
            .accessibilityLevel('no');
          SymbolGlyph($r('sys.symbol.shield_checkered'))
            .fontSize(36)
            .fontColor([this.dark ? '#FDA4AF' : '#BE123C'])
            .renderingStrategy(SymbolRenderingStrategy.SINGLE)
            .accessibilityLevel('no');
        }
        .margin({ top: 34 });

        // Risk status pill
        Row({ space: 6 }) {
          Circle()
            .width(7)
            .height(7)
            .fill(this.dark ? '#FB7185' : '#E11D48')
            .accessibilityLevel('no');
          Text('本地安全拦截 · 已阻止加载')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.dark ? '#FDA4AF' : '#BE123C');
        }
        .padding({ left: 12, right: 12, top: 5, bottom: 5 })
        .borderRadius(99)
        .backgroundColor(this.dark ? '#28F43F5E' : '#14E11D48')
        .border({ width: 0.5, color: this.dark ? '#40FB7185' : '#26E11D48' });

        // Headline & description
        Column({ space: 8 }) {
          Text(this.category || '疑似恶意/钓鱼网站')
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.primaryText())
            .textAlign(TextAlign.Center);
          Text('星域根据本地安全规则已拦截此次访问。该网站可能存在恶意软件、仿冒钓鱼或诈骗风险，请勿轻易输入密码或个人敏感信息。')
            .fontSize(14)
            .lineHeight(22)
            .fontColor(this.secondaryText())
            .textAlign(TextAlign.Center)
            .padding({ left: 8, right: 8 });
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center);

        // Risk details card
        Column() {
          this.detailRow('拦截网址', this.blockedUrl || this.domain, true);
          Divider()
            .color(this.dark ? '#1AFFFFFF' : '#12171D33')
            .strokeWidth(0.5);
          this.detailRow('风险来源', this.sourceTitle || '本地恶意网站规则库');
          if (this.matchedRule) {
            Divider()
              .color(this.dark ? '#1AFFFFFF' : '#12171D33')
              .strokeWidth(0.5);
            this.detailRow('命中域名规则', this.matchedRule, true);
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 6, bottom: 6 })
        .borderRadius(20)
        .backgroundColor(this.surfaceBg())
        .border({ width: 0.8, color: this.cardBorder() })
        .shadow({ radius: 22, color: this.dark ? '#38000000' : '#14171D33', offsetX: 0, offsetY: 8 });

        // Primary safe action
        Button('返回安全页', { type: ButtonType.Normal, stateEffect: true })
          .width('100%')
          .height(50)
          .borderRadius(25)
          .backgroundColor(this.dark ? '#E11D48' : '#BE123C')
          .fontColor(Color.White)
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .shadow({ radius: 18, color: this.dark ? '#4DE11D48' : '#33BE123C', offsetX: 0, offsetY: 8 })
          .onClick(() => this.onGoBack());

        // Secondary proceed option with confirmation guard
        if (!this.detailsExpanded) {
          Button('了解风险，仍要继续访问', { type: ButtonType.Normal, stateEffect: true })
            .height(44)
            .padding({ left: 16, right: 16 })
            .borderRadius(22)
            .backgroundColor(Color.Transparent)
            .fontColor(this.secondaryText())
            .fontSize(14)
            .onClick(() => { this.detailsExpanded = true; });
        } else {
          Column({ space: 10 }) {
            Text('公共安全规则偶尔可能存在误报。如您确认该网站可信，可选择仅在本次会话放行。')
              .fontSize(12.5)
              .lineHeight(20)
              .fontColor(this.secondaryText())
              .width('100%');
            Row({ space: 10 }) {
              Button('取消', { type: ButtonType.Normal })
                .layoutWeight(1)
                .height(42)
                .borderRadius(21)
                .backgroundColor(this.dark ? '#1FFFFFFF' : '#12171D33')
                .fontColor(this.primaryText())
                .fontSize(14)
                .onClick(() => { this.detailsExpanded = false; });
              Button('仍要访问', { type: ButtonType.Normal })
                .layoutWeight(1)
                .height(42)
                .borderRadius(21)
                .backgroundColor(Color.Transparent)
                .border({ width: 1, color: this.dark ? '#66FB7185' : '#55BE123C' })
                .fontColor(this.dark ? '#FDA4AF' : '#BE123C')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .onClick(() => this.onProceed());
            }
            .width('100%');
          }
          .width('100%')
          .padding(14)
          .borderRadius(18)
          .backgroundColor(this.dark ? '#14FFFFFF' : '#0A171D33')
          .border({ width: 0.5, color: this.dark ? '#22FFFFFF' : '#14171D33' })
          .onAppear(() => {
            // 等这一块排好版再滚到底，确认按钮直接可见
            setTimeout((): void => { this.scroller.scrollEdge(Edge.Bottom); }, 50);
          });
        }

        Text('检测在设备本地离线完成，不会上传您的访问网址。可在「隐私与安全 → 恶意网站拦截」中开关或更新规则。')
          .fontSize(12)
          .lineHeight(18)
          .fontColor(this.secondaryText())
          .textAlign(TextAlign.Center)
          .padding({ left: 10, right: 10, top: 4, bottom: 28 });
      }
      .width('100%')
      .constraintSize({ maxWidth: 520 })
      .padding({ left: 20, right: 20, bottom: 20 })
      .alignItems(HorizontalAlign.Center);
    }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(this.getUIContext().px2vp(this.navBarPx) + this.toolbarHeight)
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
    .linearGradient({
      angle: 170,
      colors: this.dark
        ? [['#211018', 0], ['#14121E', 0.48], ['#0D1019', 1]]
        : [['#FFF1F3', 0], ['#F9F6F8', 0.45], ['#EEF1F8', 1]]
    })
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM]);
  }
}
