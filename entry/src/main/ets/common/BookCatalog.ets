/**
 * 简忆 · 书籍目录解析（阅读页与独立目录页共用）
 *
 * 把 Reader Kit 解析出的 catalog 列表映射到书脊下标，供阅读页跳章、目录页浏览。
 * 目录项映射不到书脊（href 写法怪异）时 spineIndex 记 -1：目录仍显示，点了不跳。
 *
 * 目录页不重新开解析器：Reader Kit 同一本书在阅读页还占着句柄，
 * 打开目录页前阅读页把构建好的目录放进 session，目录页直接取，快且不冲突。
 * session 是进程内临时快照，不落盘，重启即失效；取不到时目录页再自行解析兜底。
 */

import { bookParser } from '@kit.ReaderKit';
import { BookRow } from '../db/Models';
import { handlerFor } from './BookImport';

/** 一条目录：name 层级、对应书脊、锚点 domPos */
export interface CatalogEntry {
  /** 稳定唯一键：存目录重点用；由 href 派生，同 href 重复时追加序号 */
  key: string;
  name: string;
  level: number;
  /** 对应书脊下标；< 0 表示定位不到，点了不跳 */
  spineIndex: number;
  domPos: string;
}

/** 打开目录页时的目录快照 */
export interface CatalogSession {
  bookId: string;
  entries: CatalogEntry[];
  currentChapter: number;
  totalPages: number;
}

let session: CatalogSession | null = null;

export function setCatalogSession(s: CatalogSession): void {
  session = s;
}

export function getCatalogSession(): CatalogSession | null {
  return session;
}

/** 从已打开的解析器构建目录；解析失败返回空数组，不影响正文阅读 */
export function catalogFromHandler(handler: bookParser.BookParserHandler): CatalogEntry[] {
  const entries: CatalogEntry[] = [];
  try {
    const items: bookParser.CatalogItem[] = handler.getCatalogList();
    const spines: bookParser.SpineItem[] = handler.getSpineList();
    const used: Set<string> = new Set();
    for (let i = 0; i < items.length; i++) {
      const item: bookParser.CatalogItem = items[i];
      const href: string = item.href ?? '';
      const resource: string = item.resourceFile ?? '';
      let domPos: string = '';
      if (href.length > 0) {
        try {
          domPos = handler.getDomPosByCatalogHref(href);
        } catch (e) {
          domPos = '';
        }
      }
      const name: string = item.catalogName.length > 0 ? item.catalogName : `第 ${i + 1} 节`;
      let key: string = href.length > 0 ? href : `name:${name}`;
      if (used.has(key)) {
        key = `${key}|${i}`;
      }
      used.add(key);
      entries.push({
        key: key,
        name: name,
        level: item.catalogLevel ?? 0,
        spineIndex: spineIndexFor(resource, href, spines),
        domPos: domPos
      });
    }
  } catch (e) {
    // 目录解析失败不影响正文阅读，只是目录为空
  }
  return entries;
}

/** 兜底：自己开解析器读目录（正常路径不会走到，除非 session 丢失） */
export async function loadBookCatalog(book: BookRow): Promise<CatalogEntry[]> {
  const handler: bookParser.BookParserHandler | null = await handlerFor(book);
  if (handler === null) {
    return [];
  }
  return catalogFromHandler(handler);
}

/** 目录 href 与 spine.href 匹配：先精确、再去掉 ./ ../ 前缀、最后比文件名 */
function spineIndexFor(resource: string, href: string, spines: bookParser.SpineItem[]): number {
  const target: string = resource.length > 0 ? resource : href;
  if (target.length === 0 || spines.length === 0) {
    return -1;
  }
  for (let i = 0; i < spines.length; i++) {
    if (spines[i].href === target) {
      return spines[i].index;
    }
  }
  const norm: string = normalizeHref(target);
  for (let i = 0; i < spines.length; i++) {
    if (normalizeHref(spines[i].href) === norm) {
      return spines[i].index;
    }
  }
  const base: string = norm.substring(norm.lastIndexOf('/') + 1);
  if (base.length > 0) {
    for (let i = 0; i < spines.length; i++) {
      if (normalizeHref(spines[i].href).endsWith(base)) {
        return spines[i].index;
      }
    }
  }
  return -1;
}

function normalizeHref(href: string): string {
  const hash: number = href.indexOf('#');
  let s: string = hash >= 0 ? href.substring(0, hash) : href;
  while (s.startsWith('../') || s.startsWith('./')) {
    s = s.startsWith('../') ? s.substring(3) : s.substring(2);
  }
  return s;
}
