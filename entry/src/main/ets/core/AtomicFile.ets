/**
 * 原子文件工具（对齐原版 AtomicFile / `.part → rename` 写入方式）。
 *
 * 用途：关键 JSON / 状态 / 片段文件不再直接 TRUNC 覆盖最终路径。
 * 写入顺序：`<path>.tmp` 写入 → fsync → close → 旧文件挪到 `<path>.bak` → tmp 改名 `<path>` → 删 bak。
 * 进程在任意一步被杀：`recover()`/读取时都能从 `<path>` 或 `<path>.bak` 拿到一份完整版本；
 * 只有从未成功提交过的新文件才会只剩空/无主 tmp，不会留下半截正式文件。
 *
 * 追加写入：APPEND 打开 + 写完整行 + fsync；发现旧文件末尾缺换行时补换行，避免崩溃截断的半行粘住下一行。
 */
import { fileIo } from '@kit.CoreFileKit';

function exists(path: string): boolean {
  try {
    return fileIo.accessSync(path);
  } catch (e) {
    return false;
  }
}

function removeQuiet(path: string): void {
  try {
    if (fileIo.accessSync(path)) {
      fileIo.unlinkSync(path);
    }
  } catch (e) {
    // 清理失败不阻断主流程
  }
}

export class AtomicFile {
  /** 如果正式文件缺失而 `.bak` 在（替换中途被杀），把 `.bak` 恢复；清理无主 `.tmp`。 */
  static recover(path: string): void {
    const bak: string = `${path}.bak`;
    const tmp: string = `${path}.tmp`;
    try {
      if (!exists(path) && exists(bak)) {
        fileIo.renameSync(bak, path);
      } else if (exists(path) && exists(bak)) {
        removeQuiet(bak);
      }
      removeQuiet(tmp);
    } catch (e) {
      // 恢复尽力而为，交给调用方读主路径或备份
    }
  }

  /** 原子写字符串（UTF-8）。目标已存在时先保留 `.bak` 再切换，崩溃后可恢复旧版本。 */
  static writeText(path: string, text: string): void {
    AtomicFile.writeBytes(path, AtomicFile.encodeUtf8(text));
  }

  /** 原子写二进制（ArrayBuffer / 字节数组）。 */
  static writeBytes(path: string, data: ArrayBuffer): void {
    const tmp: string = `${path}.tmp`;
    const bak: string = `${path}.bak`;
    removeQuiet(tmp);
    let fp: fileIo.File | undefined = undefined;
    try {
      fp = fileIo.openSync(tmp, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      const written: number = fileIo.writeSync(fp.fd, data);
      if (written !== data.byteLength) {
        throw new Error('short_write');
      }
      fileIo.fsyncSync(fp.fd);
      fileIo.closeSync(fp);
      fp = undefined;
      if (exists(path)) {
        removeQuiet(bak);
        fileIo.renameSync(path, bak);
      }
      fileIo.renameSync(tmp, path);
      removeQuiet(bak);
    } catch (e) {
      if (fp !== undefined) {
        try {
          fileIo.closeSync(fp);
        } catch (e2) {
          // ignore
        }
      }
      // 失败时尽量恢复旧版本，别让调用方以为已经写成新内容
      try {
        if (!exists(path) && exists(bak)) {
          fileIo.renameSync(bak, path);
        }
      } catch (e3) {
        // ignore
      }
      removeQuiet(tmp);
      throw new Error(`atomic_write_failed:${path}:${e}`);
    }
  }

  /** 读取文本；正式文件缺失时尝试恢复 `.bak`。文件不存在返回空串。 */
  static readText(path: string): string {
    AtomicFile.recover(path);
    if (!exists(path)) {
      return '';
    }
    const fp: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const st = fileIo.statSync(path);
      if (st.size <= 0) {
        return '';
      }
      const buf: ArrayBuffer = new ArrayBuffer(st.size);
      if (fileIo.readSync(fp.fd, buf) !== buf.byteLength) {
        throw new Error('short_read');
      }
      return AtomicFile.decodeUtf8(buf);
    } finally {
      fileIo.closeSync(fp);
    }
  }

  /** 读取二进制；正式文件缺失时尝试恢复 `.bak`。文件不存在返回 undefined。 */
  static readBytes(path: string): ArrayBuffer | undefined {
    AtomicFile.recover(path);
    if (!exists(path)) {
      return undefined;
    }
    const fp: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const st = fileIo.statSync(path);
      if (st.size <= 0) {
        return new ArrayBuffer(0);
      }
      const buf: ArrayBuffer = new ArrayBuffer(st.size);
      if (fileIo.readSync(fp.fd, buf) !== buf.byteLength) {
        throw new Error('short_read');
      }
      return buf;
    } finally {
      fileIo.closeSync(fp);
    }
  }

  /**
   * 原子追加一行（JSONL / 日志）。写完整行 + '\n' + fsync；上一行若因崩溃缺换行则先补换行，
   * 避免下一条有效记录被粘在损坏残行上一起解析失败。
   */
  static appendLine(path: string, line: string): void {
    let needLf: boolean = false;
    try {
      if (fileIo.accessSync(path)) {
        const st = fileIo.statSync(path);
        if (st.size > 0) {
          const rp: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
          try {
            const one: ArrayBuffer = new ArrayBuffer(1);
            if (fileIo.lseek(rp.fd, st.size - 1, fileIo.WhenceType.SEEK_SET) !== st.size - 1 ||
              fileIo.readSync(rp.fd, one) !== 1) throw new Error('short_read');
            needLf = new Uint8Array(one)[0] !== 0x0A;
          } finally {
            fileIo.closeSync(rp);
          }
        }
      }
    } catch (e) {
      throw new Error('atomic_tail_unreadable');
    }
    const text: string = `${needLf ? '\n' : ''}${line}\n`;
    const data: ArrayBuffer = AtomicFile.encodeUtf8(text);
    let fp: fileIo.File | undefined = undefined;
    try {
      fp = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.APPEND | fileIo.OpenMode.WRITE_ONLY);
      const written: number = fileIo.writeSync(fp.fd, data);
      if (written !== data.byteLength) {
        throw new Error('short_write');
      }
      fileIo.fsyncSync(fp.fd);
      fileIo.closeSync(fp);
      fp = undefined;
    } catch (e) {
      if (fp !== undefined) {
        try {
          fileIo.closeSync(fp);
        } catch (e2) {
          // ignore
        }
      }
      throw new Error(`atomic_append_failed:${path}:${e}`);
    }
  }

  static encodeUtf8(text: string): ArrayBuffer {
    const buf: ArrayBuffer = new ArrayBuffer(text.length * 3 + 3);
    const u8: Uint8Array = new Uint8Array(buf);
    let pos: number = 0;
    for (let i = 0; i < text.length; i++) {
      const code: number = text.charCodeAt(i);
      if (code < 0x80) {
        u8[pos++] = code;
      } else if (code < 0x800) {
        u8[pos++] = 0xC0 | (code >> 6);
        u8[pos++] = 0x80 | (code & 0x3F);
      } else if (code >= 0xD800 && code <= 0xDBFF && i + 1 < text.length) {
        const low: number = text.charCodeAt(i + 1);
        if (low >= 0xDC00 && low <= 0xDFFF) {
          const cp: number = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
          u8[pos++] = 0xF0 | (cp >> 18);
          u8[pos++] = 0x80 | ((cp >> 12) & 0x3F);
          u8[pos++] = 0x80 | ((cp >> 6) & 0x3F);
          u8[pos++] = 0x80 | (cp & 0x3F);
          i++;
        } else {
          u8[pos++] = 0xEF;
          u8[pos++] = 0xBF;
          u8[pos++] = 0xBD;
        }
      } else {
        u8[pos++] = 0xE0 | (code >> 12);
        u8[pos++] = 0x80 | ((code >> 6) & 0x3F);
        u8[pos++] = 0x80 | (code & 0x3F);
      }
    }
    return buf.slice(0, pos);
  }

  static decodeUtf8(buf: ArrayBuffer): string {
    // 多字节字符短写时，不能吞掉下一行的换行符或 JSON 开头。
    const u8: Uint8Array = new Uint8Array(buf);
    let out: string = '';
    let i: number = 0;
    while (i < u8.length) {
      const b: number = u8[i];
      let cp: number = 0xFFFD;
      if (b < 0x80) {
        cp = b;
        i += 1;
      } else if (b >= 0xC2 && b < 0xE0 && i + 1 < u8.length && (u8[i + 1] & 0xC0) === 0x80) {
        cp = ((b & 0x1F) << 6) | (u8[i + 1] & 0x3F);
        i += 2;
      } else if (b >= 0xE0 && b < 0xF0 && i + 2 < u8.length &&
        (u8[i + 1] & 0xC0) === 0x80 && (u8[i + 2] & 0xC0) === 0x80 &&
        (b !== 0xE0 || u8[i + 1] >= 0xA0) && (b !== 0xED || u8[i + 1] < 0xA0)) {
        cp = ((b & 0x0F) << 12) | ((u8[i + 1] & 0x3F) << 6) | (u8[i + 2] & 0x3F);
        i += 3;
      } else if (b >= 0xF0 && b <= 0xF4 && i + 3 < u8.length &&
        (u8[i + 1] & 0xC0) === 0x80 && (u8[i + 2] & 0xC0) === 0x80 && (u8[i + 3] & 0xC0) === 0x80 &&
        (b !== 0xF0 || u8[i + 1] >= 0x90) && (b !== 0xF4 || u8[i + 1] < 0x90)) {
        cp = ((b & 0x07) << 18) | ((u8[i + 1] & 0x3F) << 12) | ((u8[i + 2] & 0x3F) << 6) | (u8[i + 3] & 0x3F);
        i += 4;
      } else {
        i += 1;
      }
      if (cp > 0xFFFF) {
        const v: number = cp - 0x10000;
        out += String.fromCharCode(0xD800 + (v >> 10), 0xDC00 + (v & 0x3FF));
      } else {
        out += String.fromCharCode(cp);
      }
    }
    return out;
  }
}