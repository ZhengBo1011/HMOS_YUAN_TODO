import { DateTimeTimeZone } from '../model/TodoModels';

/**
 * 时间相关工具：Graph 截止时间解析、日历全天日程的本地零点区间、展示文案。
 */
export class TimeUtil {
  private static readonly WEEKDAYS: string[] = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];

  private static readonly UTC_ZONES: string[] =
    ['utc', 'etc/utc', 'gmt', 'z', 'etc/gmt', 'gmt+0', 'gmt-0', 'etc/gmt+0', 'etc/gmt-0'];

  /** Graph dueDateTime 的 dateTime 形如 "2026-09-01T00:00:00.0000000"。
   *  待办截止按日期理解：本地时区表示取日期部分转本地当日零点；
   *  UTC 表示（部分客户端以 UTC 存储）须先按 UTC 解析再取本地自然日，
   *  否则跨时区同步后日期会整体偏移（如 8-31 00:00 UTC 被误读成 8-30）。
   *  结果统一取本地自然日零点；无法解析返回 0。 */
  static dueMsFromGraph(dt?: DateTimeTimeZone): number {
    if (!dt || !dt.dateTime) {
      return 0;
    }
    const datePart = dt.dateTime.split('T')[0].split(' ')[0];
    const segs = datePart.split('-');
    if (segs.length < 3) {
      return 0;
    }
    const y = Number(segs[0]);
    const m = Number(segs[1]);
    const d = Number(segs[2]);
    if (Number.isNaN(y) || Number.isNaN(m) || Number.isNaN(d)) {
      return 0;
    }
    let ms: number;
    const zone = (dt.timeZone ?? '').trim().toLowerCase();
    if (TimeUtil.UTC_ZONES.indexOf(zone) >= 0) {
      const timePart = dt.dateTime.split('T').length > 1 ? dt.dateTime.split('T')[1] : '00:00:00';
      const tsegs = timePart.split(':');
      const hh = tsegs.length > 0 ? Number(tsegs[0]) || 0 : 0;
      const mi = tsegs.length > 1 ? Number(tsegs[1]) || 0 : 0;
      const ss = tsegs.length > 2 ? Math.floor(Number(tsegs[2]) || 0) : 0;
      ms = new Date(Date.UTC(y, m - 1, d, hh, mi, ss)).getTime();
    } else {
      ms = new Date(y, m - 1, d).getTime();
    }
    if (Number.isNaN(ms)) {
      return 0;
    }
    return TimeUtil.dayStart(ms);
  }

  /** 写回方向的逆转换：本地零点毫秒 → Graph dueDateTime（当日 00:00 + 设备时区）；
   *  dueMin>=0 时写入当天的具体时刻 */
  static graphDueFromMs(dueMs: number, dueMin: number = -1): DateTimeTimeZone {
    const d = new Date(dueMs);
    const mm = `${d.getMonth() + 1}`.padStart(2, '0');
    const dd = `${d.getDate()}`.padStart(2, '0');
    let timePart = '00:00:00.0000000';
    if (dueMin >= 0) {
      const hh = `${Math.floor(dueMin / 60)}`.padStart(2, '0');
      const mi = `${dueMin % 60}`.padStart(2, '0');
      timePart = `${hh}:${mi}:00.0000000`;
    }
    return {
      dateTime: `${d.getFullYear()}-${mm}-${dd}T${timePart}`,
      timeZone: TimeUtil.deviceTimeZone()
    };
  }

  /** 从 Graph dueDateTime 提取截止时刻（当日分钟数）；日期级/00:00/UTC 存储返回 -1。
   *  UTC 存储按「本地自然日」理解（与 dueMsFromGraph 同口径），时刻部分不跨时区换算。 */
  static dueMinutesFromGraph(dt?: DateTimeTimeZone): number {
    if (!dt || !dt.dateTime) {
      return -1;
    }
    const zone = (dt.timeZone ?? '').trim().toLowerCase();
    if (TimeUtil.UTC_ZONES.indexOf(zone) >= 0) {
      return -1;
    }
    const parts = dt.dateTime.split('T');
    if (parts.length < 2) {
      return -1;
    }
    const tsegs = parts[1].split(':');
    if (tsegs.length < 2) {
      return -1;
    }
    const hh = Number(tsegs[0]) || 0;
    const mi = Number(tsegs[1]) || 0;
    const mins = hh * 60 + mi;
    return mins === 0 ? -1 : mins;
  }

  /** 分钟数 → HH:mm */
  static formatMinutes(min: number): string {
    const hh = `${Math.floor(min / 60)}`.padStart(2, '0');
    const mi = `${min % 60}`.padStart(2, '0');
    return `${hh}:${mi}`;
  }

  /** 截止展示（含时刻） */
  static formatDueWithTime(dueMs: number, dueMin: number): string {
    const base = TimeUtil.formatDue(dueMs);
    if (dueMs <= 0 || dueMin === undefined || dueMin < 0) {
      return base;
    }
    return `${base} ${TimeUtil.formatMinutes(dueMin)}`;
  }

  /** 重复规则的 range.startDate：有截止用截止日，否则今天（YYYY-MM-DD） */
  static graphStartDate(dueMs: number): string {
    const d = new Date(dueMs > 0 ? dueMs : Date.now());
    const mm = `${d.getMonth() + 1}`.padStart(2, '0');
    const dd = `${d.getDate()}`.padStart(2, '0');
    return `${d.getFullYear()}-${mm}-${dd}`;
  }

  /** 设备 IANA 时区：优先 Intl；失败时按偏移量映射到 Etc/GMT（注意其符号与 UTC 偏移相反） */
  static deviceTimeZone(): string {
    try {
      const tz = Intl.DateTimeFormat().resolvedOptions().timeZone;
      if (tz !== undefined && tz !== null && tz.length > 0) {
        return tz;
      }
    } catch (e) {
      // 继续走偏移量兜底
    }
    const minutes = -new Date().getTimezoneOffset();
    if (minutes === 0) {
      return 'UTC';
    }
    return minutes > 0 ? `Etc/GMT-${Math.round(minutes / 60)}` : `Etc/GMT+${Math.round(-minutes / 60)}`;
  }

  /** 某毫秒时刻所在自然日的本地零点 */
  static dayStart(ms: number): number {
    const d = new Date(ms);
    return new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
  }

  /** 全天日程区间：当日零点 ~ 次日零点 */
  static dayRange(ms: number): [number, number] {
    const start = TimeUtil.dayStart(ms);
    return [start, start + 86400000];
  }

  static dayDiff(fromMs: number, toMs: number): number {
    return Math.round((TimeUtil.dayStart(toMs) - TimeUtil.dayStart(fromMs)) / 86400000);
  }

  /** 任务截止的展示文案 */
  static formatDue(dueMs: number): string {
    if (dueMs <= 0) {
      return '无截止日期';
    }
    const diff = TimeUtil.dayDiff(Date.now(), dueMs);
    if (diff === 0) {
      return '今天';
    }
    if (diff === 1) {
      return '明天';
    }
    if (diff === -1) {
      return '昨天 · 已过期';
    }
    const d = new Date(dueMs);
    const base = `${d.getMonth() + 1}月${d.getDate()}日 ${TimeUtil.WEEKDAYS[d.getDay()]}`;
    return diff < 0 ? `${base} · 已过期` : base;
  }

  /** 日程展示：M月d日 周x */
  static formatDate(ms: number): string {
    const d = new Date(ms);
    return `${d.getMonth() + 1}月${d.getDate()}日 ${TimeUtil.WEEKDAYS[d.getDay()]}`;
  }

  /** 相对时间：用于「最近同步」 */
  static formatRelative(ms: number): string {
    const delta = Date.now() - ms;
    if (delta < 60000) {
      return '刚刚';
    }
    if (delta < 3600000) {
      return `${Math.floor(delta / 60000)} 分钟前`;
    }
    if (delta < 86400000) {
      return `${Math.floor(delta / 3600000)} 小时前`;
    }
    return TimeUtil.formatDate(ms);
  }

  /** ISO 时间串 → 毫秒；空串/无法解析返回 0 */
  static parseMs(iso: string): number {
    if (!iso || iso.length === 0) {
      return 0;
    }
    const p = Date.parse(iso);
    return Number.isNaN(p) ? 0 : p;
  }

  /** Graph reminderDateTime（含时分秒）→ 本地毫秒；isReminderOn=false 或缺失返回 0 */
  static remindMsFromGraph(dt?: DateTimeTimeZone, isOn?: boolean): number {
    if (!dt || !dt.dateTime) {
      return 0;
    }
    if (isOn !== undefined && !isOn) {
      return 0;
    }
    const datePart = dt.dateTime.split('T')[0].split(' ')[0];
    const timePart = dt.dateTime.split('T').length > 1 ? dt.dateTime.split('T')[1] : '00:00:00';
    const dsegs = datePart.split('-');
    if (dsegs.length < 3) {
      return 0;
    }
    const y = Number(dsegs[0]);
    const mo = Number(dsegs[1]);
    const d = Number(dsegs[2]);
    const tsegs = timePart.split(':');
    const hh = tsegs.length > 0 ? Number(tsegs[0]) || 0 : 0;
    const mi = tsegs.length > 1 ? Number(tsegs[1]) || 0 : 0;
    const ss = tsegs.length > 2 ? Math.floor(Number(tsegs[2]) || 0) : 0;
    if (Number.isNaN(y) || Number.isNaN(mo) || Number.isNaN(d)) {
      return 0;
    }
    const zone = (dt.timeZone ?? '').trim().toLowerCase();
    let ms: number;
    if (TimeUtil.UTC_ZONES.indexOf(zone) >= 0) {
      ms = new Date(Date.UTC(y, mo - 1, d, hh, mi, ss)).getTime();
    } else {
      ms = new Date(y, mo - 1, d, hh, mi, ss).getTime();
    }
    return Number.isNaN(ms) ? 0 : ms;
  }

  /** 本地毫秒 → Graph reminderDateTime（本地墙上时间 + 设备时区） */
  static graphReminderFromMs(ms: number): DateTimeTimeZone {
    const d = new Date(ms);
    const pad = (n: number): string => `${n}`.padStart(2, '0');
    return {
      dateTime: `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}` +
        `T${pad(d.getHours())}:${pad(d.getMinutes())}:00.0000000`,
      timeZone: TimeUtil.deviceTimeZone()
    };
  }

  /** 提醒时刻展示：M月d日 HH:mm */
  static formatReminder(ms: number): string {
    if (ms <= 0) {
      return '';
    }
    const d = new Date(ms);
    const pad = (n: number): string => `${n}`.padStart(2, '0');
    return `${d.getMonth() + 1}月${d.getDate()}日 ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }

  /** 同步日志时间：M月d日 HH:mm */
  static formatLogTime(ms: number): string {
    const d = new Date(ms);
    const hh = `${d.getHours()}`.padStart(2, '0');
    const mi = `${d.getMinutes()}`.padStart(2, '0');
    return `${d.getMonth() + 1}月${d.getDate()}日 ${hh}:${mi}`;
  }

  /** 导出文件名时间戳：yyyyMMdd_HHmm */
  static stamp(): string {
    const d = new Date();
    const p = (n: number): string => (n < 10 ? `0${n}` : `${n}`);
    return `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}_${p(d.getHours())}${p(d.getMinutes())}`;
  }
}
