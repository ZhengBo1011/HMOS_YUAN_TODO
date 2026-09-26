import { common } from '@kit.AbilityKit';
import { StoreService } from '../core/StoreService';
import { MsAuthService } from '../core/MsAuthService';
import { GraphService } from '../core/GraphService';
import { SyncEngine } from '../core/SyncEngine';
import { CalendarBridge, OwnerState, OtherOwnerProbe } from '../core/CalendarBridge';
import { EntitlementService, ProductInfo, EntitlementState } from '../core/EntitlementService';
import { TransferService, BackupPreview, HandoffApplyResult } from '../core/TransferService';
import { HandoffPreview } from '../model/HandoffModels';
import { SyncLogRow } from '../model/TodoModels';
import { CryptoUtil } from '../util/CryptoUtil';
import { TimeUtil } from '../util/TimeUtil';
import { errMsg } from '../util/ErrorUtil';
import { SystemBarUtil } from '../util/SystemBarUtil';
import { DonationSection } from './DonationView';
import { SettingRow, EmptyHint, BRAND, DANGER, SUCCESS, WARNING, FILL_SOFT,
  FILL_ZEBRA, TINT_DANGER, TINT_SUCCESS, TINT_WARNING, DISABLED_BTN_MODIFIER,
  headerRightPad, TEXT_BRAND, TEXT_DANGER, TEXT_SUCCESS, TEXT_WARNING } from './components';

/** 二级页统一返回栏 */
@Component
struct ToolBar {
  @Prop title: string;
  pathStack: NavPathStack = new NavPathStack();
  /** 沉浸式全屏下的顶部状态栏避让高度（px），说明见 components.PageTitle */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;

  /** 顶部内边距 = 返回按钮安全间距 14vp + 状态栏避让高度 */
  private topPad(): number {
    try {
      const status = this.getUIContext().px2vp(this.statusBarHeight);
      return status > 0 ? 14 + status : 14;
    } catch (e) {
      return 14;
    }
  }

  build() {
    Row({ space: 10 }) {
      Text('‹')
        .fontSize(30)
        .fontColor(TEXT_BRAND)
        .width(40)
        .height(40)
        .textAlign(TextAlign.Center)
        .onClick(() => this.pathStack.pop())
      Text(this.title)
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
      Blank()
    }
    .width('100%')
    .padding({ left: 12, right: 16, top: this.topPad(), bottom: 10 })
    .alignItems(VerticalAlign.Center)
  }
}

/* ==================================================================
 * 数据导入 / 导出
 * ================================================================== */

/**
 * 数据导入与导出页。
 * - 导出：JSON 全量备份（与完整 App 同 schema）+ 加密交接包（口令自持，不含微软令牌）；
 * - 导入：解析 → 校验版本与来源 → 预览 → 用户确认 → 写入，绝不自动删除既有数据。
 */
@Component
export struct ExportPage {
  pathStack: NavPathStack = new NavPathStack();
  @Prop initialMode: string = 'export';
  @State tab: number = 0;
  @State password: string = '';
  @State busy: boolean = false;
  @State statusText: string = '';
  @State backupPreview: BackupPreview | null = null;
  @State handoffPreview: HandoffPreview | null = null;
  @State importReplace: boolean = false;
  /**
   * 设备是否具备交接包所需的加密能力。
   * cryptoFramework 在元服务 API 集内，但其 SystemCapability 并非全设备具备，
   * 故此处显式探测并提前给出说明，而不是让用户在点击后才收到报错。
   */
  @State cryptoOk: boolean = CryptoUtil.available();
  /** 待导入文件原文（预览确认后才写入） */
  private pendingText: string = '';
  private pendingEncrypted: boolean = false;

  aboutToAppear(): void {
    this.tab = this.initialMode === 'import' ? 1 : 0;
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private toast(msg: string): void {
    this.getUIContext().getPromptAction().showToast({ message: msg, duration: 3000 });
  }

  private async exportJson(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const ctx = this.ctx();
      const text = await TransferService.buildJson(ctx);
      const uri = await TransferService.saveText(ctx, TransferService.jsonFileName(), text);
      this.statusText = uri.length > 0
        ? `JSON 全量备份已导出（${Math.round(text.length / 1024)} KB）`
        : '已取消导出';
    } catch (e) {
      this.statusText = `导出失败：${errMsg(e)}`;
    } finally {
      this.busy = false;
    }
  }

  private async exportHandoff(): Promise<void> {
    if (this.busy) {
      return;
    }
    if (!this.cryptoOk) {
      this.statusText = CryptoUtil.UNSUPPORTED_MESSAGE;
      return;
    }
    const err = CryptoUtil.validatePassword(this.password);
    if (err.length > 0) {
      this.statusText = err;
      return;
    }
    this.busy = true;
    try {
      const ctx = this.ctx();
      const text = await TransferService.buildHandoff(ctx, this.password);
      const uri = await TransferService.saveText(ctx, TransferService.handoffFileName(), text);
      this.statusText = uri.length > 0
        ? '加密交接包已导出（请牢记口令，遗失无法恢复）'
        : '已取消导出';
    } catch (e) {
      this.statusText = `导出失败：${errMsg(e)}`;
    } finally {
      this.busy = false;
    }
  }

  private async pickAndParse(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.backupPreview = null;
    this.handoffPreview = null;
    try {
      const ctx = this.ctx();
      const text = await TransferService.pickText(ctx);
      if (text.length === 0) {
        this.statusText = '已取消选择文件';
        return;
      }
      this.pendingText = text;
      const preview = TransferService.parseBackup(text);
      if (preview !== null) {
        this.pendingEncrypted = false;
        this.backupPreview = preview;
        this.statusText = '已解析明文备份，请确认后导入';
        return;
      }
      // 明文解析失败 → 尝试按加密交接包解析
      if (!this.cryptoOk) {
        this.statusText = `该文件不是明文备份，且本设备无法解密交接包。${CryptoUtil.UNSUPPORTED_MESSAGE}`;
        return;
      }
      const err = CryptoUtil.validatePassword(this.password);
      if (err.length > 0) {
        this.statusText = '该文件不是明文备份；若是加密交接包，请先填写口令再选择文件';
        return;
      }
      const hp = await TransferService.parseHandoff(ctx, text, this.password);
      if (hp === null) {
        this.statusText = '文件无法识别：既不是本产品的明文备份，也不是口令匹配的加密交接包';
        return;
      }
      this.pendingEncrypted = true;
      this.handoffPreview = hp;
      this.statusText = '已解密交接包，请确认后恢复本地偏好';
    } catch (e) {
      this.statusText = `读取失败：${errMsg(e)}`;
    } finally {
      this.busy = false;
    }
  }

  private async confirmImport(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const ctx = this.ctx();
      if (this.backupPreview !== null) {
        const r = await TransferService.applyBackup(ctx, this.backupPreview, this.importReplace);
        this.statusText = `导入完成：清单 ${r.addedLists} · 新增任务 ${r.addedTasks} · ` +
          `合并更新 ${r.updatedTasks} · 跳过完整 App 专属 ${r.skippedAppOnly}`;
        this.backupPreview = null;
      } else if (this.handoffPreview !== null) {
        const r: HandoffApplyResult = await TransferService.applyHandoff(ctx, this.handoffPreview);
        this.statusText = `交接包已应用：恢复本地偏好 ${r.applied} 条` +
          (r.unmatched > 0 ? `；${r.unmatched} 条因本机尚未同步到暂未恢复（重新登录同步后可再次导入）` : '');
        this.handoffPreview = null;
      }
      this.pendingText = '';
      AppStorage.setOrCreate('dataTick', (AppStorage.get<number>('dataTick') ?? 0) + 1);
    } catch (e) {
      this.statusText = `导入失败：${errMsg(e)}`;
    } finally {
      this.busy = false;
    }
  }

  @Builder
  tabChip(label: string, idx: number) {
    Text(label)
      .fontSize(14)
      .fontColor(this.tab === idx ? Color.White : $r('sys.color.font_secondary'))
      .padding({ left: 20, right: 20, top: 7, bottom: 7 })
      .borderRadius(999)
      .backgroundColor(this.tab === idx ? BRAND : FILL_SOFT)
      .onClick(() => {
        this.tab = idx;
      })
  }

  build() {
    NavDestination() {
      Column() {
        ToolBar({ title: '数据导入与导出', pathStack: this.pathStack })

        Scroll() {
          Column({ space: 12 }) {
            Row({ space: 8 }) {
              this.tabChip('导出', 0)
              this.tabChip('导入', 1)
              Blank()
            }
            .width('100%')

            if (this.tab === 0) {
              Column({ space: 10 }) {
                Text('JSON 全量备份')
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('sys.color.font_primary'))
                  .width('100%')
                Text('与完整 App 同一格式，可被完整 App 直接导入。微软清单与任务通过重新授权全量拉取恢复，此文件保留本地标记与快照。')
                  .fontSize(12)
                  .fontColor($r('sys.color.font_secondary'))
                  .width('100%')
                Button(this.busy ? '处理中…' : '导出 JSON 备份')
                  .width('100%')
                  .height(44)
                  .backgroundColor(BRAND)
                  .enabled(!this.busy)
                  .attributeModifier(DISABLED_BTN_MODIFIER)
                  .onClick(() => this.exportJson())
              }
              .width('100%')
              .padding(16)
              .borderRadius(16)
              .backgroundColor($r('sys.color.comp_background_list_card'))

              Column({ space: 10 }) {
                Text('加密交接包')
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('sys.color.font_primary'))
                  .width('100%')
                Text('AES-256-GCM 加密，只承载本地状态（我的一天标记、日历偏好、卡片偏好、激活记录），不含微软登录令牌。口令由你自持，遗失无法恢复。')
                  .fontSize(12)
                  .fontColor($r('sys.color.font_secondary'))
                  .width('100%')
                if (!this.cryptoOk) {
                  Text(CryptoUtil.UNSUPPORTED_MESSAGE)
                    .fontSize(12)
                    .fontColor($r('sys.color.warning'))
                    .width('100%')
                }
                TextInput({ text: this.password, placeholder: '设置交接包口令（至少 6 位）' })
                  .type(InputType.Password)
                  .onChange((v: string) => {
                    this.password = v;
                  })
                  .height(42)
                  .borderRadius(12)
                  .backgroundColor(FILL_SOFT)
                  .enabled(this.cryptoOk)
                Button(this.busy ? '处理中…' : '导出加密交接包')
                  .width('100%')
                  .height(44)
                  .backgroundColor(BRAND)
                  .enabled(!this.busy && this.cryptoOk && this.password.length > 0)
                  .attributeModifier(DISABLED_BTN_MODIFIER)
                  .onClick(() => this.exportHandoff())
              }
              .width('100%')
              .padding(16)
              .borderRadius(16)
              .backgroundColor($r('sys.color.comp_background_list_card'))
            } else {
              Column({ space: 10 }) {
                Text('选择文件导入')
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('sys.color.font_primary'))
                  .width('100%')
                Text('支持明文 JSON 备份与加密交接包（交接包需先填写口令）。导入前会展示预览，确认后才写入；不会删除任何既有数据。')
                  .fontSize(12)
                  .fontColor($r('sys.color.font_secondary'))
                  .width('100%')
                if (!this.cryptoOk) {
                  Text(`本设备仅支持明文备份导入。${CryptoUtil.UNSUPPORTED_MESSAGE}`)
                    .fontSize(12)
                    .fontColor($r('sys.color.warning'))
                    .width('100%')
                }
                TextInput({ text: this.password, placeholder: '交接包口令（导入明文备份可留空）' })
                  .type(InputType.Password)
                  .onChange((v: string) => {
                    this.password = v;
                  })
                  .height(42)
                  .borderRadius(12)
                  .backgroundColor(FILL_SOFT)
                  .enabled(this.cryptoOk)
                Button(this.busy ? '读取中…' : '选择文件')
                  .width('100%')
                  .height(44)
                  .backgroundColor(BRAND)
                  .enabled(!this.busy)
                  .attributeModifier(DISABLED_BTN_MODIFIER)
                  .onClick(() => this.pickAndParse())
              }
              .width('100%')
              .padding(16)
              .borderRadius(16)
              .backgroundColor($r('sys.color.comp_background_list_card'))

              if (this.backupPreview !== null) {
                Column({ space: 10 }) {
                  Text('明文备份预览')
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('sys.color.font_primary'))
                    .width('100%')
                  Text(`清单 ${this.backupPreview.lists.length} 个 · 任务 ${this.backupPreview.tasks.length} 条` +
                    (this.backupPreview.skippedAppOnly > 0
                      ? ` · 将跳过完整 App 专属数据 ${this.backupPreview.skippedAppOnly} 条（本地待办 / 回收站）` : ''))
                    .fontSize(13)
                    .fontColor($r('sys.color.font_secondary'))
                    .width('100%')
                  Row({ space: 10 }) {
                    Text('覆盖导入')
                      .fontSize(14)
                      .fontColor(!this.importReplace ? Color.White : $r('sys.color.font_secondary'))
                      .padding({ left: 16, right: 16, top: 7, bottom: 7 })
                      .borderRadius(999)
                      .backgroundColor(!this.importReplace ? BRAND : FILL_SOFT)
                      .onClick(() => {
                        this.importReplace = true;
                      })
                    Text('合并导入')
                      .fontSize(14)
                      .fontColor(this.importReplace ? Color.White : $r('sys.color.font_secondary'))
                      .padding({ left: 16, right: 16, top: 7, bottom: 7 })
                      .borderRadius(999)
                      .backgroundColor(this.importReplace ? BRAND : FILL_SOFT)
                      .onClick(() => {
                        this.importReplace = false;
                      })
                    Blank()
                  }
                  .width('100%')
                  Text(this.importReplace
                    ? '覆盖导入会先清空本地清单与任务再写入（建议先导出一次备份）。'
                    : '合并导入按 id 并集，已存在的行按本地编辑时间较新者胜出。')
                    .fontSize(11)
                    .fontColor(this.importReplace ? DANGER : $r('sys.color.font_tertiary'))
                    .width('100%')
                  Button('确认导入')
                    .width('100%')
                    .height(44)
                    .backgroundColor(BRAND)
                    .enabled(!this.busy)
                    .attributeModifier(DISABLED_BTN_MODIFIER)
                    .onClick(() => this.confirmImport())
                }
                .width('100%')
                .padding(16)
                .borderRadius(16)
                .backgroundColor($r('sys.color.comp_background_list_card'))
              }

              if (this.handoffPreview !== null) {
                Column({ space: 8 }) {
                  Text('加密交接包预览')
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('sys.color.font_primary'))
                    .width('100%')
                  Text(`来源：${this.handoffPreview.source === 'atomic' ? '元服务' : '完整 App'} · ` +
                    `导出时间：${TimeUtil.formatLogTime(this.handoffPreview.exportedAt)}`)
                    .fontSize(13)
                    .fontColor($r('sys.color.font_secondary'))
                    .width('100%')
                  Text(`本地偏好 ${this.handoffPreview.taskPrefs.length} 条：可立即恢复 ${this.handoffPreview.matched} 条，` +
                    `待同步后可恢复 ${this.handoffPreview.unmatched} 条`)
                    .fontSize(13)
                    .fontColor($r('sys.color.font_secondary'))
                    .width('100%')
                  Text(`交接包内记录：日历同步${this.handoffPreview.prefs.calSyncOn ? '开' : '关'} · ` +
                    `卡片${this.handoffPreview.prefs.cardMode === 'translucent' ? '半透明' : '标准'} · ` +
                    `激活记录${this.handoffPreview.prefs.activated ? '有' : '无'}`)
                    .fontSize(12)
                    .fontColor($r('sys.color.font_tertiary'))
                    .width('100%')
                  Text('激活记录仅用于展示与客服核对；真实权益恢复请使用「恢复购买」（平台校验），不接受文件内的标记直接开通。')
                    .fontSize(11)
                    .fontColor(TEXT_WARNING)
                    .width('100%')
                  Button('确认恢复本地偏好')
                    .width('100%')
                    .height(44)
                    .backgroundColor(BRAND)
                    .enabled(!this.busy)
                    .attributeModifier(DISABLED_BTN_MODIFIER)
                    .onClick(() => this.confirmImport())
                }
                .width('100%')
                .padding(16)
                .borderRadius(16)
                .backgroundColor($r('sys.color.comp_background_list_card'))
              }
            }

            if (this.statusText.length > 0) {
              Text(this.statusText)
                .fontSize(12)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
                .padding(12)
                .borderRadius(12)
                .backgroundColor(FILL_SOFT)
            }

            Text('元服务只提供前台文件导入导出，不含自动备份与批量清洗；完整备份恢复、CSV 工具与回收站在完整 App 中提供。')
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .width('100%')
              .padding({ bottom: 30 })
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
        }
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('sys.color.comp_background_primary'))
    }
    .hideTitleBar(true)
  }
}

/* ==================================================================
 * 激活与免费说明（V1.0.0：1.0 大版本免费；买断 5 元 / 首发 3 元在 2.0 启用）
 * ================================================================== */

@Component
export struct ActivationPage {
  pathStack: NavPathStack = new NavPathStack();
  /**
   * 买断商品对象：V1.0.0 起页面**不再展示购买入口**（1.0 大版本免费，
   * 买断 5 元 / 首发 3 元在 2.0 上线后才启用），因此这里不再查询商品，
   * 页面只保留激活状态展示与「恢复购买」（服务于早期已购买的用户）。
   * 2.0 启用买断时，恢复 `EntitlementService.queryActivationProduct` 与
   * `purchaseActivation` 两个调用即可回滚，服务层方法一直保留。
   */
  @State ent: EntitlementState = {
    activated: false, activatedAt: 0, orderId: '', supportCount: 0, supportLastAt: 0
  };
  @State busy: boolean = false;
  @State statusText: string = '';

  aboutToAppear(): void {
    this.load();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async load(): Promise<void> {
    const ctx = this.ctx();
    await EntitlementService.settlePending(ctx);
    this.ent = await EntitlementService.state(ctx);
  }

  private async restore(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const ok = await EntitlementService.restoreActivation(this.ctx());
      this.statusText = ok ? '已恢复激活权益' : '未查询到有效购买记录';
      await this.load();
    } catch (e) {
      this.statusText = e instanceof Error ? e.message : '恢复失败，请稍后再试';
    } finally {
      this.busy = false;
    }
  }

  build() {
    NavDestination() {
      Column() {
        ToolBar({ title: '激活与免费说明', pathStack: this.pathStack })

        Scroll() {
          Column({ space: 12 }) {
            Column({ space: 8 }) {
              Text(this.ent.activated ? '已激活' : '1.0 大版本免费使用中')
                .fontSize(22)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.ent.activated ? SUCCESS : $r('sys.color.font_primary'))
                .textAlign(TextAlign.Center)
              Text(this.ent.activated
                ? `激活时间：${this.ent.activatedAt > 0 ? TimeUtil.formatLogTime(this.ent.activatedAt) : '已恢复'}`
                : '无需激活，也不需要付费即可使用全部元服务功能')
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
                .textAlign(TextAlign.Center)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 20, bottom: 20 })
            .alignItems(HorizontalAlign.Center)
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))

            Column({ space: 6 }) {
              Text('1.0 大版本持续免费')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(TEXT_BRAND)
                .width('100%')
              Text('元服务 1.0 大版本会持续免费提供：微软待办同步、系统日历投影、我的一天、回收站、基础统计、导入导出与使用指南全部免费，当前没有任何付费入口。')
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor(FILL_SOFT)

            Column({ space: 6 }) {
              Text('关于买断价格')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
              Text('一次性买断将在 2.0 大版本上线后启用：原价 5 元，首发优惠价 3 元。')
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
              Text('2.0 大版本不会在近期上线；在此之前 1.0 一直免费，已添加的卡片、已排的日程、已同步的数据都不会受影响。')
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))

            Column({ space: 8 }) {
              Text('说明')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
              Text('· 元服务的全部功能（微软待办、日历同步、我的一天、回收站、基础统计、导入导出、使用指南）无需激活即可长期使用；')
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
              Text('· 2.0 上线后的 5 元 / 首发 3 元 是一次性买断，不是订阅、不自动续费；')
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
              Text('· 「支持开发」提供 3、8、10、15、20 元及自定义档位，是自愿赠与，不增加、不解锁任何功能；')
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
              Text('· 买断与「支持开发」是两个独立商品，互不替代；')
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
              Text('· 曾购买过激活的老用户可点下方「恢复购买」找回权益，取消购买不会丢失任何本地数据。')
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))

            if (this.ent.activated) {
              Column({ space: 4 }) {
                Text('已激活：感谢支持')
                  .fontSize(14)
                  .fontColor($r('sys.color.font_primary'))
                Text('你的激活权益已记录在本机，换机或重装后可用「恢复购买」找回。')
                  .fontSize(12)
                  .fontColor($r('sys.color.font_secondary'))
              }
              .width('100%')
              .padding(16)
              .borderRadius(16)
              .backgroundColor(FILL_SOFT)
            } else {
              Column({ space: 4 }) {
                Text('当前无需付费')
                  .fontSize(14)
                  .fontColor($r('sys.color.font_primary'))
                Text('1.0 大版本不提供购买入口；2.0 上线后才会启用 5 元（首发 3 元）买断。')
                  .fontSize(12)
                  .fontColor($r('sys.color.font_secondary'))
              }
              .width('100%')
              .padding(16)
              .borderRadius(16)
              .backgroundColor(FILL_SOFT)
            }

            Button(this.busy ? '查询中…' : '恢复购买')
              .width('100%')
              .height(44)
              .fontColor(TEXT_BRAND)
              .backgroundColor(FILL_SOFT)
              .enabled(!this.busy)
              .attributeModifier(DISABLED_BTN_MODIFIER)
              .onClick(() => this.restore())

            if (this.statusText.length > 0) {
              Text(this.statusText)
                .fontSize(12)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
                .padding(12)
                .borderRadius(12)
                .backgroundColor(FILL_SOFT)
            }

            Text('应用内数字商品经由华为应用内支付完成，符合平台合规要求。')
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .width('100%')
              .padding({ bottom: 30 })
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
        }
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('sys.color.comp_background_primary'))
    }
    .hideTitleBar(true)
  }
}

/* ==================================================================
 * 支持开发（多档位消耗型商品）
 * ================================================================== */

@Component
export struct SupportPage {
  pathStack: NavPathStack = new NavPathStack();
  @State products: ProductInfo[] = [];
  @State selectedSupportId: string = EntitlementService.SKU_SUPPORT_10;
  @State customMode: boolean = false;
  @State customAmount: string = '';
  @State count: number = 0;
  @State busy: boolean = false;
  @State statusText: string = '';

  aboutToAppear(): void {
    this.load();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async load(): Promise<void> {
    const ctx = this.ctx();
    await EntitlementService.settlePending(ctx);
    this.products = await EntitlementService.querySupportProducts(ctx);
    this.count = (await EntitlementService.state(ctx)).supportCount;
    if (!this.hasProduct(this.selectedSupportId) && this.products.length > 0) {
      this.selectedSupportId = this.products[0].productId;
    }
  }

  private hasProduct(productId: string): boolean {
    for (const product of this.products) {
      if (product.productId === productId) {
        return true;
      }
    }
    return false;
  }

  private productFor(productId: string): ProductInfo | null {
    for (const product of this.products) {
      if (product.productId === productId) {
        return product;
      }
    }
    return null;
  }

  private selectedPriceText(): string {
    const selected = this.productFor(this.selectedSupportId);
    return selected !== null ? selected.price : '当前档位待配置';
  }

  private selectTier(productId: string): void {
    this.customMode = false;
    this.selectedSupportId = productId;
    this.statusText = this.hasProduct(productId) ? '' : '该档位尚未在 AGC 配置，暂不可购买';
  }

  private selectCustom(): void {
    this.customMode = true;
    this.statusText = '';
  }

  private async donate(): Promise<void> {
    if (this.busy) {
      return;
    }
    if (this.customMode) {
      this.statusText = '自定义金额需要在 AGC 配置独立商品，当前支付平台不支持按输入金额直接下单';
      return;
    }
    if (!this.hasProduct(this.selectedSupportId)) {
      this.statusText = '该档位尚未在 AGC 配置，请选择已开通的档位';
      return;
    }
    this.busy = true;
    try {
      const ok = await EntitlementService.purchaseSupport(this.ctx(), this.selectedSupportId);
      this.statusText = ok ? '心意收到，谢谢你 🧋' : '';
      await this.load();
    } catch (e) {
      this.statusText = e instanceof Error ? e.message : '支付未完成，请稍后再试';
    } finally {
      this.busy = false;
    }
  }

  @Builder
  tierChip(productId: string, label: string) {
    Text(label)
      .fontSize(13)
      .fontColor(this.selectedSupportId === productId && !this.customMode
        ? Color.White : $r('sys.color.font_secondary'))
      .padding({ left: 15, right: 15, top: 8, bottom: 8 })
      .borderRadius(999)
      .backgroundColor(this.selectedSupportId === productId && !this.customMode ? BRAND : FILL_SOFT)
      .opacity(this.hasProduct(productId) ? 1 : 0.55)
      .onClick(() => this.selectTier(productId))
  }

  build() {
    NavDestination() {
      Column() {
        ToolBar({ title: '支持开发', pathStack: this.pathStack })

        Scroll() {
          Column({ space: 12 }) {
            Column({ space: 10 }) {
              Text('支持开发（多档位）')
                .fontSize(18)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('sys.color.font_primary'))
              Text('元服务是独立开发的作品：不塞广告，你的数据只存在你自己的设备与微软账号中。')
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
              Text('如果它帮你少忘了几件事，可以选择合适的支持档位；手头紧完全没关系，愿意使用就是最好的鼓励。')
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))

            Column({ space: 8 }) {
              Text('选择支持档位')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
              Row({ space: 8 }) {
                this.tierChip(EntitlementService.SKU_SUPPORT_3, '3 元')
                this.tierChip(EntitlementService.SKU_SUPPORT_8, '8 元')
                this.tierChip(EntitlementService.SKU_SUPPORT_10, '10 元')
              }
              .width('100%')
              Row({ space: 8 }) {
                this.tierChip(EntitlementService.SKU_SUPPORT_15, '15 元')
                this.tierChip(EntitlementService.SKU_SUPPORT_20, '20 元')
                Text('自定义')
                  .fontSize(13)
                  .fontColor(this.customMode ? Color.White : $r('sys.color.font_secondary'))
                  .padding({ left: 15, right: 15, top: 8, bottom: 8 })
                  .borderRadius(999)
                  .backgroundColor(this.customMode ? BRAND : FILL_SOFT)
                  .onClick(() => this.selectCustom())
              }
              .width('100%')
              if (this.customMode) {
                TextInput({ text: this.customAmount, placeholder: '输入金额（元）' })
                  .height(42)
                  .width('100%')
                  .backgroundColor(FILL_SOFT)
                  .onChange((value: string) => {
                    this.customAmount = value;
                  })
                Text('自定义金额需要在 AGC 配置对应商品后才能支付；当前不会按输入金额直接扣款。')
                  .fontSize(11)
                  .fontColor($r('sys.color.font_tertiary'))
                  .width('100%')
              }
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(14)
            .borderRadius(14)
            .backgroundColor(FILL_SOFT)

            Column({ space: 6 }) {
              Text('重要说明')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
              Text('打赏是自愿赠与，不增加、不解锁任何功能，也不影响元服务激活权益；它与「元服务激活」是两个独立商品、分别记账。')
                .fontSize(12)
                .fontColor(TEXT_WARNING)
                .width('100%')
            }
            .width('100%')
            .padding(14)
            .borderRadius(14)
            .backgroundColor(TINT_WARNING)

            if (this.customMode) {
              Button('自定义金额（待配置）')
                .width('100%')
                .height(46)
                .fontSize(16)
                .fontColor($r('sys.color.font_primary'))
                .backgroundColor(FILL_SOFT)
                .enabled(false)
                .attributeModifier(DISABLED_BTN_MODIFIER)
                .onClick(() => this.donate())
            } else {
              Button(this.busy ? '正在打开收银台…' : `支持 ${this.selectedPriceText()}`)
                .width('100%')
                .height(46)
                .fontSize(16)
                .backgroundColor(BRAND)
                .enabled(!this.busy && this.hasProduct(this.selectedSupportId))
                .attributeModifier(DISABLED_BTN_MODIFIER)
                .onClick(() => this.donate())
            }

            if (this.count > 0) {
              Text(`你已经支持过 ${this.count} 次，谢谢你 🧋`)
                .fontSize(13)
                .fontColor(TEXT_SUCCESS)
                .width('100%')
                .textAlign(TextAlign.Center)
            }

            if (this.statusText.length > 0) {
              Text(this.statusText)
                .fontSize(12)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
                .padding(12)
                .borderRadius(12)
                .backgroundColor(FILL_SOFT)
            }

            // 内购之外的第二种方式：扫码打赏（纯客户端能力，不涉及支付 SDK）
            DonationSection()
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 30 })
        }
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('sys.color.comp_background_primary'))
    }
    .hideTitleBar(true)
  }
}

/* ==================================================================
 * 升级完整 App
 * ================================================================== */

@Component
export struct UpgradePage {
  pathStack: NavPathStack = new NavPathStack();

  private static readonly ROWS: string[][] = [
    ['高级任务效率', '智能视图、进阶今日事、复杂搜索、批量编辑', '仅完整 App'],
    ['本地数据能力', '本地待办、本地清单、完整备份恢复与清缓存重置', '仅完整 App'],
    ['多设备体验', '本地多设备同步、可信设备管理、冲突可视化', '仅完整 App'],
    ['提醒与自动化', '软件提醒、持续提醒、多提醒时刻、通知中心', '仅完整 App'],
    ['完整桌面卡片', '多数据源卡片、四档外观、逐卡编辑与管理', '仅完整 App'],
    ['深度体验', '沉浸光感、复杂动效、握姿适配、每周回顾', '仅完整 App'],
    ['微软待办', '清单与任务、新增编辑完成删除、手动同步', '元服务可用'],
    ['我的一天 / 今日事', '轻量聚合工作台与任务集合页', '元服务可用'],
    ['回收站', '删除保留 30 天，可随时恢复或彻底删除', '元服务可用'],
    ['系统日历同步', '截止任务投影 + 日历改动回流（默认关闭，按需开启）', '元服务可用'],
    ['桌面卡片', '唯一一张我的一天卡片，不限条数（标准 / 半透明）', '元服务可用'],
    ['基础统计', '全部/待完成/已完成、完成率、按清单分布', '元服务可用'],
    ['导入导出', 'JSON 全量备份、加密交接包、前台文件导入', '元服务可用'],
    ['指南与更新日志', '使用指南、更新日志、多档位支持开发（1.0 免费）', '元服务可用']
  ];

  build() {
    NavDestination() {
      Column() {
        ToolBar({ title: '升级完整 App', pathStack: this.pathStack })

        Scroll() {
          Column({ space: 12 }) {
            Column({ space: 6 }) {
              Text('升级是体验升级，不是数据勒索')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
              Text('元服务的 Microsoft To Do 主数据始终可以通过重新登录恢复；导入导出只用于保留本地「我的一天」、日历映射与偏好设置。')
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
              Text('元服务 1.0 大版本持续免费，现在没有任何付费入口；一次性买断（原价 5 元 / 首发 3 元）将在 2.0 大版本上线后启用，2.0 不在近期上线。是否升级完整 App 完全自愿。')
                .fontSize(12)
                .fontColor($r('sys.color.font_tertiary'))
                .width('100%')
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))

            Text('能力对照')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.font_primary'))
              .width('100%')
              .padding({ left: 4 })

            Column({ space: 0 }) {
              ForEach(UpgradePage.ROWS, (row: string[], idx: number) => {
                Column({ space: 3 }) {
                  Row({ space: 8 }) {
                    Text(row[0])
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('sys.color.font_primary'))
                      .layoutWeight(1)
                    Text(row[2])
                      .fontSize(11)
                      .fontColor(row[2] === '仅完整 App' ? DANGER : SUCCESS)
                      .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                      .borderRadius(999)
                      .backgroundColor(row[2] === '仅完整 App' ? TINT_DANGER : TINT_SUCCESS)
                  }
                  .width('100%')
                  Text(row[1])
                    .fontSize(11)
                    .fontColor($r('sys.color.font_tertiary'))
                    .width('100%')
                }
                .alignItems(HorizontalAlign.Start)
                .width('100%')
                .padding({ top: 10, bottom: 10 })
                .borderRadius(10)
                .backgroundColor(idx % 2 === 0 ? FILL_ZEBRA : Color.Transparent)
              }, (row: string[]) => row[0])
            }
            .width('100%')
            .padding(12)
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))

            Column({ space: 8 }) {
              Text('如何迁移到完整 App')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
              Text('1. 在完整 App 中登录同一个微软账号，清单与任务会全量拉取，无需手工搬运；')
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
              Text('2. 如需保留「我的一天」标记与日历偏好，先在元服务导出加密交接包，再到完整 App 导入；')
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
              Text('3. 日历投影只能有一个所有者：请在元服务内执行「停止同步并清理投影」，再由完整 App 接管，避免重复日程；')
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
              Text('4. 元服务可以继续留着用；两个入口的微软数据通过云端一致，本地偏好各自独立。')
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
              Text('5. 回收站是本地记录：升级前如需保留回收站内容，可在回收站里逐条「恢复」后再迁移。')
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))

            Row({ space: 10 }) {
              Text('去处理日历投影交接')
                .fontSize(14)
                .fontColor(TEXT_BRAND)
                .onClick(() => this.pathStack.pushPathByName('calendarOwner', ''))
              Blank()
              Text('导出交接包')
                .fontSize(14)
                .fontColor(TEXT_BRAND)
                .onClick(() => this.pathStack.pushPathByName('export', ''))
            }
            .width('100%')
            .padding(14)
            .borderRadius(14)
            .backgroundColor(FILL_SOFT)
            .margin({ bottom: 30 })
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
        }
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('sys.color.comp_background_primary'))
    }
    .hideTitleBar(true)
  }
}

/* ==================================================================
 * 日历投影所有者（交接指引）
 * ================================================================== */

@Component
export struct CalendarOwnerPage {
  pathStack: NavPathStack = new NavPathStack();
  @State state: OwnerState = 'none';
  @State probe: OtherOwnerProbe = { appCalendarPresent: false, appEventCount: 0 };
  @State ownCount: number = 0;
  @State busy: boolean = false;
  @State confirmingPurge: boolean = false;
  @State statusText: string = '';

  aboutToAppear(): void {
    this.load();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async load(): Promise<void> {
    const ctx = this.ctx();
    this.state = await CalendarBridge.ownerState(ctx);
    this.probe = await CalendarBridge.probeOtherOwner(ctx);
    this.ownCount = await CalendarBridge.ownProjectionCount(ctx);
  }

  private stateLabel(): string {
    if (this.state === 'atomic') {
      return '元服务正在投影，请关闭待办中枢 App 投影开关';
    }
    if (this.state === 'app') {
      return '待办中枢 App 正在投影，请关闭元服务投影开关';
    }
    if (this.state === 'both') {
      return '检测到双端同时投影，请立即手动关闭其中一端';
    }
    return '当前未检测到投影';
  }

  /** 元服务不做独立的深浅色开关，一律跟随系统（与 SystemBarUtil 判定口径一致） */
  private isDark(): boolean {
    return SystemBarUtil.systemDark(this.ctx());
  }

  /**
   * 深浅色成对配色（浅色值 / 深色值）。状态文字与顶部告警卡一律走此函数：
   * 避免「深色底 + 浅色模式深色字」（如 #0A7A4E 落在深灰卡上）或
   * 「浅色底 + 深色模式白字」两种不可读组合。
   */
  private tone(light: string, dark: string): ResourceColor {
    return this.isDark() ? dark : light;
  }

  /** 本端（元服务）是否持有投影所有权：接管 / 交回同一个按钮的唯一判据 */
  private isOwner(): boolean {
    return this.state === 'atomic' || this.state === 'both';
  }

  private primaryLabel(): string {
    if (this.busy) {
      return '处理中…';
    }
    return this.isOwner() ? '交回所有权（保留日程）' : '接管日历投影';
  }

  private primaryBg(): ResourceColor {
    return this.isOwner() ? FILL_SOFT : BRAND;
  }

  private stateColor(): ResourceColor {
    if (this.state === 'both') {
      return this.tone('#C7000B', '#FF6B6B');
    }
    if (this.state === 'atomic') {
      return this.tone('#B35E12', '#FFB066');
    }
    if (this.state === 'app') {
      return this.tone('#0A7A4E', '#4ED8A0');
    }
    return this.tone('#0B6BD6', '#6CB0FF');
  }

  /**
   * 交回所有权：只交接写入权，已投影日程与映射全部保留，供另一端接力。
   * 必须同时关掉 cal_sync_on —— 同步引擎的闸门同时看「总开关」和「所有者标记」，
   * 只清标记会让「我的」页的同步开关显示开启、实际却不投影，状态自相矛盾。
   * 与 claim()（接管 + 打开开关）严格对称。
   */
  private async release(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const kept = await CalendarBridge.releaseOwnership(this.ctx());
      await CalendarBridge.setCalSyncEnabled(this.ctx(), false);
      this.statusText = `已交回投影所有权并停止本端投影：保留已投影的 ${kept} 条日程与映射，` +
        `内容不会消失；现在可以在完整 App 中启用日历同步接力投影。`;
      await this.load();
      AppStorage.setOrCreate('dataTick', (AppStorage.get<number>('dataTick') ?? 0) + 1);
    } catch (e) {
      this.statusText = `交回失败：${errMsg(e)}`;
    } finally {
      this.busy = false;
    }
  }

  /** 接管所有权：完整 App 已投影的内容原样保留，本端在其基础上接力 */
  private async claim(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      if (!CalendarBridge.hasCalendarPermission(this.ctx())) {
        const granted = await CalendarBridge.requestCalendarPermissions(this.ctx());
        if (!granted) {
          this.statusText = '未授予日历权限，无法接管投影';
          return;
        }
      }
      const others = await CalendarBridge.claimOwnership(this.ctx());
      await CalendarBridge.setCalSyncEnabled(this.ctx(), true);
      this.statusText = others > 0
        ? `已接管日历投影：完整 App 此前投影的 ${others} 条日程已保留，本端在其基础上接力投影。`
        : '已接管日历投影，下一次同步会写入日程。';
      await this.load();
      AppStorage.setOrCreate('dataTick', (AppStorage.get<number>('dataTick') ?? 0) + 1);
    } catch (e) {
      this.statusText = errMsg(e);
    } finally {
      this.busy = false;
    }
  }

  /** 唯一会真正删除日程的入口：用户显式二次确认后才清理本端投影 */
  private async purge(): Promise<void> {
    if (this.busy) {
      return;
    }
    if (!this.confirmingPurge) {
      this.confirmingPurge = true;
      this.statusText = '请再次点击“彻底清理本端投影”确认；该操作只删除元服务自己的日程。';
      return;
    }
    this.busy = true;
    try {
      const ctx = this.ctx();
      const n = await CalendarBridge.clearOwnProjection(ctx);
      await CalendarBridge.releaseOwnership(ctx);
      await CalendarBridge.setCalSyncEnabled(ctx, false);
      this.confirmingPurge = false;
      this.statusText = `已彻底清理本端投影 ${n} 条日程（微软任务不受影响）。` +
        `清理后本端重新接管才会再次投影。`;
      await this.load();
      AppStorage.setOrCreate('dataTick', (AppStorage.get<number>('dataTick') ?? 0) + 1);
    } catch (e) {
      this.statusText = `清理失败：${errMsg(e)}`;
    } finally {
      this.busy = false;
    }
  }

  build() {
    NavDestination() {
      Column() {
        ToolBar({ title: '日历投影所有者', pathStack: this.pathStack })

        Scroll() {
          Column({ space: 14 }) {
            // 与完整 App 统一的顶部告警：投影开关不会跨端自动切换。
            // 深色模式下改用不透明深红底 + 亮红标题，正文用成对浅色，保证清晰可读。
            Column({ space: 6 }) {
              Text('请先手动关闭另一端投影')
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.tone('#C7000B', '#FF6B6B'))
              Text('完整 App 与元服务不会自动切换投影开关。两个开关同时开启，会把同一批任务写入两份日历并造成重复日程。')
                .fontSize(13)
                .fontColor(this.tone('#182431', '#F6E3E4'))
                .lineHeight(20)
              Text('正确操作：先在当前正在投影的一端关闭同步，再回到另一端手动点击“接管日历投影”。')
                .fontSize(12)
                .fontColor(this.tone('#5E5D5D', '#DCBFC1'))
                .lineHeight(18)
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor(this.tone('#FFF0F0', '#4A2024'))

            Column({ space: 8 }) {
              Text('日历投影所有者')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
              Text(this.stateLabel())
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.stateColor())
                .lineHeight(24)
              Text('完整 App 使用「待办中枢」专属日历，元服务使用系统默认日历。所有权切换只交接写入权，不会自动删除已有日程。')
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .lineHeight(18)
                .width('100%')
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))

            Column({ space: 8 }) {
              Text(`待办中枢 App 已投影：${this.probe.appEventCount} 条`)
                .fontSize(14)
                .fontColor($r('sys.color.font_primary'))
              Text(`元服务已投影：${this.ownCount} 条`)
                .fontSize(14)
                .fontColor($r('sys.color.font_primary'))
              Text('交回所有权后，日程和任务的 eventId 映射都会保留；下次接管时会在同一批日程上继续更新，不会重复创建。')
                .fontSize(12)
                .fontColor($r('sys.color.font_tertiary'))
                .lineHeight(18)
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))

            // 接管 / 交回合并为同一个按钮（与完整 App 的单按钮交互一致）：
            // 按当前所有权状态切换文案与动作，置于「为什么需要所有者机制」上方。
            Button(this.primaryLabel())
              .width('100%')
              .height(46)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.isOwner() ? $r('sys.color.font_primary') : Color.White)
              .backgroundColor(this.primaryBg())
              .enabled(!this.busy)
              .attributeModifier(DISABLED_BTN_MODIFIER)
              .onClick(() => {
                if (this.isOwner()) {
                  this.release();
                } else {
                  this.claim();
                }
              })

            Column({ space: 8 }) {
              Text('为什么需要“所有者”机制')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
              Text('完整 App 与元服务是两个独立沙箱。如果两者同时把同一批微软任务投影到系统日历，就会出现重复日程，甚至互相回流形成循环。')
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .lineHeight(18)
                .width('100%')
              Text('因此同一台设备同一时刻只能有一个投影所有者。切换采用接力方式：只交接写入权，不删除已投影日程；另一端的内容会原样保留。')
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .lineHeight(18)
                .width('100%')
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))

            Column({ space: 8 }) {
              Text('危险操作')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.tone('#C7000B', '#FF6B6B'))
              Text('彻底清理只会删除元服务默认日历中带本端标记的事件，并清空本端任务映射；不会删除微软待办任务，也不会触碰完整 App 专属日历。')
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .lineHeight(18)
              Button(this.busy ? '清理中…' : (this.confirmingPurge ? '再次点击确认彻底清理' : '彻底清理本端投影'))
                .width('100%')
                .height(44)
                .fontColor(Color.White)
                .backgroundColor(DANGER)
                .enabled(!this.busy)
                .attributeModifier(DISABLED_BTN_MODIFIER)
                .onClick(() => this.purge())
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))

            if (this.statusText.length > 0) {
              Text(this.statusText)
                .fontSize(12)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
                .padding(12)
                .borderRadius(12)
                .backgroundColor(FILL_SOFT)
            }

            Text('说明：关闭同步或交回所有权都不会自动删除日程。需要删除时，请在本页明确执行“彻底清理本端投影”。微软待办数据是共同事实源，系统日历只是投影。')
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .lineHeight(17)
              .width('100%')
              .padding({ bottom: 30 })
          }
          .width('100%')
          // top: 12 —— 内容整体下移，首卡与顶栏拉开间距，不再贴住工具栏
          .padding({ left: 16, right: 16, top: 12 })
        }
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('sys.color.comp_background_primary'))
    }
    .hideTitleBar(true)
  }
}

/* ==================================================================
 * 云端同步日志
 * ================================================================== */

@Component
export struct SyncLogPage {
  pathStack: NavPathStack = new NavPathStack();
  @State logs: SyncLogRow[] = [];
  /** 沉浸式全屏下的顶部状态栏避让高度（px），说明见 components.PageTitle */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;
  /** 元服务胶囊占用的右侧宽度（vp），说明见 components.headerRightPad */
  @StorageProp('atomicBarRight') atomicBarRight: number = 0;

  /** 顶部内边距 = 返回按钮安全间距 14vp + 状态栏避让高度 */
  private topPad(): number {
    try {
      const status = this.getUIContext().px2vp(this.statusBarHeight);
      return status > 0 ? 14 + status : 14;
    } catch (e) {
      return 14;
    }
  }

  aboutToAppear(): void {
    this.load();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async load(): Promise<void> {
    this.logs = await StoreService.getLogs(this.ctx(), 200);
  }

  build() {
    NavDestination() {
      Column() {
        Row({ space: 10 }) {
          Text('‹')
            .fontSize(30)
            .fontColor(TEXT_BRAND)
            .width(40)
            .height(40)
            .textAlign(TextAlign.Center)
            .onClick(() => this.pathStack.pop())
          Text('云端同步日志')
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('sys.color.font_primary'))
          Blank()
          Text('清空')
            .fontSize(14)
            .fontColor(TEXT_DANGER)
            .onClick(async () => {
              await StoreService.clearLogs(this.ctx());
              await this.load();
            })
        }
        .width('100%')
        // right 为元服务胶囊让位，避免「清空」被胶囊压住
        .padding({ left: 12, right: headerRightPad(this.atomicBarRight), top: this.topPad(), bottom: 10 })
        .alignItems(VerticalAlign.Center)

        Scroll() {
          Column({ space: 6 }) {
            if (this.logs.length === 0) {
              EmptyHint({ text: '还没有同步日志', hint: '执行一次同步后这里会记录推送、冲突与回流情况' })
            } else {
              ForEach(this.logs, (row: SyncLogRow) => {
                Column({ space: 3 }) {
                  Row({ space: 8 }) {
                    Text(row.level === 'error' ? '错误' : '信息')
                      .fontSize(11)
                      .fontColor(row.level === 'error' ? DANGER : SUCCESS)
                    Text(TimeUtil.formatLogTime(row.ts))
                      .fontSize(11)
                      .fontColor($r('sys.color.font_tertiary'))
                    Blank()
                  }
                  .width('100%')
                  Text(row.message)
                    .fontSize(13)
                    .fontColor($r('sys.color.font_primary'))
                    .width('100%')
                }
                .alignItems(HorizontalAlign.Start)
                .width('100%')
                .padding(12)
                .borderRadius(12)
                .backgroundColor($r('sys.color.comp_background_list_card'))
              }, (row: SyncLogRow) => `log_${row.id}`)
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 30 })
        }
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('sys.color.comp_background_primary'))
    }
    .hideTitleBar(true)
  }
}

/* ==================================================================
 * 账户管理（微软账号）
 * ================================================================== */

@Component
export struct AccountPage {
  pathStack: NavPathStack = new NavPathStack();
  @StorageLink('loggedIn') loggedIn: boolean = false;
  @State userName: string = '';
  @State lastSyncText: string = '尚未同步';
  @State busy: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async load(): Promise<void> {
    const ctx = this.ctx();
    this.userName = await StoreService.getMeta(ctx, 'userName');
    const ts = await StoreService.getMeta(ctx, 'lastSyncTime');
    this.lastSyncText = ts.length > 0 ? TimeUtil.formatLogTime(Number(ts)) : '尚未同步';
  }

  /**
   * 重新授权：走设备代码流登录页。
   * 设备码的申请与轮询都在登录页内完成，这里只负责导航，避免本页长时间持有 busy 态。
   */
  private reauth(): void {
    if (this.busy) {
      return;
    }
    this.pathStack.pushPathByName('msDeviceLogin', '');
  }

  private async sync(): Promise<void> {
    try {
      const r = await SyncEngine.syncAll(this.ctx(), '手动');
      this.getUIContext().getPromptAction().showToast({
        message: `同步完成：推送 ${r.pushed} · 回流 ${r.calendarChanged}`, duration: 2000
      });
      await this.load();
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: errMsg(e), duration: 3000 });
    }
  }

  private async logout(): Promise<void> {
    await MsAuthService.logout();
    AppStorage.setOrCreate('loggedIn', false);
  }

  build() {
    NavDestination() {
      Column() {
        ToolBar({ title: '账户管理', pathStack: this.pathStack })

        Scroll() {
          Column({ space: 12 }) {
            Column({ space: 8 }) {
              Text(this.userName.length > 0 ? this.userName : '微软账号')
                .fontSize(18)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('sys.color.font_primary'))
              Text(`最近同步：${this.lastSyncText}`)
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
            }
            .width('100%')
            .padding(18)
            .alignItems(HorizontalAlign.Center)
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))

            Column() {
              SettingRow({ label: '立即同步', value: '拉取并推送微软待办', onTap: () => this.sync() })
              Divider().color(FILL_SOFT)
              SettingRow({ label: '重新授权微软账号', value: '刷新权限或更换账号', onTap: () => this.reauth() })
              Divider().color(FILL_SOFT)
              SettingRow({ label: '云端同步日志', arrow: true, onTap: () => this.pathStack.pushPathByName('syncLog', '') })
              Divider().color(FILL_SOFT)
              SettingRow({ label: '退出微软账号', danger: true, arrow: false, onTap: () => this.logout() })
            }
            .width('100%')
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))
            .clip(true)

            Text('元服务与完整 App 各自保存微软登录会话：即使同一台设备共装，也需要分别授权一次；交接包不携带登录令牌。')
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .width('100%')
              .padding({ bottom: 30 })
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
        }
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('sys.color.comp_background_primary'))
    }
    .hideTitleBar(true)
  }
}
