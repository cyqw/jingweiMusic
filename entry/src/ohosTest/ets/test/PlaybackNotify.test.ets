import { describe, it, expect } from '@ohos/hypium';
import { avSession } from '@kit.AVSessionKit';
import { common } from '@kit.AbilityKit';
import { PlaybackManager } from '../../../main/ets/utils/PlaybackManager';
import { TestContext } from '../test/TestContext';

const SESSION_TAG = 'JingweiPlayback';

/**
 * 在真机上查看通知栏/AVSession 数据的诊断测试。
 *
 * 该测试会：
 * 1. 初始化 PlaybackManager（使用 TestAbility 提供的上下文）
 * 2. 创建 AVSessionController，查询当前会话状态
 * 3. 输出会话激活状态、播放状态、进度、封面等详细诊断日志
 * 4. 如果有可用的本地音频文件，尝试播放并查询进度变化
 */
export default function playbackNotifyTest() {
  describe('PlaybackNotifyTest', () => {
    it('query_avsession_notify_data', 0, async () => {
      const context = TestContext.abilityContext as common.UIAbilityContext;
      if (!context) {
        console.warn('PlaybackNotifyTest: TestContext.abilityContext is null, skip');
        return;
      }

      // 初始化 PlaybackManager（会创建并激活 AVSession）
      const mgr = PlaybackManager.getInstance();
      mgr.init(context);

      // 等待会话创建和激活
      await new Promise<void>((resolve) => setTimeout(() => resolve(), 1000));

      // 创建 AVSessionController 来查询会话状态
      let controller: avSession.AVSessionController | null = null;
      try {
        controller = await avSession.createController(SESSION_TAG);
        console.info('PlaybackNotifyTest: AVSessionController created');
      } catch (e) {
        console.warn('PlaybackNotifyTest: createController failed: ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
      }

      if (!controller) {
        console.warn('PlaybackNotifyTest: controller is null, cannot query state');
        return;
      }

      // 查询播放状态
      let state: avSession.AVPlaybackState | null = null;
      try {
        state = await controller.getAVPlaybackState();
        console.info('PlaybackNotifyTest: AVPlaybackState=' +
          JSON.stringify({
            state: state.state,
            speed: state.speed,
            position: state.position ? { elapsedTime: state.position.elapsedTime, updateTime: state.position.updateTime } : null,
            bufferedTime: state.bufferedTime,
            loopMode: state.loopMode,
            activeItemId: state.activeItemId,
            volume: state.volume,
          }));
      } catch (e) {
        console.warn('PlaybackNotifyTest: getAVPlaybackState failed: ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
      }

      // 查询元数据（封面、标题等）
      let meta: avSession.AVMetadata | null = null;
      try {
        meta = await controller.getAVMetadata();
        console.info('PlaybackNotifyTest: AVMetadata=' +
          JSON.stringify({
            assetId: meta.assetId,
            title: meta.title,
            artist: meta.artist,
            album: meta.album,
            mediaImage: meta.mediaImage ? 'present' : 'empty',
            duration: meta.duration,
          }));
      } catch (e) {
        console.warn('PlaybackNotifyTest: getAVMetadata failed: ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
      }

      // 输出 PlaybackManager 内部状态快照（通过状态监听器）
      mgr.addStateListener((snapshot) => {
        console.info('PlaybackNotifyTest: snapshot=' +
          JSON.stringify({
            key: snapshot.key,
            title: snapshot.title,
            singer: snapshot.singer,
            playing: snapshot.playing,
            positionMs: snapshot.positionMs,
            durationMs: snapshot.durationMs,
            loopMode: snapshot.loopMode,
          }));
      });

      console.info('PlaybackNotifyTest: notify data query completed');
    });
  });
}
