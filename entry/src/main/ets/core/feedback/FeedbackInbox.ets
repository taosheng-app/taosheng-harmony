import { Modules, Part } from '../modules/Modules';
import { common, wantAgent } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { UiLanguage } from '../../i18n/UiLanguage';
import { BuildInfo } from '../BuildInfo';
import { OfficialSession } from '../official/OfficialSession';
import { FeedbackStore } from './FeedbackStore';

export class FeedbackInbox {
  static async foreground(ctx: common.Context): Promise<void> {
    if (!Modules.has(Part.Feedback)) return;
    try {
      if (!OfficialSession.get(ctx).registered()) return;
      const fresh = await FeedbackStore.get(ctx).refresh(true);
      if (!fresh || !await notificationManager.isNotificationEnabled()) return;
      const info: wantAgent.WantAgentInfo = {
        wants: [{ bundleName: BuildInfo.bundle(), abilityName: 'EntryAbility', parameters: { 'widgetPage': 'feedback' } }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 46109, wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      await notificationManager.publish({
        id: 46109, tapDismissed: true, wantAgent: await wantAgent.getWantAgent(info),
        content: {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title: UiLanguage.text($r('app.string.ui_feedback')),
            text: UiLanguage.text($r('app.string.ui_fb_notice'))
          }
        }
      });
    } catch (_) {
      // 前台刷新失败保留缓存。手动刷新在反馈页展示失败原因。
    }
  }
}
