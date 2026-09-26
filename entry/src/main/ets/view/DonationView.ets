import { common } from '@kit.AbilityKit';
import { display } from '@kit.ArkUI';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo } from '@kit.CoreFileKit';
import { errMsg } from '../util/ErrorUtil';
import { FILL_SOFT, TEXT_BRAND } from './components';

/**
 * 打赏二维码（V1.1.0 新增）
 *
 * 为什么走「二维码」而不是再加一档内购：
 * 内购档位受 AGC 商品配置约束，新增档位要重新提审；扫码打赏是纯客户端能力，
 * 不涉及任何支付 SDK、不上报任何订单信息，用户扫码后在本机第三方 App 内完成支付。
 *
 * 三条硬约束（对应开发规格 2.3 / 2.4）：
 * 1) 只用 ArkUI 自绘，不引入任何第三方图片/手势库；
 * 2) 不申请 ohos.permission.WRITE_IMAGEVIDEO —— 保存到相册走官方
 *    SaveButton（安全控件）临时授权 + photoAccessHelper.createAsset 路线；
 * 3) 深浅两档主题都必须可读，因此颜色一律取资源（app.color.* / sys.color.*），不硬编码。
 */

/** 打赏方式编号：0 = 支付宝收款码，1 = 微信赞赏码 */
const QR_ALIPAY: number = 0;
const QR_WECHAT: number = 1;

/**
 * 大图预览浮层。
 *
 * 传参刻意只传 kind（number）而不传 Resource：
 * 元服务卡片/弹窗之间传对象类型容易在深拷贝时丢字段，且 @Prop 不支持函数类型；
 * 统一「传编号 → 组件内部查表拿资源」，与工程内 TaskEditDialog 等既有弹窗口径一致。
 */
@CustomDialog
export struct QrPreviewDialog {
  controller?: CustomDialogController;
  /** 0 = 支付宝，1 = 微信 */
  @Prop kind: number = QR_ALIPAY;
  /** 沉浸式全屏下浮层需整块下移避开状态栏（口径同 TaskEditDialog） */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;

  /** 当前缩放倍数（1 ~ 4） */
  @State zoom: number = 1;
  @State offsetX: number = 0;
  @State offsetY: number = 0;
  @State saving: boolean = false;
  @State saved: boolean = false;

  /** 手势起点的基准值：拖动/缩放过程中累加，避免每帧读上一帧结果导致抖动 */
  private baseZoom: number = 1;
  private baseX: number = 0;
  private baseY: number = 0;

  private media(): Resource {
    return this.kind === QR_WECHAT ? $r('app.media.wechat_donation') : $r('app.media.alipay_donation');
  }

  private titleText(): string {
    return this.kind === QR_WECHAT ? '微信赞赏码' : '支付宝收款码';
  }

  private hintText(): string {
    return this.kind === QR_WECHAT ? '打开微信「扫一扫」' : '打开支付宝「扫一扫」';
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private toast(msg: string): void {
    this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2200 });
  }

  private statusInset(): number {
    try {
      return this.getUIContext().px2vp(this.statusBarHeight);
    } catch (e) {
      return 0;
    }
  }

  /**
   * 大图区域高度 = 屏幕高 − 状态栏避让 − 浮层固定占用（标题 40 + 提示 26 + 保存按钮 56 + 上下留白 32 + 间距 24）。
   * 上限 460vp：二维码再大也不会顶出屏幕；下限 240vp：小屏（分屏/悬浮窗）下仍能看清。
   */
  private imageH(): number {
    try {
      const ui = this.getUIContext();
      const screenVp = ui.px2vp(display.getDefaultDisplaySync().height);
      const reserved = this.statusInset() + 40 + 26 + 56 + 32 + 24;
      const h = screenVp - reserved;
      if (h < 240) {
        return 240;
      }
      return h > 460 ? 460 : h;
    } catch (e) {
      return 360;
    }
  }

  private reset(): void {
    this.zoom = 1;
    this.offsetX = 0;
    this.offsetY = 0;
  }

  /**
   * 保存到系统相册。
   *
   * 本方法**不能**被 UI 直接调用：必须先经由 SaveButton 的 onClick 拿到
   * SaveButtonOnClickResult.SUCCESS（即用户已同意临时授权），否则 createAsset
   * 会直接抛 201 / 13900012 权限错误。调用方即下方的安全控件回调。
   */
  private async saveToGallery(): Promise<void> {
    if (this.saving) {
      return;
    }
    this.saving = true;
    try {
      const ctx = this.ctx();
      const helper = photoAccessHelper.getPhotoAccessHelper(ctx);
      // 临时授权期内创建媒体资源（extension 不带点，如 jpg）
      const uri: string = await helper.createAsset(photoAccessHelper.PhotoType.IMAGE, 'jpg');
      const file = await fileIo.open(uri, fileIo.OpenMode.READ_WRITE);
      try {
        // 直接读资源原始字节落盘：不解码、不重编码，二维码清晰度与源图一致
        const bytes: Uint8Array = ctx.resourceManager.getMediaContentSync(this.media().id);
        const buf: ArrayBuffer = bytes.buffer as ArrayBuffer;
        await fileIo.write(file.fd, buf);
      } finally {
        await fileIo.close(file.fd);
      }
      this.saved = true;
      this.toast('已保存到系统相册');
    } catch (e) {
      this.saved = false;
      this.toast(`保存失败：${errMsg(e)}`);
    } finally {
      this.saving = false;
    }
  }

  build() {
    // 外层透明、撑满窗口宽度；真正的卡片内缩 20vp —— customStyle 弹窗直接给根节点
    // 圆角+底色会贴到屏幕左右边缘，视觉上像一条横幅，不像浮层卡片。
    Column() {
      Column({ space: 12 }) {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text(this.titleText())
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('sys.color.font_primary'))
            Text(this.hintText())
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text('✕')
            .fontSize(18)
            .fontColor($r('sys.color.font_secondary'))
            .width(36)
            .height(36)
            .textAlign(TextAlign.Center)
            .onClick(() => this.controller?.close())
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Stack({ alignContent: Alignment.Center }) {
          Image(this.media())
            .width('100%')
            .height(this.imageH())
            .objectFit(ImageFit.Contain)
            .draggable(false)
            .scale({ x: this.zoom, y: this.zoom })
            .translate({ x: this.offsetX, y: this.offsetY })
            // 双指缩放 + 单指拖动（仅在放大后生效）：并行识别，互不抢占
            .gesture(
              GestureGroup(GestureMode.Parallel,
                PinchGesture({ fingers: 2 })
                  .onActionStart(() => {
                    this.baseZoom = this.zoom;
                  })
                  .onActionUpdate((event: GestureEvent) => {
                    let next = this.baseZoom * event.scale;
                    if (next < 1) {
                      next = 1;
                    }
                    if (next > 4) {
                      next = 4;
                    }
                    this.zoom = next;
                    if (next <= 1) {
                      this.offsetX = 0;
                      this.offsetY = 0;
                    }
                  }),
                PanGesture({ fingers: 1 })
                  .onActionStart(() => {
                    this.baseX = this.offsetX;
                    this.baseY = this.offsetY;
                  })
                  .onActionUpdate((event: GestureEvent) => {
                    if (this.zoom <= 1) {
                      return;
                    }
                    this.offsetX = this.baseX + event.offsetX;
                    this.offsetY = this.baseY + event.offsetY;
                  })
              )
            )
        }
        .width('100%')
        .height(this.imageH())
        .borderRadius(12)
        // 二维码是白底黑码，浅色主题下需要一圈浅底把图与卡片分开；深色下该资源自动变为白色半透明
        .backgroundColor(FILL_SOFT)
        .clip(true)

        Row() {
          Text(`双指缩放 ${this.zoom.toFixed(1)}×　·　放大后可单指拖动`)
            .fontSize(11)
            .fontColor($r('sys.color.font_secondary'))
          Blank()
          if (this.zoom > 1) {
            Text('重置')
              .fontSize(12)
              .fontColor(TEXT_BRAND)
              .padding({ left: 10, right: 4, top: 2, bottom: 2 })
              .onClick(() => this.reset())
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        /**
         * 保存到相册。
         *
         * SaveButton 是安全控件：用户首次点击会弹出系统授权框，同意后应用获得临时
         * 媒体库写入权限（API 20+ 有效期 1 分钟），此期间才能调 createAsset。
         * 因此**不要**给这个按钮加 fontColor / backgroundColor 等自定义配色 ——
         * 安全控件对样式有硬约束（字号过小、前景背景色过近、被遮挡等都会让授权直接失败并返回错误码 2）。
         */
        SaveButton({
          icon: SaveIconStyle.FULL_FILLED,
          text: SaveDescription.SAVE_IMAGE,
          buttonType: ButtonType.Capsule
        })
          .fontSize(16)
          .iconSize(20)
          .width('100%')
          .padding({ left: 20, right: 20, top: 10, bottom: 10 })
          .onClick((event: ClickEvent, result: SaveButtonOnClickResult) => {
            if (result === SaveButtonOnClickResult.SUCCESS) {
              this.saveToGallery();
            } else {
              this.toast('未获得相册授权，可再点一次重试');
            }
          })

        if (this.saved) {
          Text('已存到系统相册，可在「图库」里找到这张码')
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .width('100%')
            .textAlign(TextAlign.Center)
        }
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 12, bottom: 20 })
      .borderRadius(24)
      .backgroundColor($r('app.color.dialog_bg'))
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
    // 整块浮层下移，圆角与底色一起落到状态栏下方（口径同 TaskEditDialog）
    .margin({ top: this.statusInset() })
  }
}

/**
 * 「扫码打赏」区块：直接嵌进既有「支持开发」页，不新开一级入口。
 */
@Component
export struct DonationSection {
  private dialog: CustomDialogController | null = null;

  private openPreview(kind: number): void {
    this.dialog = new CustomDialogController({
      builder: QrPreviewDialog({ kind: kind }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      customStyle: true
    });
    this.dialog.open();
  }

  private mediaOf(kind: number): Resource {
    return kind === QR_WECHAT ? $r('app.media.wechat_donation') : $r('app.media.alipay_donation');
  }

  /** 只传编号与文案（不传 Resource / 函数），@Builder 内自己查表取图 */
  @Builder
  thumb(kind: number, label: string, tone: string) {
    Column({ space: 8 }) {
      Image(this.mediaOf(kind))
        // 缩略图：180vp 高、宽度随列宽自适应，Contain 等比不裁切 —— 放大看长按/点击即可
        .width('100%')
        .height(180)
        .objectFit(ImageFit.Contain)
        .draggable(false)
      Text(label)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
      Text('点击放大')
        .fontSize(11)
        .fontColor($r('sys.color.font_secondary'))
    }
    .layoutWeight(1)
    .padding({ left: 10, right: 10, top: 12, bottom: 12 })
    .borderRadius(14)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({ width: 1, color: tone })
    .onClick(() => this.openPreview(kind))
  }

  build() {
    Column({ space: 10 }) {
      Text('也可以扫码打赏')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
      Text('扫码后在你的支付宝 / 微信里完成支付，元服务不读取、不上报任何订单信息。')
        .fontSize(12)
        .fontColor($r('sys.color.font_secondary'))
        .width('100%')

      Row({ space: 10 }) {
        // 边框取两家支付的品牌色（固定值，故意不做深色档降级）：这是第三方品牌识别色，
        // 属于「标识」而非本应用语义色，深浅两档下都保持同一色相才不出戏。
        this.thumb(QR_ALIPAY, '支付宝', '#1677FF')
        this.thumb(QR_WECHAT, '微信', '#07C160')
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      Text('点击图片可放大查看大图；放大后支持双指缩放，并可用「保存」按钮存到系统相册。')
        .fontSize(11)
        .fontColor($r('sys.color.font_tertiary'))
        .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor(FILL_SOFT)
  }
}
