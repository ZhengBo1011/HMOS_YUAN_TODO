/**
 * 待办中枢元服务 · V1.1.0 Today / Tomorrow 唯一分类器
 *
 * 从完整 App（HMOS_todo）迁移而来，**规则与 App 完全一致**，避免两端「今日事」口径分裂：
 * 今日未完成 = start 落在当日 或 due 落在当日 或 reminder 落在当日 或 区间覆盖当日，
 * 再按开关并入「已逾期」「我的一天」「聚合明日事」「聚合未设置时间任务」。
 *
 * 与旧版 StoreService.getTodayTasks() 的差异（本次修正的核心）：
 * 旧实现只判断 `dueMs <= todayEnd`，会漏掉「只有开始日期/提醒落在今天」的任务，
 * 也会把「截止在明天但开始在今天」的任务排除，且无法表达明日/无时间两个聚合维度。
 *
 * 两个聚合开关（agg_tomorrow / agg_no_time）只影响 `today` 这一路输出；
 * `tomorrow` / `noTime` 两个桶始终是完整分类结果，供页面另作统计展示。
 */
import { TodoTaskRow } from '../model/TodoModels';
import { TimeUtil } from './TimeUtil';

/** Today/Tomorrow 聚合开关（对应设置里「聚合明日事」「聚合未设置时间任务」） */
export interface TaskDateAggregateOptions {
  /** 并入已逾期任务（默认开，与 App 一致） */
  includeOverdue: boolean;
  /** 并入「我的一天」（默认开，与 App 一致） */
  includeMyDay: boolean;
  /** 并入明日任务（用户开关 agg_tomorrow，默认关） */
  includeTomorrow: boolean;
  /** 并入未设置时间的任务（用户开关 agg_no_time，默认关） */
  includeNoTime: boolean;
}

/** 统一分类结果 */
export interface TaskDateAggregate {
  /** 今日聚合（受两个开关影响）；已按开关并入逾期 / 我的一天 / 明日 / 无时间 */
  today: TodoTaskRow[];
  /** 明日分类结果（不受开关影响，恒为完整命中列表） */
  tomorrow: TodoTaskRow[];
  /** 未设置时间任务的完整分类结果（不受开关影响） */
  noTime: TodoTaskRow[];
  /** 今日范围内已完成的（按 completedAt 自然日判定） */
  doneToday: TodoTaskRow[];
}

export class TaskDateClassifier {
  /** 一天的毫秒数（dayStart 用 Y/M/D 重建，此处只做同日加减） */
  private static readonly DAY_MS: number = 86400000;

  /** 某任务的「开始日期」取值：旧数据无 startMs 时兜底 0 */
  private static startOf(t: TodoTaskRow): number {
    return t.startMs !== undefined ? t.startMs : 0;
  }

  /** 某任务是否命中指定自然日（已完成任务不参与未完成聚合） */
  static matchesDay(t: TodoTaskRow, dayMs: number): boolean {
    if (t.status === 'completed' || dayMs <= 0) {
      return false;
    }
    const start = TaskDateClassifier.startOf(t);
    if (start > 0 && TimeUtil.dayStart(start) === dayMs) {
      return true;
    }
    if (t.dueMs > 0 && TimeUtil.dayStart(t.dueMs) === dayMs) {
      return true;
    }
    if (t.remindMs > 0 && TimeUtil.dayStart(t.remindMs) === dayMs) {
      return true;
    }
    if (start > 0 && t.dueMs > start) {
      return dayMs > TimeUtil.dayStart(start) && dayMs < TimeUtil.dayStart(t.dueMs);
    }
    return false;
  }

  static isToday(t: TodoTaskRow, now: number): boolean {
    return TaskDateClassifier.matchesDay(t, TimeUtil.dayStart(now));
  }

  static isTomorrow(t: TodoTaskRow, now: number): boolean {
    return TaskDateClassifier.matchesDay(t, TimeUtil.dayStart(now) + TaskDateClassifier.DAY_MS);
  }

  /** 逾期：有效截止（优先截止，缺省回退开始）早于目标自然日零点，仅未完成任务 */
  static isOverdue(t: TodoTaskRow, dayMs: number): boolean {
    if (t.status === 'completed' || dayMs <= 0) {
      return false;
    }
    let effective = t.dueMs;
    if (effective <= 0) {
      effective = TaskDateClassifier.startOf(t);
    }
    return effective > 0 && effective < dayMs;
  }

  /** 无时间任务：截止、开始、提醒三项都未设置 */
  static hasNoTime(t: TodoTaskRow): boolean {
    return t.dueMs <= 0 && TaskDateClassifier.startOf(t) <= 0 && t.remindMs <= 0;
  }

  /** 「今日完成」只看 completedAt 自然日，绝不拿 status=completed 代替 */
  static isCompletedOn(t: TodoTaskRow, dayMs: number): boolean {
    if (t.status !== 'completed' || t.completedAt <= 0 || dayMs <= 0) {
      return false;
    }
    return t.completedAt >= dayMs && t.completedAt < dayMs + TaskDateClassifier.DAY_MS;
  }

  /** 统一聚合入口；all 传入的那份数组不会被修改 */
  static aggregate(all: TodoTaskRow[], now: number,
    options: TaskDateAggregateOptions): TaskDateAggregate {
    const todayMs = TimeUtil.dayStart(now);
    const tomorrowMs = todayMs + TaskDateClassifier.DAY_MS;
    const today: TodoTaskRow[] = [];
    const tomorrow: TodoTaskRow[] = [];
    const noTime: TodoTaskRow[] = [];
    const doneToday: TodoTaskRow[] = [];
    for (const t of all) {
      if ((t.deletedAt !== undefined ? t.deletedAt : 0) !== 0) {
        continue;
      }
      if (t.status === 'completed') {
        if (TaskDateClassifier.isCompletedOn(t, todayMs)) {
          doneToday.push(t);
        }
        continue;
      }
      const timedToday = TaskDateClassifier.matchesDay(t, todayMs);
      const overdue = options.includeOverdue && TaskDateClassifier.isOverdue(t, todayMs);
      const myDay = options.includeMyDay && t.myDay === 1;
      const noTimeTask = TaskDateClassifier.hasNoTime(t);
      if (noTimeTask) {
        noTime.push(t);
      }
      if (timedToday || overdue || myDay || (options.includeNoTime && noTimeTask)) {
        today.push(t);
      }
      if (options.includeTomorrow && TaskDateClassifier.matchesDay(t, tomorrowMs)) {
        tomorrow.push(t);
      }
    }
    // 明日桶恒为完整命中列表（供展示/计数），不受开关影响；
    // 若开关打开，这里再并入今日聚合 —— 区间型任务可能同时跨两天，按 id 去重。
    const tomorrowBucket: TodoTaskRow[] = [];
    for (const t of tomorrow) {
      if (!TaskDateClassifier.containsId(today, t.id)) {
        tomorrowBucket.push(t);
      }
    }
    const todayFinal: TodoTaskRow[] = today.slice();
    if (options.includeTomorrow) {
      for (const t of tomorrowBucket) {
        todayFinal.push(t);
      }
    }
    if (options.includeNoTime) {
      for (const t of noTime) {
        if (!TaskDateClassifier.containsId(todayFinal, t.id)) {
          todayFinal.push(t);
        }
      }
    }
    return {
      today: todayFinal,
      tomorrow: tomorrowBucket,
      noTime: noTime,
      doneToday: doneToday
    };
  }

  private static containsId(list: TodoTaskRow[], id: string): boolean {
    for (const t of list) {
      if (t.id === id) {
        return true;
      }
    }
    return false;
  }
}
