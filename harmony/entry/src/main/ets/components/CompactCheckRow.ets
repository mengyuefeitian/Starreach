@Component
export struct CompactCheckRow {
  @Prop label: string = '';
  @Prop detail: string = '';
  @Prop checked: boolean = false;
  @Prop disabled: boolean = false;
  @Prop foreground: ResourceColor = '#171D33';
  @Prop secondary: ResourceColor = '#535D80';
  @Prop accent: ResourceColor = '#376BF0';
  onCheckedChange: (checked: boolean) => void = () => {};

  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        Checkbox({ name: this.label }).select(this.checked)
          .shape(CheckBoxShape.ROUNDED_SQUARE).width(20).height(20)
          .selectedColor(this.accent).unselectedColor(this.secondary)
          .focusable(false).hitTestBehavior(HitTestMode.None).accessibilityLevel('no');
        Column({ space: 4 }) {
          Text(this.label).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.foreground).width('100%');
          if (this.detail) {
            Text(this.detail).fontSize(13).fontColor(this.secondary).width('100%');
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start);
      }.width('100%').padding({ left: 14, right: 14, top: 10, bottom: 10 });
    }.width('100%').constraintSize({ minHeight: 48 }).padding(0)
      .backgroundColor(Color.Transparent).enabled(!this.disabled)
      .accessibilityText(this.detail ? this.label + '，' + this.detail : this.label)
      .accessibilitySelected(this.checked)
      .onClick(() => this.onCheckedChange(!this.checked));
  }
}
