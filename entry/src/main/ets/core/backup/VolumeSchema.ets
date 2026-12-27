// Wire contract of DayVolumeRows.kt and CaptureDatabase schema 53.
// The version in the archive describes the oldest compatible reader.
export const VOLUME_FORMAT = 37;
export const DAY_SCHEMA = 46;
export const MAX_SCHEMA = 53;
export type Values = Record<string, Object>;

interface TableRule {
  name: string;
  date: string;
  keys: string[];
  types: Map<string, string>;
}

function rule(name: string, date: string, keys: string, spec: string): TableRule {
  const types = new Map<string, string>();
  spec.split(' ').forEach((s: string) => {
    const pair = s.split(':');
    types.set(pair[0], pair[1]);
  });
  return { name: name, date: date, keys: keys.split(' '), types: types };
}

// I integer, T text, R real, B base64 blob, ? nullable. Empty date means state.
const RULES: TableRule[] = [
  rule('folder_recordings', 'startAt', 'id',
    'id:I folderId:T documentUri:T fingerprint:T? fileName:T size:I modified:I startAt:I durationMillis:I number:T? partyName:T? direction:T? state:T importRecordId:I? createdAt:I kind:T pendingId:T? backfill:I notified:I'),
  rule('marks', 'at', 'id',
    'id:I at:I beforeMillis:I afterMillis:I label:T? source:T createdAt:I topicMarkId:I?'),
  rule('topics', 'createdAt', 'id',
    'id:I kind:T name:T? status:T createdAt:I plannedStartAt:I? plannedEndAt:I? repeatRule:I? eventId:I? cardId:I? error:T? revision:I quietOverride:I retainedItemIds:T starred:I quietNotifiedAfter:I? endingNotifiedAt:I? sources:T'),
  rule('topic_spans', 'startAt', 'id',
    'id:I topicId:I startAt:I endAt:I?'),
  rule('topic_marks', 'at', 'id',
    'id:I topicId:I at:I'),
  rule('import_records', 'startAt', 'id',
    'id:I pendingId:T fileName:T kind:T startAt:I endAt:I byChannel:I status:T error:T? cardId:I? ingestComplete:I revision:I summaryRequested:I speakersReady:I importedAt:I? startEstimated:I deviceRecording:I'),
  rule('segments', 'startAt', 'id',
    'id:I startAt:I endAt:I sourceId:T path:T sizeBytes:I status:T attempts:I nextRetryAt:I? error:T? completedAt:I? logId:T? sentMillis:I voiceprintProcessedAt:I? playbackMillis:I firstFailedAt:I? asrSource:T? redoPending:I separateSpeakers:I? importRecordId:I? importChannel:I? speakerCount:I? playbackDigest:I speakerIntervals:T?'),
  rule('transcript_lines', 'startAt', 'id',
    'id:I segmentId:I startAt:I endAt:I text:T speakerTag:T? speakerName:T? eventId:I? digestedAt:I? speakerScore:R? speakerPersonId:I? speakerManual:I voiceInputJson:T? voiceInputPendingUntil:I? originalText:T? textEditedAt:I?'),
  rule('memory_events', 'startAt', 'id',
    'id:I startAt:I endAt:I scene:T title:T summary:T pointsJson:T peopleJson:T place:T? emotion:T? intensity:I? important:I deleted:I createdAt:I model:T starred:I starredAt:I? editedAt:I? originalTitle:T? originalSummary:T? originalPointsJson:T? peopleEditsJson:T? transcriptEditedAt:I? strategy:T?'),
  rule('thing_records', 'at', 'id',
    'id:I thingId:I? name:T action:T place:T? who:T? owner:T at:I sourceLineId:I? sourceText:T? status:T origin:T explicit:I sameAsId:I? createdAt:I acceptedAt:I? aliasesJson:T'),
  rule('memory_items', 'createdAt', 'id',
    'id:I eventId:I? category:T kind:T? content:T dueText:T? dueAt:I? who:T? lineId:I? status:T createdAt:I doneAt:I? statusChangedAt:I? sortOrder:I? mergedInto:I? noMerge:I deleted:I editedAt:I? doneHintLineId:I? doneHintAt:I? dismissedDoneLinesJson:T reminderVersion:I origin:T sourceText:T? strongReminder:I attributionUncertain:I'),
  rule('skill_cards', 'at', 'id',
    'id:I skillId:T skillVersion:I skillName:T icon:T date:I entity:T at:I endAt:I? title:T summary:T fieldsJson:T valuesJson:T evidenceJson:T generatedAt:I manual:I deletedAt:I? aliasesJson:T editedValuesJson:T? phoneNotificationPending:I'),
  rule('reviews', 'generatedAt', 'id',
    'id:I type:T startDate:T endDate:T brief:T sectionsJson:T generatedAt:I model:T'),
  rule('ask_conversations', 'createdAt', 'id',
    'id:I createdAt:I title:T'),
  rule('ask_messages', 'at', 'id',
    'id:I conversationId:I role:T text:T sourcesJson:T at:I error:T? actionJson:T?'),
  rule('asr_attempts', 'at', 'id',
    'id:I segmentId:I? at:I result:T errorType:T? elapsedMillis:I sentMillis:I logId:T?'),
  rule('asr_usage', 'day', 'day',
    'day:T sentMillis:I inputTokens:I outputTokens:I'),
  rule('llm_usage_v2', 'day', 'day purpose',
    'day:T purpose:T promptTokens:I completionTokens:I calls:I cachedTokens:I'),
  rule('skill_runs', 'at', 'id',
    'id:I skillId:T date:I at:I ok:I result:T tokens:I kind:T retryable:I purpose:T'),
  rule('app_power', 'at', 'id',
    'id:I at:I elapsedMs:I session:T cpuMs:I txBytes:I rxBytes:I micMs:I charging:I? chargeEpoch:I capacityMah:R'),
  rule('battery', 'at', 'id',
    'id:I at:I percent:I? charging:I?'),
  rule('heartbeats', 'at', 'id',
    'id:I at:I intervalStart:I running:I session:T'),
  rule('watchdog', 'at', 'id',
    'id:I at:I type:T detail:T? batteryPercent:I? charging:I? gapStart:I? gapEnd:I?'),
  rule('env_sounds', 'startAt', 'segmentId',
    'segmentId:I startAt:I endAt:I path:T verdict:T reason:T? tags:T sounds:T scores:T skipped:I markMedia:I restored:I reportedWrong:I elapsedMs:I'),
  rule('location_points', 'at', 'id',
    'id:I at:I lat:R lng:R accuracy:R provider:T'),
  rule('screen_events', 'at', 'id',
    'id:I at:I pkg:T cls:T type:I'),
  rule('playback_rows', 'fromAt', 'id',
    'id:I sessionKey:T pkg:T name:T title:T? subtitle:T? fromAt:I untilAt:I? lastSeenAt:I'),
  rule('nights', 'start', 'id',
    'id:I date:T start:I end:I state:T payload:T signals:T createdAt:I updatedAt:I kind:T windowId:T'),
  rule('night_events', 'start', 'id',
    'id:I nightId:I start:I end:I kind:T payload:T certainty:R vetoed:I'),
  rule('night_clips', 'start', 'id',
    'id:I nightId:I start:I end:I path:T? scores:B features:T confirmed:I expiresAt:I candidate:I'),
  rule('night_envelope', 'start', 'nightId',
    'nightId:I start:I points:B'),
  rule('night_feedback', 'at', 'id',
    'id:I nightId:I eventId:I kind:T yes:I scores:B features:T at:I'),
  rule('night_dreams', 'at', 'id',
    'id:I nightId:I at:I until:I payload:T'),
  rule('import_fingerprints', '', 'fingerprint',
    'fingerprint:T seenAt:I importRecordId:I?'),
  rule('folder_observations', '', 'folderId documentId',
    'folderId:T documentId:T size:I modified:I ignored:I fingerprint:T?'),
  rule('device_transfers', '', 'key',
    'key:T device:T fileId:T name:T size:I? startedAt:I? duration:I? format:T fromMillis:I toMillis:I phoneStart:I received:I imported:I deleted:I'),
  rule('things', '', 'id',
    'id:I name:T aliasesJson:T owner:T createdAt:I updatedAt:I deleted:I'),
  rule('thing_watch_state', '', 'slot',
    'slot:I watermark:I enabled:I revision:I failedEnd:I? failures:I'),
  rule('voiceprint_people', '', 'id',
    'id:I name:T createdAt:I'),
  rule('voiceprint_samples', '', 'id',
    'id:I source:T sourceLineId:I? segmentId:I? groupKey:T? vector:B durationMillis:I createdAt:I personId:I'),
  rule('voiceprint_exclusions', '', 'segmentId groupKey',
    'segmentId:I groupKey:T createdAt:I'),
  rule('voiceprint_others', '', 'segmentId groupKey',
    'segmentId:I groupKey:T sourceLineId:I source:T recordedAt:I createdAt:I vector:B'),
  rule('location_places', '', 'cell',
    'cell:T name:T address:T source:T at:I lat:R? lng:R? home:I'),
  rule('screen_app_names', '', 'pkg',
    'pkg:T name:T updatedAt:I'),
  rule('screen_pull_state', '', 'source',
    'source:T coveredUntil:I? floor:I'),
  rule('screen_coverage_gaps', '', 'id',
    'id:I source:T fromAt:I untilAt:I code:T'),
  rule('night_tags', '', 'id',
    'id:I name:T preset:I'),
  rule('night_tag_links', '', 'nightId tagId',
    'nightId:I tagId:I state:T'),
  rule('night_personal', '', 'kind',
    'kind:T payload:T trainedAt:I feedbackCount:I'),
  rule('night_weeks', '', 'weekStart',
    'weekStart:T payload:T pushState:T'),
  rule('night_notice', '', 'key',
    'key:T at:I muted:I'),
];
const TABLES = new Map<string, TableRule>();
RULES.forEach((r: TableRule) => TABLES.set(r.name, r));

function tableRule(name: string): TableRule {
  const r = TABLES.get(name);
  if (r === undefined) throw new Error('Unsupported backup table');
  return r;
}

function metadata(name: string): string[] {
  switch (name) {
    case 'import_records': return ['importedAt', 'startEstimated', 'deviceRecording'];
    case 'topics': return ['sources'];
    case 'import_fingerprints': return ['importRecordId'];
    case 'memory_items': return ['attributionUncertain'];
    case 'memory_events': return ['strategy'];
    default: return [];
  }
}

export function recordOf(v: Object | null | undefined): Values {
  if (v === null || typeof v !== 'object' || Array.isArray(v)) throw new Error('Invalid backup record');
  return v as Values;
}

function validateType(type: string, v: Object | null): boolean {
  if (v === null) return type.endsWith('?');
  switch (type.charAt(0)) {
    case 'I': return typeof v === 'number' && Number.isSafeInteger(v);
    case 'R': return typeof v === 'number' && Number.isFinite(v);
    case 'T': return typeof v === 'string';
    case 'B': {
      const b = recordOf(v)['blob'];
      return typeof b === 'string' && b.length % 4 === 0 && /^[A-Za-z0-9+/]*={0,2}$/.test(b);
    }
    default: return false;
  }
}

function validateRow(r: TableRule, v: Values): void {
  const names = Object.keys(v);
  for (let i = 0; i < names.length; i++) {
    const key = names[i];
    const type = r.types.get(key);
    if (type === undefined || !validateType(type, v[key])) throw new Error(`Invalid ${r.name}.${key}${type ? '' : ' column'}`);
  }
  r.keys.forEach((k: string) => {
    if (v[k] === undefined || v[k] === null) throw new Error('Missing backup row id');
  });
  if (r.date.length && v[r.date] === undefined) throw new Error('Missing backup row date');
}

export interface VolumeRow {
  table: string;
  values: Values;
}

export function parseVolumeRow(line: string, global: boolean): VolumeRow {
  const wire = recordOf(JSON.parse(line) as Object);
  const original = wire['table'] as string;
  const name = original === 'llm_usage' ? 'llm_usage_v2' : original;
  const r = tableRule(name);
  if (global !== (r.date === '')) throw new Error('Incorrect backup volume');
  const v = recordOf(wire['values']);
  if (original === 'llm_usage') v['purpose'] = 'Other';
  metadata(name).forEach((key: string) => {
    if (wire[key] !== undefined) v[key] = wire[key];
  });
  validateRow(r, v);
  return { table: name, values: v };
}

export function volumeKey(name: string, v: Values): string {
  return JSON.stringify(tableRule(name).keys.map((k: string) => v[k]));
}

export function volumeDate(at: number): string {
  // Android uses Asia/Shanghai regardless of device locale for the day boundary.
  return new Date(at + 8 * 3600000).toISOString().substring(0, 10);
}

export function volumeDay(name: string, values: Values): string {
  const key = tableRule(name).date;
  if (key === '') return '';
  const at = values[key];
  if (typeof at === 'number') return volumeDate(at);
  if (typeof at === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(at)) return at;
  throw new Error('Invalid backup date');
}

export function encodeVolumeRow(name: string, values: Values): string {
  validateRow(tableRule(name), values);
  const wire: Record<string, Object> = {};
  wire['table'] = name;
  const body: Record<string, Object> = {};
  wire['values'] = body;
  const fields = metadata(name);
  Object.keys(values).forEach((key: string) => {
    if (fields.includes(key)) wire[key] = values[key];
    else body[key] = values[key];
  });
  if (name === 'import_records') wire['sessionFormat'] = 1;
  return JSON.stringify(wire) + '\n';
}
