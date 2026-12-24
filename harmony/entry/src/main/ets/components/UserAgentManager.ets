import { CustomUserAgent, HostUserAgent } from '../model/BrowserCompatibility';
import { Palette } from '../model/Theme';
import { UserAgentChoice } from './HostUserAgentEditor';

/** “浏览器 UA”二级页面：选择默认 UA，管理自定义 UA 和按网站绑定的 UA。 */
@Component
export struct UserAgentManager {
  @Prop palette: Palette;
  @Prop choices: UserAgentChoice[] = [];
  @Prop customs: CustomUserAgent[] = [];
  @Prop bindings: HostUserAgent[] = [];
  @Prop profile: string = 'system';
  @Prop customUa: string = '';
  @Prop bottomInset: number = 0;
  onSelect: (choice: UserAgentChoice) => void = () => {};
  // 参数为空串表示新增
  onEditCustom: (ua: string) => void = () => {};
  onRemoveCustom: (ua: string) => void = () => {};
  onEditSite: (host: string) => void = () => {};
  onRemoveSite: (host: string) => void = () => {};

  private isDefault(choice: UserAgentChoice): boolean {
    return choice.profile === this.profile && (choice.profile !== 'custom' || choice.ua === this.customUa);
  }

  private labelFor(item: HostUserAgent): string {
    return this.choices.find(choice => choice.profile === item.profile &&
      (item.profile !== 'custom' || choice.ua === item.ua))?.label ?? '自定义 UA';
  }

  @Builder
  heading(title: string, note: string) {
    Column({ space: 2 }) {
      Text(title).fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.palette.secondary);
      Text(note).fontSize(12).fontColor(this.palette.secondary);
    }.alignItems(HorizontalAlign.Start).width('100%').padding({ left: 14, right: 14, top: 12, bottom: 4 });
  }

  @Builder
  addRow(label: string, action: () => void) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.plus')).fontSize(17).fontColor([this.palette.text]).accessibilityLevel('no');
        Text(label).fontSize(15).fontColor(this.palette.text);
      }.width('100%').padding({ left: 14, right: 14 });
    }.width('100%').height(48).padding(0).backgroundColor(Color.Transparent).onClick(action);
  }

  @Builder
  entryRow(title: string, detail: string, edit: () => void, remove: () => void) {
    Row() {
      Button({ type: ButtonType.Normal }) {
        Column({ space: 2 }) {
          Text(title).fontSize(15).fontColor(this.palette.text)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          Text(detail).fontSize(12).fontColor(this.palette.secondary)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        }.alignItems(HorizontalAlign.Start).width('100%').padding({ left: 14, right: 8 });
      }.layoutWeight(1).constraintSize({ minHeight: 56 }).padding(0).backgroundColor(Color.Transparent)
        .accessibilityText('修改 ' + title).onClick(edit);
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.square_and_pencil')).fontSize(18).fontColor([this.palette.secondary]);
      }.width(44).height(44).backgroundColor(Color.Transparent).accessibilityText('修改 ' + title).onClick(edit);
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.trash')).fontSize(18).fontColor([this.palette.secondary]);
      }.width(44).height(44).backgroundColor(Color.Transparent).accessibilityText('删除 ' + title).onClick(remove);
    }.width('100%').padding({ right: 6 });
  }

  build() {
    Scroll() {
      Column({ space: 6 }) {
        this.heading('默认 UA', '没有单独设置的网站都使用它');
        Column() {
          ForEach(this.choices, (choice: UserAgentChoice) => {
            Button({ type: ButtonType.Normal }) {
              Row({ space: 8 }) {
                Text(choice.label).fontSize(15).fontColor(this.palette.text).layoutWeight(1);
                if (this.isDefault(choice)) {
                  SymbolGlyph($r('sys.symbol.checkmark')).fontSize(17).fontColor([this.palette.text])
                    .accessibilityLevel('no');
                }
              }.width('100%').padding({ left: 14, right: 14 });
            }.width('100%').height(48).padding(0).backgroundColor(Color.Transparent)
              .accessibilitySelected(this.isDefault(choice)).onClick(() => this.onSelect(choice));
          }, (choice: UserAgentChoice) => choice.profile + '\n' + choice.label + '\n' + choice.ua + '\n' +
            this.isDefault(choice));
        }.width('100%').backgroundColor(this.palette.surface).borderRadius(20).clip(true);

        this.heading('自定义 UA', '点一项即可修改');
        Column() {
          ForEach(this.customs, (item: CustomUserAgent) => {
            this.entryRow(item.title, item.ua, () => this.onEditCustom(item.ua), () => this.onRemoveCustom(item.ua));
          }, (item: CustomUserAgent) => item.title + '\n' + item.ua);
          this.addRow('添加自定义 UA', () => this.onEditCustom(''));
        }.width('100%').backgroundColor(this.palette.surface).borderRadius(20).clip(true);

        this.heading('网站 UA', '只对填写的域名生效，子域名分别添加');
        Column() {
          ForEach(this.bindings, (item: HostUserAgent) => {
            this.entryRow(item.host, this.labelFor(item), () => this.onEditSite(item.host),
              () => this.onRemoveSite(item.host));
          }, (item: HostUserAgent) => item.host + '\n' + this.labelFor(item));
          this.addRow('添加网站', () => this.onEditSite(''));
        }.width('100%').backgroundColor(this.palette.surface).borderRadius(20).clip(true);
      }.width('100%').constraintSize({ maxWidth: 820 }).padding({ left: 14, right: 14, bottom: 24 });
    }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(this.bottomInset);
  }
}
