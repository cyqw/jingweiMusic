import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { rpc } from '@kit.IPCKit';
import { PlaybackManager } from '../utils/PlaybackManager';
import { SafeAreaUtil } from '../utils/SafeAreaUtil';
import { CarModeUtil } from '../utils/CarModeUtil';
import { CardStateService } from '../utils/CardStateService';
import { LaunchTarget } from '../utils/LaunchTarget';
import { SourceManager } from '../utils/SourceManager';
import { DeviceSharing } from '../utils/DeviceSharing';

/** call 事件返回值（内容无实际意义，仅满足 rpc 协议）。 */
class CardCallResult implements rpc.Parcelable {
  marshalling(messageSequence: rpc.MessageSequence): boolean {
    messageSequence.writeInt(0);
    return true;
  }

  unmarshalling(messageSequence: rpc.MessageSequence): boolean {
    return true;
  }
}

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(0x0000, 'Jingwei', 'Ability onCreate reason=%{public}d', launchParam.launchReason);
    // 加载用户在“我的”页保存的数据源配置。
    SourceManager.init(this.context).catch((e: Error) => {
      hilog.warn(0x0000, 'Jingwei', 'init source manager failed: %{public}s', e.message);
    });
    // 提前注入上下文并准备媒体会话，保证后台播放与锁屏控制可用。
    PlaybackManager.getInstance().init(this.context);
    // 桌面卡片插件的播放控制与状态同步。
    CardStateService.getInstance().init(this.context);
    // 上次进程被强杀或重新部署后，卡片可能残留“播放中”，新进程启动时先按暂停处理。
    CardStateService.getInstance().resetStalePlaying();
    this.registerCardActions();
    DeviceSharing.getInstance().init(this.context);
    this.handleShareOrLaunch(want, launchParam);
  }

  /** 优先识别碰一碰/系统分享发来的歌曲包，避免被误判为普通音频打开。 */
  private handleShareOrLaunch(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    const sharing: DeviceSharing = DeviceSharing.getInstance();
    sharing.init(this.context);
    if (sharing.isSharePackageWant(want, launchParam)) {
      hilog.info(0x0000, 'Jingwei', 'launch target: knock song package');
      sharing.handleSharePackageWant(this.context, want, launchParam).then((handled: boolean) => {
        if (!handled) {
          this.handleLaunchTarget(want);
        }
      }).catch((e: Error) => {
        hilog.warn(0x0000, 'Jingwei', 'handle knock song package failed: %{public}s', e.message);
      });
      return;
    }
    this.handleLaunchTarget(want);
  }

  /** 解析外部拉起参数：音频文件 URI（打开方式）或卡片跳转目标（如打开本地 Tab）。 */
  private handleLaunchTarget(want: Want): void {
    let audioUri: string = want.uri ? want.uri : '';
    const params = want.parameters;
    if (audioUri.length === 0 && params) {
      const rawUri = params['uri'];
      if (typeof rawUri === 'string') {
        audioUri = rawUri;
      }
    }
    if (audioUri.length > 0 && !audioUri.startsWith('http://') && !audioUri.startsWith('https://')) {
      LaunchTarget.requestOpenAudio(audioUri);
      // 应用已在前台时通过事件立即通知页面；冷启动时由 Index 在显示时消费。
      this.context.eventHub.emit('openAudioFile', audioUri);
      hilog.info(0x0000, 'Jingwei', 'launch target: open audio uri=%{public}s', audioUri);
      return;
    }
    if (!params) {
      return;
    }
    const raw = params['target'];
    if (raw === 'local') {
      LaunchTarget.requestLocalTab();
      hilog.info(0x0000, 'Jingwei', 'launch target: local tab');
    }
  }

  /**
   * 卡片上的上一曲/播放暂停/下一曲通过 call 事件进入这里。
   * postCardAction 的 params.method 是系统要调用的 callee 方法名，需逐个注册。
   */
  private registerCardActions(): void {
    this.bindCardAction('playPrevious');
    this.bindCardAction('playNext');
    this.bindCardAction('togglePlayPause');
  }

  private bindCardAction(command: string): void {
    try {
      this.callee.on(command, (data: rpc.MessageSequence) => {
        hilog.info(0x0000, 'Jingwei', 'card action: %{public}s', command);
        CardStateService.getInstance().prepareForCardAction()
          .then(() => PlaybackManager.getInstance().handleCarPlayIntent(command))
          .catch((e: Error) => {
            hilog.warn(0x0000, 'Jingwei', 'card action failed: %{public}s', e.message);
          });
        return new CardCallResult();
      });
    } catch (e) {
      hilog.warn(0x0000, 'Jingwei', 'register card action %{public}s failed: %{public}s',
        command, e instanceof Error ? e.message : JSON.stringify(e));
    }
  }

  /**
   * 流转/接续到车机时系统会调用该回调，同意后应用窗口会迁移到车机屏幕，
   * 车机侧才能拿到横屏窗口，而不是继续镜像手机竖屏。
   */
  onContinue(wantParam: Record<string, Object>): AbilityConstant.OnContinueResult {
    hilog.info(0x0000, 'Jingwei', '%{public}s', 'Ability onContinue');
    return AbilityConstant.OnContinueResult.AGREE;
  }

  onDestroy(): void {
    hilog.info(0x0000, 'Jingwei', '%{public}s', 'Ability onDestroy');
    DeviceSharing.getInstance().onBackground();
    // 进程退出后播放会停止，及时把卡片按钮恢复为“播放”。
    CardStateService.getInstance().markPlaybackStopped();
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(0x0000, 'Jingwei', '%{public}s', 'Ability onWindowStageCreate');
    // 读取并监听屏幕挖孔安全区，供所有页面统一避让。
    SafeAreaUtil.init();
    // 横屏时由主窗口统一隐藏系统状态栏与导航栏。
    windowStage.getMainWindow().then((win: window.Window) => {
      // 识别流转/投屏到车机的场景，并主动请求横屏。
      CarModeUtil.init(this.context);
      SafeAreaUtil.bindWindow(win);
      CarModeUtil.bindWindow(win);
      // 车机屏幕固定为横屏：明确请求横屏，避免流转到车机后仍按手机竖屏窗口显示。
      if (deviceInfo.deviceType === 'car') {
        win.setPreferredOrientation(window.Orientation.LANDSCAPE).catch((e: Error) => {
          hilog.warn(0x0000, 'Jingwei', 'set car landscape failed: %{public}s', e.message);
        });
      }
    }).catch((e: Error) => {
      hilog.warn(0x0000, 'Jingwei', 'bind main window failed: %{public}s', e.message);
    });
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(0x0000, 'Jingwei', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err) ?? '');
        return;
      }
      hilog.info(0x0000, 'Jingwei', 'Succeeded in loading the content.');
    });
  }

  onWindowStageDestroy(): void {
    hilog.info(0x0000, 'Jingwei', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(0x0000, 'Jingwei', 'Ability onNewWant reason=%{public}d', launchParam.launchReason);
    this.handleShareOrLaunch(want, launchParam);
    // 车机媒体卡片/封面点开可能走 onNewWant，补一次横屏确认。
    CarModeUtil.onForeground();
  }

  onForeground(): void {
    hilog.info(0x0000, 'Jingwei', '%{public}s', 'Ability onForeground');
    DeviceSharing.getInstance().init(this.context);
    DeviceSharing.getInstance().onForeground();
    // 车机从媒体卡片/封面拉起时补发横屏请求，避免回到竖屏黑边窗口。
    CarModeUtil.onForeground();
  }

  onBackground(): void {
    DeviceSharing.getInstance().onBackground();
    // 本地音源使用长时任务，进入后台时继续保持播放。
    hilog.info(0x0000, 'Jingwei', '%{public}s', 'Ability onBackground');
  }
}
