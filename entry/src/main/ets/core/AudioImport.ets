import { common } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { UiLanguage } from '../i18n/UiLanguage';
import { ImportManager, failureCode } from './imports/ImportManager';
import { IMPORT_EXTENSIONS, displayName } from './imports/ImportRules';

export interface ImportFailure {
  name: string;
  code: string;
}

export interface ReceivedBatch {
  added: string[];
  duplicates: string[];
  failed: ImportFailure[];
}

export const PICK_LIMIT: number = 50;

/** 选择器和系统分享共用。逐件复制、校验、去重，任一件失败不丢其它文件。 */
export async function receiveRecordings(ctx: common.Context, uris: string[],
  progress?: (index: number, count: number) => void): Promise<ReceivedBatch> {
  const batch: ReceivedBatch = { added: [], duplicates: [], failed: [] };
  if (uris.length > PICK_LIMIT) {
    throw new Error('import_invalid_choice');
  }
  for (let i = 0; i < uris.length; i++) {
    progress?.(i + 1, uris.length);
    try {
      const result = await ImportManager.receive(ctx, uris[i]);
      if (result.duplicate) {
        batch.duplicates.push(result.entry.id);
      } else {
        batch.added.push(result.entry.id);
      }
    } catch (e) {
      batch.failed.push({ name: displayName(uris[i]), code: failureCode(e as Error) });
    }
  }
  return batch;
}

export async function selectRecordings(ctx: common.UIAbilityContext,
  progress: (index: number, count: number) => void): Promise<ReceivedBatch> {
  const opts = new picker.DocumentSelectOptions();
  opts.maxSelectNumber = PICK_LIMIT;
  opts.fileSuffixFilters = [UiLanguage.text($r('app.string.ui_imp_filter')) +
    '|.' + IMPORT_EXTENSIONS.join(',.')];
  const uris = await new picker.DocumentViewPicker(ctx).select(opts);
  return receiveRecordings(ctx, uris, progress);
}
