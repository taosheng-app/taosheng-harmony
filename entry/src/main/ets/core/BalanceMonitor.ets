import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { notificationManager } from '@kit.NotificationKit';
import { UiLanguage } from '../i18n/UiLanguage';
import { Providers, ProviderRec } from './Providers';
import { balanceAllowed, BalanceReading } from './ModelOptions';
import { ModelQuery } from './ModelQuery';

interface ReminderRule {
  url: string;
  path: string;
  limit: number;
  alerted: boolean;
}

export function reminderAmount(value: string): number {
  const s = value.trim();
  if (!/^\d{1,5}(\.\d{1,2})?$/.test(s) || Number(s) > 10000) {
    return -1;
  }
  return Number(s);
}

/** 不储存余额。提醒只适用于用户开启时的账号、接口及字段。 */
export class BalanceMonitor {
  private static busy: Map<string, Promise<string>> = new Map();
  private static last: Map<string, number> = new Map();

  private static store(ctx: common.Context): preferences.Preferences {
    return preferences.getPreferencesSync(ctx, { name: 'model_reminders' });
  }

  private static rule(ctx: common.Context, row: ProviderRec): ReminderRule | undefined {
    if (!row.keyRef || !balanceAllowed(row.baseUrl, row.balanceUrl ?? '', row.balancePath ?? '')) {
      return undefined;
    }
    try {
      const saved: string = BalanceMonitor.store(ctx).getSync(row.keyRef, '') as string;
      if (saved) {
        const rule: ReminderRule = JSON.parse(saved) as ReminderRule;
        if (rule.url === row.balanceUrl && rule.path === row.balancePath &&
          typeof rule.limit === 'number' && reminderAmount(String(rule.limit)) > 0) {
          return rule;
        }
      }
    } catch (e) {
      return undefined;
    }
    return undefined;
  }

  static amount(ctx: common.Context, row?: ProviderRec): number {
    return row ? BalanceMonitor.rule(ctx, row)?.limit ?? 0 : 0;
  }

  static save(ctx: common.Context, row: ProviderRec, limit: number, alerted: boolean = false): boolean {
    const url = row.balanceUrl ?? '';
    const path = row.balancePath ?? '';
    const ref: string = row.keyRef ?? '';
    if (!ref || !balanceAllowed(row.baseUrl, url, path) || reminderAmount(String(limit)) < 0) {
      return false;
    }
    try {
      const store = BalanceMonitor.store(ctx);
      const old: string = store.getSync(ref, '') as string;
      const rule: ReminderRule = { url: url, path: path, limit: limit, alerted: alerted };
      store.putSync(ref, limit > 0 ? JSON.stringify(rule) : '');
      try {
        store.flushSync();
      } catch (e) {
        store.putSync(ref, old);
        return false;
      }
      return true;
    } catch (e) {
      return false;
    }
  }

  static tick(ctx: common.Context, now: number = Date.now()): void {
    const row: ProviderRec | undefined = Providers.ordered()[0];
    if (!row || !row.keyRef || BalanceMonitor.amount(ctx, row) === 0) {
      return;
    }
    const diff: number = now - (BalanceMonitor.last.get(row.keyRef) ?? -3600000);
    if (diff >= 0 && diff < 3600000) {
      return;
    }
    BalanceMonitor.query(ctx, row, now).catch((): void => {});
  }

  static async query(ctx: common.Context, row: ProviderRec, now: number = Date.now()): Promise<string> {
    const key: string = row.keyRef ?? row.id;
    const busy: Promise<string> | undefined = BalanceMonitor.busy.get(key);
    if (busy) {
      return busy;
    }
    BalanceMonitor.last.set(key, now);
    const pending: Promise<string> = BalanceMonitor.check(ctx, row);
    BalanceMonitor.busy.set(key, pending);
    try {
      return await pending;
    } finally {
      BalanceMonitor.busy.delete(key);
    }
  }

  private static current(row: ProviderRec): boolean {
    const main = Providers.ordered()[0];
    return !!main && main.id === row.id && main.keyRef === row.keyRef &&
      main.balanceUrl === row.balanceUrl && main.balancePath === row.balancePath;
  }

  private static async check(ctx: common.Context, row: ProviderRec): Promise<string> {
    const reading: BalanceReading = await ModelQuery.reading(row);
    if (!BalanceMonitor.current(row) || reading.value === '') {
      return '';
    }
    const label: string = ModelQuery.label(reading);
    const rule: ReminderRule | undefined = BalanceMonitor.rule(ctx, row);
    if (!rule || (rule.url === 'https://api.deepseek.com/user/balance' && reading.unit !== 'CNY')) {
      return label;
    }
    if (Number(reading.value) >= rule.limit) {
      if (rule.alerted) {
        BalanceMonitor.save(ctx, row, rule.limit);
      }
      return label;
    }
    try {
      if (rule.alerted || !await notificationManager.isNotificationEnabled() ||
        !BalanceMonitor.current(row) || BalanceMonitor.amount(ctx, row) !== rule.limit) {
        return label;
      }
      await notificationManager.publish({
        id: 46107, tapDismissed: true, content: {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title: UiLanguage.text($r('app.string.ui_provider_alert')),
            text: UiLanguage.text($r('app.string.ui_provider_alert_msg')),
          },
        },
      });
      if (BalanceMonitor.current(row) && BalanceMonitor.amount(ctx, row) === rule.limit) {
        BalanceMonitor.save(ctx, row, rule.limit, true);
      }
    } catch (e) {
      // 通知权限之后可恢复，不把本次失败记成已提醒。
    }
    return label;
  }
}
