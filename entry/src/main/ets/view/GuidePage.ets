import { BRAND, DANGER, WARNING, SUCCESS, FILL_SOFT, TINT_DANGER,
  TINT_SUCCESS, TINT_WARNING, TEXT_BRAND, TEXT_DANGER, TEXT_SUCCESS, TEXT_WARNING } from './components';

/** 指南章节：lines 为条目正文，diff 为该能力与完整 App 的差异提示（空串不显示） */
interface GuideSection {
  title: string;
  lines: string[];
  diff: string;
}

const SECTIONS: GuideSection[] = [
  {
    title: '1. 开始使用',
    lines: [
      '· 首次打开点「登录微软账号」，用 Microsoft 账号授权后即可拉取你的 To Do 清单与任务；',
      '· 令牌只保存在本机安全存储中，元服务不经过任何第三方服务器；',
      '· 元服务与完整 App 各自授权、互不共享凭证，同设备共装时需要分别登录一次；',
      '· 元服务 1.0 大版本完全免费使用，不需要激活、不弹付费页。'
    ],
    diff: '完整 App 额外支持「本地待办」模式，不登录也能记待办；元服务的微软待办数据依赖登录。'
  },
  {
    title: '2. 清单与任务',
    lines: [
      '· 「清单」页展示微软待办的全部清单，右上角可手动同步；',
      '· 点清单进入详情，可新建、编辑、完成、删除任务；',
      '· 任务支持截止日期、截止时刻、优先级（低/中/高）、重复规则、备注与步骤；',
      '· 顶部的「待完成 / 已完成 / 全部」用于快速过滤；',
      '· 删除任务不是直接消失，而是进入「回收站」保留 30 天（见第 5 节）。'
    ],
    diff: '完整 App 额外支持批量编辑、跨清单移动、按属性标签分类、星标与复杂搜索。'
  },
  {
    title: '3. 我的一天',
    lines: [
      '· 「我的一天」是本地标记，不会写入微软待办；',
      '· 今天截止的未完成任务会自动出现在这里，也可以从清单里手动加入；',
      '· 无截止日期的任务可在列表里「移出我的一天」；',
      '· 桌面卡片展示的就是这一组任务，点卡片标题可进入元服务查看。'
    ],
    diff: '完整 App 额外提供「智能视图」（自动聚合重要/计划中/已分配等维度）。'
  },
  {
    title: '4. 今日事（顶栏显示为「我的一天」）',
    lines: [
      '· 轻量工作台，只聚合三类任务：今日截止、已逾期、我的一天；',
      '· 顶部概览卡展示三类计数与今日完成进度；',
      '· 输入框可快速新增一条今天的任务，默认自动加入我的一天；',
      '· 底部页签名仍是「今日事」，顶栏标题为「我的一天」，与完整 App 的命名口径一致。'
    ],
    diff: '完整 App 的今日事支持多维排序、属性分布、完成激励与自定义分组。'
  },
  {
    title: '5. 回收站（30 天可恢复）',
    lines: [
      '· 删除任务只是移入回收站，随时可以「恢复」，恢复是零成本的；',
      '· 回收站保留 30 天，到期后元服务会自启动清理时彻底删除；',
      '· 「彻底删除」分两种情况：已同步到微软待办的任务会在下一次同步后从微软侧移除；尚未同步过的新任务则直接删掉；',
      '· 也可以在回收站页右上角「清空」一键彻底删除全部内容（会二次确认）；',
      '· 入口：我的 → 工具 → 回收站，右侧会显示当前条数。'
    ],
    diff: '完整 App 的回收站额外支持多选批量恢复与「清空本地缓存」重置入口。'
  },
  {
    title: '6. 系统日历双向同步（默认关闭）',
    lines: [
      '· 日历同步默认关闭：元服务不会主动往你的日历里写东西，避免日程莫名变多；',
      '· 需要时在「我的 → 系统日历」把「微软与系统日历双向同步」打开，届时会申请日历权限；',
      '· 开启后，带截止日期的未完成任务会投影成系统日历的全天日程，可在当天 9:00 提醒（可关）；',
      '· 在系统日历里改标题或改日期，会回流到微软待办并排队上传；',
      '· 在系统日历里删除日程，表示该任务不再落日历（不会删除任务本身）；',
      '· 任务完成后默认删除对应日程，可改为「完成后保留日程」。'
    ],
    diff: '完整 App 额外支持本地待办投影、日程与任务的双向细粒度对账与更多日历设置。'
  },
  {
    title: '7. 日历投影所有者（重要）',
    lines: [
      '· 同一台设备上只能有一个入口把任务投影到系统日历；',
      '· 若检测到完整 App 仍在投影，元服务会拒绝接管并提示你先在完整 App 内关闭同步并清理投影；',
      '· 元服务只维护自己的专属标记，绝不修改或删除完整 App 的日程；',
      '· 要交回给完整 App 时，在本页执行「停止同步并清理元服务投影」。'
    ],
    diff: '这是双入口共装的必要约束，完整 App 侧同样需要遵守，两端逻辑一致。'
  },
  {
    title: '8. 桌面卡片',
    lines: [
      '· 元服务只提供一张「我的一天」卡片，支持 2*2 与 2*4 两种规格；',
      '· 不限制显示条数：我的一天有多少条就显示多少条，条目多时可在卡片内上下滚动；',
      '· 外观两档：标准（浅底）与半透明（60% 白底，其余透出壁纸），在「我的 - 桌面卡片」切换，切换后已添加的卡片立即生效；',
      '· 点任务条可勾选完成；点标题或空态可打开元服务的「我的一天」；',
      '· 卡片数据随任务变化自动刷新，系统也会周期性更新。'
    ],
    diff: '完整 App 提供多数据源卡片、四档外观、逐卡编辑与管理，元服务刻意保持单卡单配置。'
  },
  {
    title: '9. 数据导入与导出',
    lines: [
      '· 「JSON 全量备份」与完整 App 同一格式，可被完整 App 直接导入；',
      '· 「加密交接包」用 AES-256-GCM 加密，承载本地状态（我的一天标记、日历偏好、卡片偏好、激活记录）；',
      '· 交接包不含微软登录令牌，口令由你自持，遗失无法恢复；',
      '· 导入前会展示预览，确认后才写入，不会自动删除既有数据。'
    ],
    diff: '完整 App 额外支持自动备份、CSV 工具与批量清洗。'
  },
  {
    title: '10. 免费策略、激活与支持开发',
    lines: [
      '· 元服务 1.0 大版本持续免费：微软待办、日历同步、我的一天、回收站、基础统计、导入导出、使用指南全部免费；',
      '· 一次性买断将在 2.0 大版本上线后启用：原价 5 元，首发优惠价 3 元；2.0 不在近期上线，现在无需任何付费；',
      '· 「支持开发」提供 3、8、10、15、20 元及自定义档位，是自愿赠与，不增加、不解锁任何功能；',
      '· 买断与打赏是两个独立商品、分别记账；换机后可用「恢复购买」找回权益。'
    ],
    diff: '元服务激活后，同时激活完整 APP 内相关的功能模块。'
  },
  {
    title: '11. 常见问题',
    lines: [
      '· 同步失败：先检查网络与微软账号授权状态，可在「我的 - 云端同步日志」查看详细原因；',
      '· 日历里出现重复日程：说明两个入口同时在投影，请只保留一个所有者；',
      '· 任务改了但日历没变：确认已开启日历同步、任务有截止日期、任务级日历开关为开，且本端持有投影所有权；',
      '· 删除的待办去哪了：在「我的 → 工具 → 回收站」，保留 30 天可恢复；',
      '· 数据会丢吗：微软清单与任务在云端，重新登录即可全量恢复；本地标记请用交接包保留。'
    ],
    diff: ''
  }
];

/**
 * 完整版使用指南：按能力分章，逐章标注与完整 App 的差异。
 *
 * 目的（转化方案 6 / 7）：让用户清楚元服务「能做什么、不能做什么、去哪里补齐」，
 * 而不是把 App-only 能力藏起来造成误解。
 */
@Component
export struct GuidePage {
  pathStack: NavPathStack = new NavPathStack();
  @State openIdx: number = 0;
  /** 沉浸式全屏下的顶部状态栏避让高度（px），说明见 components.PageTitle */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;

  /** 顶部内边距 = 返回按钮安全间距 14vp + 状态栏避让高度 */
  private topPad(): number {
    try {
      const status = this.getUIContext().px2vp(this.statusBarHeight);
      return status > 0 ? 14 + status : 14;
    } catch (e) {
      return 14;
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
          Text('使用指南')
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('sys.color.font_primary'))
          Blank()
        }
        .width('100%')
        .padding({ left: 12, right: 16, top: this.topPad(), bottom: 10 })
        .alignItems(VerticalAlign.Center)

        Scroll() {
          Column({ space: 12 }) {
            Column({ space: 8 }) {
              Text('这是元服务的基础版')
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
              Text('元服务把「微软待办 + 系统日历双向同步」这条主线做完整，数据只存在你的设备与微软账号中。')
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
              Text('需要提醒、智能视图、本地待办、多设备同步与完整桌面卡片时，请使用完整 App；两端微软数据云端一致，本地偏好可通过加密交接包迁移。')
                .fontSize(12)
                .fontColor($r('sys.color.font_tertiary'))
                .width('100%')
              Text('元服务 1.0 大版本持续免费，功能不设限；一次性买断（原价 5 元 / 首发 3 元）将在 2.0 大版本上线后启用，2.0 不在近期上线。')
                .fontSize(12)
                .fontColor($r('sys.color.font_tertiary'))
                .width('100%')
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))

            Row({ space: 8 }) {
              Text('元服务可用')
                .fontSize(11)
                .fontColor(TEXT_SUCCESS)
                .padding({ left: 10, right: 10, top: 3, bottom: 3 })
                .borderRadius(999)
                .backgroundColor(TINT_SUCCESS)
              Text('仅完整 App')
                .fontSize(11)
                .fontColor(TEXT_DANGER)
                .padding({ left: 10, right: 10, top: 3, bottom: 3 })
                .borderRadius(999)
                .backgroundColor(TINT_DANGER)
              Blank()
            }
            .width('100%')

            ForEach(SECTIONS, (sec: GuideSection, idx: number) => {
              Column({ space: 8 }) {
                Row({ space: 10 }) {
                  Text(sec.title)
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('sys.color.font_primary'))
                    .layoutWeight(1)
                  Text(this.openIdx === idx ? '收起' : '展开')
                    .fontSize(12)
                    .fontColor(TEXT_BRAND)
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
                .onClick(() => {
                  this.openIdx = this.openIdx === idx ? -1 : idx;
                })

                if (this.openIdx === idx) {
                  ForEach(sec.lines, (line: string) => {
                    Text(line)
                      .fontSize(13)
                      .fontColor($r('sys.color.font_secondary'))
                      .width('100%')
                  }, (line: string) => `${idx}_${line}`)

                  if (sec.diff.length > 0) {
                    Text(`与完整 App 的差异：${sec.diff}`)
                      .fontSize(11)
                      .fontColor(TEXT_WARNING)
                      .width('100%')
                      .padding(10)
                      .borderRadius(10)
                      .backgroundColor(TINT_WARNING)
                  }
                }
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              .padding(16)
              .borderRadius(16)
              .backgroundColor($r('sys.color.comp_background_list_card'))
            }, (sec: GuideSection) => sec.title)

            Column({ space: 10 }) {
              Text('想升级到完整 App？')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
              Text('查看完整能力对照表与迁移步骤（含日历投影交接指引）。')
                .fontSize(12)
                .fontColor($r('sys.color.font_secondary'))
                .width('100%')
              Row({ space: 10 }) {
                Text('能力对照与迁移')
                  .fontSize(14)
                  .fontColor(Color.White)
                  .padding({ left: 18, right: 18, top: 9, bottom: 9 })
                  .borderRadius(999)
                  .backgroundColor(BRAND)
                  .onClick(() => this.pathStack.pushPathByName('upgrade', ''))
                Blank()
              }
              .width('100%')
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor(FILL_SOFT)
            .margin({ bottom: 30 })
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
