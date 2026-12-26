import { common } from '@kit.AbilityKit';
import { AppColors } from '../../common/AppUi';
import { Retention } from '../../core/Retention';
import { Storage } from '../../core/Storage';
import { CleanupPlan, CleanupResult, StorageCleanup } from '../../core/StorageCleanup';
import { UiLanguage } from '../../i18n/UiLanguage';

export function cleanupText(result: CleanupResult): string {
  if (result.blocked) {
    return UiLanguage.text($r('app.string.ui_store_blocked'));
  }
  const done: string = UiLanguage.text($r('app.string.ui_store_removed'),
    [result.removed.toString(), Storage.human(result.bytes)]);
  return done + (result.skipped || result.failed ? ' ' + UiLanguage.text($r('app.string.ui_store_skipped'),
    [result.skipped.toString(), result.failed.toString()]) : '');
}

export function cleanupPrompt(plan: CleanupPlan): string {
  if (plan.blocked) {
    return UiLanguage.text($r('app.string.ui_store_blocked'));
  }
  const body: string = plan.segs ? UiLanguage.text($r('app.string.ui_store_remove_preview'),
    [plan.segs.toString(), Storage.human(plan.bytes)]) : UiLanguage.text($r('app.string.ui_store_none'));
  return body + (plan.starSegs > 0 ? '\n' + UiLanguage.text($r('app.string.ui_store_star_saved'),
    [plan.starSegs.toString()]) : '');
}

export function reviewCleanup(ctx: common.UIAbilityContext, plan: CleanupPlan, hint: Resource,
  done: (message: string) => void): void {
  if (plan.blocked || !plan.segs) {
    done(cleanupPrompt(plan));
    return;
  }
  AlertDialog.show({
    title: $r('app.string.ui_store_confirm'),
    message: UiLanguage.text(hint) + '\n\n' + cleanupPrompt(plan),
    primaryButton: { value: $r('app.string.ui_cancel'), action: () => {} },
    secondaryButton: {
      value: $r('app.string.ui_store_clean'), fontColor: AppColors.danger,
      action: () => {
        if (plan.kind === 'audio' && Retention.load(ctx).keepStarred !== plan.keepStarred) {
          done(UiLanguage.text($r('app.string.ui_store_protection_changed')));
          return;
        }
        const result = plan.kind === 'segments' ? Retention.apply(ctx, plan) : StorageCleanup.apply(ctx, plan);
        done(cleanupText(result));
      },
    },
  });
}
