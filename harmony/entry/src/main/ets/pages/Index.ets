import { authentication } from '@kit.AccountKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { authorized } from '../model/BrowserPolicy';
import { dark, light, Palette } from '../model/Theme';
import { BrowserData } from '../model/BrowserData';
import { CompactCheckRow } from '../components/CompactCheckRow';
import { Browser } from '../components/Browser';

const CONSENT_KEY = 'legal_agreement_revision';
const CONSENT_REVISION = '1';
const LOGIN_KEY = 'huawei_login';
const PROFILE_KEY = 'huawei_profile';
const OPEN_ID_PREFIX = 'openid:';

@Entry
@Component
struct Index {
  @StorageProp('systemDark') private systemDark: boolean = false;
  @State private restoring: boolean = true;
  @State private signedIn: boolean = false;
  @State private pending: boolean = false;
  @State private agreed: boolean = false;
  @State private consentStored: boolean = false;
  @State private privacyOpened: boolean = false;
  @State private agreementOpened: boolean = false;
  @State private legalTitle: string = '';
  @State private legalParagraphs: string[] = [];
  @State private consentBusy: boolean = false;
  @State private message: string = '';
  @State private accountName: string = '';
  @State private accountAvatar: string = '';
  @State private profilePending: boolean = false;
  private accountOpenId: string = '';
  private profileGeneration: number = 0;
  private local?: BrowserData;
  private browserBack?: () => boolean;

  onBackPress(): boolean {
    if (this.legalTitle) {
      this.legalTitle = '';
      return true;
    }
    return this.browserBack?.() ?? false;
  }

  aboutToAppear(): void {
    void this.restoreLogin();
  }

  private async restoreLogin(): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext();
      if (!context) {
        return;
      }
      this.local = new BrowserData(context);
      this.consentStored = this.local.read(CONSENT_KEY, '') === CONSENT_REVISION;
      if (!this.consentStored) {
        return;
      }
      this.privacyOpened = true;
      this.agreementOpened = true;
      const saved = this.local.read(LOGIN_KEY, '');
      if (saved.startsWith(OPEN_ID_PREFIX)) {
        const id = saved.slice(OPEN_ID_PREFIX.length);
        const result = await new authentication.HuaweiIDProvider().getHuaweiIDState({
          idType: authentication.IdType.OPEN_ID,
          idValue: id
        });
        this.signedIn = result.state === authentication.State.AUTHORIZED;
        if (this.signedIn) {
          this.accountOpenId = id;
          this.restoreProfile(id);
          if (!this.accountName || !this.accountAvatar) {
            void this.requestProfile(false);
          }
        } else {
          await this.local.write(LOGIN_KEY, '');
        }
      } else if (saved === 'authorized') {
        await this.signIn(false);
      }
    } catch {
      this.message = '暂时无法恢复华为账号登录，请重新尝试。';
    } finally {
      this.restoring = false;
    }
  }

  private openLegal(privacy: boolean): void {
    try {
      const resources = this.getUIContext().getHostContext()?.resourceManager;
      if (!resources) {
        return;
      }
      const bytes = resources.getRawFileContentSync(privacy ? 'privacy-policy.md' : 'user-agreement.md');
      const content = util.TextDecoder.create('utf-8').decodeToString(bytes).trim();
      if (!content) {
        throw new Error('Empty legal document');
      }
      this.legalParagraphs = content.split(/\r?\n/).slice(1).filter(line => line.trim().length > 0 && !/^\|\s*-/.test(line))
        .map(line => line.replace(/\*\*/g, '').replace(/\[([^\]]+)\]\([^)]+\)/g, '$1').replace(/\x60/g, '')
          .replace(/^\|\s*|\s*\|$/g, '').replace(/\s*\|\s*/g, ' · '));
      this.legalTitle = privacy ? '隐私政策' : '用户协议';
      if (privacy) {
        this.privacyOpened = true;
      } else {
        this.agreementOpened = true;
      }
    } catch {
      this.message = '暂时无法读取协议，请重试。';
    }
  }

  private async consentAndSignIn(): Promise<void> {
    if (!this.agreed || !this.privacyOpened || !this.agreementOpened || this.consentBusy || this.pending || !this.local) {
      return;
    }
    this.consentBusy = true;
    try {
      if (!this.consentStored) {
        await this.local.write(CONSENT_KEY, CONSENT_REVISION);
        this.consentStored = true;
      }
      await this.signIn();
    } catch {
      this.message = '无法保存协议同意记录，请重试。';
    } finally {
      this.consentBusy = false;
    }
  }

  private async signIn(interactive: boolean = true): Promise<void> {
    if (this.pending || !this.consentStored || (interactive && !this.agreed)) {
      return;
    }
    this.pending = true;
    this.message = '';
    try {
      const request = new authentication.HuaweiIDProvider().createLoginWithHuaweiIDRequest();
      request.forceLogin = interactive;
      const state = util.generateRandomUUID();
      request.state = state;
      const controller = new authentication.AuthenticationController(this.getUIContext().getHostContext());
      const result = await controller.executeRequest(request) as authentication.LoginWithHuaweiIDResponse;
      if (authorized(state, result.state, result.data?.authorizationCode)) {
        const openId = result.data?.openID;
        this.accountOpenId = openId ?? '';
        this.signedIn = true;
        if (openId) {
          this.restoreProfile(openId);
          if (!this.accountName || !this.accountAvatar) {
            void this.requestProfile(false);
          }
        }
        try {
          await this.local?.write(LOGIN_KEY, openId ? OPEN_ID_PREFIX + openId : 'authorized');
        } catch {
          this.getUIContext().getPromptAction().showToast({ message: '登录成功，但无法保存登录状态。' });
        }
      } else if (interactive) {
        this.message = '授权结果无法确认，请重新登录。';
      }
    } catch (error) {
      if (!interactive) {
        return;
      }
      const code = (error as BusinessError).code;
      if (code === authentication.AuthenticationErrorCode.USER_CANCELED) {
        this.message = '登录已取消，可以重新发起授权。';
      } else if (code === authentication.AuthenticationErrorCode.NETWORK_ERROR) {
        this.message = '网络不可用，请检查网络后重试。';
      } else if (code === authentication.AuthenticationErrorCode.APP_NOT_AUTHORIZED ||
        code === authentication.AuthenticationErrorCode.PARAMETER_INVALID) {
        this.message = '华为账号登录配置无效，请联系应用维护者。';
      } else {
        this.message = '无法完成华为账号登录，请重试。' + (code ? '（' + code + '）' : '');
      }
    } finally {
      this.pending = false;
    }
  }

  private applyProfile(name: string, avatar: string): void {
    this.accountName = name.trim().slice(0, 80);
    this.accountAvatar = /^https:\/\/[^\s]+$/i.test(avatar) ? avatar : '';
  }

  private restoreProfile(owner: string): void {
    try {
      const saved = JSON.parse(this.local?.read(PROFILE_KEY, '[]') ?? '[]') as string[];
      if (saved[0] === owner && typeof saved[1] === 'string' && typeof saved[2] === 'string') {
        this.applyProfile(saved[1], saved[2]);
      }
    } catch {
      // An unreadable local profile can be obtained again through Account Kit.
    }
  }

  private async requestProfile(interactive: boolean): Promise<void> {
    const owner = this.accountOpenId;
    if (!this.signedIn || this.profilePending) {
      return;
    }
    if (!owner) {
      if (interactive) {
        this.getUIContext().getPromptAction().showToast({ message: '请重新登录华为账号后再授权资料。' });
      }
      return;
    }
    const generation = ++this.profileGeneration;
    this.profilePending = true;
    try {
      const state = util.generateRandomUUID();
      const request = new authentication.HuaweiIDProvider().createAuthorizationWithHuaweiIDRequest();
      request.scopes = ['profile', 'openid'];
      request.state = state;
      request.forceAuthorization = interactive;
      const controller = new authentication.AuthenticationController(this.getUIContext().getHostContext());
      const result = await controller.executeRequest(request) as authentication.AuthorizationWithHuaweiIDResponse;
      if (generation !== this.profileGeneration || !this.signedIn || this.accountOpenId !== owner ||
        result.state !== state || result.data?.openID !== owner) {
        return;
      }
      if (result.data.nickName || result.data.avatarUri) {
        this.applyProfile(result.data.nickName ?? '', result.data.avatarUri ?? '');
        await this.local?.write(PROFILE_KEY, JSON.stringify([owner, this.accountName, this.accountAvatar]));
      } else if (interactive) {
        this.getUIContext().getPromptAction().showToast({ message: '华为账号未返回头像或昵称。' });
      }
    } catch {
      if (interactive && generation === this.profileGeneration && this.signedIn) {
        this.getUIContext().getPromptAction().showToast({ message: '暂未获取账号资料，可稍后再试。' });
      }
    } finally {
      if (generation === this.profileGeneration) {
        this.profilePending = false;
      }
    }
  }

  private async signOut(): Promise<void> {
    this.profileGeneration++;
    this.profilePending = false;
    try {
      await this.local?.write(LOGIN_KEY, '');
      this.accountOpenId = '';
      this.accountName = '';
      this.accountAvatar = '';
      this.signedIn = false;
      this.agreed = false;
      this.message = '';
      await this.local?.write(PROFILE_KEY, '');
    } catch {
      this.getUIContext().getPromptAction().showToast({ message: '无法清除登录记录，请重试。' });
    }
  }

  private loginPalette(): Palette {
    return this.systemDark ? dark : light;
  }

  build() {
    if (this.legalTitle) {
      Column() {
        Row({ space: 12 }) {
          Button('返回').height(44).backgroundColor(Color.Transparent).fontColor(this.loginPalette().accent)
            .onClick(() => { this.legalTitle = ''; });
          Text(this.legalTitle).fontSize(24).fontWeight(FontWeight.Bold).fontColor(this.loginPalette().text);
        }.width('100%').constraintSize({ maxWidth: 800 }).padding({ top: 12, left: 16, right: 16 });
        Scroll() {
          Column({ space: 11 }) {
            ForEach(this.legalParagraphs, (line: string) => {
              Text(line.replace(/^#+ /, '')).width('100%').fontSize(line.startsWith('#') ? 19 : 15)
                .fontWeight(line.startsWith('#') ? FontWeight.Bold : FontWeight.Normal)
                .lineHeight(line.startsWith('#') ? 29 : 24).fontColor(this.loginPalette().text);
            });
          }.width('100%').padding({ left: 22, right: 22, top: 10, bottom: 26 });
        }.width('100%').constraintSize({ maxWidth: 800 }).layoutWeight(1).align(Alignment.Top);
      }.width('100%').height('100%').backgroundColor(this.loginPalette().background);
    } else if (this.signedIn && this.consentStored) {
      Browser({ accountName: this.accountName, accountAvatar: this.accountAvatar, profilePending: this.profilePending,
        onRequestProfile: () => { void this.requestProfile(true); }, registerBack: handler => { this.browserBack = handler; }, onSignOut: () => { void this.signOut(); } });
    } else if (this.restoring) {
      Column() {
        Image($r('app.media.app_icon')).width(72).height(72).borderRadius(16).accessibilityText('星域');
      }.width('100%').height('100%').justifyContent(FlexAlign.Center).backgroundColor($r('app.color.start_background'));
    } else {
      Scroll() {
        Column({ space: 22 }) {
          Stack({ alignContent: Alignment.BottomStart }) {
            Image($r('app.media.wallpaper')).width('100%').height('100%').objectFit(ImageFit.Cover)
              .accessibilityLevel('no');
            Image($r('app.media.home_brand')).width(76).height(64).objectFit(ImageFit.Contain)
              .margin({ left: 16, bottom: 14 }).accessibilityLevel('no');
          }.width('100%').height(144).borderRadius(20).clip(true);
          Column({ space: 8 }) {
            Text('登录星域').fontSize(30).fontWeight(FontWeight.Bold).fontColor(this.loginPalette().text);
            Text('使用华为账号登录，继续浏览网页。').fontSize(15).fontColor(this.loginPalette().secondary);
          }.width('100%').alignItems(HorizontalAlign.Start);
          Column({ space: 12 }) {
            Row({ space: 10 }) {
              Button('隐私政策').height(44).backgroundColor(this.loginPalette().surface).fontColor(this.loginPalette().accent)
                .onClick(() => this.openLegal(true));
              Button('用户协议').height(44).backgroundColor(this.loginPalette().surface).fontColor(this.loginPalette().accent)
                .onClick(() => this.openLegal(false));
            }.width('100%');
            CompactCheckRow({ label: '我已阅读并同意隐私政策和用户协议',
              detail: '打开两份协议后，可手动勾选同意。',
              checked: this.agreed, disabled: this.pending || this.consentBusy || !this.privacyOpened || !this.agreementOpened,
              foreground: this.loginPalette().text,
              secondary: this.loginPalette().secondary, accent: this.loginPalette().accent,
              onCheckedChange: checked => { this.agreed = checked; } });
            Button(this.pending ? '正在登录…' : '使用华为账号登录', { type: ButtonType.Normal })
              .width('100%').constraintSize({ minHeight: 48 }).borderRadius(12)
              .backgroundColor(this.agreed ? this.loginPalette().accent : this.loginPalette().selected)
              .fontColor(this.agreed ? (this.systemDark ? '#142138' : Color.White) : this.loginPalette().secondary)
              .enabled(this.agreed && !this.pending && !this.consentBusy).onClick(() => { void this.consentAndSignIn(); });
            if (!this.consentStored) {
              Button('不同意', { type: ButtonType.Normal }).height(44).backgroundColor(Color.Transparent)
                .fontColor(this.loginPalette().secondary).enabled(!this.pending)
                .onClick(() => {
                  if (!this.consentBusy) {
                    this.agreed = false;
                    this.message = '未同意协议，无法登录。';
                  }
                });
            }
            if (this.message) {
              Text(this.message).fontSize(13).fontColor(this.systemDark ? '#FF9DB2' : '#AA2636').width('100%');
            }
          }.width('100%');
        }.width('100%').constraintSize({ maxWidth: 420 })
          .padding({ top: 52, left: 24, right: 24, bottom: 28 });
      }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
        .backgroundColor(this.systemDark ? '#111827' : '#F8F9FD');
    }
  }
}
