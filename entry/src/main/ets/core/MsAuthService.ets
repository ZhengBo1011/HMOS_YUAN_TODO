import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { AuthConfig } from '../config/AuthConfig';
import { HttpUtil, HttpError } from '../util/HttpUtil';
import { AuthRequiredError } from '../util/ErrorUtil';

/** 元服务独立的 Asset 别名：与完整 App 的 refresh_token 物理隔离（转化方案 3.1 独立运行时与数据沙箱） */
const ASSET_ALIAS = 'hmostodo_atomic_ms_refresh_token';

/** 设备代码流会话（由 devicecode 端点返回） */
export interface DeviceLoginSession {
  /** 轮询用的设备码，只在本机内存中流转 */
  deviceCode: string;
  /** 展示给用户、必要时手动输入的短代码（形如 ABCD-EFGH） */
  userCode: string;
  /** 直接打开即可完成授权的地址：优先 verification_uri_complete（自带 otc 参数，免手输） */
  verifyUri: string;
  /** 设备码有效期（秒），用于界面倒计时 */
  expiresInSec: number;
  /** 服务端要求的最小轮询间隔（秒） */
  intervalSec: number;
}

/** 一次轮询的结果 */
export interface DevicePollResult {
  /** 'success' | 'pending' | 'slow_down' | 'declined' | 'expired' */
  status: string;
  /** 面向用户的提示文案 */
  message: string;
  /** 仅 status='success' 时有意义：微软账号显示名 */
  displayName: string;
}

/**
 * 微软 OAuth（**设备代码流**，公共客户端）。
 *
 * 为什么不用「内嵌 Web + PKCE 回调」（完整 App 的做法）：
 * 元服务内 Web 组件的**主页面**访问在线 https 网页受「业务域名白名单」管控，
 * 未在 AGC 配置业务域名的站点会被拦截白屏；而配置业务域名要求把 AGC 校验文件
 * 放到该域名根目录，`microsoftonline.com` 属微软，无法满足。详见 AuthConfig 头注释。
 *
 * 设备代码流的三个好处：
 * - 不依赖 Web 组件，也不依赖自定义 scheme 回调，绕开元服务域名管控；
 * - 不需要 redirect_uri，Azure 侧无需为元服务登记任何回调地址；
 * - 授权在系统浏览器内手动完成（不受元服务管控），令牌交换仍走本进程的原生网络请求。
 *
 * refresh_token 存入 Asset Store Kit，access_token 进程内缓存、到期自动刷新
 * （会轮换 refresh_token）。两个入口各自保存会话，交接包不携带 refresh_token。
 */
export class MsAuthService {
  private static accessToken: string = '';
  private static tokenExpireAt: number = 0;

  static get loginConfigured(): boolean {
    return AuthConfig.isConfigured;
  }

  static async hasRefreshToken(): Promise<boolean> {
    return await MsAuthService.loadRefreshToken() !== null;
  }

  /**
   * 申请设备码。返回后应把 userCode 与 verifyUri 展示给用户，
   * 引导其**手动**在系统浏览器中完成授权（元服务不支持自动拉起浏览器，
   * 平台跳转规则「不支持拉起浏览器」，startAbility 会被拦截弹「暂无法跳转」）。
   * 该请求走原生网络（@ohos.net.http），不受元服务 Web 组件的业务域名白名单管控。
   */
  static async beginDeviceLogin(): Promise<DeviceLoginSession> {
    if (!AuthConfig.isConfigured) {
      throw new Error('尚未配置 Azure client_id，请先在 ets/config/AuthConfig.ets 中填写');
    }
    const form: Record<string, string> = {
      'client_id': AuthConfig.MS_CLIENT_ID,
      'scope': AuthConfig.SCOPES
    };
    const data = await HttpUtil.postForm(AuthConfig.DEVICE_CODE_URL, form) as Record<string, Object>;
    const deviceCode = data['device_code'];
    const userCode = data['user_code'];
    if (deviceCode === undefined || userCode === undefined) {
      throw new Error(MsAuthService.tokenErrorText(data));
    }
    // verification_uri_complete 已内嵌 otc 参数，用户打开后无需再手输代码；
    // 个别租户不返回该字段，退回到纯 verification_uri 与常量兜底。
    const complete = data['verification_uri_complete'];
    const plain = data['verification_uri'];
    let verifyUri = AuthConfig.DEVICE_LOGIN_URI;
    if (complete !== undefined && String(complete).length > 0) {
      verifyUri = String(complete);
    } else if (plain !== undefined && String(plain).length > 0) {
      verifyUri = String(plain);
    }
    const session: DeviceLoginSession = {
      deviceCode: String(deviceCode),
      userCode: String(userCode),
      verifyUri: verifyUri,
      expiresInSec: data['expires_in'] !== undefined ? Number(data['expires_in']) : 900,
      intervalSec: data['interval'] !== undefined ? Number(data['interval']) : 5
    };
    return session;
  }

  /**
   * 轮询一次令牌端点。
   *
   * 用户尚未在浏览器完成授权时，令牌端点返回 HTTP 400 + `error=authorization_pending`。
   * 这类「中间态」必须与真正的失败区分开：调用方据 status 继续按 intervalSec 轮询，
   * 而不是弹「登录失败」把用户吓一跳。
   */
  static async pollDeviceToken(deviceCode: string): Promise<DevicePollResult> {
    const form: Record<string, string> = {
      'client_id': AuthConfig.MS_CLIENT_ID,
      'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
      'device_code': deviceCode
    };
    let data: Record<string, Object>;
    try {
      data = await HttpUtil.postForm(AuthConfig.TOKEN_URL, form) as Record<string, Object>;
    } catch (e) {
      // 400 响应体里带 error 字段，按错误码分流；只有未知错误才向上抛
      const text = e instanceof HttpError ? e.message : '';
      const classified = MsAuthService.classifyDeviceError(text);
      if (classified !== null) {
        return classified;
      }
      throw e as Error;
    }
    const access = data['access_token'];
    if (access === undefined) {
      const classified = MsAuthService.classifyDeviceError(
        data['error'] !== undefined ? String(data['error']) : '');
      if (classified !== null) {
        return classified;
      }
      throw new Error(MsAuthService.tokenErrorText(data));
    }
    MsAuthService.cacheToken(String(access),
      data['expires_in'] !== undefined ? Number(data['expires_in']) : 3600);
    const refresh = data['refresh_token'];
    if (refresh !== undefined) {
      await MsAuthService.saveRefreshToken(String(refresh));
    }
    const name = await MsAuthService.fetchDisplayName(String(access));
    const ok: DevicePollResult = { status: 'success', message: '微软账号已登录', displayName: name };
    return ok;
  }

  /** 把设备代码流的中间态错误码翻译成轮询结果；返回 null 表示不是已知的中间态 */
  private static classifyDeviceError(text: string): DevicePollResult | null {
    if (text.indexOf('authorization_pending') >= 0) {
      const r: DevicePollResult = {
        status: 'pending', message: '等待你在浏览器中完成授权…', displayName: ''
      };
      return r;
    }
    if (text.indexOf('slow_down') >= 0) {
      // 轮询过快，服务端要求放慢；文案对用户保持一致，间隔由调用方调整
      const r: DevicePollResult = {
        status: 'slow_down', message: '等待你在浏览器中完成授权…', displayName: ''
      };
      return r;
    }
    if (text.indexOf('authorization_declined') >= 0) {
      const r: DevicePollResult = {
        status: 'declined', message: '你取消了授权，请重新发起登录', displayName: ''
      };
      return r;
    }
    if (text.indexOf('expired_token') >= 0 || text.indexOf('bad_verification_code') >= 0) {
      const r: DevicePollResult = {
        status: 'expired', message: '登录代码已过期，请返回后重新发起登录', displayName: ''
      };
      return r;
    }
    return null;
  }

  /** 取有效 access_token；过期则用 refresh_token 刷新（refresh_token 会轮换） */
  static async ensureValidToken(): Promise<string> {
    if (MsAuthService.accessToken.length > 0 && Date.now() < MsAuthService.tokenExpireAt) {
      return MsAuthService.accessToken;
    }
    const stored = await MsAuthService.loadRefreshToken();
    if (stored === null) {
      throw new Error('尚未登录微软账号');
    }
    const form: Record<string, string> = {
      'client_id': AuthConfig.MS_CLIENT_ID,
      'grant_type': 'refresh_token',
      'refresh_token': stored,
      'scope': AuthConfig.SCOPES
    };
    let data: Record<string, Object>;
    try {
      data = await HttpUtil.postForm(AuthConfig.TOKEN_URL, form) as Record<string, Object>;
    } catch (e) {
      // 令牌端点对 invalid_grant 返回 HTTP 400（如 scope 升级后旧令牌无法静默续期）
      if (MsAuthService.isInvalidGrant(e)) {
        await MsAuthService.logout();
        throw new AuthRequiredError('登录已失效，请重新登录微软账号完成授权');
      }
      throw e as Error;
    }
    const access = data['access_token'];
    if (access === undefined) {
      MsAuthService.accessToken = '';
      if (data['error'] !== undefined && String(data['error']) === 'invalid_grant') {
        await MsAuthService.logout();
        throw new AuthRequiredError('登录已失效，请重新登录微软账号完成授权');
      }
      throw new Error(MsAuthService.tokenErrorText(data));
    }
    MsAuthService.cacheToken(String(access),
      data['expires_in'] !== undefined ? Number(data['expires_in']) : 3600);
    const rotated = data['refresh_token'];
    if (rotated !== undefined) {
      await MsAuthService.saveRefreshToken(String(rotated));
    }
    return MsAuthService.accessToken;
  }

  /** 忽略进程内缓存强制刷新（Graph 401 重试用） */
  static async forceRefresh(): Promise<string> {
    MsAuthService.accessToken = '';
    MsAuthService.tokenExpireAt = 0;
    return MsAuthService.ensureValidToken();
  }

  static async logout(): Promise<void> {
    try {
      const attr: asset.AssetMap = new Map();
      attr.set(asset.Tag.ALIAS, new util.TextEncoder().encodeInto(ASSET_ALIAS));
      await asset.remove(attr);
    } catch (e) {
      // 记录不存在时忽略
    }
    MsAuthService.accessToken = '';
    MsAuthService.tokenExpireAt = 0;
  }

  private static cacheToken(token: string, expiresInSec: number): void {
    MsAuthService.accessToken = token;
    MsAuthService.tokenExpireAt = Date.now() + Math.max(60, expiresInSec - 300) * 1000;
  }

  /** 令牌端点把错误放在 400 响应体里（如 invalid_grant），这里统一识别 */
  private static isInvalidGrant(e: Object): boolean {
    return e instanceof HttpError && e.message.includes('invalid_grant');
  }

  private static tokenErrorText(data: Record<string, Object>): string {
    const error = data['error'];
    const desc = data['error_description'];
    if (error !== undefined) {
      return `微软授权失败：${String(desc ?? error)}`;
    }
    return '微软授权失败：响应中没有 access_token';
  }

  private static async fetchDisplayName(token: string): Promise<string> {
    try {
      const me = await HttpUtil.getJson(
        `${AuthConfig.GRAPH_BASE}/me?$select=displayName,userPrincipalName`, token) as Record<string, Object>;
      const name = me['displayName'];
      if (name !== undefined && String(name).length > 0) {
        return String(name);
      }
      const upn = me['userPrincipalName'];
      return upn !== undefined ? String(upn) : '微软账号';
    } catch (e) {
      return '微软账号';
    }
  }

  private static async saveRefreshToken(token: string): Promise<void> {
    const attr: asset.AssetMap = new Map();
    attr.set(asset.Tag.SECRET, new util.TextEncoder().encodeInto(token));
    attr.set(asset.Tag.ALIAS, new util.TextEncoder().encodeInto(ASSET_ALIAS));
    try {
      await asset.remove(attr);
    } catch (e) {
      // 首次保存时不存在，忽略
    }
    await asset.add(attr);
  }

  /**
   * 资产查询加 1500ms 超时。
   *
   * 触发场景（已实测）：
   * 设备未登录华为账号时，AssetStoreKit.query 在某些 HarmonyOS 版本上
   * 不会立即抛错，而是阻塞等待平台的华为账号登录弹窗；如果用户长时间不处理，
   * 元服务的启动门闸 `bootReady` 一直为 false → 整个根页只看到一个空白 Column，
   * 用户看到的就是一张全黑页（甚至会被误判为「华为账号登录预留页面」）。
   *
   * 超时后返回空数组，等同于「查无 token」，外层 bootstrap 据此把
   * loggedIn 置 false 并放行 LoginView 渲染。
   */
  private static async loadRefreshToken(): Promise<string | null> {
    try {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, new util.TextEncoder().encodeInto(ASSET_ALIAS));
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const queryPromise = asset.query(query);
      const timeoutPromise: Promise<asset.AssetMap[]> = new Promise((resolve) => {
        setTimeout(() => resolve([]), 1500);
      });
      const results = await Promise.race([queryPromise, timeoutPromise]);
      for (const item of results) {
        const secret = item.get(asset.Tag.SECRET);
        if (secret !== undefined) {
          return util.TextDecoder.create('utf-8').decodeToString(secret as Uint8Array);
        }
      }
      return null;
    } catch (e) {
      return null;
    }
  }
}
