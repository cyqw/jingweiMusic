import { fileIo as fs } from '@kit.CoreFileKit';

/**
 * 桌面卡片展示所需的播放状态。
 * 卡片进程与主应用进程相互独立，状态通过应用沙箱内的 JSON 文件共享。
 */
export interface CardPlaybackState {
  title: string;
  singer: string;
  playing: boolean;
  currentLyric: string;
  nextLyric: string;
}

interface RawCardPlaybackState {
  title?: string;
  singer?: string;
  playing?: boolean;
  currentLyric?: string;
  nextLyric?: string;
}

const STATE_FILE: string = 'music_card_state.json';
const FORM_IDS_FILE: string = 'music_card_form_ids.json';

function readText(path: string): string {
  try {
    if (!fs.accessSync(path)) {
      return '';
    }
    return fs.readTextSync(path);
  } catch (e) {
    console.warn('read card file failed: ' +
      (e instanceof Error ? e.message : JSON.stringify(e)));
    return '';
  }
}

function writeText(path: string, text: string): void {
  let file: fs.File | null = null;
  try {
    file = fs.openSync(path,
      fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, text);
  } catch (e) {
    console.warn('write card file failed: ' +
      (e instanceof Error ? e.message : JSON.stringify(e)));
  } finally {
    if (file !== null) {
      try {
        fs.closeSync(file);
      } catch (e) {
        console.warn('close card file failed: ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
  }
}

/** 卡片状态与卡片实例 id 的沙箱存储（主应用与卡片进程共用）。 */
export class CardStateStore {
  static emptyState(): CardPlaybackState {
    const state: CardPlaybackState = {
      title: '',
      singer: '',
      playing: false,
      currentLyric: '',
      nextLyric: ''
    };
    return state;
  }

  static read(filesDir: string): CardPlaybackState {
    const text = readText(`${filesDir}/${STATE_FILE}`);
    if (text.length === 0) {
      return CardStateStore.emptyState();
    }
    try {
      const parsed = JSON.parse(text) as RawCardPlaybackState;
      const state: CardPlaybackState = {
        title: typeof parsed.title === 'string' ? parsed.title : '',
        singer: typeof parsed.singer === 'string' ? parsed.singer : '',
        playing: parsed.playing === true,
        currentLyric: typeof parsed.currentLyric === 'string' ? parsed.currentLyric : '',
        nextLyric: typeof parsed.nextLyric === 'string' ? parsed.nextLyric : ''
      };
      return state;
    } catch (e) {
      console.warn('parse card state failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      return CardStateStore.emptyState();
    }
  }

  static write(filesDir: string, state: CardPlaybackState): void {
    writeText(`${filesDir}/${STATE_FILE}`, JSON.stringify(state));
  }

  static readFormIds(filesDir: string): string[] {
    const text = readText(`${filesDir}/${FORM_IDS_FILE}`);
    if (text.length === 0) {
      return [];
    }
    try {
      const parsed = JSON.parse(text) as string[];
      if (Array.isArray(parsed)) {
        const ids: string[] = [];
        for (let i = 0; i < parsed.length; i++) {
          if (typeof parsed[i] === 'string' && parsed[i].length > 0) {
            ids.push(parsed[i]);
          }
        }
        return ids;
      }
    } catch (e) {
      console.warn('parse card form ids failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
    return [];
  }

  static addFormId(filesDir: string, formId: string): void {
    if (formId.length === 0) {
      return;
    }
    const ids = CardStateStore.readFormIds(filesDir);
    if (ids.indexOf(formId) < 0) {
      ids.push(formId);
      writeText(`${filesDir}/${FORM_IDS_FILE}`, JSON.stringify(ids));
    }
  }

  static removeFormId(filesDir: string, formId: string): void {
    const ids = CardStateStore.readFormIds(filesDir);
    const remain = ids.filter((id: string): boolean => id !== formId);
    writeText(`${filesDir}/${FORM_IDS_FILE}`, JSON.stringify(remain));
  }

  /** 转换为卡片绑定数据（统一字符串，避免类型转换差异）。 */
  static toFormRecord(state: CardPlaybackState): Record<string, string> {
    const title = state.title.length > 0 ? state.title : '未在播放';
    const singer = state.singer.length > 0 ? state.singer : '精卫音乐';
    const currentLyric = state.currentLyric.length > 0 ? state.currentLyric : title;
    const nextLyric = state.nextLyric.length > 0 ? state.nextLyric : '暂无歌词';
    const record: Record<string, string> = {
      'title': title,
      'singer': singer,
      'playing': state.playing ? '1' : '0',
      'currentLyric': currentLyric,
      'nextLyric': nextLyric
    };
    return record;
  }
}
