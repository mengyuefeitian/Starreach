import { util } from '@kit.ArkTS';
import { LegalBlock, parseLegalDocument } from '../model/LegalDocument';
import { Palette, light } from '../model/Theme';
import { SafeAreaBackdrop } from './SafeAreaBackdrop';

export function loadLegalBlocks(context: Context | undefined, privacy: boolean): LegalBlock[] {
  const resources = context?.resourceManager;
  if (!resources) {
    return [];
  }
  const bytes = resources.getRawFileContentSync(privacy ? 'privacy-policy.md' : 'user-agreement.md');
  const content = util.TextDecoder.create('utf-8').decodeToString(bytes).trim();
  if (!content) {
    throw new Error('Empty legal document');
  }
  return parseLegalDocument(content);
}

@Component
export struct LegalDocumentView {
  @StorageProp('navigationBarHeight') private navBarPx: number = 0;
  @Prop title: string = '';
  @Prop blocks: LegalBlock[] = [];
  @Prop palette: Palette = light;
  onBack: () => void = () => {};

  build() {
    Stack() {
    SafeAreaBackdrop({ paint: this.palette.background, lightContent: this.palette.background !== light.background });
    Column() {
      Row({ space: 6 }) {
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(22)
            .fontColor([this.palette.text])
            .renderingStrategy(SymbolRenderingStrategy.SINGLE)
            .accessibilityLevel('no');
        }
        .width(44)
        .height(44)
        .padding(0)
        .borderRadius(14)
        .backgroundColor(Color.Transparent)
        .accessibilityText('返回')
        .onClick(() => this.onBack());

        Text(this.title)
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.palette.text)
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      .width('100%')
      .constraintSize({ maxWidth: 800 })
      .height(54)
      .padding({ left: 8, right: 16 });

      Scroll() {
        Column({ space: 10 }) {
          ForEach(this.blocks, (block: LegalBlock) => {
            if (block.kind === 'h2') {
              Text(block.text)
                .width('100%')
                .fontSize(18)
                .fontWeight(FontWeight.Bold)
                .lineHeight(26)
                .fontColor(this.palette.text)
                .margin({ top: 12, bottom: 2 });
            } else if (block.kind === 'h3') {
              Text(block.text)
                .width('100%')
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .lineHeight(24)
                .fontColor(this.palette.accent)
                .margin({ top: 8 });
            } else if (block.kind === 'bullet') {
              Row({ space: 8 }) {
                Circle()
                  .width(5)
                  .height(5)
                  .fill(this.palette.accent)
                  .margin({ top: 9 })
                  .accessibilityLevel('no');
                Text(block.text)
                  .layoutWeight(1)
                  .fontSize(14.5)
                  .lineHeight(24)
                  .fontColor(this.palette.text);
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
              .padding({ left: 4 });
            } else if (block.kind === 'row') {
              Column({ space: 4 }) {
                Text(block.label)
                  .width('100%')
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.palette.text);
                Text(block.text)
                  .width('100%')
                  .fontSize(13.5)
                  .lineHeight(22)
                  .fontColor(this.palette.secondary);
              }
              .width('100%')
              .padding({ left: 14, right: 14, top: 11, bottom: 11 })
              .borderRadius(14)
              .backgroundColor(this.palette.surface);
            } else {
              Text(block.text)
                .width('100%')
                .fontSize(14.5)
                .lineHeight(24)
                .fontColor(this.palette.text);
            }
          }, (block: LegalBlock) => block.id);
        }
        .width('100%')
        .padding({ left: 18, right: 18, top: 6, bottom: 36 });
      }.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true }).contentEndOffset(this.getUIContext().px2vp(this.navBarPx))
      .width('100%')
      .constraintSize({ maxWidth: 800 })
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off);
    }
    .width('100%')
    .height(LayoutPolicy.matchParent)
    .backgroundColor(this.palette.background)
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.BOTTOM]);
    }.width('100%').height('100%');
  }
}
