/**
 * 轻量间隔回看仓库
 *
 * 只对「自己标了要记」的东西做回看：收藏的语录、已结案的待思。
 * 节奏是 3 天 → 7 天 → 21 天，三档走完就不再出现；点开看过后才顺延，
 * 错过不惩罚也不断签，到点没看的就留在待回看里。
 *
 * review 表只存进度，不复制内容：查询时 JOIN 源表，源条目删除、
 * 取消收藏或放回待思后，回看项自动失效（读取时顺手清理孤儿行）。
 */

import { relationalStore } from '@kit.ArkData';
import { db, newId } from './JianYiDb';
import { str, num } from './RowUtil';

const TABLE: string = 'review';
const DAY_MS: number = 24 * 60 * 60 * 1000;

/** 相隔天数：第 1 次 3 天、第 2 次 7 天、第 3 次 21 天 */
export const REVIEW_INTERVALS_DAYS: number[] = [3, 7, 21];
/** level 达到这个值表示三档走完，不再排期 */
export const REVIEW_DONE_LEVEL: number = 3;

export const REVIEW_SOURCE_ENTRY: string = 'entry';
export const REVIEW_SOURCE_THOUGHT: string = 'thought';

/** 到期待回看的一条（内容来自源表，extra 是出处或结案结论） */
export interface DueReview {
  reviewId: string;
  /** entry / thought */
  sourceType: string;
  sourceId: string;
  /** 已回看次数：0 表示还没回看过，第一次回看后变 1 */
  level: number;
  dueAt: number;
  content: string;
  /** 语录的出处；待思是结案结论（可能为空串） */
  extra: string;
  /** 语录来源类型：quote / snippet / note / thought */
  entryType: string;
}

/**
 * 给一个源条目排回看。
 * - 没有记录：新建，3 天后到期；
 * - 记录已在计划里（level < 3）：不动，避免重复结案 / 重复收藏打乱节奏；
 * - 三档已走完又再次被标记：从头再来，回到 3 天档。
 */
export async function markForReview(sourceType: string, sourceId: string): Promise<void> {
  const now: number = Date.now();
  const rs: relationalStore.ResultSet = await db().querySql(
    `SELECT id, level FROM review
     WHERE source_type = ? AND source_id = ? AND deleted_at IS NULL
     ORDER BY created_at DESC LIMIT 1`,
    [sourceType, sourceId]
  );
  let id: string = '';
  let level: number = 0;
  if (rs.goToNextRow()) {
    id = str(rs, 'id');
    level = num(rs, 'level');
  }
  rs.close();

  if (id.length > 0) {
    if (level < REVIEW_DONE_LEVEL) {
      return;
    }
    const row: relationalStore.ValuesBucket = {
      'level': 0,
      'due_at': now + REVIEW_INTERVALS_DAYS[0] * DAY_MS,
      'last_seen_at': null,
      'updated_at': now
    };
    const predicates = new relationalStore.RdbPredicates(TABLE);
    predicates.equalTo('id', id);
    await db().update(row, predicates);
    return;
  }

  const bucket: relationalStore.ValuesBucket = {
    'id': newId(),
    'source_type': sourceType,
    'source_id': sourceId,
    'level': 0,
    'due_at': now + REVIEW_INTERVALS_DAYS[0] * DAY_MS,
    'created_at': now,
    'updated_at': now
  };
  await db().insert(TABLE, bucket);
}

/** 源条目不再需要回看（取消收藏 / 放回待思 / 删除）：软删除排期 */
export async function dropReview(sourceType: string, sourceId: string): Promise<void> {
  const now: number = Date.now();
  await db().executeSql(
    `UPDATE review SET deleted_at = ?, updated_at = ?
     WHERE source_type = ? AND source_id = ? AND deleted_at IS NULL`,
    [now, now, sourceType, sourceId]
  );
}

/**
 * 「看过了」：顺延到下一档。
 * level 0 → 1 下次 7 天后；1 → 2 下次 21 天后；2 → 3 走完，不再出现。
 */
export async function advanceReview(reviewId: string): Promise<void> {
  const rs: relationalStore.ResultSet = await db().querySql(
    `SELECT level FROM review WHERE id = ? AND deleted_at IS NULL`,
    [reviewId]
  );
  let level: number = 0;
  let found: boolean = false;
  if (rs.goToNextRow()) {
    level = num(rs, 'level');
    found = true;
  }
  rs.close();
  if (!found) {
    return;
  }

  const now: number = Date.now();
  const next: number = level + 1;
  const dueAt: number = next < REVIEW_DONE_LEVEL
    ? now + REVIEW_INTERVALS_DAYS[next] * DAY_MS
    : now;
  const row: relationalStore.ValuesBucket = {
    'level': next,
    'due_at': dueAt,
    'last_seen_at': now,
    'updated_at': now
  };
  const predicates = new relationalStore.RdbPredicates(TABLE);
  predicates.equalTo('id', reviewId);
  await db().update(row, predicates);
}

/**
 * 补排期 / 清孤儿：老版本升级、从旧备份恢复后，已有收藏与已结案待思没有 review 行，
 * 这里按源表补齐（补齐的条目视为早已到期，直接进今天的回看卡）；
 * 源表里已取消收藏、已放回待思或已删除的排期退回惰性失效。
 */
async function syncReviewMarks(now: number): Promise<void> {
  await db().executeSql(
    `INSERT INTO review (id, source_type, source_id, level, due_at, created_at, updated_at)
     SELECT 'rv-' || lower(hex(randomblob(16))), 'entry', e.id, 0, ?, ?, ?
     FROM entry e
     WHERE e.deleted_at IS NULL AND e.favorite = 1
       AND NOT EXISTS (
         SELECT 1 FROM review r
         WHERE r.source_type = 'entry' AND r.source_id = e.id AND r.deleted_at IS NULL
       )`,
    [now, now, now]
  );
  await db().executeSql(
    `INSERT INTO review (id, source_type, source_id, level, due_at, created_at, updated_at)
     SELECT 'rv-' || lower(hex(randomblob(16))), 'thought', t.id, 0, ?, ?, ?
     FROM thought t
     WHERE t.deleted_at IS NULL AND t.status = 'archived'
       AND NOT EXISTS (
         SELECT 1 FROM review r
         WHERE r.source_type = 'thought' AND r.source_id = t.id AND r.deleted_at IS NULL
       )`,
    [now, now, now]
  );
  await db().executeSql(
    `UPDATE review SET deleted_at = ?, updated_at = ?
     WHERE deleted_at IS NULL AND (
       (source_type = 'entry' AND NOT EXISTS (
         SELECT 1 FROM entry e
         WHERE e.id = review.source_id AND e.deleted_at IS NULL AND e.favorite = 1
       ))
       OR
       (source_type = 'thought' AND NOT EXISTS (
         SELECT 1 FROM thought t
         WHERE t.id = review.source_id AND t.deleted_at IS NULL AND t.status = 'archived'
       ))
     )`,
    [now, now]
  );
}

/** 到期的回看条目，按到期时间从早到晚；最多返回 limit 条 */
export async function listDueReviews(now: number, limit: number): Promise<DueReview[]> {
  await syncReviewMarks(now);
  const rs: relationalStore.ResultSet = await db().querySql(
    `SELECT r.id AS review_id, r.source_type AS source_type, r.source_id AS source_id,
            r.level AS level, r.due_at AS due_at,
            e.content AS content, COALESCE(e.source, '') AS extra, e.type AS entry_type
     FROM review r
     JOIN entry e ON e.id = r.source_id
     WHERE r.deleted_at IS NULL AND r.level < ? AND r.due_at <= ?
       AND e.deleted_at IS NULL AND e.favorite = 1
     UNION ALL
     SELECT r.id AS review_id, r.source_type AS source_type, r.source_id AS source_id,
            r.level AS level, r.due_at AS due_at,
            t.content AS content, COALESCE(t.conclusion, '') AS extra, 'thought' AS entry_type
     FROM review r
     JOIN thought t ON t.id = r.source_id
     WHERE r.deleted_at IS NULL AND r.level < ? AND r.due_at <= ?
       AND t.deleted_at IS NULL AND t.status = 'archived'
     ORDER BY due_at ASC
     LIMIT ?`,
    [REVIEW_DONE_LEVEL, now, REVIEW_DONE_LEVEL, now, limit]
  );
  const list: DueReview[] = [];
  while (rs.goToNextRow()) {
    list.push({
      reviewId: str(rs, 'review_id'),
      sourceType: str(rs, 'source_type'),
      sourceId: str(rs, 'source_id'),
      level: num(rs, 'level'),
      dueAt: num(rs, 'due_at'),
      content: str(rs, 'content'),
      extra: str(rs, 'extra'),
      entryType: str(rs, 'entry_type')
    });
  }
  rs.close();
  return list;
}
