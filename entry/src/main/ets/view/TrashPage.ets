import { common } from '@kit.AbilityKit';
import { StoreService, TRASH_KEEP_DAYS } from '../core/StoreService';
import { WidgetService } from '../core/WidgetService';
import { ListTrashService } from '../core/ListTrashService';
import { TodoTaskRow, TrashListRow, OP_DELETE } from '../model/TodoModels';
import { TimeUtil } from '../util/TimeUtil';
import { EmptyHint, DANGER, TEXT_BRAND, TEXT_DANGER, headerRightPad } from './components';

/**
 * 回收站（V1.0.0 任务回收站 + V1.1.0 清单回收站）。
 *
 * 任务口径：
 * - 删除任务 = 移入回收站（软删），保留 **30 天**，期间可随时恢复；
 * - 超过 30 天由元服务启动时自动彻底删除（`StoreService.cleanupExpiredTrash`）；
 * - 「彻底删除」对已同步到微软的任务只打删除标记，**下一次同步才真正从微软待办移除**；
 *   对尚未推送的新建任务则直接物理删除；
 * - 恢复是零成本的：清除软删标记即可，任务回到原清单与「我的一天」。
 *
 * 清单口径（V1.1.0，**与任务回收站不同，别照搬**）：
 * - 清单在微软云端已经被真删，恢复**不能**只是清标记，否则得到的是一个云端不存在、
 *   下一次同步又被重建的「影子清单」，任务与 checklist 也一起丢光；
 * - 恢复走「重建清单 → 重建任务 → 重建 checklist → 本地 ID 重映射」的完整事务
 *   （ListTrashService.restoreList），失败会自动回滚远端，清单条目原样保留可重试；
 * - 因删除清单而牵连的任务**不允许单独恢复**：它们只出现在清单的恢复动作里。
 *
 * 与完整 App 的差异：元服务不提供多选，也不提供「清空本地缓存」入口
 * （清缓存属于完整 App 的重置能力），其余交互与文案保持一致。
 */
@Component
export struct TrashPage {
  pathStack: NavPathStack = new NavPathStack();
  /** 沉浸式全屏下的顶部状态栏避让高度（px），说明见 components.PageTitle */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;
  /** 元服务胶囊占用的右侧宽度（vp），说明见 components.headerRightPad */
  @StorageProp('atomicBarRight') atomicBarRight: number = 0;
  @State rows: TodoTaskRow[] = [];
  /** 清单回收站（V1.1.0） */
  @State listRows: TrashListRow[] = [];
  @State busy: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  /** 顶部内边距 = 返回按钮安全间距 14vp + 状态栏避让高度 */
  private topPad(): number {
    try {
      const status = this.getUIContext().px2vp(this.statusBarHeight);
      return status > 0 ? 14 + status : 14;
    } catch (e) {
      return 14;
    }
  }

  private async load(): Promise<void> {
    const ctx = this.ctx();
    this.rows = await StoreService.getTrashedTasks(ctx);
    this.listRows = await StoreService.getTrashLists(ctx);
  }

  /** 剩余保留天数（0 = 已被自动清理或即将清理） */
  private daysLeft(at: number): number {
    const passed = Math.floor((Date.now() - at) / 86400000);
    const left = TRASH_KEEP_DAYS - passed;
    return left > 0 ? left : 0;
  }

  /** 回收站变动后：刷新本页 + 刷新桌面卡片 + 广播给其他 Tab */
  private async afterChange(): Promise<void> {
    await this.load();
    await WidgetService.pushAll(this.ctx());
    AppStorage.setOrCreate('dataTick', (AppStorage.get<number>('dataTick') ?? 0) + 1);
  }

  private toast(message: string, duration: number): void {
    this.getUIContext().getPromptAction().showToast({ message: message, duration: duration });
  }

  private async restore(t: TodoTaskRow): Promise<void> {
    await StoreService.restoreTask(this.ctx(), t.id);
    await this.afterChange();
    this.toast(`「${t.title}」已恢复`, 1800);
  }

  private async purge(t: TodoTaskRow): Promise<void> {
    await StoreService.purgeFromTrash(this.ctx(), t.id);
    await this.afterChange();
    // 已同步到微软的任务只是打了删除标记，需要下一次同步才从上游移除
    const upstream = t.id.startsWith('local-') || t.pendingOp === OP_DELETE;
    this.toast(upstream ? '已彻底删除' : '已标记删除，将在下次同步后从微软待办移除', 2500);
  }

  /**
   * 恢复清单：整条链路在 ListTrashService 里（建远端清单 → 建任务 → 建 checklist →
   * 提交本地）。这里不做任何「本地先改」的猜测 —— 远端没建成之前本地一律不动。
   */
  private async restoreList(entry: TrashListRow): Promise<void> {
    const ok = await ListTrashService.restoreList(this.ctx(), entry.id);
    await this.afterChange();
    this.toast(ok ? `「${entry.displayName}」已恢复`
      : '恢复失败，清单仍留在回收站，可再试一次', 2400);
  }

  /** 彻底删除清单：云端本就无此清单，只需清本地记录与其牵连的任务行 */
  private async purgeList(entry: TrashListRow): Promise<void> {
    await ListTrashService.purgeList(this.ctx(), entry.id);
    await this.afterChange();
    this.toast('已彻底删除', 1800);
  }

  private confirmClear(): void {
    if ((this.rows.length === 0 && this.listRows.length === 0) || this.busy) {
      return;
    }
    this.getUIContext().showAlertDialog({
      title: '清空回收站',
      message: `将彻底删除回收站内全部 ${this.rows.length} 项待办，此操作不可恢复；` +
        '已同步的任务会在下次同步时从微软待办移除。',
      autoCancel: true,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '彻底删除',
        fontColor: DANGER,
        action: () => {
          this.clearAll();
        }
      }
    });
  }

  private async clearAll(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    const targets = this.rows;
    const listTargets = this.listRows;
    // 即时清空前端列表：避免删除期间列表仍在，用户误以为没生效而反复点击
    this.rows = [];
    this.listRows = [];
    try {
      const ctx = this.ctx();
      for (const t of targets) {
        await StoreService.purgeFromTrash(ctx, t.id);
      }
      for (const l of listTargets) {
        await ListTrashService.purgeList(ctx, l.id);
      }
      await this.afterChange();
      this.toast('回收站已清空，删除将随下次同步推送', 2500);
    } finally {
      this.busy = false;
    }
  }

  build() {
    NavDestination() {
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
            Text('回收站')
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('sys.color.font_primary'))
            Text(`${this.rows.length} 项待办 · ${this.listRows.length} 个清单` +
              ` · 删除后保留 ${TRASH_KEEP_DAYS} 天`)
              .fontSize(11)
              .fontColor($r('sys.color.font_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          if (this.rows.length > 0 || this.listRows.length > 0) {
            Text('清空')
              .fontSize(14)
              .fontColor(TEXT_DANGER)
              .padding({ left: 8, top: 6, bottom: 6 })
              .onClick(() => this.confirmClear())
          }
        }
        .width('100%')
        // right 为元服务胶囊让位，避免「清空」被胶囊压住
        .padding({ left: 12, right: headerRightPad(this.atomicBarRight), top: this.topPad(), bottom: 10 })
        .alignItems(VerticalAlign.Center)

        Scroll() {
          Column({ space: 8 }) {
            // 清单回收站在前：删清单会连着一批任务走，用户的注意力也在这
            if (this.listRows.length > 0) {
              this.listSection()
            }
            if (this.rows.length > 0) {
              this.taskSection()
            } else if (this.listRows.length === 0) {
              EmptyHint({
                text: '回收站是空的',
                hint: `删除的任务与清单会在这里保留 ${TRASH_KEEP_DAYS} 天，可随时恢复`
              })
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 40 })
        }
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('sys.color.comp_background_primary'))
    }
    .hideTitleBar(true)
  }

  /** 清单回收站分区（恢复走完整重建，不复用旧 id） */
  @Builder
  listSection() {
    Column({ space: 8 }) {
      Text('清单')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
      ForEach(this.listRows, (l: TrashListRow) => {
        Column({ space: 8 }) {
          Column({ space: 2 }) {
            Text(l.displayName)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.font_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            Text(l.taskCount > 0
              ? `${l.taskCount} 个任务 · ${l.activeCount} 项未完成`
              : '没有任务')
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .width('100%')
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')

          Row({ space: 10 }) {
            Text(`${this.daysLeft(l.deletedAt)} 天后自动清除`)
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .layoutWeight(1)
            Text('恢复')
              .fontSize(13)
              .fontColor(TEXT_BRAND)
              .padding({ left: 14, right: 14, top: 7, bottom: 7 })
              .borderRadius(999)
              .border({ width: 1, color: 'rgba(11,107,214,0.4)' })
              .onClick(() => this.restoreList(l))
            Text('彻底删除')
              .fontSize(13)
              .fontColor(TEXT_DANGER)
              .padding({ left: 14, right: 14, top: 7, bottom: 7 })
              .borderRadius(999)
              .border({ width: 1, color: 'rgba(199,0,11,0.4)' })
              .onClick(() => this.purgeList(l))
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 12, bottom: 12 })
        .borderRadius(14)
        .backgroundColor($r('sys.color.comp_background_list_card'))
      }, (l: TrashListRow) => `l_${l.id}_${l.deletedAt}`)

      Text('删除清单会连同其中的任务一起进这里。恢复不是简单撤销：' +
        '旧清单在微软云端已经删掉，恢复时会重新建一个清单并把任务、清单项按顺序搬回去（保留 30 天）。')
        .fontSize(11)
        .fontColor($r('sys.color.font_tertiary'))
        .width('100%')
        .padding({ left: 4, right: 4, top: 4 })
    }
    .width('100%')
  }

  /** 任务回收站分区 */
  @Builder
  taskSection() {
    Column({ space: 8 }) {
      ForEach(this.rows, (t: TodoTaskRow) => {
                Column({ space: 8 }) {
                  Column({ space: 2 }) {
                    Text(t.title)
                      .fontSize(15)
                      .fontColor($r('sys.color.font_primary'))
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                    Text(t.dueMs > 0
                      ? `${t.listName} · ${TimeUtil.formatDue(t.dueMs)}`
                      : `${t.listName} · 无截止日期`)
                      .fontSize(11)
                      .fontColor($r('sys.color.font_tertiary'))
                      .width('100%')
                  }
                  .alignItems(HorizontalAlign.Start)
                  .width('100%')

                  Row({ space: 10 }) {
                    Text(`${this.daysLeft(t.deletedAt)} 天后自动清除`)
                      .fontSize(11)
                      .fontColor($r('sys.color.font_tertiary'))
                      .layoutWeight(1)
                    Text('恢复')
                      .fontSize(13)
                      .fontColor(TEXT_BRAND)
                      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                      .borderRadius(999)
                      .border({ width: 1, color: 'rgba(11,107,214,0.4)' })
                      .onClick(() => this.restore(t))
                    Text('彻底删除')
                      .fontSize(13)
                      .fontColor(TEXT_DANGER)
                      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                      .borderRadius(999)
                      .border({ width: 1, color: 'rgba(199,0,11,0.4)' })
                      .onClick(() => this.purge(t))
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Center)
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 12, bottom: 12 })
                .borderRadius(14)
                .backgroundColor($r('sys.color.comp_background_list_card'))
              }, (t: TodoTaskRow) => `t_${t.id}_${t.deletedAt}_${t.pendingOp}`)

      Text('回收站只在本机保留删除记录：任务恢复零成本，彻底删除才会上游同步；' +
        '超过保留期会在元服务启动时自动清理。')
        .fontSize(11)
        .fontColor($r('sys.color.font_tertiary'))
        .width('100%')
        .padding({ left: 4, right: 4, top: 4 })
    }
    .width('100%')
  }
}
