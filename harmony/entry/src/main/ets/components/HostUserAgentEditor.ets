import { HostUserAgent, hostBindingProblem } from '../model/BrowserCompatibility';
import { settingsGlass } from '../model/ChromeMaterial';
import { Palette } from '../model/Theme';

export interface UserAgentChoice {
  profile: string;
  ua: string;
  label: string;
}

/** 编辑卡片里的表单：网页里只设置当前网站；UA 管理页里填域名添加或修改一条。 */
@Component
export struct HostUserAgentEditor {
  @Prop palette: Palette;
  @State bindings: HostUserAgent[] = [];
  choices: UserAgentChoice[] = [];
  // 当前网页的域名；为空表示从 UA 管理页打开
  siteHost: string = '';
  // 管理页里正在修改的域名；为空表示新增
  editHost: string = '';
  // 成功返回新的绑定列表，失败返回 undefined
  onBind: (host: string, choice: UserAgentChoice) => HostUserAgent[] | undefined = () => undefined;
  onUnbind: (host: string) => HostUserAgent[] | undefined = () => undefined;
  onClose: () => void = () => {};
  @State private host: string = '';
  @State private selected: number = 0;
  @State private problem: string = '';
  @State private bound: boolean = false;
  @State private choosing: boolean = false;

  aboutToAppear(): void {
    this.host = this.editHost;
    const current = this.bindings.find(item => item.host === (this.siteHost || this.editHost));
    if (current) {
      this.bound = !!this.siteHost;
      this.selected = Math.max(0, this.choices.findIndex(choice => this.matches(choice, current)));
    }
  }

  private matches(choice: UserAgentChoice, item: HostUserAgent): boolean {
    return choice.profile === item.profile && (item.profile !== 'custom' || choice.ua === item.ua);
  }

  private bind(): void {
    if (!this.onBind(this.siteHost || this.host, this.choices[this.selected])) {
      this.problem = hostBindingProblem(this.bindings, this.siteHost || this.host);
      return;
    }
    this.onClose();
  }

  // 与设置页的单选下拉一致
  @Builder
  private choiceMenu() {
    Scroll() {
      Column({ space: 2 }) {
        ForEach(this.choices, (choice: UserAgentChoice, index: number) => {
          Button({ type: ButtonType.Normal }) {
            Row({ space: 8 }) {
              Text(choice.label).fontSize(15).fontColor($r('sys.color.font_primary')).layoutWeight(1);
              if (index === this.selected) {
                SymbolGlyph($r('sys.symbol.checkmark')).fontSize(17).fontColor([$r('sys.color.icon_primary')])
                  .accessibilityLevel('no');
              }
            }.width('100%').padding({ left: 14, right: 14 });
          }.width('100%').constraintSize({ minHeight: 46 }).padding(0).borderRadius(10)
            .backgroundColor(Color.Transparent).accessibilitySelected(index === this.selected)
            .onClick(() => { this.selected = index; this.choosing = false; });
        }, (choice: UserAgentChoice, index: number) => choice.label + '\n' + index + (index === this.selected));
      }.width('100%').padding(4);
    }.width('100%').constraintSize({ maxHeight: 260 }).edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true });
  }

  build() {
    Column({ space: 10 }) {
      if (this.siteHost) {
        Text(this.siteHost).width('100%').fontSize(16).fontColor(this.palette.text)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
        Text('只对这个域名生效，保存后刷新网页。').width('100%').fontSize(13).fontColor(this.palette.secondary);
      } else {
        Text('域名').fontSize(14).fontColor(this.palette.secondary).width('100%');
        TextInput({ placeholder: '例如 appgallery.huawei.com', text: this.host }).height(46).type(InputType.URL)
          .accessibilityText('域名').fontColor(this.palette.text)
          .onChange(value => { this.host = value; this.problem = ''; });
        Text('子域名需单独添加；同一域名会覆盖。').width('100%').fontSize(12).fontColor(this.palette.secondary);
      }
      Text('使用的 UA').fontSize(14).fontColor(this.palette.secondary).width('100%');
      Button({ type: ButtonType.Normal }) {
        Row({ space: 12 }) {
          Text(this.choices[this.selected]?.label ?? '').layoutWeight(1).fontSize(15).fontColor(this.palette.text)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([this.palette.secondary])
            .accessibilityLevel('no');
        }.width('100%');
      }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 12, right: 12 }).borderRadius(12)
        .backgroundColor(this.palette.selected).accessibilityText('选择 UA')
        .onClick(() => { this.choosing = true; })
        .bindPopup(this.choosing, {
          builder: (): void => { this.choiceMenu(); },
          placement: Placement.Bottom,
          enableArrow: false,
          targetSpace: 6,
          radius: 18,
          width: 260,
          focusable: true,
          mask: true,
          systemMaterial: settingsGlass,
          popupColor: settingsGlass ? Color.Transparent : this.palette.surface,
          backgroundBlurStyle: BlurStyle.NONE,
          onStateChange: event => {
            if (!event.isVisible) {
              this.choosing = false;
            }
          }
        });
      if (this.problem) {
        Text(this.problem).fontSize(13).fontColor(this.palette.text).width('100%');
      }
      Button('保存').width('100%').height(46).backgroundColor('#376BF0').fontColor(Color.White)
        .onClick(() => this.bind());
      if (this.bound) {
        Button('解除绑定').height(44).width('100%').backgroundColor(Color.Transparent)
          .fontColor('#D93055').onClick(() => {
            if (this.onUnbind(this.siteHost)) {
              this.onClose();
            }
          });
      }
    }.width('100%');
  }
}
