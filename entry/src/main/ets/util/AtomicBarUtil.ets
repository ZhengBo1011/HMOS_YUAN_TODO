import { UIContext, window } from '@kit.ArkUI';
import { WindowUtil } from './WindowUtil';

/**
 * 元服务胶囊（Menubar）避让工具。
 *
 * 背景：元服务窗口的右上角由系统固定绘制胶囊（Menubar，含「更多」与「关闭」两个按钮），
 * 它悬浮在页面内容之上，**不参与**窗口避让区（AvoidArea）计算 ——
 * `getWindowAvoidArea(TYPE_SYSTEM)` 只给出状态栏高度，拿不到胶囊。
 * 因此自绘顶栏若把操作按钮放在右侧，必然被胶囊压住。
 *
 * 解法：用 ArkUI 的 `UIContext.getAtomicServiceBar().getBarRect()` 实测胶囊矩形
 * （单位 vp、相对窗口左上角，@atomicservice since 15），换算出顶栏右侧需要预留的宽度，
 * 写入 AppStorage 供所有自绘顶栏消费（@StorageProp('atomicBarRight')）。
 *
 * 三条兜底规则，保证任何窗口形态下都不会渲染出错：
 * 1. 拿不到胶囊对象（完整 App、非元服务窗口）→ 写 0，顶栏退回常规 16vp 留白；
 * 2. 胶囊对象存在但矩形读取失败 → 用华为元服务 UX 规范的标称值（宽 81vp + 右边距 8vp + 间距 8vp）；
 * 3. 拿不到窗口宽度（无法判断胶囊距右边界的距离）→ 同样退回标称值。
 */
export class AtomicBarUtil {
  /** AppStorage：顶栏右侧需为胶囊预留的宽度（vp，含安全间距） */
  static readonly KEY_RIGHT: string = 'atomicBarRight';
  /** AppStorage：胶囊底边距窗口顶部的距离（vp），供需要纵向避让的页面使用 */
  static readonly KEY_BOTTOM: string = 'atomicBarBottom';

  /** 顶栏操作区与胶囊之间的最小水平间距（vp） */
  private static readonly GAP_VP: number = 8;
  /** 无胶囊时的常规顶栏右侧留白（vp） */
  static readonly NORMAL_RIGHT_VP: number = 16;
  /** 胶囊标称宽度 81vp + 右边距 8vp + 间距 8vp */
  private static readonly FALLBACK_RIGHT_VP: number = 97;
  /** 胶囊标称：安全区顶部 10vp + 高 36vp + 余量 */
  private static readonly FALLBACK_BOTTOM_VP: number = 56;

  /** 页面侧刷新：直接用组件的 UIContext */
  static refresh(ui: UIContext): void {
    let right = 0;
    let bottom = 0;
    try {
      const bar = ui.getAtomicServiceBar();
      // ArkTS 的 Nullable<T> 同时包含 null 与 undefined，两者都要判
      if (bar !== null && bar !== undefined) {
        // 是元服务窗口：先落保守值，再用实测矩形修正，避免读取失败时误判为「无需避让」
        right = AtomicBarUtil.FALLBACK_RIGHT_VP;
        bottom = AtomicBarUtil.FALLBACK_BOTTOM_VP;
        try {
          const rect = bar.getBarRect();
          if (rect.width > 0 && rect.height > 0) {
            right = AtomicBarUtil.rightInsetOf(ui, rect.x, rect.width);
            bottom = rect.y + rect.height;
          }
        } catch (e) {
          // 保持保守值
        }
      }
    } catch (e) {
      // 非元服务窗口或窗口未就绪：按无胶囊处理
      right = 0;
      bottom = 0;
    }
    AppStorage.setOrCreate(AtomicBarUtil.KEY_RIGHT, right);
    AppStorage.setOrCreate(AtomicBarUtil.KEY_BOTTOM, bottom);
  }

  /** 窗口侧刷新：EntryAbility 只有 window 对象，自行取 UIContext */
  static refreshFromWindow(win: window.Window | null): void {
    if (win === null) {
      return;
    }
    try {
      AtomicBarUtil.refresh(win.getUIContext());
    } catch (e) {
      // 窗口尚未创建/已销毁：忽略，等下一次时机
    }
  }

  /**
   * 顶栏右侧需预留的宽度 = 窗口右边界到「胶囊左边界 - 间距」的距离。
   * 取不到窗口宽度时退回标称值。
   */
  private static rightInsetOf(ui: UIContext, capLeft: number, capWidth: number): number {
    const win = WindowUtil.getMainWindowSync();
    if (win !== null) {
      try {
        const winWidthVp = ui.px2vp(win.getWindowProperties().windowRect.width);
        if (winWidthVp > capLeft + capWidth) {
          return winWidthVp - capLeft + AtomicBarUtil.GAP_VP;
        }
      } catch (e) {
        // 落到标称值
      }
    }
    return capWidth + AtomicBarUtil.GAP_VP * 2;
  }
}
