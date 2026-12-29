/**
 * 记录桌面卡片等外部入口拉起应用时希望打开的页面（当前仅支持打开“本地”Tab）。
 * EntryAbility 在 onCreate/onNewWant 收到 want 参数后写入，Index 页面在前台显示时消费。
 */
export class LaunchTarget {
  private static pendingTab: string = '';
  private static pendingAudioUri: string = '';

  static requestLocalTab(): void {
    LaunchTarget.pendingTab = 'local';
  }

  /** 记录外部“用精卫音乐打开音频文件”传入的 URI。 */
  static requestOpenAudio(uri: string): void {
    LaunchTarget.pendingAudioUri = uri;
  }

  /** 读取并清除待处理的跳转请求，避免重复跳转。 */
  static consumeLocalTab(): boolean {
    if (LaunchTarget.pendingTab === 'local') {
      LaunchTarget.pendingTab = '';
      return true;
    }
    return false;
  }

  /** 读取并清除待打开的外部音频 URI。 */
  static consumeOpenAudio(): string {
    const uri: string = LaunchTarget.pendingAudioUri;
    LaunchTarget.pendingAudioUri = '';
    return uri;
  }
}
