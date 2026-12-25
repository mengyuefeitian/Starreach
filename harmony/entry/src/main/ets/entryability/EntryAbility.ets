import BuildProfile from 'BuildProfile';
import { isWebAddress } from '../model/BrowserPolicy';
import { registerExtensionScheme } from '../model/extensions/SchemePlatform';
import { Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';

export default class EntryAbility extends UIAbility {
  private browserWindow?: window.Window;
  // 手势导航条和三键导航栏分属两种避让区域
  private indicatorHeight: number = 0;
  private navigationBarHeight: number = 0;
  private readonly onAvoidArea = (change: window.AvoidAreaOptions): void => {
    if (change.type === window.AvoidAreaType.TYPE_KEYBOARD) {
      AppStorage.setOrCreate('keyboardVisible', change.area.bottomRect.height > 0);
    } else if (change.type === window.AvoidAreaType.TYPE_SYSTEM) {
      AppStorage.setOrCreate('statusBarHeight', change.area.topRect.height);
      this.navigationBarHeight = change.area.bottomRect.height;
      this.publishBottomInset();
    } else if (change.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
      this.indicatorHeight = change.area.bottomRect.height;
      this.publishBottomInset();
    }
  };

  private publishBottomInset(): void {
    AppStorage.setOrCreate('navigationBarHeight', Math.max(this.indicatorHeight, this.navigationBarHeight));
  }

  onCreate(want: Want): void {
    if (BuildProfile.DEBUG) {
      registerExtensionScheme();
    }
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
      const system = this.browserWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      AppStorage.setOrCreate('statusBarHeight', system.topRect.height);
      this.navigationBarHeight = system.bottomRect.height;
      this.indicatorHeight =
        this.browserWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height;
      this.publishBottomInset();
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
