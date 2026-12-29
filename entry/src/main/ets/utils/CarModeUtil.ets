import { smartMobilityCommon } from '@kit.CarKit';
import { display, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { SafeAreaUtil } from './SafeAreaUtil';
import { PlaybackManager } from './PlaybackManager';

/**
 * 车机模式识别：监听 HiCar / 超级桌面 / 车机流转状态。
 *
 * 流转到车机后，应用窗口可能仍沿用手机竖屏比例，仅靠窗口宽高无法判断；
 * 这里通过 Car Kit 的智慧出行状态确认已进入车机场景，并主动请求横屏。
 */
export class CarModeUtil {
  /** 是否处于车机显示场景（写入 AppStorage 供页面布局使用）。 */
  static readonly ACTIVE_KEY: string = 'carModeActive';
  /** 车机侧显示器 id，-1 表示未知。 */
  static readonly DISPLAY_KEY: string = 'carDisplayId';

  private static started: boolean = false;
  private static mainWindow: window.Window | null = null;
  private static context: common.UIAbilityContext | null = null;
  private static awareness: smartMobilityCommon.SmartMobilityAwareness | null = null;
  private static activeTypes: Map<number, boolean> = new Map<number, boolean>();
  private static active: boolean = false;
  private static landscapeRequested: boolean = false;
  private static lastOrientationRequestAt: number = 0;
  private static portraitRequestCount: number = 0;
  private static carDisplayId: number = -1;
  private static appDisplayId: number = -1;
  private static boundWindow: window.Window | null = null;
  private static lastRequestDisplayId: number = -1;

  static bindWindow(win: window.Window): void {
    CarModeUtil.mainWindow = win;
    CarModeUtil.refreshAppDisplay();
    if (CarModeUtil.boundWindow !== win) {
      // 流转/接续可能导致窗口被重建，需要给新窗口重新挂监听。
      CarModeUtil.boundWindow = win;
      try {
        // 流转/接续完成后窗口可能被重建为竖屏，这里在尺寸变化时重新确认横屏。
        win.on('windowSizeChange', () => {
          CarModeUtil.logWindow('windowSizeChange');
          if (CarModeUtil.active) {
            CarModeUtil.ensureLandscape(false);
          }
        });
      } catch (e) {
        CarModeUtil.logError('watch car window size failed', e);
      }
      try {
        // 应用窗口流转到车机屏幕时才会触发该事件，此时请求横屏才作用于车机屏幕。
        win.on('displayIdChange', (displayId: number) => {
          CarModeUtil.appDisplayId = displayId;
          // 窗口被移动到非默认屏幕也视为车机/外接屏场景。
          CarModeUtil.markExternalDisplay(displayId);
          CarModeUtil.detectExternalDisplay();
          CarModeUtil.logWindow('displayIdChange');
          if (CarModeUtil.active) {
            // 换了屏幕，重置节流并立即在新屏幕上请求横屏。
            CarModeUtil.portraitRequestCount = 0;
            CarModeUtil.lastOrientationRequestAt = 0;
            CarModeUtil.lastRequestDisplayId = -1;
            CarModeUtil.ensureLandscape(true);
          } else {
            CarModeUtil.syncLandscape();
          }
          SafeAreaUtil.refresh();
        });
      } catch (e) {
        CarModeUtil.logError('watch car window display failed', e);
      }
    }
    CarModeUtil.syncLandscape();
  }

  static init(context?: common.UIAbilityContext): void {
    if (context !== undefined) {
      CarModeUtil.context = context;
    }
    if (CarModeUtil.started) {
      CarModeUtil.refreshAppDisplay();
      CarModeUtil.syncLandscape();
      return;
    }
    CarModeUtil.started = true;
    CarModeUtil.refreshAppDisplay();
    // 外部显示器（车机投屏）场景：窗口不在手机默认屏幕上。
    CarModeUtil.detectExternalDisplay();
    try {
      // 车机导航等场景会新建/切换虚拟屏幕，屏幕变化时重新确认横屏。
      display.on('change', (displayId: number) => {
        if (CarModeUtil.active) {
          CarModeUtil.refreshAppDisplay();
          CarModeUtil.ensureLandscape(false);
        }
      });
    } catch (e) {
      CarModeUtil.logError('watch display for car failed', e);
    }
    try {
      const awareness = smartMobilityCommon.getSmartMobilityAwareness();
      CarModeUtil.awareness = awareness;
      const types: smartMobilityCommon.SmartMobilityType[] = [
        smartMobilityCommon.SmartMobilityType.HICAR,
        smartMobilityCommon.SmartMobilityType.SUPER_LAUNCHER,
        smartMobilityCommon.SmartMobilityType.CAR_HOP
      ];
      try {
        awareness.on('smartMobilityStatus', types,
          (info: smartMobilityCommon.SmartMobilityInfo): void => {
            CarModeUtil.updateInfo(info);
          });
      } catch (e) {
        CarModeUtil.logError('register smart mobility failed', e);
      }
      // 主动查询一次当前状态，避免注册前已经处于车机场景。
      for (let i = 0; i < types.length; i++) {
        try {
          CarModeUtil.updateInfo(awareness.getSmartMobilityStatus(types[i]));
        } catch (e) {
          // 未连接车机时查询可能抛错，忽略即可。
        }
      }
    } catch (e) {
      CarModeUtil.logError('init car mode failed', e);
    }
    CarModeUtil.syncLandscape();
  }

  private static updateInfo(info: smartMobilityCommon.SmartMobilityInfo): void {
    const running = info.status === smartMobilityCommon.SmartMobilityStatus.RUNNING;
    CarModeUtil.activeTypes.set(info.type as number, running);
    if (running) {
      // 车机侧显示器 id：不同版本字段名大小写不一致，逐个尝试。
      const raw = info.data['DISPLAY_ID'] ?? info.data['displayId'] ?? info.data['displayID'];
      // 未连接车机时该字段为空字符串，需排除，否则会被解析成屏幕 0。
      if (raw !== undefined && raw !== null && String(raw).length > 0) {
        const id = Number(raw);
        if (!Number.isNaN(id) && id >= 0) {
          CarModeUtil.carDisplayId = id;
        }
      }
    }
    let active = false;
    CarModeUtil.activeTypes.forEach((value: boolean) => {
      if (value) {
        active = true;
      }
    });
    CarModeUtil.refreshAppDisplay();
    const onCarDisplay = CarModeUtil.carDisplayId >= 0 && CarModeUtil.appDisplayId === CarModeUtil.carDisplayId;
    hilog.info(0x0000, 'Jingwei',
      'smart mobility type=%{public}d status=%{public}d carDisplay=%{public}d appDisplay=%{public}d data=%{public}s deviceType=%{public}s',
      info.type as number, info.status as number, CarModeUtil.carDisplayId, CarModeUtil.appDisplayId,
      JSON.stringify(info.data), deviceInfo.deviceType);
    const wasActive = CarModeUtil.active;
    CarModeUtil.active = active || onCarDisplay;
    AppStorage.setOrCreate(CarModeUtil.DISPLAY_KEY, CarModeUtil.carDisplayId);
    CarModeUtil.syncLandscape();
    // 手机连接车机后立即重新激活并发布会话，避免车机列表里选中应用时
    // 仍显示“当前没有播放内容”、播放/下一首按钮灰化。
    if (CarModeUtil.active && !wasActive) {
      PlaybackManager.getInstance().republishForCar();
    }
  }

  /** 应用当前所在屏幕 id：流转到车机后会变成车机屏幕 id。 */
  private static refreshAppDisplay(): void {
    try {
      const config = CarModeUtil.context?.config;
      if (config !== undefined && config.displayId !== undefined && config.displayId >= 0) {
        CarModeUtil.appDisplayId = config.displayId;
      }
    } catch (e) {
      CarModeUtil.logError('read ability display failed', e);
    }
    if (CarModeUtil.mainWindow !== null) {
      try {
        const windowDisplayId = CarModeUtil.mainWindow.getWindowProperties().displayId;
        if (windowDisplayId !== undefined && windowDisplayId >= 0) {
          CarModeUtil.appDisplayId = windowDisplayId;
        }
      } catch (e) {
        // 忽略，继续使用 context 的屏幕 id。
      }
    }
  }

  /** 投屏/流转时窗口可能位于非默认显示器，也按车机模式处理。 */
  private static detectExternalDisplay(): void {
    const win = CarModeUtil.mainWindow;
    if (win === null) {
      return;
    }
    try {
      const props = win.getWindowProperties();
      const displayId = props.displayId ?? -1;
      if (displayId <= 0) {
        // 0 是手机主屏；流转过程中默认屏幕 id 可能短暂变化，不能据此把手机屏当车机屏。
        CarModeUtil.clearExternalDisplay();
      } else {
        CarModeUtil.markExternalDisplay(displayId);
      }
    } catch (e) {
      CarModeUtil.logError('detect external display failed', e);
    }
  }

  /** 窗口回到手机屏幕时移除车机/外接屏标记。 */
  private static clearExternalDisplay(): void {
    if (!CarModeUtil.activeTypes.has(100)) {
      return;
    }
    CarModeUtil.activeTypes.delete(100);
    let active = false;
    CarModeUtil.activeTypes.forEach((value: boolean) => {
      if (value) {
        active = true;
      }
    });
    CarModeUtil.active = active;
    if (!active) {
      CarModeUtil.carDisplayId = -1;
      AppStorage.setOrCreate(CarModeUtil.DISPLAY_KEY, CarModeUtil.carDisplayId);
      if (CarModeUtil.landscapeRequested) {
        // 流转结束回到手机，恢复自动旋转，避免手机被锁在横屏。
        CarModeUtil.syncLandscape();
      }
    }
  }

  /** 窗口位于非默认屏幕时，登记为车机/外接屏场景。 */
  private static markExternalDisplay(displayId: number): void {
    if (displayId <= 0) {
      return;
    }
    let defaultId = -1;
    try {
      defaultId = display.getDefaultDisplaySync().id;
    } catch (e) {
      return;
    }
    if (displayId === defaultId) {
      return;
    }
    if (CarModeUtil.carDisplayId !== displayId) {
      hilog.info(0x0000, 'Jingwei', 'window on external display id=%{public}d default=%{public}d',
        displayId, defaultId);
    }
    CarModeUtil.activeTypes.set(100, true);
    CarModeUtil.active = true;
    CarModeUtil.carDisplayId = displayId;
    CarModeUtil.appDisplayId = displayId;
    AppStorage.setOrCreate(CarModeUtil.ACTIVE_KEY, true);
    AppStorage.setOrCreate(CarModeUtil.DISPLAY_KEY, CarModeUtil.carDisplayId);
  }

  /** 车机场景下请求横屏，退出后恢复自动旋转。 */
  private static syncLandscape(): void {
    const carActive = CarModeUtil.active;
    AppStorage.setOrCreate(CarModeUtil.ACTIVE_KEY, carActive);
    const win = CarModeUtil.mainWindow;
    if (win === null) {
      SafeAreaUtil.refresh();
      return;
    }
    CarModeUtil.logWindow('sync landscape');
    if (carActive) {
      CarModeUtil.refreshAppDisplay();
      CarModeUtil.landscapeRequested = true;
      // 车机导航场景下系统会反复改窗口方向，这里每次同步都强制重发横屏 + 全屏。
      CarModeUtil.portraitRequestCount = 0;
      CarModeUtil.lastOrientationRequestAt = 0;
      CarModeUtil.lastRequestDisplayId = -1;
      CarModeUtil.ensureLandscape(true);
    } else if (CarModeUtil.landscapeRequested) {
      CarModeUtil.landscapeRequested = false;
      CarModeUtil.portraitRequestCount = 0;
      win.setPreferredOrientation(window.Orientation.AUTO_ROTATION_RESTRICTED).catch((e: Error) => {
        hilog.warn(0x0000, 'Jingwei', 'restore auto rotation failed: %{public}s', e.message);
      });
    }
    // 让全局横竖屏状态立即刷新，页面无需等待窗口尺寸事件。
    SafeAreaUtil.refresh();
  }

  /**
   * 流转到车机后系统可能重新创建窗口并回到竖屏，
   * 这里在窗口仍为竖屏时补发横屏请求。
   * 车机场景下不限制重试次数，车机系统反复调整方向时应用应持续争取横屏。
   */
  private static ensureLandscape(force: boolean): void {
    const win = CarModeUtil.mainWindow;
    if (win === null) {
      return;
    }
    CarModeUtil.refreshAppDisplay();
    // 导航等场景下车机可能新建虚拟屏幕，屏幕 id 会变化，这里实时登记当前屏幕。
    CarModeUtil.detectExternalDisplay();
    if (!CarModeUtil.active) {
      return;
    }
    // 关键：窗口还在手机屏幕时请求横屏只会旋转手机，车机镜像仍是竖屏。
    // 必须等窗口真正落到车机屏幕（displayIdChange）后再请求。
    if (!CarModeUtil.onCarScreen()) {
      hilog.info(0x0000, 'Jingwei',
        'skip car landscape, window not on car display appDisplay=%{public}d carDisplay=%{public}d',
        CarModeUtil.appDisplayId, CarModeUtil.carDisplayId);
      return;
    }
    if (CarModeUtil.lastRequestDisplayId !== CarModeUtil.appDisplayId) {
      // 窗口刚换到车机屏幕，之前的方向请求作用在手机上，需要在车机上重新请求。
      force = true;
    }
    let portrait = false;
    try {
      const rect = win.getWindowProperties().windowRect;
      portrait = rect.width > 0 && rect.height > 0 && rect.width < rect.height;
    } catch (e) {
      return;
    }
    if (!portrait) {
      // 已经是横屏，重置计数，方便车机再次把窗口改回竖屏时重新补发请求。
      CarModeUtil.portraitRequestCount = 0;
      // 横屏时也确保全屏与系统栏隐藏，避免车机侧保留状态栏/导航栏导致黑边。
      CarModeUtil.applyCarFullScreen();
      return;
    }
    // 车机场景下不受 2 秒节流和 8 次重试上限限制，每次竖屏都立即重发。
    CarModeUtil.portraitRequestCount++;
    CarModeUtil.lastRequestDisplayId = CarModeUtil.appDisplayId;
    CarModeUtil.requestLandscape();
  }

  /** 已知车机屏幕 id 时，窗口必须真的位于车机屏幕才请求横屏。 */
  private static onCarScreen(): boolean {
    if (CarModeUtil.carDisplayId < 0) {
      // 未知车机屏幕 id 时无法判断，沿用旧逻辑。
      return true;
    }
    return CarModeUtil.appDisplayId === CarModeUtil.carDisplayId;
  }

  private static requestLandscape(): void {
    const win = CarModeUtil.mainWindow;
    if (win === null) {
      return;
    }
    CarModeUtil.lastOrientationRequestAt = Date.now();
    hilog.info(0x0000, 'Jingwei', 'request car landscape count=%{public}d',
      CarModeUtil.portraitRequestCount);
    CarModeUtil.applyCarFullScreen();
    win.setPreferredOrientation(window.Orientation.LANDSCAPE).catch((e: Error) => {
      hilog.warn(0x0000, 'Jingwei', 'request car landscape failed: %{public}s', e.message);
    });
    // 车机虚拟屏幕可能延迟生效且没有新的尺寸事件，这里主动补查。
    setTimeout(() => {
      if (CarModeUtil.active) {
        CarModeUtil.ensureLandscape(false);
      }
    }, 2200);
  }

  /** 车机场景下强制全屏并隐藏状态栏/导航栏，避免横屏时出现上下黑边。 */
  private static applyCarFullScreen(): void {
    const win = CarModeUtil.mainWindow;
    if (win === null) {
      return;
    }
    win.setWindowLayoutFullScreen(true).catch((e: Error) => {
      hilog.warn(0x0000, 'Jingwei', 'set car full screen failed: %{public}s', e.message);
    });
    SafeAreaUtil.applySystemBars();
  }

  /** 前台/新 Want 时补一次横屏确认（车机点封面拉起应用场景）。 */
  static onForeground(): void {
    CarModeUtil.refreshAppDisplay();
    CarModeUtil.detectExternalDisplay();
    CarModeUtil.logWindow('foreground');
    // syncLandscape 会在车机场景下重置计数并强制请求横屏；非车机场景则恢复自动旋转。
    CarModeUtil.syncLandscape();
    // 车机前台拉起时重新发布 AVSession 元数据/状态，避免“当前没有播放内容”。
    if (CarModeUtil.active) {
      PlaybackManager.getInstance().republishForCar();
    }
  }

  private static logWindow(scene: string): void {
    const win = CarModeUtil.mainWindow;
    if (win === null) {
      return;
    }
    try {
      const props = win.getWindowProperties();
      const rect = props.windowRect;
      let screen = '';
      try {
        const displayId = props.displayId ?? -1;
        if (displayId >= 0) {
          const disp = display.getDisplayByIdSync(displayId);
          screen = ` screen=${disp.width}x${disp.height} rot=${disp.rotation}`;
        }
      } catch (e) {
        // 忽略屏幕信息读取失败。
      }
      hilog.info(0x0000, 'Jingwei',
        'car mode %{public}s active=%{public}s rect=%{public}dx%{public}d display=%{public}d appDisplay=%{public}d carDisplay=%{public}d%{public}s',
        scene, CarModeUtil.active ? 'true' : 'false', rect.width, rect.height,
        props.displayId ?? -1, CarModeUtil.appDisplayId, CarModeUtil.carDisplayId, screen);
    } catch (e) {
      // 忽略日志读取失败。
    }
  }

  private static logError(message: string, e: Object): void {
    const detail = e instanceof Error ? e.message : JSON.stringify(e);
    hilog.warn(0x0000, 'Jingwei', '%{public}s: %{public}s', message, detail);
  }
}
