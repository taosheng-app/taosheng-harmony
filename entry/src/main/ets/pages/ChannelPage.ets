import { router } from '@kit.ArkUI';
import { Nav } from '../common/Nav';
import { ChannelEditor, ChannelNavigation } from '../common/push/ChannelEditor';

@Entry
@Component
struct ChannelPage {
  private nav: ChannelNavigation = new ChannelNavigation();
  private params: Record<string, string> = router.getParams() as Record<string, string>;

  onBackPress(): boolean {
    if (!this.nav.back) return false;
    this.nav.back();
    return true;
  }

  build() {
    Stack() {
      ChannelEditor({ nav: this.nav, initialKind: this.params?.['kind'] ?? '', initialId: this.params?.['id'] ?? '',
        close: () => Nav.backOrHome() })
    }.width('100%').height('100%')
  }
}
