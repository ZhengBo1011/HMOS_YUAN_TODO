import { window } from '@kit.ArkUI';

/**
 * 窗口工具：EntryAbility 启动时 attach 主窗口对象，供系统栏文字颜色等窗口级属性设置使用。
 * 元服务保持单栏轻量布局，不做分栏决策。
 */
export class WindowUtil {
  private static mainWindow: window.Window | null = null;

  /** 启动时缓存主窗口（onWindowStageCreate 内调用一次） */
  static attach(win: window.Window): void {
    WindowUtil.mainWindow = win;
  }

  /** 同步取主窗口；未 attach 时返回 null */
  static getMainWindowSync(): window.Window | null {
    return WindowUtil.mainWindow;
  }

  /** 当前是否处于悬浮小窗模式；未取到窗口对象时按否处理 */
  static isFloating(): boolean {
    if (WindowUtil.mainWindow === null) {
      return false;
    }
    try {
      return WindowUtil.mainWindow.getWindowStatus() === window.WindowStatusType.FLOATING;
    } catch (e) {
      return false;
    }
  }
}
