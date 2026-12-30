/**
 * 主题聚合（本地匹配，不接模型）
 *
 * 读法：把全部语录 / 手记 / 剪藏与摘录拿出来，用 common/Themes.ets 的主题词表逐条做
 * 字面命中（indexOf），命中的句子归到对应主题；同一条可以同时属于多个主题。
 * 不改库、不建表、不记命中历史——每次打开现算，和旧句重遇同一套思路。
 *
 * 成组门槛：一个主题至少命中 2 条才作为「一组」出现（一条凑不成一组，也不制造错觉）。
 */

import { EntryRow, EntryType, ExcerptRow } from './Models';
import { listEntriesByChip, displayTags } from './EntryRepo';
import { listExcerpts } from './ExcerptRepo';
import { THEMES, ThemeDef, themeOf } from '../common/Themes';

export interface ThemeGroup {
  id: string;
  name: string;
  /** 命中总数（语录等 + 摘录） */
  count: number;
  quoteCount: number;
  excerptCount: number;
  /** 命中的词（最多 3 个，展示用） */
  hits: string[];
  /** 第一条命中的句子，单行预览 */
  sample: string;
}

export interface ThemeItem {
  /** 'entry' 语录 / 手记 / 剪藏，'excerpt' 摘录 */
  kind: string;
  id: string;
  /** 正文（摘录为原文） */
  text: string;
  /** 出处：语录 source / 摘录书名 */
  attribution: string;
  /** 小标：语录 / 手记 / 剪藏 / 摘录 */
  badge: string;
  /** 摘录的感悟（可为空串） */
  note: string;
  createdAt: number;
  /** 摘录回原文的锚点；语录 / 手记 / 剪藏为空串与 0 */
  bookId: string;
  chapter: number;
  paraIndex: number;
}

/** 一条句子在某个主题下命中的第一个词；没命中返回空串 */
function hitWord(text: string, words: string[]): string {
  for (const w of words) {
    if (text.indexOf(w) >= 0) {
      return w;
    }
  }
  return '';
}

/** 把多行正文压成一行预览 */
function oneLine(text: string, max: number): string {
  const flat: string = text.replace(/\s+/g, ' ').trim();
  return flat.length > max ? `${flat.substring(0, max)}…` : flat;
}

function entryText(e: EntryRow): string {
  return `${e.content} ${e.source ?? ''} ${e.tags ?? ''}`;
}

function excerptText(x: ExcerptRow): string {
  return `${x.quoteText} ${x.note ?? ''}`;
}

function entryBadge(type: EntryType): string {
  if (type === EntryType.Note) {
    return '手记';
  }
  if (type === EntryType.Snippet) {
    return '剪藏';
  }
  return '语录';
}

/**
 * 主题列表：只返回命中 ≥ 2 条的主题，按命中数从多到少排。
 * 一样多时保持词表里的先后顺序。
 */
export async function listThemeGroups(): Promise<ThemeGroup[]> {
  const entries: EntryRow[] = await listEntriesByChip('全部');
  const excerpts: ExcerptRow[] = await listExcerpts();
  const groups: ThemeGroup[] = [];
  for (const theme of THEMES) {
    let quoteCount: number = 0;
    let excerptCount: number = 0;
    const hits: string[] = [];
    let sample: string = '';
    for (const e of entries) {
      const w: string = hitWord(entryText(e), theme.words);
      if (w.length === 0) {
        continue;
      }
      quoteCount++;
      if (hits.indexOf(w) < 0 && hits.length < 3) {
        hits.push(w);
      }
      if (sample.length === 0) {
        sample = oneLine(e.content, 42);
      }
    }
    for (const x of excerpts) {
      const w: string = hitWord(excerptText(x), theme.words);
      if (w.length === 0) {
        continue;
      }
      excerptCount++;
      if (hits.indexOf(w) < 0 && hits.length < 3) {
        hits.push(w);
      }
      if (sample.length === 0) {
        sample = oneLine(x.quoteText, 42);
      }
    }
    const total: number = quoteCount + excerptCount;
    if (total >= 2) {
      groups.push({
        id: theme.id,
        name: theme.name,
        count: total,
        quoteCount: quoteCount,
        excerptCount: excerptCount,
        hits: hits,
        sample: sample
      });
    }
  }
  // 命中多的在前；一样多时保持词表顺序（按下标兜底，不依赖引擎排序稳定性）
  const order: Map<string, number> = new Map<string, number>();
  THEMES.forEach((t: ThemeDef, i: number) => {
    order.set(t.id, i);
  });
  groups.sort((a: ThemeGroup, b: ThemeGroup): number => {
    if (b.count !== a.count) {
      return b.count - a.count;
    }
    return (order.get(a.id) ?? 0) - (order.get(b.id) ?? 0);
  });
  return groups;
}

/** 某个主题下的全部句子：按时间新的在前 */
export async function listThemeItems(themeId: string): Promise<ThemeItem[]> {
  const theme: ThemeDef | null = themeOf(themeId);
  if (theme === null) {
    return [];
  }
  const entries: EntryRow[] = await listEntriesByChip('全部');
  const excerpts: ExcerptRow[] = await listExcerpts();
  const items: ThemeItem[] = [];
  for (const e of entries) {
    if (hitWord(entryText(e), theme.words).length === 0) {
      continue;
    }
    const source: string = e.source ?? '';
    items.push({
      kind: 'entry',
      id: e.id,
      text: e.content,
      attribution: source.length > 0 ? source : displayTags(e.tags),
      badge: entryBadge(e.type),
      note: '',
      createdAt: e.createdAt,
      bookId: '',
      chapter: 0,
      paraIndex: 0
    });
  }
  for (const x of excerpts) {
    if (hitWord(excerptText(x), theme.words).length === 0) {
      continue;
    }
    items.push({
      kind: 'excerpt',
      id: x.id,
      text: x.quoteText,
      attribution: `《${x.bookTitle}》`,
      badge: '摘录',
      note: x.note ?? '',
      createdAt: x.createdAt,
      bookId: x.bookId,
      chapter: x.chapter,
      paraIndex: x.paraIndex
    });
  }
  items.sort((a: ThemeItem, b: ThemeItem): number => b.createdAt - a.createdAt);
  return items;
}
