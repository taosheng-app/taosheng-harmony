import { RecorderTransport } from './Transport';

export interface CardSpan {
  at: number;
  duration: number;
}

export interface CardRecording {
  checksum?: number;
  durationKnown?: boolean;
  spans?: CardSpan[];
  name: string;
  start: number;
  duration: number;
  size: number;
  format: string;
  revision: string;
  estimated: boolean;
}

export interface RecorderStatus {
  percent: number;
  charging: boolean;
  state: string;
  total: number;
  free: number;
  version: string;
  casePercent: number;
  serial: string;
}

export function blankStatus(): RecorderStatus {
  return { percent: -1, charging: false, state: '', total: -1, free: -1, version: '', casePercent: -1, serial: '' };
}

export interface TransferSink {
  offset: number;
  cancelled: boolean;
  checksum?: number;
  write(data: Uint8Array): void;
}

/** 列目录和同步均不允许隐式启动录音。写入、确认收妥、删除是三个独立操作。 */
export interface RecorderDriver {
  link: RecorderTransport;
  status: RecorderStatus;
  open(): Promise<void>;
  refresh(): Promise<void>;
  files(): Promise<CardRecording[]>;
  pull(file: CardRecording, sink: TransferSink): Promise<void>;
  accept(file: CardRecording): Promise<void>;
  close(): Promise<void>;
}
