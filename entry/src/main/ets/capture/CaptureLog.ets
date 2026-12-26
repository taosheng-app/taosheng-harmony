import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0001;
const TAG: string = 'TAOSHENG';

export function log(k: string, v: string | number): void {
  hilog.info(DOMAIN, TAG, '[TAOSHENG] %{public}s=%{public}s', k, `${v}`);
}
