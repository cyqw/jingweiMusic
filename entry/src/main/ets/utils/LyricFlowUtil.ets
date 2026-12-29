import { SongItem } from '../model/SongItem';
import { SourceApi } from '../model/SourceApi';
import { SourceManager } from './SourceManager';

/** 匹配到的歌曲资源：歌词与封面。 */
export class LyricFlowResult {
  lrc: string = '';
  coverUrl: string = '';
}

function normalizeLabel(value: string): string {
  return value.trim().toLowerCase().replace(/[^\p{L}\p{N}]/gu, '');
}

/**
 * 本地歌曲歌词/封面补全：使用用户配置的数据源搜索并按标题匹配，
 * 再读取该歌曲详情页的歌词与封面。未配置数据源时不发起任何网络请求。
 */
export class LyricFlowUtil {
  private static stripTrackNumber(value: string): string {
    return value.replace(/^\d{1,4}[.、_\-\s]+/, '').trim();
  }

  static async searchSong(title: string, singer: string): Promise<LyricFlowResult> {
    const result: LyricFlowResult = new LyricFlowResult();
    if (!SourceManager.isConfigured()) {
      return result;
    }
    const cleanTitle: string = LyricFlowUtil.stripTrackNumber(title.trim());
    const cleanSinger: string = singer.trim();
    if (cleanTitle.length === 0) {
      return result;
    }
    const targetTitle: string = normalizeLabel(cleanTitle);
    const targetSinger: string = normalizeLabel(cleanSinger);
    try {
      const keyword: string = `${cleanTitle} ${cleanSinger}`.trim();
      let songs: SongItem[] = await SourceApi.search(keyword, 1);
      if (songs.length === 0 && cleanSinger.length > 0) {
        songs = await SourceApi.search(cleanTitle, 1);
      }
      let selected: SongItem | null = null;
      let fallback: SongItem | null = null;
      for (let i = 0; i < songs.length && i < 10; i++) {
        const item: SongItem = songs[i];
        const itemTitle: string = normalizeLabel(item.title);
        const itemSinger: string = normalizeLabel(item.singer);
        const titleMatch: boolean = itemTitle.length > 0 &&
          (itemTitle === targetTitle || itemTitle.indexOf(targetTitle) >= 0 ||
            targetTitle.indexOf(itemTitle) >= 0);
        if (!titleMatch) {
          continue;
        }
        if (targetSinger.length === 0 || itemSinger === targetSinger ||
          (itemSinger.length > 0 && itemSinger.indexOf(targetSinger) >= 0)) {
          selected = item;
          break;
        }
        if (fallback === null) {
          fallback = item;
        }
      }
      if (selected === null) {
        selected = fallback;
      }
      if (selected === null) {
        return result;
      }
      result.coverUrl = selected.coverUrl;
      const meta = await SourceApi.fetchSongMeta(selected);
      if (meta.coverUrl.length > 0) {
        result.coverUrl = meta.coverUrl;
      }
      result.lrc = meta.lrc;
      return result;
    } catch (e) {
      console.warn('lyricflow search failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      return result;
    }
  }
}
