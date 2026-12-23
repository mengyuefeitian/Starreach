import { isWebAddress } from '../model/BrowserPolicy';
import { Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';

export default class EntryAbility extends UIAbility {
  private browserWindow?: window.Window;
  private readonly onAvoidArea = (change: window.AvoidAreaOptions): void => {
    if (change.type === window.AvoidAreaType.TYPE_KEYBOARD) {
      AppStorage.setOrCreate('keyboardVisible', change.area.bottomRect.height > 0);
    } else if (change.type === window.AvoidAreaType.TYPE_SYSTEM) {
      AppStorage.setOrCreate('statusBarHeight', change.area.topRect.height);
    } else if (change.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
      AppStorage.setOrCreate('navigationBarHeight', change.area.bottomRect.height);
    }
  };

  onCreate(want: Want): void {
    this.acceptBrowserLink(want);
  }

  onNewWant(want: Want): void {
    this.acceptBrowserLink(want);
  }

  private acceptBrowserLink(want: Want): void {
    const address = want.uri ?? '';
    if (want.action === 'ohos.want.action.viewData' && isWebAddress(address)) {
      AppStorage.setOrCreate('pendingBrowserLink', address);
    }
  }

  onForeground(): void {
    AppStorage.setOrCreate('browserForegroundTick', (AppStorage.get<number>('browserForegroundTick') ?? 0) + 1);
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    this.onConfigurationUpdate(this.context.config);
    AppStorage.setOrCreate('keyboardVisible', false);
    try {
      this.browserWindow = stage.getMainWindowSync();
      this.browserWindow.on('avoidAreaChange', this.onAvoidArea);
      AppStorage.setOrCreate('statusBarHeight',
        this.browserWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect.height);
      AppStorage.setOrCreate('navigationBarHeight',
        this.browserWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height);
    } catch {
      // The reserved top area keeps webpage controls reachable without the keyboard callback.
    }
    stage.loadContent('pages/Index');
  }

  onBackground(): void {
    AppStorage.setOrCreate('browserPreviewTick', Date.now());
  }

  onWindowStageDestroy(): void {
    try {
      this.browserWindow?.off('avoidAreaChange', this.onAvoidArea);
    } catch {
      // The window may already be gone.
    }
    this.browserWindow = undefined;
  }

  onConfigurationUpdate(configuration: Configuration): void {
    AppStorage.setOrCreate('systemDark', configuration.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
  }
}
