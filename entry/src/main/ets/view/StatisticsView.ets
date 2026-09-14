import { common } from '@kit.AbilityKit';
import { StoreService } from '../core/StoreService';
import { BasicStats, ListStat } from '../model/TodoModels';
import { PageTitle, StatTile, EmptyHint, BRAND, DANGER, SUCCESS, FILL_SOFT,
  TEXT_BRAND, TEXT_DANGER, TEXT_SUCCESS } from './components';

/**
 * 基础统计（顶栏显示为「数据概览」，V1.0.0 起；底部页签名仍为「统计」，
 * 与完整 App「底栏=统计 / 顶栏=数据总览」的命名口径一致）：
 * 全部/待完成/已完成、完成率、按清单分布。
 *
 * 明确边界（转化方案 2.1 / 7 / 验收标准）：
 * 元服务**不保留每周回顾**、趋势分析与完成激励——这些属于完整 App 的深度统计能力。
 */
@Component
export struct StatisticsView {
  pathStack: NavPathStack = new NavPathStack();
  @StorageLink('dataTick') @Watch('onTick') dataTick: number = 0;
  @State stats: BasicStats = { total: 0, active: 0, completed: 0, rate: 0, byList: [] };

  aboutToAppear(): void {
    this.reload();
  }

  onTick(): void {
    this.reload();
  }

  async reload(): Promise<void> {
    this.stats = await StoreService.getBasicStats(this.getUIContext().getHostContext() as common.UIAbilityContext);
  }

  private maxActive(): number {
    let max = 1;
    for (const l of this.stats.byList) {
      if (l.active > max) {
        max = l.active;
      }
    }
    return max;
  }

  build() {
    Column() {
      PageTitle({ title: '数据概览', subtitle: '基础数据（不含每周回顾与趋势分析）' })

      Scroll() {
        Column({ space: 12 }) {
          Column({ space: 14 }) {
            Row() {
              StatTile({ label: '全部', value: `${this.stats.total}`, accent: TEXT_BRAND })
              StatTile({ label: '待完成', value: `${this.stats.active}`, accent: TEXT_DANGER })
              StatTile({ label: '已完成', value: `${this.stats.completed}`, accent: TEXT_SUCCESS })
            }
            .width('100%')

            Row({ space: 10 }) {
              Text('完成率')
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
              Progress({ value: this.stats.rate, total: 100, type: ProgressType.Linear })
                .color(SUCCESS)
                .layoutWeight(1)
              Text(`${this.stats.rate}%`)
                .fontSize(13)
                .fontColor($r('sys.color.font_primary'))
            }
            .width('100%')
          }
          .width('100%')
          .padding(16)
          .borderRadius(16)
          .backgroundColor($r('sys.color.comp_background_list_card'))

          Text('按清单分布')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
            .width('100%')
            .padding({ left: 4, top: 4 })

          if (this.stats.byList.length === 0) {
            EmptyHint({ text: '还没有可统计的任务', hint: '同步微软待办后这里会显示各清单的完成情况' })
          } else {
            Column({ space: 10 }) {
              ForEach(this.stats.byList, (l: ListStat) => {
                Column({ space: 6 }) {
                  Row({ space: 10 }) {
                    Text(l.listName.length > 0 ? l.listName : '未命名清单')
                      .fontSize(14)
                      .fontColor($r('sys.color.font_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                    Text(`${l.active} 待完成 / ${l.completed} 已完成`)
                      .fontSize(12)
                      .fontColor($r('sys.color.font_secondary'))
                  }
                  .width('100%')

                  Row() {
                    Row()
                      .height(6)
                      .borderRadius(3)
                      .backgroundColor(BRAND)
                      .width(`${Math.round(l.active * 100 / this.maxActive())}%`)
                  }
                  .width('100%')
                  .height(6)
                  .borderRadius(3)
                  .backgroundColor(FILL_SOFT)
                }
                .width('100%')
              }, (l: ListStat) => `${l.listId}_${l.active}_${l.completed}`)
            }
            .width('100%')
            .padding(16)
            .borderRadius(16)
            .backgroundColor($r('sys.color.comp_background_list_card'))
          }

          Column({ space: 6 }) {
            Text('为什么没有每周回顾？')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.font_primary'))
              .width('100%')
            Text('每周回顾、趋势分析、完成激励与复杂工作流编排属于完整 App 的深度统计能力；元服务保持轻量，只提供基础口径。')
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .width('100%')
            Text('了解完整版能力')
              .fontSize(12)
              .fontColor(TEXT_BRAND)
              .onClick(() => this.pathStack.pushPathByName('upgrade', ''))
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor($r('sys.color.comp_background_list_card'))
          .margin({ bottom: 24 })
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
