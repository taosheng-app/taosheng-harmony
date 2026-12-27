import { common } from '@kit.AbilityKit';
import { AppColors } from './AppUi';
import { Settings } from '../core/Settings';
import { Runtime } from '../core/Runtime';
import { localPolicy } from '../core/AsrRecovery';

@Component
export struct AsrPolicy {
  @Link expanded: boolean;
  @Prop changed: boolean = false;
  @Prop @Watch('load') source: string = '';
  @State local: boolean = true;
  @BuilderParam options: () => void;

  aboutToAppear(): void {
    this.load();
  }

  private load(): void {
    this.local = localPolicy(this.source);
  }

  @Builder
  choice(value: boolean, label: Resource, note: Resource) {
    Row({ space: 10 }) {
      Column({ space: 4 }) {
        Text(label).fontSize(14).fontWeight(500).fontColor(AppColors.text)
        Text(note).fontSize(12).lineHeight(18).fontColor(AppColors.sub)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Text(this.local === value ? '✓' : '').width(22).fontColor(AppColors.primary).fontSize(18).fontWeight(600)
    }.padding(12).backgroundColor(this.local === value ? AppColors.primarySoft : AppColors.fill)
      .borderRadius(14).width('100%').onClick(() => {
        if (value === this.local) return;
        Settings.saveLocalPolicy(getContext(this) as common.Context, this.source, value);
        this.local = value;
        Runtime.asrHook?.('settings');
      })
  }

  build() {
    Column({ space: 10 }) {
      Divider().color(AppColors.line)
      Row({ space: 8 }) {
        Text($r('app.string.ui_ar_advanced')).fontSize(14).fontWeight(500).fontColor(AppColors.text).layoutWeight(1)
        if (!this.local || this.changed) {
          Text($r('app.string.ui_ar_changed')).fontSize(12).fontColor(AppColors.sub)
        }
        Text(this.expanded ? $r('app.string.ui_bk_fold') : $r('app.string.ui_ar_more')).fontSize(13).fontColor(AppColors.primary)
        Text(this.expanded ? '⌃' : '⌄').fontSize(16).fontColor(AppColors.primary)
      }.width('100%').height(40).onClick(() => { this.expanded = !this.expanded; })
      if (this.expanded) {
        Text($r('app.string.ui_ar_unavailable')).fontSize(14).fontWeight(500).width('100%').fontColor(AppColors.text)
        this.choice(true, $r('app.string.ui_ar_local'), $r('app.string.ui_ar_local_info'))
        this.choice(false, $r('app.string.ui_ar_wait'), $r('app.string.ui_ar_wait_info'))
        this.options()
      }
    }.width('100%').id('asrAdvanced')
  }
}
