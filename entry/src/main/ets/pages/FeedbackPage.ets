import { Modules } from '../core/modules/Modules';
import { SettingsNavigation } from '../common/SettingsBar';
import { FeedbackPanel } from './FeedbackPanel';

@Entry
@Component
struct FeedbackPage {
  private navigation: SettingsNavigation = new SettingsNavigation();

  onBackPress(): boolean { return this.navigation.back?.() ?? false; }
  onPageShow(): void { this.navigation.show?.(); }
  onPageHide(): void { this.navigation.hide?.(); }

  build() {
    Stack() {
      if (Modules.route('FeedbackPage')) {
        FeedbackPanel({ navigation: this.navigation })
      }
    }.width('100%').height('100%')
  }
}
