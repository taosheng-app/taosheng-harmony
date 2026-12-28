import { AppColors } from '../../common/AppUi';
import { HourIndex, HourEntry, HourBand } from './HourIndex';

@Component
export struct HourRail {
  @Prop @Watch('reset') entries: HourEntry[] = [];
  @Prop current: number = -1;
  onJump: (index: number) => void = (_index: number) => {};
  @State private bands: HourBand[] = [];
  @State private touch: number = -1;
  private available: number = 0;
  private down: number = 0;

  private reset(): void {
    this.touch = -1;
    this.bands = HourIndex.layout(this.entries, this.available);
  }

  private active(): number {
    return this.touch >= 0 ? this.touch : this.current;
  }

  private seek(event: TouchEvent): void {
    if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.touch = -1;
      return;
    }
    if (!event.touches.length) return;
    const y = event.touches[0].y;
    if (event.type === TouchType.Down) this.down = y;
    const index = HourIndex.pick(this.bands, y, Math.abs(y - this.down) > 3);
    if (index < 0 || index === this.touch || !this.entries[index]) return;
    this.touch = index;
    this.onJump(this.entries[index].index);
  }

  build() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column() {
        ForEach(this.bands, (b: HourBand) => {
          Row() {
            Text(String(b.hour)).fontSize(11).maxFontScale(1.15).lineHeight(16).fontWeight(600)
              .textAlign(TextAlign.Center).width(22).height(Math.min(b.height, 20)).borderRadius(11)
              .fontColor(this.entries[this.active()]?.hour === b.hour ? AppColors.onSelected : AppColors.sub)
              .backgroundColor(this.entries[this.active()]?.hour === b.hour ? AppColors.selected : Color.Transparent)
              .accessibilityText(this.entries[b.start].label)
          }.width(30).height(b.height).justifyContent(FlexAlign.Center).alignItems(VerticalAlign.Top)
        }, (b: HourBand) => `${b.hour}_${b.top}_${b.height}_${b.start}`)
      }.width(30).onTouch((e: TouchEvent) => { this.seek(e); })
      if (this.active() >= 0) {
        Row().width(3).height(18).borderRadius(2).backgroundColor(AppColors.primary)
          .translate({ x: -28, y: Math.max(0, HourIndex.position(this.bands, this.active()) - 9) })
          .hitTestBehavior(HitTestMode.None)
      }
      if (this.touch >= 0 && this.entries[this.touch]) {
        Text(this.entries[this.touch].label).fontSize(13).fontWeight(600).fontColor(AppColors.onAccent)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: '75%' })
          .backgroundColor(AppColors.primary).borderRadius(14).padding({ left: 14, right: 14, top: 8, bottom: 8 })
          .translate({ x: -38, y: Math.max(0, HourIndex.position(this.bands, this.touch) - 18) })
          .hitTestBehavior(HitTestMode.None)
      }
    }.width('100%').height('100%').hitTestBehavior(HitTestMode.Transparent)
      .onAreaChange((_old: Area, area: Area) => {
        if (this.available !== Number(area.height)) {
          this.available = Number(area.height);
          this.reset();
        }
      })
  }
}
