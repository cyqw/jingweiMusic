import { webview } from '@kit.ArkWeb';
import { http } from '@kit.NetworkKit';
import { buffer } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  formatSourceRequest,
  formatSourceResponse,
  SourceLogStore,
  truncateSourceLogText
} from './SourceLogStore';

/** JavaScript 数据源脚本的元信息。 */
export interface SourceMeta {
  id: string;
  name: string;
  hasHome: boolean;
  hasSearch: boolean;
  hasDetail: boolean;
  hasCover: boolean;
  hasLyric: boolean;
  hasDownload: boolean;
}

/** 数据源脚本执行器接口。 */
export interface SourceRunner {
  loadSource(code: string): Promise<SourceMeta>;
  invoke(op: string, payloadJson: string): Promise<string>;
}

interface RawSourceMeta {
  id?: string;
  name?: string;
  hasHome?: boolean;
  hasSearch?: boolean;
  hasDetail?: boolean;
  hasCover?: boolean;
  hasLyric?: boolean;
  hasDownload?: boolean;
}

interface RawLoadResult {
  ok?: boolean;
  error?: string;
  meta?: RawSourceMeta;
}

interface RawInvokeResult {
  ok?: boolean;
  error?: string;
  data?: Object | null;
}

interface RawHttpOptions {
  url?: string;
  method?: string;
  headers?: Record<string, string>;
  body?: string;
  /** 由 source_runner.html 注入：发起该请求的脚本调用 ID，用于日志归属。 */
  __callId?: string;
}

interface RawHttpResult {
  ok: boolean;
  status: number;
  text: string;
  error?: string;
}

class PendingCall {
  resolve: (value: string) => void;
  reject: (error: Error) => void;

  constructor(resolve: (value: string) => void, reject: (error: Error) => void) {
    this.resolve = resolve;
    this.reject = reject;
  }
}

function collectResponseCookies(header: Record<string, string>): string {
  const pairs: string[] = [];
  const keys: string[] = Object.keys(header);
  for (let i = 0; i < keys.length; i++) {
    const key: string = keys[i];
    if (key.toLowerCase() !== 'set-cookie') {
      continue;
    }
    const raw: Object = header[key];
    let text: string = '';
    if (typeof raw === 'string') {
      text = raw;
    } else if (Array.isArray(raw)) {
      text = (raw as string[]).join(',');
    } else {
      continue;
    }
    const segments: string[] = text.split(',');
    for (let j = 0; j < segments.length; j++) {
      const kv: string = segments[j].split(';')[0].trim();
      const eq: number = kv.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const name: string = kv.substring(0, eq).trim();
      const value: string = kv.substring(eq + 1).trim();
      let exists: boolean = false;
      for (let k = 0; k < pairs.length; k++) {
        if (pairs[k].startsWith(name + '=')) {
          exists = true;
          break;
        }
      }
      if (!exists && name.length > 0) {
        pairs.push(name + '=' + value);
      }
    }
  }
  return pairs.join('; ');
}

function mergeCookies(existing: string, incoming: string): string {
  const values: Map<string, string> = new Map<string, string>();
  const sources: string[] = [existing, incoming];
  for (let i = 0; i < sources.length; i++) {
    const source: string = sources[i];
    if (!source) {
      continue;
    }
    const pairs: string[] = source.split(';');
    for (let j = 0; j < pairs.length; j++) {
      const pair: string = pairs[j].trim();
      const eq: number = pair.indexOf('=');
      if (eq > 0) {
        values.set(pair.substring(0, eq), pair);
      }
    }
  }
  const merged: string[] = [];
  values.forEach((value: string) => {
    merged.push(value);
  });
  return merged.join('; ');
}

function hostOf(url: string): string {
  const match = url.match(/^https?:\/\/([^/]+)/i);
  return match !== null && match[1] !== undefined ? match[1].toLowerCase() : '';
}

function previewText(text: string, maxLength: number): string {
  const compact: string = text.replace(/[\r\n]+/g, ' ');
  return compact.length > maxLength ? compact.substring(0, maxLength) + '…' : compact;
}

/** 注入到 Web 页面中的桥对象，供 JavaScript 脚本调用原生能力。 */
export class SourceBridge {
  private runner: SourceJsRunner;

  constructor(runner: SourceJsRunner) {
    this.runner = runner;
  }

  httpRequest(id: string, payloadJson: string): void {
    this.runner.handleHttp(id, payloadJson);
  }

  onResult(id: string, payloadJson: string): void {
    this.runner.handleResult(id, payloadJson);
  }

  onScriptLog(callId: string, level: string, message: string): void {
    this.runner.handleScriptLog(callId, level, message);
  }

  md5(text: string): string {
    return SourceJsRunner.md5Hex(text);
  }
}

/**
 * 基于 ArkWeb 的 JavaScript 脚本执行器：
 * 在隐藏 Web 页面中加载并执行数据源 JS，网络请求通过桥接回调原生 HTTP 完成。
 */
export class SourceJsRunner implements SourceRunner {
  readonly bridge: SourceBridge;
  private controller: webview.WebviewController;
  private pending: Map<string, PendingCall> = new Map<string, PendingCall>();
  private cookies: Map<string, string> = new Map<string, string>();
  private callSeq: number = 0;
  private sourceName: string = '';

  constructor(controller: webview.WebviewController) {
    this.controller = controller;
    this.bridge = new SourceBridge(this);
  }

  private runJs(script: string): Promise<string> {
    return new Promise<string>((resolve: (value: string) => void, reject: (error: Error) => void) => {
      try {
        this.controller.runJavaScript(script, (error: BusinessError, result: string) => {
          if (error && error.code) {
            reject(new Error(error.message));
            return;
          }
          resolve(result !== undefined && result !== null ? result : '');
        });
      } catch (e) {
        reject(e instanceof Error ? e : new Error(JSON.stringify(e)));
      }
    });
  }

  async loadSource(code: string): Promise<SourceMeta> {
    const loadId: string = `load_${Date.now()}_${++this.callSeq}`;
    const script: string = `__loadCode(${JSON.stringify(code)}, ${JSON.stringify(loadId)})`;
    SourceLogStore.beginCall(loadId, 'load', 'load', this.sourceName,
      `脚本代码长度：${code.length} 字符`);
    try {
      const resultText: string = await this.runJs(script);
      let parsed: RawLoadResult | null = null;
      try {
        let current: string = resultText;
        for (let i = 0; i < 3; i++) {
          const value: Object | null = JSON.parse(current) as Object | null;
          if (typeof value === 'string') {
            current = value as string;
            continue;
          }
          parsed = value as RawLoadResult;
          break;
        }
      } catch (e) {
        throw new Error('JavaScript 引擎返回无效结果');
      }
      if (parsed === null) {
        throw new Error('JavaScript 引擎返回无效结果');
      }
      if (parsed.ok !== true) {
        throw new Error(parsed.error !== undefined && parsed.error.length > 0 ? parsed.error : '数据源脚本加载失败');
      }
      const rawMeta: RawSourceMeta | undefined = parsed.meta;
      if (rawMeta === undefined) {
        throw new Error('缺少数据源元信息');
      }
      const id: string = rawMeta.id !== undefined ? rawMeta.id : '';
      const name: string = rawMeta.name !== undefined ? rawMeta.name : '';
      if (id.length === 0 || name.length === 0) {
        throw new Error('数据源缺少 id 或 name');
      }
      const meta: SourceMeta = {
        id: id,
        name: name,
        hasHome: rawMeta.hasHome === true,
        hasSearch: rawMeta.hasSearch === true,
        hasDetail: rawMeta.hasDetail === true,
        hasCover: rawMeta.hasCover === true,
        hasLyric: rawMeta.hasLyric === true,
        hasDownload: rawMeta.hasDownload === true
      };
      this.sourceName = name;
      SourceLogStore.finishCall(loadId, true, formatSourceResponse(JSON.stringify(meta)), name);
      return meta;
    } catch (e) {
      const message: string = e instanceof Error ? e.message : JSON.stringify(e);
      SourceLogStore.finishCall(loadId, false, truncateSourceLogText(message));
      throw (e instanceof Error ? e : new Error(message));
    }
  }

  invoke(op: string, payloadJson: string): Promise<string> {
    const callId: string = `js_${Date.now()}_${++this.callSeq}`;
    const script: string = `__invoke(${JSON.stringify(callId)}, ${JSON.stringify(op)}, ${JSON.stringify(payloadJson)})`;
    const pending: Promise<string> = new Promise<string>(
      (resolve: (value: string) => void, reject: (error: Error) => void) => {
        this.pending.set(callId, new PendingCall(resolve, reject));
      });
    SourceLogStore.beginCall(callId, 'invoke', op, this.sourceName, formatSourceRequest(payloadJson));
    const tracked: Promise<string> = pending.then((value: string) => {
      SourceLogStore.finishCall(callId, true, formatSourceResponse(value));
      return value;
    }).catch((e: Error) => {
      const message: string = e instanceof Error ? e.message : JSON.stringify(e);
      SourceLogStore.finishCall(callId, false, truncateSourceLogText(message));
      throw e;
    });
    this.runJs(script).catch((e: Error) => {
      this.rejectPending(callId, e);
    });
    return tracked;
  }

  handleResult(id: string, payloadJson: string): void {
    const call: PendingCall | undefined = this.pending.get(id);
    if (call === undefined) {
      return;
    }
    this.pending.delete(id);
    let parsed: RawInvokeResult | null = null;
    try {
      let current: string = payloadJson;
      for (let i = 0; i < 3; i++) {
        const value: Object | null = JSON.parse(current) as Object | null;
        if (typeof value === 'string') {
          current = value as string;
          continue;
        }
        parsed = value as RawInvokeResult;
        break;
      }
    } catch (e) {
      call.reject(new Error('数据源返回无效结果'));
      return;
    }
    if (parsed === null) {
      call.reject(new Error('数据源返回无效结果'));
      return;
    }
    if (parsed.ok === true) {
      call.resolve(parsed.data !== undefined ? JSON.stringify(parsed.data) : 'null');
    } else {
      call.reject(new Error(parsed.error !== undefined && parsed.error.length > 0 ? parsed.error : '脚本执行失败'));
    }
  }

  private rejectPending(id: string, error: Error): void {
    const call: PendingCall | undefined = this.pending.get(id);
    if (call === undefined) {
      return;
    }
    this.pending.delete(id);
    call.reject(error);
  }

  handleScriptLog(callId: string, level: string, message: string): void {
    SourceLogStore.appendScriptLog(callId, level, message);
  }

  handleHttp(id: string, payloadJson: string): void {
    let options: RawHttpOptions;
    try {
      options = JSON.parse(payloadJson) as RawHttpOptions;
    } catch (e) {
      SourceLogStore.appendScriptLog('', 'http', 'HTTP 参数无效：payload 不是合法 JSON');
      this.deliverHttpResult(id, { ok: false, status: 0, text: '', error: 'HTTP 参数无效' });
      return;
    }
    const callId: string = options.__callId !== undefined ? options.__callId : '';
    const methodText: string = options.method !== undefined ? options.method.toUpperCase() : 'GET';
    const url: string = options.url !== undefined ? options.url : '';
    let bodyPreview: string = '';
    if (options.body !== undefined && options.body.length > 0) {
      bodyPreview = '，body=' + previewText(options.body, 300);
    }
    SourceLogStore.appendScriptLog(callId, 'http', `HTTP 请求: ${methodText} ${url}${bodyPreview}`);
    const startAt: number = Date.now();
    this.performHttp(options).then((result: RawHttpResult) => {
      const elapsed: number = Date.now() - startAt;
      if (result.ok) {
        const level: string = result.status >= 200 && result.status < 400 ? 'http' : 'warn';
        SourceLogStore.appendScriptLog(callId, level,
          `HTTP 返回: status=${result.status}，耗时 ${elapsed} ms，共 ${result.text.length} 字符，预览: ` +
          previewText(result.text, 500));
      } else {
        const errMsg: string = result.error !== undefined ? result.error : '网络请求失败';
        SourceLogStore.appendScriptLog(callId, 'error',
          `HTTP 失败: ${methodText} ${url}，${errMsg}（耗时 ${elapsed} ms）`);
      }
      this.deliverHttpResult(id, result);
    }).catch((e: Error) => {
      SourceLogStore.appendScriptLog(callId, 'error', `HTTP 异常: ${methodText} ${url}，${e.message}`);
      this.deliverHttpResult(id, { ok: false, status: 0, text: '', error: e.message });
    });
  }

  private deliverHttpResult(id: string, result: RawHttpResult): void {
    const payload: string = JSON.stringify(result);
    const script: string = `__bridgeHttpResult(${JSON.stringify(id)}, ${JSON.stringify(payload)})`;
    this.runJs(script).catch((e: Error) => {
      console.warn('deliver http result failed: ' + e.message);
    });
  }

  private async performHttp(options: RawHttpOptions): Promise<RawHttpResult> {
    const url: string = options.url !== undefined ? options.url : '';
    if (url.length === 0) {
      return { ok: false, status: 0, text: '', error: '缺少 URL' };
    }
    const methodText: string = options.method !== undefined ? options.method.toUpperCase() : 'GET';
    const host: string = hostOf(url);
    const headers: Record<string, string> = {};
    headers['Accept-Language'] = 'zh-CN,zh;q=0.9';
    if (options.headers !== undefined && options.headers !== null) {
      const keys: string[] = Object.keys(options.headers);
      for (let i = 0; i < keys.length; i++) {
        headers[keys[i]] = options.headers[keys[i]];
      }
    }
    let cookie: string | undefined = this.cookies.get(host);
    if (cookie !== undefined && cookie.length > 0) {
      const existing: string | undefined = headers['Cookie'];
      headers['Cookie'] = existing !== undefined && existing.length > 0
        ? mergeCookies(cookie, existing) : cookie;
    }
    const client = http.createHttp();
    const buildOptions = (): http.HttpRequestOptions => {
      const requestOptions: http.HttpRequestOptions = {
        method: methodText === 'POST' ? http.RequestMethod.POST :
          (methodText === 'PUT' ? http.RequestMethod.PUT : http.RequestMethod.GET),
        header: headers,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 15000
      };
      if (options.body !== undefined && options.body.length > 0) {
        requestOptions.extraData = options.body;
      }
      return requestOptions;
    };
    try {
      let response: http.HttpResponse = await client.request(url, buildOptions());
      if (response.header) {
        this.rememberCookies(host, response.header as Record<string, string>);
      }
      if (response.responseCode === 403) {
        const cookieRetry: string | undefined = this.cookies.get(host);
        if (cookieRetry !== undefined && cookieRetry.length > 0) {
          headers['Cookie'] = cookieRetry;
        }
        response = await client.request(url, buildOptions());
        if (response.header) {
          this.rememberCookies(host, response.header as Record<string, string>);
        }
      }
      const text: string = typeof response.result === 'string' ? response.result : '';
      return { ok: true, status: response.responseCode, text: text };
    } catch (e) {
      return {
        ok: false, status: 0, text: '',
        error: e instanceof Error ? e.message : JSON.stringify(e)
      };
    } finally {
      client.destroy();
    }
  }

  private rememberCookies(host: string, header: Record<string, string>): void {
    try {
      const incoming: string = collectResponseCookies(header);
      if (incoming.length === 0) {
        return;
      }
      const existing: string | undefined = this.cookies.get(host);
      this.cookies.set(host, mergeCookies(existing !== undefined ? existing : '', incoming));
    } catch (e) {
      console.warn('remember cookies failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  static md5Hex(text: string): string {
    try {
      const md = cryptoFramework.createMd('MD5');
      md.updateSync({ data: new Uint8Array(buffer.from(text, 'utf-8').buffer) });
      const digest = md.digestSync();
      let hex: string = '';
      for (let i = 0; i < digest.data.length; i++) {
        const part: string = digest.data[i].toString(16);
        hex += part.length < 2 ? '0' + part : part;
      }
      return hex;
    } catch (e) {
      console.warn('md5 failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      return '';
    }
  }
}
