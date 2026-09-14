import { formBindingData, formProvider } from '@kit.FormKit';
import { common } from '@kit.AbilityKit';
import { StoreService } from './StoreService';
import { TodoTaskRow } from '../model/TodoModels';
import { TimeUtil } from '../util/TimeUtil';

/** 卡片任务条目（与 MyDayCard.ets 内的字段定义保持一致） */
export interface WidgetTaskItem {
  id: string;
  title: string;
  done: boolean;
  pending: boolean;
}

const META_IDS = 'widget_ids';
const META_CAP_PREFIX = 'widget_cap_';
/** 唯一卡片的外观档位：'solid' 标准 / 'translucent' 半透明 */
const META_CARD_MODE = 'card_mode';

/**
 * 卡片条数的**防御性**硬上限。
 *
 * V1.0.0 起卡片不再按规格限制展示条数（2*2 也把「我的一天」全部渲染出来，
 * 列表可滚动），该值只是防止极端数据把卡片进程内存与 updateForm 载荷撑爆，
 * 正常用量远达不到。
 */
export const CARD_HARD_CAP = 100;

/**
 * 同一卡片连续推送失败达到该次数，才认定实例已不存在并从注册表移除。
 *
 * ⚠️ 不能用「失败一次就移除」：`onAddForm` 返回时卡片实例往往还没在桌面宿主侧
 * 就绪，此时 `updateForm` 会失败（16500050/16500060/16501000 均为瞬时错误）。
 * 早期实现失败即 `removeForm`，等于把刚添加的卡片从注册表里删掉 —— 之后
 * `onUpdateForm`（含 30 分钟周期刷新）遍历注册表已为空，卡片永远停在
 * onAddForm 的占位数据上（空态「今天没有安排」），这就是「大卡片添加到桌面后
 * 不显示我的一天待办」的根因。改为累计失败才清理，兼顾自愈与容错。
 */
const FAIL_STREAK_TO_PRUNE = 3;

/** 卡片外观档位（元服务只保留两档，转化方案 6 卡片固定规则） */
export type CardMode = 'solid' | 'translucent';

/**
 * 唯一「我的一天」卡片数据服务。
 *
 * 收敛口径（转化方案 2.1 / 6 / 7）：
 * - 只声明 MyDayCard 一张卡，无 ListCard、标签卡片、智能视图卡片；
 * - 只保留「标准」「半透明」两档外观，无毛玻璃/透明、无逐卡配置、无 formEdit；
 * - 数据源恒为「我的一天」，卡内动作只有完成任务与打开元服务；
 * - **不限展示条数**（仅 CARD_HARD_CAP 防御），列表在卡片内可滚动；
 * - 更新走变更合并 + 去抖（pushAll 由数据变化钩子与卡片周期刷新触发），避免高频 updateForm。
 */
export class WidgetService {
  /** 每张卡片的连续推送失败次数（进程内），见 FAIL_STREAK_TO_PRUNE */
  private static failStreak: Map<string, number> = new Map<string, number>();

  static async getFormIds(ctx: common.Context): Promise<string[]> {
    const raw = await StoreService.getMeta(ctx, META_IDS);
    if (raw.length === 0) {
      return [];
    }
    try {
      const parsed = JSON.parse(raw) as string[];
      return Array.isArray(parsed) ? parsed : [];
    } catch (e) {
      return [];
    }
  }

  private static async setFormIds(ctx: common.Context, ids: string[]): Promise<void> {
    await StoreService.setMeta(ctx, META_IDS, JSON.stringify(ids));
  }

  static async registerForm(ctx: common.Context, formId: string, cap: number): Promise<void> {
    const ids = await WidgetService.getFormIds(ctx);
    if (ids.indexOf(formId) < 0) {
      ids.push(formId);
      await WidgetService.setFormIds(ctx, ids);
    }
    await StoreService.setMeta(ctx, `${META_CAP_PREFIX}${formId}`, String(cap));
    WidgetService.failStreak.delete(formId);
  }

  static async removeForm(ctx: common.Context, formId: string): Promise<void> {
    const ids = await WidgetService.getFormIds(ctx);
    const next: string[] = [];
    for (const id of ids) {
      if (id !== formId) {
        next.push(id);
      }
    }
    await WidgetService.setFormIds(ctx, next);
    WidgetService.failStreak.delete(formId);
  }

  /** 卡片外观（标准 / 半透明） */
  static async getCardMode(ctx: common.Context): Promise<CardMode> {
    const mode = await StoreService.getMeta(ctx, META_CARD_MODE);
    return mode === 'translucent' ? 'translucent' : 'solid';
  }

  static async setCardMode(ctx: common.Context, mode: CardMode): Promise<void> {
    await StoreService.setMeta(ctx, META_CARD_MODE, mode);
  }

  /**
   * 同步读卡片外观。
   *
   * `onAddForm` 必须**同步**返回占位数据，而占位数据里的底色必须是用户当前选的
   * 那一档 —— 早期实现硬编码 'solid'，于是「设置里选了半透明，新加的卡片却是
   * 标准底色」，用户看到的就是「半透明没生效」。此接口走 preferences 同步读，
   * 只在卡片进程的 onAddForm 里用。
   */
  static cardModeSync(ctx: common.Context): CardMode {
    return StoreService.getMetaSync(ctx, META_CARD_MODE) === 'translucent' ? 'translucent' : 'solid';
  }

  /**
   * 按卡片规格换算**尺寸档位**：2*2 → 3（小卡紧凑布局），2*4 → 6（大卡），其余 5。
   *
   * V1.0.0 起该值不再代表可展示条数（条数不设限），只用于判断是否走紧凑布局。
   * 入参是 `ohos.extra.param.key.form_dimension`：既可能是 FormDimension 枚举
   * （2*2=2、2*4=3），也可能是形如 '2*4' 的字符串，两种都要认。
   */
  static dimCap(dim: Object | undefined): number {
    const n = Number(dim);
    if (`${dim ?? ''}`.length > 0 && !Number.isNaN(n)) {
      if (n === 2) {
        return 3;
      }
      if (n === 3) {
        return 6;
      }
      if (n === 1 || n === 6) {
        return 2;
      }
      return 5;
    }
    const s = String(dim ?? '');
    if (s.indexOf('2*2') >= 0) {
      return 3;
    }
    if (s.indexOf('2*4') >= 0) {
      return 6;
    }
    return 5;
  }

  /** 是否小卡（紧凑布局：更小的行距、不显示底部统计行） */
  static isSmall(cap: number): boolean {
    return cap <= 3;
  }

  /**
   * 组装卡片绑定数据（我的一天，未完成优先）。
   *
   * 不限条数：`getMyDayTasks` 有多少条就下发多少条，仅受 CARD_HARD_CAP 防御；
   * `small` 由卡片规格给出（见 dimCap/isSmall），不再与条数挂钩。
   */
  static async buildData(ctx: common.Context, small: boolean,
    mode: CardMode): Promise<Record<string, Object>> {
    const rows: TodoTaskRow[] = await StoreService.getMyDayTasks(ctx);
    const items: WidgetTaskItem[] = [];
    for (const t of rows) {
      if (items.length >= CARD_HARD_CAP) {
        break;
      }
      items.push({ id: t.id, title: t.title, done: false, pending: t.pendingOp !== '' });
    }
    const doneToday = await StoreService.getMyDayDoneToday(ctx);
    const data: Record<string, Object> = {
      'title': '我的一天',
      'tasks': items,
      'date': TimeUtil.formatDate(Date.now()),
      'bg': mode,
      'small': small,
      'empty': rows.length === 0,
      'total': rows.length,
      'shown': items.length,
      'doneToday': doneToday
    };
    return data;
  }

  /** onAddForm 同步返回的占位数据（真实数据随后由 pushAll 覆盖） */
  static placeholderData(small: boolean, mode: CardMode): Record<string, Object> {
    const items: WidgetTaskItem[] = [];
    const data: Record<string, Object> = {
      'title': '我的一天',
      'tasks': items,
      'date': TimeUtil.formatDate(Date.now()),
      'bg': mode,
      'small': small,
      'empty': true,
      'total': 0,
      'shown': 0,
      'doneToday': 0
    };
    return data;
  }

  /** 推送所有已注册卡片（元服务只有一种卡片类型） */
  static async pushAll(ctx: common.Context): Promise<void> {
    const ids = await WidgetService.getFormIds(ctx);
    if (ids.length === 0) {
      return;
    }
    const mode = await WidgetService.getCardMode(ctx);
    const dead: string[] = [];
    for (const id of ids) {
      const capRaw = await StoreService.getMeta(ctx, `${META_CAP_PREFIX}${id}`);
      const tier = capRaw.length > 0 && Number(capRaw) >= 1 ? Number(capRaw) : 6;
      try {
        const data = await WidgetService.buildData(ctx, WidgetService.isSmall(tier), mode);
        await formProvider.updateForm(id, formBindingData.createFormBindingData(data));
        WidgetService.failStreak.delete(id);
      } catch (e) {
        // 单卡失败不中断其他卡片；连续失败多次才认定实例已移除（见 FAIL_STREAK_TO_PRUNE）
        const streak = (WidgetService.failStreak.get(id) ?? 0) + 1;
        WidgetService.failStreak.set(id, streak);
        if (streak >= FAIL_STREAK_TO_PRUNE) {
          dead.push(id);
        }
      }
    }
    for (const id of dead) {
      await WidgetService.removeForm(ctx, id).catch(() => {
      });
    }
  }
}
