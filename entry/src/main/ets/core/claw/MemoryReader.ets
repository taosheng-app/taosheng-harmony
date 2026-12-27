import { common } from '@kit.AbilityKit';
import { documentZip } from 'libtaobackup.so';
import { UiLanguage } from '../../i18n/UiLanguage';
import { AskEngine } from '../AskEngine';
import { Digest } from '../Digest';
import { coopTick } from '../Coop';
import { LinkDocuments } from '../link/LinkDocuments';
import { LinkShares, defaultRange, linkDay, nextDay } from '../link/LinkRules';
import { utf8 } from '../official/OfficialCrypto';
import { ClawReader, ClawReply, validWindow } from './ClawRequests';

const MAX_BYTES = 8 * 1024 * 1024;

/** 只读、单轮。日记文件在内存中生成，不复用智能体连接用户另行授权的范围。 */
export class MemoryReader implements ClawReader {
  private ctx: common.Context;
  private check: () => void;

  constructor(ctx: common.Context, check: () => void) {
    this.ctx = ctx;
    this.check = check;
  }

  async classify(system: string, query: string): Promise<string> {
    this.check();
    const result = await Digest.ask(this.ctx, system, query, '问问');
    this.check();
    return AskEngine.stripFence(result.content.trim());
  }

  async ask(query: string): Promise<string> {
    this.check();
    const result = await AskEngine.answerTools(this.ctx, query, undefined, this.check);
    this.check();
    return result.text.replace(/\[\^\d+\]/g, '').trim() || UiLanguage.text($r('app.string.ui_wx_empty'));
  }

  async exportDays(start: string, end: string): Promise<ClawReply> {
    this.check();
    const now = Date.now();
    if (!validWindow(start, end, linkDay(now))) return { text: UiLanguage.text($r('app.string.ui_wx_range')) };
    const shares: LinkShares = { transcript: false, places: false, sleep: false, screen: false };
    const docs = new LinkDocuments(this.ctx, { requested: shares, available: shares, range: defaultRange() }, now, this.check);
    const names: string[] = [];
    const texts: string[] = [];
    let total = 0;
    for (let day = start; day <= end; day = nextDay(day, 1)) {
      await coopTick();
      this.check();
      const md = docs.dailyMemory(day);
      if (!md) continue;
      const bytes = utf8(md);
      total += bytes.length;
      if (total > MAX_BYTES) return { text: UiLanguage.text($r('app.string.ui_wx_limit')) };
      const name = '涛声-' + day + '.md';
      if (start === end) return { name: name, body: bytes };
      bytes.fill(0);
      names.push(name);
      texts.push(md);
    }
    if (!names.length) return { text: UiLanguage.text($r('app.string.ui_wx_none')) };
    this.check();
    const zip = new Uint8Array(await documentZip(names, texts));
    try {
      this.check();
      if (zip.length <= MAX_BYTES && zip.length > 0) {
        return { name: '涛声-' + start + '_' + end + '.zip', body: zip };
      }
      zip.fill(0);
      return { text: UiLanguage.text($r('app.string.ui_wx_limit')) };
    } catch (e) {
      zip.fill(0);
      throw e as Error;
    }
  }
}
