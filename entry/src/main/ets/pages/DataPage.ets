import { SettingsNavigation } from '../common/SettingsBar';
import { BackupPanel } from './BackupPanel';

@Entry
@Component
struct DataPage {
  private navigation: SettingsNavigation = new SettingsNavigation();

  onBackPress(): boolean { return this.navigation.back?.() ?? false; }
  onPageShow(): void { this.navigation.show?.(); }
  onPageHide(): void { this.navigation.hide?.(); }

  build() {
    Stack() {
      BackupPanel({ navigation: this.navigation })
    }.width('100%').height('100%')
  }
}
