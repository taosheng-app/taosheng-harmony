/**
 * 会话级说话人档案（2026-12-12 声纹返工的核心机制）。
 *
 * 为什么不再逐句卡阈值：
 *  - 一句 2~4s 的音频在饭桌/车里混着另一个人与噪声，Cam++ 向量本身就抖，
 *    单句 0.34 是物理事实，把阈值从 0.56 降到 0.40 只会把别人认成本人（打补丁）。
 *  - 但同一个人在一场对话里说了几百个 3s 窗，噪声是零均值、身份是固定分量，
 *    把窗向量平均后信噪比按 √N 提升：饭桌上 0.34 的单窗，几十分钟后质心能到 0.6+。
 * 所以判人的单位不该是“句子”，而该是“这场对话里有几个声音”。流程：
 *   1) diar 分出的每个 turn 组 → 组内 3s 窗向量均值 → 一个候选向量；
 *   2) 和当天已有档案质心比：够像就并入（质心滚动更新），不够像就开新档案；
 *   3) 档案攒够 3 个窗才去和注册库比一次，达标就整档命名；
 *   4) 句子继承所属档案的名字，重叠句也给名字（重叠只标记，不再等于“无名”）。
 * 档案落盘 profiles.json，标注页按档案名回显，历史行不用重写转写文件。
 */
import { AtomicFile } from './AtomicFile';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Voiceprint, VpBest } from './Voiceprint';

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';

function log(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

export interface ProfileRow {
  id: string;
  day: string;
  /** 质心（192 维，已归一化）。 */
  cen: number[];
  /** 累计并入的窗向量个数。 */
  n: number;
  /** 累计语音毫秒。 */
  ms: number;
  name: string;
  score: number;
  second: string;
  secondScore: number;
  /** 质心是否已经回灌成注册模板（每个档案只做一次，避免自我强化失控）。 */
  seeded?: boolean;
  /** 档案内的紧致度累计（每并入一个窗，累加它与质心的相似度）。质心被杂音带跑时这里会掉下来。 */
  simSum?: number;
  /** 历史最高命名分。互斥裁决用它，避免“清空成 0 又被抢回来”的来回擦。 */
  peak?: number;
  /** 溢出档案禁止流式命名和回灌。出现低相似度强并时，结算也不认人。 */
  locked?: boolean;
  mixed?: boolean;
  t0: number;
  t1: number;
}

interface ProfileFile {
  rows: ProfileRow[];
}

export interface ProfileAssign {
  id: string;
  /** 与最像档案质心的相似度（新开档案时为 -1）。 */
  sim: number;
  name: string;
  score: number;
  fresh: boolean;
}

export interface ProfileName {
  name: string;
  score: number;
  /** 同名冻结档案并入保留档案时，行上的 spkProfile 应改写成的档案 id。 */
  mergeInto?: string;
}

export class SpeakerProfile {
  static rows: ProfileRow[] = [];
  static loaded: boolean = false;
  /** 上次读/写 profiles.json 的 mtime+size：别的 worker 重算后用它发现并重载，避免旧内存覆盖新结果。 */
  static loadedStamp: string = '';
  private static readFailed: boolean = false;
  /** 回灌模板时写盘要用；只有 load 过才可能发生回灌。 */
  static ctx: common.Context | undefined = undefined;
  /**
   * 一天最多几个「可命名」档案。12-13 复盘：原来是 6，满了以后新音源被强制并入最像的档案，
   * 形成一条 198 窗/43.7 分钟的“垃圾桶”档案，被命名成老婆并回灌模板——电视声就是这样
   * 变成“老婆说的”。上限本身没错，错在“满了就硬塞”。
   */
  static readonly MAX_PER_DAY: number = 6;
  /** 档案样本少时合并门槛高（怕把两个人并成一个），攒够 4 个窗后放宽。 */
  static readonly MERGE_STRONG: number = 0.50;
  static readonly MERGE_SOFT: number = 0.40;
  /** 并入**已命名**档案的单独门槛：这里每多收一段外部声音，都会变成“老婆说”的记忆。 */
  static readonly MERGE_NAMED: number = 0.58;
  /**
   * 并入已命名档案还要过「本人模板库」这一关（#305）：
   * 当天质心会被错并的声音慢慢带偏，只比质心会把电视角色/广告男声越并越像自己。
   * 真机 19:38 电视剧那批：对「我」模板库分 0.23~0.47，本人真实长句 0.45~0.61；
   * 取 0.45 作为下限，宁可短句/弱声暂时不认人，也不把外人的话记到「我」名下。
   */
  static readonly NAMED_LIB_MIN: number = 0.45;
  /** 弱合并必须「明显最像」：领先第二名 0.08，否则宁可不并（误认比不认更伤人）。 */
  static readonly MERGE_MARGIN: number = 0.08;
  /** 回灌注册模板要求档案足够紧致：窗向量与质心平均相似度 ≥ 0.50，杂音堆起来的档案达不到。 */
  static readonly PURE_SIM: number = 0.50;
  /** 至少 3 个 3s 窗（≈9s 语音）才允许命名，避免两三秒噪声定人。 */
  static readonly NAME_MIN_N: number = 3;
  /** 强证据：绝对分 ≥0.55 且领先 ≥0.20。12-13 重算实测：真「我」0.573/m0.216、真「老婆」0.702/m0.393
   * 都能过；被电视带偏的那条 0.52–0.54/m0.23 过不去——错认比不认伤人，所以门槛按「宁可少认」定。 */
  static readonly NAME_STRONG: number = 0.55;
  static readonly NAME_MARGIN: number = 0.20;
  /** 档案攒够 6 个窗（≈18s 语音）才允许把质心回灌成模板。 */
  static readonly SEED_MIN_N: number = 6;
  /** 质心更新的权重上限：太老的样本不该永远压住新样本。 */
  static readonly WEIGHT_CAP: number = 30;
  static readonly KEEP_DAYS: number = 7;

  /**
   * 收尾裁决：一天算完之后，同名的档案只留 peak 最高的一条，返回「档案 id → 名字」。
   *
   * 为什么必须收尾而不能边算边定名：12-13 重算实测，P6 在处理早期被命名成「老婆」，
   * 后面它被更强的档案顶掉、名字清空，但已经写进转写行的「老婆」不会回滚——
   * 电视段 57 行就这么带着错名字进了整理。名字只能在全部结论出来后定一次。
   */
  static resolve(day: string): Map<string, ProfileName> {
    // 流式命名只是中间态：档案每并入一个窗，质心都在变，早期不成熟的质心会给出错误的结论。
    // 结算时把当天的名字全部清空，用「最终质心」一次性重评，再走互斥。
    for (let i = 0; i < SpeakerProfile.rows.length; i++) {
      const r: ProfileRow = SpeakerProfile.rows[i];
      if (r.day === day) {
        r.name = '';
        r.score = 0;
        r.second = '';
        r.secondScore = 0;
      }
    }
    // 常规档案优先。溢出档案仅在最后结算时考虑。
    for (let i = 0; i < SpeakerProfile.rows.length; i++) {
      const r: ProfileRow = SpeakerProfile.rows[i];
      if (r.day === day && r.locked !== true) {
        SpeakerProfile.tryName(r);
      }
    }
    const byName: Map<string, ProfileRow[]> = new Map<string, ProfileRow[]>();
    for (let i = 0; i < SpeakerProfile.rows.length; i++) {
      const r: ProfileRow = SpeakerProfile.rows[i];
      if (r.day !== day || r.locked === true || r.name === '') {
        continue;
      }
      let list: ProfileRow[] | undefined = byName.get(r.name);
      if (list === undefined) {
        list = [];
        byName.set(r.name, list);
      }
      list.push(r);
    }
    const dropped: string[] = [];
    byName.forEach((list: ProfileRow[]) => {
      list.sort((a: ProfileRow, b: ProfileRow) => {
        const pa: number = a.peak === undefined ? a.score : a.peak;
        const pb: number = b.peak === undefined ? b.score : b.peak;
        return pb - pa;
      });
      for (let i = 1; i < list.length; i++) {
        log('spk_profile_resolve', `${day}:${list[i].id}:drop`);
        list[i].name = '';
        list[i].score = 0;
        dropped.push(list[i].id);
      }
    });
    // 冻结档案结算：匹配到已有同名可命名档案且满足强门槛时，合并质心并把行指向保留档案。
    const aliases: Map<string, string> = new Map<string, string>();
    const fallback = new Map<string, ProfileRow>();
    for (let i = 0; i < SpeakerProfile.rows.length; i++) {
      const r: ProfileRow = SpeakerProfile.rows[i];
      if (r.day !== day || r.locked !== true) {
        continue;
      }
      // 老档案没有记录是否强并过，不能由平均分倒推每个窗口都可信。
      if (r.mixed !== false || r.simSum === undefined || SpeakerProfile.tight(r) < SpeakerProfile.PURE_SIM) {
        continue;
      }
      SpeakerProfile.tryName(r, true, false);
      const keep = byName.get(r.name)?.[0];
      if (keep && keep.name === r.name) {
        SpeakerProfile.mergeProfile(keep, r);
        aliases.set(r.id, keep.id);
      } else if (r.name && r.n >= SpeakerProfile.SEED_MIN_N && SpeakerProfile.tight(r) >= 0.65) {
        const best = fallback.get(r.name);
        if (!best || best.score < r.score) {
          fallback.set(r.name, r);
        }
      }
    }
    if (aliases.size > 0) {
      SpeakerProfile.rows = SpeakerProfile.rows.filter((r: ProfileRow) => r.day !== day || !aliases.has(r.id));
    }
    const out: Map<string, ProfileName> = new Map<string, ProfileName>();
    for (let i = 0; i < SpeakerProfile.rows.length; i++) {
      const r: ProfileRow = SpeakerProfile.rows[i];
      if (r.day !== day || dropped.indexOf(r.id) >= 0) {
        continue;
      }
      // 溢出档案只向本次重认返回结论，不把名字带回后续实时识别。
      if (!r.locked || fallback.get(r.name) === r) {
        out.set(r.id, { name: r.name, score: r.score });
      } else {
        out.set(r.id, { name: '', score: 0 });
      }
      if (r.locked) {
        r.name = '';
        r.score = 0;
      }
    }
    aliases.forEach((keepId: string, oldId: string) => {
      const keep: ProfileRow | undefined = SpeakerProfile.rows.find((r: ProfileRow) =>
        r.day === day && r.id === keepId);
      if (keep !== undefined) {
        out.set(oldId, { name: keep.name, score: keep.score, mergeInto: keepId });
      }
    });
    return out;
  }

  /** 把冻结档案（低权重）并入同名保留档案：按窗数加权合并质心，保留累计时长/峰值得分。 */
  private static mergeProfile(keep: ProfileRow, low: ProfileRow): void {
    const nk: number = Math.max(1, keep.n);
    const nl: number = Math.max(1, low.n);
    const acc: Float32Array = new Float32Array(keep.cen.length);
    for (let i = 0; i < keep.cen.length; i++) {
      const lv: number = i < low.cen.length ? low.cen[i] : 0;
      acc[i] = keep.cen[i] * nk + lv * nl;
    }
    keep.cen = Array.from(Voiceprint.norm(acc));
    keep.n += low.n;
    keep.ms += low.ms;
    keep.simSum = (keep.simSum === undefined ? nk : keep.simSum) +
      (low.simSum === undefined ? low.n * SpeakerProfile.PURE_SIM : low.simSum);
    keep.t0 = Math.min(keep.t0, low.t0);
    keep.t1 = Math.max(keep.t1, low.t1);
    keep.peak = Math.max(keep.peak === undefined ? keep.score : keep.peak,
      low.score > 0 ? low.score : 0);
  }

  static path(ctx: common.Context): string {
    return `${ctx.filesDir}/voiceprint/profiles.json`;
  }

  static load(ctx: common.Context, force: boolean = false): void {
    if (SpeakerProfile.loaded && !force) {
      return;
    }
    SpeakerProfile.loaded = true;
    SpeakerProfile.readFailed = false;
    SpeakerProfile.ctx = ctx;
    const p: string = SpeakerProfile.path(ctx);
    SpeakerProfile.rows = [];
    if (!fileIo.accessSync(p)) {
      SpeakerProfile.loadedStamp = '';
      return;
    }
    SpeakerProfile.loadedStamp = SpeakerProfile.stampOf(p);
    try {
      const text: string = fileIo.readTextSync(p);
      const pf: ProfileFile = JSON.parse(text) as ProfileFile;
      if (!pf || !Array.isArray(pf.rows) || SpeakerProfile.stampOf(p) !== SpeakerProfile.loadedStamp) {
        throw new Error('invalid_profile_file');
      }
      const rows: ProfileRow[] = pf.rows;
      const keep: ProfileRow[] = [];
      const cutoff: number = Date.now() - SpeakerProfile.KEEP_DAYS * 86400000;
      for (let i = 0; i < rows.length; i++) {
        const r: ProfileRow = rows[i];
        if (!r || typeof r.day !== 'string' || typeof r.id !== 'string' || !Array.isArray(r.cen) ||
          !Number.isFinite(r.t1)) {
          throw new Error('invalid_speaker_profile');
        }
        if (r.t1 >= cutoff && r.cen !== undefined && r.cen.length > 0) {
          keep.push(r);
        }
      }
      SpeakerProfile.rows = keep;
      log('spk_profile_load', `${keep.length}`);
    } catch (e) {
      SpeakerProfile.readFailed = true;
      log('spk_profile_load_error', 1);
    }
  }

  private static stampOf(path: string): string {
    try {
      const st: fileIo.Stat = fileIo.statSync(path);
      return `${st.ino}:${st.mtime}:${st.size}`;
    } catch (e) {
      return '';
    }
  }

  /** 别的 worker（如重认）写过 profiles.json 后，下一次判人前先重载，避免旧内存把它覆盖回去。 */
  static reloadIfChanged(ctx: common.Context): void {
    const p: string = SpeakerProfile.path(ctx);
    const cur: string = SpeakerProfile.stampOf(p);
    if (SpeakerProfile.readFailed || cur !== SpeakerProfile.loadedStamp) {
      SpeakerProfile.load(ctx, true);
      log('spk_profile_reload', `${SpeakerProfile.rows.length}`);
    }
  }

  static profileName(day: string, id: string): string {
    if (id === '') {
      return '';
    }
    for (let i = 0; i < SpeakerProfile.rows.length; i++) {
      const r: ProfileRow = SpeakerProfile.rows[i];
      if (r.day === day && r.id === id) {
        return r.name;
      }
    }
    return '';
  }

  /**
   * 把一个候选向量并入当天档案；返回所属档案与当前名字。
   * v 必须是 Voiceprint 归一化过的 3s 窗均值，长度 0 表示这段没有可用语音。
   * avoid：同一段音频里已经被别的说话人组占用的档案 id——diar 已经说明它们是不同的人，
   * 声纹再像也不许并进去（这是 diar 提供的硬约束，比余弦阈值可靠）。
   */
  static assign(day: string, v: Float32Array, ms: number, avoid: string[] = []): ProfileAssign {
    const out: ProfileAssign = { id: '', sim: -1, name: '', score: 0, fresh: false };
    if (v.length === 0) {
      return out;
    }
    let best: ProfileRow | undefined = undefined;
    let bestSim: number = -1;
    let secondSim: number = -1;
    let count: number = 0;
    for (let i = 0; i < SpeakerProfile.rows.length; i++) {
      const r: ProfileRow = SpeakerProfile.rows[i];
      if (r.day !== day) {
        continue;
      }
      count++;
      if (avoid.indexOf(r.id) >= 0) {
        continue;
      }
      const s: number = Voiceprint.sim(v, new Float32Array(r.cen));
      if (s > bestSim) {
        secondSim = bestSim;
        bestSim = s;
        best = r;
      } else if (s > secondSim) {
        secondSim = s;
      }
    }
    // 同人窗相似度在这个声学域里中位只有 0.43（真机晚餐 144 窗实测），
    // 所以 0.50 算强命中，0.40 必须「明显最像」，否则开新档案。
    // 已命名的档案（我/老婆）另外加严：并进去的每一段都会被记成“他说的话”。
    const namedBest: boolean = best !== undefined && best.name !== '' && best.locked !== true;
    let merge: boolean = false;
    if (best !== undefined) {
      if (namedBest) {
        // 质心相似 + 注册库本人分双重确认：防止被污染的质心把新来的电视/别人声音继续吸进「我」。
        const lib: number = Voiceprint.scoreName(v, best.name);
        merge = bestSim >= SpeakerProfile.MERGE_NAMED && lib >= SpeakerProfile.NAMED_LIB_MIN;
      } else {
        // 未命名档案使用普通合并门槛。
        merge = bestSim >= SpeakerProfile.MERGE_STRONG ||
          (bestSim >= SpeakerProfile.MERGE_SOFT && (bestSim - secondSim) >= SpeakerProfile.MERGE_MARGIN);
      }
    }
    let row: ProfileRow;
    if (best !== undefined && merge) {
      SpeakerProfile.merge(best, v, ms, bestSim);
      row = best;
    } else {
      // 满额时收纳到溢出档案。低相似度合并会永久取消该档案的命名资格。
      let frozen: ProfileRow | undefined = undefined;
      let frozenSim: number = -1;
      for (let i = 0; i < SpeakerProfile.rows.length; i++) {
        const f: ProfileRow = SpeakerProfile.rows[i];
        if (f.day !== day || f.locked !== true || avoid.indexOf(f.id) >= 0) {
          continue;
        }
        const s: number = Voiceprint.sim(v, new Float32Array(f.cen));
        if (s > frozenSim) {
          frozenSim = s;
          frozen = f;
        }
      }
      if (frozen !== undefined) {
        SpeakerProfile.merge(frozen, v, ms, frozenSim);
        row = frozen;
      } else {
        row = SpeakerProfile.create(day, v, ms, count);
        out.fresh = true;
      }
    }
    out.id = row.id;
    out.sim = bestSim;
    out.name = row.name;
    out.score = row.score;
    log('spk_profile',
      `${day}:${row.id}:n${row.n}:${(row.ms / 1000).toFixed(1)}s:` +
      `named=${row.name === '' ? 0 : 1}:${row.score.toFixed(3)}:sim${bestSim.toFixed(3)}:${out.fresh ? 1 : 0}`);
    return out;
  }

  private static create(day: string, v: Float32Array, ms: number, count: number): ProfileRow {
    const now: number = Date.now();
    const locked = count >= SpeakerProfile.MAX_PER_DAY;
    const prefix = locked ? 'U' : 'P';
    let number = count + 1;
    while (SpeakerProfile.rows.some((r: ProfileRow) => r.day === day && r.id === prefix + number)) {
      number++;
    }
    const row: ProfileRow = {
      id: prefix + number,
      day: day, cen: Array.from(Voiceprint.norm(v)),
      n: 1, ms: ms, name: '', score: 0, second: '', secondScore: 0,
      simSum: 1, locked: locked, mixed: false, t0: now, t1: now,
    };
    SpeakerProfile.rows.push(row);
    if (locked) {
      log('spk_profile_locked', `${day}:${row.id}:${count}`);
    }
    return row;
  }

  private static merge(row: ProfileRow, v: Float32Array, ms: number, sim: number): void {
    const w: number = Math.min(row.n, SpeakerProfile.WEIGHT_CAP);
    const cur: Float32Array = new Float32Array(row.cen);
    const acc: Float32Array = new Float32Array(cur.length);
    const n: number = Math.min(cur.length, v.length);
    for (let i = 0; i < cur.length; i++) {
      acc[i] = cur[i] * w;
    }
    for (let i = 0; i < n; i++) {
      acc[i] += v[i];
    }
    row.cen = Array.from(Voiceprint.norm(acc));
    if (row.locked && sim < SpeakerProfile.PURE_SIM) {
      row.mixed = true;
    }
    row.n += 1;
    row.ms += ms;
    row.simSum = (row.simSum === undefined ? row.n - 1 : row.simSum) + (sim > 0 ? sim : 0);
    row.t1 = Date.now();
    SpeakerProfile.tryName(row);
  }

  /**
   * 档案命名。真机实测（tools/vp_profile_sim.py，30 段晚餐音频、144 个窗）：
   *  - 单窗直比库 top3 中位只有 0.306，整段一次提 0.356——绝对值被麦克风/饭桌噪声整体压低，
   *    拿 0.56 这种绝对门槛必然全灭；
   *  - 但同一个人累到 40 个窗后质心能到 0.523，且第二名只有 0.18。
   * 所以判据改成「绝对分 + 相对领先」双轨：绝对值到 0.45 且领先 0.12 算强证据；
   * 绝对值只有 0.34 但领先 0.15 且是第二名的 2 倍以上，也算（跨麦克风/嘈杂场景）。
   * 另外加两条硬约束：
   *  1) 互斥：同一天两个档案不能同时叫「我」——人的声音只有一个，高的那个留下；
   *  2) 回灌：高置信命名且攒够 6 个窗的质心，作为同域模板写回注册库，
   *     下次打分不再被旧库的麦克风差异压住（这是“越用越准”的正循环，不是自我强化）。
   */
  private static tryName(row: ProfileRow, allowLocked: boolean = false,
    sideEffects: boolean = true): void {
    if (row.n < SpeakerProfile.NAME_MIN_N || !Voiceprint.ready || (row.locked === true && !allowLocked)) {
      return;
    }
    try {
      const r: VpBest = Voiceprint.matchVec(new Float32Array(row.cen));
      row.second = r.second;
      row.secondScore = r.secondScore;
      const margin: number = r.score - r.secondScore;
      // 每次都留诊断：判人要么命中要么说明为什么没命中，不能静默。
      log('spk_try',
        `${row.day}:${row.id}:n${row.n}:named=${r.name === '' ? 0 : 1}:` +
        `${r.score.toFixed(3)}:m${margin.toFixed(3)}:t${SpeakerProfile.tight(row).toFixed(3)}`);
      // 只有强证据能命名。弱证据（绝对分低、只靠相对领先）在 12-13 把一个混了电视声的档案
      // 认成了老婆，代价是整个下午的记忆被污染——错认比不认伤人，这条路直接删掉。
      const hit: boolean = r.name !== '' && r.score >= SpeakerProfile.NAME_STRONG &&
        margin >= SpeakerProfile.NAME_MARGIN && SpeakerProfile.tight(row) >= SpeakerProfile.PURE_SIM;
      if (hit && (row.name === '' || r.score > row.score + 0.03 || row.name !== r.name)) {
        const isNew: boolean = row.name !== r.name;
        row.name = r.name;
        row.score = r.score;
        row.peak = r.score > (row.peak === undefined ? 0 : row.peak) ? r.score : row.peak;
        if (isNew) {
          log('spk_profile_name',
            `${row.day}:${row.id}:${r.score.toFixed(3)}:m${margin.toFixed(3)}:n${row.n}`);
        }
        if (sideEffects) {
          SpeakerProfile.exclude(row);
          SpeakerProfile.bootstrap(row, margin);
        }
      }
    } catch (e) {
      log('spk_profile_name_error', `${e}`);
    }
  }

  /** 档案紧致度：窗向量与质心的平均相似度。杂音堆（电视不同节目、不同人）会掉到 0.5 以下。 */
  static tight(row: ProfileRow): number {
    if (row.simSum === undefined || row.n <= 0) {
      return 1;
    }
    return row.simSum / row.n;
  }

  /**
   * 互斥：同一天同一个名字只留一条档案。
   * 比较用「历史最高命名分 peak」，不用当前 score——当前分会被清空成 0，
   * 12-13 就是靠这个来回擦：两条档案轮流把自己写回“老婆”，日志刷了几十次。
   */
  private static exclude(keep: ProfileRow): void {
    if (keep.name === '') {
      return;
    }
    const mine: number = keep.peak === undefined ? keep.score : keep.peak;
    for (let i = 0; i < SpeakerProfile.rows.length; i++) {
      const r: ProfileRow = SpeakerProfile.rows[i];
      if (r === keep || r.day !== keep.day || r.name !== keep.name) {
        continue;
      }
      const other: number = r.peak === undefined ? r.score : r.peak;
      if (other > mine) {
        // 别人比它更像：自己让位。peak 保留历史最高，避免下一窗又抢回来。
        keep.name = '';
        keep.score = 0;
        log('spk_profile_conflict', `${keep.day}:${keep.id}->${r.id}:yield`);
        return;
      }
      r.name = '';
      r.score = 0;
      log('spk_profile_conflict', `${r.day}:${r.id}->${keep.id}:drop`);
    }
  }

  /**
   * 对齐原版：自动档案只服务于“当天会话聚类”，绝不回灌身份声纹库。
   * 只有人工标注 / 主动录入才算真值；自动质心进库会把误判自我强化（越标越偏）。
   */
  private static bootstrap(row: ProfileRow, margin: number): void {
    if (row.seeded === true || row.n < SpeakerProfile.SEED_MIN_N) {
      return;
    }
    if (row.score < SpeakerProfile.NAME_STRONG || margin < SpeakerProfile.NAME_MARGIN) {
      return;
    }
    const tight: number = row.simSum === undefined ? 1 : row.simSum / row.n;
    if (tight < SpeakerProfile.PURE_SIM) {
      log('spk_profile_seed_impure', `${row.day}:${row.id}:${tight.toFixed(3)}`);
      return;
    }
    row.seeded = true;
    log('spk_profile_seed_skip', `${row.day}:${row.id}:auto_not_trusted`);
  }

  /** 多个 worker 可能同时判人。锁只覆盖最后的比较和替换，不在采样或推理时持有。 */
  static save(ctx: common.Context): boolean {
    if (!SpeakerProfile.loaded || SpeakerProfile.readFailed) {
      return false;
    }
    let guard: fileIo.File | undefined = undefined;
    try {
      const dir: string = `${ctx.filesDir}/voiceprint`;
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
      const dst: string = SpeakerProfile.path(ctx);
      guard = fileIo.openSync(dst + '.lock', fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE);
      guard.tryLock(true);
      if (SpeakerProfile.stampOf(dst) !== SpeakerProfile.loadedStamp) {
        SpeakerProfile.readFailed = true;
        return false;
      }
      const pf: ProfileFile = { rows: SpeakerProfile.rows };
      const tmp: string = dst + '.writing';
      AtomicFile.writeText(tmp, JSON.stringify(pf));
      fileIo.renameSync(tmp, dst);
      SpeakerProfile.loadedStamp = SpeakerProfile.stampOf(dst);
      return true;
    } catch (e) {
      SpeakerProfile.readFailed = true;
      log('spk_profile_save_error', 1);
      return false;
    } finally {
      if (guard) {
        try {
          fileIo.closeSync(guard);
        } catch (e) {
          log('spk_profile_lock_close', 1);
        }
      }
    }
  }
}
