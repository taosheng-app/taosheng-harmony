import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { Slicer } from '../Coop';

// 私有暂存目录中的顺序文件。只有完整校验且转换成功后才会进入恢复事务。
export class RecordStream {
  readonly path: string;
  private buffer: string = '';
  private created: boolean = false;

  constructor(path: string) {
    this.path = path;
  }

  add(row: Object): void {
    this.buffer += JSON.stringify(row) + '\n';
    if (this.buffer.length >= 128 * 1024) this.flush();
  }

  flush(): void {
    if (!this.buffer) return;
    const mode = this.created ? fileIo.OpenMode.APPEND : fileIo.OpenMode.TRUNC;
    const file = fileIo.openSync(this.path, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | mode);
    try {
      const bytes = util.TextEncoder.create('utf-8').encodeInto(this.buffer);
      if (fileIo.writeSync(file.fd, bytes.buffer as ArrayBuffer) !== bytes.byteLength) {
        throw new Error('Short backup write');
      }
      this.buffer = '';
      this.created = true;
    } finally {
      fileIo.closeSync(file);
    }
  }

  static async visit<T>(path: string, accept: (item: T, index: number) => void): Promise<void> {
    if (!fileIo.accessSync(path) || !fileIo.statSync(path).size) return;
    const slice = new Slicer();
    const lines = fileIo.readLinesSync(path);
    let count = 0;
    while (true) {
      const line = lines.next();
      if (line.done) return;
      if (!line.value.trim()) continue;
      let row: T;
      try {
        row = JSON.parse(line.value) as T;
      } catch (_) {
        throw new Error('Invalid backup line');
      }
      accept(row, count);
      if (++count % 100 === 0) await slice.step();
    }
  }
}
