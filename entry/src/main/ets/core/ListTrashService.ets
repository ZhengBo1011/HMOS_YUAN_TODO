/**
 * 待办中枢元服务 · 清单删除 / 恢复事务（V1.1.0 新增「清单回收站」）
 *
 * 任务回收站是「一个字段的事」（清 deletedAt 即恢复），清单回收站**不是**：
 * 清单在微软云端已经被真删（Graph DELETE 连带删光其下任务与 checklist），
 * 本地若只是清标记，得到的会是一个云端不存在、下次同步又会被重建的「影子清单」，
 * 任务/checklist 也一起丢光。因此恢复必须走完整重建：
 *
 *   建远端清单 → 按计划重建远端任务 → 重建 checklist → 提交本地（ID 重映射） ，
 *
 * 且**不复用任何旧 id**：旧 listId / taskId 在云端已不存在，复用会让同步对账
 * 把它判成待删行再次抹掉。
 *
 * ⚠️ 两条顺序铁律（违反即数据分裂）：
 * 1. 删除：**Graph DELETE 成功之后**才写本地入回收站。反过来的话远端还在、
 *    本地已删，下一轮同步会把这个清单当新建加回来；
 * 2. 恢复：远端全部建成功之后才提交本地。中途失败要**远端回滚**
 *    （删掉已建的任务与清单），本地计划一律不落库，回收站条目原样保留，用户可重试。
 *
 * 因为无数据库事务可用，「快照 + 失败回滚」就是这里的等价物（与 importBackup 同一套路）。
 */
import { common } from '@kit.AbilityKit';
import { GraphService } from './GraphService';
import { StoreService, RestoreListPlan } from './StoreService';
import { TrashListRow } from '../model/TodoModels';
import { StepUtil } from '../util/RecurUtil';
import { HttpError } from '../util/HttpUtil';

export class ListTrashService {
  /**
   * 删除清单：远删成功后才入本地回收站。
   * @return 回收站条目；null 表示不能删（知名清单 / 清单不存在）
   */
  static async deleteList(ctx: common.Context, listId: string): Promise<TrashListRow | null> {
    // 云端明确拒绝（内置清单「任务」/「已标记为重要的邮件」等）时，
    // 本地一行都还没动 —— 此时把该清单记进保护名单，界面上不再显示删除入口，
    // 避免用户反复点「删除」看它报错。
    // 401（token 过期）/ 403（写权限未授予）不算「内置清单」的拒绝，不记名单。
    try {
      await GraphService.deleteList(listId);
    } catch (e) {
      const status = ListTrashService.rejectedStatus(e);
      if (status >= 400 && status !== 401 && status !== 403 && status !== 404) {
        await StoreService.markProtectedList(ctx, listId);
      }
      throw e as Error;
    }
    // 远端确认已删，此刻才动本地 —— 顺序即契约。
    return await StoreService.softDeleteList(ctx, listId);
  }

  /** 从异常里取出 HTTP 状态码；非业务错误取 0 */
  private static rejectedStatus(e: Object): number {
    if (e instanceof HttpError) {
      return e.status;
    }
    return 0;
  }

  /**
   * 从回收站恢复清单（全流程事务）。
   * @return 是否恢复成功；false = 未改动任何数据（可重试）
   */
  static async restoreList(ctx: common.Context, trashListId: string): Promise<boolean> {
    const entries = await StoreService.getTrashLists(ctx);
    let displayName = '';
    for (const e of entries) {
      if (e.id === trashListId) {
        displayName = e.displayName;
        break;
      }
    }
    if (displayName.length === 0) {
      return false;
    }

    // 1) 远端重建清单（旧 id 已随删除失效，只能用新 id）
    const created = await GraphService.createList(displayName);
    const newListId = created.id !== undefined && created.id.length > 0 ? created.id : '';

    // 2) 本地按「新清单 id」算出重建计划（只算不写）
    const plan: RestoreListPlan | null = await StoreService.planRestoreList(ctx, trashListId, newListId);
    if (plan === null) {
      await ListTrashService.remoteRollback(newListId, []);
      return false;
    }

    // 3) 逐个重建远端任务 + checklist；已建成的记下来供失败回滚
    const remoteTaskIds: string[] = [];
    try {
      for (let i = 0; i < plan.tasks.length; i++) {
        const src = plan.tasks[i];
        const createdTask = await GraphService.createTask(
          newListId, src.title, src.dueMs, src.notes, src.recur,
          src.status, src.importance, src.remindMs, src.dueMin);
        // ID 重映射：本地行的 id 换成远端新 id，旧 id 就地作废。
        src.id = createdTask.id !== undefined && createdTask.id.length > 0
          ? createdTask.id : src.id;
        remoteTaskIds.push(src.id);
        // 4) 重建 checklist
        const stepsJson = plan.checklists[i];
        if (stepsJson !== undefined && stepsJson.length > 2) {
          const steps = StepUtil.decode(stepsJson);
          if (steps.length > 0) {
            await GraphService.reconcileSteps(newListId, src.id, steps);
          }
        }
      }
    } catch (e) {
      // 远端回滚：本轮新建的任务逐条删掉，再删掉刚建的清单。
      // 不清干净的话，失败重试会攒下一堆云端孤儿任务。
      await ListTrashService.remoteRollback(newListId, remoteTaskIds);
      return false;
    }

    // 5) 远端全部就位，才提交本地（清单 + 任务 + 回收站条目一次落地）
    await StoreService.commitRestoreList(ctx, trashListId, plan);
    return true;
  }

  /** 彻底删除回收站中的清单：云端本就无此清单，只需清本地 */
  static async purgeList(ctx: common.Context, trashListId: string): Promise<void> {
    await StoreService.purgeTrashList(ctx, trashListId);
  }

  /** 远端回滚：删掉本轮新建的任务，再删掉新建的清单；每步失败都忽略，回滚自身不能抛 */
  private static async remoteRollback(listId: string, taskIds: string[]): Promise<void> {
    for (const id of taskIds) {
      if (id.length === 0) {
        continue;
      }
      try {
        await GraphService.deleteTask(listId, id, '');
      } catch (e) {
        // 回滚失败也要继续清下一个，绝不因清理中断而放弃整轮回滚
      }
    }
    if (listId.length === 0) {
      return;
    }
    try {
      await GraphService.deleteList(listId);
    } catch (e) {
      // 同上
    }
  }
}
