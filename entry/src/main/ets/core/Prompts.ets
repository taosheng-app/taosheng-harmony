/**
 * D4 提示词模板：对齐原版 prompts/（digest/review 可改、可恢复默认、缺占位符不放行），
 * 额外补版本快照：每次保存把上一版存进 prompts/history/，可看、可回退。
 * 默认文本来自 rawfile（digest.md / review.md），改过的落 files/prompts/<id>.md。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from './AtomicFile';
import { PromptPack } from '../i18n/ContentLanguage';
import { hilog } from '@kit.PerformanceAnalysisKit';

function log(k: string, v: string | number): void {
  hilog.info(0x0001, 'TAOSHENG', '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

function ensureDir(path: string): void {
  if (!fileIo.accessSync(path)) {
    fileIo.mkdirSync(path, true);
  }
}

export interface PromptItem {
  id: string;
  title: string;
  desc: string;
  text: string;
  customized: boolean;
  placeholders: string[];
}

export interface PromptVersion {
  id: string;
  at: number;
  len: number;
  stamp: string;
  customized: boolean;
}

/** 版本号用 8 位内容指纹：同一份文本同一版本，改动一位就变，比自增号更能对上“产出是哪版提示词”。 */
export function promptStamp(text: string): string {
  let h: number = 5381;
  for (let i = 0; i < text.length; i++) {
    h = ((h * 33) ^ text.charCodeAt(i)) >>> 0;
  }
  let s: string = h.toString(16);
  while (s.length < 8) {
    s = `0${s}`;
  }
  return s;
}

export class Prompts {
  static readonly IDS: string[] = ['digest', 'review', 'ask', 'things', 'night_week', 'merge'];

  static title(id: string): string {
    if (id === 'digest') {
      return '整理成事件';
    }
    if (id === 'review') {
      return '每日回顾';
    }
    if (id === 'things') return '找东西放哪了';
    if (id === 'night_week') return '夜里周报';
    if (id === 'merge') return '合并成一条';
    return id === 'ask' ? '问问' : id;
  }

  static desc(id: string): string {
    if (id === 'digest') {
      return '把转写原话整理成事件和提取项';
    }
    if (id === 'review') {
      return '根据已整理的事件生成每日回顾';
    }
    if (id === 'things') return '从新原话中找物品位置与借还记录';
    if (id === 'night_week') return '只润色统计数字，不作医疗结论';
    if (id === 'merge') return '把分开记的几件事合成一件';
    return id === 'ask' ? '检索记忆并回答问题' : '';
  }

  /** 占位符是运行时才能填的变量；改模板时不能删，否则那一段会缺内容。 */
  static required(id: string): string[] {
    if (id === 'things') return ['{{CALENDAR}}'];
    if (id === 'digest' || id === 'merge') {
      return ['{{APP_NAME}}', '{{CALENDAR}}'];
    }
    if (id === 'review') {
      return ['{{APP_NAME}}'];
    }
    if (id === 'ask') {
      return ['{{TODAY}}'];
    }
    return [];
  }

  private static dir(ctx: common.Context): string {
    const p: string = `${ctx.filesDir}/prompts`;
    ensureDir(p);
    return p;
  }

  private static histDir(ctx: common.Context): string {
    const p: string = `${ctx.filesDir}/prompts/history`;
    ensureDir(p);
    return p;
  }

  private static filePath(ctx: common.Context, id: string): string {
    if (!/^[a-z_]+$/.test(id)) {
      throw new Error('Invalid template name');
    }
    const path: string = `${Prompts.dir(ctx)}/${id}.md`;
    AtomicFile.recover(path);
    return path;
  }

  static defaultText(ctx: common.Context, id: string, pack: PromptPack = new PromptPack(ctx)): string {
    return pack.template(id);
  }

  static customized(ctx: common.Context, id: string): boolean {
    return fileIo.accessSync(Prompts.filePath(ctx, id));
  }

  /**
   * 磁盘上的覆盖文件可能是从备份恢复、或被人手工改过的，不能只信 UI 保存那一道校验：
   * 缺占位符/空文本一律回落到内置默认，并留一条日志，免得上线后静默丢掉一天的内容。
   */
  static text(ctx: common.Context, id: string, pack: PromptPack = new PromptPack(ctx)): string {
    const p: string = Prompts.filePath(ctx, id);
    if (fileIo.accessSync(p)) {
      try {
        const t: string = AtomicFile.readText(p);
        if (t.trim() !== '' && Prompts.missing(t, id).length === 0) {
          return t;
        }
        log('prompt_invalid_override', `${id}:${Prompts.missing(t, id).join(',') || 'empty'}`);
      } catch (e) {
        log('prompt_read_error', `${id}:${e}`);
      }
    }
    return Prompts.defaultText(ctx, id, pack);
  }

  /** 返回缺失的必需占位符；空数组表示可用。 */
  static missing(text: string, id: string): string[] {
    const out: string[] = [];
    if (text.trim() === '') {
      return ['<empty>'];
    }
    const req: string[] = Prompts.required(id);
    for (let i = 0; i < req.length; i++) {
      if (!text.includes(req[i])) {
        out.push(req[i]);
      }
    }
    return out;
  }

  static stamp(ctx: common.Context, id: string): string {
    return promptStamp(Prompts.text(ctx, id));
  }

  static list(ctx: common.Context): PromptItem[] {
    const out: PromptItem[] = [];
    for (let i = 0; i < Prompts.IDS.length; i++) {
      const id: string = Prompts.IDS[i];
      out.push({
        id: id,
        title: Prompts.title(id),
        desc: Prompts.desc(id),
        text: Prompts.text(ctx, id),
        customized: Prompts.customized(ctx, id),
        placeholders: Prompts.required(id),
      });
    }
    return out;
  }

  /** 返回 '' 表示成功，否则是给人看的原因。 */
  static save(ctx: common.Context, id: string, text: string): string {
    if (text.trim() === '') {
      return '指令模板不能为空';
    }
    const need: string[] = Prompts.required(id);
    for (let i = 0; i < need.length; i++) {
      if (!text.includes(need[i])) {
        return `缺少 ${need[i]}，${Prompts.title(id)}时会用到`;
      }
    }
    let cur: string = '';
    try {
      const path: string = Prompts.filePath(ctx, id);
      if (fileIo.accessSync(path)) {
        cur = AtomicFile.readText(path);
        if (!cur.trim()) {
          return '暂时无法读取已有指令，未覆盖原文件';
        }
      }
    } catch (e) {
      return '暂时无法读取已有指令，未覆盖原文件';
    }
    try {
      const def: string = Prompts.defaultText(ctx, id);
      const path: string = Prompts.filePath(ctx, id);
      if (cur === text && text.trim() !== def.trim()) {
        return '';
      }
      if (cur !== '') {
        Prompts.snapshot(ctx, id, cur);
      }
      if (text.trim() === def.trim()) {
        if (cur !== '') {
          fileIo.unlinkSync(path);
        }
      } else {
        AtomicFile.writeText(path, text);
      }
      log('prompt_saved', `${id}:${text.length}:${promptStamp(text)}`);
      return '';
    } catch (e) {
      log('prompt_save_error', id);
      return '模板保存失败，请重试';
    }
  }

  /** 重置之前必须读全并保存旧模板，读写失败时不触碰原件。 */
  static reset(ctx: common.Context, id: string): string {
    try {
      return Prompts.save(ctx, id, Prompts.defaultText(ctx, id));
    } catch (e) {
      return '恢复默认模板失败，请重试';
    }
  }

  private static snapshot(ctx: common.Context, id: string, text: string): void {
    const dir: string = Prompts.histDir(ctx);
    let at: number = Date.now();
    while (fileIo.accessSync(`${dir}/${id}-${at}.md`)) {
      at++;
    }
    const idx: string = `${dir}/index.jsonl`;
    const old: string = AtomicFile.readText(idx);
    const line: string = JSON.stringify({
      id: id, at: at, len: text.length, stamp: promptStamp(text), customized: true,
    } as PromptVersion);
    AtomicFile.writeText(`${dir}/${id}-${at}.md`, text);
    AtomicFile.writeText(idx, `${old}${old && !old.endsWith('\n') ? '\n' : ''}${line}\n`);
  }

  static versions(ctx: common.Context, id: string): PromptVersion[] {
    const idx: string = `${Prompts.histDir(ctx)}/index.jsonl`;
    if (!fileIo.accessSync(idx)) {
      return [];
    }
    const out: PromptVersion[] = [];
    try {
      const lines: string[] = AtomicFile.readText(idx).split('\n');
      for (let i = lines.length - 1; i >= 0; i--) {
        const t: string = lines[i].trim();
        if (t === '') {
          continue;
        }
        try {
          const v: PromptVersion = JSON.parse(t) as PromptVersion;
          if (v.id === id) {
            out.push(v);
          }
        } catch (pe) {
          log('prompt_version_bad', pe);
        }
      }
    } catch (e) {
      log('prompt_versions_error', `${e}`);
    }
    return out;
  }

  static versionText(ctx: common.Context, id: string, at: number): string {
    const p: string = `${Prompts.histDir(ctx)}/${id}-${at}.md`;
    if (!fileIo.accessSync(p)) {
      return '';
    }
    try {
      return AtomicFile.readText(p);
    } catch (e) {
      log('prompt_ver_read_error', `${id}:${at}`);
      return '';
    }
  }

  /** 回退到某个历史版本：回退前先把当前版本也快照一份，回退本身也可以再撤。 */
  static restore(ctx: common.Context, id: string, at: number): string {
    const t: string = Prompts.versionText(ctx, id, at);
    if (t.trim() === '') {
      return '这一版已经找不到了';
    }
    const err: string = Prompts.save(ctx, id, t);
    if (err !== '') {
      return err;
    }
    log('prompt_restore', `${id}:${at}:${promptStamp(t)}`);
    return '';
  }
}
