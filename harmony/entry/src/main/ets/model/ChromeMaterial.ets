import { uiMaterial } from '@kit.ArkUI';

function createGlass(
  style: uiMaterial.ImmersiveStyle,
  materialColor?: string,
  colorInvert: boolean = true
): uiMaterial.ImmersiveMaterial | undefined {
  try {
    if (uiMaterial.isImmersiveMaterialSupported()) {
      if (materialColor) {
        return new uiMaterial.ImmersiveMaterial({
          style: style,
          materialColor: materialColor,
          colorInvert: colorInvert,
          applyShadow: true,
          interactive: true,
          lightEffect: { color: Color.White }
        });
      }
      return new uiMaterial.ImmersiveMaterial({
        style: style,
        colorInvert: colorInvert,
        applyShadow: true,
        interactive: true,
        lightEffect: { color: Color.White }
      });
    }
  } catch {
    return undefined;
  }
  return undefined;
}

const glass = createGlass(uiMaterial.ImmersiveStyle.ULTRA_THIN);
export const settingsGlass = glass;
export const navigationGlass = createGlass(uiMaterial.ImmersiveStyle.ULTRA_THIN);
const navigationGlassLight = createGlass(uiMaterial.ImmersiveStyle.ULTRA_THIN, undefined, true);
const navigationGlassDark = createGlass(uiMaterial.ImmersiveStyle.ULTRA_THIN, undefined, true);
export const nativeGlass = glass !== undefined;

export function navigationGlassFor(dark: boolean): uiMaterial.ImmersiveMaterial | undefined {
  return dark ? navigationGlassDark : navigationGlassLight;
}

export class GlassMaterial implements AttributeModifier<ToggleAttribute> {
  private dark: boolean;

  constructor(dark: boolean = false) {
    this.dark = dark;
  }

  applyNormalAttribute(instance: ToggleAttribute): void {
    const material = navigationGlassFor(this.dark) ?? navigationGlass;
    if (material) {
      instance.systemMaterial(material);
    }
  }
}

export class GlassCircleMaterial implements AttributeModifier<ButtonAttribute> {
  private dark: boolean;

  constructor(dark: boolean) {
    this.dark = dark;
  }

  applyNormalAttribute(instance: ButtonAttribute): void {
    if (glass) {
      instance.systemMaterial(glass);
    } else {
      instance.backgroundColor(this.dark ? '#B8121614' : '#DBFFFFFF');
      instance.backdropBlur(26);
      instance.border({ width: 1, color: this.dark ? '#2EFFFFFF' : '#14000000' });
    }
  }
}

const lightMenu = glass ? new uiMaterial.ImmersiveMaterial({
  style: uiMaterial.ImmersiveStyle.THIN, materialColor: '#70FFFFFF', lightEffect: {}
}) : undefined;
const darkMenu = glass ? new uiMaterial.ImmersiveMaterial({
  style: uiMaterial.ImmersiveStyle.THIN, materialColor: '#702A3A4C', lightEffect: {}
}) : undefined;

export function glassMenuOptions(dark: boolean, onDisappear: () => void): MenuOptions {
  return { systemMaterial: dark ? darkMenu : lightMenu, onDisappear: onDisappear };
}
