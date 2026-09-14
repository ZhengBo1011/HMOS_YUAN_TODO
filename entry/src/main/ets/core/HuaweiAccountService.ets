import { authentication } from '@kit.AccountKit';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { StoreService } from './StoreService';

/**
 * 华为账号登录（Account Kit）——用于应用内支付（元服务激活 / 打赏）的权益归属。
 *
 * 与完整 App 的差异：元服务不做自建账号体系，华为账号仅作为 IAP 权益的归属标识，
 * 与微软账号互不替代；退出登录只清本机记录。
 */
export class HuaweiAccountService {
  private static openId: string = '';

  /** 触发华为账号登录授权，成功后持久化账号标识 */
  static async login(ctx: common.Context): Promise<void> {
    const provider = new authentication.HuaweiIDProvider();
    const request: authentication.LoginWithHuaweiIDRequest =
      provider.createLoginWithHuaweiIDRequest();
    request.state = util.generateRandomUUID();
    const controller = new authentication.AuthenticationController(ctx);
    const response: authentication.LoginWithHuaweiIDResponse =
      await controller.executeRequest(request);
    const credential = response.data;
    if (credential === undefined || credential.openID === undefined ||
      credential.openID.length === 0) {
      throw new Error('华为账号授权未返回有效身份标识');
    }
    HuaweiAccountService.openId = credential.openID;
    await StoreService.setMeta(ctx, 'hw_open_id', credential.openID);
    await StoreService.setMeta(ctx, 'hw_union_id', credential.unionID ?? '');
  }

  /** 是否已登录华为账号（本地有 openID 记录） */
  static async isLoggedIn(ctx: common.Context): Promise<boolean> {
    if (HuaweiAccountService.openId.length > 0) {
      return true;
    }
    return (await StoreService.getMeta(ctx, 'hw_open_id')).length > 0;
  }

  static async logout(ctx: common.Context): Promise<void> {
    HuaweiAccountService.openId = '';
    await StoreService.setMeta(ctx, 'hw_open_id', '');
    await StoreService.setMeta(ctx, 'hw_union_id', '');
  }

  /** 错误码 → 可操作提示 */
  static errorCodeMessage(code: number): string {
    if (code === 1001502001) {
      return '设备未登录华为账号，请先在系统设置中登录华为账号';
    }
    if (code === 1001502002) {
      return '元服务尚未开通华为账号服务（需在 AGC 控制台开通）';
    }
    if (code === 1001502012) {
      return '已取消华为账号授权';
    }
    if (code === 1001502005) {
      return '网络异常，请检查网络后重试';
    }
    if (code === 1001502014) {
      return '元服务未申请该权限（需在 AGC 开通账号服务并申请 scope）';
    }
    return `华为账号服务异常（${code}），请稍后重试`;
  }
}
