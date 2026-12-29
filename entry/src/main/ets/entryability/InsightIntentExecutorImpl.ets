import { insightIntent, InsightIntentExecutor } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PlaybackManager } from '../utils/PlaybackManager';

const TAG: string = 'Jingwei';

/** 车机从 startPlayInfo 里下发 play / playNext / playPrevious。 */
function readControlCommand(param: Record<string, Object>): string {
  const startPlayInfo = param['startPlayInfo'] as Record<string, Object> | undefined;
  if (startPlayInfo !== undefined) {
    const command = startPlayInfo['controlCommand'];
    if (typeof command === 'string') {
      return command as string;
    }
  }
  const direct = param['controlCommand'];
  if (typeof direct === 'string') {
    return direct as string;
  }
  return 'play';
}

export default class InsightIntentExecutorImpl extends InsightIntentExecutor {
  private async handlePlayMusicList(param: Record<string, Object>): Promise<void> {
    const command = readControlCommand(param);
    hilog.info(0x0000, TAG, 'insight PlayMusicList command=%{public}s', command);
    await PlaybackManager.getInstance().handleCarPlayIntent(command);
  }

  async onExecuteInUIAbilityBackgroundMode(intentName: string, intentParam: Record<string, Object>):
    Promise<insightIntent.ExecuteResult> {
    hilog.info(0x0000, TAG, 'insight background intent=%{public}s', intentName);
    if (intentName === 'PlayMusicList') {
      await this.handlePlayMusicList(intentParam);
    }
    return { code: 0, result: { message: 'ok' } } as insightIntent.ExecuteResult;
  }

  async onExecuteInUIAbilityForegroundMode(intentName: string, intentParam: Record<string, Object>,
    pageLoader: window.WindowStage): Promise<insightIntent.ExecuteResult> {
    hilog.info(0x0000, TAG, 'insight foreground intent=%{public}s', intentName);
    if (intentName === 'PlayMusicList') {
      await this.handlePlayMusicList(intentParam);
    }
    return { code: 0, result: { message: 'ok' } } as insightIntent.ExecuteResult;
  }
}
