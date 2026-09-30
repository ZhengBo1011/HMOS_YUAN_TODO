import { common } from '@kit.AbilityKit';
import { StoreService } from '../core/StoreService';
import { WidgetService } from '../core/WidgetService';
import { CalendarBridge } from '../core/CalendarBridge';
import { TodoListRow, TodoTaskRow, TodayOverview } from '../model/TodoModels';
import { StepUtil, RecurUtil } from '../util/RecurUtil';
import { TimeUtil } from '../util/TimeUtil';
import { errMsg } from '../util/ErrorUtil';
import { PageTitle, StatTile, TaskRow, EmptyHint, TaskEditDialog, TaskEditResult,
  BRAND, DANGER, WARNING, FILL_SOFT, TEXT_BRAND, TEXT_DANGER, TEXT_WARNING } from './components';

/**
 * 今日事（顶栏显示为「我的一天」，V1.0.0 起与完整 App 的命名口径对齐，
 * 底部页签名仍为「今日事」，与完整 App「底栏=今日事 / 顶栏=我的一天」一致）：
 * 元服务轻量工作台。
 *
 * 范围（转化方案 2.1 / 6 / 验收标准）：
 * - 只聚合「今日截止」「已逾期」「我的一天」三类任务，并提供基础进度；
 * - 支持快速新增、完成任务；删除即移入回收站（30 天可恢复）；
 * - **不含**复杂排序、多维筛选、完成激励、每周回顾与自动化工作流编排（这些属于完整 App）。
 */
@Component
export struct TodayView {
  pathStack: NavPathStack = new NavPathStack();
  @StorageLink('dataTick') @Watch('onTick') dataTick: number = 0;
  @Prop syncing: boolean = false;
  onSync: () => void = () => {
  };

  /**
   * 顶部统计口径（statScope）独立于「聚合明日事 / 聚合未设置时间任务」两个开关：
   * 开关只影响列表里多显示哪些任务，不该让「今天要做多少 / 完成率」跟着变。
   * 两个开关只在「我的」中提供（唯一入口，键 agg_tomorrow / agg_no_time），
   * 本页不再复述控件 —— 否则同页两处同源开关容易让人误以为二者互不相干。
   */
  @State overview: TodayOverview = { dueToday: 0, overdue: 0, myDay: 0, done: 0, total: 0 };
  @State tasks: TodoTaskRow[] = [];
  @State lists: TodoListRow[] = [];
  @State quickTitle: string = '';
  private dialog: CustomDialogController | null = null;

  aboutToAppear(): void {
    this.reload();
  }

  /** @Watch 只绑定同步签名方法，异步刷新由 reload 内部完成 */
  onTick(): void {
    this.reload();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  async reload(): Promise<void> {
    const ctx = this.ctx();
    // 统计口径与列表取数分开：统计恒用 statScope，列表走完整分类器
    this.overview = await StoreService.getTodayStatScope(ctx);
    const agg = await StoreService.getTodayAggregate(ctx);
    // 必须排序：agg.today 的顺序跟着数据文件的物理顺序走，新建的任务 push 在末尾，
    // 不排的话刚建好的任务会掉到列表最底部（真机实测过，看起来像「没建上」）。
    this.tasks = StoreService.sortToday(agg.today);
    this.lists = await StoreService.getLists(ctx);
  }

  /** 快速新增落到「任务」默认清单；无清单时提示先同步 */
  private defaultList(): TodoListRow | null {
    if (this.lists.length === 0) {
      return null;
    }
    for (const l of this.lists) {
      if (l.wellKnown === 'default') {
        return l;
      }
    }
    return this.lists[0];
  }

  /**
   * 「我的一天」的新建入口（与清单详情页的「+ 新建任务」同路径）。
   *
   * 旧逻辑在这里直接落库：写完标题就建一条，固定落「任务」默认清单、固定今天截止，
   * 目标清单、描述、优先级、提醒、重复一个都填不了。现在改成打开 TaskEditDialog ——
   * 与编辑已有任务用的是同一份表单，新增与编辑的字段口径不可能走偏，
   * 本方法只负责「预填什么默认值」。
   *
   * @param prefillTitle 快速新增栏里已经写好的标题（可为空串，即纯粹点按钮新建）
   */
  private openCreate(prefillTitle: string): void {
    if (this.lists.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '请先同步微软清单', duration: 2000 });
      return;
    }
    const names: string[] = [];
    const ids: string[] = [];
    for (const l of this.lists) {
      names.push(l.displayName.length > 0 ? l.displayName : '未命名清单');
      ids.push(l.id);
    }
    const def = this.defaultList();
    this.dialog = new CustomDialogController({
      builder: TaskEditDialog({
        taskId: '',
        listName: '我的一天',
        listNames: names,
        listIds: ids,
        initListId: def !== null ? def.id : '',
        initTitle: prefillTitle,
        // 从「今日事」里新建，十有八九就是今天要做的事，默认落在今天
        initDueMs: TimeUtil.dayStart(Date.now()),
        initDueMin: -1,
        initPriority: 1,
        initRecurIdx: 0,
        initNotes: '',
        initSteps: '',
        // 我的一天：标题栏文案与开关都按「加进我的一天」给默认值，用户可再改
        initMyDay: true,
        initCalOn: true,
        onConfirm: (result: TaskEditResult) => this.createTask(result),
        onDelete: (taskId: string) => this.deleteTask(taskId)
      }),
      autoCancel: true,
      alignment: DialogAlignment.Bottom,
      customStyle: true
    });
    this.dialog.open();
  }

  /**
   * 新建落库。目标清单以用户在下拉里选的为准；下拉为空或选了已不存在的清单时退回默认清单。
   * 边界：一个候选清单都没有（尚未同步过）时，根本无从谈起建在哪 —— 直接提示，不弹窗。
   */
  private async createTask(result: TaskEditResult): Promise<void> {
    const title = result.draft.title;
    if (title.length === 0) {
      return;
    }
    let listId: string = result.listId;
    let listName: string = '';
    for (const l of this.lists) {
      if (l.id === listId) {
        listName = l.displayName;
        break;
      }
    }
    if (listName.length === 0) {
      const def = this.defaultList();
      if (def === null) {
        this.getUIContext().getPromptAction().showToast({ message: '请先同步微软清单', duration: 2000 });
        return;
      }
      listId = def.id;
      listName = def.displayName;
    }
    this.quickTitle = '';
    const ctx = this.ctx();
    try {
      await StoreService.insertLocalTask(ctx, listId, listName, result.draft);
      await this.afterChange('已创建');
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: errMsg(e), duration: 2500 });
    }
  }

  private async toggleDone(row: TodoTaskRow): Promise<void> {
    const ctx = this.ctx();
    const completing = row.status !== 'completed';
    // 轻提示必须在编辑前算好：行对象是活引用，编辑后 dueMs/recurDone 已推进
    const toast = completing ? this.completeToast(row) : '已恢复';
    await StoreService.editLocalTask(ctx, row.id, { status: completing ? 'completed' : 'notStarted' });
    await this.afterChange(toast);
  }

  /** 完成重复任务一期的轻提示：下一期日期 + 剩余期数（App 0.7.5 同款文案口径） */
  private completeToast(row: TodoTaskRow): string {
    if (row.recur.length === 0 || row.dueMs <= 0) {
      return '已完成';
    }
    const next = RecurUtil.nextOccurrenceAfter(row.recur, row.dueMs);
    if (next <= 0) {
      return '已完成 · 系列已结束';
    }
    const remaining = RecurUtil.remainingCount(row.recur, (row.recurDone > 0 ? row.recurDone : 0) + 1);
    const tail = remaining >= 0 ? `（剩 ${remaining} 期）` : '';
    return `已完成 · 下次 ${TimeUtil.formatDate(next)}${tail}`;
  }

  private async afterChange(toast: string): Promise<void> {
    await this.reload();
    await WidgetService.pushAll(this.ctx());
    AppStorage.setOrCreate('dataTick', (AppStorage.get<number>('dataTick') ?? 0) + 1);
    if (toast.length > 0) {
      this.getUIContext().getPromptAction().showToast({ message: toast, duration: 1500 });
    }
  }

  private openEdit(row: TodoTaskRow): void {
    this.dialog = new CustomDialogController({
      builder: TaskEditDialog({
        taskId: row.id,
        listName: row.listName,
        initTitle: row.title,
        initDueMs: row.dueMs,
        initDueMin: row.dueMin,
        initPriority: row.importance === 'high' ? 2 : (row.importance === 'low' ? 0 : 1),
        initRecurIdx: RecurUtil.index(row.recur),
        initRecurRule: row.recur,
        initNotes: row.notes,
        initSteps: stepsTextOf(row.steps),
        initRemindMs: row.remindMs,
        initMyDay: row.myDay === 1,
        initCalOn: row.calOn === 1,
        onConfirm: (result: TaskEditResult) => this.saveEdit(result),
        onDelete: (taskId: string) => this.deleteTask(taskId)
      }),
      autoCancel: true,
      alignment: DialogAlignment.Bottom,
      customStyle: true
    });
    this.dialog.open();
  }

  private async saveEdit(result: TaskEditResult): Promise<void> {
    const ctx = this.ctx();
    await StoreService.editLocalTask(ctx, result.taskId, {
      title: result.draft.title,
      dueMs: result.draft.dueMs,
      dueMin: result.draft.dueMin,
      recur: result.draft.recur,
      notes: result.draft.notes,
      steps: result.draft.steps,
      importance: result.draft.priority === 2 ? 'high' : (result.draft.priority === 0 ? 'low' : 'normal'),
      remindMs: result.draft.remindMs,
      myDay: result.draft.myDay,
      calOn: result.draft.calOn
    });
    await this.afterChange('已保存');
  }

  /** 删除 = 移入回收站（30 天可恢复）：先清理其日历日程，再打软删标记 */
  private async deleteTask(taskId: string): Promise<void> {
    const ctx = this.ctx();
    try {
      await CalendarBridge.removeTaskEvent(ctx, taskId, false);
    } catch (e) {
      // 未授予日历权限 / 未开启同步时跳过，不影响删除
    }
    await StoreService.softDeleteTask(ctx, taskId);
    await this.afterChange('已移入回收站');
  }

  private progress(): number {
    if (this.overview.total <= 0) {
      return 0;
    }
    return Math.round(this.overview.done * 100 / this.overview.total);
  }

  build() {
    Column() {
      PageTitle({
        title: '我的一天',
        subtitle: this.overview.total > 0
          ? `今日进度 ${this.overview.done}/${this.overview.total}（${this.progress()}%）`
          : '今天还没有安排',
        action: this.syncing ? '同步中…' : '同步',
        onAction: () => this.onSync()
      })

      Scroll() {
        Column({ space: 12 }) {
          // 概览卡：今日截止 / 已逾期 / 我的一天 + 基础进度条
          Column({ space: 12 }) {
            Row() {
              StatTile({ label: '今日截止', value: `${this.overview.dueToday}`, accent: TEXT_BRAND })
              StatTile({ label: '已逾期', value: `${this.overview.overdue}`, accent: TEXT_DANGER })
              StatTile({ label: '我的一天', value: `${this.overview.myDay}`, accent: TEXT_WARNING })
            }
            .width('100%')

            if (this.overview.total > 0) {
              Row({ space: 10 }) {
                Progress({ value: this.progress(), total: 100, type: ProgressType.Linear })
                  .color(BRAND)
                  .layoutWeight(1)
                Text(`${this.progress()}%`)
                  .fontSize(12)
                  .fontColor($r('sys.color.font_secondary'))
              }
              .width('100%')
            }

          }
          .width('100%')
          .padding(16)
          .borderRadius(16)
          .backgroundColor($r('sys.color.comp_background_list_card'))

          // 快速新增：先在输入框写个标题，点「添加」补全部属性（目标清单/截止/优先级/提醒/重复）
          Column({ space: 8 }) {
            Row({ space: 10 }) {
              TextInput({ text: this.quickTitle, placeholder: '快速新增到「我的一天」' })
                .onChange((v: string) => {
                  this.quickTitle = v;
                })
                .onSubmit(() => this.openCreate(this.quickTitle))
                .height(42)
                .borderRadius(12)
                .backgroundColor(FILL_SOFT)
                .layoutWeight(1)
              Button('添加')
                .height(42)
                .backgroundColor(BRAND)
                .onClick(() => this.openCreate(this.quickTitle))
            }
            .width('100%')

            // 「我的一天」的专属新建入口：不预填标题，直接从清单下拉开始选
            Button({ type: ButtonType.Normal }) {
              Text('+ 新建任务 · 可选清单 / 填完整属性')
                .fontSize(13)
                .fontColor(TEXT_BRAND)
            }
            .height(38)
            .width('100%')
            .borderRadius(12)
            .backgroundColor(FILL_SOFT)
            .onClick(() => this.openCreate(this.quickTitle))
          }
          .width('100%')

          if (this.tasks.length === 0) {
            EmptyHint({
              text: '今天没有待办',
              hint: '快速新增一条，或在微软清单里挑任务加入我的一天'
            })
          } else {
            Column({ space: 8 }) {
              ForEach(this.tasks, (t: TodoTaskRow) => {
                TaskRow({
                  taskId: t.id,
                  title: t.title,
                  dueMs: t.dueMs,
                  dueMin: t.dueMin,
                  importance: t.importance,
                  done: t.status === 'completed',
                  pending: t.pendingOp !== '',
                  listName: t.listName,
                  showListName: true,
                  stepsDone: StepUtil.doneCount(StepUtil.decode(t.steps)),
                  stepsTotal: StepUtil.decode(t.steps).length,
                  hasNotes: t.notes.length > 0,
                  recurLabel: t.recur.length > 0 ? RecurUtil.label(t.recur) : '',
                  myDay: t.myDay === 1,
                  calOn: t.calOn === 1,
                  onToggle: () => this.toggleDone(t),
                  onOpen: () => this.openEdit(t)
                })
              }, (t: TodoTaskRow) => `${t.id}_${t.status}_${t.dueMs}_${t.title}`)
            }
            .width('100%')
          }

          Text('元服务只提供今日截止、已逾期与我的一天的轻量聚合；进阶排序、完成激励与每周回顾在完整 App 中提供。' +
            '若想把明天到期或未设定时间的任务也并进这一页，可在「我的」里开启聚合。')
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
            .width('100%')
            .padding({ top: 4, bottom: 24 })
        }
        .width('100%')
        .padding({ left: 16, right: 16 })
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    }
    .width('100%')
    .height('100%')
  }
}

function stepsTextOf(stepsJson: string): string {
  const names: string[] = [];
  for (const s of StepUtil.decode(stepsJson)) {
    names.push(s.name);
  }
  return names.join('\n');
}
