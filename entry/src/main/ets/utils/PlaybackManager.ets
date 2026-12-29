import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { promptAction } from '@kit.ArkUI';
import { common, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { avSession } from '@kit.AVSessionKit';
import { image } from '@kit.ImageKit';
import { LoopMode, PlaybackTrack } from '../model/PlaybackTrack';
import { PreferencesUtil } from './PreferencesUtil';

const BUNDLE_NAME: string = 'com.cy.jingwei.music';
const ABILITY_NAME: string = 'EntryAbility';
const SESSION_TAG: string = 'JingweiPlayback';

/** 播放器对外广播的状态快照，用于驱动本地页底部控制栏。 */
export interface PlaybackSnapshot {
  key: string;
  title: string;
  singer: string;
  playing: boolean;
  positionMs: number;
  durationMs: number;
  loopMode: LoopMode;
}

/**
 * 本地文件播放器（进程内单例）。
 * 同一时刻只播放一个文件，支持顺序/单曲/随机循环与后台播放。
 */
export class PlaybackManager {
  private static instance: PlaybackManager | null = null;

  private context: common.UIAbilityContext | null = null;
  private player: media.AVPlayer | null = null;
  private currentTrack: PlaybackTrack | null = null;
  private openedFile: fs.File | null = null;
  private tracks: PlaybackTrack[] = [];
  private loopMode: LoopMode = LoopMode.SEQUENCE;

  private keyListener: ((key: string) => void) | null = null;
  private stateListeners: Array<(snapshot: PlaybackSnapshot) => void> = [];
  private tracksRefresher: (() => void) | null = null;

  private session: avSession.AVSession | null = null;
  private sessionActivated: boolean = false;
  private backgroundRunning: boolean = false;
  private queueItems: avSession.AVQueueItem[] = [];
  /** 车机歌单接入要求 avQueueImage；复用同一张图作为无封面曲目占位。 */
  private queueImage: image.PixelMap | null = null;

  private playing: boolean = false;
  private positionMs: number = 0;
  private durationMs: number = 0;
  private sessionUpdating: boolean = false;
  /** 并发发布时暂存一次状态更新，避免车机拿到过期的播放状态。 */
  private sessionUpdatePending: boolean = false;
  /** 避免并发读取同一首歌的时长。 */
  private durationLoading: boolean = false;
  /** 上次向 AVSession 同步进度的时间戳，用于 timeUpdate 节流，避免 IPC 调用过于频繁。 */
  private lastSessionUpdateMs: number = 0;
  /** 上次播放的 key（持久化），用于重启后恢复选中。 */
  private lastPlayedKey: string = '';
  /** 来电等系统中断导致暂停后，焦点恢复时是否自动继续播放。 */
  private resumeAfterInterrupt: boolean = false;

  static getInstance(): PlaybackManager {
    if (PlaybackManager.instance === null) {
      PlaybackManager.instance = new PlaybackManager();
    }
    return PlaybackManager.instance;
  }

  /** 应用启动时注入上下文，并异步准备媒体会话。 */
  init(context: common.UIAbilityContext): void {
    this.context = context;
    this.restorePreferences().catch((e: Error) => {
      console.warn('restore playback prefs failed: ' + e.message);
    });
    // 提前创建并激活 AVSession，确保连上车机后无需开始播放也能在媒体源列表中出现。
    this.ensureSession().then(() => {
      this.publishCurrentTrackToSession();
    }).catch((e: Error) => {
      console.warn('init av session failed: ' + e.message);
    });
  }

  private async restorePreferences(): Promise<void> {
    if (this.context !== null) {
      await PreferencesUtil.init(this.context);
    }
    const key = await PreferencesUtil.getLastPlayedKey();
    if (key.length > 0) {
      this.lastPlayedKey = key;
    }
    const mode = await PreferencesUtil.getLoopMode();
    this.loopMode = PlaybackManager.parseLoopMode(mode);
    this.emitState();
  }

  private static parseLoopMode(mode: string): LoopMode {
    if (mode === LoopMode.SINGLE) {
      return LoopMode.SINGLE;
    }
    if (mode === LoopMode.SHUFFLE) {
      return LoopMode.SHUFFLE;
    }
    return LoopMode.SEQUENCE;
  }

  setListener(listener: (key: string) => void): void {
    this.keyListener = listener;
  }

  /** 车机/播控中心触发播放但当前无曲目时，用于触发页面重新扫描本地目录。 */
  setTracksRefresher(refresher: () => void): void {
    this.tracksRefresher = refresher;
  }

  setStateListener(listener: (snapshot: PlaybackSnapshot) => void): void {
    this.stateListeners = [listener];
    this.emitState();
  }

  /** 详情页等页面追加监听，离开时移除，避免覆盖其它页面的监听。 */
  addStateListener(listener: (snapshot: PlaybackSnapshot) => void): void {
    if (this.stateListeners.indexOf(listener) < 0) {
      this.stateListeners.push(listener);
    }
    this.emitState();
  }

  removeStateListener(listener: (snapshot: PlaybackSnapshot) => void): void {
    this.stateListeners = this.stateListeners.filter((item: (snapshot: PlaybackSnapshot) => void) => {
      return item !== listener;
    });
  }

  /** 更新可播放列表，供顺序/随机切歌使用。 */
  setTracks(tracks: PlaybackTrack[]): void {
    this.tracks = tracks;
    // 队列项必须带封面，否则车机媒体中心会把歌单当成无内容并灰化按钮。
    this.ensureQueueImage().then(() => {
      this.buildQueueItems();
      this.updateQueueItems();
    }).catch((e: Error) => {
      console.warn('prepare queue image failed: ' + e.message);
    });
    if (this.currentTrack !== null) {
      // 同步当前曲目的元信息（封面可能异步加载后才到）。
      this.syncCurrentTrackMeta(tracks);
      return;
    }
    if (tracks.length === 0) {
      // 即使本地目录为空，也发布占位会话，让车机连接后可发现本应用。
      this.publishCurrentTrackToSession();
      return;
    }
    // 偏好可能还在异步读取中，先等待再选中。
    this.restorePreferences().then(() => {
      this.syncCurrentTrack(this.tracks);
    }).catch((e: Error) => {
      console.warn('restore before sync failed: ' + e.message);
      this.syncCurrentTrack(this.tracks);
    });
  }

  /** 当前曲目封面/标题等异步更新后，同步到通知栏媒体会话。 */
  private syncCurrentTrackMeta(tracks: PlaybackTrack[]): void {
    if (this.currentTrack === null) {
      return;
    }
    for (let i = 0; i < tracks.length; i++) {
      const item = tracks[i];
      if (item.key !== this.currentTrack.key) {
        continue;
      }
      const coverChanged = item.coverUrl.length > 0 && item.coverUrl !== this.currentTrack.coverUrl;
      const titleChanged = item.title.length > 0 && item.title !== this.currentTrack.title;
      const singerChanged = item.singer !== this.currentTrack.singer;
      if (!coverChanged && !titleChanged && !singerChanged) {
        return;
      }
      this.currentTrack.coverUrl = item.coverUrl;
      this.currentTrack.title = item.title;
      this.currentTrack.singer = item.singer;
      this.updateMetadata(this.currentTrack).catch((e: Error) => {
        console.warn('refresh current metadata failed: ' + e.message);
      });
      this.emitState();
      return;
    }
  }

  /**
   * 重启后恢复上次选中的曲目（不自动播放）：
   * - 若上次曲目存在则选中它；
   * - 若不存在则顺序模式选第一个，随机模式选一个随机曲目。
   */
  private syncCurrentTrack(tracks: PlaybackTrack[]): void {
    if (this.currentTrack !== null || tracks.length === 0) {
      return;
    }
    let target: PlaybackTrack | null = null;
    if (this.lastPlayedKey.length > 0) {
      for (let i = 0; i < tracks.length; i++) {
        if (tracks[i].key === this.lastPlayedKey) {
          const path = this.resolvePath(tracks[i].filePath);
          let exists = false;
          try {
            exists = path.length > 0 && fs.accessSync(path);
          } catch (e) {
            exists = false;
          }
          if (exists) {
            target = tracks[i];
          }
          break;
        }
      }
    }
    if (target === null) {
      if (this.loopMode === LoopMode.SHUFFLE) {
        const index = Math.floor(Math.random() * tracks.length);
        target = tracks[index];
      } else {
        target = tracks[0];
      }
    }
    this.currentTrack = target;
    this.playing = false;
    this.positionMs = 0;
    this.durationMs = 0;
    this.notifyKey();
    this.emitState();
    // 激活媒体会话并发布元数据/暂停态，使车机“音乐/USB”等媒体源可发现本应用。
    this.publishCurrentTrackToSession();
  }

  isPlaying(item: PlaybackTrack): boolean {
    return this.currentTrack !== null && this.currentTrack.key === item.key;
  }

  /** 当前正在播放/暂停的曲目，详情页用于切换歌词。 */
  getCurrentTrack(): PlaybackTrack | null {
    return this.currentTrack;
  }

  /** 当前播放队列长度，卡片冷启动时用于判断是否需要先加载本地曲目。 */
  getTrackCount(): number {
    return this.tracks.length;
  }

  /** 更新当前曲目的封面 URL，并同步到 AVSession 通知栏/锁屏。 */
  async updateTrackCoverUrl(coverUrl: string): Promise<void> {
    const track = this.currentTrack;
    if (track === null) {
      return;
    }
    track.coverUrl = coverUrl;
    await this.updateMetadata(track);
  }

  /**
   * 不启动播放器，直接读取本地文件的时长。
   * 车机媒体源在选中应用时需要元数据里有非零时长，否则播放按钮会灰化。
   */
  private async ensureCurrentDuration(): Promise<void> {
    const track = this.currentTrack;
    if (track === null || this.durationMs > 0 || this.durationLoading) {
      return;
    }
    const path = this.resolvePath(track.filePath);
    if (path.length === 0) {
      return;
    }
    this.durationLoading = true;
    let file: fs.File | null = null;
    let extractor: media.AVMetadataExtractor | null = null;
    try {
      file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      extractor = await media.createAVMetadataExtractor();
      extractor.fdSrc = { fd: file.fd };
      const metadata = await extractor.fetchMetadata();
      const duration = Number(metadata.duration);
      if (duration > 0) {
        this.durationMs = duration;
        console.info('extract current duration ok: ' + this.durationMs);
      }
    } catch (e) {
      console.warn('extract current duration failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    } finally {
      try {
        if (extractor !== null) {
          await extractor.release();
        }
      } catch (e) {
        // 忽略释放失败。
      }
      try {
        if (file !== null) {
          fs.closeSync(file);
        }
      } catch (e) {
        // 忽略关闭失败。
      }
      this.durationLoading = false;
    }
  }

  /** 将当前曲目发布到 AVSession（不开始播放），用于车机场景被媒体源发现。 */
  publishCurrentTrackToSession(): void {
    if (this.context === null) {
      return;
    }
    this.activateSession().then(async () => {
      let track = this.currentTrack;
      if (track === null) {
        track = this.pickDefaultTrackInternal();
        if (track !== null) {
          this.currentTrack = track;
          this.durationMs = 0;
          this.positionMs = 0;
          this.notifyKey();
          this.emitState();
        }
      }
      const queueImage = await this.ensureQueueImage();
      if (this.tracks.length === 0) {
        // 启动时本地目录可能尚未扫描完成；先发布一个带封面的占位队列，
        // 防止车机在选中媒体源时看到空队列并缓存“当前没有播放内容”。
        const placeholder: avSession.AVMediaDescription = {
          assetId: 'jingwei_placeholder',
          title: '精卫音乐',
          subtitle: '正在扫描本地歌曲',
          mediaType: 'audio'
        };
        if (queueImage !== null) {
          placeholder.mediaImage = queueImage;
        }
        this.queueItems = [{ itemId: 1, description: placeholder }];
      }
      await this.ensureCurrentDuration();
      await this.updateQueueItems();
      if (track !== null) {
        await this.updateMetadata(track);
      } else {
        // 无可播放曲目时也发布占位元数据，让车机连接后可立即显示本应用。
        await this.updatePlaceholderMetadata();
      }
      await this.updateSessionState();
      // 保持后台长时任务，使手机侧上划关闭后会话/进程仍可被系统保留，车机媒体源列表不消失。
      await this.startBackground();
    }).catch((e: Error) => {
      console.warn('publish session metadata failed: ' + e.message);
    });
  }

  /** 车机媒体中心通常按播放队列展示内容；无队列时会显示“当前没有播放内容”。 */
  private buildQueueItems(): void {
    const items: avSession.AVQueueItem[] = [];
    for (let i = 0; i < this.tracks.length; i++) {
      const item = this.tracks[i];
      const description: avSession.AVMediaDescription = {
        assetId: item.key,
        title: item.title,
        subtitle: item.singer,
        artist: item.singer,
        albumTitle: '精卫音乐',
        mediaType: 'audio'
      };
      if (item.coverUrl.length > 0) {
        description.mediaImage = item.coverUrl;
      } else if (this.queueImage !== null) {
        description.mediaImage = this.queueImage;
      }
      items.push({ itemId: i + 1, description: description });
    }
    this.queueItems = items;
  }

  private async updateQueueItems(): Promise<void> {
    const session = this.session;
    if (session === null) {
      return;
    }
    try {
      await session.setAVQueueItems(this.queueItems);
      await session.setAVQueueTitle('精卫音乐');
      console.info('set av queue items: count=' + this.queueItems.length);
    } catch (e) {
      console.warn('set av queue items failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  private refreshTracksIfEmpty(): void {
    if (this.tracks.length > 0 || this.tracksRefresher === null) {
      return;
    }
    try {
      this.tracksRefresher();
    } catch (e) {
      console.warn('refresh tracks failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  /** 车机连接/前台返回时重新发布会话，避免车机显示“当前没有播放内容”。 */
  republishForCar(): void {
    this.publishCurrentTrackToSession();
  }

  /**
   * 车机“音乐”通过 PlayMusicList 意图下发播放/上一首/下一首。
   * 这里把系统控制命令转成实际播放动作。
   */
  async handleCarPlayIntent(command: string): Promise<void> {
    console.info('car play intent received: command=' + command);
    if (this.tracks.length === 0) {
      this.refreshTracksIfEmpty();
      setTimeout(() => {
        const target = this.pickDefaultTrackInternal();
        if (target !== null) {
          this.play(target).catch((e: Error) => {
            console.warn('car intent delayed play failed: ' + e.message);
          });
        }
      }, 500);
      return;
    }
    if (command === 'playNext') {
      await this.playNext();
    } else if (command === 'playPrevious') {
      await this.playPrevious();
    } else {
      await this.togglePlayPause();
    }
  }

  /** 选一个可播放的默认曲目（上次播放 > 第一首 > 随机）。 */
  private pickDefaultTrack(): PlaybackTrack | null {
    if (this.tracks.length === 0) {
      this.refreshTracksIfEmpty();
      return null;
    }
    if (this.lastPlayedKey.length > 0) {
      for (let i = 0; i < this.tracks.length; i++) {
        if (this.tracks[i].key === this.lastPlayedKey) {
          const path = this.resolvePath(this.tracks[i].filePath);
          try {
            if (path.length > 0 && fs.accessSync(path)) {
              return this.tracks[i];
            }
          } catch (e) {
            // ignore
          }
          break;
        }
      }
    }
    if (this.loopMode === LoopMode.SHUFFLE) {
      return this.tracks[Math.floor(Math.random() * this.tracks.length)];
    }
    return this.tracks[0];
  }

  private async playDefaultFromCar(): Promise<void> {
    if (this.tracks.length === 0) {
      this.refreshTracksIfEmpty();
      // 等待扫描结果回填后再尝试一次。
      setTimeout(() => {
        const target = this.pickDefaultTrackInternal();
        if (target !== null) {
          this.play(target).catch((e: Error) => {
            console.warn('delayed car play failed: ' + e.message);
          });
        }
      }, 500);
      return;
    }
    const target = this.pickDefaultTrackInternal();
    if (target !== null) {
      await this.play(target);
    }
  }

  private pickDefaultTrackInternal(): PlaybackTrack | null {
    if (this.tracks.length === 0) {
      return null;
    }
    if (this.lastPlayedKey.length > 0) {
      for (let i = 0; i < this.tracks.length; i++) {
        if (this.tracks[i].key === this.lastPlayedKey) {
          const path = this.resolvePath(this.tracks[i].filePath);
          try {
            if (path.length > 0 && fs.accessSync(path)) {
              return this.tracks[i];
            }
          } catch (e) {
            // ignore
          }
          break;
        }
      }
    }
    if (this.loopMode === LoopMode.SHUFFLE) {
      return this.tracks[Math.floor(Math.random() * this.tracks.length)];
    }
    return this.tracks[0];
  }

  private async updatePlaceholderMetadata(): Promise<void> {
    const session = this.session;
    if (session === null) {
      return;
    }
    try {
      const metadata: avSession.AVMetadata = {
        assetId: 'jingwei_placeholder',
        title: '精卫音乐',
        artist: '未选择歌曲',
        album: '精卫音乐',
        avQueueId: 'jingwei_local',
        avQueueName: '精卫音乐'
      };
      const queueImage = await this.ensureQueueImage();
      if (queueImage !== null) {
        metadata.avQueueImage = queueImage;
        metadata.mediaImage = queueImage;
      }
      await session.setAVMetadata(metadata);
    } catch (e) {
      console.warn('set placeholder metadata failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  getLoopMode(): LoopMode {
    return this.loopMode;
  }

  /** 顺序播放 -> 单曲循环 -> 随机播放 -> 顺序播放。 */
  cycleLoopMode(): void {
    if (this.loopMode === LoopMode.SEQUENCE) {
      this.loopMode = LoopMode.SINGLE;
    } else if (this.loopMode === LoopMode.SINGLE) {
      this.loopMode = LoopMode.SHUFFLE;
    } else {
      this.loopMode = LoopMode.SEQUENCE;
    }
    this.applyLoopMode();
    this.emitState();
    this.saveLoopMode();
  }

  setLoopMode(mode: LoopMode): void {
    console.info('setLoopMode called: mode=' + mode + ', prev=' + this.loopMode);
    this.loopMode = mode;
    this.applyLoopMode();
    this.emitState();
    this.saveLoopMode();
  }

  private saveLoopMode(): void {
    PreferencesUtil.setLoopMode(this.loopMode).catch((e: Error) => {
      console.warn('save loop mode failed: ' + e.message);
    });
  }

  /** 下载列表行的点击行为：同一文件再次点击停止，其它文件直接播放。 */
  async toggle(item: PlaybackTrack): Promise<void> {
    if (this.currentTrack !== null && this.currentTrack.key === item.key) {
      this.stop();
      return;
    }
    await this.play(item);
  }

  /** 本地列表点击：同一首在暂停/继续之间切换，其它歌曲直接播放。 */
  async playTrack(item: PlaybackTrack): Promise<void> {
    if (this.currentTrack !== null && this.currentTrack.key === item.key) {
      await this.togglePlayPause();
      return;
    }
    await this.play(item);
  }

  async togglePlayPause(): Promise<void> {
    if (this.currentTrack === null) {
      await this.playDefaultFromCar();
      return;
    }
    if (this.playing) {
      await this.pause();
      return;
    }
    // 重启后仅恢复了选中曲目但尚未创建播放器：此时直接播放该曲目。
    if (this.player === null) {
      await this.play(this.currentTrack);
      return;
    }
    await this.resume();
  }

  async resume(): Promise<void> {
    const player = this.player;
    if (player === null) {
      // 车机/播控中心在无播放器状态下触发播放：从当前或默认曲目开始。
      const target = this.currentTrack ?? this.pickDefaultTrackInternal();
      if (target !== null) {
        await this.play(target);
      } else {
        await this.playDefaultFromCar();
      }
      return;
    }
    const state = player.state;
    if (state === 'paused') {
      await Promise.resolve(player.play()).catch((e: Error) => {
        console.warn('resume play failed: ' + e.message);
      });
      return;
    }
    if (state === 'completed') {
      try {
        player.seek(0);
      } catch (e) {
        console.warn('seek on replay failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      }
      await Promise.resolve(player.play()).catch((e: Error) => {
        console.warn('replay failed: ' + e.message);
      });
      return;
    }
    if (state === 'prepared' || state === 'initialized') {
      await Promise.resolve(player.play()).catch((e: Error) => {
        console.warn('play prepared failed: ' + e.message);
      });
    }
  }

  async pause(): Promise<void> {
    this.resumeAfterInterrupt = false;
    await this.pauseInternal();
  }

  /** 暂停播放；fromInterrupt 为 true 时保留“中断结束后自动继续播放”标记。 */
  private async pauseInternal(fromInterrupt: boolean = false): Promise<void> {
    if (!fromInterrupt) {
      this.resumeAfterInterrupt = false;
    }
    const player = this.player;
    if (player === null) {
      return;
    }
    this.playing = false;
    try {
      if (player.state === 'playing') {
        await Promise.resolve(player.pause());
      }
    } catch (e) {
      console.warn('pause failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
    this.emitState();
    this.updateSessionState();
  }

  /** 处理系统音频焦点中断：来电暂停，通话结束后恢复播放。 */
  private handleAudioInterrupt(info: audio.InterruptEvent): void {
    console.info(`audio interrupt hint=${info.hintType} force=${info.forceType}`);
    if (info.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE) {
      if (this.playing) {
        this.resumeAfterInterrupt = true;
        this.pauseInternal(true).catch((e: Error) => {
          console.warn('interrupt pause failed: ' + e.message);
        });
      }
      return;
    }
    if (info.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP) {
      // 彻底失去焦点，不再自动恢复。
      this.resumeAfterInterrupt = false;
      if (this.playing) {
        this.pauseInternal(true).catch((e: Error) => {
          console.warn('interrupt stop pause failed: ' + e.message);
        });
      }
      return;
    }
    if (info.hintType === audio.InterruptHint.INTERRUPT_HINT_RESUME) {
      if (this.resumeAfterInterrupt) {
        this.resumeAfterInterrupt = false;
        this.resume().catch((e: Error) => {
          console.warn('interrupt resume failed: ' + e.message);
        });
      }
    }
  }

  /** 蓝牙/有线耳机断开或关机导致旧输出设备不可用时暂停播放。 */
  private handleOutputDeviceChanged(info: audio.AudioStreamDeviceChangeInfo): void {
    if (info.changeReason !== audio.AudioStreamDeviceChangeReason.REASON_OLD_DEVICE_UNAVAILABLE) {
      return;
    }
    console.info('audio output device unavailable, pause playback');
    if (this.playing) {
      this.pause().catch((e: Error) => {
        console.warn('pause on device lost failed: ' + e.message);
      });
    }
  }

  /** 播放下一首；随机模式下随机选择（只有一首时重播当前）。 */
  async playNext(): Promise<void> {
    const next = this.nextIndex(1);
    if (next < 0) {
      return;
    }
    await this.play(this.tracks[next]);
  }

  async playPrevious(): Promise<void> {
    const prev = this.nextIndex(-1);
    if (prev < 0) {
      return;
    }
    await this.play(this.tracks[prev]);
  }

  seek(positionMs: number): void {
    const player = this.player;
    if (player === null) {
      return;
    }
    const target = Math.min(Math.max(positionMs, 0), this.durationMs > 0 ? this.durationMs : positionMs);
    this.positionMs = target;
    try {
      player.seek(target);
    } catch (e) {
      console.warn('seek failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
    this.emitState();
    this.updateSessionState();
  }

  /** 停止当前播放并释放资源。 */
  stop(): void {
    this.resumeAfterInterrupt = false;
    this.releasePlayer();
    // 保留后台任务与媒体会话，以便车机/播控中心仍可发现并重新发起播放。
    this.updateSessionState();
    if (this.currentTrack !== null) {
      this.startBackground();
    } else {
      this.stopBackground();
    }
  }

  private nextIndex(step: number): number {
    if (this.tracks.length === 0) {
      return -1;
    }
    if (this.tracks.length === 1) {
      return 0;
    }
    if (this.loopMode === LoopMode.SHUFFLE) {
      const current = this.currentIndex();
      let index = Math.floor(Math.random() * this.tracks.length);
      if (index === current) {
        index = (index + 1) % this.tracks.length;
      }
      return index;
    }
    const current = this.currentIndex();
    if (current < 0) {
      return 0;
    }
    const size = this.tracks.length;
    return ((current + step) % size + size) % size;
  }

  private currentIndex(): number {
    if (this.currentTrack === null) {
      return -1;
    }
    for (let i = 0; i < this.tracks.length; i++) {
      if (this.tracks[i].key === this.currentTrack.key) {
        return i;
      }
    }
    return -1;
  }

  private releasePlayer(): void {
    if (this.currentTrack !== null) {
      this.currentTrack.isPlaying = false;
      this.currentTrack = null;
    }
    this.playing = false;
    this.positionMs = 0;
    this.durationMs = 0;
    const player = this.player;
    this.player = null;
    if (player) {
      try {
        if (player.state !== 'released') {
          player.release();
        }
      } catch (e) {
        console.warn('release player failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
    this.closeFile();
    this.notifyKey();
    this.emitState();
  }

  private closeFile(): void {
    if (this.openedFile) {
      try {
        fs.closeSync(this.openedFile);
      } catch (e) {
        console.warn('close file failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      }
      this.openedFile = null;
    }
  }

  /** 解析文件路径：沙箱路径或 file:// URI 都转换为可访问路径，必要时保留 URI。 */
  private resolvePath(filePath: string): string {
    if (!filePath) {
      return '';
    }
    if (filePath.startsWith('file://')) {
      let resolved: string = '';
      try {
        resolved = new fileUri.FileUri(filePath).path;
      } catch (e) {
        console.warn('resolve file uri failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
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
        if (fs.accessSync(filePath)) {
          return filePath;
        }
      } catch (e) {
        // ignore
      }
      return resolved.length > 0 ? resolved : filePath;
    }
    return filePath;
  }

  private saveLastPlayed(key: string): void {
    this.lastPlayedKey = key;
    PreferencesUtil.setLastPlayedKey(key).catch((e: Error) => {
      console.warn('save last played failed: ' + e.message);
    });
  }

  private async play(item: PlaybackTrack, startPositionMs: number = 0): Promise<void> {
    const path = this.resolvePath(item.filePath);
    if (!path) {
      promptAction.showToast({ message: '文件不存在或路径无效' });
      return;
    }
    // 先停止上一个文件，但保留长时任务/会话，避免切换歌曲时反复申请。
    this.releasePlayer();

    let file: fs.File;
    try {
      file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    } catch (e) {
      console.error('open file failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      promptAction.showToast({ message: '无法打开文件' });
      return;
    }
    this.openedFile = file;
    let statSize: number = 0;
    try {
      statSize = fs.statSync(file.fd).size;
    } catch (e) {
      console.warn('stat file failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
    if (statSize <= 0) {
      this.closeFile();
      promptAction.showToast({ message: '文件为空' });
      return;
    }

    try {
      const player = await media.createAVPlayer();
      this.player = player;
      player.on('stateChange', (state: media.AVPlayerState) => {
        if (state === 'initialized') {
          try {
            const rendererInfo: audio.AudioRendererInfo = {
              usage: audio.StreamUsage.STREAM_USAGE_MUSIC,
              rendererFlags: 0
            };
            player.audioRendererInfo = rendererInfo;
          } catch (e) {
            console.warn('set audio renderer failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
          }
          player.prepare().catch((e: Error) => {
            console.warn('prepare failed: ' + e.message);
          });
        } else if (state === 'prepared') {
          this.durationMs = player.duration;
          if (this.currentTrack) {
            this.updateMetadata(this.currentTrack);
          }
          if (startPositionMs > 0) {
            try {
              player.seek(Math.min(startPositionMs, Math.max(0, player.duration - 100)));
            } catch (e) {
              console.warn('seek on resume failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
            }
          }
          player.play().catch((e: Error) => {
            console.warn('play failed: ' + e.message);
          });
        } else if (state === 'playing') {
          this.playing = true;
          this.durationMs = player.duration;
          this.emitState();
          this.updateSessionState();
        } else if (state === 'paused') {
          this.playing = false;
          this.emitState();
          this.updateSessionState();
        } else if (state === 'completed') {
          this.onCompleted();
        } else if (state === 'error') {
          promptAction.showToast({ message: '播放失败' });
          this.stop();
        }
      });
      player.on('timeUpdate', (time: number) => {
        this.positionMs = time;
        this.emitState();
        // 基于播放器事件（非定时器）节流同步：每 2 秒更新一次通知栏进度，
        // 利用 PlaybackPosition.updateTime 时间戳由系统自动推算进度，避免 IPC 超时。
        const now = Date.now();
        if (now - this.lastSessionUpdateMs >= 2000) {
          this.lastSessionUpdateMs = now;
          this.updateSessionState();
        }
      });
      player.on('durationUpdate', (duration: number) => {
        this.durationMs = duration;
        this.emitState();
      });
      player.on('error', (err: Error) => {
        console.error('playback error: ' + JSON.stringify(err));
      });
      // 来电话等音频焦点变化：暂停并在通话结束后自动继续。
      player.on('audioInterrupt', (info: audio.InterruptEvent) => {
        this.handleAudioInterrupt(info);
      });
      // 蓝牙耳机关机/断开等旧输出设备不可用：暂停播放。
      player.on('audioOutputDeviceChangeWithInfo', (info: audio.AudioStreamDeviceChangeInfo) => {
        this.handleOutputDeviceChanged(info);
      });
      const descriptor: media.AVFileDescriptor = { fd: file.fd, offset: 0, length: statSize };
      this.currentTrack = item;
      item.isPlaying = true;
      this.playing = true;
      this.durationMs = 0;
      this.positionMs = startPositionMs;
      this.notifyKey();
      this.emitState();
      this.saveLastPlayed(item.key);
      await this.activateSession();
      this.startBackground();
      player.fdSrc = descriptor;
    } catch (e) {
      console.error('create player failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      promptAction.showToast({ message: '播放器创建失败' });
      this.stop();
    }
  }

  private onCompleted(): void {
    this.playing = false;
    this.positionMs = 0;
    this.emitState();
    if (this.loopMode === LoopMode.SINGLE) {
      const player = this.player;
      if (player !== null) {
        try {
          player.seek(0);
        } catch (e) {
          console.warn('seek on single loop failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
        }
        Promise.resolve(player.play()).catch((e: Error) => {
          console.warn('single loop replay failed: ' + e.message);
        });
      }
      return;
    }
    if (this.tracks.length > 0) {
      this.playNext().catch((e: Error) => {
        console.warn('auto next failed: ' + e.message);
      });
      return;
    }
    this.stop();
  }

  private notifyKey(): void {
    const key = this.currentTrack !== null ? this.currentTrack.key : '';
    if (this.keyListener) {
      this.keyListener(key);
    }
  }

  private emitState(): void {
    if (this.stateListeners.length === 0) {
      return;
    }
    const key = this.currentTrack !== null ? this.currentTrack.key : '';
    const title = this.currentTrack !== null ? this.currentTrack.title : '';
    const singer = this.currentTrack !== null ? this.currentTrack.singer : '';
    const snapshot: PlaybackSnapshot = {
      key: key,
      title: title,
      singer: singer,
      playing: this.playing,
      positionMs: this.positionMs,
      durationMs: this.durationMs,
      loopMode: this.loopMode
    };
    for (let i = 0; i < this.stateListeners.length; i++) {
      this.stateListeners[i](snapshot);
    }
  }

  private async ensureSession(): Promise<void> {
    if (this.session !== null || this.context === null) {
      return;
    }
    try {
      const session = await avSession.createAVSession(this.context, SESSION_TAG, 'audio');
      session.on('play', () => {
        this.resume().catch((e: Error) => {
          console.warn('session play failed: ' + e.message);
        });
      });
      session.on('pause', () => {
        this.pause().catch((e: Error) => {
          console.warn('session pause failed: ' + e.message);
        });
      });
      session.on('stop', () => {
        this.stop();
      });
      session.on('playNext', () => {
        if (this.tracks.length === 0) {
          this.refreshTracksIfEmpty();
          setTimeout(() => {
            this.playNext().catch((e: Error) => {
              console.warn('session next delayed failed: ' + e.message);
            });
          }, 500);
          return;
        }
        this.playNext().catch((e: Error) => {
          console.warn('session next failed: ' + e.message);
        });
      });
      session.on('playPrevious', () => {
        if (this.tracks.length === 0) {
          this.refreshTracksIfEmpty();
          setTimeout(() => {
            this.playPrevious().catch((e: Error) => {
              console.warn('session previous delayed failed: ' + e.message);
            });
          }, 500);
          return;
        }
        this.playPrevious().catch((e: Error) => {
          console.warn('session previous failed: ' + e.message);
        });
      });
      session.on('seek', (time: number) => {
        this.seek(time);
      });
      session.on('playWithAssetId', (assetId: string) => {
        for (let i = 0; i < this.tracks.length; i++) {
          if (this.tracks[i].key === assetId) {
            this.play(this.tracks[i]).catch((e: Error) => {
              console.warn('session playWithAssetId failed: ' + e.message);
            });
            return;
          }
        }
        this.refreshTracksIfEmpty();
      });
      session.on('setLoopMode', (mode: avSession.LoopMode) => {
        console.info('setLoopMode event received from system: mode=' + mode);
        // 系统发送的是当前循环模式，应用端计算下一个模式：顺序→单曲→随机→顺序
        let nextMode: LoopMode;
        if (this.loopMode === LoopMode.SEQUENCE) {
            nextMode = LoopMode.SINGLE;
        } else if (this.loopMode === LoopMode.SINGLE) {
            nextMode = LoopMode.SHUFFLE;
        } else {
            nextMode = LoopMode.SEQUENCE;
        }
        this.setLoopMode(nextMode);
      });
      this.session = session;
    } catch (e) {
      console.warn('create av session failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  private async activateSession(): Promise<void> {
    await this.ensureSession();
    const session = this.session;
    if (session === null) {
      return;
    }
    // 系统会在应用退到后台、被其他媒体抢占时取消激活。每次发布前重新激活，
    // 否则车机媒体中心会显示“当前没有播放内容”且播放/下一首按钮灰化。
    try {
      await session.activate();
      this.sessionActivated = true;
      console.info('activate av session ok');
    } catch (e) {
      // 激活失败时仍允许后续写入元数据/状态，避免车机端看不到会话内容；下次再尝试激活。
      this.sessionActivated = true;
      console.warn('activate av session failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  /** 车机媒体中心要求歌单图片，这里生成一张应用主题色占位图。 */
  private async ensureQueueImage(): Promise<image.PixelMap | null> {
    if (this.queueImage !== null) {
      return this.queueImage;
    }
    try {
      const width = 32;
      const height = 32;
      const pixels = new Uint8Array(width * height * 4);
      for (let i = 0; i < width * height; i++) {
        pixels[i * 4] = 10;
        pixels[i * 4 + 1] = 89;
        pixels[i * 4 + 2] = 247;
        pixels[i * 4 + 3] = 255;
      }
      this.queueImage = await image.createPixelMap(pixels.buffer, {
        size: { height: height, width: width },
        srcPixelFormat: image.PixelMapFormat.RGBA_8888,
        pixelFormat: image.PixelMapFormat.RGBA_8888
      });
      console.info('create av queue image ok');
    } catch (e) {
      console.warn('create av queue image failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
    return this.queueImage;
  }

  private async updateMetadata(item: PlaybackTrack): Promise<void> {
    const session = this.session;
    if (session === null) {
      return;
    }
    try {
      const metadata: avSession.AVMetadata = {
        assetId: item.key,
        title: item.title,
        artist: item.singer,
        album: '精卫音乐',
        avQueueId: 'jingwei_local',
        avQueueName: '精卫音乐',
        duration: this.durationMs
      };
      const queueImage = await this.ensureQueueImage();
      if (queueImage !== null) {
        // 歌单图片是车机接入歌单的必填字段。
        metadata.avQueueImage = queueImage;
      }
      if (item.coverUrl.length > 0) {
        metadata.mediaImage = item.coverUrl;
      } else if (queueImage !== null) {
        metadata.mediaImage = queueImage;
      }
      console.info('set av metadata: title=' + item.title + ', queueImage=' + (queueImage !== null));
      await session.setAVMetadata(metadata);
    } catch (e) {
      console.warn('set metadata failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  private async updateSessionState(): Promise<void> {
    const session = this.session;
    if (session === null || !this.sessionActivated) {
      console.warn('updateSessionState skipped: session=' + (session ? 'ok' : 'null') +
        ', activated=' + this.sessionActivated);
      return;
    }
    if (this.sessionUpdating) {
      // 不丢弃这次更新：车机可能正按最新状态决定是否启用播放按钮。
      this.sessionUpdatePending = true;
      return;
    }
    this.sessionUpdating = true;
    try {
      const state: avSession.AVPlaybackState = {
        state: this.playing ? avSession.PlaybackState.PLAYBACK_STATE_PLAY :
          avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
        speed: 1.0,
        position: {
          elapsedTime: this.positionMs,
          updateTime: Date.now()
        },
        bufferedTime: this.durationMs > 0 ? this.durationMs : this.positionMs,
        loopMode: this.toAvLoopMode(),
        activeItemId: this.currentIndex() + 1
      };
      await session.setAVPlaybackState(state);
      console.info('updateSessionState ok: playing=' + this.playing + ', pos=' + this.positionMs + ', dur=' + this.durationMs);
    } catch (e) {
      console.warn('set playback state failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    } finally {
      this.sessionUpdating = false;
      if (this.sessionUpdatePending) {
        this.sessionUpdatePending = false;
        this.updateSessionState();
      }
    }
  }

  private applyLoopMode(): void {
    this.updateSessionState();
  }

  private toAvLoopMode(): avSession.LoopMode {
    if (this.loopMode === LoopMode.SINGLE) {
      return avSession.LoopMode.LOOP_MODE_SINGLE;
    }
    if (this.loopMode === LoopMode.SHUFFLE) {
      return avSession.LoopMode.LOOP_MODE_SHUFFLE;
    }
    return avSession.LoopMode.LOOP_MODE_SEQUENCE;
  }

  private fromAvLoopMode(mode: avSession.LoopMode): LoopMode {
    if (mode === avSession.LoopMode.LOOP_MODE_SINGLE) {
      return LoopMode.SINGLE;
    }
    if (mode === avSession.LoopMode.LOOP_MODE_SHUFFLE) {
      return LoopMode.SHUFFLE;
    }
    return LoopMode.SEQUENCE;
  }

  /** 申请音频后台长时任务，使锁屏/切后台后继续播放。 */
  private async startBackground(): Promise<void> {
    if (this.backgroundRunning || this.context === null) {
      return;
    }
    try {
      const info: wantAgent.WantAgentInfo = {
        wants: [
          {
            bundleName: BUNDLE_NAME,
            abilityName: ABILITY_NAME
          }
        ],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent = await wantAgent.getWantAgent(info);
      await backgroundTaskManager.startBackgroundRunning(this.context,
        backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK, agent);
      this.backgroundRunning = true;
    } catch (e) {
      console.warn('start background running failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  private async stopBackground(): Promise<void> {
    if (!this.backgroundRunning || this.context === null) {
      return;
    }
    this.backgroundRunning = false;
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
    } catch (e) {
      console.warn('stop background running failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }
}
