/**
 * 重复提醒规则仓库（计划页）
 *
 * 一条规则 = 「每月 1、15 号」或「每周一、四」做某件事。
 * 规则只存一行，是否命中某天在查询时现算——不展开落库，改一次规则不用改几十行。
 *
 * 日期用 'YYYY-MM-DD' 字符串（和 event 一致），周几按 ISO：1=周一 … 7=周日。
 */

import { relationalStore } from '@kit.ArkData';
import { db, newId } from './JianYiDb';
import { PlanRuleRow, PlanRuleType } from './Models';
import { str, strOrNull, num } from './RowUtil';

const TABLE: string = 'plan_rule';

export async function addPlanRule(
  title: string,
  ruleType: PlanRuleType,
  days: string,
  allDay: number,
  remindAt: string | null,
  startDate: string | null,
  endDate: string | null
): Promise<string> {
  const now: number = Date.now();
  const id: string = newId();
  const row: relationalStore.ValuesBucket = {
    'id': id,
    'title': title,
    'rule_type': ruleType,
    'days': days,
    'all_day': allDay,
    'remind_at': remindAt,
    'start_date': startDate,
    'end_date': endDate,
    'created_at': now,
    'updated_at': now
  };
  await db().insert(TABLE, row);
  return id;
}

export async function listPlanRules(): Promise<PlanRuleRow[]> {
  const predicates = new relationalStore.RdbPredicates(TABLE);
  predicates.isNull('deleted_at');
  predicates.orderByAsc('created_at');
  const rs: relationalStore.ResultSet = await db().query(predicates);
  const list: PlanRuleRow[] = [];
  while (rs.goToNextRow()) {
    list.push(mapRule(rs));
  }
  rs.close();
  return list;
}

export async function getPlanRule(id: string): Promise<PlanRuleRow | null> {
  const predicates = new relationalStore.RdbPredicates(TABLE);
  predicates.equalTo('id', id).isNull('deleted_at');
  const rs: relationalStore.ResultSet = await db().query(predicates);
  let row: PlanRuleRow | null = null;
  if (rs.goToNextRow()) {
    row = mapRule(rs);
  }
  rs.close();
  return row;
}

export async function updatePlanRule(
  id: string,
  title: string,
  ruleType: PlanRuleType,
  days: string,
  allDay: number,
  remindAt: string | null,
  startDate: string | null,
  endDate: string | null
): Promise<void> {
  const row: relationalStore.ValuesBucket = {
    'title': title,
    'rule_type': ruleType,
    'days': days,
    'all_day': allDay,
    'remind_at': remindAt,
    'start_date': startDate,
    'end_date': endDate,
    'updated_at': Date.now()
  };
  const predicates = new relationalStore.RdbPredicates(TABLE);
  predicates.equalTo('id', id);
  await db().update(row, predicates);
}

export async function removePlanRule(id: string): Promise<void> {
  const row: relationalStore.ValuesBucket = {
    'deleted_at': Date.now(),
    'updated_at': Date.now()
  };
  const predicates = new relationalStore.RdbPredicates(TABLE);
  predicates.equalTo('id', id);
  await db().update(row, predicates);
}

/**
 * 提醒时刻解析。remind_at 存 'HH:mm' 逗号串（全天可多选时刻，如 09:00,12:00,18:00）；
 * 旧数据只有一个 'HH:mm'，这里一并兼容。返回按时间升序、已去重。
 */
export function parseRemindTimes(remindAt: string | null): string[] {
  if (remindAt === null || remindAt.length === 0) {
    return [];
  }
  const parts: string[] = remindAt.split(',');
  const out: string[] = [];
  for (let i: number = 0; i < parts.length; i++) {
    const t: string = parts[i].trim();
    if (t.length > 0 && out.indexOf(t) < 0) {
      out.push(t);
    }
  }
  out.sort();
  return out;
}

/** 'YYYY-MM-DD' → ISO 周几（1=周一 … 7=周日） */
export function isoWeekdayOf(dateStr: string): number {
  const parts: string[] = dateStr.split('-');
  const d: Date = new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]));
  const day: number = d.getDay();
  return day === 0 ? 7 : day;
}

/** 规则是否命中某天。allDay=0 时调用方用 remindAt 排时间。生效区间两端都可空；'YYYY-MM-DD' 字典序即时间序。 */
export function ruleHits(rule: PlanRuleRow, dateStr: string): boolean {
  // 先过生效区间：空端 = 不限，两端都空 = 永久（兼容旧规则）
  if (rule.startDate !== null && rule.startDate.length > 0 && dateStr < rule.startDate) {
    return false;
  }
  if (rule.endDate !== null && rule.endDate.length > 0 && dateStr > rule.endDate) {
    return false;
  }
  const parts: string[] = dateStr.split('-');
  const dayOfMonth: number = Number(parts[2]);
  const key: number = rule.ruleType === PlanRuleType.MonthDays ? dayOfMonth : isoWeekdayOf(dateStr);
  const values: string[] = rule.days.split(',');
  for (let i: number = 0; i < values.length; i++) {
    if (Number(values[i]) === key) {
      return true;
    }
  }
  return false;
}

/** 一条规则在 [fromDate, toDate] 内命中的日期（字典序即时间序，'YYYY-MM-DD' 可直接比较） */
export function ruleDatesInRange(rule: PlanRuleRow, fromDate: string, toDate: string): string[] {
  const parts: string[] = fromDate.split('-');
  const cursor: Date = new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]));
  const endParts: string[] = toDate.split('-');
  const end: number = new Date(Number(endParts[0]), Number(endParts[1]) - 1, Number(endParts[2])).getTime();
  const out: string[] = [];
  while (cursor.getTime() <= end) {
    const y: number = cursor.getFullYear();
    const m: number = cursor.getMonth() + 1;
    const d: number = cursor.getDate();
    const dateStr: string = `${y}-${m < 10 ? '0' : ''}${m}-${d < 10 ? '0' : ''}${d}`;
    if (ruleHits(rule, dateStr)) {
      out.push(dateStr);
    }
    cursor.setDate(d + 1);
  }
  return out;
}

function mapRule(rs: relationalStore.ResultSet): PlanRuleRow {
  const typeText: string = str(rs, 'rule_type');
  return {
    id: str(rs, 'id'),
    title: str(rs, 'title'),
    ruleType: typeText === 'week_days' ? PlanRuleType.WeekDays : PlanRuleType.MonthDays,
    days: str(rs, 'days'),
    allDay: num(rs, 'all_day'),
    remindAt: strOrNull(rs, 'remind_at'),
    startDate: strOrNull(rs, 'start_date'),
    endDate: strOrNull(rs, 'end_date'),
    createdAt: num(rs, 'created_at'),
    updatedAt: num(rs, 'updated_at'),
    deletedAt: null
  };
}
