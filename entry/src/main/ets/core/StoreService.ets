import { preferences } from '@kit.ArkData';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { MsTodoList, MsTask, TodoListRow, TodoTaskRow, LocalTaskPatch, TaskDraft,
  SyncLogRow, TodayOverview, BasicStats, ListStat, TrashListRow,
  importanceFromPriority, priorityFromImportance,
  OP_NONE, OP_CREATE, OP_UPDATE, OP_DELETE } from '../model/TodoModels';
import { ExportListRow } from '../model/HandoffModels';
import { TimeUtil } from '../util/TimeUtil';
import { RecurUtil, StepUtil } from '../util/RecurUtil';
import { TaskDateClassifier, TaskDateAggregate,
  TaskDateAggregateOptions } from '../util/TaskDateClassifier';

/** meta 的 preferences 文件（键值对天然匹配 meta 表语义） */
const PREF_META = 'todohub_atomic_meta';
/** 数据版本号：跨进程（UIAbility / FormExtensionAbility）新鲜度判定 */
const KEY_VERSION = 'data_version';
/** 业务数据目录（沙箱内） */
const DATA_DIR = 'todohub_atomic';
const F_LISTS = 'lists.json';
const F_TASKS = 'tasks.json';
const F_LOGS = 'logs.json';
/**
 * 清单回收站（V1.1.0 新增）。
 * 与任务回收站同目录同机制，但语义不同：任务回收站恢复只需清 deletedAt；
 * 清单在云端已被真删，恢复必须「重建清单 + 重建任务 + 重建 checklist」，
 * 因此这里只存清单的元数据快照，任务行继续留在 tasks.json 里（带 trashListId）。
 */
const F_TRASH_LISTS = 'trash_lists.json';
/** 文档格式版本，便于后续结构演进 */
const DOC_V = 1;
/** 同步日志最大保留条数，超出后淘汰最旧的 */
const LOG_KEEP = 200;
/** 回收站保留天数（与完整 App 同一口径）：超过即在下一次启动清理时彻底删除 */
export const TRASH_KEEP_DAYS = 30;
/**
 * 今日事两个聚合开关的持久化键（元服务自身持久化，独立于设置页展示）。
 * 存储约定与其它开关一致：'1' = 开启，其它任何值（含缺省）= 关闭，故默认为关。
 */
const KEY_AGG_TOMORROW = 'agg_tomorrow';
const KEY_AGG_NO_TIME = 'agg_no_time';
/**
 * 「试删被云端拒绝」的清单 id 名单（JSON 数组）。
 * 微软对个人账户不返回 wellKnownListName（见 isWellKnownList 注释），
 * 这条名单是判定「内置清单不可删」的最后一道兜底。
 */
const KEY_PROTECTED_LISTS = 'protected_lists';

/**
 * V1.1.1 重复任务「已完成实例」历史行 id 前缀：`recurinst:<系列行 id>:<该期自然日毫秒>`。
 * 历史行是纯本机的完成记录（不动微软侧、不进推送队列、不投影日历），
 * 语义与完整 App 0.7.5 的 `recurinst:` 行一致。
 */
const RECUR_INST_PREFIX = 'recurinst:';
/** meta 键前缀：`recur_done_push:<系列行 id>` = 本机已完成、待下发给微软的期次（自然日毫秒 JSON 数组） */
const RECUR_DONE_PUSH_PREFIX = 'recur_done_push:';
/** meta 键前缀：`recur_snapshot:<系列行 id>` = 完成瞬间保存的原状态（取消完成恢复用） */
const RECUR_SNAPSHOT_PREFIX = 'recur_snapshot:';
/** meta 键前缀：`recur_user_edit:<行 id>` = 用户显式改过重复规则（允许向微软下发 recurrence） */
const RECUR_USER_EDIT_PREFIX = 'recur_user_edit:';
/** 待下发完成期次登记上限（App 同款）：防无限膨胀，超出淘汰最旧 */
const RECUR_DONE_PUSH_MAX = 32;
/** 每个系列保留的完成历史行上限 */
const RECUR_INST_KEEP = 50;

/** 重复规则完成快照（取消完成时恢复 dueMs/dueMin/remindMs） */
interface RecurSnapshot {
  dueMs: number;
  dueMin: number;
  remindMs: number;
}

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

/** 清单回收站文档 */
interface TrashListsDoc {
  v: number;
  lists: TrashListRow[];
}

/**
 * 恢复一份清单的「本地计划」。
 *
 * 恢复不是「清 deletedAt」那样一个字段的事：旧清单在微软云端已经真删，本地也不能复用
 * 旧 listId/taskId（复用会让云端出现两个同 id 资源，或同步时被对账逻辑判为待删）。
 * 因此先在本地算出一套全新 id 的行（**尚未写入库**），等远端重建成功后由
 * `commitRestoreList` 一次性提交；任何一步失败都不写入本地，回收站条目原样保留。
 */
export interface RestoreListPlan {
  /** 重建后的新清单 id（不复用旧 id） */
  newListId: string;
  /** 重建后的清单名 */
  newListName: string;
  /** 重建后的新任务行（已换新 id，deletedAt/trashListId 已清零，pendingOp=create 待推送） */
  tasks: TodoTaskRow[];
  /** 与 tasks 一一对应的 checklist JSON（重建 checklist 用，顺序一致） */
  checklists: string[];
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
  /** 清单回收站（V1.1.0） */
  private static trashLists: TrashListRow[] = [];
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

  private static async readText(ctx: common.Context, name: string): Promise<string> {
    const p: string = StoreService.pathOf(ctx, name);
    try {
      return await fs.readText(p);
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
    // 全部读完后再更新内存，避免在切换快照的过程中让出执行权。
    const texts: string[] = await Promise.all([
      StoreService.readText(ctx, F_LISTS),
      StoreService.readText(ctx, F_TASKS),
      StoreService.readText(ctx, F_LOGS),
      StoreService.readText(ctx, F_TRASH_LISTS)
    ]);
    const listsText: string = texts[0];
    const tasksText: string = texts[1];
    const logsText: string = texts[2];
    const trashText: string = texts[3];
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
    StoreService.logs = [];
    StoreService.nextLogId = 1;
    StoreService.trashLists = [];
    if (trashText.length > 0) {
      try {
        const doc = JSON.parse(trashText) as TrashListsDoc;
        if (doc.lists !== undefined) {
          StoreService.trashLists = doc.lists;
        }
      } catch (e) {
        StoreService.trashLists = [];
      }
    }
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
    // V1.1.0 结构演进兜底：startMs / startMin / trashListId 三个后加字段。
    // 旧数据与「由清单删除连带进回收站」的任务都可能缺，统一补齐，
    // 否则 `startMs > 0` 会因 undefined 参与运算得到 NaN 而恒为假，
    // 今日事分类器会把这类任务整体漏掉。
    for (const t of StoreService.tasks) {
      if (typeof t.startMs !== 'number' || Number.isNaN(t.startMs) || t.startMs < 0) {
        t.startMs = 0;
      }
      if (typeof t.startMin !== 'number' || Number.isNaN(t.startMin) || t.startMin < -1) {
        t.startMin = -1;
      }
      if (typeof t.trashListId !== 'string') {
        t.trashListId = '';
      }
    }
    // V1.1.1 结构演进兜底：recurDone（系列已完成期数）。旧数据缺失 → 0，
    // 否则 undefined 参与 `count - recurDone` 运算得到 NaN，剩余次数显示与耗尽判定全部失效。
    for (const t of StoreService.tasks) {
      if (typeof t.recurDone !== 'number' || Number.isNaN(t.recurDone) || t.recurDone < 0) {
        t.recurDone = 0;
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
    if (!StoreService.loaded || StoreService.loading !== null) {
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
    if (files.indexOf(F_TRASH_LISTS) >= 0) {
      const doc: TrashListsDoc = { v: DOC_V, lists: StoreService.trashLists };
      StoreService.writeText(ctx, F_TRASH_LISTS, JSON.stringify(doc));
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

  /**
   * 同步远端清单。
   *
   * ⚠️ V1.1.0 起不再「全量覆盖本地」：远端清单表里不出现的本地清单必须原样保留。
   * 否则一次同步就会把刚进回收站（云端已真删）的清单从本地抹掉 —— 用户还没来得及
   * 点「恢复」数据就没了。仅本地存在的清单追加到末尾（position 顺延），
   * 它们的命运交给 removeListsNotIn 与清单回收站规则裁决。
   */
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
    for (const l of StoreService.lists) {
      if (StoreService.hasList(next, l.id)) {
        continue;
      }
      const kept: ExportListRow = {
        id: l.id, displayName: l.displayName, wellKnown: l.wellKnown,
        isLocal: l.isLocal, position: next.length
      };
      next.push(kept);
    }
    StoreService.lists = next;
    StoreService.mark(ctx, F_LISTS);
  }

  private static hasList(list: ExportListRow[], id: string): boolean {
    for (const l of list) {
      if (l.id === id) {
        return true;
      }
    }
    return false;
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
      if (keepIds.indexOf(t.listId) >= 0) {
        keptTasks.push(t);
        continue;
      }
      // 回收站里的行一律不动：
      // - trashListId 非空 = 因删除清单连带的任务，恢复清单时要按它整批搬回；
      // - deletedAt > 0 = 用户单独删进任务回收站的任务，本该保留 30 天。
      // 两者若在这里被当成「孤儿」清掉，用户还没来得及点恢复，数据就已经没了。
      if (t.trashListId !== '' || t.deletedAt > 0) {
        keptTasks.push(t);
        continue;
      }
      orphanTasks.push(t);
    }
    StoreService.tasks = keptTasks;
    const keptLists: ExportListRow[] = [];
    for (const l of StoreService.lists) {
      if (keepIds.indexOf(l.id) >= 0) {
        keptLists.push(l);
      } else if (StoreService.isListInTrash(l.id)) {
        // 回收站里的清单：云端已真删，本地这一行只是「墓碑」，绝不能顺手清掉，
        // 否则用户还没点恢复，数据就已经永久消失。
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

  /* ---------------- 清单回收站（V1.1.0） ---------------- */

  private static indexOfTrashList(id: string): number {
    for (let i = 0; i < StoreService.trashLists.length; i++) {
      if (StoreService.trashLists[i].id === id) {
        return i;
      }
    }
    return -1;
  }

  /** 某清单当前是否在回收站中（同步对账据此跳过，避免误删墓碑） */
  static isListInTrash(id: string): boolean {
    return StoreService.indexOfTrashList(id) >= 0;
  }

  /** 回收站清单（新→旧） */
  static async getTrashLists(ctx: common.Context): Promise<TrashListRow[]> {
    await StoreService.ready(ctx);
    const rows = StoreService.trashLists.slice();
    rows.sort((a: TrashListRow, b: TrashListRow) => b.deletedAt - a.deletedAt);
    return rows;
  }

  /**
   * 删除清单 = **移入清单回收站**。
   *
   * ⚠️ 调用顺序是契约的一部分：**必须等 Graph 的 DELETE 成功返回后**再调本方法。
   * 反过来（先删本地再调远端）会出现「远端还在、本地已无」的数据分裂，
   * 下一轮同步拉取到远端清单后又会把它当新建清单加回来。
   *
   * 连带任务不单独进任务回收站：它们只打 deletedAt 并记 trashListId，
   * 既不在「任务回收站」的恢复列表里（见 getTrashedTasks），
   * 也不能再被推送 —— 所属清单在云端已经不存在。
   */
  /**
   * 微软内置清单（「任务」「已标记为重要的邮件」等）不可删除。
   *
   * ⚠️ 判据**不能**只靠 `wellKnownListName`：真机实测（2026-09-26，设备 3KQYD24A23201463）
   * 微软对个人账户的 `GET /me/todo/lists` **一律不返回该字段**，连内置的「任务」取回来的
   * 也是空串 —— 单看这个字段会误判成「普通清单可删」，用户删掉「任务」后又被系统重建。
   *
   * 因此取三条判据的并集：
   * 1. 云端 `wellKnownListName === 'default'` —— 万一接口将来补齐，这是最权威的口径；
   * 2. 显示名命中已知内置清单名（中/英文常见值，平台本地化时在此扩展）；
   * 3. 运行时「试删被云端拒绝」记入保护名单（`markProtectedList`）：用户在界面上点删除，
   *    微软明确回 4xx，此时本地还没动过任何数据，把该 id 记下来，之后不再显示删除入口。
   */
  static async isWellKnownList(ctx: common.Context, listId: string): Promise<boolean> {
    const idx = StoreService.indexOfList(listId);
    const row = idx >= 0 ? StoreService.lists[idx] : null;
    if (row === null) {
      const ids = await StoreService.protectedListIds(ctx);
      return ids.indexOf(listId) >= 0;
    }
    if (row.wellKnown === 'default') {
      return true;
    }
    for (const name of StoreService.WELL_KNOWN_NAMES) {
      if (row.displayName === name) {
        return true;
      }
    }
    const ids = await StoreService.protectedListIds(ctx);
    return ids.indexOf(listId) >= 0;
  }

  /** 该清单在界面上是否允许出现删除入口 */
  static async canDeleteList(ctx: common.Context, listId: string): Promise<boolean> {
    return !(await StoreService.isWellKnownList(ctx, listId));
  }

  /** 「试删被拒」保护名单（meta 里存 JSON 数组） */
  private static WELL_KNOWN_NAMES: string[] = ['任务', 'Tasks', 'Flagged Emails', '已标记为重要的邮件'];

  /** 该清单 id 是否已在保护名单中 */
  static async protectedListIds(ctx: common.Context): Promise<string[]> {
    const raw = await StoreService.getMeta(ctx, KEY_PROTECTED_LISTS);
    if (raw.length === 0) {
      return [];
    }
    try {
      const parsed: Object = JSON.parse(raw) as Object;
      if (Array.isArray(parsed)) {
        const out: string[] = [];
        for (const item of parsed as Object[]) {
          const text = String(item);
          if (text.length > 0) {
            out.push(text);
          }
        }
        return out;
      }
    } catch (e) {
      // 名单损坏就当空名单：云端已经拒绝过一次，宁可让用户再试也不该卡死
    }
    return [];
  }

  /**
   * 把云端明确拒绝过的清单 id 记入保护名单。
   * 只在「云端给出 4xx 业务拒绝」时调用 —— 网络错误/401 重登失败不该算拒绝，
   * 否则一次断网就能把正常清单永久锁进黑名单。
   */
  static async markProtectedList(ctx: common.Context, listId: string): Promise<void> {
    if (listId.length === 0) {
      return;
    }
    const ids = await StoreService.protectedListIds(ctx);
    for (const id of ids) {
      if (id === listId) {
        return;
      }
    }
    ids.push(listId);
    await StoreService.setMeta(ctx, KEY_PROTECTED_LISTS, JSON.stringify(ids));
  }

  static async softDeleteList(ctx: common.Context, listId: string): Promise<TrashListRow | null> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfList(listId);
    if (idx < 0) {
      return null;
    }
    const row = StoreService.lists[idx];
    // 「任务」等微软内置清单不允许删除：删了会在下一次同步被系统重建，
    // 用户只会看到「删了又出现」。
    if (await StoreService.isWellKnownList(ctx, listId)) {
      return null;
    }
    const now = Date.now();
    let taskCount = 0;
    let activeCount = 0;
    for (const t of StoreService.tasks) {
      if (t.listId !== listId) {
        continue;
      }
      taskCount++;
      if (t.status !== 'completed') {
        activeCount++;
      }
    }
    const entry: TrashListRow = {
      id: row.id,
      displayName: row.displayName,
      wellKnown: row.wellKnown,
      deletedAt: now,
      taskCount: taskCount,
      activeCount: activeCount
    };
    for (const t of StoreService.tasks) {
      if (t.listId !== listId) {
        continue;
      }
      t.deletedAt = now;
      t.trashListId = listId;
      t.localEditedAt = now;
      // 撤销待推送：清单在云端已不存在，再推 create/update 必然 404。
      // 恢复清单时会以全新 id 重建并重新入队。
      t.pendingOp = OP_NONE;
    }
    StoreService.lists.splice(idx, 1);
    StoreService.trashLists.unshift(entry);
    StoreService.mark(ctx, F_LISTS);
    StoreService.mark(ctx, F_TASKS);
    StoreService.mark(ctx, F_TRASH_LISTS);
    StoreService.fireTaskDataChanged();
    return entry;
  }

  /**
   * 生成恢复清单的本地计划：**只算不写**。
   *
   * 每个字段都刻意「不复用旧值」—— 旧 listId / taskId 对应的云端资源已经随清单删除，
   * 若拿旧 id 本地重建，同步对账会把它判成待删行再次抹掉，等于恢复了个寂寞。
   * 调用方须先把 plan 推到远端（建清单 → 建任务 → 建 checklist），成功后
   * 再 commitRestoreList；任一步失败就不写本地，回收站条目原样保留。
   */
  static async planRestoreList(ctx: common.Context, trashListId: string,
    remoteListId: string = ''): Promise<RestoreListPlan | null> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTrashList(trashListId);
    if (idx < 0) {
      return null;
    }
    const entry = StoreService.trashLists[idx];
    // 远清单已经在上一轮同步里真删了，恢复必须重新建一个：拿到远端 id 就用远端 id，
    // 拿不到（创建失败前的兜底）才退回本地临时 id —— 但那种情况下调用方不会提交。
    const newListId = remoteListId !== undefined && remoteListId !== null && remoteListId.length > 0
      ? remoteListId : `local-${util.generateRandomUUID(true)}`;
    const tasks: TodoTaskRow[] = [];
    const checklists: string[] = [];
    for (const t of StoreService.tasks) {
      if (t.trashListId !== trashListId || t.deletedAt <= 0) {
        continue;
      }
      const copy: TodoTaskRow = JSON.parse(JSON.stringify(t)) as TodoTaskRow;
      copy.id = `local-${util.generateRandomUUID(true)}`;
      copy.listId = newListId;
      copy.listName = entry.displayName;
      copy.deletedAt = 0;
      copy.trashListId = '';
      copy.localEditedAt = Date.now();
      copy.createdAt = Date.now();
      // 日历投影一并作废：旧 eventId 指向的日程随清单删除可能已被系统清理，
      // 留着会污染日历回流 diff。
      copy.eventId = 0;
      copy.projTitle = '';
      copy.projDueMs = 0;
      copy.calHidden = 0;
      // 这些任务在恢复过程中**已经**在远端建好了（由 ListTrashService 逐条 createTask），
      // 因此不能挂待推送标记：否则会被同步队列当成新建再推一次，
      // 行本身也会一直显示「同步中」的待推送态。
      copy.pendingOp = OP_NONE;
      tasks.push(copy);
      checklists.push(copy.steps);
    }
    const plan: RestoreListPlan = {
      newListId: newListId,
      newListName: entry.displayName,
      tasks: tasks,
      checklists: checklists
    };
    return plan;
  }

  /**
   * 提交恢复：**清单 + 任务一次性落地**，并清掉回收站条目。
   * 旧墓碑行按 trashListId 精确丢弃（它们是计划里那些新行的前身），
   * 用户在清单被删前**单独删除**的任务（trashListId===''）不受影响，仍留在任务回收站。
   */
  static async commitRestoreList(ctx: common.Context, trashListId: string,
    plan: RestoreListPlan): Promise<void> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTrashList(trashListId);
    if (idx < 0) {
      return;
    }
    const kept: TodoTaskRow[] = [];
    for (const t of StoreService.tasks) {
      if (t.trashListId === trashListId && t.deletedAt > 0) {
        continue;
      }
      kept.push(t);
    }
    for (const row of plan.tasks) {
      if (StoreService.hasList(StoreService.lists, row.listId)) {
        continue;
      }
      kept.push(row);
    }
    StoreService.tasks = kept;
    if (!StoreService.hasList(StoreService.lists, plan.newListId)) {
      StoreService.lists.push({
        id: plan.newListId,
        displayName: plan.newListName,
        wellKnown: '',
        isLocal: 0,
        position: StoreService.lists.length
      });
    }
    StoreService.trashLists.splice(idx, 1);
    StoreService.mark(ctx, F_LISTS);
    StoreService.mark(ctx, F_TASKS);
    StoreService.mark(ctx, F_TRASH_LISTS);
    StoreService.fireTaskDataChanged();
  }

  /** 彻底删除回收站中的清单：连带上记名的墓碑任务一并物理删行 */
  static async purgeTrashList(ctx: common.Context, trashListId: string): Promise<void> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTrashList(trashListId);
    if (idx < 0) {
      return;
    }
    const kept: TodoTaskRow[] = [];
    for (const t of StoreService.tasks) {
      if (t.trashListId === trashListId && t.deletedAt > 0) {
        continue;
      }
      kept.push(t);
    }
    StoreService.tasks = kept;
    StoreService.trashLists.splice(idx, 1);
    StoreService.mark(ctx, F_LISTS);
    StoreService.mark(ctx, F_TASKS);
    StoreService.mark(ctx, F_TRASH_LISTS);
    StoreService.fireTaskDataChanged();
  }

  /** 启动清理：回收站里的清单超过 TRASH_KEEP_DAYS 天即彻底删除；返回清理条数 */
  static async cleanupExpiredTrashLists(ctx: common.Context): Promise<number> {
    await StoreService.ready(ctx);
    const cutoff = Date.now() - TRASH_KEEP_DAYS * 86400000;
    const expired: TrashListRow[] = [];
    for (const l of StoreService.trashLists) {
      if (l.deletedAt <= cutoff) {
        expired.push(l);
      }
    }
    for (const l of expired) {
      await StoreService.purgeTrashList(ctx, l.id);
    }
    if (expired.length > 0) {
      await StoreService.addLog(ctx, 'info',
        `清单回收站自动清理 ${expired.length} 项（已超过 ${TRASH_KEEP_DAYS} 天）`);
    }
    return expired.length;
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
    // V1.1.1：absoluteMonthly/relativeMonthly/absoluteYearly/relativeYearly 及结束条件一并映射，
    // 不再因 Graph 返回绝对类型而把月/年重复任务落成「不重复」
    const recur = RecurUtil.ruleFromGraph(t.recurType ?? '', t.recurInterval ?? 1, t.recurDays ?? [],
      t.recurRangeType ?? '', t.recurCount ?? 0, t.recurUntil ?? '');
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
        startMs: 0,
        startMin: -1,
        trashListId: '',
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
        recurDone: 0,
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
    existing.importance = t.importance ?? existing.importance;
    existing.lastModified = t.lastModifiedDateTime ?? existing.lastModified;
    existing.etag = t.etag ?? existing.etag;
    // V1.1.1 拉取守卫（对照 App 0.7.5「不倒退不清空」）：
    // 服务端拆分回声 = 远端已完成、已无 recurrence，而本机这条系列行还停在「下一期未完成」。
    // 这是「本机刚勾选完成」的正常回声，绝不能把系列行打回 completed（否则完成的期次又回来了）。
    const echoCompleted = t.status === 'completed' && recur.length === 0
      && existing.recur.length > 0 && existing.status !== 'completed';
    if (!echoCompleted) {
      existing.status = t.status;
    }
    // 完成时刻兜底：远端新完成且本地无值 → 用远端最近修改时间近似
    if (t.status === 'completed' && existing.completedAt <= 0 && !echoCompleted) {
      existing.completedAt = TimeUtil.parseMs(t.lastModifiedDateTime ?? '') || Date.now();
    }
    if (t.bodyContent !== undefined) {
      existing.notes = t.bodyContent;
    }
    if (t.steps !== undefined) {
      existing.steps = StepUtil.encode(t.steps);
    }
    if (recur.length > 0 && existing.recur.length > 0) {
      // 双方都有规则：合并（结束条件以本机为真源），次数型用远端剩余期数校准 recurDone
      const merged = StoreService.mergeRecurRule(existing.recur, recur);
      const remoteParts = RecurUtil.decompose(recur);
      const localParts = RecurUtil.decompose(merged);
      if (localParts.endType === 'count' && remoteParts.endType === 'count') {
        const done = localParts.count - remoteParts.count;
        if (done > existing.recurDone) {
          existing.recurDone = done;   // 另一台设备完成的期次在这里补计
        }
      }
      existing.recur = merged;
    } else if (recur.length === 0 && existing.recur.length > 0 && !echoCompleted) {
      // 远端真的没有规则（用户在微软侧取消重复）才清空；回声路径绝不清
      existing.recur = '';
      existing.recurDone = 0;
    } else if (existing.recur.length === 0 && recur.length > 0) {
      existing.recur = recur;
    }
    // 期次不倒退：未完成的系列行，远端期次更早时保留本机（本机已推进、服务端尚未跟上）
    if (!echoCompleted) {
      if (existing.recur.length > 0 && existing.status !== 'completed' && existing.recurDone > 0
        && dueMs > 0 && existing.dueMs > 0 && dueMs < existing.dueMs) {
        // 保留本机更靠后的期次
      } else {
        existing.dueMs = dueMs;
      }
      existing.dueMin = t.dueMin !== undefined ? t.dueMin : existing.dueMin;
    }
    if (clearPending) {
      existing.pendingOp = OP_NONE;
    }
    StoreService.mark(ctx, F_TASKS);
  }

  /* ---------------- 重复任务系列推进（V1.1.1，对照 App 0.7.5 §13~§28） ---------------- */

  static isRecurInstanceId(id: string): boolean {
    return id.startsWith(RECUR_INST_PREFIX);
  }

  private static recurInstanceId(ownerId: string, day: number): string {
    return `${RECUR_INST_PREFIX}${ownerId}:${day}`;
  }

  /** 历史行 id 内嵌的系列行 id（完成当时的 id；微软拆分改绑后可能已变） */
  private static recurInstanceOwnerId(instId: string): string {
    const rest = instId.substring(RECUR_INST_PREFIX.length);
    const cut = rest.lastIndexOf(':');
    return cut > 0 ? rest.substring(0, cut) : '';
  }

  /** 本机是否已有「该系列该期」的完成记录（按内嵌 id 前缀或同标题兜底，改绑后依然命中） */
  static hasRecurInstanceOf(ownerId: string, ownerTitle: string, day: number): boolean {
    if (day <= 0) {
      return false;
    }
    const prefix = `${RECUR_INST_PREFIX}${ownerId}:`;
    for (const r of StoreService.tasks) {
      if (!StoreService.isRecurInstanceId(r.id) || r.dueMs !== day) {
        continue;
      }
      if (r.id.startsWith(prefix) || (ownerTitle.length > 0 && r.title === ownerTitle)) {
        return true;
      }
    }
    return false;
  }

  /** 待下发给微软的「已完成期次」列表（本机 meta，升序；空数组 = 没有待下发的完成） */
  static async getRecurDonePush(ctx: common.Context, taskId: string): Promise<number[]> {
    if (taskId.length === 0) {
      return [];
    }
    const raw = await StoreService.getMeta(ctx, `${RECUR_DONE_PUSH_PREFIX}${taskId}`);
    if (raw.length === 0) {
      return [];
    }
    try {
      const arr = JSON.parse(raw) as number[];
      return Array.isArray(arr) ? arr : [];
    } catch (e) {
      return [];
    }
  }

  /**
   * 登记「这一期已在**本机**完成，待下发给微软」。幂等、升序、有上限。
   * 只在「这条任务在微软侧确实存在（非在途新建）」时登记：还没创建的本地任务
   * 没有远端对应物，登记了只会永远挂在那里。
   *
   * ⚠️ 必须在「推进到下一期」**之前**调用：推进后系列行的 status 已回到 notStarted，
   * 完成下发的判据全靠这张登记表（App 0.7.5 §13 的核心教训）。
   */
  static async addRecurDonePush(ctx: common.Context, row: TodoTaskRow, dayMs: number): Promise<void> {
    const day = TimeUtil.dayStart(dayMs);
    if (row.recur.length === 0 || day <= 0 || row.pendingOp === OP_CREATE) {
      return;
    }
    const list = await StoreService.getRecurDonePush(ctx, row.id);
    if (list.indexOf(day) >= 0) {
      return;
    }
    list.push(day);
    list.sort((a: number, b: number): number => a - b);
    while (list.length > RECUR_DONE_PUSH_MAX) {
      list.shift();
    }
    await StoreService.setMeta(ctx, `${RECUR_DONE_PUSH_PREFIX}${row.id}`, JSON.stringify(list));
  }

  /** 撤销某一期的待下发完成（取消勾选 = 这一期没做） */
  static async removeRecurDonePush(ctx: common.Context, taskId: string, dayMs: number): Promise<void> {
    if (taskId.length === 0 || dayMs <= 0) {
      return;
    }
    const day = TimeUtil.dayStart(dayMs);
    const list = await StoreService.getRecurDonePush(ctx, taskId);
    const rest: number[] = [];
    for (const d of list) {
      if (d !== day) {
        rest.push(d);
      }
    }
    if (rest.length === list.length) {
      return;
    }
    await StoreService.setMeta(ctx, `${RECUR_DONE_PUSH_PREFIX}${taskId}`,
      rest.length > 0 ? JSON.stringify(rest) : '');
  }

  static async clearRecurDonePush(ctx: common.Context, taskId: string): Promise<void> {
    if (taskId.length === 0) {
      return;
    }
    await StoreService.setMeta(ctx, `${RECUR_DONE_PUSH_PREFIX}${taskId}`, '');
  }

  /** 完成瞬间的原状态快照（取消完成时恢复 dueMs/dueMin/remindMs，App saveRecurSnapshot 同语义） */
  private static async saveRecurSnapshot(ctx: common.Context, row: TodoTaskRow): Promise<void> {
    const snap: RecurSnapshot = { dueMs: row.dueMs, dueMin: row.dueMin, remindMs: row.remindMs };
    await StoreService.setMeta(ctx, `${RECUR_SNAPSHOT_PREFIX}${row.id}`, JSON.stringify(snap));
  }

  private static async readRecurSnapshot(ctx: common.Context,
    taskId: string): Promise<RecurSnapshot | null> {
    const raw = await StoreService.getMeta(ctx, `${RECUR_SNAPSHOT_PREFIX}${taskId}`);
    if (raw.length === 0) {
      return null;
    }
    try {
      const obj = JSON.parse(raw) as RecurSnapshot;
      if (typeof obj.dueMs === 'number' && obj.dueMs > 0) {
        return obj;
      }
    } catch (e) {
      // 快照损坏按不存在处理
    }
    return null;
  }

  private static async clearRecurSnapshot(ctx: common.Context, taskId: string): Promise<void> {
    await StoreService.setMeta(ctx, `${RECUR_SNAPSHOT_PREFIX}${taskId}`, '');
  }

  /**
   * 完成重复任务的当前期（仅处理期次语义，status/pendingOp 由调用方先置好）：
   * 登记 → recurDone+1 → 推进或结束；系列继续时落 recurinst 历史行。
   */
  private static async completeSeriesOccurrence(ctx: common.Context, row: TodoTaskRow): Promise<void> {
    const currentDay = TimeUtil.dayStart(row.dueMs);
    const now = Date.now();
    await StoreService.saveRecurSnapshot(ctx, row);
    await StoreService.addRecurDonePush(ctx, row, currentDay);
    row.recurDone = row.recurDone > 0 ? row.recurDone + 1 : 1;
    const parts = RecurUtil.decompose(row.recur);
    const total = parts.endType === 'count' ? parts.count : 0;
    const next = RecurUtil.nextOccurrenceAfter(row.recur, currentDay);
    const exhausted = (total > 0 && row.recurDone >= total) || next <= 0;
    if (exhausted) {
      // 系列最后一期：行保持 completed，规则串整个生命周期不变（清空会连带删掉微软侧整个系列）
      row.status = 'completed';
      row.completedAt = now;
      return;
    }
    row.dueMs = next;
    row.status = 'notStarted';
    row.completedAt = 0;
    await StoreService.recordRecurInstance(ctx, row, currentDay, now);
  }

  /** 历史行取消勾选：这一期挪回系列（撤登记 → 系列行回退一期 → 删除历史行） */
  private static async reopenRecurInstance(ctx: common.Context, inst: TodoTaskRow): Promise<void> {
    const day = TimeUtil.dayStart(inst.dueMs > 0 ? inst.dueMs : 0);
    const ownerId = StoreService.recurInstanceOwnerId(inst.id);
    if (ownerId.length > 0 && day > 0) {
      await StoreService.removeRecurDonePush(ctx, ownerId, day);
    }
    let series: TodoTaskRow | null = null;
    for (const r of StoreService.tasks) {
      if (r.id === ownerId && r.recur.length > 0 && r.deletedAt === 0) {
        series = r;
        break;
      }
    }
    if (series === null) {
      // 内嵌 id 已随微软拆分改绑失效：按「同清单 + 同标题 + 有规则」兜底找回
      for (const r of StoreService.tasks) {
        if (!StoreService.isRecurInstanceId(r.id) && r.listId === inst.listId
          && r.title === inst.title && r.recur.length > 0 && r.deletedAt === 0) {
          series = r;
          break;
        }
      }
    }
    if (series !== null && day > 0) {
      await StoreService.removeRecurDonePush(ctx, series.id, day);
      // 系列行仍停在「该期的下一期」时才回退（已推进多期时不回退 dueMs）
      if (TimeUtil.dayStart(series.dueMs) === RecurUtil.nextOccurrenceAfter(series.recur, day)) {
        series.dueMs = day;
        series.status = 'notStarted';
        series.completedAt = 0;
        if (series.recurDone > 0) {
          series.recurDone--;
        }
        if (series.pendingOp !== OP_CREATE) {
          series.pendingOp = OP_UPDATE;
        }
        series.localEditedAt = Date.now();
      }
    }
    const idx = StoreService.tasks.indexOf(inst);
    if (idx >= 0) {
      StoreService.tasks.splice(idx, 1);
    }
    StoreService.mark(ctx, F_TASKS);
    StoreService.fireTaskDataChanged();
  }

  /** 落一条「已完成一期」的本机历史行（幂等：同 id 或同标题同日期已存在则跳过） */
  static async recordRecurInstance(ctx: common.Context, owner: TodoTaskRow, dayMs: number,
    completedAt: number): Promise<void> {
    const day = TimeUtil.dayStart(dayMs);
    if (owner.recur.length === 0 || day <= 0) {
      return;
    }
    const id = StoreService.recurInstanceId(owner.id, day);
    for (const r of StoreService.tasks) {
      if (r.id === id) {
        return;
      }
      // 系列行 id 会随微软拆分改绑：同标题同日期只保留一条
      if (StoreService.isRecurInstanceId(r.id) && r.title === owner.title && r.dueMs === day) {
        return;
      }
    }
    const now = Date.now();
    const row: TodoTaskRow = {
      id: id,
      listId: owner.listId,
      listName: owner.listName,
      title: owner.title,
      status: 'completed',
      importance: owner.importance,
      dueMs: day,
      dueMin: owner.dueMin,
      startMs: 0,
      startMin: -1,
      trashListId: '',
      lastModified: '',
      eventId: 0,
      etag: '',
      pendingOp: OP_NONE,
      localEditedAt: now,
      createdAt: now,
      projTitle: '',
      projDueMs: 0,
      calHidden: 1,
      notes: owner.notes,
      steps: owner.steps,
      recur: '',
      recurDone: 0,
      myDay: 0,
      calOn: 0,
      completedAt: completedAt > 0 ? completedAt : now,
      remindMs: 0,
      deletedAt: 0
    };
    StoreService.tasks.push(row);
    StoreService.mark(ctx, F_TASKS);
    StoreService.pruneRecurInstances(ctx, owner.id);
  }

  /** 每个系列只保留最近 RECUR_INST_KEEP 条历史行（按 dueMs 降序淘汰最旧） */
  private static pruneRecurInstances(ctx: common.Context, ownerId: string): void {
    const prefix = `${RECUR_INST_PREFIX}${ownerId}:`;
    const mine: TodoTaskRow[] = [];
    for (const r of StoreService.tasks) {
      if (r.id.startsWith(prefix)) {
        mine.push(r);
      }
    }
    if (mine.length <= RECUR_INST_KEEP) {
      return;
    }
    mine.sort((a: TodoTaskRow, b: TodoTaskRow) => b.dueMs - a.dueMs);
    for (let i = RECUR_INST_KEEP; i < mine.length; i++) {
      const idx = StoreService.tasks.indexOf(mine[i]);
      if (idx >= 0) {
        StoreService.tasks.splice(idx, 1);
      }
    }
    StoreService.mark(ctx, F_TASKS);
  }

  /** 拉取后的自愈去重：同标题同日期的完成历史只留最新一条（拆分改绑会造出重复） */
  static async dropDuplicateRecurInstances(ctx: common.Context): Promise<number> {
    await StoreService.ready(ctx);
    const seen = new Map<string, TodoTaskRow>();
    const doomed: TodoTaskRow[] = [];
    for (const r of StoreService.tasks) {
      if (!StoreService.isRecurInstanceId(r.id)) {
        continue;
      }
      const key = `${r.title}\u0001${r.dueMs}`;
      const kept = seen.get(key);
      if (kept === undefined) {
        seen.set(key, r);
        continue;
      }
      doomed.push(kept.localEditedAt >= r.localEditedAt ? r : kept);
      if (kept.localEditedAt < r.localEditedAt) {
        seen.set(key, r);
      }
    }
    if (doomed.length > 0) {
      StoreService.tasks = StoreService.tasks.filter((r: TodoTaskRow) => doomed.indexOf(r) < 0);
      StoreService.mark(ctx, F_TASKS);
    }
    return doomed.length;
  }

  /**
   * 找远端「一次性完成实例」（已完成、无 recurrence）所属的本地系列行。
   * 判据从强到弱（同清单 + 同标题 + 有规则 + 未删除，且该期不晚于当前期）：
   * ① 本机已有该期完成记录；② 日期 = 当前期的下一期回退位/当前期/最近投影期；③ 在待下发完成登记里。
   */
  static async findRecurSeriesOwner(ctx: common.Context, listId: string, title: string,
    instDay: number): Promise<TodoTaskRow | null> {
    if (title.length === 0 || instDay <= 0) {
      return null;
    }
    const candidates: TodoTaskRow[] = [];
    for (const r of StoreService.tasks) {
      if (StoreService.isRecurInstanceId(r.id) || r.listId !== listId || r.title !== title
        || r.recur.length === 0 || r.deletedAt !== 0) {
        continue;
      }
      const rowDay = TimeUtil.dayStart(r.dueMs > 0 ? r.dueMs : 0);
      if (rowDay > 0 && instDay > rowDay) {
        continue;
      }
      if (StoreService.hasRecurInstanceOf(r.id, r.title, instDay)) {
        return r;
      }
      const projDay = TimeUtil.dayStart(r.projDueMs > 0 ? r.projDueMs : 0);
      if (instDay === rowDay || instDay === projDay) {
        return r;
      }
      candidates.push(r);
    }
    for (const r of candidates) {
      const days = await StoreService.getRecurDonePush(ctx, r.id);
      if (days.indexOf(instDay) >= 0) {
        return r;
      }
    }
    return null;
  }

  /**
   * 找远端「系列续接任务」（微软完成一期后换新 id 承载系列）对应的本地系列行。
   * 判据：同清单 + 同标题 + 同频率键，且期次相容（远端当前期 = 本机当前期/投影期/
   * 待下发期次，或本机当前期恰好是远端当前期的下一期）。
   */
  static async findSeriesContinuationOwner(ctx: common.Context, listId: string, title: string,
    remoteRule: string, remoteDay: number): Promise<TodoTaskRow | null> {
    if (title.length === 0 || remoteRule.length === 0) {
      return null;
    }
    const remoteKey = RecurUtil.decompose(remoteRule).key;
    const candidates: TodoTaskRow[] = [];
    for (const r of StoreService.tasks) {
      if (StoreService.isRecurInstanceId(r.id) || r.listId !== listId || r.title !== title
        || r.recur.length === 0 || r.deletedAt !== 0) {
        continue;
      }
      if (RecurUtil.decompose(r.recur).key !== remoteKey) {
        continue;
      }
      const rowDay = TimeUtil.dayStart(r.dueMs > 0 ? r.dueMs : 0);
      const projDay = TimeUtil.dayStart(r.projDueMs > 0 ? r.projDueMs : 0);
      if (remoteDay > 0 && (remoteDay === rowDay || remoteDay === projDay)) {
        return r;
      }
      if (remoteDay > 0 && rowDay > 0
        && rowDay === RecurUtil.nextOccurrenceAfter(remoteRule, remoteDay)) {
        return r;   // 本机已推进一期（完成推送已发、微软拆分刚落地）
      }
      const days = await StoreService.getRecurDonePush(ctx, r.id);
      if (remoteDay > 0 && days.indexOf(remoteDay) >= 0) {
        return r;
      }
      candidates.push(r);
    }
    // 保险：身份唯一命中（同清单同标题同频率键只有一行）时即使期次对不上也认领——
    // 本机与服务端的「下一期」算法可能有差异（如月末钳制），放过会让拆分落地时多出一条重复任务
    if (candidates.length === 1) {
      return candidates[0];
    }
    return null;
  }

  /** 规则合并（拉取）：频率/间隔/周几取远端（承载者语义），结束条件以本机为真源（App §27） */
  private static mergeRecurRule(localRule: string, remoteRule: string): string {
    const lp = RecurUtil.decompose(localRule);
    const rp = RecurUtil.decompose(remoteRule);
    if (lp.key.length === 0) {
      return remoteRule;
    }
    if (rp.key.length === 0) {
      return localRule;
    }
    let endType = lp.endType;
    let endDate = lp.endDate;
    let count = lp.count;
    if (lp.endType === 'none' && rp.endType !== 'none') {
      endType = rp.endType;
      endDate = rp.endDate;
      count = rp.count;
    }
    return RecurUtil.compose(rp.key, rp.interval, rp.weekDays, endType, endDate, count);
  }

  /**
   * 系列续接改绑：本地行原地换成远端新承载者（id/etag/期次/规则/登记表迁移），不新建行。
   * 期次不倒退（远端更早时保留本机）；结束条件以本机为真源；次数型用远端剩余校准 recurDone。
   * 返回改绑前的旧 id（供调用方吸收旧承载者），未改绑返回 ''。
   */
  static async rebindSeriesRow(ctx: common.Context, row: TodoTaskRow, t: MsTask,
    remoteRule: string): Promise<string> {
    const oldId = row.id;
    if (t.id.length === 0 || oldId === t.id) {
      return '';
    }
    row.id = t.id;
    row.title = t.title;
    row.status = t.status;
    row.importance = t.importance ?? row.importance;
    row.lastModified = t.lastModifiedDateTime ?? row.lastModified;
    row.etag = t.etag ?? '';
    if (t.bodyContent !== undefined) {
      row.notes = t.bodyContent;
    }
    if (t.steps !== undefined) {
      row.steps = StepUtil.encode(t.steps);
    }
    const remoteDay = TimeUtil.dueMsFromGraph(t.dueDateTime);
    const localDay = TimeUtil.dayStart(row.dueMs > 0 ? row.dueMs : 0);
    if (remoteDay > 0 && (localDay <= 0 || remoteDay >= localDay)) {
      row.dueMs = remoteDay;
      row.dueMin = t.dueMin !== undefined ? t.dueMin : row.dueMin;
    }
    const merged = StoreService.mergeRecurRule(row.recur, remoteRule);
    const remoteParts = RecurUtil.decompose(remoteRule);
    const localParts = RecurUtil.decompose(merged);
    if (localParts.endType === 'count' && remoteParts.endType === 'count') {
      const done = localParts.count - remoteParts.count;
      if (done > row.recurDone) {
        row.recurDone = done;
      }
    }
    row.recur = merged;
    // 按 id 索引的本机登记随行迁移（完成下发/用户改规则标记/完成快照）
    const doneDays = await StoreService.getRecurDonePush(ctx, oldId);
    if (doneDays.length > 0) {
      await StoreService.setMeta(ctx, `${RECUR_DONE_PUSH_PREFIX}${oldId}`, '');
      await StoreService.setMeta(ctx, `${RECUR_DONE_PUSH_PREFIX}${row.id}`, JSON.stringify(doneDays));
    }
    const userEdit = await StoreService.getMeta(ctx, `${RECUR_USER_EDIT_PREFIX}${oldId}`);
    if (userEdit.length > 0) {
      await StoreService.setMeta(ctx, `${RECUR_USER_EDIT_PREFIX}${oldId}`, '');
      await StoreService.setMeta(ctx, `${RECUR_USER_EDIT_PREFIX}${row.id}`, userEdit);
    }
    const snap = await StoreService.getMeta(ctx, `${RECUR_SNAPSHOT_PREFIX}${oldId}`);
    if (snap.length > 0) {
      await StoreService.setMeta(ctx, `${RECUR_SNAPSHOT_PREFIX}${oldId}`, '');
      await StoreService.setMeta(ctx, `${RECUR_SNAPSHOT_PREFIX}${row.id}`, snap);
    }
    row.pendingOp = OP_NONE;
    StoreService.mark(ctx, F_TASKS);
    return oldId;
  }

  /** 服务端期次更靠后时本机跟随（不回拉）：推进到期次并保持未完成态（App followRemoteOccurrence） */
  static async followRemoteOccurrence(ctx: common.Context, id: string, dayMs: number): Promise<void> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTask(id);
    if (idx < 0 || dayMs <= 0) {
      return;
    }
    const row = StoreService.tasks[idx];
    const target = TimeUtil.dayStart(dayMs);
    if (TimeUtil.dayStart(row.dueMs > 0 ? row.dueMs : 0) === target) {
      return;
    }
    row.dueMs = target;
    row.status = 'notStarted';
    row.completedAt = 0;
    row.localEditedAt = Date.now();
    StoreService.mark(ctx, F_TASKS);
  }

  /** 全量对账：删除该清单下不在 keepIds 里、且没有待推送操作的行；返回被删行 */
  static async removeTasksNotIn(ctx: common.Context, listId: string,
    keepIds: Set<string>): Promise<TodoTaskRow[]> {
    await StoreService.ready(ctx);
    const removed: TodoTaskRow[] = [];
    const kept: TodoTaskRow[] = [];
    for (const row of StoreService.tasks) {
      // recurinst: 历史行是纯本机完成记录，远端永远不会有对应任务，必须豁免
      if (row.listId === listId && !keepIds.has(row.id) && row.pendingOp === OP_NONE
        && !StoreService.isRecurInstanceId(row.id)) {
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
    // 系列行删除后其「待下发完成」登记随之作废（meta 按行 id 索引，留着只会空转）
    await StoreService.clearRecurDonePush(ctx, id);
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

  /**
   * 读取今日事聚合开关（持久化键 agg_tomorrow / agg_no_time）。
   * 只在值为 '1' 时开启，故**默认为关**（旧版本没有这两个键，行为必须退化成关）。
   */
  static async isAggOn(ctx: common.Context, key: string): Promise<boolean> {
    const v = await StoreService.getMeta(ctx, key);
    return v === '1';
  }

  private static async todayOptions(ctx: common.Context): Promise<TaskDateAggregateOptions> {
    const aggTomorrow = await StoreService.isAggOn(ctx, KEY_AGG_TOMORROW);
    const aggNoTime = await StoreService.isAggOn(ctx, KEY_AGG_NO_TIME);
    return {
      includeOverdue: true,
      includeMyDay: true,
      includeTomorrow: aggTomorrow,
      includeNoTime: aggNoTime
    };
  }

  /**
   * 今日事完整聚合（V1.1.0 起为唯一取数口径）。
   *
   * 旧实现只看 `dueMs <= 今日末`，会漏掉「只有开始日期/提醒落在今天」的任务，
   * 也无法表达「聚合明日事」「聚合未设置时间任务」两个维度。这里统一走完整版
   * TaskDateClassifier，两个开关只影响 `today` 这一路。
   */
  static async getTodayAggregate(ctx: common.Context): Promise<TaskDateAggregate> {
    const all = await StoreService.getAllTasks(ctx);
    const options = await StoreService.todayOptions(ctx);
    return TaskDateClassifier.aggregate(all, Date.now(), options);
  }

  /**
   * 今日事列表排序：有截止的按截止时间升序在前，无截止的垫底。
   *
   * 聚合器输出的顺序 = 数据文件里的物理顺序，而新建的任务是 push 到数组末尾的，
   * 不排序时刚建好的任务会落在屏幕外，用户以为「没建上」（真机实测 2026-09-26 复现）。
   * 就地排序并原样返回，调用方可以直接用返回值。
   */
  static sortToday(rows: TodoTaskRow[]): TodoTaskRow[] {
    rows.sort((a: TodoTaskRow, b: TodoTaskRow) => {
      const da = a.dueMs > 0 ? a.dueMs : Number.MAX_SAFE_INTEGER;
      const db = b.dueMs > 0 ? b.dueMs : Number.MAX_SAFE_INTEGER;
      return da - db;
    });
    return rows;
  }

  /** 今日事列表：完整版分类器聚合结果（已含开关并入的明日/无时间），按截止先后排好序 */
  static async getTodayTasks(ctx: common.Context): Promise<TodoTaskRow[]> {
    const agg = await StoreService.getTodayAggregate(ctx);
    return StoreService.sortToday(agg.today.slice());
  }

  /**
   * 今日顶部统计口径（V1.1.0 起独立于「聚合明日事 / 聚合未设置时间任务」两个开关）。
   *
   * 开关只决定列表里多显示哪些任务，不改变「今天要做多少」这个数字；
   * 否则用户一开开关，顶部完成率就会莫名其妙翻倍。
   */
  static async getTodayStatScope(ctx: common.Context): Promise<TodayOverview> {
    const all = await StoreService.getAllTasks(ctx);
    const today = TimeUtil.dayStart(Date.now());
    let dueToday = 0;
    let overdue = 0;
    let myDay = 0;
    let done = 0;
    let total = 0;
    for (const t of all) {
      const inScope = t.myDay === 1 || TaskDateClassifier.matchesDay(t, today)
        || TaskDateClassifier.isOverdue(t, today);
      if (!inScope) {
        continue;
      }
      total++;
      if (t.status === 'completed') {
        done++;
        continue;
      }
      if (TaskDateClassifier.isOverdue(t, today)) {
        overdue++;
      } else if (TaskDateClassifier.matchesDay(t, today)) {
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

  /** 今日事概览：今日截止、已逾期、我的一天（均只计未完成）+ 基础进度 */
  static async getTodayOverview(ctx: common.Context): Promise<TodayOverview> {
    return StoreService.getTodayStatScope(ctx);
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
      startMs: 0,
      startMin: -1,
      trashListId: '',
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
      recurDone: 0,
      myDay: draft.myDay ? 1 : 0,
      calOn: draft.calOn ? 1 : 0,
      completedAt: 0,
      // 表单里的提醒时刻要原样落库：SyncEngine 推新建时会把它带进 GraphService.createTask
      // 的 reminderDateTime，这里写 0 的话整条链路（本地→微软→回流）都会丢提醒。
      remindMs: draft.remindMs !== undefined ? draft.remindMs : 0,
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
   *
   * V1.1.1 系列推进（对照 App 0.7.5 §13/§14/§20）：完成重复任务 = 完成**当前期**——
   * ① 先登记「待下发完成」（推进后 status 不再是 completed，完成下发全靠登记表驱动）；
   * ② 系列行立即推进到下一期并回到「未完成」（剩余次数仍显示在未完成任务里）；
   * ③ 已完成的一期改由 `recurinst:` 历史行承载；序列用尽时行保持 completed、规则不清空。
   */
  static async editLocalTask(ctx: common.Context, id: string, patch: LocalTaskPatch): Promise<void> {
    await StoreService.ready(ctx);
    const idx = StoreService.indexOfTask(id);
    if (idx < 0) {
      return;
    }
    const row = StoreService.tasks[idx];
    // recurinst: 历史行被取消勾选 =「这一期其实没做」→ 挪回系列并撤掉这条记录（App reopenRecurInstance）
    if (StoreService.isRecurInstanceId(id) && patch.status !== undefined
      && patch.status !== 'completed') {
      await StoreService.reopenRecurInstance(ctx, row);
      return;
    }
    // 编辑弹窗是整单保存（所有字段都带值）：判断「用户是否真的动过」要看值是否相等，
    // 否则弹窗内勾完成会因为带了 dueMs 而被当成改期、系列不推进
    const dueUnchanged = patch.dueMs === undefined || patch.dueMs === row.dueMs;
    const recurUnchanged = patch.recur === undefined || patch.recur === row.recur;
    let seriesAdvanced = false;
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
    // 用户显式改过重复规则：注销旧的完成计数、登记「允许下发 recurrence」（普通同步一律 omitRecur）
    if (patch.recur !== undefined && patch.recur !== row.recur) {
      row.recurDone = 0;
      await StoreService.setMeta(ctx, `${RECUR_USER_EDIT_PREFIX}${row.id}`, '1');
    }
    if (patch.status !== undefined) {
      // 完成时刻：标记完成时记录，取消完成清零
      if (patch.status === 'completed') {
        if (row.recur.length > 0 && row.status !== 'completed' && row.dueMs > 0
          && dueUnchanged && recurUnchanged) {
          // 只完成（未同时改期/改规则）：完成当前期并把系列推进到下一期
          await StoreService.completeSeriesOccurrence(ctx, row);
          seriesAdvanced = true;
        } else {
          row.status = patch.status;
          if (row.completedAt <= 0) {
            row.completedAt = Date.now();
          }
        }
      } else {
        const wasCompleted = row.status === 'completed';
        row.status = patch.status;
        row.completedAt = 0;
        if (wasCompleted && row.recur.length > 0) {
          // 取消完成 = 这一期没做：必须同步撤销「待下发的完成」，
          // 否则下一轮同步仍会把这一期发给微软，服务端照样推进系列
          await StoreService.removeRecurDonePush(ctx, row.id, row.dueMs > 0 ? row.dueMs : 0);
          if (row.recurDone > 0) {
            row.recurDone--;
          }
          if (dueUnchanged && recurUnchanged) {
            const snap = await StoreService.readRecurSnapshot(ctx, row.id);
            if (snap !== null) {
              row.dueMs = snap.dueMs;
              row.dueMin = snap.dueMin;
              row.remindMs = snap.remindMs;
            }
          }
          await StoreService.clearRecurSnapshot(ctx, row.id);
        }
      }
    }
    if (patch.dueMs !== undefined && !seriesAdvanced) {
      // 系列刚推进过：patch 里的截止日是完成前旧值，绝不能把推进结果覆盖回去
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
      // trashListId 非空 = 因「删除清单」连带进来的任务：恢复清单时整批搬回，
      // 不允许单独恢复，因此不出现在这个列表里。
      if (t.deletedAt > 0 && t.trashListId === '' && t.pendingOp !== OP_DELETE) {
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
    StoreService.trashLists = [];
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
    StoreService.writeText(ctx, F_TRASH_LISTS,
      JSON.stringify({ v: DOC_V, lists: [] } as TrashListsDoc));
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
    // 清单回收站一并纳入快照：恢复必须整体成功或整体回滚，
    // 否则「导了新备份、回收站条目却还在」会让用户点恢复时拿到一份幽灵数据。
    const trashSnapshot = JSON.stringify(StoreService.trashLists);
    let addedLists = 0;
    let addedTasks = 0;
    let updatedTasks = 0;
    const skipped = 0;
    try {
      if (replace) {
        StoreService.tasks = [];
        StoreService.lists = [];
        StoreService.trashLists = [];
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
          target.recurDone = typeof t.recurDone === 'number' && t.recurDone >= 0
            ? t.recurDone : target.recurDone;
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
      StoreService.trashLists = JSON.parse(trashSnapshot) as TrashListRow[];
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
    dueMin: t.dueMin !== undefined ? t.dueMin : -1,
    remindMs: t.remindMs !== undefined ? t.remindMs : 0
  };
  return draft;
}
