import { BusinessError } from '@kit.BasicServicesKit';

/** Graph 返回 403（未授予 Tasks.ReadWrite）时抛出，UI 层捕获后清除凭证并引导重新登录 */
export class AuthRequiredError extends Error {
  constructor(message: string) {
    super(message);
  }
}

/** 投影所有者交接被拒绝（另一端仍持有日历投影）时抛出 */
export class ProjectionOwnerConflictError extends Error {
  constructor(message: string) {
    super(message);
  }
}

/**
 * 设备缺少交接包所需的加密能力（cryptoFramework 的部分 SystemCapability 缺失）时抛出。
 * 独立成类型是为了让 UI 能与「口令错误 / 载荷被篡改」区分开，
 * 否则用户会收到误导性的「口令不匹配」提示。
 */
export class CryptoUnavailableError extends Error {
  constructor(message: string) {
    super(message);
  }
}

/** 统一把抛出的异常转成可读文案 */
export function errMsg(e: Object): string {
  const be = e as BusinessError;
  if (be && be.message && be.message.length > 0) {
    // HttpError.code 可能为空串，空值不追加
    return be.code ? `${be.message}（code ${be.code}）` : be.message;
  }
  return String(e);
}
