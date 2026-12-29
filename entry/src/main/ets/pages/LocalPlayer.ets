import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { SourceApi } from '../model/SourceApi';
import { SongItem } from '../model/SongItem';
import { LoopMode, PlaybackTrack } from '../model/PlaybackTrack';
import { DownloadItem, DownloadManager, DownloadState } from '../utils/DownloadManager';
import { PlaybackManager, PlaybackSnapshot } from '../utils/PlaybackManager';
import { AudioTagReader, AudioTags } from '../utils/AudioTagReader';
import { SongMetaCache } from '../utils/SongMetaCache';
import { resolveLocalPath } from '../utils/LocalMusicScanner';
import { LocalSidecar, SidecarFiles } from '../utils/LocalSidecar';
import { LyricFlowResult, LyricFlowUtil } from '../utils/LyricFlowUtil';
import {
  formatTime,
  LYRIC_LINE_HEIGHT,
  LyricLine,
  lyricIndexAtTime,
  parseLrc
} from '../utils/LyricUtil';
import { SafeAreaUtil } from '../utils/SafeAreaUtil';
import { BackgroundTransform, PreferencesUtil } from '../utils/PreferencesUtil';

/** 本地列表跳转详情页时携带的参数。 */
class LocalPlayerParams {
  key: string = '';
  filePath: string = '';
  title: string = '';
  singer: string = '';
  songId: string = '';
  playUrl: string = '';
}

/** 本地歌曲详情页：封面、歌词与底部播放控制。 */
@Entry
@Component
struct LocalPlayer {
  @State currentKey: string = '';
  @State title: string = '';
  @State singer: string = '';
  @State album: string = '';
  @State year: string = '';
  @State coverUrl: string = '';
  @State lyricLines: LyricLine[] = [];
  @State lyricVersion: number = 0;
  @State lyricIndex: number = -1;
  @State lyricLoading: boolean = false;
  @State lyricError: string = '';
  @State playing: boolean = false;
  @State positionMs: number = 0;
  @State durationMs: number = 0;
  @State loopMode: LoopMode = LoopMode.SEQUENCE;
  /** true：封面放大、歌词只显示三行；false：歌词区域放大。 */
  @State imageExpanded: boolean = false;
  @State seeking: boolean = false;
  /** 横屏时切换到沉浸式全屏播放器布局。 */
  @StorageProp('isLandscapeVp') @Watch('onLandscapeChange') isLandscape: boolean = false;
  /** 横屏控制栏是否可见，5 秒无操作后自动隐藏。 */
  @State controlsVisible: boolean = true;
  /** 横屏背景图缩放与位移（拖动背景 / 双指捏合缩放）。 */
  @State backgroundScale: number = 1;
  @State backgroundOffsetX: number = 0;
  @State backgroundOffsetY: number = 0;
  private backgroundDragBaseX: number = 0;
  private backgroundDragBaseY: number = 0;
  private backgroundPinchBaseScale: number = 1;
  /** 当前歌曲 key，用于记录/恢复背景图缩放与位置。 */
  private backgroundTransformKey: string = '';
  /** 全局挖孔屏安全区（vp）。 */
  @StorageProp('safeAreaLeftVp') safeLeft: number = 0;
  @StorageProp('safeAreaRightVp') safeRight: number = 0;
  @StorageProp('safeAreaTopVp') safeTop: number = 0;
  @StorageProp('safeAreaBottomVp') safeBottom: number = 0;
  @StorageProp('screenHeightVp') screenHeightVp: number = 380;
  @StorageProp('screenWidthVp') screenWidthVp: number = 820;

  private context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private lyricScroller: Scroller = new Scroller();
  private params: LocalPlayerParams = new LocalPlayerParams();
  private loadToken: number = 0;
  private loadingKey: string = '';
  private hideControlsTimer: number = -1;

  private stateListener: (snapshot: PlaybackSnapshot) => void = (snapshot: PlaybackSnapshot): void => {
    this.playing = snapshot.playing;
    this.loopMode = snapshot.loopMode;
    this.durationMs = snapshot.durationMs;
    if (!this.seeking) {
      this.positionMs = snapshot.positionMs;
    }
    if (snapshot.key.length > 0 && snapshot.key !== this.currentKey) {
      this.currentKey = snapshot.key;
      this.title = snapshot.title;
      this.singer = snapshot.singer;
      this.loadMetaForCurrent();
    } else if (snapshot.key.length > 0) {
      this.title = snapshot.title;
      this.singer = snapshot.singer;
    }
    this.updateLyricIndex(this.positionMs);
  };

  private clearHideTimer(): void {
    if (this.hideControlsTimer !== -1) {
      clearTimeout(this.hideControlsTimer);
      this.hideControlsTimer = -1;
    }
  }

  private scheduleHideControls(): void {
    this.clearHideTimer();
    if (!this.isLandscape) {
      return;
    }
    this.hideControlsTimer = setTimeout(() => {
      this.hideControlsTimer = -1;
      if (this.isLandscape) {
        if (this.seeking) {
          this.scheduleHideControls();
          return;
        }
        this.controlsVisible = false;
      }
    }, 5000);
  }

  private showControls(): void {
    this.controlsVisible = true;
    this.scheduleHideControls();
  }

  /** 控制栏显示时点击其它区域立即隐藏。 */
  private hideControlsNow(): void {
    this.clearHideTimer();
    if (this.isLandscape) {
      this.controlsVisible = false;
    }
  }

  /** 横竖屏切换（含流转到车机/大屏）时的布局与控件状态调整。 */
  private onLandscapeChange(): void {
    if (this.isLandscape) {
      // 横屏始终显示大封面，不再保留竖屏的三行歌词模式。
      this.imageExpanded = false;
      this.showControls();
    } else {
      this.clearHideTimer();
      this.controlsVisible = true;
    }
    // 布局重建后立即把歌词重新定位到当前播放进度。
    this.recenterLyricsAfterOrientation();
  }

  /** 旋转导致歌词列表重建时，按当前进度重新居中当前句。 */
  private recenterLyricsAfterOrientation(): void {
    if (this.lyricLines.length === 0) {
      return;
    }
    const index = this.lyricIndex >= 0 ? this.lyricIndex
      : lyricIndexAtTime(this.positionMs, this.lyricLines);
    if (index < 0) {
      return;
    }
    // 旋转后布局/列表重建有延迟，多点重试确保定位成功。
    setTimeout(() => {
      this.forceScrollToLyric(index);
    }, 80);
    setTimeout(() => {
      this.forceScrollToLyric(index);
    }, 300);
    setTimeout(() => {
      this.forceScrollToLyric(index);
    }, 800);
  }

  private forceScrollToLyric(index: number): void {
    try {
      this.lyricScroller.scrollToIndex(index, false, ScrollAlign.CENTER);
    } catch (e) {
      console.warn('recenter lyric failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  aboutToAppear(): void {
    this.readParams();
    SafeAreaUtil.init();
    PlaybackManager.getInstance().addStateListener(this.stateListener);
    if (this.isLandscape) {
      this.showControls();
    }
    if (this.params.key.length > 0) {
      this.loadMeta(this.params.key, this.params.filePath, this.params.title,
        this.params.singer, this.params.songId, this.params.playUrl);
    }
  }

  aboutToDisappear(): void {
    PlaybackManager.getInstance().removeStateListener(this.stateListener);
    this.clearHideTimer();
  }

  onPageShow(): void {
    // 从其它页面返回时重新对齐一次歌词位置。
    this.updateLyricIndex(this.positionMs);
  }

  private readParams(): void {
    const raw = router.getParams() as LocalPlayerParams;
    if (!raw) {
      return;
    }
    this.params.key = raw.key ?? '';
    this.params.filePath = raw.filePath ?? '';
    this.params.title = raw.title ?? '';
    this.params.singer = raw.singer ?? '';
    this.params.songId = raw.songId ?? '';
    this.params.playUrl = raw.playUrl ?? '';
    this.currentKey = this.params.key;
    this.title = this.params.title;
    this.singer = this.params.singer;
  }

  /** 当前播放曲目变化后，重新加载对应歌词与封面。 */
  private loadMetaForCurrent(): void {
    const track = PlaybackManager.getInstance().getCurrentTrack();
    if (track === null) {
      if (this.currentKey.length > 0) {
        this.loadMeta(this.currentKey, this.params.filePath, this.params.title,
          this.params.singer, this.params.songId, this.params.playUrl);
      }
      return;
    }
    this.loadMeta(track.key, track.filePath, track.title, track.singer, '', '');
  }

  private async loadMeta(key: string, filePath: string, title: string, singer: string,
    songId: string, playUrl: string): Promise<void> {
    if (!key || this.loadingKey === key) {
      return;
    }
    this.loadingKey = key;
    const token = ++this.loadToken;
    this.coverUrl = '';
    this.album = '';
    this.year = '';
    this.backgroundScale = 1;
    this.backgroundOffsetX = 0;
    this.backgroundOffsetY = 0;
    this.backgroundTransformKey = key;
    this.loadSavedBackgroundTransform(key);
    this.lyricLines = [];
    this.lyricIndex = -1;
    this.lyricError = '';
    this.lyricVersion++;

    // 详情页同样优先显示 MP3/FLAC 标签中的歌名与歌手，缺失时回退到传入值。
    let tags: AudioTags = {
      title: '', artist: '', album: '', albumArtist: '', track: '', year: '', genre: ''
    };
    if (filePath.length > 0) {
      tags = AudioTagReader.read(resolveLocalPath(filePath));
    }
    const songTitle: string = tags.title.length > 0 ? tags.title : title;
    const songSinger: string = tags.artist.length > 0 ? tags.artist : singer;
    this.title = songTitle.length > 0 ? songTitle : this.title;
    this.singer = songSinger.length > 0 ? songSinger : this.singer;
    this.album = tags.album;
    this.year = tags.year;

    // 优先读取音频同目录下的同名图片与歌词文件。
    let localCoverUrl: string = '';
    let localLrc: string = '';
    if (filePath.length > 0) {
      const sidecar: SidecarFiles = LocalSidecar.find(filePath);
      if (sidecar.coverPath.length > 0) {
        localCoverUrl = LocalSidecar.toUri(sidecar.coverPath);
      }
      if (sidecar.lyricPath.length > 0) {
        localLrc = LocalSidecar.readLyric(sidecar.lyricPath);
      }
    }
    if (localCoverUrl.length > 0 && localLrc.length > 0) {
      await this.applyMeta(localCoverUrl, localLrc);
      this.loadingKey = '';
      return;
    }

    const cached = SongMetaCache.get(this.context, key);
    if (cached !== null &&
      (localCoverUrl.length > 0 || localLrc.length > 0 || cached.coverUrl.length > 0 ||
        (cached.lrc.length > 0 && cached.coverChecked === true))) {
      const cachedCover: string = localCoverUrl.length > 0 ? localCoverUrl : cached.coverUrl;
      const cachedLrc: string = localLrc.length > 0 ? localLrc : cached.lrc;
      const persistedCover: string = await this.persistMetaSidecars(filePath, cachedCover, cachedLrc);
      await this.applyMeta(persistedCover, cachedLrc);
      this.loadingKey = '';
      return;
    }

    this.lyricLoading = true;
    try {
      let song: SongItem | null = null;
      if (songId.length > 0 && playUrl.length > 0) {
        song = {
          id: songId,
          title: songTitle,
          singer: songSinger,
          playUrl: playUrl,
          coverUrl: ''
        };
      }
      if (song === null) {
        song = await this.findSongSource(filePath, key, songTitle, songSinger);
      }
      if (token !== this.loadToken) {
        return;
      }
      if (song === null) {
        // 非当前数据源下载的本地文件：歌词和封面都从云端匹配。
        const assets: LyricFlowResult = await LyricFlowUtil.searchSong(songTitle, songSinger);
        if (token !== this.loadToken) {
          return;
        }
        const coverUrl: string = localCoverUrl.length > 0 ? localCoverUrl : assets.coverUrl;
        const lrc: string = localLrc.length > 0 ? localLrc : assets.lrc;
        if (lrc.length > 0 || coverUrl.length > 0) {
          const persistedCover: string = await this.persistMetaSidecars(filePath, coverUrl, lrc);
          await this.applyMeta(persistedCover, lrc);
          SongMetaCache.put(this.context, key, persistedCover, lrc, true);
        }
        if (lrc.length === 0) {
          this.lyricError = '暂无歌词';
        }
        return;
      }
      const meta = await SourceApi.fetchSongMeta(song);
      if (token !== this.loadToken) {
        return;
      }
      const metaCover: string = localCoverUrl.length > 0 ? localCoverUrl : meta.coverUrl;
      const metaLrc: string = localLrc.length > 0 ? localLrc : meta.lrc;
      if (metaLrc.length > 0 || metaCover.length > 0) {
        const persistedCover: string = await this.persistMetaSidecars(filePath, metaCover, metaLrc);
        await this.applyMeta(persistedCover, metaLrc);
        SongMetaCache.put(this.context, key, persistedCover, metaLrc);
      }
      if (metaLrc.length === 0 || metaCover.length === 0) {
        // 歌词或封面缺失时，从云端补齐。
        const assets: LyricFlowResult = await LyricFlowUtil.searchSong(songTitle, songSinger);
        if (token !== this.loadToken) {
          return;
        }
        const coverUrl: string = localCoverUrl.length > 0 ? localCoverUrl :
          (assets.coverUrl.length > 0 ? assets.coverUrl : metaCover);
        const lrc: string = localLrc.length > 0 ? localLrc :
          (assets.lrc.length > 0 ? assets.lrc : metaLrc);
        if (coverUrl !== metaCover || lrc !== metaLrc) {
          const persistedCover: string = await this.persistMetaSidecars(filePath, coverUrl, lrc);
          await this.applyMeta(persistedCover, lrc);
          SongMetaCache.put(this.context, key, persistedCover, lrc, true);
        }
        if (lrc.length === 0) {
          this.lyricError = '暂无歌词';
        }
      }
    } catch (e) {
      if (token === this.loadToken) {
        this.lyricError = '歌词加载失败';
      }
      console.warn('load local song meta failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    } finally {
      if (token === this.loadToken) {
        this.lyricLoading = false;
        this.loadingKey = '';
      }
    }
  }

  /** 优先用下载记录定位歌曲，其次按“标题 + 歌手”搜索站点。 */
  private async findSongSource(filePath: string, key: string,
    title: string, singer: string): Promise<SongItem | null> {
    const items = DownloadManager.getInstance().getItems();
    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      if (item.state !== DownloadState.COMPLETED || !item.playUrl || !item.songId) {
        continue;
      }
      if (this.sameFile(item.filePath, filePath, key)) {
        return {
          id: item.songId,
          title: item.title,
          singer: item.singer,
          playUrl: item.playUrl,
          coverUrl: ''
        };
      }
    }

    // 路径没匹配上时，允许用歌曲名/歌手匹配下载记录。
    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      if (item.state === DownloadState.COMPLETED && item.playUrl && item.songId &&
        item.title === title && (singer.length === 0 || item.singer === singer)) {
        return {
          id: item.songId,
          title: item.title,
          singer: item.singer,
          playUrl: item.playUrl,
          coverUrl: ''
        };
      }
    }

    if (!title) {
      return null;
    }
    try {
      const results = await SourceApi.search(`${title} ${singer}`.trim(), 1);
      if (results.length === 0) {
        return null;
      }
      for (let i = 0; i < results.length; i++) {
        if (results[i].title === title && (singer.length === 0 || results[i].singer === singer)) {
          return results[i];
        }
      }
      for (let i = 0; i < results.length; i++) {
        if (results[i].title === title) {
          return results[i];
        }
      }
      return results.length === 1 ? results[0] : null;
    } catch (e) {
      console.warn('search local song meta failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      return null;
    }
  }

  /** 将在线/缓存的封面和歌词落盘为音频同目录的同名图片与 .lrc 文件。 */
  private async persistMetaSidecars(filePath: string, coverUrl: string, lrc: string): Promise<string> {
    if (filePath.length === 0) {
      return coverUrl;
    }
    const saved: SidecarFiles = await LocalSidecar.saveSidecars(filePath, coverUrl, lrc);
    if (saved.coverPath.length > 0) {
      return LocalSidecar.toUri(saved.coverPath);
    }
    return coverUrl;
  }

  private sameFile(itemPath: string, filePath: string, key: string): boolean {
    if (!itemPath) {
      return false;
    }
    if (itemPath === filePath || itemPath === key) {
      return true;
    }
    const resolvedItem = resolveLocalPath(itemPath);
    const resolvedFile = resolveLocalPath(filePath);
    return resolvedItem.length > 0 && resolvedFile.length > 0 && resolvedItem === resolvedFile;
  }

  private async applyMeta(coverUrl: string, lrc: string): Promise<void> {
    this.coverUrl = coverUrl;
    this.lyricVersion++;
    this.lyricLines = parseLrc(lrc);
    this.lyricIndex = -1;
    if (this.lyricLines.length > 0) {
      setTimeout(() => {
        this.resetLyricScroll();
        this.updateLyricIndex(this.positionMs);
      }, 0);
    }
    // 同步封面到 AVSession 通知栏/锁屏，使其显示原生音乐播放器样式。
    if (coverUrl.length > 0) {
      try {
        await PlaybackManager.getInstance().updateTrackCoverUrl(coverUrl);
      } catch (e) {
        console.warn('update track cover url failed: ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
  }

  private updateLyricIndex(positionMs: number): void {
    if (this.lyricLines.length === 0) {
      return;
    }
    const index = lyricIndexAtTime(positionMs, this.lyricLines);
    if (index !== this.lyricIndex) {
      this.lyricIndex = index;
      this.scrollToIndex(index);
    }
  }

  private resetLyricScroll(): void {
    try {
      this.lyricScroller.scrollToIndex(0, false, ScrollAlign.START);
    } catch (e) {
      console.warn('reset lyric scroll failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  private scrollToIndex(index: number): void {
    if (index < 0) {
      return;
    }
    setTimeout(() => {
      try {
        this.lyricScroller.scrollToIndex(index, true, ScrollAlign.CENTER);
      } catch (e) {
        console.warn('scroll lyric failed: ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }, 40);
  }

  private toggleImageMode(): void {
    this.imageExpanded = !this.imageExpanded;
    setTimeout(() => {
      this.scrollToIndex(this.lyricIndex >= 0 ? this.lyricIndex : 0);
    }, 60);
  }

  private loopIcon(): Resource {
    if (this.loopMode === LoopMode.SINGLE) {
      return $r('sys.symbol.repeat_1');
    }
    if (this.loopMode === LoopMode.SHUFFLE) {
      return $r('sys.symbol.shuffle');
    }
    return $r('sys.symbol.repeat');
  }

  private loopLabel(): string {
    if (this.loopMode === LoopMode.SINGLE) {
      return '单曲循环';
    }
    if (this.loopMode === LoopMode.SHUFFLE) {
      return '随机播放';
    }
    return '顺序播放';
  }

  private onSeekChange(value: number, mode: SliderChangeMode): void {
    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
      this.seeking = true;
      this.positionMs = value;
      return;
    }
    this.seeking = false;
    this.positionMs = value;
    PlaybackManager.getInstance().seek(value);
  }

  @Builder
  BackButton() {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.arrow_left'))
        .fontSize(22)
        .fontColor(['#333333'])
    }
    .width(40)
    .height(40)
    .backgroundColor('#CCFFFFFF')
    .shadow({ radius: 8, color: '#1A000000' })
    .position({
      x: this.safeLeft + 12,
      y: this.isLandscape ? this.safeTop + 40 : this.safeTop + 10
    })
    .onClick(() => {
      router.back();
    })
  }

  @Builder
  CoverPlaceholder(size: number) {
    Column() {
      SymbolGlyph($r('sys.symbol.music'))
        .fontSize(size * 0.34)
        .fontColor(['#9AA7B4'])
    }
    .width(size)
    .height(size)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('#E6ECF2')
    .borderRadius(size > 120 ? 20 : 12)
  }

  @Builder
  CoverLarge(size: number) {
    Column() {
      if (this.coverUrl.length > 0) {
        Image(this.coverUrl)
          .width(size)
          .height(size)
          .objectFit(ImageFit.Cover)
          .borderRadius(size > 200 ? 20 : 14)
          .onClick(() => {
            this.toggleImageMode();
          })
      } else {
        Stack() {
          this.CoverPlaceholder(size)
        }
        .onClick(() => {
          this.toggleImageMode();
        })
      }

      Text(this.title.length > 0 ? this.title : '未知歌曲')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 14 })
        .padding({ left: 24, right: 24 })

      Text(this.singer.length > 0 ? this.singer : '未知歌手')
        .fontSize(13)
        .fontColor('#888888')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 5 })

      if (this.albumMetaText().length > 0) {
        Text(this.albumMetaText())
          .fontSize(12)
          .fontColor('#AAAAAA')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 3 })
      }
    }
    .width('100%')
    .padding({ top: 8 })
  }

  /** 专辑与年份的组合文案。 */
  private albumMetaText(): string {
    if (this.album.length > 0 && this.year.length > 0) {
      return `${this.album} · ${this.year}`;
    }
    return this.album.length > 0 ? this.album : this.year;
  }

  @Builder
  CoverCompact() {
    Row() {
      if (this.coverUrl.length > 0) {
        Image(this.coverUrl)
          .width(88)
          .height(88)
          .objectFit(ImageFit.Cover)
          .borderRadius(12)
          .onClick(() => {
            this.toggleImageMode();
          })
      } else {
        Stack() {
          this.CoverPlaceholder(88)
        }
        .onClick(() => {
          this.toggleImageMode();
        })
      }

      Column() {
        Text(this.title.length > 0 ? this.title : '未知歌曲')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.singer.length > 0 ? this.singer : '未知歌手')
          .fontSize(13)
          .fontColor('#888888')
          .margin({ top: 6 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 14 })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 6 })
  }

  @Builder
  LyricList(fixedHeight: number, dark: boolean) {
    List({ scroller: this.lyricScroller }) {
      ForEach(this.lyricLines, (line: LyricLine, index: number) => {
        ListItem() {
          Text(line.text)
            .fontSize(this.lyricFontSize(index === this.lyricIndex))
            .fontWeight(index === this.lyricIndex ? FontWeight.Bold : FontWeight.Normal)
            .fontColor(index === this.lyricIndex ? '#31C27C' : (dark ? '#D9FFFFFF' : '#9AA0A6'))
            .textAlign(TextAlign.Center)
            .width('100%')
            .padding({ left: 28, right: 28 })
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .height(this.lyricItemHeight())
      }, (line: LyricLine, index: number) => `${this.lyricVersion}_${this.currentKey}_${line.timeMs}_${index}`)
    }
    .width('100%')
    .height(fixedHeight > 0 ? fixedHeight : '100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
  }

  /** 歌词字号：横屏全屏与竖屏都使用放大字号，横屏更大。 */
  private lyricFontSize(active: boolean): number {
    if (this.isLandscape) {
      return active ? 34 : 28;
    }
    return active ? 24 : 18;
  }

  /** 歌词行高：留出上下行继续显示的空间。 */
  private lyricItemHeight(): number {
    return this.isLandscape ? 56 : 48;
  }

  @Builder
  LyricArea(dark: boolean) {
    if (this.lyricLoading) {
      if (this.imageExpanded) {
        Column() {
          LoadingProgress().width(26).height(26)
        }
        .width('100%')
        .height(LYRIC_LINE_HEIGHT * 3)
        .justifyContent(FlexAlign.Center)
      } else {
        Column() {
          LoadingProgress().width(28).height(28)
          Text('歌词加载中...')
            .fontSize(13)
            .fontColor(dark ? '#B3FFFFFF' : '#999999')
            .margin({ top: 8 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      }
    } else if (this.lyricLines.length > 0) {
      if (this.imageExpanded) {
        this.LyricList(LYRIC_LINE_HEIGHT * 3, dark)
      } else {
        Column() {
          this.LyricList(0, dark)
        }
        .width('100%')
        .layoutWeight(1)
      }
    } else {
      if (this.imageExpanded) {
        Column() {
          Text(this.lyricError.length > 0 ? this.lyricError : '暂无歌词')
            .fontSize(13)
            .fontColor(dark ? '#B3FFFFFF' : '#999999')
        }
        .width('100%')
        .height(LYRIC_LINE_HEIGHT * 3)
        .justifyContent(FlexAlign.Center)
      } else {
        Column() {
          Text(this.lyricError.length > 0 ? this.lyricError : '暂无歌词')
            .fontSize(14)
            .fontColor(dark ? '#B3FFFFFF' : '#999999')
          if (!this.isLandscape) {
            Text('点击封面可展开歌词')
              .fontSize(12)
              .fontColor('#B0B6BC')
              .margin({ top: 8 })
              .onClick(() => {
                this.toggleImageMode();
              })
          }
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      }
    }
  }

  @Builder
  ControlBarContent() {
    Column() {
      Row() {
        Text(formatTime(this.positionMs))
          .fontSize(11)
          .fontColor('#999999')
          .width(44)
        Slider({
          value: this.positionMs,
          min: 0,
          max: this.durationMs > 0 ? this.durationMs : 1,
          style: SliderStyle.OutSet
        })
          .layoutWeight(1)
          .blockColor('#31C27C')
          .selectedColor('#31C27C')
          .trackColor('#DDE3EA')
          .onChange((value: number, mode: SliderChangeMode) => {
            this.onSeekChange(value, mode);
            this.scheduleHideControls();
          })
        Text(formatTime(this.durationMs))
          .fontSize(11)
          .fontColor('#999999')
          .width(44)
          .textAlign(TextAlign.End)
      }
      .width('100%')

      Row() {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.loopIcon())
            .fontSize(22)
            .fontColor([this.loopMode === LoopMode.SEQUENCE ? '#4A4A4A' : '#31C27C'])
        }
        .width(48)
        .height(48)
        .backgroundColor('#F2F4F7')
        .accessibilityText(this.loopLabel())
        .onClick(() => {
          this.showControls();
          PlaybackManager.getInstance().cycleLoopMode();
        })

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.backward_end_fill'))
            .fontSize(24)
            .fontColor(['#333333'])
        }
        .width(52)
        .height(52)
        .backgroundColor('#F2F4F7')
        .accessibilityText('上一首')
        .onClick(() => {
          this.showControls();
          PlaybackManager.getInstance().playPrevious();
        })

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.playing ? $r('sys.symbol.pause') : $r('sys.symbol.play_fill'))
            .fontSize(32)
            .fontColor([Color.White])
        }
        .width(68)
        .height(68)
        .backgroundColor('#31C27C')
        .accessibilityText(this.playing ? '暂停' : '播放')
        .onClick(() => {
          this.showControls();
          PlaybackManager.getInstance().togglePlayPause();
        })

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.forward_end_fill'))
            .fontSize(24)
            .fontColor(['#333333'])
        }
        .width(52)
        .height(52)
        .backgroundColor('#F2F4F7')
        .accessibilityText('下一首')
        .onClick(() => {
          this.showControls();
          PlaybackManager.getInstance().playNext();
        })
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceAround)
      .margin({ top: 4 })
    }
    .width('100%')
  }

  @Builder
  ControlBar() {
    Column() {
      this.ControlBarContent()
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 6, bottom: 14 })
    .backgroundColor(Color.White)
    .borderRadius({ topLeft: 20, topRight: 20 })
    .shadow({ radius: 14, color: '#14000000', offsetY: -2 })
  }

  /** 横屏全屏封面背景，歌词与信息浮在图片上方。 */
  @Builder
  LandscapeBackground() {
    Stack() {
      if (this.coverUrl.length > 0) {
        // 底层：歌曲图片拉伸铺满屏幕，图片小于屏幕时由拉伸图填充空白区域。
        Image(this.coverUrl)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Fill)
        // 前景：可拖动、可缩放的封面图。
        Image(this.coverUrl)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .scale({ x: this.backgroundScale, y: this.backgroundScale })
          .translate({ x: this.backgroundOffsetX, y: this.backgroundOffsetY })
      } else {
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({
            angle: 135,
            colors: [['#2B2F36', 0.0], ['#121417', 1.0]]
          })
      }

      // 压暗封面，保证白色歌词清晰可读。
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#8A000000')
    }
    .width('100%')
    .height('100%')
  }

  /** 双指捏合缩放背景图：拉开变大，捏合变小。 */
  private applyBackgroundPinch(scale: number): void {
    const next = this.backgroundPinchBaseScale * scale;
    this.backgroundScale = Math.min(3, Math.max(0.4, next));
    this.clampBackgroundOffsets();
  }

  /** 恢复该歌曲上次记录的背景图缩放与位置。 */
  private async loadSavedBackgroundTransform(key: string): Promise<void> {
    try {
      await PreferencesUtil.init(getContext(this));
      const saved = await PreferencesUtil.getBackgroundTransform(key);
      if (!saved || key !== this.backgroundTransformKey) {
        return;
      }
      this.backgroundScale = saved.scale;
      this.backgroundOffsetX = saved.offsetX;
      this.backgroundOffsetY = saved.offsetY;
    } catch (e) {
      console.warn('load background transform failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  /** 拖动/缩放结束后记录该歌曲的背景图缩放与位置。 */
  private saveBackgroundTransform(): void {
    if (this.backgroundTransformKey.length === 0) {
      return;
    }
    const transform: BackgroundTransform = {
      scale: this.backgroundScale,
      offsetX: this.backgroundOffsetX,
      offsetY: this.backgroundOffsetY
    };
    PreferencesUtil.setBackgroundTransform(this.backgroundTransformKey, transform)
      .catch((e: Error) => {
        console.warn('save background transform failed: ' + e.message);
      });
  }

  /** 限制背景图拖动范围，避免拖出屏幕。 */
  private clampBackgroundOffsets(): void {
    const maxX = this.screenWidthVp * 0.6;
    const maxY = this.screenHeightVp * 0.6;
    if (this.backgroundOffsetX > maxX) {
      this.backgroundOffsetX = maxX;
    }
    if (this.backgroundOffsetX < -maxX) {
      this.backgroundOffsetX = -maxX;
    }
    if (this.backgroundOffsetY > maxY) {
      this.backgroundOffsetY = maxY;
    }
    if (this.backgroundOffsetY < -maxY) {
      this.backgroundOffsetY = -maxY;
    }
  }

  @Builder
  LandscapeTitle() {
    Column() {
      Text(this.title.length > 0 ? this.title : '未知歌曲')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.singer.length > 0 ? this.singer : '未知歌手')
        .fontSize(12)
        .fontColor('#B3FFFFFF')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 3 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({
      left: this.safeLeft + 64,
      right: this.safeRight + 90,
      top: this.safeTop + 40
    })
  }

  @Builder
  LandscapeLyrics() {
    Column() {
      this.LyricArea(true)
    }
    .width('100%')
    .height('100%')
    .padding({
      left: this.safeLeft + 40,
      right: this.safeRight + 88,
      top: 94,
      bottom: 58
    })
  }

  /** 横屏进度条：始终固定在底部显示。 */
  @Builder
  LandscapeProgress() {
    Row() {
      Text(formatTime(this.positionMs))
        .fontSize(11)
        .fontColor('#E6FFFFFF')
        .width(44)
      Slider({
        value: this.positionMs,
        min: 0,
        max: this.durationMs > 0 ? this.durationMs : 1,
        style: SliderStyle.OutSet
      })
        .layoutWeight(1)
        .blockColor(Color.White)
        .selectedColor('#31C27C')
        .trackColor('#4DFFFFFF')
        .onChange((value: number, mode: SliderChangeMode) => {
          this.onSeekChange(value, mode);
          this.scheduleHideControls();
        })
      Text(formatTime(this.durationMs))
        .fontSize(11)
        .fontColor('#E6FFFFFF')
        .width(44)
        .textAlign(TextAlign.End)
    }
    .width('100%')
    .padding({
      left: this.safeLeft + 40,
      right: this.safeRight + 24,
      top: 2,
      bottom: 8
    })
  }

  /** 横屏悬浮控制栏：竖排在左侧，尽量少遮挡歌词。 */
  @Builder
  LandscapeControls() {
    Column({ space: 6 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph(this.loopIcon())
          .fontSize(18)
          .fontColor([this.loopMode === LoopMode.SEQUENCE ? Color.White : '#31C27C'])
      }
      .width(36)
      .height(36)
      .backgroundColor('#33FFFFFF')
      .accessibilityText(this.loopLabel())
      .onClick(() => {
        this.showControls();
        PlaybackManager.getInstance().cycleLoopMode();
      })

      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.backward_end_fill'))
          .fontSize(22)
          .fontColor([Color.White])
      }
      .width(42)
      .height(42)
      .backgroundColor('#33FFFFFF')
      .accessibilityText('上一首')
      .onClick(() => {
        this.showControls();
        PlaybackManager.getInstance().playPrevious();
      })

      Button({ type: ButtonType.Circle }) {
        SymbolGlyph(this.playing ? $r('sys.symbol.pause') : $r('sys.symbol.play_fill'))
          .fontSize(26)
          .fontColor([Color.White])
      }
      .width(54)
      .height(54)
      .backgroundColor('#31C27C')
      .accessibilityText(this.playing ? '暂停' : '播放')
      .onClick(() => {
        this.showControls();
        PlaybackManager.getInstance().togglePlayPause();
      })

      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.forward_end_fill'))
          .fontSize(22)
          .fontColor([Color.White])
      }
      .width(42)
      .height(42)
      .backgroundColor('#33FFFFFF')
      .accessibilityText('下一首')
      .onClick(() => {
        this.showControls();
        PlaybackManager.getInstance().playNext();
      })
    }
    .padding({ left: 6, right: 6, top: 6, bottom: 6 })
    .backgroundColor('#40000000')
    .borderRadius(28)
  }

  @Builder
  LandscapeContent() {
    Stack({ alignContent: Alignment.Bottom }) {
      Stack({ alignContent: Alignment.TopStart }) {
        this.LandscapeBackground()
        this.LandscapeTitle()
        this.LandscapeLyrics()

        // 控制栏显示时，点击其它区域立即隐藏；隐藏时点击任意位置重新显示。
        Column()
          .width('100%')
          .height('100%')
          .gesture(
            GestureGroup(GestureMode.Exclusive,
              PanGesture({ fingers: 1, distance: 8 })
                .onActionStart(() => {
                  this.backgroundDragBaseX = this.backgroundOffsetX;
                  this.backgroundDragBaseY = this.backgroundOffsetY;
                })
                .onActionUpdate((event: GestureEvent) => {
                  this.backgroundOffsetX = this.backgroundDragBaseX + event.offsetX;
                  this.backgroundOffsetY = this.backgroundDragBaseY + event.offsetY;
                  this.clampBackgroundOffsets();
                })
                .onActionEnd(() => {
                  this.saveBackgroundTransform();
                }),
              PinchGesture({ fingers: 2 })
                .onActionStart(() => {
                  this.backgroundPinchBaseScale = this.backgroundScale;
                })
                .onActionUpdate((event: GestureEvent) => {
                  this.applyBackgroundPinch(event.scale);
                })
                .onActionEnd(() => {
                  this.saveBackgroundTransform();
                })
            )
          )
          .onClick(() => {
            if (this.controlsVisible) {
              this.hideControlsNow();
            } else {
              this.showControls();
            }
          })

        if (this.controlsVisible) {
          Column() {
            this.LandscapeControls()
          }
          .position({
            x: Math.max(this.safeLeft + 10, this.screenWidthVp - this.safeRight - 76),
            y: Math.max(48, this.screenHeightVp / 2 - 102)
          })
        }
      }
      .width('100%')
      .height('100%')

      this.LandscapeProgress()
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.isLandscape) {
        // 横屏：全屏封面为底，歌词浮在图片上方，进度条固定底部，控制栏左侧浮动。
        this.LandscapeContent()
      } else {
        Column() {
          if (this.imageExpanded) {
            this.CoverLarge(300)
          } else {
            this.CoverCompact()
          }

          this.LyricArea(false)

          // 封面放大模式下歌词区域高度固定，用空白撑开剩余空间，保证控制栏始终贴在底部。
          if (this.imageExpanded) {
            Blank()
          }

          this.ControlBar()
        }
        .width('100%')
        .height('100%')
        .padding({
          left: this.safeLeft,
          right: this.safeRight,
          top: this.safeTop,
          bottom: this.safeBottom
        })
        .backgroundColor('#F7F8FA')
      }

      this.BackButton()
    }
    .width('100%')
    .height('100%')
  }
}
