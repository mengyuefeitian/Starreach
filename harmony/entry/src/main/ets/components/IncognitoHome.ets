import { lightIconFilter } from '../model/Theme';

@Component
export struct IncognitoHome {
  @StorageProp('navigationBarHeight') private navBarPx: number = 0;
  @Prop wide: boolean = false;
  @Prop trackingProtection: boolean = true;
  onSearch: () => void = () => {};
  onExit: () => void = () => {};
  onOpenPrivacy: () => void = () => {};
  @State private infoExpanded: boolean = false;

  private activeProtectionCount(): number {
    return this.trackingProtection ? 4 : 3;
  }

  private toggleInfo(): void {
    this.getUIContext().animateTo({ duration: 240, curve: Curve.EaseInOut }, () => {
      this.infoExpanded = !this.infoExpanded;
    });
  }

  @Builder
  statusCard(
    symbol: Resource,
    iconColor: string,
    badgeFill: string,
    badgeBorder: string,
    title: string,
    detail: string,
    onTap?: () => void
  ) {
    Column({ space: this.wide ? 12 : 10 }) {
      Stack() {
        SymbolGlyph(symbol)
          .fontSize(18)
          .fontColor([iconColor])
          .renderingStrategy(SymbolRenderingStrategy.SINGLE)
          .accessibilityLevel('no');
      }
      .width(this.wide ? 36 : 34)
      .height(this.wide ? 36 : 34)
      .borderRadius(10)
      .backgroundColor(badgeFill)
      .border({ width: 1, color: badgeBorder });

      Column({ space: 3 }) {
        Text(title)
          .width('100%')
          .fontSize(this.wide ? 14 : 13)
          .fontWeight(FontWeight.Medium)
          .fontColor('#F1F5F9')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(detail)
          .width('100%')
          .fontSize(this.wide ? 12 : 11)
          .fontColor('#94A3B8')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
      }.width('100%').alignItems(HorizontalAlign.Start);
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
    .padding(this.wide ? 16 : { left: 12, right: 12, top: 14, bottom: 14 })
    .borderRadius(16)
    .linearGradient({
      angle: 180,
      colors: [['#12FFFFFF', 0], ['#07FFFFFF', 1]]
    })
    .border({ width: 1, color: '#18FFFFFF' })
    .onClick(() => {
      if (onTap) {
        onTap();
      }
    });
  }

  @Builder
  boundaryGroup(title: string, titleColor: string, items: string[]) {
    Column({ space: 6 }) {
      Text(title)
        .width('100%')
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(titleColor);
      ForEach(items, (item: string) => {
        Text('•  ' + item)
          .width('100%')
          .fontSize(12)
          .lineHeight(18)
          .fontColor('#94A3B8');
      }, (item: string) => item);
    }.width('100%').layoutWeight(this.wide ? 1 : 0).alignItems(HorizontalAlign.Start);
  }

  @Builder
  statusCardsGrid() {
    if (this.wide) {
      Row({ space: 14 }) {
        this.statusCard(
          $r('sys.symbol.globe_and_keyboard'),
          '#A5B4FC',
          '#266366F1',
          '#40818CF8',
          '会话完全隔离',
          '独立沙盒环境运行'
        );
        this.statusCard(
          $r('sys.symbol.trash'),
          '#C4B5FD',
          '#268B5CF6',
          '#40A78BFA',
          'Cookie 退出清除',
          '关闭后自动销毁缓存'
        );
        this.statusCard(
          $r('sys.symbol.square'),
          '#67E8F9',
          '#2606B6D4',
          '#4022D3EE',
          '本地预览保留',
          '仅保存于当前设备'
        );
        this.statusCard(
          $r('sys.symbol.shield_checkered'),
          this.trackingProtection ? '#6EE7B7' : '#CBD5E1',
          this.trackingProtection ? '#2610B981' : '#1F94A3B8',
          this.trackingProtection ? '#4034D399' : '#3394A3B8',
          this.trackingProtection ? '防追踪已开启' : '防追踪已关闭',
          this.trackingProtection ? '拦截跨站追踪脚本' : '点此前往隐私设置',
          () => this.onOpenPrivacy()
        );
      }.width('100%');
    } else {
      Column({ space: 10 }) {
        Row({ space: 10 }) {
          this.statusCard(
            $r('sys.symbol.globe_and_keyboard'),
            '#A5B4FC',
            '#266366F1',
            '#40818CF8',
            '会话完全隔离',
            '独立沙盒环境运行'
          );
          this.statusCard(
            $r('sys.symbol.trash'),
            '#C4B5FD',
            '#268B5CF6',
            '#40A78BFA',
            'Cookie 退出清除',
            '关闭后自动销毁缓存'
          );
        }.width('100%');
        Row({ space: 10 }) {
          this.statusCard(
            $r('sys.symbol.square'),
            '#67E8F9',
            '#2606B6D4',
            '#4022D3EE',
            '本地预览保留',
            '仅保存于当前设备'
          );
          this.statusCard(
            $r('sys.symbol.shield_checkered'),
            this.trackingProtection ? '#6EE7B7' : '#CBD5E1',
            this.trackingProtection ? '#2610B981' : '#1F94A3B8',
            this.trackingProtection ? '#4034D399' : '#3394A3B8',
            this.trackingProtection ? '防追踪已开启' : '防追踪已关闭',
            this.trackingProtection ? '拦截跨站追踪脚本' : '点此前往隐私设置',
            () => this.onOpenPrivacy()
          );
        }.width('100%');
      }.width('100%');
    }
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      // 深色暗夜渐变背景与微光晕染，延伸至底部系统安全区
      Stack()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 180,
          colors: [['#0C0D14', 0], ['#141524', 0.52], ['#0D0E17', 1]]
        })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no');

      Stack()
        .width('100%')
        .height('100%')
        .radialGradient({
          center: ['50%', '0%'],
          radius: '72%',
          colors: [['#386366F1', 0], ['#006366F1', 1]]
        })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no');

      Stack()
        .width('100%')
        .height('100%')
        .radialGradient({
          center: ['88%', '24%'],
          radius: '48%',
          colors: [['#1F38BDF8', 0], ['#0038BDF8', 1]]
        })
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no');

      Stack()
        .width('100%')
        .height('100%')
        .radialGradient({
          center: ['12%', '78%'],
          radius: '52%',
          colors: [['#228B5CF6', 0], ['#008B5CF6', 1]]
        })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no');

      Scroll() {
        Column() {
          // 顶部轻量隐私状态栏
          Row() {
            Row({ space: 6 }) {
              Circle()
                .width(7)
                .height(7)
                .fill('#34D399')
                .accessibilityLevel('no');
              Text('隐私会话已隔离')
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor('#E2E8F0')
                .maxLines(1);
            }
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(99)
            .backgroundColor('#0DFFFFFF')
            .border({ width: 1, color: '#17FFFFFF' });

            Blank();

            Row({ space: 4 }) {
              SymbolGlyph($r('sys.symbol.shield_checkered'))
                .fontSize(14)
                .fontColor([this.trackingProtection ? '#818CF8' : '#94A3B8'])
                .renderingStrategy(SymbolRenderingStrategy.SINGLE)
                .accessibilityLevel('no');
              Text(this.trackingProtection ? '追踪器拦截已启用' : '追踪器拦截已关闭')
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor('#94A3B8')
                .maxLines(1);
            }
          }
          .width('100%')
          .constraintSize({ maxWidth: 960 })
          .padding({
            left: this.wide ? 36 : 16,
            right: this.wide ? 36 : 16,
            top: this.wide ? 22 : 16,
            bottom: 8
          });

          // 主内容区域
          Column() {
            // 发光的无痕图标
            Stack() {
              Stack()
                .width(this.wide ? 80 : 72)
                .height(this.wide ? 80 : 72)
                .borderRadius(this.wide ? 24 : 22)
                .linearGradient({
                  angle: 180,
                  colors: [['#21FFFFFF', 0], ['#08FFFFFF', 1]]
                })
                .border({ width: 1, color: '#33FFFFFF' })
                .shadow({ radius: 28, color: '#666366F1', offsetX: 0, offsetY: 8 });
              Image($r('app.media.ic_incognito'))
                .width(this.wide ? 44 : 38)
                .height(this.wide ? 44 : 38)
                .colorFilter(lightIconFilter)
                .accessibilityLevel('no');
            }
            .margin({ top: this.wide ? 20 : 12, bottom: this.wide ? 18 : 14 });

            // 标题与副标题
            Text('无痕浏览')
              .fontSize(this.wide ? 30 : 28)
              .fontWeight(FontWeight.Bold)
              .fontColor('#F8FAFC')
              .textAlign(TextAlign.Center)
              .margin({ bottom: 8 });

            Text('网站会话已隔离，历史和标签预览仅保留在本机')
              .fontSize(this.wide ? 14 : 13)
              .lineHeight(this.wide ? 21 : 19)
              .fontColor('#94A3B8')
              .textAlign(TextAlign.Center)
              .constraintSize({ maxWidth: 420 })
              .margin({ bottom: this.wide ? 26 : 22 });

            // 毛玻璃搜索框（接入真实搜索弹层）
            Button({ type: ButtonType.Normal }) {
              Row({ space: 10 }) {
                SymbolGlyph($r('sys.symbol.magnifyingglass'))
                  .fontSize(19)
                  .fontColor(['#94A3B8'])
                  .renderingStrategy(SymbolRenderingStrategy.SINGLE)
                  .accessibilityLevel('no');
                Text('搜索或输入网址')
                  .fontSize(15)
                  .fontColor('#CBD5E1')
                  .opacity(0.85)
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis });
              }.width('100%').padding({ left: 18, right: 18 });
            }
            .width('100%')
            .constraintSize({ maxWidth: 576 })
            .height(this.wide ? 54 : 50)
            .borderRadius(27)
            .backgroundColor('#0FFFFFFF')
            .border({ width: 1, color: '#1FFFFFFF' })
            .shadow({ radius: 22, color: '#73000000', offsetX: 0, offsetY: 10 })
            .accessibilityText('搜索或输入网址')
            .margin({ bottom: 16 })
            .onClick(() => this.onSearch());

            // 返回普通浏览主按钮
            Button({ type: ButtonType.Normal }) {
              Row({ space: 8 }) {
                SymbolGlyph($r('sys.symbol.chevron_left'))
                  .fontSize(16)
                  .fontColor(['#E0E7FF'])
                  .renderingStrategy(SymbolRenderingStrategy.SINGLE)
                  .accessibilityLevel('no');
                Text('返回普通浏览')
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Color.White)
                  .maxLines(1);
              }.padding({ left: 22, right: 24 });
            }
            .height(44)
            .borderRadius(22)
            .linearGradient({
              angle: 90,
              colors: [['#CC6366F1', 0], ['#CC8B5CF6', 1]]
            })
            .border({ width: 1, color: '#4DA5B4FC' })
            .shadow({ radius: 20, color: '#666366F1', offsetX: 0, offsetY: 8 })
            .accessibilityText('返回普通浏览')
            .margin({ bottom: this.wide ? 30 : 24 })
            .onClick(() => this.onExit());

            // 当前会话保护状态卡片区
            Column({ space: 10 }) {
              Row() {
                Text('当前会话保护状态')
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#94A3B8');
                Blank();
                Text(this.activeProtectionCount() + ' 项防护运行中')
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#34D399');
              }.width('100%').padding({ left: 4, right: 4 });

              this.statusCardsGrid();
            }.width('100%').margin({ bottom: 14 });

            // 可折叠隐私边界说明卡片
            Column() {
              Button({ type: ButtonType.Normal }) {
                Row({ space: 10 }) {
                  SymbolGlyph($r('sys.symbol.info_circle'))
                    .fontSize(17)
                    .fontColor(['#818CF8'])
                    .renderingStrategy(SymbolRenderingStrategy.SINGLE)
                    .accessibilityLevel('no');
                  Text('了解无痕模式的隐私边界与说明')
                    .fontSize(12)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#E2E8F0')
                    .layoutWeight(1)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis });
                  SymbolGlyph($r('sys.symbol.chevron_right'))
                    .fontSize(14)
                    .fontColor(['#94A3B8'])
                    .renderingStrategy(SymbolRenderingStrategy.SINGLE)
                    .rotate({ angle: this.infoExpanded ? 270 : 90 })
                    .accessibilityLevel('no');
                }
                .width('100%')
                .padding({ left: 16, right: 16 });
              }
              .width('100%')
              .constraintSize({ minHeight: 48 })
              .backgroundColor(Color.Transparent)
              .accessibilityText('了解无痕模式的隐私边界与说明')
              .accessibilitySelected(this.infoExpanded)
              .onClick(() => this.toggleInfo());

              if (this.infoExpanded) {
                Divider()
                  .color('#0FFFFFFF')
                  .strokeWidth(1);
                if (this.wide) {
                  Row({ space: 20 }) {
                    this.boundaryGroup('不会保存的数据', '#6EE7B7', [
                      '网站登录状态与临时 Cookie',
                      '网页表单输入内容与站点缓存',
                      '向其他设备同步的浏览记录'
                    ]);
                    this.boundaryGroup('仍可能可见的信息', '#FCD34D', [
                      '你主动下载的文件与收藏的书签',
                      '当前设备保留的历史与标签预览',
                      '网络服务提供商或所访问的网站'
                    ]);
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Top)
                  .padding({ left: 16, right: 16, top: 14, bottom: 16 });
                } else {
                  Column({ space: 12 }) {
                    this.boundaryGroup('不会保存的数据', '#6EE7B7', [
                      '网站登录状态与临时 Cookie',
                      '网页表单输入内容与站点缓存',
                      '向其他设备同步的浏览记录'
                    ]);
                    this.boundaryGroup('仍可能可见的信息', '#FCD34D', [
                      '你主动下载的文件与收藏的书签',
                      '当前设备保留的历史与标签预览',
                      '网络服务提供商或所访问的网站'
                    ]);
                  }
                  .width('100%')
                  .padding({ left: 16, right: 16, top: 14, bottom: 16 });
                }
              }
            }
            .width('100%')
            .borderRadius(16)
            .clip(true)
            .linearGradient({
              angle: 180,
              colors: [['#12FFFFFF', 0], ['#07FFFFFF', 1]]
            })
            .border({ width: 1, color: '#18FFFFFF' });
          }
          .width('100%')
          .constraintSize({ maxWidth: 896 })
          .padding({
            left: this.wide ? 36 : 16,
            right: this.wide ? 36 : 16,
            top: 8,
            bottom: this.wide ? 36 : 104
          });
        }
        .width('100%');
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(this.getUIContext().px2vp(this.navBarPx))
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.Top);
    }
    .width('100%')
    .height('100%');
  }
}
