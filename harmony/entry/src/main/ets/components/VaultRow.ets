// 密码页里的一行：样式与设置页的分组行一致（圆角图标 + 标题/说明 + 右侧操作）。
import { Palette } from '../model/Theme';

export type VaultTrailing = 'none' | 'on' | 'off' | 'delete' | 'action';

@Component
export struct VaultRow {
  @Prop title: string = '';
  // 跟在标题后面、始终完整显示的标记；标题放不下时只截断标题
  @Prop titleMark: string = '';
  @Prop detail: string = '';
  @Prop dark: boolean = false;
  @Prop palette: Palette;
  // 图标二选一：应用图片，或带底色的系统符号
  @Prop image?: Resource;
  @Prop symbol?: Resource;
  // 网站自己的图标（缓存文件地址），有就替换掉系统符号
  @Prop siteIcon: string = '';
  @Prop tint: string = '#376BF0';
  @Prop trailing: VaultTrailing = 'none';
  @Prop actionLabel: string = '';
  @Prop actionEnabled: boolean = true;
  @Prop divided: boolean = false;
  @Prop danger: boolean = false;
  onTap: () => void = () => {};
  onTrailing: () => void = () => {};

  build() {
    Column() {
      if (this.divided) {
        Divider().strokeWidth(0.5).color(this.dark ? '#1AFFFFFF' : '#14172A5E').margin({ left: 60, right: 14 });
      }
      Row({ space: 12 }) {
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: 12 }) {
            if (this.image) {
              Image(this.image).width(34).height(34).borderRadius(10).flexShrink(0).accessibilityLevel('no');
            } else if (this.siteIcon) {
              Stack() {
                Image(this.siteIcon).width(22).height(22).borderRadius(4).objectFit(ImageFit.Contain)
                  .accessibilityLevel('no');
              }.width(34).height(34).borderRadius(10).backgroundColor(this.tintBackground()).flexShrink(0);
            } else if (this.symbol) {
              Stack() {
                SymbolGlyph(this.symbol).fontSize(18).fontColor([this.tint])
                  .renderingStrategy(SymbolRenderingStrategy.SINGLE).accessibilityLevel('no');
              }.width(34).height(34).borderRadius(10).backgroundColor(this.tintBackground()).flexShrink(0);
            }
            Column({ space: 2 }) {
              if (this.titleMark) {
                Row() {
                  Text(this.title).flexShrink(1).fontSize(15).fontWeight(FontWeight.Medium)
                    .fontColor(this.danger ? this.tint : this.palette.text)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    .wordBreak(WordBreak.BREAK_ALL);
                  Text(this.titleMark).flexShrink(0).fontSize(15).fontWeight(FontWeight.Medium)
                    .fontColor(this.danger ? this.tint : this.palette.text).maxLines(1);
                }.width('100%');
              } else {
                Text(this.title).width('100%').fontSize(15).fontWeight(FontWeight.Medium)
                  .fontColor(this.danger ? this.tint : this.palette.text)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
              }
              if (this.detail) {
                Text(this.detail).width('100%').fontSize(12).lineHeight(17).fontColor(this.palette.secondary)
                  .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
              }
            }.layoutWeight(1).alignItems(HorizontalAlign.Start);
          }.width('100%').padding({ top: 8, bottom: 8 });
        }
        .layoutWeight(1).constraintSize({ minHeight: 56 }).padding(0).borderRadius(0)
        .backgroundColor(Color.Transparent)
        .accessibilitySelected(this.trailing === 'on')
        .onClick(() => this.onTap());

        if (this.trailing === 'on' || this.trailing === 'off') {
          SymbolGlyph(this.trailing === 'on' ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
            .fontSize(22).fontColor([this.trailing === 'on' ? this.palette.accent : this.palette.secondary])
            .opacity(this.trailing === 'on' ? 1 : 0.45)
            .onClick(() => this.onTap()).accessibilityLevel('no');
        } else if (this.trailing === 'delete') {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.trash')).fontSize(17).fontColor([this.palette.secondary]);
          }.width(36).height(36).backgroundColor(Color.Transparent).accessibilityText('删除 ' + this.title)
          .onClick(() => this.onTrailing());
        } else if (this.trailing === 'action') {
          Button(this.actionLabel).height(30).fontSize(13).fontColor(this.palette.accent)
            .backgroundColor(this.dark ? '#26376BF0' : '#E3EBFF').padding({ left: 14, right: 14 })
            .enabled(this.actionEnabled).onClick(() => this.onTrailing());
        }
      }.width('100%').padding({ left: 14, right: 14 });
    }.width('100%');
  }

  // 底色取图标色的低透明度版本，与设置页一致
  private tintBackground(): string {
    return (this.dark ? '#29' : '#18') + this.tint.substring(1);
  }
}
