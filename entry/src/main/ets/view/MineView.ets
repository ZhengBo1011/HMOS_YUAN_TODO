import { common } from '@kit.AbilityKit';
import { bundleManager } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { StoreService } from '../core/StoreService';
import { MsAuthService } from '../core/MsAuthService';
import { CalendarBridge, OwnerState } from '../core/CalendarBridge';
import { EntitlementService, EntitlementState } from '../core/EntitlementService';
import { WidgetService, CardMode } from '../core/WidgetService';
import { SyncEngine } from '../core/SyncEngine';
import { errMsg } from '../util/ErrorUtil';
import { PageTitle, SettingRow, SwitchRow, BRAND, DANGER, SUCCESS, FILL_SOFT,
  TEXT_BRAND } from './components';

/** 反馈邮箱（V1.0.0：只出现在「个人中心」页脚那一行，点击复制，不单列分组） */
const FEEDBACK_EMAIL: string = 'anbh1011@163.com';

/**
 * 我的（顶栏显示为「个人中心」，V1.0.0 起与完整 App 的顶栏命名口径对齐）：
 * 账号、系统日历、桌面卡片、工具、更多能力（升级完整 App）、反馈。
 *
 * 分组顺序（V1.0.0 定稿，按使用频次与心智顺序排列）：
 * ① 账号 —— 登录/同步/日志，最先需要确认的东西；
 * ② 系统日历 —— 默认关闭的投影开关与相关偏好；
 * ③ 桌面卡片 —— 唯一一张卡片的外观档位；
 * ④ 工具 —— 导入导出、回收站、更新日志、使用指南、激活与支持开发；
 * ⑤ 更多能力 —— 升级完整 App 的引流入口；
 * 页面最底部只为页脚（版本号 + 反馈邮箱，点击复制），**不单列「反馈」分组**，
 * 反馈邮箱全页只出现这一处，避免重复。
 *
 * 元服务不提供本地多设备同步、软件提醒、智能视图与完整卡片管理入口。
 */
@Component
export struct MineView {
  pathStack: NavPathStack = new NavPathStack();
  @StorageLink('dataTick') @Watch('onTick') dataTick: number = 0;
  @StorageLink('loggedIn') loggedIn: boolean = false;
  onChanged: () => void = () => {
  };

  @State userName: string = '';
  /** 日历双向同步默认关闭（V1.0.0）：由用户在「我的 - 系统日历」手动打开 */
  @State calSyncOn: boolean = false;
  @State reminder9am: boolean = true;
  @State doneKeep: boolean = false;
  /**
   * 今日事两个聚合开关（V1.1.0，默认关）。
   * 只影响「今日事」列表里多显示哪些任务，**不改变顶部统计口径**；
   * 与今日事页上的同名开关共用同一组持久化键，两处状态始终一致。
   */
  @State aggTomorrow: boolean = false;
  @State aggNoTime: boolean = false;
  @State cardMode: CardMode = 'solid';
  @State ownerText: string = '未启用';
  /** 回收站条数（入口右侧展示，V1.0.0 新增） */
  @State trashCount: number = 0;
  @State ent: EntitlementState = {
    activated: false, activatedAt: 0, orderId: '', supportCount: 0, supportLastAt: 0
  };
  @State lastSyncText: string = '尚未同步';
  @State versionText: string = '';

  aboutToAppear(): void {
    this.reload();
  }

  onTick(): void {
    this.reload();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  async reload(): Promise<void> {
    const ctx = this.ctx();
    this.userName = await StoreService.getMeta(ctx, 'userName');
    this.calSyncOn = await CalendarBridge.calSyncEnabled(ctx);
    this.reminder9am = await CalendarBridge.reminder9amEnabled(ctx);
    this.doneKeep = await CalendarBridge.doneKeepEnabled(ctx);
    this.aggTomorrow = await StoreService.isAggOn(ctx, 'agg_tomorrow');
    this.aggNoTime = await StoreService.isAggOn(ctx, 'agg_no_time');
    this.cardMode = await WidgetService.getCardMode(ctx);
    this.ent = await EntitlementService.state(ctx);
    this.trashCount = (await StoreService.getTrashedTasks(ctx)).length;
    const ts = await StoreService.getMeta(ctx, 'lastSyncTime');
    this.lastSyncText = ts.length > 0 ? `${TimeText(Number(ts))}` : '尚未同步';
    this.ownerText = await this.ownerLabel();
    try {
      this.versionText = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).versionName;
    } catch (e) {
      this.versionText = '';
    }
  }

  private async ownerLabel(): Promise<string> {
    const state: OwnerState = await CalendarBridge.ownerState(this.ctx());
    if (state === 'atomic') {
      return '元服务正在投影';
    }
    if (state === 'app') {
      return '完整 App 正在投影';
    }
    if (state === 'both') {
      return '⚠️ 双端同时投影';
    }
    return '未启用';
  }

  private async toggleCalSync(on: boolean): Promise<void> {
    const ctx = this.ctx();
    if (on) {
      try {
        if (!CalendarBridge.hasCalendarPermission(ctx)) {
          const granted = await CalendarBridge.requestCalendarPermissions(ctx);
          if (!granted) {
            this.getUIContext().getPromptAction().showToast({ message: '未授予日历权限，无法开启', duration: 2500 });
            return;
          }
        }
        // 接管所有权（接力语义：保留另一端已投影的内容，不再要求对方先清理）
        await CalendarBridge.claimOwnership(ctx);
        await CalendarBridge.setCalSyncEnabled(ctx, true);
        this.getUIContext().getPromptAction().showToast({ message: '已开启日历同步', duration: 2000 });
      } catch (e) {
        await CalendarBridge.setCalSyncEnabled(ctx, false);
        this.getUIContext().getPromptAction().showToast({ message: errMsg(e), duration: 5000 });
      }
    } else {
      const kept = await CalendarBridge.releaseOwnership(ctx);
      await CalendarBridge.setCalSyncEnabled(ctx, false);
      this.getUIContext().getPromptAction().showToast({
        message: `已停止元服务日历同步，保留已投影的 ${kept} 条日程`, duration: 2500
      });
    }
    await this.reload();
  }

  /** 切换今日事聚合开关；刷新同时让今日事页重算，两处开关不会各说各话 */
  private async toggleAgg(key: string, on: boolean): Promise<void> {
    const ctx = this.ctx();
    await StoreService.setMeta(ctx, key, on ? '1' : '0');
    AppStorage.setOrCreate('dataTick', (AppStorage.get<number>('dataTick') ?? 0) + 1);
  }

  private async logoutMs(): Promise<void> {
    await MsAuthService.logout();
    AppStorage.setOrCreate('loggedIn', false);
    this.onChanged();
  }

  private async syncNow(): Promise<void> {
    try {
      const r = await SyncEngine.syncAll(this.ctx(), '手动');
      this.getUIContext().getPromptAction().showToast({
        message: `同步完成：推送 ${r.pushed} · 回流 ${r.calendarChanged} · 新增 ${r.added} · 更新 ${r.updated}`,
        duration: 2500
      });
      await this.reload();
      this.onChanged();
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: errMsg(e), duration: 3000 });
    }
  }

  private toast(message: string, duration: number = 2000): void {
    this.getUIContext().getPromptAction().showToast({ message: message, duration: duration });
  }

  /**
   * 复制反馈邮箱到剪贴板。
   *
   * 元服务不宜直接调起邮件客户端（无稳定的 mailto 处理器），复制到剪贴板是
   * 最省事且一定可用的反馈路径；复制失败时退化为把邮箱原样显示出来。
   */
  private copyEmail(): void {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, FEEDBACK_EMAIL);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        this.toast(`已复制反馈邮箱 ${FEEDBACK_EMAIL}`, 2200);
      }).catch(() => {
        this.toast(`反馈邮箱：${FEEDBACK_EMAIL}`, 3000);
      });
    } catch (e) {
      this.toast(`反馈邮箱：${FEEDBACK_EMAIL}`, 3000);
    }
  }

  @Builder
  groupTitle(text: string) {
    Text(text)
      .fontSize(13)
      .fontColor($r('sys.color.font_secondary'))
      .width('100%')
      .padding({ left: 4, top: 8 })
  }

  build() {
    Column() {
      PageTitle({
        title: '个人中心',
        subtitle: this.ent.activated ? '元服务已激活 · 感谢支持' : '1.x 大版本免费使用中'
      })

      Scroll() {
        Column({ space: 12 }) {
          // 账号
          this.groupTitle('账号')
          Column() {
            SettingRow({
              label: '微软账号',
              // V1.1.0：跳过登录进入软件的用户可在此补登录微软账号
              value: this.userName.length > 0 ? this.userName
                : (this.loggedIn ? '已登录' : '未登录，点击登录'),
              arrow: !this.loggedIn,
              onTap: () => {
                if (!this.loggedIn) {
                  this.pathStack.pushPathByName('msDeviceLogin', '');
                }
              }
            })
            Divider().color(FILL_SOFT)
            SettingRow({
              label: '手动同步微软待办',
              value: this.lastSyncText,
              onTap: () => this.syncNow()
            })
            Divider().color(FILL_SOFT)
            SettingRow({
              label: '云端同步日志',
              arrow: true,
              onTap: () => this.pathStack.pushPathByName('syncLog', '')
            })
            if (this.loggedIn) {
              Divider().color(FILL_SOFT)
              SettingRow({
                label: '退出微软账号',
                danger: true,
                arrow: false,
                onTap: () => this.logoutMs()
              })
            }
          }
          .width('100%')
          .borderRadius(16)
          .backgroundColor($r('sys.color.comp_background_list_card'))
          .clip(true)

          // 系统日历（V1.0.0 起默认关闭，需用户在开关里手动开启）
          this.groupTitle('系统日历')
          Column() {
            SwitchRow({
              label: '微软与系统日历双向同步',
              desc: '默认关闭。开启后带截止日期的任务会投影到系统默认日历，并带本端标记',
              on: this.calSyncOn,
              onToggle: (on: boolean) => this.toggleCalSync(on)
            })
            Divider().color(FILL_SOFT)
            SettingRow({
              label: '日历投影所有者',
              value: this.ownerText,
              onTap: () => this.pathStack.pushPathByName('calendarOwner', '')
            })
            Divider().color(FILL_SOFT)
            SwitchRow({
              label: '全天日程 9:00 提醒',
              desc: '借助系统日历的日程提醒，元服务不做独立软件提醒',
              on: this.reminder9am,
              onToggle: async (on: boolean) => {
                await CalendarBridge.setReminder9am(this.ctx(), on);
                await this.reload();
              }
            })
            Divider().color(FILL_SOFT)
            SwitchRow({
              label: '完成任务后保留日程',
              on: this.doneKeep,
              onToggle: async (on: boolean) => {
                await CalendarBridge.setDoneKeep(this.ctx(), on);
                await this.reload();
              }
            })
          }
          .width('100%')
          .borderRadius(16)
          .backgroundColor($r('sys.color.comp_background_list_card'))
          .clip(true)

          // 今日事聚合（V1.1.0）
          this.groupTitle('今日事聚合')
          Column() {
            SwitchRow({
              label: '聚合明日事',
              desc: '把明天到期的任务一起并进「今日事」，默认关闭',
              on: this.aggTomorrow,
              onToggle: (on: boolean) => this.toggleAgg('agg_tomorrow', on)
            })
            Divider().color(FILL_SOFT)
            SwitchRow({
              label: '聚合未设置时间任务',
              desc: '把没有截止日期的任务一起并进「今日事」，默认关闭',
              on: this.aggNoTime,
              onToggle: (on: boolean) => this.toggleAgg('agg_no_time', on)
            })
          }
          .width('100%')
          .borderRadius(16)
          .backgroundColor($r('sys.color.comp_background_list_card'))
          .clip(true)

          // 桌面卡片
          this.groupTitle('桌面卡片（唯一一张「我的一天」）')
          Column() {
            Row({ space: 10 }) {
              Column({ space: 2 }) {
                Text('外观')
                  .fontSize(15)
                  .fontColor($r('sys.color.font_primary'))
                Text('两档均不设显示条数上限；半透明为 60% 白底，其余透出壁纸')
                  .fontSize(11)
                  .fontColor($r('sys.color.font_tertiary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Text('标准')
                .fontSize(13)
                .fontColor(this.cardMode === 'solid' ? Color.White : $r('sys.color.font_secondary'))
                .padding({ left: 14, right: 14, top: 6, bottom: 6 })
                .borderRadius(999)
                .backgroundColor(this.cardMode === 'solid' ? BRAND : FILL_SOFT)
                .onClick(async () => {
                  await WidgetService.setCardMode(this.ctx(), 'solid');
                  await WidgetService.pushAll(this.ctx());
                  await this.reload();
                })
              Text('半透明')
                .fontSize(13)
                .fontColor(this.cardMode === 'translucent' ? Color.White : $r('sys.color.font_secondary'))
                .padding({ left: 14, right: 14, top: 6, bottom: 6 })
                .borderRadius(999)
                .backgroundColor(this.cardMode === 'translucent' ? BRAND : FILL_SOFT)
                .onClick(async () => {
                  await WidgetService.setCardMode(this.ctx(), 'translucent');
                  await WidgetService.pushAll(this.ctx());
                  await this.reload();
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 12, bottom: 12 })
          }
          .width('100%')
          .borderRadius(16)
          .backgroundColor($r('sys.color.comp_background_list_card'))

          // 工具
          this.groupTitle('工具')
          Column() {
            SettingRow({
              label: '数据导出',
              value: 'JSON / 加密交接包',
              onTap: () => this.pathStack.pushPathByName('export', '')
            })
            Divider().color(FILL_SOFT)
            SettingRow({
              label: '数据导入',
              onTap: () => this.pathStack.pushPathByName('export', 'import')
            })
            Divider().color(FILL_SOFT)
            SettingRow({
              label: '回收站',
              value: this.trashCount > 0 ? `${this.trashCount} 项` : '空',
              onTap: () => this.pathStack.pushPathByName('trash', '')
            })
            Divider().color(FILL_SOFT)
            SettingRow({
              label: '更新日志',
              value: this.versionText.length > 0 ? `v${this.versionText}` : '',
              onTap: () => this.pathStack.pushPathByName('changelog', '')
            })
            Divider().color(FILL_SOFT)
            SettingRow({
              label: '使用指南',
              onTap: () => this.pathStack.pushPathByName('guide', '')
            })
            Divider().color(FILL_SOFT)
            SettingRow({
              label: '元服务激活（1.x 免费）',
              value: this.ent.activated ? '已激活' : '无需激活',
              onTap: () => this.pathStack.pushPathByName('activation', '')
            })
            Divider().color(FILL_SOFT)
            SettingRow({
              label: '支持开发（多档位，不解锁功能）',
              value: this.ent.supportCount > 0 ? `已支持 ${this.ent.supportCount} 次` : '',
              onTap: () => this.pathStack.pushPathByName('support', '')
            })
          }
          .width('100%')
          .borderRadius(16)
          .backgroundColor($r('sys.color.comp_background_list_card'))
          .clip(true)

          // 升级完整 App
          this.groupTitle('更多能力')
          Column() {
            SettingRow({
              label: '升级完整 App',
              value: '提醒 / 智能视图 / 本地待办 / 多设备',
              onTap: () => this.pathStack.pushPathByName('upgrade', '')
            })
          }
          .width('100%')
          .borderRadius(16)
          .backgroundColor($r('sys.color.comp_background_list_card'))
          .clip(true)

          // 页脚：版本 + 反馈邮箱（V1.0.0 定稿：不再单列「反馈」分组，反馈邮箱只在这里出现一次）
          Column({ space: 4 }) {
            Text(`待办中枢 · 元服务 v${this.versionText}`)
              .fontSize(12)
              .fontColor($r('sys.color.font_tertiary'))
            Text(`反馈邮箱：${FEEDBACK_EMAIL}（点击复制）`)
              .fontSize(11)
              .fontColor(TEXT_BRAND)
              .onClick(() => this.copyEmail())
            Text('数据只存在你自己的设备与微软账号中，无第三方服务器')
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
          }
          .width('100%')
          .padding({ top: 12, bottom: 30 })
          .alignItems(HorizontalAlign.Center)
        }
        .width('100%')
        .padding({ left: 16, right: 16 })
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    }
    .width('100%')
    .height('100%')
  }
}

/** 最近同步时间的轻量展示（避免在视图里引入更多依赖） */
function TimeText(ms: number): string {
  const delta = Date.now() - ms;
  if (delta < 60000) {
    return '刚刚同步';
  }
  if (delta < 3600000) {
    return `${Math.floor(delta / 60000)} 分钟前同步`;
  }
  if (delta < 86400000) {
    return `${Math.floor(delta / 3600000)} 小时前同步`;
  }
  const d = new Date(ms);
  return `${d.getMonth() + 1}月${d.getDate()}日 同步`;
}
