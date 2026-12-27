/** All recorder paths keep the original local time, epoch and sequence suffix. */
export interface RecordingFile {
  id: string;
  at: number;
  imported: boolean;
  playback: boolean;
}

export function recordingFile(day: string, name: string): RecordingFile | undefined {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) return undefined;
  const m = /^(?:(hold|pass|text|part)-[1-9]\d{0,8}-)?(?:live-(?:sonicloud|d3200)-)?\d{2}-\d{2}-\d{2}-\d{2,3}_(\d{10,15})_(\d{1,15})\.wav$/.exec(name);
  if (!m || Number(m[2]) <= 0) return undefined;
  return { id: day + '_' + m[2] + '_' + m[3], at: Number(m[2]), imported: m[3].length >= 13,
    playback: !!m[1] && m[1] !== 'part' };
}
