import { fileIo } from '@kit.CoreFileKit';
import { CardRecording, TransferSink } from './RecorderDriver';
import { crc32, OpusPages } from './PacketAudio';

const MAX_RAW: number = 1024 * 1024 * 1024;

function put(fd: number, data: Uint8Array): void {
  const bytes = data.byteOffset === 0 && data.length === data.buffer.byteLength ? data.buffer : data.slice().buffer;
  if (fileIo.writeSync(fd, bytes as ArrayBuffer) !== data.length) throw new Error('card_storage');
}

function read(fd: number, offset: number, length: number): Uint8Array {
  const buffer = new ArrayBuffer(length);
  if (fileIo.readSync(fd, buffer, { offset: offset, length: length }) !== length) throw new Error('card_storage');
  return new Uint8Array(buffer);
}

export function yieldTransfer(): Promise<void> {
  return new Promise<void>((resolve) => { setTimeout(resolve, 1); });
}

export class TransferFile implements TransferSink {
  private output?: fileIo.File;
  private data = new Uint8Array(8192);
  private used: number = 0;
  private unflushed: number = 0;
  private limit: number;
  private progress: (n: number) => void;
  private stopped: () => boolean;
  private verify: boolean;
  private readonly frameSize: number;
  checksum: number = 0;
  offset: number = 0;

  constructor(file: CardRecording, stopped: () => boolean, progress: (n: number) => void) {
    this.verify = file.checksum !== undefined;
    this.frameSize = file.format === 'opus160' ? 160 : 1;
    this.limit = file.format === 'opus160' || file.size === 0 ? MAX_RAW : Math.min(MAX_RAW, file.size);
    this.stopped = stopped;
    this.progress = progress;
  }

  get cancelled(): boolean { return this.stopped(); }

  async open(path: string): Promise<void> {
    if (fileIo.accessSync(path)) {
      this.offset = fileIo.statSync(path).size;
      if (this.offset > this.limit) throw new Error('card_gap');
      if (this.offset % this.frameSize) {
        // 进程中断可能只写入半帧。按上一个完整包的边界续取。
        this.offset -= this.offset % this.frameSize;
        const f = fileIo.openSync(path, fileIo.OpenMode.WRITE_ONLY);
        try { fileIo.truncateSync(f.fd, this.offset); } finally { fileIo.closeSync(f); }
      }
      if (this.verify) {
        const f = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
        try {
          const block = 262144;
          for (let i = 0; i < this.offset; i += block) {
            if (this.cancelled) throw new Error('card_cancelled');
            this.checksum = crc32(read(f.fd, i, Math.min(block, this.offset - i)), this.checksum);
            if (i % (block * 8) === 0) await yieldTransfer();
          }
        } finally { fileIo.closeSync(f); }
      }
    }
    this.output = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.APPEND | fileIo.OpenMode.WRITE_ONLY);
    this.progress(this.offset);
  }

  private flush(): void {
    if (this.used === 0) return;
    if (!this.output) throw new Error('card_storage');
    const used = this.used;
    this.used = 0;
    put(this.output.fd, this.data.subarray(0, used));
    this.unflushed += used;
    if (this.unflushed >= 262144) {
      fileIo.fsyncSync(this.output.fd);
      this.unflushed = 0;
    }
  }

  write(bytes: Uint8Array): void {
    if (!this.output || this.offset + bytes.length > this.limit) throw new Error('card_storage');
    if (this.cancelled) throw new Error('card_cancelled');
    if (this.verify) this.checksum = crc32(bytes, this.checksum);
    let at = 0;
    while (at < bytes.length) {
      const n = Math.min(bytes.length - at, this.data.length - this.used);
      this.data.set(bytes.subarray(at, at + n), this.used);
      this.used += n;
      at += n;
      if (this.used === this.data.length) this.flush();
    }
    this.offset += bytes.length;
    this.progress(this.offset);
  }

  close(): void {
    if (!this.output) return;
    try {
      this.flush();
      fileIo.fsyncSync(this.output.fd);
    } finally {
      fileIo.closeSync(this.output);
      this.output = undefined;
    }
  }
}

export async function packetAudio(path: string, dest: string, width: number, stopped: () => boolean): Promise<void> {
  const size = fileIo.statSync(path).size;
  const end = width === 40 ? size - size % width : size;
  if (!end || end % width || size > MAX_RAW) throw new Error('card_frame');
  const encoder = new OpusPages(width);
  const input = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  try {
    const output = fileIo.openSync(dest, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      const page = width * 50;
      for (let at = 0; at < end; at += page) {
        if (stopped()) throw new Error('card_cancelled');
        const data = read(input.fd, at, Math.min(page, end - at));
        for (const part of encoder.encode(data, at + data.length === end)) put(output.fd, part);
        if ((at / page) % 40 === 39) await yieldTransfer();
      }
      fileIo.fsyncSync(output.fd);
    } finally { fileIo.closeSync(output); }
  } finally { fileIo.closeSync(input); }
}
