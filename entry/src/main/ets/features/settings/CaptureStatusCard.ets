import { AppColors, AppMetrics } from '../../common/AppUi';
import { CaptureWave } from '../../common/CaptureWave';
import { CaptureStatus } from './CaptureSettings';

@Component
export struct CaptureStatusCard {
  @StorageProp('appThemeDark') isDark: boolean = false;
  @Prop active: boolean = false;
  @Prop status: CaptureStatus = { kind: 'stopped', title: '', detail: '' };
  @Prop message: string = '';
  onStart: () => void = (): void => {};
  onCommand: (cmd: string) => void = (cmd: string): void => {};

  private capDotColor(): Resource {
    const st: string = this.status.kind;
    if (st === 'noperm') {
      return AppColors.danger;
    }
    if (st === 'paused') {
      return AppColors.amber;
    }
    if (st === 'recording') {
      return AppColors.primary;
    }
    if (st === 'listening' || st === 'sleeping') {
      return AppColors.success;
    }
    return AppColors.faint;
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        Row().width(9).height(9).borderRadius(5).backgroundColor(this.capDotColor())
        Text(this.status.title)
          .fontSize(16).lineHeight(22).fontWeight(FontWeight.Medium).fontColor(AppColors.text)
          .maxLines(1).layoutWeight(1)
        Text('手机麦克风').fontSize(12).fontColor(AppColors.faint).maxLines(1)
      }.width('100%').alignItems(VerticalAlign.Center)

      Column() {
        Text(this.status.detail)
          .fontSize(13).lineHeight(18).fontColor(AppColors.sub).width('100%')
      }.width('100%').padding({ left: 17, top: 4 }).alignItems(HorizontalAlign.Start)

      Column() {
        CaptureWave({
          visible: this.active,
          active: this.status.kind === 'listening' || this.status.kind === 'recording' || this.status.kind === 'sleeping',
          speaking: this.status.kind === 'recording'
        })
      }.width('100%').height(84).padding({ top: 10, bottom: 10 })

      Row({ space: 10 }) {
        if (this.status.kind === 'stopped' || this.status.kind === 'noperm') {
          Button('开始聆听')
            .height(38).fontSize(13).padding({ left: 16, right: 16 })
            .backgroundColor(AppColors.primary).fontColor(AppColors.onAccent).borderRadius(19)
            .onClick(() => {
              this.onStart();
            })
        } else if (this.status.kind === 'paused') {
          Button('现在恢复')
            .height(38).fontSize(13).padding({ left: 16, right: 16 })
            .backgroundColor(AppColors.primary).fontColor(AppColors.onAccent).borderRadius(19)
            .onClick(() => {
              this.onCommand('resume');
            })
          Button('停止')
            .height(38).fontSize(13).padding({ left: 16, right: 16 })
            .backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary).borderRadius(19)
            .onClick(() => {
              this.onCommand('stop');
            })
        } else if (this.status.kind === 'sleeping') {
          Button('停止')
            .height(38).fontSize(13).padding({ left: 16, right: 16 })
            .backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary).borderRadius(19)
            .onClick(() => {
              this.onCommand('stopSleep');
            })
        } else {
          Button('暂停 1 小时')
            .height(38).fontSize(13).padding({ left: 16, right: 16 })
            .backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary).borderRadius(19)
            .onClick(() => {
              this.onCommand('pause60');
            })
          Button('停止')
            .height(38).fontSize(13).padding({ left: 16, right: 16 })
            .backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary).borderRadius(19)
            .onClick(() => {
              this.onCommand('stop');
            })
        }
      }.width('100%').alignItems(VerticalAlign.Center)

      if (this.message !== '') {
        Text(this.message)
          .fontSize(12).lineHeight(16).fontColor(AppColors.primary)
          .width('100%').margin({ top: 10 })
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 20, bottom: 18 })
    .backgroundColor(AppColors.card)
    .borderRadius(AppMetrics.cardRadius)
    .shadow({ radius: 10, color: AppColors.shadow, offsetX: 0, offsetY: 0 })
    .border({ width: this.isDark ? 0.5 : 0, color: AppColors.line })
    .alignItems(HorizontalAlign.Start)
  }
}
