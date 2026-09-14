import { TaskStep } from '../model/TodoModels';
import { TimeUtil } from './TimeUtil';

/** 重复规则在 UI/存储层的键序（与选择器选项一一对应） */
export class RecurUtil {
  static readonly KEYS: string[] = ['', 'daily', 'weekly', 'weekdays', 'monthly', 'yearly'];
  static readonly LABELS: string[] = ['不重复', '每天', '每周', '工作日（周一至五）', '每月', '每年'];

  /** Graph pattern.type+interval+daysOfWeek → 本地规则串：key 或 key:interval */
  static ruleFromGraph(type: string, interval: number, days: string[]): string {
    if (type === undefined || type === null || type.length === 0) {
      return '';
    }
    let key = '';
    if (type === 'daily') {
      key = 'daily';
    } else if (type === 'weekly') {
      const ds = days.join(',');
      key = ds.includes('monday') && ds.includes('tuesday') && ds.includes('wednesday')
        && ds.includes('thursday') && ds.includes('friday') && ds.length <= 60
        && !ds.includes('saturday') && !ds.includes('sunday') ? 'weekdays' : 'weekly';
    } else if (type === 'monthly') {
      key = 'monthly';
    } else if (type === 'yearly') {
      key = 'yearly';
    } else {
      return '';
    }
    const n = interval > 1 ? interval : 1;
    return n === 1 ? key : `${key}:${n}`;
  }

  /** 规则串 → 展示文案 */
  static label(rule: string): string {
    const parts = rule.split(':');
    const key = parts[0];
    const n = parts.length > 1 ? Number(parts[1]) : 1;
    const unit = key === 'daily' ? '天' : key === 'weekly' || key === 'weekdays' ? '周'
      : key === 'monthly' ? '月' : key === 'yearly' ? '年' : '';
    if (unit.length === 0) {
      return '不重复';
    }
    const idx = RecurUtil.KEYS.indexOf(key);
    if (n <= 1) {
      return RecurUtil.LABELS[idx >= 0 ? idx : 1];
    }
    return key === 'weekdays' ? '工作日（周一至五）' : `每 ${n} ${unit}`;
  }

  /** 规则串在选项中的下标（未知规则按其基础键匹配） */
  static index(rule: string): number {
    const idx = RecurUtil.KEYS.indexOf(rule.split(':')[0]);
    return idx >= 0 ? idx : 0;
  }

  /** 规则串 → Graph recurrence 的 JSON 片段 */
  static graphJson(rule: string, startDate: string): string {
    const parts = rule.split(':');
    const key = parts[0];
    const n = parts.length > 1 && Number(parts[1]) > 1 ? Number(parts[1]) : 1;
    let pattern = `"type":"${key}","interval":${n}`;
    if (key === 'weekdays') {
      pattern = `"type":"weekly","interval":${n},` +
        `"daysOfWeek":["monday","tuesday","wednesday","thursday","friday"]`;
    }
    return `"recurrence":{"pattern":{${pattern}},` +
      `"range":{"type":"noEnd","startDate":"${startDate}"}}`;
  }

  /** 重复任务的下一次发生日（含当日）；未知规则返回 -1 */
  static nextOccurrenceOnOrAfter(rule: string, dayMs: number): number {
    const parts = rule.split(':');
    const key = parts[0];
    if (RecurUtil.KEYS.indexOf(key) <= 0) {
      return -1;
    }
    const d = new Date(TimeUtil.dayStart(dayMs));
    if (key === 'weekdays') {
      while (d.getDay() === 0 || d.getDay() === 6) {
        d.setDate(d.getDate() + 1);
      }
    }
    return d.getTime();
  }

  /** 重复任务在给定日之后的下一次发生日；未知规则返回 -1 */
  static nextOccurrenceAfter(rule: string, dayMs: number): number {
    const parts = rule.split(':');
    const key = parts[0];
    const n = parts.length > 1 && Number(parts[1]) > 1 ? Number(parts[1]) : 1;
    if (RecurUtil.KEYS.indexOf(key) <= 0) {
      return -1;
    }
    const d = new Date(TimeUtil.dayStart(dayMs));
    if (key === 'daily') {
      d.setDate(d.getDate() + n);
    } else if (key === 'weekly') {
      d.setDate(d.getDate() + 7 * n);
    } else if (key === 'weekdays') {
      d.setDate(d.getDate() + 1);
      while (d.getDay() === 0 || d.getDay() === 6) {
        d.setDate(d.getDate() + 1);
      }
    } else if (key === 'monthly') {
      d.setMonth(d.getMonth() + n);
    } else if (key === 'yearly') {
      d.setFullYear(d.getFullYear() + n);
    }
    return d.getTime();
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
