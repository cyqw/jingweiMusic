import { common } from '@kit.AbilityKit';
import { fileShare } from '@kit.CoreFileKit';
import { formBindingData, formProvider } from '@kit.FormKit';
import { PlaybackManager, PlaybackSnapshot } from './PlaybackManager';
import { SongMetaCache } from './SongMetaCache';
import { LyricFlowResult, LyricFlowUtil } from './LyricFlowUtil';
import { LyricLine, lyricIndexAtTime, parseLrc } from './LyricUtil';
import { PreferencesUtil } from './PreferencesUtil';
import { LocalMusicScanner } from './LocalMusicScanner';
import { CardPlaybackState, CardStateStore } from './CardStateStore';

const LYRIC_RETRY_MS: number = 5000;

/**
 * 主应用进程内的卡片状态同步器。
 * 监听播放器状态，把歌名/歌手/当前歌词写入沙箱文件，并通知桌面卡片刷新。
 * 卡片进程无法直接访问播放器，因此统一走 CardStateStore + formProvider。
 */
export class CardStateService {
  private static instance: CardStateService | null = null;

  private context: common.UIAbilityContext | null = null;
  private listener: (snapshot: PlaybackSnapshot) => void =
    (snapshot: PlaybackSnapshot): void => {
      this.onSnapshot(snapshot);
    };
  private lyricKey: string = '';
  private lyricLines: LyricLine[] = [];
  private lastLyricReadMs: number = 0;
  private lastState: CardPlaybackState | null = null;
  private lastUpdateMs: number = 0;
  private lastSnapshot: PlaybackSnapshot | null = null;
  /** 正在为哪首歌联网补歌词，避免重复请求。 */
  private fetchingLyricKey: string = '';
  /** 应用正常退出流程中置为 true，阻止后续播放器回调把状态改回“播放中”。 */
  private stopped: boolean = false;

  static getInstance(): CardStateService {
    if (CardStateService.instance === null) {
      CardStateService.instance = new CardStateService();
    }
    return CardStateService.instance;
  }

  /** 由 EntryAbility 启动时调用，注册监听并刷新一次桌面卡片。 */
  init(context: common.UIAbilityContext): void {
    if (this.context !== null) {
      return;
    }
    this.context = context;
    PlaybackManager.getInstance().addStateListener(this.listener);
    this.refreshForms();
  }

  private onSnapshot(snapshot: PlaybackSnapshot): void {
    if (this.context === null || this.stopped) {
      return;
    }
    this.lastSnapshot = snapshot;
    // 空快照（进程刚启动、尚未加载曲目）不覆盖卡片上次的展示内容。
    if (snapshot.key.length === 0 && snapshot.title.length === 0) {
      return;
    }
    this.ensureLyrics(snapshot);

    let currentLyric = '';
    let nextLyric = '';
    if (this.lyricLines.length > 0) {
      const index = lyricIndexAtTime(snapshot.positionMs, this.lyricLines);
      if (index >= 0 && index < this.lyricLines.length) {
        currentLyric = this.lyricLines[index].text;
        const next = index + 1;
        if (next < this.lyricLines.length) {
          nextLyric = this.lyricLines[next].text;
        }
      }
    }

    const state: CardPlaybackState = {
      title: snapshot.title,
      singer: snapshot.singer,
      playing: snapshot.playing,
      currentLyric: currentLyric,
      nextLyric: nextLyric
    };
    if (!this.isStateChanged(state)) {
      return;
    }
    this.lastState = state;
    CardStateStore.write(this.context.filesDir, state);
    this.refreshForms();

    const now = Date.now();
    if (now - this.lastUpdateMs > 60000) {
      console.info(`card state updated: ${snapshot.title}/${currentLyric}`);
      this.lastUpdateMs = now;
    }
  }

  private isStateChanged(state: CardPlaybackState): boolean {
    const last = this.lastState;
    if (last === null) {
      return true;
    }
    return last.title !== state.title || last.singer !== state.singer ||
      last.playing !== state.playing || last.currentLyric !== state.currentLyric ||
      last.nextLyric !== state.nextLyric;
  }

  /** 歌词优先使用本地缓存；缓存缺失时每 5 秒重试一次（详情页联网加载后会写入缓存）。 */
  private ensureLyrics(snapshot: PlaybackSnapshot): void {
    if (this.context === null || snapshot.key.length === 0) {
      return;
    }
    const now = Date.now();
    const keyChanged = this.lyricKey !== snapshot.key;
    const missing = this.lyricLines.length === 0 && now - this.lastLyricReadMs >= LYRIC_RETRY_MS;
    if (!keyChanged && !missing) {
      return;
    }
    this.lyricKey = snapshot.key;
    this.lastLyricReadMs = now;
    const cached = SongMetaCache.get(this.context, snapshot.key);
    if (cached !== null && cached.lrc.length > 0) {
      this.lyricLines = parseLrc(cached.lrc);
      return;
    }
    this.lyricLines = [];
    this.fetchLyricsFromCloud(snapshot);
  }

  /** 本地没有歌词缓存时联网补一次，成功后写入缓存并刷新卡片。 */
  private async fetchLyricsFromCloud(snapshot: PlaybackSnapshot): Promise<void> {
    if (this.context === null || snapshot.title.length === 0 ||
      this.fetchingLyricKey === snapshot.key) {
      return;
    }
    const key = snapshot.key;
    this.fetchingLyricKey = key;
    try {
      const result: LyricFlowResult = await LyricFlowUtil.searchSong(snapshot.title, snapshot.singer);
      if (this.context === null || result.lrc.length === 0) {
        return;
      }
      SongMetaCache.put(this.context, key, result.coverUrl, result.lrc, true);
      if (this.lyricKey === key) {
        this.lyricLines = parseLrc(result.lrc);
        const last = this.lastSnapshot;
        if (last !== null && last.key === key) {
          this.onSnapshot(last);
        }
      }
    } catch (e) {
      console.warn('card lyric fetch failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    } finally {
      if (this.fetchingLyricKey === key) {
        this.fetchingLyricKey = '';
      }
    }
  }

  /**
   * 卡片 call 事件冷启动应用时，Index 页面还未加载，播放队列为空。
   * 这里按已保存的下载目录扫描本地歌曲，保证卡片按钮可用。
   */
  async prepareForCardAction(): Promise<void> {
    if (this.context === null || PlaybackManager.getInstance().getTrackCount() > 0) {
      return;
    }
    try {
      await PreferencesUtil.init(this.context);
      const defaultPath = `${this.context.filesDir}/downloads`;
      const dir = await PreferencesUtil.getDownloadPath(defaultPath);
      if (dir.length === 0) {
        return;
      }
      // 冷启动时尚未走 Index 的初始化流程，file:// 目录需要先恢复授权才能扫描。
      if (dir.startsWith('file://')) {
        try {
          await fileShare.activatePermission([{
            uri: dir,
            operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
          }]);
        } catch (e) {
          console.warn('card activate download permission failed: ' +
            (e instanceof Error ? e.message : JSON.stringify(e)));
        }
      }
      const songs = LocalMusicScanner.scan(dir);
      console.info('card scan local songs count=' + songs.length);
      if (songs.length > 0) {
        PlaybackManager.getInstance().setTracks(songs);
      }
    } catch (e) {
      console.warn('prepare card action tracks failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  /**
   * 应用进程即将退出（杀进程/重新部署）时，把卡片状态改为暂停，
   * 避免桌面上残留暂停图标而实际已没有播放。
   */
  markPlaybackStopped(): void {
    if (this.context === null) {
      return;
    }
    this.stopped = true;
    this.resetPlayingState();
  }

  /**
   * 新进程启动时调用：上次进程被强杀或重新部署后，卡片可能残留“播放中”，
   * 这里按暂停复位，但仍允许后续正常播放更新状态。
   */
  resetStalePlaying(): void {
    this.stopped = false;
    this.resetPlayingState();
  }

  private resetPlayingState(): void {
    if (this.context === null) {
      return;
    }
    const state = CardStateStore.read(this.context.filesDir);
    if (!state.playing) {
      return;
    }
    state.playing = false;
    this.lastState = state;
    CardStateStore.write(this.context.filesDir, state);
    this.refreshForms();
  }

  /** 通知所有已添加的卡片刷新。 */
  refreshForms(): void {
    if (this.context === null) {
      return;
    }
    const ids = CardStateStore.readFormIds(this.context.filesDir);
    if (ids.length === 0) {
      return;
    }
    const state = CardStateStore.read(this.context.filesDir);
    const data = formBindingData.createFormBindingData(CardStateStore.toFormRecord(state));
    for (let i = 0; i < ids.length; i++) {
      formProvider.updateForm(ids[i], data).catch((e: Error) => {
        console.warn('update form failed: ' + e.message);
      });
    }
  }
}
