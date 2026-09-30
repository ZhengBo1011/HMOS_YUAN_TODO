import { TaskStep } from '../model/TodoModels';
import { TimeUtil } from './TimeUtil';

/** 重复规则的结构化视图（解析/回填/compose 的中间形态） */
export interface RecurParts {
  /** '' | daily | weekly | weekdays | monthly | yearly */
  key: string;
  /** 间隔（>=1） */
  interval: number;
  /** 周几集合（数字 1..7，monday=1…sunday=7，升序去重）；'' = 未指定（上传时按锚点日推导） */
  weekDays: string;
  /** 'none' | 'count' | 'date' */
  endType: string;
  /** endType=date：yyyy-MM-dd */
  endDate: string;
  /** endType=count：总期数（含首期，1..100000） */
  count: number;
}

/**
 * 重复规则在 UI/存储层的键序（与选择器选项一一对应）。
 *
 * V1.1.1 修复（对照完整 App 0.7.5 的 CanonicalRecurrence 结论）：
 * - Graph 的 pattern.type 只认 daily/weekly/absoluteMonthly/relativeMonthly/
 *   absoluteYearly/relativeYearly，直接回写内部键 monthly/yearly 会 HTTP 400；
 * - Graph 侧 monthly 恒为 absoluteMonthly/relativeMonthly，原 ruleFromGraph
 *   全部落入 else 分支被丢弃 ⇒ 月/年重复任务同步到本地变「不重复」；
 * - 规则串升级为 `key[:interval][w:周几][#cN|#uyyyyMMdd]`（向后兼容旧的
 *   `key` / `key:interval`），多天周几与结束条件随规则串往返微软不再丢失。
 */
export class RecurUtil {
  static readonly KEYS: string[] = ['', 'daily', 'weekly', 'weekdays', 'monthly', 'yearly'];
  static readonly LABELS: string[] = ['不重复', '每天', '每周', '工作日（周一至五）', '每月', '每年'];
  private static readonly DAY_NAMES: string[] =
    ['', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];
  private static readonly DAY_CN: string[] =
    ['', '周一', '周二', '周三', '周四', '周五', '周六', '周日'];

  /** 规则串 → 结构化视图（未知键 key=''；坏段静默忽略，保证旧数据可读） */
  static decompose(rule: string): RecurParts {
    const parts: RecurParts = { key: '', interval: 1, weekDays: '', endType: 'none', endDate: '', count: 0 };
    if (rule === undefined || rule === null || rule.length === 0) {
      return parts;
    }
    let body = rule;
    const hashIdx = body.indexOf('#');
    if (hashIdx >= 0) {
      const endSeg = body.substring(hashIdx + 1);
      body = body.substring(0, hashIdx);
      if (endSeg.length > 1 && endSeg.charAt(0) === 'c') {
        const n = Number(endSeg.substring(1));
        if (!Number.isNaN(n) && n >= 1 && n <= 100000) {
          parts.endType = 'count';
          parts.count = Math.floor(n);
        }
      } else if (endSeg.length > 1 && endSeg.charAt(0) === 'u') {
        const day = RecurUtil.parseDay(endSeg.substring(1));
        if (day.length === 10) {
          parts.endType = 'date';
          parts.endDate = day;
        }
      }
    }
    const wIdx = body.indexOf('w:');
    if (wIdx >= 0) {
      parts.weekDays = RecurUtil.normalizeWeekDays(body.substring(wIdx + 2));
      body = body.substring(0, wIdx);
    }
    const segs = body.split(':');
    if (RecurUtil.KEYS.indexOf(segs[0]) > 0) {
      parts.key = segs[0];
    }
    if (segs.length > 1) {
      const n = Number(segs[1]);
      if (!Number.isNaN(n) && n >= 2) {
        parts.interval = Math.min(Math.floor(n), 999);
      }
    }
    return parts;
  }

  /** 结构化视图 → 规则串；非法键/无效结束条件返回 '' 或去掉对应段 */
  static compose(key: string, interval: number, weekDays: string,
    endType: string, endDate: string, count: number): string {
    if (RecurUtil.KEYS.indexOf(key) <= 0) {
      return '';
    }
    let rule = key;
    if (interval >= 2) {
      rule += `:${Math.min(Math.floor(interval), 999)}`;
    }
    const wd = RecurUtil.normalizeWeekDays(weekDays);
    if (key === 'weekly' && wd.length > 0) {
      rule += `w:${wd}`;
    }
    if (endType === 'count' && count >= 1) {
      rule += `#c${Math.min(Math.floor(count), 100000)}`;
    } else if (endType === 'date' && endDate.length === 10) {
      const day = RecurUtil.parseDay(endDate);
      if (day.length === 10) {
        rule += `#u${day.replace(/-/g, '')}`;
      }
    }
    return rule;
  }

  /**
   * Graph recurrence → 本地规则串。
   * monthly/yearly 不区分绝对/相对，统一收敛（相对语义按当前期日折算，与完整 App 0.7.5 同口径）；
   * range：numbered→#c（numberOfOccurrences 是「剩余期数」，本地按总期数近似保留），
   * endDate→#u（0001-01-01 等占位值按无效拒绝），noEnd→无结束段。
   */
  static ruleFromGraph(type: string, interval: number, days: string[],
    rangeType: string = '', count: number = 0, until: string = ''): string {
    if (type === undefined || type === null || type.length === 0) {
      return '';
    }
    const p: RecurParts = { key: '', interval: 1, weekDays: '', endType: 'none', endDate: '', count: 0 };
    if (type === 'daily') {
      p.key = 'daily';
    } else if (type === 'weekly') {
      p.key = 'weekly';
      const nums: number[] = [];
      if (days !== undefined && days !== null) {
        for (const d of days) {
          const n = RecurUtil.dayNumberOf(String(d));
          if (n > 0) {
            nums.push(n);
          }
        }
      }
      if (nums.length > 0) {
        nums.sort((a: number, b: number): number => a - b);
        const uniq: number[] = [];
        for (const n of nums) {
          if (uniq.indexOf(n) < 0) {
            uniq.push(n);
          }
        }
        let allWeekdays = uniq.length === 5;
        if (allWeekdays) {
          for (let i = 0; i < 5; i++) {
            if (uniq[i] !== i + 1) {
              allWeekdays = false;
              break;
            }
          }
        }
        p.key = allWeekdays ? 'weekdays' : 'weekly';
        if (!allWeekdays) {
          const csv: string[] = [];
          for (const n of uniq) {
            csv.push(`${n}`);
          }
          p.weekDays = csv.join(',');
        }
      }
    } else if (type === 'monthly' || type === 'absoluteMonthly' || type === 'relativeMonthly') {
      p.key = 'monthly';
    } else if (type === 'yearly' || type === 'absoluteYearly' || type === 'relativeYearly') {
      p.key = 'yearly';
    } else {
      return '';
    }
    if (interval !== undefined && interval !== null && interval >= 2) {
      p.interval = Math.min(Math.floor(interval), 999);
    }
    const rt = rangeType !== undefined && rangeType !== null ? rangeType.toLowerCase() : '';
    const occ = count !== undefined && count !== null ? Math.floor(count) : 0;
    const occOk = occ >= 1 && occ <= 100000;
    const endDay = RecurUtil.parseDay(until);
    const endOk = endDay.length === 10;
    if (rt === 'numbered') {
      // 微软会为 numbered 附带折算的 endDate，次数优先，不能先吃 endDate
      if (occOk) {
        p.endType = 'count';
        p.count = occ;
      } else if (endOk) {
        p.endType = 'date';
        p.endDate = endDay;
      }
    } else if (rt === 'enddate') {
      if (endOk) {
        p.endType = 'date';
        p.endDate = endDay;
      } else if (occOk) {
        p.endType = 'count';
        p.count = occ;
      }
    } else if (rt === 'noend') {
      // noEnd 只否决次数；微软折算出的合法 endDate（非 0001-01-01 占位）仍保留
      if (endOk) {
        p.endType = 'date';
        p.endDate = endDay;
      }
    }
    return RecurUtil.compose(p.key, p.interval, p.weekDays, p.endType, p.endDate, p.count);
  }

  /** 规则串 → 展示文案；done>0 且为次数型时显示剩余（如「每月 · 剩3/5次」） */
  static label(rule: string, done: number = 0): string {
    const p = RecurUtil.decompose(rule);
    const idx = RecurUtil.KEYS.indexOf(p.key);
    if (idx <= 0) {
      return '不重复';
    }
    let base: string;
    if (p.key === 'weekdays') {
      base = p.interval > 1 ? `工作日（每 ${p.interval} 周）` : RecurUtil.LABELS[idx];
    } else if (p.key === 'weekly' && p.weekDays.length > 0) {
      const cn: string[] = [];
      for (const seg of p.weekDays.split(',')) {
        const n = Number(seg);
        if (n >= 1 && n <= 7) {
          cn.push(RecurUtil.DAY_CN[n]);
        }
      }
      base = p.interval > 1 ? `每 ${p.interval} 周（${cn.join('、')}）` : `每周（${cn.join('、')}）`;
    } else if (p.interval > 1) {
      const unit = p.key === 'daily' ? '天' : p.key === 'weekly' ? '周'
        : p.key === 'monthly' ? '月' : '年';
      base = `每 ${p.interval} ${unit}`;
    } else {
      base = RecurUtil.LABELS[idx];
    }
    if (p.endType === 'count') {
      const dn = done !== undefined && !Number.isNaN(done) && done > 0 ? Math.floor(done) : 0;
      base += dn > 0 ? ` · 剩${Math.max(p.count - dn, 0)}/${p.count}次` : ` · 共${p.count}次`;
    } else if (p.endType === 'date') {
      base += ` · 至${p.endDate}`;
    }
    return base;
  }

  /** 次数型规则的剩余期数；非次数型返回 -1（不限次） */
  static remainingCount(rule: string, done: number): number {
    const p = RecurUtil.decompose(rule);
    if (p.endType !== 'count' || p.count < 1) {
      return -1;
    }
    const dn = done !== undefined && !Number.isNaN(done) && done > 0 ? Math.floor(done) : 0;
    return Math.max(p.count - dn, 0);
  }

  /** 规则串在选项中的下标（未知规则按其基础键匹配；带 w:/# 段同样识别） */
  static index(rule: string): number {
    const key = RecurUtil.decompose(rule).key;
    const idx = RecurUtil.KEYS.indexOf(key);
    return idx >= 0 ? idx : 0;
  }

  /**
   * 规则串 → Graph recurrence 的 JSON 片段。
   * monthly→absoluteMonthly+dayOfMonth、yearly→absoluteYearly+month+dayOfMonth
   * （Graph 只认绝对类型，直发 monthly/yearly 即 HTTP 400，本 bug 的直接修复点）；
   * weekly 的 daysOfWeek：w: 段优先，工作日固定周一~五，否则按 startDate 的星期推导。
   * 返回 '' 表示不该发送该字段（未知键），调用方必须整体省略 recurrence。
   */
  static graphJson(rule: string, dueMs: number): string {
    const p = RecurUtil.decompose(rule);
    if (RecurUtil.KEYS.indexOf(p.key) <= 0) {
      return '';
    }
    const startMs = dueMs > 0 ? TimeUtil.dayStart(dueMs) : TimeUtil.dayStart(Date.now());
    const sd = TimeUtil.graphStartDate(startMs);
    const n = p.interval >= 2 ? p.interval : 1;
    const d = new Date(startMs);
    let pattern = '';
    if (p.key === 'daily') {
      pattern = `"type":"daily","interval":${n}`;
    } else if (p.key === 'weekly' || p.key === 'weekdays') {
      pattern = `"type":"weekly","interval":${n},"firstDayOfWeek":"sunday",` +
        `"daysOfWeek":[${RecurUtil.weekDaysJson(p.key, p.weekDays, d.getDay())}]`;
    } else if (p.key === 'monthly') {
      pattern = `"type":"absoluteMonthly","interval":${n},"dayOfMonth":${d.getDate()}`;
    } else {
      pattern = `"type":"absoluteYearly","interval":${n},"month":${d.getMonth() + 1},"dayOfMonth":${d.getDate()}`;
    }
    let range = `"type":"noEnd","startDate":"${sd}"`;
    if (p.endType === 'count' && p.count >= 1) {
      range = `"type":"numbered","startDate":"${sd}","numberOfOccurrences":${p.count}`;
    } else if (p.endType === 'date' && p.endDate.length === 10) {
      // 安全闸门：结束日早于起始日 Graph 必 400，整体省略 recurrence
      if (p.endDate < sd) {
        return '';
      }
      range = `"type":"endDate","startDate":"${sd}","endDate":"${p.endDate}"`;
    }
    return `"recurrence":{"pattern":{${pattern}},"range":{${range}}}`;
  }

  /** 重复任务的下一次发生日（含当日）；未知规则返回 -1 */
  static nextOccurrenceOnOrAfter(rule: string, dayMs: number): number {
    const p = RecurUtil.decompose(rule);
    if (RecurUtil.KEYS.indexOf(p.key) <= 0) {
      return -1;
    }
    const d = new Date(TimeUtil.dayStart(dayMs));
    if (p.key === 'weekdays') {
      while (d.getDay() === 0 || d.getDay() === 6) {
        d.setDate(d.getDate() + 1);
      }
    }
    return d.getTime();
  }

  /**
   * 严格晚于 dayMs 的下一个发生日（本地零点毫秒）；序列已结束返回 -1。
   * V1.1.1：月末钳制（1/31→2/28→3/31）、weekly w: 集合按发生日推进（周一→周三）、
   * weekdays 逐工作日、#u 停止日越过即结束。次数型（#c）的耗尽由调用方按 recurDone 判定。
   */
  static nextOccurrenceAfter(rule: string, dayMs: number): number {
    const p = RecurUtil.decompose(rule);
    if (RecurUtil.KEYS.indexOf(p.key) <= 0) {
      return -1;
    }
    const cur = TimeUtil.dayStart(dayMs);
    const n = p.interval;
    let next = -1;
    if (p.key === 'daily') {
      next = cur + n * 86400000;
    } else if (p.key === 'weekdays') {
      const d = new Date(cur);
      do {
        d.setDate(d.getDate() + 1);
      } while (d.getDay() === 0 || d.getDay() === 6);
      next = d.getTime();
    } else if (p.key === 'weekly') {
      const days = RecurUtil.weekDayNums(p.weekDays);
      if (days.length > 0) {
        next = RecurUtil.nextInWeekSet(days, cur, n);
      } else {
        next = cur + 7 * n * 86400000;
      }
    } else if (p.key === 'monthly') {
      next = RecurUtil.addMonthsClamped(cur, n, new Date(cur).getDate());
    } else {
      next = RecurUtil.addYearsClamped(cur, n, new Date(cur).getMonth() + 1, new Date(cur).getDate());
    }
    if (next <= 0) {
      return -1;
    }
    if (p.endType === 'date' && p.endDate.length === 10) {
      const until = TimeUtil.parseMs(`${p.endDate}T00:00:00`);
      if (until > 0 && next > until) {
        return -1;
      }
    }
    return next;
  }

  /** 按月推进并把「日」钳制到目标月最后一天（1/31 → 2/28 → 3/31，App 0.7.5 同款） */
  private static addMonthsClamped(baseMs: number, months: number, day: number): number {
    const b = new Date(TimeUtil.dayStart(baseMs));
    const t = new Date(b.getFullYear(), b.getMonth() + months, 1);
    const dim = new Date(t.getFullYear(), t.getMonth() + 1, 0).getDate();
    return new Date(t.getFullYear(), t.getMonth(), Math.min(Math.max(day, 1), dim)).getTime();
  }

  /** 按年推进并把「月/日」钳制到目标年该月最后一天（2/29 → 非闰年 2/28） */
  private static addYearsClamped(baseMs: number, years: number, month: number, day: number): number {
    const b = new Date(TimeUtil.dayStart(baseMs));
    const y = b.getFullYear() + years;
    const mo = Math.min(Math.max(month, 1), 12) - 1;
    const dim = new Date(y, mo + 1, 0).getDate();
    return new Date(y, mo, Math.min(Math.max(day, 1), dim)).getTime();
  }

  /** w: 段 → 升序周几数字数组（1=周一…7=周日） */
  private static weekDayNums(weekDays: string): number[] {
    const out: number[] = [];
    if (weekDays.length === 0) {
      return out;
    }
    for (const seg of weekDays.split(',')) {
      const n = Number(seg);
      if (n >= 1 && n <= 7 && out.indexOf(n) < 0) {
        out.push(n);
      }
    }
    out.sort((a: number, b: number): number => a - b);
    return out;
  }

  /**
   * 周几集合内的下一个发生日（严格晚于 cur）。
   * 元服务规则无锚点：以「当前期所在周」为参照做 interval 周对齐——
   * 同一周内的下一个集合日直接用（同一活动周的两期都属于本周），
   * 跨周且周差不是 interval 整数倍时对齐到「当前周 + interval 周」的首个集合日。
   */
  private static nextInWeekSet(days: number[], cur: number, interval: number): number {
    const jsToNum = (jsDay: number): number => jsDay === 0 ? 7 : jsDay;
    let next = -1;
    for (let i = 1; i <= 7; i++) {
      const d = new Date(cur);
      d.setDate(d.getDate() + i);
      if (days.indexOf(jsToNum(d.getDay())) >= 0) {
        next = d.getTime();
        break;
      }
    }
    if (next < 0 || interval <= 1) {
      return next;
    }
    const weekStart = (ms: number): number => {
      const d = new Date(ms);
      const back = (d.getDay() + 6) % 7;
      return TimeUtil.dayStart(ms) - back * 86400000;
    };
    const diffWeeks = Math.round((weekStart(next) - weekStart(cur)) / (7 * 86400000));
    if (diffWeeks <= 0 || diffWeeks % interval === 0) {
      return next;
    }
    const targetWeek = weekStart(cur) + Math.ceil(diffWeeks / interval) * interval * 7 * 86400000;
    let best = -1;
    for (const day of days) {
      const d = new Date(targetWeek);
      d.setDate(d.getDate() + (day === 7 ? 0 : day) - 1);
      if (d.getTime() > cur && (best < 0 || d.getTime() < best)) {
        best = d.getTime();
      }
    }
    return best > 0 ? best : next;
  }

  /** 周几段归一化：接受数字 csv（1..7），排序去重；无有效项返回 '' */
  private static normalizeWeekDays(csv: string): string {
    if (csv === undefined || csv === null || csv.length === 0) {
      return '';
    }
    const nums: number[] = [];
    for (const seg of csv.split(',')) {
      const n = Number(seg.trim());
      if (n >= 1 && n <= 7 && nums.indexOf(n) < 0) {
        nums.push(n);
      }
    }
    if (nums.length === 0) {
      return '';
    }
    nums.sort((a: number, b: number): number => a - b);
    const out: string[] = [];
    for (const n of nums) {
      out.push(`${n}`);
    }
    return out.join(',');
  }

  /** pattern.daysOfWeek 的 JSON 数组：weekdays 固定周一~五；w: 段优先；否则按星期几推导 */
  private static weekDaysJson(key: string, weekDays: string, jsDay: number): string {
    if (key === 'weekdays') {
      return '"monday","tuesday","wednesday","thursday","friday"';
    }
    let days = weekDays;
    if (days.length === 0) {
      days = `${jsDay === 0 ? 7 : jsDay}`;
    }
    const names: string[] = [];
    for (const seg of days.split(',')) {
      const n = Number(seg);
      if (n >= 1 && n <= 7) {
        names.push(`"${RecurUtil.DAY_NAMES[n]}"`);
      }
    }
    return names.join(',');
  }

  /** Graph 周几名 → 数字（monday=1…sunday=7）；未知返回 0 */
  private static dayNumberOf(name: string): number {
    return RecurUtil.DAY_NAMES.indexOf(name.toLowerCase());
  }

  /** 日期串归一化：接受 yyyy-MM-dd 与 yyyyMMdd；年份须在 1900..2200（滤掉 0001-01-01 占位） */
  private static parseDay(s: string): string {
    if (s === undefined || s === null) {
      return '';
    }
    let text = s.trim();
    if (text.length === 8) {
      text = `${text.substring(0, 4)}-${text.substring(4, 6)}-${text.substring(6, 8)}`;
    }
    if (text.length !== 10) {
      return '';
    }
    const segs = text.split('-');
    if (segs.length !== 3) {
      return '';
    }
    const y = Number(segs[0]);
    const m = Number(segs[1]);
    const d = Number(segs[2]);
    if (Number.isNaN(y) || Number.isNaN(m) || Number.isNaN(d)) {
      return '';
    }
    if (y < 1900 || y > 2200 || m < 1 || m > 12 || d < 1 || d > 31) {
      return '';
    }
    return text;
  }
}

/** 步骤序列化：本地 JSON ↔ 对象数组 */
export class StepUtil {
  static encode(steps: TaskStep[]): string {
    return JSON.stringify(steps);
  }

  static decode(text: string): TaskStep[] {
    const out: TaskStep[] = [];
    if (text === undefined || text === null || text.length === 0) {
      return out;
    }
    try {
      const arr = JSON.parse(text) as Array<Record<string, Object>>;
      if (!Array.isArray(arr)) {
        return out;
      }
      for (const it of arr) {
        out.push({ name: String(it['name'] ?? ''), checked: it['checked'] === true });
      }
    } catch (e) {
      return [];
    }
    return out;
  }

  static doneCount(steps: TaskStep[]): number {
    let n = 0;
    for (const s of steps) {
      if (s.checked) {
        n++;
      }
    }
    return n;
  }
}
