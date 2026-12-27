/** The offset is in 16 kHz samples, not the phone's wall clock. An empty key forbids deduplication. */
export interface LiveOrigin {
  kind: string;
  key: string;
  stream: number;
  from: number;
}

export function differentInput(first: LiveOrigin | undefined, next: LiveOrigin | undefined, count: number): boolean {
  if (!first || !next) return !!first !== !!next;
  return first.stream !== next.stream || first.key !== next.key || first.kind !== next.kind ||
    first.from + count !== next.from;
}

export function shiftOrigin(origin: LiveOrigin | undefined, samples: number): LiveOrigin | undefined {
  if (!origin) return undefined;
  return { kind: origin.kind, stream: origin.stream, key: origin.key, from: origin.from + samples };
}
