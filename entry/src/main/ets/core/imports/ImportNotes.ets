import { common } from '@kit.AbilityKit';
import { PromptPack } from '../../i18n/ContentLanguage';
import { Digest } from '../Digest';
import { DigestRun } from '../DigestRun';
import { TopicDigest, TopicInput } from '../TopicDigest';
import { FileUse } from '../FileUse';
import { ImportEntry } from './ImportRules';
import { ImportLibrary } from './ImportLibrary';
import { ImportManager, failureCode } from './ImportManager';
import { ImportProgress, ImportRecords, SavedNotes, groupId, settled } from './ImportRecords';

/** 一次只处理一组，失败后交还用户选择。未选择整理时不发起模型请求。 */
export class ImportNotes {
  private static running: boolean = false;
  private static group: string = '';

  static current(): string {
    return ImportNotes.group;
  }

  static request(ctx: common.Context, id: string, kind: string): void {
    if (!Digest.load(ctx)) {
      throw new Error('import_no_model');
    }
    ImportRecords.request(ctx, id, kind);
    ImportManager.touch();
    ImportNotes.tick(ctx);
  }

  static tick(ctx: common.Context): void {
    if (ImportNotes.running || DigestRun.running) {
      return;
    }
    ImportNotes.running = true;
    FileUse.during<void>(() => ImportNotes.drain(ctx)).catch(() => {
      // 索引读取或保存失败时保留原状态，不把未知的原话当空记录保存。
    }).finally(() => {
      ImportNotes.group = '';
      ImportNotes.running = false;
      ImportManager.touch();
    });
  }

  private static async drain(ctx: common.Context): Promise<void> {
    while (!DigestRun.running) {
      const all = ImportLibrary.load(ctx);
      if (!all.some((r: ImportEntry): boolean => r.organize && r.state === 'imported')) {
        return;
      }
      const records = ImportRecords.progress(ctx);
      let members: ImportProgress[] = [];
      for (const record of records.slice().reverse()) {
        if (record.entry.organize && settled(record)) {
          const group = ImportRecords.members(records, record.entry.id);
          if (group.every(settled)) {
            members = group;
            break;
          }
        }
      }
      if (!members.length) {
        return;
      }
      const first = members[0].entry;
      ImportNotes.group = groupId(first);
      ImportManager.touch();
      let error = '';
      let result: SavedNotes | undefined = undefined;
      try {
        result = await ImportNotes.generate(ctx, members);
      } catch (e) {
        const code = failureCode(e as Error);
        error = code === 'import_failed' ? 'import_notes' : code;
      }
      const latest = ImportLibrary.load(ctx);
      // 用户删除、撤回或修改了原话，旧任务不能覆盖新状态。
      const active = latest.filter((r: ImportEntry): boolean => groupId(r) === ImportNotes.group && r.organize);
      if (!active.length) {
        continue;
      }
      if (result) {
        const current = ImportRecords.members(ImportRecords.progress(ctx), first.id);
        if (!current.every(settled) ||
          result.fingerprint !== ImportRecords.fingerprint(current, ImportRecords.rows(ctx, current))) {
          result = undefined;
          error = 'import_changed';
        } else {
          ImportRecords.save(ctx, ImportNotes.group, result);
        }
      }
      for (const entry of active) {
        entry.organize = false;
        entry.notesError = error;
        if (result) {
          entry.summarizedAt = result.at;
        }
      }
      ImportLibrary.save(ctx, latest);
      ImportManager.touch();
    }
  }

  private static async generate(ctx: common.Context, group: ImportProgress[]): Promise<SavedNotes> {
    const rows = ImportRecords.rows(ctx, group);
    if (!rows.length) {
      throw new Error('import_no_text');
    }
    if (!Digest.load(ctx)) {
      throw new Error('import_no_model');
    }
    const fingerprint = ImportRecords.fingerprint(group, rows);
    const first = group[0].entry;
    const pack = new PromptPack(ctx);
    const raw = await Digest.run(ctx, rows, rows[0].day, [], [], [], false, undefined, false, rows, pack);
    const alive = ImportRecords.members(ImportRecords.progress(ctx), first.id);
    if (!alive.some((r: ImportProgress): boolean => r.entry.organize) ||
      ImportRecords.fingerprint(alive, ImportRecords.rows(ctx, alive)) !== fingerprint) {
      throw new Error('import_changed');
    }
    // 文件名可能有姓名或电话号码。标题和标记都不取自手机当时的现场记录。
    const input: TopicInput = { id: Number(first.id), name: '', kind: first.kind[0].toUpperCase() + first.kind.slice(1) };
    const notes = await TopicDigest.compose(ctx, input, raw, '', pack);
    if (!notes) {
      throw new Error('import_notes');
    }
    return { summary: notes.summary, provider: notes.provider, fingerprint: fingerprint, at: Date.now() };
  }
}
