import { common, wantAgent } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { UiLanguage } from '../i18n/UiLanguage';
import { AppFlags } from './Settings';

export class ReviewNotice {
  static async publish(ctx: common.Context, day: string): Promise<boolean> {
    if (!AppFlags.reviewNotify || !AppFlags.autoDiary) return false;
    try {
      if (!await notificationManager.isNotificationEnabled()) return false;
      const ability = (ctx as common.UIAbilityContext).abilityInfo;
      const agent = await wantAgent.getWantAgent({
        wants: [{ bundleName: ability.bundleName, abilityName: ability.name,
          parameters: { 'widgetPage': 'review:' + day } }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 2073,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
      if (!AppFlags.reviewNotify || !AppFlags.autoDiary) return false;
      const request: notificationManager.NotificationRequest = {
        id: 2073, wantAgent: agent, tapDismissed: true,
        content: {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: { title: UiLanguage.text($r('app.string.ui_rev_ready'), [day]), text: UiLanguage.text($r('app.string.ui_rev_tap')) }
        }
      };
      await notificationManager.publish(request);
      return true;
    } catch (_) {
      return false;
    }
  }
}
