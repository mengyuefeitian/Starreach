@Component
export struct PermissionFilterChip {
  @Prop label: string = '';
  @Prop selected: boolean = false;
  @Prop foreground: ResourceColor = Color.Black;
  @Prop highlight: ResourceColor = Color.Transparent;
  onTap: () => void = () => {};

  build() {
    Button(this.label, { type: ButtonType.Normal })
      .fontSize(14).height(44).layoutWeight(1).borderRadius(10).padding({ left: 4, right: 4 })
      .fontColor(this.foreground).backgroundColor(this.selected ? this.highlight : Color.Transparent)
      .accessibilitySelected(this.selected).onClick(this.onTap);
  }
}
