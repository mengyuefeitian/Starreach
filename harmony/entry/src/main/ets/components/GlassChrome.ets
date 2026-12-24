import { GlassMaterial, navigationGlass } from '../model/ChromeMaterial';
import { lightIconFilter } from '../model/Theme';

const material = new GlassMaterial();

@Component
export struct GlassSurface {
  @Prop dark: boolean = false;
  @Prop radius: number = 29;
  @BuilderParam content: () => void = this.emptyContent;
  @State private active: boolean = false;

  @Builder
  emptyContent() {}

  build() {
    Toggle({ type: ToggleType.Button, isOn: $$this.active }) {
      this.content();
    }
      .width('100%').height('100%').padding(0)
      .selectedColor(Color.Transparent)
      .backgroundColor(navigationGlass ? Color.Transparent : this.dark ? '#99182238' : '#CCF5F7FF')
      .backdropBlur(navigationGlass ? 0 : 32)
      .border(navigationGlass ? { width: 0, color: Color.Transparent } : {
        width: 0.75,
        color: this.dark ? '#38FFFFFF' : '#80FFFFFF'
      })
      .shadow(navigationGlass ? { radius: 0, color: Color.Transparent, offsetX: 0, offsetY: 0 } : {
        radius: this.dark ? 28 : 22,
        color: this.dark ? '#66050A18' : '#24172A5E',
        offsetX: 0,
        offsetY: 8
      })
      .borderRadius(this.radius)
      .attributeModifier(new GlassMaterial(this.dark))
      .focusable(false)
      .accessibilityLevel('no')
      .onChange(() => { this.active = false; });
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
    Toggle({ type: ToggleType.Button, isOn: $$this.active }) {
      this.content();
    }.width('100%').height('100%').padding(0)
      .selectedColor(Color.Transparent)
      .backgroundColor(navigationGlass ? Color.Transparent : this.dark ? '#BF12161A' : '#C2FFFFFF')
      .backdropBlur(navigationGlass ? 0 : 26)
      .border(navigationGlass ? { width: 0, color: Color.Transparent } : {
        width: 1,
        color: this.dark ? '#2EFFFFFF' : '#66FFFFFF'
      })
      .shadow(navigationGlass ? { radius: 0, color: Color.Transparent, offsetX: 0, offsetY: 0 } : {
        radius: this.dark ? 24 : 18,
        color: this.dark ? '#55050A18' : '#1E172A5E',
        offsetX: 0,
        offsetY: 6
      })
      .borderRadius(29)
      .attributeModifier(material)
      .focusable(false)
      .accessibilityLevel('no')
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

// 圆形光感按钮：系统材质只在 Toggle(Button) 这类组件上生效，挂在普通 Button 上是空操作。
@Component
export struct GlassAction {
  @Prop dark: boolean = false;
  @Prop label: string = '';
  @Prop icon: Resource = $r('app.media.ic_plus');
  @Prop symbol?: Resource;
  // 非空时显示“方框 + 数字”（标签页数量）
  @Prop badge: string = '';
  onTap: () => void = () => {};
  @State private active: boolean = false;
  @State private pressed: boolean = false;

  build() {
    Toggle({ type: ToggleType.Button, isOn: $$this.active }) {
      if (this.badge) {
        Stack() {
          SymbolGlyph($r('sys.symbol.square')).fontSize(24).fontColor([$r('sys.color.icon_primary')])
            .renderingStrategy(SymbolRenderingStrategy.SINGLE).accessibilityLevel('no');
          Text(this.badge).fontSize(this.badge.length > 2 ? 7 : 10).fontWeight(FontWeight.Bold)
            .fontColor($r('sys.color.font_primary')).accessibilityLevel('no');
        }
      } else if (this.symbol) {
        SymbolGlyph(this.symbol).fontSize(22).fontColor([$r('sys.color.icon_primary')])
          .renderingStrategy(SymbolRenderingStrategy.SINGLE).accessibilityLevel('no');
      } else {
        Image(this.icon).width(22).height(22).colorFilter(this.dark ? lightIconFilter : undefined)
          .accessibilityLevel('no');
      }
    }
      .width(48).height(48).padding(0)
      .selectedColor(Color.Transparent)
      .backgroundColor(navigationGlass ? Color.Transparent : this.dark ? '#B8121614' : '#DBFFFFFF')
      .backdropBlur(navigationGlass ? 0 : 26)
      .border(navigationGlass ? { width: 0, color: Color.Transparent } :
        { width: 1, color: this.dark ? '#2EFFFFFF' : '#14000000' })
      // 必须写在 border 之后：不带 radius 的 border 会把圆角重置成主题默认值（方圆形）。
      .borderRadius(24)
      .attributeModifier(new GlassMaterial(this.dark))
      .animation({ duration: 120, curve: Curve.EaseOut })
      .scale({ x: this.pressed ? 0.94 : 1, y: this.pressed ? 0.94 : 1 })
      .accessibilityText(this.label)
      .accessibilityRole(AccessibilityRoleType.BUTTON)
      .onChange(() => { this.active = false; })
      .onTouch(event => { this.pressed = event.type === TouchType.Down ||
        (this.pressed && event.type === TouchType.Move); })
      .onClick(() => this.onTap());
  }
}
