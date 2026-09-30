import { display, window } from '@kit.ArkUI';
import { TimeUtil } from '../util/TimeUtil';
import { RecurUtil } from '../util/RecurUtil';
import { TaskDraft, TaskStep } from '../model/TodoModels';

/** 品牌主色（与完整 App 一致的视觉语言，但元服务只用纯色不引入复杂材质） */
export const BRAND: string = '#0B6BD6';
export const DANGER: string = '#C7000B';
export const WARNING: string = '#E8862C';
export const SUCCESS: string = '#0E8C5A';
/**
 * 次级填充底色（标签 chip / 次级按钮 / 分隔线）。
 * 必须是资源引用而非硬编码 rgba：深色主题下 rgba(0,0,0,0.06) 叠在近黑背景上
 * 几乎不可见，chip / 输入框会「消失」。深色档由 dark/element/color.json 换为白色半透明。
 */
export const FILL_SOFT: Resource = $r('app.color.fill_soft');
/** 列表斑马纹（比 fill_soft 更淡一档） */
export const FILL_ZEBRA: Resource = $r('app.color.fill_zebra');
/**
 * 语义色浅底（危险 / 成功 / 警告卡片与按钮）。同样必须用资源：
 * 原本硬编码的 rgba(...,0.08) 在深色下叠在近黑背景上几乎看不出色相，
 * 「危险」卡片会退化成一块看不出警示意味的黑底。
 */
export const TINT_DANGER: Resource = $r('app.color.tint_danger');
export const TINT_SUCCESS: Resource = $r('app.color.tint_success');
export const TINT_WARNING: Resource = $r('app.color.tint_warning');

/**
 * 语义色用作「文字」时的专用版本（必须与上面的背景/填充版分开）。
 *
 * 原因：同一套语义色在深浅两档下作为文字的可读性完全不同 ——
 * 在深色卡片 #1C1C1E 上，BRAND #0B6BD6 只有 3.31:1、DANGER #C7000B 只有 2.78:1、
 * SUCCESS #0E8C5A 只有 3.98:1，均低于 WCAG 正文 4.5:1，
 * 「删除」「已逾期」这类关键文字会发灰难辨；而浅色白底上同样存在
 * WARNING #E8862C 只有 2.67:1 的问题。
 *
 * 因此文字一律用 TEXT_*（资源引用，深浅两档各配一套均 ≥4.5:1 的值），
 * BRAND / DANGER / SUCCESS / WARNING 只保留给背景与边框（其上叠白字或 tint_*）。
 */
export const TEXT_BRAND: Resource = $r('app.color.text_brand');
export const TEXT_DANGER: Resource = $r('app.color.text_danger');
export const TEXT_SUCCESS: Resource = $r('app.color.text_success');
export const TEXT_WARNING: Resource = $r('app.color.text_warning');

/**
 * 按钮禁用态配色（浅色 5:1 / 深色 4.7:1，满足正文 4.5:1 要求）。
 * 背景：ArkUI 在 enabled(false) 时会对自定义 backgroundColor 自动降透明度
 * （约 40%），BRAND 深蓝在白底上会变浅蓝，白字对比度跌到约 2:1 ——
 * 审核在浅色模式下截到的「导出加密交接包」浅蓝底白字即由此而来。
 * 因此所有可 disabled 的按钮必须显式给 stateStyles.disabled 一套足够深的配色。
 */
export const DISABLED_BTN_BG: Resource = $r('app.color.btn_disabled_bg');
export const DISABLED_BTN_TEXT: Resource = $r('app.color.btn_disabled_text');

/**
 * 按钮禁用态样式统一注入（V1.1.0 对比度修复）。
 *
 * 背景：Button 在 enabled(false) 时会被「禁用控制属性」自动降透明度（约 40%），
 * BRAND 深蓝变浅蓝、白字对比度跌到约 2:1 —— 浅色模式下审核截到的
 * 「导出加密交接包」浅蓝底白字即由此而来。
 * 而 stateStyles 仅支持通用属性，Button 的 backgroundColor / fontColor 是组件私有
 * 属性（官方文档明确多态样式对其不生效），故改用 attributeModifier 的
 * applyDisabledAttribute（元服务 API 12+ 标注可用）注入禁用态配色，并显式
 * opacity(1) 抵消系统自动降透明，保证浅色/深色下禁用态文字对比度均 ≥ 4.5:1。
 */
export class DisabledButtonModifier implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    // 正常态保持组件链上的样式，不做任何覆盖
  }

  applyDisabledAttribute(instance: ButtonAttribute): void {
    instance.backgroundColor(DISABLED_BTN_BG);
    instance.fontColor(DISABLED_BTN_TEXT);
    instance.opacity(1);
  }
}

/** 供所有可 disabled 按钮复用的禁用态样式（无内部状态，可安全共享） */
export const DISABLED_BTN_MODIFIER: DisabledButtonModifier = new DisabledButtonModifier();

/**
 * 顶栏右侧留白：元服务窗口右上角由系统固定绘制胶囊（Menubar），
 * 自绘顶栏的右侧操作必须为它让位，否则会被胶囊压住。
 * 胶囊预留宽度由 AtomicBarUtil 实测后写入 AppStorage（非元服务窗口为 0）。
 */
export function headerRightPad(atomicBarRight: number): number {
  return atomicBarRight > 16 ? atomicBarRight : 16;
}

/**
 * 清单删除的二次确认（清单页与清单详情共用，避免两处文案走样）。
 *
 * 文案必须点明两件事：会连带删掉清单内的任务；删了还能在回收站里找回。
 * 只写「确定删除吗」的确认框，用户事后发现任务一起没了会直接卸载。
 */
export function confirmDeleteList(ui: UIContext, displayName: string, taskCount: number,
  onConfirm: () => void): void {
  const taskPart: string = taskCount > 0 ? `清单内的 ${taskCount} 个任务会一并删除` : '清单内暂无任务';
  ui.showAlertDialog({
    title: `删除「${displayName}」`,
    message: `${taskPart}，删除后可在「回收站」里恢复（保留 30 天）。`,
    autoCancel: true,
    primaryButton: {
      value: '取消',
      action: () => {
      }
    },
    secondaryButton: {
      value: '删除',
      fontColor: DANGER,
      action: () => {
        onConfirm();
      }
    }
  });
}

/** 页面顶部标题栏（元服务统一轻量标题，不做沉浸式复杂动效） */
@Component
export struct PageTitle {
  @Prop title: string;
  @Prop subtitle: string = '';
  /** 右侧动作文案（空串不显示） */
  @Prop action: string = '';
  onAction: () => void = () => {
  };
  /**
   * 顶部状态栏/挖孔避让高度（px），由 EntryAbility 在沉浸式全屏下上报。
   *
   * ⚠️ 窗口执行 setWindowLayoutFullScreen(true) 后，页面内容会延伸到状态栏与挖孔之下，
   * 且**组件不再自动避让安全区**，必须由页面自行补足顶部内边距，否则标题会与状态栏重叠。
   * 取不到时（非沉浸式、分屏、悬浮窗等场景）该值为 0，此时系统按常规避让，不再追加留白，
   * 避免出现双重避让的空白。px → vp 换算后即为需要额外下移的距离。
   */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;
  /** 元服务胶囊占用的右侧宽度（vp），0 表示当前窗口无胶囊 */
  @StorageProp('atomicBarRight') atomicBarRight: number = 0;

  /** 顶部内边距 = 常规留白 12vp + 状态栏避让高度 */
  private topPad(): number {
    try {
      return 12 + this.getUIContext().px2vp(this.statusBarHeight);
    } catch (e) {
      return 12;
    }
  }

  build() {
    // 布局意图：标题 —— 8vp —— 右侧动作，**其后由 Blank() 吃掉剩余宽度**。
    //
    // 这里刻意**不给标题 Column 加 layoutWeight(1)**：layoutWeight 会先量算动作文字、
    // 再把剩余空间全部分给标题，结果动作被推到内容的右端，紧挨元服务胶囊，
    // 视觉上就是「标题 ………… 同步｜[胶囊]」，用户普遍觉得是「同步和胶囊挤在一起」。
    //
    // 现在的做法是让右侧动作紧跟标题，剩余空隙由末尾的 Blank() 承担；
    // 同时给标题一个最大宽度上限，标题较长时自行省略号截断，
    // 保证动作永远不会被长标题顶出去。
    //
    // 胶囊避让仍然由 Row 的右侧 padding（headerRightPad）负责 ——
    // 无论几个孩子、多长标题，内容区右边界都在胶囊之前，动作不会进入胶囊区域。
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      // 上限给到 62%：标题再长也只占这一档宽度，「同步」始终留在标题右侧且不出屏。
      .constraintSize({ maxWidth: '62%' })

      if (this.action.length > 0) {
        Text(this.action)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(TEXT_BRAND)
          .padding({ left: 12, right: 4, top: 6, bottom: 6 })
          .onClick(() => this.onAction())
      }

      // 吃掉标题右侧的剩余空间，使「同步」停在标题旁边而不是被推到了栏尾。
      Blank()
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    // right 为胶囊让位：胶囊悬浮在窗口右上角，不会触发安全区避让
    .padding({ left: 20, right: headerRightPad(this.atomicBarRight), top: this.topPad(), bottom: 10 })
  }
}

/** 统计数字块（今日事概览 / 基础统计复用）。
 *
 * 文字色：必须传 `Resource`（如 TEXT_BRAND/TEXT_DANGER/TEXT_SUCCESS/TEXT_WARNING），
 * 不要直接传 BRAND/DANGER/SUCCESS/WARNING 这组字面值 —— 后者专为「背景」优化，
 * 在深色卡片上当文字对比度低于 WCAG 4.5:1，会让数字发灰难辨。 */
@Component
export struct StatTile {
  @Prop label: string;
  @Prop value: string;
  @Prop accent: Resource = $r('app.color.text_brand');
  @Prop hint: string = '';

  build() {
    Column({ space: 3 }) {
      Text(this.value)
        .fontSize(22)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.accent)
      Text(this.label)
        .fontSize(12)
        .fontColor($r('sys.color.font_secondary'))
      if (this.hint.length > 0) {
        Text(this.hint)
          .fontSize(10)
          .fontColor($r('sys.color.font_tertiary'))
      }
    }
    .alignItems(HorizontalAlign.Center)
    .layoutWeight(1)
  }
}

/** 空态提示 */
@Component
export struct EmptyHint {
  @Prop text: string;
  @Prop hint: string = '';

  build() {
    Column({ space: 6 }) {
      Text(this.text)
        .fontSize(14)
        .fontColor($r('sys.color.font_secondary'))
      if (this.hint.length > 0) {
        Text(this.hint)
          .fontSize(12)
          .fontColor($r('sys.color.font_tertiary'))
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .padding({ top: 40, bottom: 40, left: 24, right: 24 })
    .alignItems(HorizontalAlign.Center)
  }
}

/** 设置项行（我的页 / 工具页复用） */
@Component
export struct SettingRow {
  @Prop label: string;
  @Prop value: string = '';
  @Prop arrow: boolean = true;
  @Prop danger: boolean = false;
  /** 是否可点击（命名避开 CustomComponent 内置的 enabled 属性方法） */
  @Prop interactive: boolean = true;
  onTap: () => void = () => {
  };

  build() {
    Row({ space: 10 }) {
      Text(this.label)
        .fontSize(15)
        .fontColor(this.danger ? DANGER : $r('sys.color.font_primary'))
        .layoutWeight(1)
      if (this.value.length > 0) {
        Text(this.value)
          .fontSize(13)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (this.arrow) {
        Text('›')
          .fontSize(18)
          .fontColor($r('sys.color.font_tertiary'))
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .opacity(this.interactive ? 1 : 0.45)
    .onClick(() => {
      if (this.interactive) {
        this.onTap();
      }
    })
  }
}

/** 开关设置项 */
@Component
export struct SwitchRow {
  @Prop label: string;
  @Prop desc: string = '';
  @Prop on: boolean = false;
  /** 是否可交互（命名避开 CustomComponent 内置的 enabled 属性方法） */
  @Prop interactive: boolean = true;
  onToggle: (on: boolean) => void = () => {
  };

  build() {
    Row({ space: 12 }) {
      Column({ space: 2 }) {
        Text(this.label)
          .fontSize(15)
          .fontColor($r('sys.color.font_primary'))
        if (this.desc.length > 0) {
          Text(this.desc)
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: this.on })
        .selectedColor(BRAND)
        .enabled(this.interactive)
        .onChange((value: boolean) => this.onToggle(value))
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
  }
}

/**
 * 清单卡片的行高（图标 32 + 上下 padding 8×2 = 48）。
 *
 * **必须写成确定值，不能再退回 `height('100%')`**：本卡片渲染在 `ListsView` 的
 * `Scroll → Column` 里，而 Scroll 的内容高度本身由子项决定。此时子项再取
 * `height('100%')`，百分比会向上求值到 Scroll 的可用高度（≈整屏高），
 * 结果是每条清单都把自己撑成一屏高，一屏只剩一条、列表还滚不动。
 * 父子都给确定高度后，行高才能按内容自然收敛。
 */
const LIST_CARD_H: number = 48;

/**
 * 清单卡片（图标 + 名称 + 临近徽标 + 未完成数）。
 *
 * V1.1.0 起可带删除入口：微软知名清单（如「任务」）不显示，
 * 因为它在微软侧不可删，删了下一次同步又被系统重建，用户只会看到「删了又出现」。
 */
@Component
export struct ListCard {
  @Prop displayName: string;
  @Prop activeCount: number;
  @Prop dueSoonCount: number;
  /** 是否展示删除入口（知名清单传 false） */
  @Prop deletable: boolean = false;
  onOpen: () => void = () => {
  };
  onDelete: () => void = () => {
  };

  build() {
    Row({ space: 8 }) {
      // 点击区只包住「除删除键以外的整块」：ArkUI 的 ClickEvent 没有 stopPropagation，
      // 若把 onClick 挂到最外层，点「删除」会顺带把清单打开。
      Row({ space: 12 }) {
        Text(this.displayName.length > 0 ? this.displayName.substring(0, 1) : '·')
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .width(32)
          .height(32)
          .textAlign(TextAlign.Center)
          .borderRadius(10)
          .backgroundColor(BRAND)
        Text(this.displayName)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.dueSoonCount > 0) {
          Text(`${this.dueSoonCount} 临近`)
            .fontSize(12)
            .fontColor(TEXT_DANGER)
            .padding({ left: 8, right: 8, top: 2, bottom: 2 })
            .borderRadius(999)
            .backgroundColor(TINT_DANGER)
        }
        Text(`${this.activeCount} 未完成`)
          .fontSize(13)
          .fontColor($r('sys.color.font_secondary'))
        Text('›')
          .fontSize(18)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .layoutWeight(1)
      // 点击区铺满整卡（父 Row 已有确定高度，'100%' 安全解析为 LIST_CARD_H）
      .height('100%')
      .onClick(() => this.onOpen())

      if (this.deletable) {
        Text('删除')
          .fontSize(12)
          .fontColor(TEXT_DANGER)
          .padding({ left: 9, right: 9, top: 3, bottom: 3 })
          .borderRadius(999)
          .backgroundColor(TINT_DANGER)
          .onClick(() => this.onDelete())
      }
    }
    .width('100%')
    // 行高固定为 LIST_CARD_H：紧凑排版（V1.1.0 前上下各 12vp、行高 62vp，一屏放不下几条）
    // 的同时，父高度确定，内层 '100%' 不会向上溢出成整屏。
    .height(LIST_CARD_H)
    .padding({ left: 16, right: 14, top: 8, bottom: 8 })
    .borderRadius(14)
    .backgroundColor($r('sys.color.comp_background_list_card'))
  }
}

/**
 * 任务行：完成勾选 + 标题 + 截止/步骤/备注/重复摘要 + 同步状态。
 * 元服务不含属性色条、星标、提醒徽标与多选（App-only）。
 */
@Component
export struct TaskRow {
  @Prop taskId: string = '';
  @Prop title: string;
  @Prop dueMs: number;
  @Prop dueMin: number = -1;
  @Prop importance: string = 'normal';
  @Prop done: boolean = false;
  @Prop pending: boolean = false;
  @Prop listName: string = '';
  @Prop showListName: boolean = false;
  @Prop stepsDone: number = 0;
  @Prop stepsTotal: number = 0;
  @Prop hasNotes: boolean = false;
  @Prop recurLabel: string = '';
  /** 是否在我的一天（本地标记） */
  @Prop myDay: boolean = false;
  @Prop calOn: boolean = true;
  onToggle: () => void = () => {
  };
  onOpen: () => void = () => {
  };

  private dueText(): string {
    if (this.dueMs <= 0) {
      return '无截止日期';
    }
    return TimeUtil.formatDueWithTime(this.dueMs, this.dueMin);
  }

  private overdue(): boolean {
    if (this.done || this.dueMs <= 0) {
      return false;
    }
    const deadline = this.dueMs + (this.dueMin >= 0 ? this.dueMin * 60000 : 0);
    return deadline < Date.now();
  }

  build() {
    Row({ space: 12 }) {
      Checkbox({ name: `done_${this.taskId}`, group: 'taskDone' })
        .select(this.done)
        .selectedColor(BRAND)
        .width(20)
        .height(20)
        .onChange((on: boolean) => {
          if (on !== this.done) {
            this.onToggle();
          }
        })

      Column({ space: 4 }) {
        if (this.showListName && this.listName.length > 0) {
          Text(this.listName)
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
        }
        Row({ space: 6 }) {
          if (this.importance === 'high' && !this.done) {
            SymbolGlyph($r('sys.symbol.flag_fill'))
              .fontSize(13)
              .fontColor([TEXT_WARNING])
          }
          Text(this.title)
            .fontSize(15)
            .fontColor($r('sys.color.font_primary'))
            .decoration({ type: this.done ? TextDecorationType.LineThrough : TextDecorationType.None })
            .opacity(this.done ? 0.55 : 1)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (this.myDay && !this.done) {
            SymbolGlyph($r('sys.symbol.sun'))
              .fontSize(13)
              .fontColor([BRAND])
          }
        }
        .width('100%')

        Row({ space: 8 }) {
          Text(this.dueText())
            .fontSize(12)
            .fontColor(this.overdue() ? DANGER : $r('sys.color.font_secondary'))
          if (this.stepsTotal > 0) {
            Text(`${this.stepsDone}/${this.stepsTotal} 步骤`)
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
          }
          if (this.hasNotes) {
            Text('备注')
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
          }
          if (this.recurLabel.length > 0) {
            Text(this.recurLabel)
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
          }
          if (this.pending) {
            Text('待同步')
              .fontSize(11)
              .fontColor(TEXT_WARNING)
          } else if (this.calOn && this.dueMs > 0 && !this.done) {
            Text('已入日历')
              .fontSize(11)
              .fontColor(TEXT_SUCCESS)
          }
        }
        .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .borderRadius(14)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .onClick(() => this.onOpen())
  }
}

/**
 * 任务编辑弹窗回调载荷。
 *
 * `listId` 只在新建时有意义（用户选的目标清单；为空表示调用方没提供候选清单，
 * 由调用方自己兜底）。编辑时原任务不会被搬到别的清单——元服务不含跨清单移动，
 * 这里传回的 listId 与任务当前所属清单一致，调用方忽略即可。
 */
export interface TaskEditResult {
  /** 空串=新建 */
  taskId: string;
  draft: TaskDraft;
  /** 新建时的目标清单 id；'' = 调用方未提供候选清单 */
  listId: string;
}

/**
 * 任务编辑弹窗（元服务轻量口径：清单/标题/截止/截止时刻/优先级/重复/提醒/备注/步骤/我的一天/日历投影）。
 * 提醒走微软侧的 reminderDateTime（本地提醒由系统日历投影承担），弹窗内只做「开关 + 提前量」，
 * 折算成绝对时刻后随任务一起推给微软，与编辑既有任务时看到的是同一套控件。
 */
@CustomDialog
export struct TaskEditDialog {
  controller?: CustomDialogController;
  /** 编辑已有任务时传入原始 id；新建时为空串 */
  @Prop taskId: string = '';
  /** 展示用清单名（标题栏「新建任务 · 清单名」，编辑时无意义） */
  @Prop listName: string = '';
  /**
   * 新建时可选的目标清单**显示名**（下拉文案），与 listIds 同下标一一对应。
   * 长度为 0 时不渲染「目标清单」整行，由调用方自己决定落在哪。
   */
  @Prop listNames: string[] = [];
  /** 与 listNames 同下标的清单 id；长度必须与 listNames 相等 */
  @Prop listIds: string[] = [];
  /** 新建时的目标清单 id；空串 = 取 listIds 首项 */
  @Prop initListId: string = '';
  /** 已存在任务的提醒时刻（UTC 毫秒），用于回填「提醒」开关与提前量；0 = 无提醒 */
  @Prop initRemindMs: number = 0;
  @Prop initTitle: string = '';
  @Prop initDueMs: number = 0;
  @Prop initDueMin: number = -1;
  @Prop initPriority: number = 1;
  @Prop initRecurIdx: number = 0;
  /**
   * 完整重复规则串（V1.1.1）：key[:interval][w:周几][#cN|#uyyyyMMdd]。
   * 非空时按它回填（保留间隔/周几/结束条件），空串时退回 initRecurIdx 的键。
   */
  @Prop initRecurRule: string = '';
  @Prop initNotes: string = '';
  @Prop initSteps: string = '';
  @Prop initMyDay: boolean = false;
  @Prop initCalOn: boolean = true;
  onConfirm: (result: TaskEditResult) => void = () => {
  };
  onDelete: (taskId: string) => void = () => {
  };

  @State title: string = '';
  @State dueMs: number = 0;
  @State dueMin: number = -1;
  /** 软键盘高度（vp），0 = 未弹出；由 watchKeyboard 订阅 window 事件回填 */
  @State kbVp: number = 0;
  /** keyboardHeightChange 回调句柄，关闭弹窗时要 off 掉，避免浮层销毁后仍回调 */
  private kbCb?: (h: number) => void;
  @State priority: number = 1;
  @State recurIdx: number = 0;
  /** 重复结束条件：0=永不结束 1=共N次结束 2=旧数据「到某天结束」兼容位（不可再选，不动即保留） */
  @State recurEndIdx: number = 0;
  /** 旧数据（完整版 App 下发）的结束日期段（yyyy-MM-dd）；仅 recurEndIdx===2 时参与保存 */
  @State recurEndDate: string = '';
  /** 共N次结束的次数输入（仅 recurEndIdx===2 时参与保存） */
  @State recurEndCountText: string = '10';
  @State listId: string = '';
  @State remindOn: boolean = false;
  /** 提醒提前量（分钟）：0=准时；选项与 REMIND_AHEAD 一致 */
  @State remindAhead: number = 15;
  @State notes: string = '';
  @State stepText: string = '';
  @State myDay: boolean = false;
  @State calOn: boolean = true;
  /**
   * 顶部状态栏/挖孔避让高度（px），由 EntryAbility 在沉浸式全屏下上报（口径同 PageTitle）。
   *
   * ⚠️ 窗口执行 setWindowLayoutFullScreen(true) 后浮层顶边会顶到窗口最上沿，
   * 而弹窗作为浮层**不会自动避让安全区**：不处理时「编辑任务」标题会与状态栏时钟重叠。
   *
   * 本弹窗采用「整块下移」而非「顶部加大内边距」：根节点加 margin，整块浮层（含圆角与底色）
   * 一起落到状态栏下方，浮层顶边的圆角不会被切成直角、也不会压住状态栏内容。
   */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;

  private static readonly PRIOS: number[] = [0, 1, 2];
  /** 提醒提前量候选（分钟）：0 表示截止时刻准时提醒 */
  private static readonly REMIND_AHEAD: number[] = [0, 5, 10, 15, 30, 60];
  private static readonly REMIND_LABELS: string[] =
    ['准时', '提前 5 分钟', '提前 10 分钟', '提前 15 分钟', '提前 30 分钟', '提前 1 小时'];
  /**
   * 重复结束条件候选（V1.1.1 收敛为两项：微软 To Do 不支持「到某天结束」的重复循环，
   * 完整版 App 实证该选项在微软侧不可靠，故不再提供）。
   * recurEndIdx 仍保留 2=旧数据「到某天结束」的兼容位：从完整版 App 同步下来的 #u 规则
   * 打开弹窗时原样保留（value 显示「到某天结束」但无对应选项），用户不动就不丢。
   */
  private static readonly END_LABELS: string[] = ['永不结束', '共N次结束'];
  private pickedDate: Date = new Date();
  /** 弹窗打开时的重复频率键：判定用户是否换过频率（换过则旧规则的间隔/周几不保留） */
  private origRecurKey: string = '';
  /** 弹窗打开时的结束次数：次数输入被清空/填废时兜底，避免「选了共N次却存成永不结束」 */
  private origEndCount: number = 0;
  /** 编辑回填的间隔（频率未变时保留，修复 monthly:2 编辑后退化为每月） */
  private recurInterval: number = 1;
  /** 编辑回填的周几集合（数字 1..7 csv；仅 weekly 多天时非空） */
  private recurWeekDays: string = '';

  /**
   * 状态栏避让高度（vp）：整块浮层下移量。
   * 取不到时为 0（非沉浸式 / 分屏 / 悬浮窗），此时浮层顶边本就落在安全区内，不额外下移。
   */
  private statusInset(): number {
    try {
      return this.getUIContext().px2vp(this.statusBarHeight);
    } catch (e) {
      return 0;
    }
  }

  /**
   * 表单区（Scroll）最大高度（vp）。
   *
   * 弹窗主体不再用 layoutWeight(1) 撑满：那样无论内容多少，浮层都占满全高，
   * 内容较短时「投影到系统日历」与底部按钮之间就会留出一大段空白。
   * 改为给 Scroll 一个高度上限——内容不超过上限时 Scroll 贴合内容高度，浮层长短由内容决定；
   * 超过上限才出现滚动，保证长内容（含步骤/备注）也能完整编辑且浮层不顶出屏幕。
   *
   * 上限 = 屏幕高 − 状态栏避让 − 浮层上下留白 − 标题行 − 按钮行。
   */
  private bodyMaxH(): number {
    try {
      const ctx = this.getUIContext();
      const screenVp = ctx.px2vp(display.getDefaultDisplaySync().height);
      // 12(上留白) + 20(下留白) + 46(标题行) + 12(标题下间距) + 14(按钮上间距) + 40(按钮行)
      const reserved = this.statusInset() + 12 + 20 + 46 + 12 + 14 + 40;
      let h: number = screenVp - reserved;
      // 键盘弹出：浮层本身已经被系统压到键盘上方，但上面这一版还是按「整屏」算上限，
      // 结果 Scroll 顶着旧上限、把「取消 / 创建」整行挤到键盘底下 —— 真机实测
      // （2026-09-26，设备 3KQYD24A23201463）弹窗里根本点不到创建键。
      // 可用高度要再扣掉键盘，Scroll 才会在键盘出现时自动让出空间。
      if (this.kbVp > 0) {
        h = (screenVp - this.statusInset() - this.kbVp) - (reserved - this.statusInset());
      }
      return h > 200 ? h : 200;
    } catch (e) {
      return 400;
    }
  }

  /**
   * 监听软键盘高度（vp）。键盘弹起时回调一次，收起时再回调一次（0）。
   *
   * 用 window 的 keyboardHeightChange 而不是自己估算：各机型/输入法键盘高度差很多，
   * 估出来的值在部分机型上仍然会遮住底部按钮。订阅失败（非全屏窗口 / 元服务宿主
   * 拿不到窗口）时静默降级为「不避让」，行为与改版前一致。
   */
  private watchKeyboard(): void {
    try {
      const host = this.getUIContext().getHostContext();
      if (host === undefined || host === null) {
        return;
      }
      window.getLastWindow(host).then((win: window.Window) => {
        this.kbCb = (h: number) => {
          this.kbVp = this.getUIContext().px2vp(h);
        };
        try {
          win.on('keyboardHeightChange', this.kbCb);
        } catch (e) {
          this.kbVp = 0;
        }
      }).catch(() => {
        this.kbVp = 0;
      });
    } catch (e) {
      this.kbVp = 0;
    }
  }

  private unwatchKeyboard(): void {
    if (this.kbCb === undefined) {
      return;
    }
    try {
      const host = this.getUIContext().getHostContext();
      if (host !== undefined && host !== null) {
        window.getLastWindow(host).then((win: window.Window) => {
          try {
            win.off('keyboardHeightChange', this.kbCb);
          } catch (e) {
          }
        }).catch(() => {
        });
      }
    } catch (e) {
    }
    this.kbCb = undefined;
    this.kbVp = 0;
  }

  aboutToAppear(): void {
    this.title = this.initTitle;
    this.dueMs = this.initDueMs;
    this.dueMin = this.initDueMin;
    this.priority = this.initPriority;
    this.recurIdx = this.initRecurIdx;
    this.notes = this.initNotes;
    this.stepText = this.initSteps;
    this.myDay = this.initMyDay;
    this.calOn = this.initCalOn;
    this.pickedDate = new Date(this.initDueMs > 0 ? this.initDueMs : Date.now());

    // 重复规则回填（V1.1.1）：优先完整规则串，保留间隔/周几/结束条件；
    // 调用方未传规则串时退回旧的键下标口径
    const ruleSource = this.initRecurRule.length > 0 ? this.initRecurRule
      : (this.initRecurIdx > 0 && this.initRecurIdx < RecurUtil.KEYS.length
        ? RecurUtil.KEYS[this.initRecurIdx] : '');
    const parts = RecurUtil.decompose(ruleSource);
    this.recurIdx = RecurUtil.index(ruleSource);
    this.origRecurKey = parts.key;
    this.recurInterval = parts.interval;
    this.recurWeekDays = parts.weekDays;
    this.recurEndIdx = parts.endType === 'count' ? 1 : (parts.endType === 'date' ? 2 : 0);
    this.recurEndDate = parts.endDate;
    this.origEndCount = parts.endType === 'count' && parts.count >= 1 ? parts.count : 0;
    this.recurEndCountText = this.origEndCount >= 1 ? `${this.origEndCount}` : '10';

    // 目标清单：调用方指定优先 → 候选首项 → 空（无候选时由调用方兜底）
    if (this.initListId.length > 0) {
      this.listId = this.initListId;
    } else if (this.listIds.length > 0) {
      this.listId = this.listIds[0];
    } else {
      this.listId = '';
    }

    // 提醒回填：有绝对时刻才点亮开关，提前量取最接近的候选（微软侧可能不是整分钟对齐）
    this.remindOn = this.initRemindMs > 0;
    this.remindAhead = TaskEditDialog.aheadOf(this.initRemindMs, this.dueMs, this.dueMin);

    // 键盘避让：标题输入框一聚焦键盘就会弹起，订阅后才能把表单区让出相应高度
    this.watchKeyboard();
  }

  aboutToDisappear(): void {
    this.unwatchKeyboard();
  }

  private recurOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    for (const label of RecurUtil.LABELS) {
      const opt: SelectOption = { value: label };
      out.push(opt);
    }
    return out;
  }

  /** 重复结束条件下拉的选项 */
  private endOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    for (const label of TaskEditDialog.END_LABELS) {
      const opt: SelectOption = { value: label };
      out.push(opt);
    }
    return out;
  }

  /**
   * 目标清单下拉的选项（文案取 listNames，取值回落到同下标 listIds）。
   * listNames 与 listIds 长度不一致时也不会崩，只是下标各自截断。
   */
  private listOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    for (const name of this.listNames) {
      out.push({ value: name });
    }
    return out;
  }

  /** 当前选中的清单下标（供 Select 回显）；找不到（清单已被删掉）时回落到首项 */
  private listIdx(): number {
    for (let i = 0; i < this.listIds.length; i++) {
      if (this.listIds[i] === this.listId) {
        return i;
      }
    }
    return this.listIds.length > 0 ? 0 : -1;
  }

  /** 下拉当前显示的清单文案（下标越界返回空串） */
  private listLabel(): string {
    const i = this.listIdx();
    return i >= 0 && i < this.listNames.length ? this.listNames[i] : '';
  }

  /** 提醒提前量的下拉选项 */
  private static remindOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    for (const label of TaskEditDialog.REMIND_LABELS) {
      out.push({ value: label });
    }
    return out;
  }

  /** remindAhead 在 REMIND_AHEAD 中的下标；不在候选中时回落到「提前 15 分钟」那一项 */
  private aheadIdx(): number {
    for (let i = 0; i < TaskEditDialog.REMIND_AHEAD.length; i++) {
      if (TaskEditDialog.REMIND_AHEAD[i] === this.remindAhead) {
        return i;
      }
    }
    for (let i = 0; i < TaskEditDialog.REMIND_AHEAD.length; i++) {
      if (TaskEditDialog.REMIND_AHEAD[i] === 15) {
        return i;
      }
    }
    return 0;
  }

  /**
   * 「提醒时刻 = 截止时刻 − 提前量」的折算，供 buildDraft 填 remindMs。
   *
   * 边界：
   * - 没开提醒 / 没设截止日期 → 0（无锚点，提醒无从谈起，推给微软也是废字段）；
   * - 全天任务 dueMin 为 -1，锚点取当天 0 点，提前量照减；
   * - 提前量吃掉了整个日期（折算结果早于 1970）→ 退化为 0，绝不把负数时间戳推给微软；
   * - 折算结果与截止同刻或更晚 → 就地退到截止前 1 分钟（提醒必须早于截止，否则微软会忽略）。
   */
  private remindAt(): number {
    if (!this.remindOn || this.dueMs <= 0) {
      return 0;
    }
    const anchor: number = this.dueMs + (this.dueMin >= 0 ? this.dueMin : 0) * 60000;
    const at: number = anchor - this.remindAhead * 60000;
    if (at <= 0) {
      return 0;
    }
    return at < anchor ? at : anchor - 60000;
  }

  /**
   * remindMs 反推提前量（用于编辑回填）：取与「截止 − 提醒」差值最接近的候选，
   * 匹配不到（微软侧存的不是整分钟对齐值）时用 15 分钟。
   */
  private static aheadOf(remindMs: number, dueMs: number, dueMin: number): number {
    if (remindMs <= 0 || dueMs <= 0) {
      return 15;
    }
    const anchor: number = dueMs + (dueMin >= 0 ? dueMin : 0) * 60000;
    const gapMin: number = (anchor - remindMs) / 60000;
    if (gapMin <= 0) {
      return 15;
    }
    let best: number = 15;
    let bestGap: number = Math.abs(best - gapMin);
    for (const a of TaskEditDialog.REMIND_AHEAD) {
      const gap: number = Math.abs(a - gapMin);
      if (gap < bestGap) {
        best = a;
        bestGap = gap;
      }
    }
    return best;
  }

  private buildDraft(): TaskDraft {
    const steps: TaskStep[] = [];
    const lines = this.stepText.split('\n');
    for (const line of lines) {
      const name = line.trim();
      if (name.length > 0) {
        steps.push({ name: name, checked: false });
      }
    }
    // 重复规则组装（V1.1.1）：间隔/周几是「旧规则残留」，频率没变才保留（修复 monthly:2
    // 编辑后退化为每月）；结束条件是**本次会话里用户的选择**，一律按 UI 当前状态组装——
    // 若也按「频率未变」门槛保留，从「不重复」新设重复（或换频率）时刚选好的共N次
    // 会被当旧残留丢掉，保存后重开变「永不结束」（真机反馈 bug）
    let recur = '';
    if (this.recurIdx > 0) {
      const key = RecurUtil.KEYS[this.recurIdx];
      const sameFreq = key === this.origRecurKey;
      const endType = this.recurEndIdx === 1 ? 'count' : (this.recurEndIdx === 2 ? 'date' : 'none');
      const countNum = Number(this.recurEndCountText);
      const effCount = !Number.isNaN(countNum) && countNum >= 1 ? Math.floor(countNum)
        : (this.origEndCount >= 1 ? this.origEndCount : 0);
      recur = RecurUtil.compose(key, sameFreq ? this.recurInterval : 1,
        sameFreq ? this.recurWeekDays : '', endType, this.recurEndDate, effCount);
    }
    const out: TaskDraft = {
      title: this.title.trim(),
      dueMs: this.dueMs,
      recur: recur,
      notes: this.notes,
      steps: steps,
      calOn: this.calOn,
      myDay: this.myDay,
      priority: this.priority,
      dueMin: this.dueMs > 0 ? this.dueMin : -1,
      remindMs: this.remindAt()
    };
    return out;
  }

  /**
   * 表单是否填写完整（标题非空）。
   *
   * 校验只留在这一处：弹窗内「创建/保存」按钮据此置灰，调用方拿到结果后无需再判断。
   * 其余字段都有合理默认值（无截止=不限时、优先级=中、不重复、不提醒），不强制填写。
   */
  private canSubmit(): boolean {
    return this.title.trim().length > 0;
  }

  private dueLabel(): string {
    if (this.dueMs <= 0) {
      return '无截止日期';
    }
    const base = TimeUtil.formatDate(this.dueMs);
    return this.dueMin >= 0 ? `${base} ${TimeUtil.formatMinutes(this.dueMin)}` : base;
  }

  build() {
    Column({ space: 0 }) {
      Text(this.taskId.length > 0
        ? '编辑任务'
        : `新建任务${this.listName.length > 0 ? ' · ' + this.listName : ''}`)
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .width('100%')
        .padding({ bottom: 12 })

      Scroll() {
        Column({ space: 14 }) {
          TextInput({ text: this.title, placeholder: '任务标题' })
            .onChange((v: string) => {
              this.title = v;
            })
            .height(44)
            .borderRadius(12)
            .backgroundColor(FILL_SOFT)

          // 目标清单：只有调用方给了候选才出现（编辑已有任务时锁定为其所属清单，行本身不渲染）
          if (this.listNames.length > 0) {
            Row({ space: 10 }) {
              Text('目标清单')
                .fontSize(15)
                .fontColor($r('sys.color.font_primary'))
                .layoutWeight(1)
              Select(this.listOptions())
                .selected(this.listIdx())
                .value(this.listLabel())
                .onSelect((idx: number) => {
                  if (idx >= 0 && idx < this.listIds.length) {
                    this.listId = this.listIds[idx];
                  }
                })
            }
            .width('100%')
          }

          Row({ space: 10 }) {
            Text('截止日期')
              .fontSize(15)
              .fontColor($r('sys.color.font_primary'))
              .layoutWeight(1)
            Text(this.dueLabel())
              .fontSize(14)
              .fontColor(this.dueMs > 0 ? BRAND : $r('sys.color.font_secondary'))
                .onClick(() => {
                  this.pickDate();
                })
            if (this.dueMs > 0) {
              Text('清除')
                .fontSize(13)
                .fontColor(TEXT_DANGER)
                .padding({ left: 8 })
                .onClick(() => {
                  this.dueMs = 0;
                  this.dueMin = -1;
                })
            }
          }
          .width('100%')

          if (this.dueMs > 0) {
            Row({ space: 10 }) {
              Text('截止时刻')
                .fontSize(15)
                .fontColor($r('sys.color.font_primary'))
                .layoutWeight(1)
              Text(this.dueMin >= 0 ? TimeUtil.formatMinutes(this.dueMin) : '全天')
                .fontSize(14)
                .fontColor(this.dueMin >= 0 ? BRAND : $r('sys.color.font_secondary'))
                .onClick(() => {
                  this.pickTime();
                })
              if (this.dueMin >= 0) {
                Text('改回全天')
                  .fontSize(13)
                  .fontColor(TEXT_DANGER)
                  .padding({ left: 8 })
                  .onClick(() => {
                    this.dueMin = -1;
                  })
              }
            }
            .width('100%')

            // 提醒依赖截止日期（没有锚点就算不出提前量），整块挂在 dueMs > 0 下
            if (this.dueMs > 0) {
              Row({ space: 10 }) {
                Column({ space: 2 }) {
                  Text('提醒')
                    .fontSize(15)
                    .fontColor($r('sys.color.font_primary'))
                  Text('到点前由系统日历通知，需同时开启「投影到系统日历」')
                    .fontSize(11)
                    .fontColor($r('sys.color.font_tertiary'))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.remindOn })
                  .selectedColor(BRAND)
                  .onChange((v: boolean) => {
                    this.remindOn = v;
                  })
              }
              .width('100%')

              if (this.remindOn) {
                Row({ space: 10 }) {
                  Text('提前量')
                    .fontSize(15)
                    .fontColor($r('sys.color.font_primary'))
                    .layoutWeight(1)
                  Select(TaskEditDialog.remindOptions())
                    .selected(this.aheadIdx())
                    .value(TaskEditDialog.REMIND_LABELS[this.aheadIdx()])
                    .onSelect((idx: number) => {
                      if (idx >= 0 && idx < TaskEditDialog.REMIND_AHEAD.length) {
                        this.remindAhead = TaskEditDialog.REMIND_AHEAD[idx];
                      }
                    })
                }
                .width('100%')
              }
            }
          }

          Row({ space: 8 }) {
            Text('优先级')
              .fontSize(15)
              .fontColor($r('sys.color.font_primary'))
              .layoutWeight(1)
            ForEach(TaskEditDialog.PRIOS, (p: number) => {
              Text(p === 0 ? '低' : (p === 1 ? '中' : '高'))
                .fontSize(13)
                .fontColor(this.priority === p ? Color.White : $r('sys.color.font_secondary'))
                .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                .borderRadius(999)
                .backgroundColor(this.priority === p ? BRAND : FILL_SOFT)
                .onClick(() => {
                  this.priority = p;
                })
            }, (p: number) => `prio_${p}`)
          }
          .width('100%')

          Row({ space: 8 }) {
            Text('重复')
              .fontSize(15)
              .fontColor($r('sys.color.font_primary'))
              .layoutWeight(1)
            Select(this.recurOptions())
              .selected(this.recurIdx)
              .value(RecurUtil.LABELS[this.recurIdx])
              .onSelect((idx: number) => {
                this.recurIdx = idx;
              })
          }
          .width('100%')

          // 重复结束条件（V1.1.1）：选中重复才出现；只有「永不结束 / 共N次结束」两项
          if (this.recurIdx > 0) {
            Row({ space: 10 }) {
              Text('结束条件')
                .fontSize(15)
                .fontColor($r('sys.color.font_primary'))
                .layoutWeight(1)
              Select(this.endOptions())
                .selected(this.recurEndIdx === 1 ? 1 : 0)
                .value(this.recurEndIdx === 2 ? '到某天结束' : TaskEditDialog.END_LABELS[this.recurEndIdx === 1 ? 1 : 0])
                .onSelect((idx: number) => {
                  // 微软 To Do 不支持「到某天结束」：重新选择即放弃旧数据里的 #u 段
                  this.recurEndIdx = idx === 1 ? 1 : 0;
                  if (this.recurEndIdx === 1) {
                    const countNum = Number(this.recurEndCountText);
                    if (Number.isNaN(countNum) || countNum < 1) {
                      this.recurEndCountText = '10';
                    }
                  }
                })
            }
            .width('100%')

            if (this.recurEndIdx === 1) {
              Row({ space: 10 }) {
                Text('重复次数')
                  .fontSize(15)
                  .fontColor($r('sys.color.font_primary'))
                  .layoutWeight(1)
                TextInput({ text: this.recurEndCountText })
                  .type(InputType.Number)
                  .width(90)
                  .height(36)
                  .borderRadius(10)
                  .backgroundColor(FILL_SOFT)
                  .onChange((v: string) => {
                    this.recurEndCountText = v;
                  })
                Text('次（含本期）')
                  .fontSize(13)
                  .fontColor($r('sys.color.font_tertiary'))
              }
              .width('100%')
            }
          }

          TextArea({ text: this.notes, placeholder: '备注' })
            .onChange((v: string) => {
              this.notes = v;
            })
            .height(72)
            .borderRadius(12)
            .backgroundColor(FILL_SOFT)

          TextArea({ text: this.stepText, placeholder: '步骤（每行一条）' })
            .onChange((v: string) => {
              this.stepText = v;
            })
            .height(72)
            .borderRadius(12)
            .backgroundColor(FILL_SOFT)

          Row({ space: 10 }) {
            Text('加入我的一天')
              .fontSize(15)
              .fontColor($r('sys.color.font_primary'))
              .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.myDay })
              .selectedColor(BRAND)
              .onChange((v: boolean) => {
                this.myDay = v;
              })
          }
          .width('100%')

          Row({ space: 10 }) {
            Column({ space: 2 }) {
              Text('投影到系统日历')
                .fontSize(15)
                .fontColor($r('sys.color.font_primary'))
              Text('借助系统日历的日程提醒，不额外做软件提醒')
                .fontSize(11)
                .fontColor($r('sys.color.font_tertiary'))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.calOn })
              .selectedColor(BRAND)
              .onChange((v: boolean) => {
                this.calOn = v;
              })
          }
          .width('100%')
        }
        .width('100%')
      }
      // 不给 layoutWeight(1)：改由 constraintSize 给上限，内容短则贴合内容高度、长则滚动
      .constraintSize({ maxHeight: this.bodyMaxH() })
      .align(Alignment.Top)

      Row({ space: 10 }) {
        if (this.taskId.length > 0) {
          Button('删除')
            .fontColor(TEXT_DANGER)
            .backgroundColor(TINT_DANGER)
            .layoutWeight(1)
            .onClick(() => {
              const id = this.taskId;
              this.controller?.close();
              this.onDelete(id);
            })
        }
        Button('取消')
          .fontColor($r('sys.color.font_primary'))
          .backgroundColor(FILL_SOFT)
          .layoutWeight(1)
          .onClick(() => this.controller?.close())
        Button(this.taskId.length > 0 ? '保存' : '创建')
          .backgroundColor(BRAND)
          .enabled(this.canSubmit())
          .attributeModifier(DISABLED_BTN_MODIFIER)
          .layoutWeight(1)
          .onClick(() => {
            const result: TaskEditResult = {
              taskId: this.taskId,
              draft: this.buildDraft(),
              listId: this.listId
            };
            this.controller?.close();
            this.onConfirm(result);
          })
      }
      .width('100%')
      .margin({ top: 14 })
    }
    .width('100%')
    // 整块浮层下移：用 margin 而非顶部内边距 —— 圆角与底色随浮层一起落到状态栏下方，
    // 浮层顶边不会被裁成直角，也不会压住状态栏内容。
    .margin({ top: this.statusInset() })
    .padding({ left: 20, right: 20, top: 12, bottom: 20 })
    .borderRadius(24)
    // 弹窗是浮层，必须用不透明的应用色：sys.color.comp_background_list_card 在深色主题下
    // 是 20% 左右的半透明白，会透出下层页面导致文字重叠、可读性归零。
    .backgroundColor($r('app.color.dialog_bg'))
  }

  /** 弹出系统日期选择器（选完即回填截止日） */
  private pickDate(): void {
    DatePickerDialog.show({
      start: new Date(2000, 0, 1),
      end: new Date(2100, 11, 31),
      selected: this.pickedDate,
      onDateAccept: (value: Date) => {
        this.pickedDate = value;
        this.dueMs = TimeUtil.dayStart(value.getTime());
      }
    });
  }

  /** 弹出系统时间选择器（选完即回填截止时刻） */
  private pickTime(): void {
    TimePickerDialog.show({
      selected: this.pickedDate,
      useMilitaryTime: true,
      onAccept: (value: TimePickerResult) => {
        const hh = value.hour !== undefined ? value.hour : 0;
        const mm = value.minute !== undefined ? value.minute : 0;
        this.dueMin = hh * 60 + mm;
      }
    });
  }
}
