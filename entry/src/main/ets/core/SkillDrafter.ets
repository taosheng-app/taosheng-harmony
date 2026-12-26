import { PromptPack } from '../i18n/ContentLanguage';
/**
 * #243 技能智能生成（对齐原版 shared/.../skills/core/SkillDrafter.kt + SkillDrafting.kt）。
 * 把用户的一段描述交给整理模型起草技能：缺关键信息时模型只追问（最多 3 轮），
 * 信息够时输出 {"skill": {...}}；程序逐项收紧（图标、类型、key、范围、门槛都只取允许值），
 * 不信任模型原样输出。提示词文本取自原版 builtin-prompt-snapshots.json 的 draft.system/user/finish。
 */
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { SkillDef, SkillFieldDef, SkillGateDef } from './Skills';
import { SkillEngine } from './SkillEngine';
// #246 草稿调用统一在 SkillEngine.draftCall 的 Usage.record 记账（purpose=草稿），这里不再重复记。

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';

function log(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

export interface DraftTurn {
  fromUser: boolean;
  text: string;
}

export interface SkillDraft {
  skill: SkillDef;
  prompt: string;
}

export interface DraftStep {
  kind: string;          // ask | done
  question: string;
  options: string[];
  draft: SkillDraft | null;
}

interface RawTrigger {
  type?: string;
  minutes?: number;
  weekdays?: number[];
  minGapMinutes?: number;
}

interface RawScope {
  range?: string;
  speakers?: string;
  includeLines?: boolean;
}

interface RawField {
  key?: string;
  label?: string;
  type?: string;
  hint?: string;
  required?: boolean;
}

interface RawGate {
  minSpeakers?: number;
  minSpanMinutes?: number;
  minLines?: number;
  countVoiceInput?: boolean;
  scenes?: string[];
}

interface RawSkill {
  name?: string;
  summary?: string;
  icon?: string;
  trigger?: RawTrigger | null;
  scope?: RawScope | null;
  maxCardsPerDay?: number;
  gate?: RawGate | null;
  fields?: RawField[] | null;
  prompt?: string;
}

interface RawRoot {
  skill?: RawSkill | null;
  ask?: string;
  options?: string[] | null;
}

const DRAFT_ICONS: string[] = ['star', 'chat', 'heart', 'bulb', 'mic', 'meeting', 'sunset', 'calendar_week', 'review', 'timeline'];
const DRAFT_FIELD_TYPES: string[] = ['Text', 'Paragraph', 'Bullets', 'Checklist', 'Quotes', 'Tags', 'Number', 'Rating'];
const DRAFT_RANGES: string[] = ['Day', 'Week', 'SinceLastRun'];
const DRAFT_SPEAKERS: string[] = ['All', 'MeOnly'];

function trimTo(s: string, max: number): string {
  return s.length > max ? s.substring(0, max) : s;
}

function asString(v: string | undefined | null): string {
  return typeof v === 'string' ? v : '';
}

function asInt(v: number | undefined | null, def: number): number {
  if (typeof v === 'number' && Number.isFinite(v)) {
    return Math.trunc(v);
  }
  return def;
}

function inList(list: string[], v: string): boolean {
  for (let i = 0; i < list.length; i++) {
    if (list[i] === v) {
      return true;
    }
  }
  return false;
}

export class SkillDrafter {
  static readonly MAX_ASKS: number = 3;

  static user(conversation: DraftTurn[], pack: PromptPack): string {
    let turns: string = '';
    let asks: number = 0;
    for (let i = 0; i < conversation.length; i++) {
      const t: DraftTurn = conversation[i];
      if (t.fromUser) {
        asks++;
      }
      const content: string = t.text.trim().split('&').join('&amp;').split('<').join('&lt;').split('>').join('&gt;');
      turns += `${pack.text(t.fromUser ? 'user' : 'assistant')}：${content}\n`;
    }
    const finish: string = asks > SkillDrafter.MAX_ASKS ? pack.text('draft_finish') : '';
    return `${pack.text('conversation')}\n<conversation>\n${turns}</conversation>\n${finish}`;
  }

  /** 解析一步：追问或草稿。必须给出非空 JSON；格式不合会抛错由调用方重试一次。 */
  static step(content: string, id: string, mustFinish: boolean): DraftStep {
    let t: string = content.trim();
    if (t.startsWith('```json')) {
      t = t.substring(7);
    } else if (t.startsWith('```')) {
      t = t.substring(3);
    }
    if (t.endsWith('```')) {
      t = t.substring(0, t.length - 3);
    }
    t = t.trim();
    let root: RawRoot;
    try {
      root = JSON.parse(t) as RawRoot;
    } catch (e) {
      throw new Error('模型输出不是 JSON');
    }
    if (root === null || root === undefined || typeof root !== 'object') {
      throw new Error('模型输出不是 JSON 对象');
    }
    if (root.skill !== undefined && root.skill !== null) {
      const draft: SkillDraft = SkillDrafter.parse(root.skill, id);
      return { kind: 'done', question: '', options: [], draft: draft };
    }
    const q: string = trimTo(asString(root.ask).trim(), 80);
    if (q === '' || mustFinish) {
      throw new Error('没有给出技能');
    }
    const options: string[] = [];
    if (root.options !== undefined && root.options !== null && Array.isArray(root.options)) {
      for (let i = 0; i < root.options.length && options.length < 4; i++) {
        const raw: string = asString(root.options[i]).trim();
        const op: string = trimTo(raw, 20);
        if (op !== '') {
          options.push(op);
        }
      }
    }
    return { kind: 'ask', question: q, options: options, draft: null };
  }

  private static parseGate(raw: RawGate | null | undefined): SkillGateDef | null {
    if (raw === undefined || raw === null) {
      return null;
    }
    if (typeof raw !== 'object') {
      throw new Error('gate 格式不对');
    }
    const minSpeakers: number = asInt(raw.minSpeakers, 1);
    const minSpanMinutes: number = asInt(raw.minSpanMinutes, 0);
    const minLines: number = asInt(raw.minLines, 0);
    let countVoiceInput: boolean = false;
    if (raw.countVoiceInput !== undefined && raw.countVoiceInput !== null) {
      if (typeof raw.countVoiceInput !== 'boolean') {
        throw new Error('countVoiceInput 必须是布尔值');
      }
      countVoiceInput = raw.countVoiceInput;
    }
    const scenes: string[] = [];
    if (raw.scenes !== undefined && raw.scenes !== null) {
      if (!Array.isArray(raw.scenes)) {
        throw new Error('scenes 必须是文字列表');
      }
      for (let i = 0; i < raw.scenes.length; i++) {
        if (typeof raw.scenes[i] !== 'string') {
          throw new Error('scenes 必须是文字列表');
        }
        scenes.push(raw.scenes[i] as string);
      }
    }
    if (minSpeakers < 1 || minSpeakers > 20) {
      throw new Error('门槛人数须为 1～20');
    }
    if (minSpanMinutes < 0 || minSpanMinutes > 600) {
      throw new Error('门槛分钟数须为 0～600');
    }
    if (minLines < 0 || minLines > 5000) {
      throw new Error('门槛句数须为 0～5000');
    }
    return {
      minSpeakers: minSpeakers,
      minSpanMinutes: minSpanMinutes,
      minLines: minLines,
      countVoiceInput: countVoiceInput,
      scenes: scenes
    };
  }

  /** 解析并收紧技能定义（规则逐条对齐原版 SkillDrafter.parse）。 */
  static parse(j: RawSkill, id: string): SkillDraft {
    if (j === null || j === undefined || typeof j !== 'object') {
      throw new Error('没有给出技能');
    }
    // trigger：解析失败默认每天 21:00；Daily 夹 0..1439、星期过滤 1..7 且 7 天齐全视为每天；AfterDigest 夹 30..1440
    let triggerType: string = 'Daily';
    let triggerMinutes: number = 21 * 60;
    let weekdays: number[] = [];
    let minGapMinutes: number = 60;
    let triggerOk: boolean = true;
    const rawT: RawTrigger | null | undefined = j.trigger;
    if (rawT === undefined || rawT === null || typeof rawT !== 'object' || typeof rawT.type !== 'string') {
      triggerOk = false;
    } else if (rawT.type === 'Daily') {
      if (typeof rawT.minutes !== 'number' || !Number.isFinite(rawT.minutes)) {
        triggerOk = false;
      } else {
        triggerType = 'Daily';
        triggerMinutes = Math.max(0, Math.min(1439, Math.trunc(rawT.minutes)));
        const wd: number[] = [];
        if (Array.isArray(rawT.weekdays)) {
          for (let i = 0; i < rawT.weekdays.length; i++) {
            const d: number | undefined = rawT.weekdays[i];
            if (typeof d !== 'number') {
              triggerOk = false;
              break;
            }
            const day: number = Math.trunc(d);
            if (day >= 1 && day <= 7 && wd.indexOf(day) < 0) {
              wd.push(day);
            }
          }
        }
        weekdays = wd.length >= 7 ? [] : wd;
      }
    } else if (rawT.type === 'AfterDigest') {
      if (typeof rawT.minGapMinutes !== 'number' || !Number.isFinite(rawT.minGapMinutes)) {
        triggerOk = false;
      } else {
        triggerType = 'AfterDigest';
        minGapMinutes = Math.max(30, Math.min(1440, Math.trunc(rawT.minGapMinutes)));
      }
    } else if (rawT.type === 'Manual') {
      triggerType = 'Manual';
    } else {
      triggerOk = false;
    }
    if (!triggerOk) {
      triggerType = 'Daily';
      triggerMinutes = 21 * 60;
      weekdays = [];
      minGapMinutes = 60;
    }

    // scope：默认当天/所有人/带原话；只用我说的强制带原话
    let range: string = 'Day';
    let speakers: string = 'All';
    let includeLines: boolean = true;
    const rawS: RawScope | null | undefined = j.scope;
    if (rawS !== undefined && rawS !== null && typeof rawS === 'object') {
      if (typeof rawS.range === 'string' && inList(DRAFT_RANGES, rawS.range)) {
        range = rawS.range;
      }
      if (typeof rawS.speakers === 'string' && inList(DRAFT_SPEAKERS, rawS.speakers)) {
        speakers = rawS.speakers;
      }
      includeLines = rawS.includeLines !== false;
    }
    if (speakers === 'MeOnly') {
      includeLines = true;
    }

    // fields：最多 8 项；label 去空截 16，空则丢；key 清洗/去重；类型不在枚举默认 Bullets；hint 截 80
    const used: string[] = [];
    const fields: SkillFieldDef[] = [];
    const rawFields: RawField[] = Array.isArray(j.fields) ? (j.fields as RawField[]) : [];
    const fieldLimit: number = Math.min(8, rawFields.length);
    for (let i = 0; i < fieldLimit; i++) {
      const f: RawField = rawFields[i];
      if (f === null || f === undefined || typeof f !== 'object') {
        continue;
      }
      const label: string = trimTo(asString(f.label).trim(), 16);
      if (label === '') {
        continue;
      }
      let key: string = asString(f.key).toLowerCase().replace(/[^a-z0-9_]/g, '_').replace(/^_+/, '').replace(/_+$/, '');
      key = trimTo(key, 24);
      if (key === '' || !/^[a-z]/.test(key) || used.indexOf(key) >= 0) {
        key = `f${i + 1}`;
      }
      while (used.indexOf(key) >= 0) {
        key += '_';
      }
      used.push(key);
      const rawType: string = asString(f.type);
      const ftype: string = inList(DRAFT_FIELD_TYPES, rawType) ? rawType : 'Bullets';
      fields.push({
        key: key,
        label: label,
        type: ftype,
        hint: trimTo(asString(f.hint).trim(), 80),
        required: f.required === true
      });
    }
    if (fields.length === 0) {
      throw new Error('没有生成卡片内容');
    }
    const prompt: string = asString(j.prompt).trim();
    if (prompt === '') {
      throw new Error('没有生成要求');
    }
    const rawIcon: string = asString(j.icon);
    const icon: string = inList(DRAFT_ICONS, rawIcon) ? rawIcon : 'star';
    const name: string = trimTo(asString(j.name).trim(), 12) !== '' ? trimTo(asString(j.name).trim(), 12) : '我的技能';
    const summary: string = trimTo(asString(j.summary).trim(), 40);
    const maxCards: number = Math.max(1, Math.min(20, asInt(j.maxCardsPerDay, 1)));
    const gate: SkillGateDef | null = SkillDrafter.parseGate(j.gate);

    // 最终校验（对齐 SkillJson.validate）
    if (!/^[a-z0-9_]+$/.test(id)) {
      throw new Error('技能 id 只能使用小写英文、数字和下划线');
    }
    if (name.trim() === '') {
      throw new Error('技能名字不能为空');
    }
    const skill: SkillDef = {
      id: id,
      name: name,
      summary: summary,
      icon: icon,
      origin: 'Mine',
      version: 1,
      enabled: true,
      triggerType: triggerType,
      triggerMinutes: triggerMinutes,
      weekdays: weekdays,
      minGapMinutes: minGapMinutes,
      range: range,
      speakers: speakers,
      includeLines: includeLines,
      fields: fields,
      maxCardsPerDay: maxCards,
      push: triggerType === 'Daily',
      presetId: '',
      gate: gate,
      order: 20,
      promptCustomized: false,
      upstreamUpdated: false,
      sourceId: '',
      sourceVersion: 0
    };
    return { skill: skill, prompt: prompt };
  }

  /** 生成一步（最多两次尝试，仅格式类错误/passthrough 重试一次）。 */
  static async draft(ctx: common.Context, conversation: DraftTurn[]): Promise<DraftStep> {
    let firstUser: string = '';
    let userCount: number = 0;
    for (let i = 0; i < conversation.length; i++) {
      if (conversation[i].fromUser) {
        userCount++;
        if (firstUser === '') {
          firstUser = conversation[i].text;
        }
      }
    }
    if (userCount === 0 || firstUser.trim() === '') {
      throw new Error('先描述一下想要什么');
    }
    const mustFinish: boolean = userCount > SkillDrafter.MAX_ASKS;
    const id: string = `my_${Math.floor(Date.now() / 1000).toString(36)}`;
    const pack: PromptPack = new PromptPack(ctx);
    const sys: string = pack.template('skill_draft').trim();
    const usr: string = SkillDrafter.user(conversation, pack);
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        const reply = await SkillEngine.draftCall(ctx, sys, usr);
        try {
          return SkillDrafter.step(reply.content, id, mustFinish);
        } catch (pe) {
          log('skill_draft_parse_fail', `${attempt}:${(pe as Error).message}`);
        }
      } catch (ce) {
        const msg: string = (ce as Error).message !== undefined ? (ce as Error).message : '';
        const kind: string = msg.startsWith('SkillModelError|') ? msg.split('|')[1] : 'Format';
        const human: string = msg.startsWith('SkillModelError|') ? msg.split('|')[2] : '没生成成功，换个说法再试一次';
        log('skill_draft_call_fail', `${attempt}:${kind}`);
        if (kind === 'Config') {
          throw new Error('还没填写大模型密钥');
        }
        if (kind !== 'Format') {
          throw new Error(human !== '' ? human : '没生成成功，换个说法再试一次');
        }
      }
    }
    throw new Error('没生成成功，换个说法再试一次');
  }
}
