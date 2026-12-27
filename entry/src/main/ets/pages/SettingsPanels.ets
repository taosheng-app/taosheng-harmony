import { SettingsNavigation } from '../common/SettingsBar';
import { VoiceprintPanel } from './VoiceprintPanel';
import { OfficialPanel } from './OfficialPanel';
import { BackupPanel } from './BackupPanel';
import { StoragePanel } from './StoragePanel';
import { FeedbackPanel } from './FeedbackPanel';
import { AboutPanel } from './AboutPanel';
import { UpdatePanel } from './UpdatePanel';
import { ScreenTimePanel } from './ScreenTimePanel';
import { AgentLinkPanel } from './AgentLinkPanel';

const PANEL_PAGES: string[] = [
  'VoiceprintPage', 'OfficialPage', 'DataPage',
  'StoragePage', 'FeedbackPage', 'AboutPage',
  'UpdatePage', 'ScreenTimePage', 'AgentLinkPage'
];

export function isSettingsPanel(page: string): boolean {
  return PANEL_PAGES.includes(page);
}

/** 详情留在设置页签内。独立路由也复用相同组件，避免两套表单和返回行为。 */
@Component
export struct SettingsPanels {
  @Prop page: string = '';
  @Prop bottomPad: number = 0;
  navigation: SettingsNavigation = new SettingsNavigation();

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.page === 'VoiceprintPage') {
        VoiceprintPanel({ navigation: this.navigation, bottomPad: this.bottomPad })
      } else if (this.page === 'OfficialPage') {
        OfficialPanel({ navigation: this.navigation, bottomPad: this.bottomPad })
      } else if (this.page === 'DataPage') {
        BackupPanel({ navigation: this.navigation, bottomPad: this.bottomPad })
      } else if (this.page === 'StoragePage') {
        StoragePanel({ navigation: this.navigation, bottomPad: this.bottomPad })
      } else if (this.page === 'FeedbackPage') {
        FeedbackPanel({ navigation: this.navigation, bottomPad: this.bottomPad })
      } else if (this.page === 'AboutPage') {
        AboutPanel({ navigation: this.navigation, bottomPad: this.bottomPad })
      } else if (this.page === 'UpdatePage') {
        UpdatePanel({ navigation: this.navigation, bottomPad: this.bottomPad })
      } else if (this.page === 'ScreenTimePage') {
        ScreenTimePanel({ navigation: this.navigation, bottomPad: this.bottomPad })
      } else if (this.page === 'AgentLinkPage') {
        AgentLinkPanel({ navigation: this.navigation, bottomPad: this.bottomPad })
      }
    }.width('100%').height('100%')
  }
}
