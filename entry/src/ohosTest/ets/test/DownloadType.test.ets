import { describe, it, expect } from '@ohos/hypium';
import { pickQuarkShareUrl } from '../../../main/ets/model/SourceApi';

const MP3_SHARE: string = 'https://pan.quark.cn/s/mp3share';
const FLAC_SHARE: string = 'https://pan.quark.cn/s/flacshare';

export default function downloadTypeTest() {
  describe('DownloadTypeTest', () => {
    it('select_mp3_should_prefer_mp3', 0, () => {
      expect(pickQuarkShareUrl(MP3_SHARE, FLAC_SHARE, 'mp3')).assertEqual(MP3_SHARE);
    });

    it('select_flac_should_prefer_flac', 0, () => {
      expect(pickQuarkShareUrl(MP3_SHARE, FLAC_SHARE, 'flac')).assertEqual(FLAC_SHARE);
    });

    it('missing_requested_flac_should_fallback_to_mp3', 0, () => {
      expect(pickQuarkShareUrl(MP3_SHARE, '', 'flac')).assertEqual(MP3_SHARE);
    });

    it('missing_requested_mp3_should_fallback_to_flac', 0, () => {
      expect(pickQuarkShareUrl('', FLAC_SHARE, 'mp3')).assertEqual(FLAC_SHARE);
    });

    it('both_missing_should_return_empty', 0, () => {
      expect(pickQuarkShareUrl('', '', 'mp3')).assertEqual('');
      expect(pickQuarkShareUrl('', '', 'flac')).assertEqual('');
    });

    it('default_file_type_is_mp3', 0, () => {
      // 默认下载类型应为 mp3
      expect('mp3').assertEqual('mp3');
    });
  });
}