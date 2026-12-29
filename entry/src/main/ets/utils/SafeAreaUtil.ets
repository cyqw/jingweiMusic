import { display, window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';

/** 屏幕挖孔区域的避让尺寸，单位 vp。 */
export class SafeAreaInsets {
  left: number = 0;
  right: number = 0;
  top: number = 0;
  bottom: number = 0;
}

/**
 * 全局挖孔屏安全区管理：读取当前屏幕的挖孔区域并写入 AppStorage，
 * 页面通过 @StorageProp 读取后统一内缩，避免内容被摄像头挖孔遮挡。
 */
export class SafeAreaUtil {
  static readonly LEFT_KEY: string = 'safeAreaLeftVp';
  static readonly RIGHT_KEY: string = 'safeAreaRightVp';
  static readonly TOP_KEY: string = 'safeAreaTopVp';
  static readonly BOTTOM_KEY: string = 'safeAreaBottomVp';
  static readonly SCREEN_WIDTH_KEY: string = 'screenWidthVp';
  static readonly SCREEN_HEIGHT_KEY: string = 'screenHeightVp';
  /** 是否横屏布局。以窗口实际宽高为准，车机投屏/流转时也能正确判断。 */
  static readonly LANDSCAPE_KEY: string = 'isLandscapeVp';

  private static initialized: boolean = false;
  private static mainWindow: window.Window | null = null;
  private static displayId: number = -1;
  private static boundWindow: window.Window | null = null;
  private static sizeTimer: number = -1;
  private static landscape: boolean = false;

  /** 绑定主窗口，横屏隐藏系统状态栏与导航栏，竖屏恢复。 */
  static bindWindow(win: window.Window): void {
    SafeAreaUtil.mainWindow = win;
    try {
      const props = win.getWindowProperties();
      if (props.displayId !== undefined && props.displayId >= 0) {
        SafeAreaUtil.displayId = props.displayId;
      }
    } catch (e) {
      hilog.warn(0x0000, 'Jingwei', 'read window display failed: %{public}s',
        e instanceof Error ? e.message : JSON.stringify(e));
    }
    // 监听窗口尺寸变化：设备旋转、流转到车机/大屏时都会触发，
    // 布局方向必须以窗口实际宽高为准，不能只依赖 mediaquery。
    if (SafeAreaUtil.boundWindow !== win) {
      // 流转/接续后窗口可能被重建，监听需要重新绑定到新窗口。
      SafeAreaUtil.boundWindow = win;
      try {
        win.on('windowSizeChange', (size: window.Size) => {
          SafeAreaUtil.setLandscape(SafeAreaUtil.computeLandscape());
          SafeAreaUtil.applySystemBars();
          if (SafeAreaUtil.sizeTimer !== -1) {
            clearTimeout(SafeAreaUtil.sizeTimer);
          }
          SafeAreaUtil.sizeTimer = setTimeout(() => {
            SafeAreaUtil.sizeTimer = -1;
            SafeAreaUtil.refresh();
          }, 150);
        });
      } catch (e) {
        hilog.warn(0x0000, 'Jingwei', 'watch window size failed: %{public}s',
          e instanceof Error ? e.message : JSON.stringify(e));
      }
    }
    SafeAreaUtil.refresh();
  }

  static init(): void {
    SafeAreaUtil.refresh();
    if (SafeAreaUtil.initialized) {
      return;
    }
    SafeAreaUtil.initialized = true;
    try {
      display.on('change', () => {
        // 先按新方向切换系统栏，再等待窗口区域更新后补算挖孔安全区。
        SafeAreaUtil.setLandscape(SafeAreaUtil.computeLandscape());
        SafeAreaUtil.applySystemBars();
        setTimeout(() => {
          SafeAreaUtil.refresh();
        }, 300);
      });
    } catch (e) {
      hilog.warn(0x0000, 'Jingwei', 'watch display change failed: %{public}s',
        e instanceof Error ? e.message : JSON.stringify(e));
    }
  }

  /** 当前屏幕（优先使用窗口所在屏幕，车机流转时也适用）。 */
  private static currentDisplay(): display.Display | null {
    try {
      if (SafeAreaUtil.displayId >= 0) {
        return display.getDisplayByIdSync(SafeAreaUtil.displayId);
      }
      return display.getDefaultDisplaySync();
    } catch (e) {
      try {
        return display.getDefaultDisplaySync();
      } catch (err) {
        return null;
      }
    }
  }

  /** 以窗口实际宽高判断横竖屏；车机流转时以车机场景优先。 */
  private static computeLandscape(): boolean {
    // 流转/投屏到车机时应用会主动请求横屏，直接以车机场景为准。
    if (AppStorage.get<boolean>('carModeActive') === true) {
      return true;
    }
    const win = SafeAreaUtil.mainWindow;
    if (win !== null) {
      try {
        const rect = win.getWindowProperties().windowRect;
        if (rect.width > 0 && rect.height > 0) {
          return rect.width > rect.height;
        }
      } catch (e) {
        // fall through
      }
    }
    const disp = SafeAreaUtil.currentDisplay();
    return disp !== null && disp.width > disp.height;
  }

  private static setLandscape(landscape: boolean): void {
    const changed = SafeAreaUtil.landscape !== landscape;
    SafeAreaUtil.landscape = landscape;
    AppStorage.setOrCreate(SafeAreaUtil.LANDSCAPE_KEY, landscape);
    if (changed) {
      let width = 0;
      let height = 0;
      let windowDisplay = -1;
      const win = SafeAreaUtil.mainWindow;
      if (win !== null) {
        try {
          const props = win.getWindowProperties();
          width = props.windowRect.width;
          height = props.windowRect.height;
          windowDisplay = props.displayId ?? -1;
        } catch (e) {
          // 忽略，仅影响日志。
        }
      }
      hilog.info(0x0000, 'Jingwei',
        'landscape=%{public}s carMode=%{public}s window=%{public}dx%{public}d windowDisplay=%{public}d',
        landscape ? 'true' : 'false', AppStorage.get<boolean>('carModeActive') === true ? 'true' : 'false',
        width, height, windowDisplay);
    }
  }

  /** 横屏沉浸式显示：隐藏状态栏与底部导航栏；竖屏恢复两组系统栏。供车机模式调用。 */
  static applySystemBars(): void {
    const win = SafeAreaUtil.mainWindow;
    if (win === null) {
      return;
    }
    try {
      const landscape = SafeAreaUtil.landscape;
      const names: Array<'status' | 'navigation'> = landscape ? [] : ['status', 'navigation'];
      win.setWindowSystemBarEnable(names).catch((e: Error) => {
        hilog.warn(0x0000, 'Jingwei', 'set system bar failed: %{public}s', e.message);
      });
      win.setSpecificSystemBarEnabled('navigationIndicator', !landscape).catch((e: Error) => {
        hilog.warn(0x0000, 'Jingwei', 'set navigation indicator failed: %{public}s', e.message);
      });
    } catch (e) {
      hilog.warn(0x0000, 'Jingwei', 'apply system bars failed: %{public}s',
        e instanceof Error ? e.message : JSON.stringify(e));
    }
  }

  static refresh(): void {
    try {
      // 窗口可能被流转到车机屏幕，安全区必须读取窗口当前所在屏幕。
      const win = SafeAreaUtil.mainWindow;
      if (win !== null) {
        try {
          const windowDisplayId = win.getWindowProperties().displayId;
          if (windowDisplayId !== undefined && windowDisplayId >= 0) {
            SafeAreaUtil.displayId = windowDisplayId;
          }
        } catch (e) {
          // 忽略，继续使用上一次的屏幕 id。
        }
      }
      SafeAreaUtil.setLandscape(SafeAreaUtil.computeLandscape());
      const disp = SafeAreaUtil.currentDisplay();
      if (disp === null) {
        SafeAreaUtil.apply(new SafeAreaInsets());
        return;
      }
      AppStorage.setOrCreate(SafeAreaUtil.SCREEN_WIDTH_KEY, px2vp(disp.width));
      AppStorage.setOrCreate(SafeAreaUtil.SCREEN_HEIGHT_KEY, px2vp(disp.height));
      SafeAreaUtil.applySystemBars();
      disp.getCutoutInfo().then((info: display.CutoutInfo) => {
        const insets = SafeAreaUtil.computeInsets(info, disp.width, disp.height);
        // 竖屏时状态栏与导航栏可见，窗口内容区已避开系统栏，挖孔位于状态栏内，
        // 不再额外内缩顶部/底部，避免页面顶部出现空白带。
        if (!SafeAreaUtil.landscape) {
          insets.top = 0;
          insets.bottom = 0;
        }
        SafeAreaUtil.apply(insets);
      }).catch((e: Error) => {
        hilog.warn(0x0000, 'Jingwei', 'get cutout info failed: %{public}s', e.message);
        SafeAreaUtil.apply(new SafeAreaInsets());
      });
    } catch (e) {
      hilog.warn(0x0000, 'Jingwei', 'get display failed: %{public}s',
        e instanceof Error ? e.message : JSON.stringify(e));
      SafeAreaUtil.apply(new SafeAreaInsets());
    }
  }

  private static computeInsets(info: display.CutoutInfo, width: number, height: number): SafeAreaInsets {
    const insets = new SafeAreaInsets();
    const rects = info.boundingRects;
    if (!rects || rects.length === 0) {
      return insets;
    }
    for (const rect of rects) {
      // 贴近屏幕某条边的挖孔，按该边内缩到挖孔外沿。
      if (rect.left <= width * 0.1) {
        insets.left = Math.max(insets.left, px2vp(rect.left + rect.width));
      }
      if (rect.left + rect.width >= width * 0.9) {
        insets.right = Math.max(insets.right, px2vp(width - rect.left));
      }
      if (rect.top <= height * 0.1) {
        insets.top = Math.max(insets.top, px2vp(rect.top + rect.height));
      }
      if (rect.top + rect.height >= height * 0.9) {
        insets.bottom = Math.max(insets.bottom, px2vp(height - rect.top));
      }
    }
    return insets;
  }

  private static apply(insets: SafeAreaInsets): void {
    AppStorage.setOrCreate(SafeAreaUtil.LEFT_KEY, insets.left);
    AppStorage.setOrCreate(SafeAreaUtil.RIGHT_KEY, insets.right);
    AppStorage.setOrCreate(SafeAreaUtil.TOP_KEY, insets.top);
    AppStorage.setOrCreate(SafeAreaUtil.BOTTOM_KEY, insets.bottom);
    hilog.info(0x0000, 'Jingwei', '%{public}s',
      `safe area left=${insets.left} right=${insets.right} top=${insets.top} bottom=${insets.bottom}`);
  }
}
