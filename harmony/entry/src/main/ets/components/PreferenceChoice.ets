@Component
export struct PreferenceChoice {
  @Prop label: string = '';
  @Prop subtitle: string = '';
  @Prop detail: string = '';
  @Prop selected: boolean = false;
  @Prop grouped: boolean = false;
  @Prop danger: boolean = false;
  @Prop dark: boolean = false;
  @Prop icon?: Resource;
  @Prop iconBg: ResourceColor = '';
  @Prop iconColor: ResourceColor = '';
  @Prop surface: ResourceColor = '#F4F6FF';
  @Prop highlight: ResourceColor = '#D6DFFF';
  @Prop foreground: ResourceColor = '#171D33';
  @Prop secondary: ResourceColor = '#666F90';
  @Prop accent: ResourceColor = '#376BF0';
  onTap: () => void = () => {};

  private resolvedIconBg(): ResourceColor {
    if (this.iconBg) {
      return this.iconBg;
    }
    if (this.danger) {
      return this.dark ? '#2EF43F5E' : '#18E11D48';
    }
    return this.dark ? '#26376BF0' : '#E3EBFF';
  }

  private resolvedIconColor(): ResourceColor {
    if (this.iconColor) {
      return this.iconColor;
    }
    if (this.danger) {
      return this.dark ? '#FF8FA3' : '#D93055';
    }
    return this.dark ? '#9BB8FF' : '#2E5AD1';
  }

  private resolvedLabelColor(): ResourceColor {
    if (this.danger) {
      return this.dark ? '#FF8FA3' : '#D93055';
    }
    return this.foreground;
  }

  build() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Row({ space: 12 }) {
        if (this.grouped && this.icon) {
          Stack() {
            SymbolGlyph(this.icon)
              .fontSize(18)
              .fontColor([this.resolvedIconColor()])
              .renderingStrategy(SymbolRenderingStrategy.SINGLE)
              .accessibilityLevel('no');
          }
          .width(34)
          .height(34)
          .borderRadius(10)
          .backgroundColor(this.resolvedIconBg())
          .flexShrink(0);
        }
        Column({ space: 2 }) {
          Text(this.label)
            .width('100%')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.resolvedLabelColor())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
          if (this.subtitle && this.grouped) {
            Text(this.subtitle)
              .width('100%')
              .fontSize(12)
              .fontColor(this.secondary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
          } else if (this.detail && !this.grouped) {
            Text(this.detail)
              .width('100%')
              .fontSize(12)
              .fontColor(this.secondary);
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start);

        if (this.grouped && this.detail) {
          Text(this.detail)
            .fontSize(13)
            .fontColor(this.secondary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: '42%' });
        }
        if (this.grouped && !this.danger) {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(14)
            .fontColor([this.secondary])
            .opacity(0.7)
            .accessibilityLevel('no');
        }
        if (this.selected) {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.checkmark'))
              .fontSize(16)
              .fontColor([this.accent])
              .accessibilityLevel('no');
            Text('已选').fontSize(12).fontColor(this.foreground);
          };
        }
      }.width('100%').padding({ left: 14, right: 14, top: 8, bottom: 8 });
    }
    .width('100%')
    .constraintSize({ minHeight: this.grouped ? 56 : 52 })
    .padding(0)
    .borderRadius(this.grouped ? 0 : 12)
    .backgroundColor(this.grouped ? Color.Transparent : this.selected ? this.highlight : this.surface)
    .accessibilitySelected(this.selected)
    .onClick(this.onTap);
  }
}
