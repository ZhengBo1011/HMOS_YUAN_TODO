import { formBindingData, FormExtensionAbility, formInfo } from '@kit.FormKit';
import { common, Want } from '@kit.AbilityKit';
import { commonEventManager, BusinessError } from '@kit.BasicServicesKit';
import { StoreService } from '../core/StoreService';
import { WidgetService } from '../core/WidgetService';
import { CalendarBridge } from '../core/CalendarBridge';

/** 卡片勾选后通知运行中的元服务刷新页面统计 */
const EVT_DATA_CHANGED = 'todohub_atomic_widget_changed';

/**
 * 「我的一天」桌面卡片提供方（元服务唯一卡片）。
 *
 * 与完整 App 的差异（转化方案 2.1 / 6）：
 * - 只有一张卡、一种卡片类型，没有逐卡配置（无 formEdit 扩展、无 per-form 数据源）；
 * - 不做背板透明的系统反色推荐（textColor），不挂毛玻璃材质；
 * - 卡内动作只有「完成任务」与「打开元服务」两个，与卡片渲染文件一一对应。
 *
 * 生命周期：onAddForm 同步返回占位数据 → 后台补真实数据；onUpdateForm 由系统
 * 周期（form_config.updateDuration）或数据变更触发；onRemoveForm 注销实例。
 */
export default class EntryFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const formId = String(want.parameters?.[formInfo.FormParam.IDENTITY_KEY] ?? '');
    const cap = WidgetService.dimCap(want.parameters?.[formInfo.FormParam.DIMENSION_KEY]);
    // 占位数据必须同步给出：规格决定紧凑布局，外观取用户当前设置（同步读 meta）
    const small = WidgetService.isSmall(cap);
    const mode = WidgetService.cardModeSync(this.context);
    if (formId.length > 0) {
      EntryFormAbility.registerAndPush(this.context, formId, cap);
    } else {
      EntryFormAbility.pushQuiet(this.context);
    }
    // onAddForm 必须同步返回：先用占位数据撑住卡片，真实数据由随后的 pushAll 覆盖
    return formBindingData.createFormBindingData(WidgetService.placeholderData(small, mode));
  }

  onUpdateForm(formId: string, wantParams?: Record<string, Object>): void {
    EntryFormAbility.pushQuiet(this.context);
  }

  onRemoveForm(formId: string): void {
    WidgetService.removeForm(this.context, formId).catch(() => {
    });
  }

  onFormEvent(formId: string, message: string): void {
    EntryFormAbility.handleToggle(this.context, message);
  }

  /**
   * 卡片勾选：切换完成状态；完成时按设置清理系统日历日程。
   * 元服务只做本地改状态 + 排队推送，不在这里直连微软（等用户打开元服务后同步）。
   */
  private static async handleToggle(ctx: common.Context, message: string): Promise<void> {
    try {
      // message 为 postCardAction params 的 JSON 串；兼容 {taskId} 与 {params:{taskId}} 两种形态
      const parsed = JSON.parse(message) as Record<string, Object>;
      let rawId: Object | undefined = parsed['taskId'];
      if (rawId === undefined || rawId === null) {
        const inner = parsed['params'] as Record<string, Object> | undefined;
        if (inner !== undefined && inner !== null) {
          rawId = inner['taskId'];
        }
      }
      const taskId = rawId === undefined || rawId === null ? '' : String(rawId);
      if (taskId.length === 0) {
        return;
      }
      const row = await StoreService.getTaskRow(ctx, taskId);
      if (row === null) {
        return;
      }
      const completing = row.status !== 'completed';
      await StoreService.editLocalTask(ctx, taskId,
        { status: completing ? 'completed' : 'notStarted' });
      if (completing) {
        // 受「完成后保留日程」设置与日历总开关约束
        await CalendarBridge.removeTaskEvent(ctx, taskId, true);
      }
      await StoreService.addLog(ctx, 'info',
        `桌面卡片${completing ? '勾选完成' : '取消完成'}任务「${row.title}」`);
      // 强制落盘：卡片进程生命周期极短，StoreService 的去抖落盘（setTimeout 0）
      // 可能在进程挂起前来不及触发，导致界面已更新但改动丢失。
      await StoreService.flushNow(ctx);
      await WidgetService.pushAll(ctx);
      // 通知运行中的元服务刷新页面统计（失败可忽略）
      commonEventManager.publish(EVT_DATA_CHANGED, () => {
      });
    } catch (e) {
      const err = e as BusinessError;
      console.error(`atomic widget toggle failed: ${err.code} ${err.message}`);
    }
  }

  /**
   * 加卡后的首推（带短延时重试）。
   *
   * ⚠️ 只推一次不够：`onAddForm` 返回时卡片实例往往还没在桌面宿主侧就绪，
   * 此刻 `updateForm` 会失败（16500050/16500060/16501000 都是瞬时错误），
   * 卡片就停在 onAddForm 的占位数据上（空态「今天没有安排」）。这正是
   * 「大卡片添加到桌面后不显示我的一天待办」的现场 —— 2*4 是大卡片，也是
   * form_config 的 defaultDimension，从卡片列表添加时首选它，最容易撞上。
   *
   * 故注册后按 0 / 700 / 2500ms 推三次；`WidgetService.pushAll` 内部对连续
   * 失败多次的卡片才做注册表清理，因此这里的重试不会把卡片误删。
   * 全程失败也没关系：`onUpdateForm`（含 30 分钟周期刷新）会继续补。
   */
  private static async registerAndPush(ctx: common.Context, formId: string, cap: number): Promise<void> {
    try {
      await WidgetService.registerForm(ctx, formId, cap);
    } catch (e) {
      // 注册失败仍继续推送：注册表可能已含该 id
    }
    const delays: number[] = [0, 700, 2500];
    for (const d of delays) {
      if (d > 0) {
        await EntryFormAbility.delay(d);
      }
      await WidgetService.pushAll(ctx).catch(() => {
      });
    }
  }

  /** setTimeout 包装：短延时重试，同时让卡片进程在这几百毫秒内保持存活 */
  private static delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }

  private static pushQuiet(ctx: common.Context): void {
    WidgetService.pushAll(ctx).catch(() => {
    });
  }
}
