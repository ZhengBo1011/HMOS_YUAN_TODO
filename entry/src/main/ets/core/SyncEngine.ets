import { common } from '@kit.AbilityKit';
import { calendarManager } from '@kit.CalendarKit';
import { StoreService } from './StoreService';
import { GraphService } from './GraphService';
import { MsAuthService } from './MsAuthService';
import { CalendarBridge } from './CalendarBridge';
import { WidgetService } from './WidgetService';
import { HttpError } from '../util/HttpUtil';
import { SyncResult, TodoTaskRow, PushOutcome,
  OP_NONE, OP_CREATE, OP_UPDATE, OP_DELETE } from '../model/TodoModels';
import { TimeUtil } from '../util/TimeUtil';
import { StepUtil } from '../util/RecurUtil';
import { errMsg } from '../util/ErrorUtil';

/**
 * 同步引擎（共享内核 `ms-sync` + `calendar-bridge` 的编排层）。
 *
 * 一轮同步：推本地队列 → 全量拉取对账 → 扫描日历回流 → 再推 → 投影到日历。
 * 幂等：taskId → eventId 映射持久化；etag 做回声抑制与 If-Match 乐观并发。
 *
 * 元服务口径差异（转化方案 2.1 / 9 风险控制）：
 * - 只承诺「前台、用户触发或受控刷新」的同步，不做后台常驻与代理提醒；
 * - 日历投影是可选能力：未授予日历权限或未持有投影所有权时，只做微软云同步；
 * - 写日历前必须确认本端是投影所有者，避免与完整 App 产生重复日程。
 */
export class SyncEngine {
  /**
   * 日历备注只保留清单名称开头的汉字，避免把微软清单的英文后缀、图标、
   * 空格和其它冗余内容投影到系统日历。
   */
  private static calendarDescription(listName: string): string {
    const trimmed = listName.trim();
    const match = trimmed.match(/^[\u4e00-\u9fff]+/);
    const chinese = match !== null && match[0].length > 0 ? match[0] : '清单';
    return `来自待办中枢·${chinese}`;
  }

  /** 全量同步所有清单（trigger 写入同步日志，便于区分 启动/手动/自动重试） */
  static async syncAll(ctx: common.Context, trigger: string = '手动'): Promise<SyncResult> {
    const result: SyncResult = {
      listCount: 0, taskCount: 0, added: 0, updated: 0, removed: 0, skippedNoDue: 0,
      pushed: 0, conflicts: 0, calendarChanged: 0
    };
    try {
      await StoreService.addLog(ctx, 'info', `【${trigger}】开始全量同步`);
      await MsAuthService.ensureValidToken();
      const lists = await GraphService.getAllLists();
      await StoreService.replaceLists(ctx, lists);
      let removedRows: TodoTaskRow[] = await StoreService.removeListsNotIn(ctx, lists.map((l) => l.id));
      for (const l of lists) {
        const pushed = await SyncEngine.pushPending(ctx, l.id);
        removedRows = removedRows.concat(pushed.removed);
        result.pushed += pushed.pushed;
        result.conflicts += pushed.conflicts;
        await SyncEngine.pullRemote(ctx, l.id, l.displayName);
      }
      const calReady = await SyncEngine.calendarWritable(ctx);
      if (calReady) {
        result.calendarChanged += await SyncEngine.scanCalendar(ctx, '');
      }
      const backfill = await SyncEngine.pushPending(ctx, '');
      removedRows = removedRows.concat(backfill.removed);
      result.pushed += backfill.pushed;
      result.conflicts += backfill.conflicts;
      const flush = await SyncEngine.flushToCalendar(ctx, removedRows, false, '');
      result.listCount = flush.listCount;
      result.taskCount = flush.taskCount;
      result.added = flush.added;
      result.updated = flush.updated;
      result.removed = flush.removed;
      result.skippedNoDue = flush.skippedNoDue;
      await StoreService.setMeta(ctx, 'lastSyncTime', String(Date.now()));
      await StoreService.addLog(ctx, 'info', `【${trigger}】同步完成：推送 ${result.pushed} · ` +
        `冲突 ${result.conflicts} · 回流 ${result.calendarChanged} · 新增 ${result.added} · ` +
        `更新 ${result.updated} · 移除 ${result.removed}`);
      await WidgetService.pushAll(ctx);
      return result;
    } catch (e) {
      await StoreService.addLog(ctx, 'error', `【${trigger}】全量同步失败：${errMsg(e)}`);
      throw e as Error;
    }
  }

  /** 单清单同步 */
  static async syncList(ctx: common.Context, listId: string,
    trigger: string = '手动'): Promise<SyncResult> {
    const result: SyncResult = {
      listCount: 0, taskCount: 0, added: 0, updated: 0, removed: 0, skippedNoDue: 0,
      pushed: 0, conflicts: 0, calendarChanged: 0
    };
    try {
      await MsAuthService.ensureValidToken();
      const lists = await StoreService.getLists(ctx);
      let listName = '';
      for (const l of lists) {
        if (l.id === listId) {
          listName = l.displayName;
          break;
        }
      }
      if (listName.length === 0) {
        throw new Error('本地没有该清单，请先执行一次全部同步');
      }
      await StoreService.addLog(ctx, 'info', `【${trigger}】开始同步清单「${listName}」`);
      let removedRows: TodoTaskRow[] = [];
      const pushed = await SyncEngine.pushPending(ctx, listId);
      removedRows = removedRows.concat(pushed.removed);
      result.pushed += pushed.pushed;
      result.conflicts += pushed.conflicts;
      await SyncEngine.pullRemote(ctx, listId, listName);
      const calReady = await SyncEngine.calendarWritable(ctx);
      if (calReady) {
        result.calendarChanged += await SyncEngine.scanCalendar(ctx, listId);
      }
      const backfill = await SyncEngine.pushPending(ctx, listId);
      removedRows = removedRows.concat(backfill.removed);
      result.pushed += backfill.pushed;
      result.conflicts += backfill.conflicts;
      const flush = await SyncEngine.flushToCalendar(ctx, removedRows, true, listId);
      result.listCount = flush.listCount;
      result.taskCount = flush.taskCount;
      result.added = flush.added;
      result.updated = flush.updated;
      result.removed = flush.removed;
      result.skippedNoDue = flush.skippedNoDue;
      await StoreService.addLog(ctx, 'info', `【${trigger}】清单「${listName}」同步完成：` +
        `推送 ${result.pushed} · 回流 ${result.calendarChanged} · 新增 ${result.added} · ` +
        `更新 ${result.updated} · 移除 ${result.removed}`);
      await WidgetService.pushAll(ctx);
      return result;
    } catch (e) {
      await StoreService.addLog(ctx, 'error', `【${trigger}】清单同步失败：${errMsg(e)}`);
      throw e as Error;
    }
  }

  /**
   * 日历是否可写：总开关开启、已授予权限、且本端持有投影所有权。
   * 任一条不满足都只做微软云同步（不写不删日历），保证不会与完整 App 抢投影。
   */
  static async calendarWritable(ctx: common.Context): Promise<boolean> {
    if (!(await CalendarBridge.calSyncEnabled(ctx))) {
      return false;
    }
    if (!(await CalendarBridge.isProjectionOwner(ctx))) {
      return false;
    }
    if (!CalendarBridge.hasCalendarPermission(ctx)) {
      return false;
    }
    return true;
  }

  /**
   * 推送本地待同步队列（顺序：删除 → 更新 → 新建）。
   * 412 冲突按最近修改时间裁决；404 视为远端已删除。
   */
  private static async pushPending(ctx: common.Context, listId: string): Promise<PushOutcome> {
    const outcome: PushOutcome = { removed: [], pushed: 0, conflicts: 0 };
    const pending = await StoreService.getPendingTasks(ctx, listId);
    const deletes = pending.filter((r: TodoTaskRow) => r.pendingOp === OP_DELETE);
    const updates = pending.filter((r: TodoTaskRow) => r.pendingOp === OP_UPDATE);
    const creates = pending.filter((r: TodoTaskRow) => r.pendingOp === OP_CREATE);
    for (const row of deletes) {
      await GraphService.deleteTask(row.listId, row.id, row.etag);
      const purged = await StoreService.purgeTask(ctx, row.id);
      if (purged !== null) {
        outcome.removed.push(purged);
      }
      outcome.pushed++;
    }
    for (const row of updates) {
      try {
        const updated = await GraphService.updateTask(row.listId, row.id, row.title, row.status,
          row.dueMs, row.notes, row.recur, row.etag, row.importance, row.remindMs, row.dueMin);
        await GraphService.reconcileSteps(row.listId, row.id, StepUtil.decode(row.steps));
        await StoreService.afterPush(ctx, row.id, updated.etag ?? '', updated.lastModifiedDateTime ?? '');
        outcome.pushed++;
      } catch (e) {
        if (e instanceof HttpError && e.status === 404) {
          const purged = await StoreService.purgeTask(ctx, row.id);
          if (purged !== null) {
            outcome.removed.push(purged);
          }
          continue;
        }
        if (e instanceof HttpError && e.status === 412) {
          outcome.conflicts++;
          await SyncEngine.resolveConflict(ctx, row);
          outcome.pushed++;
          continue;
        }
        throw e as Error;
      }
    }
    for (const row of creates) {
      try {
        const created = await GraphService.createTask(row.listId, row.title, row.dueMs,
          row.notes, row.recur, row.status, row.importance, row.remindMs, row.dueMin);
        if (StepUtil.decode(row.steps).length > 0) {
          await GraphService.reconcileSteps(row.listId, created.id, StepUtil.decode(row.steps));
        }
        await StoreService.afterCreatePush(ctx, row.id, created);
        outcome.pushed++;
      } catch (e) {
        if (e instanceof HttpError && e.status === 404) {
          // 清单已在远端不存在
          const purged = await StoreService.purgeTask(ctx, row.id);
          if (purged !== null) {
            outcome.removed.push(purged);
          }
          continue;
        }
        if (e instanceof HttpError && e.status >= 400 && e.status < 500) {
          // 数据被服务端拒绝：留在本地但不再重试，避免死循环；写入日志留痕（死信处置）
          await StoreService.afterPush(ctx, row.id, '', '');
          await StoreService.addLog(ctx, 'error',
            `任务「${row.title}」创建被微软拒绝（HTTP ${e.status}），已仅保留本地，不再重试`);
          continue;
        }
        throw e as Error;
      }
    }
    return outcome;
  }

  /** 412 冲突：远端比本地编辑新则采纳远端，否则无 If-Match 强推本地 */
  private static async resolveConflict(ctx: common.Context, row: TodoTaskRow): Promise<void> {
    const remote = await GraphService.getTask(row.listId, row.id);
    const remoteMs = new Date(remote.lastModifiedDateTime ?? '').getTime();
    if (!Number.isNaN(remoteMs) && remoteMs > row.localEditedAt) {
      await StoreService.applyRemoteTask(ctx, row.listId, row.listName, remote, true);
      return;
    }
    const updated = await GraphService.updateTask(row.listId, row.id, row.title, row.status,
      row.dueMs, row.notes, row.recur, '', row.importance, row.remindMs, row.dueMin);
    await GraphService.reconcileSteps(row.listId, row.id, StepUtil.decode(row.steps));
    await StoreService.afterPush(ctx, row.id, updated.etag ?? '', updated.lastModifiedDateTime ?? '');
  }

  /**
   * 全量拉取 + 本地对账（Graph v1.0 个人账户不支持 tasks delta）：
   * 待推送行跳过（由推送+冲突路径处理）；etag 相同视为无变化跳过，减少无谓写库；
   * 远端已不存在的任务删本地行并连带清理日程。
   */
  private static async pullRemote(ctx: common.Context, listId: string,
    listName: string): Promise<void> {
    const tasks = await GraphService.getTasksFull(listId);
    const keepIds = new Set<string>();
    for (const t of tasks) {
      keepIds.add(t.id);
      const row = await StoreService.getTaskRow(ctx, t.id);
      if (row !== null && row.pendingOp !== OP_NONE) {
        continue;
      }
      if (row !== null && row.etag.length > 0 && row.etag === (t.etag ?? '')) {
        continue;
      }
      await StoreService.applyRemoteTask(ctx, listId, listName, t, false);
    }
    const gone = await StoreService.removeTasksNotIn(ctx, listId, keepIds);
    if (await SyncEngine.calendarWritable(ctx)) {
      for (const row of gone) {
        await CalendarBridge.deleteEventOfRow(ctx, row);
      }
    }
  }

  /**
   * 系统日历回流扫描：识别用户在系统日历里对日程的修改/删除。
   * 以 projTitle/projDueMs（最近一次成功投影内容）为基准：
   * 事件与基准不一致 → 用户改动 → 回流本地并排队推送；行与基准不一致 → 本地已更新，本端赢。
   * 全量扫描（listId 为空）时顺带清理无任务引用的孤儿日程，实现 eventId 映射丢失后自愈。
   */
  private static async scanCalendar(ctx: common.Context, listId: string): Promise<number> {
    // 元服务无专属日历、也不放行 getEvents：改读默认日历中带本端标记的日程
    const events = await CalendarBridge.ownEvents(ctx);
    const allRows = await StoreService.getAllTasks(ctx);
    // 事件归属按 eventId 映射；diff 与删除检测只看目标范围（单清单同步不碰其他清单）
    const rows: TodoTaskRow[] = listId.length === 0 ? allRows
      : allRows.filter((r: TodoTaskRow) => r.listId === listId);
    const byEventId = new Map<number, TodoTaskRow>();
    for (const row of rows) {
      if (row.eventId > 0) {
        byEventId.set(row.eventId, row);
      }
    }
    const seenEventIds = new Set<number>();
    let changed = 0;
    for (const ev of events) {
      const eventId = ev.id ?? 0;
      if (eventId <= 0) {
        continue;
      }
      seenEventIds.add(eventId);
      const row = byEventId.get(eventId);
      if (row === undefined) {
        // 孤儿日程：默认日历中已无任务引用 → 清理（仅全量扫描执行；
        // 单清单扫描不拥有全量映射，不清理以免误删其他清单的日程）
        if (listId.length === 0) {
          try {
            await CalendarBridge.deleteEventById(ctx, eventId);
          } catch (e) {
            // 已不存在
          }
        }
        continue;
      }
      if (row.status === 'completed' || row.dueMs <= 0) {
        continue;
      }
      const evTitle = ev.title ?? '';
      // 全天日程按 startTime 取自然日
      const evDueMs = TimeUtil.dayStart(ev.startTime ?? 0);
      if (row.projDueMs <= 0 && row.projTitle.length === 0) {
        // 升级后首次扫描：建立投影基准，不视为用户改动
        await StoreService.setProj(ctx, row.id, evTitle, evDueMs);
        continue;
      }
      if (evTitle === row.projTitle && evDueMs === row.projDueMs) {
        continue;
      }
      if (evTitle === row.title && evDueMs === row.dueMs) {
        // 内容与本地一致：只是投影基准陈旧，补基准即可
        await StoreService.setProj(ctx, row.id, evTitle, evDueMs);
        continue;
      }
      if (row.pendingOp !== OP_NONE) {
        // 本地有未推送改动：本端赢，flush 会覆盖日程
        continue;
      }
      await StoreService.editLocalTask(ctx, row.id, { title: evTitle, dueMs: evDueMs });
      await StoreService.setProj(ctx, row.id, evTitle, evDueMs);
      changed++;
    }
    // 用户在系统日历删除了日程 → 该任务不再落日历（不动上游数据）
    for (const row of rows) {
      if (row.eventId > 0 && !seenEventIds.has(row.eventId)) {
        await StoreService.setEventId(ctx, row.id, 0);
        await StoreService.setCalHidden(ctx, row.id, true);
      }
    }
    return changed;
  }

  /**
   * 日历落地：
   * - 上游完成的任务 → 默认删除对应日程（设置 cal_done_keep='1' 时保留）
   * - 上游删除/用户关任务级日历开关的任务 → 删除对应事件
   * - 未完成且有截止日期且未被隐藏 → 创建/更新全天日程（9:00 提醒）
   * - 未完成但无截止日期 → 计入 skippedNoDue
   */
  private static async flushToCalendar(ctx: common.Context, removedRows: TodoTaskRow[],
    onlyList: boolean, onlyListId: string): Promise<SyncResult> {
    const result: SyncResult = {
      listCount: 0, taskCount: 0, added: 0, updated: 0, removed: 0, skippedNoDue: 0,
      pushed: 0, conflicts: 0, calendarChanged: 0
    };
    if (!(await SyncEngine.calendarWritable(ctx))) {
      // 未持有投影所有权或未授权：不写不删（已有日程保留，重新持有后下一轮自愈对齐）
      return result;
    }
    const keepDoneEvent = await CalendarBridge.doneKeepEnabled(ctx);
    const reminder9am = await CalendarBridge.reminder9amEnabled(ctx);
    for (const row of removedRows) {
      if (row.eventId > 0) {
        await CalendarBridge.deleteEventOfRow(ctx, row);
        result.removed++;
      }
    }
    let tasks = await StoreService.getAllTasks(ctx);
    if (onlyList) {
      const scoped: TodoTaskRow[] = [];
      for (const t of tasks) {
        if (t.listId === onlyListId) {
          scoped.push(t);
        }
      }
      tasks = scoped;
      result.listCount = 1;
    } else {
      result.listCount = (await StoreService.getLists(ctx)).length;
    }
    for (const t of tasks) {
      const active = t.status !== 'completed';
      // calOn 为本地开关：关闭该任务的日历同步后不写入（已写入的会被清理）
      const shouldHave = active && t.dueMs > 0 && t.calHidden === 0 && t.calOn === 1;
      if (t.eventId > 0 && !shouldHave) {
        const keepBecauseDone = !active && keepDoneEvent && t.calOn === 1 && t.calHidden === 0;
        if (!keepBecauseDone) {
          await CalendarBridge.deleteEventOfRow(ctx, t);
          result.removed++;
        }
        continue;
      }
      if (!shouldHave) {
        if (active && t.dueMs <= 0 && t.calOn === 1) {
          result.skippedNoDue++;
        }
        continue;
      }
      const range = TimeUtil.dayRange(t.dueMs);
      const reminderTimes: number[] = reminder9am ? [0] : [];
      const event: calendarManager.Event = {
        type: calendarManager.EventType.NORMAL,
        title: t.title,
        startTime: range[0],
        endTime: range[1],
        isAllDay: true,
        description: SyncEngine.calendarDescription(t.listName),
        reminderTime: reminderTimes
      };
      if (t.eventId > 0) {
        // 元服务 API 集不含 updateEvent：投影内容变化时「删旧 + 建新」重建，
        // 并同步刷新 eventId 映射（scanCalendar 依赖该映射识别归属）。
        try {
          await CalendarBridge.deleteEventById(ctx, t.eventId);
        } catch (e) {
          // 事件已被外部删除：直接重建
        }
        await StoreService.setEventId(ctx, t.id, 0);
        const rebuiltId = await CalendarBridge.addEvent(ctx, t.id, event);
        await StoreService.setEventId(ctx, t.id, rebuiltId);
        result.updated++;
      } else {
        const eventId = await CalendarBridge.addEvent(ctx, t.id, event);
        await StoreService.setEventId(ctx, t.id, eventId);
        result.added++;
      }
      await StoreService.setProj(ctx, t.id, t.title, t.dueMs);
      result.taskCount++;
    }
    return result;
  }
}
