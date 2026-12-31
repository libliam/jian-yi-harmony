/**
 * 简忆 · 桌面卡片数据提供方（FormExtensionAbility）
 *
 * 两张 2*2 卡片共用这一个数据源：
 * - TodayWidget「简忆 · 今日」：今日待办前三条 + 剩余件数（字段 heading / line1..3 / id1..3 / undone）；
 *   勾选圈走 message 事件到 onFormEvent，在卡片进程内写库并 updateForm 刷新，免开 App
 * - DailyQuoteWidget「简忆 · 今日一句」：与今日页「旧句重遇」完全同源（同一选池、同一日期取模），
 *   字段 dailyHeading / dailyText / dailyAttribution / dailyLabel / dailyKind / dailyId
 * 两份字段一起注入，各卡片只看自己那几个键，互不干扰；onUpdateForm 拿不到表单名也不用区分。
 *
 * 卡片 UI 是独立编译单元，不能 import 业务模块，数据只能靠 formBindingData 注入。
 * onAddForm 必须同步返回，所以先给占位、再异步查库后 formProvider.updateForm 刷新。
 * 卡片进程与主进程是两套模块实例，这里要自己 initDb(this.context)。
 *
 * 点击卡片走 FormLink(router) + params：今日卡片带 sheet=task 直达待办录入；
 * 今日一句带 sheet=daily + dailyKind/dailyId，由 NotifyLaunch 解析后 Index 消费、直达对应条目。
 */

import { FormExtensionAbility, formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { initDb } from '../db/JianYiDb';
import { countTodos, setTodoDone, todayBrief } from '../db/TodoRepo';
import { EntryRow, ExcerptRow, TodoBucket } from '../db/Models';
import { listResurfaceQuotes } from '../db/EntryRepo';
import { listExcerpts } from '../db/ExcerptRepo';
import { syncTodoSummaryReminder } from '../common/BizReminder';
import { today, dayOrdinal } from '../common/DateUtil';

interface CardData {
  heading: string;
  line1: string;
  line2: string;
  line3: string;
  id1: string;
  id2: string;
  id3: string;
  undone: string;
  dailyHeading: string;
  dailyText: string;
  dailyAttribution: string;
  dailyLabel: string;
  dailyKind: string;
  dailyId: string;
}

interface DailyPoolItem {
  kind: string;
  id: string;
  text: string;
  attribution: string;
  label: string;
  createdAt: number;
}

interface DailyPick {
  kind: string;
  id: string;
  text: string;
  attribution: string;
  label: string;
}

const PLACEHOLDER: CardData = {
  heading: '简忆 · 今日',
  line1: '正在整理今天的事…',
  line2: '',
  line3: '',
  id1: '',
  id2: '',
  id3: '',
  undone: '',
  dailyHeading: '简忆 · 今日一句',
  dailyText: '正在翻出今天的那一句…',
  dailyAttribution: '',
  dailyLabel: '',
  dailyKind: '',
  dailyId: ''
};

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
    this.refresh(formId);
    return formBindingData.createFormBindingData(PLACEHOLDER);
  }

  /** 系统定时刷新（form_config updateDuration）触发；注入完整两套字段，卡片各取所需 */
  onUpdateForm(formId: string): void {
    this.refresh(formId);
  }

  /** 卡内直接勾选：message 事件带 todoId，在卡片进程里写库并刷新卡片，免开 App */
  onFormEvent(formId: string, message: string): void {
    hilog.info(0x0000, 'JianYiForm', 'onFormEvent formId=%{public}s message=%{public}s', formId, message);
    let todoId: string = '';
    try {
      const parsed: Object = JSON.parse(message);
      const top: Record<string, Object> = parsed as Record<string, Object>;
      // 系统把 postCardAction 的 params 包在 message.params 里，也兼容平铺 todoId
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
    this.checkTodo(formId, todoId);
  }

  private async checkTodo(formId: string, todoId: string): Promise<void> {
    try {
      await initDb(this.context);
      await setTodoDone(todoId, true);
      hilog.info(0x0000, 'JianYiForm', 'checkTodo done todoId=%{public}s', todoId);
      // 勾选后待办汇总提醒要跟着重算；通知授权被拒时里面会静默返回
      syncTodoSummaryReminder(this.context).catch((): void => {});
      this.refresh(formId);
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
    this.load().then((data: CardData): void => {
      formProvider.updateForm(formId, formBindingData.createFormBindingData(data))
        .catch((err: BusinessError): void => {
          // 卡片可能已被移除，忽略更新失败
        });
    }).catch((): void => {
      // 数据库还没就绪时保留占位，下次定时刷新会重试
    });
  }

  private async load(): Promise<CardData> {
    await initDb(this.context);
    const stat = await countTodos(TodoBucket.Today);
    const brief = await todayBrief(3);
    const undone: number = stat.total - stat.done;
    const daily: DailyPick = await this.pickDaily();
    return {
      heading: '简忆 · 今日',
      line1: brief.length > 0 ? brief[0].title : '',
      line2: brief.length > 1 ? brief[1].title : '',
      line3: brief.length > 2 ? brief[2].title : '',
      id1: brief.length > 0 ? brief[0].id : '',
      id2: brief.length > 1 ? brief[1].id : '',
      id3: brief.length > 2 ? brief[2].id : '',
      undone: undone > 0 ? `还有 ${undone} 件事` : '今天都清完了',
      dailyHeading: '简忆 · 今日一句',
      dailyText: daily.text,
      dailyAttribution: daily.attribution,
      dailyLabel: daily.label,
      dailyKind: daily.kind,
      dailyId: daily.id
    };
  }

  /**
   * 今日一句：选池与今天页「旧句重遇」保持完全一致——
   * 收藏语录优先（没有收藏回退全部语录）合并全部摘录，按创建时间正序，按日期整天数取模。
   * 同一天两边看到的是同一条；跨天一起换。
   */
  private async pickDaily(): Promise<DailyPick> {
    const pool: DailyPoolItem[] = [];
    const quotes: EntryRow[] = await listResurfaceQuotes();
    for (const q of quotes) {
      pool.push({
        kind: 'entry',
        id: q.id,
        text: q.content,
        attribution: q.source === null ? '' : q.source,
        label: '语录',
        createdAt: q.createdAt
      });
    }
    const excerpts: ExcerptRow[] = await listExcerpts();
    for (const e of excerpts) {
      pool.push({
        kind: 'excerpt',
        id: e.id,
        text: e.quoteText,
        attribution: `《${e.bookTitle}》`,
        label: '摘录',
        createdAt: e.createdAt
      });
    }
    if (pool.length === 0) {
      return {
        kind: '',
        id: '',
        text: '还没有存下的句子',
        attribution: '点一下，去记第一句',
        label: ''
      };
    }
    pool.sort((a: DailyPoolItem, b: DailyPoolItem): number => a.createdAt - b.createdAt);
    const idx: number = dayOrdinal(today()) % pool.length;
    const it: DailyPoolItem = pool[idx];
    return { kind: it.kind, id: it.id, text: it.text, attribution: it.attribution, label: it.label };
  }
}
