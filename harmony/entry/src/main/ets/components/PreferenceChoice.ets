@Component
export struct PreferenceChoice {
  @Prop label: string = '';
  @Prop detail: string = '';
  @Prop selected: boolean = false;
  @Prop grouped: boolean = false;
  @Prop icon?: Resource;
  @Prop surface: ResourceColor = '#F4F6FF';
  @Prop highlight: ResourceColor = '#D6DFFF';
  @Prop foreground: ResourceColor = '#171D33';
  @Prop secondary: ResourceColor = '#666F90';
  @Prop accent: ResourceColor = '#376BF0';
  onTap: () => void = () => {};

  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 9 }) {
        if (this.grouped && this.icon) {
          Stack() {
            SymbolGlyph(this.icon).fontSize(19).fontColor(['#254370']).accessibilityLevel('no');
          }.width(32).height(32).borderRadius(10).backgroundColor('#DDE7FC');
        }
        Column({ space: 3 }) {
          Text(this.label).width('100%').fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.foreground);
          if (this.detail && !this.grouped) {
            Text(this.detail).width('100%').fontSize(12).fontColor(this.secondary);
          }
        }.layoutWeight(1);
        if (this.grouped && this.detail) {
          Text(this.detail).fontSize(13).fontColor(this.secondary).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: '44%' });
        }
        if (this.grouped) {
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([this.secondary]).accessibilityLevel('no');
        }
        if (this.selected) {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.checkmark')).fontSize(16).fontColor([this.accent]).accessibilityLevel('no');
            Text('已选').fontSize(12).fontColor(this.foreground);
          };
        }
      }.width('100%').padding({ left: 12, right: 12 });
    }.width('100%').constraintSize({ minHeight: 52 }).padding(0).borderRadius(this.grouped ? 0 : 12)
      .backgroundColor(this.grouped ? Color.Transparent : this.selected ? this.highlight : this.surface)
      .accessibilitySelected(this.selected).onClick(this.onTap);
  }
}

