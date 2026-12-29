import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

const STORE_NAME: string = 'jingwei_settings';
/** 旧版存储名，仅用于首次启动时一次性迁移已保存的用户配置。 */
const LEGACY_STORE_NAME: string = 'gequhai_settings';
const KEY_DOWNLOAD_PATH: string = 'download_path';
const KEY_QUARK_COOKIE: string = 'quark_cookie';
const KEY_DOWNLOAD_ITEMS: string = 'download_items';
const KEY_LAST_PLAYED_KEY: string = 'last_played_key';
const KEY_LOOP_MODE: string = 'loop_mode';
const BG_TRANSFORM_PREFIX: string = 'bg_transform:';
const KEY_SOURCE_SCRIPT: string = 'source_script';
const KEY_KNOCK_SHARE_ENABLED: string = 'knock_share_enabled';

/** 详情页背景图的缩放与位移记录。 */
export interface BackgroundTransform {
  scale: number;
  offsetX: number;
  offsetY: number;
}

interface RawBackgroundTransform {
  scale: number;
  offsetX: number;
  offsetY: number;
}

export class PreferencesUtil {
  private static pref: preferences.Preferences | null = null;
  private static initPromise: Promise<void> | null = null;

  static async init(context: common.Context): Promise<void> {
    if (PreferencesUtil.initPromise !== null) {
      return PreferencesUtil.initPromise;
    }
    PreferencesUtil.initPromise = PreferencesUtil.doInit(context);
    return PreferencesUtil.initPromise;
  }

  private static async doInit(context: common.Context): Promise<void> {
    if (!PreferencesUtil.pref) {
      const pref = await preferences.getPreferences(context, STORE_NAME);
      PreferencesUtil.pref = pref;
      await PreferencesUtil.migrateLegacyStore(context, pref);
    }
  }

  /** 把旧存储中的键值一次性迁移到新存储（不覆盖新存储已有值），迁移后清空旧存储。 */
  private static async migrateLegacyStore(context: common.Context,
    target: preferences.Preferences): Promise<void> {
    try {
      const legacy = await preferences.getPreferences(context, LEGACY_STORE_NAME);
      const all = legacy.getAllSync() as Record<string, preferences.ValueType>;
      const keys: string[] = Object.keys(all);
      if (keys.length === 0) {
        return;
      }
      for (const key of keys) {
        const exists: boolean = await target.has(key);
        const value: preferences.ValueType = all[key];
        if (!exists && value !== undefined && value !== null) {
          target.putSync(key, value);
        }
      }
      await target.flush();
      legacy.clearSync();
      await legacy.flush();
    } catch (e) {
      console.warn('migrate legacy preferences failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  static async getDownloadPath(defaultPath: string): Promise<string> {
    if (!PreferencesUtil.pref) {
      return defaultPath;
    }
    const value = await PreferencesUtil.pref.get(KEY_DOWNLOAD_PATH, defaultPath);
    return value as string;
  }

  static async setDownloadPath(path: string): Promise<void> {
    if (!PreferencesUtil.pref) {
      return;
    }
    await PreferencesUtil.pref.put(KEY_DOWNLOAD_PATH, path);
    await PreferencesUtil.pref.flush();
  }

  static async getQuarkCookie(): Promise<string> {
    if (!PreferencesUtil.pref) {
      return '';
    }
    const value = await PreferencesUtil.pref.get(KEY_QUARK_COOKIE, '');
    return value as string;
  }

  static async setQuarkCookie(cookie: string): Promise<void> {
    if (!PreferencesUtil.pref) {
      return;
    }
    await PreferencesUtil.pref.put(KEY_QUARK_COOKIE, cookie);
    await PreferencesUtil.pref.flush();
  }

  /** 碰一碰传歌开关，默认开启。 */
  static async getKnockShareEnabled(): Promise<boolean> {
    if (!PreferencesUtil.pref) {
      return true;
    }
    const value = await PreferencesUtil.pref.get(KEY_KNOCK_SHARE_ENABLED, true);
    return value as boolean;
  }

  static async setKnockShareEnabled(enabled: boolean): Promise<void> {
    if (!PreferencesUtil.pref) {
      return;
    }
    await PreferencesUtil.pref.put(KEY_KNOCK_SHARE_ENABLED, enabled);
    await PreferencesUtil.pref.flush();
  }

  static async getDownloadItems(): Promise<string> {
    if (!PreferencesUtil.pref) {
      return '';
    }
    const value = await PreferencesUtil.pref.get(KEY_DOWNLOAD_ITEMS, '');
    return value as string;
  }

  static async setDownloadItems(json: string): Promise<void> {
    if (!PreferencesUtil.pref) {
      return;
    }
    await PreferencesUtil.pref.put(KEY_DOWNLOAD_ITEMS, json);
    await PreferencesUtil.pref.flush();
  }

  static async getLastPlayedKey(): Promise<string> {
    if (!PreferencesUtil.pref) {
      return '';
    }
    const value = await PreferencesUtil.pref.get(KEY_LAST_PLAYED_KEY, '');
    return value as string;
  }

  static async setLastPlayedKey(key: string): Promise<void> {
    if (!PreferencesUtil.pref) {
      return;
    }
    await PreferencesUtil.pref.put(KEY_LAST_PLAYED_KEY, key);
    await PreferencesUtil.pref.flush();
  }

  static async getLoopMode(): Promise<string> {
    if (!PreferencesUtil.pref) {
      return 'sequence';
    }
    const value = await PreferencesUtil.pref.get(KEY_LOOP_MODE, 'sequence');
    return value as string;
  }

  static async setLoopMode(mode: string): Promise<void> {
    if (!PreferencesUtil.pref) {
      return;
    }
    await PreferencesUtil.pref.put(KEY_LOOP_MODE, mode);
    await PreferencesUtil.pref.flush();
  }

  static async getSourceScript(): Promise<string> {
    if (!PreferencesUtil.pref) {
      return '';
    }
    const value = await PreferencesUtil.pref.get(KEY_SOURCE_SCRIPT, '');
    return value as string;
  }

  static async setSourceScript(script: string): Promise<void> {
    if (!PreferencesUtil.pref) {
      return;
    }
    await PreferencesUtil.pref.put(KEY_SOURCE_SCRIPT, script);
    await PreferencesUtil.pref.flush();
  }

  /** 读取某首歌上次记录的背景图缩放与位置，没有记录时返回 null。 */
  static async getBackgroundTransform(songKey: string): Promise<BackgroundTransform | null> {
    if (!PreferencesUtil.pref || songKey.length === 0) {
      return null;
    }
    const raw = await PreferencesUtil.pref.get(BG_TRANSFORM_PREFIX + songKey, '');
    const text = raw as string;
    if (text.length === 0) {
      return null;
    }
    try {
      const parsed = JSON.parse(text) as RawBackgroundTransform;
      const scale = typeof parsed.scale === 'number' ? parsed.scale : 1;
      const offsetX = typeof parsed.offsetX === 'number' ? parsed.offsetX : 0;
      const offsetY = typeof parsed.offsetY === 'number' ? parsed.offsetY : 0;
      const result: BackgroundTransform = { scale: scale, offsetX: offsetX, offsetY: offsetY };
      return result;
    } catch (e) {
      console.warn('parse background transform failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      return null;
    }
  }

  /** 记录某首歌背景图的缩放与位置。 */
  static async setBackgroundTransform(songKey: string, transform: BackgroundTransform): Promise<void> {
    if (!PreferencesUtil.pref || songKey.length === 0) {
      return;
    }
    const raw: RawBackgroundTransform = {
      scale: transform.scale,
      offsetX: transform.offsetX,
      offsetY: transform.offsetY
    };
    await PreferencesUtil.pref.put(BG_TRANSFORM_PREFIX + songKey, JSON.stringify(raw));
    await PreferencesUtil.pref.flush();
  }
}
