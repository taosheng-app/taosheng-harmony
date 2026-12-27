import { SettingsNavigation } from '../common/SettingsBar';
import { AboutPanel } from './AboutPanel';

@Entry
@Component
struct AboutPage {
  private navigation: SettingsNavigation = new SettingsNavigation();

  onBackPress(): boolean { return this.navigation.back?.() ?? false; }
  onPageShow(): void { this.navigation.show?.(); }
  onPageHide(): void { this.navigation.hide?.(); }

  build() {
    Stack() {
      AboutPanel({ navigation: this.navigation })
    }.width('100%').height('100%')
  }
}
