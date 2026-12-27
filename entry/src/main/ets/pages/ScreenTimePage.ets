import { SettingsNavigation } from '../common/SettingsBar';
import { ScreenTimePanel } from './ScreenTimePanel';

@Entry
@Component
struct ScreenTimePage {
  private navigation: SettingsNavigation = new SettingsNavigation();

  onBackPress(): boolean { return this.navigation.back?.() ?? false; }
  onPageShow(): void { this.navigation.show?.(); }
  onPageHide(): void { this.navigation.hide?.(); }

  build() {
    Stack() {
      ScreenTimePanel({ navigation: this.navigation })
    }.width('100%').height('100%')
  }
}
