import { util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';

/**
 * 加密交接包（V1）所用的密码学工具：PBKDF2 派生密钥 + AES-256-GCM 认证加密。
 *
 * 设计口径（对应转化方案 3.4 本地状态迁移 / P1.3 交接包 schema）：
 * - 口令由用户自持，密钥用 PBKDF2-SHA256（随机盐、迭代 20000）现场派生，不落盘；
 * - 载荷用 AES-256-GCM 加密，GCM 认证标签即「签名」，篡改或口令错误都会在解密阶段暴露；
 * - AAD 绑定文档头（magic|schema|source），防止把头字段改写成另一来源的包；
 * - 交接包不携带微软 refresh_token —— 令牌只在各自入口的 Asset Store 中保存。
 */
export class CryptoUtil {
  /** 盐/IV 长度（字节） */
  static readonly SALT_LEN: number = 16;
  static readonly IV_LEN: number = 12;
  /** GCM 认证标签长度（字节） */
  static readonly TAG_LEN: number = 16;
  /** PBKDF2 迭代次数 */
  static readonly ITERATIONS: number = 20000;

  /**
   * 本能力所依赖的 SystemCapability。`cryptoFramework` 虽在元服务 API 集内，
   * 但**并非所有设备都具备**（构建时表现为 22 条 syscap 告警）。四个能力分别对应
   * 随机数、KDF、对称密钥、分组密码，缺任意一个都无法完成交接包加解密。
   */
  private static readonly REQUIRED_SYSCAPS: string[] = [
    'SystemCapability.Security.CryptoFramework.Rand',
    'SystemCapability.Security.CryptoFramework.Kdf',
    'SystemCapability.Security.CryptoFramework.Key.SymKey',
    'SystemCapability.Security.CryptoFramework.Cipher'
  ];

  /** 设备不支持加密能力时统一的用户可见文案（避免被误报成「口令错误」） */
  static readonly UNSUPPORTED_MESSAGE: string =
    '当前设备不支持本地加密能力，无法使用加密交接包；可改用明文备份导出与导入。';

  /** 设备是否具备交接包所需的全部加密能力 */
  static available(): boolean {
    for (const cap of CryptoUtil.REQUIRED_SYSCAPS) {
      if (!canIUse(cap)) {
        return false;
      }
    }
    return true;
  }

  static randomBytes(len: number): Uint8Array {
    const rand = cryptoFramework.createRandom();
    const blob: cryptoFramework.DataBlob = rand.generateRandomSync(len);
    return blob.data;
  }

  static toBase64(bytes: Uint8Array): string {
    return new util.Base64Helper().encodeToStringSync(bytes);
  }

  static fromBase64(text: string): Uint8Array {
    return new util.Base64Helper().decodeSync(text);
  }

  /** 口令 + 盐 → AES-256 对称密钥 */
  private static async deriveKey(password: string, salt: Uint8Array): Promise<cryptoFramework.SymKey> {
    const kdf = cryptoFramework.createKdf('PBKDF2|SHA256');
    const spec: cryptoFramework.PBKDF2Spec = {
      algName: 'PBKDF2',
      password: password,
      salt: salt,
      iterations: CryptoUtil.ITERATIONS,
      keySize: 32
    };
    const secret: cryptoFramework.DataBlob = await kdf.generateSecret(spec);
    const generator = cryptoFramework.createSymKeyGenerator('AES256');
    return await generator.convertKey(secret);
  }

  /**
   * 加密：返回密文与认证标签（分离存储，便于文档自描述）。
   * AAD 为空串时用 1 字节占位（GCM 的 aad 字段不允许空 DataBlob）。
   */
  static async seal(password: string, plainText: string,
    aad: string): Promise<SealedPayload> {
    const salt = CryptoUtil.randomBytes(CryptoUtil.SALT_LEN);
    const iv = CryptoUtil.randomBytes(CryptoUtil.IV_LEN);
    const key = await CryptoUtil.deriveKey(password, salt);
    const cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
    const aadBytes = new util.TextEncoder().encodeInto(aad.length > 0 ? aad : 'x');
    const params: cryptoFramework.GcmParamsSpec = {
      algName: 'GcmParamsSpec',
      iv: { data: iv },
      aad: { data: aadBytes },
      authTag: { data: new Uint8Array(CryptoUtil.TAG_LEN) }
    };
    await cipher.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, key, params);
    const input: cryptoFramework.DataBlob = { data: new util.TextEncoder().encodeInto(plainText) };
    const output: cryptoFramework.DataBlob = await cipher.doFinal(input);
    const total = output.data.length;
    const cipherText = output.data.slice(0, total - CryptoUtil.TAG_LEN);
    const tag = output.data.slice(total - CryptoUtil.TAG_LEN, total);
    const result: SealedPayload = {
      salt: CryptoUtil.toBase64(salt),
      iv: CryptoUtil.toBase64(iv),
      tag: CryptoUtil.toBase64(tag),
      data: CryptoUtil.toBase64(cipherText)
    };
    return result;
  }

  /** 解密：口令错误或载荷被篡改时抛错（GCM 校验失败） */
  static async open(password: string, sealed: SealedPayload, aad: string): Promise<string> {
    const salt = CryptoUtil.fromBase64(sealed.salt);
    const iv = CryptoUtil.fromBase64(sealed.iv);
    const tag = CryptoUtil.fromBase64(sealed.tag);
    const data = CryptoUtil.fromBase64(sealed.data);
    const key = await CryptoUtil.deriveKey(password, salt);
    const cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
    const aadBytes = new util.TextEncoder().encodeInto(aad.length > 0 ? aad : 'x');
    const params: cryptoFramework.GcmParamsSpec = {
      algName: 'GcmParamsSpec',
      iv: { data: iv },
      aad: { data: aadBytes },
      authTag: { data: tag }
    };
    await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, key, params);
    const output: cryptoFramework.DataBlob = await cipher.doFinal({ data: data });
    return util.TextDecoder.create('utf-8').decodeToString(output.data);
  }

  /** 口令强度校验：至少 6 位，避免用户用空口令「加密」出无保护交接包 */
  static validatePassword(password: string): string {
    if (password.length === 0) {
      return '请输入交接包口令';
    }
    if (password.length < 6) {
      return '口令至少 6 位，用于加密交接包';
    }
    return '';
  }
}

/** 加密载荷（全部字段为 base64 文本，可直接放进 JSON 文档） */
export interface SealedPayload {
  salt: string;
  iv: string;
  tag: string;
  data: string;
}
