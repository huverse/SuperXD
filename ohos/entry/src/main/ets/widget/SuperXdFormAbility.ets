import { Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { FormExtensionAbility, formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CourseWidgetStore } from './CourseWidgetStore';

const TAG = 'SuperXdFormAbility';

/**
 * HarmonyOS FormKit ExtensionAbility providing 2x2 (desktop + standby),
 * 2x4, and 4x4 SuperXD course timetable widgets.
 */
export default class SuperXdFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const formId = want.parameters?.[formInfo.FormParam.IDENTITY_KEY] as string | undefined;
    const rawDim = want.parameters?.[formInfo.FormParam.DIMENSION_KEY] as number | undefined;
    const dim = typeof rawDim === 'number' && rawDim >= 2 && rawDim <= 4 ? rawDim : 3;
    if (formId && formId.length > 0) {
      CourseWidgetStore.addFormId(this.context, formId);
      CourseWidgetStore.saveFormDimension(this.context, formId, dim);
    }
    const data = CourseWidgetStore.buildBindData(this.context, dim);
    return formBindingData.createFormBindingData(data);
  }

  onUpdateForm(formId: string): void {
    const dim = CourseWidgetStore.getFormDimension(this.context, formId);
    const data = CourseWidgetStore.buildBindData(this.context, dim);
    const binding = formBindingData.createFormBindingData(data);
    formProvider.updateForm(formId, binding).catch((err: BusinessError) => {
      hilog.warn(0x0000, TAG, 'onUpdateForm failed code=%{public}d', err.code);
    });
  }

  onFormEvent(formId: string, _message: string): void {
    this.onUpdateForm(formId);
  }

  onRemoveForm(formId: string): void {
    CourseWidgetStore.removeFormId(this.context, formId);
  }

  onAcquireFormState(_want: Want): formInfo.FormState {
    return formInfo.FormState.READY;
  }
}
