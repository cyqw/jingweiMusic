import { AudioTagReader, AudioTags } from '../utils/AudioTagReader';
import { PlaybackTrack } from './PlaybackTrack';

/** 返回 "123." 这类歌曲 ID 前缀的长度，没有前缀时返回 0。 */
function leadingSongIdLength(base: string): number {
  let index: number = 0;
  while (index < base.length && index < 8 && base.charCodeAt(index) >= 48 &&
    base.charCodeAt(index) <= 57) {
    index++;
  }
  return index > 0 && index < base.length && base.charCodeAt(index) === 46 ? index + 1 : 0;
}

/** 按第一个 "-" 拆分，兼容 " - " 与 "-" 两种写法。 */
function splitByDash(value: string): string[] {
  let separator: number = value.indexOf(' - ');
  let separatorLength: number = 3;
  if (separator < 0) {
    separator = value.indexOf('-');
    separatorLength = 1;
  }
  if (separator <= 0 || separator + separatorLength >= value.length) {
    return [];
  }
  return [
    value.substring(0, separator).trim(),
    value.substring(separator + separatorLength).trim()
  ];
}

/**
 * 从文件名解析标题与歌手。
 *
 * - 带数字 ID 前缀的文件：`3069.周传雄-黄昏.mp3`，格式为 `<歌曲ID>.<歌手>-<歌名>`
 * - 应用内下载及其它文件：`黄昏-周传雄.mp3`，格式为 `<歌名>-<歌手>`
 */
function parseSongName(fileName: string): string[] {
  const dot = fileName.lastIndexOf('.');
  const base = dot > 0 ? fileName.substring(0, dot) : fileName;
  const idLength: number = leadingSongIdLength(base);
  if (idLength > 0) {
    const rest: string = base.substring(idLength).trim();
    const parts: string[] = splitByDash(rest);
    if (parts.length === 2 && parts[1].length > 0) {
      // 带 ID 前缀的文件名是“歌手-歌名”，返回顺序仍然保持 [标题, 歌手]。
      return [parts[1], parts[0]];
    }
    const fallback: string = rest.length > 0 ? rest : base;
    return [fallback, ''];
  }

  const parts: string[] = splitByDash(base);
  if (parts.length === 2 && parts[0].length > 0) {
    return [parts[0], parts[1]];
  }
  return [base.trim().length > 0 ? base.trim() : fileName, ''];
}

/** 下载目录中扫描到的一首本地歌曲。 */
export class LocalSong implements PlaybackTrack {
  key: string = '';
  filePath: string = '';
  fileName: string = '';
  title: string = '';
  singer: string = '';
  album: string = '';
  albumArtist: string = '';
  track: string = '';
  year: string = '';
  genre: string = '';
  size: number = 0;
  modifiedTime: number = 0;
  coverUrl: string = '';
  /** 同目录同名封面图片路径。 */
  localCoverPath: string = '';
  /** 同目录同名 LRC 歌词文件路径。 */
  localLyricPath: string = '';
  isPlaying: boolean = false;

  constructor(filePath: string, fileName: string, size: number, modifiedTime: number, readTags: boolean = true) {
    this.filePath = filePath;
    this.fileName = fileName;
    this.key = filePath;
    this.size = size;
    this.modifiedTime = modifiedTime;
    const parsed = parseSongName(fileName);
    // 优先使用 MP3/FLAC 标签中的歌名与歌手，没有标签时再回退到文件名。
    if (readTags) {
      const tags: AudioTags = AudioTagReader.read(filePath, size, modifiedTime);
      this.title = tags.title.length > 0 ? tags.title : parsed[0];
      this.singer = tags.artist.length > 0 ? tags.artist : parsed[1];
      this.album = tags.album;
      this.albumArtist = tags.albumArtist;
      this.track = tags.track;
      this.year = tags.year;
      this.genre = tags.genre;
    } else {
      this.title = parsed[0];
      this.singer = parsed[1];
    }
  }

  /** 复制已有歌曲信息（不重新读取标签），用于仅更新封面等轻量场景。 */
  static copyWithCover(source: LocalSong, coverUrl: string): LocalSong {
    const copy = new LocalSong(source.filePath, source.fileName, source.size, source.modifiedTime, false);
    copy.key = source.key;
    copy.title = source.title;
    copy.singer = source.singer;
    copy.album = source.album;
    copy.albumArtist = source.albumArtist;
    copy.track = source.track;
    copy.year = source.year;
    copy.genre = source.genre;
    copy.coverUrl = coverUrl;
    copy.localCoverPath = source.localCoverPath;
    copy.localLyricPath = source.localLyricPath;
    copy.isPlaying = source.isPlaying;
    return copy;
  }
}
