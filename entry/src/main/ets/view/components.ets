import { display } from '@kit.ArkUI';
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
    Row({ space: 10 }) {
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.action.length > 0) {
        Text(this.action)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(TEXT_BRAND)
          .padding({ left: 12, right: 4, top: 6, bottom: 6 })
          .onClick(() => this.onAction())
      }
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

/** 清单卡片（图标 + 名称 + 临近徽标 + 未完成数） */
@Component
export struct ListCard {
  @Prop displayName: string;
  @Prop activeCount: number;
  @Prop dueSoonCount: number;
  onOpen: () => void = () => {
  };

  build() {
    Row({ space: 12 }) {
      Text(this.displayName.length > 0 ? this.displayName.substring(0, 1) : '·')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
        .width(38)
        .height(38)
        .textAlign(TextAlign.Center)
        .borderRadius(12)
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
    .width('100%')
    .padding({ left: 16, right: 14, top: 12, bottom: 12 })
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .onClick(() => this.onOpen())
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

/** 任务编辑弹窗回调载荷 */
export interface TaskEditResult {
  /** 空串=新建 */
  taskId: string;
  draft: TaskDraft;
}

/**
 * 任务编辑弹窗（元服务轻量口径：标题/截止/截止时刻/优先级/重复/备注/步骤/我的一天/日历投影）。
 * 不提供提醒时刻设置——元服务不做独立软件提醒体系，只借助系统日历的日程提醒。
 */
@CustomDialog
export struct TaskEditDialog {
  controller?: CustomDialogController;
  /** 编辑已有任务时传入原始 id；新建时为空串 */
  @Prop taskId: string = '';
  @Prop listName: string = '';
  @Prop initTitle: string = '';
  @Prop initDueMs: number = 0;
  @Prop initDueMin: number = -1;
  @Prop initPriority: number = 1;
  @Prop initRecurIdx: number = 0;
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
  @State priority: number = 1;
  @State recurIdx: number = 0;
  @State notes: string = '';
  @State stepText: string = '';
  @State myDay: boolean = false;
  @State calOn: boolean = true;
  @State showDatePicker: boolean = false;
  @State showTimePicker: boolean = false;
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
  private pickedDate: Date = new Date();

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
      const h = screenVp - reserved;
      return h > 240 ? h : 240;
    } catch (e) {
      return 400;
    }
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
  }

  private recurOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    for (const label of RecurUtil.LABELS) {
      const opt: SelectOption = { value: label };
      out.push(opt);
    }
    return out;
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
    const out: TaskDraft = {
      title: this.title.trim(),
      dueMs: this.dueMs,
      recur: RecurUtil.KEYS[this.recurIdx],
      notes: this.notes,
      steps: steps,
      calOn: this.calOn,
      myDay: this.myDay,
      priority: this.priority,
      dueMin: this.dueMs > 0 ? this.dueMin : -1
    };
    return out;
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

          Row({ space: 10 }) {
            Text('截止日期')
              .fontSize(15)
              .fontColor($r('sys.color.font_primary'))
              .layoutWeight(1)
            Text(this.dueLabel())
              .fontSize(14)
              .fontColor(this.dueMs > 0 ? BRAND : $r('sys.color.font_secondary'))
              .onClick(() => {
                this.showDatePicker = true;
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
                  this.showTimePicker = true;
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
          .enabled(this.title.trim().length > 0)
          .attributeModifier(DISABLED_BTN_MODIFIER)
          .layoutWeight(1)
          .onClick(() => {
            const result: TaskEditResult = { taskId: this.taskId, draft: this.buildDraft() };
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
