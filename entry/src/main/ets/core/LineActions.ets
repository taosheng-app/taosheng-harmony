/**
 * 原话长按菜单的共享动作（对齐原版 SpeakerLines / LinePlayer 的行为）：
 *  - 复制这段：写系统剪贴板；
 *  - 修改文字：原子改 transcripts/<day>.jsonl 并标 textManual，被事件引用时给事件打「原话已改」；
 *  - 加入热词：2–20 字去重后原子写 hotwords.json；
 *  - 这是谁 / 输入名字、这是我、不是我：写回说话人并尽量从现有原声学习声纹；
 *  - 从这里播放的起始秒数：按转写 id 里的段起点毫秒换算。
 */
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { SegmentStore, TranscriptRow } from './SegmentStore';
import { MemoryStore } from './MemoryStore';
import { Labels } from './Labels';
import { Voiceprint } from './Voiceprint';
import { Hotwords } from './Hotwords';

function log(k: string, v: string | number): void {
  hilog.info(0x0001, 'TAOSHENG', '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

export interface EditLineOutcome {
  ok: boolean;
  changed: boolean;
  marked: number;
}

export interface HotwordOutcome {
  ok: boolean;
  exists: boolean;
  reason: string;
  word: string;
}

export class LineActions {
  /** 复制一段原话到系统剪贴板。 */
  static async copyText(text: string): Promise<boolean> {
    try {
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      await pasteboard.getSystemPasteboard().setData(data);
      return true;
    } catch (e) {
      log('line_copy_error', `${e}`);
      return false;
    }
  }

  /** 修改一句原话：空串或与原文相同不落盘；成功返回是否给事件打了「原话已改」。 */
  static saveText(ctx: common.Context, day: string, id: string, originalText: string,
    draft: string): EditLineOutcome {
    const next: string = draft.trim();
    if (next === '') {
      return { ok: false, changed: false, marked: 0 };
    }
    if (next === originalText.trim()) {
      return { ok: true, changed: false, marked: 0 };
    }
    const rowsBefore: TranscriptRow[] = SegmentStore.loadTranscripts(ctx, day);
    const ok: boolean = SegmentStore.setText(ctx, day, id, next);
    if (!ok) {
      return { ok: false, changed: false, marked: 0 };
    }
    // 对齐原版 TranscriptScreen.editLine：被事件引用时可直接去事件详情重新整理
    const marked: number = MemoryStore.markTranscriptEdited(ctx, day, [id], rowsBefore, Date.now());
    log('transcript_edit_save', `${id}:1:${marked}`);
    return { ok: true, changed: true, marked: marked };
  }

  /** 热词输入框的可用性（对齐 AddHotwordSheet：2–20 字且不在手动热词里）。 */
  static hotwordWord(draft: string): string {
    const w: string = draft.trim();
    return w.length > 20 ? w.substring(0, 20) : w;
  }

  static hotwordExists(draft: string): boolean {
    return Hotwords.words.includes(draft.trim());
  }

  static hotwordCanAdd(draft: string): boolean {
    const w: string = draft.trim();
    return w.length >= 2 && w.length <= 20 && !Hotwords.words.includes(w);
  }

  static addHotword(ctx: common.Context, draft: string): HotwordOutcome {
    const w: string = draft.trim();
    const exists: boolean = Hotwords.words.includes(w);
    const reason: string = Hotwords.add(ctx, w);
    return { ok: reason === '', exists: exists, reason: reason, word: w };
  }

  /** 可选人物名（含「我」）；声纹模块尚未初始化时尽力加载一次，失败也不阻断只改文字标注。 */
  static peopleNames(ctx: common.Context): string[] {
    try {
      if (!Voiceprint.ready) {
        Voiceprint.load(ctx);
      }
      const people = Voiceprint.listPeople();
      const out: string[] = [];
      for (let i = 0; i < people.length; i++) {
        if (people[i].name !== '') {
          out.push(people[i].name);
        }
      }
      if (out.indexOf('我') < 0) {
        out.unshift('我');
      }
      return out;
    } catch (e) {
      return ['我'];
    }
  }

  /**
   * 这是谁 / 输入名字：先创建/找到人物，再按原版「选一个人…会从还在的录音里学习这个人的声音」
   * 用现有分段音频尽量入声纹模板；即使原声不在，也一定把说话人名字写进原话。
   * 返回空串成功，否则为失败文案。
   */
  static assignPerson(ctx: common.Context, day: string, rowId: string, rawName: string,
    onlyThis: boolean = false): string {
    const name: string = rawName.trim();
    if (name === '') {
      return '请填写名字';
    }
    if (name.length > 30) {
      return '名字不能超过 30 个字';
    }
    try {
      if (!Voiceprint.ready) {
        Voiceprint.load(ctx);
      }
      if (name !== '我' && Voiceprint.names.indexOf(name) < 0) {
        const add = Voiceprint.addPerson(ctx, name);
        if (!add.ok) {
          return add.err !== '' ? add.err : '没保存成功，再试一次';
        }
      }
    } catch (e) {
      log('line_assign_vp_error', 1);
    }
    const result = Labels.mark(ctx, day, rowId, name, -1, -1, false, onlyThis, true);
    if (!result.ok) {
      return '没保存成功，再试一次';
    }
    return '';
  }

  static markMe(ctx: common.Context, day: string, rowId: string): boolean {
    const err: string = LineActions.assignPerson(ctx, day, rowId, '我');
    if (err !== '') {
      log('line_mark_me_fail', 1);
      return false;
    }
    return true;
  }

  static markNotMe(ctx: common.Context, day: string, rowId: string): boolean {
    const ok: boolean = Labels.clearIdentity(ctx, day, rowId, false, true);
    log('line_mark_not_me', `${rowId}:${ok ? 1 : 0}`);
    return ok;
  }

  static groupSize(ctx: common.Context, day: string, rowId: string): number {
    return Labels.groupSize(ctx, day, rowId);
  }

  static clearIdentity(ctx: common.Context, day: string, rowId: string, onlyThis: boolean = false): boolean {
    const ok: boolean = Labels.clearIdentity(ctx, day, rowId, onlyThis);
    log('line_clear_identity', `${rowId}:${ok ? 1 : 0}`);
    return ok;
  }

  /** 广播/加锁等场景下的行级检查：原声文件还在就返回路径。 */
  static segPathOf(ctx: common.Context, row: TranscriptRow): string {
    return SegmentStore.findSegment(ctx, row);
  }

  /** 从这句开始播时，段 WAV 内偏移（秒）；解析不出段起点时返回 0（从头播）。 */
  static startSecOf(row: TranscriptRow): number {
    let base: string = row.id;
    const hash: number = base.indexOf('#');
    if (hash >= 0) {
      base = base.substring(0, hash);
    }
    const parts: string[] = base.split('_');
    if (parts.length < 3) {
      return 0;
    }
    const epoch: number = Number(parts[parts.length - 2]);
    if (!(epoch > 0) || row.startMs <= epoch) {
      return 0;
    }
    const sec: number = (row.startMs - epoch) / 1000;
    return sec > 0 ? sec : 0;
  }
}