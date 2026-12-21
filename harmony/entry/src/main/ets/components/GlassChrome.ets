import { GlassCircleMaterial, GlassMaterial, nativeGlass, navigationGlass } from '../model/ChromeMaterial';

const material = new GlassMaterial();

@Component
export struct GlassSurface {
  @Prop dark: boolean = false;
  @Prop radius: number = 29;

  build() {
    Toggle({ type: ToggleType.Button, isOn: false })
      .width('100%').height('100%').padding(0).borderRadius(this.radius)
      .selectedColor(Color.Transparent)
      .backgroundColor(navigationGlass ? Color.Transparent : this.dark ? '#73121614' : '#B8FFFFFF')
      .backdropBlur(navigationGlass ? 0 : 26)
      .border({ width: navigationGlass ? 0 : 1, color: this.dark ? '#2EFFFFFF' : '#14000000' })
      .attributeModifier(material).focusable(false)
      .hitTestBehavior(HitTestMode.None).accessibilityLevel('no-hide-descendants');
  }
}

@Component
export struct GlassToolbar {
  @Prop dark: boolean = false;
  @BuilderParam content: () => void = this.emptyContent;
  @State private active: boolean = false;

  @Builder
  emptyContent() {}

  build() {
    Toggle({ type: ToggleType.Button, isOn: this.active }) {
      this.content();
    }.width('100%').height('100%').padding(0).borderRadius(29)
      .selectedColor(Color.Transparent)
      .backgroundColor(navigationGlass ? Color.Transparent : this.dark ? '#BF12161A' : '#C2FFFFFF')
      .backdropBlur(navigationGlass ? 0 : 26)
      .border({ width: navigationGlass ? 0 : 1, color: this.dark ? '#2EFFFFFF' : '#14000000' })
      .attributeModifier(material).focusable(false).accessibilityLevel('no')
      .onChange(() => { this.active = false; });
  }
}

@Component
export struct GlassSymbol {
  @Prop symbol: Resource = $r('sys.symbol.plus');
  @Prop glyphSize: number = 22;

  build() {
    SymbolGlyph(this.symbol).fontSize(this.glyphSize).fontColor([$r('sys.color.icon_primary')])
      .renderingStrategy(SymbolRenderingStrategy.SINGLE).accessibilityLevel('no');
  }
}

@Component
export struct GlassAction {
  @Prop dark: boolean = false;
  @Prop label: string = '';
  @Prop icon: Resource = $r('app.media.ic_plus');
  @Prop symbol?: Resource;
  onTap: () => void = () => {};
  @State private pressed: boolean = false;

  build() {
    Button({ type: ButtonType.Circle, stateEffect: !nativeGlass, buttonStyle: ButtonStyleMode.NORMAL }) {
      if (this.symbol) {
        SymbolGlyph(this.symbol).fontSize(22).fontColor([$r('sys.color.icon_primary')])
          .renderingStrategy(SymbolRenderingStrategy.SINGLE).accessibilityLevel('no');
      } else {
        Image(this.icon).width(22).height(22).accessibilityLevel('no');
      }
    }.width(48).height(48).padding(0)
      .attributeModifier(new GlassCircleMaterial(this.dark))
      .animation({ duration: 120, curve: Curve.EaseOut })
      .scale({ x: this.pressed ? 0.94 : 1, y: this.pressed ? 0.94 : 1 })
      .accessibilityText(this.label)
      .onTouch(event => { this.pressed = event.type === TouchType.Down ||
        (this.pressed && event.type === TouchType.Move); })
      .onClick(() => this.onTap());
  }
}
