export interface HourEntry {
  hour: number;
  index: number;
  label: string;
}

export interface HourBand {
  hour: number;
  start: number;
  count: number;
  top: number;
  height: number;
}

/** Entries follow visible list order, including descending order. Indices refer to the full lazy list. */
export class HourIndex {
  static visible(entries: HourEntry[]): boolean {
    if (entries.length < 6) return false;
    const hours = new Set<number>();
    for (const e of entries) {
      hours.add(e.hour);
      if (hours.size >= 3) return true;
    }
    return false;
  }

  static layout(entries: HourEntry[], available: number): HourBand[] {
    const bands: HourBand[] = [];
    if (available <= 0) return bands;
    for (let i = 0; i < entries.length; i++) {
      const last = bands[bands.length - 1];
      if (last && last.hour === entries[i].hour) last.count++;
      else bands.push({ hour: entries[i].hour, start: i, count: 1, top: 0, height: 0 });
    }
    if (bands.length === 0) return bands;
    const total = Math.min(available, Math.max(bands.length * 24, entries.length * 19.2));
    const minimum = Math.min(24, total / bands.length);
    let spare = total - minimum * bands.length;
    let extra = entries.length - bands.length;
    let y = 0;
    for (const band of bands) {
      band.top = y;
      band.height = minimum + (extra > 0 ? spare * (band.count - 1) / extra : 0);
      y += band.height;
    }
    return bands;
  }

  static pick(bands: HourBand[], y: number, drag: boolean): number {
    if (!bands.length) return -1;
    for (const b of bands) {
      if (y < b.top + b.height || b === bands[bands.length - 1]) {
        const offset = Math.floor((y - b.top) * b.count / b.height);
        return b.start + (drag ? Math.min(b.count - 1, Math.max(0, offset)) : 0);
      }
    }
    return -1;
  }

  static position(bands: HourBand[], index: number): number {
    for (const b of bands) {
      if (index >= b.start && index < b.start + b.count) {
        return b.top + b.height * (index - b.start + 0.5) / b.count;
      }
    }
    return 0;
  }
}
