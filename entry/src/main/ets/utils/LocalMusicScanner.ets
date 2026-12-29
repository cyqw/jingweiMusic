import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { LocalSong } from '../model/LocalSong';
import { LocalSidecar, SidecarFiles } from './LocalSidecar';

const AUDIO_EXTENSIONS: string[] = ['mp3', 'flac', 'm4a', 'aac', 'wav', 'ogg', 'opus'];

/** 把应用沙箱路径或 file:// URI 转换为文件系统可访问的路径。 */
export function resolveLocalPath(path: string): string {
  if (!path) {
    return '';
  }
  if (path.startsWith('file://')) {
    let resolved: string = '';
    try {
      resolved = new fileUri.FileUri(path).path;
    } catch (e) {
      console.warn('resolve local path failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
    if (resolved.length > 0) {
      try {
        if (fs.accessSync(resolved)) {
          return resolved;
        }
      } catch (e) {
        // 继续尝试 URI 对应的公共目录原始路径。
      }
    }
    // 公共“文档”目录 URI 的平台原始路径映射。
    const docsPrefix: string = 'file://docs/storage/Users/currentUser/';
    if (path.startsWith(docsPrefix)) {
      const suffix: string = path.substring(docsPrefix.length);
      const rawPath: string = `/storage/media/100/local/files/${suffix}`;
      try {
        if (fs.accessSync(rawPath)) {
          return rawPath;
        }
      } catch (e) {
        // ignore
      }
    }
    // 原始路径不可访问时直接保留 URI，fileIo 接口支持直接传入 URI。
    return path;
  }
  return path;
}

function extensionOf(fileName: string): string {
  const dot = fileName.lastIndexOf('.');
  return dot >= 0 ? fileName.substring(dot + 1).toLowerCase() : '';
}

/**
 * 递归扫描下载目录，列出所有音频文件。
 * 扫描失败（如权限被回收）时抛出异常，由界面提示用户重新选择目录授权。
 */
export class LocalMusicScanner {
  /** 由单个音频文件路径构造本地歌曲（含同目录封面/歌词 sidecar）。 */
  static createFromPath(path: string): LocalSong | null {
    const fullPath: string = resolveLocalPath(path);
    if (!fullPath) {
      return null;
    }
    try {
      let stat: fs.Stat;
      try {
        stat = fs.statSync(fullPath);
      } catch (statErr) {
        if (!fullPath.startsWith('file://')) {
          throw new Error(statErr instanceof Error ? statErr.message : 'stat failed');
        }
        const file = fs.openSync(fullPath, fs.OpenMode.READ_ONLY);
        try {
          stat = fs.statSync(file.fd);
        } finally {
          fs.closeSync(file);
        }
      }
      if (stat.isDirectory()) {
        return null;
      }
      const fileName = fullPath.substring(fullPath.lastIndexOf('/') + 1);
      if (AUDIO_EXTENSIONS.indexOf(extensionOf(fileName)) < 0) {
        return null;
      }
      const song = new LocalSong(fullPath, fileName, stat.size, stat.mtime);
      const sidecar: SidecarFiles = LocalSidecar.find(fullPath);
      song.localCoverPath = sidecar.coverPath;
      song.localLyricPath = sidecar.lyricPath;
      if (sidecar.coverPath.length > 0) {
        song.coverUrl = LocalSidecar.toUri(sidecar.coverPath);
      }
      return song;
    } catch (e) {
      console.warn('create local song from path failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      return null;
    }
  }

  static scan(directory: string): LocalSong[] {
    const root = resolveLocalPath(directory);
    if (!root) {
      return [];
    }
    const result: LocalSong[] = [];
    const entries: string[] = fs.listFileSync(root, { recursion: true });
    for (let i = 0; i < entries.length; i++) {
      let relative = entries[i];
      if (relative.startsWith('/')) {
        relative = relative.substring(1);
      }
      const fileName = relative.substring(relative.lastIndexOf('/') + 1);
      if (AUDIO_EXTENSIONS.indexOf(extensionOf(fileName)) < 0) {
        continue;
      }
      const fullPath = `${root}/${relative}`;
      try {
        const stat = fs.statSync(fullPath);
        if (stat.isDirectory()) {
          continue;
        }
        const song = new LocalSong(fullPath, fileName, stat.size, stat.mtime);
        const sidecar: SidecarFiles = LocalSidecar.find(fullPath);
        song.localCoverPath = sidecar.coverPath;
        song.localLyricPath = sidecar.lyricPath;
        if (sidecar.coverPath.length > 0) {
          song.coverUrl = LocalSidecar.toUri(sidecar.coverPath);
        }
        result.push(song);
      } catch (e) {
        console.warn('stat local song failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
    result.sort((a: LocalSong, b: LocalSong): number => b.modifiedTime - a.modifiedTime);
    return result;
  }
}
