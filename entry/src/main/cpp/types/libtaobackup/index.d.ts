/** File-only ZIP32 archives. Paths are relative to an application-owned directory. */
export function writeZip(root: string, names: string[], dest: string): Promise<number>;
/** Extract to a new empty sandbox. Returns the total uncompressed size. */
export function readZip(source: string, dest: string, maxBytes: number): Promise<number>;
export function documentZip(names: string[], contents: string[]): Promise<ArrayBuffer>;
