import { common, Want } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { generateBarcode, scanCore } from '@kit.ScanKit';
import { PreferencesUtil } from '../utils/PreferencesUtil';
import { QuarkLoginSession, QuarkLoginSessionInfo } from '../utils/QuarkLoginService';
import { QuarkConfig } from '../config/ApiConfig';

/**
 * 夸克扫码登录浮层。
 *
 * 下载需要登录（未登录 / 登录过期）时由下载页弹出，显示二维码；
 * 用户用夸克 App 扫码确认后自动保存 Cookie 并回调，应用随后继续下载。
 */
@Component
export struct QuarkLoginDialog {
  onCancel: () => void = () => {
  };
  onSuccess: (cookie: string) => void = (cookie: string) => {
  };

  @State qrPixelMap: image.PixelMap | null = null;
  @State qrVisible: boolean = false;
  @State appAuthLaunched: boolean = false;
  @State statusText: string = '正在获取二维码...';
  @State canRetry: boolean = false;
  @State failed: boolean = false;
  @StorageProp('isLandscapeVp') isLandscape: boolean = false;

  private context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private currentInfo: QuarkLoginSessionInfo | null = null;
  private session: QuarkLoginSession | null = null;
  private pollTimer: number = -1;
  private polling: boolean = false;
  private destroying: boolean = false;
  private sessionSeq: number = 0;

  aboutToAppear(): void {
    this.startSession();
  }

  aboutToDisappear(): void {
    this.destroying = true;
    this.sessionSeq++;
    this.stopPolling();
    this.disposeSession();
    this.releaseQr();
  }

  private stopPolling(): void {
    if (this.pollTimer !== -1) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private disposeSession(): void {
    if (this.session !== null) {
      this.session.dispose();
      this.session = null;
    }
  }

  /** 优先拉起本机夸克 App 完成同一登录会话认证；未安装或拉起失败返回 false。 */
  private async tryLaunchQuarkApp(qrUrl: string): Promise<boolean> {
    const bundleNames: string[] = ['com.quark.ohosbrowser', 'com.quark.browser'];
    for (let i = 0; i < bundleNames.length; i++) {
      try {
        const want: Want = {
          bundleName: bundleNames[i],
          action: 'ohos.want.action.viewData',
          uri: qrUrl,
          entities: ['entity.system.browsable']
        };
        await this.context.startAbility(want);
        console.info('launch quark app auth ok: ' + bundleNames[i]);
        return true;
      } catch (e) {
        console.warn('launch quark app auth failed: ' + bundleNames[i] + ' ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
    return false;
  }

  private async buildQrCode(qrUrl: string): Promise<image.PixelMap> {
    return generateBarcode.createBarcode(qrUrl, {
      scanType: scanCore.ScanType.QR_CODE,
      width: 480,
      height: 480,
      margin: 1,
      level: generateBarcode.ErrorCorrectionLevel.LEVEL_M
    });
  }

  private async startSession(): Promise<void> {
    const seq = ++this.sessionSeq;
    this.stopPolling();
    this.disposeSession();
    this.releaseQr();
    this.currentInfo = null;
    this.qrVisible = false;
    this.appAuthLaunched = false;
    this.canRetry = false;
    this.failed = false;
    this.statusText = '正在获取夸克登录信息...';

    const session = new QuarkLoginSession();
    this.session = session;
    try {
      const info: QuarkLoginSessionInfo = await session.init();
      if (this.destroying || seq !== this.sessionSeq) {
        session.dispose();
        return;
      }
      this.currentInfo = info;
      // 先尝试直接拉起本机夸克 App 认证；失败后再显示二维码。
      this.statusText = '正在尝试打开夸克 App 认证...';
      const launched: boolean = await this.tryLaunchQuarkApp(info.qrUrl);
      if (this.destroying || seq !== this.sessionSeq) {
        return;
      }
      if (launched) {
        this.appAuthLaunched = true;
        this.qrVisible = false;
        this.statusText = '已打开夸克 App，请在夸克中完成认证';
        this.startPolling(seq);
        return;
      }
      this.qrVisible = true;
      const pixelMap = await this.buildQrCode(info.qrUrl);
      if (this.destroying || seq !== this.sessionSeq) {
        pixelMap.release();
        return;
      }
      this.qrPixelMap = pixelMap;
      this.statusText = '请使用夸克 App 扫码登录';
      this.startPolling(seq);
    } catch (e) {
      if (this.destroying || seq !== this.sessionSeq) {
        return;
      }
      console.error('quark login init failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      this.statusText = '登录信息获取失败，请点击“重新获取二维码”';
      this.canRetry = true;
      this.failed = true;
      session.dispose();
      if (this.session === session) {
        this.session = null;
      }
    }
  }

  /** 拉起夸克 App 失败后，或在 App 中未完成认证时，改用二维码登录。 */
  private async showQrCode(): Promise<void> {
    const info = this.currentInfo;
    if (info === null) {
      this.startSession();
      return;
    }
    this.qrVisible = true;
    this.statusText = '正在生成二维码...';
    const seq = this.sessionSeq;
    try {
      this.releaseQr();
      const pixelMap = await this.buildQrCode(info.qrUrl);
      if (this.destroying || seq !== this.sessionSeq) {
        pixelMap.release();
        return;
      }
      this.qrPixelMap = pixelMap;
      this.statusText = '请使用夸克 App 扫码登录';
    } catch (e) {
      if (this.destroying || seq !== this.sessionSeq) {
        return;
      }
      console.error('quark qr build failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      this.statusText = '二维码获取失败，请点击“重新获取二维码”';
      this.canRetry = true;
      this.failed = true;
    }
  }

  private releaseQr(): void {
    const qr = this.qrPixelMap;
    if (qr !== null) {
      try {
        qr.release();
      } catch (e) {
        // ignore
      }
      this.qrPixelMap = null;
    }
  }

  private startPolling(seq: number): void {
    this.stopPolling();
    this.pollTimer = setInterval(() => {
      this.poll(seq);
    }, QuarkConfig.QR_POLL_INTERVAL_MS);
  }

  private async poll(seq: number): Promise<void> {
    const session = this.session;
    if (this.destroying || this.polling || seq !== this.sessionSeq || session === null) {
      return;
    }
    this.polling = true;
    try {
      const result = await session.poll();
      if (this.destroying || seq !== this.sessionSeq) {
        return;
      }
      if (result.state === 'success' && result.cookie && result.cookie.length > 0) {
        this.stopPolling();
        this.statusText = '登录成功，正在继续下载...';
        await PreferencesUtil.setQuarkCookie(result.cookie);
        if (this.destroying || seq !== this.sessionSeq) {
          return;
        }
        this.disposeSession();
        const cookie = result.cookie;
        this.onSuccess(cookie);
      } else if (result.state === 'expired') {
        this.statusText = '二维码已过期，正在重新获取...';
        await this.startSession();
      } else if (result.state === 'error') {
        this.statusText = result.message || '登录失败，请重新获取二维码';
        this.failed = true;
        this.canRetry = true;
      } else {
        this.statusText = this.appAuthLaunched && !this.qrVisible ? '等待夸克 App 完成认证...' : '等待扫码登录...';
      }
    } catch (e) {
      if (!this.destroying && seq === this.sessionSeq) {
        // 网络抖动时保持轮询，不打断用户认证。
        this.statusText = this.appAuthLaunched && !this.qrVisible ? '等待夸克 App 完成认证...' : '等待扫码登录...';
      }
    } finally {
      this.polling = false;
    }
  }

  private statusColor(): string {
    if (this.failed) {
      return '#C62828';
    }
    return '#666666';
  }

  private qrSize(): number {
    return this.isLandscape ? 150 : 220;
  }

  build() {
    Stack() {
      // 半透明遮罩，拦截下层页面的点击。
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => {
        })

      Column() {
        Text('登录夸克网盘')
          .fontSize(this.isLandscape ? 16 : 18)
          .fontWeight(FontWeight.Medium)
          .fontColor('#222222')

        Text(this.appAuthLaunched && !this.qrVisible
          ? '正在尝试使用本机夸克 App 完成登录认证'
          : '当前下载需要夸克网盘登录，请使用夸克 App 扫码')
          .fontSize(this.isLandscape ? 12 : 13)
          .fontColor('#888888')
          .margin({ top: this.isLandscape ? 2 : 6 })
          .textAlign(TextAlign.Center)

        Stack() {
          if (this.qrVisible && this.qrPixelMap !== null) {
            Image(this.qrPixelMap)
              .width(this.qrSize())
              .height(this.qrSize())
              .objectFit(ImageFit.Contain)
          } else if (this.appAuthLaunched && !this.qrVisible) {
            Column() {
              LoadingProgress()
                .width(44)
                .height(44)
                .color('#0A59F7')
              Text('等待夸克 App 认证')
                .fontSize(13)
                .fontColor('#666666')
                .margin({ top: 8 })
            }
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
          } else {
            LoadingProgress()
              .width(44)
              .height(44)
              .color('#0A59F7')
          }
        }
        .width(this.qrSize())
        .height(this.qrSize())
        .margin({ top: this.isLandscape ? 10 : 16, bottom: 4 })
        .backgroundColor('#FAFAFA')
        .borderRadius(12)

        if (!this.isLandscape && this.qrVisible) {
          Text('打开夸克 App → 扫一扫')
            .fontSize(12)
            .fontColor('#AAAAAA')
            .margin({ top: 4 })
        }

        Text(this.statusText)
          .fontSize(13)
          .fontColor(this.statusColor())
          .margin({ top: this.isLandscape ? 6 : 12 })
          .textAlign(TextAlign.Center)

        Row() {
          if (this.appAuthLaunched && !this.qrVisible) {
            Button('改用二维码登录')
              .fontSize(14)
              .height(40)
              .backgroundColor('#EAF1FE')
              .fontColor('#0A59F7')
              .layoutWeight(1)
              .margin({ right: 8 })
              .onClick(() => {
                this.showQrCode();
              })
          } else if (this.canRetry) {
            Button('重新获取二维码')
              .fontSize(14)
              .height(40)
              .backgroundColor('#EAF1FE')
              .fontColor('#0A59F7')
              .layoutWeight(1)
              .margin({ right: 8 })
              .onClick(() => {
                this.startSession();
              })
          }
          Button('取消')
            .fontSize(14)
            .height(40)
            .backgroundColor(this.canRetry || (this.appAuthLaunched && !this.qrVisible) ? '#F2F3F5' : '#0A59F7')
            .fontColor(this.canRetry || (this.appAuthLaunched && !this.qrVisible) ? '#555555' : '#FFFFFF')
            .layoutWeight(1)
            .onClick(() => {
              this.onCancel();
            })
        }
        .width('100%')
        .margin({ top: this.isLandscape ? 10 : 18 })
      }
      .width(this.isLandscape ? '60%' : '84%')
      .constraintSize({ maxWidth: this.isLandscape ? 560 : 420 })
      .padding({
        left: this.isLandscape ? 16 : 20,
        right: this.isLandscape ? 16 : 20,
        top: this.isLandscape ? 14 : 22,
        bottom: this.isLandscape ? 12 : 20
      })
      .backgroundColor(Color.White)
      .borderRadius(18)
    }
    .width('100%')
    .height('100%')
  }
}
