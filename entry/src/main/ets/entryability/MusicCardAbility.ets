import { formBindingData, FormExtensionAbility, formInfo, formProvider } from '@kit.FormKit';
import { Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CardPlaybackState, CardStateStore } from '../utils/CardStateStore';

const TAG: string = 'MusicCardAbility';
const DOMAIN: number = 0xFF00;

/**
 * 音乐卡片提供方。
 * 卡片进程与主应用进程分离，因此卡片数据统一从主应用写入的沙箱文件读取。
 */
export default class MusicCardAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const formId = MusicCardAbility.readFormId(want);
    hilog.info(DOMAIN, TAG, 'onAddForm formId=%{public}s', formId);
    CardStateStore.addFormId(this.context.filesDir, formId);
    return MusicCardAbility.buildData(this.context.filesDir);
  }

  onUpdateForm(formId: string): void {
    hilog.info(DOMAIN, TAG, 'onUpdateForm formId=%{public}s', formId);
    formProvider.updateForm(formId, MusicCardAbility.buildData(this.context.filesDir))
      .catch((err: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'updateForm failed: %{public}s', JSON.stringify(err));
      });
  }

  onRemoveForm(formId: string): void {
    hilog.info(DOMAIN, TAG, 'onRemoveForm formId=%{public}s', formId);
    CardStateStore.removeFormId(this.context.filesDir, formId);
  }

  onAcquireFormState(want: Want): formInfo.FormState {
    return formInfo.FormState.READY;
  }

  private static readFormId(want: Want): string {
    const params = want.parameters;
    if (!params) {
      return '';
    }
    const raw = params[formInfo.FormParam.IDENTITY_KEY];
    return typeof raw === 'string' ? raw : '';
  }

  /** 卡片绑定数据统一使用字符串，避免类型转换差异。 */
  private static buildData(filesDir: string): formBindingData.FormBindingData {
    const state: CardPlaybackState = CardStateStore.read(filesDir);
    return formBindingData.createFormBindingData(CardStateStore.toFormRecord(state));
  }
}
