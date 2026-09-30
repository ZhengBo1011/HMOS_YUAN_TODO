/**
 * 待办中枢元服务 · 领域模型（共享内核 `todo-domain` 的元服务视图）
 *
 * 与完整 App 的口径差异（对应转化方案 2.1 / 2.2 功能边界）：
 * - 保留：微软清单/任务、截止与截止时刻、重复、步骤、备注、优先级、日历投影字段、
 *   我的一天本地标记、完成时刻、同步队列状态、回收站软删标记（V1.0.0 补齐）；
 * - 剔除：待办属性 tagId、星标 starred、完全本地清单 isLocal、
 *   附加提醒 remindExtra、持续提醒 persistMin、智能视图与每周回顾数据结构。
 *
 * 微软云端字段口径与 App 完全一致，因此两个入口的 Graph 往返结果可互认。
 */

/** Microsoft Graph todoTaskList 原始 DTO */
export interface MsTodoList {
  id: string;
  displayName: string;
  wellKnownListName?: string;
}

/** Microsoft Graph dateTimeTimeZone 复合类型 */
export interface DateTimeTimeZone {
  dateTime: string;
  timeZone: string;
}

/** 任务步骤（Graph checklistItem 的本地形态，序列化存 steps 列） */
export interface TaskStep {
  name: string;
  checked: boolean;
}

/** Microsoft Graph todoTask 原始 DTO（本地关心的字段） */
export interface MsTask {
  id: string;
  title: string;
  status: string;
  importance?: string;
  dueDateTime?: DateTimeTimeZone;
  /** 提醒时刻（reminderDateTime，含时分秒）：元服务只做透传保真，不做本机软件提醒 */
  reminderDateTime?: DateTimeTimeZone;
  isReminderOn?: boolean;
  lastModifiedDateTime?: string;
  /** @odata.etag，乐观并发与回声抑制用 */
  etag?: string;
  /** 备注（body.content，纯文本） */
  bodyContent?: string;
  /** 截止时刻（当日分钟数 0..1439；-1/缺省=日期级截止） */
  dueMin?: number;
  recurType?: string;
  recurInterval?: number;
  recurDays?: string[];
  /** recurrence.range.type：noEnd | numbered | endDate（V1.1.1 起参与重复规则往返） */
  recurRangeType?: string;
  /** recurrence.range.numberOfOccurrences：微软口径为「剩余期数」 */
  recurCount?: number;
  /** recurrence.range.endDate（yyyy-MM-dd；noEnd 时微软给 0001-01-01 占位） */
  recurUntil?: string;
  /** recurrence.range.startDate（yyyy-MM-dd，系列锚点；暂只作诊断留痕） */
  recurStartDate?: string;
  steps?: TaskStep[];
}

/** 本地化的清单行（带统计） */
export interface TodoListRow {
  id: string;
  displayName: string;
  /** 微软侧知名清单名：'default' 即默认「任务」清单 */
  wellKnown: string;
  /** 未完成任务数 */
  activeCount: number;
  /** 未来 3 天内截止的未完成任务数 */
  dueSoonCount: number;
}

/** 待推送的本地操作类型 */
export const OP_NONE = '';
export const OP_CREATE = 'create';
export const OP_UPDATE = 'update';
export const OP_DELETE = 'delete';

/** 本地编辑补丁：未给出的字段不动。
 *  参与微软同步的字段会打待推送队列；calOn/myDay 为本地字段（不进队列）。 */
export interface LocalTaskPatch {
  title?: string;
  status?: string;
  dueMs?: number;
  notes?: string;
  steps?: TaskStep[];
  recur?: string;
  /** 优先级：'low' | 'normal' | 'high'（参与微软同步） */
  importance?: string;
  /** 截止时刻（当日分钟数 0..1439；-1=全天无具体时刻） */
  dueMin?: number;
  /** 提醒触发时刻（UTC 毫秒；0=无提醒）——由微软字段透传，元服务不提供本机提醒设置入口 */
  remindMs?: number;
  /** 是否写入系统日历（本地） */
  calOn?: boolean;
  /** 是否加入「我的一天」（本地） */
  myDay?: boolean;
}

/** 新建/编辑任务的表单（元服务轻量口径） */
export interface TaskDraft {
  title: string;
  dueMs: number;
  recur: string;
  notes: string;
  steps: TaskStep[];
  /** 是否投影到系统日历 */
  calOn: boolean;
  /** 是否加入我的一天 */
  myDay: boolean;
  /** 优先级：0=低 1=中 2=高（映射 Graph importance） */
  priority: number;
  /** 截止时刻（当日分钟数 0..1439；-1=全天无具体时刻） */
  dueMin: number;
  /**
   * 提醒触发时刻（UTC 毫秒；0=不提醒）。
   *
   * V1.1.0 补上：此前 TaskDraft 没有该字段，本地新建的任务提醒恒为 0，
   * 编辑弹窗也读不到提醒（只能由 Graph 回声回填）。表单里的「提醒」开关与提前量
   * 在弹窗内就折算成这一刻，调用方无需理解规则。
   */
  remindMs: number;
}

export function emptyDraft(): TaskDraft {
  const steps: TaskStep[] = [];
  const draft: TaskDraft = {
    title: '', dueMs: 0, recur: '', notes: '',
    steps: steps, calOn: true, myDay: false,
    priority: 1, dueMin: -1, remindMs: 0
  };
  return draft;
}

/** 优先级(0=低 1=中 2=高) ↔ Graph importance(low/normal/high) 映射；三档一一对应，往返无损 */
export function importanceFromPriority(p: number): string {
  if (p === 2) {
    return 'high';
  }
  if (p === 0) {
    return 'low';
  }
  return 'normal';
}

export function priorityFromImportance(imp: string): number {
  if (imp === 'high') {
    return 2;
  }
  if (imp === 'low') {
    return 0;
  }
  return 1;
}

/** 本地化的任务行（含同步队列状态与系统日历映射） */
export interface TodoTaskRow {
  id: string;
  listId: string;
  listName: string;
  title: string;
  status: string;
  importance: string;
  /** 截止日期当日零点的本地毫秒时间戳；0 表示无截止日期 */
  dueMs: number;
  /** 截止时刻（当日分钟数 0..1439；-1=全天无具体时刻） */
  dueMin: number;
  /**
   * 开始日期当日零点的本地毫秒时间戳；0 = 未设置。
   *
   * V1.1.0 新增：完整版 TaskDateClassifier 用 start 参与「今天/明天/无时间」归属，
   * 旧数据没有该字段，装载时兜底为 0（见 StoreService.loadInternal）。
   */
  startMs: number;
  /** 开始时刻（当日分钟数 0..1439；-1=全天未设置）。旧数据兜底 -1 */
  startMin: number;
  /**
   * 因「删除清单」而进入回收站时所记的原 listId；'' 表示这不是清单删除的连带行。
   *
   * V1.1.0 新增：恢复清单时按此整批搬回；这类任务**禁止单独恢复**，
   * 因此不出现在任务回收站的恢复列表里（见 StoreService.trashTaskIdsOf）。
   */
  trashListId: string;
  lastModified: string;
  /** 对应系统日历事件 id；0 表示尚未写入 */
  eventId: number;
  /** 上次与 Graph 交换时的 @odata.etag */
  etag: string;
  /** 待推送操作：'' | create | update | delete */
  pendingOp: string;
  /** 本地最后一次编辑时间（毫秒），冲突时做 LWW */
  localEditedAt: number;
  /** 本机侧创建时间（毫秒） */
  createdAt: number;
  /** 最近一次成功写入系统日历的标题（日历回流 diff 基准） */
  projTitle: string;
  /** 最近一次成功写入系统日历的截止日（本地零点毫秒） */
  projDueMs: number;
  /** 用户在系统日历删除了对应日程 → 不再落日历；本地改期后自动恢复 */
  calHidden: number;
  notes: string;
  /** 步骤 JSON（[{name,checked}]） */
  steps: string;
  /**
   * 重复规则：'' | key[:interval][w:周几][#cN|#uyyyyMMdd]（V1.1.1 起带周几集合与结束条件，
   * 如 weekly:2w:1,3#c10；旧数据 '' | key | key:interval 仍可读）。
   */
  recur: string;
  /**
   * 当前规则下已完成的期数（V1.1.1 系列推进用）。#c 次数型的剩余 = 总期数 − recurDone；
   * 每完成一期 +1、取消一期 −1；规则变更时归零重建。旧数据缺失兜底 0（loadInternal）。
   */
  recurDone: number;
  /** 是否加入我的一天（本地标记） */
  myDay: number;
  /** 是否同步到系统日历（本地开关） */
  calOn: number;
  /** 标记完成时刻（毫秒）；0=未完成或旧数据未知 */
  completedAt: number;
  /** 提醒触发时刻（UTC 毫秒）；0=无提醒。由微软 reminderDateTime 透传 */
  remindMs: number;
  /**
   * 回收站软删时刻（毫秒）；0 = 未删除。
   *
   * V1.0.0 新增（对照完整 App 的回收站）：删除任务只打该标记，任务从全部业务
   * 查询（清单/我的一天/今日事/统计/卡片/日历投影）中消失，但在回收站里保留
   * 30 天可恢复；只有「彻底删除」才打 pendingOp=delete 等推送后物理删行。
   * ⚠️ 旧版 tasks.json 没有该字段，装载时必须兜底为 0（见 StoreService.loadInternal）。
   */
  deletedAt: number;
}

/**
 * 回收站中的清单行（V1.1.0 新增「清单回收站」）。
 *
 * ⚠️ 与任务回收站语义不同：任务回收站恢复只需清除 deletedAt；清单回收站**不能**那样做，
 * 因为清单在微软云端已被真删，清除 deletedAt 只会得到一个云端不存在、同步时会被重新创建的
 * 「影子清单」，且随任务一起丢失历史。清单恢复必须走「重新创建清单 → 重建任务 →
 * 重建 checklist → 本地 ID 重映射」的完整事务（见 ListTrashService）。
 *
 * 连带任务不进本结构：它们在 tasks.json 里以 deletedAt>0 && trashListId!=='' 存在，
 * 恢复时按 trashListId 整批搬回并换新 id（任务不复用旧 taskId，与清单同理）。
 */
export interface TrashListRow {
  /** 原清单 id（恢复时**不会**复用，只会用于关联连带任务） */
  id: string;
  displayName: string;
  wellKnown: string;
  /** 软删时刻（毫秒）；用于 30 天清理与倒序展示 */
  deletedAt: number;
  /** 删除时该清单下的任务数（含已完成），展示用 */
  taskCount: number;
  /** 删除时未完成任务数，展示用 */
  activeCount: number;
}

/** 一次同步的结果摘要 */
export interface SyncResult {
  listCount: number;
  taskCount: number;
  added: number;
  updated: number;
  removed: number;
  /** 有截止日期之外、未写入日历的未完成任务数 */
  skippedNoDue: number;
  /** 推送到微软待办的操作数 */
  pushed: number;
  /** 冲突按规则解决数 */
  conflicts: number;
  /** 从系统日历回流采纳的用户修改数 */
  calendarChanged: number;
}

/** 一轮推送的结果：被删行供日历清理，计数供同步摘要展示 */
export interface PushOutcome {
  removed: TodoTaskRow[];
  pushed: number;
  conflicts: number;
}

/** 系统日历中本元服务写入的日程（日历页展示用） */
export interface UpcomingEvent {
  id: number;
  title: string;
  startMs: number;
}

/** 同步日志行（level: 'info' | 'error'） */
export interface SyncLogRow {
  id: number;
  ts: number;
  level: string;
  message: string;
}

/** 今日事概览（今日截止 / 已逾期 / 我的一天），元服务轻量工作台用 */
export interface TodayOverview {
  /** 今日截止的未完成数 */
  dueToday: number;
  /** 已逾期的未完成数 */
  overdue: number;
  /** 我的一天未完成数 */
  myDay: number;
  /** 今日范围内已完成数（基础进度用） */
  done: number;
  /** 今日范围内总数（基础进度用） */
  total: number;
}

/** 基础统计（元服务不含每周回顾、趋势与激励） */
export interface BasicStats {
  total: number;
  active: number;
  completed: number;
  /** 完成率 0..100 */
  rate: number;
  /** 按清单分布（清单名 + 未完成数），按未完成数降序 */
  byList: ListStat[];
}

export interface ListStat {
  listId: string;
  listName: string;
  active: number;
  completed: number;
}
