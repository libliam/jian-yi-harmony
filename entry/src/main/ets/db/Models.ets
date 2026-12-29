/**
 * 简忆 · 数据模型
 *
 * 设计原则：
 * 1. 所有表都有 id / created_at / updated_at / deleted_at —— 为将来的端云同步留位置
 * 2. id 用 UUID，不用自增。两台设备各自生成不会撞
 * 3. 时间是毫秒时间戳（INTEGER）；只有「按天」语义的字段用 'YYYY-MM-DD' 字符串
 * 4. 删除一律软删除（deleted_at 置位），查询时统一过滤 deleted_at IS NULL
 */

/** 记忆条目类型：语录 / 剪藏 / 手记（共用一张表） */
export enum EntryType {
  Quote = 'quote',
  Snippet = 'snippet',
  Note = 'note'
}

/** 待办所在的分段：今日 / 长期 */
export enum TodoBucket {
  Today = 'today',
  Later = 'later'
}

/** 优先级：0 低 / 1 中 / 2 高 */
export enum Priority {
  Low = 0,
  Mid = 1,
  High = 2
}

/** 习惯周期 */
export enum HabitPeriod {
  Daily = 'daily',
  Weekly = 'weekly'
}

/** 想法状态：待想 / 已归档 */
export enum ThoughtStatus {
  Open = 'open',
  Archived = 'archived'
}

/** 所有表的公共字段 */
export interface BaseRow {
  id: string;
  createdAt: number;
  updatedAt: number;
  /** null 表示未删除；有值表示删除时间 */
  deletedAt: number | null;
}

/** 记忆条目：语录、剪藏、手记 */
export interface EntryRow extends BaseRow {
  type: EntryType;
  /** 正文；剪藏时只存前 2000 字摘要 */
  content: string;
  /** 出处，如「梭罗《瓦尔登湖》」 */
  source: string | null;
  /** 原文链接，仅剪藏有 */
  url: string | null;
  /** 逗号分隔的标签，如「哲思,自然」 */
  tags: string | null;
  favorite: number;
}

/** 待办 */
export interface TodoRow extends BaseRow {
  title: string;
  note: string | null;
  bucket: TodoBucket;
  /** 截止时间戳，长期待办可为 null */
  dueAt: number | null;
  priority: Priority;
  done: number;
  doneAt: number | null;
  /** 长期清单定期上浮时用 */
  sortOrder: number;
}

/** 待思 */
export interface ThoughtRow extends BaseRow {
  content: string;
  status: ThoughtStatus;
  /** 点开想过几次 */
  thinkCount: number;
  lastThoughtAt: number | null;
  /** 结案时写下的一句结论；null 表示没写或还在想 */
  conclusion: string | null;
}

/** 习惯 */
export interface HabitRow extends BaseRow {
  name: string;
  icon: string | null;
  period: HabitPeriod;
  /** 每周目标次数；daily 恒为 7 */
  targetTimes: number;
  /** 'HH:mm'，为空表示不提醒 */
  remindAt: string | null;
  archived: number;
}

/**
 * 打卡记录
 * 注意：这里没有「当前连续天数」。连续天数必须查询时现算，
 * 因为一旦落库，漏打/补打就会让它变成错的。
 */
export interface HabitRecordRow {
  id: string;
  habitId: string;
  /** 'YYYY-MM-DD' */
  date: string;
  done: number;
  note: string | null;
  updatedAt: number;
}

/** 心情 */
export interface MoodRow extends BaseRow {
  /** 'YYYY-MM-DD' */
  date: string;
  /** 1 低落 → 5 明亮 */
  level: number;
  note: string | null;
  tags: string | null;
}

/** 重复提醒规则类型：每月几号 / 每周几 */
export enum PlanRuleType {
  MonthDays = 'month_days',
  WeekDays = 'week_days'
}

/**
 * 重复提醒规则（计划页）。一条规则在查询时展开成若干天的待办，不落每一行。
 * days 存逗号分隔数字：month_days 为 1-31 的日期号；week_days 为 1-7（1=周一，7=周日）。
 */
export interface PlanRuleRow extends BaseRow {
  title: string;
  ruleType: PlanRuleType;
  days: string;
  /** 1 = 全天；0 = 在 remindAt 时刻提醒 */
  allDay: number;
  /** 'HH:mm'，allDay=1 时为 null */
  remindAt: string | null;
  /** 生效区间起日 'YYYY-MM-DD'；null = 不设起点（永久或只设终点） */
  startDate: string | null;
  /** 生效区间止日 'YYYY-MM-DD'；null = 不设终点。两端都 null = 永久重复 */
  endDate: string | null;
}

/** 日程时间块（计划页） */
export interface EventRow extends BaseRow {
  title: string;
  /** 'YYYY-MM-DD' */
  date: string;
  startAt: number;
  endAt: number | null;
  /** local 手动加 / calendar 系统日历 / ai 由解读生成 */
  source: string;
}

/**
 * 微光：随手记下的一点成长。
 * 除 date / content 外全部可空——录入只要求一句话，维度与数值都是后置推断，
 * 用户不必为「以后能分析」多填一个字段。派生统计一律现算，不落库。
 */
export interface GrowthRow extends BaseRow {
  /** 'YYYY-MM-DD' */
  date: string;
  content: string;
  /** 成长维度；null 表示未分类，可在回顾页补标 */
  category: string | null;
  /** 从正文识别出的数值，如 30；识别不到为 null */
  amount: number | null;
  /** 分钟 / 小时 / 页 / 次 / 公里 …… */
  unit: string | null;
}

/** 书籍 + 阅读进度（进度直接存在书上，一本书只有一个位置） */
export interface BookRow extends BaseRow {
  title: string;
  author: string | null;
  /** 沙箱内路径，如 files/books/xxx.epub */
  filePath: string | null;
  format: string | null;
  coverPath: string | null;
  totalPages: number;
  lastChapter: number;
  lastOffset: number;
  percent: number;
  addedAt: number;
  /** 合上书（收尾）的时间戳；null 表示还没做过收尾。percent 到 1 只算读完，不等于合上 */
  finishedAt: number | null;
  /** 阅读目的：每次翻开前先想起为什么读它；null 表示还没写 */
  purpose: string | null;
}

/**
 * 目录重点：给某本书的某个目录项标星。
 * entryKey 由目录项 href 派生（BookCatalog.ets），与书脊位置解耦；软删除可恢复。
 */
export interface TocMarkRow extends BaseRow {
  bookId: string;
  entryKey: string;
  spineIndex: number;
  title: string;
}

/**
 * 阅读摘录：选中原文 + 自己写的话，同一条记录。
 *
 * chapter / paraIndex 是「回原文」的锚点：章节书脊下标 + 章内段落序号。
 * 不用字符偏移，因为段落序号在字号、行距变化后仍然指向同一段。
 * bookTitle 冗余存一份，书被删了摘录仍能显示出处。
 */
export interface ExcerptRow extends BaseRow {
  bookId: string;
  bookTitle: string;
  chapter: number;
  paraIndex: number;
  /** 选中的原文 */
  quoteText: string;
  /** 感悟；null 表示只摘录没写想法 */
  note: string | null;
}
