import { common } from '@kit.AbilityKit';

@Entry
@Component
struct RecoveryFailed {
  build() {
    Column({ space: 16 }) {
      Text($r('app.string.ui_redo_recovery')).fontSize(23).fontWeight(FontWeight.Medium)
      Text($r('app.string.ui_redo_recovery_body')).fontSize(16).lineHeight(24).textAlign(TextAlign.Center)
      Button($r('app.string.ui_close')).onClick(() => {
        const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
        ctx.terminateSelf();
      })
    }.padding(32).width('100%').height('100%').justifyContent(FlexAlign.Center)
  }
}
