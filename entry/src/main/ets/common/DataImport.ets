/**
 * 简忆 · 从备份恢复（换机 / 误删找回）
 *
 * 只认 DataExport.exportAllData 产出的 JSON（含 BackupSchema 里各表的数组）。
 * 两种恢复方式：
 * - 合并（merge）：保留当前库，只补当前库里没有的记录（按主键 id 判重），绝不删现有数据；
 * - 覆盖（overwrite）：先清空当前库全部表，再把备份完整写回（含软删除标记），换机时用。
 *
 * 写入按 BackupSchema 的列白名单过滤：老备份缺的新列走默认值，多出的未知列忽略；
 * 整次恢复在一个事务里，任何一步出错整体回滚，不会留下半套数据。
 * 恢复完成后刷新全局界面，并按恢复后的数据重排待办 / 习惯 / 日程 / 重复提醒的系统通知。
 */

import { common } from '@kit.AbilityKit';
import { picker, fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { relationalStore } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { db } from '../db/JianYiDb';
import { BACKUP_TABLES, TableDef } from './BackupSchema';
import { bumpRevision } from './Bus';
import {
  syncTodoSummaryReminder, syncHabitReminder, publishEventReminder, syncPlanRuleReminders,
  cancelHabitReminder, cancelEventReminder, cancelPlanRuleReminders
} from './BizReminder';
import { HabitPeriod, PlanRuleType } from '../db/Models';
import { refreshWidgets } from './WidgetBridge';

const DOMAIN: number = 0x0000;
const TAG: string = 'DataImport';
/** 备份文件上限 50 MB：全量文本数据远小于此，超过多半是选错了文件 */
const MAX_BACKUP_BYTES: number = 50 * 1024 * 1024;

export const RESTORE_MERGE: string = 'merge';
export const RESTORE_OVERWRITE: string = 'overwrite';

type RowMap = Record<string, Object | null>;

export interface BackupData {
  exportedAt: string;
  schemaVersion: number;
  tables: Record<string, RowMap[]>;
}

export interface PickResult {
  /** 用户取消选择（不算错误） */
  cancelled: boolean;
  ok: boolean;
  message: string;
  text: string;
}

export interface BackupParse {
  ok: boolean;
  message: string;
  data: BackupData | null;
}

export interface RestoreResult {
  ok: boolean;
  message: string;
  inserted: number;
  skipped: number;
}

interface InsertSql {
  text: string;
  args: relationalStore.ValueType[];
}

/** 打开系统文件选择器选一个 .json 备份并读出文本；用户取消时 cancelled=true */
export async function pickBackupText(context: common.UIAbilityContext): Promise<PickResult> {
  const options: picker.DocumentSelectOptions = {
    fileSuffixFilters: ['.json'],
    maxSelectNumber: 1
  };
  let uris: string[];
  try {
    const viewPicker = new picker.DocumentViewPicker(context);
    uris = await viewPicker.select(options);
  } catch (err) {
    return { cancelled: true, ok: false, message: '', text: '' };
  }
  if (uris.length === 0) {
    return { cancelled: true, ok: false, message: '', text: '' };
  }
  const uri: string = uris[0];
  try {
    const stat: fileIo.Stat = fileIo.statSync(uri);
    if (stat.size <= 0) {
      return { cancelled: false, ok: false, message: '这个备份文件是空的。', text: '' };
    }
    if (stat.size > MAX_BACKUP_BYTES) {
      return { cancelled: false, ok: false, message: '备份文件超过 50 MB，无法导入。', text: '' };
    }
    const buf: ArrayBuffer = new ArrayBuffer(stat.size);
    const file: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    try {
      fileIo.readSync(file.fd, buf);
    } finally {
      fileIo.closeSync(file);
    }
    const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
    const text: string = decoder.decodeWithStream(new Uint8Array(buf));
    return { cancelled: false, ok: true, message: '', text: text };
  } catch (err) {
    return { cancelled: false, ok: false, message: '读取文件失败，请重试。', text: '' };
  }
}

/** 校验并解析备份 JSON；不是简忆备份或结构不对时给出可读原因 */
export function parseBackup(text: string): BackupParse {
  let raw: Object;
  try {
    raw = JSON.parse(text) as Object;
  } catch (err) {
    return { ok: false, message: '这不是有效的 JSON 文件。', data: null };
  }
  if (raw === null || raw === undefined || typeof raw !== 'object') {
    return { ok: false, message: '这不是有效的简忆备份文件。', data: null };
  }
  const root: Record<string, Object | null> = raw as Record<string, Object | null>;

  const tables: Record<string, RowMap[]> = {};
  let knownTables: number = 0;
  for (const def of BACKUP_TABLES) {
    const val: Object | null | undefined = root[def.name];
    if (val === null || val === undefined || !Array.isArray(val)) {
      continue;
    }
    knownTables++;
    const list: Object[] = val as Object[];
    const rows: RowMap[] = [];
    for (const item of list) {
      if (item !== null && typeof item === 'object') {
        rows.push(item as RowMap);
      }
    }
    tables[def.name] = rows;
  }
  if (knownTables === 0) {
    return { ok: false, message: '这不是简忆导出的备份文件（没有可识别的数据表）。', data: null };
  }

  let exportedAt: string = '';
  let schemaVersion: number = 0;
  const metaVal: Object | null | undefined = root['meta'];
  if (metaVal !== null && metaVal !== undefined && typeof metaVal === 'object') {
    const meta: Record<string, Object | null> = metaVal as Record<string, Object | null>;
    const ex: Object | null | undefined = meta['exportedAt'];
    if (typeof ex === 'string') {
      exportedAt = ex as string;
    }
    const sv: Object | null | undefined = meta['schemaVersion'];
    if (typeof sv === 'number') {
      schemaVersion = sv as number;
    }
  }
  return { ok: true, message: '', data: { exportedAt, schemaVersion, tables } };
}

/** 备份内容的可读摘要（确认弹窗里展示） */
export function summarizeBackup(data: BackupData): string {
  const parts: string[] = [];
  let total: number = 0;
  for (const def of BACKUP_TABLES) {
    const rows: RowMap[] | undefined = data.tables[def.name];
    const count: number = rows === undefined ? 0 : rows.length;
    if (count > 0) {
      parts.push(`${def.label} ${count}`);
      total += count;
    }
  }
  const head: string = data.exportedAt.length > 0 ? `备份时间 ${data.exportedAt}，` : '';
  const body: string = parts.length > 0 ? `共 ${total} 条记录（${parts.join('、')}）` : '备份里没有记录';
  return `${head}${body}。`;
}

/** 执行恢复：merge 只补缺，overwrite 先清空再写回；整个过程在一个事务里 */
export async function restoreBackup(
  context: common.Context,
  data: BackupData,
  mode: string
): Promise<RestoreResult> {
  const s: relationalStore.RdbStore = db();
  const overwrite: boolean = mode === RESTORE_OVERWRITE;

  // 覆盖前先把现有的习惯 / 日程 / 重复提醒通知取消，避免旧通知继续响
  if (overwrite) {
    await cancelAllReminders(context);
  }

  // 计数基准必须在事务外取：实测事务内的 querySql 看不到未提交的写入，
  // 提交后再统计差值才准（merge 看增量，overwrite 从 0 起算）
  const baseline: Record<string, number> = {};
  for (const def of BACKUP_TABLES) {
    baseline[def.name] = overwrite ? 0 : await countRows(s, def.name);
  }

  try {
    s.beginTransaction();
    if (overwrite) {
      for (const def of BACKUP_TABLES) {
        await s.executeSql(`DELETE FROM ${def.name}`);
      }
    }
    for (const def of BACKUP_TABLES) {
      const rows: RowMap[] | undefined = data.tables[def.name];
      if (rows === undefined || rows.length === 0) {
        continue;
      }
      let habitIds: Set<string> | null = null;
      if (def.name === 'habit_record') {
        habitIds = await loadHabitIds(s);
      }
      for (const row of rows) {
        if (def.name === 'habit_record' && habitIds !== null) {
          const hid: Object | null | undefined = row['habit_id'];
          if (typeof hid !== 'string' || !habitIds.has(hid as string)) {
            // 所属习惯不在库里：跳过，避免外键失败拖垮整次恢复
            continue;
          }
        }
        const sql: InsertSql | null = buildInsert(def, row);
        if (sql === null) {
          continue;
        }
        try {
          await s.executeSql(sql.text, sql.args);
        } catch (err) {
          // 单行数据不合约束（如缺必填列）：跳过这一行，不拖垮整次恢复
          hilog.warn(DOMAIN, TAG, 'skip bad row in %{public}s: %{public}s', def.name, JSON.stringify(err));
        }
      }
    }
    s.commit();
  } catch (err) {
    try {
      s.rollBack();
    } catch (e) {
      // 回滚失败也继续返回错误
    }
    const e: BusinessError = err as BusinessError;
    return { ok: false, message: `恢复失败，已回滚，原数据未动：${e.message}`, inserted: 0, skipped: 0 };
  }

  let inserted: number = 0;
  let skipped: number = 0;
  for (const def of BACKUP_TABLES) {
    const rows: RowMap[] | undefined = data.tables[def.name];
    if (rows === undefined || rows.length === 0) {
      continue;
    }
    const after: number = await countRows(s, def.name);
    const added: number = after - baseline[def.name];
    inserted += added;
    skipped += rows.length - added;
  }

  bumpRevision();
  await resyncReminders(context);
  return { ok: true, message: '', inserted: inserted, skipped: skipped };
}

function buildInsert(def: TableDef, row: RowMap): InsertSql | null {
  const keys: string[] = Object.keys(row);
  const cols: string[] = [];
  const marks: string[] = [];
  const args: relationalStore.ValueType[] = [];
  for (const col of def.columns) {
    if (keys.indexOf(col) < 0) {
      continue;
    }
    const v: Object | null | undefined = row[col];
    if (v === null || v === undefined) {
      cols.push(col);
      marks.push('NULL');
    } else if (typeof v === 'string') {
      cols.push(col);
      marks.push('?');
      args.push(v as string);
    } else if (typeof v === 'number') {
      cols.push(col);
      marks.push('?');
      args.push(v as number);
    } else if (typeof v === 'boolean') {
      cols.push(col);
      marks.push('?');
      args.push((v as boolean) ? 1 : 0);
    }
    // 其他类型（嵌套对象 / 数组）不是合法列值，直接忽略这一列
  }
  if (cols.length === 0) {
    return null;
  }
  const text: string = `INSERT OR IGNORE INTO ${def.name} (${cols.join(',')}) VALUES (${marks.join(',')})`;
  return { text, args };
}

async function countRows(s: relationalStore.RdbStore, table: string): Promise<number> {
  const rs: relationalStore.ResultSet = await s.querySql(`SELECT COUNT(*) AS c FROM ${table}`);
  let count: number = 0;
  while (rs.goToNextRow()) {
    count = rs.getLong(0);
  }
  rs.close();
  return count;
}

async function loadHabitIds(s: relationalStore.RdbStore): Promise<Set<string>> {
  const ids: Set<string> = new Set<string>();
  const rs: relationalStore.ResultSet = await s.querySql('SELECT id FROM habit');
  while (rs.goToNextRow()) {
    ids.add(rs.getString(0));
  }
  rs.close();
  return ids;
}

/** 覆盖恢复前取消现有全部业务提醒（待办汇总在恢复后由 syncTodoSummaryReminder 重算） */
async function cancelAllReminders(context: common.Context): Promise<void> {
  try {
    const habits: relationalStore.ResultSet = await db().querySql('SELECT id FROM habit');
    while (habits.goToNextRow()) {
      await cancelHabitReminder(context, habits.getString(0));
    }
    habits.close();
    const events: relationalStore.ResultSet = await db().querySql('SELECT id FROM event');
    while (events.goToNextRow()) {
      await cancelEventReminder(context, events.getString(0));
    }
    events.close();
    const rules: relationalStore.ResultSet = await db().querySql('SELECT id FROM plan_rule');
    while (rules.goToNextRow()) {
      await cancelPlanRuleReminders(context, rules.getString(0));
    }
    rules.close();
  } catch (err) {
    hilog.warn(DOMAIN, TAG, 'cancelAllReminders failed: %{public}s', JSON.stringify(err));
  }
}

/** 恢复后按库里的数据重排系统提醒；任何失败只记日志，不影响恢复结果 */
async function resyncReminders(context: common.Context): Promise<void> {
  try {
    await syncTodoSummaryReminder(context);
  } catch (err) {
    hilog.warn(DOMAIN, TAG, 'syncTodoSummaryReminder failed: %{public}s', JSON.stringify(err));
  }
  // 恢复后桌面卡片跟着换成新数据
  refreshWidgets(context).catch((): void => {
  });
  try {
    const habits: relationalStore.ResultSet =
      await db().querySql('SELECT id, name, period, remind_at FROM habit WHERE deleted_at IS NULL AND archived = 0');
    while (habits.goToNextRow()) {
      const id: string = habits.getString(0);
      const name: string = habits.getString(1);
      const periodRaw: string = habits.getString(2);
      const remind: string | null = habits.isColumnNull(3) ? null : habits.getString(3);
      const period: HabitPeriod = periodRaw === 'weekly' ? HabitPeriod.Weekly : HabitPeriod.Daily;
      await syncHabitReminder(context, id, name, period, remind === null ? '' : remind);
    }
    habits.close();
  } catch (err) {
    hilog.warn(DOMAIN, TAG, 'resync habits failed: %{public}s', JSON.stringify(err));
  }
  try {
    const events: relationalStore.ResultSet =
      await db().querySql('SELECT id, title, start_at FROM event WHERE deleted_at IS NULL');
    while (events.goToNextRow()) {
      const id: string = events.getString(0);
      const title: string = events.getString(1);
      const startAt: number = events.getLong(2);
      await publishEventReminder(context, id, title, startAt);
    }
    events.close();
  } catch (err) {
    hilog.warn(DOMAIN, TAG, 'resync events failed: %{public}s', JSON.stringify(err));
  }
  try {
    const rules: relationalStore.ResultSet = await db().querySql(
      'SELECT id, title, rule_type, days, remind_at, start_date, end_date FROM plan_rule WHERE deleted_at IS NULL'
    );
    while (rules.goToNextRow()) {
      const id: string = rules.getString(0);
      const title: string = rules.getString(1);
      const typeRaw: string = rules.getString(2);
      const days: string = rules.getString(3);
      const remindAt: string | null = rules.isColumnNull(4) ? null : rules.getString(4);
      const startDate: string | null = rules.isColumnNull(5) ? null : rules.getString(5);
      const endDate: string | null = rules.isColumnNull(6) ? null : rules.getString(6);
      const type: PlanRuleType = typeRaw === 'week_days' ? PlanRuleType.WeekDays : PlanRuleType.MonthDays;
      await syncPlanRuleReminders(context, id, title, type, days, remindAt, startDate, endDate);
    }
    rules.close();
  } catch (err) {
    hilog.warn(DOMAIN, TAG, 'resync plan rules failed: %{public}s', JSON.stringify(err));
  }
}
