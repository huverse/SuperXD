import { nativeErrorCode } from '../plugins/NativeError';
import { Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { FormExtensionAbility, formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CourseWidgetStore } from './CourseWidgetStore';

const TAG = 'SuperXdFormAbility';

/**
 * HarmonyOS FormKit ExtensionAbility providing 2x2 (desktop + standby),
 * 2x4, and 4x4 SuperXD course, toolbox, reading and anime widgets.
 */
export default class SuperXdFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const formId = want.parameters?.[formInfo.FormParam.IDENTITY_KEY] as string | undefined;
    const rawDim = want.parameters?.[formInfo.FormParam.DIMENSION_KEY] as number | undefined;
    const dim = typeof rawDim === 'number' && rawDim >= 2 && rawDim <= 4 ? rawDim : 3;
    const rawName = want.parameters?.[formInfo.FormParam.NAME_KEY];
    const name = typeof rawName === 'string' ? rawName : 'course_card';
    if (formId && formId.length > 0) {
      CourseWidgetStore.addFormId(this.context, formId, name);
      CourseWidgetStore.saveFormDimension(this.context, formId, dim);
    }
    const data = CourseWidgetStore.buildFormData(this.context, name, formId ?? '', dim);
    return formBindingData.createFormBindingData(data);
  }

  onUpdateForm(formId: string): void {
    let name = 'course_card';
    try {
      if (CourseWidgetStore.getFormIds(this.context, 'anime_card').includes(formId)) {
        name = 'anime_card';
      } else if (CourseWidgetStore.getFormIds(this.context, 'manga_card').includes(formId)) {
        name = 'manga_card';
      } else if (CourseWidgetStore.getFormIds(this.context, 'toolbox_card').includes(formId)) {
        name = 'toolbox_card';
      } else if (!CourseWidgetStore.getFormIds(this.context).includes(formId)) {
        return;
      }
    } catch (error) {
      hilog.warn(0x0000, TAG, 'read form failed code=%{public}d', nativeErrorCode(error));
      return;
    }
    const dim = CourseWidgetStore.getFormDimension(this.context, formId);
    const data = CourseWidgetStore.buildFormData(this.context, name, formId, dim);
    const binding = formBindingData.createFormBindingData(data);
    formProvider.updateForm(formId, binding).catch((err: BusinessError) => {
      hilog.warn(0x0000, TAG, 'onUpdateForm failed code=%{public}d', err.code);
    });
  }

  onFormEvent(formId: string, message: string): void {
    try {
      const params = JSON.parse(message) as Record<string, Object>;
      // FormKit `action: 'message'` overwrites `params.action` with `"message"`,
      // so card commands are carried under `params.command`.
      if (params?.['command'] === 'toggleDay' && CourseWidgetStore.getFormIds(this.context).includes(formId)) {
        CourseWidgetStore.toggleDay(this.context, formId);
      }
    } catch (error) {
      hilog.warn(0x0000, TAG, 'form event failed code=%{public}d', nativeErrorCode(error));
    }
    this.onUpdateForm(formId);
  }

  onRemoveForm(formId: string): void {
    CourseWidgetStore.removeFormId(this.context, formId);
  }

  onAcquireFormState(_want: Want): formInfo.FormState {
    return formInfo.FormState.READY;
  }
}
