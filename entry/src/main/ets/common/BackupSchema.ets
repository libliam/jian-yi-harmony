/**
 * 简忆 · 备份表结构清单（导出 / 恢复共用）
 *
 * 单一事实来源：新增表或加列时，只改这里（以及 JianYiDb 的迁移段），
 * 全量 JSON 备份、CSV 分表、Markdown 汇总、从备份恢复都会自动带上。
 *
 * BACKUP_TABLES 的顺序即写入顺序：父表在前，habit_record 依赖 habit，放最后。
 * 恢复时按列白名单过滤，老版本备份缺的新列会走数据库默认值，多出来的未知列直接忽略。
 */

export interface TableDef {
  /** 数据库表名 */
  name: string;
  /** 中文名（文件名 / Markdown 标题用） */
  label: string;
  /** 当前 schema 的列白名单 */
  columns: string[];
}

export const BACKUP_TABLES: TableDef[] = [
  {
    name: 'entry',
    label: '语录',
    columns: ['id', 'type', 'content', 'source', 'url', 'tags', 'favorite', 'created_at', 'updated_at', 'deleted_at']
  },
  {
    name: 'todo',
    label: '待办',
    columns: [
      'id', 'title', 'note', 'bucket', 'due_at', 'priority', 'done', 'done_at', 'sort_order',
      'created_at', 'updated_at', 'deleted_at'
    ]
  },
  {
    name: 'thought',
    label: '想法',
    columns: [
      'id', 'content', 'status', 'think_count', 'last_thought_at', 'conclusion', 'created_at', 'updated_at',
      'deleted_at'
    ]
  },
  {
    name: 'habit',
    label: '习惯',
    columns: [
      'id', 'name', 'icon', 'period', 'target_times', 'remind_at', 'archived', 'created_at', 'updated_at',
      'deleted_at'
    ]
  },
  {
    name: 'mood',
    label: '心情',
    columns: ['id', 'date', 'level', 'note', 'tags', 'created_at', 'updated_at', 'deleted_at']
  },
  {
    name: 'event',
    label: '日程',
    columns: ['id', 'title', 'date', 'start_at', 'end_at', 'source', 'created_at', 'updated_at', 'deleted_at']
  },
  {
    name: 'book',
    label: '书籍',
    columns: [
      'id', 'title', 'author', 'file_path', 'format', 'cover_path', 'total_pages', 'last_chapter',
      'last_offset', 'percent', 'added_at', 'finished_at', 'purpose', 'created_at', 'updated_at', 'deleted_at'
    ]
  },
  {
    name: 'toc_mark',
    label: '目录重点',
    columns: [
      'id', 'book_id', 'entry_key', 'spine_index', 'title', 'created_at', 'updated_at', 'deleted_at'
    ]
  },
  {
    name: 'growth',
    label: '微光',
    columns: ['id', 'date', 'content', 'category', 'amount', 'unit', 'created_at', 'updated_at', 'deleted_at']
  },
  {
    name: 'excerpt',
    label: '阅读摘录',
    columns: [
      'id', 'book_id', 'book_title', 'chapter', 'para_index', 'quote_text', 'note', 'created_at',
      'updated_at', 'deleted_at'
    ]
  },
  {
    name: 'plan_rule',
    label: '重复提醒',
    columns: [
      'id', 'title', 'rule_type', 'days', 'all_day', 'remind_at', 'created_at', 'updated_at', 'deleted_at',
      'start_date', 'end_date'
    ]
  },
  {
    name: 'habit_record',
    label: '习惯打卡',
    columns: ['id', 'habit_id', 'date', 'done', 'note', 'updated_at']
  },
  {
    name: 'review',
    label: '回看排期',
    columns: [
      'id', 'source_type', 'source_id', 'level', 'due_at', 'last_seen_at', 'created_at', 'updated_at', 'deleted_at'
    ]
  }
];

/** 某张表的列白名单；未知表返回空数组 */
export function columnsOf(table: string): string[] {
  for (const def of BACKUP_TABLES) {
    if (def.name === table) {
      return def.columns;
    }
  }
  return [];
}

/** 中文名；未知表返回原名 */
export function labelOf(table: string): string {
  for (const def of BACKUP_TABLES) {
    if (def.name === table) {
      return def.label;
    }
  }
  return table;
}
