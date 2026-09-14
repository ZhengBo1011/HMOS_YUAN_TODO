import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { iap } from '@kit.IAPKit';
import { StoreService } from './StoreService';

/** 收银台前置展示用的商品信息 */
export interface ProductInfo {
  productId: string;
  title: string;
  /** 展示价格（AGC 配置，如 ¥10.00） */
  price: string;
}

/** 权益状态（激活与打赏分别记账，互不替代） */
export interface EntitlementState {
  /** 元服务是否已激活（一次性买断；V1.0.0 起买断在 2.0 上线后才启用） */
  activated: boolean;
  activatedAt: number;
  /** 激活订单号（本地留痕，用于客服核对） */
  orderId: string;
  /** 打赏次数（仅支持记录，不解锁任何功能） */
  supportCount: number;
  supportLastAt: number;
}

/**
 * 权益内核（共享内核 `entitlement-core` 的元服务侧）。
 *
 * 商品定义（转化方案 5.1，两个 SKU 严格分离）：
 * - `atomic_activation_lifetime` 一次性非消耗型买断 → 元服务激活与长期使用资格。
 *   **定价（V1.0.0 口径）**：原价 5 元、首发价 3 元，**2.0 大版本上线后启用**；
 *   1.0 大版本持续免费，因此 1.0 的界面不提供购买入口（仅保留「恢复购买」
 *   给早期按 10 元买过的用户）。价格在 AGC 后台配置，改价不需要动本文件。
 * - `support_developer_3/8/10/15/20` 可选打赏消耗型商品 → 仅展示感谢，不增加功能；
 * - 自定义金额不能由 IAP 按输入金额直接下单，必须在 AGC 为每个金额配置独立 SKU；
 *   当前界面会收集自定义金额并明确提示待配置，不伪造或绕过平台支付。
 * 商品分别建 SKU、分别记账、分别展示购买结果；禁止把打赏写成权益商品。
 *
 * 合规：应用内数字商品必须走 IAP Kit，不接三方支付。
 * 激活状态以平台购买记录为准（恢复购买会重新校验），本地 meta 仅作展示与离线兜底。
 */
export class EntitlementService {
  /** AGC 商品管理中配置的一次性非消耗型买断商品 ID（价格 5 元 / 首发 3 元，在 AGC 设置） */
  static readonly SKU_ACTIVATION: string = 'atomic_activation_lifetime';
  /** AGC 消耗型打赏商品 ID：每个固定档位必须单独建 SKU。 */
  static readonly SKU_SUPPORT_3: string = 'support_developer_3';
  static readonly SKU_SUPPORT_8: string = 'support_developer_8';
  static readonly SKU_SUPPORT_10: string = 'support_developer_10';
  static readonly SKU_SUPPORT_15: string = 'support_developer_15';
  static readonly SKU_SUPPORT_20: string = 'support_developer_20';
  /** 旧 6 元 SKU 仅用于兼容历史未完成订单，不再作为页面档位展示。 */
  static readonly SKU_SUPPORT_LEGACY: string = 'support_developer_6';
  static readonly SUPPORT_SKUS: string[] = [
    EntitlementService.SKU_SUPPORT_3,
    EntitlementService.SKU_SUPPORT_8,
    EntitlementService.SKU_SUPPORT_10,
    EntitlementService.SKU_SUPPORT_15,
    EntitlementService.SKU_SUPPORT_20
  ];

  private static readonly META_ACTIVATED = 'atomic_activated';
  private static readonly META_ACTIVATED_AT = 'atomic_activated_at';
  private static readonly META_ORDER_ID = 'atomic_order_id';
  private static readonly META_SUPPORT_COUNT = 'support_count';
  private static readonly META_SUPPORT_LAST = 'support_last_at';

  /* ---------------- 本地状态 ---------------- */

  static async state(ctx: common.Context): Promise<EntitlementState> {
    const activated = (await StoreService.getMeta(ctx, EntitlementService.META_ACTIVATED)) === '1';
    const at = Number(await StoreService.getMeta(ctx, EntitlementService.META_ACTIVATED_AT));
    const count = Number(await StoreService.getMeta(ctx, EntitlementService.META_SUPPORT_COUNT));
    const last = Number(await StoreService.getMeta(ctx, EntitlementService.META_SUPPORT_LAST));
    const state: EntitlementState = {
      activated: activated,
      activatedAt: Number.isNaN(at) ? 0 : at,
      orderId: await StoreService.getMeta(ctx, EntitlementService.META_ORDER_ID),
      supportCount: Number.isNaN(count) ? 0 : count,
      supportLastAt: Number.isNaN(last) ? 0 : last
    };
    return state;
  }

  private static async markActivated(ctx: common.Context, orderId: string): Promise<void> {
    await StoreService.setMeta(ctx, EntitlementService.META_ACTIVATED, '1');
    await StoreService.setMeta(ctx, EntitlementService.META_ACTIVATED_AT, String(Date.now()));
    await StoreService.setMeta(ctx, EntitlementService.META_ORDER_ID, orderId);
    await StoreService.addLog(ctx, 'info', `元服务已激活（订单 ${orderId.length > 0 ? orderId : '平台未返回'}）`);
  }

  private static async clearActivated(ctx: common.Context): Promise<void> {
    await StoreService.setMeta(ctx, EntitlementService.META_ACTIVATED, '0');
    await StoreService.setMeta(ctx, EntitlementService.META_ACTIVATED_AT, '0');
    await StoreService.setMeta(ctx, EntitlementService.META_ORDER_ID, '');
  }

  private static async countSupport(ctx: common.Context): Promise<void> {
    const cur = await EntitlementService.state(ctx);
    await StoreService.setMeta(ctx, EntitlementService.META_SUPPORT_COUNT, String(cur.supportCount + 1));
    await StoreService.setMeta(ctx, EntitlementService.META_SUPPORT_LAST, String(Date.now()));
  }

  /* ---------------- 商品查询 ---------------- */

  /** 查询激活商品；null=环境不可用或商品未配置（页面降级为「即将开通」） */
  static async queryActivationProduct(ctx: common.UIAbilityContext): Promise<ProductInfo | null> {
    return EntitlementService.queryProduct(ctx, EntitlementService.SKU_ACTIVATION,
      iap.ProductType.NONCONSUMABLE);
  }

  /** 查询所有已在 AGC 配置的固定打赏档位；未配置的 SKU 会被平台过滤。 */
  static async querySupportProducts(ctx: common.UIAbilityContext): Promise<ProductInfo[]> {
    return EntitlementService.queryProducts(ctx, EntitlementService.SUPPORT_SKUS,
      iap.ProductType.CONSUMABLE);
  }

  /** 兼容旧调用方：返回第一个已配置的支持开发商品。 */
  static async querySupportProduct(ctx: common.UIAbilityContext): Promise<ProductInfo | null> {
    const products = await EntitlementService.querySupportProducts(ctx);
    return products.length > 0 ? products[0] : null;
  }

  private static async queryProducts(ctx: common.UIAbilityContext, skus: string[],
    type: iap.ProductType): Promise<ProductInfo[]> {
    try {
      await iap.queryEnvironmentStatus(ctx);
      const products: Array<iap.Product> = await iap.queryProducts(ctx, {
        productType: type,
        productIds: skus
      });
      const result: ProductInfo[] = [];
      for (const p of products) {
        result.push({
          productId: p.id,
          title: p.name,
          // 元服务只允许读 localPrice（price 已废弃且不在元服务 API 集内）
          price: p.localPrice !== undefined ? p.localPrice : ''
        });
      }
      return result;
    } catch (e) {
      return [];
    }
  }

  private static async queryProduct(ctx: common.UIAbilityContext, sku: string,
    type: iap.ProductType): Promise<ProductInfo | null> {
    const products = await EntitlementService.queryProducts(ctx, [sku], type);
    return products.length > 0 ? products[0] : null;
  }

  /* ---------------- 购买 ---------------- */

  /**
   * 购买元服务激活（一次性非消耗型）。
   * 成功：finishPurchase + 本地记账；用户取消：返回 false；其他失败：抛 Error。
   */
  static async purchaseActivation(ctx: common.UIAbilityContext): Promise<boolean> {
    await iap.queryEnvironmentStatus(ctx);
    let result: iap.CreatePurchaseResult;
    try {
      result = await iap.createPurchase(ctx, {
        productId: EntitlementService.SKU_ACTIVATION,
        productType: iap.ProductType.NONCONSUMABLE
      });
    } catch (e) {
      const err = e as BusinessError;
      if (err.code === iap.IAPErrorCode.USER_CANCELED) {
        return false;
      }
      if (err.code === iap.IAPErrorCode.PURCHASE_FINISHED) {
        // 已购买但未确认：按已激活处理，补单路径会在下轮清账
        await EntitlementService.markActivated(ctx, '');
        return true;
      }
      throw new Error(EntitlementService.errorMessage(err.code));
    }
    const orderId = EntitlementService.orderIdOf(result.purchaseData);
    await EntitlementService.finishPurchase(ctx, result.purchaseData, iap.ProductType.NONCONSUMABLE);
    await EntitlementService.markActivated(ctx, orderId);
    return true;
  }

  /**
   * 打赏开发者（固定档位消耗型商品）。
   * IAP 不接受任意金额字段，必须传入已在 AGC 配置的具体 SKU。
   */
  static async purchaseSupport(ctx: common.UIAbilityContext, productId: string): Promise<boolean> {
    if (!EntitlementService.SUPPORT_SKUS.includes(productId)) {
      throw new Error('该支持档位尚未配置，请选择其他档位');
    }
    await iap.queryEnvironmentStatus(ctx);
    let result: iap.CreatePurchaseResult;
    try {
      result = await iap.createPurchase(ctx, {
        productId: productId,
        productType: iap.ProductType.CONSUMABLE
      });
    } catch (e) {
      const err = e as BusinessError;
      if (err.code === iap.IAPErrorCode.USER_CANCELED) {
        return false;
      }
      if (err.code === iap.IAPErrorCode.PURCHASE_FINISHED) {
        await EntitlementService.countSupport(ctx);
        return true;
      }
      throw new Error(EntitlementService.errorMessage(err.code));
    }
    await EntitlementService.finishPurchase(ctx, result.purchaseData, iap.ProductType.CONSUMABLE);
    await EntitlementService.countSupport(ctx);
    return true;
  }

  /**
   * 恢复购买（非消耗型权益）：查询平台已完成订单，命中激活商品则置为已激活。
   * 用于换机/重装后恢复元服务激活资格。
   */
  static async restoreActivation(ctx: common.UIAbilityContext): Promise<boolean> {
    try {
      await iap.queryEnvironmentStatus(ctx);
      const r: iap.QueryPurchaseResult = await iap.queryPurchases(ctx, {
        productType: iap.ProductType.NONCONSUMABLE,
        queryType: iap.PurchaseQueryType.ALL
      });
      if (r.purchaseDataList === undefined || r.purchaseDataList.length === 0) {
        await EntitlementService.clearActivated(ctx);
        return false;
      }
      let found = false;
      for (const data of r.purchaseDataList) {
        const obj = JSON.parse(data) as Record<string, Object>;
        const productId = obj['productId'] !== undefined ? String(obj['productId']) : '';
        const orderId = obj['purchaseOrderId'] !== undefined ? String(obj['purchaseOrderId']) : '';
        if (productId === EntitlementService.SKU_ACTIVATION) {
          found = true;
          await EntitlementService.markActivated(ctx, orderId);
        }
      }
      if (!found) {
        await EntitlementService.clearActivated(ctx);
      }
      return found;
    } catch (e) {
      throw new Error(EntitlementService.errorMessage((e as BusinessError).code));
    }
  }

  /** 补单：把已购买但未确认的订单 finishPurchase（页面打开时静默执行） */
  static async settlePending(ctx: common.UIAbilityContext): Promise<void> {
    await EntitlementService.settleType(ctx, iap.ProductType.NONCONSUMABLE);
    await EntitlementService.settleType(ctx, iap.ProductType.CONSUMABLE);
  }

  private static async settleType(ctx: common.UIAbilityContext, type: iap.ProductType): Promise<void> {
    try {
      const r: iap.QueryPurchaseResult = await iap.queryPurchases(ctx, {
        productType: type,
        queryType: iap.PurchaseQueryType.UNFINISHED
      });
      if (r.purchaseDataList === undefined) {
        return;
      }
      for (const data of r.purchaseDataList) {
        await EntitlementService.finishPurchase(ctx, data, type);
      }
    } catch (e) {
      // 补单失败静默（下次再试）
    }
  }

  private static async finishPurchase(ctx: common.UIAbilityContext, purchaseData: string,
    type: iap.ProductType): Promise<void> {
    const obj = JSON.parse(purchaseData) as Record<string, Object>;
    const token = obj['purchaseToken'] !== undefined ? String(obj['purchaseToken']) : '';
    const orderId = obj['purchaseOrderId'] !== undefined ? String(obj['purchaseOrderId']) : '';
    if (token.length === 0 || orderId.length === 0) {
      return;
    }
    await iap.finishPurchase(ctx, {
      productType: type,
      purchaseToken: token,
      purchaseOrderId: orderId
    });
  }

  private static orderIdOf(purchaseData: string): string {
    try {
      const obj = JSON.parse(purchaseData) as Record<string, Object>;
      return obj['purchaseOrderId'] !== undefined ? String(obj['purchaseOrderId']) : '';
    } catch (e) {
      return '';
    }
  }

  /** 错误码 → 用户可读文案 */
  static errorMessage(code: number): string {
    if (code === iap.IAPErrorCode.NETWORK_ERROR) {
      return '网络不给力，稍后再试试';
    }
    if (code === iap.IAPErrorCode.ACCOUNT_NOT_LOGGED_IN) {
      return '请先登录华为账号';
    }
    if (code === iap.IAPErrorCode.APP_NOT_AUTHORIZED || code === iap.IAPErrorCode.SYSTEM_ERROR) {
      return '支付功能即将开通，敬请期待';
    }
    if (code === iap.IAPErrorCode.PRODUCT_TERRITORY_NOT_SUPPORTED
      || code === iap.IAPErrorCode.ACCOUNT_TERRITORY_NOT_SUPPORTED) {
      return '当前地区暂不支持应用内支付';
    }
    return `支付未完成（${code}），请稍后再试`;
  }
}
