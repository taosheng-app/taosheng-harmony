import { fileIo } from '@kit.CoreFileKit';

export function wavDuration(path: string): number {
  let fd: number = -1;
  try {
    const st = fileIo.statSync(path);
    if (st.size <= 44) {
      return 0;
    }
    fd = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY).fd;
    const headLen: number = 44;
    const buf: ArrayBuffer = new ArrayBuffer(headLen);
    const read: number = fileIo.readSync(fd, buf);
    fileIo.closeSync(fd);
    fd = -1;
    if (read >= 44) {
      const v: DataView = new DataView(buf);
      // 本应用写出的是标准 44 字节 PCM 头：28=byteRate，40=data chunk 字节数（小端）。
      const byteRate: number = v.getUint32(28, true);
      const dataSize: number = v.getUint32(40, true);
      if (byteRate > 0 && dataSize > 0) {
        return Math.round(dataSize * 1000 / byteRate);
      }
    }
    return Math.round((st.size - 44) * 1000 / (16000 * 2));
  } catch (e) {
    if (fd >= 0) {
      try {
        fileIo.closeSync(fd);
      } catch (e2) {
      }
    }
    return 0;
  }
}
