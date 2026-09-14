import { common } from '@kit.AbilityKit';
import { StoreService } from '../core/StoreService';
import { GraphService } from '../core/GraphService';
import { TodoListRow } from '../model/TodoModels';
import { errMsg } from '../util/ErrorUtil';
import { PageTitle, ListCard, EmptyHint, BRAND, FILL_SOFT, TEXT_BRAND , DISABLED_BTN_MODIFIER } from './components';

/**
 * 清单页：清单列表 + 新建清单 + 手动同步 + 账户入口。
 * 顶栏只展示产品名「待办中枢」，不在标题下方展示账户信息。
 * 元服务不含本地清单（完全本地待办是完整 App 专属能力）。
 */
@Component
export struct ListsView {
  pathStack: NavPathStack = new NavPathStack();
  @StorageLink('dataTick') @Watch('onTick') dataTick: number = 0;
  @Prop syncing: boolean = false;
  onSync: () => void = () => {
  };
  onOpenList: (listId: string) => void = () => {
  };

  @State lists: TodoListRow[] = [];
  @State newListName: string = '';
  @State showNewList: boolean = false;
  @State busy: boolean = false;

  aboutToAppear(): void {
    this.reload();
  }

  onTick(): void {
    this.reload();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  async reload(): Promise<void> {
    const ctx = this.ctx();
    this.lists = await StoreService.getLists(ctx);
  }

  private async createList(): Promise<void> {
    const name = this.newListName.trim();
    if (name.length === 0 || this.busy) {
      return;
    }
    this.busy = true;
    try {
      const ctx = this.ctx();
      const created = await GraphService.createList(name);
      await StoreService.addLocalList(ctx, created.id, created.displayName);
      this.newListName = '';
      this.showNewList = false;
      AppStorage.setOrCreate('dataTick', (AppStorage.get<number>('dataTick') ?? 0) + 1);
      this.getUIContext().getPromptAction().showToast({ message: '清单已创建', duration: 1500 });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: errMsg(e), duration: 3000 });
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column() {
      PageTitle({
        title: '待办中枢',
        action: this.syncing ? '同步中…' : '同步',
        onAction: () => this.onSync()
      })

      Scroll() {
        Column({ space: 10 }) {
          Row({ space: 10 }) {
            Text('微软账户')
              .fontSize(13)
              .fontColor($r('sys.color.font_secondary'))
              .layoutWeight(1)
            Text('账户管理')
              .fontSize(13)
              .fontColor(TEXT_BRAND)
              .onClick(() => this.pathStack.pushPathByName('account', ''))
          }
          .width('100%')
          .padding({ left: 4, right: 4 })

          if (this.showNewList) {
            Row({ space: 10 }) {
              TextInput({ text: this.newListName, placeholder: '新清单名称' })
                .onChange((v: string) => {
                  this.newListName = v;
                })
                .onSubmit(() => this.createList())
                .height(42)
                .borderRadius(12)
                .backgroundColor(FILL_SOFT)
                .layoutWeight(1)
              Button('创建')
                .height(42)
                .backgroundColor(BRAND)
                .enabled(this.newListName.trim().length > 0 && !this.busy)
                .attributeModifier(DISABLED_BTN_MODIFIER)
                .onClick(() => this.createList())
              Button('取消')
                .height(42)
                .fontColor($r('sys.color.font_primary'))
                .backgroundColor(FILL_SOFT)
                .onClick(() => {
                  this.showNewList = false;
                  this.newListName = '';
                })
            }
            .width('100%')
          } else {
            Button('+ 新建清单')
              .width('100%')
              .height(42)
              .fontSize(14)
              .fontColor(TEXT_BRAND)
              .backgroundColor(FILL_SOFT)
              .onClick(() => {
                this.showNewList = true;
              })
          }

          if (this.lists.length === 0) {
            EmptyHint({
              text: '还没有清单',
              hint: '点击右上角「同步」从微软待办拉取清单'
            })
          } else {
            Column({ space: 8 }) {
              ForEach(this.lists, (l: TodoListRow) => {
                ListCard({
                  displayName: l.displayName,
                  activeCount: l.activeCount,
                  dueSoonCount: l.dueSoonCount,
                  onOpen: () => this.onOpenList(l.id)
                })
              }, (l: TodoListRow) => `${l.id}_${l.activeCount}_${l.dueSoonCount}`)
            }
            .width('100%')
          }

          Column({ space: 6 }) {
            Text('关于日历投影')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.font_primary'))
              .width('100%')
            Text('带截止日期的任务会投影到本元服务专属的系统日历。若同设备还装了完整 App，请确保只有一个入口在投影，避免重复日程。')
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .width('100%')
            Text('查看投影所有者状态')
              .fontSize(12)
              .fontColor(TEXT_BRAND)
              .onClick(() => this.pathStack.pushPathByName('calendarOwner', ''))
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor($r('sys.color.comp_background_list_card'))
          .margin({ top: 6, bottom: 24 })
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
