import { SettingsNavigation } from '../common/SettingsBar';
import { VoiceprintPanel } from './VoiceprintPanel';

@Entry
@Component
struct VoiceprintPage {
  private navigation: SettingsNavigation = new SettingsNavigation();

  onBackPress(): boolean { return this.navigation.back?.() ?? false; }
  onPageShow(): void { this.navigation.show?.(); }
  onPageHide(): void { this.navigation.hide?.(); }

  build() {
    Stack() {
      VoiceprintPanel({ navigation: this.navigation })
    }.width('100%').height('100%')
  }
}
