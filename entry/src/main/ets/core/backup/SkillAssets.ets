import { fileIo } from '@kit.CoreFileKit';
import { SkillDef } from '../Skills';
import { Values, recordOf } from './VolumeSchema';
import { VolumeWriter } from './VolumeWriter';
import { NativeSnapshot, putIf } from './NativeSnapshot';
import { portableAsset, volumeFiles } from './VolumeFiles';
import { writeNative } from './RestoreValues';

function validKey(key: string): boolean {
  return /^[a-z0-9_]+$/.test(key) && key !== '__proto__' && key !== 'constructor';
}

function convertOverrides(source: Values, android: boolean): string {
  const result: Record<string, Object> = {};
  for (const key of Object.keys(source)) {
    if (!validKey(key)) continue;
    const value = recordOf(source[key]);
    const entry: Record<string, Object> = {};
    for (const field of ['enabled', 'push', 'presetId']) putIf(entry, field, value[field]);
    if (android) {
      if (value['scheduleMinutes'] !== undefined) {
        const schedule: Record<string, Object> = {
          'type': 'Daily', 'minutes': value['scheduleMinutes'], 'weekdays': value['scheduleWeekdays'] || []
        };
        entry['schedule'] = schedule;
      }
      if (value['pushStart'] !== undefined && value['pushEnd'] !== undefined) {
        const range: Record<string, Object> = { 'start': value['pushStart'], 'end': value['pushEnd'] };
        entry['pushWindow'] = range;
      }
    } else {
      if (value['schedule']) {
        const schedule = recordOf(value['schedule']);
        entry['scheduleMinutes'] = schedule['minutes'];
        entry['scheduleWeekdays'] = schedule['weekdays'] || [];
      }
      if (value['pushWindow']) {
        const range = recordOf(value['pushWindow']);
        entry['pushStart'] = range['start'];
        entry['pushEnd'] = range['end'];
      }
    }
    result[key] = entry;
  }
  return JSON.stringify(result);
}

function skillFile(id: string, text: string, android: boolean): string {
  const obj = recordOf(JSON.parse(text) as Object);
  if (obj['id'] !== id || !validKey(id) || !id.startsWith('my_') || !Array.isArray(obj['fields'])) {
    throw new Error('Invalid skill definition');
  }
  const result: Record<string, Object> = {};
  for (const key of ['id', 'name', 'summary', 'icon', 'version', 'enabled', 'fields', 'maxCardsPerDay', 'push', 'order', 'gate']) {
    result[key] = obj[key];
  }
  if (android) {
    const d = obj as Object as SkillDef;
    const trigger: Record<string, Object> = { 'type': d.triggerType || 'Manual' };
    if (d.triggerType === 'Daily') {
      trigger['minutes'] = d.triggerMinutes;
      trigger['weekdays'] = d.weekdays || [];
    } else if (d.triggerType === 'AfterDigest') {
      trigger['minGapMinutes'] = d.minGapMinutes;
    }
    const scope: Record<string, Object> = {
      'range': d.range || 'Day', 'speakers': d.speakers || 'All', 'includeLines': d.includeLines === true
    };
    result['formatVersion'] = 1;
    result['scope'] = scope;
    result['trigger'] = trigger;
    if (d.sourceId) {
      result['sourceId'] = d.sourceId;
      result['sourceVersion'] = d.sourceVersion;
    }
    putIf(result, 'presetId', d.presetId);
  } else {
    if (obj['formatVersion'] !== 1) throw new Error('Unsupported skill definition');
    const trigger = recordOf(obj['trigger']);
    const scope = recordOf(obj['scope']);
    result['origin'] = 'Mine';
    result['triggerType'] = trigger['type'];
    result['triggerMinutes'] = trigger['minutes'] ?? 1260;
    result['weekdays'] = trigger['weekdays'] || [];
    result['minGapMinutes'] = trigger['minGapMinutes'] ?? 60;
    result['speakers'] = scope['speakers'];
    result['range'] = scope['range'];
    result['includeLines'] = scope['includeLines'];
    result['presetId'] = obj['presetId'] || '';
    result['sourceId'] = obj['sourceId'] || '';
    result['sourceVersion'] = obj['sourceVersion'] || 0;
    result['promptCustomized'] = false;
    result['upstreamUpdated'] = false;
  }
  return JSON.stringify(result);
}

function convert(rel: string, text: string, android: boolean): string {
  if (rel === 'skills/overrides.json') return convertOverrides(recordOf(JSON.parse(text) as Object), android);
  if (rel.endsWith('/skill.json')) return skillFile(rel.split('/')[2], text, android);
  return text;
}

export function exportAssets(data: NativeSnapshot, writer: VolumeWriter): void {
  const names: string[] = [];
  if (data.exists('skills/overrides.json')) names.push('skills/overrides.json');
  for (const dir of ['prompts', 'skills/prompts']) {
    for (const name of data.names(dir)) names.push(dir + '/' + name);
  }
  for (const id of data.names('skills/mine')) {
    if (!/^my_[a-z0-9_]+$/.test(id)) continue;
    const dir = 'skills/mine/' + id;
    for (const name of data.names(dir)) names.push(dir + '/' + name);
  }
  for (const rel of names) {
    const path = 'files/' + rel;
    if (portableAsset(path)) writer.asset(path, convert(rel, data.text(rel), true));
  }
}

export function restoreAssets(files: string, out: string): void {
  if (!files || !fileIo.accessSync(files)) return;
  for (const rel of volumeFiles(files)) {
    if (!portableAsset('files/' + rel)) continue;
    const file = files + '/' + rel;
    const text = fileIo.statSync(file).size ? fileIo.readTextSync(file) : '';
    writeNative(out, rel, convert(rel, text, false));
  }
}
