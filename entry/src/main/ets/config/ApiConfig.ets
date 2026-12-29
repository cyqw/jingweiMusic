import { http } from '@kit.NetworkKit';

/** Quark pan config. Source URLs are provided by user scripts. */

/** 一次 HTTP 请求的固定方式与超时。 */
export interface RequestSpec {
  method: http.RequestMethod;
  connectTimeout: number;
  readTimeout: number;
}

/** 夸克网盘登录与分享解析接口配置。 */
export class QuarkConfig {
  static readonly ORIGIN: string = 'https://pan.quark.cn';
  static readonly REFERER: string = 'https://pan.quark.cn/';
  static readonly HOST: string = 'pan.quark.cn';
  static readonly SHARE_MARK: string = 'pan.quark.cn/s/';

  /** 登录态可能分布在多个域名下，需要逐一读取 Cookie。 */
  static readonly LOGIN_URLS: string[] = [
    'https://pan.quark.cn/',
    'https://drive-pc.quark.cn/',
    'https://drive-h.quark.cn/'
  ];

  /** 桌面 UA：移动 UA 会跳转到“下载 App”落地页，无法登录。 */
  static readonly DESKTOP_LOGIN_UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';
  static readonly WEB_UA: string =
    'Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/94.0.4606.71 Safari/537.36 Core/1.94.225.400 QQBrowser/12.2.5544.400';
  static readonly DOWNLOAD_UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) quark-cloud-drive/3.20.0 Chrome/112.0.5615.165 Electron/24.1.3.8 Safari/537.36 Channel/pckk_other_ch';

  static readonly TOKEN_URL: string = 'https://drive-h.quark.cn/1/clouddrive/share/sharepage/token';
  static readonly DETAIL_URL: string = 'https://drive-h.quark.cn/1/clouddrive/share/sharepage/detail';
  static readonly DOWNLOAD_URL: string = 'https://drive-pc.quark.cn/1/clouddrive/file/download';
  static readonly PATH_LIST_URL: string = 'https://drive-pc.quark.cn/1/clouddrive/file/info/path_list';
  static readonly SAVE_URL: string = 'https://drive-pc.quark.cn/1/clouddrive/share/sharepage/save';
  static readonly TASK_URL: string = 'https://drive-pc.quark.cn/1/clouddrive/task';

  static readonly CONNECT_TIMEOUT: number = 15000;
  static readonly READ_TIMEOUT: number = 20000;

  static readonly TOKEN_REQUEST: RequestSpec = {
    method: http.RequestMethod.POST,
    connectTimeout: QuarkConfig.CONNECT_TIMEOUT,
    readTimeout: QuarkConfig.READ_TIMEOUT
  };
  static readonly DETAIL_REQUEST: RequestSpec = {
    method: http.RequestMethod.GET,
    connectTimeout: QuarkConfig.CONNECT_TIMEOUT,
    readTimeout: QuarkConfig.READ_TIMEOUT
  };
  static readonly DOWNLOAD_REQUEST: RequestSpec = {
    method: http.RequestMethod.POST,
    connectTimeout: QuarkConfig.CONNECT_TIMEOUT,
    readTimeout: QuarkConfig.READ_TIMEOUT
  };
  static readonly PATH_LIST_REQUEST: RequestSpec = {
    method: http.RequestMethod.POST,
    connectTimeout: QuarkConfig.CONNECT_TIMEOUT,
    readTimeout: QuarkConfig.READ_TIMEOUT
  };
  static readonly SAVE_REQUEST: RequestSpec = {
    method: http.RequestMethod.POST,
    connectTimeout: QuarkConfig.CONNECT_TIMEOUT,
    readTimeout: QuarkConfig.READ_TIMEOUT
  };
  static readonly TASK_REQUEST: RequestSpec = {
    method: http.RequestMethod.GET,
    connectTimeout: QuarkConfig.CONNECT_TIMEOUT,
    readTimeout: QuarkConfig.READ_TIMEOUT
  };

  /** 游客直链超出大小限制时的业务码。 */
  static readonly GUEST_LIMIT_CODE: number = 23018;

  // 夸克扫码登录（未登录或登录过期时，下载页浮动显示二维码）。
  static readonly QR_TOKEN_URL: string = 'https://uop.quark.cn/cas/ajax/getTokenForQrcodeLogin';
  static readonly QR_TICKET_URL: string = 'https://uop.quark.cn/cas/ajax/getServiceTicketByQrcodeToken';
  static readonly QR_LOGIN_PAGE: string = 'https://su.quark.cn/4_eMHBJ';
  static readonly ACCOUNT_INFO_URL: string = 'https://pan.quark.cn/account/info';
  static readonly LOGIN_CLIENT_ID: string = '532';
  static readonly LOGIN_VERSION: string = '1.2';
  static readonly QR_POLL_INTERVAL_MS: number = 2000;
  static readonly QR_REQUEST: RequestSpec = {
    method: http.RequestMethod.GET,
    connectTimeout: QuarkConfig.CONNECT_TIMEOUT,
    readTimeout: QuarkConfig.READ_TIMEOUT
  };

  /** 获取扫码登录 token（同时会下发绑定 token 的 Cookie）。 */
  static qrTokenUrl(requestId: string): string {
    return `${QuarkConfig.QR_TOKEN_URL}?client_id=${QuarkConfig.LOGIN_CLIENT_ID}` +
      `&v=${QuarkConfig.LOGIN_VERSION}&request_id=${encodeURIComponent(requestId)}&__t=${Date.now()}`;
  }

  /** 轮询扫码结果，扫码并确认后返回 service_ticket。 */
  static qrTicketUrl(token: string, requestId: string): string {
    return `${QuarkConfig.QR_TICKET_URL}?client_id=${QuarkConfig.LOGIN_CLIENT_ID}` +
      `&v=${QuarkConfig.LOGIN_VERSION}&token=${encodeURIComponent(token)}` +
      `&request_id=${encodeURIComponent(requestId)}`;
  }

  /** 二维码内容：用夸克 App 扫码后打开的登录确认页。 */
  static qrPageUrl(token: string): string {
    return `${QuarkConfig.QR_LOGIN_PAGE}?token=${encodeURIComponent(token)}` +
      `&client_id=${QuarkConfig.LOGIN_CLIENT_ID}` +
      '&ssb=weblogin&uc_param_str=&uc_biz_str=' +
      encodeURIComponent('S:custom|OPT:SAREA@0|OPT:IMMERSIVE@1|OPT:BACK_BTN_STYLE@0');
  }

  /** 用 service_ticket 换取登录 Cookie。 */
  static accountInfoUrl(serviceTicket: string): string {
    return `${QuarkConfig.ACCOUNT_INFO_URL}?st=${encodeURIComponent(serviceTicket)}&lw=scan`;
  }

  /** 分享目录递归查找的最大深度。 */
  static readonly MAX_DEPTH: number = 6;
  /** 转存任务轮询次数与间隔。 */
  static readonly SAVE_TASK_RETRIES: number = 8;
  static readonly SAVE_TASK_INTERVAL_MS: number = 300;

  /** 夸克接口通用请求头。 */
  static baseHeaders(cookie: string, ua: string): Record<string, string> {
    const headers: Record<string, string> = {
      'user-agent': ua,
      'origin': QuarkConfig.ORIGIN,
      'referer': QuarkConfig.REFERER,
      'accept-language': 'zh-CN,zh;q=0.9'
    };
    if (cookie && cookie.trim().length > 0) {
      headers['cookie'] = cookie;
    }
    return headers;
  }
}
