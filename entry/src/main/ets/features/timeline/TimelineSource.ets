/** 每个时间线实例各自保存可见行和订阅者，供 ArkUI LazyForEach 使用。 */
export class TimelineSource<T> implements IDataSource {
  private rows: T[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.rows.length;
  }

  getData(index: number): T {
    return this.rows[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const i: number = this.listeners.indexOf(listener);
    if (i >= 0) {
      this.listeners.splice(i, 1);
    }
  }

  setRows(rows: T[]): void {
    this.rows = rows;
    this.notifyReload();
  }

  /** 例如切换多选时只通知当前订阅者，不重建行数据或重置滚动位置。 */
  notifyReload(): void {
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }
}
