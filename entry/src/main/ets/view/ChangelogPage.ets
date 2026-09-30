import { bundleManager } from '@kit.AbilityKit';
import {
  BRAND,
  FILL_SOFT,
  TEXT_SUCCESS,
  TEXT_WARNING,
  TINT_SUCCESS,
  TINT_WARNING,
  headerRightPad
} from './components';

/**
 * 更新日志（V1.0.0 新增，入口：我的 → 工具 → 更新日志）。
 *
 * 让用户在元服务内就能回看历次版本改了什么，不必去应用市场翻版本说明。
 * 数据来源：元服务的实际发布记录；当前安装版本由 bundle 版本号动态标记，
 * 因此同一版本号（versionName）的条目会自动打上「当前版本」角标。
 *
 * `stage` 是版本阶段（正式版 / 公测版 / 预览版），与 `version` 一样随条目写死。
 * 为什么不读 bundle 现值推：阶段是**发布属性**而非代码属性 —— 中途安装过公测包的用户
 * 升级到正式包后，`bundleManager` 只能告诉他「你现在是 1.1.0」，推不出「这条是正式版」；
 * 阶段跟着发布记录走，才是这个版本当年到底处于什么状态。
 */
interface ChangelogEntry {
  version: string;
  /** 版本阶段：正式版 / 公测版 / 预览版 */
  stage: string;
  date: string;
  items: string[];
}

/** 阶段徽标的前景色 / 背景色（ArkTS 要求对象类型必须显式声明） */
interface StageStyle {
  fg: Resource;
  bg: Resource;
}

const CHANGELOG: ChangelogEntry[] = [
  {
    version: '1.1.1',
    stage: '正式版',
    date: '2026-09-30',
    items: [
      '重复任务勾选完成一期后，任务自动推进到下一期并继续显示在未完成列表，轻提示下次日期与剩余期数；已完成的这一期保留在已完成记录里，误勾可取消撤回。',
      '重复任务的剩余次数与微软待办云端保持同步：完成只上报状态、期次由微软推进，多设备之间不会重复推进或倒退。',
      '结束条件只保留「永不结束」和「共 N 次结束」：微软待办本身不支持「到某天结束」的重复循环，完整版实测后收敛；旧数据里已有的结束日期仍会原样保留。',
      '修复每月/每年重复任务全量同步失败（提示 HTTP 400）的问题：现在按微软要求的「绝对每月/绝对每年」类型上报，与微软待办、完整版 App 互通。',
      '修复从微软同步下来的每月/每年重复任务在本地显示成「不重复」的问题，规则现在能完整带回。',
      '修复设置「共 N 次结束」后重新打开变回「永不结束」的问题：新建任务、更换频率时选的结束条件都能正确保存。',
      '「每周一、周三」这类多天重复从微软同步后不再退化为单天；编辑时保留了原有的间隔与结束条件，不再被悄悄重置。',
      '单个任务被微软拒绝同步时不再中断整轮同步：该任务仅保留本地并记入云端同步日志，其余任务照常推拉。'
    ]
  },
  {
    version: '1.1.0',
    stage: '正式版',
    date: '2026-09-26',
    items: [
      '顶栏排版调整：「同步」按钮紧挨标题右侧，不再被系统胶囊挤到栏尾；标题过长时自动收窄，两者都不会出屏。',
      '「支持开发」页新增支付宝 / 微信打赏二维码：点击看大图、支持双指缩放，也可一键保存到系统相册。',
      '新增清单回收站：删除的清单连同其中的任务保留 30 天，可一键原样恢复（清单、任务与清单项全部搬回），也可彻底删除。',
      '修复删除清单后被同步抹除的隐患，并统一：因删除清单牵连的任务不再单独出现在任务回收站里，避免恢复时的重复与错乱。',
      '今日事改用更完整的日期判定：只有开始日期或提醒落在今天的任务，以前会被漏掉，现在能正确出现在今天。',
      '今日事新增「聚合明日事」「聚合未设置时间任务」两个开关（默认关闭），打开后把这两类任务并进今天；顶部统计不随开关变化。',
      '个人中心隐藏「华为账号」入口，版本号升级为 1.1.0。',
      '新建任务可以自己挑清单：任意清单页和我的一天页都新增了「+ 新建任务」，填之前先选要加到哪个清单，不再固定落到默认清单。',
      '新建和编辑用的是同一份表单，标题、描述、截止日期与时间、优先级、提醒、重复都能填；原来的「快速新增」也改成先填完整、再添加。',
      '微软自带的清单（如「任务」「Flagged Emails」）不再出现删除按钮，删掉会被云端自动重建，现在点不出这个操作。',
      '修复新建任务后任务掉到列表最底、看着像没建上的问题：现在按截止时间排序，最近要做的排在最前面。',
      '修复新建/编辑弹窗里点「截止日期」「截止时刻」没反应；手机键盘弹出时也不再挡住底部的「创建」按钮。'
    ]
  },
  {
    version: '1.0.0',
    stage: '公测版',
    date: '2026-09-14',
    items: [
      '新增回收站：删除的任务保留 30 天，可随时恢复或彻底删除；超过保留期会自动清理。',
      '桌面卡片不再限制待办条数，我的一天有多少条就显示多少条，可在卡片内滚动查看。',
      '修复把大卡片（2*4）添加到桌面后不显示我的一天待办的缺陷，并让新建卡片立即采用你选择的「标准 / 半透明」外观。',
      '新增「更新日志」入口，随时查看每个版本改了什么。',
      '微软与系统日历双向同步改为默认关闭，需要时在「我的 → 系统日历」手动打开。',
      '顶栏命名与完整版对齐：今日事页顶栏为「我的一天」，我的页顶栏为「个人中心」。',
      '「我的」页新增反馈邮箱（anbh1011@163.com），点击可复制，欢迎反馈问题与建议。',
      '使用指南与「升级完整版」页内容同步更新，能力边界与迁移步骤说明更清楚。',
      '元服务 1.0 大版本持续免费使用；一次性买断（原价 5 元 / 首发 3 元）将在 2.0 大版本上线后启用，2.0 不在近期上线。'
    ]
  },
  {
    version: '1.0.0-preview',
    stage: '预览版',
    date: '2026-09-11',
    items: [
      '元服务首个可用版本：微软待办清单与任务的双向同步、系统日历投影与回流。',
      '「我的一天」轻量工作台与基础统计；JSON 全量备份与加密交接包导入导出。',
      '唯一一张「我的一天」桌面卡片（2*2 / 2*4，标准与半透明两档外观）。',
      '使用指南与日历投影所有者交接引导。'
    ]
  }
];

/** 更新日志二级页：静态数据 + 折叠交互，风格与其他二级页统一 */
@Component
export struct ChangelogPage {
  pathStack: NavPathStack = new NavPathStack();
  /** 沉浸式全屏下的顶部状态栏避让高度（px），说明见 components.PageTitle */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;
  /** 元服务胶囊占用的右侧宽度（vp），说明见 components.headerRightPad */
  @StorageProp('atomicBarRight') atomicBarRight: number = 0;
  /** 各版本展开态（下标与 CHANGELOG 对齐；默认展开最新一条） */
  @State expanded: boolean[] = [];
  /** 当前安装版本（用于给对应条目打「当前版本」标记） */
  @State versionName: string = '';

  aboutToAppear(): void {
    const flags: boolean[] = [];
    for (let i = 0; i < CHANGELOG.length; i++) {
      flags.push(i === 0);
    }
    this.expanded = flags;
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      this.versionName = info.versionName;
    } catch (e) {
      this.versionName = '';
    }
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

  private toggle(idx: number): void {
    const next = this.expanded.slice();
    next[idx] = !next[idx];
    this.expanded = next;
  }

  /**
   * 版本阶段徽标的配色。正式版用成功色、公测版用警告色（都取语义色浅底 + 其文字版，
   * 保证深浅主题下都 ≥4.5:1）；预览版没有对外承诺，用中性灰。
   *
   * ⚠️ 返回值必须走显式 interface：ArkTS 不允许 `{ fg: Resource, bg: Resource }`
   * 这种内联结构写在方法签名上（arkts-no-obj-literals-as-types），会被编译挡下来。
   */
  private stageStyle(stage: string): StageStyle {
    if (stage === '正式版') {
      return { fg: TEXT_SUCCESS, bg: TINT_SUCCESS };
    }
    if (stage === '公测版') {
      return { fg: TEXT_WARNING, bg: TINT_WARNING };
    }
    return { fg: $r('sys.color.font_secondary'), bg: FILL_SOFT };
  }

  build() {
    NavDestination() {
      Column() {
        Row({ space: 10 }) {
          Text('‹')
            .fontSize(30)
            .fontColor(BRAND)
            .width(40)
            .height(40)
            .textAlign(TextAlign.Center)
            .onClick(() => this.pathStack.pop())
          Column({ space: 2 }) {
            Text('更新日志')
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('sys.color.font_primary'))
            Text('历次版本更新内容，最新在最上')
              .fontSize(11)
              .fontColor($r('sys.color.font_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 12, right: headerRightPad(this.atomicBarRight), top: this.topPad(), bottom: 10 })
        .alignItems(VerticalAlign.Center)

        Scroll() {
          Column({ space: 12 }) {
            ForEach(CHANGELOG, (e: ChangelogEntry, idx: number) => {
              Column({ space: 10 }) {
                Row({ space: 8 }) {
                  Text(`v${e.version}`)
                    .fontSize(13)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(Color.White)
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                    .borderRadius(8)
                    .backgroundColor(BRAND)
                  Text(e.stage)
                    .fontSize(10)
                    .fontColor(this.stageStyle(e.stage).fg)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .borderRadius(999)
                    .backgroundColor(this.stageStyle(e.stage).bg)
                  Text(e.date)
                    .fontSize(12)
                    .fontColor($r('sys.color.font_tertiary'))
                  if (this.versionName.length > 0 && e.version === this.versionName) {
                    Text('当前版本')
                      .fontSize(10)
                      .fontColor(BRAND)
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                      .borderRadius(999)
                      .border({ width: 1, color: 'rgba(11,107,214,0.35)' })
                      .backgroundColor('rgba(11,107,214,0.08)')
                  }
                  Blank()
                  Text(this.expanded[idx] ? '收起' : '展开')
                    .fontSize(12)
                    .fontColor(BRAND)
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
                .onClick(() => this.toggle(idx))

                if (this.expanded[idx]) {
                  Column({ space: 8 }) {
                    ForEach(e.items, (line: string) => {
                      Row({ space: 6 }) {
                        Text('·')
                          .fontSize(12)
                          .fontColor(BRAND)
                        Text(line)
                          .fontSize(12)
                          .fontColor($r('sys.color.font_secondary'))
                          .lineHeight(19)
                          .layoutWeight(1)
                      }
                      .width('100%')
                      .alignItems(VerticalAlign.Top)
                    }, (line: string) => `${idx}_${line}`)
                  }
                  .alignItems(HorizontalAlign.Start)
                  .width('100%')
                }
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              .padding(16)
              .borderRadius(16)
              .backgroundColor($r('sys.color.comp_background_list_card'))
            }, (e: ChangelogEntry) => e.version)

            Text('元服务与完整 App 是两个独立应用，版本号各自推进；能力对照见「升级完整 App」页。')
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .width('100%')
              .padding({ left: 4, right: 4, top: 2, bottom: 40 })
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
      .backgroundColor($r('sys.color.comp_background_primary'))
    }
    .hideTitleBar(true)
  }
}
