import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { i18n, intl, resourceManager } from '@kit.LocalizationKit';
import { ContentLanguage } from './ContentLanguage';
import { BASE_LANGUAGE, SYSTEM_LANGUAGE, languagePreference, effectiveLanguage, formatMessage } from './LocaleCatalog';

const STORE: string = 'taosheng_interface';
const PREFERENCE: string = 'language';

function systemLanguage(): string {
  try {
    return i18n.System.getSystemLocale();
  } catch (e) {
    return BASE_LANGUAGE;
  }
}

/** 跟随系统或用户选择。更换资源配置，不替换路由、不销毁常驻录音页。 */
export class UiLanguage {
  static preference: string = SYSTEM_LANGUAGE;
  static locale: string = BASE_LANGUAGE;
  private static ready: boolean = false;
  private static applied: string = '';
  private static resources: resourceManager.ResourceManager | undefined = undefined;

  static init(ctx: common.UIAbilityContext): void {
    UiLanguage.resources = ctx.resourceManager;
    UiLanguage.ready = false;
    UiLanguage.applied = '';
    try {
      const p = preferences.getPreferencesSync(ctx, { name: STORE });
      const choice = p.getSync(PREFERENCE, SYSTEM_LANGUAGE) as string;
      UiLanguage.preference = languagePreference(choice);
    } catch (e) {
      UiLanguage.preference = SYSTEM_LANGUAGE;
    }
    UiLanguage.publish(effectiveLanguage(UiLanguage.preference, systemLanguage()));
  }

  static onLoaded(ctx: common.UIAbilityContext): void {
    UiLanguage.ready = true;
    if (UiLanguage.preference !== SYSTEM_LANGUAGE) {
      UiLanguage.apply(ctx, UiLanguage.locale);
    }
  }

  static onConfiguration(ctx: common.UIAbilityContext): void {
    if (!UiLanguage.ready || UiLanguage.preference !== SYSTEM_LANGUAGE) {
      return;
    }
    const locale: string = effectiveLanguage(SYSTEM_LANGUAGE, systemLanguage());
    if (locale !== UiLanguage.locale) {
      if (UiLanguage.applied !== '') {
        UiLanguage.apply(ctx, locale);
      }
      UiLanguage.publish(locale);
    }
  }

  private static apply(ctx: common.UIAbilityContext, locale: string): boolean {
    if (UiLanguage.applied === locale) {
      return true;
    }
    const old: string = UiLanguage.applied;
    UiLanguage.applied = locale;
    try {
      ctx.getApplicationContext().setLanguage(locale);
      return true;
    } catch (e) {
      UiLanguage.applied = old;
      return false;
    }
  }

  static select(ctx: common.UIAbilityContext, tag: string): boolean {
    if (!UiLanguage.ready || tag !== languagePreference(tag)) {
      return false;
    }
    const old: string = UiLanguage.preference;
    const next: string = effectiveLanguage(tag, systemLanguage());
    const previous: string = UiLanguage.locale;
    UiLanguage.preference = tag;
    if (!UiLanguage.apply(ctx, next)) {
      UiLanguage.preference = old;
      return false;
    }
    try {
      const prefs = preferences.getPreferencesSync(ctx, { name: STORE });
      prefs.putSync(PREFERENCE, tag);
      try {
        prefs.flushSync();
      } catch (err) {
        prefs.putSync(PREFERENCE, old);
        throw new Error('Cannot save language preference');
      }
    } catch (e) {
      UiLanguage.preference = old;
      UiLanguage.apply(ctx, previous);
      return false;
    }
    try {
      // 原生偏好供下一次冷启动的首帧使用。旧设备上仍由 onLoaded 恢复应用级选择。
      i18n.System.setAppPreferredLanguage(tag);
    } catch (e) {
    }
    UiLanguage.publish(next);
    return true;
  }

  private static publish(locale: string): void {
    UiLanguage.locale = locale;
    ContentLanguage.use(locale);
    AppStorage.setOrCreate<string>('uiPreference', UiLanguage.preference);
    AppStorage.setOrCreate<string>('uiLocale', locale);
  }

  static resolve(key: ResourceStr): string {
    return typeof key === 'string' ? key : UiLanguage.text(key);
  }

  static text(key: Resource, values: string[] = []): string {
    if (!UiLanguage.resources) {
      return '';
    }
    const value: string = UiLanguage.resources.getStringSync(key.id);
    return values.length > 0 ? formatMessage(value, values) : value;
  }

  /** 仅供显示层使用。文件名、网络协议和日历记录仍沿用固定日期格式。 */
  static date(d: Date, locale: string, weekday: boolean = false): string {
    try {
      const opts: intl.DateTimeOptions = weekday ? { weekday: 'long' } : { month: 'long', day: 'numeric' };
      return new intl.DateTimeFormat(locale, opts).format(d);
    } catch (e) {
      return weekday ? d.toDateString().slice(0, 3) : `${d.getMonth() + 1}/${d.getDate()}`;
    }
  }
}
