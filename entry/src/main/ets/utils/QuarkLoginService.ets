import { http } from '@kit.NetworkKit';
import { QuarkConfig } from '../config/ApiConfig';
import { mergeCookieJar } from './QuarkParser';

export type QuarkLoginPollState = 'waiting' | 'success' | 'expired' | 'error';

export interface QuarkLoginSessionInfo {
  token: string;
  requestId: string;
  /** 二维码内容，用夸克 App 扫码后打开登录确认页。 */
  qrUrl: string;
}

export interface QuarkLoginPollResult {
  state: QuarkLoginPollState;
  /** 登录成功后的完整 Cookie。 */
  cookie?: string;
  message?: string;
}

function childRecord(obj: Record<string, Object>, key: string): Record<string, Object> {
  return (obj[key] as Record<string, Object>) || {};
}

function statusOf(body: Record<string, Object>): number {
  return Number(body['status'] || 0);
}

function newRequestId(): string {
  return `${Date.now()}-${Math.floor(Math.random() * 1000000000)}`;
}

/**
 * 夸克扫码登录会话。
 *
 * 流程：
 * 1. getTokenForQrcodeLogin 获取 token（同时服务端下发绑定该 token 的 Cookie）；
 * 2. 把 `QR_LOGIN_PAGE?token=...` 生成二维码，用夸克 App 扫码确认；
 * 3. 轮询 getServiceTicketByQrcodeToken，直到返回 service_ticket；
 * 4. 携带 service_ticket 请求 account/info，服务端下发登录 Cookie。
 *
 * HarmonyOS http 返回的 `cookies` 是 Netscape Cookie Jar 文本，后续请求需要
 * 先转换成 `name=value; ...` 才能继续绑定同一个扫码会话。
 */
export class QuarkLoginSession {
  private client: http.HttpRequest = http.createHttp();
  private token: string = '';
  private requestId: string = '';
  private jar: string = '';

  private cookieHeader(): string {
    return mergeCookieJar('', this.jar);
  }

  private async getJson(url: string): Promise<Record<string, Object>> {
    const resp = await this.client.request(url, {
      method: http.RequestMethod.GET,
      header: QuarkConfig.baseHeaders(this.cookieHeader(), QuarkConfig.DESKTOP_LOGIN_UA),
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: QuarkConfig.QR_REQUEST.connectTimeout,
      readTimeout: QuarkConfig.QR_REQUEST.readTimeout
    });
    this.captureCookies(resp);
    if (resp.responseCode !== 200) {
      throw new Error(`夸克登录接口请求失败(HTTP ${resp.responseCode})`);
    }
    return JSON.parse(resp.result as string) as Record<string, Object>;
  }

  private captureCookies(resp: http.HttpResponse): void {
    if (resp.cookies && resp.cookies.length > 0) {
      this.jar = this.jar.length > 0 ? `${this.jar}\n${resp.cookies}` : resp.cookies;
    }
  }

  /**
   * 用 service_ticket 换取登录 Cookie。
   * 该地址可能直接返回 200 JSON，也可能通过 3xx 重定向下发 Cookie，因此不做 JSON 解析。
   */
  private async exchangeTicket(serviceTicket: string): Promise<void> {
    const resp = await this.client.request(QuarkConfig.accountInfoUrl(serviceTicket), {
      method: http.RequestMethod.GET,
      header: QuarkConfig.baseHeaders(this.cookieHeader(), QuarkConfig.DESKTOP_LOGIN_UA),
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: QuarkConfig.QR_REQUEST.connectTimeout,
      readTimeout: QuarkConfig.QR_REQUEST.readTimeout
    });
    this.captureCookies(resp);
    if (resp.responseCode >= 400) {
      throw new Error(`夸克登录凭证兑换失败(HTTP ${resp.responseCode})`);
    }
  }

  /** 获取新的二维码 token。 */
  async init(): Promise<QuarkLoginSessionInfo> {
    this.requestId = newRequestId();
    const body = await this.getJson(QuarkConfig.qrTokenUrl(this.requestId));
    if (statusOf(body) !== 2000000) {
      throw new Error('获取夸克登录二维码失败');
    }
    const members = childRecord(childRecord(body, 'data'), 'members');
    this.token = (members['token'] as string) || '';
    if (this.token.length === 0) {
      throw new Error('获取夸克登录二维码失败');
    }
    return {
      token: this.token,
      requestId: this.requestId,
      qrUrl: QuarkConfig.qrPageUrl(this.token)
    };
  }

  /** 轮询扫码状态；扫码确认后自动换取登录 Cookie。 */
  async poll(): Promise<QuarkLoginPollResult> {
    if (this.token.length === 0) {
      return { state: 'error', message: '登录会话已失效' };
    }
    const body = await this.getJson(QuarkConfig.qrTicketUrl(this.token, this.requestId));
    const status = statusOf(body);
    if (status === 50004002) {
      // token 过期（二维码需要刷新）。
      return { state: 'expired' };
    }
    if (status !== 2000000) {
      // 50004001：尚未扫码；其它状态继续等待。
      return { state: 'waiting' };
    }
    const members = childRecord(childRecord(body, 'data'), 'members');
    const serviceTicket = (members['service_ticket'] as string) || '';
    if (serviceTicket.length === 0) {
      return { state: 'error', message: '未获取到夸克登录凭证' };
    }
    await this.exchangeTicket(serviceTicket);
    const cookie = this.cookieHeader();
    if (cookie.indexOf('__pus=') < 0 && cookie.indexOf('__puus=') < 0) {
      return { state: 'error', message: '夸克登录信息获取失败，请重试' };
    }
    return { state: 'success', cookie: cookie };
  }

  dispose(): void {
    try {
      this.client.destroy();
    } catch (e) {
      // ignore
    }
  }
}
