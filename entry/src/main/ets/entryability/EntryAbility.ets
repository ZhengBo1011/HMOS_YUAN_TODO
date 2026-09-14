import { AbilityConstant, Configuration, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window, display } from '@kit.ArkUI';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { StoreService } from '../core/StoreService';
import { WidgetService } from '../core/WidgetService';
import { WindowUtil } from '../util/WindowUtil';
import { SystemBarUtil } from '../util/SystemBarUtil';
import { AtomicBarUtil } from '../util/AtomicBarUtil';

const DOMAIN = 0x0000;

/**
 * 元服务启动 Ability。
 *
 * 与完整 App 的差异（转化方案 2.1 / 3）：
 * - 不做本地模式（skipLogin）、不做深浅色独立开关、不做分栏与折叠屏旋转策略；
 * - 不做后台提醒调度（软件提醒是 App 专属能力），也不申请代理提醒权限；
 * - 只保留：沉浸式全屏 + 系统栏文字跟随系统深浅色 + 卡片 router 目标页透传 +
 *   任务数据变化时刷新桌面卡片。
 */
export default class EntryAbility extends UIAbility {
  /** 折叠状态变化回调（更新窗口旋转策略），onWindowStageDestroy 时注销 */
  private foldOrientCallback: (st: display.FoldStatus) => void = (): void => {};
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
    this.handleJumpTarget(want);
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // 热启动：桌面卡片 router 事件带目标页参数
    this.handleJumpTarget(want);
  }

  /**
   * 系统配置变化（含深浅色外观切换）时刷新系统栏文字颜色。
   * 元服务不做独立深浅色开关，一律跟随系统。
   */
  onConfigurationUpdate(newConfig: Configuration): void {
    SystemBarUtil.apply(this.context);
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    // 沉浸式：窗口全屏布局，内容延伸至状态栏与底部导航区
    this.enableImmersive(windowStage);

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
      windowStage.getMainWindow().then((w: window.Window) => {
        // 官方时序：内容加载完成后再设全屏
        w.setWindowLayoutFullScreen(true).then(() => {
          // 全屏生效之后再采集避让区。
          // 进入全屏会改变「窗口相对系统栏」的布局关系，只有在全屏生效后读到的
          // topRect.height 才是页面真正需要避让的高度；过早读取可能拿到 0，
          // 导致各页标题栏按无避让渲染，直接压到状态栏下面。
          EntryAbility.captureAvoidArea(w);
          // 元服务胶囊（Menubar）不在避让区里，必须单独实测并上报，
          // 否则自绘顶栏右侧的操作按钮会被胶囊压住。
          AtomicBarUtil.refreshFromWindow(w);
          // 旋转策略：直板机与阔折叠（Pura X 系列）锁竖屏，避免横屏时挖孔遮挡；
          // 平板 / 2in1 / 传统折叠屏展开态允许旋转
          this.applyDeviceOrientation(w);
        }).catch((e: BusinessError) => {
          hilog.info(DOMAIN, 'testTag', 'setWindowLayoutFullScreen failed: %{public}s', JSON.stringify(e));
        });
        // 缓存主窗口：供系统栏文字颜色等窗口级属性设置使用
        WindowUtil.attach(w);
        // 监听避让区变化：旋转、折叠、分屏、悬浮窗、系统栏显隐都会触发，
        // 保证不同机型与状态栏样式下上报的高度始终与当前窗口形态一致。
        w.on('avoidAreaChange', (data: window.AvoidAreaOptions) => {
          if (data.type === window.AvoidAreaType.TYPE_SYSTEM) {
            AppStorage.setOrCreate('statusBarHeight', data.area.topRect.height);
          } else if (data.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
            AppStorage.setOrCreate('navBarHeight', data.area.bottomRect.height);
          }
          // 旋转、折叠、分屏、悬浮窗都会改变胶囊位置，需随之重算
          AtomicBarUtil.refreshFromWindow(w);
        });
        // 悬浮窗/分屏下窗口尺寸可变，胶囊距右边界的距离随之变化
        w.on('windowSizeChange', (size: window.Size) => {
          AtomicBarUtil.refreshFromWindow(w);
        });
        // 任务数据变化（增删改、卡片勾选、同步回流）→ 刷新唯一桌面卡片
        StoreService.onTaskDataChanged = (): void => {
          WidgetService.pushAll(this.context).catch(() => {
          });
        };
      }).catch(() => {
        // 取主窗口失败不阻塞启动
      });
    });
  }

  /**
   * 沉浸式：状态栏/导航条文字颜色跟随系统深浅色。
   *
   * 注意：避让区（状态栏 / 底部手势导航区）的采集与监听**不在这里**做。
   * 此处早于 setWindowLayoutFullScreen(true) 生效，读到的 topRect 可能是全屏前的值；
   * 统一放在 loadContent 回调内、全屏设置完成之后再采集，见 onWindowStageCreate。
   */
  private enableImmersive(windowStage: window.WindowStage): void {
    windowStage.getMainWindow().then((mainWindow: window.Window) => {
      SystemBarUtil.apply(this.context);
    }).catch(() => {
      // 获取主窗口失败不阻塞启动
    });
  }

  /** 读取一次状态栏与底部导航区高度（个别窗口场景失败时回退 0，页面按无避让处理） */
  private static captureAvoidArea(mainWindow: window.Window): void {
    try {
      const sysArea = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      AppStorage.setOrCreate('statusBarHeight', sysArea.topRect.height);
    } catch (e) {
      // 忽略
    }
    try {
      const navArea = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      AppStorage.setOrCreate('navBarHeight', navArea.bottomRect.height);
    } catch (e) {
      // 忽略
    }
  }

  /**
   * 旋转策略（对应审核「挖孔区文字重叠」修复）：
   * - 固定竖屏：普通直板机（deviceType='phone' 且不可折叠）、阔折叠 Pura X
   *   （官方认证型号 VDE-AL00 / VDE-AL10，内屏为 16:10 竖屏形态，横放时挖孔/状态栏
   *   避让会错位，内容直接压到摄像头区域）、折叠态外屏；
   * - 允许旋转：平板 / 2in1 / 传统折叠屏完全展开态（Mate X 等）以及 Pura X Max
   *   （展开为横屏阔屏、接近平板，不锁竖屏）。
   * 折叠状态变化时（展开/折叠）实时重算。
   */
  private applyDeviceOrientation(win: window.Window): void {
    const apply = (): void => {
      let orient: window.Orientation = window.Orientation.PORTRAIT;
      try {
        if (display.isFoldable()) {
          const st = display.getFoldStatus();
          const expanded = st === display.FoldStatus.FOLD_STATUS_EXPANDED ||
            st === display.FoldStatus.FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED;
          if (expanded && !this.isPuraXSeries()) {
            // 传统折叠屏完全展开：允许跟随物理方向旋转
            orient = window.Orientation.AUTO_ROTATION;
          } else {
            // 折叠态外屏 / Pura X 系列内屏展开态：固定竖屏
            orient = window.Orientation.PORTRAIT;
          }
        } else if (deviceInfo.deviceType === 'tablet' || deviceInfo.deviceType === '2in1') {
          orient = window.Orientation.AUTO_ROTATION;
        } else {
          // 普通直板机：固定竖屏，不跟随设备方向旋转
          orient = window.Orientation.PORTRAIT;
        }
      } catch (e) {
        orient = window.Orientation.PORTRAIT;
      }
      try {
        win.setPreferredOrientation(orient, (err: BusinessError): void => {
          if (err.code) {
            hilog.info(DOMAIN, 'testTag', 'setPreferredOrientation failed: %{public}s', JSON.stringify(err));
          }
        });
      } catch (e) {
        // 设置失败不阻塞，保持系统默认
      }
    };
    apply();
    this.foldOrientCallback = (st: display.FoldStatus): void => {
      apply();
    };
    display.on('foldStatusChange', this.foldOrientCallback);
  }

  /**
   * 仅 Pura X（含典藏版）锁竖屏：官方认证型号 VDE-AL00 / VDE-AL10（华为「各版本
   * 支持设备型号清单」）。Pura X Max 展开为横屏阔屏（2584×1828，接近平板），
   * 不在其列，走「折叠屏完全展开 → 允许旋转」分支。
   * 注意：productModel 在元服务 API 集可用（marketName 不在），勿用型号前缀一刀切。
   */
  private isPuraXSeries(): boolean {
    try {
      const model = deviceInfo.productModel;
      return model === 'VDE-AL00' || model === 'VDE-AL10';
    } catch (e) {
      return false;
    }
  }

  onWindowStageDestroy(): void {
    display.off('foldStatusChange', this.foldOrientCallback);
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
  }

  onBackground(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
  }

  /** 桌面卡片 router 跳转：统一透传为「今日事」首页目标。 */
  private handleJumpTarget(want: Want): void {
    const target = want.parameters?.['target'];
    const value = target !== undefined ? String(target) : '';
    // 兼容已安装旧卡片仍携带的 myDay；新卡片统一使用 today。
    if (value === 'today' || value === 'myDay') {
      AppStorage.setOrCreate('jumpTarget', 'today');
    }
  }
}
