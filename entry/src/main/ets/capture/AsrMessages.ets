import { LiveOrigin } from '../core/devices/LiveOrigin';
import { Context } from '@kit.AbilityKit';

export interface InitMsg {
  msgType: string;
  context: Context;
  tier: number;
  numThreads: number;
  arenaOff: boolean;
  vadOnly: boolean;
}

export interface AudioMsg {
  card?: LiveOrigin;
  msgType: string;
  samples: Float32Array;
  seq: number;
  /** 这一块 PCM 到达 readData 回调时的墙钟毫秒，用于给暂存片段定开始时间。 */
  atMs?: number;
}

export interface CtrlMsg {
  msgType: string;
}

export interface ReadyMsg {
  msgType: string;
  ok: boolean;
  tier: number;
  loadMs: number;
  modelFile: string;
  provider: string;
  windowSize: number;
  err: string;
}

export interface SegmentMsg {
  msgType: string;
  index: number;
  text: string;
  /** 文件内偏移用于播放，采集时刻用于原话日期和时间线。 */
  startSec: number;
  endSec: number;
  capturedAtMs?: number;
  decodeMs: number;
  rtf: number;
  lang: string;
}

export interface StoppedMsg {
  msgType: string;
  segments: number;
  audioSec: number;
  decodeMs: number;
}

export interface SegmentAudioMsg {
  card?: LiveOrigin;
  msgType: string;
  index: number;
  /** 文件内偏移用于播放，采集时刻用于原话日期和时间线。 */
  startSec: number;
  endSec: number;
  capturedAtMs?: number;
  samples: Float32Array;
  /** 已落到 segment-spool 的片段 id；页面保存 WAV + 待上传任务成功后发 spool_ack 删除。 */
  spool?: string;
}

export interface ErrorMsg {
  msgType: string;
  where: string;
  message: string;
}
