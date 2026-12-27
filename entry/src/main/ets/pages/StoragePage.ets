import { SettingsNavigation } from '../common/SettingsBar';
import { StoragePanel } from './StoragePanel';

@Entry
@Component
struct StoragePage {
  private navigation: SettingsNavigation = new SettingsNavigation();

  onBackPress(): boolean { return this.navigation.back?.() ?? false; }
  onPageShow(): void { this.navigation.show?.(); }
  onPageHide(): void { this.navigation.hide?.(); }

  build() {
    Stack() {
      StoragePanel({ navigation: this.navigation })
    }.width('100%').height('100%')
  }
}
