/**
 * 阅读摘录仓库
 *
 * 一次摘录 = 选中的原文 + 可选的一句感悟，同一条记录（用户定的形态，别拆成两张表）。
 * chapter / para_index 是回原文的锚点，阅读页据此定位并高亮那一段。
 *
 * 删除同样走软删除，与其它表一致，方便将来把「删掉」这个动作同步出去。
 */

import { relationalStore } from '@kit.ArkData';
import { db, newId } from './JianYiDb';
import { ExcerptRow } from './Models';
import { str, strOrNull, num } from './RowUtil';

const TABLE: string = 'excerpt';

export interface NewExcerpt {
  bookId: string;
  bookTitle: string;
  chapter: number;
  paraIndex: number;
  quoteText: string;
  note: string;
}

export async function addExcerpt(input: NewExcerpt): Promise<string> {
  const now: number = Date.now();
  const id: string = newId();
  const row: relationalStore.ValuesBucket = {
    'id': id,
    'book_id': input.bookId,
    'book_title': input.bookTitle,
    'chapter': input.chapter,
    'para_index': input.paraIndex,
    'quote_text': input.quoteText,
    // 只摘录不写想法时存 null，卡片据此决定要不要显示感悟区
    'note': input.note.trim().length > 0 ? input.note.trim() : null,
    'created_at': now,
    'updated_at': now
  };
  await db().insert(TABLE, row);
  return id;
}

/** 全部摘录，新的在前 */
export async function listExcerpts(): Promise<ExcerptRow[]> {
  const rs: relationalStore.ResultSet = await db().querySql(
    `SELECT * FROM excerpt WHERE deleted_at IS NULL ORDER BY created_at DESC`
  );
  return collect(rs);
}

/** 某本书的摘录，按书内顺序排（章节 + 段落），看书时按阅读顺序回看更顺 */
export async function listExcerptsByBook(bookId: string): Promise<ExcerptRow[]> {
  const rs: relationalStore.ResultSet = await db().querySql(
    `SELECT * FROM excerpt
     WHERE deleted_at IS NULL AND book_id = ?
     ORDER BY chapter ASC, para_index ASC`,
    [bookId]
  );
  return collect(rs);
}

export async function getExcerpt(id: string): Promise<ExcerptRow | null> {
  const rs: relationalStore.ResultSet = await db().querySql(
    `SELECT * FROM excerpt WHERE id = ? AND deleted_at IS NULL`,
    [id]
  );
  const row: ExcerptRow | null = rs.goToNextRow() ? mapExcerpt(rs) : null;
  rs.close();
  return row;
}

/** 只改感悟，原文与定位信息不动 */
export async function updateExcerptNote(id: string, note: string): Promise<void> {
  const row: relationalStore.ValuesBucket = {
    'note': note.trim().length > 0 ? note.trim() : null,
    'updated_at': Date.now()
  };
  const predicates = new relationalStore.RdbPredicates(TABLE);
  predicates.equalTo('id', id);
  await db().update(row, predicates);
}

export async function removeExcerpt(id: string): Promise<void> {
  const now: number = Date.now();
  const row: relationalStore.ValuesBucket = { 'deleted_at': now, 'updated_at': now };
  const predicates = new relationalStore.RdbPredicates(TABLE);
  predicates.equalTo('id', id);
  await db().update(row, predicates);
}

export async function countExcerpts(): Promise<number> {
  const rs: relationalStore.ResultSet = await db().querySql(
    `SELECT COUNT(*) AS c FROM excerpt WHERE deleted_at IS NULL`
  );
  const value: number = rs.goToNextRow() ? num(rs, 'c') : 0;
  rs.close();
  return value;
}

/** 摘录数量按书分组：书架卡片上显示「N 条摘录」用 */
export async function countExcerptsFor(bookId: string): Promise<number> {
  const rs: relationalStore.ResultSet = await db().querySql(
    `SELECT COUNT(*) AS c FROM excerpt WHERE deleted_at IS NULL AND book_id = ?`,
    [bookId]
  );
  const value: number = rs.goToNextRow() ? num(rs, 'c') : 0;
  rs.close();
  return value;
}

function collect(rs: relationalStore.ResultSet): ExcerptRow[] {
  const list: ExcerptRow[] = [];
  while (rs.goToNextRow()) {
    list.push(mapExcerpt(rs));
  }
  rs.close();
  return list;
}

function mapExcerpt(rs: relationalStore.ResultSet): ExcerptRow {
  return {
    id: str(rs, 'id'),
    bookId: str(rs, 'book_id'),
    bookTitle: str(rs, 'book_title'),
    chapter: num(rs, 'chapter'),
    paraIndex: num(rs, 'para_index'),
    quoteText: str(rs, 'quote_text'),
    note: strOrNull(rs, 'note'),
    createdAt: num(rs, 'created_at'),
    updatedAt: num(rs, 'updated_at'),
    deletedAt: null
  };
}
