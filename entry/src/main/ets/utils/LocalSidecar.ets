import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';

export interface SidecarFiles {
  coverPath: string;
  lyricPath: string;
}

interface ImageExtension {
  ext: string;
}

const IMAGE_EXTENSIONS: string[] = ['.jpg', '.jpeg', '.png', '.webp', '.bmp'];

function resolveAudioPath(path: string): string {
  if (!path) {
    return '';
  }
  if (path.startsWith('file://')) {
    let resolved: string = '';
    try {
      resolved = new fileUri.FileUri(path).path;
    } catch (e) {
      resolved = '';
    }
    if (resolved.length > 0) {
      try {
        if (fs.accessSync(resolved)) {
          return resolved;
        }
      } catch (e) {
        // 原始路径不可访问时继续尝试 URI。
      }
    }
    try {
      if (fs.accessSync(path)) {
        return path;
      }
    } catch (e) {
      // ignore
    }
    return resolved.length > 0 ? resolved : path;
  }
  return path;
}

/**
 * 查找与音频文件同目录、同文件名的歌词（.lrc）与图片（.jpg/.jpeg/.png/.webp/.bmp）文件。
 */
export class LocalSidecar {
  static find(audioPath: string): SidecarFiles {
    const result: SidecarFiles = { coverPath: '', lyricPath: '' };
    const path: string = resolveAudioPath(audioPath);
    const slash: number = path.lastIndexOf('/');
    if (slash <= 0) {
      return result;
    }
    const directory: string = path.substring(0, slash);
    const fileName: string = path.substring(slash + 1);
    const dot: number = fileName.lastIndexOf('.');
    const baseName: string = (dot > 0 ? fileName.substring(0, dot) : fileName).toLowerCase();
    if (baseName.length === 0) {
      return result;
    }
    try {
      const entries: string[] = fs.listFileSync(directory);
      for (let i = 0; i < entries.length; i++) {
        const entry: string = entries[i];
        const lower: string = entry.toLowerCase();
        if (result.lyricPath.length === 0 && lower === `${baseName}.lrc`) {
          result.lyricPath = `${directory}/${entry}`;
          continue;
        }
        if (result.coverPath.length === 0 && lower.indexOf(`${baseName}.`) === 0) {
          const ext: string = lower.substring(baseName.length);
          if (IMAGE_EXTENSIONS.indexOf(ext) >= 0) {
            result.coverPath = `${directory}/${entry}`;
          }
        }
      }
    } catch (e) {
      console.warn('find local sidecar failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
    return result;
  }

  static toUri(path: string): string {
    if (path.length === 0) {
      return '';
    }
    try {
      return fileUri.getUriFromPath(path);
    } catch (e) {
      console.warn('local sidecar to uri failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      return path;
    }
  }

  static readLyric(path: string): string {
    if (path.length === 0) {
      return '';
    }
    try {
      if (!fs.accessSync(path)) {
        return '';
      }
      return fs.readTextSync(path).replace(/^\uFEFF/, '').trim();
    } catch (e) {
      console.warn('read local lyric failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      return '';
    }
  }

  /** 把歌词与封面缓存保存到音频同目录（同名 .lrc 与图片文件）。 */
  static async saveSidecars(audioPath: string, coverUrl: string, lrc: string): Promise<SidecarFiles> {
    const saved: SidecarFiles = { coverPath: '', lyricPath: '' };
    const path: string = resolveAudioPath(audioPath);
    const slash: number = path.lastIndexOf('/');
    if (slash <= 0) {
      return saved;
    }
    const directory: string = path.substring(0, slash);
    const fileName: string = path.substring(slash + 1);
    const dot: number = fileName.lastIndexOf('.');
    const baseName: string = dot > 0 ? fileName.substring(0, dot) : fileName;
    if (baseName.length === 0) {
      return saved;
    }
    const existing: SidecarFiles = LocalSidecar.find(path);
    if (lrc.trim().length > 0) {
      const lyricPath: string = existing.lyricPath.length > 0 ? existing.lyricPath :
        `${directory}/${baseName}.lrc`;
      if (LocalSidecar.writeLyric(lyricPath, lrc)) {
        saved.lyricPath = lyricPath;
      }
    } else {
      saved.lyricPath = existing.lyricPath;
    }
    if (existing.coverPath.length > 0) {
      saved.coverPath = existing.coverPath;
      return saved;
    }
    if (coverUrl.startsWith('http://') || coverUrl.startsWith('https://')) {
      const extInfo: ImageExtension = LocalSidecar.imageExtension(coverUrl);
      const coverPath: string = `${directory}/${baseName}.${extInfo.ext}`;
      if (await LocalSidecar.downloadCover(coverUrl, coverPath)) {
        saved.coverPath = coverPath;
      }
    }
    return saved;
  }

  private static imageExtension(url: string): ImageExtension {
    const path: string = url.split('?')[0].split('#')[0].toLowerCase();
    for (let i = 0; i < IMAGE_EXTENSIONS.length; i++) {
      if (path.endsWith(IMAGE_EXTENSIONS[i])) {
        return { ext: IMAGE_EXTENSIONS[i].substring(1) };
      }
    }
    return { ext: 'jpg' };
  }

  private static writeLyric(path: string, lrc: string): boolean {
    let file: fs.File | null = null;
    try {
      file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, lrc);
      return true;
    } catch (e) {
      console.warn('write local lyric failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      return false;
    } finally {
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (e) {
          // ignore
        }
      }
    }
  }

  private static async downloadCover(url: string, targetPath: string): Promise<boolean> {
    const client = http.createHttp();
    try {
      const resp = await client.request(url, {
        method: http.RequestMethod.GET,
        header: {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36',
          'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8'
        },
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 20000
      });
      if (resp.responseCode !== 200) {
        return false;
      }
      const data = resp.result as ArrayBuffer;
      if (!data || data.byteLength === 0) {
        return false;
      }
      let file: fs.File | null = null;
      try {
        file = fs.openSync(targetPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
        fs.writeSync(file.fd, data);
        return true;
      } catch (e) {
        console.warn('write local cover failed: ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
        return false;
      } finally {
        if (file !== null) {
          try {
            fs.closeSync(file);
          } catch (e) {
            // ignore
          }
        }
      }
    } catch (e) {
      console.warn('download local cover failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      return false;
    } finally {
      client.destroy();
    }
  }
}
