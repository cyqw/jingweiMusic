import { QuarkConfig } from '../config/ApiConfig';
import { QuarkParser } from '../utils/QuarkParser';
import { SourceManager } from '../utils/SourceManager';
import { DownloadInfo, HomeData, SongDetail, SongItem, SongMeta } from './SongItem';

/**
 * 页面与下载管理调用的统一入口：所有数据获取均通过 JavaScript 引擎执行用户配置的数据源脚本。
 */
export function pickQuarkShareUrl(mp3Share: string, flacShare: string, fileType: string): string {
  if (fileType === 'flac') {
    return flacShare || mp3Share;
  }
  return mp3Share || flacShare;
}

interface RawSongItem {
  id?: string | number;
  title?: string;
  singer?: string;
  playUrl?: string;
  coverUrl?: string;
}

interface RawSongDetail {
  id?: string;
  title?: string;
  singer?: string;
  playUrl?: string;
  coverUrl?: string;
  previewUrl?: string;
  lrc?: string;
  previewHeaders?: Record<string, string>;
}

interface RawDownloadResult {
  url?: string;
  shareUrl?: string;
  fileNameHint?: string;
  errorHint?: string;
  errorCode?: string;
}

function asString(value: Object | null | undefined): string {
  if (value === undefined || value === null) {
    return '';
  }
  if (typeof value === 'string') {
    return value;
  }
  if (typeof value === 'number' || typeof value === 'boolean') {
    return `${value}`;
  }
  return '';
}

function normalizeSongItem(raw: RawSongItem): SongItem {
  const id: string = asString(raw.id);
  const title: string = asString(raw.title);
  const singer: string = asString(raw.singer);
  const playUrl: string = asString(raw.playUrl);
  const coverUrl: string = asString(raw.coverUrl);
  return { id: id.length > 0 ? id : playUrl, title: title, singer: singer, playUrl: playUrl, coverUrl: coverUrl };
}

function parseSongList(json: string): SongItem[] {
  const rawList: RawSongItem[] = JSON.parse(json) as RawSongItem[];
  const result: SongItem[] = [];
  if (!Array.isArray(rawList)) {
    return result;
  }
  for (let i = 0; i < rawList.length; i++) {
    const item: SongItem = normalizeSongItem(rawList[i]);
    if (item.title.length > 0) {
      result.push(item);
    }
  }
  return result;
}

function parseString(json: string): string {
  const value: Object | null = JSON.parse(json) as Object | null;
  return asString(value);
}

function songPayload(song: SongItem): Record<string, Object> {
  const payload: Record<string, Object> = {
    'id': song.id,
    'title': song.title,
    'singer': song.singer,
    'playUrl': song.playUrl,
    'coverUrl': song.coverUrl
  };
  return payload;
}

export class SourceApi {
  /** 首页 HTML 页面（脚本未提供 home 能力时返回空字符串，界面会隐藏首页 Tab）。 */
  static async fetchHomeHtml(): Promise<string> {
    if (!SourceManager.isConfigured() || !SourceManager.hasCapability('home')) {
      return '';
    }
    const raw: string = await SourceManager.invoke('home', {});
    return parseString(raw);
  }

  /** 兼容旧调用：首页 HTML 不再拆分为关键词数组。 */
  static async fetchHomeData(): Promise<HomeData> {
    return { latest: [], hotKeywords: [], hotSingers: [] };
  }

  static async fetchCoverUrl(song: SongItem): Promise<string> {
    if (!SourceManager.isConfigured()) {
      return '';
    }
    if (SourceManager.hasCapability('cover')) {
      const payload: Record<string, Object> = { 'song': songPayload(song) };
      const cover: string = parseString(await SourceManager.invoke('cover', payload));
      if (cover.length > 0) {
        return cover;
      }
    }
    if (SourceManager.hasCapability('detail')) {
      const payload: Record<string, Object> = {
        'song': songPayload(song),
        'quarkCookie': '',
        'fileType': 'mp3'
      };
      const raw: RawSongDetail = JSON.parse(await SourceManager.invoke('detail', payload)) as RawSongDetail;
      return asString(raw.coverUrl);
    }
    return song.coverUrl;
  }

  static async fetchSongMeta(song: SongItem): Promise<SongMeta> {
    const meta: SongMeta = { coverUrl: song.coverUrl, lrc: '' };
    if (!SourceManager.isConfigured()) {
      return meta;
    }
    if (SourceManager.hasCapability('detail')) {
      const payload: Record<string, Object> = {
        'song': songPayload(song),
        'quarkCookie': '',
        'fileType': 'mp3'
      };
      try {
        const raw: RawSongDetail = JSON.parse(await SourceManager.invoke('detail', payload)) as RawSongDetail;
        const cover: string = asString(raw.coverUrl);
        const lrc: string = asString(raw.lrc);
        if (cover.length > 0) {
          meta.coverUrl = cover;
        }
        if (lrc.length > 0) {
          meta.lrc = lrc;
        }
      } catch (e) {
        console.warn('source detail for meta failed: ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
    if (SourceManager.hasCapability('cover')) {
      try {
        const payload: Record<string, Object> = { 'song': songPayload(song) };
        const cover: string = parseString(await SourceManager.invoke('cover', payload));
        if (cover.length > 0) {
          meta.coverUrl = cover;
        }
      } catch (e) {
        console.warn('source cover failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
    if (SourceManager.hasCapability('lyric')) {
      try {
        const payload: Record<string, Object> = { 'song': songPayload(song) };
        const lrc: string = parseString(await SourceManager.invoke('lyric', payload));
        if (lrc.length > 0) {
          meta.lrc = lrc;
        }
      } catch (e) {
        console.warn('source lyric failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
    return meta;
  }

  static async getSongDetail(song: SongItem, quarkCookie: string = '',
    fileType: string = 'mp3'): Promise<SongDetail> {
    const detail: SongDetail = {
      id: song.id,
      title: song.title,
      singer: song.singer,
      playUrl: song.playUrl,
      coverUrl: song.coverUrl,
      previewUrl: '',
      lrc: '',
      previewHeaders: {}
    };
    if (!SourceManager.isConfigured()) {
      return detail;
    }
    if (SourceManager.hasCapability('detail')) {
      try {
        const payload: Record<string, Object> = {
          'song': songPayload(song),
          'quarkCookie': quarkCookie,
          'fileType': fileType
        };
        const raw: RawSongDetail = JSON.parse(await SourceManager.invoke('detail', payload)) as RawSongDetail;
        const id: string = asString(raw.id);
        const title: string = asString(raw.title);
        const singer: string = asString(raw.singer);
        const playUrl: string = asString(raw.playUrl);
        const cover: string = asString(raw.coverUrl);
        const preview: string = asString(raw.previewUrl);
        const lrc: string = asString(raw.lrc);
        if (id.length > 0) {
          detail.id = id;
        }
        if (title.length > 0) {
          detail.title = title;
        }
        if (singer.length > 0) {
          detail.singer = singer;
        }
        if (playUrl.length > 0) {
          detail.playUrl = playUrl;
        }
        if (cover.length > 0) {
          detail.coverUrl = cover;
        }
        if (preview.length > 0) {
          detail.previewUrl = preview;
        }
        detail.lrc = lrc;
        if (raw.previewHeaders !== undefined && raw.previewHeaders !== null) {
          detail.previewHeaders = raw.previewHeaders;
        }
      } catch (e) {
        console.warn('source detail failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
    if (detail.coverUrl.length === 0 && SourceManager.hasCapability('cover')) {
      try {
        detail.coverUrl = await SourceApi.fetchCoverUrl(song);
      } catch (e) {
        console.warn('source cover fallback failed: ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
    if (detail.lrc.length === 0 && SourceManager.hasCapability('lyric')) {
      try {
        const payload: Record<string, Object> = { 'song': songPayload(song) };
        const lrc: string = parseString(await SourceManager.invoke('lyric', payload));
        if (lrc.length > 0) {
          detail.lrc = lrc;
        }
      } catch (e) {
        console.warn('source lyric fallback failed: ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
    if (detail.previewUrl.length === 0 && SourceManager.hasCapability('download')) {
      const info: DownloadInfo = await SourceApi.getDownloadInfo(song.playUrl, song.id,
        quarkCookie, fileType);
      if (info.url.length > 0 && info.url.startsWith('http')) {
        detail.previewUrl = info.url;
        if (info.downloadHeaders !== undefined) {
          detail.previewHeaders = info.downloadHeaders;
        }
      }
    }
    return detail;
  }

  static async search(keyword: string, page: number = 1): Promise<SongItem[]> {
    if (!SourceManager.isConfigured() || !SourceManager.hasCapability('search')) {
      return [];
    }
    const payload: Record<string, Object> = { 'keyword': keyword, 'page': page };
    const raw: string = await SourceManager.invoke('search', payload);
    return parseSongList(raw);
  }

  static async getDownloadInfo(playUrl: string, id: string, quarkCookie: string = '',
    fileType: string = 'mp3'): Promise<DownloadInfo> {
    const info: DownloadInfo = { url: '', isQuarkShare: false, quarkShareUrl: '' };
    if (!SourceManager.isConfigured()) {
      info.errorHint = '未配置数据源';
      return info;
    }
    if (!SourceManager.hasCapability('download')) {
      info.errorHint = '当前数据源不支持下载';
      return info;
    }
    const song: Record<string, Object> = {
      'id': id,
      'title': '',
      'singer': '',
      'playUrl': playUrl,
      'coverUrl': ''
    };
    const payload: Record<string, Object> = {
      'song': song,
      'quarkCookie': quarkCookie,
      'fileType': fileType
    };
    let raw: RawDownloadResult;
    try {
      raw = JSON.parse(await SourceManager.invoke('download', payload)) as RawDownloadResult;
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : JSON.stringify(e);
      console.warn('source download failed: ' + msg);
      info.errorHint = msg.length > 0 ? msg : '获取下载链接失败';
      return info;
    }
    let directUrl: string = asString(raw.url);
    let shareUrl: string = asString(raw.shareUrl);
    if (directUrl.indexOf(QuarkConfig.SHARE_MARK) >= 0) {
      if (shareUrl.length === 0) {
        shareUrl = directUrl;
      }
      directUrl = '';
    }
    if (raw.errorHint !== undefined && raw.errorHint.length > 0 && directUrl.length === 0 &&
      shareUrl.length === 0) {
      info.errorHint = raw.errorHint;
      info.errorCode = raw.errorCode;
      return info;
    }
    if (directUrl.length > 0) {
      info.url = directUrl;
      info.quarkShareUrl = shareUrl;
      if (raw.fileNameHint !== undefined) {
        info.fileNameHint = raw.fileNameHint;
      }
      return info;
    }
    if (shareUrl.length === 0) {
      return info;
    }
    info.quarkShareUrl = shareUrl;
    try {
      const resolved = await QuarkParser.resolveShare(shareUrl, quarkCookie);
      if (resolved.downloadUrl.length > 0) {
        const headers: Record<string, string> = {
          'User-Agent': resolved.userAgent,
          'Referer': QuarkConfig.REFERER
        };
        if (resolved.cookie.length > 0) {
          headers['Cookie'] = resolved.cookie;
        }
        return {
          url: resolved.downloadUrl,
          isQuarkShare: false,
          quarkShareUrl: shareUrl,
          fileNameHint: resolved.fileName,
          downloadHeaders: headers
        };
      }
    } catch (e) {
      let msg: string = e instanceof Error ? e.message : JSON.stringify(e);
      let code: string = '';
      if (msg.indexOf('QUARK_LOGIN_REQUIRED') >= 0) {
        code = 'QUARK_LOGIN_REQUIRED';
        msg = '需要登录夸克网盘才能下载，请扫码登录后重试';
      } else if (msg.indexOf('QUARK_AUTH_EXPIRED') >= 0) {
        code = 'QUARK_AUTH_EXPIRED';
        msg = '夸克登录已过期，请扫码重新登录后重试';
      }
      console.warn('Quark resolve failed: ' + msg);
      return { url: '', isQuarkShare: true, quarkShareUrl: shareUrl, errorHint: msg, errorCode: code };
    }
    return { url: '', isQuarkShare: true, quarkShareUrl: shareUrl, errorHint: '夸克链接解析失败' };
  }

  static async getDownloadUrl(playUrl: string, id: string, quarkCookie: string = '',
    fileType: string = 'mp3'): Promise<string> {
    const info: DownloadInfo = await SourceApi.getDownloadInfo(playUrl, id, quarkCookie, fileType);
    return info.url;
  }
}
