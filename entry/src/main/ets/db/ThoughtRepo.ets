/**
 * 待思仓库
 *
 * 待思和待办最大的区别：它没有「完成」。只有「想清楚了」和「还在想」。
 * 所以状态只有 open / archived，归档动作由用户自己判断。
 */

import { relationalStore } from '@kit.ArkData';
import { db, newId } from './JianYiDb';
import { ThoughtRow, ThoughtStatus } from './Models';
import { str, num, numOrNull, strOrNull } from './RowUtil';
import { markForReview, dropReview, REVIEW_SOURCE_THOUGHT } from './ReviewRepo';

const TABLE: string = 'thought';

export async function addThought(content: string): Promise<string> {
  const now: number = Date.now();
  const id: string = newId();

  const row: relationalStore.ValuesBucket = {
    'id': id,
    'content': content,
    'status': ThoughtStatus.Open,
    'think_count': 0,
    'created_at': now,
    'updated_at': now
  };

  await db().insert(TABLE, row);
  return id;
}

export async function listThoughts(status: ThoughtStatus): Promise<ThoughtRow[]> {
  const predicates = new relationalStore.RdbPredicates(TABLE);
  predicates.isNull('deleted_at').equalTo('status', status);
  predicates.orderByDesc('created_at');

  const rs: relationalStore.ResultSet = await db().query(predicates);
  const list: ThoughtRow[] = [];

  while (rs.goToNextRow()) {
    list.push({
      id: str(rs, 'id'),
      content: str(rs, 'content'),
      status: str(rs, 'status') as ThoughtStatus,
      thinkCount: num(rs, 'think_count'),
      lastThoughtAt: numOrNull(rs, 'last_thought_at'),
      conclusion: strOrNull(rs, 'conclusion'),
      createdAt: num(rs, 'created_at'),
      updatedAt: num(rs, 'updated_at'),
      deletedAt: null
    });
  }
  rs.close();
  return list;
}

/** 全局搜索用：只搜未归档、未删除的待思 */
export async function searchThoughts(keyword: string): Promise<ThoughtRow[]> {
  const like: string = `%${keyword}%`;
  const rs: relationalStore.ResultSet = await db().querySql(
    `SELECT * FROM thought
     WHERE deleted_at IS NULL AND status = 'open' AND content LIKE ?
     ORDER BY created_at DESC LIMIT 30`,
    [like]
  );
  const list: ThoughtRow[] = [];
  while (rs.goToNextRow()) {
    list.push({
      id: str(rs, 'id'),
      content: str(rs, 'content'),
      status: str(rs, 'status') as ThoughtStatus,
      thinkCount: num(rs, 'think_count'),
      lastThoughtAt: numOrNull(rs, 'last_thought_at'),
      conclusion: strOrNull(rs, 'conclusion'),
      createdAt: num(rs, 'created_at'),
      updatedAt: num(rs, 'updated_at'),
      deletedAt: null
    });
  }
  rs.close();
  return list;
}

/** 结案表单回填用：按 id 取一条（含已归档，供查看/放回） */
export async function getThought(id: string): Promise<ThoughtRow | null> {
  const rs: relationalStore.ResultSet = await db().querySql(
    `SELECT * FROM thought WHERE id = ? AND deleted_at IS NULL`,
    [id]
  );
  let row: ThoughtRow | null = null;
  if (rs.goToNextRow()) {
    row = {
      id: str(rs, 'id'),
      content: str(rs, 'content'),
      status: str(rs, 'status') as ThoughtStatus,
      thinkCount: num(rs, 'think_count'),
      lastThoughtAt: numOrNull(rs, 'last_thought_at'),
      conclusion: strOrNull(rs, 'conclusion'),
      createdAt: num(rs, 'created_at'),
      updatedAt: num(rs, 'updated_at'),
      deletedAt: null
    };
  }
  rs.close();
  return row;
}

/**
 * 点开想过一次：「已想 5 次」就是这么来的。
 * 这个计数看着没用，其实是在帮你发现哪些念头反复出现、值得认真对待。
 */
export async function bumpThought(id: string): Promise<void> {
  const now: number = Date.now();
  await db().executeSql(
    `UPDATE thought SET think_count = think_count + 1, last_thought_at = ?, updated_at = ?
     WHERE id = ?`,
    [now, now, id]
  );
}

export async function updateThoughtContent(id: string, content: string): Promise<void> {
  const now: number = Date.now();
  const row: relationalStore.ValuesBucket = { 'content': content, 'updated_at': now };
  const predicates = new relationalStore.RdbPredicates(TABLE);
  predicates.equalTo('id', id);
  await db().update(row, predicates);
}

/**
 * 结案：归档时可选写一句结论。结论留空就存 NULL，只归档不写也行。
 * 归档后的待思仍在库里，只是从「在想的」移到「想明白的」。
 */
export async function archiveThought(id: string, conclusion: string): Promise<void> {
  const now: number = Date.now();
  const cleaned: string = conclusion.trim();
  const row: relationalStore.ValuesBucket = {
    'status': ThoughtStatus.Archived,
    'conclusion': cleaned.length > 0 ? cleaned : null,
    'updated_at': now
  };
  const predicates = new relationalStore.RdbPredicates(TABLE);
  predicates.equalTo('id', id);
  await db().update(row, predicates);
  // 想明白的待思进回看队列（3 天后第一次回看）
  await markForReview(REVIEW_SOURCE_THOUGHT, id);
}

/** 放回待思：重新开始想，旧结论清掉，避免和新的想法混在一起 */
export async function reopenThought(id: string): Promise<void> {
  const now: number = Date.now();
  const row: relationalStore.ValuesBucket = {
    'status': ThoughtStatus.Open,
    'conclusion': null,
    'updated_at': now
  };
  const predicates = new relationalStore.RdbPredicates(TABLE);
  predicates.equalTo('id', id);
  await db().update(row, predicates);
  await dropReview(REVIEW_SOURCE_THOUGHT, id);
}

export async function removeThought(id: string): Promise<void> {
  const now: number = Date.now();
  const row: relationalStore.ValuesBucket = { 'deleted_at': now, 'updated_at': now };
  const predicates = new relationalStore.RdbPredicates(TABLE);
  predicates.equalTo('id', id);
  await db().update(row, predicates);
  await dropReview(REVIEW_SOURCE_THOUGHT, id);
}
