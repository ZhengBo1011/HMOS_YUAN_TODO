import { pasteboard } from '@kit.BasicServicesKit';
import { MsAuthService, DeviceLoginSession, DevicePollResult } from '../core/MsAuthService';
import { errMsg } from '../util/ErrorUtil';
import { BRAND, DANGER, DISABLED_BTN_MODIFIER, FILL_SOFT, TINT_DANGER, TEXT_BRAND, TEXT_DANGER } from './components';

/**
 * 微软账号登录页（设备代码流）。
 *
 * 为什么不是内嵌 Web 授权页：元服务内 Web 组件的**主页面**访问在线 https 网页
 * 受「业务域名白名单」管控，未在 AGC 登记为业务域名的站点会被拦截白屏，
 * 而 `microsoftonline.com` 无法通过域名归属校验。故改为设备代码流：
 * 本页申请设备码 → 拉起系统浏览器完成授权 → 回到本页轮询换令牌。
 *
 * 交互设计取舍（按真机反馈修订）：
 * - **无法自动拉起浏览器（平台硬限制）**：元服务跳转应用遵循平台规则，
 *   「不支持拉起应用市场和浏览器」——startAbility/openLink 拉起系统浏览器会被
 *   平台直接拦截，系统弹「暂无法跳转」（真机实测确认）。故本页不提供「跳转登录」
 *   按钮，改为「复制」登录代码 + 「复制网址」，引导用户手动在浏览器完成授权；
 * - 轮询在应用内持续进行：用户手动完成授权后回到本页，自动检测并换取令牌；
 * - 「复制」写系统剪贴板（`pasteboard` 在元服务 API 集内），失败时降级提示长按复制
 *   （代码文本保留 `copyOption`，不依赖剪贴板能力是否可用）；
 * - 轮询失败与「尚未完成授权」严格区分，后者不报错、只更新提示文案；
 * - 网络错误码 2300998（It is not allowed to access this domain）= 元服务服务器域名
 *   未授权：需在 AGC「元服务域名管理 → 服务器域名」配置 httpRequest 合法域名
 *   （login.microsoftonline.com / graph.microsoft.com），配置约 24 小时后生效。
 *   本页对该错误给出中文修复指引，而不是直接透出英文报错。
 */
@Component
export struct MsDeviceLoginPage {
  pathStack: NavPathStack = new NavPathStack();
  /** 沉浸式全屏下的顶部状态栏避让高度（px），说明见 components.PageTitle */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;
  @StorageLink('loggedIn') loggedIn: boolean = false;
  @State userCode: string = '';
  @State verifyUri: string = '';
  @State statusText: string = '正在获取登录代码…';
  @State errorText: string = '';
  @State busy: boolean = true;
  /** 设备码剩余有效期（秒） */
  @State remainSec: number = 0;
  /** 是否仍在轮询等待用户完成授权 */
  @State polling: boolean = false;
  private deviceCode: string = '';
  private intervalSec: number = 5;
  private pollTimer: number = -1;
  private countdownTimer: number = -1;
  /** 页面销毁后置位，阻断已排队的异步回调继续写状态 */
  private stopped: boolean = false;

  aboutToAppear(): void {
    this.start();
  }

  aboutToDisappear(): void {
    this.stopped = true;
    this.clearTimers();
  }

  private clearTimers(): void {
    if (this.pollTimer >= 0) {
      clearTimeout(this.pollTimer);
      this.pollTimer = -1;
    }
    if (this.countdownTimer >= 0) {
      clearInterval(this.countdownTimer);
      this.countdownTimer = -1;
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

  /** 剩余时间文案 mm:ss */
  private remainText(): string {
    const m = Math.floor(this.remainSec / 60);
    const s = this.remainSec % 60;
    return `${m}:${s < 10 ? '0' : ''}${s}`;
  }

  private async start(): Promise<void> {
    this.busy = true;
    this.errorText = '';
    this.statusText = '正在获取登录代码…';
    try {
      const session: DeviceLoginSession = await MsAuthService.beginDeviceLogin();
      if (this.stopped) {
        return;
      }
      this.deviceCode = session.deviceCode;
      this.userCode = session.userCode;
      this.verifyUri = session.verifyUri;
      this.intervalSec = session.intervalSec > 0 ? session.intervalSec : 5;
      this.remainSec = session.expiresInSec > 0 ? session.expiresInSec : 900;
      this.polling = true;
      this.statusText = '请在浏览器中完成微软账号登录，本页会自动检测结果';
      this.schedulePoll(this.intervalSec * 1000);
      this.startCountdown();
      // 此处**不**自动拉起浏览器：用户需要先看清/复制登录代码，
      // 自动切走会导致回来后代码已变、被迫重来（真机反馈）。
    } catch (e) {
      this.errorText = this.friendlyLoginError(e);
      this.statusText = '';
      this.polling = false;
    } finally {
      this.busy = false;
    }
  }

  /**
   * 2300998 是元服务服务器域名未授权（http 请求被域名管控拦截），
   * 直接透出英文报错用户无法处理；这里转成可执行的中文修复指引。
   */
  private friendlyLoginError(e: Object): string {
    const msg = errMsg(e);
    if (msg.indexOf('2300998') >= 0 || msg.indexOf('not allowed to access this domain') >= 0) {
      return '登录暂不可用：元服务网络域名未授权（2300998）。请到 AGC 控制台 ' +
        '「元服务域名管理 → 服务器域名」的 httpRequest 合法域名中配置 ' +
        'https://login.microsoftonline.com 与 https://graph.microsoft.com，' +
        '配置约 24 小时后生效，再点「重新获取登录代码」重试。';
    }
    return msg;
  }

  /** 复制登录代码到系统剪贴板（pasteboard 在元服务 API 集内） */
  private async copyCode(): Promise<void> {
    if (this.userCode.length === 0) {
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.userCode);
      await pasteboard.getSystemPasteboard().setData(data);
      this.getUIContext().getPromptAction().showToast({ message: '登录代码已复制', duration: 1500 });
    } catch (e) {
      // 剪贴板写入被拒或能力缺失：引导长按复制，不阻断登录流程
      this.getUIContext().getPromptAction().showToast({
        message: `复制失败，可长按代码手动复制（${errMsg(e)}）`,
        duration: 3000
      });
    }
  }

  /**
   * 复制授权网址到系统剪贴板。
   * 元服务不支持拉起系统浏览器（平台跳转规则「不支持拉起浏览器」，
   * startAbility 会被拦截并弹「暂无法跳转」），只能引导用户手动打开浏览器。
   * verification_uri_complete（若有）已内嵌登录代码，打开即授权；否则在
   * microsoft.com/link 页面粘贴已复制的登录代码。
   */
  private async copyVerifyUri(): Promise<void> {
    if (this.verifyUri.length === 0) {
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.verifyUri);
      await pasteboard.getSystemPasteboard().setData(data);
      this.getUIContext().getPromptAction().showToast({ message: '授权网址已复制，请在浏览器中打开', duration: 2500 });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({
        message: `复制失败，可长按网址手动复制（${errMsg(e)}）`,
        duration: 3000
      });
    }
  }

  private schedulePoll(delayMs: number): void {
    if (this.stopped) {
      return;
    }
    this.pollTimer = setTimeout(() => {
      this.pollOnce();
    }, delayMs);
  }

  private async pollOnce(): Promise<void> {
    if (this.stopped || !this.polling || this.deviceCode.length === 0) {
      return;
    }
    try {
      const r: DevicePollResult = await MsAuthService.pollDeviceToken(this.deviceCode);
      if (this.stopped) {
        return;
      }
      if (r.status === 'success') {
        this.polling = false;
        this.clearTimers();
        this.loggedIn = true;
        this.getUIContext().getPromptAction().showToast({ message: '微软账号已登录', duration: 2000 });
        this.pathStack.pop();
        return;
      }
      if (r.status === 'pending') {
        this.statusText = r.message;
        this.schedulePoll(this.intervalSec * 1000);
        return;
      }
      if (r.status === 'slow_down') {
        // 服务端要求放慢轮询：按 OAuth 设备流规范再叠加 5 秒
        this.intervalSec += 5;
        this.statusText = r.message;
        this.schedulePoll(this.intervalSec * 1000);
        return;
      }
      // declined / expired：终止轮询，交由用户重新发起
      this.polling = false;
      this.clearTimers();
      this.errorText = r.message;
      this.statusText = '';
    } catch (e) {
      this.polling = false;
      this.clearTimers();
      this.errorText = this.friendlyLoginError(e);
    }
  }

  private startCountdown(): void {
    this.countdownTimer = setInterval(() => {
      if (this.stopped) {
        return;
      }
      if (this.remainSec > 0) {
        this.remainSec--;
      }
      if (this.remainSec <= 0 && this.polling) {
        this.polling = false;
        this.clearTimers();
        this.statusText = '';
        this.errorText = '登录代码已过期，请重新获取';
      }
    }, 1000);
  }

  /**
   * 授权码展示区：左侧为登录代码，右侧为「复制」「复制网址」两个按钮。
   * 元服务不能拉起浏览器，用户手动打开网址完成授权，避免被切走后回来重新抄代码。
   */
  @Builder
  codeBlock() {
    Row({ space: 12 }) {
      Column({ space: 6 }) {
        Text('登录代码')
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
        Text(this.userCode)
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
          .letterSpacing(2)
          // 剪贴板写入失败时仍可长按复制
          .copyOption(CopyOptions.LocalDevice)
        Text('复制网址后在浏览器打开，按提示粘贴')
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Column({ space: 8 }) {
        Button('复制')
          .fontSize(13)
          .width(88)
          .height(34)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .fontColor($r('sys.color.font_primary'))
          .enabled(this.remainSec > 0)
          .attributeModifier(DISABLED_BTN_MODIFIER)
          .onClick(() => this.copyCode())
        Button('复制网址')
          .fontSize(13)
          .width(96)
          .height(34)
          .backgroundColor(BRAND)
          .fontColor(Color.White)
          .enabled(this.verifyUri.length > 0 && this.remainSec > 0)
          .attributeModifier(DISABLED_BTN_MODIFIER)
          .onClick(() => this.copyVerifyUri())
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 16, bottom: 16 })
    .borderRadius(16)
    .backgroundColor(FILL_SOFT)
    .alignItems(VerticalAlign.Center)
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
          Text('登录微软账号')
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('sys.color.font_primary'))
          Blank()
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: this.topPad(), bottom: 10 })
        .alignItems(VerticalAlign.Center)

        Scroll() {
          Column({ space: 14 }) {
            Text('授权需在浏览器中手动完成：先「复制」登录代码，再「复制网址」，在浏览器打开网址并粘贴登录代码。完成后回到本页，登录状态会自动同步。')
              .fontSize(13)
              .fontColor($r('sys.color.font_secondary'))
              .width('100%')

            if (this.userCode.length > 0) {
              this.codeBlock()
            }

            if (this.verifyUri.length > 0) {
              Column({ space: 4 }) {
                Text('浏览器地址')
                  .fontSize(12)
                  .fontColor($r('sys.color.font_secondary'))
                Text(this.verifyUri)
                  .fontSize(12)
                  .fontColor(TEXT_BRAND)
                  .copyOption(CopyOptions.LocalDevice)
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }

            if (this.statusText.length > 0) {
              Row({ space: 8 }) {
                if (this.polling) {
                  LoadingProgress().width(18).height(18).color(BRAND)
                }
                Text(this.remainSec > 0
                  ? `${this.statusText}（剩余 ${this.remainText()}）`
                  : this.statusText)
                  .fontSize(13)
                  .fontColor($r('sys.color.font_secondary'))
                  .layoutWeight(1)
              }
              .width('100%')
              .padding(12)
              .borderRadius(12)
              .backgroundColor($r('sys.color.comp_background_list_card'))
            }

            if (this.errorText.length > 0) {
              Text(this.errorText)
                .fontSize(12)
                .fontColor(TEXT_DANGER)
                .width('100%')
                .padding(12)
                .borderRadius(12)
                .backgroundColor(TINT_DANGER)
            }

            if (!this.busy && !this.polling) {
              Button('重新获取登录代码')
                .width('100%')
                .height(44)
                .fontSize(15)
                .backgroundColor($r('sys.color.comp_background_tertiary'))
                .fontColor($r('sys.color.font_primary'))
                .onClick(() => this.start())
            }

            Text('元服务不使用内嵌网页登录：授权在系统浏览器内完成，令牌仅保存在本机安全存储中。')
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .width('100%')
              .padding({ top: 4 })
          }
          .width('100%')
          .padding({ left: 20, right: 20, bottom: 40 })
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
