import { AppColors } from '../AppUi';
import { optionName } from './ChannelLabels';

@Component
export struct SwitchRow {
  @Prop label: ResourceStr;
  @Prop on: boolean;
  changed: (on: boolean) => void = () => {};

  build() {
    Row({ space: 12 }) {
      Text(this.label).fontSize(15).fontColor(AppColors.text).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.on }).width(48).height(28).selectedColor(AppColors.primary)
        .onChange((value: boolean) => { if (value !== this.on) this.changed(value); })
    }.width('100%').constraintSize({ minHeight: 36 })
  }
}

@Component
export struct Choices {
  @Prop label: ResourceStr = '';
  @Prop values: string[] = [];
  @Prop current: string = '';
  changed: (key: string) => void = () => {};

  build() {
    Column({ space: 8 }) {
      if (this.label !== '') {
        Text(this.label).fontSize(14).fontColor(AppColors.sub).width('100%')
      }
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.values, (value: string) => {
          Button(optionName(value)).height(34).fontSize(13).fontColor(this.current === value ?
            AppColors.onAccent : AppColors.sub).backgroundColor(this.current === value ? AppColors.primary : AppColors.cardSoft)
            .margin({ right: 6, bottom: 6 }).onClick(() => { this.changed(value); })
        }, (value: string) => value)
      }.width('100%')
    }.alignItems(HorizontalAlign.Start).width('100%')
  }
}

export function minutePicker(minute: number, changed: (value: number) => void): void {
  const at = minute < 0 ? 1320 : minute;
  TimePickerDialog.show({
    selected: new Date(2026, 0, 1, Math.floor(at / 60), at % 60), useMilitaryTime: true,
    onAccept: (value: TimePickerResult) => {
      if (value.hour !== undefined && value.minute !== undefined) changed(value.hour * 60 + value.minute);
    }
  });
}
