import { common } from '@kit.AbilityKit';
import { StoreService } from '../core/StoreService';
import { SyncEngine } from '../core/SyncEngine';
import { WidgetService } from '../core/WidgetService';
import { CalendarBridge } from '../core/CalendarBridge';
import { ListTrashService } from '../core/ListTrashService';
import { TodoListRow, TodoTaskRow, TaskDraft, LocalTaskPatch, emptyDraft } from '../model/TodoModels';
import { StepUtil, RecurUtil } from '../util/RecurUtil';
import { TimeUtil } from '../util/TimeUtil';
import { errMsg } from '../util/ErrorUtil';
import { TaskRow, EmptyHint, TaskEditDialog, TaskEditResult, BRAND, FILL_SOFT,
  headerRightPad, TEXT_BRAND, confirmDeleteList } from './components';

/** 清单内任务的过滤档位 */
type ListFilter = 'active' | 'done' | 'all';

/**
 * 清单详情页：任务列表 + 新增/编辑/完成/删除 + 单清单同步。
 * 元服务不含批量编辑、跨清单移动与多选（完整 App 专属能力）；
 * 删除即移入回收站（V1.0.0 起，30 天可恢复，与完整 App 同一口径）。
 */
@Component
export struct ListDetailPage {
  pathStack: NavPathStack = new NavPathStack();
  @Prop listId: string = '';
  onChanged: () => void = () => {
  };

  @State listName: string = '';
  /** 微软知名清单名（'default' = 「任务」等内置清单，不可删除） */
  @State listWellKnown: string = '';
  /** 当前清单是否允许删除（判据同清单页，取自 StoreService.canDeleteList） */
  @State listDeletable: boolean = false;
  @State tasks: TodoTaskRow[] = [];
  /** 全部清单（新建弹窗的「目标清单」下拉候选用；默认选中本清单） */
  @State allLists: TodoListRow[] = [];
  @State filter: ListFilter = 'active';
  @State busy: boolean = false;
  /** 沉浸式全屏下的顶部状态栏避让高度（px），说明见 components.PageTitle */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;
  /** 元服务胶囊占用的右侧宽度（vp），说明见 components.headerRightPad */
  @StorageProp('atomicBarRight') atomicBarRight: number = 0;
  private dialog: CustomDialogController | null = null;

  /** 顶部内边距 = 返回按钮安全间距 14vp + 状态栏避让高度 */
  private topPad(): number {
    try {
      const status = this.getUIContext().px2vp(this.statusBarHeight);
      return status > 0 ? 14 + status : 14;
    } catch (e) {
      return 14;
    }
  }

  aboutToAppear(): void {
    this.reload();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  async reload(): Promise<void> {
    const ctx = this.ctx();
    const lists = await StoreService.getLists(ctx);
    this.allLists = lists;
    for (const l of lists) {
      if (l.id === this.listId) {
        this.listName = l.displayName;
        this.listWellKnown = l.wellKnown;
        break;
      }
    }
    this.listDeletable = await StoreService.canDeleteList(ctx, this.listId);
    const all = await StoreService.getTasksOfList(ctx, this.listId);
    const rows: TodoTaskRow[] = [];
    for (const t of all) {
      if (this.filter === 'active' && t.status === 'completed') {
        continue;
      }
      if (this.filter === 'done' && t.status !== 'completed') {
        continue;
      }
      rows.push(t);
    }
    rows.sort((a: TodoTaskRow, b: TodoTaskRow) => {
      const da = a.dueMs > 0 ? a.dueMs : Number.MAX_SAFE_INTEGER;
      const db = b.dueMs > 0 ? b.dueMs : Number.MAX_SAFE_INTEGER;
      return da - db;
    });
    this.tasks = rows;
  }

  private async afterChange(toast: string): Promise<void> {
    await this.reload();
    await WidgetService.pushAll(this.ctx());
    this.onChanged();
    AppStorage.setOrCreate('dataTick', (AppStorage.get<number>('dataTick') ?? 0) + 1);
    if (toast.length > 0) {
      this.getUIContext().getPromptAction().showToast({ message: toast, duration: 1500 });
    }
  }

  private openEdit(row: TodoTaskRow | null): void {
    const isNew = row === null;
    // 新建时的「目标清单」候选：默认选中本清单，但允许改到别的清单 ——
    // 与今日事 / 我的一天的弹窗是同一份表单，三处新建的交互完全一致。
    const names: string[] = [];
    const ids: string[] = [];
    for (const l of this.allLists) {
      names.push(l.displayName.length > 0 ? l.displayName : '未命名清单');
      ids.push(l.id);
    }
    this.dialog = new CustomDialogController({
      builder: TaskEditDialog({
        taskId: isNew ? '' : row.id,
        listName: this.listName,
        listNames: isNew ? names : [],
        listIds: isNew ? ids : [],
        initListId: isNew ? this.listId : '',
        initTitle: isNew ? '' : row.title,
        initDueMs: isNew ? 0 : row.dueMs,
        initDueMin: isNew ? -1 : row.dueMin,
        initPriority: isNew ? 1 : (row.importance === 'high' ? 2 : (row.importance === 'low' ? 0 : 1)),
        initRecurIdx: isNew ? 0 : RecurUtil.index(row.recur),
        initRecurRule: isNew ? '' : row.recur,
        initNotes: isNew ? '' : row.notes,
        initSteps: isNew ? '' : stepsTextOf(row.steps),
        initRemindMs: isNew ? 0 : row.remindMs,
        initMyDay: isNew ? false : row.myDay === 1,
        initCalOn: isNew ? true : row.calOn === 1,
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
    const patch: LocalTaskPatch = {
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
    };
    if (result.taskId.length === 0) {
      // 目标清单以弹窗里选的为准；没给候选 / 选了已不存在的清单时退回本清单
      let listId: string = result.listId;
      let listName: string = '';
      for (const l of this.allLists) {
        if (l.id === listId) {
          listName = l.displayName;
          break;
        }
      }
      if (listName.length === 0) {
        listId = this.listId;
        listName = this.listName;
      }
      await StoreService.insertLocalTask(ctx, listId, listName, result.draft);
      // 建到了别的清单：本页刷不出这条任务，提示里必须说清楚落到哪儿了，
      // 否则用户会以为「点了创建却什么都没发生」。
      if (listId !== this.listId) {
        await this.afterChange(`已创建到「${listName}」`);
        return;
      }
    } else {
      await StoreService.editLocalTask(ctx, result.taskId, patch);
    }
    await this.afterChange(result.taskId.length === 0 ? '已创建' : '已保存');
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

  private async toggleDone(row: TodoTaskRow): Promise<void> {
    const completing = row.status !== 'completed';
    // 轻提示必须在编辑前算好：行对象是活引用，编辑后 dueMs/recurDone 已推进
    const toast = completing ? this.completeToast(row) : '已恢复';
    await StoreService.editLocalTask(this.ctx(), row.id,
      { status: completing ? 'completed' : 'notStarted' });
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

  /** 更多菜单里的删除清单：与清单页共用确认框与同一条删除链路 */
  private confirmDeleteList(): void {
    const ctx = this.ctx();
    confirmDeleteList(this.getUIContext(), this.listName, this.tasks.length, () => {
      ListTrashService.deleteList(ctx, this.listId).then(() => {
        this.afterChange('').catch(() => {
        }).then(() => {
          // 当前清单已经不存在了，退回清单列表
          try {
            this.pathStack.pop();
          } catch (e) {
            // 已经在栈底时忽略
          }
          this.getUIContext().getPromptAction()
            .showToast({ message: '已删除，可在回收站恢复', duration: 2200 });
        });
      }).catch((e: Error) => {
        this.afterChange('').catch(() => {
        });
        this.getUIContext().getPromptAction()
          .showToast({ message: errMsg(e), duration: 3000 });
      });
    });
  }

  private async syncList(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const r = await SyncEngine.syncList(this.ctx(), this.listId, '手动');
      await this.afterChange(`同步完成：推送 ${r.pushed} · 新增 ${r.added} · 更新 ${r.updated}`);
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: errMsg(e), duration: 3000 });
    } finally {
      this.busy = false;
    }
  }

  @Builder
  filterChip(label: string, kind: ListFilter) {
    Text(label)
      .fontSize(13)
      .fontColor(this.filter === kind ? Color.White : $r('sys.color.font_secondary'))
      .padding({ left: 14, right: 14, top: 6, bottom: 6 })
      .borderRadius(999)
      .backgroundColor(this.filter === kind ? BRAND : FILL_SOFT)
      .onClick(() => {
        this.filter = kind;
        this.reload();
      })
  }

  build() {
    NavDestination() {
      /**
       * Stack 叠放：任务列表占满全高，「+ 新建任务」作为浮层压在底部。
       *
       * ⚠️ 这里**必须**是 Stack，不能把按钮当成 Column 的最后一个普通子项。
       * 上一版就是 Column 直排，列表 Scroll 带着 `layoutWeight(1)`，实测在真机上
       * （2026-09-26，设备 3KQYD24A23201463）整块按钮被挤到布局之外 —— dumpLayout
       * 里连节点都没有，用户看到的就是「这个页面根本没有新建入口」。
       * 改成浮层后按钮的位置只由 Stack 决定，跟列表内容多长完全无关。
       */
      Stack({ alignContent: Alignment.Bottom }) {
        Column() {
          Row({ space: 10 }) {
            Text('‹')
              .fontSize(30)
              .fontColor(TEXT_BRAND)
              .width(40)
              .height(40)
              .textAlign(TextAlign.Center)
              .onClick(() => this.pathStack.pop())
            Column({ space: 2 }) {
              Text(this.listName.length > 0 ? this.listName : '清单')
                .fontSize(20)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('sys.color.font_primary'))
              Text(`${this.tasks.length} 项`)
                .fontSize(11)
                .fontColor($r('sys.color.font_secondary'))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Text(this.busy ? '同步中…' : '同步')
              .fontSize(14)
              .fontColor(TEXT_BRAND)
              .onClick(() => this.syncList())
            if (this.listDeletable) {
              Text('⋯')
                .fontSize(26)
                .fontColor(TEXT_BRAND)
                .width(40)
                .height(40)
                .textAlign(TextAlign.Center)
                .onClick(() => this.confirmDeleteList())
            }
          }
          .width('100%')
          // right 为元服务胶囊让位，避免「同步」被胶囊压住
          .padding({ left: 12, right: headerRightPad(this.atomicBarRight), top: this.topPad(), bottom: 10 })
          .alignItems(VerticalAlign.Center)

          Row({ space: 8 }) {
            this.filterChip('待完成', 'active')
            this.filterChip('已完成', 'done')
            this.filterChip('全部', 'all')
            Blank()
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 8 })

          Scroll() {
            Column({ space: 8 }) {
              if (this.tasks.length === 0) {
                EmptyHint({ text: '这里还没有任务', hint: '点击下方「+ 新建任务」，或先同步一次' })
              } else {
                ForEach(this.tasks, (t: TodoTaskRow) => {
                  TaskRow({
                    taskId: t.id,
                    title: t.title,
                    dueMs: t.dueMs,
                    dueMin: t.dueMin,
                    importance: t.importance,
                    done: t.status === 'completed',
                    pending: t.pendingOp !== '',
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
            }
            .width('100%')
            // 底部留出悬浮按钮的高度，避免最后一条任务被按钮压住
            .padding({ left: 16, right: 16, bottom: 90 })
          }
          .layoutWeight(1)
          .align(Alignment.Top)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        }
        .width('100%')
        .height('100%')

        // 悬浮新建按钮：Stack 的浮层，不参与上面的高度分配
        Row() {
          Text('+ 新建任务')
            .fontSize(15)
            .fontColor(Color.White)
            .padding({ left: 22, right: 22, top: 12, bottom: 12 })
            .borderRadius(999)
            .backgroundColor(BRAND)
            .shadow({ radius: 20, color: '#40000000', offsetY: 4 })
            .onClick(() => this.openEdit(null))
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        // 40 而非 28：本页是压在最上层的 NavDestination，底部没有页签栏，
        // 需要自己让开系统手势条，否则按钮会跟小白条贴在一起。
        .margin({ bottom: 40 })
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
  }
}

function stepsTextOf(stepsJson: string): string {
  const names: string[] = [];
  for (const s of StepUtil.decode(stepsJson)) {
    names.push(s.name);
  }
  return names.join('\n');
}
