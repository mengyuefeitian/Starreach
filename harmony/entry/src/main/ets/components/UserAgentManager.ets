import { CustomUserAgent, HostUserAgent } from '../model/BrowserCompatibility';
import { Palette } from '../model/Theme';
import { UserAgentChoice } from './HostUserAgentEditor';
import { VaultRow } from './VaultRow';

/** “浏览器 UA”页的两张列表卡片，样式与密码页的“本机已保存”一致。 */
@Component
export struct UserAgentManager {
  @Prop palette: Palette;
  @Prop dark: boolean = false;
  @Prop choices: UserAgentChoice[] = [];
  @Prop customs: CustomUserAgent[] = [];
  @Prop bindings: HostUserAgent[] = [];
  // 与 bindings 一一对应，空串表示还没有图标
  @Prop icons: string[] = [];
  // 参数为空串表示新增
  onEditCustom: (ua: string) => void = () => {};
  onRemoveCustom: (ua: string) => void = () => {};
  onEditSite: (host: string) => void = () => {};
  onRemoveSite: (host: string) => void = () => {};

  private labelFor(item: HostUserAgent): string {
    return this.choices.find(choice => choice.profile === item.profile &&
      (item.profile !== 'custom' || choice.ua === item.ua))?.label ?? '自定义 UA';
  }

  private cardBorder(): string {
    return this.dark ? '#1EFFFFFF' : '#10172A5E';
  }

  @Builder
  private header(title: string, note: string, label: string, add: () => void) {
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text(title).fontSize(13).fontColor(this.palette.secondary);
        Text(note).fontSize(11).fontColor(this.palette.secondary).opacity(0.8);
      }.layoutWeight(1).alignItems(HorizontalAlign.Start);
      Button('添加').height(30).fontSize(13).fontColor(this.palette.accent)
        .backgroundColor(this.dark ? '#26376BF0' : '#E3EBFF').padding({ left: 14, right: 14 })
        .accessibilityText(label).onClick(add);
    }.width('100%').padding({ left: 14, right: 14, top: 10, bottom: 4 });
  }

  build() {
    Column({ space: 12 }) {
      Column() {
        this.header('自定义 UA', '点一项修改', '添加自定义 UA', () => this.onEditCustom(''));
        if (this.customs.length === 0) {
          Text('还没有自定义 UA').fontSize(13).fontColor(this.palette.secondary).padding(20);
        }
        ForEach(this.customs, (item: CustomUserAgent, index: number) => {
          VaultRow({
            title: item.title, detail: item.ua, dark: this.dark, palette: this.palette, divided: index > 0,
            symbol: $r('sys.symbol.code'), tint: this.dark ? '#CBD5E1' : '#475569',
            trailing: 'delete', onTap: () => this.onEditCustom(item.ua),
            onTrailing: () => this.onRemoveCustom(item.ua)
          });
        }, (item: CustomUserAgent, index: number) => item.title + '\n' + item.ua + '\n' + this.dark + (index === 0));
      }.width('100%').borderRadius(20).backgroundColor(this.palette.surface).clip(true)
      .border({ width: 0.5, color: this.cardBorder() });

      Column() {
        this.header('网站 UA', '子域名分别添加', '添加网站 UA', () => this.onEditSite(''));
        if (this.bindings.length === 0) {
          Text('还没有单独设置的网站').fontSize(13).fontColor(this.palette.secondary).padding(20);
        }
        ForEach(this.bindings, (item: HostUserAgent, index: number) => {
          VaultRow({
            title: item.host, detail: this.labelFor(item), dark: this.dark, palette: this.palette, divided: index > 0,
            symbol: $r('sys.symbol.worldclock'), tint: this.dark ? '#9BB8FF' : '#2E5AD1', siteIcon: this.icons[index],
            trailing: 'delete', onTap: () => this.onEditSite(item.host),
            onTrailing: () => this.onRemoveSite(item.host)
          });
        }, (item: HostUserAgent, index: number) => item.host + '\n' + this.labelFor(item) + this.icons[index] + this.dark + (index === 0));
      }.width('100%').borderRadius(20).backgroundColor(this.palette.surface).clip(true)
      .border({ width: 0.5, color: this.cardBorder() });
    }.width('100%');
  }
}
