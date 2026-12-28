import { AppColors } from '../../common/AppUi';
import { answerBlocks, AnswerBlock, AnswerSpan } from './AnswerMarkdown';

@Component
export struct AnswerText {
  @Prop value: string = '';

  private displaySpan(part: AnswerSpan): string {
    if (part.kind === 'code') return ' ' + part.text + ' ';
    // Superscript digits keep the list marker and first line on the same baseline.
    if (part.kind === 'ref') return part.text.replace(/[0-9]/g, (n: string) => '⁰¹²³⁴⁵⁶⁷⁸⁹'.charAt(Number(n)));
    return part.text;
  }

  @Builder
  body(b: AnswerBlock) {
    Text() {
      ForEach(b.spans, (part: AnswerSpan) => {
        Span(this.displaySpan(part))
          .fontSize(part.kind === 'code' ? 14 : b.kind === 'heading' ? 16 : 15)
          .fontWeight(part.bold || part.kind === 'ref' ? 600 : 400)
          .fontColor(part.kind === 'ref' ? AppColors.primary : b.kind === 'quote' ? AppColors.sub : AppColors.text)
          .fontStyle(part.kind === 'italic' ? FontStyle.Italic : FontStyle.Normal)
          .fontFamily(part.kind === 'code' ? 'monospace' : 'HarmonyOS Sans')
          .decoration({ type: part.kind === 'strike' ? TextDecorationType.LineThrough : TextDecorationType.None })
          .textBackgroundStyle({ color: part.kind === 'code' ? AppColors.fill : Color.Transparent })
      })
    }.fontSize(15).lineHeight(b.kind === 'heading' ? 22 : 24)
      .copyOption(CopyOptions.LocalDevice).width('100%')
  }

  build() {
    Column({ space: 8 }) {
      ForEach(answerBlocks(this.value), (b: AnswerBlock) => {
        if (b.kind === 'rule') {
          Divider().strokeWidth(0.5).color(AppColors.line).margin({ top: 4, bottom: 4 })
        } else if (b.kind === 'list') {
          Row() {
            Text(b.marker).fontSize(15).lineHeight(24).fontWeight(b.marker === '•' ? 700 : 500)
              .fontColor(b.marker === '•' ? AppColors.primary : AppColors.sub)
              .constraintSize({ minWidth: b.marker === '•' ? 16 : 22 })
            Column() { this.body(b) }.layoutWeight(1)
          }.width('100%').alignItems(VerticalAlign.Top).padding({ left: Math.min(4, b.indent) * 16 })
        } else if (b.kind === 'quote') {
          Column() { this.body(b) }.width('100%').padding({ left: 10 })
            .border({ width: { left: 3 }, color: AppColors.primary })
        } else {
          Column() { this.body(b) }.width('100%').padding({ top: b.kind === 'paragraph' ? 0 : 4 })
        }
      })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
