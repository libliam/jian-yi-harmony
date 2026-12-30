/**
 * 简忆 · 数据导出
 *
 * 四块能力：
 * 1. 月度成长小结导出：把 GrowthSummary 排成一份纯文本，存成 .txt
 * 2. 全量数据备份导出：按 BackupSchema 把全部 11 张表导成结构化 JSON，可被 DataImport 还原
 * 3. 分析用导出：每张表一个 .csv（中文列头、时间转可读格式）+ 一份可读 Markdown 总览
 * 4. Markdown 阅读库导出：语录按分类、摘录按书分文件（带 YAML front matter），可直接放进
 *    Obsidian / 思源等知识库
 *
 * 都用系统 DocumentViewPicker.save() 让用户选保存位置（不依赖 ShareKit，标准 SDK 可用）。
 * 流程：内容写应用沙箱临时文件 → picker.save 拿目标 URI → copyFile 过去。
 * 导出只读不写业务数据，用户拿到的文件含全部原文，隐私由用户自己保管。
 */

import { common } from '@kit.AbilityKit';
import { picker, fileIo } from '@kit.CoreFileKit';
import { relationalStore } from '@kit.ArkData';
import { db, DB_VERSION } from '../db/JianYiDb';
import { BACKUP_TABLES, labelOf } from './BackupSchema';
import { markBackupDone } from './BackupReminder';
import { GrowthSummary } from './GrowthAnalysis';
import { compareText, newCategoryText } from './GrowthAnalysis';
import { categoryLabel } from './GrowthTag';
import { GrowthRow } from '../db/Models';
import { MOOD_LABELS, priorityLabel } from './Theme';

export interface ExportResult {
  ok: boolean;
  message: string;
}

/** 一行原始数据：列名 → 值（string / number / null） */
type RowMap = Record<string, Object | null>;

interface BackupMeta {
  app: string;
  schemaVersion: number;
  exportedAt: string;
  exportedAtMs: number;
}

interface CsvCol {
  key: string;
  label: string;
}

interface CsvSpec {
  table: string;
  cols: CsvCol[];
}

interface OutFile {
  name: string;
  suffix: string;
  content: string;
}

/** 需要从毫秒时间戳转成可读时间的列（其余数字列保持原值） */
const TIME_COLS: string[] = [
  'created_at', 'updated_at', 'deleted_at', 'done_at', 'due_at', 'start_at', 'end_at',
  'last_thought_at', 'added_at', 'finished_at'
];

const WEEK_LABELS: string[] = ['', '周一', '周二', '周三', '周四', '周五', '周六', '周日'];

/** CSV 列定义：中文列头 + 原始字段名。顺序与 BackupSchema 保持一致 */
const CSV_SPECS: CsvSpec[] = [
  {
    table: 'entry',
    cols: [
      { key: 'id', label: '编号' }, { key: 'type', label: '类型' }, { key: 'content', label: '内容' },
      { key: 'source', label: '出处' }, { key: 'url', label: '链接' }, { key: 'tags', label: '标签' },
      { key: 'favorite', label: '收藏' }, { key: 'created_at', label: '创建时间' },
      { key: 'updated_at', label: '更新时间' }, { key: 'deleted_at', label: '删除时间' }
    ]
  },
  {
    table: 'todo',
    cols: [
      { key: 'id', label: '编号' }, { key: 'title', label: '标题' }, { key: 'note', label: '备注' },
      { key: 'bucket', label: '分段' }, { key: 'due_at', label: '截止时间' }, { key: 'priority', label: '优先级' },
      { key: 'done', label: '是否完成' }, { key: 'done_at', label: '完成时间' }, { key: 'sort_order', label: '排序' },
      { key: 'created_at', label: '创建时间' }, { key: 'updated_at', label: '更新时间' },
      { key: 'deleted_at', label: '删除时间' }
    ]
  },
  {
    table: 'thought',
    cols: [
      { key: 'id', label: '编号' }, { key: 'content', label: '内容' }, { key: 'status', label: '状态' },
      { key: 'conclusion', label: '结案结论' }, { key: 'think_count', label: '想过的次数' },
      { key: 'last_thought_at', label: '上次思考时间' },
      { key: 'created_at', label: '创建时间' }, { key: 'updated_at', label: '更新时间' },
      { key: 'deleted_at', label: '删除时间' }
    ]
  },
  {
    table: 'habit',
    cols: [
      { key: 'id', label: '编号' }, { key: 'name', label: '名称' }, { key: 'icon', label: '图标' },
      { key: 'period', label: '周期' }, { key: 'target_times', label: '每周目标次数' },
      { key: 'remind_at', label: '提醒时间' }, { key: 'archived', label: '是否归档' },
      { key: 'created_at', label: '创建时间' }, { key: 'updated_at', label: '更新时间' },
      { key: 'deleted_at', label: '删除时间' }
    ]
  },
  {
    table: 'habit_record',
    cols: [
      { key: 'id', label: '编号' }, { key: 'habit_id', label: '习惯编号' }, { key: 'date', label: '日期' },
      { key: 'done', label: '是否打卡' }, { key: 'note', label: '备注' }, { key: 'updated_at', label: '更新时间' }
    ]
  },
  {
    table: 'mood',
    cols: [
      { key: 'id', label: '编号' }, { key: 'date', label: '日期' }, { key: 'level', label: '心情等级' },
      { key: 'note', label: '备注' }, { key: 'tags', label: '标签' }, { key: 'created_at', label: '创建时间' },
      { key: 'updated_at', label: '更新时间' }, { key: 'deleted_at', label: '删除时间' }
    ]
  },
  {
    table: 'event',
    cols: [
      { key: 'id', label: '编号' }, { key: 'title', label: '标题' }, { key: 'date', label: '日期' },
      { key: 'start_at', label: '开始时间' }, { key: 'end_at', label: '结束时间' }, { key: 'source', label: '来源' },
      { key: 'created_at', label: '创建时间' }, { key: 'updated_at', label: '更新时间' },
      { key: 'deleted_at', label: '删除时间' }
    ]
  },
  {
    table: 'book',
    cols: [
      { key: 'id', label: '编号' }, { key: 'title', label: '书名' }, { key: 'author', label: '作者' },
      { key: 'file_path', label: '文件路径' }, { key: 'format', label: '格式' }, { key: 'cover_path', label: '封面路径' },
      { key: 'total_pages', label: '总页数' }, { key: 'last_chapter', label: '当前章节' },
      { key: 'last_offset', label: '章内位置' }, { key: 'percent', label: '阅读进度' },
      { key: 'added_at', label: '加入时间' }, { key: 'finished_at', label: '合上时间' },
      { key: 'purpose', label: '阅读目的' },
      { key: 'created_at', label: '创建时间' },
      { key: 'updated_at', label: '更新时间' }, { key: 'deleted_at', label: '删除时间' }
    ]
  },
  {
    table: 'toc_mark',
    cols: [
      { key: 'id', label: '编号' }, { key: 'book_id', label: '书籍编号' }, { key: 'entry_key', label: '目录项键' },
      { key: 'spine_index', label: '章节序号' }, { key: 'title', label: '目录项' },
      { key: 'created_at', label: '创建时间' }, { key: 'updated_at', label: '更新时间' },
      { key: 'deleted_at', label: '删除时间' }
    ]
  },
  {
    table: 'growth',
    cols: [
      { key: 'id', label: '编号' }, { key: 'date', label: '日期' }, { key: 'content', label: '内容' },
      { key: 'category', label: '分类' }, { key: 'amount', label: '数值' }, { key: 'unit', label: '单位' },
      { key: 'created_at', label: '创建时间' }, { key: 'updated_at', label: '更新时间' },
      { key: 'deleted_at', label: '删除时间' }
    ]
  },
  {
    table: 'excerpt',
    cols: [
      { key: 'id', label: '编号' }, { key: 'book_id', label: '书籍编号' }, { key: 'book_title', label: '书名' },
      { key: 'chapter', label: '章节序号' }, { key: 'para_index', label: '段落序号' },
      { key: 'quote_text', label: '原文' }, { key: 'note', label: '感悟' }, { key: 'created_at', label: '创建时间' },
      { key: 'updated_at', label: '更新时间' }, { key: 'deleted_at', label: '删除时间' }
    ]
  },
  {
    table: 'plan_rule',
    cols: [
      { key: 'id', label: '编号' }, { key: 'title', label: '标题' }, { key: 'rule_type', label: '规则类型' },
      { key: 'days', label: '重复日期' }, { key: 'all_day', label: '是否全天' }, { key: 'remind_at', label: '提醒时间' },
      { key: 'start_date', label: '开始日期' }, { key: 'end_date', label: '结束日期' },
      { key: 'created_at', label: '创建时间' }, { key: 'updated_at', label: '更新时间' },
      { key: 'deleted_at', label: '删除时间' }
    ]
  },
  {
    table: 'review',
    cols: [
      { key: 'id', label: '编号' }, { key: 'source_type', label: '来源类型' }, { key: 'source_id', label: '来源编号' },
      { key: 'level', label: '回看阶段' }, { key: 'due_at', label: '下次回看时间' },
      { key: 'last_seen_at', label: '上次回看时间' }, { key: 'created_at', label: '创建时间' },
      { key: 'updated_at', label: '更新时间' }, { key: 'deleted_at', label: '删除时间' }
    ]
  }
];

/** 导出月度成长小结（纯文本 .txt） */
export async function exportMonthlySummary(
  context: common.UIAbilityContext,
  summary: GrowthSummary,
  month: string,
  rows: GrowthRow[]
): Promise<ExportResult> {
  const lines: string[] = [];
  lines.push('简忆 · 月度成长小结');
  lines.push(`${month}`);
  lines.push('========================');
  lines.push('');
  lines.push(`本月留下 ${summary.monthCount} 点，${compareText(summary)}。`);
  lines.push(`连续记录 ${summary.streak} 天，累计 ${summary.total} 点。`);
  if (summary.totalMinutes > 0) {
    lines.push(`这个月记下的时长，合起来约 ${summary.totalMinutes} 分钟。`);
  }
  const fresh: string = newCategoryText(summary);
  if (fresh.length > 0) {
    lines.push(fresh + '。');
  }
  lines.push('');
  lines.push('—— 维度分布 ——');
  for (const item of summary.categories) {
    lines.push(`${item.name}：${item.count} 点`);
  }
  if (summary.topWords.length > 0) {
    lines.push('');
    lines.push('—— 常提到的 ——');
    lines.push(summary.topWords.join('、'));
  }
  lines.push('');
  lines.push('—— 本月记录 ——');
  for (const r of rows) {
    if (r.date.substring(0, 7) !== month) {
      continue;
    }
    const cat: string = categoryLabel(r.category);
    const amount: string = r.amount !== null && r.unit !== null ? `（${r.amount}${r.unit}）` : '';
    lines.push(`[${r.date}] ${cat}${amount}：${r.content}`);
  }
  lines.push('');
  lines.push('只把证据摆整齐，其余的留给你自己看。');
  return saveText(context, lines.join('\n'), `简忆-月度小结-${month}.txt`, '.txt');
}

/**
 * 导出全量数据备份（JSON，可被「从备份恢复」还原）。
 * 覆盖 BackupSchema 里的全部表（含阅读摘录、重复提醒），连同软删除标记一并保留，
 * 保证覆盖恢复能还原到导出那一刻的完整状态。
 */
/** 组装全量备份 JSON 文本（手动导出与自动本地备份共用同一份表清单与格式） */
export async function buildBackupJsonText(): Promise<string> {
  const now: number = Date.now();
  const payload: Record<string, Object> = {};
  const meta: BackupMeta = {
    app: '简忆',
    schemaVersion: DB_VERSION,
    exportedAt: formatDateTime(now),
    exportedAtMs: now
  };
  payload['meta'] = meta;
  for (const def of BACKUP_TABLES) {
    payload[def.name] = await queryAll(def.name);
  }
  return JSON.stringify(payload);
}

export async function exportAllData(context: common.UIAbilityContext): Promise<ExportResult> {
  try {
    const text: string = await buildBackupJsonText();
    const result: ExportResult = await saveText(context, text, `简忆-数据备份-${localStamp()}.json`, '.json');
    if (result.ok) {
      await markBackupDone(context);
    }
    return result;
  } catch (err) {
    return { ok: false, message: '读取数据时出错，导出取消。' };
  }
}

/**
 * 导出分析用数据：每张表一个 CSV（UTF-8，中文列头，时间列为 YYYY-MM-DD HH:mm）
 * + 一份 Markdown 总览。CSV / Markdown 只含未删除记录；要完整留档请用 JSON 备份。
 */
export async function exportAnalysisData(context: common.UIAbilityContext): Promise<ExportResult> {
  try {
    const stamp: string = localStamp();
    const data: Record<string, RowMap[]> = {};
    for (const def of BACKUP_TABLES) {
      data[def.name] = await queryAll(def.name);
    }
    const files: OutFile[] = [];
    for (const spec of CSV_SPECS) {
      files.push({
        name: `简忆-${labelOf(spec.table)}-${stamp}.csv`,
        suffix: '.csv',
        content: buildCsv(spec, rowsOf(data, spec.table))
      });
    }
    files.push({
      name: `简忆-数据总览-${stamp}.md`,
      suffix: '.md',
      content: buildMarkdown(data)
    });
    return saveFiles(context, files);
  } catch (err) {
    return { ok: false, message: '读取数据时出错，导出取消。' };
  }
}

interface MDGroup {
  title: string;
  rows: RowMap[];
}

/**
 * 导出 Markdown 阅读库：语录按主分类（第一个标签，无标签归「未分类」）、
 * 摘录按书分文件；文件名清洗掉 Windows 非法字符，重名自动加序号。
 */
export async function exportReadingMarkdown(context: common.UIAbilityContext): Promise<ExportResult> {
  try {
    const entries: RowMap[] = [];
    const entryRows: RowMap[] = await queryAll('entry');
    for (const r of entryRows) {
      if (isAlive(r) && s(r, 'type') === 'quote') {
        entries.push(r);
      }
    }
    const excerpts: RowMap[] = [];
    const excerptRows: RowMap[] = await queryAll('excerpt');
    for (const r of excerptRows) {
      if (isAlive(r)) {
        excerpts.push(r);
      }
    }
    if (entries.length === 0 && excerpts.length === 0) {
      return { ok: false, message: '还没有语录或摘录，暂时没有可导出的内容。' };
    }
    const files: OutFile[] = buildReadingVault(entries, excerpts);
    return saveFiles(context, files);
  } catch (err) {
    return { ok: false, message: '读取数据时出错，导出取消。' };
  }
}

function buildReadingVault(entries: RowMap[], excerpts: RowMap[]): OutFile[] {
  const files: OutFile[] = [];
  const used: string[] = [];
  const stamp: string = localStamp();
  const now: string = formatDateTime(Date.now());

  // 语录按主分类分组，组内按写下的时间从早到晚
  entries.sort((a: RowMap, b: RowMap): number => n(a, 'created_at') - n(b, 'created_at'));
  const groups: MDGroup[] = [];
  for (const r of entries) {
    const tags: string[] = tagList(s(r, 'tags'));
    const cat: string = tags.length > 0 ? tags[0] : '未分类';
    let found: MDGroup | null = null;
    for (const g of groups) {
      if (g.title === cat) {
        found = g;
        break;
      }
    }
    if (found === null) {
      found = { title: cat, rows: [] };
      groups.push(found);
    }
    found.rows.push(r);
  }
  for (const g of groups) {
    const base: string = uniqueFileName(`简忆-语录-${fileSafe(g.title)}`, used);
    const yamlTags: string[] = ['简忆', '语录', yamlTag(g.title)];
    const lines: string[] = [];
    lines.push('---');
    lines.push(`title: ${base}`);
    lines.push(`tags: [${yamlTags.join(', ')}]`);
    lines.push(`created: ${stamp}`);
    lines.push('---');
    lines.push('');
    lines.push(`# 简忆 · 语录 · ${g.title}`);
    lines.push('');
    lines.push(`> 共 ${g.rows.length} 条，导出于 ${now}。`);
    lines.push('');
    for (const r of g.rows) {
      lines.push('---');
      lines.push('');
      lines.push(quoteBlock(s(r, 'content')));
      lines.push('');
      const meta: string[] = [];
      const source: string = s(r, 'source');
      if (source.length > 0) {
        meta.push(`出处：${source}`);
      }
      const tags: string[] = tagList(s(r, 'tags'));
      if (tags.length > 0) {
        meta.push(`标签：${tags.join(' · ')}`);
      }
      if (n(r, 'favorite') === 1) {
        meta.push('收藏');
      }
      const day: string = dayOf(r, 'created_at');
      if (day.length > 0) {
        meta.push(day);
      }
      if (meta.length > 0) {
        lines.push(meta.join(' · '));
      }
      lines.push('');
    }
    files.push({ name: `${base}.md`, suffix: '.md', content: lines.join('\n') });
  }

  // 摘录按书分组，组内按章节 / 段落顺序（与书里阅读顺序一致）
  const exRows: RowMap[] = excerpts.slice();
  exRows.sort((a: RowMap, b: RowMap): number => {
    const c1: number = n(a, 'chapter') - n(b, 'chapter');
    if (c1 !== 0) {
      return c1;
    }
    const c2: number = n(a, 'para_index') - n(b, 'para_index');
    if (c2 !== 0) {
      return c2;
    }
    return n(a, 'created_at') - n(b, 'created_at');
  });
  const bookGroups: MDGroup[] = [];
  for (const r of exRows) {
    const book: string = s(r, 'book_title').length > 0 ? s(r, 'book_title') : '未知书目';
    let found: MDGroup | null = null;
    for (const g of bookGroups) {
      if (g.title === book) {
        found = g;
        break;
      }
    }
    if (found === null) {
      found = { title: book, rows: [] };
      bookGroups.push(found);
    }
    found.rows.push(r);
  }
  bookGroups.sort((a: MDGroup, b: MDGroup): number => a.title < b.title ? -1 : (a.title > b.title ? 1 : 0));
  for (const g of bookGroups) {
    const safeBook: string = fileSafe(g.title);
    const base: string = uniqueFileName(`简忆-摘录-${safeBook}`, used);
    const yamlTags: string[] = ['简忆', '摘录', yamlTag(g.title)];
    const lines: string[] = [];
    lines.push('---');
    lines.push(`title: ${base}`);
    lines.push(`tags: [${yamlTags.join(', ')}]`);
    lines.push(`created: ${stamp}`);
    lines.push('---');
    lines.push('');
    lines.push(`# 简忆 · 摘录 · 《${g.title}》`);
    lines.push('');
    lines.push(`> 共 ${g.rows.length} 条摘录，导出于 ${now}。`);
    lines.push('');
    for (const r of g.rows) {
      lines.push('---');
      lines.push('');
      lines.push(quoteBlock(s(r, 'quote_text')));
      lines.push('');
      const note: string = s(r, 'note');
      if (note.length > 0) {
        lines.push(`感悟：${note}`);
        lines.push('');
      }
      const meta: string[] = [];
      const chapter: number = n(r, 'chapter') + 1;
      if (chapter > 0) {
        meta.push(`第 ${chapter} 章`);
      }
      const day: string = dayOf(r, 'created_at');
      if (day.length > 0) {
        meta.push(day);
      }
      if (meta.length > 0) {
        lines.push(meta.join(' · '));
      }
      lines.push('');
    }
    files.push({ name: `${base}.md`, suffix: '.md', content: lines.join('\n') });
  }
  return files;
}

/** 标签串 ",哲思,自然," → ['哲思', '自然'] */
function tagList(raw: string): string[] {
  const out: string[] = [];
  const parts: string[] = raw.split(',');
  for (const p of parts) {
    const t: string = p.trim();
    if (t.length > 0 && out.indexOf(t) < 0) {
      out.push(t);
    }
  }
  return out;
}

/** 正文转 Markdown 引用块，多行各自加 "> " 前缀 */
function quoteBlock(text: string): string {
  const out: string[] = [];
  const lines: string[] = text.split('\n');
  for (const line of lines) {
    out.push(line.length > 0 ? `> ${line}` : '>');
  }
  return out.join('\n');
}

/** 去掉 Windows / 常见文件系统非法字符，压成单行，限制长度 */
function fileSafe(raw: string): string {
  const cleaned: string = raw.replace(/[\\/:*?"<>|]/g, '_').replace(/\s+/g, ' ').trim();
  if (cleaned.length === 0) {
    return '未命名';
  }
  return cleaned.length > 40 ? cleaned.substring(0, 40) : cleaned;
}

/** YAML 行内数组里的单值：去掉会破坏语法的字符 */
function yamlTag(raw: string): string {
  return raw.replace(/[\[\],{}:]/g, ' ').replace(/\s+/g, ' ').trim();
}

/** 同批导出内重名自动加 -2 / -3；返回不带扩展名的文件名 */
function uniqueFileName(base: string, used: string[]): string {
  let name: string = base;
  let i: number = 2;
  while (used.indexOf(name) >= 0) {
    name = `${base}-${i}`;
    i++;
  }
  used.push(name);
  return name;
}

/** 读一张表的所有列（导出场景只读，不改业务数据） */
async function queryAll(table: string): Promise<RowMap[]> {
  const rs: relationalStore.ResultSet = await db().querySql(`SELECT * FROM ${table}`);
  const rows: RowMap[] = [];
  while (rs.goToNextRow()) {
    const row: RowMap = {};
    const cols: string[] = rs.getColumnNames();
    for (const col of cols) {
      const idx: number = rs.getColumnIndex(col);
      const type: relationalStore.ColumnType = rs.getColumnTypeSync(idx);
      if (type === relationalStore.ColumnType.INTEGER) {
        row[col] = rs.getLong(idx);
      } else if (type === relationalStore.ColumnType.REAL) {
        row[col] = rs.getDouble(idx);
      } else if (type === relationalStore.ColumnType.NULL) {
        row[col] = null;
      } else {
        row[col] = rs.getString(idx);
      }
    }
    rows.push(row);
  }
  rs.close();
  return rows;
}

/* ───────────── CSV ───────────── */

function buildCsv(spec: CsvSpec, rows: RowMap[]): string {
  const lines: string[] = [];
  const heads: string[] = [];
  for (const c of spec.cols) {
    heads.push(csvEscape(c.label));
  }
  lines.push(heads.join(','));
  for (const row of rows) {
    if (!isAlive(row)) {
      continue;
    }
    const cells: string[] = [];
    for (const c of spec.cols) {
      cells.push(csvCell(row[c.key], c.key));
    }
    lines.push(cells.join(','));
  }
  return lines.join('\r\n') + '\r\n';
}

function csvCell(v: Object | null | undefined, key: string): string {
  if (v === null || v === undefined) {
    return '';
  }
  if (typeof v === 'number') {
    const num: number = v as number;
    if (TIME_COLS.indexOf(key) >= 0) {
      return csvEscape(formatDateTime(num));
    }
    return `${num}`;
  }
  if (typeof v === 'string') {
    return csvEscape(v as string);
  }
  return '';
}

function csvEscape(text: string): string {
  if (text.indexOf(',') >= 0 || text.indexOf('"') >= 0 || text.indexOf('\n') >= 0 || text.indexOf('\r') >= 0) {
    return '"' + text.split('"').join('""') + '"';
  }
  return text;
}

/* ───────────── Markdown 总览 ───────────── */

function buildMarkdown(data: Record<string, RowMap[]>): string {
  const lines: string[] = [];
  lines.push('# 简忆 · 数据总览');
  lines.push('');
  lines.push(`导出时间：${formatDateTime(Date.now())}`);
  lines.push('');
  lines.push('只含未删除的记录；完整数据（含删除标记）请用 JSON 备份。');
  lines.push('');
  lines.push('| 数据 | 条数 |');
  lines.push('|---|---|');
  for (const def of BACKUP_TABLES) {
    lines.push(`| ${def.label} | ${aliveOf(data, def.name).length} |`);
  }
  lines.push('');
  appendEntries(lines, aliveOf(data, 'entry'));
  appendExcerpts(lines, aliveOf(data, 'excerpt'));
  appendGrowth(lines, aliveOf(data, 'growth'));
  appendTodos(lines, aliveOf(data, 'todo'));
  appendThoughts(lines, aliveOf(data, 'thought'));
  appendHabits(lines, aliveOf(data, 'habit'), rowsOf(data, 'habit_record'));
  appendMoods(lines, aliveOf(data, 'mood'));
  appendEvents(lines, aliveOf(data, 'event'));
  appendPlanRules(lines, aliveOf(data, 'plan_rule'));
  appendBooks(lines, aliveOf(data, 'book'));
  return lines.join('\n') + '\n';
}

function appendEntries(lines: string[], rows: RowMap[]): void {
  if (rows.length === 0) {
    return;
  }
  lines.push('## 语录');
  lines.push('');
  for (const r of rows) {
    const extra: string[] = [];
    const src: string = s(r, 'source');
    if (src.length > 0) {
      extra.push(`出处：${src}`);
    }
    const tags: string = s(r, 'tags');
    if (tags.length > 0) {
      extra.push(`标签：${tags}`);
    }
    const tail: string = extra.length > 0 ? `（${extra.join('；')}）` : '';
    lines.push(`- ${dayOf(r, 'created_at')} · [${entryTypeLabel(s(r, 'type'))}] ${s(r, 'content')}${tail}`);
  }
  lines.push('');
}

function appendExcerpts(lines: string[], rows: RowMap[]): void {
  if (rows.length === 0) {
    return;
  }
  lines.push('## 阅读摘录');
  lines.push('');
  for (const r of rows) {
    const note: string = s(r, 'note');
    const tail: string = note.length > 0 ? ` —— ${note}` : '';
    lines.push(
      `- ${dayOf(r, 'created_at')} · 《${s(r, 'book_title')}》第 ${n(r, 'chapter') + 1} 章：「${s(r, 'quote_text')}」${tail}`
    );
  }
  lines.push('');
}

function appendGrowth(lines: string[], rows: RowMap[]): void {
  if (rows.length === 0) {
    return;
  }
  lines.push('## 微光');
  lines.push('');
  for (const r of rows) {
    const rawCat: string = s(r, 'category');
    const cat: string = categoryLabel(rawCat.length > 0 ? rawCat : null);
    const amount: number = n(r, 'amount');
    const unit: string = s(r, 'unit');
    const tail: string = unit.length > 0 ? `（${amount} ${unit}）` : '';
    lines.push(`- ${s(r, 'date')} · [${cat}] ${s(r, 'content')}${tail}`);
  }
  lines.push('');
}

function appendTodos(lines: string[], rows: RowMap[]): void {
  if (rows.length === 0) {
    return;
  }
  lines.push('## 待办');
  lines.push('');
  const undone: RowMap[] = [];
  const done: RowMap[] = [];
  for (const r of rows) {
    if (n(r, 'done') === 1) {
      done.push(r);
    } else {
      undone.push(r);
    }
  }
  if (undone.length > 0) {
    lines.push('### 未完成');
    lines.push('');
    for (const r of undone) {
      lines.push(`- [ ] ${todoLine(r)}`);
    }
    lines.push('');
  }
  if (done.length > 0) {
    lines.push('### 已完成');
    lines.push('');
    for (const r of done) {
      lines.push(`- [x] ${todoLine(r)}`);
    }
    lines.push('');
  }
}

function todoLine(r: RowMap): string {
  const extra: string[] = [];
  extra.push(s(r, 'bucket') === 'later' ? '长期' : '今日');
  if (n(r, 'priority') > 0) {
    extra.push(`优先级 ${priorityLabel(n(r, 'priority'))}`);
  }
  const due: Object | null = r['due_at'];
  if (typeof due === 'number') {
    extra.push(`截止 ${formatDateTime(due as number)}`);
  }
  const note: string = s(r, 'note');
  const tail: string = note.length > 0 ? ` —— ${note}` : '';
  return `${s(r, 'title')}（${extra.join('，')}）${tail}`;
}

function appendThoughts(lines: string[], rows: RowMap[]): void {
  if (rows.length === 0) {
    return;
  }
  lines.push('## 想法');
  lines.push('');
  for (const r of rows) {
    const status: string = s(r, 'status') === 'archived' ? '已归档' : '待想';
    const count: number = n(r, 'think_count');
    const idea: string = count > 0 ? `（想过 ${count} 次）` : '';
    const conclusion: string = s(r, 'conclusion');
    const done: string = conclusion.length > 0 ? ` → 想明白了：${conclusion}` : '';
    lines.push(`- ${dayOf(r, 'created_at')} · [${status}] ${s(r, 'content')}${idea}${done}`);
  }
  lines.push('');
}

function appendHabits(lines: string[], habits: RowMap[], records: RowMap[]): void {
  const aliveRecs: RowMap[] = [];
  for (const r of records) {
    if (isAlive(r)) {
      aliveRecs.push(r);
    }
  }
  if (habits.length === 0 && aliveRecs.length === 0) {
    return;
  }
  const names: Record<string, string> = {};
  for (const h of habits) {
    names[s(h, 'id')] = s(h, 'name');
  }
  if (habits.length > 0) {
    lines.push('## 习惯');
    lines.push('');
    for (const h of habits) {
      const hid: string = s(h, 'id');
      let count: number = 0;
      for (const rec of aliveRecs) {
        if (s(rec, 'habit_id') === hid && n(rec, 'done') === 1) {
          count++;
        }
      }
      const period: string = s(h, 'period') === 'weekly'
        ? `每周目标 ${n(h, 'target_times')} 次` : '每天';
      const remind: string = s(h, 'remind_at');
      const parts: string[] = [period];
      if (remind.length > 0) {
        parts.push(`提醒 ${remind}`);
      }
      parts.push(`累计打卡 ${count} 次`);
      if (n(h, 'archived') === 1) {
        parts.push('已归档');
      }
      lines.push(`- ${s(h, 'name')}（${parts.join('，')}）`);
    }
    lines.push('');
  }
  if (aliveRecs.length > 0) {
    lines.push('## 习惯打卡');
    lines.push('');
    const sorted: RowMap[] = aliveRecs.slice();
    sorted.sort((a: RowMap, b: RowMap) => s(b, 'date').localeCompare(s(a, 'date')));
    for (const rec of sorted) {
      const name: string = names[s(rec, 'habit_id')] ?? '已删除的习惯';
      const note: string = s(rec, 'note');
      const tail: string = note.length > 0 ? `（${note}）` : '';
      lines.push(`- ${s(rec, 'date')} ${name}：${n(rec, 'done') === 1 ? '已打卡' : '未打卡'}${tail}`);
    }
    lines.push('');
  }
}

function appendMoods(lines: string[], rows: RowMap[]): void {
  if (rows.length === 0) {
    return;
  }
  lines.push('## 心情');
  lines.push('');
  const sorted: RowMap[] = rows.slice();
  sorted.sort((a: RowMap, b: RowMap) => s(b, 'date').localeCompare(s(a, 'date')));
  for (const r of sorted) {
    const level: number = n(r, 'level');
    const label: string = level >= 1 && level <= MOOD_LABELS.length ? MOOD_LABELS[level - 1] : `${level}`;
    const extra: string[] = [];
    const note: string = s(r, 'note');
    if (note.length > 0) {
      extra.push(note);
    }
    const tags: string = s(r, 'tags');
    if (tags.length > 0) {
      extra.push(`标签：${tags}`);
    }
    const tail: string = extra.length > 0 ? `（${extra.join('；')}）` : '';
    lines.push(`- ${s(r, 'date')} · ${label}${tail}`);
  }
  lines.push('');
}

function appendEvents(lines: string[], rows: RowMap[]): void {
  if (rows.length === 0) {
    return;
  }
  lines.push('## 日程');
  lines.push('');
  const sorted: RowMap[] = rows.slice();
  sorted.sort((a: RowMap, b: RowMap) => s(a, 'date').localeCompare(s(b, 'date')) || n(a, 'start_at') - n(b, 'start_at'));
  for (const r of sorted) {
    const time: string = timeOf(n(r, 'start_at'));
    const end: string = timeOf(n(r, 'end_at'));
    const span: string = end.length > 0 ? `${time}–${end}` : time;
    lines.push(`- ${s(r, 'date')} ${span} ${s(r, 'title')}`);
  }
  lines.push('');
}

function appendPlanRules(lines: string[], rows: RowMap[]): void {
  if (rows.length === 0) {
    return;
  }
  lines.push('## 重复提醒');
  lines.push('');
  for (const r of rows) {
    const type: string = s(r, 'rule_type');
    const days: string = s(r, 'days');
    const parts: string[] = [ruleDaysText(type, days)];
    parts.push(n(r, 'all_day') === 1 ? '全天' : `提醒 ${s(r, 'remind_at')}`);
    const start: string = s(r, 'start_date');
    const end: string = s(r, 'end_date');
    if (start.length > 0 && end.length > 0) {
      parts.push(`生效 ${start} 至 ${end}`);
    } else if (start.length > 0) {
      parts.push(`${start} 起生效`);
    } else if (end.length > 0) {
      parts.push(`生效至 ${end}`);
    }
    lines.push(`- ${s(r, 'title')}（${parts.join('，')}）`);
  }
  lines.push('');
}

function appendBooks(lines: string[], rows: RowMap[]): void {
  if (rows.length === 0) {
    return;
  }
  lines.push('## 书籍');
  lines.push('');
  for (const r of rows) {
    const author: string = s(r, 'author');
    const pct: number = Math.round(n(r, 'percent') * 100);
    const head: string = author.length > 0 ? `《${s(r, 'title')}》 ${author}` : `《${s(r, 'title')}》`;
    const closed: string = n(r, 'finished_at') > 0 ? ' · 已合上' : '';
    const rawPurpose: string = s(r, 'purpose').replace(/\s+/g, ' ').trim();
    const purpose: string = rawPurpose.length > 40 ? `${rawPurpose.substring(0, 40)}…` : rawPurpose;
    const aim: string = purpose.length > 0 ? ` · 阅读目的：${purpose}` : '';
    lines.push(`- ${head} · 已读 ${pct}% · 第 ${n(r, 'last_chapter') + 1} 章${closed}${aim}`);
  }
  lines.push('');
}

/* ───────────── 通用小工具 ───────────── */

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

function formatDateTime(ms: number): string {
  if (ms <= 0) {
    return '';
  }
  const d: Date = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ` +
    `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

function timeOf(ms: number): string {
  if (ms <= 0) {
    return '';
  }
  const d: Date = new Date(ms);
  return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

/** 本地日期 YYYY-MM-DD（文件名 / 导出时间用，不用 UTC 避免跨日偏差） */
function localStamp(): string {
  const d: Date = new Date();
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

function isAlive(row: RowMap): boolean {
  const del: Object | null | undefined = row['deleted_at'];
  return del === null || del === undefined;
}

function rowsOf(data: Record<string, RowMap[]>, table: string): RowMap[] {
  const rows: RowMap[] | undefined = data[table];
  return rows === undefined ? [] : rows;
}

function aliveOf(data: Record<string, RowMap[]>, table: string): RowMap[] {
  const out: RowMap[] = [];
  for (const r of rowsOf(data, table)) {
    if (isAlive(r)) {
      out.push(r);
    }
  }
  return out;
}

function s(row: RowMap, key: string): string {
  const v: Object | null | undefined = row[key];
  if (v === null || v === undefined) {
    return '';
  }
  if (typeof v === 'string') {
    return v as string;
  }
  if (typeof v === 'number') {
    return `${v as number}`;
  }
  return '';
}

function n(row: RowMap, key: string): number {
  const v: Object | null | undefined = row[key];
  if (typeof v === 'number') {
    return v as number;
  }
  return 0;
}

function dayOf(row: RowMap, key: string): string {
  const ms: number = n(row, key);
  const text: string = formatDateTime(ms);
  return text.length >= 10 ? text.substring(0, 10) : text;
}

function entryTypeLabel(type: string): string {
  if (type === 'quote') {
    return '语录';
  }
  if (type === 'snippet') {
    return '剪藏';
  }
  if (type === 'note') {
    return '手记';
  }
  return type;
}

function ruleDaysText(ruleType: string, days: string): string {
  const raw: string[] = days.split(',');
  const parts: string[] = [];
  for (const item of raw) {
    const d: number = Number(item);
    if (Number.isNaN(d)) {
      continue;
    }
    if (ruleType === 'week_days') {
      if (d >= 1 && d <= 7) {
        parts.push(WEEK_LABELS[d]);
      }
    } else {
      parts.push(`${d} 号`);
    }
  }
  const body: string = parts.length > 0 ? parts.join('、') : days;
  return ruleType === 'week_days' ? `每周 ${body}` : `每月 ${body}`;
}

/* ───────────── 文件保存 ───────────── */

/** 写沙箱临时文件 → 系统保存选择器 → 复制到用户选的位置 */
async function saveText(
  context: common.UIAbilityContext,
  content: string,
  fileName: string,
  suffix: string
): Promise<ExportResult> {
  const tmpDir: string = `${context.filesDir}/export`;
  try {
    fileIo.mkdirSync(tmpDir, true);
  } catch (err) {
    // 目录已存在
  }
  const tmp: string = `${tmpDir}/export_${Date.now()}${suffix}`;
  let file: fileIo.File | null = null;
  try {
    file = fileIo.openSync(tmp, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    fileIo.writeSync(file.fd, content);
  } catch (err) {
    if (file !== null) {
      fileIo.closeSync(file);
    }
    return { ok: false, message: '写入临时文件失败。' };
  }
  fileIo.closeSync(file);

  try {
    const options: picker.DocumentSaveOptions = {
      newFileNames: [fileName],
      fileSuffixChoices: [suffix]
    };
    const savePicker = new picker.DocumentViewPicker(context);
    const uris: string[] = await savePicker.save(options);
    if (uris.length === 0) {
      return { ok: false, message: '没有选择保存位置。' };
    }
    const src: fileIo.File = fileIo.openSync(tmp, fileIo.OpenMode.READ_ONLY);
    const dst: fileIo.File = fileIo.openSync(uris[0], fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    fileIo.copyFileSync(src.fd, dst.fd);
    fileIo.closeSync(src);
    fileIo.closeSync(dst);
    return { ok: true, message: '已保存到你选的位置。' };
  } catch (err) {
    return { ok: false, message: '保存失败，请换个位置重试。' };
  }
}

/** 一次保存多个文件（分析数据导出用）：一次选目录，按 newFileNames 顺序逐个写入 */
async function saveFiles(context: common.UIAbilityContext, files: OutFile[]): Promise<ExportResult> {
  const tmpDir: string = `${context.filesDir}/export`;
  try {
    fileIo.mkdirSync(tmpDir, true);
  } catch (err) {
    // 目录已存在
  }
  const stamp: number = Date.now();
  const tmps: string[] = [];
  const names: string[] = [];
  for (let i = 0; i < files.length; i++) {
    const tmp: string = `${tmpDir}/export_${stamp}_${i}${files[i].suffix}`;
    let file: fileIo.File | null = null;
    try {
      file = fileIo.openSync(tmp, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      fileIo.writeSync(file.fd, files[i].content);
      fileIo.closeSync(file);
      tmps.push(tmp);
      names.push(files[i].name);
    } catch (err) {
      if (file !== null) {
        try {
          fileIo.closeSync(file);
        } catch (e) {
          // 忽略关闭失败
        }
      }
      return { ok: false, message: '写入临时文件失败。' };
    }
  }

  try {
    const options: picker.DocumentSaveOptions = { newFileNames: names };
    const savePicker = new picker.DocumentViewPicker(context);
    const uris: string[] = await savePicker.save(options);
    if (uris.length === 0) {
      return { ok: false, message: '没有选择保存位置。' };
    }
    let saved: number = 0;
    const total: number = uris.length < tmps.length ? uris.length : tmps.length;
    for (let i = 0; i < total; i++) {
      let src: fileIo.File | null = null;
      let dst: fileIo.File | null = null;
      try {
        src = fileIo.openSync(tmps[i], fileIo.OpenMode.READ_ONLY);
        dst = fileIo.openSync(uris[i], fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
        fileIo.copyFileSync(src.fd, dst.fd);
        saved++;
      } catch (err) {
        // 单个文件失败不影响其余
      } finally {
        if (src !== null) {
          fileIo.closeSync(src);
        }
        if (dst !== null) {
          fileIo.closeSync(dst);
        }
      }
    }
    if (saved === 0) {
      return { ok: false, message: '保存失败，请换个位置重试。' };
    }
    return { ok: true, message: `已保存 ${saved} 个文件到你选的位置。` };
  } catch (err) {
    return { ok: false, message: '保存失败，请换个位置重试。' };
  }
}
