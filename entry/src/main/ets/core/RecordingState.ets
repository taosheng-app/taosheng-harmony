import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtomicFile } from './AtomicFile';

export interface RecordingState {
  session: string;
  startedAt: number;
  mode: string;
}

/** 录音、设置和诊断共用的会话状态。沿用已有文件名和字段，以便读取旧记录。 */
export class RecordingStateFile {
  private path: string;

  constructor(ctx: common.Context) {
    this.path = `${ctx.filesDir}/recording_state.json`;
  }

  exists(): boolean {
    try {
      return fileIo.accessSync(this.path) || fileIo.accessSync(`${this.path}.bak`);
    } catch (e) {
      // 只有启动提示与诊断读取此标志。异常不能打断采集初始化。
      return false;
    }
  }

  read(): RecordingState | null {
    const text: string = AtomicFile.readText(this.path);
    if (text.trim() === '') {
      return null;
    }
    const state = JSON.parse(text) as RecordingState;
    if (state === null || typeof state.startedAt !== 'number' || !Number.isFinite(state.startedAt)) {
      throw new Error('invalid_recording_state');
    }
    return state;
  }

  startedAt(): number {
    try {
      const state = this.read();
      return state !== null && state.startedAt > 0 ? state.startedAt : 0;
    } catch (e) {
      // 设置页下一次刷新会重试，不能把读失败解释为一次新的录音。
      return 0;
    }
  }

  save(state: RecordingState): void {
    AtomicFile.writeText(this.path, JSON.stringify(state));
  }

  clear(): void {
    // 停录后旧备份也应失效，否则原子读可能将上次会话重新恢复出来。
    const paths: string[] = [`${this.path}.tmp`, `${this.path}.bak`, this.path];
    let failed: boolean = false;
    for (let i = 0; i < paths.length; i++) {
      try {
        if (fileIo.accessSync(paths[i])) {
          fileIo.unlinkSync(paths[i]);
        }
      } catch (e) {
        failed = true;
      }
    }
    if (failed) {
      throw new Error('recording_state_cleanup_failed');
    }
  }
}
