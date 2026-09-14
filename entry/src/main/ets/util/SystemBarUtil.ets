import { common } from '@kit.AbilityKit';
import { resourceManager } from '@kit.LocalizationKit';
import { window } from '@kit.ArkUI';
import { WindowUtil } from './WindowUtil';

/**
 * 系统栏文字颜色：状态栏/导航条文字颜色是窗口级属性，不随应用深浅色自动切换，
 * 需在启动与系统外观变化时显式设置。规则：浅色=黑字，深色=白字。
 * 元服务不做独立的深浅色开关，一律跟随系统。
 */
export class SystemBarUtil {
  /** 应用系统栏文字颜色（跟随系统深浅色） */
  static apply(ctx: common.Context): void {
    SystemBarUtil.applyDark(SystemBarUtil.systemDark(ctx));
  }

  static applyDark(isDark: boolean): void {
    try {
      const win = WindowUtil.getMainWindowSync();
      if (win === null) {
        return;
      }
      const props: window.SystemBarProperties = {
        statusBarContentColor: isDark ? '#FFFFFF' : '#000000',
        navigationBarContentColor: isDark ? '#FFFFFF' : '#000000'
      };
      win.setWindowSystemBarProperties(props).catch(() => {
        // 个别窗口形态设置失败时静默，下次时机重试
      });
    } catch (e) {
      // 静默
    }
  }

  /** 读系统当前外观 */
  static systemDark(ctx: common.Context): boolean {
    try {
      const cfg = ctx.resourceManager.getConfigurationSync();
      return cfg.colorMode === resourceManager.ColorMode.DARK;
    } catch (e) {
      return false;
    }
  }
}
