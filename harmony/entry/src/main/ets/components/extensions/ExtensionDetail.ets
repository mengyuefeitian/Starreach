import { permissionLines, riskLines } from '../../model/extensions/Manifest';
import { InstalledExtension } from '../../model/extensions/Registry';
import { BUILTIN_TRANSLATOR_NOTICE } from '../../model/extensions/Builtin';
import { ExtensionCard, noKeyAdvice } from '../../model/extensions/ExtensionCard';
import { Palette } from '../../model/Theme';

const NO_PERMISSION_LINE = '没有申请额外权限';
const BEFORE_INSTALL_LINE = '安装时会列出权限';

/** 扩展详情：已安装、自带和推荐的扩展共用。未安装时没有权限信息，只提示安装时会列出。 */
@Component
export struct ExtensionDetail {
  @Prop palette: Palette;
  @Prop dark: boolean = false;
  @Prop card: ExtensionCard;
  @Prop installed?: InstalledExtension;
  // 正在安装或更新：按钮不可点
  @Prop busy: boolean = false;
  // 可以运行，并且扩展声明了设置页
  @Prop hasSettings: boolean = false;
  onClose: () => void = () => {};
  onInstall: () => void = () => {};
  onToggle: (value: boolean) => void = () => {};
  onRemove: () => void = () => {};
  onSettings: () => void = () => {};
  @StorageProp('navigationBarHeight') private navBarPx: number = 0;

  private cardBorder(): string {
    return this.dark ? '#1EFFFFFF' : '#10172A5E';
  }

  private symbolTint(): string {
    return this.dark ? '#9BB8FF' : '#2E5AD1';
  }

  private supportColor(): string {
    if (this.card.support === '暂不可运行') {
      return this.dark ? '#FF8FA3' : '#D93055';
    }
    return this.card.support === '已验证' ? this.palette.accent : this.palette.secondary;
  }

  private noticeColor(): string {
    return this.dark ? '#FF8FA3' : '#D93055';
  }

  private enabledNow(): boolean {
    return this.installed?.enabled ?? false;
  }

  private permissionTexts(): string[] {
    if (this.installed === undefined) {
      return [BEFORE_INSTALL_LINE];
    }
    const info = this.installed.info;
    // 自带扩展由星域提供，权限之外要说清的是上传
    const lines = permissionLines(info.permissions, info.hosts)
      .concat(this.card.builtin ? [BUILTIN_TRANSLATOR_NOTICE] : riskLines(info));
    return lines.length > 0 ? lines : [NO_PERMISSION_LINE];
  }

  @Builder
  private infoRow(label: string, value: string) {
    Row() {
      Text(label).fontSize(14).fontColor(this.palette.secondary).width(64);
      Text(value).fontSize(14).fontColor(this.palette.text).layoutWeight(1);
    }.width('100%').constraintSize({ minHeight: 36 }).padding({ left: 14, right: 14 });
  }

  @Builder
  private header() {
    Row({ space: 12 }) {
      Button('返回').height(34).fontSize(14).fontColor(this.palette.accent)
        .backgroundColor(this.dark ? '#26376BF0' : '#E3EBFF').accessibilityText('返回扩展列表')
        .onClick(() => this.onClose());
      Text('扩展详情').fontSize(17).fontWeight(FontWeight.Medium).fontColor(this.palette.text).layoutWeight(1);
    }.width('100%').padding({ left: 16, right: 16, top: 4, bottom: 8 });
  }

  @Builder
  private identity() {
    Row({ space: 12 }) {
      if (this.card.iconUri !== '') {
        Image(this.card.iconUri).width(56).height(56).borderRadius(14).objectFit(ImageFit.Contain)
          .accessibilityLevel('no');
      } else {
        Stack() {
          SymbolGlyph($r('sys.symbol.puzzle')).fontSize(28).fontColor([this.symbolTint()])
            .renderingStrategy(SymbolRenderingStrategy.SINGLE).accessibilityLevel('no');
        }.width(56).height(56).borderRadius(14).backgroundColor(this.dark ? '#26376BF0' : '#E3EBFF');
      }
      Column({ space: 2 }) {
        Text(this.card.name).fontSize(18).fontWeight(FontWeight.Medium).fontColor(this.palette.text)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%');
        if (this.card.summary !== '') {
          Text(this.card.summary).fontSize(13).fontColor(this.palette.secondary).width('100%');
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start);
    }.width('100%').padding({ left: 14, right: 14, top: 14, bottom: 8 });
  }

  @Builder
  private actions() {
    Row({ space: 10 }) {
      if (this.installed === undefined) {
        Button(this.busy ? '安装中…' : '获取').height(34).fontSize(14).layoutWeight(1)
          .fontColor(this.palette.accent).backgroundColor(this.dark ? '#26376BF0' : '#E3EBFF')
          .enabled(!this.busy).onClick(() => this.onInstall());
      } else {
        Button(this.enabledNow() ? '停用' : '启用').height(34).fontSize(14).layoutWeight(1)
          .fontColor(this.palette.accent).backgroundColor(this.dark ? '#26376BF0' : '#E3EBFF')
          .enabled(!this.busy).onClick(() => this.onToggle(!this.enabledNow()));
        if (!this.card.builtin) {
          Button('删除').height(34).fontSize(14).layoutWeight(1)
            .fontColor(this.dark ? '#FF8FA3' : '#D93055').backgroundColor(this.dark ? '#2EF43F5E' : '#18E11D48')
            .enabled(!this.busy).onClick(() => this.onRemove());
        }
      }
    }.width('100%').padding({ left: 14, right: 14, top: 6, bottom: 14 });
  }

  @Builder
  private settingsEntry() {
    if (this.hasSettings) {
      Button('扩展设置').width('100%').height(40).fontSize(14).fontColor(this.palette.accent)
        .backgroundColor(this.dark ? '#26376BF0' : '#E3EBFF').enabled(!this.busy).onClick(() => this.onSettings());
    }
  }

  @Builder
  private keyAdvice() {
    if (noKeyAdvice(this.card.id) !== '') {
      Text(noKeyAdvice(this.card.id)).width('100%').fontSize(14).lineHeight(21).fontColor(this.noticeColor())
        .padding(14).borderRadius(20).backgroundColor(this.palette.surface)
        .border({ width: 0.5, color: this.cardBorder() });
    }
  }

  @Builder
  private summaryCard() {
    Column() {
      this.identity();
      if (this.card.developer !== '') {
        this.infoRow('开发者', this.card.developer);
      }
      if (this.card.version !== '') {
        this.infoRow('版本', this.card.version);
      }
      Row() {
        Text('支持').fontSize(14).fontColor(this.palette.secondary).width(64);
        Text(this.card.support).fontSize(14).fontColor(this.supportColor()).layoutWeight(1);
      }.width('100%').constraintSize({ minHeight: 36 }).padding({ left: 14, right: 14, bottom: 8 });
      this.actions();
    }.width('100%').borderRadius(20).backgroundColor(this.palette.surface).clip(true)
    .border({ width: 0.5, color: this.cardBorder() });
  }

  @Builder
  private permissionCard() {
    Column({ space: 6 }) {
      ForEach(this.permissionTexts(), (line: string) => {
        Text(line).width('100%').fontSize(14).lineHeight(20).fontColor(this.palette.text);
      }, (line: string, index: number): string => index + ':' + line);
    }.width('100%').alignItems(HorizontalAlign.Start).padding(14).borderRadius(20)
    .backgroundColor(this.palette.surface).border({ width: 0.5, color: this.cardBorder() });
  }

  @Builder
  private description() {
    if (this.card.description !== '' && this.card.description !== this.card.summary) {
      Text(this.card.description).width('100%').fontSize(14).lineHeight(21).fontColor(this.palette.text)
        .padding(14).borderRadius(20).backgroundColor(this.palette.surface)
        .border({ width: 0.5, color: this.cardBorder() });
    }
  }

  build() {
    Column() {
      this.header();
      Scroll() {
        Column({ space: 12 }) {
          this.keyAdvice();
          this.summaryCard();
          this.settingsEntry();
          this.description();
          Text('权限说明').fontSize(13).fontColor(this.palette.secondary).width('100%').padding({ left: 14, right: 14, top: 8 });
          this.permissionCard();
        }.width('100%').constraintSize({ maxWidth: 680 }).padding({ left: 16, right: 16, top: 4, bottom: 16 });
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      .contentEndOffset(this.getUIContext().px2vp(this.navBarPx))
      .width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top);
    }.width('100%').height('100%');
  }
}
