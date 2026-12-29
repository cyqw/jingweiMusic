import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { fileIo as fs } from '@kit.CoreFileKit';

/** 单次脚本执行期间产生的一条日志（console 打印、ctx.log 或 HTTP 请求记录）。 */
export interface SourceScriptLogItem {
  time: number;
  /** log | info | warn | error | debug | http */
  level: string;
  message: string;
}

const MAX_CALLS: number = 200;
const MAX_LOGS_PER_CALL: number = 300;
const MAX_GENERAL_LOGS: number = 200;
const MAX_TEXT_LENGTH: number = 12000;
const MAX_MESSAGE_LENGTH: number = 8000;
const SAVE_DELAY_MS: number = 1000;
const NOTIFY_COALESCE_MS: number = 80;

function pad2(value: number): string {
  return value < 10 ? '0' + value : String(value);
}

function pad3(value: number): string {
  if (value < 10) {
    return '00' + value;
  }
  if (value < 100) {
    return '0' + value;
  }
  return String(value);
}

/** 完整时间：YYYY-MM-DD HH:mm:ss.SSS。 */
export function formatSourceLogDateTime(ms: number): string {
  if (ms <= 0) {
    return '-';
  }
  const d = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ` +
    `${pad2(d.getHours())}:${pad2(d.getMinutes())}:${pad2(d.getSeconds())}.${pad3(d.getMilliseconds())}`;
}

/** 紧凑时间：HH:mm:ss.SSS。 */
export function formatSourceLogClock(ms: number): string {
  if (ms <= 0) {
    return '-';
  }
  const d = new Date(ms);
  return `${pad2(d.getHours())}:${pad2(d.getMinutes())}:${pad2(d.getSeconds())}.${pad3(d.getMilliseconds())}`;
}

export function truncateSourceLogText(text: string, maxLength: number = MAX_TEXT_LENGTH): string {
  if (text.length <= maxLength) {
    return text;
  }
  return `${text.substring(0, maxLength)}\n…（内容过长已截断，原始长度 ${text.length} 字符）`;
}

function safeStringify(value: Object | null, pretty: boolean): string {
  try {
    const text: string | undefined = JSON.stringify(value, null, pretty ? 2 : 0);
    return text !== undefined && text !== null ? text : String(value);
  } catch (e) {
    return String(value);
  }
}

function maskSensitiveValue(value: Object | null, depth: number): Object | null {
  if (value === null || value === undefined || depth > 16) {
    return value === undefined ? null : value;
  }
  if (Array.isArray(value)) {
    const arr: Object[] = value as Object[];
    const out: Object[] = [];
    for (let i = 0; i < arr.length; i++) {
      out.push(maskSensitiveValue(arr[i], depth + 1) as Object);
    }
    return out;
  }
  if (typeof value === 'object') {
    const obj = value as Record<string, Object>;
    const out: Record<string, Object> = {};
    const keys: string[] = Object.keys(obj);
    for (let i = 0; i < keys.length; i++) {
      const key: string = keys[i];
      const lower: string = key.toLowerCase();
      const child: Object = obj[key];
      if (lower === 'quarkcookie' || lower === 'cookie') {
        const raw: string = child !== undefined && child !== null ? String(child) : '';
        out[key] = raw.length > 0 ? `***已脱敏（长度 ${raw.length} 字符）***` : '';
      } else {
        out[key] = maskSensitiveValue(child !== undefined ? child : null, depth + 1) as Object;
      }
    }
    return out;
  }
  return value;
}

/** 格式化调用入参 JSON：美化缩进、脱敏 Cookie、限制长度。 */
export function formatSourceRequest(raw: string): string {
  if (!raw || raw.trim().length === 0) {
    return '{}';
  }
  try {
    const parsed: Object | null = JSON.parse(raw) as Object | null;
    return truncateSourceLogText(safeStringify(maskSensitiveValue(parsed, 0), true));
  } catch (e) {
    return truncateSourceLogText(raw);
  }
}

/** 格式化脚本返回数据：字符串直接展示原文（避免 HTML/LRC 转义难读），对象美化 JSON。 */
export function formatSourceResponse(raw: string): string {
  if (!raw) {
    return '';
  }
  try {
    const parsed: Object | null = JSON.parse(raw) as Object | null;
    if (typeof parsed === 'string') {
      return truncateSourceLogText(parsed as string);
    }
    return truncateSourceLogText(safeStringify(maskSensitiveValue(parsed, 0), true));
  } catch (e) {
    return truncateSourceLogText(raw);
  }
}

/** 单次数据源脚本调用记录（或一次脚本加载记录）。 */
@Observed
export class SourceCallLog {
  id: string = '';
  /** invoke | load */
  kind: string = 'invoke';
  op: string = '';
  sourceName: string = '';
  startTime: number = 0;
  endTime: number = 0;
  /** running | success | error */
  status: string = 'running';
  requestData: string = '';
  responseData: string = '';
  logs: SourceScriptLogItem[] = [];

  constructor(id: string, kind: string, op: string, sourceName: string,
    startTime: number, requestData: string) {
    this.id = id;
    this.kind = kind;
    this.op = op;
    this.sourceName = sourceName;
    this.startTime = startTime;
    this.requestData = requestData;
  }

  durationMs(): number {
    const end: number = this.endTime > 0 ? this.endTime : Date.now();
    return Math.max(0, end - this.startTime);
  }
}

interface PersistedSourceLogs {
  version?: number;
  calls?: SourceCallLog[];
  generalLogs?: SourceScriptLogItem[];
}

/**
 * 数据源脚本执行日志存储：
 * - 记录每次脚本调用的开始/返回时间、入参、返回数据（或异常）与脚本内 console 日志；
 * - 同时保留脚本 HTTP 请求摘要与未能归属单次调用的全局脚本日志；
 * - 内存中保留最近 MAX_CALLS 次调用，并异步持久化到沙箱文件，重启应用后仍可查看。
 */
export class SourceLogStore {
  private static context: common.Context | null = null;
  private static initPromise: Promise<void> | null = null;
  private static calls: SourceCallLog[] = [];
  private static byId: Map<string, SourceCallLog> = new Map<string, SourceCallLog>();
  private static generalLogs: SourceScriptLogItem[] = [];
  private static listeners: Array<() => void> = [];
  private static saveTimer: number = -1;
  private static notifyTimer: number = -1;
  private static saving: boolean = false;
  private static dirtyWhileSaving: boolean = false;
  private static version: number = 0;

  static init(context: common.Context): Promise<void> {
    if (SourceLogStore.context === null) {
      SourceLogStore.context = context;
    }
    if (SourceLogStore.initPromise !== null) {
      return SourceLogStore.initPromise;
    }
    SourceLogStore.initPromise = SourceLogStore.loadFromFile();
    return SourceLogStore.initPromise;
  }

  static getVersion(): number {
    return SourceLogStore.version;
  }

  static getTotalCount(): number {
    return SourceLogStore.calls.length;
  }

  /** 按时间倒序（最新在前）返回调用记录；元素引用不变，配合 @ObjectLink 局部刷新。 */
  static getCallsDesc(): SourceCallLog[] {
    return SourceLogStore.calls.slice().reverse();
  }

  static getGeneralLogs(): SourceScriptLogItem[] {
    return SourceLogStore.generalLogs.slice();
  }

  static addListener(listener: () => void): void {
    if (SourceLogStore.listeners.indexOf(listener) < 0) {
      SourceLogStore.listeners.push(listener);
    }
  }

  static removeListener(listener: () => void): void {
    const index: number = SourceLogStore.listeners.indexOf(listener);
    if (index >= 0) {
      SourceLogStore.listeners.splice(index, 1);
    }
  }

  static beginCall(id: string, kind: string, op: string, sourceName: string, requestData: string): void {
    try {
      if (SourceLogStore.byId.has(id)) {
        return;
      }
      const item = new SourceCallLog(id, kind, op, sourceName, Date.now(), requestData);
      SourceLogStore.calls.push(item);
      SourceLogStore.byId.set(id, item);
      while (SourceLogStore.calls.length > MAX_CALLS) {
        const removed: SourceCallLog | undefined = SourceLogStore.calls.shift();
        if (removed !== undefined) {
          SourceLogStore.byId.delete(removed.id);
        }
      }
      SourceLogStore.notifyChanged();
    } catch (e) {
      // 日志异常不影响脚本执行
    }
  }

  static finishCall(id: string, ok: boolean, responseData: string, sourceName: string = ''): void {
    try {
      const item: SourceCallLog | undefined = SourceLogStore.byId.get(id);
      if (item === undefined) {
        return;
      }
      item.endTime = Date.now();
      item.status = ok ? 'success' : 'error';
      item.responseData = responseData;
      if (sourceName.length > 0) {
        item.sourceName = sourceName;
      }
      SourceLogStore.notifyChanged();
    } catch (e) {
      // ignore
    }
  }

  /**
   * 记录脚本内部打印日志。
   * callId 为空（例如 await 之后的异步回调里调用 console.log）时，
   * 若当前恰好只有一次正在执行的脚本调用，则归属到该调用，否则归入“全局脚本输出”。
   */
  static appendScriptLog(callId: string, level: string, message: string): void {
    try {
      const text: string = truncateSourceLogText(message, MAX_MESSAGE_LENGTH);
      const entry: SourceScriptLogItem = { time: Date.now(), level: level, message: text };
      let target: SourceCallLog | undefined = callId.length > 0 ?
        SourceLogStore.byId.get(callId) : undefined;
      if (target === undefined && callId.length === 0) {
        let running: SourceCallLog | null = null;
        let runningCount: number = 0;
        for (let i = 0; i < SourceLogStore.calls.length; i++) {
          if (SourceLogStore.calls[i].status === 'running') {
            running = SourceLogStore.calls[i];
            runningCount++;
          }
        }
        if (runningCount === 1 && running !== null) {
          target = running;
        }
      }
      if (target !== undefined) {
        const nextLogs: SourceScriptLogItem[] = target.logs.concat([entry]);
        target.logs = nextLogs.length > MAX_LOGS_PER_CALL ?
          nextLogs.slice(nextLogs.length - MAX_LOGS_PER_CALL) : nextLogs;
      } else {
        SourceLogStore.generalLogs.push(entry);
        if (SourceLogStore.generalLogs.length > MAX_GENERAL_LOGS) {
          SourceLogStore.generalLogs = SourceLogStore.generalLogs.slice(
            SourceLogStore.generalLogs.length - MAX_GENERAL_LOGS);
        }
      }
      SourceLogStore.notifyChanged();
    } catch (e) {
      // ignore
    }
  }

  static clear(): void {
    SourceLogStore.calls = [];
    SourceLogStore.byId.clear();
    SourceLogStore.generalLogs = [];
    SourceLogStore.notifyChanged(true);
  }

  /** 合并高频日志回调，避免脚本短时间大量打印时频繁刷新 UI。 */
  private static notifyChanged(immediate: boolean = false): void {
    SourceLogStore.version++;
    SourceLogStore.scheduleSave();
    if (immediate) {
      if (SourceLogStore.notifyTimer !== -1) {
        clearTimeout(SourceLogStore.notifyTimer);
        SourceLogStore.notifyTimer = -1;
      }
      SourceLogStore.emitToListeners();
      return;
    }
    if (SourceLogStore.notifyTimer !== -1) {
      return;
    }
    SourceLogStore.notifyTimer = setTimeout(() => {
      SourceLogStore.notifyTimer = -1;
      SourceLogStore.emitToListeners();
    }, NOTIFY_COALESCE_MS);
  }

  private static emitToListeners(): void {
    const listeners: Array<() => void> = SourceLogStore.listeners.slice();
    for (let i = 0; i < listeners.length; i++) {
      try {
        listeners[i]();
      } catch (e) {
        // ignore
      }
    }
  }

  private static filePath(): string {
    const ctx: common.Context | null = SourceLogStore.context;
    return ctx !== null ? `${ctx.filesDir}/source_script_logs.json` : '';
  }

  private static async loadFromFile(): Promise<void> {
    const path: string = SourceLogStore.filePath();
    if (!path) {
      return;
    }
    try {
      if (!fs.accessSync(path)) {
        return;
      }
      const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      let content: string = '';
      try {
        const stat = fs.statSync(file.fd);
        const size: number = Math.min(stat.size, 8 * 1024 * 1024);
        if (size > 0) {
          const buf = new ArrayBuffer(size);
          const read: number = fs.readSync(file.fd, buf);
          if (read > 0) {
            content = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf, 0, read));
          }
        }
      } finally {
        fs.closeSync(file);
      }
      if (content.length === 0) {
        return;
      }
      const parsed = JSON.parse(content) as PersistedSourceLogs;
      if (parsed.calls !== undefined && Array.isArray(parsed.calls)) {
        const loaded: SourceCallLog[] = [];
        for (const raw of parsed.calls) {
          const item = new SourceCallLog(
            raw.id !== undefined ? raw.id : '',
            raw.kind !== undefined ? raw.kind : 'invoke',
            raw.op !== undefined ? raw.op : '',
            raw.sourceName !== undefined ? raw.sourceName : '',
            raw.startTime !== undefined ? raw.startTime : 0,
            raw.requestData !== undefined ? raw.requestData : '');
          item.endTime = raw.endTime !== undefined ? raw.endTime : 0;
          item.status = raw.status !== undefined ? raw.status : 'error';
          item.responseData = raw.responseData !== undefined ? raw.responseData : '';
          if (item.status === 'running') {
            item.status = 'error';
            item.endTime = item.endTime > 0 ? item.endTime : item.startTime;
            item.responseData = '（上次运行未结束：应用已退出或引擎被重建）';
          }
          if (raw.logs !== undefined && Array.isArray(raw.logs)) {
            item.logs = raw.logs.slice(-MAX_LOGS_PER_CALL);
          }
          if (item.id.length > 0 && !SourceLogStore.byId.has(item.id)) {
            loaded.push(item);
            SourceLogStore.byId.set(item.id, item);
          }
        }
        const merged: SourceCallLog[] = loaded.concat(SourceLogStore.calls);
        SourceLogStore.calls = merged.length > MAX_CALLS ?
          merged.slice(merged.length - MAX_CALLS) : merged;
        for (const item of merged) {
          SourceLogStore.byId.delete(item.id);
        }
        for (let i = 0; i < SourceLogStore.calls.length; i++) {
          SourceLogStore.byId.set(SourceLogStore.calls[i].id, SourceLogStore.calls[i]);
        }
      }
      if (parsed.generalLogs !== undefined && Array.isArray(parsed.generalLogs) &&
        SourceLogStore.generalLogs.length === 0) {
        SourceLogStore.generalLogs = parsed.generalLogs.slice(-MAX_GENERAL_LOGS);
      }
      SourceLogStore.version++;
    } catch (e) {
      console.warn('load source script logs failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  private static scheduleSave(): void {
    if (SourceLogStore.saveTimer !== -1) {
      return;
    }
    SourceLogStore.saveTimer = setTimeout(() => {
      SourceLogStore.saveTimer = -1;
      SourceLogStore.saveNow();
    }, SAVE_DELAY_MS);
  }

  private static saveNow(): void {
    const path: string = SourceLogStore.filePath();
    if (!path) {
      return;
    }
    if (SourceLogStore.saving) {
      SourceLogStore.dirtyWhileSaving = true;
      return;
    }
    SourceLogStore.saving = true;
    SourceLogStore.dirtyWhileSaving = false;
    SourceLogStore.writeToDisk(path).then(() => {
      SourceLogStore.saving = false;
      if (SourceLogStore.dirtyWhileSaving) {
        SourceLogStore.scheduleSave();
      }
    }).catch((e: Error) => {
      SourceLogStore.saving = false;
      console.warn('save source script logs failed: ' + (e ? e.message : 'unknown'));
    });
  }

  private static async writeToDisk(path: string): Promise<void> {
    const payload: PersistedSourceLogs = {
      version: 1,
      calls: SourceLogStore.calls,
      generalLogs: SourceLogStore.generalLogs
    };
    const text: string = JSON.stringify(payload);
    const tmpPath: string = path + '.tmp';
    const file = await fs.open(tmpPath,
      fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      await fs.write(file.fd, text);
    } finally {
      await fs.close(file);
    }
    fs.renameSync(tmpPath, path);
  }

  /** 导出全部日志为纯文本，便于保存分享或排查问题。 */
  static buildExportText(): string {
    const lines: string[] = [];
    lines.push('精卫音乐 - 数据源脚本执行日志');
    lines.push(`导出时间：${formatSourceLogDateTime(Date.now())}`);
    lines.push(`调用记录数：${SourceLogStore.calls.length}（按时间正序）`);
    lines.push('');
    for (let i = 0; i < SourceLogStore.calls.length; i++) {
      const item: SourceCallLog = SourceLogStore.calls[i];
      lines.push('============================================================');
      lines.push(`#${i + 1} 操作：${item.op}（${item.kind}）  状态：${statusLabel(item.status)}  ` +
        `耗时：${item.durationMs()} ms`);
      lines.push(`数据源：${item.sourceName.length > 0 ? item.sourceName : '-'}`);
      lines.push(`调用时间：${formatSourceLogDateTime(item.startTime)}`);
      lines.push(`返回时间：${item.endTime > 0 ? formatSourceLogDateTime(item.endTime) : '未返回'}`);
      lines.push('');
      lines.push('【调用数据】');
      lines.push(item.requestData);
      lines.push('');
      lines.push(item.status === 'error' ? '【错误信息】' : '【返回数据】');
      lines.push(item.responseData);
      lines.push('');
      lines.push(`【脚本日志（${item.logs.length} 条）】`);
      for (const log of item.logs) {
        lines.push(`${formatSourceLogClock(log.time)} [${log.level}] ${log.message}`);
      }
      lines.push('');
    }
    if (SourceLogStore.generalLogs.length > 0) {
      lines.push('============================================================');
      lines.push(`【未归属单次调用的脚本日志（${SourceLogStore.generalLogs.length} 条）】`);
      for (const log of SourceLogStore.generalLogs) {
        lines.push(`${formatSourceLogDateTime(log.time)} [${log.level}] ${log.message}`);
      }
    }
    return lines.join('\n');
  }
}

export function statusLabel(status: string): string {
  if (status === 'success') {
    return '成功';
  }
  if (status === 'error') {
    return '失败';
  }
  return '执行中';
}
