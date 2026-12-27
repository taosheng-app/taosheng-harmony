import { Modules, Part } from '../../core/modules/Modules';
import { Access, Feature } from '../../core/access/Access';
import { common } from '@kit.AbilityKit';
import { OfficialAccount } from '../../core/official/OfficialAccount';
import { AppColors, AppMetrics, SectionCard } from '../../common/AppUi';
import { AppMotion } from '../../common/AppMotion';
import { Providers, ProviderRec } from '../../core/Providers';
import { AppFlags, Settings } from '../../core/Settings';
import { Digest } from '../../core/Digest';
import { BalanceMonitor, reminderAmount } from '../../core/BalanceMonitor';
import { balanceAllowed } from '../../core/ModelOptions';
import { UiLanguage } from '../../i18n/UiLanguage';
import { ProviderEditor } from './ProviderEditor';

interface ProviderRow {
  id: string;
  name: string;
  model: string;
  enabled: boolean;
  canQuery: boolean;
}

/** 设置和搜索进入的独立页共用。列表状态不保存密钥，所有变更只通过 Providers 写入。 */
@Component
export struct ProviderCard {
  onOfficial: () => void = () => {};
  onChanged: () => void = () => {};
  @State rows: ProviderRow[] = [];
  @StorageProp('officialAccountRefresh') @Watch('serviceStatus') accountRefresh: number = 0;
  @State summary: ResourceStr = $r('app.string.ui_oc_none');
  @State hasOfficial: boolean = false;
  @State primary: string = '';
  @State usable: number = 0;
  @State failover: boolean = true;
  @State lastSwitch: string = '';
  @State readFailed: boolean = false;
  @State editingId: string = '';
  @State open: boolean = false;
  @State picking: boolean = false;
  @State fetching: boolean = false;
  @State threshold: number = 0;
  @State editThreshold: boolean = false;
  @State amount: string = '';
  @State balance: ResourceStr = '';
  @State status: ResourceStr = '';
  @StorageProp('uiLocale') @Watch('refreshLocale') locale: string = 'zh-Hans';
  private revision: number = 0;

  aboutToAppear(): void {
    this.load();
  }

  aboutToDisappear(): void {
    this.revision++;
    this.open = false;
  }

  private refreshLocale(): void {
    this.load();
    this.status = '';
  }

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  private serviceStatus(): void {
    try {
      const a = OfficialAccount.get(this.ctx());
      const digest = a.selected('digest');
      const ask = a.selected('ask');
      this.hasOfficial = digest || ask;
      this.summary = a.needsReview ? $r('app.string.ui_oc_paused') : digest ? (ask ? $r('app.string.ui_oc_both') : $r('app.string.ui_oc_digest_on')) :
        (ask ? $r('app.string.ui_oc_ask_on') : $r('app.string.ui_oc_none'));
    } catch (_) { this.summary = $r('app.string.ui_of_local'); }
  }

  private load(): void {
    this.serviceStatus();
    this.revision++;
    this.balance = '';
    this.fetching = false;
    Providers.load(this.ctx());
    this.readFailed = Providers.readFailed;
    const ordered: ProviderRec[] = Providers.ordered();
    this.primary = ordered[0]?.id ?? '';
    this.usable = ordered.length;
    this.threshold = BalanceMonitor.amount(this.ctx(), ordered[0]);
    this.editThreshold = false;
    const rest: ProviderRec[] = Providers.items.filter((r: ProviderRec): boolean =>
      !ordered.some((active: ProviderRec) => active.id === r.id));
    this.rows = ordered.concat(rest).map((r: ProviderRec): ProviderRow => {
      return { id: r.id, name: r.name, model: r.model, enabled: r.enabled && !!r.apiKey,
        canQuery: balanceAllowed(r.baseUrl, r.balanceUrl ?? '', r.balancePath ?? '') };
    });
    this.failover = AppFlags.digestFailover;
    this.lastSwitch = Providers.lastSwitchText();
  }

  private refresh(status: ResourceStr): void {
    Digest.refreshProviders(this.ctx());
    this.load();
    this.status = status;
    this.onChanged();
  }

  private choose(row: ProviderRow): void {
    if (!row.enabled) {
      this.show(row.id);
    } else if (row.id !== this.primary) {
      if (Providers.setPrimary(this.ctx(), row.id)) {
        this.refresh(UiLanguage.text($r('app.string.ui_provider_switch'), [row.name]));
      } else {
        this.status = $r('app.string.ui_provider_load_error');
      }
    }
  }

  private show(id: string): void {
    this.status = '';
    this.editingId = id;
    this.picking = !id;
    this.open = true;
  }

  private saveAmount(): void {
    const amount: number = reminderAmount(this.amount);
    const row: ProviderRec | undefined = Providers.ordered()[0];
    if (amount < 0) {
      this.status = $r('app.string.ui_provider_alert_invalid');
    } else if (row && row.id === this.primary && BalanceMonitor.save(this.ctx(), row, amount)) {
      this.status = $r('app.string.ui_saved');
      this.editThreshold = false;
      this.threshold = amount;
      if (amount > 0) {
        BalanceMonitor.tick(this.ctx());
      }
    } else {
      this.status = $r('app.string.ui_provider_load_error');
    }
  }

  private async queryBalance(): Promise<void> {
    const row: ProviderRec | undefined = Providers.byId(this.primary);
    if (!row || this.fetching) {
      return;
    }
    const ticket: number = this.revision;
    this.fetching = true;
    this.balance = '';
    try {
      const value: string = await BalanceMonitor.query(this.ctx(), row);
      if (ticket === this.revision) {
        this.balance = value ? UiLanguage.text($r('app.string.ui_provider_balance_value'), [value]) :
          $r('app.string.ui_provider_balance_failed');
      }
    } catch (e) {
      if (ticket === this.revision) {
        this.balance = $r('app.string.ui_provider_balance_failed');
      }
    } finally {
      if (ticket === this.revision) {
        this.fetching = false;
      }
    }
  }

  @Builder
  editor() {
    ProviderEditor({ editingId: this.editingId, picking: $picking, finish: (message: ResourceStr): void => {
      this.open = false;
      if (message !== '') {
        this.refresh(message);
      }
    } })
  }

  @Builder
  row(item: ProviderRow, index: number) {
    Row({ space: 6 }) {
      Row({ space: 10 }) {
        Text(item.id === this.primary ? '●' : '○').fontSize(18)
          .fontColor(item.id === this.primary ? AppColors.primary : AppColors.faint)
        Column({ space: 3 }) {
          Text(item.name).fontSize(15).lineHeight(21).fontColor(AppColors.text).fontWeight(FontWeight.Medium)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(item.model).fontSize(13).lineHeight(18).fontColor(AppColors.sub)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.layoutWeight(1).padding({ top: 8, bottom: 8 }).clickEffect(AppMotion.press()).onClick(() => this.choose(item))
      if (!item.enabled) {
        Text($r('app.string.ui_provider_off')).fontSize(12).fontColor(AppColors.faint)
      } else if (item.id === this.primary) {
        Text($r('app.string.ui_provider_primary')).fontSize(12).fontColor(AppColors.primary)
      } else if (this.failover) {
        if (index > 1) {
          Text($r('app.string.ui_provider_priority')).fontSize(12).fontColor(AppColors.primary)
            .constraintSize({ minHeight: 40 }).onClick(() => {
              if (Providers.moveUp(this.ctx(), item.id)) {
                this.refresh('');
              } else {
                this.status = $r('app.string.ui_provider_load_error');
              }
            })
        }
        if (index <= 2) {
          Text(UiLanguage.text($r('app.string.ui_provider_backup'), [index.toString()]))
            .fontSize(12).fontColor(AppColors.sub)
        }
      }
      Text('›').fontSize(22).textAlign(TextAlign.Center).fontColor(AppColors.faint).width(36).height(44)
        .accessibilityText($r('app.string.ui_provider_edit')).clickEffect(AppMotion.press()).onClick(() => this.show(item.id))
    }.width('100%')
  }

  @Builder
  reminder() {
    Row({ space: 8 }) {
      Text($r('app.string.ui_provider_alert')).fontSize(15).fontColor(AppColors.sub).layoutWeight(1)
      Text(this.threshold > 0 ? UiLanguage.text($r('app.string.ui_provider_alert_line'), [this.threshold.toString()]) :
        $r('app.string.ui_provider_alert_off')).fontSize(14).fontColor(AppColors.text)
      Text(this.editThreshold ? '⌄' : '›').fontSize(17).fontColor(AppColors.faint)
    }.width('100%').constraintSize({ minHeight: 42 }).clickEffect(AppMotion.press()).onClick(() => {
      this.amount = this.threshold.toString();
      this.status = '';
      this.editThreshold = !this.editThreshold;
    })
    if (this.editThreshold) {
      Text($r('app.string.ui_provider_alert_info')).fontSize(13).lineHeight(19).fontColor(AppColors.sub).width('100%')
      Row({ space: 12 }) {
        TextInput({ text: this.amount, placeholder: $r('app.string.ui_provider_alert_input') })
          .type(InputType.NUMBER_DECIMAL).fontSize(15).layoutWeight(1).backgroundColor(AppColors.fill)
          .onChange((value: string) => { this.amount = value; this.status = ''; })
        Text($r('app.string.ui_cancel')).fontSize(14).fontColor(AppColors.sub)
          .onClick(() => { this.editThreshold = false; this.status = ''; })
        Text($r('app.string.ui_save')).fontSize(15).fontColor(AppColors.primary)
          .onClick(() => this.saveAmount())
      }.width('100%')
    }
  }

  build() {
    Column({ space: AppMetrics.gap }) {
      SectionCard({ title: $r('app.string.ui_provider_title'), hint: $r('app.string.ui_provider_help'), stacked: true }) {
        if (this.readFailed) {
          Text($r('app.string.ui_provider_locked')).fontSize(14).lineHeight(20).fontColor(AppColors.danger)
          Text($r('app.string.ui_try_again')).fontSize(15).fontColor(AppColors.primary).onClick(() => this.load())
        } else {
          if (this.rows.length === 0) {
            Text($r('app.string.ui_provider_empty')).fontSize(14).lineHeight(20).fontColor(AppColors.sub).width('100%')
          }
          ForEach(this.rows, (item: ProviderRow, index: number) => {
            if (index > 0) {
              Divider().color(AppColors.line).strokeWidth(0.5)
            }
            this.row(item, index)
          }, (item: ProviderRow, index: number) => `${index}${item.id}/${item.name}/${item.model}/${item.enabled}/${this.locale}`)
          if (Modules.has(Part.Digest) || Modules.has(Part.Ask)) {
            if (this.rows.length > 0) {
              Divider().color(AppColors.line).strokeWidth(0.5)
            }
            Row({ space: 10 }) {
              Column({ space: 3 }) {
                Text($r('app.string.ui_sm_official')).fontSize(15).fontWeight(500).fontColor(AppColors.text)
                Text(this.summary).fontSize(13).lineHeight(18).fontColor(AppColors.sub).maxLines(2)
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Text($r('app.string.ui_oc_manage_use')).fontSize(14).fontColor(AppColors.primary).padding(6)
            }.width('100%').constraintSize({ minHeight: 50 }).onClick(this.onOfficial)
          }
          if (this.rows.length && this.rows[0].canQuery && this.primary !== '') {
            Row({ space: 10 }) {
              Text(this.balance).fontSize(13).lineHeight(18).fontColor(AppColors.sub).layoutWeight(1)
              Text(this.fetching ? $r('app.string.ui_loading') : $r('app.string.ui_provider_balance_refresh'))
                .fontSize(14).fontColor(AppColors.primary).enabled(!this.fetching).padding({ top: 8, bottom: 8 })
                .onClick(() => { this.queryBalance(); })
            }.width('100%')
          }
          if (this.rows.length && this.rows[0].canQuery && this.primary !== '') {
            this.reminder()
          }
          if (this.status !== '') {
            Text(this.status).fontSize(13).lineHeight(18).fontColor(AppColors.sub).width('100%')
          }
          Row({ space: 10 }) {
            Column({ space: 4 }) {
              Text($r('app.string.ui_provider_fallback')).fontSize(15).fontColor(AppColors.text)
              Text(!this.failover ? $r('app.string.ui_provider_fallback_off') : this.usable < 2 ?
                $r('app.string.ui_provider_backup_add') : $r('app.string.ui_provider_fallback_tip'))
                .fontSize(13).lineHeight(18).fontColor(AppColors.sub)
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.failover }).selectedColor(AppColors.primary)
              .onChange((on: boolean) => {
                if (this.failover !== on) {
                  Settings.saveDigestFailover(this.ctx(), on);
                  this.refresh('');
                }
              })
          }.width('100%')
          if (this.failover && this.lastSwitch !== '') {
            Text(this.lastSwitch).fontSize(12).lineHeight(17).fontColor(AppColors.amber).width('100%')
          }
          Text($r('app.string.ui_provider_add_button')).fontSize(15).fontWeight(FontWeight.Medium)
            .fontColor(AppColors.primary).textAlign(TextAlign.Center)
            .width('100%').constraintSize({ minHeight: 44 }).borderRadius(16).backgroundColor(AppColors.primarySoft)
            .enabled(Access.canUse(Feature.CustomModel))
            .clickEffect(AppMotion.press()).onClick(() => this.show(''))
            .bindSheet($$this.open, this.editor(), {
              height: this.picking ? 462 : SheetSize.LARGE, dragBar: true, showClose: false, backgroundColor: AppColors.card,
            })
          Text($r('app.string.ui_provider_secure')).fontSize(12).lineHeight(17).fontColor(AppColors.faint).width('100%')
        }
      }
    }.width('100%')
  }
}
