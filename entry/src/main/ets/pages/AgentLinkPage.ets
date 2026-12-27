import { Modules } from '../core/modules/Modules';
import { SettingsNavigation } from '../common/SettingsBar';
import { AgentLinkPanel } from './AgentLinkPanel';

@Entry
@Component
struct AgentLinkPage {
  private navigation: SettingsNavigation = new SettingsNavigation();

  onBackPress(): boolean { return this.navigation.back?.() ?? false; }
  onPageShow(): void { this.navigation.show?.(); }
  onPageHide(): void { this.navigation.hide?.(); }

  build() {
    Stack() {
      if (Modules.route('AgentLinkPage')) {
        AgentLinkPanel({ navigation: this.navigation })
      }
    }.width('100%').height('100%')
  }
}
