import { describe, it, expect } from '@ohos/hypium';
import { LoopMode } from '../../../main/ets/model/PlaybackTrack';
import { PlaybackManager } from '../../../main/ets/utils/PlaybackManager';

export default function playbackManagerTest() {
  describe('PlaybackManagerTest', () => {
    it('loop_mode_enum_values', 0, () => {
      expect(LoopMode.SEQUENCE).assertEqual('sequence');
      expect(LoopMode.SINGLE).assertEqual('single');
      expect(LoopMode.SHUFFLE).assertEqual('shuffle');
    });

    it('cycle_loop_mode_sequence_to_single', 0, () => {
      const manager = PlaybackManager.getInstance();
      // 重置循环模式为顺序播放
      manager.setLoopMode(LoopMode.SEQUENCE);
      expect(manager.getLoopMode()).assertEqual(LoopMode.SEQUENCE);

      manager.cycleLoopMode();
      expect(manager.getLoopMode()).assertEqual(LoopMode.SINGLE);
    });

    it('cycle_loop_mode_single_to_shuffle', 0, () => {
      const manager = PlaybackManager.getInstance();
      manager.setLoopMode(LoopMode.SINGLE);
      expect(manager.getLoopMode()).assertEqual(LoopMode.SINGLE);

      manager.cycleLoopMode();
      expect(manager.getLoopMode()).assertEqual(LoopMode.SHUFFLE);
    });

    it('cycle_loop_mode_shuffle_to_sequence', 0, () => {
      const manager = PlaybackManager.getInstance();
      manager.setLoopMode(LoopMode.SHUFFLE);
      expect(manager.getLoopMode()).assertEqual(LoopMode.SHUFFLE);

      manager.cycleLoopMode();
      expect(manager.getLoopMode()).assertEqual(LoopMode.SEQUENCE);
    });

    it('cycle_loop_mode_full_cycle', 0, () => {
      const manager = PlaybackManager.getInstance();
      manager.setLoopMode(LoopMode.SEQUENCE);

      manager.cycleLoopMode();
      expect(manager.getLoopMode()).assertEqual(LoopMode.SINGLE);

      manager.cycleLoopMode();
      expect(manager.getLoopMode()).assertEqual(LoopMode.SHUFFLE);

      manager.cycleLoopMode();
      expect(manager.getLoopMode()).assertEqual(LoopMode.SEQUENCE);
    });

    it('set_loop_mode_direct', 0, () => {
      const manager = PlaybackManager.getInstance();
      manager.setLoopMode(LoopMode.SHUFFLE);
      expect(manager.getLoopMode()).assertEqual(LoopMode.SHUFFLE);

      manager.setLoopMode(LoopMode.SEQUENCE);
      expect(manager.getLoopMode()).assertEqual(LoopMode.SEQUENCE);

      manager.setLoopMode(LoopMode.SINGLE);
      expect(manager.getLoopMode()).assertEqual(LoopMode.SINGLE);
    });
  });
}
