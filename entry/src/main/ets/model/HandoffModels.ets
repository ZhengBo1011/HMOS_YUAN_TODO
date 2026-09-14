import { TodoTaskRow } from './TodoModels';
import { SealedPayload } from '../util/CryptoUtil';

/**
 * 数据搬运模型：明文 JSON 全量导出 + 加密交接包（转化方案 3.4 本地状态迁移）。
 *
 * 两类文件的职责分工：
 * - `TodoHub` JSON 全量导出：与完整 App 同 schema，人可读、可长期保存；
 *   完整 App 能直接导入，元服务也能读回。微软清单与任务通过重新授权全量拉取恢复，
 *   该文件的价值在于保留本地标记（我的一天、日历偏好）与可离线查阅的快照。
 * - 加密交接包：带版本号与来源标记、AES-256-GCM 加密、口令由用户自持；
 *   只承载「本地状态」（我的一天标记、日历偏好、卡片偏好、激活/打赏记录），
 *   **绝不包含微软 refresh_token**。
 */

/** 明文导出文档 schema 版本（与 App 的 EXPORT_SCHEMA 对齐） */
export const EXPORT_SCHEMA: number = 1;
/** 导出文档标识：与完整 App 一致，保证两端互认 */
export const EXPORT_APP_TAG: string = 'TodoHub';

/** 交接包标识与版本 */
export const HANDOFF_MAGIC: string = 'TodoHubHandoff';
export const HANDOFF_SCHEMA: number = 1;
/** 来源标记 */
export const SOURCE_ATOMIC: string = 'atomic';
export const SOURCE_APP: string = 'app';

/** 备份中的清单行（含排序 position，与 App 同构） */
export interface ExportListRow {
  id: string;
  displayName: string;
  wellKnown: string;
  /** 元服务不含完全本地清单，恒为 0；保留字段以与 App 互认 */
  isLocal: number;
  position: number;
}

/** 明文 JSON 全量导出文档 */
export interface ExportDoc {
  app: string;
  schema: number;
  versionName: string;
  exportedAt: number;
  /** 导出入口：'atomic' | 'app' */
  source: string;
  lists: ExportListRow[];
  tasks: TodoTaskRow[];
  /** 元服务不含待办属性体系，恒为空数组（App 导入时会回落默认属性） */
  tagConfig: Object[];
}

/** 单条任务的本地偏好（交接包按微软任务 id 承载） */
export interface HandoffTaskPref {
  /** 微软任务 id：重新登录全量拉取后按此 id 匹配回填 */
  id: string;
  listId: string;
  /** 是否在我的一天 */
  myDay: number;
  /** 是否投影到系统日历 */
  calOn: number;
  /** 是否被用户从日历移除（不再投影） */
  calHidden: number;
  /** 截止时刻（当日分钟数） */
  dueMin: number;
  /** 提醒时刻（微软字段透传） */
  remindMs: number;
  /** 完成时刻（本地统计用） */
  completedAt: number;
}

/** 元服务设置与权益记录 */
export interface HandoffPrefs {
  /** 系统日历同步总开关 */
  calSyncOn: boolean;
  /** 唯一卡片外观：'solid' 标准 / 'translucent' 半透明 */
  cardMode: string;
  /** 元服务是否已激活 */
  activated: boolean;
  activatedAt: number;
  /** 打赏次数（仅支持记录，不解锁功能） */
  supportCount: number;
}

export function emptyHandoffPrefs(): HandoffPrefs {
  const prefs: HandoffPrefs = {
    calSyncOn: true, cardMode: 'solid',
    activated: false, activatedAt: 0, supportCount: 0
  };
  return prefs;
}

/** 交接包明文载荷 */
export interface HandoffPayload {
  prefs: HandoffPrefs;
  taskPrefs: HandoffTaskPref[];
}

/** 加密交接包外层文档（明文头 + 密文载荷） */
export interface HandoffDoc {
  magic: string;
  schema: number;
  source: string;
  versionName: string;
  exportedAt: number;
  /** 密钥派生算法标识 */
  kdf: string;
  iterations: number;
  /** 加密算法标识 */
  cipher: string;
  /** 参与认证的附加数据（绑定文档头，防头字段被改写） */
  aad: string;
  sealed: SealedPayload;
}

/** 交接包导入预览（确认前展示，禁止导入后自动删除任何数据） */
export interface HandoffPreview {
  source: string;
  exportedAt: number;
  prefs: HandoffPrefs;
  taskPrefs: HandoffTaskPref[];
  /** 能在本机微软任务中匹配到、可立即恢复的条数 */
  matched: number;
  /** 本机尚未同步到的条数（重新登录并同步后可再次导入） */
  unmatched: number;
}

/** 交接包外层 AAD：绑定 magic/schema/source，篡改任一字段都会导致解密失败 */
export function handoffAad(schema: number, source: string): string {
  return `${HANDOFF_MAGIC}|${schema}|${source}`;
}
