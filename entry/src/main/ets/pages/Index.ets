import { common, Want } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { fileIo as fs, picker, fileShare, fileUri } from '@kit.CoreFileKit';
import { KeyboardAvoidMode, promptAction, router } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { media } from '@kit.MediaKit';
import { SongItem, SongDetail } from '../model/SongItem';
import { SourceApi } from '../model/SourceApi';
import { PreferencesUtil } from '../utils/PreferencesUtil';
import { DownloadManager, DownloadItem, DownloadState } from '../utils/DownloadManager';
import { PlaybackManager, PlaybackSnapshot } from '../utils/PlaybackManager';
import { LocalMusicScanner, resolveLocalPath } from '../utils/LocalMusicScanner';
import { LocalSong } from '../model/LocalSong';
import { LoopMode } from '../model/PlaybackTrack';
import { requestDownload } from '../utils/DownloadFlow';
import { NetworkKind } from '../utils/NetworkUtil';
import { formatDownloadPath } from '../utils/PathUtil';
import { LyricLine, parseLrc, lyricIndexAtTime, formatTime } from '../utils/LyricUtil';
import { SafeAreaUtil } from '../utils/SafeAreaUtil';
import { SourceManager } from '../utils/SourceManager';
import { LocalSidecar, SidecarFiles } from '../utils/LocalSidecar';
import { SourceJsRunner } from '../utils/SourceRunner';
import { SongMetaCache } from '../utils/SongMetaCache';
import { LyricFlowUtil } from '../utils/LyricFlowUtil';
import { QuarkLoginDialog } from '../view/QuarkLoginDialog';
import { AudioTagWriter, TagFields, TagWriteResult } from '../utils/AudioTagWriter';
import { AudioTagReader, AudioTags } from '../utils/AudioTagReader';
import { LaunchTarget } from '../utils/LaunchTarget';

@Component
struct DownloadRow {
  @ObjectLink item: DownloadItem;
  @Prop isPlaying: boolean = false;
  onAction: (item: DownloadItem) => void = () => {};
  onDelete: (item: DownloadItem) => void = () => {};

  statusText(): string {
    switch (this.item.state) {
      case DownloadState.WAITING:
        return '等待 WLAN 连接';
      case DownloadState.RESOLVING:
        return '正在解析下载链接...';
      case DownloadState.CONFIRMING:
        return '等待确认是否覆盖';
      case DownloadState.DOWNLOADING: {
        const pct = this.item.totalSize > 0 ? Math.floor(this.item.receivedSize * 100 / this.item.totalSize) : 0;
        return `${pct}%  ${this.formatSize(this.item.receivedSize)} / ${this.formatSize(this.item.totalSize)}`;
      }
      case DownloadState.PAUSED:
        return '已暂停';
      case DownloadState.COMPLETED:
        return '已完成';
      case DownloadState.FAILED:
        return this.item.errorMsg.length > 0 ? `失败：${this.item.errorMsg}` : '失败';
      default:
        return '';
    }
  }

  statusColor(): string {
    switch (this.item.state) {
      case DownloadState.COMPLETED:
        return '#2E7D32';
      case DownloadState.FAILED:
        return '#C62828';
      case DownloadState.PAUSED:
      case DownloadState.WAITING:
      case DownloadState.CONFIRMING:
        return '#E65100';
      default:
        return '#666666';
    }
  }

  actionLabel(): string {
    switch (this.item.state) {
      case DownloadState.DOWNLOADING:
      case DownloadState.RESOLVING:
      case DownloadState.CONFIRMING:
        return '暂停';
      case DownloadState.PAUSED:
      case DownloadState.WAITING:
        return '继续';
      case DownloadState.FAILED:
        return '重试';
      case DownloadState.COMPLETED:
        // 已完成条目由独立的 ✕ 删除按钮处理（带“是否删除本地文件”提示），此处不再显示重复按钮。
        return '';
      default:
        return '';
    }
  }

  formatSize(bytes: number): string {
    if (bytes <= 0) {
      return '0 B';
    }
    const kb = bytes / 1024;
    if (kb < 1024) {
      return `${kb.toFixed(1)} KB`;
    }
    const mb = kb / 1024;
    if (mb < 1024) {
      return `${mb.toFixed(1)} MB`;
    }
    return `${(mb / 1024).toFixed(2)} GB`;
  }

  formatCreatedAt(ts: number): string {
    if (!ts || ts <= 0) {
      return '';
    }
    const d = new Date(ts);
    const mm = d.getMonth() + 1;
    const dd = d.getDate();
    const hh = d.getHours();
    const mi = d.getMinutes();
    const p2 = (n: number): string => (n < 10 ? '0' + n : '' + n);
    return `${mm}-${dd} ${p2(hh)}:${p2(mi)}`;
  }

  build() {
    Row() {
      Column() {
        Text(this.item.title)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row() {
          Text(this.item.singer.length > 0 ? this.item.singer : '未知歌手')
            .fontSize(12)
            .fontColor('#888888')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.formatCreatedAt(this.item.createdAt).length > 0) {
            Text(this.formatCreatedAt(this.item.createdAt))
              .fontSize(11)
              .fontColor('#AAAAAA')
              .margin({ left: 8 })
          }
        }
        .width('100%')
        .margin({ top: 2 })
        Text(this.statusText())
          .fontSize(12)
          .fontColor(this.statusColor())
          .margin({ top: 4 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.item.state === DownloadState.DOWNLOADING || this.item.state === DownloadState.PAUSED) {
          Progress({
            value: this.item.receivedSize,
            total: this.item.totalSize > 0 ? this.item.totalSize : 1,
            type: ProgressType.Linear
          })
            .width('100%')
            .margin({ top: 6 })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.item.state === DownloadState.COMPLETED) {
        Text(this.isPlaying ? '⏸' : '▶')
          .fontSize(22)
          .fontColor(this.isPlaying ? '#31C27C' : '#666666')
          .margin({ left: 4, right: 8 })
          .onClick(() => {
            PlaybackManager.getInstance().toggle(this.item);
          })
      }

      Text(this.actionLabel())
        .fontSize(14)
        .fontColor('#007DFF')
        .margin({ left: 12 })
        .onClick(() => {
          this.onAction(this.item);
        })

      Text('✕')
        .fontSize(18)
        .fontColor('#C62828')
        .margin({ left: 12, right: 4 })
        .onClick(() => {
          this.onDelete(this.item);
        })
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
  }
}

/** 首页 HTML 页面的点击回调桥：条目携带 data-keyword 时触发搜索。 */
class HomeBridge {
  onSearch: (keyword: string) => void = () => {};

  search(keyword: string): void {
    if (keyword && keyword.length > 0) {
      this.onSearch(keyword);
    }
  }
}

@Entry
@Component
struct Index {
  @State currentIndex: number = 0;
  @State currentTabKey: string = 'home';
  @State keyword: string = '';
  // 全局挖孔屏避让值（vp），由 SafeAreaUtil 写入 AppStorage。
  @StorageProp('safeAreaLeftVp') safeLeft: number = 0;
  @StorageProp('safeAreaRightVp') safeRight: number = 0;
  @StorageProp('safeAreaTopVp') safeTop: number = 0;
  @StorageProp('safeAreaBottomVp') safeBottom: number = 0;
  @StorageProp('isLandscapeVp') @Watch('onOrientationChanged') isLandscape: boolean = false;
  @State songs: SongItem[] = [];
  @State searching: boolean = false;
  @State homeLoading: boolean = false;
  @State homeHtml: string = '';
  @State homeError: string = '';
  @State sourceConfigured: boolean = false;
  @State sourceHasHome: boolean = false;
  @State sourceHasSearch: boolean = false;
  @State sourceHasDownload: boolean = false;
  @State sourceName: string = '';
  @State showSourceEditor: boolean = false;
  @State sourceDraft: string = '';
  @State sourceError: string = '';
  @State downloadPath: string = '';
  @State quarkCookie: string = '';
  @State downloadItems: DownloadItem[] = [];
  @State networkKind: NetworkKind = 'unknown';
  @State playingKey: string = '';
  @State downloadFilter: string = 'all';
  /** 下载需要夸克登录时显示的扫码浮层。 */
  @State showQuarkLogin: boolean = false;
  private pendingQuarkItems: DownloadItem[] = [];

  // 本地音乐页：扫描下载目录中的音频文件，并提供底部播放控制栏。
  @State localSongs: LocalSong[] = [];
  @State localLoading: boolean = false;
  @State localScanFailed: boolean = false;
  private localCoverLoadToken: number = 0;
  private localCoverTimer: number = -1;
  /** 本次会话中封面查询无结果的歌曲，避免列表滚动时反复请求；重新进入本地页会清空。 */
  private localCoverMissKeys: Set<string> = new Set<string>();
  private localVisibleStart: number = 0;
  private localVisibleEnd: number = 12;
  private localListHeight: number = 0;
  private rotationCheckToken: number = 0;
  private rotationAdjusted: boolean = false;
  private pageActive: boolean = true;
  @State localPlaying: boolean = false;
  @State localPositionMs: number = 0;
  @State localDurationMs: number = 0;
  @State localCurrentKey: string = '';
  @State localCurrentTitle: string = '';
  @State localCurrentSinger: string = '';
  @State localLoopMode: LoopMode = LoopMode.SEQUENCE;
  @State localSeeking: boolean = false;
  private localListScroller: Scroller = new Scroller();

  // 本地列表过滤：顶部按钮打开浮动过滤窗，按歌名/歌手筛选。
  @State showLocalFilter: boolean = false;
  @State localFilterTitle: string = '';
  @State localFilterSinger: string = '';
  @State localFilterDraftTitle: string = '';
  @State localFilterDraftSinger: string = '';

  // 本地条目长按菜单：重命名文件 / 修改歌曲标签。
  @State showLocalRename: boolean = false;
  @State localRenameDraft: string = '';
  private localRenameTarget: LocalSong | null = null;
  @State showLocalTag: boolean = false;
  @State localTagTitleDraft: string = '';
  @State localTagSingerDraft: string = '';
  @State localTagAlbumDraft: string = '';
  @State localTagAlbumArtistDraft: string = '';
  @State localTagTrackDraft: string = '';
  @State localTagYearDraft: string = '';
  @State localTagGenreDraft: string = '';
  private localTagTarget: LocalSong | null = null;

  // 搜索结果内联试听面板：同一时刻只展开一条，不跳转独立页面。
  @State expandedSongId: string = '';
  @State previewLoading: boolean = false;
  @State previewUrl: string = '';
  @State previewLyricPrev: string = '';
  @State previewLyric: string = '';
  @State previewLyricNext: string = '';
  @State previewTimeMs: number = 0;
  @State previewDurationMs: number = 0;
  @State previewPlaying: boolean = false;

  private context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private runnerController: webview.WebviewController = new webview.WebviewController();
  private sourceRunner: SourceJsRunner = new SourceJsRunner(this.runnerController);
  private homeController: webview.WebviewController = new webview.WebviewController();
  private homeBridge: HomeBridge = new HomeBridge();
  private homeWebReady: boolean = false;
  private homeInitialPageReady: boolean = false;
  private runnerPageReady: boolean = false;
  private settingsReady: boolean = false;
  private sourceAttached: boolean = false;
  private previewPlayer: media.AVPlayer | null = null;
  private previewHeaders: Record<string, string> = {};
  private previewLyricLines: LyricLine[] = [];
  private previewWantPlay: boolean = false;
  private previewSeeking: boolean = false;
  private coverLoadToken: number = 0;
  private searchInputController: TextInputController = new TextInputController();
  private openAudioFileListener: (uri: string) => void = (uri: string): void => {
    const pending: string = LaunchTarget.consumeOpenAudio();
    this.openExternalAudioFile(pending.length > 0 ? pending : uri);
  };

  /** 正在下载中的任务数（含解析链接阶段），用于“下载”Tab 角标。 */
  activeDownloadCount(): number {
    let count = 0;
    for (const item of this.downloadItems) {
      if (item.state === DownloadState.DOWNLOADING || item.state === DownloadState.RESOLVING) {
        count++;
      }
    }
    return count;
  }

  filterLabel(filter: string): string {
    if (filter === 'completed') {
      return '已完成';
    }
    if (filter === 'active') {
      return '进行中';
    }
    if (filter === 'failed') {
      return '失败';
    }
    return '全部';
  }

  /** 按当前过滤条件返回下载项。 */
  filteredDownloadItems(): DownloadItem[] {
    const all = this.downloadItems;
    if (this.downloadFilter === 'all') {
      return all;
    }
    const result: DownloadItem[] = [];
    for (let i = 0; i < all.length; i++) {
      const it = all[i];
      if (this.downloadFilter === 'completed' && it.state === DownloadState.COMPLETED) {
        result.push(it);
      } else if (this.downloadFilter === 'active' && it.state !== DownloadState.COMPLETED &&
        it.state !== DownloadState.FAILED) {
        result.push(it);
      } else if (this.downloadFilter === 'failed' && it.state === DownloadState.FAILED) {
        result.push(it);
      }
    }
    return result;
  }

  /** 榜单前三名使用突出色，其余使用灰色。 */
  rankColor(index: number): string {
    if (index === 0) {
      return '#E53935';
    }
    if (index === 1) {
      return '#FB8C00';
    }
    if (index === 2) {
      return '#F9A825';
    }
    return '#9E9E9E';
  }

  aboutToAppear(): void {
    // 键盘弹出时缩小页面而不是整体上移，保证搜索页底部 Tab 栏始终显示在键盘上方。
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
    SafeAreaUtil.init();
    this.homeBridge.onSearch = (keyword: string) => {
      this.openSearchKeyword(keyword);
    };
    this.initSettings().then(() => {
      this.settingsReady = true;
      this.tryAttachSourceRunner();
    });
    PlaybackManager.getInstance().init(this.context);
    this.context.eventHub.on('openAudioFile', this.openAudioFileListener);
    this.applyPendingLaunchTarget();
    PlaybackManager.getInstance().addStateListener((snapshot: PlaybackSnapshot) => {
      this.localPlaying = snapshot.playing;
      this.localDurationMs = snapshot.durationMs;
      if (!this.localSeeking) {
        this.localPositionMs = snapshot.positionMs;
      }
      if (snapshot.key.length > 0 && snapshot.key !== this.localCurrentKey) {
        this.localCurrentKey = snapshot.key;
        this.localCurrentTitle = snapshot.title;
        this.localCurrentSinger = snapshot.singer;
        this.localLoopMode = snapshot.loopMode;
        // 切换歌曲后，将当前播放项滚动到可见范围。
        setTimeout(() => {
          this.scrollToLocalCurrent();
        }, 50);
        // 后台播放时只补当前播放歌曲的封面。
        if (!this.pageActive || this.currentIndex === this.localTabIndex()) {
          this.scheduleLocalCoverLoad();
        }
      } else if (snapshot.key.length > 0) {
        this.localCurrentTitle = snapshot.title;
        this.localCurrentSinger = snapshot.singer;
        this.localLoopMode = snapshot.loopMode;
      }
    });
  }

  aboutToDisappear(): void {
    this.stopPreview();
    try {
      this.context.eventHub.off('openAudioFile', this.openAudioFileListener);
    } catch (e) {
      // ignore
    }
  }

  onPageShow(): void {
    this.pageActive = true;
    this.reloadQuarkCookie();
    this.applyPendingLaunchTarget();
    // 从详情页返回后，复用详情页已写入的封面缓存刷新本地列表。
    if (this.currentIndex === this.localTabIndex() && this.localSongs.length > 0) {
      this.localCoverMissKeys.clear();
      this.scheduleLocalCoverLoad();
    }
  }

  /** 外部文件管理器“用精卫音乐打开”传入音频时，直接播放并进入歌曲详情页。 */
  private openExternalAudioFile(uri: string): void {
    const song: LocalSong | null = LocalMusicScanner.createFromPath(uri);
    hilog.info(0x0000, 'Gequhai', 'open external audio uri=%{public}s path=%{public}s found=%{public}s',
      uri, resolveLocalPath(uri), song === null ? 'no' : 'yes');
    if (song === null) {
      promptAction.showToast({ message: '无法打开该音频文件' });
      return;
    }
    this.stopPreview();
    const manager = PlaybackManager.getInstance();
    manager.setTracks([song]);
    manager.playTrack(song).catch((e: Error) => {
      console.warn('play external audio failed: ' + e.message);
      promptAction.showToast({ message: '播放该音频文件失败' });
    });
    router.pushUrl({
      url: 'pages/LocalPlayer',
      params: {
        key: song.key,
        filePath: song.filePath,
        title: song.title,
        singer: song.singer,
        songId: '',
        playUrl: ''
      }
    }).catch((e: Error) => {
      hilog.warn(0x0000, 'Gequhai', 'open external audio player failed: %{public}s', e.message);
      console.warn('open external audio player failed: ' + e.message);
    });
  }

  /** 卡片等入口指定跳转本地 Tab 或外部音频打开请求。 */
  private applyPendingLaunchTarget(): void {
    const pendingAudio: string = LaunchTarget.consumeOpenAudio();
    if (pendingAudio.length > 0) {
      // 页面首次挂载时路由可能尚未就绪，延后一帧再跳转详情页。
      setTimeout(() => {
        this.openExternalAudioFile(pendingAudio);
      }, 300);
      return;
    }
    if (!LaunchTarget.consumeLocalTab()) {
      return;
    }
    if (this.currentIndex === this.localTabIndex()) {
      return;
    }
    this.currentTabKey = 'local';
    this.currentIndex = this.localTabIndex();
    this.localCoverMissKeys.clear();
    this.scanLocalSongs();
    this.scheduleLocalCoverLoad();
  }

  onPageHide(): void {
    this.pageActive = false;
    this.cancelLocalCoverLoad();
  }

  async reloadQuarkCookie(): Promise<void> {
    try {
      if (!this.quarkCookie) {
        await PreferencesUtil.init(this.context);
      }
      this.quarkCookie = await PreferencesUtil.getQuarkCookie();
      if (this.downloadPath) {
        DownloadManager.getInstance().updateSettings(this.downloadPath, this.quarkCookie);
      }
    } catch (e) {
      console.error('reload quark cookie failed: ' + JSON.stringify(e));
    }
  }

  homeTabIndex(): number {
    return this.sourceHasHome ? 0 : -1;
  }

  searchTabIndex(): number {
    if (!this.sourceConfigured) {
      return -1;
    }
    return this.sourceHasHome ? 1 : 0;
  }

  downloadTabIndex(): number {
    if (!this.sourceConfigured) {
      return -1;
    }
    return this.sourceHasHome ? 2 : 1;
  }

  localTabIndex(): number {
    let count: number = 0;
    if (this.sourceHasHome) {
      count++;
    }
    if (this.sourceConfigured) {
      count += 2;
    }
    return count;
  }

  myTabIndex(): number {
    return this.localTabIndex() + 1;
  }

  tabIndexForKey(key: string): number {
    if (key === 'home') {
      return this.sourceHasHome ? this.homeTabIndex() :
        (this.sourceConfigured ? this.searchTabIndex() : this.localTabIndex());
    }
    if (key === 'search') {
      return this.sourceConfigured ? this.searchTabIndex() : this.localTabIndex();
    }
    if (key === 'download') {
      return this.sourceConfigured ? this.downloadTabIndex() : this.localTabIndex();
    }
    if (key === 'local') {
      return this.localTabIndex();
    }
    return this.myTabIndex();
  }

  tabKeyAtIndex(index: number): string {
    if (index === this.homeTabIndex()) {
      return 'home';
    }
    if (index === this.searchTabIndex()) {
      return 'search';
    }
    if (index === this.downloadTabIndex()) {
      return 'download';
    }
    if (index === this.localTabIndex()) {
      return 'local';
    }
    return 'my';
  }

  onRunnerPageEnd(): void {
    this.runnerPageReady = true;
    this.tryAttachSourceRunner();
  }

  async tryAttachSourceRunner(): Promise<void> {
    if (!this.settingsReady || !this.runnerPageReady || this.sourceAttached) {
      return;
    }
    this.sourceAttached = true;
    await SourceManager.attachRunner(this.sourceRunner);
    this.refreshSourceState();
    if (this.sourceConfigured && this.sourceHasHome) {
      this.loadHomeData();
    }
  }

  /** 同步数据源配置状态到界面，并按能力决定是否保留首页 Tab。 */
  refreshSourceState(): void {
    const previousKey: string = this.currentTabKey;
    this.sourceConfigured = SourceManager.isConfigured();
    this.sourceHasHome = this.sourceConfigured && SourceManager.hasHome();
    this.sourceHasSearch = this.sourceConfigured && SourceManager.hasCapability('search');
    this.sourceHasDownload = this.sourceConfigured && SourceManager.hasCapability('download');
    this.sourceName = SourceManager.getSourceName();
    if (!this.sourceConfigured) {
      this.homeHtml = '';
      this.homeError = '';
      this.songs = [];
      this.expandedSongId = '';
      this.stopPreview();
    } else {
      this.homeError = '';
    }
    let nextKey: string = previousKey;
    if ((nextKey === 'home' && !this.sourceHasHome) ||
      (nextKey === 'search' && !this.sourceConfigured) ||
      (nextKey === 'download' && !this.sourceConfigured)) {
      nextKey = this.sourceHasHome ? 'home' : (this.sourceConfigured ? 'search' : 'local');
    }
    this.currentTabKey = nextKey;
    this.currentIndex = this.tabIndexForKey(nextKey);
  }

  openSourceEditor(prefill: string = ''): void {
    this.sourceError = '';
    this.sourceDraft = prefill.length > 0 ? prefill : SourceManager.getScriptText();
    this.showSourceEditor = true;
  }

  async importSourceFile(): Promise<void> {
    try {
      const documentPicker = new picker.DocumentViewPicker(this.context);
      const urls: string[] = await documentPicker.select({ selectMode: picker.DocumentSelectMode.FILE });
      if (!urls || urls.length === 0) {
        return;
      }
      const file = fs.openSync(urls[0], fs.OpenMode.READ_ONLY);
      let text: string = '';
      try {
        const stat = fs.statSync(file.fd);
        if (stat.size > 512 * 1024) {
          promptAction.showToast({ message: '配置文件不能超过 512KB' });
          return;
        }
        const buffer = new ArrayBuffer(stat.size);
        if (stat.size > 0) {
          fs.readSync(file.fd, buffer);
        }
        const decoder = util.TextDecoder.create('utf-8');
        text = decoder.decodeToString(new Uint8Array(buffer));
      } finally {
        fs.closeSync(file);
      }
      this.sourceError = '';
      this.sourceDraft = text;
      this.showSourceEditor = true;
    } catch (e) {
      console.warn('import source file failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      promptAction.showToast({ message: '读取配置文件失败' });
    }
  }

  async applySourceScript(): Promise<void> {
    const error: string = await SourceManager.setScript(this.sourceDraft);
    if (error.length > 0) {
      this.sourceError = error;
      return;
    }
    this.showSourceEditor = false;
    this.sourceError = '';
    this.refreshSourceState();
    promptAction.showToast({ message: `已启用数据源：${this.sourceName}` });
    if (this.sourceHasHome) {
      this.homeHtml = '';
      this.loadHomeData();
    }
  }

  async confirmClearSourceScript(): Promise<void> {
    const res = await promptAction.showDialog({
      title: '清除数据源配置',
      message: '确定要清除当前数据源配置吗？清除后首页、搜索、下载功能将不可用。',
      buttons: [
        { text: '清除', color: '#C62828' },
        { text: '取消', color: '#666666' }
      ]
    });
    if (res.index !== 0) {
      return;
    }
    await this.clearSourceScript();
  }

  async clearSourceScript(): Promise<void> {
    await SourceManager.clear();
    this.showSourceEditor = false;
    this.sourceError = '';
    this.refreshSourceState();
    promptAction.showToast({ message: '已清除数据源配置' });
  }

  async initSettings(): Promise<void> {
    await PreferencesUtil.init(this.context);
    await SourceManager.init(this.context);
    const defaultPath = `${this.context.filesDir}/downloads`;
    const saved = await PreferencesUtil.getDownloadPath(defaultPath);
    this.downloadPath = saved;
    this.quarkCookie = await PreferencesUtil.getQuarkCookie();
    await this.activateDownloadPermission();
    try {
      if (!this.downloadPath.startsWith('file://') && !fs.accessSync(this.downloadPath)) {
        fs.mkdirSync(this.downloadPath, true);
      }
    } catch (e) {
      console.error('Failed to ensure download dir: ' + JSON.stringify(e));
    }

    const manager = DownloadManager.getInstance();
    manager.setItemsListener(() => {
      this.downloadItems = manager.getItems().slice();
    });
    manager.setNetworkListener((kind: NetworkKind) => {
      this.networkKind = kind;
    });
    manager.setLoginRequiredListener((item: DownloadItem) => {
      this.onQuarkLoginRequired(item);
    });
    PlaybackManager.getInstance().setListener((key: string) => {
      this.playingKey = key;
      if (key.length > 0) {
        // 下载列表开始播放时停止试听，避免两个播放器同时出声。
        this.stopPreview();
      }
    });
    PlaybackManager.getInstance().setTracksRefresher(() => {
      this.scanLocalSongs();
    });
    manager.setOverwriteConfirm(async (fileName: string): Promise<boolean> => {
      const res = await promptAction.showDialog({
        title: '文件已存在',
        message: `同名文件"${fileName}"已存在。选择"覆盖并下载"将重新下载并替换该文件。`,
        buttons: [
          { text: '覆盖并下载', color: '#007DFF' },
          { text: '取消', color: '#666666' }
        ]
      });
      return res.index === 0;
    });
    await manager.init(this.context, this.downloadPath, this.quarkCookie);
    this.networkKind = manager.getCurrentNetwork();
    this.downloadItems = manager.getItems().slice();
    // 启动时扫描本地曲目，确保车机媒体会话已有可播放列表（无需先进入本地页）。
    this.scanLocalSongs();
  }

  /**
   * 重新激活用户此前通过选择目录授权过的 URI 权限。
   * 选择目录时授予的是临时权限，应用重启后需要用 activatePermission 恢复，
   * 否则向该目录写入文件会失败。
   */
  async activateDownloadPermission(): Promise<void> {
    if (!this.downloadPath.startsWith('file://')) {
      return;
    }
    try {
      await fileShare.activatePermission([{
        uri: this.downloadPath,
        operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
      }]);
      console.info('activate download permission ok: ' + this.downloadPath);
    } catch (e) {
      console.warn('activate download permission failed: ' + JSON.stringify(e));
    }
  }

  /** 延迟一帧全选搜索框内容，等待输入法完成接管后再设置选择区。 */
  private selectAllSearchText(): void {
    setTimeout(() => {
      this.searchInputController.setTextSelection(0, this.keyword.length);
    }, 100);
  }

  async loadHomeData(fromRefresh: boolean = false): Promise<void> {
    if (!SourceManager.isConfigured() || !SourceManager.hasCapability('home')) {
      this.homeHtml = '';
      this.homeError = '';
      return;
    }
    if (this.homeLoading) {
      return;
    }
    this.homeLoading = true;
    this.homeError = '';
    try {
      const html: string = await SourceApi.fetchHomeHtml();
      if (html.length === 0) {
        if (this.homeHtml.length === 0) {
          this.homeError = '首页暂无数据，点击重试';
        } else if (fromRefresh) {
          promptAction.showToast({ message: '刷新失败，请检查网络后重试' });
        }
        return;
      }
      this.homeHtml = html;
      this.renderHomeHtml();
    } catch (e) {
      console.warn('load home html failed: ' + JSON.stringify(e));
      if (this.homeHtml.length === 0) {
        this.homeError = '首页加载失败，点击重试';
      } else if (fromRefresh) {
        promptAction.showToast({ message: '刷新失败，请稍后重试' });
      }
    } finally {
      this.homeLoading = false;
    }
  }

  private renderHomeHtml(): void {
    if (!this.homeWebReady || this.homeHtml.length === 0) {
      return;
    }
    const clickScript: string = '<script>(function(){' +
      'document.addEventListener("click",function(e){' +
      'var el=e.target;while(el&&el!==document){' +
      'if(el.getAttribute){var kw=el.getAttribute("data-keyword");' +
      'if(kw){try{window.homeBridge.search(kw);}catch(err){}return;}}el=el.parentNode;}' +
      '});})();</script>';
    const html: string = this.homeHtml.indexOf('</body>') >= 0
      ? this.homeHtml.replace('</body>', clickScript + '</body>')
      : this.homeHtml + clickScript;
    try {
      this.homeController.loadData(html, 'text/html', 'UTF-8', ' ', ' ');
    } catch (e) {
      console.warn('render home html failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  /** 首页关键词点击：带入搜索 Tab 并立即搜索。 */
  openSearchKeyword(keyword: string): void {
    const kw = keyword.trim();
    if (!kw) {
      return;
    }
    this.keyword = kw;
    this.currentTabKey = 'search';
    this.currentIndex = this.searchTabIndex();
    this.doSearch();
  }

  /** 扫描当前下载目录中的本地音频文件；传入 scrollKey 时扫描完成后滚动到对应歌曲。 */
  scanLocalSongs(scrollKey: string = ''): void {
    if (this.localLoading) {
      return;
    }
    if (!this.downloadPath) {
      this.localSongs = [];
      this.localScanFailed = false;
      return;
    }
    this.localLoading = true;
    this.localScanFailed = false;
    // 延后一帧执行同步扫描，让“扫描中”状态先渲染出来。
    setTimeout(() => {
      try {
        const songs = LocalMusicScanner.scan(this.downloadPath);
        this.localSongs = songs;
        PlaybackManager.getInstance().setTracks(this.localFilteredSongs());
        this.scheduleLocalCoverLoad();
      } catch (e) {
        console.warn('scan local songs failed: ' + JSON.stringify(e));
        this.localSongs = [];
        this.localScanFailed = true;
      } finally {
        this.localLoading = false;
        if (scrollKey.length > 0 && this.localSongs.length > 0) {
          this.scheduleScrollToLocalKey(scrollKey);
        }
      }
    }, 30);
  }

  /** 列表刷新后延迟滚动到指定歌曲位置。 */
  private scheduleScrollToLocalKey(key: string): void {
    setTimeout(() => {
      this.scrollToLocalKey(key);
    }, 120);
    setTimeout(() => {
      this.scrollToLocalKey(key);
    }, 360);
  }

  private scrollToLocalKey(key: string): void {
    if (key.length === 0) {
      return;
    }
    const visible = this.localFilteredSongs();
    const index = visible.findIndex((s) => s.key === key);
    if (index < 0) {
      return;
    }
    try {
      this.localListScroller.scrollToIndex(index, true, ScrollAlign.CENTER);
    } catch (e) {
      console.warn('scroll to local song failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  isLocalCurrent(song: LocalSong): boolean {
    return this.localCurrentKey.length > 0 && song.key === this.localCurrentKey;
  }

  /** 本地列表副标题：歌手 · 专辑（专辑存在时）。 */
  localSongMetaLabel(song: LocalSong): string {
    const singer = song.singer.length > 0 ? song.singer : '未知歌手';
    return song.album.length > 0 ? `${singer} · ${song.album}` : singer;
  }

  /** 是否有生效的本地列表过滤条件。 */
  localFilterActive(): boolean {
    return this.localFilterTitle.trim().length > 0 || this.localFilterSinger.trim().length > 0;
  }

  /** 本地歌曲数量文案，过滤生效时显示“匹配/总数”。 */
  localCountLabel(): string {
    if (this.localLoading) {
      return '扫描中';
    }
    if (this.localFilterActive()) {
      return `${this.localFilteredSongs().length}/${this.localSongs.length} 首`;
    }
    return `${this.localSongs.length} 首`;
  }

  /** 按歌名/歌手过滤后的本地歌曲列表，未设置条件时返回全部。 */
  localFilteredSongs(): LocalSong[] {
    const title = this.localFilterTitle.trim().toLowerCase();
    const singer = this.localFilterSinger.trim().toLowerCase();
    if (title.length === 0 && singer.length === 0) {
      return this.localSongs;
    }
    const result: LocalSong[] = [];
    for (let i = 0; i < this.localSongs.length; i++) {
      const song = this.localSongs[i];
      if (title.length > 0 && song.title.toLowerCase().indexOf(title) < 0) {
        continue;
      }
      if (singer.length > 0 && song.singer.toLowerCase().indexOf(singer) < 0) {
        continue;
      }
      result.push(song);
    }
    return result;
  }

  /** 打开过滤浮窗，草稿回填当前已应用的过滤条件。 */
  openLocalFilter(): void {
    this.localFilterDraftTitle = this.localFilterTitle;
    this.localFilterDraftSinger = this.localFilterSinger;
    this.showLocalFilter = true;
  }

  /** 应用过滤条件并关闭浮窗。 */
  applyLocalFilter(): void {
    this.localFilterTitle = this.localFilterDraftTitle;
    this.localFilterSinger = this.localFilterDraftSinger;
    this.showLocalFilter = false;
    this.localVisibleStart = 0;
    this.localVisibleEnd = 12;
    const filtered = this.localFilteredSongs();
    PlaybackManager.getInstance().setTracks(filtered);
    this.ensureCurrentInFiltered(filtered);
    this.scheduleLocalCoverLoad();
  }

  /**
   * 过滤后若当前播放歌曲不在过滤结果中，按循环模式从过滤结果里选一首开始播放。
   * 顺序/单曲取第一首，随机模式随机取一首。
   */
  private ensureCurrentInFiltered(filtered: LocalSong[]): void {
    if (filtered.length === 0 || this.localCurrentKey.length === 0) {
      return;
    }
    for (let i = 0; i < filtered.length; i++) {
      if (filtered[i].key === this.localCurrentKey) {
        return;
      }
    }
    let index = 0;
    if (PlaybackManager.getInstance().getLoopMode() === LoopMode.SHUFFLE) {
      index = Math.floor(Math.random() * filtered.length);
    }
    PlaybackManager.getInstance().playTrack(filtered[index]).catch((e: Error) => {
      console.warn('play filtered song failed: ' + e.message);
    });
  }

  /** 清空过滤条件并关闭浮窗。 */
  resetLocalFilter(): void {
    this.localFilterDraftTitle = '';
    this.localFilterDraftSinger = '';
    this.localFilterTitle = '';
    this.localFilterSinger = '';
    this.showLocalFilter = false;
    this.localVisibleStart = 0;
    this.localVisibleEnd = 12;
    PlaybackManager.getInstance().setTracks(this.localSongs);
    this.scheduleLocalCoverLoad();
    // 列表重排后定位到当前播放歌曲。
    setTimeout(() => {
      this.scrollToLocalCurrent();
    }, 60);
  }

  /** 打开重命名弹窗，文件名默认去掉扩展名。 */
  private openLocalRename(song: LocalSong): void {
    this.localRenameTarget = song;
    const dot = song.fileName.lastIndexOf('.');
    this.localRenameDraft = dot > 0 ? song.fileName.substring(0, dot) : song.fileName;
    this.showLocalRename = true;
  }

  /** 重命名本地文件（保留扩展名），完成后重新扫描列表。 */
  private confirmLocalRename(): void {
    const target = this.localRenameTarget;
    if (target === null) {
      return;
    }
    const name = this.localRenameDraft.trim();
    if (name.length === 0) {
      promptAction.showToast({ message: '文件名不能为空' });
      return;
    }
    if (name.indexOf('/') >= 0 || name.indexOf('\\') >= 0) {
      promptAction.showToast({ message: '文件名不能包含斜杠' });
      return;
    }
    const dot = target.fileName.lastIndexOf('.');
    const extension = dot >= 0 ? target.fileName.substring(dot) : '';
    const newFileName = `${name}${extension}`;
    if (newFileName === target.fileName) {
      this.showLocalRename = false;
      this.localRenameTarget = null;
      return;
    }
    const oldPath = resolveLocalPath(target.filePath);
    if (oldPath.length === 0) {
      promptAction.showToast({ message: '文件路径无效' });
      return;
    }
    const slash = oldPath.lastIndexOf('/');
    const directory = slash >= 0 ? oldPath.substring(0, slash) : '';
    const newPath = `${directory}/${newFileName}`;
    try {
      if (fs.accessSync(newPath)) {
        promptAction.showToast({ message: '同名文件已存在' });
        return;
      }
      if (this.isLocalCurrent(target)) {
        PlaybackManager.getInstance().stop();
      }
      fs.renameSync(oldPath, newPath);
      AudioTagReader.invalidate(oldPath);
      AudioTagReader.invalidate(newPath);
      this.showLocalRename = false;
      this.localRenameTarget = null;
      promptAction.showToast({ message: '重命名成功' });
      this.scanLocalSongs();
    } catch (e) {
      console.warn('rename local song failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      promptAction.showToast({ message: '重命名失败，请检查文件权限' });
    }
  }

  /** 打开系统文件管理器并定位到该文件所在位置（文件管理器不支持定位时退回文件列表页）。 */
  private openLocalInFileManager(song: LocalSong): void {
    const path = resolveLocalPath(song.filePath);
    if (path.length === 0) {
      promptAction.showToast({ message: '文件路径无效' });
      return;
    }
    let uri = '';
    try {
      uri = fileUri.getUriFromPath(path);
    } catch (e) {
      console.warn('build file uri failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
    if (uri.length === 0) {
      promptAction.showToast({ message: '无法生成文件 URI' });
      return;
    }
    const want: Want = {
      bundleName: 'com.huawei.hmos.filemanager',
      abilityName: 'MainAbility',
      uri: uri,
      parameters: {
        'filePath': path,
        'fileUri': uri
      }
    };
    this.context.startAbility(want).catch((e: Error) => {
      console.warn('open file manager failed: ' + e.message);
      const fallback: Want = {
        action: 'ohos.want.action.viewData',
        uri: uri,
        type: 'audio/*'
      };
      this.context.startAbility(fallback).catch((err: Error) => {
        console.warn('open file by viewData failed: ' + err.message);
        promptAction.showToast({ message: '未找到可打开该文件的文件管理器' });
      });
    });
  }

  /** 打开标签编辑弹窗，回填当前标准标签字段。 */
  private openLocalTag(song: LocalSong): void {
    this.localTagTarget = song;
    let tags: AudioTags = {
      title: song.title, artist: song.singer, album: song.album,
      albumArtist: song.albumArtist, track: song.track, year: song.year, genre: song.genre
    };
    const path = resolveLocalPath(song.filePath);
    if (path.length > 0) {
      // 强制从磁盘重新读取，避免同尺寸/同秒内改写命中旧缓存。
      AudioTagReader.invalidate(path);
      tags = AudioTagReader.read(path);
      if (tags.title.length === 0) {
        tags.title = song.title;
      }
      if (tags.artist.length === 0) {
        tags.artist = song.singer;
      }
    }
    this.localTagTitleDraft = tags.title;
    this.localTagSingerDraft = tags.artist;
    this.localTagAlbumDraft = tags.album;
    this.localTagAlbumArtistDraft = tags.albumArtist;
    this.localTagTrackDraft = tags.track;
    this.localTagYearDraft = tags.year;
    this.localTagGenreDraft = tags.genre;
    this.showLocalTag = true;
  }

  /** 将标准标签字段写入音频文件，完成后重新扫描列表。 */
  private confirmLocalTag(): void {
    const target = this.localTagTarget;
    if (target === null) {
      return;
    }
    const fields: TagFields = {
      title: this.localTagTitleDraft.trim(),
      artist: this.localTagSingerDraft.trim(),
      album: this.localTagAlbumDraft.trim(),
      albumArtist: this.localTagAlbumArtistDraft.trim(),
      track: this.localTagTrackDraft.trim(),
      year: this.localTagYearDraft.trim(),
      genre: this.localTagGenreDraft.trim()
    };
    if (fields.title.length === 0 && fields.artist.length === 0) {
      promptAction.showToast({ message: '歌曲名称和歌手不能同时为空' });
      return;
    }
    const path = resolveLocalPath(target.filePath);
    if (path.length === 0) {
      promptAction.showToast({ message: '文件路径无效' });
      return;
    }
    if (this.isLocalCurrent(target)) {
      PlaybackManager.getInstance().stop();
    }
    const result: TagWriteResult = AudioTagWriter.write(path, fields);
    if (!result.ok) {
      promptAction.showToast({ message: result.message });
      return;
    }
    AudioTagReader.invalidate(path);
    const modifiedKey: string = target.key;
    this.showLocalTag = false;
    this.localTagTarget = null;
    promptAction.showToast({ message: result.message });
    this.scanLocalSongs(modifiedKey);
  }

  private cancelLocalCoverLoad(): void {
    this.localCoverLoadToken++;
    if (this.localCoverTimer !== -1) {
      clearTimeout(this.localCoverTimer);
      this.localCoverTimer = -1;
    }
  }

  /** 仅按需下载封面：前台本地页下载可见项；后台播放仅下载当前播放项。 */
  private scheduleLocalCoverLoad(): void {
    if (this.localCoverTimer !== -1) {
      clearTimeout(this.localCoverTimer);
      this.localCoverTimer = -1;
    }
    this.localCoverTimer = setTimeout(() => {
      this.localCoverTimer = -1;
      this.loadLocalCovers();
    }, 120);
  }

  private getNeededCoverSongs(): LocalSong[] {
    const needed: LocalSong[] = [];
    if (this.localSongs.length === 0) {
      return needed;
    }
    if (!this.pageActive) {
      // 后台播放时只下载当前播放歌曲封面。
      if (this.localCurrentKey.length > 0) {
        for (let i = 0; i < this.localSongs.length; i++) {
          if (this.localSongs[i].key === this.localCurrentKey) {
            needed.push(this.localSongs[i]);
            break;
          }
        }
      }
      return needed;
    }
    if (this.currentIndex !== this.localTabIndex()) {
      return needed;
    }
    const start = Math.max(0, this.localVisibleStart);
    const visible = this.localFilteredSongs();
    const end = Math.min(visible.length - 1, this.localVisibleEnd);
    for (let i = start; i <= end; i++) {
      needed.push(visible[i]);
    }
    // 当前播放项优先补一次，避免可见范围计算偏差。
    if (this.localCurrentKey.length > 0) {
      let exists = false;
      for (let i = 0; i < needed.length; i++) {
        if (needed[i].key === this.localCurrentKey) {
          exists = true;
          break;
        }
      }
      if (!exists) {
        for (let i = 0; i < this.localSongs.length; i++) {
          if (this.localSongs[i].key === this.localCurrentKey) {
            needed.push(this.localSongs[i]);
            break;
          }
        }
      }
    }
    return needed;
  }

  /** 异步为本地歌曲加载封面：仅下载当前需要的歌曲。 */
  private async loadLocalCovers(): Promise<void> {
    const targets = this.getNeededCoverSongs();
    if (targets.length === 0) {
      return;
    }
    const token = ++this.localCoverLoadToken;
    for (let i = 0; i < targets.length; i++) {
      if (token !== this.localCoverLoadToken) {
        return;
      }
      // 页面/Tab 状态变化后不继续旧批次。
      if (this.pageActive && this.currentIndex !== this.localTabIndex()) {
        return;
      }
      const song = targets[i];
      if (song.coverUrl.length > 0) {
        continue;
      }
      const cached = SongMetaCache.get(this.context, song.key);
      if (cached !== null && cached.coverUrl.length > 0) {
        const savedSidecar = await LocalSidecar.saveSidecars(song.filePath, cached.coverUrl, cached.lrc);
        const displayCover: string = savedSidecar.coverPath.length > 0
          ? LocalSidecar.toUri(savedSidecar.coverPath) : cached.coverUrl;
        this.updateLocalCover(song.key, displayCover);
        continue;
      }
      // 未配置数据源时只使用本地缓存，不发起任何在线请求。
      if (!SourceManager.isConfigured()) {
        continue;
      }
      // 本次会话已查询过且没有结果时不再重复请求；下次进入本地页/从详情页返回会重新尝试。
      if (this.localCoverMissKeys.has(song.key)) {
        continue;
      }
      const downloadItem = this.findDownloadForLocal(song);
      let coverUrl = '';
      try {
        if (downloadItem !== null && downloadItem.songId.length > 0 && downloadItem.playUrl.length > 0) {
          const metaSong: SongItem = {
            id: downloadItem.songId,
            title: downloadItem.title,
            singer: downloadItem.singer,
            playUrl: downloadItem.playUrl,
            coverUrl: ''
          };
          const meta = await SourceApi.fetchSongMeta(metaSong);
          coverUrl = meta.coverUrl;
          if (coverUrl.length > 0 || meta.lrc.length > 0) {
            SongMetaCache.put(this.context, song.key, meta.coverUrl, meta.lrc);
          }
        }
        if (coverUrl.length === 0) {
          // 与详情页一致：按标题/歌手从歌曲海搜索封面。
          const source = await this.findSongSourceForCover(song);
          if (source !== null) {
            // 搜索结果列表本身已带封面，优先使用，避免详情页抓取失败时丢失封面。
            if (source.coverUrl.length > 0) {
              coverUrl = source.coverUrl;
            }
            const meta = await SourceApi.fetchSongMeta(source);
            if (coverUrl.length === 0) {
              coverUrl = meta.coverUrl;
            }
            if (coverUrl.length > 0 || meta.lrc.length > 0) {
              SongMetaCache.put(this.context, song.key, coverUrl, meta.lrc);
            }
          }
        }
        if (coverUrl.length === 0) {
          // 再用纯歌名搜索一次，兼容“歌手名不规范”导致的首轮搜索无封面。
          const byTitle = await this.searchCoverByTitle(song);
          if (byTitle.length > 0) {
            coverUrl = byTitle;
            SongMetaCache.put(this.context, song.key, coverUrl, '');
          }
        }
        if (coverUrl.length === 0) {
          const flow = await LyricFlowUtil.searchSong(song.title, song.singer);
          coverUrl = flow.coverUrl;
          if (coverUrl.length > 0 || flow.lrc.length > 0) {
            // coverChecked 保持 false：只缓存歌词时详情页仍会继续补查封面。
            SongMetaCache.put(this.context, song.key, coverUrl, flow.lrc);
          }
        }
      } catch (e) {
        console.warn('load local cover failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
        this.localCoverMissKeys.add(song.key);
        continue;
      }
      if (token !== this.localCoverLoadToken) {
        return;
      }
      if (coverUrl.length > 0) {
        const cachedMeta = SongMetaCache.get(this.context, song.key);
        const lrcText: string = cachedMeta !== null ? cachedMeta.lrc : '';
        const savedSidecar = await LocalSidecar.saveSidecars(song.filePath, coverUrl, lrcText);
        const displayCover: string = savedSidecar.coverPath.length > 0
          ? LocalSidecar.toUri(savedSidecar.coverPath) : coverUrl;
        this.updateLocalCover(song.key, displayCover);
      } else {
        // 云端暂时没有结果时不写负缓存，避免本地列表永久不再重试。
        this.localCoverMissKeys.add(song.key);
      }
    }
  }

  /** 列表封面兜底：按“标题 + 歌手”从歌曲海搜索候选并取首个有效结果。 */
  private async findSongSourceForCover(song: LocalSong): Promise<SongItem | null> {
    if (song.title.length === 0) {
      return null;
    }
    try {
      const results = await SourceApi.search(`${song.title} ${song.singer}`.trim(), 1);
      if (results.length === 0) {
        return null;
      }
      for (let i = 0; i < results.length && i < 5; i++) {
        const item = results[i];
        const sameTitle = item.title.trim() === song.title.trim();
        const sameSinger = song.singer.length === 0 || item.singer.trim() === song.singer.trim();
        if (sameTitle && sameSinger) {
          return item;
        }
      }
      return results[0];
    } catch (e) {
      console.warn('search cover source failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      return null;
    }
  }

  /** 仅按歌名搜索歌曲海，返回与标题匹配的第一条封面。 */
  private async searchCoverByTitle(song: LocalSong): Promise<string> {
    if (song.title.length === 0) {
      return '';
    }
    try {
      const results = await SourceApi.search(song.title, 1);
      let fallback = '';
      for (let i = 0; i < results.length && i < 10; i++) {
        const item = results[i];
        if (item.coverUrl.length === 0) {
          continue;
        }
        if (item.title.trim() === song.title.trim()) {
          return item.coverUrl;
        }
        if (fallback.length === 0) {
          fallback = item.coverUrl;
        }
      }
      return fallback;
    } catch (e) {
      console.warn('search cover by title failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      return '';
    }
  }

  private updateLocalCover(key: string, coverUrl: string): void {    let changed = false;
    const next: LocalSong[] = [];
    for (let i = 0; i < this.localSongs.length; i++) {
      const item = this.localSongs[i];
      if (item.key === key && item.coverUrl.length === 0) {
        next.push(LocalSong.copyWithCover(item, coverUrl));
        changed = true;
      } else {
        next.push(item);
      }
    }
    if (changed) {
      this.localSongs = next;
      PlaybackManager.getInstance().setTracks(this.localFilteredSongs());
    }
  }

  /** 将当前播放的本地歌曲滚动到列表可见范围。 */
  private scrollToLocalCurrent(): void {
    if (this.localCurrentKey.length === 0 || this.localSongs.length === 0) {
      return;
    }
    const index = this.localSongs.findIndex((s) => s.key === this.localCurrentKey);
    if (index >= 0) {
      try {
        this.localListScroller.scrollToIndex(index, true, ScrollAlign.CENTER);
      } catch (e) {
        console.warn('scroll to local current failed: ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
  }
  /** 横竖屏切换后，延迟检查当前播放歌曲是否在可视范围内。 */
  onOrientationChanged(): void {
    // 旋转过程中窗口尺寸、安全区与列表布局会多次变化，分几次检查直到稳定；
    // 列表中已保留旋转前的位置，这里最多只做一页以内的位移。
    this.rotationCheckToken++;
    this.rotationAdjusted = false;
    const token = this.rotationCheckToken;
    this.scheduleRotationCheck(token, 150);
    this.scheduleRotationCheck(token, 500);
    this.scheduleRotationCheck(token, 1000);
  }

  private scheduleRotationCheck(token: number, delay: number): void {
    setTimeout(() => {
      if (token !== this.rotationCheckToken || this.rotationAdjusted) {
        return;
      }
      this.rotationAdjusted = this.ensureLocalCurrentVisible();
    }, delay);
  }

  /**
   * 确保当前播放歌曲在列表可视范围内，最多滚动一页。
   * 返回 true 表示已完成判断（布局就绪），false 表示布局尚未准备好、需要重试。
   */
  private ensureLocalCurrentVisible(): boolean {
    if (this.currentIndex !== this.localTabIndex() || this.localCurrentKey.length === 0) {
      return true;
    }
    const list = this.localFilteredSongs();
    let index = -1;
    for (let i = 0; i < list.length; i++) {
      if (list[i].key === this.localCurrentKey) {
        index = i;
        break;
      }
    }
    if (index < 0) {
      return true;
    }
    // 注意：索引不在显示区域时 getItemRect 返回全 0，不能当作“可见”。
    try {
      const rect = this.localListScroller.getItemRect(index);
      if (rect.height > 0 && this.localListHeight > 0) {
        if (rect.y >= 0 && rect.y + rect.height <= this.localListHeight) {
          return true;
        }
        this.scrollWithinOnePage(index, rect.y, rect.height);
        return true;
      }
    } catch (e) {
      // 布局未完成时回退到索引区间判断。
    }
    if (this.localListHeight <= 0 || this.localVisibleEnd < this.localVisibleStart) {
      return false;
    }
    if (index >= this.localVisibleStart && index <= this.localVisibleEnd) {
      return true;
    }
    this.scrollWithinOnePage(index, 0, 0);
    return true;
  }

  /** 朝当前播放歌曲方向滚动，距离限制在一页（列表可视高度）以内。 */
  private scrollWithinOnePage(index: number, rectY: number, rectHeight: number): void {
    let delta = 0;
    if (rectHeight > 0) {
      // 已渲染时按实际位置计算，只补齐超出可视区的部分。
      if (rectY < 0) {
        delta = rectY - 8;
      } else {
        delta = rectY + rectHeight - this.localListHeight + 8;
      }
    } else {
      const visibleCount = this.localVisibleEnd - this.localVisibleStart + 1;
      const average = visibleCount > 0 ? this.localListHeight / visibleCount : 64;
      if (index < this.localVisibleStart) {
        delta = -(this.localVisibleStart - index) * average - 4;
      } else {
        delta = (index - this.localVisibleEnd) * average + 4;
      }
    }
    const limit = this.localListHeight;
    if (limit > 0) {
      if (delta > limit) {
        delta = limit;
      }
      if (delta < -limit) {
        delta = -limit;
      }
    }
    if (Math.abs(delta) < 1) {
      return;
    }
    try {
      this.localListScroller.scrollBy(0, delta);
    } catch (e) {
      console.warn('scroll within one page failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  private findDownloadForLocal(song: LocalSong): DownloadItem | null {
    const songPath = resolveLocalPath(song.filePath);
    for (let i = 0; i < this.downloadItems.length; i++) {
      const item = this.downloadItems[i];
      if (item.state !== DownloadState.COMPLETED || !item.playUrl || !item.songId) {
        continue;
      }
      if (item.filePath && (item.filePath === song.filePath ||
        resolveLocalPath(item.filePath) === songPath)) {
        return item;
      }
    }
    for (let i = 0; i < this.downloadItems.length; i++) {
      const item = this.downloadItems[i];
      if (item.state === DownloadState.COMPLETED && item.playUrl && item.songId &&
        item.title === song.title && (song.singer.length === 0 || item.singer === song.singer)) {
        return item;
      }
    }
    return null;
  }

  /** 点击本地歌曲：开始播放并进入歌曲详情页。 */
  private openLocalSong(song: LocalSong): void {
    const item = this.findDownloadForLocal(song);
    const manager = PlaybackManager.getInstance();
    if (!manager.isPlaying(song)) {
      manager.playTrack(song);
    }
    router.pushUrl({
      url: 'pages/LocalPlayer',
      params: {
        key: song.key,
        filePath: song.filePath,
        title: song.title,
        singer: song.singer,
        songId: item !== null ? item.songId : '',
        playUrl: item !== null ? item.playUrl : ''
      }
    }).catch((e: Error) => {
      console.error('open local player failed: ' + e.message);
    });
  }

  localLoopIcon(): Resource {
    if (this.localLoopMode === LoopMode.SINGLE) {
      return $r('sys.symbol.repeat_1');
    }
    if (this.localLoopMode === LoopMode.SHUFFLE) {
      return $r('sys.symbol.shuffle');
    }
    return $r('sys.symbol.repeat');
  }

  localLoopLabel(): string {
    if (this.localLoopMode === LoopMode.SINGLE) {
      return '单曲循环';
    }
    if (this.localLoopMode === LoopMode.SHUFFLE) {
      return '随机播放';
    }
    return '顺序播放';
  }

  onLocalSeekChange(value: number, mode: SliderChangeMode): void {
    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
      this.localSeeking = true;
      this.localPositionMs = value;
      return;
    }
    this.localSeeking = false;
    this.localPositionMs = value;
    PlaybackManager.getInstance().seek(value);
  }

  async doSearch(): Promise<void> {
    if (!SourceManager.isConfigured()) {
      promptAction.showToast({ message: '未配置数据源，请先在“我的”页添加配置' });
      return;
    }
    if (!SourceManager.hasCapability('search')) {
      promptAction.showToast({ message: '当前数据源不支持搜索' });
      return;
    }
    const kw = this.keyword.trim();
    if (!kw) {
      promptAction.showToast({ message: '请输入歌曲名' });
      return;
    }
    this.expandedSongId = '';
    this.stopPreview();
    this.searching = true;
    this.songs = [];
    const token = ++this.coverLoadToken;
    try {
      const results = await SourceApi.search(kw, 1);
      this.songs = results;
      if (results.length === 0) {
        promptAction.showToast({ message: '未找到结果' });
      } else {
        // 封面不阻塞搜索结果展示，逐条抓取详情页的 mp3_cover 后异步刷新列表。
        this.loadCovers(results, token);
      }
    } catch (e) {
      promptAction.showToast({ message: '搜索失败' });
    } finally {
      this.searching = false;
    }
  }

  /** 搜索结果逐条异步加载封面；搜索条件变化时自动丢弃旧结果。 */
  private async loadCovers(songs: SongItem[], token: number): Promise<void> {
    for (const song of songs) {
      if (token !== this.coverLoadToken) {
        return;
      }
      const coverUrl = await SourceApi.fetchCoverUrl(song);
      if (!coverUrl || token !== this.coverLoadToken) {
        continue;
      }
      const updated: SongItem[] = [];
      for (const s of this.songs) {
        const copy: SongItem = {
          id: s.id, title: s.title, singer: s.singer, playUrl: s.playUrl, coverUrl: s.coverUrl
        };
        if (s.id === song.id) {
          copy.coverUrl = coverUrl;
        }
        updated.push(copy);
      }
      this.songs = updated;
    }
  }

  networkText(): string {
    switch (this.networkKind) {
      case 'wlan':
        return 'WLAN';
      case 'mobile':
        return '移动网络';
      case 'none':
        return '无网络';
      default:
        return '网络未知';
    }
  }

  networkColor(): string {
    switch (this.networkKind) {
      case 'wlan':
        return '#2E7D32';
      case 'mobile':
        return '#E65100';
      case 'none':
        return '#C62828';
      default:
        return '#888888';
    }
  }

  /** 点击搜索结果：展开/收起内联试听面板（同一时刻只展开一条）。 */
  async toggleExpand(song: SongItem): Promise<void> {
    if (this.expandedSongId === song.id) {
      this.expandedSongId = '';
      this.stopPreview();
      return;
    }
    this.stopPreview();
    this.expandedSongId = song.id;
    this.previewUrl = '';
    this.previewHeaders = {};
    this.previewLyricPrev = '';
    this.previewLyric = '';
    this.previewLyricNext = '';
    this.previewLyricLines = [];
    this.previewTimeMs = 0;
    this.previewDurationMs = 0;
    this.previewLoading = true;
    try {
      const detail: SongDetail = await SourceApi.getSongDetail(song, this.quarkCookie, 'mp3');
      if (this.expandedSongId !== song.id) {
        return;
      }
      // 详情页可能给出比搜索页更准确的封面；更新列表项后由 Image 异步加载。
      if (detail.coverUrl) {
        const updated: SongItem[] = [];
        for (const s of this.songs) {
          const copy: SongItem = {
            id: s.id, title: s.title, singer: s.singer, playUrl: s.playUrl, coverUrl: s.coverUrl
          };
          if (s.id === song.id) {
            copy.coverUrl = detail.coverUrl;
          }
          updated.push(copy);
        }
        this.songs = updated;
      }
      this.previewUrl = detail.previewUrl;
      this.previewHeaders = detail.previewHeaders;
      this.previewLyricLines = parseLrc(detail.lrc);
      this.previewLyricPrev = '';
      this.previewLyric = this.previewLyricLines.length > 0 ? this.previewLyricLines[0].text : '';
      this.previewLyricNext = this.previewLyricLines.length > 1 ? this.previewLyricLines[1].text : '';
    } catch (e) {
      console.warn('load inline preview failed: ' + JSON.stringify(e));
    } finally {
      this.previewLoading = false;
    }
  }

  /** 停止试听并释放播放器；收起面板或切换歌曲时调用。 */
  stopPreview(): void {
    this.previewWantPlay = false;
    this.previewPlaying = false;
    const player = this.previewPlayer;
    this.previewPlayer = null;
    if (player) {
      try {
        if (player.state !== 'released') {
          Promise.resolve(player.release()).catch((e: Error) => {
            console.warn('release preview player failed: ' + e.message);
          });
        }
      } catch (e) {
        console.warn('release preview player failed: ' + JSON.stringify(e));
      }
    }
    this.previewTimeMs = 0;
    this.previewDurationMs = 0;
  }

  initPreviewPlayer(): void {
    if (this.previewPlayer) {
      return;
    }
    media.createAVPlayer().then((player: media.AVPlayer) => {
      if (this.previewPlayer !== null) {
        Promise.resolve(player.release()).catch((e: Error) => {
          console.warn('release redundant player failed: ' + e.message);
        });
        return;
      }
      this.previewPlayer = player;
      player.on('stateChange', (state: media.AVPlayerState) => {
        if (state === 'initialized') {
          Promise.resolve(player.prepare()).catch((e: Error) => {
            console.error('preview prepare failed: ' + e.message);
            promptAction.showToast({ message: '试听加载失败' });
          });
          return;
        }
        if (state === 'prepared') {
          this.previewDurationMs = player.duration;
          if (this.previewWantPlay) {
            Promise.resolve(player.play()).catch((e: Error) => {
              this.previewWantPlay = false;
              console.error('preview play failed: ' + e.message);
              promptAction.showToast({ message: '播放失败' });
            });
          }
          return;
        }
        if (state === 'playing' || state === 'paused') {
          this.previewPlaying = state === 'playing';
          this.previewDurationMs = player.duration;
          this.previewTimeMs = player.currentTime;
          this.updatePreviewLyric();
          return;
        }
        if (state === 'completed') {
          this.previewPlaying = false;
          this.previewWantPlay = false;
          this.previewTimeMs = 0;
          this.updatePreviewLyric();
          return;
        }
        if (state === 'error') {
          this.previewPlaying = false;
          this.previewWantPlay = false;
          promptAction.showToast({ message: '播放失败' });
        }
      });
      player.on('timeUpdate', (time: number) => {
        if (this.previewSeeking) {
          return;
        }
        this.previewTimeMs = time;
        this.updatePreviewLyric();
      });
      player.on('durationUpdate', (duration: number) => {
        this.previewDurationMs = duration;
      });
      player.on('error', (err: Error) => {
        console.error('preview player error: ' + JSON.stringify(err));
        this.previewPlaying = false;
      });
      // 用户可能在播放器创建完成前点击了“预览”，此时继续加载音源。
      if (this.previewWantPlay && this.previewUrl) {
        this.applyPreviewSource(player);
      }
    }).catch((e: Error) => {
      console.error('create preview player failed: ' + e.message);
      this.previewWantPlay = false;
    });
  }

  /** 给处于 idle/stopped 的播放器设置试听音源。 */
  applyPreviewSource(player: media.AVPlayer): void {
    const state = player.state;
    if (state !== 'idle' && state !== 'stopped') {
      return;
    }
    if (!this.previewUrl) {
      return;
    }
    const headers: Record<string, string> = this.previewHeaders;
    if (Object.keys(headers).length > 0) {
      // 音源可能需要携带 User-Agent / Cookie 等请求头，直接用 url 会被拒绝。
      const source = media.createMediaSourceWithUrl(this.previewUrl, headers);
      Promise.resolve(player.setMediaSource(source)).catch((e: Error) => {
        this.previewWantPlay = false;
        console.error('setMediaSource failed: ' + e.message);
        promptAction.showToast({ message: '试听加载失败' });
      });
    } else {
      player.url = this.previewUrl;
    }
  }

  updatePreviewLyric(): void {
    if (this.previewLyricLines.length === 0) {
      return;
    }
    const idx = lyricIndexAtTime(this.previewTimeMs, this.previewLyricLines);
    if (idx >= 0 && idx < this.previewLyricLines.length) {
      this.previewLyricPrev = idx > 0 ? this.previewLyricLines[idx - 1].text : '';
      this.previewLyric = this.previewLyricLines[idx].text;
      this.previewLyricNext = idx + 1 < this.previewLyricLines.length ? this.previewLyricLines[idx + 1].text : '';
    }
  }

  async togglePreview(): Promise<void> {
    if (!this.previewUrl) {
      promptAction.showToast({
        message: this.previewLoading ? '试听地址加载中，请稍后再试' : '暂无可用试听地址'
      });
      return;
    }
    if (this.previewPlaying) {
      this.previewWantPlay = false;
      if (this.previewPlayer) {
        await this.previewPlayer.pause();
      }
      return;
    }
    // 试听与下载列表的文件播放互斥。
    PlaybackManager.getInstance().stop();
    this.previewWantPlay = true;
    const player = this.previewPlayer;
    if (!player) {
      this.initPreviewPlayer();
      return;
    }
    if (player.state === 'error' || player.state === 'released') {
      Promise.resolve(player.release()).catch((e: Error) => {
        console.warn('release broken preview player failed: ' + e.message);
      });
      this.previewPlayer = null;
      this.initPreviewPlayer();
      return;
    }
    const state = player.state;
    if (state === 'idle' || state === 'stopped') {
      this.applyPreviewSource(player);
      return;
    }
    if (state === 'completed') {
      player.seek(0);
    }
    if (state === 'prepared' || state === 'paused' || state === 'completed' || state === 'playing') {
      await Promise.resolve(player.play()).catch((e: Error) => {
        this.previewWantPlay = false;
        console.error('preview play failed: ' + e.message);
        promptAction.showToast({ message: '播放失败' });
      });
      return;
    }
    this.previewWantPlay = false;
    promptAction.showToast({ message: '播放器状态异常，请重试' });
  }

  onPreviewSeekChange(value: number, mode: SliderChangeMode): void {
    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
      this.previewSeeking = true;
      this.previewTimeMs = value;
      this.updatePreviewLyric();
      return;
    }
    this.previewSeeking = false;
    this.previewTimeMs = value;
    if (this.previewPlayer && this.previewDurationMs > 0) {
      this.previewPlayer.seek(Math.min(Math.max(value, 0), this.previewDurationMs));
    }
    this.updatePreviewLyric();
  }

  async onInlineDownload(song: SongItem): Promise<void> {
    await requestDownload(song, this.downloadPath);
  }

  /**
   * 下载列表中条目的操作按钮：
   * - 下载中/解析中 -> 暂停
   * - 已完成 -> 删除
   * - 等待/暂停/失败 -> 继续（移动网络下先确认是否使用移动数据）
   */
  async onItemAction(item: DownloadItem): Promise<void> {
    const manager = DownloadManager.getInstance();
    if (item.state === DownloadState.DOWNLOADING || item.state === DownloadState.RESOLVING ||
      item.state === DownloadState.CONFIRMING) {
      await manager.pauseItem(item);
      return;
    }
    const kind = manager.getNetworkKind();
    if (kind === 'mobile' && !item.allowMobile) {
      const res = await promptAction.showDialog({
        title: '移动网络提示',
        message: '当前正在使用移动网络，是否使用移动网络下载？',
        buttons: [
          { text: '使用移动网络下载', color: '#007DFF' },
          { text: '取消', color: '#666666' }
        ]
      });
      if (res.index === 0) {
        await manager.resumeWithMobile(item);
      }
      return;
    }
    if (item.state === DownloadState.FAILED) {
      await manager.retryItem(item);
    } else {
      await manager.resumeItem(item);
    }
  }

  /** 删除任务：先询问是否同时删除本地文件。 */
  async onDeleteItem(item: DownloadItem): Promise<void> {
    const res = await promptAction.showDialog({
      title: '删除下载任务',
      message: '是否同时删除已下载的本地文件？',
      buttons: [
        { text: '删除文件并移除', color: '#C62828' },
        { text: '仅移除记录', color: '#666666' },
        { text: '取消', color: '#007DFF' }
      ]
    });
    if (res.index === 2) {
      return;
    }
    DownloadManager.getInstance().removeItem(item, res.index === 0);
  }

  async savePath(): Promise<void> {
    const path = this.downloadPath.trim();
    if (!path) {
      promptAction.showToast({ message: '路径不能为空' });
      return;
    }
    try {
      if (!path.startsWith('file://') && !fs.accessSync(path)) {
        fs.mkdirSync(path, true);
      }
    } catch (e) {
      // 对于URI或无权限路径，可能无法直接校验/创建，仍允许保存
      console.warn('ensure download dir failed: ' + JSON.stringify(e));
    }
    this.downloadPath = path;
    await PreferencesUtil.setDownloadPath(path);
    DownloadManager.getInstance().updateSettings(this.downloadPath, this.quarkCookie);
    promptAction.showToast({ message: '保存成功' });
  }

  async pickDownloadDirectory(): Promise<void> {
    try {
      const documentPicker = new picker.DocumentViewPicker(this.context);
      const result = await documentPicker.select({ selectMode: picker.DocumentSelectMode.FOLDER });
      if (result && result.length > 0) {
        this.downloadPath = result[0];
        await PreferencesUtil.setDownloadPath(this.downloadPath);
        try {
          await fileShare.persistPermission([{
            uri: this.downloadPath,
            operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
          }]);
          console.info('persist download permission ok: ' + this.downloadPath);
        } catch (e) {
          console.warn('persist download permission failed: ' + JSON.stringify(e));
        }
        DownloadManager.getInstance().updateSettings(this.downloadPath, this.quarkCookie);
        promptAction.showToast({ message: '已选择下载目录' });
      }
    } catch (e) {
      console.error('pick directory error: ' + JSON.stringify(e));
      promptAction.showToast({ message: '选择目录失败' });
    }
  }

  /** 下载解析提示需要登录夸克：记录待重试任务并弹出扫码登录浮层。 */
  onQuarkLoginRequired(item: DownloadItem): void {
    let exists = false;
    for (let i = 0; i < this.pendingQuarkItems.length; i++) {
      if (this.pendingQuarkItems[i].key === item.key) {
        exists = true;
        break;
      }
    }
    if (!exists) {
      this.pendingQuarkItems.push(item);
    }
    this.showQuarkLogin = true;
  }

  /** 取消扫码登录：关闭浮层，下载任务保留下载失败的登录提示。 */
  onQuarkLoginCancel(): void {
    this.showQuarkLogin = false;
    this.pendingQuarkItems = [];
  }

  /** 扫码登录成功：保存 Cookie 后自动重试此前需要登录的下载任务。 */
  async onQuarkLoginSuccess(cookie: string): Promise<void> {
    this.showQuarkLogin = false;
    this.quarkCookie = cookie;
    DownloadManager.getInstance().updateSettings(this.downloadPath, cookie);
    const items = this.pendingQuarkItems;
    this.pendingQuarkItems = [];
    for (let i = 0; i < items.length; i++) {
      await DownloadManager.getInstance().retryItem(items[i]);
    }
  }

  @Builder
  ExpandedPreview(song: SongItem) {
    Column() {
      Row() {
        Blank()
          .layoutWeight(1)

        Button(this.previewPlaying ? '暂停' : '预览')
          .width(58)
          .height(28)
          .fontSize(13)
          .padding(0)
          .backgroundColor('#31C27C')
          .onClick(() => {
            this.togglePreview();
          })
        Button('下载')
          .width(58)
          .height(28)
          .fontSize(13)
          .padding(0)
          .margin({ left: 8 })
          .backgroundColor('#007DFF')
          .onClick(() => {
            this.onInlineDownload(song);
          })
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 4, bottom: 2 })

      if (this.previewLoading) {
        LoadingProgress().width(18).height(18).margin({ left: 12, bottom: 2 })
      }

      Row() {
        Slider({
          value: this.previewTimeMs,
          min: 0,
          max: this.previewDurationMs > 0 ? this.previewDurationMs : 1,
          style: SliderStyle.OutSet
        })
          .layoutWeight(1)
          .height(20)
          .onChange((value: number, mode: SliderChangeMode) => {
            this.onPreviewSeekChange(value, mode);
          })
        Text(`${formatTime(this.previewTimeMs)} / ${formatTime(this.previewDurationMs)}`)
          .fontSize(11)
          .fontColor('#888888')
          .margin({ left: 8 })
      }
      .width('100%')
      .padding({ left: 12, right: 12 })

      Column() {
        if (this.previewLyricPrev.length > 0) {
          Text(this.previewLyricPrev)
            .fontSize(11)
            .fontColor('#999999')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .height(18)
            .textAlign(TextAlign.Center)
        }
        if (this.previewLyric.length > 0) {
          Text(this.previewLyric)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor('#31C27C')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .height(18)
            .textAlign(TextAlign.Center)
        }
        if (this.previewLyricNext.length > 0) {
          Text(this.previewLyricNext)
            .fontSize(11)
            .fontColor('#999999')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .height(18)
            .textAlign(TextAlign.Center)
        }
      }
      .width('100%')
      .padding({ left: 12, right: 12, bottom: 6 })
    }
    .width('100%')
  }

  @Builder
  UnconfiguredView(title: string, desc: string) {
    Column() {
      Text(title)
        .fontSize(18)
        .fontWeight(FontWeight.Medium)
        .fontColor('#333333')
      Text('未配置')
        .fontSize(14)
        .fontColor('#E65100')
        .margin({ top: 10 })
      Text(desc)
        .fontSize(13)
        .fontColor('#888888')
        .margin({ top: 8, left: 24, right: 24 })
        .textAlign(TextAlign.Center)
      Button('前往“我的”配置')
        .height(38)
        .fontSize(14)
        .margin({ top: 18 })
        .backgroundColor('#0A59F7')
        .onClick(() => {
          this.currentTabKey = 'my';
          this.currentIndex = this.myTabIndex();
        })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  HomeTab() {
    Column() {
      Row() {
        Text(this.sourceName.length > 0 ? this.sourceName : '首页')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#333333')
        Blank()
        Text(this.homeLoading ? '加载中' : '刷新')
          .fontSize(13)
          .fontColor(this.homeLoading ? '#999999' : '#0A59F7')
          .onClick(() => {
            if (!this.homeLoading) {
              this.loadHomeData(true);
            }
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 6 })

      if (this.homeLoading && this.homeHtml.length === 0) {
        Column() {
          LoadingProgress().width(40).height(40)
          Text('正在加载首页数据...')
            .fontSize(13)
            .fontColor('#888888')
            .margin({ top: 10 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.homeHtml.length === 0) {
        Column() {
          Text(this.homeError.length > 0 ? this.homeError : '首页暂无数据，点击重试')
            .fontSize(14)
            .fontColor('#0A59F7')
            .onClick(() => {
              this.loadHomeData();
            })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        Web({ src: 'about:blank', controller: this.homeController })
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .fileAccess(false)
          .geolocationAccess(false)
          .javaScriptProxy({
            object: this.homeBridge,
            name: 'homeBridge',
            methodList: ['search'],
            controller: this.homeController
          })
          .width('100%')
          .layoutWeight(1)
          .onControllerAttached(() => {
            this.homeWebReady = true;
            this.renderHomeHtml();
          })
          .onPageEnd(() => {
            if (!this.homeInitialPageReady) {
              this.homeInitialPageReady = true;
              this.homeWebReady = true;
              this.renderHomeHtml();
            }
          })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F7FA')
  }

  @Builder
  SearchTab() {
    Column() {
      if (!this.sourceConfigured) {
        this.UnconfiguredView('搜索', '搜索与试听需要先配置数据源，请前往“我的”页添加或导入 JavaScript 数据源脚本。')
      } else if (!this.sourceHasSearch) {
        Column() {
          Text('当前数据源不支持搜索')
            .fontSize(15)
            .fontColor('#666666')
          Text('可在“我的”页切换支持搜索的数据源。')
            .fontSize(13)
            .fontColor('#999999')
            .margin({ top: 8 })
          Button('前往“我的”')
            .height(36)
            .fontSize(13)
            .margin({ top: 14 })
            .onClick(() => {
              this.currentTabKey = 'my';
              this.currentIndex = this.myTabIndex();
            })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      } else {
      Row() {
        TextInput({ placeholder: '输入歌曲名搜索', text: this.keyword, controller: this.searchInputController })
          .layoutWeight(1)
          .height(40)
          .onFocus(() => {
            // 仅在获得焦点时全选，已聚焦时再次点击不再选择文本。
            this.selectAllSearchText();
          })
          .onChange((value: string) => {
            this.keyword = value;
          })
          .onSubmit(() => {
            this.doSearch();
          })
        Button(this.searching ? '搜索中' : '搜索')
          .height(40)
          .margin({ left: 8 })
          .enabled(!this.searching)
          .onClick(() => {
            this.doSearch();
          })
      }
      .width('100%')
      .padding(12)

      if (this.searching) {
        LoadingProgress().width(40).height(40).margin({ top: 20 })
      }

      if (!this.searching && this.songs.length === 0) {
        Text('在上方输入歌曲名进行搜索，点击列表项展开试听面板')
          .fontSize(14)
          .fontColor('#888888')
          .margin({ top: 24 })
      }

      List() {
        ForEach(this.songs, (item: SongItem) => {
          ListItem() {
            Column() {
              Row() {
                if (item.coverUrl.length > 0) {
                  Image(item.coverUrl)
                    .width(40)
                    .height(40)
                    .borderRadius(6)
                    .objectFit(ImageFit.Cover)
                    .syncLoad(false)
                    .alt($r('app.media.startIcon'))
                } else {
                  Image($r('app.media.startIcon'))
                    .width(40)
                    .height(40)
                    .borderRadius(6)
                    .syncLoad(false)
                }

                Column() {
                  Text(item.title)
                    .fontSize(16)
                    .fontWeight(FontWeight.Medium)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(item.singer || '未知歌手')
                    .fontSize(13)
                    .fontColor('#666666')
                    .margin({ top: 4 })
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .margin({ left: 10 })
              }
              .width('100%')
              .padding({ left: 12, right: 12, top: 10, bottom: 10 })
              .onClick(() => {
                this.toggleExpand(item);
              })

              if (this.expandedSongId === item.id) {
                this.ExpandedPreview(item)
              }
            }
            .width('100%')
            .backgroundColor(this.expandedSongId === item.id ? '#F0F8F4' : '#FFFFFF')
          }
        // key 中包含封面地址：异步封面到达后强制重建 Image 节点，确保图片刷新。
        }, (item: SongItem) => `${item.id}_${item.coverUrl}`)
      }
      .layoutWeight(1)
      .width('100%')
      .divider({ strokeWidth: 0.5, color: '#E5E5E5', startMargin: 12, endMargin: 12 })
      // 内容不足一屏时也允许上滑/下滑回弹，满足滑动到边界时的反馈动效要求。
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      }
    }
    .width('100%')
    .height('100%')
  }

  // 统一 Tab 项文字样式：字号 13，未选中 #999999，选中 #0A59F7。
  // 使用稳定的 tab key 判断选中态，避免首页 Tab 动态显示/隐藏导致索引偏移时高亮错位。
  @Builder
  TabBarItem(key: string, label: string) {
    Row() {
      if (key === 'download' && this.activeDownloadCount() > 0) {
        Badge({
          value: `${this.activeDownloadCount()}`,
          position: BadgePosition.RightTop,
          style: {
            badgeSize: 16,
            badgeColor: '#F44336',
            fontSize: 10
          }
        }) {
          Text(label)
            .fontSize(13)
            .fontColor(this.currentTabKey === key ? '#0A59F7' : '#999999')
            .fontWeight(this.currentTabKey === key ? FontWeight.Medium : FontWeight.Normal)
        }
      } else {
        Text(label)
          .fontSize(13)
          .fontColor(this.currentTabKey === key ? '#0A59F7' : '#999999')
          .fontWeight(this.currentTabKey === key ? FontWeight.Medium : FontWeight.Normal)
      }
    }
    .alignItems(VerticalAlign.Center)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  DownloadTab() {
    Column() {
      if (!this.sourceConfigured) {
        this.UnconfiguredView('下载', '在线搜索与下载需要先配置数据源。已下载的本地文件可在“本地”页继续播放和管理。')
      } else if (!this.sourceHasDownload) {
        Column() {
          Text('当前数据源不支持下载')
            .fontSize(15)
            .fontColor('#666666')
          Text('可在“我的”页切换支持下载的数据源。')
            .fontSize(13)
            .fontColor('#999999')
            .margin({ top: 8 })
          Button('前往“我的”')
            .height(36)
            .fontSize(13)
            .margin({ top: 14 })
            .onClick(() => {
              this.currentTabKey = 'my';
              this.currentIndex = this.myTabIndex();
            })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      } else {
      Row() {
        Blank()
        Text(this.networkText())
          .fontSize(13)
          .fontColor(this.networkColor())
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 2 })

      Row() {
        ForEach(['all', 'completed', 'active', 'failed'], (filter: string) => {
          Text(this.filterLabel(filter))
            .fontSize(13)
            .fontColor(this.downloadFilter === filter ? '#FFFFFF' : '#555555')
            .backgroundColor(this.downloadFilter === filter ? '#31C27C' : '#EEEEEE')
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .borderRadius(16)
            .margin({ right: 8 })
            .onClick(() => {
              this.downloadFilter = filter;
            })
        }, (filter: string) => filter)
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 8 })

      if (this.filteredDownloadItems().length === 0) {
        Text(this.downloadItems.length === 0
          ? '暂无下载任务，在“搜索”页点击歌曲即可加入下载列表'
          : '该分类下暂无任务')
          .fontSize(14)
          .fontColor('#888888')
          .margin({ top: 40, left: 16, right: 16 })
          .textAlign(TextAlign.Center)
          .width('100%')
      } else {
        List() {
          ForEach(this.filteredDownloadItems(), (item: DownloadItem) => {
            ListItem() {
              DownloadRow({
                item: item,
                isPlaying: this.playingKey === item.key,
                onAction: (it: DownloadItem) => {
                  this.onItemAction(it);
                },
                onDelete: (it: DownloadItem) => {
                  this.onDeleteItem(it);
                }
              })
            }
          }, (item: DownloadItem) => item.key)
        }
        .layoutWeight(1)
        .width('100%')
        .divider({ strokeWidth: 0.5, color: '#E5E5E5', startMargin: 12, endMargin: 12 })
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      }
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  LocalBody() {
    if (this.localLoading && this.localSongs.length === 0) {
      Column() {
        LoadingProgress().width(36).height(36)
        Text('正在扫描本地音乐...')
          .fontSize(13)
          .fontColor('#888888')
          .margin({ top: 8 })
      }
      .width('100%')
      .margin({ top: 40 })
    } else if (this.localScanFailed) {
      Text('读取目录失败，请到“我的”页重新选择目录授权')
        .fontSize(14)
        .fontColor('#C62828')
        .width('100%')
        .padding(16)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.scanLocalSongs();
        })
    } else if (this.localSongs.length === 0) {
      Text('当前下载目录下没有音频文件\n可在“搜索”页下载歌曲，或在“我的”页更换目录')
        .fontSize(14)
        .fontColor('#888888')
        .width('100%')
        .padding(16)
        .textAlign(TextAlign.Center)
        .margin({ top: 40 })
    } else if (this.localFilteredSongs().length === 0) {
      Column() {
        Text('没有匹配的歌曲')
          .fontSize(14)
          .fontColor('#888888')
        Text('可调整过滤条件，或点击“重置过滤”清空')
          .fontSize(12)
          .fontColor('#AAAAAA')
          .margin({ top: 6 })
        Button('重置过滤')
          .fontSize(13)
          .height(32)
          .margin({ top: 12 })
          .backgroundColor('#EDF4FF')
          .fontColor('#0A59F7')
          .onClick(() => {
            this.resetLocalFilter();
          })
      }
      .width('100%')
      .padding(16)
      .margin({ top: 40 })
    } else {
      List({ scroller: this.localListScroller }) {
        ForEach(this.localFilteredSongs(), (song: LocalSong) => {
          ListItem() {
            Row() {
              if (song.coverUrl.length > 0) {
                Image(song.coverUrl)
                  .width(44)
                  .height(44)
                  .borderRadius(6)
                  .objectFit(ImageFit.Cover)
                  .margin({ right: 12 })
              } else {
                Column() {
                  SymbolGlyph($r('sys.symbol.music'))
                    .fontSize(20)
                    .fontColor(['#999999'])
                }
                .width(44)
                .height(44)
                .borderRadius(6)
                .backgroundColor('#F2F3F5')
                .justifyContent(FlexAlign.Center)
                .margin({ right: 12 })
              }

              Column() {
                Text(song.title)
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(this.localSongMetaLabel(song))
                  .fontSize(12)
                  .fontColor('#888888')
                  .margin({ top: 3 })
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              if (this.isLocalCurrent(song)) {
                SymbolGlyph(this.localPlaying ? $r('sys.symbol.pause_circle_fill') : $r('sys.symbol.play_circle_fill'))
                  .fontSize(20)
                  .fontColor(['#31C27C'])
                  .width(36)
              } else {
                Row().width(36)
              }
            }
            .width('100%')
            .padding({ left: 16, right: 12, top: 10, bottom: 10 })
            .backgroundColor(this.isLocalCurrent(song) ? '#F0F8F4' : '#FFFFFF')
            .onClick(() => {
              this.openLocalSong(song);
            })
            .bindContextMenu(this.LocalSongMenu(song), ResponseType.LongPress)
          }
        }, (song: LocalSong) =>
          `${song.key}_${song.coverUrl}_${song.title}_${song.singer}_${song.album}`)
      }
      .layoutWeight(1)
      .width('100%')
      .divider({ strokeWidth: 0.5, color: '#E5E5E5', startMargin: 16, endMargin: 16 })
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      .onScrollIndex((start: number, end: number) => {
        this.localVisibleStart = start;
        this.localVisibleEnd = end;
        this.scheduleLocalCoverLoad();
      })
      .onAreaChange((oldValue: Area, newValue: Area) => {
        this.localListHeight = Number(newValue.height);
      })
    }
  }

  @Builder
  LocalProgressRow() {
    Row() {
      Text(formatTime(this.localPositionMs))
        .fontSize(11)
        .fontColor('#999999')
        .width(44)
      Slider({
        value: this.localPositionMs,
        min: 0,
        max: this.localDurationMs > 0 ? this.localDurationMs : 1,
        style: SliderStyle.OutSet
      })
        .layoutWeight(1)
        .onChange((value: number, mode: SliderChangeMode) => {
          this.onLocalSeekChange(value, mode);
        })
      Text(formatTime(this.localDurationMs))
        .fontSize(11)
        .fontColor('#999999')
        .width(44)
        .textAlign(TextAlign.End)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 4, bottom: 2 })
  }

  @Builder
  LocalRefreshButton(size: number) {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.arrow_clockwise'))
        .fontSize(18)
        .fontColor([this.localLoading ? '#999999' : '#0A59F7'])
    }
    .width(size)
    .height(size)
    .backgroundColor('#EDF4FF')
    .accessibilityText(this.localLoading ? '正在扫描本地音乐' : '刷新本地音乐')
    .onClick(() => {
      if (!this.localLoading) {
        this.scanLocalSongs();
      }
    })
  }

  /** 本地播放按钮；横屏时改为右侧竖向排列。 */
  @Builder
  LocalButtons(vertical: boolean) {
    if (vertical) {
      Column({ space: 10 }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.localLoopIcon())
            .fontSize(20)
            .fontColor([this.localLoopMode === LoopMode.SEQUENCE ? '#4A4A4A' : '#31C27C'])
        }
        .width(42)
        .height(42)
        .backgroundColor('#EDF4FF')
        .accessibilityText(this.localLoopLabel())
        .onClick(() => {
          PlaybackManager.getInstance().cycleLoopMode();
        })
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.backward_end_fill'))
            .fontSize(20)
            .fontColor(['#333333'])
        }
        .width(42)
        .height(42)
        .backgroundColor('#F2F4F7')
        .accessibilityText('上一首')
        .onClick(() => {
          PlaybackManager.getInstance().playPrevious();
        })
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.localPlaying ? $r('sys.symbol.pause') : $r('sys.symbol.play_fill'))
            .fontSize(28)
            .fontColor([Color.White])
        }
        .width(54)
        .height(54)
        .backgroundColor('#31C27C')
        .accessibilityText(this.localPlaying ? '暂停' : '播放')
        .onClick(() => {
          PlaybackManager.getInstance().togglePlayPause();
        })
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.forward_end_fill'))
            .fontSize(20)
            .fontColor(['#333333'])
        }
        .width(42)
        .height(42)
        .backgroundColor('#F2F4F7')
        .accessibilityText('下一首')
        .onClick(() => {
          PlaybackManager.getInstance().playNext();
        })
      }
      .width('100%')
    } else {
      Row() {
        this.LocalRefreshButton(40)
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.localLoopIcon())
            .fontSize(20)
            .fontColor([this.localLoopMode === LoopMode.SEQUENCE ? '#4A4A4A' : '#31C27C'])
        }
        .width(40)
        .height(40)
        .backgroundColor('#EDF4FF')
        .accessibilityText(this.localLoopLabel())
        .onClick(() => {
          PlaybackManager.getInstance().cycleLoopMode();
        })
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.backward_end_fill'))
            .fontSize(20)
            .fontColor(['#333333'])
        }
        .width(40)
        .height(40)
        .backgroundColor('#F2F4F7')
        .accessibilityText('上一首')
        .onClick(() => {
          PlaybackManager.getInstance().playPrevious();
        })
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.localPlaying ? $r('sys.symbol.pause') : $r('sys.symbol.play_fill'))
            .fontSize(28)
            .fontColor([Color.White])
        }
        .width(52)
        .height(52)
        .backgroundColor('#31C27C')
        .accessibilityText(this.localPlaying ? '暂停' : '播放')
        .onClick(() => {
          PlaybackManager.getInstance().togglePlayPause();
        })
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.forward_end_fill'))
            .fontSize(20)
            .fontColor(['#333333'])
        }
        .width(40)
        .height(40)
        .backgroundColor('#F2F4F7')
        .accessibilityText('下一首')
        .onClick(() => {
          PlaybackManager.getInstance().playNext();
        })
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceAround)
      .margin({ top: 6 })
    }
  }

  /** 横屏右侧控制栏：刷新、歌曲统计与播放按钮统一竖排。 */
  @Builder
  LocalLandscapeRail() {
    Column({ space: 10 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.arrow_clockwise'))
          .fontSize(20)
          .fontColor([this.localLoading ? '#999999' : '#0A59F7'])
      }
      .width(42)
      .height(42)
      .backgroundColor('#EDF4FF')
      .accessibilityText(this.localLoading ? '正在扫描本地音乐' : '刷新本地音乐')
      .onClick(() => {
        if (!this.localLoading) {
          this.scanLocalSongs();
        }
      })

      Text(this.localCountLabel())
        .fontSize(11)
        .fontColor('#888888')
        .maxLines(1)
        .textAlign(TextAlign.Center)

      if (this.localCurrentKey.length > 0) {
        this.LocalButtons(true)
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  /** 竖屏底部工具栏：刷新、歌曲统计与播放控制统一放在栏内。 */
  @Builder
  LocalControlBar() {
    Column() {
      Row() {
        Text(this.localCountLabel())
          .fontSize(12)
          .fontColor('#888888')
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 0, bottom: 2 })

      if (this.localCurrentKey.length > 0) {
        this.LocalProgressRow()
        this.LocalButtons(false)
      } else {
        // 未选中歌曲时只显示刷新按钮，保证工具栏始终可刷新。
        Row() {
          this.LocalRefreshButton(40)
          Blank()
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 4 })
      }
    }
    .width('100%')
    .padding({ left: 0, right: 0, top: 8, bottom: 10 })
    .backgroundColor(Color.White)
    .border({ width: { top: 0.5 }, color: '#E5E5E5' })
  }

  /** 本地页顶部过滤栏：数量统计与过滤入口。 */
  @Builder
  LocalFilterBar() {
    Row() {
      Text(this.localCountLabel())
        .fontSize(12)
        .fontColor('#888888')
        .layoutWeight(1)
      Button(this.localFilterActive() ? '已过滤' : '过滤', { type: ButtonType.Capsule })
        .height(30)
        .fontSize(13)
        .padding({ left: 12, right: 12 })
        .backgroundColor(this.localFilterActive() ? '#E3EFFF' : '#F2F4F7')
        .fontColor(this.localFilterActive() ? '#0A59F7' : '#4A4A4A')
        .accessibilityText('过滤本地歌曲')
        .onClick(() => {
          this.openLocalFilter();
        })
    }
    .width('100%')
    .padding({ left: 16, right: 12, top: 6, bottom: 6 })
    .backgroundColor(Color.White)
    .border({ width: { bottom: 0.5 }, color: '#E5E5E5' })
  }

  /** 横屏时置于列表上方右侧的过滤入口，不占用右侧工具栏空间。 */
  @Builder
  LocalListFilterHeader() {
    Row() {
      Blank()
      Button(this.localFilterActive() ? '已过滤' : '过滤', { type: ButtonType.Capsule })
        .height(30)
        .fontSize(13)
        .padding({ left: 12, right: 12 })
        .backgroundColor(this.localFilterActive() ? '#E3EFFF' : '#F2F4F7')
        .fontColor(this.localFilterActive() ? '#0A59F7' : '#4A4A4A')
        .accessibilityText('过滤本地歌曲')
        .onClick(() => {
          this.openLocalFilter();
        })
    }
    .width('100%')
    .padding({ left: 16, right: 12, top: 6, bottom: 6 })
    .backgroundColor(Color.White)
    .border({ width: { bottom: 0.5 }, color: '#E5E5E5' })
  }

  /** 浮动过滤窗：输入歌名/歌手后应用，或一键重置。 */
  @Builder
  LocalFilterPanel() {
    Column() {
      Text('过滤本地歌曲')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor('#333333')
        .width('100%')

      TextInput({ text: this.localFilterDraftTitle, placeholder: '输入歌曲名称' })
        .height(40)
        .fontSize(14)
        .margin({ top: 12 })
        .onChange((value: string) => {
          this.localFilterDraftTitle = value;
        })

      TextInput({ text: this.localFilterDraftSinger, placeholder: '输入歌手名称' })
        .height(40)
        .fontSize(14)
        .margin({ top: 10 })
        .onChange((value: string) => {
          this.localFilterDraftSinger = value;
        })

      Row({ space: 10 }) {
        Button('重置')
          .layoutWeight(1)
          .height(38)
          .fontSize(14)
          .backgroundColor('#F2F4F7')
          .fontColor('#4A4A4A')
          .onClick(() => {
            this.resetLocalFilter();
          })
        Button('应用过滤')
          .layoutWeight(1)
          .height(38)
          .fontSize(14)
          .backgroundColor('#0A59F7')
          .fontColor(Color.White)
          .onClick(() => {
            this.applyLocalFilter();
          })
      }
      .width('100%')
      .margin({ top: 14 })
    }
    .width('90%')
    .padding(16)
    .backgroundColor(Color.White)
    .borderRadius(12)
    .shadow({ radius: 16, color: '#33000000', offsetY: 4 })
  }

  /** 本地条目长按菜单。 */
  @Builder
  LocalSongMenu(song: LocalSong) {
    Menu() {
      MenuItem({ content: '重命名' })
        .onClick(() => {
          this.openLocalRename(song);
        })
      MenuItem({ content: '修改标签' })
        .onClick(() => {
          this.openLocalTag(song);
        })
      MenuItem({ content: '定位到文件管理器' })
        .onClick(() => {
          this.openLocalInFileManager(song);
        })
    }
  }

  @Builder
  LocalRenameDialog() {
    Column() {
      Text('重命名文件')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor('#333333')
        .width('100%')
      TextInput({ text: this.localRenameDraft, placeholder: '请输入新的文件名' })
        .height(42)
        .fontSize(14)
        .margin({ top: 14 })
        .onChange((value: string) => {
          this.localRenameDraft = value;
        })
      Text('扩展名保持不变')
        .fontSize(12)
        .fontColor('#999999')
        .width('100%')
        .margin({ top: 8 })
      Row({ space: 10 }) {
        Button('取消')
          .layoutWeight(1)
          .height(38)
          .fontSize(14)
          .backgroundColor('#F2F4F7')
          .fontColor('#4A4A4A')
          .onClick(() => {
            this.showLocalRename = false;
            this.localRenameTarget = null;
          })
        Button('确定')
          .layoutWeight(1)
          .height(38)
          .fontSize(14)
          .backgroundColor('#0A59F7')
          .fontColor(Color.White)
          .onClick(() => {
            this.confirmLocalRename();
          })
      }
      .width('100%')
      .margin({ top: 16 })
    }
    .width('86%')
    .padding(18)
    .backgroundColor(Color.White)
    .borderRadius(12)
    .shadow({ radius: 20, color: '#40000000', offsetY: 6 })
  }

  @Builder
  LocalTagDialog() {
    Column() {
      Text('修改标签')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor('#333333')
        .width('100%')

      Scroll() {
        Column() {
          TextInput({ text: this.localTagTitleDraft, placeholder: '歌曲名称（TIT2）' })
            .height(40)
            .fontSize(14)
            .margin({ top: 12 })
            .onChange((value: string) => {
              this.localTagTitleDraft = value;
            })
          TextInput({ text: this.localTagSingerDraft, placeholder: '歌手（TPE1）' })
            .height(40)
            .fontSize(14)
            .margin({ top: 10 })
            .onChange((value: string) => {
              this.localTagSingerDraft = value;
            })
          TextInput({ text: this.localTagAlbumDraft, placeholder: '专辑（TALB）' })
            .height(40)
            .fontSize(14)
            .margin({ top: 10 })
            .onChange((value: string) => {
              this.localTagAlbumDraft = value;
            })
          TextInput({ text: this.localTagAlbumArtistDraft, placeholder: '专辑艺术家（TPE2）' })
            .height(40)
            .fontSize(14)
            .margin({ top: 10 })
            .onChange((value: string) => {
              this.localTagAlbumArtistDraft = value;
            })
          Row({ space: 10 }) {
            TextInput({ text: this.localTagTrackDraft, placeholder: '音轨号（TRCK）' })
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .onChange((value: string) => {
                this.localTagTrackDraft = value;
              })
            TextInput({ text: this.localTagYearDraft, placeholder: '年份（TYER）' })
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .onChange((value: string) => {
                this.localTagYearDraft = value;
              })
          }
          .width('100%')
          .margin({ top: 10 })
          TextInput({ text: this.localTagGenreDraft, placeholder: '流派（TCON）' })
            .height(40)
            .fontSize(14)
            .margin({ top: 10, bottom: 4 })
            .onChange((value: string) => {
              this.localTagGenreDraft = value;
            })
        }
        .width('100%')
      }
      .constraintSize({ maxHeight: 300 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)

      Text('支持 MP3（ID3v2）/ FLAC，其余帧与封面会保留')
        .fontSize(12)
        .fontColor('#999999')
        .width('100%')
        .margin({ top: 8 })
      Row({ space: 10 }) {
        Button('取消')
          .layoutWeight(1)
          .height(38)
          .fontSize(14)
          .backgroundColor('#F2F4F7')
          .fontColor('#4A4A4A')
          .onClick(() => {
            this.showLocalTag = false;
            this.localTagTarget = null;
          })
        Button('保存')
          .layoutWeight(1)
          .height(38)
          .fontSize(14)
          .backgroundColor('#0A59F7')
          .fontColor(Color.White)
          .onClick(() => {
            this.confirmLocalTag();
          })
      }
      .width('100%')
      .margin({ top: 12 })
    }
    .width('86%')
    .padding(18)
    .backgroundColor(Color.White)
    .borderRadius(12)
    .shadow({ radius: 20, color: '#40000000', offsetY: 6 })
  }

  @Builder
  LocalTab() {
    Stack({ alignContent: Alignment.Top }) {
      Column() {
        if (!this.isLandscape) {
          this.LocalFilterBar()
        }

        // 列表始终位于相同的组件位置，旋转时不被销毁重建，
        // 从而保留旋转前的滚动位置，避免从列表顶部重新滚动。
        Row() {
          Column() {
            if (this.isLandscape) {
              this.LocalListFilterHeader()
            }
            this.LocalBody()
          }
          .layoutWeight(1)
          .height('100%')

          if (this.isLandscape) {
            // 横屏：刷新、歌曲统计与播放控制统一竖排在右侧。
            Column() {
              this.LocalLandscapeRail()
            }
            .width(74)
            .height('100%')
            .backgroundColor(Color.White)
            .border({ width: { left: 0.5 }, color: '#E5E5E5' })
          }
        }
        .width('100%')
        .layoutWeight(1)

        if (this.isLandscape) {
          if (this.localCurrentKey.length > 0) {
            Column() {
              this.LocalProgressRow()
            }
            .width('100%')
            .backgroundColor(Color.White)
            .border({ width: { top: 0.5 }, color: '#E5E5E5' })
          }
        } else {
          this.LocalControlBar()
        }
      }
      .width('100%')
      .height('100%')

      if (this.showLocalFilter) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('#40000000')
          .onClick(() => {
            this.showLocalFilter = false;
          })

        this.LocalFilterPanel()
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  SourceConfigSection() {
    Column() {
      Text('数据源配置')
        .fontSize(14)
        .fontColor('#666666')
        .margin({ bottom: 8 })
        .width('100%')
      Text(this.sourceConfigured ? `已配置：${this.sourceName}` : '未配置（仅本地功能可用）')
        .fontSize(13)
        .fontColor(this.sourceConfigured ? '#2E7D32' : '#E65100')
        .width('100%')
      Text('数据源为 JavaScript 脚本，由 JS 引擎执行提供首页 HTML、搜索、试听、封面、歌词与下载数据；未提供首页能力的脚本不会显示首页 Tab。')
        .fontSize(12)
        .fontColor('#999999')
        .margin({ top: 6 })
        .width('100%')
      Row({ space: 8 }) {
        Button('编辑配置')
          .layoutWeight(1)
          .height(36)
          .fontSize(13)
          .onClick(() => {
            this.openSourceEditor();
          })
        Button('导入文件')
          .layoutWeight(1)
          .height(36)
          .fontSize(13)
          .backgroundColor('#F2F4F7')
          .fontColor('#333333')
          .onClick(() => {
            this.importSourceFile();
          })
        Button('清除配置')
          .layoutWeight(1)
          .height(36)
          .fontSize(13)
          .backgroundColor('#FDECEA')
          .fontColor('#C62828')
          .enabled(this.sourceConfigured || this.sourceDraft.length > 0)
          .onClick(() => {
            this.confirmClearSourceScript();
          })
      }
      .width('100%')
      .margin({ top: 10 })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 16, bottom: 8 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  SourceEditorDialog() {
    Column() {
      Text('数据源脚本配置')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor('#333333')
        .width('100%')
      if (this.sourceError.length > 0) {
        Text(this.sourceError)
          .fontSize(12)
          .fontColor('#C62828')
          .width('100%')
          .margin({ top: 6 })
      }
      TextArea({ text: this.sourceDraft, placeholder: '粘贴或导入数据源 JavaScript 脚本（defineSource({...})）' })
        .width('100%')
        .height(320)
        .fontSize(11)
        .margin({ top: 10 })
        .onChange((value: string) => {
          this.sourceDraft = value;
          this.sourceError = '';
        })
      Text('格式说明见项目 docs/source-script.md；请通过“导入文件”选择 JavaScript 配置或直接粘贴脚本内容。')
        .fontSize(11)
        .fontColor('#999999')
        .width('100%')
        .margin({ top: 8 })
      Row({ space: 10 }) {
        Button('取消')
          .layoutWeight(1)
          .height(38)
          .fontSize(14)
          .backgroundColor('#F2F4F7')
          .fontColor('#4A4A4A')
          .onClick(() => {
            this.showSourceEditor = false;
            this.sourceError = '';
          })
        Button('应用配置')
          .layoutWeight(1)
          .height(38)
          .fontSize(14)
          .backgroundColor('#0A59F7')
          .fontColor(Color.White)
          .onClick(() => {
            this.applySourceScript();
          })
      }
      .width('100%')
      .margin({ top: 10 })
    }
    .width('92%')
    .padding(16)
    .backgroundColor(Color.White)
    .borderRadius(12)
    .shadow({ radius: 20, color: '#40000000', offsetY: 6 })
  }

  @Builder
  MyTab() {
    Scroll() {
      Column() {
        this.SourceConfigSection()

        Divider().strokeWidth(0.5).color('#E5E5E5').margin({ left: 16, right: 16, top: 8 })

        Text('下载保存路径')
          .fontSize(14)
          .fontColor('#666666')
          .margin({ left: 16, top: 16, bottom: 8 })
          .width('100%')

        Text(formatDownloadPath(this.downloadPath))
          .fontSize(13)
          .fontColor('#333333')
          .margin({ left: 16, right: 16, bottom: 12 })
          .width('100%')

        Button('选择目录')
          .margin({ left: 16, right: 16, top: 4 })
          .width('90%')
          .onClick(() => {
            this.pickDownloadDirectory();
          })

        Text('默认下载 mp3；若所选类型无可用音源，将自动下载另一种可用类型。')
          .fontSize(12)
          .fontColor('#999999')
          .margin({ left: 16, right: 16, top: 8 })
          .width('100%')

        Text('说明：在搜索页输入歌曲名搜索，点击列表中的条目即可展开试听面板，选择下载或试听。若下载需要登录夸克网盘，会自动弹出夸克扫码登录窗口，登录成功后继续下载。默认路径为应用沙箱下载目录。')
          .fontSize(13)
          .fontColor('#888888')
          .margin({ left: 16, right: 16, top: 20 })
          .width('100%')

        Text(this.sourceConfigured ? `当前数据源：${this.sourceName}` : '当前数据源：未配置')
          .fontSize(12)
          .fontColor('#999999')
          .margin({ left: 16, right: 16, top: 12 })
          .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ bottom: 24 })
    }
    .width('100%')
    .height('100%')
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .scrollBar(BarState.Off)
  }

  build() {
    Stack() {
      Stack() {
        Tabs({ barPosition: BarPosition.End, index: this.currentIndex }) {
          if (this.sourceHasHome) {
            TabContent() {
              this.HomeTab()
            }
            .tabBar(this.TabBarItem('home', '首页'))
          }

          if (this.sourceConfigured) {
            TabContent() {
              this.SearchTab()
            }
            .tabBar(this.TabBarItem('search', '搜索'))

            TabContent() {
              this.DownloadTab()
            }
            .tabBar(this.TabBarItem('download', '下载'))
          }

          TabContent() {
            this.LocalTab()
          }
          .tabBar(this.TabBarItem('local', '本地'))

          TabContent() {
            this.MyTab()
          }
          .tabBar(this.TabBarItem('my', '我的'))
        }
        .onChange((index: number) => {
          this.currentIndex = index;
          this.currentTabKey = this.tabKeyAtIndex(index);
          if (index !== this.localTabIndex()) {
            this.cancelLocalCoverLoad();
          }
          if (index === this.homeTabIndex() && this.homeHtml.length === 0 && !this.homeLoading) {
            this.loadHomeData();
          }
          if (index === this.localTabIndex()) {
            this.localCoverMissKeys.clear();
            this.scanLocalSongs();
            this.scheduleLocalCoverLoad();
          }
        })
        .edgeEffect(EdgeEffect.Spring)
        .width('100%')
        .height('100%')
      }
      .width('100%')
      .height('100%')
      .padding({
        left: this.safeLeft,
        right: this.safeRight,
        top: this.safeTop,
        bottom: this.safeBottom
      })
      .backgroundColor('#F5F7FA')

      if (this.showQuarkLogin) {
        QuarkLoginDialog({
          onCancel: () => {
            this.onQuarkLoginCancel();
          },
          onSuccess: (cookie: string) => {
            this.onQuarkLoginSuccess(cookie);
          }
        })
      }

      if (this.showLocalRename) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('#66000000')
          .onClick(() => {
            this.showLocalRename = false;
            this.localRenameTarget = null;
          })
        this.LocalRenameDialog()
      }

      if (this.showLocalTag) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('#66000000')
          .onClick(() => {
            this.showLocalTag = false;
            this.localTagTarget = null;
          })
        this.LocalTagDialog()
      }

      if (this.showSourceEditor) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('#66000000')
          .onClick(() => {
            this.showSourceEditor = false;
            this.sourceError = '';
          })
        this.SourceEditorDialog()
      }

      Web({ src: $rawfile('source_runner.html'), controller: this.runnerController })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .fileAccess(false)
        .geolocationAccess(false)
        .width(1)
        .height(1)
        .opacity(0.01)
        .hitTestBehavior(HitTestMode.None)
        .javaScriptProxy({
          object: this.sourceRunner.bridge,
          name: 'sourceBridge',
          methodList: ['httpRequest', 'onResult', 'md5'],
          controller: this.runnerController
        })
        .onPageEnd(() => {
          this.onRunnerPageEnd();
        })
    }
    .width('100%')
    .height('100%')
  }
}
