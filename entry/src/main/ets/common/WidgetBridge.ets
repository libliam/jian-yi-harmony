/**
 * 简忆 · 桌面卡片刷新桥（主进程用）
 *
 * 主进程和 FormExtensionAbility 是两个模块实例。卡片被添加到桌面时由 FormExtensionAbility
 * 把 formId 记进 Preferences（jianyi_widget），主进程在待办变化后读这份 formId 列表，
 * 重新拼数据并 formProvider.updateForm，桌面卡片不用等 30 分钟的定时刷新就能跟上。
 *
 * 本模块所有函数永不抛错；卡片已移除导致的更新失败会顺手把失效 formId 清掉。
 */

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { formBindingData, formProvider } from '@kit.FormKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CardData, loadWidgetData } from './WidgetData';

const DOMAIN: number = 0x0000;
const TAG: string = 'JianYiWidget';
const PREF_NAME: string = 'jianyi_widget';
const KEY_FORMS: string = 'form_ids';

function logError(action: string, err: BusinessError): void {
  hilog.error(DOMAIN, TAG, '%{public}s failed: %{public}d %{public}s', action, err.code, err.message);
}

async function pref(context: common.Context): Promise<preferences.Preferences> {
  const opts: preferences.Options = { name: PREF_NAME };
  return preferences.getPreferences(context, opts);
}

function parseIds(raw: preferences.ValueType): string[] {
  try {
    const arr: string[] = JSON.parse(String(raw)) as string[];
    if (Array.isArray(arr)) {
      return arr;
    }
  } catch (err) {
    // 旧值损坏按空列表处理
  }
  return [];
}

/** 卡片加入桌面：记下 formId，主进程写库后才知道推给谁 */
export async function rememberWidgetForm(context: common.Context, formId: string): Promise<void> {
  if (formId.length === 0) {
    return;
  }
  try {
    const p: preferences.Preferences = await pref(context);
    const ids: string[] = parseIds(p.getSync(KEY_FORMS, '[]'));
    if (ids.indexOf(formId) >= 0) {
      return;
    }
    ids.push(formId);
    await p.put(KEY_FORMS, JSON.stringify(ids));
    await p.flush();
  } catch (err) {
    logError('rememberWidgetForm', err as BusinessError);
  }
}

/** 卡片从桌面移除：删掉 formId，避免以后一直推给一个已不存在的卡片 */
export async function forgetWidgetForm(context: common.Context, formId: string): Promise<void> {
  if (formId.length === 0) {
    return;
  }
  try {
    const p: preferences.Preferences = await pref(context);
    const ids: string[] = parseIds(p.getSync(KEY_FORMS, '[]'));
    const next: string[] = ids.filter((id: string): boolean => id !== formId);
    if (next.length === ids.length) {
      return;
    }
    await p.put(KEY_FORMS, JSON.stringify(next));
    await p.flush();
  } catch (err) {
    logError('forgetWidgetForm', err as BusinessError);
  }
}

/**
 * 主进程待办有变化时调用：把最新数据推给桌面上的所有简忆卡片。
 * 没有添加过卡片、查库失败或推送失败都静默跳过，绝不影响写库。
 */
export async function refreshWidgets(context: common.Context): Promise<void> {
  try {
    const p: preferences.Preferences = await pref(context);
    const ids: string[] = parseIds(p.getSync(KEY_FORMS, '[]'));
    if (ids.length === 0) {
      return;
    }
    const data: CardData = await loadWidgetData(context);
    for (const id of ids) {
      formProvider.updateForm(id, formBindingData.createFormBindingData(data))
        .catch((err: BusinessError): void => {
          logError('updateForm', err);
          // 卡片可能已被移除，清掉失效 id，下次不再尝试
          forgetWidgetForm(context, id).catch((): void => {
          });
        });
    }
  } catch (err) {
    logError('refreshWidgets', err as BusinessError);
  }
}
