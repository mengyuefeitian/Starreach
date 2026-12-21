import { uiMaterial } from '@kit.ArkUI';

function createGlass(style: uiMaterial.ImmersiveStyle): uiMaterial.ImmersiveMaterial | undefined {
  try {
    if (uiMaterial.isImmersiveMaterialSupported()) {
      return new uiMaterial.ImmersiveMaterial({
        style: style,
        colorInvert: true,
        interactive: true,
        lightEffect: {}
      });
    }
  } catch {
    return undefined;
  }
  return undefined;
}

const glass = createGlass(uiMaterial.ImmersiveStyle.THIN);
export const settingsGlass = glass;
export const navigationGlass = createGlass(uiMaterial.ImmersiveStyle.ULTRA_THIN);
export const nativeGlass = glass !== undefined;

export class GlassMaterial implements AttributeModifier<ToggleAttribute> {
  applyNormalAttribute(instance: ToggleAttribute): void {
    if (navigationGlass) {
      instance.systemMaterial(navigationGlass);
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
