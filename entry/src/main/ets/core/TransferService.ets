import { common, bundleManager } from '@kit.AbilityKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { StoreService, ImportResult } from './StoreService';
import { CalendarBridge } from './CalendarBridge';
import { WidgetService, CardMode } from './WidgetService';
import { EntitlementService } from './EntitlementService';
import { ExportDoc, ExportListRow, EXPORT_APP_TAG, EXPORT_SCHEMA,
  HandoffDoc, HandoffPayload, HandoffPreview, HandoffPrefs, HandoffTaskPref,
  HANDOFF_MAGIC, HANDOFF_SCHEMA, SOURCE_ATOMIC, emptyHandoffPrefs, handoffAad } from '../model/HandoffModels';
import { TodoTaskRow } from '../model/TodoModels';
import { CryptoUtil, SealedPayload } from '../util/CryptoUtil';
import { CryptoUnavailableError } from '../util/ErrorUtil';
import { TimeUtil } from '../util/TimeUtil';

/** 明文备份解析结果（导入前给用户看数量、确认模式用） */
export interface BackupPreview {
  lists: ExportListRow[];
  tasks: TodoTaskRow[];
  /** 被跳过的完整 App 专属行（本地待办 / 回收站），元服务不承接 */
  skippedAppOnly: number;
}

/** 交接包导入结果 */
export interface HandoffApplyResult {
  /** 已恢复本地偏好的任务数 */
  applied: number;
  /** 本机尚未同步到、无法立即恢复的任务数 */
  unmatched: number;
  /** 是否已应用设置（日历开关 / 卡片外观） */
  prefsApplied: boolean;
}

/**
 * 数据搬运服务（转化方案 2.1「数据导入与导出」+ 3.4「本地状态迁移」）。
 *
 * 两条通道：
 * 1. **JSON 全量导出**：与完整 App 同 schema（`app: 'TodoHub'`），App 可直接导入；
 *    元服务也能读回。导出内容含清单、任务快照与本地标记。
 * 2. **加密交接包**：AES-256-GCM + 用户口令，带版本号与来源标记，
 *    只承载本地状态（我的一天标记、日历偏好、卡片偏好、激活/打赏记录），
 *    **不含微软 refresh_token**。
 *
 * 安全口径（与方案 5.2 一致）：
 * - 导入顺序固定为 解析 → 校验版本与来源 → 预览冲突 → 只读比对 → 用户确认 → 写入；
 * - 禁止导入后自动批量删除任何数据；
 * - 交接包中的激活记录仅作为「权益恢复信息」展示与客服核对依据，
 *   真实权益恢复一律走 IAP 恢复购买（平台校验），不接受文件内的激活标记直接开通，
 *   避免用户自行改写文件伪造权益。
 */
export class TransferService {
  /* ---------------- 版本信息 ---------------- */

  private static versionName(): string {
    try {
      return bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).versionName;
    } catch (e) {
      return '';
    }
  }

  /* ---------------- JSON 全量导出 ---------------- */

  static async buildJson(ctx: common.Context): Promise<string> {
    const doc: ExportDoc = {
      app: EXPORT_APP_TAG,
      schema: EXPORT_SCHEMA,
      versionName: TransferService.versionName(),
      exportedAt: Date.now(),
      source: SOURCE_ATOMIC,
      lists: await StoreService.exportAllLists(ctx),
      tasks: await StoreService.getAllTasks(ctx),
      tagConfig: []
    };
    return JSON.stringify(doc, null, 2);
  }

  static jsonFileName(): string {
    return `待办中枢备份_${TimeUtil.stamp()}.json`;
  }

  /**
   * 解析并校验明文备份（字段级防御解码）。
   * 显式跳过完整 App 专属数据：完全本地清单任务（isLocal=1）与回收站行（deletedAt>0）。
   */
  static parseBackup(text: string): BackupPreview | null {
    try {
      const doc = JSON.parse(text) as Record<string, Object>;
      if (String(doc['app'] ?? '') !== EXPORT_APP_TAG) {
        return null;
      }
      const schema = TransferService.numOf(doc, 'schema', 0);
      if (schema <= 0 || schema > EXPORT_SCHEMA) {
        return null;
      }
      const rawLists = doc['lists'] !== undefined ? doc['lists'] as Object[] : [];
      const rawTasks = doc['tasks'] !== undefined ? doc['tasks'] as Object[] : [];
      const lists: ExportListRow[] = [];
      for (const item of rawLists) {
        const o = item as Record<string, Object>;
        // 完全本地清单是完整 App 专属能力，元服务不承接
        if (TransferService.numOf(o, 'isLocal', 0) === 1) {
          continue;
        }
        lists.push({
          id: String(o['id'] ?? ''),
          displayName: String(o['displayName'] ?? ''),
          wellKnown: String(o['wellKnown'] ?? ''),
          isLocal: 0,
          position: TransferService.numOf(o, 'position', 0)
        });
      }
      const tasks: TodoTaskRow[] = [];
      let skipped = 0;
      for (const item of rawTasks) {
        const o = item as Record<string, Object>;
        if (TransferService.numOf(o, 'isLocal', 0) === 1 || TransferService.numOf(o, 'deletedAt', 0) > 0) {
          skipped++;
          continue;
        }
        tasks.push(TransferService.decodeTask(o));
      }
      if (lists.length === 0 && tasks.length === 0) {
        return null;
      }
      const preview: BackupPreview = { lists: lists, tasks: tasks, skippedAppOnly: skipped };
      return preview;
    } catch (e) {
      return null;
    }
  }

  /** 执行明文导入（replace=true 覆盖，false 合并）；调用方必须先让用户确认 */
  static async applyBackup(ctx: common.Context, preview: BackupPreview,
    replace: boolean): Promise<ImportResult> {
    const result = await StoreService.importBackup(ctx, preview.lists, preview.tasks, replace);
    result.skippedAppOnly = preview.skippedAppOnly;
    await StoreService.addLog(ctx, 'info',
      `导入完成：清单 ${result.addedLists} · 新增任务 ${result.addedTasks} · ` +
      `合并更新 ${result.updatedTasks} · 跳过 App 专属 ${result.skippedAppOnly}`);
    await WidgetService.pushAll(ctx);
    return result;
  }

  private static numOf(o: Record<string, Object>, key: string, dft: number): number {
    const v = o[key];
    if (v === undefined) {
      return dft;
    }
    const n = Number(v);
    return Number.isNaN(n) ? dft : n;
  }

  /** 备份任务行 → 元服务 TodoTaskRow（缺省字段给安全默认值，容忍旧备份/手工编辑过的文件） */
  private static decodeTask(o: Record<string, Object>): TodoTaskRow {
    const row: TodoTaskRow = {
      id: String(o['id'] ?? ''),
      listId: String(o['listId'] ?? ''),
      listName: String(o['listName'] ?? ''),
      title: String(o['title'] ?? ''),
      status: String(o['status'] ?? 'notStarted'),
      importance: String(o['importance'] ?? 'normal'),
      dueMs: TransferService.numOf(o, 'dueMs', 0),
      dueMin: TransferService.numOf(o, 'dueMin', -1),
      // V1.1.0 三个后加字段：旧备份没有，按「未设置 / 非清单删除连带」兜底
      startMs: TransferService.numOf(o, 'startMs', 0),
      startMin: TransferService.numOf(o, 'startMin', -1),
      trashListId: String(o['trashListId'] ?? ''),
      lastModified: String(o['lastModified'] ?? ''),
      eventId: 0,
      etag: '',
      pendingOp: '',
      localEditedAt: TransferService.numOf(o, 'localEditedAt', 0),
      createdAt: TransferService.numOf(o, 'createdAt', 0),
      projTitle: '',
      projDueMs: 0,
      calHidden: TransferService.numOf(o, 'calHidden', 0),
      notes: String(o['notes'] ?? ''),
      steps: String(o['steps'] ?? '[]'),
      recur: String(o['recur'] ?? ''),
      // V1.1.1 系列已完成期数：旧备份没有 → 0（loadInternal 同口径）
      recurDone: TransferService.numOf(o, 'recurDone', 0),
      myDay: TransferService.numOf(o, 'myDay', 0),
      calOn: TransferService.numOf(o, 'calOn', 1),
      completedAt: TransferService.numOf(o, 'completedAt', 0),
      remindMs: TransferService.numOf(o, 'remindMs', 0),
      // 兼容旧备份：没有该字段即视为未删除（V1.0.0 起回收站软删标记）
      deletedAt: TransferService.numOf(o, 'deletedAt', 0)
    };
    return row;
  }

  /* ---------------- 加密交接包 ---------------- */

  /** 生成加密交接包（口令由用户自持，不落盘） */
  static async buildHandoff(ctx: common.Context, password: string): Promise<string> {
    // 加密能力是条件可用项（cryptoFramework 的部分 syscap 并非全设备具备）：
    // 先显式探测再动手，避免抛出难以理解的底层错误
    if (!CryptoUtil.available()) {
      throw new CryptoUnavailableError(CryptoUtil.UNSUPPORTED_MESSAGE);
    }
    const state = await EntitlementService.state(ctx);
    const prefs: HandoffPrefs = {
      calSyncOn: await CalendarBridge.calSyncEnabled(ctx),
      cardMode: await WidgetService.getCardMode(ctx),
      activated: state.activated,
      activatedAt: state.activatedAt,
      supportCount: state.supportCount
    };
    const rows = await StoreService.allTasks(ctx);
    const taskPrefs: HandoffTaskPref[] = [];
    for (const t of rows) {
      const pref: HandoffTaskPref = {
        id: t.id,
        listId: t.listId,
        myDay: t.myDay,
        calOn: t.calOn,
        calHidden: t.calHidden,
        dueMin: t.dueMin,
        remindMs: t.remindMs,
        completedAt: t.completedAt
      };
      taskPrefs.push(pref);
    }
    const payload: HandoffPayload = { prefs: prefs, taskPrefs: taskPrefs };
    const plain = JSON.stringify(payload);
    const aad = handoffAad(HANDOFF_SCHEMA, SOURCE_ATOMIC);
    const sealed: SealedPayload = await CryptoUtil.seal(password, plain, aad);
    const doc: HandoffDoc = {
      magic: HANDOFF_MAGIC,
      schema: HANDOFF_SCHEMA,
      source: SOURCE_ATOMIC,
      versionName: TransferService.versionName(),
      exportedAt: Date.now(),
      kdf: 'PBKDF2-SHA256',
      iterations: CryptoUtil.ITERATIONS,
      cipher: 'AES-256-GCM',
      aad: aad,
      sealed: sealed
    };
    await StoreService.addLog(ctx, 'info', `已导出加密交接包（本地偏好 ${taskPrefs.length} 条）`);
    return JSON.stringify(doc, null, 2);
  }

  static handoffFileName(): string {
    return `待办中枢交接包_${TimeUtil.stamp()}.tbh`;
  }

  /** 解析交接包：校验标识/版本/来源，用口令解密并做只读比对，返回预览（不解密成功返回 null） */
  static async parseHandoff(ctx: common.Context, text: string,
    password: string): Promise<HandoffPreview | null> {
    // 设备无加密能力时抛 CryptoUnavailableError，而不是返回 null。
    // 返回 null 会被调用方解读为「口令错误或载荷被篡改」，属于误导性提示。
    if (!CryptoUtil.available()) {
      throw new CryptoUnavailableError(CryptoUtil.UNSUPPORTED_MESSAGE);
    }
    let doc: HandoffDoc;
    try {
      doc = JSON.parse(text) as HandoffDoc;
    } catch (e) {
      return null;
    }
    if (doc.magic !== HANDOFF_MAGIC) {
      return null;
    }
    if (doc.schema <= 0 || doc.schema > HANDOFF_SCHEMA) {
      return null;
    }
    if (doc.aad !== handoffAad(doc.schema, doc.source)) {
      // 头字段与 AAD 不一致：疑似被改写，直接拒绝
      return null;
    }
    let payload: HandoffPayload;
    try {
      const plain = await CryptoUtil.open(password, doc.sealed, doc.aad);
      payload = JSON.parse(plain) as HandoffPayload;
    } catch (e) {
      // 口令错误或载荷被篡改（GCM 校验失败）
      return null;
    }
    const prefs = payload.prefs !== undefined ? payload.prefs : emptyHandoffPrefs();
    const taskPrefs = payload.taskPrefs !== undefined ? payload.taskPrefs : [];
    let matched = 0;
    for (const p of taskPrefs) {
      if (await StoreService.getTaskRow(ctx, p.id) !== null) {
        matched++;
      }
    }
    const preview: HandoffPreview = {
      source: doc.source,
      exportedAt: doc.exportedAt,
      prefs: prefs,
      taskPrefs: taskPrefs,
      matched: matched,
      unmatched: taskPrefs.length - matched
    };
    return preview;
  }

  /**
   * 应用交接包（调用方必须先让用户确认）。
   * 只回填本地偏好字段，不动云端字段、不清空任何既有数据、不入推送队列。
   */
  static async applyHandoff(ctx: common.Context, preview: HandoffPreview): Promise<HandoffApplyResult> {
    let applied = 0;
    for (const p of preview.taskPrefs) {
      const row = await StoreService.getTaskRow(ctx, p.id);
      if (row === null) {
        continue;
      }
      await StoreService.applyHandoffPref(ctx, p.id, p.myDay, p.calOn, p.calHidden,
        p.dueMin, p.completedAt);
      applied++;
    }
    await CalendarBridge.setCalSyncEnabled(ctx, preview.prefs.calSyncOn);
    const mode: CardMode = preview.prefs.cardMode === 'translucent' ? 'translucent' : 'solid';
    await WidgetService.setCardMode(ctx, mode);
    await StoreService.addLog(ctx, 'info',
      `交接包已应用：本地偏好 ${applied} 条 · 未匹配 ${preview.taskPrefs.length - applied} 条`);
    await WidgetService.pushAll(ctx);
    const result: HandoffApplyResult = {
      applied: applied,
      unmatched: preview.taskPrefs.length - applied,
      prefsApplied: true
    };
    return result;
  }

  /* ---------------- 文件读写（前台文件流程） ---------------- */

  /**
   * 弹出系统「保存」面板并把文本写入用户选择的位置；返回 uri（用户取消返回空串）。
   * picker 返回的 uri 由系统临时授权本元服务写入。
   */
  static async saveText(ctx: common.Context, fileName: string, content: string): Promise<string> {
    const docPicker = new picker.DocumentViewPicker(ctx);
    const opts = new picker.DocumentSaveOptions();
    opts.newFileNames = [fileName];
    const uris = await docPicker.save(opts);
    if (uris === undefined || uris.length === 0) {
      return '';
    }
    const file: fileIo.File = await fileIo.open(uris[0], fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      await fileIo.write(file.fd, content);
    } finally {
      await fileIo.close(file);
    }
    return uris[0];
  }

  /** 弹出系统选择面板读一个文件的文本内容（用户取消返回空串） */
  static async pickText(ctx: common.Context): Promise<string> {
    const docPicker = new picker.DocumentViewPicker(ctx);
    const opts = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    const uris = await docPicker.select(opts);
    if (uris === undefined || uris.length === 0) {
      return '';
    }
    const file = fileIo.openSync(uris[0], fileIo.OpenMode.READ_ONLY);
    try {
      const stat = fileIo.statSync(file.fd);
      const buf = new ArrayBuffer(stat.size > 0 ? stat.size : 1);
      const n = fileIo.readSync(file.fd, buf);
      const decoder = util.TextDecoder.create('utf-8');
      return decoder.decodeToString(new Uint8Array(buf.slice(0, n > 0 ? n : 0)));
    } finally {
      fileIo.closeSync(file);
    }
  }
}
