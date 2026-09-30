import { describe, beforeAll, beforeEach, afterEach, afterAll, it, expect } from '@ohos/hypium';
import { RecurUtil } from '../main/ets/util/RecurUtil';

/**
 * V1.1.1 重复规则映射单测（对照完整 App 0.7.5 的 CanonicalRecurrence 结论）：
 * - Graph pattern.type 只认 daily/weekly/absoluteMonthly/relativeMonthly/absoluteYearly/relativeYearly，
 *   直发内部键 monthly/yearly 即 HTTP 400（线上事故：全量同步失败）；
 * - Graph 回流的绝对类型此前被整体丢弃（月/年重复任务落成「不重复」）；
 * - 规则串 `key[:interval][w:周几][#cN|#uyyyyMMdd]` 与旧格式 `key` / `key:interval` 双向兼容。
 */
export default function localUnitTest() {
  describe('recurMapping', () => {
    beforeAll(() => {
    });
    beforeEach(() => {
    });
    afterEach(() => {
    });
    afterAll(() => {
    });

    /** 2026-09-27（周日）本地某时刻 */
    const dueMs = new Date(2026, 8, 27, 10, 36, 0).getTime();

    it('monthly_mapsTo_absoluteMonthly', 0, () => {
      const json = RecurUtil.graphJson('monthly', dueMs);
      expect(json).assertContain('"type":"absoluteMonthly"');
      expect(json).assertContain('"dayOfMonth":27');
      expect(json).assertContain('"startDate":"2026-09-27"');
      expect(json).assertContain('"range":{"type":"noEnd"');
    });

    it('yearly_mapsTo_absoluteYearly', 0, () => {
      const json = RecurUtil.graphJson('yearly', dueMs);
      expect(json).assertContain('"type":"absoluteYearly"');
      expect(json).assertContain('"month":9');
      expect(json).assertContain('"dayOfMonth":27');
    });

    it('monthly_withInterval_keepsInterval', 0, () => {
      const json = RecurUtil.graphJson('monthly:2', dueMs);
      expect(json).assertContain('"type":"absoluteMonthly"');
      expect(json).assertContain('"interval":2');
    });

    it('weekdays_mapsTo_weeklyFiveDays', 0, () => {
      const json = RecurUtil.graphJson('weekdays', dueMs);
      expect(json).assertContain('"type":"weekly"');
      expect(json).assertContain('"monday"');
      expect(json).assertContain('"friday"');
      expect(json).assertContain('"firstDayOfWeek":"sunday"');
    });

    it('weeklyMultiDay_usesWeekSegment', 0, () => {
      const json = RecurUtil.graphJson('weeklyw:1,3', dueMs);
      expect(json).assertContain('"daysOfWeek":["monday","wednesday"]');
    });

    it('weeklySingleDay_derivesFromStartDate', 0, () => {
      // 2026-09-27 是周日 → sunday
      const json = RecurUtil.graphJson('weekly', dueMs);
      expect(json).assertContain('"daysOfWeek":["sunday"]');
    });

    it('countEnd_mapsTo_numberedRange', 0, () => {
      const json = RecurUtil.graphJson('daily#c5', dueMs);
      expect(json).assertContain('"type":"numbered"');
      expect(json).assertContain('"numberOfOccurrences":5');
    });

    it('dateEnd_mapsTo_endDateRange', 0, () => {
      const json = RecurUtil.graphJson('daily#u20261231', dueMs);
      expect(json).assertContain('"type":"endDate"');
      expect(json).assertContain('"endDate":"2026-12-31"');
    });

    it('endBeforeStart_omitsRecurrence', 0, () => {
      expect(RecurUtil.graphJson('daily#u20200101', dueMs)).assertEqual('');
    });

    it('unknownKey_omitsRecurrence', 0, () => {
      expect(RecurUtil.graphJson('hourly', dueMs)).assertEqual('');
      expect(RecurUtil.graphJson('', dueMs)).assertEqual('');
    });

    it('absoluteMonthly_downmapsToLocalKey', 0, () => {
      expect(RecurUtil.ruleFromGraph('absoluteMonthly', 1, [])).assertEqual('monthly');
      expect(RecurUtil.ruleFromGraph('relativeMonthly', 3, [])).assertEqual('monthly:3');
      expect(RecurUtil.ruleFromGraph('absoluteYearly', 1, [])).assertEqual('yearly');
      expect(RecurUtil.ruleFromGraph('relativeYearly', 1, [])).assertEqual('yearly');
    });

    it('weeklyDays_downmapsWithWeekSegment', 0, () => {
      expect(RecurUtil.ruleFromGraph('weekly', 1, ['monday', 'wednesday'])).assertEqual('weeklyw:1,3');
      expect(RecurUtil.ruleFromGraph('weekly', 2, ['monday', 'tuesday', 'wednesday', 'thursday', 'friday']))
        .assertEqual('weekdays:2');
    });

    it('numberedRange_keepsCount_endDateIgnored', 0, () => {
      // 微软为 numbered 附带折算的 endDate，次数优先
      expect(RecurUtil.ruleFromGraph('daily', 1, [], 'numbered', 5, '2027-01-01')).assertEqual('daily#c5');
    });

    it('endDateRange_keepsUntil_placeholderRejected', 0, () => {
      expect(RecurUtil.ruleFromGraph('daily', 1, [], 'endDate', 0, '2026-12-31')).assertEqual('daily#u20261231');
      // noEnd 的 0001-01-01 占位值必须被拒
      expect(RecurUtil.ruleFromGraph('daily', 1, [], 'noEnd', 0, '0001-01-01')).assertEqual('daily');
    });

    it('roundTrip_graphToLocalToGraph', 0, () => {
      const rule = RecurUtil.ruleFromGraph('absoluteMonthly', 2, [], 'endDate', 0, '2026-12-31');
      expect(rule).assertEqual('monthly:2#u20261231');
      const json = RecurUtil.graphJson(rule, dueMs);
      expect(json).assertContain('"type":"absoluteMonthly"');
      expect(json).assertContain('"endDate":"2026-12-31"');
    });

    it('legacyRule_backCompat', 0, () => {
      expect(RecurUtil.decompose('monthly:2').interval).assertEqual(2);
      expect(RecurUtil.index('monthly:2#c5')).assertEqual(4);
      expect(RecurUtil.index('daily')).assertEqual(1);
      expect(RecurUtil.index('nonsense')).assertEqual(0);
    });

    it('label_showsIntervalAndEnd', 0, () => {
      expect(RecurUtil.label('monthly:2#c5')).assertContain('每 2 月');
      expect(RecurUtil.label('monthly:2#c5')).assertContain('共5次');
      expect(RecurUtil.label('daily#u20261231')).assertContain('至2026-12-31');
      expect(RecurUtil.label('weeklyw:1,3')).assertContain('周一');
      expect(RecurUtil.label('weeklyw:1,3')).assertContain('周三');
      expect(RecurUtil.label('weekdays')).assertEqual('工作日（周一至五）');
      expect(RecurUtil.label('')).assertEqual('不重复');
    });

    it('compose_rejectsInvalidInput', 0, () => {
      expect(RecurUtil.compose('', 1, '', 'none', '', 0)).assertEqual('');
      expect(RecurUtil.compose('daily', 1, '', 'count', '', 0)).assertEqual('daily');
      expect(RecurUtil.compose('daily', 1, '', 'date', 'not-a-day', 0)).assertEqual('daily');
    });

    // ── V1.1.1 系列推进：日期推进与剩余次数 ──

    it('monthlyAdvance_clampsMonthEnd', 0, () => {
      // 1/31 → 2/28（不溢出成 3/3）
      const jan31 = new Date(2026, 0, 31).getTime();
      const next = RecurUtil.nextOccurrenceAfter('monthly', jan31);
      const d = new Date(next);
      expect(d.getFullYear()).assertEqual(2026);
      expect(d.getMonth()).assertEqual(1);
      expect(d.getDate()).assertEqual(28);
    });

    it('weeklySet_advancesWithinWeek', 0, () => {
      // 2026-09-28 是周一：w:1,3 的下一期是周三 09-30
      const mon = new Date(2026, 8, 28).getTime();
      const next = new Date(RecurUtil.nextOccurrenceAfter('weeklyw:1,3', mon));
      expect(next.getDate()).assertEqual(30);
    });

    it('weeklySetInterval_alignsWeekParity', 0, () => {
      // 每两周周一：09-28 → 10-12（+14 天）
      const mon = new Date(2026, 8, 28).getTime();
      const next = new Date(RecurUtil.nextOccurrenceAfter('weekly:2w:1', mon));
      expect(next.getDate()).assertEqual(12);
      expect(next.getMonth()).assertEqual(9);
    });

    it('weekdaysAdvance_skipsWeekend', 0, () => {
      // 2026-09-25 是周五 → 下一工作日 09-28 周一
      const fri = new Date(2026, 8, 25).getTime();
      const next = new Date(RecurUtil.nextOccurrenceAfter('weekdays', fri));
      expect(next.getDate()).assertEqual(28);
    });

    it('untilEnd_stopsAtEndDate', 0, () => {
      const d28 = new Date(2026, 8, 28).getTime();
      const d30 = new Date(2026, 8, 30).getTime();
      // 09-28 的下一期 09-29 仍在停止日内
      expect(RecurUtil.nextOccurrenceAfter('daily#u20260930', d28)).assertLarger(0);
      // 09-30 的下一期 10-01 越过停止日 → 序列结束
      expect(RecurUtil.nextOccurrenceAfter('daily#u20260930', d30)).assertEqual(-1);
    });

    it('remainingCount_countsDown', 0, () => {
      expect(RecurUtil.remainingCount('monthly#c5', 2)).assertEqual(3);
      expect(RecurUtil.remainingCount('monthly#c5', 5)).assertEqual(0);
      expect(RecurUtil.remainingCount('daily', 2)).assertEqual(-1);
    });

    it('label_showsRemaining', 0, () => {
      expect(RecurUtil.label('monthly#c5', 2)).assertContain('剩3/5次');
      expect(RecurUtil.label('monthly#c5', 0)).assertContain('共5次');
    });

    it('endCount_survivesFreshFrequencySelection', 0, () => {
      // 真机反馈 bug 回归：从「不重复」新设重复（或换频率）时选了共N次，
      // 保存的规则必须带上 #c 段，重开弹窗才不会变回「永不结束」
      const rule = RecurUtil.compose('daily', 1, '', 'count', '', 5);
      expect(rule).assertEqual('daily#c5');
      const parts = RecurUtil.decompose(rule);
      expect(parts.endType).assertEqual('count');
      expect(parts.count).assertEqual(5);
      expect(RecurUtil.index(rule)).assertEqual(1);
      // 再走一次 Graph 往返不被洗掉
      expect(RecurUtil.ruleFromGraph('daily', 1, [], 'numbered', 5, '')).assertEqual('daily#c5');
    });
  });
}
