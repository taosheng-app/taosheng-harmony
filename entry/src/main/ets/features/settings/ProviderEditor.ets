import { LengthMetrics } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { AppColors } from '../../common/AppUi';
import { SheetAction } from '../../common/SheetAction';
import { Providers, ProviderRec, TestResult } from '../../core/Providers';
import { MODEL_CATALOG, ModelTemplate, templateUrl } from '../../core/ModelCatalog';
import { balanceAllowed, editCredential, endpoint, lookupTemplate } from '../../core/ModelOptions';
import { ModelQuery } from '../../core/ModelQuery';
import { UiLanguage } from '../../i18n/UiLanguage';

/** 一个会话只操作一份草稿。原有凭据不绑定输入框，取消或下滑离开均不保存。 */
@Component
export struct ProviderEditor {
  @Prop editingId: string = '';
  finish: (message: ResourceStr) => void = () => {};
  @Link picking: boolean;
  @State presetId: string = '';
  @State name: string = '';
  @State baseUrl: string = '';
  @State workspace: string = '';
  @State model: string = '';
  @State keyInput: string = '';
  @State balanceUrl: string = '';
  @State balancePath: string = '';
  @State showBalance: boolean = false;
  @State showModelInput: boolean = false;
  @State results: string[] = [];
  @State filter: string = '';
  @State limit: number = 18;
  @State status: ResourceStr = '';
  @State busy: boolean = false;
  @State failed: boolean = false;
  @State confirmDelete: boolean = false;
  @State active: boolean = false;
  @State providerOn: boolean = true;
  private rowId: string = '';
  private alive: boolean = false;
  private revision: number = 0;

  aboutToAppear(): void {
    this.alive = true;
    if (!this.editingId) {
      this.rowId = Providers.addCustom(getContext(this) as common.UIAbilityContext).id;
      return;
    }
    const row: ProviderRec | undefined = Providers.byId(this.editingId);
    if (!row) {
      this.finish($r('app.string.ui_provider_load_error'));
      return;
    }
    const preset: ModelTemplate | undefined = lookupTemplate(row);
    this.rowId = row.id;
    this.active = Providers.ordered()[0]?.id === row.id;
    this.providerOn = row.enabled;
    this.name = row.name;
    this.presetId = preset?.id ?? '';
    this.baseUrl = row.baseUrl;
    if (preset?.baseUrl.includes('{WorkspaceId}')) {
      this.workspace = row.baseUrl.substring(8).split('.')[0];
    }
    this.model = row.model;
    this.showModelInput = !preset || !preset.models.includes(row.model);
    this.balanceUrl = row.balanceUrl ?? preset?.balanceUrl ?? '';
    this.balancePath = row.balancePath ?? preset?.balancePath ?? '';
    this.picking = false;
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.revision++;
    this.keyInput = '';
  }

  private preset(): ModelTemplate | undefined {
    return MODEL_CATALOG.find((t: ModelTemplate) => t.id === this.presetId);
  }

  private choose(template?: ModelTemplate): void {
    this.clearResults();
    this.keyInput = '';
    this.presetId = template?.id ?? '';
    this.name = template?.name ?? '';
    this.baseUrl = template ? templateUrl(template, '') : '';
    this.workspace = '';
    this.model = template?.models[0] ?? '';
    this.showModelInput = !template;
    this.balanceUrl = template?.balanceUrl ?? '';
    this.balancePath = template?.balancePath ?? '';
    this.showBalance = false;
    this.picking = false;
  }

  private changed(): void {
    this.status = '';
    this.confirmDelete = false;
    this.failed = false;
    this.revision++;
  }

  private clearResults(): void {
    this.changed();
    this.results = [];
    this.filter = '';
    this.limit = 18;
  }

  private setAddress(value: string): void {
    if (value !== this.baseUrl) {
      this.clearResults();
      this.keyInput = '';
      this.baseUrl = value;
    }
  }

  private reuseKey(): boolean {
    return editCredential(Providers.byId(this.editingId), this.baseUrl, '') !== '';
  }

  private draft(): ProviderRec {
    const old: ProviderRec | undefined = Providers.byId(this.editingId);
    return {
      id: this.rowId, name: this.name.trim(), baseUrl: endpoint(this.baseUrl), model: this.model.trim(),
      apiKey: editCredential(old, this.baseUrl, this.keyInput), enabled: this.providerOn,
      templateId: this.presetId, balanceUrl: this.balanceUrl.trim(), balancePath: this.balancePath.trim(),
    };
  }

  private problem(row: ProviderRec, checkBalance: boolean, modelRequired: boolean): ResourceStr {
    if (!row.baseUrl || !row.apiKey || (modelRequired && (!row.name || !row.model))) {
      return $r('app.string.ui_provider_required');
    }
    if (checkBalance && !balanceAllowed(row.baseUrl, row.balanceUrl ?? '', row.balancePath ?? '')) {
      return $r('app.string.ui_provider_balance_restrict');
    }
    return '';
  }

  private report(message: ResourceStr, failed: boolean): void {
    this.status = message;
    this.failed = failed;
  }

  private save(): void {
    if (this.busy) {
      return;
    }
    const row: ProviderRec = this.draft();
    const err: ResourceStr = this.problem(row, !!row.balanceUrl || !!row.balancePath, true);
    if (err !== '') {
      this.report(err, true);
      return;
    }
    if ((this.editingId && !Providers.byId(this.editingId)) ||
      !Providers.upsert(getContext(this) as common.UIAbilityContext, row)) {
      this.report($r('app.string.ui_provider_failed'), true);
      return;
    }
    this.finish($r('app.string.ui_provider_done'));
  }

  private remove(): void {
    if (this.busy || !this.editingId || Providers.ordered()[0]?.id === this.editingId) {
      return;
    }
    if (!this.confirmDelete) {
      this.confirmDelete = true;
      return;
    }
    if (!Providers.remove(getContext(this) as common.UIAbilityContext, this.editingId)) {
      this.report($r('app.string.ui_provider_delete_failed'), true);
      return;
    }
    this.finish($r('app.string.ui_provider_removed'));
  }

  private async openSite(): Promise<void> {
    const url: string = this.preset()?.keyUrl ?? '';
    if (url.startsWith('https://')) {
      try {
        await (getContext(this) as common.UIAbilityContext).openLink(url);
      } catch (_) {
        if (this.alive) {
          this.report(UiLanguage.text($r('app.string.ui_open_browser'), [url]), true);
        }
      }
    }
  }

  private async request(action: string): Promise<void> {
    if (this.busy) {
      return;
    }
    this.changed();
    const row: ProviderRec = this.draft();
    const error: ResourceStr = this.problem(row, action === 'balance', action === 'test');
    if (error !== '') {
      this.report(error, true);
      return;
    }
    this.busy = true;
    const version: number = this.revision;
    try {
      if (action === 'models') {
        const list: string[] = await ModelQuery.models(row);
        if (version === this.revision && this.alive) {
          this.filter = '';
          this.limit = 18;
          this.results = list;
          this.report(list.length > 0 ?
            UiLanguage.text($r('app.string.ui_provider_models_found'), [list.length.toString()]) :
            $r('app.string.ui_provider_fetch_failed'), list.length === 0);
        }
      } else if (action === 'balance') {
        const value: string = await ModelQuery.balance(row);
        if (version === this.revision && this.alive) {
          this.report(value ? UiLanguage.text($r('app.string.ui_provider_balance_value'), [value]) :
            $r('app.string.ui_provider_balance_failed'), !value);
        }
      } else {
        const r: TestResult = await Providers.test(row);
        if (version === this.revision && this.alive) {
          this.report(r.ok ? UiLanguage.text($r('app.string.ui_provider_test_pass'), [r.ms.toString()]) :
            UiLanguage.text($r('app.string.ui_provider_test_detail'), [r.msg]), !r.ok);
        }
      }
    } catch (e) {
      if (version === this.revision && this.alive) {
        this.report($r('app.string.ui_provider_test_failed'), true);
      }
    } finally {
      if (this.alive) {
        this.busy = false;
      }
    }
  }

  private models(): string[] {
    const list: string[] = this.preset()?.models.slice() ?? [];
    for (let model of this.results) {
      if (!list.includes(model)) {
        list.push(model);
      }
    }
    const q: string = this.filter.trim().toLowerCase();
    return q ? list.filter((name: string) => name.toLowerCase().includes(q)) : list;
  }

  @Builder
  chip(title: ResourceStr, active: boolean, run: () => void) {
    Text(title).fontSize(this.picking ? 13 : 14).lineHeight(20).fontWeight(FontWeight.Medium).maxLines(2)
      .fontColor(active ? AppColors.primary : AppColors.text)
      .padding({ left: this.picking ? 11 : 14, right: this.picking ? 11 : 14, top: 9, bottom: 9 }).borderRadius(22)
      .backgroundColor(active ? AppColors.primarySoft : AppColors.fill)
      .onClick(run)
  }

  @Builder
  link(title: ResourceStr, run: () => void) {
    Text(title).fontSize(14).fontWeight(FontWeight.Medium).fontColor(AppColors.primary)
      .padding({ top: 8, bottom: 8 }).enabled(!this.busy).onClick(run)
  }

  @Builder
  help(title: ResourceStr) {
    Text(title).fontSize(13).lineHeight(19).fontColor(AppColors.faint).width('100%')
  }

  @Builder
  heading(title: ResourceStr) {
    Text(title).fontSize(20).lineHeight(26).fontWeight(FontWeight.Bold).fontColor(AppColors.text).layoutWeight(1)
  }

  @Builder
  choices() {
    this.help($r('app.string.ui_provider_pick_hint'))
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
      ForEach(MODEL_CATALOG, (t: ModelTemplate) => {
        this.chip(t.name, false, () => this.choose(t))
      }, (t: ModelTemplate): string => t.id)
      this.chip($r('app.string.ui_provider_manual'), true, () => this.choose())
    }.width('100%')
    this.help($r('app.string.ui_provider_manual_help'))
  }

  @Builder
  endpointInputs() {
    TextInput({ text: this.name, placeholder: $r('app.string.ui_provider_name') })
      .fontSize(15).backgroundColor(AppColors.fill).borderRadius(14)
      .onChange((value: string) => { this.name = value; this.changed(); })
    if (this.presetId === '') {
      TextInput({ text: this.baseUrl, placeholder: $r('app.string.ui_provider_endpoint_hint') })
        .fontSize(15).backgroundColor(AppColors.fill).borderRadius(14)
        .onChange((value: string) => this.setAddress(value))
    } else {
      if (this.preset()?.baseUrl.includes('{WorkspaceId}')) {
        this.help($r('app.string.ui_provider_workspace'))
        TextInput({ text: this.workspace, placeholder: $r('app.string.ui_provider_workspace_hint') })
          .fontSize(15).backgroundColor(AppColors.fill).borderRadius(14)
          .onChange((value: string) => {
            this.workspace = value;
            const preset: ModelTemplate | undefined = this.preset();
            if (preset) {
              this.setAddress(templateUrl(preset, value));
            }
          })
      }
      if (this.baseUrl) {
        this.help(this.baseUrl)
      }
    }
    if (this.baseUrl.trim().startsWith('http://')) {
      Text($r('app.string.ui_provider_http')).fontSize(13).fontColor(AppColors.amber)
    }
    if (this.editingId && !this.reuseKey()) {
      this.help($r('app.string.ui_provider_new_key'))
    }
    TextInput({ text: this.keyInput, placeholder: this.reuseKey() ? $r('app.string.ui_provider_keep_key') :
      $r('app.string.ui_provider_enter_key') })
      .type(InputType.Password).enableAutoFill(false).fontSize(15).backgroundColor(AppColors.fill).borderRadius(14)
      .onChange((value: string) => { this.keyInput = value; this.clearResults(); })
    Row({ space: 16 }) {
      if (this.presetId) {
        this.link($r('app.string.ui_provider_guide'), () => { this.openSite(); })
      }
      this.link($r('app.string.ui_provider_get_models'), () => { this.request('models'); })
    }.width('100%')
  }

  @Builder
  modelInputs() {
    this.help($r('app.string.ui_provider_model'))
    if (this.results.length > 12) {
      TextInput({ text: this.filter, placeholder: $r('app.string.ui_provider_filter') }).fontSize(14)
        .onChange((value: string) => { this.filter = value; this.limit = 18; })
    }
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
      ForEach(this.models().slice(0, this.limit), (item: string) => {
        this.chip(item, this.model === item && !this.showModelInput, () => {
          this.showModelInput = false;
          this.model = item;
          this.changed();
        })
      }, (item: string) => item + '/' + (this.model === item && !this.showModelInput ? 'on' : 'off'))
      if (this.models().length > this.limit) {
        this.chip($r('app.string.ui_provider_show_more'), false, () => { this.limit += 18; })
      }
      if (this.presetId || this.results.length) {
        this.chip($r('app.string.ui_provider_other_model'), this.showModelInput, () => {
          this.showModelInput = true;
          this.changed();
        })
      }
    }.width('100%')
    if (this.showModelInput) {
      TextInput({ text: this.model, placeholder: $r('app.string.ui_provider_model_hint') })
        .fontSize(15).backgroundColor(AppColors.fill).borderRadius(14)
        .onChange((value: string) => { this.model = value; this.changed(); })
    }
  }

  @Builder
  editor() {
    this.endpointInputs()
    this.modelInputs()
    this.link(this.balanceUrl && this.balancePath ? $r('app.string.ui_provider_balance_ready') :
      $r('app.string.ui_provider_balance'), () => { this.showBalance = !this.showBalance; })
    if (this.showBalance) {
      TextInput({ text: this.balanceUrl, placeholder: $r('app.string.ui_provider_balance_url') })
        .fontSize(14).backgroundColor(AppColors.fill).borderRadius(14)
        .onChange((value: string) => { this.balanceUrl = value; this.changed(); })
      TextInput({ text: this.balancePath, placeholder: $r('app.string.ui_provider_balance_path') })
        .fontSize(14).backgroundColor(AppColors.fill).borderRadius(14)
        .onChange((value: string) => { this.balancePath = value; this.changed(); })
      this.link($r('app.string.ui_provider_balance_test'), () => { this.request('balance'); })
    }
    if (this.editingId && !this.active) {
      Row() {
        Text($r('app.string.ui_provider_enable')).fontSize(15).fontColor(AppColors.text).layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.providerOn }).selectedColor(AppColors.primary)
          .onChange((enabled: boolean) => { this.providerOn = enabled; this.changed(); })
      }.width('100%')
    }
    this.help($r('app.string.ui_provider_contact'))
    if (this.editingId) {
      if (this.active) {
        this.help($r('app.string.ui_provider_primary_delete'))
      } else {
        SheetAction({ label: this.confirmDelete ? $r('app.string.ui_provider_delete_confirm') :
          $r('app.string.ui_provider_delete'), danger: true, secondary: true, available: !this.busy,
          run: (): void => this.remove() })
      }
    }
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        if (this.picking) {
          this.heading($r('app.string.ui_provider_add'))
        } else {
          if (!this.editingId) {
            this.link($r('app.string.ui_back_arrow'), () => { this.keyInput = ''; this.picking = true; })
          }
          this.heading(this.presetId ? this.name : (this.editingId ?
            $r('app.string.ui_provider_edit') : $r('app.string.ui_provider_new_custom')))
        }
        this.link($r('app.string.ui_cancel'), () => this.finish(''))
      }.width('100%')
      Scroll() {
        Column({ space: 12 }) {
          if (this.picking) {
            this.choices()
          } else {
            this.editor()
          }
        }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: 8 })
      }.layoutWeight(1).align(Alignment.TopStart).width('100%').scrollBar(BarState.Off)
      if (this.status) {
        Text(this.status).fontSize(13).lineHeight(18)
          .fontColor(this.failed ? AppColors.danger : AppColors.success).width('100%')
      }
      if (!this.picking) {
        Row({ space: 10 }) {
          Column() {
            SheetAction({ label: this.busy ? $r('app.string.ui_testing') : $r('app.string.ui_provider_test'),
              available: !this.busy, secondary: true, run: (): void => { this.request('test'); } })
          }.layoutWeight(1)
          Column() {
            SheetAction({ label: $r('app.string.ui_save'), available: !this.busy, run: (): void => this.save() })
          }.layoutWeight(1)
        }.width('100%')
      }
    }
    .width('100%').height('100%').padding({ top: this.picking ? 20 : 8, bottom: 24, left: 20, right: 20 })
  }
}
