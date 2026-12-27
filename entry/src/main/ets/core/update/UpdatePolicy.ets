/** 应用市场针对当前安装包判定可用性，不拿另一个平台的版本号作比较。 */
export enum UpdateState {
  Idle = 'idle',
  Available = 'available',
  Current = 'current',
  Offline = 'offline',
  Foreground = 'foreground',
  Consent = 'consent',
  Throttled = 'throttled',
  Unsupported = 'unsupported',
  Failure = 'failure',
  DialogFailed = 'dialogFailed',
  DialogShown = 'dialogShown'
}

export interface UpdateCheck {
  state: UpdateState;
  checkedAt: number;
  build: number;
}

export function updateError(code: number): UpdateState {
  if (code === 1009400003) return UpdateState.Offline;
  if (code === 1009400004) return UpdateState.Foreground;
  if (code === 1009400005) return UpdateState.Consent;
  if (code === 1009400006) return UpdateState.Throttled;
  if (code === 801) return UpdateState.Unsupported;
  return UpdateState.Failure;
}

export function updateDue(last: UpdateCheck, build: number, now: number): boolean {
  if (!Number.isFinite(last.checkedAt) || last.checkedAt <= 0 || last.checkedAt > now || last.build !== build) {
    return true;
  }
  let hours: number = 6;
  if (last.state === UpdateState.Offline || last.state === UpdateState.Foreground || last.state === UpdateState.Failure) {
    hours = 0.25;
  }
  return now - last.checkedAt >= hours * 3600000;
}

export function emptyUpdate(): UpdateCheck {
  return { state: UpdateState.Idle, checkedAt: 0, build: 0 };
}

export function storedUpdate(raw: string, build: number): UpdateCheck {
  try {
    const saved = JSON.parse(raw) as UpdateCheck;
    if (saved.build === build && build > 0 && Number.isFinite(saved.checkedAt) && saved.checkedAt > 0 &&
      [UpdateState.Available, UpdateState.Current, UpdateState.Offline, UpdateState.Foreground, UpdateState.Consent,
        UpdateState.Throttled, UpdateState.Unsupported, UpdateState.Failure].includes(saved.state)) {
      return saved;
    }
  } catch (_) {}
  return emptyUpdate();
}
