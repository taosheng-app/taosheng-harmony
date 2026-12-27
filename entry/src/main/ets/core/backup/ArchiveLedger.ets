import { AtomicFile } from '../AtomicFile';
import { backupName } from './BackupCatalog';

export interface ArchiveReceipt {
  name: string;
  hash: string;
  version: string;
  base: string;
}

export interface ArchiveRef {
  name: string;
  base?: string;
  sha256?: string;
}

/** Proof of local creation is never obtained from a downloaded or restored history. */
export class ArchiveLedger {
  private readonly path: string;

  constructor(path: string) {
    this.path = path;
  }

  private load(): ArchiveReceipt[] {
    const text = AtomicFile.readText(this.path);
    if (!text) return [];
    const rows = JSON.parse(text) as ArchiveReceipt[];
    if (!Array.isArray(rows) || !rows.every((row: ArchiveReceipt): boolean => backupName(row.name) &&
      /^[0-9a-f]{64}$/.test(row.hash) && typeof row.version === 'string' &&
      (row.base === '' || backupName(row.base)))) throw new Error('archive_receipt');
    return rows;
  }

  add(name: string, hash: string, version: string, base: string = ''): void {
    const rows = this.load().filter((row: ArchiveReceipt) => row.name !== name);
    rows.unshift({ name: name, hash: hash, version: version, base: base });
    AtomicFile.writeText(this.path, JSON.stringify(rows.slice(0, 256)));
  }

  latest(): ArchiveReceipt | undefined {
    return this.load()[0];
  }

  /** Use insertion order, so a device clock change cannot evict the just-written archive. */
  expired(keep: number, index?: ArchiveRef[]): ArchiveReceipt[] {
    if (![3, 7, 30].includes(keep)) return [];
    const owned = this.load();
    const protect = new Set<string>();
    const match = new Map<string, string>();
    if (index) {
      for (const ref of index) {
        if (ref.base) protect.add(ref.base);
        if (ref.sha256) match.set(ref.name, ref.sha256);
      }
    }
    for (const row of owned.slice(0, keep)) {
      if (row.base) protect.add(row.base);
    }
    return owned.slice(keep).filter((row: ArchiveReceipt): boolean =>
      !protect.has(row.name) && (!index || match.get(row.name) === row.hash));
  }

  forget(names: string[]): void {
    if (names.length) AtomicFile.writeText(this.path,
      JSON.stringify(this.load().filter((row: ArchiveReceipt): boolean => !names.includes(row.name))));
  }
}
