import { common } from '@kit.AbilityKit';
import { AppColors, AppHeader, AppMetrics, SectionCard } from '../common/AppUi';
import { Nav } from '../common/Nav';
import { Usage, UsageSummary, ProviderUsage } from '../core/Usage';
import { ProviderCard } from '../features/settings/ProviderCard';

@Entry
@Component
struct ProviderPage {
  @State total: number = 0;
  @State okN: number = 0;
  @State failN: number = 0;
  @State avgMs: number = 0;
  @State evN: number = 0;
  @State itemN: number = 0;
  @State daily: number[] = [];
  @State month: string = '';
  @State lastFail: string = '';
  @State perProvider: ProviderUsage[] = [];

  aboutToAppear(): void {
    this.refreshUsage();
  }

  private refreshUsage(): void {
    const s: UsageSummary = Usage.summary(getContext(this) as common.UIAbilityContext, Date.now());
    this.month = s.month;
    this.total = s.total;
    this.okN = s.ok;
    this.failN = s.fail;
    this.avgMs = s.avgMs;
    this.evN = s.events;
    this.itemN = s.items;
    this.daily = s.daily.slice(0, s.daily.length);
    this.lastFail = s.lastFail;
    this.perProvider = s.providers.slice(0, s.providers.length);
  }

  private barHeight(n: number): number {
    let max: number = 0;
    for (let i = 0; i < this.daily.length; i++) {
      if (this.daily[i] > max) {
        max = this.daily[i];
      }
    }
    if (max <= 0 || n <= 0) {
      return 2;
    }
    return Math.max(2, Math.round((n / max) * 34));
  }

  private sec(n: number): string {
    return `${(n / 1000).toFixed(1)}s`;
  }

  onBackPress(): boolean {
    Nav.backOrHome();
    return true;
  }

  build() {
    Column() {
      Scroll() {
        Column({ space: AppMetrics.gap }) {
          AppHeader({
            title: '整理模型',
            subtitle: '主备顺序、接口、Key 与本月用量',
            back: true,
            onBack: () => {
              Nav.backOrHome();
            }
          })

          ProviderCard({ onChanged: (): void => this.refreshUsage() })

          SectionCard({ title: `本月用量 · ${this.month}`, hint: '只统计整理与问答的真实调用' }) {
            Row({ space: 10 }) {
              Column({ space: 2 }) {
                Text(`${this.total}`).fontSize(20).fontWeight(FontWeight.Bold).fontColor(AppColors.text)
                Text('调用').fontSize(10).fontColor(AppColors.faint)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Column({ space: 2 }) {
                Text(`${this.okN}`).fontSize(20).fontWeight(FontWeight.Bold).fontColor(AppColors.success)
                Text('成功').fontSize(10).fontColor(AppColors.faint)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Column({ space: 2 }) {
                Text(`${this.failN}`).fontSize(20).fontWeight(FontWeight.Bold)
                  .fontColor(this.failN > 0 ? AppColors.danger : AppColors.faint)
                Text('失败').fontSize(10).fontColor(AppColors.faint)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Column({ space: 2 }) {
                Text(this.avgMs > 0 ? this.sec(this.avgMs) : '—').fontSize(20)
                  .fontWeight(FontWeight.Bold).fontColor(AppColors.text)
                Text('均耗时').fontSize(10).fontColor(AppColors.faint)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            }.width('100%')

            Row({ space: 10 }) {
              Text(`产出 事件 ${this.evN} · 待办 ${this.itemN}`).fontSize(11).fontColor(AppColors.sub)
              Blank()
              Text(this.total > 0 ? `${Math.round(this.okN * 100 / Math.max(1, this.total))}% 成功率` : '本月还没有调用')
                .fontSize(11).fontColor(AppColors.faint)
            }.width('100%')

            // 每日调用柱：只看形状就知道哪几天没跑起来。
            if (this.daily.length > 0) {
              Row({ space: 2 }) {
                ForEach(this.daily, (n: number, i: number) => {
                  Column() {
                    Blank()
                    Column()
                      .width('100%').height(this.barHeight(n))
                      .backgroundColor(n > 0 ? AppColors.primary : AppColors.line)
                      .borderRadius(2)
                  }.layoutWeight(1).height(36).justifyContent(FlexAlign.End)
                }, (n: number, i: number) => `${i}_${n}`)
              }.width('100%').height(36)
              Text('1 号 → 今天').fontSize(9).fontColor(AppColors.faint).width('100%')
            }

            if (this.lastFail !== '') {
              Text(`最近失败：${this.lastFail}`).fontSize(11).fontColor(AppColors.danger).width('100%')
            }

            ForEach(this.perProvider, (p: ProviderUsage) => {
              Row({ space: 8 }) {
                Text(p.name).fontSize(11).fontColor(AppColors.text).width(80).maxLines(1)
                Text(`成 ${p.ok} / 败 ${p.fail}`).fontSize(11).fontColor(AppColors.sub)
                Blank()
                Text(p.avgMs > 0 ? `均 ${this.sec(p.avgMs)}` : '—').fontSize(11).fontColor(AppColors.faint)
              }.width('100%')
            }, (p: ProviderUsage) => p.name)

          }
        }
        .padding({
          left: AppMetrics.pagePadding,
          right: AppMetrics.pagePadding,
          top: AppMetrics.pagePadding,
          bottom: AppMetrics.pagePadding,
        })
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .scrollBar(BarState.Off)
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppColors.bg)
  }
}
