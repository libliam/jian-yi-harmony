/**
 * 简忆 · 桌面卡片数据提供方（FormExtensionAbility）
 *
 * 两张 2*2 卡片共用这一个数据源（数据装配见 common/WidgetData.ets）：
 * - TodayWidget「简忆 · 今日」：今日待办前三条 + 剩余件数（字段 heading / line1..3 / id1..3 / undone）；
 *   勾选圈走 FormLink(message) 到 onFormEvent，在卡片进程内写库并刷新卡片，免开 App
 * - DailyQuoteWidget「简忆 · 今日一句」：与今日页「旧句重遇」完全同源
 * 两份字段一起注入，各卡片只看自己那几个键，互不干扰；onUpdateForm 拿不到表单名也不用区分。
 *
 * 卡片 UI 是独立编译单元，不能 import 业务模块，数据只能靠 formBindingData 注入。
 * onAddForm 必须同步返回，所以先给占位、再异步查库后 formProvider.updateForm 刷新。
 * 卡片进程与主进程是两套模块实例，这里要自己 initDb(this.context)。
 *
 * formId 记在 Preferences（common/WidgetBridge.ets）：主进程改待办后据此主动刷新卡片；
 * 卡片移除（onRemoveForm）时同步清掉。
 */

import { FormExtensionAbility, formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { initDb } from '../db/JianYiDb';
import { setTodoDone } from '../db/TodoRepo';
import { syncTodoSummaryReminder } from '../common/BizReminder';
import { CardData, loadWidgetData, WIDGET_PLACEHOLDER } from '../common/WidgetData';
import { forgetWidgetForm, refreshWidgets, rememberWidgetForm } from '../common/WidgetBridge';

export default class EntryFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const params: Record<string, Object> | undefined = want.parameters;
    let formId: string = '';
    if (params !== undefined) {
      const raw: Object | undefined = params[formInfo.FormParam.IDENTITY_KEY];
      if (raw !== undefined) {
        formId = String(raw);
      }
    }
    rememberWidgetForm(this.context, formId).catch((): void => {
    });
    hilog.info(0x0000, 'JianYiForm', 'onAddForm formId=%{public}s', formId);
    this.refresh(formId);
    return formBindingData.createFormBindingData(WIDGET_PLACEHOLDER);
  }

  onRemoveForm(formId: string): void {
    forgetWidgetForm(this.context, formId).catch((): void => {
    });
  }

  /** 系统定时刷新（form_config updateDuration）触发；注入完整两套字段，卡片各取所需 */
  onUpdateForm(formId: string): void {
    // 老卡片在本次改动前已添加、不会再走 onAddForm：定时刷新时顺手补登记
    rememberWidgetForm(this.context, formId).catch((): void => {
    });
    this.refresh(formId);
  }

  /** 卡内直接勾选：FormLink(message) 带 todoId，在卡片进程里写库并刷新卡片，免开 App */
  onFormEvent(formId: string, message: string): void {
    hilog.info(0x0000, 'JianYiForm', 'onFormEvent formId=%{public}s message=%{public}s', formId, message);
    let todoId: string = '';
    try {
      const parsed: Object = JSON.parse(message);
      const top: Record<string, Object> = parsed as Record<string, Object>;
      // 系统把 FormLink 的 params 包在 message.params 里，也兼容平铺 todoId
      let raw: Object | undefined = top['todoId'];
      if (raw === undefined && top['params'] !== undefined) {
        const inner: Record<string, Object> = top['params'] as Record<string, Object>;
        raw = inner['todoId'];
      }
      if (raw !== undefined) {
        todoId = String(raw);
      }
    } catch (err) {
      return;
    }
    if (todoId.length === 0) {
      return;
    }
    this.checkTodo(todoId);
  }

  private async checkTodo(todoId: string): Promise<void> {
    try {
      await initDb(this.context);
      await setTodoDone(todoId, true);
      hilog.info(0x0000, 'JianYiForm', 'checkTodo done todoId=%{public}s', todoId);
      // 勾选后待办汇总提醒要跟着重算；通知授权被拒时里面会静默返回
      syncTodoSummaryReminder(this.context).catch((): void => {
      });
      // 推给桌面上的全部简忆卡片（同款卡片可能有多张）
      refreshWidgets(this.context).catch((): void => {
      });
    } catch (err) {
      hilog.error(0x0000, 'JianYiForm', 'checkTodo failed todoId=%{public}s', todoId);
      // 勾选失败就保留卡片现状，下次定时刷新会拉回真实状态
    }
  }

  /** 异步查库后推送给卡片；查库失败就保留占位，不刷新 */
  private refresh(formId: string): void {
    if (formId.length === 0) {
      return;
    }
    loadWidgetData(this.context).then((data: CardData): void => {
      formProvider.updateForm(formId, formBindingData.createFormBindingData(data))
        .catch((err: BusinessError): void => {
          // 卡片可能已被移除，忽略更新失败
        });
    }).catch((): void => {
      // 数据库还没就绪时保留占位，下次定时刷新会重试
    });
  }
}
