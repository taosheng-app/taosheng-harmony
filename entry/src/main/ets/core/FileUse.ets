/** 主线程多步任务读取原声、导出或生成安全副本时，清理不能穿插到 await 之间。 */
export class FileUse {
  private static readers: number = 0;

  static async during<T>(work: () => Promise<T>): Promise<T> {
    FileUse.readers++;
    try {
      return await work();
    } finally {
      FileUse.readers--;
    }
  }

  static busy(): boolean {
    return FileUse.readers > 0 || AppStorage.get<boolean>('speakerReviewing') === true;
  }
}
