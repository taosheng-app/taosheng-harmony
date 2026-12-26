/** 可选界面语种。voice 仅在用户选择跟随界面时用作识别提示，不改变模型或旧数据。 */
export interface UiLanguageOption {
  tag: string;
  name: string;
  resources: string;
  voice: string;
  aliases: string[];
}

export const SYSTEM_LANGUAGE: string = 'default';
export const BASE_LANGUAGE: string = 'zh-Hans';
export const UI_LANGUAGES: UiLanguageOption[] = [
  { tag: 'zh-Hans', resources: 'base', name: '简体中文', voice: 'zh', aliases: ['zh', 'zh-CN', 'zh-SG'] },
  { tag: 'zh-Hant', resources: 'zh_Hant', name: '繁體中文', voice: 'zh', aliases: ['zh-TW', 'zh-HK', 'zh-MO'] },
  { tag: 'en-US', resources: 'en', name: 'English', voice: 'en', aliases: ['en'] },
];

function normalized(id: string): string {
  return id.trim().toLowerCase().replace(/_/g, '-');
}

/** 优先精确匹配，然后按书写系统、地域、语言逐级回退。例如香港地区也能显式选简中。 */
export function matchLanguage(tag: string): string {
  const parts: string[] = normalized(tag).split('-');
  if (!parts[0]) {
    return '';
  }
  const lookups: string[] = [parts.join('-')];
  for (let i = 1; i < parts.length; i++) {
    if (parts[i].length === 1) {
      break;
    }
    lookups.push(parts[0] + '-' + parts[i]);
  }
  lookups.push(parts[0]);
  for (let key of lookups) {
    for (let lang of UI_LANGUAGES) {
      if (normalized(lang.tag) === key || lang.aliases.some((a: string) => normalized(a) === key)) {
        return lang.tag;
      }
    }
  }
  return '';
}

export function languagePreference(value: string): string {
  return UI_LANGUAGES.some((lang: UiLanguageOption) => lang.tag === value) ? value : SYSTEM_LANGUAGE;
}

export function effectiveLanguage(preferred: string, system: string): string {
  const choice: string = languagePreference(preferred);
  return choice === SYSTEM_LANGUAGE ? (matchLanguage(system) || BASE_LANGUAGE) : choice;
}

/** 只渲染资源中的编号位置。参数中的花括号、金额符号等均视为普通文本。 */
export function formatMessage(pattern: string, values: string[]): string {
  return pattern.replace(/\{([0-9]+)\}/g, (raw: string, index: string): string => {
    const i: number = Number(index);
    return i < values.length ? values[i] : raw;
  });
}
