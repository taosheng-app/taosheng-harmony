/**
 * 坚果云 WebDAV（P0）：PUT 覆盖写 + Basic Auth。
 * 实测：坚果云 PUT 到不存在的父目录会自动建目录（201）。
 */
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LocalSecrets, NutstoreLocal } from './LocalSecrets';

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';

// 正式切换（#283）：默认目录切回涛声原版的 Resound-Memory / Resound-Backup / Resound-Diary。
// 保留 TEST_ONLY 常量与守卫，只有显式设为 true 时才强制写独立测试目录。
const TEST_ONLY: boolean = false;
const TEST_MEMORY_ROOT: string = '/dav/Resound-Test-Memory/';
const TEST_BACKUP_ROOT: string = '/dav/Resound-Test-Backup/';
const TEST_DIARY_ROOT: string = '/dav/Resound-Test-Diary/';
const FORMAL_MEMORY_ROOT: string = '/dav/Resound-Memory/';
const FORMAL_BACKUP_ROOT: string = '/dav/Resound-Backup/';
const FORMAL_DIARY_ROOT: string = '/dav/Resound-Diary/';

function log(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}

export interface PutResult {
  ok: boolean;
  code: number;
  err: string;
}

export class Nutstore {
  static base: string = '';
  static account: string = '';
  static password: string = '';
  static memoryRoot: string = '';
  static backupRoot: string = '';
  /** 日记云同步目录：正式切换后写原版 Resound-Diary。 */
  static diaryRoot: string = FORMAL_DIARY_ROOT;
  static loaded: boolean = false;

  static load(ctx: common.Context): boolean {
    if (Nutstore.loaded) {
      return true;
    }
    try {
      const cfg: NutstoreLocal = LocalSecrets.load(ctx).nutstore;
      if (cfg.url !== '' && cfg.account !== '' && cfg.password !== '') {
        const rawMem: string = cfg.memoryRoot;
        const rawBak: string = cfg.backupRoot;
        // 正式切换后，旧版本本机配置里残留的 Resound-Test-* 一律迁回原版正式目录。
        const mem: string = TEST_ONLY ? (rawMem !== '' ? rawMem : TEST_MEMORY_ROOT)
          : ((rawMem === '' || rawMem === TEST_MEMORY_ROOT) ? FORMAL_MEMORY_ROOT : rawMem);
        const bak: string = TEST_ONLY ? (rawBak !== '' ? rawBak : TEST_BACKUP_ROOT)
          : ((rawBak === '' || rawBak === TEST_BACKUP_ROOT) ? FORMAL_BACKUP_ROOT : rawBak);
        if (TEST_ONLY && (mem !== TEST_MEMORY_ROOT || bak !== TEST_BACKUP_ROOT)) {
          // 测试模式绝不允许回落到涛声原版的 Resound-Memory / Resound-Backup。
          log('nutstore_test_guard_block', `${mem}:${bak}`);
          return false;
        }
        Nutstore.base = cfg.url;
        Nutstore.account = cfg.account;
        Nutstore.password = cfg.password;
        Nutstore.memoryRoot = mem;
        Nutstore.backupRoot = bak;
        Nutstore.diaryRoot = TEST_ONLY ? TEST_DIARY_ROOT : FORMAL_DIARY_ROOT;
        Nutstore.loaded = true;
        log('nutstore_cfg_loaded', 1);
      }
      return Nutstore.loaded;
    } catch (e) {
      const err = e as BusinessError;
      log('nutstore_cfg_error', `${err.code}`);
      return false;
    }
  }

  /** 设置页保存坚果云账号/应用密码后立即重载。 */
  static reload(ctx: common.Context): boolean {
    Nutstore.loaded = false;
    Nutstore.base = '';
    Nutstore.account = '';
    Nutstore.password = '';
    Nutstore.memoryRoot = '';
    Nutstore.backupRoot = '';
    Nutstore.diaryRoot = TEST_ONLY ? TEST_DIARY_ROOT : FORMAL_DIARY_ROOT;
    return Nutstore.load(ctx);
  }

  private static auth(): string {
    const raw: Uint8Array = util.TextEncoder.create('utf-8')
      .encodeInto(`${Nutstore.account}:${Nutstore.password}`);
    return `Basic ${new util.Base64Helper().encodeToStringSync(raw)}`;
  }

  private static encodePath(path: string): string {
    const parts: string[] = path.split('/');
    const out: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      if (parts[i] !== '') {
        out.push(encodeURIComponent(parts[i]));
      }
    }
    return out.join('/');
  }

  /** 写 memoryRoot 下的相对路径（如 daily/2026-12/xxx.md）。 */
  static async putMemory(relPath: string, content: string): Promise<PutResult> {
    return Nutstore.put(Nutstore.memoryRoot, relPath, content);
  }

  /**
   * 建目录（WebDAV MKCOL）。坚果云不会因为 PUT 自动建父目录，父目录不存在一律 409，
   * 这是之前所有云端备份静默失败的真实原因。201 = 新建成功，405 = 已存在，都算通过。
   */
  static async ensureDir(relDir: string, root?: string): Promise<boolean> {
    const base: string = root !== undefined ? root : Nutstore.backupRoot;
    const segs: string[] = relDir.split('/').filter((s: string) => s !== '');
    let cur: string = '';
    // 根目录（空串）必然已存在：不再对空串发 MKCOL（#263：每次备份多等一轮 60~680ms，纯浪费）
    const prefixes: string[] = [];
    for (let i = 0; i < segs.length; i++) {
      cur += `${segs[i]}/`;
      prefixes.push(cur);
    }
    let ok: boolean = true;
    for (let i = 0; i < prefixes.length; i++) {
      const url: string = `${Nutstore.base.replace(/\/+$/, '')}${base}${Nutstore.encodePath(prefixes[i])}`;
      const req = http.createHttp();
      try {
        const resp = await req.request(url, {
          method: 'MKCOL' as http.RequestMethod,
          header: { 'Authorization': Nutstore.auth() },
          connectTimeout: 20000,
          readTimeout: 30000,
        });
        const c: number = resp.responseCode;
        log('nutstore_mkcol', `${prefixes[i]}:${c}`);
        if (c !== 201 && c !== 200 && c !== 405 && c !== 301) {
          ok = false;
        }
      } catch (e) {
        const err = e as BusinessError;
        log('nutstore_mkcol_error', `${prefixes[i]}:${err.code}`);
        ok = false;
      } finally {
        req.destroy();
      }
    }
    log('nutstore_ensure_dir', `${relDir}:${ok}`);
    return ok;
  }

  /** 上传一天日记 Markdown（每晚自动备份成功后，diaryCloudSync 开关打开才调用）。 */
  static async putDiary(day: string, markdown: string, active: () => boolean): Promise<PutResult> {
    if (TEST_ONLY && Nutstore.diaryRoot !== TEST_DIARY_ROOT) {
      const blocked: PutResult = { ok: false, code: 0, err: 'test guard: diaryRoot not test root' };
      log('nutstore_test_guard_block', blocked.err);
      return blocked;
    }
    if (!active() || !markdown.trim()) throw new Error('diary_inactive');
    await Nutstore.ensureDir('', Nutstore.diaryRoot);
    if (!active()) throw new Error('diary_inactive');
    return Nutstore.put(Nutstore.diaryRoot, `${day}.md`, markdown);
  }

  private static async put(root: string, relPath: string, content: string): Promise<PutResult> {
    const out: PutResult = { ok: false, code: 0, err: '' };
    if (TEST_ONLY && root !== TEST_MEMORY_ROOT && root !== TEST_BACKUP_ROOT && root !== TEST_DIARY_ROOT) {
      out.err = 'test guard: root not test root';
      log('nutstore_test_guard_block', out.err);
      return out;
    }
    const url: string = `${Nutstore.base.replace(/\/+$/, '')}${root}${Nutstore.encodePath(relPath)}`;
    const req = http.createHttp();
    try {
      const resp = await req.request(url, {
        method: http.RequestMethod.PUT,
        header: {
          'Authorization': Nutstore.auth(),
          'Content-Type': 'text/markdown; charset=utf-8',
        },
        extraData: content,
        connectTimeout: 20000,
        readTimeout: 60000,
      });
      out.code = resp.responseCode;
      out.ok = resp.responseCode === 200 || resp.responseCode === 201 || resp.responseCode === 204;
      if (!out.ok) {
        out.err = `http:${resp.responseCode}`;
      }
      log('nutstore_put', `${out.code}:${relPath}`);
      return out;
    } catch (e) {
      const err = e as BusinessError;
      out.err = `net:${err.code}:${err.message}`;
      log('nutstore_put_error', out.err);
      return out;
    } finally {
      req.destroy();
    }
  }
}
