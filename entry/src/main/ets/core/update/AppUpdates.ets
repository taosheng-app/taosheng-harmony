import { Modules, Part } from '../modules/Modules';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { updateManager } from '@kit.AppGalleryKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { BuildInfo } from '../BuildInfo';
import { emptyUpdate, storedUpdate, UpdateCheck, updateDue, updateError, UpdateState } from './UpdatePolicy';

const CAPABILITY: string = 'SystemCapability.AppGalleryService.Distribution.Update';

export class AppUpdates {
  private static pending: Promise<UpdateCheck> | undefined = undefined;

  private static store(ctx: common.Context): preferences.Preferences {
    return preferences.getPreferencesSync(ctx, { name: 'app_gallery_updates' });
  }

  static enabled(ctx: common.Context): boolean {
    try {
      return AppUpdates.store(ctx).getSync('automatic', true) === true;
    } catch (_) {
      return false;
    }
  }

  static async enable(ctx: common.Context, enabled: boolean): Promise<boolean> {
    try {
      const prefs = AppUpdates.store(ctx);
      prefs.putSync('automatic', enabled);
      await prefs.flush();
      return true;
    } catch (_) {
      return false;
    }
  }

  static last(ctx: common.Context): UpdateCheck {
    try {
      const raw = AppUpdates.store(ctx).getSync('check', '') as string;
      return storedUpdate(raw, BuildInfo.versionCode());
    } catch (_) {
      return emptyUpdate();
    }
  }

  static async check(ctx: common.UIAbilityContext, manual: boolean): Promise<UpdateCheck> {
    if (!Modules.has(Part.Update)) return AppUpdates.last(ctx);
    const last = AppUpdates.last(ctx);
    if (!manual && !AppUpdates.enabled(ctx)) return last;
    if (AppUpdates.pending !== undefined) return AppUpdates.pending;
    if (!manual && !updateDue(last, BuildInfo.versionCode(), Date.now())) {
      AppStorage.setOrCreate<boolean>('appUpdateReady', last.state === UpdateState.Available);
      return last;
    }
    AppUpdates.pending = AppUpdates.query(ctx);
    try {
      return await AppUpdates.pending;
    } finally {
      AppUpdates.pending = undefined;
    }
  }

  private static async query(ctx: common.UIAbilityContext): Promise<UpdateCheck> {
    let state: UpdateState = UpdateState.Failure;
    try {
      if (canIUse(CAPABILITY)) {
        const result = await updateManager.checkAppUpdate(ctx);
        if (result.updateAvailable === updateManager.UpdateAvailableCode.LATER_VERSION_EXIST) {
          state = UpdateState.Available;
        } else if (result.updateAvailable === updateManager.UpdateAvailableCode.LATER_VERSION_NOT_EXIST) {
          state = UpdateState.Current;
        }
      } else {
        state = UpdateState.Unsupported;
      }
    } catch (e) {
      state = updateError((e as BusinessError).code);
    }
    const check: UpdateCheck = { state: state, checkedAt: Date.now(), build: BuildInfo.versionCode() };
    AppStorage.setOrCreate<boolean>('appUpdateReady', state === UpdateState.Available);
    try {
      const prefs = AppUpdates.store(ctx);
      prefs.putSync('check', JSON.stringify(check));
      await prefs.flush();
    } catch (_) {
      // 设备设置写入失败不影响当前页面显示查询结果。
    }
    return check;
  }

  /** 仅由用户点击调用。展示成功不能用来判断已安装。 */
  static async show(ctx: common.UIAbilityContext): Promise<UpdateState> {
    if (!Modules.has(Part.Update)) return UpdateState.Unsupported;
    try {
      if (!canIUse(CAPABILITY)) return UpdateState.Unsupported;
      const res = await updateManager.showUpdateDialog(ctx);
      return res === updateManager.ShowUpdateResultCode.SHOW_DIALOG_SUCCESS ?
        UpdateState.DialogShown : UpdateState.DialogFailed;
    } catch (e) {
      const state = updateError((e as BusinessError).code);
      return state === UpdateState.Failure ? UpdateState.DialogFailed : state;
    }
  }
}
