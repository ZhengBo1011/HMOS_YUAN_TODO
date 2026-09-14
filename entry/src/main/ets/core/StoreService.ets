import { preferences } from '@kit.ArkData';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { MsTodoList, MsTask, TodoListRow, TodoTaskRow, LocalTaskPatch, TaskDraft,
  SyncLogRow, TodayOverview, BasicStats, ListStat,
  importanceFromPriority, priorityFromImportance,
  OP_NONE, OP_CREATE, OP_UPDATE, OP_DELETE } from '../model/TodoModels';
import { ExportListRow } from '../model/HandoffModels';
import { TimeUtil } from '../util/TimeUtil';
import { RecurUtil, StepUtil } from '../util/RecurUtil';

/** meta 的 preferences 文件（键值对天然匹配 meta 表语义） */
const PREF_META = 'todohub_atomic_meta';
/** 数据版本号：跨进程（UIAbility / FormExtensionAbility）新鲜度判定 */
const KEY_VERSION = 'data_version';
/** 业务数据目录（沙箱内） */
const DATA_DIR = 'todohub_atomic';
const F_LISTS = 'lists.json';
const F_TASKS = 'tasks.json';
const F_LOGS = 'logs.json';
/** 文档格式版本，便于后续结构演进 */
const DOC_V = 1;
/** 同步日志最大保留条数，超出后淘汰最旧的 */
const LOG_KEEP = 200;
/** 回收站保留天数（与完整 App 同一口径）：超过即在下一次启动清理时彻底删除 */
export const TRASH_KEEP_DAYS = 30;

/** 清单文档 */
interface ListsDoc {
  v: number;
  lists: ExportListRow[];
}

/** 任务文档 */
interface TasksDoc {
  v: number;
  tasks: TodoTaskRow[];
}

/** 日志文档 */
interface LogsDoc {
  v: number;
  nextId: number;
  logs: SyncLogRow[];
}

/** 备份导入结果 */
export interface ImportResult {
  addedLists: number;
  addedTasks: number;
  updatedTasks: number;
  totalTasks: number;
  /** 跳过的完整 App 专属行（本地待办 / 回收站），元服务不承接 */
  skippedAppOnly: number;
}

/**
 * 本地缓存（共享内核 `todo-data` 的元服务 Repository）。
 *
 * ⚠️ 实现载体说明（元服务 API 集限制，详见《待办中枢-鸿蒙元服务-API集限制与适配方案》）：
 * 元服务**不能使用关系型数据库**（`@ohos.data.relationalStore` 不在元服务 API 集内，
 * 编译期报 `11706010 can't support atomicservice application`）。因此本类改用：
 * - **meta** → `@ohos.data.preferences`（键值对，与 meta 语义一一对应）；
 * - **清单 / 任务 / 日志** → 沙箱内 JSON 文档（`@ohos.file.fs`）+ 内存缓存 + 合并落盘。
 *
 * 对外 API 与完整 App 侧保持完全一致，因此视图层、`SyncEngine`、`TransferService`
 * 均无需改动；两端差异收敛在本文件内部。
 *
 * 跨进程一致性：UIAbility 与 FormExtensionAbility 是两个独立进程，各自持有内存缓存
 * （清单/任务/日志/meta）。写入方每次提交都递增 preferences 中的 `data_version`，
 * 读写在 `ready()` 中比对版本号，不一致即整份重载，避免"卡片进程用旧快照覆盖界面
 * 进程新数据"的丢更新。
 *
 * ⚠️ 该机制成立的关键前提：**preferences 实例是进程内缓存的**。官方文档明确，
 * `getPreferences` 首次调用后返回的实例会被缓存，后续调用「read from the cache
 * instead of from the persistent file」。因此本文件所有 preferences 访问都经
 * `pref()` 先 `removePreferencesFromCacheSync` 强制回读持久化文件 —— 否则本进程
 * 永远读不到对方写入的版本号，跨进程新鲜度会形同虚设。比对本身按
 * `VERSION_CHECK_MS` 节流，避免每个公开方法都触发一次读盘。
 *
 * 双向同步约定：本地编辑立即改内存并打 pendingOp 标记，由同步引擎推送到 Graph；
 * etag 用于回声抑制与 If-Match 乐观并发；projTitle/projDueMs 记录最近一次成功写入
 * 系统日历的内容，用于区分「用户在日历里改了」和「投影还没跟上」。
 */
export class StoreService {
  /** 任务数据变化钩子（新增/编辑/删除后），由根页注册用于刷新卡片 */
  static onTaskDataChanged: (() => void) | null = null;

  /* ---------------- 内存缓存 ---------------- */
  private static loaded: boolean = false;
  private static loading: Promise<void> | null = null;
  private static dataVersion: number = -1;
  private static lists: ExportListRow[] = [];
  private static tasks: TodoTaskRow[] = [];
  private static logs: SyncLogRow[] = [];
  private static nextLogId: number = 1;
  /** meta 的内存副本；与三个 JSON 文档同属一份快照，随 data_version 一起刷新 */
  private static metaCache: Map<string, string> = new Map<string, string>();
  /** 待落盘文件集合（合并同一轮事件循环内的多次写入） */
  private static dirty: string[] = [];
  private static flushTimer: number = -1;
  /** 上次跨进程版本比对的时间戳（毫秒） */
  private static lastCheckMs: number = 0;
  /**
   * 跨进程版本比对的最小间隔。比对需要绕开 preferences 的进程内缓存重新读盘，
   * 而 `ready()` 会被每个公开方法调用，故加节流避免高频 I/O。
   * 若期间无任何公开调用，也就没有读取，陈旧数据不可被观测。
   */
  private static readonly VERSION_CHECK_MS: number = 250;

  /* ---------------- 路径与读写 ---------------- */

  private static dir(ctx: common.Context): string {
    return `${ctx.filesDir}/${DATA_DIR}`;
  }

  private static pathOf(ctx: common.Context, name: string): string {
    return `${StoreService.dir(ctx)}/${name}`;
  }

  private static ensureDir(ctx: common.Context): void {
    const d = StoreService.dir(ctx);
    if (!fs.accessSync(d)) {
      fs.mkdirSync(d, true);
    }
  }

  private static readText(ctx: common.Context, name: string): string {
    const p = StoreService.pathOf(ctx, name);
    try {
      if (!fs.accessSync(p)) {
        return '';
      }
      return fs.readTextSync(p);
    } catch (e) {
      return '';
    }
  }

  /** 原子写：先写临时文件再改名，避免写入中途被中断导致文档损坏 */
  private static writeText(ctx: common.Context, name: string, text: string): void {
    StoreService.ensureDir(ctx);
    const p = StoreService.pathOf(ctx, name);
    const tmp = `${p}.tmp`;
    const f = fs.openSync(tmp, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(f.fd, text);
    } finally {
      fs.closeSync(f);
    }
    try {
      fs.renameSync(tmp, p);
    } catch (e) {
      // 个别文件系统不允许覆盖改名：先删目标再改名
      try {
        fs.unlinkSync(p);
      } catch (e2) {
        // 目标不存在
      }
      fs.renameSync(tmp, p);
    }
  }

  /**
   * 取 preferences 实例，**强制从持久化文件重新装载**。
   *
   * ⚠️ 这里是跨进程一致性成立的前提：官方文档明确，`getPreferences` 首次调用后
   * 返回的实例会被**进程内缓存**，后续调用「will be read from the cache instead of
   * from the persistent file」。元服务的 UIAbility 与 FormExtensionAbility 是两个
   * 独立进程，各持一份缓存 —— 若不绕开缓存，本进程永远读不到对方写入的
   * `data_version` 与 meta，「跨进程新鲜度」形同虚设。
   * 故每次取用前先移除缓存，强制回读持久化文件。
   */
  private static async pref(ctx: common.Context): Promise<preferences.Preferences> {
    try {
      preferences.removePreferencesFromCacheSync(ctx, PREF_META);
    } catch (e) {
      // 尚未缓存时忽略
    }
    return await preferences.getPreferences(ctx, PREF_META);
  }

  private static async readVersion(ctx: common.Context): Promise<number> {
    try {
      const p = await StoreService.pref(ctx);
      const raw = await p.get(KEY_VERSION, '0');
      const n = Number(raw);
      return Number.isNaN(n) ? 0 : n;
    } catch (e) {
      return 0;
    }
  }

  private static async writeVersion(ctx: common.Context, v: number): Promise<void> {
    try {
      const p = await StoreService.pref(ctx);
      await p.put(KEY_VERSION, String(v));
      await p.flush();
    } catch (e) {
      // 版本号写失败只影响跨进程新鲜度，不影响本进程正确性
    }
  }

  /**
   * 使 meta 内存副本失效。
   * 不预读全部键（`preferences.getAll()` 返回 `Object`，ArkTS 禁止索引访问），
   * 改为失效后由 `getMeta` 按需回读并做负缓存 —— 键不存在时也缓存空串，
   * 避免同一快照内反复读盘。
   */
  private static resetMetaCache(): void {
    StoreService.metaCache = new Map<string, string>();
  }

  /* ---------------- 装载 ---------------- */

  private static async load(ctx: common.Context): Promise<void> {
    if (StoreService.loading !== null) {
      await StoreService.loading;
      return;
    }
    StoreService.loading = StoreService.loadInternal(ctx);
    try {
      await StoreService.loading;
    } finally {
      StoreService.loading = null;
    }
  }

  private static async loadInternal(ctx: common.Context): Promise<void> {
    const listsText = StoreService.readText(ctx, F_LISTS);
    StoreService.lists = [];
    if (listsText.length > 0) {
      try {
        const doc = JSON.parse(listsText) as ListsDoc;
        if (doc.lists !== undefined) {
          StoreService.lists = doc.lists;
        }
      } catch (e) {
        StoreService.lists = [];
      }
    }
    const tasksText = StoreService.readText(ctx, F_TASKS);
    StoreService.tasks = [];
    if (tasksText.length > 0) {
      try {
        const doc = JSON.parse(tasksText) as TasksDoc;
        if (doc.tasks !== undefined) {
          StoreService.tasks = doc.tasks;
        }
      } catch (e) {
        StoreService.tasks = [];
      }
    }
    const logsText = StoreService.readText(ctx, F_LOGS);
    StoreService.logs = [];
    StoreService.nextLogId = 1;
    // 结构演进兜底：V1.0.0 起新增 deletedAt（回收站软删标记）。
    // 旧版 tasks.json 里没有该字段，JSON.parse 出来是 undefined —— 直接参与
    // `deletedAt > 0` 比较会得到不确定结果，也会污染导出/导入。
    // 统一归一化为数值：缺失 → Number(undefined)=NaN、非法/负数一律归 0。
    for (const t of StoreService.tasks) {
      const d = Number(t.deletedAt);
      if (Number.isNaN(d) || d < 0) {
        t.deletedAt = 0;
      }
    }
    if (logsText.length > 0) {
      try {
        const doc = JSON.parse(logsText) as LogsDoc;
        if (doc.logs !== undefined) {
          StoreService.logs = doc.logs;
        }
        if (doc.nextId !== undefined) {
          StoreService.nextLogId = doc.nextId;
        }
      } catch (e) {
        StoreService.logs = [];
        StoreService.nextLogId = 1;
      }
    }
    await StoreService.resetMetaCache();
    StoreService.dataVersion = await StoreService.readVersion(ctx);
    StoreService.lastCheckMs = Date.now();
    StoreService.loaded = true;
  }

  /** 所有读写入口的前置：确保已装载且缓存与磁盘版本一致 */
  private static async ready(ctx: common.Context): Promise<void> {
    if (!StoreService.loaded) {
      await StoreService.load(ctx);
      return;
    }
    // 本进程有未落盘改动时必须先落盘，再比对版本。
    // 否则：若此时另一进程（卡片进程）恰好递增了 data_version，
    // 下面的重载会用磁盘状态覆盖内存，丢掉用户刚做出的编辑，
    // 且随后的去抖落盘还会把这份已丢失的状态写回磁盘 —— 改动静默消失。
    // 先落盘则语义明确为「最后写入者胜」（整文档 LWW），不会丢本进程的意图。
    if (StoreService.dirty.length > 0) {
      await StoreService.flushNow(ctx);
      StoreService.lastCheckMs = Date.now();
      return;
    }
    const now = Date.now();
    if (now - StoreService.lastCheckMs < StoreService.VERSION_CHECK_MS) {
      return;
    }
    StoreService.lastCheckMs = now;
    const v = await StoreService.readVersion(ctx);
    if (v !== StoreService.dataVersion) {
      await StoreService.load(ctx);
    }
  }

  /* ---------------- 落盘（合并 + 去抖到同一事件循环末尾） ---------------- */

  private static mark(ctx: common.Context, file: string): void {
    if (StoreService.dirty.indexOf(file) < 0) {
      StoreService.dirty.push(file);
    }
    if (StoreService.flushTimer !== -1) {
      return;
    }
    StoreService.flushTimer = setTimeout(() => {
      StoreService.flushTimer = -1;
      StoreService.flush(ctx).catch(() => {
      });
    }, 0);
  }

  private static async flush(ctx: common.Context): Promise<void> {
    if (StoreService.dirty.length === 0) {
      return;
    }
    const files = StoreService.dirty;
    StoreService.dirty = [];
    if (files.indexOf(F_LISTS) >= 0) {
      const doc: ListsDoc = { v: DOC_V, lists: StoreService.lists };
      StoreService.writeText(ctx, F_LISTS, JSON.stringify(doc));
    }
    if (files.indexOf(F_TASKS) >= 0) {
      const doc: TasksDoc = { v: DOC_V, tasks: StoreService.tasks };
      StoreService.writeText(ctx, F_TASKS, JSON.stringify(doc));
    }
    if (files.indexOf(F_LOGS) >= 0) {
      const doc: LogsDoc = { v: DOC_V, nextId: StoreService.nextLogId, logs: StoreService.logs };
      StoreService.writeText(ctx, F_LOGS, JSON.stringify(doc));
    }
    StoreService.dataVersion = StoreService.dataVersion + 1;
    await StoreService.writeVersion(ctx, StoreService.dataVersion);
  }

  /** 立即落盘（导入等需要即时持久化的场景） */
  static async flushNow(ctx: common.Context): Promise<void> {
    if (StoreService.flushTimer !== -1) {
      clearTimeout(StoreService.flushTimer);
      StoreService.flushTimer = -1;
    }
    await StoreService.flush(ctx);
  }

  /* ---------------- meta（preferences） ---------------- */

  /**
   * 写 meta。与三个 JSON 文档共享同一套跨进程新鲜度：
   * meta 与 `data_version` 在同一次 flush 中原子提交，另一个进程比对版本号即可发现。
   * 否则像 `cal_sync_on` 这类开关的变更不会被卡片进程感知。
   */
  static async setMeta(ctx: common.Context, key: string, value: string): Promise<void> {
    try {
      await StoreService.ready(ctx);
      const next = StoreService.dataVersion + 1;
      const p = await StoreService.pref(ctx);
      await p.put(key, value);
      await p.put(KEY_VERSION, String(next));
      await p.flush();
      StoreService.metaCache.set(key, value);
      StoreService.dataVersion = next;
      StoreService.lastCheckMs = Date.now();
    } catch (e) {
      // meta 写失败静默：与日志同级健壮性要求，绝不中断主流程
    }
  }

  /** 读 meta：先经 ready 做跨进程新鲜度比对，再查内存副本；未命中才回读持久化文件 */
  static async getMeta(ctx: common.Context, key: string): Promise<string> {
    try {
      await StoreService.ready(ctx);
      const cached = StoreService.metaCache.get(key);
      if (cached !== undefined) {
        return cached;
      }
      const p = await StoreService.pref(ctx);
      const raw = await p.get(key, '');
      let value = '';
      if (typeof raw === 'string') {
        value = raw;
      } else if (raw !== undefined && raw !== null) {
        value = String(raw);
      }
      StoreService.metaCache.set(key, value);
      return value;
    } catch (e) {
      return '';
    }
  }

  /**
   * 同步读 meta —— 仅供**必须同步返回**的场景使用（目前只有卡片进程的
   * `EntryFormAbility.onAddForm`：它必须同步交出占位数据，而占位数据里的卡片
   * 外观必须与用户设置一致）。
   *
   * 与 `getMeta` 读同一份 preferences：先移除进程内缓存再走 `getPreferencesSync`
   * 回读持久化文件，保证读到界面进程最近写入的值；未装载也无需预热，读不到时
   * 返回空串由调用方按默认值处理。高频路径请继续用异步 `getMeta`。
   */
  static getMetaSync(ctx: common.Context, key: string): string {
    try {
      preferences.removePreferencesFromCacheSync(ctx, PREF_META);
      const p = preferences.getPreferencesSync(ctx, { name: PREF_META });
      const raw: preferences.ValueType = p.getSync(key, '');
      return typeof raw === 'string' ? raw : '';
    } catch (e) {
      return '';
    }
  }

  /* ---------------- 同步日志 ---------------- */

  /** 追加一条同步日志（最新 LOG_KEEP 条之外淘汰）；日志失败不影响主流程 */
  static async addLog(ctx: common.Context, level: string, message: string): Promise<void> {
    try {
      await StoreService.ready(ctx);
      const row: SyncLogRow = {
        id: StoreService.nextLogId, ts: Date.now(), level: level, message: message
      };
      StoreService.nextLogId = StoreService.nextLogId + 1;
      StoreService.logs.push(row);
      while (StoreService.logs.length > LOG_KEEP) {
        StoreService.logs.shift();
      }
      StoreService.mark(ctx, F_LOGS);
    } catch (e) {
      // 日志写不进去时静默，绝不影响同步主流程
    }
  }

  /** 同步日志（新→旧） */
  static async getLogs(ctx: common.Context, limit: number): Promise<SyncLogRow[]> {
    await StoreService.ready(ctx);
    const rows: SyncLogRow[] = [];
    for (let i = StoreService.logs.length - 1; i >= 0 && rows.length < limit; i--) {
      rows.push(StoreService.logs[i]);
    }
    return rows;
  }

  static async clearLogs(ctx: common.Context): Promise<void> {
    await StoreService.ready(ctx);
    StoreService.logs = [];
    StoreService.mark(ctx, F_LOGS);
  }

  /* ---------------- 清单 ---------------- */

  /** 全量替换微软侧清单 */
  static async replaceLists(ctx: common.Context, lists: MsTodoList[]): Promise<void> {
    await StoreService.ready(ctx);
    const next: ExportListRow[] = [];
    for (let i = 0; i < lists.length; i++) {
      next.push({
        id: lists[i].id,
        displayName: lists[i].displayName,
        wellKnown: lists[i].wellKnownListName ?? '',
        isLocal: 0,
        position: i
      });
    }
    StoreService.lists = next;
    StoreService.mark(ctx, F_LISTS);
  }

  /** 远端创建清单成功后落库，排在列表末尾 */
  static async addLocalList(ctx: common.Context, id: string, displayName: string): Promise<void> {
    await StoreService.ready(ctx);
    StoreService.lists.push({
      id: id, displayName: displayName, wellKnown: '', isLocal: 0,
      position: StoreService.lists.length
    });
    StoreService.mark(ctx, F_LISTS);
  }

  /** 删除不在给定 id 集合中的微软清单，并连带删除其任务；返回被删任务行（供清理日历事件） */
  static async removeListsNotIn(ctx: common.Context, keepIds: string[]): Promise<TodoTaskRow[]> {
    await StoreService.ready(ctx);
    const orphanTasks: TodoTaskRow[] = [];
    if (keepIds.length === 0) {
      return orphanTasks;
    }
    const keptTasks: TodoTaskRow[] = [];
    for (const t of StoreService.tasks) {
      if (keepIds.indexOf(t.listId) < 0) {
        orphanTasks.push(t);
      } else {
        keptTasks.push(t);
      }
    }
    StoreService.tasks = keptTasks;
    const keptLists: ExportListRow[] = [];
    for (const l of StoreService.lists) {
      if (keepIds.indexOf(l.id) >= 0) {
        keptLists.push(l);
      }
    }
    StoreService.lists = keptLists;
    StoreService.mark(ctx, F_LISTS);
    StoreService.mark(ctx, F_TASKS);
    return orphanTasks;
  }

  /** 清单行（按 position 排序），统计来自任务表 */
  static async getLists(ctx: common.Context): Promise<TodoListRow[]> {
    await StoreService.ready(ctx);
    const ordered = StoreService.lists.slice();
    ordered.sort((a: ExportListRow, b: ExportListRow) => a.position - b.position);
    const lists: TodoListRow[] = [];
    for (const l of ordered) {
      lists.push({
        id: l.id,
        displayName: l.displayName,
        wellKnown: l.wellKnown,
        activeCount: 0,
        dueSoonCount: 0
      });
    }
    const soonCutoff = Date.now() + 3 * 86400000;
    for (const t of StoreService.tasks) {
      if (t.status === 'completed' || t.deletedAt > 0) {
        continue;
      }
      for (const l of lists) {
        if (l.id === t.listId) {
          l.activeCount++;
          if (t.dueMs > 0 && t.dueMs <= soonCutoff) {
            l.dueSoonCount++;
          }
          break;
        }
      }
    }
    return lists;
  }

  /* ---------------- 任务 ---------------- */

  private static indexOfTask(id: string): number {
    for (let i = 0; i < StoreService.tasks.length; i++) {
      if (StoreService.tasks[i].id === id) {
        return i;
      }
    }
    return -1;
  }

  /** 用远端任务 upsert 单行；保留 eventId/pendingOp/calHidden/myDay/calOn。clearPending 用于冲突时远端胜出 */
  static async applyRemoteTask(ctx: common.Context, listId: string, listName: string,
    t: MsTask, clearPending: boolean): Promise<void> {
    await StoreService.ready(ctx);
    const dueMs = TimeUtil.dueMsFromGraph(t.dueDateTime);
    const recur = RecurUtil.ruleFromGraph(t.recurType ?? '', t.recurInterval ?? 1, t.recurDays ?? []);
    const idx = StoreService.indexOfTask(t.id);
    if (idx < 0) {
      const row: TodoTaskRow = {
        id: t.id,
        listId: listId,
        listName: listName,
        title: t.title,
        status: t.status,
        importance: t.importance ?? 'normal',
        dueMs: dueMs,
        dueMin: t.dueMin !== undefined ? t.dueMin : -1,
        lastModified: t.lastModifiedDateTime ?? '',
        eventId: 0,
        etag: t.etag ?? '',
        pendingOp: OP_NONE,
        localEditedAt: 0,
        createdAt: Date.now(),
        projTitle: '',
        projDueMs: 0,
        calHidden: 0,
        notes: t.bodyContent ?? '',
        steps: t.steps !== undefined ? StepUtil.encode(t.steps) : '[]',
        recur: recur,
        myDay: 0,
        calOn: 1,
        completedAt: t.status === 'completed'
          ? (TimeUtil.parseMs(t.lastModifiedDateTime ?? '') || Date.now()) : 0,
        remindMs: TimeUtil.remindMsFromGraph(t.reminderDateTime, t.isReminderOn),
        deletedAt: 0
      };
      StoreService.tasks.push(row);
      StoreService.mark(ctx, F_TASKS);
      return;
    }
    const existing = StoreService.tasks[idx];
    existing.listId = listId;
    existing.listName = listName;
    existing.title = t.title;
    existing.status = t.status;
    existing.importance = t.importance ?? existing.importance;
    existing.dueMs = dueMs;
    existing.dueMin = t.dueMin !== undefined ? t.dueMin : existing.dueMin;
    existing.lastModified = t.lastModifiedDateTime ?? existing.lastModified;
    existing.etag = t.etag ?? existing.etag;
    // 完成时刻兜底：远端新完成且本地无值 → 用远端最近修改时间近似
    if (t.status === 'completed' && existing.completedAt <= 0) {
      existing.completedAt = TimeUtil.parseMs(t.lastModifiedDateTime ?? '') || Date.now();
    }
    if (t.bodyContent !== undefined) {
      existing.notes = t.bodyContent;
    }
    if (t.steps !== undefined) {
      existing.steps = StepUtil.encode(t.steps);
    }
    existing.recur = recur;
    if (clearPending) {
      existing.pendingOp = OP_NONE;
    }
    StoreService.mark(ctx, F_TASKS);
  }

  /** 全量对账：删除该清单下不在 keepIds 里、且没有待推送操作的行；返回被删行 */
  static async removeTasksNotIn(ctx: common.Context, listId: string,
    keepIds: Set<string>): Promise<TodoTaskRow[]> {
    await StoreService.ready(ctx);
    const removed: TodoTaskRow[] = [];
    const kept: TodoTaskRow[] = [];
    for (const row of StoreService.tasks) {
      if (row.listId === listId && !keepIds.has(row.id) && row.pendingOp === OP_NONE) {
        removed.push(row);
      } else {
        kept.push(row);
      }
    }
    if (removed.length > 0) {
      StoreService.tasks = kept;
      StoreService.mark(ctx, F_TASKS);
    }
    return removed;
  }

  /** 硬删一行（推送删除完成时用）；返回被删行供清理日历事件 */
  static async purgeTask(ctx: common.Context, id: string): Promise<TodoTaskRow | null> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTask(id);
    if (idx < 0) {
      return null;
    }
    const row = StoreService.tasks[idx];
    StoreService.tasks.splice(idx, 1);
    StoreService.mark(ctx, F_TASKS);
    return row;
  }

  static async getTaskRow(ctx: common.Context, id: string): Promise<TodoTaskRow | null> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTask(id);
    return idx < 0 ? null : StoreService.tasks[idx];
  }

  /** 指定清单全部任务（按截止日升序；不含回收站行） */
  static async getTasksOfList(ctx: common.Context, listId: string): Promise<TodoTaskRow[]> {
    await StoreService.ready(ctx);
    const rows: TodoTaskRow[] = [];
    for (const t of StoreService.tasks) {
      if (t.listId === listId && t.deletedAt === 0) {
        rows.push(t);
      }
    }
    rows.sort((a: TodoTaskRow, b: TodoTaskRow) => a.dueMs - b.dueMs);
    return rows;
  }

  /**
   * 全部任务 —— **不含回收站行**（清单/我的一天/今日事/统计/卡片/日历投影/导出
   * 全部走这里，因此删除任务天然从这些地方消失）。
   * 需要连回收站一起看的场景用 `allTasksWithTrash`。
   */
  static async getAllTasks(ctx: common.Context): Promise<TodoTaskRow[]> {
    await StoreService.ready(ctx);
    const rows: TodoTaskRow[] = [];
    for (const t of StoreService.tasks) {
      if (t.deletedAt === 0) {
        rows.push(t);
      }
    }
    return rows;
  }

  /** 全部任务（含回收站行；内部对账/清理用） */
  static async allTasksWithTrash(ctx: common.Context): Promise<TodoTaskRow[]> {
    await StoreService.ready(ctx);
    return StoreService.tasks.slice();
  }

  /** 全部清单原始行（含 position；导出用） */
  static async exportAllLists(ctx: common.Context): Promise<ExportListRow[]> {
    await StoreService.ready(ctx);
    const ordered = StoreService.lists.slice();
    ordered.sort((a: ExportListRow, b: ExportListRow) => a.position - b.position);
    const rows: ExportListRow[] = [];
    for (const l of ordered) {
      rows.push({
        id: l.id, displayName: l.displayName, wellKnown: l.wellKnown,
        isLocal: 0, position: l.position
      });
    }
    return rows;
  }

  /* ---------------- 我的一天 / 今日事 ---------------- */

  /** 我的一天（本地标记）：未完成 且（今天截止 或 已加入我的一天） */
  static async getMyDayTasks(ctx: common.Context): Promise<TodoTaskRow[]> {
    const all = await StoreService.getAllTasks(ctx);
    const today = TimeUtil.dayStart(Date.now());
    const rows: TodoTaskRow[] = [];
    for (const t of all) {
      if (t.status === 'completed') {
        continue;
      }
      if (t.myDay === 1 || (t.dueMs > 0 && t.dueMs === today)) {
        rows.push(t);
      }
    }
    rows.sort((a: TodoTaskRow, b: TodoTaskRow) => {
      const da = a.dueMs > 0 ? a.dueMs : Number.MAX_SAFE_INTEGER;
      const db = b.dueMs > 0 ? b.dueMs : Number.MAX_SAFE_INTEGER;
      return da - db;
    });
    return rows;
  }

  /** 我的一天全部（含已完成）：范围内任务（我的一天标记 或 今天截止） */
  static async getMyDayAll(ctx: common.Context): Promise<TodoTaskRow[]> {
    const all = await StoreService.getAllTasks(ctx);
    const today = TimeUtil.dayStart(Date.now());
    const rows: TodoTaskRow[] = [];
    for (const t of all) {
      if (t.myDay === 1 || (t.dueMs > 0 && t.dueMs === today)) {
        rows.push(t);
      }
    }
    return rows;
  }

  /** 今日已完成数量：范围内任务（我的一天标记 或 今天截止）已完成数 */
  static async getMyDayDoneToday(ctx: common.Context): Promise<number> {
    const all = await StoreService.getAllTasks(ctx);
    const today = TimeUtil.dayStart(Date.now());
    let n = 0;
    for (const t of all) {
      if (t.status !== 'completed') {
        continue;
      }
      if (t.myDay === 1 || (t.dueMs > 0 && t.dueMs === today)) {
        n++;
      }
    }
    return n;
  }

  /** 今日事概览：今日截止、已逾期、我的一天（均只计未完成）+ 基础进度 */
  static async getTodayOverview(ctx: common.Context): Promise<TodayOverview> {
    const all = await StoreService.getAllTasks(ctx);
    const today = TimeUtil.dayStart(Date.now());
    let dueToday = 0;
    let overdue = 0;
    let myDay = 0;
    let done = 0;
    let total = 0;
    for (const t of all) {
      const inScope = t.myDay === 1 || (t.dueMs > 0 && t.dueMs <= today);
      if (!inScope) {
        continue;
      }
      total++;
      if (t.status === 'completed') {
        done++;
        continue;
      }
      if (t.dueMs > 0 && t.dueMs < today) {
        overdue++;
      } else if (t.dueMs > 0 && t.dueMs === today) {
        dueToday++;
      }
      if (t.myDay === 1) {
        myDay++;
      }
    }
    const overview: TodayOverview = {
      dueToday: dueToday, overdue: overdue, myDay: myDay, done: done, total: total
    };
    return overview;
  }

  /** 今日事列表：今日截止 + 已逾期 + 我的一天（未完成优先，按截止日升序） */
  static async getTodayTasks(ctx: common.Context): Promise<TodoTaskRow[]> {
    const all = await StoreService.getAllTasks(ctx);
    const today = TimeUtil.dayStart(Date.now());
    const rows: TodoTaskRow[] = [];
    for (const t of all) {
      if (t.status === 'completed') {
        continue;
      }
      if (t.myDay === 1 || (t.dueMs > 0 && t.dueMs <= today)) {
        rows.push(t);
      }
    }
    rows.sort((a: TodoTaskRow, b: TodoTaskRow) => {
      const da = a.dueMs > 0 ? a.dueMs : Number.MAX_SAFE_INTEGER;
      const db = b.dueMs > 0 ? b.dueMs : Number.MAX_SAFE_INTEGER;
      return da - db;
    });
    return rows;
  }

  /** 基础统计：全部/待完成/已完成、完成率、按清单分布（无每周回顾、趋势与激励） */
  static async getBasicStats(ctx: common.Context): Promise<BasicStats> {
    const all = await StoreService.getAllTasks(ctx);
    const lists = await StoreService.getLists(ctx);
    const map = new Map<string, ListStat>();
    for (const l of lists) {
      map.set(l.id, { listId: l.id, listName: l.displayName, active: 0, completed: 0 });
    }
    let active = 0;
    let completed = 0;
    for (const t of all) {
      const stat = map.get(t.listId);
      if (t.status === 'completed') {
        completed++;
        if (stat !== undefined) {
          stat.completed++;
        }
      } else {
        active++;
        if (stat !== undefined) {
          stat.active++;
        }
      }
    }
    const byList: ListStat[] = [];
    map.forEach((v: ListStat) => {
      if (v.active > 0 || v.completed > 0) {
        byList.push(v);
      }
    });
    byList.sort((a: ListStat, b: ListStat) => b.active - a.active);
    const total = active + completed;
    const stats: BasicStats = {
      total: total, active: active, completed: completed,
      rate: total > 0 ? Math.round(completed * 100 / total) : 0,
      byList: byList
    };
    return stats;
  }

  /* ---------------- 推送队列 ---------------- */

  /** 待推送队列（可按清单过滤） */
  static async getPendingTasks(ctx: common.Context, listId: string): Promise<TodoTaskRow[]> {
    await StoreService.ready(ctx);
    const rows: TodoTaskRow[] = [];
    for (const t of StoreService.tasks) {
      if (t.pendingOp === OP_NONE) {
        continue;
      }
      if (listId.length > 0 && t.listId !== listId) {
        continue;
      }
      rows.push(t);
    }
    return rows;
  }

  /** 本地新建：先落库，标记为待推送新建 */
  static async insertLocalTask(ctx: common.Context, listId: string, listName: string,
    draft: TaskDraft): Promise<TodoTaskRow> {
    await StoreService.ready(ctx);
    const row: TodoTaskRow = {
      id: `local-${util.generateRandomUUID(true)}`,
      listId: listId,
      listName: listName,
      title: draft.title,
      status: 'notStarted',
      importance: importanceFromPriority(draft.priority !== undefined ? draft.priority : 1),
      dueMs: draft.dueMs,
      dueMin: draft.dueMin !== undefined ? draft.dueMin : -1,
      lastModified: '',
      eventId: 0,
      etag: '',
      pendingOp: OP_CREATE,
      localEditedAt: Date.now(),
      createdAt: Date.now(),
      projTitle: '',
      projDueMs: 0,
      calHidden: 0,
      notes: draft.notes,
      steps: StepUtil.encode(draft.steps),
      recur: draft.recur,
      myDay: draft.myDay ? 1 : 0,
      calOn: draft.calOn ? 1 : 0,
      completedAt: 0,
      remindMs: 0,
      deletedAt: 0
    };
    StoreService.tasks.push(row);
    StoreService.mark(ctx, F_TASKS);
    StoreService.fireTaskDataChanged();
    return row;
  }

  /**
   * 本地编辑。标题/状态/截止/备注/步骤/重复/优先级/截止时刻为可同步字段 → 打待推送队列；
   * calOn/myDay 仅本地生效，不打队列。重新开启日历同步或改期会撤销「不落日历」标记。
   */
  static async editLocalTask(ctx: common.Context, id: string, patch: LocalTaskPatch): Promise<void> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTask(id);
    if (idx < 0) {
      return;
    }
    const row = StoreService.tasks[idx];
    const syncable = patch.title !== undefined || patch.status !== undefined
      || patch.dueMs !== undefined || patch.notes !== undefined || patch.steps !== undefined
      || patch.recur !== undefined || patch.importance !== undefined || patch.remindMs !== undefined
      || patch.dueMin !== undefined;
    if (syncable) {
      row.pendingOp = row.pendingOp === OP_CREATE ? OP_CREATE : OP_UPDATE;
      row.localEditedAt = Date.now();
    }
    if (patch.title !== undefined) {
      row.title = patch.title;
    }
    if (patch.status !== undefined) {
      row.status = patch.status;
      // 完成时刻：标记完成时记录，取消完成清零
      if (patch.status === 'completed') {
        if (row.completedAt <= 0) {
          row.completedAt = Date.now();
        }
      } else {
        row.completedAt = 0;
      }
    }
    if (patch.dueMs !== undefined) {
      row.dueMs = patch.dueMs;
      if (patch.dueMs > 0) {
        row.calHidden = 0;
      }
      if (patch.dueMs <= 0 && patch.dueMin === undefined) {
        row.dueMin = -1;
      }
    }
    if (patch.dueMin !== undefined) {
      row.dueMin = patch.dueMin;
    }
    if (patch.notes !== undefined) {
      row.notes = patch.notes;
    }
    if (patch.steps !== undefined) {
      row.steps = StepUtil.encode(patch.steps);
    }
    if (patch.recur !== undefined) {
      row.recur = patch.recur;
    }
    if (patch.importance !== undefined) {
      row.importance = patch.importance;
    }
    if (patch.remindMs !== undefined) {
      row.remindMs = patch.remindMs;
    }
    if (patch.myDay !== undefined) {
      row.myDay = patch.myDay ? 1 : 0;
    }
    if (patch.calOn !== undefined) {
      row.calOn = patch.calOn ? 1 : 0;
      if (patch.calOn) {
        row.calHidden = 0;
      }
    }
    StoreService.mark(ctx, F_TASKS);
    StoreService.fireTaskDataChanged();
  }

  /**
   * 删除 = **移入回收站**（软删，V1.0.0 新增，对照完整 App 的回收站口径）。
   *
   * - 只打 `deletedAt` 标记，不推微软、不改远端：任务立刻从清单、我的一天、
   *   今日事、统计、卡片与日历投影中消失，但在回收站里保留 30 天，恢复零成本；
   * - 未推送的新建行保留 CREATE 标记：恢复后继续按原计划推送（与完整 App 一致）；
   * - 若此前已打过删除标记（edge：彻底删除后又走到这里），撤销该标记。
   *
   * 真正的「彻底删除」见 purgeFromTrash。
   */
  static async softDeleteTask(ctx: common.Context, id: string): Promise<TodoTaskRow | null> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTask(id);
    if (idx < 0) {
      return null;
    }
    const row = StoreService.tasks[idx];
    if (row.deletedAt > 0) {
      return row;
    }
    row.deletedAt = Date.now();
    row.localEditedAt = Date.now();
    if (row.pendingOp === OP_DELETE) {
      row.pendingOp = OP_NONE;
    }
    StoreService.mark(ctx, F_TASKS);
    StoreService.fireTaskDataChanged();
    return row;
  }

  /**
   * 回收站行（deletedAt>0，新→旧）。
   *
   * 已打 `pendingOp=delete` 的行是等推送的墓碑（purgeFromTrash 对远端任务只标记
   * 不删行），用户视角已彻底删除，故不再返回 —— 否则「彻底删除/清空」后一重查
   * 就『复活』。行本身仍在库中，getPendingTasks 仍会入队，推送成功后 purgeTask
   * 物理删行。
   */
  static async getTrashedTasks(ctx: common.Context): Promise<TodoTaskRow[]> {
    await StoreService.ready(ctx);
    const rows: TodoTaskRow[] = [];
    for (const t of StoreService.tasks) {
      if (t.deletedAt > 0 && t.pendingOp !== OP_DELETE) {
        rows.push(t);
      }
    }
    rows.sort((a: TodoTaskRow, b: TodoTaskRow) => b.deletedAt - a.deletedAt);
    return rows;
  }

  /** 从回收站恢复：清 deletedAt；尚未推送的删除标记一并撤销 */
  static async restoreTask(ctx: common.Context, id: string): Promise<TodoTaskRow | null> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTask(id);
    if (idx < 0) {
      return null;
    }
    const row = StoreService.tasks[idx];
    row.deletedAt = 0;
    row.localEditedAt = Date.now();
    if (row.pendingOp === OP_DELETE) {
      row.pendingOp = OP_NONE;
    }
    StoreService.mark(ctx, F_TASKS);
    StoreService.fireTaskDataChanged();
    return row;
  }

  /**
   * 彻底删除：远端任务打删除标记（下轮同步推送后物理删行）；本地/未推送新建直接删行。
   */
  static async purgeFromTrash(ctx: common.Context, id: string): Promise<void> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTask(id);
    if (idx < 0) {
      return;
    }
    const row = StoreService.tasks[idx];
    if (row.pendingOp === OP_CREATE || id.startsWith('local-')) {
      StoreService.tasks.splice(idx, 1);
      StoreService.mark(ctx, F_TASKS);
      StoreService.fireTaskDataChanged();
      return;
    }
    row.pendingOp = OP_DELETE;
    row.localEditedAt = Date.now();
    StoreService.mark(ctx, F_TASKS);
    StoreService.fireTaskDataChanged();
  }

  /**
   * 启动清理：回收站超过 TRASH_KEEP_DAYS 天的行 —— 远端行打删除标记等推送，
   * 本地行直接删；返回清理条数。由根页 bootstrap 调用。
   */
  static async cleanupExpiredTrash(ctx: common.Context): Promise<number> {
    await StoreService.ready(ctx);
    const cutoff = Date.now() - TRASH_KEEP_DAYS * 86400000;
    const expired: string[] = [];
    for (const t of StoreService.tasks) {
      if (t.deletedAt > 0 && t.pendingOp !== OP_DELETE && t.deletedAt <= cutoff) {
        expired.push(t.id);
      }
    }
    for (const id of expired) {
      await StoreService.purgeFromTrash(ctx, id);
    }
    if (expired.length > 0) {
      await StoreService.addLog(ctx, 'info',
        `回收站自动清理 ${expired.length} 项（已超过 ${TRASH_KEEP_DAYS} 天）`);
    }
    return expired.length;
  }

  /** 推送成功：记录服务端 etag/lastModified 并清掉队列标记 */
  static async afterPush(ctx: common.Context, id: string, etag: string, lastModified: string): Promise<void> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTask(id);
    if (idx < 0) {
      return;
    }
    const row = StoreService.tasks[idx];
    row.etag = etag;
    row.lastModified = lastModified;
    row.pendingOp = OP_NONE;
    StoreService.mark(ctx, F_TASKS);
  }

  /** 新建推送成功：用远端 id 替换本地临时 id */
  static async afterCreatePush(ctx: common.Context, localId: string, remote: MsTask): Promise<void> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTask(localId);
    if (idx < 0) {
      return;
    }
    const row = StoreService.tasks[idx];
    row.id = remote.id;
    row.etag = remote.etag ?? '';
    row.lastModified = remote.lastModifiedDateTime ?? '';
    row.pendingOp = OP_NONE;
    StoreService.mark(ctx, F_TASKS);
  }

  /* ---------------- 日历投影元数据 ---------------- */

  static async setEventId(ctx: common.Context, taskId: string, eventId: number): Promise<void> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTask(taskId);
    if (idx < 0) {
      return;
    }
    StoreService.tasks[idx].eventId = eventId;
    StoreService.mark(ctx, F_TASKS);
  }

  /** 记录最近一次成功投影到系统日历的内容（日历回流的 diff 基准） */
  static async setProj(ctx: common.Context, taskId: string, title: string, dueMs: number): Promise<void> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTask(taskId);
    if (idx < 0) {
      return;
    }
    StoreService.tasks[idx].projTitle = title;
    StoreService.tasks[idx].projDueMs = dueMs;
    StoreService.mark(ctx, F_TASKS);
  }

  static async setCalHidden(ctx: common.Context, taskId: string, hidden: boolean): Promise<void> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTask(taskId);
    if (idx < 0) {
      return;
    }
    StoreService.tasks[idx].calHidden = hidden ? 1 : 0;
    StoreService.mark(ctx, F_TASKS);
  }

  /** 交接包导入：按微软任务 id 回填本地偏好（只写本地字段，不动云端字段与推送队列） */
  static async applyHandoffPref(ctx: common.Context, id: string, myDay: number, calOn: number,
    calHidden: number, dueMin: number, completedAt: number): Promise<void> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTask(id);
    if (idx < 0) {
      return;
    }
    const row = StoreService.tasks[idx];
    row.myDay = myDay;
    row.calOn = calOn;
    row.calHidden = calHidden;
    row.dueMin = dueMin;
    if (completedAt > 0) {
      row.completedAt = completedAt;
    }
    StoreService.mark(ctx, F_TASKS);
  }

  /** 交接包导出：取全部任务的本地偏好 */
  static async allTasks(ctx: common.Context): Promise<TodoTaskRow[]> {
    return StoreService.getAllTasks(ctx);
  }

  /** 清空日历投影映射（停止同步并清理投影后调用） */
  static async resetCalendarProjection(ctx: common.Context): Promise<void> {
    await StoreService.ready(ctx);
    for (const t of StoreService.tasks) {
      t.eventId = 0;
      t.projTitle = '';
      t.projDueMs = 0;
      t.calHidden = 0;
    }
    StoreService.mark(ctx, F_TASKS);
  }

  /** 清空本地缓存（登出/重置用） */
  static async clearAll(ctx: common.Context): Promise<void> {
    await StoreService.ready(ctx);
    StoreService.lists = [];
    StoreService.tasks = [];
    StoreService.logs = [];
    StoreService.nextLogId = 1;
    try {
      const p = await StoreService.pref(ctx);
      await p.clear();
      await p.flush();
      StoreService.resetMetaCache();
    } catch (e) {
      // preferences 清空失败不阻塞本地数据清空
    }
    StoreService.dataVersion = 0;
    await StoreService.writeVersion(ctx, 0);
    StoreService.lastCheckMs = Date.now();
    StoreService.writeText(ctx, F_LISTS, JSON.stringify({ v: DOC_V, lists: [] } as ListsDoc));
    StoreService.writeText(ctx, F_TASKS, JSON.stringify({ v: DOC_V, tasks: [] } as TasksDoc));
    StoreService.writeText(ctx, F_LOGS,
      JSON.stringify({ v: DOC_V, nextId: 1, logs: [] } as LogsDoc));
  }

  /**
   * 备份导入（全成全败）。
   * 无数据库事务可用，改用「快照 + 失败回滚」保证原子性：
   * replace=true 覆盖；false 按 id 并集 + localEditedAt LWW。
   */
  static async importBackup(ctx: common.Context, lists: ExportListRow[], tasks: TodoTaskRow[],
    replace: boolean): Promise<ImportResult> {
    await StoreService.ready(ctx);
    const listsSnapshot = JSON.stringify(StoreService.lists);
    const tasksSnapshot = JSON.stringify(StoreService.tasks);
    let addedLists = 0;
    let addedTasks = 0;
    let updatedTasks = 0;
    const skipped = 0;
    try {
      if (replace) {
        StoreService.tasks = [];
        StoreService.lists = [];
      }
      for (const l of lists) {
        const idx = StoreService.indexOfList(l.id);
        const row: ExportListRow = {
          id: l.id, displayName: l.displayName, wellKnown: l.wellKnown,
          isLocal: 0, position: l.position
        };
        if (idx < 0) {
          StoreService.lists.push(row);
        } else {
          StoreService.lists[idx] = row;
        }
        addedLists++;
      }
      for (const t of tasks) {
        const idx = replace ? -1 : StoreService.indexOfTask(t.id);
        if (idx < 0) {
          StoreService.tasks.push(t);
          addedTasks++;
        } else if (t.localEditedAt > StoreService.tasks[idx].localEditedAt) {
          const target = StoreService.tasks[idx];
          target.listId = t.listId;
          target.listName = t.listName;
          target.title = t.title;
          target.status = t.status;
          target.importance = t.importance;
          target.dueMs = t.dueMs;
          target.dueMin = t.dueMin;
          target.notes = t.notes;
          target.steps = t.steps;
          target.recur = t.recur;
          target.myDay = t.myDay;
          target.calOn = t.calOn;
          target.completedAt = t.completedAt;
          target.deletedAt = t.deletedAt;
          target.localEditedAt = t.localEditedAt;
          updatedTasks++;
        }
      }
    } catch (e) {
      StoreService.lists = JSON.parse(listsSnapshot) as ExportListRow[];
      StoreService.tasks = JSON.parse(tasksSnapshot) as TodoTaskRow[];
      throw e as Error;
    }
    StoreService.mark(ctx, F_LISTS);
    StoreService.mark(ctx, F_TASKS);
    await StoreService.flushNow(ctx);
    StoreService.fireTaskDataChanged();
    const result: ImportResult = {
      addedLists: addedLists, addedTasks: addedTasks, updatedTasks: updatedTasks,
      totalTasks: tasks.length, skippedAppOnly: skipped
    };
    return result;
  }

  private static indexOfList(id: string): number {
    for (let i = 0; i < StoreService.lists.length; i++) {
      if (StoreService.lists[i].id === id) {
        return i;
      }
    }
    return -1;
  }

  /** 触发任务数据变化钩子（失败静默） */
  static fireTaskDataChanged(): void {
    if (StoreService.onTaskDataChanged !== null) {
      try {
        StoreService.onTaskDataChanged();
      } catch (e) {
        // 卡片刷新失败不影响数据操作
      }
    }
  }
}

/** 任务行 → 弹窗草稿（编辑回填用） */
export function rowToDraft(t: TodoTaskRow): TaskDraft {
  const draft: TaskDraft = {
    title: t.title,
    dueMs: t.dueMs,
    recur: t.recur,
    notes: t.notes,
    steps: StepUtil.decode(t.steps),
    calOn: t.calOn === 1,
    myDay: t.myDay === 1,
    priority: priorityFromImportance(t.importance),
    dueMin: t.dueMin !== undefined ? t.dueMin : -1
  };
  return draft;
}
