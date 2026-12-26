import { common } from '@kit.AbilityKit';
import { AppColors } from '../common/AppUi';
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
  @State message: string = '';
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
      this.message = '请用浏览器打开 ' + this.preset.keyUrl;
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
      id: Providers.addCustom(ctx).id, name: this.preset.name,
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
        this.message = '连接成功，密钥未保存。请检查设备安全存储后重试。';
      } else {
        Digest.refreshProviders(ctx);
        this.keyText = '';
        this.activeModel = rec.name + ' · ' + rec.model;
      }
    } catch (e) {
      if (this.alive) {
        this.message = '没连上，请检查网络和密钥后重试';
      }
    } finally {
      this.busy = false;
    }
  }

  @Builder
  instruction(order: number, label: string) {
    Row({ space: 12 }) {
      Text(order.toString()).fontSize(12).fontWeight(FontWeight.Bold).fontColor(AppColors.primary)
        .width(24).height(24).borderRadius(12).backgroundColor(AppColors.primarySoft).textAlign(TextAlign.Center)
      Text(label).fontSize(13).lineHeight(18).fontColor(AppColors.text).layoutWeight(1)
    }.width('100%').padding({ top: 6, bottom: 6 })
  }

  @Builder
  content() {
    Text(AsrRouter.isLocal() ? '✓ 本机转写模型已随包安装' : AsrRouter.voiceSummary())
      .fontColor(AppColors.sub).fontSize(13).lineHeight(18).margin({ top: 20, bottom: 20 })
    if (this.activeModel) {
      guideHeading('配置整理模型', '已使用当前设置。之后可以在“设置 → 整理模型”中切换。')
      Blank().height(20)
      GuideCard({ inset: 16 }) {
        Text('✓ 可以用了').fontSize(13).fontColor(AppColors.success)
        Text(this.activeModel).fontSize(15).lineHeight(21).fontColor(AppColors.text).margin({ top: 6 })
      }
    } else if (this.cannotRead) {
      guideHeading('配置整理模型', '无法读取设备上的模型密钥。原设置已保留，请解锁设备后到设置里重试。')
    } else {
      guideHeading('配置整理模型', '填一个 DeepSeek 密钥，就能把原话整理成事件、待办和每日回顾。整理时会将相关文字发给服务商，费用由服务商收取。')
      Blank().height(20)
      GuideCard({ inset: 14 }) {
        this.instruction(1, '注册并登录 DeepSeek 开放平台，确认账户可用')
        this.instruction(2, '在“API keys”里点“创建 API key”')
        this.instruction(3, '复制密钥，回到涛声')
      }
      Blank().height(14)
      SheetAction({ label: '去 DeepSeek 获取密钥', secondary: true, available: !this.busy,
        run: (): void => { this.openConsole(); } })
      TextInput({ text: this.keyText, placeholder: '或者在这里粘贴密钥（sk- 开头）' })
        .type(InputType.Password).showPasswordIcon(true).enableAutoFill(false).enabled(!this.busy)
        .height(48).borderRadius(14).fontSize(15).fontColor(AppColors.text)
        .backgroundColor(AppColors.card).placeholderColor(AppColors.faint)
        .margin({ top: 14 })
        .onChange((text: string) => {
          this.keyText = text.trim();
          this.message = '';
        })
      Text('也可以稍后在“设置 → 整理模型”添加其他服务商。')
        .fontSize(12).lineHeight(16).fontColor(AppColors.sub).margin({ top: 10 })
    }
    if (this.message) {
      Text(this.message).fontSize(13).lineHeight(18).fontColor(AppColors.danger).margin({ top: 10 })
    }
  }

  @Builder
  actions() {
    if (this.activeModel || this.cannotRead) {
      SheetAction({ label: '继续', run: (): void => this.next() })
    } else {
      SheetAction({ label: this.busy ? '正在测试…' : '保存并测试',
        available: !this.busy && this.keyText.length > 0, run: (): void => { this.save(); } })
      Text('以后再说').fontSize(12).fontColor(AppColors.faint).textAlign(TextAlign.Center)
        .width('100%').padding({ top: 14, bottom: 10 }).enabled(!this.busy).onClick(() => this.next())
    }
  }

  build() {
    GuideLayout({ content: this.content, actions: this.actions })
  }
}
