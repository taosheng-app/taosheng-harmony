import { common } from '@kit.AbilityKit';
import { AppColors } from '../common/AppUi';
import { UiLanguage } from '../i18n/UiLanguage';
import { SheetAction } from '../common/SheetAction';
import { AsrRouter } from '../core/AsrRouter';
import { Digest } from '../core/Digest';
import { MODEL_CATALOG, ModelTemplate } from '../core/ModelCatalog';
import { Providers, ProviderRec, TestResult } from '../core/Providers';
import { GuideCard, guideHeading, GuideLayout } from './GuideLayout';

/** 初次配置只在用户点击时发送固定连通测试。已有模型请在设置内修改。 */
@Component
export struct ModelSetup {
  @Link busy: boolean;
  @State keyText: string = '';
  @State message: ResourceStr = '';
  @State activeModel: string = '';
  @State cannotRead: boolean = false;
  next: () => void = () => {};
  private preset: ModelTemplate = MODEL_CATALOG[0];
  private alive: boolean = false;

  aboutToAppear(): void {
    this.alive = true;
    Providers.load(getContext(this) as common.UIAbilityContext);
    const active: ProviderRec | undefined = Providers.ordered()[0];
    this.activeModel = active ? active.name + ' · ' + active.model : '';
    this.cannotRead = Providers.readFailed;
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.keyText = '';
  }

  private async openConsole(): Promise<void> {
    try {
      await (getContext(this) as common.UIAbilityContext).openLink(this.preset.keyUrl);
    } catch (e) {
      this.message = UiLanguage.text($r('app.string.ui_open_browser'), [this.preset.keyUrl]);
    }
  }

  private async save(): Promise<void> {
    if (this.busy || !this.keyText.trim() || this.activeModel || this.cannotRead) {
      return;
    }
    this.busy = true;
    this.message = '';
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const rec: ProviderRec = {
      id: Providers.addCustom(ctx).id, name: this.preset.name, templateId: this.preset.id,
      balanceUrl: this.preset.balanceUrl, balancePath: this.preset.balancePath,
      baseUrl: this.preset.baseUrl, model: this.preset.models[0], apiKey: this.keyText.trim(), enabled: true,
    };
    try {
      const test: TestResult = await Providers.test(rec);
      if (!this.alive) {
        return;
      }
      if (!test.ok) {
        this.message = test.msg;
      } else if (!Providers.upsert(ctx, rec)) {
        this.message = $r('app.string.ui_guide_secure_error');
      } else {
        Digest.refreshProviders(ctx);
        this.keyText = '';
        this.activeModel = rec.name + ' · ' + rec.model;
      }
    } catch (e) {
      if (this.alive) {
        this.message = $r('app.string.ui_guide_connect_error');
      }
    } finally {
      this.busy = false;
    }
  }

  @Builder
  instruction(order: number, label: ResourceStr) {
    Row({ space: 12 }) {
      Text(order.toString()).fontSize(12).fontWeight(FontWeight.Bold).fontColor(AppColors.primary)
        .width(24).height(24).borderRadius(12).backgroundColor(AppColors.primarySoft).textAlign(TextAlign.Center)
      Text(label).fontSize(13).lineHeight(18).fontColor(AppColors.text).layoutWeight(1)
    }.width('100%').padding({ top: 6, bottom: 6 })
  }

  @Builder
  content() {
    Text(AsrRouter.isLocal() ? $r('app.string.ui_guide_ready') : AsrRouter.voiceSummary())
      .fontColor(AppColors.sub).fontSize(13).lineHeight(18).margin({ top: 20, bottom: 20 })
    if (this.activeModel) {
      guideHeading($r('app.string.ui_guide_config_model'), $r('app.string.ui_guide_using_config'))
      Blank().height(20)
      GuideCard({ inset: 16 }) {
        Text($r('app.string.ui_guide_model_works')).fontSize(13).fontColor(AppColors.success)
        Text(this.activeModel).fontSize(15).lineHeight(21).fontColor(AppColors.text).margin({ top: 6 })
      }
    } else if (this.cannotRead) {
      guideHeading($r('app.string.ui_guide_config_model'), $r('app.string.ui_guide_model_locked'))
    } else {
      guideHeading($r('app.string.ui_guide_config_model'), $r('app.string.ui_guide_model_help'))
      Blank().height(20)
      GuideCard({ inset: 14 }) {
        this.instruction(1, $r('app.string.ui_guide_deepseek_one'))
        this.instruction(2, $r('app.string.ui_guide_deepseek_two'))
        this.instruction(3, $r('app.string.ui_guide_deepseek_three'))
      }
      Blank().height(14)
      SheetAction({ label: $r('app.string.ui_guide_get_key'), secondary: true, available: !this.busy,
        run: (): void => { this.openConsole(); } })
      TextInput({ text: this.keyText, placeholder: $r('app.string.ui_guide_paste_key') })
        .type(InputType.Password).showPasswordIcon(true).enableAutoFill(false).enabled(!this.busy)
        .height(48).borderRadius(14).fontSize(15).fontColor(AppColors.text)
        .backgroundColor(AppColors.card).placeholderColor(AppColors.faint)
        .margin({ top: 14 })
        .onChange((text: string) => {
          this.keyText = text.trim();
          this.message = '';
        })
      Text($r('app.string.ui_guide_other_providers'))
        .fontSize(12).lineHeight(16).fontColor(AppColors.sub).margin({ top: 10 })
    }
    if (this.message) {
      Text(this.message).fontSize(13).lineHeight(18).fontColor(AppColors.danger).margin({ top: 10 })
    }
  }

  @Builder
  actions() {
    if (this.activeModel || this.cannotRead) {
      SheetAction({ label: $r('app.string.ui_continue'), run: (): void => this.next() })
    } else {
      SheetAction({ label: this.busy ? $r('app.string.ui_testing') : $r('app.string.ui_save_test'),
        available: !this.busy && this.keyText.length > 0, run: (): void => { this.save(); } })
      Text($r('app.string.ui_later')).fontSize(12).fontColor(AppColors.faint).textAlign(TextAlign.Center)
        .width('100%').padding({ top: 14, bottom: 10 }).enabled(!this.busy).onClick(() => this.next())
    }
  }

  build() {
    GuideLayout({ content: () => { this.content() }, actions: () => { this.actions() } })
  }
}
