import { HostUserAgent, hostBindingProblem } from '../model/BrowserCompatibility';
import { Palette } from '../model/Theme';

export interface UserAgentChoice {
  profile: string;
  ua: string;
  label: string;
}

/** 网页里打开时只设置当前网站；从 UA 管理页打开时填域名添加或修改一条。 */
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

  build() {
    Column({ space: 10 }) {
      Text(this.siteHost ? '此网站的 UA' : this.editHost ? '修改网站 UA' : '添加网站 UA').fontSize(18).fontWeight(FontWeight.Bold)
        .fontColor(this.palette.text).width('100%');
      if (this.siteHost) {
        Text(this.siteHost).fontSize(15).fontColor(this.palette.text).width('100%')
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
        Text('只对这个域名生效，保存后刷新网页。').fontSize(13).fontColor(this.palette.secondary).width('100%');
      } else {
        Text('只对填写的域名生效，子域名需单独添加；同一域名会覆盖。').fontSize(13).fontColor(this.palette.secondary).width('100%');
        TextInput({ placeholder: '域名', text: this.host }).width('100%').type(InputType.URL)
          .fontColor(this.palette.text).backgroundColor(this.palette.background)
          .onChange(value => { this.host = value; this.problem = ''; });
      }
      Select(this.choices.map((choice): SelectOption => { return { value: choice.label }; }))
        .selected(this.selected).value(this.choices[this.selected]?.label ?? '')
        .font({ size: 15 }).fontColor(this.palette.text).width('100%')
        .onSelect(index => { this.selected = index; });
      if (this.problem) {
        Text(this.problem).fontSize(13).fontColor(this.palette.text).width('100%');
      }
      if (this.bound) {
        Button('解除绑定').height(44).width('100%').backgroundColor(Color.Transparent)
          .fontColor(this.palette.text).onClick(() => {
            if (this.onUnbind(this.siteHost)) {
              this.onClose();
            }
          });
      }
      Row({ space: 8 }) {
        Button('取消').height(44).layoutWeight(1).backgroundColor(Color.Transparent)
          .fontColor(this.palette.text).onClick(() => this.onClose());
        Button('保存').height(44).layoutWeight(1).backgroundColor(this.palette.selected)
          .fontColor(this.palette.text).onClick(() => this.bind());
      }.width('100%');
    }.width('100%').padding(14);
  }
}
