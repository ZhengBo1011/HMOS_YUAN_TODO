/**
 * 「我的一天」桌面卡片（元服务唯一一张卡）。
 *
 * 收敛口径（转化方案 2.1 / 6 / 7）：
 * - 只保留「标准」「半透明」两档外观，**不挂 backgroundBlurStyle**（毛玻璃、
 *   背板透明与系统反色推荐属于完整 App 的卡片能力，元服务不申请该开放能力）；
 * - 卡内动作只有两个：点任务条勾选完成（postCardAction message）、
 *   点头部或空态打开元服务「我的一天」（postCardAction router）；
 * - 数据源恒为「我的一天」，由 WidgetService 经 formProvider.updateForm 下发。
 *
 * V1.0.0 卡片显示效果：
 * - **不限展示条数**：有几条渲染几条，卡片内列表可滚动（上限只有
 *   WidgetService.CARD_HARD_CAP 这道防御）；
 * - 半透明档 = **60% 不透明度**（`widget_bg_clear` = #99FFFFFF / 深色 #99000000，
 *   0x99 = 153/255 = 60%，其余 40% 透出壁纸），两档都不挂模糊材质；
 * - 空态判定只看 `tasks.length`：早期版本依赖下发的 `empty` 标记，一旦占位数据
 *   的 `empty=true` 没被后续推送覆盖，卡片就长期停在「今天没有安排」，这正是
 *   「大卡片添加到桌面后不显示我的一天待办」的观感来源之一。
 *
 * 交互说明：本卡片为动态卡片（form_config isDynamic=true），动态卡片的交互
 * 必须用 postCardAction；FormLink 的 message 事件在真机动态卡片上可能不回调
 * onFormEvent（表现为点击无反应），故 router 头部同样统一用 postCardAction。
 */
class WidgetTask {
  id: string = '';
  title: string = '';
  done: boolean = false;
  pending: boolean = false;
}

const BRAND_BLUE: string = '#0B6BD6';

@Entry
@Component
struct MyDayCard {
  @LocalStorageProp('tasks') tasks: WidgetTask[] = [];
  @LocalStorageProp('date') date: string = '';
  @LocalStorageProp('title') title: string = '我的一天';
  /** 'solid' 标准 | 'translucent' 半透明（元服务仅此两档） */
  @LocalStorageProp('bg') bg: string = 'solid';
  @LocalStorageProp('small') small: boolean = false;
  @LocalStorageProp('empty') empty: boolean = true;
  @LocalStorageProp('total') total: number = 0;
  @LocalStorageProp('shown') shown: number = 0;
  @LocalStorageProp('doneToday') doneToday: number = 0;

  /** 两档背景色；半透明档只改底色，绝不引入模糊材质 */
  private cardBgColor(): ResourceColor {
    return this.bg === 'translucent'
      ? $r('app.color.widget_bg_clear')
      : $r('app.color.widget_bg_solid');
  }

  /**
   * 打开元服务「我的一天」。
   *
   * 显式带上 bundleName / moduleName：只写 abilityName 时，卡片宿主（桌面进程）
   * 需要自行推断目标模块，个别版本会解析成「按包名拉起元服务」的分发路径，
   * 表现为点击卡片先弹华为账号登录而不是直接进元服务。补全后走显式路由。
   */
  private openApp(): void {
    postCardAction(this, {
      'action': 'router',
      'bundleName': 'com.atomicservice.6917616103331421623',
      'moduleName': 'entry',
      'abilityName': 'EntryAbility',
      'params': {
        'target': 'today'
      }
    });
  }

  @Builder
  cardInner() {
    Row({ space: 6 }) {
      Text(this.title)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1)
      Blank()
      Text(this.date)
        .fontSize(11)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 14, right: 14, top: this.small ? 8 : 10, bottom: this.small ? 4 : 6 })
    .onClick(() => this.openApp())

    if (this.tasks.length === 0) {
      Column({ space: 6 }) {
        Text('今天没有安排')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_secondary'))
        Text('点击打开元服务新建待办')
          .fontSize(10)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
      .onClick(() => this.openApp())
    } else {
      List({ space: 0 }) {
        ForEach(this.tasks, (t: WidgetTask) => {
          ListItem() {
            Row({ space: 9 }) {
              Text(t.done ? '✓' : '')
                .fontSize(11)
                .fontColor(Color.White)
                .width(18)
                .height(18)
                .textAlign(TextAlign.Center)
                .borderRadius(9)
                .backgroundColor(t.done ? BRAND_BLUE : Color.Transparent)
                .border({
                  width: 1.5,
                  color: t.done ? BRAND_BLUE : $r('sys.color.font_tertiary')
                })
              Text(t.title)
                .fontSize(13)
                .fontColor($r('sys.color.font_primary'))
                .decoration({ type: t.done ? TextDecorationType.LineThrough : TextDecorationType.None })
                .opacity(t.done ? 0.55 : 1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              if (t.pending) {
                Text('…')
                  .fontSize(12)
                  .fontColor($r('sys.color.warning'))
              }
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .padding({ left: 14, right: 14, top: this.small ? 5 : 7, bottom: this.small ? 5 : 7 })
            .onClick(() => {
              postCardAction(this, {
                'action': 'message',
                'params': {
                  'taskId': t.id
                }
              });
            })
          }
        }, (t: WidgetTask) => `${t.id}_${t.done}`)
      }
      .width('100%')
      .layoutWeight(1)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      .scrollBar(BarState.Off)
    }

    if (!this.small) {
      Row({ space: 6 }) {
        Text(this.tasks.length === 0 ? '' : `${this.total} 项待完成`)
          .fontSize(10)
          .fontColor($r('sys.color.font_secondary'))
          .layoutWeight(1)
        if (this.doneToday > 0) {
          Text(`今日已完成 ${this.doneToday}`)
            .fontSize(10)
            .fontColor($r('sys.color.font_secondary'))
        } else if (this.total > this.shown) {
          Text(`还有 ${this.total - this.shown} 项`)
            .fontSize(10)
            .fontColor($r('sys.color.font_secondary'))
        }
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 2, bottom: 8 })
    }
  }

  build() {
    Column() {
      this.cardInner()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.cardBgColor())
  }
}
