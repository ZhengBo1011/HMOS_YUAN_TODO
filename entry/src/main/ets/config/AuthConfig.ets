/**
 * Microsoft OAuth / Microsoft Graph 配置（元服务入口）。
 *
 * ⚠️ 元服务为什么放弃「内嵌 Web 授权页 + 自定义回调」：
 * 元服务内 Web 组件的**主页面**访问在线 https 网页时受「业务域名白名单」管控，
 * 未在 AGC 配置为业务域名的站点会被直接拦截并白屏；而配置业务域名要求把 AGC
 * 生成的校验文件放到该域名根目录下并验证通过 —— `microsoftonline.com` 属于微软，
 * 无法满足这一条件。因此内嵌 Web 打开微软授权页在元服务中不可行，
 * 改用 OAuth 2.0 **设备代码流（Device Authorization Grant）**：
 * 原生网络请求申请设备码 → 用户手动在系统浏览器完成授权 → 轮询换取令牌
 * （元服务不支持自动拉起浏览器，平台跳转规则「不支持拉起浏览器」，详见 MsDeviceLoginPage）。
 * 设备代码流不需要 redirect_uri，也不依赖 Web 组件，且原生网络请求走域名黑名单管控
 * （只拦运营侧统一黑名单，不拦第三方 API 域名），可正常访问微软端点。
 *
 * 与完整 App 的差异（转化方案 3.3 / 风险表「Microsoft OAuth 需要重新授权」）：
 * - 两个入口各自在 Asset Store 中保存 refresh_token，互不共享，也不通过交接包传递；
 * - 元服务不注册任何自定义 scheme，`hmostodo://auth` 由完整 App 独占，
 *   从根本上避免同设备双端共装时的 scheme 抢占。
 *
 * 使用前必须完成 Azure 应用注册：
 * 1. portal.azure.com → Microsoft Entra ID → 应用注册（可复用完整 App 的应用注册）
 * 2. 受众选「任何组织目录中的账户和个人 Microsoft 账户」
 * 3. 身份验证 → 允许公共客户端流 = 是（设备代码流与 PKCE 都要求）
 * 4. 把「应用程序(客户端) ID」填到下方 MS_CLIENT_ID
 */
export class AuthConfig {
  /** Azure「应用程序(客户端) ID」（与完整 App 同一应用注册） */
  static readonly MS_CLIENT_ID: string = 'f709db31-519d-4368-88b2-ca29832dcc9c';
  /**
   * 设备代码流的登录入口（用系统浏览器打开）。
   * 运行时优先取 devicecode 响应里的 `verification_uri_complete`（自带 otc 参数，
   * 用户无需手输代码），该常量仅作兜底。
   */
  static readonly DEVICE_LOGIN_URI: string = 'https://microsoft.com/devicelogin';
  /**
   * 完整 App 使用的内嵌 Web 回调地址，**元服务不再使用**。
   * 保留仅为文档可追溯：同设备双端共装时该 scheme 由完整 App 独占，元服务不注册。
   */
  static readonly REDIRECT_URI: string = 'hmostodo://auth';
  /** 双向同步需要读写权限；offline_access 是取得 refresh_token 的必要条件 */
  static readonly SCOPES: string = 'Tasks.ReadWrite offline_access User.Read';
  /** 个人微软账户租户端点 */
  static readonly AUTHORIZE_URL: string = 'https://login.microsoftonline.com/consumers/oauth2/v2.0/authorize';
  static readonly TOKEN_URL: string = 'https://login.microsoftonline.com/consumers/oauth2/v2.0/token';
  /** 设备代码流：申请设备码的端点 */
  static readonly DEVICE_CODE_URL: string = 'https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode';
  static readonly GRAPH_BASE: string = 'https://graph.microsoft.com/v1.0';

  static get isConfigured(): boolean {
    return AuthConfig.MS_CLIENT_ID.length > 0 && !AuthConfig.MS_CLIENT_ID.startsWith('YOUR_');
  }
}
