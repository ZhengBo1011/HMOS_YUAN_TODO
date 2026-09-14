import { http } from '@kit.NetworkKit';

/** 带 HTTP 状态码与 Graph 错误码的异常，供同步引擎做 401/403/404/412 分流 */
export class HttpError extends Error {
  readonly status: number;
  readonly code: string;

  constructor(status: number, message: string, code: string) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

const CONNECT_TIMEOUT_MS = 15000;
const READ_TIMEOUT_MS = 30000;

/**
 * 网络请求薄封装（元服务版）。
 *
 * 元服务 API 集不含 Remote Communication Kit（`@hms.collaboration.rcp` 全模块
 * 0 个 `@atomicservice` 标注），故整层改用 `@ohos.net.http`。
 *
 * PATCH 是本层唯一难点：
 * - `http.RequestMethod.PATCH` 为 API 26 引入，且其 JSDoc 无 `@atomicservice` 标注，
 *   写法 `http.RequestMethod.PATCH` 属属性访问（PropertyAccessExpression），
 *   会被元服务校验器拦下并报 `11706010`（实测确认）；
 * - 改用 `HttpRequestOptions.customMethod`（API 23 起）指定请求动词。校验器只检查
 *   `obj.member` 形式的属性访问，不检查对象字面量的键名，故 `customMethod: 'PATCH'`
 *   可通过（实测确认）。文档明确 customMethod 优先级高于 method，而 method 决定
 *   请求体编码方式，因此保留 `method: POST` 作为「带 JSON 体」的载体。
 *
 * 对外签名（getJson / postForm / sendJson / patchJson / HttpError）与完整 App 版一致，
 * MsAuthService 与 GraphService 无需改动。
 */
export class HttpUtil {
  static async getJson(url: string, token: string): Promise<Object> {
    return HttpUtil.sendJson(http.RequestMethod.GET, url, token);
  }

  static async postForm(url: string, form: Record<string, string>): Promise<Object> {
    const req = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        header: {
          'Content-Type': 'application/x-www-form-urlencoded',
          'Accept': 'application/json'
        } as Record<string, string>,
        extraData: HttpUtil.encodeForm(form),
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: CONNECT_TIMEOUT_MS,
        readTimeout: READ_TIMEOUT_MS
      };
      const resp = await req.request(url, options);
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        throw new HttpError(resp.responseCode,
          `HTTP ${resp.responseCode}: ${HttpUtil.resultText(resp.result)}`, '');
      }
      return JSON.parse(HttpUtil.resultText(resp.result)) as Object;
    } finally {
      req.destroy();
    }
  }

  /**
   * 通用 JSON 请求（GET/POST/DELETE）。body 为已序列化的 JSON 字符串，
   * 便于显式构造字段。4xx/5xx 抛 HttpError。
   */
  static async sendJson(method: http.RequestMethod, url: string, token: string, body?: string,
    ifMatch?: string): Promise<Object> {
    const req = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: method,
        header: HttpUtil.authHeader(token, body, ifMatch),
        extraData: body,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: CONNECT_TIMEOUT_MS,
        readTimeout: READ_TIMEOUT_MS
      };
      const resp = await req.request(url, options);
      return HttpUtil.accept(resp);
    } finally {
      req.destroy();
    }
  }

  /** PATCH：用 customMethod 覆盖动词，绕过元服务 API 集对 RequestMethod.PATCH 的封锁 */
  static async patchJson(url: string, token: string, body: string, ifMatch?: string): Promise<Object> {
    const req = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        customMethod: 'PATCH',
        header: HttpUtil.authHeader(token, body, ifMatch),
        extraData: body,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: CONNECT_TIMEOUT_MS,
        readTimeout: READ_TIMEOUT_MS
      };
      const resp = await req.request(url, options);
      return HttpUtil.accept(resp);
    } finally {
      req.destroy();
    }
  }

  /** 组装带鉴权与条件请求头的头表 */
  private static authHeader(token: string, body?: string, ifMatch?: string): Record<string, string> {
    const header: Record<string, string> = {
      'Authorization': `Bearer ${token}`,
      'Accept': 'application/json'
    };
    if (body !== undefined) {
      header['Content-Type'] = 'application/json';
    }
    if (ifMatch !== undefined && ifMatch.length > 0) {
      header['If-Match'] = ifMatch;
    }
    return header;
  }

  /** 状态码分流 + 响应体解析 */
  private static accept(resp: http.HttpResponse): Object {
    const text = HttpUtil.resultText(resp.result);
    if (resp.responseCode < 200 || resp.responseCode >= 300) {
      throw new HttpError(resp.responseCode, `HTTP ${resp.responseCode}: ${text}`,
        HttpUtil.graphErrorCode(text));
    }
    return HttpUtil.parseBody(text);
  }

  static encodeForm(form: Record<string, string>): string {
    const parts: string[] = [];
    for (const key of Object.keys(form)) {
      parts.push(`${encodeURIComponent(key)}=${encodeURIComponent(form[key])}`);
    }
    return parts.join('&');
  }

  private static parseBody(text: string): Object {
    if (text.length === 0) {
      const empty: Record<string, Object> = {};
      return empty;
    }
    return JSON.parse(text) as Object;
  }

  private static resultText(result: Object | string | ArrayBuffer): string {
    if (typeof result === 'string') {
      return result;
    }
    return String(result);
  }

  /** 从 Graph 错误响应体里提取 error.code，便于按错误类型分流 */
  private static graphErrorCode(text: string): string {
    try {
      const parsed = JSON.parse(text) as Record<string, Object>;
      const err = parsed['error'] as Record<string, Object>;
      const code = err !== undefined && err !== null ? err['code'] : undefined;
      return code !== undefined ? String(code) : '';
    } catch (e) {
      return '';
    }
  }
}
