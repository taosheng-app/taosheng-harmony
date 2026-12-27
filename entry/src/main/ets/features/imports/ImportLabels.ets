import { UiLanguage } from '../../i18n/UiLanguage';
import { ImportManager } from '../../core/imports/ImportManager';
import { FolderCount } from '../../core/imports/FolderRules';
import { ImportNotes } from '../../core/imports/ImportNotes';
import { ImportProgress, groupId } from '../../core/imports/ImportRecords';
import { redoDuration } from '../redo/RedoChoices';

export function importError(code: string): string {
  switch (code) {
    case 'import_storage': return UiLanguage.text($r('app.string.ui_imp_error_storage'));
    case 'import_queue': return UiLanguage.text($r('app.string.ui_imp_error_queue'));
    case 'import_changed': return UiLanguage.text($r('app.string.ui_imp_error_changed'));
    case 'import_no_audio': return UiLanguage.text($r('app.string.ui_imp_error_audio'));
    case 'import_unsupported': return UiLanguage.text($r('app.string.ui_imp_error_unsupported'));
    case 'import_unreadable': return UiLanguage.text($r('app.string.ui_imp_error_read'));
    case 'import_interrupted': return UiLanguage.text($r('app.string.ui_imp_error_read'));
    case 'import_invalid_choice': return UiLanguage.text($r('app.string.ui_imp_error_time'));
    case 'import_missing': return UiLanguage.text($r('app.string.ui_imp_error_missing'));
    case 'import_no_access': return UiLanguage.text($r('app.string.ui_imp_error_auth'));
    case 'import_no_service': return UiLanguage.text($r('app.string.ui_imp_error_service'));
    case 'import_same_folder': return UiLanguage.text($r('app.string.ui_imp_error_folder'));
    case 'import_no_text': return UiLanguage.text($r('app.string.ui_imp_error_empty'));
    case 'import_no_model': return UiLanguage.text($r('app.string.ui_imp_error_model'));
    case 'import_notes': return UiLanguage.text($r('app.string.ui_imp_error_notes'));
    case 'import_in_use': return UiLanguage.text($r('app.string.ui_imp_error_busy'));
    case 'import_cancelled': return '';
    default: return UiLanguage.text($r('app.string.ui_imp_error'));
  }
}

export function kindName(kind: string): Resource {
  switch (kind) {
    case 'meeting': return $r('app.string.ui_imp_meeting');
    case 'training': return $r('app.string.ui_imp_training');
    case 'call': return $r('app.string.ui_imp_call');
    default: return $r('app.string.ui_imp_normal');
  }
}

export function kindTip(kind: string): Resource {
  switch (kind) {
    case 'meeting': return $r('app.string.ui_imp_meeting_tip');
    case 'training': return $r('app.string.ui_imp_training_tip');
    case 'call': return $r('app.string.ui_imp_call_tip');
    default: return $r('app.string.ui_imp_normal_tip');
  }
}

export function originName(origin: string): Resource {
  switch (origin) {
    case 'filename': return $r('app.string.ui_imp_name');
    case 'metadata': return $r('app.string.ui_imp_meta');
    case 'modified': return $r('app.string.ui_imp_mtime');
    case 'manual': return $r('app.string.ui_imp_time_manual');
    default: return $r('app.string.ui_imp_rcv');
  }
}

export function periodName(period: string): Resource {
  switch (period) {
    case 'week': return $r('app.string.ui_imp_folder_week');
    case 'month': return $r('app.string.ui_imp_folder_month');
    case 'list': return $r('app.string.ui_imp_folder_list');
    default: return $r('app.string.ui_imp_folder_new');
  }
}

export function folderStats(count: FolderCount): string {
  return UiLanguage.text($r('app.string.ui_imp_folder_summary'),
    [`${count.imported}`, `${count.waiting}`, `${count.listed}`, `${count.failed}`]);
}

export function folderTotals(count: FolderCount): string {
  return UiLanguage.text($r('app.string.ui_imp_folder_preview'),
    [`${count.total}`, count.seconds ? redoDuration(count.seconds * 1000) : '–', `${count.calls}`]);
}

function two(n: number): string {
  return n < 10 ? '0' + n : `${n}`;
}

export function fileDay(at: number): string {
  const date = new Date(at);
  return `${date.getFullYear()}-${two(date.getMonth()+1)}-${two(date.getDate())}`;
}

export function fileClock(at: number): string {
  const date = new Date(at);
  return `${two(date.getHours())}:${two(date.getMinutes())}:${two(date.getSeconds())}`;
}

export function whenRecorded(at: number): string {
  return fileDay(at) + ' ' + fileClock(at);
}

export function recordingStatus(item: ImportProgress): string {
  const entry = item.entry;
  if (entry.state === 'review') {
    return UiLanguage.text($r('app.string.ui_imp_review'));
  }
  if (entry.state === 'failed') {
    return importError(entry.error);
  }
  if (entry.state === 'queued') {
    return UiLanguage.text(ImportManager.current() === entry.id ? $r('app.string.ui_imp_decode') :
      $r('app.string.ui_imp_queued'));
  }
  const labels: string[] = [
    UiLanguage.text($r('app.string.ui_imp_progress'), [`${item.done}`, `${entry.parts}`])
  ];
  if (item.failed > 0) {
    labels.push(UiLanguage.text($r('app.string.ui_imp_asr_fail'), [`${item.failed}`]));
  } else if (item.pending === 0) {
    if (entry.notesError) {
      labels.push(importError(entry.notesError));
    } else if (entry.organize) {
      labels.push(UiLanguage.text(groupId(entry) === ImportNotes.current() ? $r('app.string.ui_imp_org_busy') :
        $r('app.string.ui_imp_org_queued')));
    } else if (entry.summarizedAt) {
      labels.push(UiLanguage.text($r('app.string.ui_imp_org_done')));
    }
  }
  return labels.join(' · ');
}
