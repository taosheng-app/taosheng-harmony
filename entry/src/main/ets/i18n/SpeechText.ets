import { i18n } from '@kit.LocalizationKit';
import { scriptTransform } from './SpeechLanguage';

/** 只在本机新解码的中文分段上做字形转换。原件、时间戳、导入文本及历史记录不回写。 */
export class SpeechText {
  private static converters: Map<string, i18n.Transliterator> = new Map();
  private static unavailable: Set<string> = new Set();

  static render(text: string, locale: string, detected: string, requested: string): string {
    const id: string = scriptTransform(locale, detected, requested);
    if (!text || !id || SpeechText.unavailable.has(id)) {
      return text;
    }
    try {
      let converter: i18n.Transliterator | undefined = SpeechText.converters.get(id);
      if (!converter) {
        const available: string[] = i18n.Transliterator.getAvailableIDs();
        const chosen: string = available.includes(id) ? id : 'Simplified-Traditional';
        if (!available.includes(chosen)) {
          SpeechText.unavailable.add(id);
          return text;
        }
        converter = i18n.Transliterator.getInstance(chosen);
        SpeechText.converters.set(id, converter);
      }
      return converter.transform(text) || text;
    } catch (e) {
      return text;
    }
  }
}
