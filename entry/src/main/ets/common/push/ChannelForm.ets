import { AppColors } from '../AppUi';
import { UiLanguage } from '../../i18n/UiLanguage';
import { ChannelField, fields, formats, PushChannel } from '../../core/push/ChannelRules';
import { RecordingFolders } from '../../platform/RecordingFolders';
import { PushFolder } from '../../platform/PushFolder';
import { Choices, SwitchRow } from './ChannelControls';
import { fieldName } from './ChannelLabels';

@Component
export struct ChannelForm {
  @Link row: PushChannel;
  @Link edits: Record<string, string>;
  @Link cleared: string[];
  @Link dirty: boolean;
  choose: () => void = () => {};
  backend: (key: string) => void = () => {};

  private hint(field: ChannelField): ResourceStr {
    if (field.secret && this.row.saved.includes(field.key) && !this.cleared.includes(field.key)) {
      return $r('app.string.ui_bk_webdav_saved');
    }
    if (field.fallback) return field.fallback;
    if (field.optional) return $r('app.string.ui_ch_optional');
    return fieldName(field.key, this.row.kind);
  }

  private update(field: ChannelField, text: string): void {
    if (field.secret) {
      if ((this.edits[field.key] ?? '') === text) return;
      this.edits[field.key] = text;
      if (text) this.cleared = this.cleared.filter(key => key !== field.key);
    } else {
      if ((this.row.values[field.key] ?? '') === text) return;
      this.row.values[field.key] = text;
    }
    this.dirty = true;
  }

  private headerLines(): number[] {
    const count = Math.min(5, (this.edits['headers'] ?? '').split('\n').length + (this.edits['headers'] ? 1 : 0));
    return [0, 1, 2, 3, 4].slice(0, count);
  }

  private header(field: ChannelField, index: number, value: string): void {
    const items = (this.edits[field.key] ?? '').split('\n');
    items[index] = value;
    this.update(field, items.join('\n').replace(/\n+$/, ''));
  }

  @Builder
  input(field: ChannelField) {
    Row({ space: 6 }) {
      Text(fieldName(field.key, this.row.kind) + (field.optional ? ' · ' + UiLanguage.text($r('app.string.ui_ch_optional')) : ''))
        .fontSize(14).fontColor(AppColors.sub).layoutWeight(1)
      if (field.secret && field.optional && this.row.saved.includes(field.key) && !this.cleared.includes(field.key)) {
        Text($r('app.string.ui_clear')).fontSize(13).fontColor(AppColors.danger).padding(4)
          .onClick(() => {
            this.cleared = this.cleared.concat([field.key]);
            this.update(field, '');
          })
      }
    }.width('100%')
    if (field.key === 'treeUri') {
      Button(this.row.values['treeUri'] ? RecordingFolders.folderName(this.row.values['treeUri']) :
        UiLanguage.text($r('app.string.ui_ch_local_pick'))).width('100%').height(42).fontSize(14)
        .backgroundColor(AppColors.primarySoft).fontColor(AppColors.primary).enabled(PushFolder.supported())
        .onClick(() => { this.choose(); })
      if (!PushFolder.supported()) {
        Text($r('app.string.ui_ch_no_folder')).fontSize(13).fontColor(AppColors.amber).width('100%')
      }
    } else if (field.key === 'headers') {
      ForEach(this.headerLines(), (index: number) => {
        TextInput({ text: (this.edits[field.key] ?? '').split('\n')[index] ?? '', placeholder: this.hint(field) })
          .width('100%').height(46).borderRadius(14).fontSize(14).type(InputType.Password).enableAutoFill(false)
          .fontColor(AppColors.text).backgroundColor(AppColors.cardSoft)
          .onChange((value: string) => { this.header(field, index, value); })
      }, (index: number) => String(index))
      Text($r('app.string.ui_ch_header_hint')).fontSize(12).fontColor(AppColors.faint).width('100%')
    } else {
      TextInput({ text: field.secret ? (this.edits[field.key] ?? '') : (this.row.values[field.key] ?? ''),
        placeholder: this.hint(field) }).width('100%').height(46).borderRadius(14).fontSize(14)
        .type(field.secret ? InputType.Password : field.key === 'port' ? InputType.Number : InputType.Normal)
        .enableAutoFill(false).backgroundColor(AppColors.cardSoft).fontColor(AppColors.text)
        .onChange((value: string) => { this.update(field, value); })
    }
  }

  build() {
    Column({ space: 12 }) {
      Text($r('app.string.ui_ch_name')).fontSize(13).fontColor(AppColors.sub).width('100%')
      TextInput({ text: this.row.name, placeholder: $r('app.string.ui_ch_name') }).height(46).width('100%').borderRadius(14)
        .backgroundColor(AppColors.cardSoft).fontColor(AppColors.text).fontSize(16).maxLength(60)
        .onChange((value: string) => { if (this.row.name === value) return; this.row.name = value; this.dirty = true; })
      if (this.row.kind === 'MarkdownFolder') {
        Choices({ values: ['webdav', 's3', 'linked'], current: this.row.values['backend'],
          changed: (v: string) => { this.backend(v); } })
      }
      if (this.row.kind === 'Webhook') {
        Text($r('app.string.ui_ch_http_hint')).fontColor(AppColors.amber).fontSize(13).width('100%')
      }
      ForEach(fields(this.row.kind, this.row.values['backend']), (field: ChannelField) => {
        this.input(field)
      }, (field: ChannelField) => this.row.revision + ':' + this.row.values['backend'] + ':' + field.key)
      if (fields(this.row.kind, this.row.values['backend']).some((f: ChannelField) => f.secret)) {
        Text($r('app.string.ui_ch_secure')).fontSize(12).lineHeight(18).fontColor(AppColors.faint).width('100%')
      }
      if (formats(this.row.kind).length > 1) {
        Choices({ label: $r('app.string.ui_ch_format'), values: formats(this.row.kind), current: this.row.format,
          changed: (v: string) => { if (this.row.format === v) return; this.row.format = v; this.dirty = true; } })
      }
      SwitchRow({ label: $r('app.string.ui_ch_enabled'), on: this.row.enabled,
        changed: (v: boolean) => { if (this.row.enabled === v) return; this.row.enabled = v; this.dirty = true; } })
    }.width('100%').padding({ left: 3, right: 3 }).alignItems(HorizontalAlign.Start)
  }
}
