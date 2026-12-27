import { AppColors } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { AgentLink } from '../../core/link/AgentLink';
import { AgentView, LinkState, emptyLinkState } from '../../core/link/LinkState';

export function canQuickOpen(state: LinkState): boolean {
  return state.active && state.agents.length > 0 && !state.pending && (!!state.opening || state.access === 'member');
}

export function quickTarget(state: LinkState): string {
  if (state.request) return state.request.id;
  const fresh = state.agents.filter((a: AgentView): boolean => !a.syncedUntil);
  if (fresh.length === 1) return fresh[0].id;
  return state.agents.length === 1 ? state.agents[0].id : '';
}

export function quickHint(state: LinkState): string {
  if (!canQuickOpen(state)) return UiLanguage.text($r('app.string.ui_al_pitch'));
  if (state.opening) {
    if (!state.online) return UiLanguage.text($r('app.string.ui_wx_agent_retry'));
    return state.opening.until === state.opening.latest ? UiLanguage.text($r('app.string.ui_wx_end')) : UiLanguage.text($r('app.string.ui_wx_agent_renew'));
  }
  if (state.request) return UiLanguage.text($r('app.string.ui_wx_agent_one'), [state.request.name || UiLanguage.text($r('app.string.ui_al_agent'))]);
  const target = quickTarget(state);
  if (target && state.agents.some((a: AgentView): boolean => a.id === target && !a.syncedUntil)) return UiLanguage.text($r('app.string.ui_wx_agent_initial'));
  if (state.agents.length > 1) return UiLanguage.text($r('app.string.ui_wx_agent_multi'), [String(state.agents.length)]);
  return UiLanguage.text($r('app.string.ui_wx_agent_all'));
}

@Component
export struct LinkGlyph {
  @Prop active: boolean = false;

  build() {
    Stack() {
      Row().width(19).height(2.2).rotate({ angle: -38 }).borderRadius(2)
        .backgroundColor(AppColors.primary).opacity(this.active ? 1 : 0.35)
      Circle({ width: 9.2, height: 9.2 }).fill(AppColors.primary).offset({ x: -7.2, y: 5.6 })
      Circle({ width: 9.2, height: 9.2 }).fill(AppColors.card).stroke(AppColors.primary).strokeWidth(2.2)
        .offset({ x: 7.2, y: -5.6 })
    }.width(40).height(40).backgroundColor(AppColors.primarySoft).borderRadius(12)
  }
}

@Component
export struct QuickLink {
  @Prop view: LinkState = emptyLinkState();
  @Link busy: boolean;
  @Link error: string;

  private async toggle(on: boolean): Promise<void> {
    const agent = AgentLink.current();
    if (!agent || this.busy || on === !!this.view.opening) return;
    this.error = '';
    this.busy = true;
    try {
      if (!on) {
        agent.close();
      } else {
        const state = agent.state();
        const id = quickTarget(this.view);
        if (!canQuickOpen(state) || state.opening || id !== quickTarget(state) ||
          this.view.agents.map((a: AgentView) => a.id).sort().join('/') !== state.agents.map((a: AgentView) => a.id).sort().join('/')) {
          this.error = UiLanguage.text($r('app.string.ui_wx_see_link'));
          return;
        }
        await agent.open(id, agent.review(id));
      }
    } catch (_) {
      this.error = UiLanguage.text($r('app.string.ui_wx_see_link'));
    } finally { this.busy = false; }
  }

  build() {
    if (this.busy) {
      LoadingProgress().width(26).height(26)
    } else {
      Toggle({ type: ToggleType.Switch, isOn: !!this.view.opening }).selectedColor(AppColors.primary)
        .accessibilityText(this.view.opening ? $r('app.string.ui_wx_end_now') : $r('app.string.ui_wx_quick'))
        .onChange((on: boolean) => { this.toggle(on); })
    }
  }
}
