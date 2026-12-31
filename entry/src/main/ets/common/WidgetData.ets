/**
 * 桌面卡片数据装配（主进程与 FormExtensionAbility 共用）
 *
 * 两张 2*2 卡片共用一份数据：
 * - TodayWidget「简忆 · 今日」：今日待办前三条 + 剩余件数（heading / line1..3 / id1..3 / undone）
 * - DailyQuoteWidget「简忆 · 今日一句」：与今日页「旧句重遇」同源（dailyHeading / dailyText / ...）
 * 两份字段一起注入，各卡片只看自己那几个键。
 *
 * 卡片 UI 是独立编译单元不能 import 业务模块；本文件只被 FormExtensionAbility 与主进程逻辑引用。
 */

import { common } from '@kit.AbilityKit';
import { initDb } from '../db/JianYiDb';
import { countTodos, todayBrief } from '../db/TodoRepo';
import { EntryRow, ExcerptRow, TodoBucket } from '../db/Models';
import { listResurfaceQuotes } from '../db/EntryRepo';
import { listExcerpts } from '../db/ExcerptRepo';
import { today, dayOrdinal } from './DateUtil';

export interface CardData {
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

export const WIDGET_PLACEHOLDER: CardData = {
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

/** 查库拼出两张卡片的完整数据；调用方负责 try/catch */
export async function loadWidgetData(context: common.Context): Promise<CardData> {
  await initDb(context);
  const stat = await countTodos(TodoBucket.Today);
  const brief = await todayBrief(3);
  const undone: number = stat.total - stat.done;
  const daily: DailyPick = await pickDaily();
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
async function pickDaily(): Promise<DailyPick> {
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
