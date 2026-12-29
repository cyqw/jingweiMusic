import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';

/** 音频文件中的标准标签字段。 */
export interface AudioTags {
  title: string;
  artist: string;
  album: string;
  albumArtist: string;
  track: string;
  year: string;
  genre: string;
}

interface TagCacheEntry {
  size: number;
  modifiedTime: number;
  tags: AudioTags;
}

const MAX_ID3_TAG_BYTES: number = 8 * 1024 * 1024;
const FIRST_READ_BYTES: number = 256 * 1024;
const MAX_FLAC_METADATA_BYTES: number = 2 * 1024 * 1024;

function emptyTags(): AudioTags {
  return { title: '', artist: '', album: '', albumArtist: '', track: '', year: '', genre: '' };
}

function asciiAt(bytes: Uint8Array, offset: number, length: number): string {
  let text: string = '';
  for (let i: number = 0; i < length && offset + i < bytes.length; i++) {
    text += String.fromCharCode(bytes[offset + i]);
  }
  return text;
}

function readUint32BE(bytes: Uint8Array, offset: number): number {
  return (((bytes[offset] & 0xff) << 24) | ((bytes[offset + 1] & 0xff) << 16) |
    ((bytes[offset + 2] & 0xff) << 8) | (bytes[offset + 3] & 0xff)) >>> 0;
}

function readUint32LE(bytes: Uint8Array, offset: number): number {
  return ((bytes[offset] & 0xff) | ((bytes[offset + 1] & 0xff) << 8) |
    ((bytes[offset + 2] & 0xff) << 16) | ((bytes[offset + 3] & 0xff) << 24)) >>> 0;
}

/** ID3v2 标签大小使用 7 位 syncsafe 编码。 */
function readSyncsafe(bytes: Uint8Array, offset: number): number {
  return (((bytes[offset] & 0x7f) << 21) | ((bytes[offset + 1] & 0x7f) << 14) |
    ((bytes[offset + 2] & 0x7f) << 7) | (bytes[offset + 3] & 0x7f)) >>> 0;
}

function hasCjk(text: string): boolean {
  for (let i: number = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    if ((code >= 0x3400 && code <= 0x4dbf) || (code >= 0x4e00 && code <= 0x9fff) ||
      (code >= 0xf900 && code <= 0xfaff)) {
      return true;
    }
  }
  return false;
}

function decodeWith(encoding: string, bytes: Uint8Array, fatal: boolean = false): string {
  try {
    const decoder: util.TextDecoder = util.TextDecoder.create(encoding, { fatal: fatal });
    return decoder.decodeToString(bytes);
  } catch (e) {
    return '';
  }
}

function trimText(value: string): string {
  return value.replace(/\u0000+$/g, '').trim();
}

/** 解码后包含替换字符说明编码判断错误，应当视为无效文本。 */
function isValidText(value: string): boolean {
  return value.indexOf('\uFFFD') < 0 && value.indexOf('\u0000') < 0;
}

/**
 * 解码 ID3 文本帧。
 * 编码字节 0 名义上是 ISO-8859-1，但国内很多 MP3 实际写的是 UTF-8 或 GBK，
 * 因此依次尝试 UTF-8、GBK，最后回退到 ISO-8859-1。
 */
function decodeLegacyText(bytes: Uint8Array): string {
  let end: number = bytes.length;
  while (end > 0 && bytes[end - 1] === 0) {
    end--;
  }
  if (end === 0) {
    return '';
  }
  const data: Uint8Array = bytes.subarray(0, end);
  let hasHighByte: boolean = false;
  for (let i: number = 0; i < data.length; i++) {
    if (data[i] >= 0x80) {
      hasHighByte = true;
      break;
    }
  }
  if (!hasHighByte) {
    return trimText(decodeWith('utf-8', data));
  }
  const utf8: string = decodeWith('utf-8', data, true);
  if (utf8.length > 0) {
    return trimText(utf8);
  }
  const gbk: string = decodeWith('gbk', data);
  if (hasCjk(gbk) && isValidText(gbk)) {
    return trimText(gbk);
  }
  const fallback: string = trimText(decodeWith('iso-8859-1', data));
  return isValidText(fallback) ? fallback : '';
}

/** 解码 ID3v2 文本帧内容（首字节为编码方式）。 */
function decodeTextFrame(data: Uint8Array): string {
  if (data.length === 0) {
    return '';
  }
  const encoding: number = data[0];
  const body: Uint8Array = data.subarray(1);
  if (encoding === 0) {
    return decodeLegacyText(body);
  }
  if (encoding === 1) {
    // UTF-16；无 BOM 时尝试两种字节序，取没有乱码的一种。
    let text: string = '';
    let be: boolean = body.length >= 2 && body[0] === 0xfe && body[1] === 0xff;
    let le: boolean = body.length >= 2 && body[0] === 0xff && body[1] === 0xfe;
    if (be) {
      text = decodeWith('utf-16be', body);
    } else if (le) {
      text = decodeWith('utf-16le', body);
    } else {
      const asLe: string = trimText(decodeWith('utf-16le', body).replace(/^\uFEFF/, ''));
      if (isValidText(asLe)) {
        text = asLe;
      } else {
        text = decodeWith('utf-16be', body);
      }
    }
    const cleaned: string = trimText(text.replace(/^\uFEFF/, ''));
    return isValidText(cleaned) ? cleaned : '';
  }
  if (encoding === 2) {
    const text: string = trimText(decodeWith('utf-16be', body));
    return isValidText(text) ? text : '';
  }
  const utf8: string = trimText(decodeWith('utf-8', body));
  return isValidText(utf8) ? utf8 : '';
}

function applyTag(tags: AudioTags, id: string, value: string): void {
  if (value.length === 0) {
    return;
  }
  if (id === 'TIT2' || id === 'TT2') {
    if (tags.title.length === 0) {
      tags.title = value;
    }
  } else if (id === 'TPE1' || id === 'TP1') {
    if (tags.artist.length === 0) {
      tags.artist = value;
    }
  } else if (id === 'TALB' || id === 'TAL') {
    if (tags.album.length === 0) {
      tags.album = value;
    }
  } else if (id === 'TPE2' || id === 'TP2') {
    if (tags.albumArtist.length === 0) {
      tags.albumArtist = value;
    }
  } else if (id === 'TRCK' || id === 'TRK') {
    if (tags.track.length === 0) {
      tags.track = value;
    }
  } else if (id === 'TYER' || id === 'TYE' || id === 'TDRC') {
    if (tags.year.length === 0) {
      tags.year = value;
    }
  } else if (id === 'TCON' || id === 'TCO') {
    if (tags.genre.length === 0) {
      tags.genre = value;
    }
  }
}

/** 解析 ID3v2 帧区域（不含 10 字节标签头）。 */
function parseId3v2Frames(body: Uint8Array, version: number, flags: number,
  tags: AudioTags): void {
  let offset: number = 0;
  // 扩展头：v2.3 的长度不包含自身 4 字节，v2.4 包含自身。
  if ((flags & 0x40) !== 0 && body.length >= 4) {
    if (version === 4) {
      offset = readSyncsafe(body, 0);
    } else {
      offset = 4 + readUint32BE(body, 0);
    }
    if (offset < 0 || offset >= body.length) {
      return;
    }
  }
  const headerSize: number = version === 2 ? 6 : 10;
  while (offset + headerSize <= body.length) {
    const first: number = body[offset];
    if (first === 0) {
      break;
    }
    let id: string = '';
    let size: number = 0;
    let frameHeaderSize: number = headerSize;
    let frameFlags: number = 0;
    if (version === 2) {
      id = asciiAt(body, offset, 3);
      size = ((body[offset + 3] & 0xff) << 16) | ((body[offset + 4] & 0xff) << 8) |
        (body[offset + 5] & 0xff);
    } else {
      id = asciiAt(body, offset, 4);
      size = version === 4 ? readSyncsafe(body, offset + 4) :
        readUint32BE(body, offset + 4);
      frameFlags = ((body[offset + 8] & 0xff) << 8) | (body[offset + 9] & 0xff);
    }
    if (id.length < 3 || size <= 0) {
      break;
    }
    const dataStart: number = offset + frameHeaderSize;
    const dataEnd: number = dataStart + size;
    if (dataEnd > body.length) {
      break;
    }
    // 跳过压缩/加密帧，避免把二进制当成文本。
    const compressed: boolean = version === 3 ? (frameFlags & 0x0080) !== 0 :
      (frameFlags & 0x000c) !== 0;
    if (!compressed) {
      applyTag(tags, id, decodeTextFrame(body.subarray(dataStart, dataEnd)));
    }
    offset = dataEnd;
  }
}

/** 解析 FLAC 的 VORBIS_COMMENT 元数据块。 */
function parseVorbisComment(block: Uint8Array, tags: AudioTags): void {
  let offset: number = 0;
  if (block.length < 8) {
    return;
  }
  const vendorLength: number = readUint32LE(block, 0);
  offset = 4 + vendorLength;
  if (offset + 4 > block.length) {
    return;
  }
  const count: number = readUint32LE(block, offset);
  offset += 4;
  for (let i: number = 0; i < count && offset + 4 <= block.length; i++) {
    const length: number = readUint32LE(block, offset);
    offset += 4;
    if (length <= 0 || offset + length > block.length) {
      break;
    }
    const entry: string = decodeWith('utf-8', block.subarray(offset, offset + length));
    offset += length;
    const separator: number = entry.indexOf('=');
    if (separator <= 0) {
      continue;
    }
    const key: string = entry.substring(0, separator).toUpperCase();
    const value: string = trimText(entry.substring(separator + 1));
    if (key === 'TITLE') {
      applyTag(tags, 'TIT2', value);
    } else if (key === 'ARTIST') {
      applyTag(tags, 'TPE1', value);
    } else if (key === 'ALBUM') {
      applyTag(tags, 'TALB', value);
    } else if (key === 'ALBUMARTIST') {
      applyTag(tags, 'TPE2', value);
    } else if (key === 'TRACKNUMBER') {
      applyTag(tags, 'TRCK', value);
    } else if (key === 'DATE' || key === 'YEAR') {
      applyTag(tags, 'TYER', value);
    } else if (key === 'GENRE') {
      applyTag(tags, 'TCON', value);
    }
  }
}

/**
 * 读取本地音频文件的标签信息。
 *
 * 支持 MP3 的 ID3v2/ID3v1 和 FLAC 的 Vorbis Comment；
 * 读取失败或没有标签时返回空字段，由调用方回退到文件名解析。
 */
export class AudioTagReader {
  private static cache: Map<string, TagCacheEntry> = new Map<string, TagCacheEntry>();

  /** 清除指定文件的标签缓存（文件被改写或重命名后调用）。 */
  static invalidate(filePath: string): void {
    AudioTagReader.cache.delete(filePath);
  }

  static read(filePath: string, size: number = -1, modifiedTime: number = -1): AudioTags {
    if (!filePath) {
      return emptyTags();
    }
    let fileSize: number = size;
    let fileMtime: number = modifiedTime;
    try {
      if (fileSize < 0 || fileMtime < 0) {
        const stat = fs.statSync(filePath);
        fileSize = stat.size;
        fileMtime = stat.mtime;
      }
    } catch (e) {
      return emptyTags();
    }
    const cached: TagCacheEntry | undefined = AudioTagReader.cache.get(filePath);
    if (cached !== undefined && cached.size === fileSize && cached.modifiedTime === fileMtime) {
      return cached.tags;
    }

    let tags: AudioTags = emptyTags();
    let file: fs.File | null = null;
    try {
      file = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
      tags = AudioTagReader.readId3(file, fileSize);
      if (tags.title.length === 0 && tags.artist.length === 0) {
        tags = AudioTagReader.readFlac(file, fileSize);
      }
    } catch (e) {
      tags = emptyTags();
    } finally {
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (e) {
          // 忽略关闭失败。
        }
      }
    }
    AudioTagReader.cache.set(filePath, {
      size: fileSize,
      modifiedTime: fileMtime,
      tags: tags
    });
    return tags;
  }

  private static readAt(file: fs.File, position: number, length: number): Uint8Array {
    if (length <= 0) {
      return new Uint8Array(0);
    }
    const buffer = new ArrayBuffer(length);
    const read: number = fs.readSync(file.fd, buffer, { offset: position, length: length });
    return new Uint8Array(buffer, 0, read);
  }

  private static readId3(file: fs.File, fileSize: number): AudioTags {
    const tags: AudioTags = emptyTags();
    if (fileSize <= 10) {
      return tags;
    }
    const header: Uint8Array = AudioTagReader.readAt(file, 0, 10);
    if (header.length < 10 || asciiAt(header, 0, 3) !== 'ID3') {
      return AudioTagReader.readId3v1(file, fileSize, tags);
    }
    const version: number = header[3];
    if (version !== 2 && version !== 3 && version !== 4) {
      return AudioTagReader.readId3v1(file, fileSize, tags);
    }
    const flags: number = header[5];
    const tagSize: number = readSyncsafe(header, 6);
    const available: number = Math.min(tagSize, fileSize - 10, MAX_ID3_TAG_BYTES);
    if (available <= 0) {
      return AudioTagReader.readId3v1(file, fileSize, tags);
    }
    const firstLength: number = Math.min(available, FIRST_READ_BYTES);
    let body: Uint8Array = AudioTagReader.readAt(file, 10, firstLength);
    parseId3v2Frames(body, version, flags, tags);
    // 文本帧通常位于标签前部；只有确实没找到时才继续读取剩余部分，避免读入大封面。
    if (available > firstLength && (tags.title.length === 0 || tags.artist.length === 0)) {
      body = AudioTagReader.readAt(file, 10, available);
      parseId3v2Frames(body, version, flags, tags);
    }
    if (tags.title.length === 0 || tags.artist.length === 0) {
      AudioTagReader.readId3v1(file, fileSize, tags);
    }
    return tags;
  }

  /** ID3v1 位于文件末尾 128 字节，常用于老 MP3，作为 ID3v2 的补充。 */
  private static readId3v1(file: fs.File, fileSize: number, tags: AudioTags): AudioTags {
    if (fileSize < 128) {
      return tags;
    }
    const tail: Uint8Array = AudioTagReader.readAt(file, fileSize - 128, 128);
    if (tail.length < 128 || asciiAt(tail, 0, 3) !== 'TAG') {
      return tags;
    }
    const title: string = decodeLegacyText(tail.subarray(3, 33));
    const artist: string = decodeLegacyText(tail.subarray(33, 63));
    const year: string = decodeLegacyText(tail.subarray(93, 97));
    applyTag(tags, 'TIT2', title);
    applyTag(tags, 'TPE1', artist);
    applyTag(tags, 'TYER', year);
    return tags;
  }

  private static readFlac(file: fs.File, fileSize: number): AudioTags {
    if (fileSize <= 8) {
      return emptyTags();
    }
    const signature: Uint8Array = AudioTagReader.readAt(file, 0, 4);
    if (signature.length < 4 || asciiAt(signature, 0, 4) !== 'fLaC') {
      return emptyTags();
    }
    const tags: AudioTags = emptyTags();
    let offset: number = 4;
    while (offset + 4 <= fileSize && offset < MAX_FLAC_METADATA_BYTES) {
      const header: Uint8Array = AudioTagReader.readAt(file, offset, 4);
      if (header.length < 4) {
        break;
      }
      const last: boolean = (header[0] & 0x80) !== 0;
      const type: number = header[0] & 0x7f;
      const length: number = ((header[1] & 0xff) << 16) | ((header[2] & 0xff) << 8) |
        (header[3] & 0xff);
      offset += 4;
      if (length < 0 || offset + length > fileSize) {
        break;
      }
      if (type === 4) {
        const block: Uint8Array = AudioTagReader.readAt(file, offset, length);
        parseVorbisComment(block, tags);
      }
      offset += length;
      if (last) {
        break;
      }
    }
    return tags;
  }
}
