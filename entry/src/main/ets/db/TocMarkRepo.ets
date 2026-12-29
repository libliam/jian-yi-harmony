/**
 * 目录重点仓库
 *
 * 一本书的目录里，用户标了星的那些项。只存目录项的稳定键（entry_key）、
 * 标题与当时的书脊位置；目录内容本身不复制（书重新解析后以目录为准）。
 * 软删除：取消星标写 deleted_at，重新标星复活同一行，不反复插新记录。
 */

import { relationalStore } from '@kit.ArkData';
import { db, newId } from './JianYiDb';
import { TocMarkRow } from './Models';
import { str, num, numOrNull } from './RowUtil';

const TABLE: string = 'toc_mark';

/** 某本书当前标了重点的目录项（未删除），按书脊位置排 */
export async function listTocMarks(bookId: string): Promise<TocMarkRow[]> {
  const rs: relationalStore.ResultSet = await db().querySql(
    `SELECT * FROM toc_mark WHERE book_id = ? AND deleted_at IS NULL
     ORDER BY spine_index ASC, created_at ASC`,
    [bookId]
  );
  const list: TocMarkRow[] = [];
  while (rs.goToNextRow()) {
    list.push({
      id: str(rs, 'id'),
      bookId: str(rs, 'book_id'),
      entryKey: str(rs, 'entry_key'),
      spineIndex: num(rs, 'spine_index'),
      title: str(rs, 'title'),
      createdAt: num(rs, 'created_at'),
      updatedAt: num(rs, 'updated_at'),
      deletedAt: numOrNull(rs, 'deleted_at')
    });
  }
  rs.close();
  return list;
}

/**
 * 标重点 / 取消重点。
 * 同一 entry_key 只会有一行（含已软删除的）；重新标星把旧行复活并刷新标题与位置。
 */
export async function setTocMark(
  bookId: string,
  entryKey: string,
  spineIndex: number,
  title: string,
  marked: boolean
): Promise<void> {
  const now: number = Date.now();
  const rs: relationalStore.ResultSet = await db().querySql(
    `SELECT id FROM toc_mark WHERE book_id = ? AND entry_key = ? ORDER BY created_at ASC LIMIT 1`,
    [bookId, entryKey]
  );
  let existingId: string | null = null;
  if (rs.goToNextRow()) {
    existingId = str(rs, 'id');
  }
  rs.close();

  if (marked) {
    if (existingId !== null) {
      await db().executeSql(
        `UPDATE toc_mark SET deleted_at = NULL, spine_index = ?, title = ?, updated_at = ? WHERE id = ?`,
        [spineIndex, title, now, existingId]
      );
    } else {
      const row: relationalStore.ValuesBucket = {
        'id': newId(),
        'book_id': bookId,
        'entry_key': entryKey,
        'spine_index': spineIndex,
        'title': title,
        'created_at': now,
        'updated_at': now
      };
      await db().insert(TABLE, row);
    }
  } else if (existingId !== null) {
    await db().executeSql(
      `UPDATE toc_mark SET deleted_at = ?, updated_at = ? WHERE id = ?`,
      [now, now, existingId]
    );
  }
}
