import { DIGEST_INTERVAL_MIN, DIGEST_INTERVAL_MAX } from '../../core/Settings';

export class IntervalOptions {
  static choices(speech: boolean): number[] {
    return speech ? [0, 15, 30] : [15, 30, 60];
  }

  static index(speech: boolean, live: boolean, interval: number): number {
    if (speech && live) return 0;
    const index = IntervalOptions.choices(speech).indexOf(interval);
    return index < 0 ? 3 : index;
  }

  static valid(value: string): boolean {
    return /^[0-9]{1,3}$/.test(value) && Number(value) >= DIGEST_INTERVAL_MIN && Number(value) <= DIGEST_INTERVAL_MAX;
  }
}
