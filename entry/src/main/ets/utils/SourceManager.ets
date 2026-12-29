import { common } from '@kit.AbilityKit';
import { PreferencesUtil } from './PreferencesUtil';
import { SourceMeta, SourceRunner } from './SourceRunner';
import { SourceLogStore } from './SourceLogStore';

/**
 * 用户数据源 JavaScript 脚本管理：
 * 配置文本保存在本地首选项中，由 SourceJsRunner 在 Web JS 引擎中加载执行。
 */
export class SourceManager {
  private static context: common.UIAbilityContext | null = null;
  private static runner: SourceRunner | null = null;
  private static scriptText: string = '';
  private static meta: SourceMeta | null = null;
  private static initPromise: Promise<void> | null = null;

  static init(context: common.UIAbilityContext): Promise<void> {
    SourceManager.context = context;
    if (SourceManager.initPromise !== null) {
      return SourceManager.initPromise;
    }
    SourceManager.initPromise = SourceManager.loadInitial(context);
    return SourceManager.initPromise;
  }

  private static async loadInitial(context: common.UIAbilityContext): Promise<void> {
    await PreferencesUtil.init(context);
    await SourceLogStore.init(context);
    try {
      const text = await PreferencesUtil.getSourceScript();
      SourceManager.scriptText = text.trim();
    } catch (e) {
      console.warn('load source script failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      SourceManager.scriptText = '';
    }
  }

  /** 附加 JavaScript 执行器并重新加载当前保存的数据源脚本。 */
  static async attachRunner(runner: SourceRunner): Promise<SourceMeta | null> {
    SourceManager.runner = runner;
    if (SourceManager.scriptText.trim().length === 0) {
      SourceManager.meta = null;
      return null;
    }
    try {
      SourceManager.meta = await runner.loadSource(SourceManager.scriptText);
      return SourceManager.meta;
    } catch (e) {
      console.warn('load source into JS engine failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      SourceManager.meta = null;
      return null;
    }
  }

  static isConfigured(): boolean {
    return SourceManager.meta !== null;
  }

  static getMeta(): SourceMeta | null {
    return SourceManager.meta;
  }

  static getScriptText(): string {
    return SourceManager.scriptText;
  }

  static getSourceName(): string {
    return SourceManager.meta !== null ? SourceManager.meta.name : '';
  }

  static hasHome(): boolean {
    return SourceManager.meta !== null && SourceManager.meta.hasHome;
  }

  static hasCapability(op: string): boolean {
    const meta: SourceMeta | null = SourceManager.meta;
    if (meta === null) {
      return false;
    }
    if (op === 'home') {
      return meta.hasHome;
    }
    if (op === 'search') {
      return meta.hasSearch;
    }
    if (op === 'detail') {
      return meta.hasDetail;
    }
    if (op === 'cover') {
      return meta.hasCover;
    }
    if (op === 'lyric') {
      return meta.hasLyric;
    }
    if (op === 'download') {
      return meta.hasDownload;
    }
    return false;
  }

  /** 校验并保存 JavaScript 数据源脚本；返回空字符串表示成功。 */
  static async setScript(text: string): Promise<string> {
    if (text.trim().length === 0) {
      return '配置内容为空';
    }
    if (SourceManager.runner === null) {
      return '数据源引擎尚未就绪，请稍后重试';
    }
    let meta: SourceMeta;
    try {
      meta = await SourceManager.runner.loadSource(text);
    } catch (e) {
      return e instanceof Error ? e.message : '数据源脚本执行失败';
    }
    await PreferencesUtil.init(SourceManager.context as common.Context);
    await PreferencesUtil.setSourceScript(text);
    SourceManager.scriptText = text;
    SourceManager.meta = meta;
    return '';
  }

  static async clear(): Promise<void> {
    await PreferencesUtil.init(SourceManager.context as common.Context);
    await PreferencesUtil.setSourceScript('');
    SourceManager.scriptText = '';
    SourceManager.meta = null;
  }

  /** 通过 JavaScript 引擎调用当前数据源的指定能力，返回 JSON 字符串。 */
  static async invoke(op: string, payload: Record<string, Object>): Promise<string> {
    if (SourceManager.runner === null) {
      throw new Error('数据源引擎尚未就绪');
    }
    if (SourceManager.meta === null) {
      throw new Error('未配置数据源');
    }
    if (!SourceManager.hasCapability(op)) {
      throw new Error('当前数据源不支持 ' + op);
    }
    return SourceManager.runner.invoke(op, JSON.stringify(payload));
  }
}
