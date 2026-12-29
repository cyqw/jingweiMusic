import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';

/** 标准 MP3/FLAC 标签字段。 */
export interface TagFields {
  title: string;
  artist: string;
  album: string;
  albumArtist: string;
  track: string;
  year: string;
  genre: string;
}

/** 标签写入结果。 */
export interface TagWriteResult {
  ok: boolean;
  message: string;
}

/** FLAC 元数据块。 */
interface FlacBlock {
  type: number;
  data: Uint8Array;
}

/** 保留的 ID3 帧（未修改的帧原样写回，例如封面 APIC）。 */
interface Id3Frame {
  id: string;
  flags: number;
  data: Uint8Array;
}

const COPY_CHUNK: number = 512 * 1024;
const ID3_PADDING: number = 1024;
const MAX_FLAC_METADATA: number = 16 * 1024 * 1024;
const MAX_ID3_TAG: number = 16 * 1024 * 1024;

/** 由本应用重写的 ID3 帧，其余帧保留。 */
const REPLACED_ID3_IDS: string[] = ['TIT2', 'TPE1', 'TALB', 'TPE2', 'TRCK', 'TYER', 'TDRC', 'TCON'];

/** 由本应用重写的 Vorbis 注释键，其余条目保留。 */
const REPLACED_VORBIS_KEYS: string[] = ['TITLE', 'ARTIST', 'ALBUM', 'ALBUMARTIST', 'TRACKNUMBER',
  'TRACK', 'DATE', 'YEAR', 'GENRE'];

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

function writeUint32BE(bytes: Uint8Array, offset: number, value: number): void {
  bytes[offset] = (value >>> 24) & 0xff;
  bytes[offset + 1] = (value >>> 16) & 0xff;
  bytes[offset + 2] = (value >>> 8) & 0xff;
  bytes[offset + 3] = value & 0xff;
}

function writeUint32LE(bytes: Uint8Array, offset: number, value: number): void {
  bytes[offset] = value & 0xff;
  bytes[offset + 1] = (value >>> 8) & 0xff;
  bytes[offset + 2] = (value >>> 16) & 0xff;
  bytes[offset + 3] = (value >>> 24) & 0xff;
}

function readSyncsafe(bytes: Uint8Array, offset: number): number {
  return (((bytes[offset] & 0x7f) << 21) | ((bytes[offset + 1] & 0x7f) << 14) |
    ((bytes[offset + 2] & 0x7f) << 7) | (bytes[offset + 3] & 0x7f)) >>> 0;
}

function writeSyncsafe(bytes: Uint8Array, offset: number, value: number): void {
  bytes[offset] = (value >>> 21) & 0x7f;
  bytes[offset + 1] = (value >>> 14) & 0x7f;
  bytes[offset + 2] = (value >>> 7) & 0x7f;
  bytes[offset + 3] = value & 0x7f;
}

function encodeUtf8(text: string): Uint8Array {
  const encoder = new util.TextEncoder();
  return encoder.encodeInto(text);
}

/** ID3 文本帧使用 UTF-16LE + BOM，兼容中文。 */
function encodeUtf16(text: string): Uint8Array {
  const bytes = new Uint8Array(2 + text.length * 2);
  bytes[0] = 0xff;
  bytes[1] = 0xfe;
  for (let i: number = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    bytes[2 + i * 2] = code & 0xff;
    bytes[3 + i * 2] = (code >>> 8) & 0xff;
  }
  return bytes;
}

function decodeUtf8(bytes: Uint8Array): string {
  try {
    const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
    return decoder.decodeToString(bytes);
  } catch (e) {
    return '';
  }
}

function readAt(file: fs.File, position: number, length: number): Uint8Array {
  if (length <= 0) {
    return new Uint8Array(0);
  }
  const buffer = new ArrayBuffer(length);
  const read: number = fs.readSync(file.fd, buffer, { offset: position, length: length });
  return new Uint8Array(buffer, 0, read);
}

/** 在指定文件位置写入，返回新的写入位置（writeSync 不传 offset 时不一定追加）。 */
function writeBytes(output: fs.File, bytes: Uint8Array, offset: number): number {
  const buffer = new ArrayBuffer(bytes.length);
  new Uint8Array(buffer).set(bytes);
  const written: number = fs.writeSync(output.fd, buffer, { offset: offset, length: bytes.length });
  return offset + written;
}

/** 从 start 到 end 顺序复制字节，返回输出文件新的写入位置。 */
function copyRange(input: fs.File, output: fs.File, start: number, end: number,
  outputStart: number): number {
  let position: number = start;
  let outPosition: number = outputStart;
  while (position < end) {
    const length: number = Math.min(COPY_CHUNK, end - position);
    const buffer = new ArrayBuffer(length);
    const read: number = fs.readSync(input.fd, buffer, { offset: position, length: length });
    if (read <= 0) {
      break;
    }
    outPosition = writeBytes(output, new Uint8Array(buffer, 0, read), outPosition);
    position += read;
  }
  return outPosition;
}

/** ID3 文本帧内容：编码字节 0x01（UTF-16 带 BOM）+ 文本。 */
function textFrameBody(text: string): Uint8Array {
  const textBytes: Uint8Array = encodeUtf16(text);
  const body = new Uint8Array(1 + textBytes.length);
  body[0] = 1;
  body.set(textBytes, 1);
  return body;
}

/** 构造 ID3 帧（v2.3/v2.4 文本帧）。 */
function id3TextFrame(version: number, id: string, text: string): Uint8Array {
  const body: Uint8Array = textFrameBody(text);
  return id3FrameRaw(version, id, 0, body);
}

/** 用已有帧数据构造 ID3 帧头，保留原 flags。 */
function id3FrameRaw(version: number, id: string, flags: number, body: Uint8Array): Uint8Array {
  const headerSize: number = 10;
  const frame = new Uint8Array(headerSize + body.length);
  for (let i: number = 0; i < 4; i++) {
    frame[i] = id.charCodeAt(i);
  }
  if (version === 4) {
    writeSyncsafe(frame, 4, body.length);
  } else {
    writeUint32BE(frame, 4, body.length);
  }
  frame[8] = (flags >>> 8) & 0xff;
  frame[9] = flags & 0xff;
  frame.set(body, headerSize);
  return frame;
}

function buildId3Frames(version: number, fields: TagFields): Uint8Array[] {
  const frames: Uint8Array[] = [];
  const entries: string[][] = [];
  if (fields.title.trim().length > 0) {
    entries.push(['TIT2', fields.title.trim()]);
  }
  if (fields.artist.trim().length > 0) {
    entries.push(['TPE1', fields.artist.trim()]);
  }
  if (fields.album.trim().length > 0) {
    entries.push(['TALB', fields.album.trim()]);
  }
  if (fields.albumArtist.trim().length > 0) {
    entries.push(['TPE2', fields.albumArtist.trim()]);
  }
  if (fields.track.trim().length > 0) {
    entries.push(['TRCK', fields.track.trim()]);
  }
  if (fields.year.trim().length > 0) {
    entries.push([version === 4 ? 'TDRC' : 'TYER', fields.year.trim()]);
  }
  if (fields.genre.trim().length > 0) {
    entries.push(['TCON', fields.genre.trim()]);
  }
  for (let i: number = 0; i < entries.length; i++) {
    frames.push(id3TextFrame(version, entries[i][0], entries[i][1]));
  }
  return frames;
}

function isReplacedId3Id(id: string): boolean {
  for (let i: number = 0; i < REPLACED_ID3_IDS.length; i++) {
    if (REPLACED_ID3_IDS[i] === id) {
      return true;
    }
  }
  return false;
}

/** 解析旧 ID3 标签中的帧，用于保留封面等未修改内容。 */
function parseOldId3Frames(body: Uint8Array, version: number): Id3Frame[] {
  const frames: Id3Frame[] = [];
  let offset: number = 0;
  while (offset + 10 <= body.length) {
    if (body[offset] === 0) {
      break;
    }
    const id: string = asciiAt(body, offset, 4);
    let size: number = version === 4 ? readSyncsafe(body, offset + 4) : readUint32BE(body, offset + 4);
    const flags: number = ((body[offset + 8] & 0xff) << 8) | (body[offset + 9] & 0xff);
    if (!/^[A-Z0-9]{4}$/.test(id) || size <= 0 || offset + 10 + size > body.length) {
      break;
    }
    frames.push({ id: id, flags: flags, data: body.subarray(offset + 10, offset + 10 + size) });
    offset += 10 + size;
  }
  return frames;
}

function replaceFile(path: string, tempPath: string): void {
  fs.unlinkSync(path);
  fs.renameSync(tempPath, path);
}

function fail(message: string): TagWriteResult {
  return { ok: false, message: message };
}

/** 写入 MP3 的 ID3v2 标签（保留音频数据与封面等未修改帧）。 */
function writeMp3(file: fs.File, path: string, size: number, fields: TagFields): TagWriteResult {
  const header: Uint8Array = readAt(file, 0, 10);
  let audioStart: number = 0;
  let version: number = 3;
  let oldBody: Uint8Array | null = null;
  let oldVersion: number = 3;
  let hasFooter: boolean = false;
  let unsynchronised: boolean = false;
  if (header.length === 10 && asciiAt(header, 0, 3) === 'ID3') {
    oldVersion = header[3] === 4 ? 4 : (header[3] === 3 ? 3 : 2);
    audioStart = 10 + readSyncsafe(header, 6);
    hasFooter = (header[5] & 0x10) !== 0;
    unsynchronised = (header[5] & 0x80) !== 0;
    if (hasFooter) {
      audioStart += 10;
    }
  }
  if (audioStart < 0 || audioStart >= size) {
    audioStart = 0;
    oldVersion = 3;
  }
  version = oldVersion === 4 ? 4 : 3;

  const frames: Uint8Array[] = buildId3Frames(version, fields);
  if (oldVersion !== 2 && !unsynchronised && !hasFooter && audioStart > 10) {
    const bodyLength: number = Math.min(audioStart - 10, MAX_ID3_TAG);
    oldBody = readAt(file, 10, bodyLength);
    const olds: Id3Frame[] = parseOldId3Frames(oldBody, oldVersion);
    for (let i: number = 0; i < olds.length; i++) {
      if (isReplacedId3Id(olds[i].id)) {
        continue;
      }
      frames.push(id3FrameRaw(version, olds[i].id, olds[i].flags, olds[i].data));
    }
  }

  let framesLength: number = 0;
  for (let i: number = 0; i < frames.length; i++) {
    framesLength += frames[i].length;
  }
  const total: number = framesLength + ID3_PADDING;
  const tag = new Uint8Array(10 + total);
  tag[0] = 0x49;
  tag[1] = 0x44;
  tag[2] = 0x33;
  tag[3] = version;
  tag[4] = 0;
  tag[5] = 0;
  writeSyncsafe(tag, 6, total);
  let offset: number = 10;
  for (let i: number = 0; i < frames.length; i++) {
    tag.set(frames[i], offset);
    offset += frames[i].length;
  }

  const tempPath: string = path + '.jingwei.tmp';
  let output: fs.File | null = null;
  try {
    output = fs.openSync(tempPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    let outPosition: number = writeBytes(output, tag, 0);
    copyRange(file, output, audioStart, size, outPosition);
    fs.closeSync(output);
    output = null;
    fs.closeSync(file);
    replaceFile(path, tempPath);
    return { ok: true, message: '标签已更新' };
  } catch (e) {
    if (output !== null) {
      try {
        fs.closeSync(output);
      } catch (err) {
        // 忽略关闭失败。
      }
    }
    try {
      if (fs.accessSync(tempPath)) {
        fs.unlinkSync(tempPath);
      }
    } catch (err) {
      // 忽略清理失败。
    }
    return fail('写入 MP3 标签失败');
  }
}

/** 解析 Vorbis Comment，返回除本应用管理字段外的条目。 */
function parseVorbisEntries(block: Uint8Array): string[] {
  const entries: string[] = [];
  if (block.length < 8) {
    return entries;
  }
  let offset: number = 4 + readUint32LE(block, 0);
  if (offset + 4 > block.length) {
    return entries;
  }
  const count: number = readUint32LE(block, offset);
  offset += 4;
  for (let i: number = 0; i < count && offset + 4 <= block.length; i++) {
    const length: number = readUint32LE(block, offset);
    offset += 4;
    if (length <= 0 || offset + length > block.length) {
      break;
    }
    const entry: string = decodeUtf8(block.subarray(offset, offset + length));
    offset += length;
    const separator: number = entry.indexOf('=');
    if (separator <= 0) {
      continue;
    }
    const key: string = entry.substring(0, separator).toUpperCase();
    let replaced: boolean = false;
    for (let j: number = 0; j < REPLACED_VORBIS_KEYS.length; j++) {
      if (REPLACED_VORBIS_KEYS[j] === key) {
        replaced = true;
        break;
      }
    }
    if (!replaced) {
      entries.push(entry);
    }
  }
  return entries;
}

function buildVorbisComment(entries: string[], fields: TagFields): Uint8Array {
  const vendor: Uint8Array = encodeUtf8('JingweiMusic');
  const all: Uint8Array[] = [];
  const add = (key: string, value: string): void => {
    if (value.trim().length > 0) {
      all.push(encodeUtf8(`${key}=${value.trim()}`));
    }
  };
  add('TITLE', fields.title);
  add('ARTIST', fields.artist);
  add('ALBUM', fields.album);
  add('ALBUMARTIST', fields.albumArtist);
  add('TRACKNUMBER', fields.track);
  add('DATE', fields.year);
  add('GENRE', fields.genre);
  for (let i: number = 0; i < entries.length; i++) {
    all.push(encodeUtf8(entries[i]));
  }
  let total: number = 4 + vendor.length + 4;
  for (let i: number = 0; i < all.length; i++) {
    total += 4 + all[i].length;
  }
  const block = new Uint8Array(total);
  let offset: number = 0;
  writeUint32LE(block, offset, vendor.length);
  offset += 4;
  block.set(vendor, offset);
  offset += vendor.length;
  writeUint32LE(block, offset, all.length);
  offset += 4;
  for (let i: number = 0; i < all.length; i++) {
    writeUint32LE(block, offset, all[i].length);
    offset += 4;
    block.set(all[i], offset);
    offset += all[i].length;
  }
  return block;
}

/** 写入 FLAC 的 VORBIS_COMMENT 块（保留其它元数据与音频帧）。 */
function writeFlac(file: fs.File, path: string, size: number, fields: TagFields): TagWriteResult {
  const blocks: FlacBlock[] = [];
  let offset: number = 4;
  let audioStart: number = size;
  let ended: boolean = false;
  while (offset + 4 <= size) {
    const blockHeader: Uint8Array = readAt(file, offset, 4);
    if (blockHeader.length < 4) {
      break;
    }
    const last: boolean = (blockHeader[0] & 0x80) !== 0;
    const type: number = blockHeader[0] & 0x7f;
    const length: number = ((blockHeader[1] & 0xff) << 16) | ((blockHeader[2] & 0xff) << 8) |
      (blockHeader[3] & 0xff);
    offset += 4;
    if (length < 0 || offset + length > size || length > MAX_FLAC_METADATA) {
      fs.closeSync(file);
      return fail('FLAC 元数据过大，暂不支持修改');
    }
    blocks.push({ type: type, data: readAt(file, offset, length) });
    offset += length;
    if (last) {
      audioStart = offset;
      ended = true;
      break;
    }
  }
  if (!ended) {
    fs.closeSync(file);
    return fail('FLAC 文件结构异常');
  }

  let commentIndex: number = -1;
  let entries: string[] = [];
  for (let i: number = 0; i < blocks.length; i++) {
    if (blocks[i].type === 4) {
      commentIndex = i;
      entries = parseVorbisEntries(blocks[i].data);
      break;
    }
  }
  const comment: Uint8Array = buildVorbisComment(entries, fields);
  if (commentIndex >= 0) {
    blocks[commentIndex].data = comment;
  } else {
    const created: FlacBlock = { type: 4, data: comment };
    blocks.splice(1, 0, created);
  }

  const tempPath: string = path + '.jingwei.tmp';
  let output: fs.File | null = null;
  try {
    output = fs.openSync(tempPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    const signature = new Uint8Array([0x66, 0x4c, 0x61, 0x43]);
    let outPosition: number = writeBytes(output, signature, 0);
    for (let i: number = 0; i < blocks.length; i++) {
      const data: Uint8Array = blocks[i].data;
      const blockHeader = new Uint8Array(4);
      blockHeader[0] = (i === blocks.length - 1 ? 0x80 : 0) | (blocks[i].type & 0x7f);
      blockHeader[1] = (data.length >>> 16) & 0xff;
      blockHeader[2] = (data.length >>> 8) & 0xff;
      blockHeader[3] = data.length & 0xff;
      outPosition = writeBytes(output, blockHeader, outPosition);
      outPosition = writeBytes(output, data, outPosition);
    }
    copyRange(file, output, audioStart, size, outPosition);
    fs.closeSync(output);
    output = null;
    fs.closeSync(file);
    replaceFile(path, tempPath);
    return { ok: true, message: '标签已更新' };
  } catch (e) {
    if (output !== null) {
      try {
        fs.closeSync(output);
      } catch (err) {
        // 忽略关闭失败。
      }
    }
    try {
      if (fs.accessSync(tempPath)) {
        fs.unlinkSync(tempPath);
      }
    } catch (err) {
      // 忽略清理失败。
    }
    return fail('写入 FLAC 标签失败');
  }
}

/**
 * 按标准 MP3/FLAC 标签字段修改本地音频文件。
 * 支持 MP3（ID3v2）与 FLAC（Vorbis Comment），其它格式返回不支持。
 */
export class AudioTagWriter {
  static write(filePath: string, fields: TagFields): TagWriteResult {
    let file: fs.File | null = null;
    try {
      const stat = fs.statSync(filePath);
      const size: number = stat.size;
      if (size <= 0) {
        return fail('文件为空');
      }
      file = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
      const signature: Uint8Array = readAt(file, 0, 4);
      if (signature.length === 4 && asciiAt(signature, 0, 4) === 'fLaC') {
        return writeFlac(file, filePath, size, fields);
      }
      if (signature.length >= 3 && asciiAt(signature, 0, 3) === 'ID3') {
        return writeMp3(file, filePath, size, fields);
      }
      if (signature.length >= 1 && (signature[0] & 0xff) === 0xff) {
        // MPEG 帧同步字，没有 ID3 头的 MP3。
        return writeMp3(file, filePath, size, fields);
      }
      fs.closeSync(file);
      return fail('该格式暂不支持修改标签，仅支持 MP3/FLAC');
    } catch (e) {
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (err) {
          // 忽略关闭失败。
        }
      }
      return fail('打开文件失败，无法修改标签');
    }
  }
}
