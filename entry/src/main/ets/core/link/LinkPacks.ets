import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import statvfs from '@ohos.file.statvfs';
import { i18n } from '@kit.LocalizationKit';
import { LinkDocuments } from './LinkDocuments';
import { LinkKeys, sealDocument, sealIndex } from './LinkCrypto';
import { LinkSelection, PackInfo, PackSpec, linkDay, scopeOf, validLink, validPack } from './LinkRules';

const MAX_PACK = 32 * 1024 * 1024;
const RESERVE = 64 * 1024 * 1024;

export interface LinkIndex {
  v: number;
  link: string;
  madeAt: number;
  zone: string;
  since: string;
  coveredUntil: number;
  more: boolean;
  closed: string[];
  disabled: string[];
  packs: PackInfo[];
}

interface Prepared {
  check: () => void;
  stamp: string;
  specs: PackSpec[];
  index: LinkIndex;
}

interface Preparing {
  stamp: string;
  result: Promise<LinkIndex>;
}

export interface LinkPayload {
  size: number;
  read: (offset: number, size: number) => ArrayBuffer;
}

function checkedSlice(total: number, offset: number, size: number): void {
  if (!Number.isSafeInteger(offset) || !Number.isSafeInteger(size) || offset < 0 || size <= 0 ||
    offset + size > total) throw new Error('link_range');
}

/** 缓存只有加密后的文件体。授权与可下载清单始终在内存中重新核对。 */
export class LinkPacks {
  private readonly ctx: common.Context;
  private readonly dir: string;
  private readonly indexes = new Map<string, Prepared>();
  private readonly preparing = new Map<string, Preparing>();
  private generation: number = 0;

  constructor(ctx: common.Context) {
    this.ctx = ctx;
    this.dir = ctx.cacheDir + '/agent-packs-v1';
    this.clear();
  }

  clear(): void {
    this.generation++;
    this.preparing.clear();
    this.indexes.clear();
    try {
      if (fileIo.accessSync(this.dir)) {
        for (const file of fileIo.listFileSync(this.dir)) {
          if (/^[a-z2-7]{26}-[a-f0-9]{32}$/.test(file)) this.remove(this.dir + '/' + file);
        }
      }
    } catch (_) {}
  }

  private remove(path: string): void {
    try { fileIo.unlinkSync(path); } catch (_) {}
  }

  private path(link: string, id: string): string {
    if (!validLink(link) || !validPack(id)) throw new Error('link_range');
    return this.dir + '/' + link + '-' + id;
  }

  private write(path: string, bytes: Uint8Array): void {
    if (!bytes.length || bytes.length > MAX_PACK) throw new Error('link_size');
    try {
      if (!fileIo.accessSync(this.dir)) fileIo.mkdirSync(this.dir, true);
      if (statvfs.getFreeSizeSync(this.dir) < bytes.length + RESERVE) throw new Error('link_storage');
      const file = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
      try {
        if (fileIo.writeSync(file.fd, bytes.buffer, { length: bytes.length }) !== bytes.length) throw new Error('link_storage');
      } finally {
        fileIo.closeSync(file);
      }
    } catch (_) {
      this.remove(path);
      throw new Error('link_storage');
    }
  }

  private stamp(selection: LinkSelection): string {
    return JSON.stringify(selection) + '|' + i18n.getTimeZone().getID() + '|' + linkDay(Date.now());
  }

  async prepare(link: string, keys: LinkKeys, selection: LinkSelection, allowed: () => boolean,
    budget: number = 10000): Promise<LinkIndex> {
    if (!validLink(link) || !allowed()) throw new Error('link_changed');
    const stamp = this.stamp(selection);
    const active = this.preparing.get(link);
    if (active) {
      if (active.stamp !== stamp) throw new Error('link_changed');
      return active.result;
    }
    const version = this.generation;
    const guard = (): void => {
      if (version !== this.generation || !allowed() || this.stamp(selection) !== stamp) throw new Error('link_changed');
    };
    const task: Preparing = { stamp: stamp, result: this.make(link, keys, selection, stamp, budget, guard) };
    this.preparing.set(link, task);
    try {
      return await task.result;
    } finally {
      if (this.preparing.get(link) === task) this.preparing.delete(link);
    }
  }

  private async make(link: string, keys: LinkKeys, selection: LinkSelection, stamp: string, budget: number,
    check: () => void): Promise<LinkIndex> {
    const previous = this.indexes.get(link);
    const partial = previous && previous.stamp === stamp && previous.index.more ? previous : undefined;
    const start = Date.now();
    const covered = partial?.index.coveredUntil ?? start;
    const docs = new LinkDocuments(this.ctx, selection, covered, check);
    const specs = partial ? partial.specs : await docs.specs();
    check();
    const since = specs.find((s: PackSpec): boolean => s.kind === 'library')!.from;
    const scope = scopeOf(selection);
    const packs: PackInfo[] = partial ? partial.index.packs.slice() : [];
    const count = packs.length;
    for (let i = count; i < specs.length; i++) {
      if (i > count && Date.now() - start >= budget) break;
      const spec = specs[i];
      const archive = await docs.archive(link, spec, since);
      try {
        check();
        const sealed = sealDocument(keys, spec.kind, spec.from, archive);
        check();
        this.write(this.path(link, sealed.id), sealed.bytes);
        packs.push({ kind: spec.kind, from: spec.from, to: spec.to, label: spec.label,
          id: sealed.id, bytes: sealed.bytes.length });
      } finally {
        archive.fill(0);
      }
    }
    check();
    const index: LinkIndex = { v: 1, link: link, madeAt: Date.now(), zone: i18n.getTimeZone().getID(),
      since: since, coveredUntil: covered, more: packs.length < specs.length,
      closed: scope.closed, disabled: scope.disabled, packs: packs };
    this.indexes.set(link, { check: check, stamp: stamp, specs: specs, index: index });
    if (previous && !partial) {
      const ids = new Set<string>(packs.map((p: PackInfo): string => p.id));
      for (const row of previous.index.packs) if (!ids.has(row.id)) this.remove(this.path(link, row.id));
    }
    return index;
  }

  current(link: string, selection: LinkSelection): LinkIndex | undefined {
    const saved = this.indexes.get(link);
    return saved && saved.stamp === this.stamp(selection) ? saved.index : undefined;
  }

  payload(index: LinkIndex, id: string, keys: LinkKeys): LinkPayload {
    const version = this.generation;
    const verify = (): void => {
      const prepared = this.indexes.get(index.link);
      prepared?.check();
      const current = prepared?.index;
      if (version !== this.generation || !current || (current !== index &&
        (!id || !current.packs.some((p: PackInfo): boolean => p.id === id)))) throw new Error('link_changed');
    };
    verify();
    if (!id) {
      const data = sealIndex(keys, JSON.stringify(index));
      return { size: data.length, read: (offset: number, size: number): ArrayBuffer => {
        verify();
        checkedSlice(data.length, offset, size);
        return data.slice(offset, offset + size).buffer;
      } };
    }
    const pack = index.packs.find((p: PackInfo): boolean => p.id === id);
    if (!pack || !validPack(id)) throw new Error('link_gone');
    const path = this.path(index.link, id);
    if (!fileIo.accessSync(path) || fileIo.statSync(path).size !== pack.bytes) {
      this.indexes.delete(index.link);
      throw new Error('link_gone');
    }
    return { size: pack.bytes, read: (offset: number, size: number): ArrayBuffer => {
      verify();
      checkedSlice(pack.bytes, offset, size);
      const data = new ArrayBuffer(size);
      const f = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      try {
        if (fileIo.readSync(f.fd, data, { offset: offset, length: size }) !== size) throw new Error('link_storage');
      } finally {
        fileIo.closeSync(f);
      }
      return data;
    } };
  }
}
