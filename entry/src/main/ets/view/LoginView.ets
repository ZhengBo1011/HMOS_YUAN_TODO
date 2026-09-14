import { common } from '@kit.AbilityKit';
import { AuthConfig } from '../config/AuthConfig';
import { StoreService } from '../core/StoreService';
import { BRAND, DANGER, DISABLED_BTN_MODIFIER, FILL_SOFT, TINT_DANGER, TEXT_BRAND, TEXT_DANGER } from './components';

/**
 * 元服务登录页：微软账号登录是元服务基础闭环的入口。
 *
 * 说明（合规与产品口径）：
 * - 元服务本身不含自建账号体系，微软账号用于连接 Microsoft To Do；
 * - 华为账号登录用于应用内支付（激活/打赏）的权益归属，入口在「我的」页，
 *   与微软账号互不替代；
 * - 未登录前不展示任何任务数据，也不做本地待办（本地待办是完整 App 专属能力）。
 *
 * 登录方式：**设备代码流**（非内嵌 Web）。元服务内 Web 组件的在线网页访问受
 * 业务域名白名单管控，微软授权页无法登记为业务域名，详见 MsDeviceLoginPage 头注释。
 *
 * V1.1.0：新增「跳过，暂不登录」。用户可直接进入软件浏览（本地数据与系统日历
 * 仍可用），在「我的」页可随时补登录微软账号；跳过状态持久化（skip_login），
 * 冷启动不再重复打扰，直到用户在「我的」页完成登录。
 * 
 * 边距口径（V1.1.0）：主体内容左右对称 20vp 自适应屏幕宽度。元服务胶囊只悬浮在
 * 窗口右上角（高度约 56vp），而本页内容从 topPad（≥32vp）开始、顶部是居中的
 * 图标与标题（不延伸至右上角），不会被胶囊遮挡，因此整页不再做右侧胶囊让位
 * （此前把 atomicBarRight 加到整页导致右侧大片空白）。
 *
 * 沉浸式避让：本页直接挂在 Navigation 下，沉浸式全屏后 ArkUI 不再自动避让安全区，
 * 顶部状态栏避让由本组件显式读取 AppStorage('statusBarHeight') 完成
 * （与 PageTitle 同一思路；未读取到时回落到 0，避免与系统避让叠加）。
 */
@Component
export struct LoginView {
  pathStack: NavPathStack = new NavPathStack();
  /** 根页判定完成前不渲染按钮文案闪烁 */
  @Prop bootReady: boolean = true;
  @State errorText: string = '';
  /** 沉浸式全屏下顶部状态栏避让高度（px），详见 PageTitle 头注释 */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;

  /**
   * 顶部安全区留白：状态栏避让高度 + 32vp 内容间距。
   * px → vp 换算用 UIContext，避免在自定义组件中误用 `vp2px`/直接 `px` 单位。
   * 取不到时（statusBarHeight === 0）按 32vp 回落，仍能让标题与状态栏错开。
   */
  private topPad(): number {
    let vp = 32;
    try {
      const sb = this.getUIContext().px2vp(this.statusBarHeight);
      if (sb > 0) {
        vp = sb + 32;
      }
    } catch (e) {
      vp = 32;
    }
    return vp;
  }

  /**
   * 跳过微软登录：置位 AppStorage 由根页门闸放行进入主界面，
   * 并持久化 skip_login，冷启动不再重复弹出登录页。
   */
  private skip(): void {
    AppStorage.setOrCreate('skipLogin', true);
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      StoreService.setMeta(ctx, 'skip_login', '1').catch(() => {
      });
    } catch (e) {
      // 持久化失败不影响本次进入
    }
  }

  /**
   * 进入设备代码流登录页。
   * 不在这里申请设备码：申请需要一次网络往返，放在登录页内做，便于把失败态就地展示，
   * 也避免用户停留在本页时看不到任何进度。
   */
  private startLogin(): void {
    if (!AuthConfig.isConfigured) {
      this.errorText = '尚未配置 Azure client_id，请先在 ets/config/AuthConfig.ets 中填写后重新编译';
      return;
    }
    this.errorText = '';
    this.pathStack.pushPathByName('msDeviceLogin', '');
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        Column({ space: 12 }) {
          // 元服务真图标（module.json5 的 icon 同源资源）。
          // 图标为满幅圆形徽标（主体直径约占画布 95%，四角是圆外透明区），
          // 直接等比缩放即可，不需要额外补偿留白；降采样用 High 插值避免锯齿。
          Image($r('app.media.icon'))
            .width(84)
            .height(84)
            .objectFit(ImageFit.Contain)
            .interpolation(ImageInterpolation.High)
            .draggable(false)

          Text('待办中枢 · 元服务')
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('sys.color.font_primary'))
          Text('微软待办 + 系统日历双向同步')
            .fontSize(14)
            .fontColor($r('sys.color.font_secondary'))
        }
        .width('100%')
        .padding({ top: 24, bottom: 24 })
        .alignItems(HorizontalAlign.Center)

        Column({ space: 12 }) {
          Text('登录微软账号后即可：')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text('· 拉取 Microsoft To Do 清单与任务，离线可编辑')
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
          Text('· 把带截止日期的任务投影到系统日历，用系统提醒')
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
          Text('· 在系统日历里改标题或日期，自动回流到微软待办')
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('sys.color.comp_background_list_card'))

        if (this.errorText.length > 0) {
          Text(this.errorText)
            .fontSize(12)
            .fontColor(TEXT_DANGER)
            .width('100%')
            .padding(12)
            .borderRadius(12)
            .backgroundColor(TINT_DANGER)
        }

        Button('登录微软账号')
          .width('100%')
          .height(48)
          .fontSize(16)
          .backgroundColor(BRAND)
          .enabled(this.bootReady)
          .attributeModifier(DISABLED_BTN_MODIFIER)
          .onClick(() => this.startLogin())

        Button('跳过，暂不登录')
          .width('100%')
          .height(44)
          .fontSize(15)
          .fontColor($r('sys.color.font_primary'))
          .backgroundColor(FILL_SOFT)
          .onClick(() => this.skip())

        Text('令牌仅保存在本机安全存储中；元服务与完整 App 各自授权、互不共享凭证。')
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ left: 8, right: 8 })

        Row({ space: 8 }) {
          Text('需要软件提醒、智能视图、本地待办、多设备同步？')
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .layoutWeight(1)
          Text('了解完整版')
            .fontSize(12)
            .fontColor(TEXT_BRAND)
            .onClick(() => {
              this.pathStack.pushPathByName('upgrade', '');
            })
        }
        .width('100%')
        .padding(14)
        .borderRadius(14)
        .backgroundColor(FILL_SOFT)
      }
      .width('100%')
      // 左右对称 20vp 自适应屏幕宽度；顶部安全区由 topPad 单独避让，见组件头注释
      .padding({ left: 20, right: 20, top: this.topPad(), bottom: 40 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('sys.color.comp_background_primary'))
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
  }
}
