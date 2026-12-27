import { Modules, Part } from '../../core/modules/Modules';
import { common } from '@kit.AbilityKit';
import { AsrRouter, ASR_CUSTOM, ASR_DOUBAO, ASR_LOCAL, ASR_OFFICIAL } from '../../core/AsrRouter';
import { AppFlags } from '../../core/Settings';
import { OfficialAccount } from '../../core/official/OfficialAccount';
import { OFFICIAL_MODEL } from '../../core/official/OfficialChat';
import { Providers, ProviderRec } from '../../core/Providers';
import { RedoEstimate, RedoOutcome, REDO_DIGEST, REDO_MERGE, REDO_TRANS, REDO_TRANS_DIGEST } from '../../core/Redo';
import { UiLanguage } from '../../i18n/UiLanguage';

/** 传给 ArkUI 的只含可见信息。不得将 ProviderRec、密钥或服务地址放入组件状态。 */
export interface RedoChoice {
  id: string;
  title: string;
  note: string;
  ready: boolean;
  current: boolean;
}

export const LOCAL_MERGE: string = 'merge:on-device';

export function speechChoices(ctx: common.Context): RedoChoice[] {
  const choices: RedoChoice[] = [];
  for (const id of [ASR_LOCAL, ASR_OFFICIAL, ASR_CUSTOM, ASR_DOUBAO]) {
    if (!Modules.speechSources().includes(id)) continue;
    const ready = AsrRouter.ready(ctx, id);
    const current: boolean = id === AsrRouter.current();
    const label: Resource = id === ASR_OFFICIAL ? $r('app.string.ui_oc_asr') : id === ASR_LOCAL ? $r('app.string.ui_redo_offline') :
      (id === ASR_DOUBAO ? $r('app.string.ui_redo_doubao') :
        (AppFlags.asrApi === 'qwen' ? $r('app.string.ui_redo_bailian') : $r('app.string.ui_asr_cloud')));
    const note: string[] = [];
    if (current) {
      note.push(UiLanguage.text($r('app.string.ui_redo_normal_asr')));
    }
    if (!ready) {
      note.push(UiLanguage.text($r('app.string.ui_redo_unset')));
    } else {
      note.push(UiLanguage.text(id === ASR_OFFICIAL ? $r('app.string.ui_oc_asr_one') : id === ASR_LOCAL ? $r('app.string.ui_redo_offline_note') :
        $r('app.string.ui_redo_cloud_note')));
      if (id === ASR_DOUBAO && AppFlags.doubaoFallback) {
        note.push(UiLanguage.text($r('app.string.ui_redo_doubao_fallback')));
      }
    }
    choices.push({ id: id, title: UiLanguage.text(label), note: note.join(' · '), ready: ready, current: current });
  }
  return choices;
}

export function modelChoices(ctx: common.Context, merge: boolean, preferLocal: boolean): RedoChoice[] {
  Providers.load(ctx);
  const enabled: ProviderRec[] = Modules.has(Part.Models) ? Providers.ordered() : [];
  const choices: RedoChoice[] = [];
  const readyIds = new Set<string>(enabled.map((r: ProviderRec): string => r.id));
  const account = OfficialAccount.get(ctx);
  const available = account.accepted && !account.removed && !account.paused('digest') && account.wallet.revision >= 0;
  const official = Modules.has(Part.Digest) && (account.selected('digest') || account.paused('digest'));
  const local: boolean = merge && (preferLocal || (enabled.length === 0 && !official));
  if (merge) {
    choices.push({ id: LOCAL_MERGE, title: UiLanguage.text($r('app.string.ui_redo_edit_local')),
      note: UiLanguage.text($r('app.string.ui_redo_edit_local_note')), ready: true, current: local });
  }
  if (Modules.has(Part.Digest)) {
    choices.push({ id: OFFICIAL_MODEL, title: UiLanguage.text($r('app.string.ui_oc_chat_service')),
      note: available ? UiLanguage.text($r('app.string.ui_oc_text_one')) : UiLanguage.text($r('app.string.ui_redo_unset')), ready: available, current: official && !local });
  }
  if (!Modules.has(Part.Models)) return choices;
  const ordered = enabled.concat(Providers.items.filter((r: ProviderRec): boolean => !readyIds.has(r.id)));
  for (const provider of ordered) {
    const ready = readyIds.has(provider.id);
    const primary: boolean = !official && provider.id === enabled[0]?.id;
    const note: string = ready ? (primary ? UiLanguage.text($r('app.string.ui_redo_normal_llm')) : '') :
      UiLanguage.text(provider.enabled ? $r('app.string.ui_redo_unset') : $r('app.string.ui_provider_off'));
    const title: string = provider.model && provider.model !== provider.name ?
      `${provider.name} · ${provider.model}` : provider.name;
    choices.push({ id: provider.id, title: title, note: note, ready: ready, current: primary && !local });
  }
  return choices;
}

export function canRedo(scope: string, estimate: RedoEstimate | undefined, speech: RedoChoice[], source: string,
  models: RedoChoice[], model: string): boolean {
  if (estimate === undefined || estimate.lines === 0) {
    return false;
  }
  if (scope === REDO_MERGE && (estimate.mergeReason || estimate.events < 2)) {
    return false;
  }
  if (scope === REDO_TRANS || scope === REDO_TRANS_DIGEST) {
    if (estimate.parts <= estimate.expiredParts || !speech.some((r: RedoChoice): boolean => r.id === source && r.ready)) {
      return false;
    }
  } else if (scope !== REDO_DIGEST && scope !== REDO_MERGE) {
    return false;
  }
  return scope === REDO_TRANS || models.some((r: RedoChoice): boolean => r.id === model && r.ready);
}

export function redoDuration(ms: number): string {
  const seconds: number = Math.max(1, Math.ceil(ms / 1000));
  return seconds < 60 ? UiLanguage.text($r('app.string.ui_redo_seconds'), [`${seconds}`]) :
    UiLanguage.text($r('app.string.ui_redo_minutes'), [`${Math.ceil(seconds / 60)}`]);
}

export function redoResult(out: RedoOutcome, scope: string, count: number): string {
  const parts: string[] = [];
  if (scope === REDO_TRANS) {
    parts.push(UiLanguage.text($r('app.string.ui_redo_done_parts'), [`${out.parts}`]));
  } else if (scope === REDO_MERGE) {
    parts.push(UiLanguage.text($r('app.string.ui_redo_done_merge'), [`${count}`]));
  } else {
    parts.push(UiLanguage.text($r('app.string.ui_redo_done_count'), [`${out.events}`]));
  }
  if (out.expired > 0) {
    parts.push(UiLanguage.text($r('app.string.ui_redo_done_skip'), [`${out.expired}`]));
  }
  if (out.items > 0) {
    parts.push(UiLanguage.text($r('app.string.ui_redo_done_items'), [`${out.items}`]));
  }
  return parts.join(' · ');
}
