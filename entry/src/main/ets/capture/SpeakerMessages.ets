import { Context } from '@kit.AbilityKit';

export interface SpeakerInitMsg {
  msgType: string;
  context: Context;
}

export interface SpeakerJobMsg {
  audio?: ArrayBuffer;
  constrained?: boolean;
  msgType: string;
  seq: number;
  path: string;
  day: string;
  starts: number[];
  ends: number[];
}

export interface SpeakerResult {
  msgType: string;
  seq: number;
  ok: boolean;
  ms: number;
  diarMs: number;
  turns: number;
  speakers: number;
  hasTurns: boolean;
  tag: string[];
  overlap: boolean[];
  who: string[];
  score: number[];
  multi: boolean[];
  /** 当天说话人档案 id（P1/P2…）；标注页按档案名回显，历史行也能追出名字。 */
  profile: string[];
  err: string;
}

export interface SpeakerReady {
  msgType: string;
  ok: boolean;
  ms: number;
  err: string;
}
