import { common } from '@kit.AbilityKit';
import { commonEventManager } from '@kit.BasicServicesKit';
import { MsAuthService } from '../core/MsAuthService';
import { StoreService } from '../core/StoreService';
import { SyncEngine } from '../core/SyncEngine';
import { AuthRequiredError, errMsg } from '../util/ErrorUtil';
import { TodayView } from '../view/TodayView';
import { ListsView } from '../view/ListsView';
import { StatisticsView } from '../view/StatisticsView';
import { MineView } from '../view/MineView';
import { LoginView } from '../view/LoginView';
import { ListDetailPage } from '../view/ListDetailPage';
import { MsDeviceLoginPage } from '../view/MsDeviceLoginPage';
import { GuidePage } from '../view/GuidePage';
import { TrashPage } from '../view/TrashPage';
import { ChangelogPage } from '../view/ChangelogPage';
import { ExportPage, ActivationPage, SupportPage, UpgradePage,
  CalendarOwnerPage, SyncLogPage, AccountPage } from '../view/ToolsPages';
import { BRAND } from '../view/components';
import { AtomicBarUtil } from '../util/AtomicBarUtil';

/** 卡片勾选（元服务不在前台发生的变更）通知事件 */
const EVT_DATA_CHANGED = 'todohub_atomic_widget_changed';

/** 单个底部页签：用 @Prop active 承接选中态，保证状态变化必定刷新高亮 */
@Component
struct TabItemView {
  @Prop icon: Resource;
  @Prop label: string;
  @Prop active: boolean = false;
  onTap: () => void = () => {
  };

  build() {
    Column({ space: 3 }) {
      SymbolGlyph(this.icon)
        .fontSize(22)
        .fontColor([this.active ? BRAND : $r('sys.color.font_secondary')])
      Text(this.label)
        .fontSize(11)
        .fontColor(this.active ? BRAND : $r('sys.color.font_secondary'))
    }
    // 必须用 layoutWeight 等分：父容器是 Row，若写 width('100%') 则四个页签
    // 各占满一整行（合计 400%），第 2~4 个会被挤出可视区，表现为「只剩今日事」。
    .layoutWeight(1)
    .height(52)
    .justifyContent(FlexAlign.Center)
    .onClick(() => this.onTap())
  }
}

/** 自绘底部导航栏（元服务不做 HDS 悬浮材质与分栏，保持轻量纯色） */
@Component
struct BottomBar {
  @Prop current: number = 0;
  @StorageProp('navBarHeight') navBarHeight: number = 0;
  onSelect: (index: number) => void = () => {
  };

  /** 底部手势导航区避让高度（px → vp），取不到时给最小间距 */
  private bottomPad(): number {
    let vp = 0;
    try {
      vp = this.getUIContext().px2vp(this.navBarHeight);
    } catch (e) {
      vp = 0;
    }
    return vp > 0 ? vp : 8;
  }

  build() {
    Row() {
      TabItemView({
        icon: $r('sys.symbol.sun'),
        label: '今日事',
        active: this.current === 0,
        onTap: () => this.onSelect(0)
      })
      TabItemView({
        icon: $r('sys.symbol.list_checkmark'),
        label: '清单',
        active: this.current === 1,
        onTap: () => this.onSelect(1)
      })
      TabItemView({
        icon: $r('sys.symbol.histogram_fill'),
        label: '统计',
        active: this.current === 2,
        onTap: () => this.onSelect(2)
      })
      TabItemView({
        icon: $r('sys.symbol.person'),
        label: '我的',
        active: this.current === 3,
        onTap: () => this.onSelect(3)
      })
    }
    .width('100%')
    .height(52 + this.bottomPad())
    .padding({ bottom: this.bottomPad() })
    .alignItems(VerticalAlign.Top)
    .backgroundColor($r('sys.color.comp_background_list_card'))
  }
}

/**
 * 根页：登录态门闸 + 四个 Tab（今日事 / 清单 / 统计 / 我的）+ 二级页路由。
 *
 * 信息架构（转化方案 6）：
 * - 一级只有四个 Tab，元服务不设第五个「日历」Tab（日历是投影能力，入口收在「我的」）；
 * - 二级页统一走 NavPathStack + pageMap，覆盖 myDay / listDetail / account /
 *   calendarOwner / export / activation / support / upgrade / guide / syncLog /
 *   msDeviceLogin，以及 V1.0.0 新增的 trash（回收站）与 changelog（更新日志）；
 * - 元服务不做分栏与多设备布局：恒单栏 Stack，避免引入 App-only 的大屏导航复杂度。
 *
 * 能力边界：本页不注册任何 App-only 路由（智能视图 smart、设备协同
 * distributedSync、每周回顾 weeklyReview、完整卡片管理 widgetSettings、
 * 标签 tagSettings、月视图 monthGrid 等），深链到这些名字时 pageMap
 * 不匹配任何分支，自然不渲染任何内容。
 */
@Entry
@Component
struct Index {
  @StorageLink('loggedIn') @Watch('onLoginChanged') loggedIn: boolean = false;
  /** 跳过微软登录（V1.1.0）：未登录用户点「跳过，暂不登录」后直接进入主界面 */
  @StorageLink('skipLogin') skipLogin: boolean = false;
  /** 启动门闸：登录态判定完成前不渲染任何业务分支，杜绝登录页闪现 */
  @StorageLink('bootReady') bootReady: boolean = false;
  @StorageLink('syncing') syncing: boolean = false;
  /** 跨 Tab 跳转请求（如今日事 → 清单）：-1 表示无请求 */
  @StorageLink('jumpTab') @Watch('onJumpTab') jumpTab: number = -1;
  /** 卡片 router 冷启动/热启动目标页 */
  @StorageLink('jumpTarget') @Watch('onJumpTarget') jumpTarget: string = '';
  @State currentTab: number = 0;
  private pathStack: NavPathStack = new NavPathStack();
  private tabsController: TabsController = new TabsController();
  private widgetSubscriber: commonEventManager.CommonEventSubscriber | null = null;

  aboutToAppear(): void {
    this.bootstrap();
    this.subscribeWidgetChanged();
  }

  aboutToDisappear(): void {
    if (this.widgetSubscriber !== null) {
      commonEventManager.unsubscribe(this.widgetSubscriber, () => {
      });
      this.widgetSubscriber = null;
    }
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private toast(msg: string, ms: number = 2000): void {
    this.getUIContext().getPromptAction().showToast({ message: msg, duration: ms });
  }

  /** 数据变化信号：各 Tab 通过 @StorageLink('dataTick') 感知并刷新 */
  private bumpData(): void {
    AppStorage.setOrCreate('dataTick', (AppStorage.get<number>('dataTick') ?? 0) + 1);
  }

  private async bootstrap(): Promise<void> {
    let hasToken = false;
    try {
      hasToken = await MsAuthService.hasRefreshToken();
    } catch (e) {
      hasToken = false;
    }
    if (AppStorage.get<number>('dataTick') === undefined) {
      AppStorage.setOrCreate('dataTick', 0);
    }
    // V1.0.0 回收站保留期清理：超过 30 天的软删行在启动时彻底删除
    // （远端任务只打删除标记，随下一次同步从微软待办移除）；失败不阻塞启动
    try {
      const n = await StoreService.cleanupExpiredTrash(this.ctx());
      if (n > 0) {
        this.bumpData();
      }
    } catch (e) {
      // 清理失败下次启动再试
    }
    // V1.1.0：读取持久化的「跳过登录」，未登录用户冷启动直接进主界面，不再重复弹登录页
    let skipped = false;
    try {
      skipped = await StoreService.getMeta(this.ctx(), 'skip_login') === '1';
    } catch (e) {
      skipped = false;
    }
    AppStorage.setOrCreate('skipLogin', skipped);
    // V1.1.0 清单回收站保留期清理：超过 30 天的清单连同其牵连的任务行一并物理删除
    try {
      const nl = await StoreService.cleanupExpiredTrashLists(this.ctx());
      if (nl > 0) {
        this.bumpData();
      }
    } catch (e) {
      // 清理失败下次启动再试
    }
    // 置位登录态会触发 onLoginChanged → afterLogin（含一次静默全量同步）
    this.loggedIn = hasToken;
    if (hasToken) {
      await this.afterLogin();
    }
    // 启动判定全部完成后才放行渲染；路由必须在 Navigation 内容已渲染后处理，
    // 否则冷启动时直接 push NavDestination 可能出现黑屏/空白页。
    AppStorage.setOrCreate('bootReady', true);
    setTimeout(() => this.consumeCardTarget(), 80);
  }

  private onLoginChanged(): void {
    if (this.loggedIn) {
      this.afterLogin();
      // 登录完成后消费此前由卡片保留的目标，进入今日事首页。
      this.consumeCardTarget();
      // 已登录则不再需要「跳过」状态：清除后若日后退出登录，会回到登录页重新授权
      AppStorage.setOrCreate('skipLogin', false);
      StoreService.setMeta(this.ctx(), 'skip_login', '0').catch(() => {
      });
    } else {
      this.pathStack.clear();
      this.currentTab = 0;
      this.bumpData();
    }
  }

  private onJumpTab(): void {
    if (this.jumpTab >= 0 && this.loggedIn) {
      const idx = this.jumpTab;
      AppStorage.setOrCreate('jumpTab', -1);
      this.currentTab = idx;
      this.tabsController.changeIndex(idx);
    }
  }

  private onJumpTarget(): void {
    // 目标先保留到启动门闸与登录态就绪后再消费，避免冷启动时推入空白 NavDestination。
    this.consumeCardTarget();
  }

  /**
   * 消费桌面卡片目标：无论新卡片的 today 还是旧卡片的 myDay，都进入今日事首页。
   * 这里不再 push myDay 二级页，避免未完成初始化时出现空白页。
   */
  private consumeCardTarget(): void {
    if (!this.bootReady || !this.loggedIn) {
      return;
    }
    if (this.jumpTarget !== 'today') {
      return;
    }
    AppStorage.setOrCreate('jumpTarget', '');
    this.pathStack.clear();
    this.currentTab = 0;
    this.tabsController.changeIndex(0);
  }

  /** 卡片勾选 → 刷新页面统计与列表 */
  private async subscribeWidgetChanged(): Promise<void> {
    try {
      const sub = await commonEventManager.createSubscriber({ events: [EVT_DATA_CHANGED] });
      this.widgetSubscriber = sub;
      commonEventManager.subscribe(sub, () => {
        this.bumpData();
      });
    } catch (e) {
      // 订阅失败不影响主流程
    }
  }

  private async afterLogin(): Promise<void> {
    await this.syncNow('自动', true);
    this.bumpData();
  }

  /** trigger 写入同步日志区分触发来源；quiet=true 用于自动触发（成功不打扰） */
  private async syncNow(trigger: string = '手动', quiet: boolean = false): Promise<void> {
    if (this.syncing) {
      return;
    }
    let hasToken = false;
    try {
      hasToken = await MsAuthService.hasRefreshToken();
    } catch (e) {
      hasToken = false;
    }
    if (!hasToken) {
      if (!quiet) {
        this.toast('请先登录微软账号');
      }
      return;
    }
    this.syncing = true;
    try {
      const r = await SyncEngine.syncAll(this.ctx(), trigger);
      this.bumpData();
      if (!quiet) {
        this.toast(`同步完成：推送 ${r.pushed} · 回流 ${r.calendarChanged} · ` +
          `新增 ${r.added} · 更新 ${r.updated}`);
      }
    } catch (e) {
      if (e instanceof AuthRequiredError) {
        // 写权限未授予（scope 升级后旧凭证）：清除凭证回到登录页重新授权
        await MsAuthService.logout();
        AppStorage.setOrCreate('loggedIn', false);
        this.toast('请重新登录以授予微软待办读写权限', 4000);
      } else if (!quiet) {
        this.toast(`同步失败：${errMsg(e)}`, 3000);
      }
    } finally {
      this.syncing = false;
    }
  }

  @Builder
  mainShell() {
    Column() {
      Tabs({ barPosition: BarPosition.End, controller: this.tabsController }) {
        TabContent() {
          TodayView({
            pathStack: this.pathStack,
            syncing: this.syncing,
            onSync: () => this.syncNow('手动', false)
          })
        }

        TabContent() {
          ListsView({
            pathStack: this.pathStack,
            syncing: this.syncing,
            onSync: () => this.syncNow('手动', false),
            onOpenList: (listId: string) => this.pathStack.pushPathByName('listDetail', listId)
          })
        }

        TabContent() {
          StatisticsView({ pathStack: this.pathStack })
        }

        TabContent() {
          MineView({
            pathStack: this.pathStack,
            onChanged: () => this.bumpData()
          })
        }
      }
      .barHeight(0)
      .scrollable(false)
      .animationDuration(0)
      .layoutWeight(1)
      .width('100%')

      BottomBar({
        current: this.currentTab,
        onSelect: (index: number) => {
          this.currentTab = index;
          this.tabsController.changeIndex(index);
        }
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('sys.color.comp_background_primary'))
  }

  @Builder
  pageMap(name: string, param?: object) {
    if (name === 'listDetail') {
      ListDetailPage({
        pathStack: this.pathStack,
        listId: `${param ?? ''}`,
        onChanged: () => this.bumpData()
      })
    } else if (name === 'account') {
      AccountPage({ pathStack: this.pathStack })
    } else if (name === 'calendarOwner') {
      CalendarOwnerPage({ pathStack: this.pathStack })
    } else if (name === 'export') {
      ExportPage({ pathStack: this.pathStack, initialMode: `${param ?? 'export'}` })
    } else if (name === 'activation') {
      ActivationPage({ pathStack: this.pathStack })
    } else if (name === 'support') {
      SupportPage({ pathStack: this.pathStack })
    } else if (name === 'upgrade') {
      UpgradePage({ pathStack: this.pathStack })
    } else if (name === 'guide') {
      GuidePage({ pathStack: this.pathStack })
    } else if (name === 'trash') {
      TrashPage({ pathStack: this.pathStack })
    } else if (name === 'changelog') {
      ChangelogPage({ pathStack: this.pathStack })
    } else if (name === 'syncLog') {
      SyncLogPage({ pathStack: this.pathStack })
    } else if (name === 'msDeviceLogin') {
      MsDeviceLoginPage({ pathStack: this.pathStack })
    }
  }

  build() {
    Navigation(this.pathStack) {
      if (!this.bootReady) {
        // 启动门闸：登录态判定完成前显示一个轻量 loading，避免用户以为
        // 应用卡死或停留在某个「华为账号登录预留页」。
        // 正常路径下只露脸 200~500ms（hasRefreshToken → set loggedIn → 完成同步初始化）；
        // AssetStoreKit 在未登录华为账号时可能阻塞较久，已在 MsAuthService 加 1500ms 超时。
        Column({ space: 12 }) {
          LoadingProgress()
            .width(36)
            .height(36)
            .color(BRAND)
          Text('正在加载…')
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor($r('sys.color.comp_background_primary'))
      } else if (!this.loggedIn && !this.skipLogin) {
        // V1.1.0：未登录且未「跳过」才进登录页；跳过过则直接进主界面（可在「我的」补登录）
        LoginView({ pathStack: this.pathStack, bootReady: this.bootReady })
      } else {
        this.mainShell()
      }
    }
    .hideTitleBar(true)
    .mode(NavigationMode.Stack)
    .navDestination(this.pageMap)
    .width('100%')
    .height('100%')
    .backgroundColor($r('sys.color.comp_background_primary'))
  }
}
