import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { calendarManager } from '@kit.CalendarKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { StoreService } from './StoreService';
import { TodoTaskRow, UpcomingEvent } from '../model/TodoModels';

/**
 * 日历桥（共享内核 `calendar-bridge` 的元服务侧）。
 *
 * ## 与完整 App 的两处结构性差异（元服务 API 集限制，实测确认）
 *
 * 1. **不能创建专属日历**：`CalendarManager.createCalendar` 未标注 `@atomicservice`，
 *    编译期报 `11706010`。因此元服务只能使用 `getCalendar()` 返回的**默认日历**。
 *    后果：无法用「日历账户名」区分投影归属，改为**事件级标记**
 *    —— 本元服务写入的日程在 `description` 末尾带 `#TodoHub:atomic:v1 task:<id>`，
 *    读、改、删一律先按该标记过滤，绝不触碰用户或其他应用的事件。
 *
 * 2. **不能更新已有日程**：`Calendar.updateEvent` 不在元服务 API 集内；
 *    而 `CalendarManager.editEvent` 语义是「打开系统事件编辑页新建事件」（返回值是新事件 ID），
 *    并非更新。故投影内容变化时统一走「删旧 + 建新」，由调用方更新 eventId 映射。
 *
 * 可用面（均已核对 d.ts 的 `@atomicservice` 标注）：
 * `getCalendarManager` / `getCalendar(account?)` / `Calendar.addEvent` /
 * `Calendar.deleteEvent(id, callback)` / `Calendar.queryEventInstances` / 全部 `Event` 字段。
 *
 * ## 投影所有者机制（转化方案 3.3「必须单设备单写入端」，V2 改为接力语义）
 *
 * 旧口径是「先清理旧所有者，再启用新所有者」，切换一次就清空一次，用户已投影的
 * 完整内容会消失再重建。现改为**接力**：
 *
 * - 切换所有者只交接「写入权」，**不删除任何日程**；另一端此前投影的内容原样保留；
 * - 交回所有权时**保留 eventId 映射**，切回本端时 SyncEngine 会按映射「删旧 + 建新」
 *   在同一批日程上继续维护，既不丢内容也不会建出第二份（重复的根因是映射丢失）；
 * - 因此接管时**不再因对方仍在投影而拒绝**，只把对方日程数报给 UI 作提示；
 * - 只有用户在本页显式点「彻底清理本端投影」时才会真正删除，见 clearOwnProjection。
 *
 * 两端日程天然分处不同日历（元服务只能写默认日历，完整 App 写专属日历
 * `hmostodo_mstodo`），且完整 App 的 scanCalendar 会把它专属日历里没有自身
 * eventId 映射的事件当孤儿删除 —— 所以元服务**绝不能**往该专属日历写入。
 */
export class CalendarBridge {
  /* ---------------- 标记 ---------------- */

  /** 事件归属标记：使用零宽二进制编码，系统日历备注中完全不可见。 */
  private static readonly MARK = '#TodoHub:atomic:v1';
  private static readonly MARK_TASK = 'task:';
  private static readonly ZW_START = '\u2063';
  private static readonly ZW_ZERO = '\u200B';
  private static readonly ZW_ONE = '\u200C';
  private static readonly ZW_END = '\u2064';
  /** 扫描窗口：前后各 5 年，覆盖任意合理截止日期的投影 */
  private static readonly SCAN_SPAN_MS = 5 * 365 * 86400000;

  /** 把归属标记编码成只含零宽字符的 16-bit 字符流。 */
  private static encodeHidden(value: string): string {
    let bits = '';
    for (let i = 0; i < value.length; i++) {
      const code = value.charCodeAt(i);
      for (let bit = 15; bit >= 0; bit--) {
        bits += ((code >> bit) & 1) === 1 ? CalendarBridge.ZW_ONE : CalendarBridge.ZW_ZERO;
      }
    }
    return bits;
  }

  /** 从零宽字符流解码归属标记。异常/不完整数据返回空串。 */
  private static decodeHidden(bits: string): string {
    if (bits.length === 0 || bits.length % 16 !== 0) {
      return '';
    }
    let value = '';
    for (let i = 0; i < bits.length; i += 16) {
      let code = 0;
      for (let bit = 0; bit < 16; bit++) {
        code = code * 2 + (bits.charAt(i + bit) === CalendarBridge.ZW_ONE ? 1 : 0);
      }
      value += String.fromCharCode(code);
    }
    return value;
  }

  /** 给事件说明打上本端标记；系统日历备注中只显示业务文案，不显示归属标记。 */
  static stamp(taskId: string, base: string): string {
    const mark = `${CalendarBridge.MARK} ${CalendarBridge.MARK_TASK}${taskId}`;
    return `${base}${CalendarBridge.ZW_START}${CalendarBridge.encodeHidden(mark)}${CalendarBridge.ZW_END}`;
  }

  /** 解码零宽包装，兼容历史版本的明文标记。 */
  private static normalizeDescription(desc: string): string {
    const start = desc.indexOf(CalendarBridge.ZW_START);
    if (start < 0) {
      return desc;
    }
    const end = desc.indexOf(CalendarBridge.ZW_END, start + CalendarBridge.ZW_START.length);
    if (end < 0) {
      return desc;
    }
    const bits = desc.substring(start + CalendarBridge.ZW_START.length, end);
    const decoded = CalendarBridge.decodeHidden(bits);
    if (decoded.length === 0) {
      return desc;
    }
    return `${desc.substring(0, start)}${decoded}${desc.substring(end + CalendarBridge.ZW_END.length)}`;
  }

  /** 判断事件是否由本元服务写入 */
  static isOwnEvent(desc: string): boolean {
    return CalendarBridge.normalizeDescription(desc).indexOf(CalendarBridge.MARK) >= 0;
  }

  /** 从事件说明中取回任务 ID（非本端事件返回空串） */
  static taskIdOf(desc: string): string {
    const normalized = CalendarBridge.normalizeDescription(desc);
    const at = normalized.indexOf(CalendarBridge.MARK);
    if (at < 0) {
      return '';
    }
    const rest = normalized.substring(at + CalendarBridge.MARK.length).trim();
    if (!rest.startsWith(CalendarBridge.MARK_TASK)) {
      return '';
    }
    return rest.substring(CalendarBridge.MARK_TASK.length).trim();
  }

  /* ---------------- 权限 ---------------- */

  static async requestCalendarPermissions(ctx: common.Context): Promise<boolean> {
    const atManager = abilityAccessCtrl.createAtManager();
    const perms: Array<Permissions> =
      ['ohos.permission.READ_CALENDAR', 'ohos.permission.WRITE_CALENDAR'];
    const result = await atManager.requestPermissionsFromUser(ctx, perms);
    for (const r of result.authResults) {
      if (r !== 0) {
        return false;
      }
    }
    return true;
  }

  /** 是否已授予日历权限（不弹窗，供开关开启前判断） */
  static hasCalendarPermission(ctx: common.Context): boolean {
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const token = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION).appInfo.accessTokenId;
      return atManager.checkAccessTokenSync(token, 'ohos.permission.READ_CALENDAR')
        === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED
        && atManager.checkAccessTokenSync(token, 'ohos.permission.WRITE_CALENDAR')
        === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (e) {
      return false;
    }
  }

  /* ---------------- 开关与所有者 ---------------- */

  /**
   * 系统日历同步总开关（**默认关**，V1.0.0 起）。
   *
   * 微软待办与系统日历双向同步会向系统默认日历写入、并接收日历侧改动回流，
   * 属于**有副作用**的能力：早期版本默认开启，用户一装上元服务就会看到日历里
   * 多出日程、且不清楚来源。V1.0.0 起改为默认关闭，由用户在「我的 → 系统日历」
   * 手动打开（打开时同时申请日历权限并接管投影所有权）。
   * 语义：`=== '1'` 才算开，未设置即视为关。
   */
  static async calSyncEnabled(ctx: common.Context): Promise<boolean> {
    return (await StoreService.getMeta(ctx, 'cal_sync_on')) === '1';
  }

  static async setCalSyncEnabled(ctx: common.Context, on: boolean): Promise<void> {
    await StoreService.setMeta(ctx, 'cal_sync_on', on ? '1' : '0');
  }

  static async isProjectionOwner(ctx: common.Context): Promise<boolean> {
    return (await StoreService.getMeta(ctx, 'cal_projection_owner')) === 'atomic';
  }

  /** 全天日程 9:00 提醒（默认开）：全天日程的 reminderTime 以「当天 9:00」为锚点，0 即 9:00 整 */
  static async reminder9amEnabled(ctx: common.Context): Promise<boolean> {
    return (await StoreService.getMeta(ctx, 'cal_reminder_9am')) !== '0';
  }

  static async setReminder9am(ctx: common.Context, on: boolean): Promise<void> {
    await StoreService.setMeta(ctx, 'cal_reminder_9am', on ? '1' : '0');
  }

  /** 完成后是否保留日程（默认删） */
  static async doneKeepEnabled(ctx: common.Context): Promise<boolean> {
    return (await StoreService.getMeta(ctx, 'cal_done_keep')) === '1';
  }

  static async setDoneKeep(ctx: common.Context, on: boolean): Promise<void> {
    await StoreService.setMeta(ctx, 'cal_done_keep', on ? '1' : '0');
  }

  /* ---------------- 默认日历（元服务唯一可用的日历） ---------------- */

  /** 取系统默认日历。元服务无 `createCalendar` 能力，故不创建、只复用。 */
  static async defaultCalendar(ctx: common.Context): Promise<calendarManager.Calendar> {
    const mgr = calendarManager.getCalendarManager(ctx);
    return await mgr.getCalendar();
  }

  /** 探测完整 App 的专属日历与日程数（只读，不修改对方数据） */
  static async probeOtherOwner(ctx: common.Context): Promise<OtherOwnerProbe> {
    const probe: OtherOwnerProbe = { appCalendarPresent: false, appEventCount: 0 };
    try {
      const mgr = calendarManager.getCalendarManager(ctx);
      const account: calendarManager.CalendarAccount = {
        name: 'hmostodo_mstodo',
        type: calendarManager.CalendarType.LOCAL,
        displayName: '待办中枢'
      };
      // 账户不存在时抛 23900003（since API 23），据此判定完整 App 是否已建日历
      const cal = await mgr.getCalendar(account);
      probe.appCalendarPresent = true;
      const now = Date.now();
      const events = await cal.queryEventInstances(now - CalendarBridge.SCAN_SPAN_MS,
        now + CalendarBridge.SCAN_SPAN_MS);
      probe.appEventCount = events.length;
    } catch (e) {
      // 账户不存在（23900003）或权限不足 → 视为对方未投影
    }
    return probe;
  }

  /** 所有者状态：用于设置页提示与交接引导 */
  static async ownerState(ctx: common.Context): Promise<OwnerState> {
    const mine = await CalendarBridge.isProjectionOwner(ctx);
    const probe = await CalendarBridge.probeOtherOwner(ctx);
    const otherActive = probe.appCalendarPresent && probe.appEventCount > 0;
    if (mine && otherActive) {
      return 'both';
    }
    if (mine) {
      return 'atomic';
    }
    return otherActive ? 'app' : 'none';
  }

  /**
   * 接管投影所有者（接力语义）。
   *
   * 不再要求对方先清理：另一端已投影的日程整体保留，本端在其基础上接力投影。
   * 本端原有的 eventId 映射也一并保留，因此接管后 SyncEngine 会在原日程上
   * 「删旧 + 建新」继续维护，而不是重建出第二份。
   *
   * @returns 另一端（完整 App）当前已投影的日程条数，仅用于向用户提示，不影响接管。
   */
  static async claimOwnership(ctx: common.Context): Promise<number> {
    const alreadyOwner = await CalendarBridge.isProjectionOwner(ctx);
    const probe = await CalendarBridge.probeOtherOwner(ctx);
    const others = probe.appCalendarPresent ? probe.appEventCount : 0;
    // 双端切换必须由用户先关闭另一端开关；元服务不能自动关闭完整 App 投影。
    if (!alreadyOwner && others > 0) {
      throw new Error('请先手动关闭待办中枢 App 投影开关，再接管元服务日历投影');
    }
    await StoreService.setMeta(ctx, 'cal_projection_owner', 'atomic');
    await StoreService.addLog(ctx, 'info', others > 0
      ? `已接管日历投影（接力）：保留完整 App 此前投影的 ${others} 条日程`
      : '已接管日历投影');
    return others;
  }

  /** 本端当前已投影的日程条数（只读，用于交接后的提示文案） */
  static async ownProjectionCount(ctx: common.Context): Promise<number> {
    try {
      return (await CalendarBridge.ownEvents(ctx)).length;
    } catch (e) {
      return 0;
    }
  }

  /** 清理元服务自身的全部投影：只删带本端标记的日程，并重置本地映射 */
  static async clearOwnProjection(ctx: common.Context): Promise<number> {
    let removed = 0;
    try {
      const events = await CalendarBridge.ownEvents(ctx);
      for (const ev of events) {
        const id = ev.id ?? 0;
        if (id > 0) {
          try {
            await CalendarBridge.deleteEventById(ctx, id);
            removed++;
          } catch (e) {
            // 事件已不存在
          }
        }
      }
    } catch (e) {
      // 无权限或日历不可用：仍然重置本地映射，保证状态一致
    }
    await StoreService.resetCalendarProjection(ctx);
    await StoreService.addLog(ctx, 'info', `已清理元服务日历投影 ${removed} 条`);
    return removed;
  }

  /**
   * 交回投影所有权（接力语义）：只交出写入权，**保留已投影日程与 eventId 映射**。
   *
   * 保留日程 → 另一端接管时内容不消失；保留映射 → 切回本端时在同一批日程上继续，
   * 不会因为映射丢失而建出重复的第二份。
   *
   * @returns 保留下来的本端日程条数（供 UI 告知用户「这些内容已保留」）。
   */
  static async releaseOwnership(ctx: common.Context): Promise<number> {
    const kept = await CalendarBridge.ownProjectionCount(ctx);
    await StoreService.setMeta(ctx, 'cal_projection_owner', '');
    await StoreService.addLog(ctx, 'info',
      `已交回投影所有权（接力）：保留本端已投影的 ${kept} 条日程与映射`);
    return kept;
  }

  /* ---------------- 日程读写（原子安全封装） ---------------- */

  /** 读取默认日历中**本端写入**的全部日程（已按标记过滤） */
  static async ownEvents(ctx: common.Context): Promise<calendarManager.Event[]> {
    const cal = await CalendarBridge.defaultCalendar(ctx);
    const now = Date.now();
    const all = await cal.queryEventInstances(now - CalendarBridge.SCAN_SPAN_MS,
      now + CalendarBridge.SCAN_SPAN_MS);
    const mine: calendarManager.Event[] = [];
    for (const ev of all) {
      if (CalendarBridge.isOwnEvent(ev.description ?? '')) {
        mine.push(ev);
      }
    }
    return mine;
  }

  /** 新增投影日程（自动打标记） */
  static async addEvent(ctx: common.Context, taskId: string,
    event: calendarManager.Event): Promise<number> {
    const cal = await CalendarBridge.defaultCalendar(ctx);
    event.description = CalendarBridge.stamp(taskId, event.description ?? '');
    return await cal.addEvent(event);
  }

  /**
   * 删除日程。元服务 API 集只放行回调式重载（`deleteEvent(id): Promise<void>` 未标注
   * `@atomicservice`），故此处用 Promise 包装回调。
   */
  static async deleteEventById(ctx: common.Context, eventId: number): Promise<void> {
    const cal = await CalendarBridge.defaultCalendar(ctx);
    await new Promise<void>((resolve: () => void, reject: (e: Error) => void) => {
      cal.deleteEvent(eventId, (err: BusinessError) => {
        if (err) {
          reject(err as Error);
        } else {
          resolve();
        }
      });
    });
  }

  /** 读取未来若干天本元服务写入系统日历的日程（日历页展示用） */
  static async readUpcoming(ctx: common.Context, days: number): Promise<UpcomingEvent[]> {
    const cal = await CalendarBridge.defaultCalendar(ctx);
    const start = Date.now() - 86400000;
    const end = start + days * 86400000;
    const events = await cal.queryEventInstances(start, end);
    const list: UpcomingEvent[] = [];
    for (const ev of events) {
      if (!CalendarBridge.isOwnEvent(ev.description ?? '')) {
        continue;
      }
      list.push({ id: ev.id ?? 0, title: ev.title ?? '', startMs: ev.startTime ?? 0 });
    }
    list.sort((a: UpcomingEvent, b: UpcomingEvent) => a.startMs - b.startMs);
    return list;
  }

  /** 删除任务对应的日程并清空映射 */
  static async deleteEventOfRow(ctx: common.Context, row: TodoTaskRow): Promise<void> {
    if (row.eventId <= 0) {
      return;
    }
    try {
      await CalendarBridge.deleteEventById(ctx, row.eventId);
    } catch (e) {
      // 事件已不存在时忽略
    }
    await StoreService.setEventId(ctx, row.id, 0);
  }

  /** 任务完成/删除前清理其日程（受「完成后保留日程」设置与总开关约束） */
  static async removeTaskEvent(ctx: common.Context, taskId: string,
    respectDoneKeep: boolean): Promise<void> {
    const row = await StoreService.getTaskRow(ctx, taskId);
    if (row === null || row.eventId <= 0) {
      return;
    }
    if (!(await CalendarBridge.calSyncEnabled(ctx))) {
      return;
    }
    if (respectDoneKeep && await CalendarBridge.doneKeepEnabled(ctx)) {
      return;
    }
    await CalendarBridge.deleteEventOfRow(ctx, row);
  }
}

/** 投影所有者状态（用于设置页与交接引导页展示） */
export type OwnerState = 'atomic' | 'app' | 'none' | 'both';

/** 双端共装检测结果 */
export interface OtherOwnerProbe {
  /** 是否检测到完整 App 的专属日历 */
  appCalendarPresent: boolean;
  /** 完整 App 日历中的日程数（>0 说明对方正在投影） */
  appEventCount: number;
}
