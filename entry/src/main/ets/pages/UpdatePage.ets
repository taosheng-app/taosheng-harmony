import { Modules } from '../core/modules/Modules';
import { SettingsNavigation } from '../common/SettingsBar';
import { UpdatePanel } from './UpdatePanel';

@Entry
@Component
struct UpdatePage {
  private navigation: SettingsNavigation = new SettingsNavigation();

  onBackPress(): boolean { return this.navigation.back?.() ?? false; }
  onPageShow(): void { this.navigation.show?.(); }
  onPageHide(): void { this.navigation.hide?.(); }

  build() {
    Stack() {
      if (Modules.route('UpdatePage')) {
        UpdatePanel({ navigation: this.navigation })
      }
    }.width('100%').height('100%')
  }
}
