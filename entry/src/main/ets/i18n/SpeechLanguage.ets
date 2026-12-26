import { UI_LANGUAGES, UiLanguageOption } from './LocaleCatalog';

/** 仅列出随包 SenseVoice 可接受的语种。跟随界面是用户偏好，不能原样传给识别器。 */
export const SPEECH_CODES: string[] = ['zh', 'yue', 'en', 'ja', 'ko'];
export const FOLLOW_INTERFACE: string = 'interface';

export function speechPreference(value: string): string {
  return value === FOLLOW_INTERFACE || SPEECH_CODES.includes(value) ? value : 'auto';
}

export function recognitionCode(preference: string, locale: string): string {
  if (preference !== FOLLOW_INTERFACE) {
    return speechPreference(preference);
  }
  const lang: UiLanguageOption | undefined = UI_LANGUAGES.find((item: UiLanguageOption) => item.tag === locale);
  return lang && SPEECH_CODES.includes(lang.voice) ? lang.voice : 'auto';
}

/** 以本句标识为准，避免把一条录音最后一句的语言套在全部分段上。 */
export function scriptTransform(locale: string, detected: string, requested: string): string {
  if (locale !== 'zh-Hant') {
    return '';
  }
  const raw: string = detected.toLowerCase().replace(/^<\|/, '').replace(/\|>$/, '').replace(/_/g, '-');
  const speech: string = raw ? raw.split('-')[0] : requested;
  return speech === 'zh' || speech === 'yue' ? 'Hans-Hant' : '';
}
