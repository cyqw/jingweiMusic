import { AbilityConstant, common, Want } from '@kit.AbilityKit';
import { fileIo as fs, fileShare, fileUri } from '@kit.CoreFileKit';
import { harmonyShare, systemShare } from '@kit.ShareKit';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { promptAction } from '@kit.ArkUI';
import { PlaybackManager } from './PlaybackManager';
import { PlaybackTrack } from '../model/PlaybackTrack';
import { LocalSidecar, SidecarFiles } from './LocalSidecar';
import { resolveLocalPath } from './LocalMusicScanner';
import { SongMetaCache, CachedSongMeta } from './SongMetaCache';
import { LyricFlowUtil, LyricFlowResult } from './LyricFlowUtil';
import { SourceManager } from './SourceManager';
import { PreferencesUtil } from './PreferencesUtil';
import { LaunchTarget } from './LaunchTarget';

/** 自定义 UTD（与 resources/rawfile/arkdata/utd/utd.json5 中的 TypeId 保持一致）。 */
export const KNOCK_SONG_UTD: string = 'com.cy.jingwei.music.knocksong';
export const KNOCK_SONG_MIME: string = 'application/x-jingwei-song';
export const KNOCK_PACK_EXT: string = '.jwknock';

const PACK_MAGIC: string = 'JWSONG01';
const FIXED_HEADER_LEN: number = 12;
const COPY_CHUNK: number = 512 * 1024;
const MAX_META_BYTES: number = 1024 * 1024;
const MAX_COVER_BYTES: number = 12 * 1024 * 1024;
const MAX_AUDIO_BYTES: number = 2 * 1024 * 1024 * 1024;
const STALE_FILE_MS: number = 10 * 60 * 1000;
const DUPLICATE_WANT_MS: number = 8000;
/** 对应 harmonyShare.SharableErrorCode：NO_CONTENT_ERROR = 1，DOWNLOAD_ERROR = 3（API 15+）。 */
const REJECT_NO_CONTENT: number = 1;
const REJECT_DOWNLOAD_ERROR: number = 3;

const AUDIO_EXTENSIONS: string[] = ['mp3', 'flac', 'm4a', 'aac', 'wav', 'ogg', 'opus'];
const COVER_EXTENSIONS: string[] = ['jpg', 'jpeg', 'png', 'webp', 'bmp'];

interface SongPackMeta {
  v: number;
  audioName: string;
  audioSize: number;
  coverExt: string;
  coverSize: number;
  lrc: string;
  title: string;
  singer: string;
}

interface BuiltPackage {
  packPath: string;
  thumbPath: string;
  title: string;
  singer: string;
}

export interface KnockReceiveResult {
  id: number;
  title: string;
  singer: string;
  fileName: string;
  savedDir: string;
  fallback: boolean;
  hasLyric: boolean;
  hasCover: boolean;
}

function logInfo(message: string): void {
  console.info(`[KnockShare] ${message}`);
}

function logWarn(message: string): void {
  console.warn(`[KnockShare] ${message}`);
}

function errText(e: Object): string {
  return e instanceof Error ? e.message : JSON.stringify(e);
}

function withTimeout<T>(task: Promise<T>, ms: number, fallback: T): Promise<T> {
  return new Promise<T>((resolve) => {
    const timer: number = setTimeout(() => {
      resolve(fallback);
    }, ms);
    task.then((value: T) => {
      clearTimeout(timer);
      resolve(value);
    }).catch(() => {
      clearTimeout(timer);
      resolve(fallback);
    });
  });
}

function sanitizeFilePart(name: string): string {
  return name.replace(/[\\/:*?"<>|\n\r]/g, '_').trim();
}

function stripQuery(uri: string): string {
  const query: number = uri.indexOf('?');
  const hash: number = uri.indexOf('#');
  let end: number = uri.length;
  if (query >= 0 && query < end) {
    end = query;
  }
  if (hash >= 0 && hash < end) {
    end = hash;
  }
  return uri.substring(0, end);
}

function isPackUri(uri: string): boolean {
  if (!uri) {
    return false;
  }
  return stripQuery(uri).toLowerCase().endsWith(KNOCK_PACK_EXT);
}

function fileNameOf(uriOrPath: string): string {
  const clean: string = stripQuery(uriOrPath);
  const slash: number = clean.lastIndexOf('/');
  const raw: string = slash >= 0 ? clean.substring(slash + 1) : clean;
  if (raw.indexOf('%') >= 0) {
    try {
      return decodeURIComponent(raw);
    } catch (e) {
      return raw;
    }
  }
  return raw;
}

function extensionOf(fileName: string): string {
  const dot: number = fileName.lastIndexOf('.');
  return dot >= 0 ? fileName.substring(dot + 1).toLowerCase() : '';
}

function detectImageExt(bytes: Uint8Array): string {
  if (bytes.length >= 3 && bytes[0] === 0xFF && bytes[1] === 0xD8 && bytes[2] === 0xFF) {
    return 'jpg';
  }
  if (bytes.length >= 4 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4E && bytes[3] === 0x47) {
    return 'png';
  }
  if (bytes.length >= 12 && bytes[0] === 0x52 && bytes[1] === 0x49 && bytes[2] === 0x46 && bytes[3] === 0x46 &&
    bytes[8] === 0x57 && bytes[9] === 0x45 && bytes[10] === 0x42 && bytes[11] === 0x50) {
    return 'webp';
  }
  if (bytes.length >= 2 && bytes[0] === 0x42 && bytes[1] === 0x4D) {
    return 'bmp';
  }
  return '';
}

function toExactBuffer(bytes: Uint8Array): ArrayBuffer {
  if (bytes.byteOffset === 0 && bytes.byteLength === bytes.buffer.byteLength) {
    return bytes.buffer as ArrayBuffer;
  }
  const buffer = new ArrayBuffer(bytes.byteLength);
  new Uint8Array(buffer).set(bytes);
  return buffer;
}

/** 顺序写入完整字节（调用方须保证文件已 TRUNC 打开且从起始位置顺序写入）。 */
function writeSeqFully(fd: number, bytes: Uint8Array): void {
  let written: number = 0;
  while (written < bytes.length) {
    const slice: Uint8Array = bytes.subarray(written);
    const buffer: ArrayBuffer = toExactBuffer(slice);
    const n: number = fs.writeSync(fd, buffer);
    if (n <= 0) {
      throw new Error('writeSync returned 0');
    }
    written += n;
  }
}

/** 顺序读取指定字节数，返回实际读到的数据（长度小于 length 表示已到 EOF）。 */
function readSeqFully(fd: number, length: number): Uint8Array {
  const result = new Uint8Array(length);
  let readTotal: number = 0;
  while (readTotal < length) {
    const buffer = new ArrayBuffer(length - readTotal);
    const n: number = fs.readSync(fd, buffer);
    if (n <= 0) {
      break;
    }
    result.set(new Uint8Array(buffer, 0, n), readTotal);
    readTotal += n;
  }
  if (readTotal === length) {
    return result;
  }
  return result.subarray(0, readTotal);
}

/**
 * 碰一碰传歌：把当前播放曲目的音频 + 同名 .lrc 歌词 + 同名封面打包为单个自定义 UTD 文件（.jwknock）发送；
 * 接收端由系统“同包名优先直达/一步直达”拉起后解包，落盘到对方配置的下载保存目录（downloadPath）。
 */
export class DeviceSharing {
  private static instance: DeviceSharing | null = null;

  static getInstance(): DeviceSharing {
    if (DeviceSharing.instance === null) {
      DeviceSharing.instance = new DeviceSharing();
    }
    return DeviceSharing.instance;
  }

  private context: common.UIAbilityContext | null = null;
  private foreground: boolean = false;
  private enabled: boolean = true;
  private listening: boolean = false;
  private preparing: boolean = false;
  private seq: number = 0;
  private nextResultId: number = 1;
  private lastWantKey: string = '';
  private lastWantAt: number = 0;
  private receiveChain: Promise<void> = Promise.resolve();
  private pendingResults: KnockReceiveResult[] = [];

  private knockCallback: (target: harmonyShare.SharableTarget) => void =
    (target: harmonyShare.SharableTarget): void => {
      this.handleKnock(target);
    };

  init(context: common.UIAbilityContext): void {
    this.context = context;
  }

  /** 应用回到前台时按用户开关恢复碰一碰发送监听。 */
  onForeground(): void {
    this.foreground = true;
    if (this.context !== null) {
      PreferencesUtil.init(this.context).then(() => {
        return PreferencesUtil.getKnockShareEnabled();
      }).then((enabled: boolean) => {
        this.enabled = enabled;
        this.syncListener();
      }).catch((e: Object) => {
        logWarn('read knock share preference failed: ' + errText(e));
        this.syncListener();
      });
    }
  }

  /** 退到后台时按官方建议注销碰一碰监听，避免异常触发。 */
  onBackground(): void {
    this.foreground = false;
    this.syncListener();
  }

  async setEnabled(enabled: boolean): Promise<void> {
    this.enabled = enabled;
    if (this.context !== null) {
      await PreferencesUtil.init(this.context);
      await PreferencesUtil.setKnockShareEnabled(enabled);
    }
    this.syncListener();
  }

  isEnabled(): boolean {
    return this.enabled;
  }

  private syncListener(): void {
    const shouldListen: boolean = this.foreground && this.enabled &&
      canIUse('SystemCapability.Collaboration.HarmonyShare');
    try {
      if (shouldListen && !this.listening) {
        harmonyShare.on('knockShare', this.knockCallback);
        this.listening = true;
        logInfo('knockShare listener registered');
      } else if (!shouldListen && this.listening) {
        harmonyShare.off('knockShare', this.knockCallback);
        this.listening = false;
        logInfo('knockShare listener unregistered');
      }
    } catch (e) {
      logWarn('sync knockShare listener failed: ' + errText(e));
      this.listening = false;
    }
  }

  private toast(message: string): void {
    try {
      promptAction.showToast({ message: message, duration: 3000 });
    } catch (e) {
      logWarn('show toast failed: ' + errText(e));
    }
  }

  private buildSharedRecord(built: BuiltPackage): systemShare.SharedRecord {
    const record: systemShare.SharedRecord = {
      utd: KNOCK_SONG_UTD,
      uri: fileUri.getUriFromPath(built.packPath)
    };
    record.title = built.title;
    record.description = built.singer.length > 0 ? built.singer : '精卫音乐歌曲包（音频+歌词+封面）';
    if (built.thumbPath.length > 0) {
      try {
        record.thumbnailUri = fileUri.getUriFromPath(built.thumbPath);
      } catch (e) {
        logWarn('build thumbnail uri failed: ' + errText(e));
      }
    }
    return record;
  }

  private clarifyCannotShare(target: harmonyShare.SharableTarget, message: string): void {
    // clarifyNonShare 为 API 22+ 接口，低版本直接走 reject(1=NO_CONTENT_ERROR)。
    try {
      if (typeof target.clarifyNonShare === 'function') {
        target.clarifyNonShare({ message: message }).catch(() => {
          this.safeReject(target, REJECT_NO_CONTENT);
        });
      } else {
        this.safeReject(target, REJECT_NO_CONTENT);
      }
    } catch (e) {
      this.safeReject(target, REJECT_NO_CONTENT);
    }
    this.toast(message);
  }

  private safeReject(target: harmonyShare.SharableTarget, code: number): void {
    // reject 与 SharableErrorCode 为 API 15+，用数值避免低版本访问枚举报错。
    try {
      if (typeof target.reject === 'function') {
        target.reject(code).catch(() => {});
      }
    } catch (e) {
      // ignore
    }
  }

  private async handleKnock(target: harmonyShare.SharableTarget): Promise<void> {
    if (this.preparing) {
      this.safeReject(target, REJECT_NO_CONTENT);
      return;
    }
    const context: common.UIAbilityContext | null = this.context;
    const track: PlaybackTrack | null = PlaybackManager.getInstance().getCurrentTrack();
    if (context === null || track === null) {
      this.clarifyCannotShare(target, '当前没有正在播放的歌曲，请先播放本地歌曲再碰一碰');
      return;
    }
    if (!this.canOpenLocalAudio(track.filePath)) {
      this.clarifyCannotShare(target, '当前曲目没有本地音频文件，请先下载后再碰一碰分享');
      return;
    }
    this.preparing = true;
    try {
      const built: BuiltPackage = await this.buildSongPackage(context, track);
      const shareData: systemShare.SharedData = new systemShare.SharedData(this.buildSharedRecord(built));
      await target.share(shareData);
      logInfo(`knock share started: ${built.title}`);
      this.toast(`正在碰一碰发送：${built.title}`);
    } catch (e) {
      logWarn('knock share failed: ' + errText(e));
      this.safeReject(target, REJECT_DOWNLOAD_ERROR);
      this.toast('碰一碰歌曲包发送失败：' + errText(e));
    } finally {
      this.preparing = false;
    }
  }

  /** 手动拉起系统分享面板发送同一歌曲包（无碰一碰条件时的补充入口）。 */
  async shareCurrentViaSystemPanel(context: common.UIAbilityContext): Promise<void> {
    if (this.preparing) {
      this.toast('正在准备歌曲包，请稍候');
      return;
    }
    const track: PlaybackTrack | null = PlaybackManager.getInstance().getCurrentTrack();
    if (track === null) {
      this.toast('当前没有正在播放的歌曲，请先播放本地歌曲');
      return;
    }
    if (!this.canOpenLocalAudio(track.filePath)) {
      this.toast('当前曲目没有本地音频文件，请先下载后再分享');
      return;
    }
    this.preparing = true;
    try {
      const built: BuiltPackage = await this.buildSongPackage(context, track);
      const shareData: systemShare.SharedData = new systemShare.SharedData(this.buildSharedRecord(built));
      const controller: systemShare.ShareController = new systemShare.ShareController(shareData);
      const options: systemShare.ShareControllerOptions = {
        previewMode: systemShare.SharePreviewMode.DEFAULT,
        selectionMode: systemShare.SelectionMode.SINGLE
      };
      await controller.show(context, options);
    } catch (e) {
      logWarn('system panel share failed: ' + errText(e));
      this.toast('拉起分享失败：' + errText(e));
    } finally {
      this.preparing = false;
    }
  }

  private openSourceCandidates(pathOrUri: string): string[] {
    const list: string[] = [];
    const resolved: string = resolveLocalPath(pathOrUri);
    if (resolved.length > 0) {
      list.push(resolved);
    }
    if (pathOrUri.length > 0 && list.indexOf(pathOrUri) < 0) {
      list.push(pathOrUri);
    }
    return list;
  }

  private openReadable(pathOrUri: string): fs.File | null {
    const candidates: string[] = this.openSourceCandidates(pathOrUri);
    for (let i = 0; i < candidates.length; i++) {
      try {
        return fs.openSync(candidates[i], fs.OpenMode.READ_ONLY);
      } catch (e) {
        // try next candidate
      }
    }
    return null;
  }

  private canOpenLocalAudio(filePath: string): boolean {
    if (!filePath || filePath.startsWith('http://') || filePath.startsWith('https://')) {
      return false;
    }
    const file: fs.File | null = this.openReadable(filePath);
    if (file === null) {
      return false;
    }
    try {
      const stat: fs.Stat = fs.statSync(file.fd);
      return !stat.isDirectory() && stat.size > 0;
    } catch (e) {
      return false;
    } finally {
      try {
        fs.closeSync(file);
      } catch (e) {
        // ignore
      }
    }
  }

  private readLocalBytesSync(pathOrUri: string, maxBytes: number): Uint8Array {
    if (!pathOrUri || pathOrUri.startsWith('http://') || pathOrUri.startsWith('https://')) {
      return new Uint8Array(0);
    }
    const file: fs.File | null = this.openReadable(pathOrUri);
    if (file === null) {
      return new Uint8Array(0);
    }
    try {
      const stat: fs.Stat = fs.statSync(file.fd);
      const size: number = stat.size;
      if (size <= 0 || size > maxBytes) {
        return new Uint8Array(0);
      }
      return readSeqFully(file.fd, size);
    } catch (e) {
      logWarn('read local bytes failed: ' + errText(e));
      return new Uint8Array(0);
    } finally {
      try {
        fs.closeSync(file);
      } catch (e) {
        // ignore
      }
    }
  }

  private async downloadImageBytes(url: string, timeoutMs: number): Promise<Uint8Array> {
    if (!url || (!url.startsWith('http://') && !url.startsWith('https://'))) {
      return new Uint8Array(0);
    }
    const task: Promise<Uint8Array> = (async (): Promise<Uint8Array> => {
      const client: http.HttpRequest = http.createHttp();
      try {
        const resp: http.HttpResponse = await client.request(url, {
          method: http.RequestMethod.GET,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          connectTimeout: timeoutMs,
          readTimeout: timeoutMs
        });
        if (resp.responseCode !== 200 || !(resp.result instanceof ArrayBuffer)) {
          return new Uint8Array(0);
        }
        const buffer: ArrayBuffer = resp.result as ArrayBuffer;
        if (buffer.byteLength === 0 || buffer.byteLength > MAX_COVER_BYTES) {
          return new Uint8Array(0);
        }
        return new Uint8Array(buffer);
      } catch (e) {
        logWarn('download cover failed: ' + errText(e));
        return new Uint8Array(0);
      } finally {
        try {
          client.destroy();
        } catch (e) {
          // ignore
        }
      }
    })();
    return withTimeout(task, timeoutMs + 200, new Uint8Array(0));
  }

  private ensureDir(dir: string): void {
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      logWarn('ensure dir failed: ' + dir + ' ' + errText(e));
    }
  }

  private cleanStaleFiles(dir: string): void {
    try {
      if (!fs.accessSync(dir)) {
        return;
      }
      const names: string[] = fs.listFileSync(dir);
      const now: number = Date.now();
      for (let i = 0; i < names.length; i++) {
        const full: string = `${dir}/${names[i]}`;
        try {
          const stat: fs.Stat = fs.statSync(full);
          if (now - stat.mtime >= STALE_FILE_MS) {
            fs.unlinkSync(full);
          }
        } catch (e) {
          // ignore single file failure
        }
      }
    } catch (e) {
      // ignore cleanup failure
    }
  }

  private async buildSongPackage(context: common.UIAbilityContext, track: PlaybackTrack): Promise<BuiltPackage> {
    const resolved: string = resolveLocalPath(track.filePath);
    const audioSource: string = resolved.length > 0 ? resolved : track.filePath;
    const audioFile: fs.File | null = this.openReadable(audioSource);
    if (audioFile === null) {
      throw new Error('无法读取本地音频文件');
    }

    const workDir: string = `${context.filesDir}/knock_share`;
    this.ensureDir(workDir);
    this.cleanStaleFiles(workDir);
    this.seq++;
    const stamp: string = `${Date.now()}_${this.seq}`;
    const packPath: string = `${workDir}/knock_${stamp}${KNOCK_PACK_EXT}`;
    let thumbPath: string = '';

    try {
      const stat: fs.Stat = fs.statSync(audioFile.fd);
      if (stat.size <= 0 || stat.size > MAX_AUDIO_BYTES) {
        throw new Error('音频文件大小不支持分享');
      }
      const audioSize: number = stat.size;

      // 1. 本地已有的封面与歌词（同步读取，毫秒级完成）。
      const sidecar: SidecarFiles = LocalSidecar.find(audioSource);
      let lrc: string = sidecar.lyricPath.length > 0 ? LocalSidecar.readLyric(sidecar.lyricPath) : '';
      let coverBytes: Uint8Array = sidecar.coverPath.length > 0 ?
        this.readLocalBytesSync(sidecar.coverPath, MAX_COVER_BYTES) : new Uint8Array(0);
      const cached: CachedSongMeta | null = SongMetaCache.get(context, track.key);
      if (lrc.length === 0 && cached !== null && cached.lrc) {
        lrc = cached.lrc.trim();
      }
      let coverUrl: string = track.coverUrl.length > 0 ? track.coverUrl :
        (cached !== null && cached.coverUrl ? cached.coverUrl : '');
      if (coverBytes.length === 0 && coverUrl.length > 0 &&
        !coverUrl.startsWith('http://') && !coverUrl.startsWith('https://')) {
        coverBytes = this.readLocalBytesSync(coverUrl, MAX_COVER_BYTES);
      }

      // 2. 缺失的元数据并发联网补全，严格限时避免碰一碰回调超时。
      const lyricTask: Promise<void> = (async (): Promise<void> => {
        if (lrc.length > 0 || !SourceManager.isConfigured()) {
          return;
        }
        const found: LyricFlowResult | null = await withTimeout(
          LyricFlowUtil.searchSong(track.title, track.singer), 2200, null);
        if (found !== null) {
          if (lrc.length === 0 && found.lrc) {
            lrc = found.lrc.trim();
          }
          if (found.coverUrl && found.coverUrl.length > 0) {
            coverUrl = found.coverUrl;
          }
        }
      })();
      const coverTask: Promise<void> = (async (): Promise<void> => {
        if (coverBytes.length === 0 && coverUrl.startsWith('http')) {
          const bytes: Uint8Array = await this.downloadImageBytes(coverUrl, 1800);
          if (bytes.length > 0) {
            coverBytes = bytes;
          }
        }
      })();
      await withTimeout(Promise.all([lyricTask, coverTask]).then(() => true), 2400, false);
      if (coverBytes.length === 0 && coverUrl.startsWith('http')) {
        coverBytes = await this.downloadImageBytes(coverUrl, 900);
      }

      let coverExt: string = detectImageExt(coverBytes);
      if (coverExt.length === 0 && coverBytes.length > 0) {
        const fromUrl: string = extensionOf(fileNameOf(coverUrl));
        coverExt = COVER_EXTENSIONS.indexOf(fromUrl) >= 0 ? fromUrl : 'jpg';
      }
      if (coverBytes.length === 0) {
        coverExt = '';
      }

      const rawAudioName: string = sanitizeFilePart(fileNameOf(track.filePath));
      let audioExt: string = extensionOf(rawAudioName);
      let audioName: string = rawAudioName;
      if (AUDIO_EXTENSIONS.indexOf(audioExt) < 0) {
        const sourceExt: string = extensionOf(fileNameOf(audioSource));
        audioExt = AUDIO_EXTENSIONS.indexOf(sourceExt) >= 0 ? sourceExt : 'mp3';
        audioName = sanitizeFilePart(track.title.length > 0 ? track.title : 'song') + '.' + audioExt;
      }

      const meta: SongPackMeta = {
        v: 1,
        audioName: audioName,
        audioSize: audioSize,
        coverExt: coverExt,
        coverSize: coverExt.length > 0 ? coverBytes.length : 0,
        lrc: lrc,
        title: track.title,
        singer: track.singer
      };
      const metaBytes: Uint8Array = new util.TextEncoder().encodeInto(JSON.stringify(meta));

      // 3. 纯顺序流式写入打包文件，避免大 FLAC 一次性读入内存，也规避 seek 偏移歧义。
      const outFile: fs.File = fs.openSync(packPath,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        const fixed: Uint8Array = new Uint8Array(FIXED_HEADER_LEN);
        for (let i = 0; i < 8; i++) {
          fixed[i] = PACK_MAGIC.charCodeAt(i);
        }
        new DataView(fixed.buffer).setUint32(8, metaBytes.length, true);
        writeSeqFully(outFile.fd, fixed);
        writeSeqFully(outFile.fd, metaBytes);

        let copiedAudio: number = 0;
        while (copiedAudio < audioSize) {
          const want: number = Math.min(COPY_CHUNK, audioSize - copiedAudio);
          const buffer = new ArrayBuffer(want);
          const read: number = fs.readSync(audioFile.fd, buffer);
          if (read <= 0) {
            break;
          }
          writeSeqFully(outFile.fd, new Uint8Array(buffer, 0, read));
          copiedAudio += read;
        }
        if (copiedAudio !== audioSize) {
          throw new Error(`音频读取不完整 (${copiedAudio}/${audioSize})`);
        }
        if (meta.coverSize > 0) {
          writeSeqFully(outFile.fd, coverBytes);
          thumbPath = `${workDir}/thumb_${stamp}.${coverExt}`;
          const thumbFile: fs.File = fs.openSync(thumbPath,
            fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
          try {
            writeSeqFully(thumbFile.fd, coverBytes);
          } finally {
            fs.closeSync(thumbFile);
          }
        }
      } finally {
        fs.closeSync(outFile);
      }

      const title: string = track.title.length > 0 ? track.title : fileNameOf(audioName);
      logInfo(`package built: size=${audioSize + metaBytes.length + FIXED_HEADER_LEN + meta.coverSize} lrc=${lrc.length > 0} cover=${meta.coverSize > 0}`);
      const result: BuiltPackage = {
        packPath: packPath,
        thumbPath: thumbPath,
        title: title,
        singer: track.singer
      };
      return result;
    } finally {
      try {
        fs.closeSync(audioFile);
      } catch (e) {
        // ignore
      }
    }
  }

  /** 判断该 want 是否为精卫歌曲包的碰一碰/系统分享拉起，避免被当成普通音频直接播放。 */
  isSharePackageWant(want: Want, launchParam?: AbilityConstant.LaunchParam): boolean {
    const type: string = want.type ? want.type : '';
    if (type === KNOCK_SONG_UTD || type === KNOCK_SONG_MIME) {
      return true;
    }
    if (isPackUri(want.uri ? want.uri : '')) {
      return true;
    }
    const params = want.parameters;
    if (params) {
      const rawUri = params['uri'];
      if (typeof rawUri === 'string' && isPackUri(rawUri)) {
        return true;
      }
    }
    // 本应用仅声明了自定义 UTD 的 sendData skill，因此 sendData 拉起均为歌曲包分享（含系统分享面板）。
    if (want.action === 'ohos.want.action.sendData') {
      return true;
    }
    return false;
  }

  /** 解析分享 want 中的歌曲包 URI 并写入接收端配置目录。非本应用歌曲包返回 false。 */
  async handleSharePackageWant(context: common.UIAbilityContext, want: Want,
    launchParam?: AbilityConstant.LaunchParam): Promise<boolean> {
    this.init(context);
    const candidates: string[] = [];
    const addCandidate = (uri: string): void => {
      if (uri.length > 0 && candidates.indexOf(uri) < 0) {
        candidates.push(uri);
      }
    };

    const type: string = want.type ? want.type : '';
    const isCustomType: boolean = type === KNOCK_SONG_UTD || type === KNOCK_SONG_MIME;

    if (want.uri && (isCustomType || isPackUri(want.uri))) {
      addCandidate(want.uri);
    }
    const params = want.parameters;
    if (params) {
      const rawUri = params['uri'];
      if (typeof rawUri === 'string' && (isCustomType || isPackUri(rawUri))) {
        addCandidate(rawUri);
      }
    }

    // sendData 或系统分享拉起时，记录可能封装在 systemShare 数据中。
    const isSendData: boolean = want.action === 'ohos.want.action.sendData';
    const reasonMsg: string = launchParam !== undefined && launchParam.launchReasonMessage ?
      launchParam.launchReasonMessage : '';
    if (isSendData || reasonMsg === 'ReasonMessage_SystemShare' || candidates.length === 0) {
      try {
        const data: systemShare.SharedData = await systemShare.getSharedData(want);
        const records: systemShare.SharedRecord[] = data.getRecords();
        for (let i = 0; i < records.length; i++) {
          const record: systemShare.SharedRecord = records[i];
          const recordUri: string = record.uri ? record.uri : '';
          if (recordUri.length === 0) {
            continue;
          }
          if (record.utd === KNOCK_SONG_UTD || isPackUri(recordUri) ||
            (isCustomType && record.utd === type)) {
            addCandidate(recordUri);
          }
        }
      } catch (e) {
        logInfo('getSharedData skipped: ' + errText(e));
      }
    }

    if (candidates.length === 0) {
      if (isSendData || isCustomType) {
        logWarn('share want has no package uri, type=' + type + ' reason=' + reasonMsg);
        this.toast('未获取到可导入的歌曲包文件');
        return true;
      }
      return false;
    }

    const key: string = candidates.join('|');
    const now: number = Date.now();
    if (key === this.lastWantKey && now - this.lastWantAt < DUPLICATE_WANT_MS) {
      logInfo('duplicate share want ignored');
      return true;
    }
    this.lastWantKey = key;
    this.lastWantAt = now;

    // 多首连续接收时串行落盘，避免并发写同名文件互相干扰。
    let chain: Promise<void> = this.receiveChain;
    for (let i = 0; i < candidates.length; i++) {
      const uri: string = candidates[i];
      chain = chain.then(() => this.receivePackageFromUri(context, uri)).catch((e: Object) => {
        logWarn('queued receive failed: ' + errText(e));
      });
    }
    this.receiveChain = chain.catch(() => {});
    await this.receiveChain;
    return true;
  }

  private async activateDirPermission(dir: string): Promise<void> {
    if (!dir.startsWith('file://')) {
      return;
    }
    try {
      await fileShare.activatePermission([{
        uri: dir,
        operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
      }]);
      logInfo('activate download dir permission ok');
    } catch (e) {
      logWarn('activate download dir permission failed: ' + errText(e));
    }
  }

  private existsInDir(dir: string, fileName: string, fullTarget: string): boolean {
    try {
      if (fs.accessSync(fullTarget)) {
        return true;
      }
    } catch (e) {
      // continue
    }
    if (dir.startsWith('file://')) {
      try {
        const realPath: string = new fileUri.FileUri(fullTarget).path;
        if (realPath && realPath !== fullTarget && fs.accessSync(realPath)) {
          return true;
        }
      } catch (e) {
        // continue
      }
      try {
        const dirPath: string = new fileUri.FileUri(dir).path;
        const names: string[] = fs.listFileSync(dirPath);
        if (names.indexOf(fileName) >= 0) {
          return true;
        }
      } catch (e) {
        // continue
      }
    }
    return false;
  }

  /** 若目标目录已有同名文件（音频/歌词/封面任一冲突），统一加 -1、-2 后缀。 */
  private pickTargetNames(dir: string, base: string, ext: string, wantLrc: boolean,
    coverExt: string): string[] {
    const sep: string = dir.endsWith('/') ? '' : '/';
    for (let i = 0; i < 1000; i++) {
      const candidate: string = i === 0 ? base : `${base}-${i}`;
      if (this.existsInDir(dir, `${candidate}.${ext}`, `${dir}${sep}${candidate}.${ext}`)) {
        continue;
      }
      if (wantLrc && this.existsInDir(dir, `${candidate}.lrc`, `${dir}${sep}${candidate}.lrc`)) {
        continue;
      }
      if (coverExt.length > 0 &&
        this.existsInDir(dir, `${candidate}.${coverExt}`, `${dir}${sep}${candidate}.${coverExt}`)) {
        continue;
      }
      return [candidate, `${candidate}.${ext}`];
    }
    const fallbackBase: string = `${base}_${Date.now()}`;
    return [fallbackBase, `${fallbackBase}.${ext}`];
  }

  /** 参考 DownloadManager.copyToSelectedDir 的多方式写入，并验证文件确实落入目标目录。 */
  private async copyIntoDir(srcPath: string, dir: string, fileName: string): Promise<boolean> {
    this.ensureDir(dir);
    const sep: string = dir.endsWith('/') ? '' : '/';
    const targetPath: string = `${dir}${sep}${fileName}`;
    let srcUri: string = srcPath;
    try {
      srcUri = fileUri.getUriFromPath(srcPath);
    } catch (e) {
      // ignore
    }

    if (dir.startsWith('file://')) {
      try {
        await fs.copy(srcUri, targetPath);
        if (this.existsInDir(dir, fileName, targetPath)) {
          return true;
        }
      } catch (e) {
        logWarn('copy to file uri failed: ' + errText(e));
      }
      try {
        await fs.copy(srcUri, dir);
        if (this.existsInDir(dir, fileName, targetPath)) {
          return true;
        }
      } catch (e) {
        logWarn('copy to dir uri failed: ' + errText(e));
      }
    }

    let src: fs.File | null = null;
    let dst: fs.File | null = null;
    try {
      src = fs.openSync(srcPath, fs.OpenMode.READ_ONLY);
      dst = fs.openSync(targetPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.copyFileSync(src.fd, dst.fd);
      fs.closeSync(dst);
      dst = null;
      fs.closeSync(src);
      src = null;
      if (!dir.startsWith('file://') || this.existsInDir(dir, fileName, targetPath)) {
        return true;
      }
    } catch (e) {
      logWarn('copy via fd failed: ' + errText(e));
    } finally {
      if (src !== null) {
        try {
          fs.closeSync(src);
        } catch (e) {
          // ignore
        }
      }
      if (dst !== null) {
        try {
          fs.closeSync(dst);
        } catch (e) {
          // ignore
        }
      }
    }

    if (!dir.startsWith('file://')) {
      try {
        await fs.copy(srcPath, targetPath);
        if (this.existsInDir(dir, fileName, targetPath)) {
          return true;
        }
      } catch (e) {
        logWarn('sandbox fs.copy failed: ' + errText(e));
      }
    }
    return false;
  }

  private writeTextFile(path: string, text: string): void {
    const file: fs.File = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, text);
    } finally {
      fs.closeSync(file);
    }
  }

  private async saveSidecarsFromStaging(stagingDir: string, base: string, targetDir: string,
    wantLrc: boolean, coverExt: string, hasCoverFile: boolean): Promise<boolean[]> {
    let lyricOk: boolean = false;
    if (wantLrc) {
      const lyricName: string = `${base}.lrc`;
      lyricOk = await this.copyIntoDir(`${stagingDir}/${lyricName}`, targetDir, lyricName);
    }
    let coverOk: boolean = false;
    if (hasCoverFile && coverExt.length > 0) {
      const coverName: string = `${base}.${coverExt}`;
      coverOk = await this.copyIntoDir(`${stagingDir}/${coverName}`, targetDir, coverName);
    }
    return [lyricOk, coverOk];
  }

  private async receivePackageFromUri(context: common.UIAbilityContext, uri: string): Promise<void> {
    const stagingDir: string = `${context.filesDir}/knock_staging_${Date.now()}_${this.seq++}`;
    this.ensureDir(stagingDir);

    try {
      const inFile: fs.File | null = this.openReadable(uri);
      if (inFile === null) {
        throw new Error('无法读取收到的歌曲包文件');
      }
      try {
        const totalSize: number = fs.statSync(inFile.fd).size;
        if (totalSize < FIXED_HEADER_LEN + 2) {
          throw new Error('歌曲包文件不完整');
        }
        const fixed: Uint8Array = readSeqFully(inFile.fd, FIXED_HEADER_LEN);
        if (fixed.length < FIXED_HEADER_LEN) {
          throw new Error('读取歌曲包头失败');
        }
        let magic: string = '';
        for (let i = 0; i < 8; i++) {
          magic += String.fromCharCode(fixed[i]);
        }
        if (magic !== PACK_MAGIC) {
          throw new Error('不是精卫音乐歌曲包');
        }
        const metaLen: number = new DataView(fixed.buffer).getUint32(8, true);
        if (metaLen <= 0 || metaLen > MAX_META_BYTES || FIXED_HEADER_LEN + metaLen > totalSize) {
          throw new Error('歌曲包元数据长度异常');
        }
        const metaBytes: Uint8Array = readSeqFully(inFile.fd, metaLen);
        if (metaBytes.length !== metaLen) {
          throw new Error('歌曲包元数据读取失败');
        }
        const metaText: string = util.TextDecoder.create('utf-8').decodeToString(metaBytes);
        const meta = JSON.parse(metaText) as SongPackMeta;
        if (!meta || typeof meta.audioSize !== 'number' || meta.audioSize <= 0 ||
          meta.audioSize > MAX_AUDIO_BYTES) {
          throw new Error('歌曲包音频信息无效');
        }
        const rawCoverSize: number = typeof meta.coverSize === 'number' ? meta.coverSize : 0;
        const coverSize: number = rawCoverSize >= 0 && rawCoverSize <= MAX_COVER_BYTES ?
          rawCoverSize : 0;
        const dataOffset: number = FIXED_HEADER_LEN + metaLen;
        if (dataOffset + meta.audioSize + coverSize > totalSize) {
          throw new Error('歌曲包数据长度不足');
        }

        let ext: string = extensionOf(fileNameOf(typeof meta.audioName === 'string' ? meta.audioName : ''));
        if (AUDIO_EXTENSIONS.indexOf(ext) < 0) {
          ext = 'mp3';
        }
        const rawBase: string = sanitizeFilePart(fileNameOf(
          typeof meta.audioName === 'string' ? meta.audioName : 'song'));
        const dot: number = rawBase.lastIndexOf('.');
        const baseWithoutExt: string = dot > 0 ? rawBase.substring(0, dot) : rawBase;
        const base: string = baseWithoutExt.trim().length > 0 ? baseWithoutExt.trim() : `歌曲_${Date.now()}`;
        const lrc: string = typeof meta.lrc === 'string' ? meta.lrc : '';
        const wantLrc: boolean = lrc.trim().length > 0;
        let coverExt: string = typeof meta.coverExt === 'string' ? meta.coverExt.toLowerCase() : '';
        if (COVER_EXTENSIONS.indexOf(coverExt) < 0) {
          coverExt = '';
        }
        const wantCover: boolean = coverSize > 0 && coverExt.length > 0;

        await PreferencesUtil.init(context);
        let targetDir: string = await PreferencesUtil.getDownloadPath(`${context.filesDir}/downloads`);
        if (targetDir.trim().length === 0) {
          targetDir = `${context.filesDir}/downloads`;
        }
        await this.activateDirPermission(targetDir);

        let names: string[] = this.pickTargetNames(targetDir, base, ext, wantLrc,
          wantCover ? coverExt : '');
        let finalBase: string = names[0];
        let audioName: string = names[1];
        let audioStagingPath: string = `${stagingDir}/${audioName}`;

        // 当前 fd 指针正好位于音频数据起始处，顺序流式解出音频到暂存目录。
        const outAudio: fs.File = fs.openSync(audioStagingPath,
          fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
        try {
          let copied: number = 0;
          while (copied < meta.audioSize) {
            const want: number = Math.min(COPY_CHUNK, meta.audioSize - copied);
            const chunk: Uint8Array = readSeqFully(inFile.fd, want);
            if (chunk.length === 0) {
              break;
            }
            writeSeqFully(outAudio.fd, chunk);
            copied += chunk.length;
          }
          if (copied !== meta.audioSize) {
            throw new Error(`解包音频不完整 (${copied}/${meta.audioSize})`);
          }
        } finally {
          fs.closeSync(outAudio);
        }

        if (wantLrc) {
          this.writeTextFile(`${stagingDir}/${finalBase}.lrc`, lrc);
        }
        let hasCoverFile: boolean = false;
        if (wantCover) {
          const coverBytes: Uint8Array = readSeqFully(inFile.fd, coverSize);
          if (coverBytes.length !== coverSize) {
            logWarn(`cover bytes short: ${coverBytes.length}/${coverSize}`);
          } else {
            const coverPath: string = `${stagingDir}/${finalBase}.${coverExt}`;
            const coverFile: fs.File = fs.openSync(coverPath,
              fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
            try {
              writeSeqFully(coverFile.fd, coverBytes);
            } finally {
              fs.closeSync(coverFile);
            }
            hasCoverFile = true;
          }
        }

        let audioSaved: boolean = await this.copyIntoDir(audioStagingPath, targetDir, audioName);
        let fallback: boolean = false;

        if (!audioSaved) {
          // 外部目录多种写入方式均失败时，兜底保存到应用沙箱默认下载目录，避免数据丢失。
          fallback = true;
          const sandboxDir: string = `${context.filesDir}/downloads`;
          this.ensureDir(sandboxDir);
          const sbNames: string[] = this.pickTargetNames(sandboxDir, base, ext, wantLrc,
            hasCoverFile ? coverExt : '');
          const sbBase: string = sbNames[0];
          const sbAudioName: string = sbNames[1];
          try {
            if (sbBase !== finalBase) {
              fs.renameSync(audioStagingPath, `${stagingDir}/${sbAudioName}`);
              if (wantLrc) {
                fs.renameSync(`${stagingDir}/${finalBase}.lrc`, `${stagingDir}/${sbBase}.lrc`);
              }
              if (hasCoverFile) {
                fs.renameSync(`${stagingDir}/${finalBase}.${coverExt}`,
                  `${stagingDir}/${sbBase}.${coverExt}`);
              }
            }
            audioStagingPath = `${stagingDir}/${sbAudioName}`;
            finalBase = sbBase;
            audioName = sbAudioName;
          } catch (renameErr) {
            throw new Error('准备兜底保存失败：' + errText(renameErr));
          }
          targetDir = sandboxDir;
          audioSaved = await this.copyIntoDir(audioStagingPath, targetDir, audioName);
        }

        let hasLyric: boolean = false;
        let hasCover: boolean = false;
        if (audioSaved) {
          const flags: boolean[] = await this.saveSidecarsFromStaging(stagingDir, finalBase,
            targetDir, wantLrc, coverExt, hasCoverFile);
          hasLyric = flags[0];
          hasCover = flags[1];
        }

        if (!audioSaved) {
          throw new Error('写入下载目录失败，请检查下载目录授权');
        }

        const title: string = typeof meta.title === 'string' && meta.title.length > 0 ?
          meta.title : finalBase;
        const singer: string = typeof meta.singer === 'string' ? meta.singer : '';
        const result: KnockReceiveResult = {
          id: this.nextResultId++,
          title: title,
          singer: singer,
          fileName: audioName,
          savedDir: targetDir,
          fallback: fallback,
          hasLyric: hasLyric,
          hasCover: hasCover
        };
        this.pendingResults.push(result);
        logInfo(`received song saved: dir=${targetDir} file=${result.fileName} fallback=${fallback}`);
        // 让 Index 在冷启动/后台拉起后切到本地页展示新文件。
        LaunchTarget.requestLocalTab();
        try {
          context.eventHub.emit('knockShareReceived', result.id);
        } catch (e) {
          logWarn('emit knockShareReceived failed: ' + errText(e));
        }
      } finally {
        try {
          fs.closeSync(inFile);
        } catch (e) {
          // ignore
        }
      }
    } catch (e) {
      logWarn('receive package failed: ' + errText(e));
      this.toast('接收歌曲失败：' + errText(e));
    } finally {
      this.cleanStagingDir(stagingDir);
    }
  }

  private cleanStagingDir(dir: string): void {
    try {
      if (!fs.accessSync(dir)) {
        return;
      }
      const names: string[] = fs.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        try {
          fs.unlinkSync(`${dir}/${names[i]}`);
        } catch (e) {
          // ignore
        }
      }
      fs.rmdirSync(dir);
    } catch (e) {
      logWarn('clean staging dir failed: ' + errText(e));
    }
  }

  /** 页面取出尚未提示过的接收结果（冷启动由 onPageShow 补取，热启动由事件回调即时取出，不重复）。 */
  consumeUnnotifiedResults(): KnockReceiveResult[] {
    const results: KnockReceiveResult[] = this.pendingResults.slice();
    this.pendingResults = [];
    return results;
  }
}
