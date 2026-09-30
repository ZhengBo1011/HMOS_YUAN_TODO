import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AuthConfig } from '../config/AuthConfig';
import { HttpUtil, HttpError } from '../util/HttpUtil';
import { AuthRequiredError } from '../util/ErrorUtil';
import { MsAuthService } from './MsAuthService';
import { MsTask, MsTodoList, DateTimeTimeZone, TaskStep } from '../model/TodoModels';
import { TimeUtil } from '../util/TimeUtil';
import { RecurUtil } from '../util/RecurUtil';

/**
 * Microsoft Graph 待办访问（共享内核 `ms-sync`，两个入口字段口径完全一致）：
 * - 清单/任务读取（全量拉取：v1.0 对个人账户的 tasks delta 返回不支持，故用全量+本地对账；
 *   checklistItems 需要 $expand）
 * - 写回 create/update/delete，更新走 PATCH（If-Match 乐观并发）；
 *   步骤用清单项子资源整体对账（远端清空后按本地重建）
 * - 401 强制刷新重试一次；403 视为写权限未授予，抛 AuthRequiredError 引导重登
 */
export class GraphService {
  static async getMe(): Promise<string> {
    const me = await GraphService.call('GET',
      `${AuthConfig.GRAPH_BASE}/me?$select=displayName,userPrincipalName`) as Record<string, Object>;
    const name = me['displayName'];
    if (name !== undefined && String(name).length > 0) {
      return String(name);
    }
    const upn = me['userPrincipalName'];
    return upn !== undefined ? String(upn) : '微软账号';
  }

  static async getAllLists(): Promise<MsTodoList[]> {
    const lists: MsTodoList[] = [];
    let url = `${AuthConfig.GRAPH_BASE}/me/todo/lists?$top=100`;
    while (url.length > 0) {
      const page = await GraphService.call('GET', url) as Record<string, Object>;
      const rows = page['value'] as Object[];
      for (const row of rows) {
        const item = row as MsTodoList;
        lists.push({ id: item.id, displayName: item.displayName, wellKnownListName: item.wellKnownListName });
      }
      url = GraphService.nextLink(page);
    }
    return lists;
  }

  /**
   * 全量拉取清单内全部任务（含已完成，无 $filter；$expand 带出步骤）。
   * 注：Graph v1.0 对个人账户的 tasks delta 返回 "Delta query is not supported
   * by this resource"，故拉取侧采用全量 + 本地对账，个人任务量级下开销可接受。
   */
  static async getTasksFull(listId: string): Promise<MsTask[]> {
    const tasks: MsTask[] = [];
    let url = `${AuthConfig.GRAPH_BASE}/me/todo/lists/${listId}` +
      `/tasks?$top=100&$expand=checklistItems($select=displayName,isChecked)`;
    while (url.length > 0) {
      const page = await GraphService.call('GET', url) as Record<string, Object>;
      const rows = page['value'] as Object[];
      if (rows !== undefined && rows !== null) {
        for (const row of rows) {
          tasks.push(GraphService.toTask(row as Record<string, Object>));
        }
      }
      url = GraphService.nextLink(page);
    }
    return tasks;
  }

  /** 创建清单 */
  static async createList(displayName: string): Promise<MsTodoList> {
    const url = `${AuthConfig.GRAPH_BASE}/me/todo/lists`;
    const body = `{"displayName":${JSON.stringify(displayName)}}`;
    const created = await GraphService.call('POST', url, body) as Record<string, Object>;
    const list: MsTodoList = {
      id: String(created['id'] ?? ''),
      displayName: String(created['displayName'] ?? displayName)
    };
    return list;
  }

  /**
   * 删除清单（Graph 会连带删除其下所有任务与 checklist）。
   * 404 = 云端已经不存在，等同于删除成功（清规格首条的顺序要求：
   * 「Graph DELETE 成功 → 本地入回收站」，不该因为重复删除而中断）。
   */
  static async deleteList(listId: string): Promise<void> {
    const url = `${AuthConfig.GRAPH_BASE}/me/todo/lists/${listId}`;
    try {
      await GraphService.call('DELETE', url);
    } catch (e) {
      if (e instanceof HttpError && e.status === 404) {
        return;
      }
      throw e as Error;
    }
  }

  /** 创建任务（含状态/优先级/提醒/截止/备注/重复；步骤由 reconcileSteps 单独写入） */
  static async createTask(listId: string, title: string, dueMs: number, notes: string,
    recur: string, status: string = 'notStarted', importance: string = 'normal',
    remindMs: number = 0, dueMin: number = -1): Promise<MsTask> {
    const parts: string[] = [`"title":${JSON.stringify(title)}`, `"status":"${status}"`,
      `"importance":"${importance}"`];
    if (dueMs > 0) {
      parts.push(`"dueDateTime":${JSON.stringify(TimeUtil.graphDueFromMs(dueMs, dueMin))}`);
    }
    if (remindMs > 0) {
      parts.push(`"reminderDateTime":${JSON.stringify(TimeUtil.graphReminderFromMs(remindMs))}`,
        `"isReminderOn":true`);
    }
    if (notes.length > 0) {
      parts.push(`"body":{"content":${JSON.stringify(notes)},"contentType":"text"}`);
    }
    if (recur.length > 0) {
      // 规则映射失败（未知键等）时整体省略 recurrence：绝不能把「不重复」当 null 发出去清掉远端系列
      const recurJson = RecurUtil.graphJson(recur, dueMs);
      if (recurJson.length > 0) {
        parts.push(recurJson);
      } else {
        GraphService.logRecurGuard('create', listId, '', recur);
      }
    }
    const url = `${AuthConfig.GRAPH_BASE}/me/todo/lists/${listId}/tasks`;
    const created = await GraphService.call('POST', url, `{${parts.join(',')}}`) as Record<string, Object>;
    return GraphService.toTask(created);
  }

  /**
   * 更新任务（标题/状态/截止/备注/重复/优先级/提醒）。
   * dueMs>0 设为当日 00:00（或带时刻），=0 传 null 清除；recur='' 传 recurrence:null 清除。
   * omitDue/omitRecur：完成重复任务的一期时置 true（V1.1.1 对照 App 0.7.5 结论）——
   * 「完成 + dueDateTime + recurrence」会被微软理解成从锚点重新开始（重启系列），
   * 期次推进交给服务端：省略这两个字段，只发 status 与其余编辑内容。
   * etag 非空时带 If-Match，远端已变则返回 412。
   */
  static async updateTask(listId: string, taskId: string, title: string, status: string,
    dueMs: number, notes: string, recur: string, etag: string,
    importance: string = 'normal', remindMs: number = 0, dueMin: number = -1,
    omitDue: boolean = false, omitRecur: boolean = false): Promise<MsTask> {
    const parts: string[] = [`"title":${JSON.stringify(title)}`, `"status":"${status}"`,
      `"importance":"${importance}"`];
    if (!omitDue) {
      if (dueMs > 0) {
        parts.push(`"dueDateTime":${JSON.stringify(TimeUtil.graphDueFromMs(dueMs, dueMin))}`);
      } else {
        parts.push(`"dueDateTime":null`);
      }
    }
    if (remindMs > 0) {
      parts.push(`"reminderDateTime":${JSON.stringify(TimeUtil.graphReminderFromMs(remindMs))}`,
        `"isReminderOn":true`);
    } else {
      parts.push(`"reminderDateTime":null`, `"isReminderOn":false`);
    }
    parts.push(`"body":{"content":${JSON.stringify(notes)},"contentType":"text"}`);
    if (!omitRecur) {
      if (recur.length > 0) {
        // 规则映射失败时省略字段（保远端原状）；只有 recur===''（用户显式改不重复）才发 null
        const recurJson = RecurUtil.graphJson(recur, dueMs);
        if (recurJson.length > 0) {
          parts.push(recurJson);
        } else {
          GraphService.logRecurGuard('update', listId, taskId, recur);
        }
      } else {
        parts.push(`"recurrence":null`);
      }
    }
    const url = `${AuthConfig.GRAPH_BASE}/me/todo/lists/${listId}/tasks/${taskId}`;
    const updated = await GraphService.call('PATCH', url, `{${parts.join(',')}}`, etag) as Record<string, Object>;
    return GraphService.toTask(updated);
  }

  /**
   * 步骤整体对账：远端清空后按本地重建。步骤是小体量子资源，
   * 全量替换比逐项 diff 简单且幂等（个人量级请求开销可接受）。
   */
  static async reconcileSteps(listId: string, taskId: string, steps: TaskStep[]): Promise<void> {
    const base = `${AuthConfig.GRAPH_BASE}/me/todo/lists/${listId}/tasks/${taskId}/checklistItems`;
    const page = await GraphService.call('GET', `${base}?$top=100`) as Record<string, Object>;
    const rows = page['value'] as Object[];
    if (rows !== undefined && rows !== null) {
      for (const row of rows) {
        const item = row as Record<string, Object>;
        const id = String(item['id'] ?? '');
        if (id.length > 0) {
          try {
            await GraphService.call('DELETE', `${base}/${encodeURIComponent(id)}`);
          } catch (e) {
            if (e instanceof HttpError && e.status === 404) {
              continue;
            }
            throw e as Error;
          }
        }
      }
    }
    for (const s of steps) {
      if (s.name.trim().length === 0) {
        continue;
      }
      const payload: Record<string, Object> = { 'displayName': s.name.trim(), 'isChecked': s.checked };
      await GraphService.call('POST', base, JSON.stringify(payload));
    }
  }

  static async deleteTask(listId: string, taskId: string, etag: string): Promise<void> {
    const url = `${AuthConfig.GRAPH_BASE}/me/todo/lists/${listId}/tasks/${taskId}`;
    try {
      await GraphService.call('DELETE', url, undefined, etag);
    } catch (e) {
      if (e instanceof HttpError && e.status === 404) {
        return;
      }
      throw e as Error;
    }
  }

  /** 冲突仲裁时取远端当前状态 */
  static async getTask(listId: string, taskId: string): Promise<MsTask> {
    const url = `${AuthConfig.GRAPH_BASE}/me/todo/lists/${listId}/tasks/${taskId}`;
    const task = await GraphService.call('GET', url) as Record<string, Object>;
    return GraphService.toTask(task);
  }

  /** 统一请求入口：401 强制刷新后重试一次；403 抛 AuthRequiredError */
  private static async call(method: string, url: string, body?: string,
    ifMatch?: string): Promise<Object> {
    const doRequest = async (): Promise<Object> => {
      const token = await MsAuthService.ensureValidToken();
      if (method === 'PATCH') {
        return HttpUtil.patchJson(url, token, body ?? '', ifMatch);
      }
      const m = method === 'POST' ? http.RequestMethod.POST
        : method === 'DELETE' ? http.RequestMethod.DELETE : http.RequestMethod.GET;
      return HttpUtil.sendJson(m, url, token, body, ifMatch);
    };
    try {
      return await doRequest();
    } catch (e) {
      if (e instanceof HttpError) {
        if (e.status === 401) {
          await MsAuthService.forceRefresh();
          return await doRequest();
        }
        if (e.status === 403) {
          throw new AuthRequiredError('微软待办读写权限未授予，请重新登录完成授权');
        }
      }
      throw e as Error;
    }
  }

  private static toTask(rec: Record<string, Object>): MsTask {
    const task: MsTask = {
      id: String(rec['id'] ?? ''),
      title: String(rec['title'] ?? ''),
      status: String(rec['status'] ?? 'notStarted')
    };
    if (rec['importance'] !== undefined) {
      task.importance = String(rec['importance']);
    }
    if (rec['lastModifiedDateTime'] !== undefined) {
      task.lastModifiedDateTime = String(rec['lastModifiedDateTime']);
    }
    if (rec['@odata.etag'] !== undefined) {
      task.etag = String(rec['@odata.etag']);
    }
    const due = rec['dueDateTime'] as Record<string, Object>;
    if (due !== undefined && due !== null && due['dateTime'] !== undefined) {
      const dt: DateTimeTimeZone = {
        dateTime: String(due['dateTime']),
        timeZone: due['timeZone'] !== undefined ? String(due['timeZone']) : 'UTC'
      };
      task.dueDateTime = dt;
      task.dueMin = TimeUtil.dueMinutesFromGraph(dt);
    }
    const rem = rec['reminderDateTime'] as Record<string, Object>;
    if (rem !== undefined && rem !== null && rem['dateTime'] !== undefined) {
      const rd: DateTimeTimeZone = {
        dateTime: String(rem['dateTime']),
        timeZone: rem['timeZone'] !== undefined ? String(rem['timeZone']) : 'UTC'
      };
      task.reminderDateTime = rd;
    }
    if (rec['isReminderOn'] !== undefined) {
      task.isReminderOn = rec['isReminderOn'] === true;
    }
    const body = rec['body'] as Record<string, Object>;
    if (body !== undefined && body !== null) {
      task.bodyContent = String(body['content'] ?? '');
    }
    const recur = rec['recurrence'] as Record<string, Object>;
    if (recur !== undefined && recur !== null) {
      const pattern = recur['pattern'] as Record<string, Object>;
      if (pattern !== undefined && pattern !== null) {
        task.recurType = String(pattern['type'] ?? '');
        const interval = pattern['interval'];
        task.recurInterval = interval !== undefined ? Number(interval) : 1;
        const days = pattern['daysOfWeek'] as Object[];
        if (days !== undefined && days !== null) {
          const names: string[] = [];
          for (const d of days) {
            names.push(String(d));
          }
          task.recurDays = names;
        }
      }
      // V1.1.1：range 一并带出（numbered/endDate/noEnd），供规则串保留结束条件
      const range = recur['range'] as Record<string, Object>;
      if (range !== undefined && range !== null) {
        task.recurRangeType = String(range['type'] ?? '');
        const occ = range['numberOfOccurrences'];
        if (occ !== undefined && occ !== null) {
          task.recurCount = Number(occ);
        }
        if (range['endDate'] !== undefined && range['endDate'] !== null) {
          task.recurUntil = String(range['endDate']);
        }
        if (range['startDate'] !== undefined && range['startDate'] !== null) {
          task.recurStartDate = String(range['startDate']);
        }
      }
    }
    const items = rec['checklistItems'] as Object[];
    if (items !== undefined && items !== null) {
      const steps: TaskStep[] = [];
      for (const row of items) {
        const item = row as Record<string, Object>;
        steps.push({ name: String(item['displayName'] ?? ''), checked: item['isChecked'] === true });
      }
      task.steps = steps;
    }
    return task;
  }

  private static nextLink(page: Record<string, Object>): string {
    const next = page['@odata.nextLink'];
    return next !== undefined ? String(next) : '';
  }

  /**
   * V1.1.1：重复规则被发送守卫拦下时的诊断日志（对照 App 0.7.5 的 logRecurGuard）。
   * 只记录业务字段（action/listId/taskId/本地规则串），绝不记录 token/header 等凭据。
   */
  private static logRecurGuard(action: string, listId: string, taskId: string, recur: string): void {
    hilog.error(0xA100, 'MsRecur',
      'recurrence guard action=%{public}s listId=%{public}s taskId=%{public}s localRecur=%{public}s',
      action, listId, taskId, recur);
  }
}
