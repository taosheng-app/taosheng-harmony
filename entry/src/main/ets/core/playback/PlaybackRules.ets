export const PLAYBACK_NORMAL: string = 'Digest';
export const PLAYBACK_PAUSE: string = 'NoRecord';
export const PLAYBACK_SKIP: string = 'Skip';
export const PLAYBACK_TEXT: string = 'Transcribe';
export const PLAYBACK_OPTIONS: string[] = [PLAYBACK_PAUSE, PLAYBACK_SKIP, PLAYBACK_TEXT, PLAYBACK_NORMAL];

export function playbackMode(mode: string): string {
  return PLAYBACK_OPTIONS.includes(mode) ? mode : PLAYBACK_NORMAL;
}

export interface SoundInterval {
  start: number;
  end: number;
}

/** 重叠或相邻区间只算一次，避免路由变化和前后保护时间重复叠加。 */
export function coveredMillis(start: number, duration: number, audible: SoundInterval[]): number {
  const end = start + duration;
  let cursor = start;
  let total = 0;
  const ordered = audible.slice().sort((a: SoundInterval, b: SoundInterval): number => a.start - b.start);
  for (const item of ordered) {
    const a = Math.max(cursor, item.start);
    const b = Math.min(end, item.end);
    if (b > a) {
      total += b - a;
      cursor = b;
    }
    if (cursor >= end) break;
  }
  return total;
}

export function outputRoute(actual: number[], preferred: number[], speaker: number): string {
  const routes = actual.filter(n => n > 0);
  const effective = routes.length ? routes : preferred.filter(n => n > 0);
  if (effective.length === 0) return 'unknown';
  return effective.includes(speaker) ? 'speaker' : 'other';
}

export interface PlaybackAction {
  skip: boolean;
  review: boolean;
  audible: boolean;
}

export function playbackAction(mode: string, duration: number, millis: number): PlaybackAction {
  const majority = duration > 0 && millis * 2 >= duration;
  return { skip: majority && mode === PLAYBACK_SKIP,
    review: majority && (mode === PLAYBACK_TEXT || mode === PLAYBACK_PAUSE), audible: majority };
}

export class PlaybackPause {
  private lastPlaying: number = -1;
  private until: number = -1;
  private active: boolean = false;

  update(mode: string, playing: boolean, now: number): boolean {
    if (mode !== PLAYBACK_PAUSE) {
      this.lastPlaying = -1;
      this.until = -1;
      this.active = false;
    } else if (playing) {
      this.lastPlaying = now;
      this.until = -1;
      this.active = true;
    } else if (this.active) {
      if (this.until < 0 || now < this.lastPlaying || this.until > now + 2000) {
        this.until = now + 2000;
        this.lastPlaying = now;
      }
      this.active = now < this.until;
    }
    return this.active;
  }
}
