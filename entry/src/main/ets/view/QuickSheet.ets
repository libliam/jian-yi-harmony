/**
 * 快速记录弹层
 *
 * 原型里保存按钮只是关掉弹层；这里是真写库。
 * 每种表单保存成功后 bumpRevision()，五个视图自动重拉数据。
 */

import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { addEntry } from '../db/EntryRepo';
import { addTodo, getTodo, updateTodo } from '../db/TodoRepo';
import { addThought, getThought, archiveThought } from '../db/ThoughtRepo';
import { addMood } from '../db/MoodRepo';
import { addHabit, getHabit, updateHabit } from '../db/HabitRepo';
import { addEvent, getEvent, updateEvent } from '../db/EventRepo';
import { addGrowth } from '../db/GrowthRepo';
import { addPlanRule, getPlanRule, updatePlanRule, parseRemindTimes } from '../db/PlanRuleRepo';
import {
  EntryType, TodoRow, HabitRow, EventRow, PlanRuleRow, PlanRuleType, ThoughtRow,
  TodoBucket, Priority, HabitPeriod
} from '../db/Models';
import {
  syncTodoSummaryReminder, syncHabitReminder, publishEventReminder,
  syncPlanRuleReminders
} from '../common/BizReminder';
import {
  GROWTH_CATEGORIES, GROWTH_UNCATEGORIZED, guessCategory, parseAmount,
  categoryForDb, GrowthAmount
} from '../common/GrowthTag';
import {
  bumpRevision, closeSheet, openSheet, setTodoPane, setThinkView, switchTab, setQuoteChip, TAB_KEY
} from '../common/Bus';
import { takeShareText, SharedText } from '../common/NotifyLaunch';
import { refreshWidgets } from '../common/WidgetBridge';
import { FRAMEWORKS, FrameworkDef, frameworkOf, buildFrameworkNote } from '../common/Frameworks';
import { C, S, SERIF, MOOD_LABELS } from '../common/Theme';
import { today, atToday, atDay } from '../common/DateUtil';

const QUOTE_TYPES: string[] = ['语录', '剪藏', '手记'];
const TAG_OPTIONS: string[] = ['哲思', '写作', '生活', '工作'];
const BUCKET_OPTIONS: string[] = ['今天', '长期'];
const PRIORITY_OPTIONS: string[] = ['低', '中', '高'];
const PERIOD_OPTIONS: string[] = ['每天', '每周'];
const RULE_TYPE_OPTIONS: string[] = ['每月几号', '每周几'];
const WEEK_LABELS: string[] = ['一', '二', '三', '四', '五', '六', '日'];
const MONTH_DAYS: number[] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
  16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31];
/** 全天事项可选提醒时刻：多选，全不勾则只作全天安排展示 */
const RULE_TIME_OPTIONS: string[] = ['06:00', '08:00', '09:00', '12:00', '14:00', '18:00', '20:00', '22:00'];
const DEFAULT_RULE_TIMES: string[] = ['09:00', '12:00', '18:00'];
/** 时间滚轮高度；长期待办不设截止时间但占同样高度，避免切换时弹层高度突变 */
const WHEEL_HEIGHT: number = 150;

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

/**
 * miniChips 必须按引用传参（对象字面量），@Builder 按值传参时 UI 不随状态刷新，
 * chip 点了没反应。见 AGENTS.md 3.10。
 */
interface ChipGroup {
  options: string[];
  current: string;
  kind: string;
}

/** 日期多选 chip 组：按引用传，选中数组变了才会重画（AGENTS.md 3.10） */
interface DayChipGroup {
  options: number[];
  selected: number[];
  kind: string;
  labels: string[];
}

/** rulePayload 的返回值：组装好的规则字段 */
interface RulePayload {
  ruleType: PlanRuleType;
  days: string;
  allDay: number;
  remindAt: string | null;
  startDate: string | null;
  endDate: string | null;
}

@Component
export struct QuickSheet {
  @StorageLink('uiSheet') @Watch('onSheetChange') sheetType: string = '';
  @StorageLink('uiEditId') editId: string = '';
  @StorageLink('uiTodoPane') pane: string = 'today';
  @StorageLink('uiPlanDate') planDate: string = '';

  @State content: string = '';
  @State source: string = '';
  @State url: string = '';
  @State entryType: string = '语录';
  @State tag: string = '哲思';
  @State bucket: string = '今天';
  @State priority: string = '中';
  @State mood: string = '平静';
  @State period: string = '每天';
  @State tip: string = '';
  /** 待思结案时回显原来的那条想法，结论输入框只填「想明白了什么」 */
  @State originText: string = '';
  /** 提问卡：当前选的框架 + 每问的回答（与问题一一对应；换框架时清空） */
  @State fwId: string = FRAMEWORKS[0].id;
  @State answers: string[] = ['', '', '', ''];
  @State growthTag: string = GROWTH_UNCATEGORIZED;
  @State growthTagTouched: boolean = false;
  @State amountHint: string = '';
  /** 编辑模式：弹层挂载后先异步取记录回填，取完才渲染表单，滚轮才能停在回填值上 */
  @State editLoaded: boolean = true;
  /** 编辑日程时记录原日期；空串 = 新建 */
  @State editEventDate: string = '';
  /** 日程是否设结束时刻；关掉时写 null，兼容已有「只有开始点」的日程 */
  @State eventHasEnd: boolean = false;
  /** 重复提醒规则：类型、选中的日期号（每月 1-31 或每周 1-7）、全天开关 */
  @State ruleType: string = '每月几号';
  @State ruleMonthDays: number[] = [];
  @State ruleWeekDays: number[] = [];
  @State ruleAllDay: boolean = true;
  /** 全天事项的提醒时刻（可多选）；非全天时忽略，用 clockHour/clockMinute */
  @State ruleTimes: string[] = [];
  /** 自定义提醒时刻：展开滚轮与当前选值；加入后写进 ruleTimes，和预设一样可点选取消 */
  @State customTimeOn: boolean = false;
  @State customHour: number = 7;
  @State customMinute: number = 30;
  /** 生效区间：两个开关分别控制有无起止日（可只填一端；都关 = 永久重复） */
  @State ruleHasStart: boolean = false;
  @State ruleHasEnd: boolean = false;
  /** 'YYYY-MM-DD'；只有对应开关打开时才有意义 */
  @State ruleStartDate: string = '';
  @State ruleEndDate: string = '';
  /**
   * 表单区最大高度（vp）。不写死数字：按弹层所在页面高度算，扣掉把手、底部按钮区与内边距，
   * 保证「保存」按钮永远留在屏幕内，不需要往下滑（滑的时候容易误滚时间滚轮）。
   */
  @State formMax: number = 420;
  // TimePicker 滚轮自己管 UI，这里用普通字段存值就够，不触发重渲染
  private taskDueHour: number = 18;
  private taskDueMinute: number = 0;
  private clockHour: number = 9;
  private clockMinute: number = 30;
  private endHour: number = 10;
  private endMinute: number = 30;

  onSheetChange(): void {
    if (this.sheetType.length > 0) {
      this.reset();
    }
  }

  async aboutToAppear(): Promise<void> {
    // 弹层每次打开都是新实例，@Watch 不会为初始值触发，所以新建入口在这里补一次 reset，
    // 否则从「长期」分段进来默认还是「今天」（长期按钮加出来的任务会落到今日）
    if (this.editId.length === 0) {
      this.reset();
    }
    await this.prefillForEdit();
  }

  /**
   * 按弹层所在页面的实际高度算表单区上限：扣掉把手、底部按钮条与内边距，
   * 保证「取消 / 保存」永远留在屏幕内。键盘弹出时页面被 RESIZE 压缩，
   * 这里收到的高度跟着变小，表单区自然收缩，按钮不会被键盘顶到屏幕外。
   */
  private applyViewHeight(height: number): void {
    hilog.info(0x0000, 'QuickSheet', 'area height = %{public}s', `${height}`);
    if (height <= 0) {
      return;
    }
    let budget: number = Math.round(height - 120);
    // 低至 110：横屏 + 键盘同时挤压时可用高度只有两百出头，下限若仍是 220 会顶出屏幕
    if (budget < 110) {
      budget = 110;
    }
    if (budget > 520) {
      budget = 520;
    }
    this.formMax = budget;
  }

  /** 编辑模式回填：从库里取记录填进表单。取不到（已删）就按新建处理 */
  private async prefillForEdit(): Promise<void> {
    if (this.editId.length === 0) {
      return;
    }
    this.editLoaded = false;
    if (this.sheetType === 'task') {
      const row: TodoRow | null = await getTodo(this.editId);
      if (row !== null) {
        this.content = row.title;
        this.bucket = row.bucket === TodoBucket.Later ? '长期' : '今天';
        this.priority = row.priority === Priority.High ? '高' :
          row.priority === Priority.Low ? '低' : '中';
        if (row.dueAt !== null) {
          const d: Date = new Date(row.dueAt);
          this.taskDueHour = d.getHours();
          this.taskDueMinute = d.getMinutes();
        }
      }
    } else if (this.sheetType === 'habit') {
      const row: HabitRow | null = await getHabit(this.editId);
      if (row !== null) {
        this.content = row.name;
        this.period = row.period === HabitPeriod.Weekly ? '每周' : '每天';
        if (row.remindAt !== null && row.remindAt.length > 0) {
          const parts: string[] = row.remindAt.split(':');
          if (parts.length === 2) {
            this.clockHour = Number(parts[0]);
            this.clockMinute = Number(parts[1]);
          }
        }
      }
    } else if (this.sheetType === 'event') {
      const row: EventRow | null = await getEvent(this.editId);
      if (row !== null) {
        this.content = row.title;
        const d: Date = new Date(row.startAt);
        this.clockHour = d.getHours();
        this.clockMinute = d.getMinutes();
        this.editEventDate = row.date;
        if (row.endAt !== null) {
          const e: Date = new Date(row.endAt);
          this.eventHasEnd = true;
          this.endHour = e.getHours();
          this.endMinute = e.getMinutes();
        }
      }
    } else if (this.sheetType === 'plan_rule') {
      const row: PlanRuleRow | null = await getPlanRule(this.editId);
      if (row !== null) {
        this.content = row.title;
        this.ruleType = row.ruleType === PlanRuleType.WeekDays ? '每周几' : '每月几号';
        const nums: string[] = row.days.split(',');
        const parsed: number[] = [];
        for (let i: number = 0; i < nums.length; i++) {
          const n: number = Number(nums[i]);
          if (!Number.isNaN(n) && n > 0) {
            parsed.push(n);
          }
        }
        if (row.ruleType === PlanRuleType.WeekDays) {
          this.ruleWeekDays = parsed;
        } else {
          this.ruleMonthDays = parsed;
        }
        this.ruleAllDay = row.allDay === 1;
        this.ruleHasStart = row.startDate !== null && row.startDate.length > 0;
        this.ruleHasEnd = row.endDate !== null && row.endDate.length > 0;
        this.ruleStartDate = this.ruleHasStart ? (row.startDate as string) : today();
        this.ruleEndDate = this.ruleHasEnd ? (row.endDate as string) : today();
        const times: string[] = parseRemindTimes(row.remindAt);
        if (row.allDay === 1) {
          this.ruleTimes = times.slice();
        } else if (times.length > 0) {
          const parts: string[] = times[0].split(':');
          if (parts.length === 2) {
            this.clockHour = Number(parts[0]);
            this.clockMinute = Number(parts[1]);
          }
        }
      }
    } else if (this.sheetType === 'think_done') {
      const row: ThoughtRow | null = await getThought(this.editId);
      if (row !== null) {
        this.originText = row.content;
      }
    } else if (this.sheetType === 'framework') {
      const row: ThoughtRow | null = await getThought(this.editId);
      if (row !== null) {
        this.originText = row.content;
      }
    }
    this.editLoaded = true;
  }

  private reset(): void {
    this.content = '';
    this.source = '';
    this.url = '';
    this.entryType = '语录';
    this.tag = '哲思';
    this.bucket = this.pane === 'later' ? '长期' : '今天';
    this.priority = '中';
    this.mood = '平静';
    this.period = '每天';
    this.tip = '';
    this.originText = '';
    this.fwId = FRAMEWORKS[0].id;
    this.answers = ['', '', '', ''];
    this.taskDueHour = 18;
    this.taskDueMinute = 0;
    this.clockHour = 9;
    this.clockMinute = 30;
    this.growthTag = GROWTH_UNCATEGORIZED;
    this.growthTagTouched = false;
    this.amountHint = '';
    this.editEventDate = '';
    this.eventHasEnd = false;
    this.endHour = 10;
    this.endMinute = 30;
    this.ruleType = '每月几号';
    this.ruleMonthDays = [];
    this.ruleWeekDays = [];
    this.ruleAllDay = true;
    this.ruleTimes = DEFAULT_RULE_TIMES.slice();
    this.customTimeOn = false;
    this.customHour = 7;
    this.customMinute = 30;
    this.ruleHasStart = false;
    this.ruleHasEnd = false;
    this.ruleStartDate = today();
    this.ruleEndDate = today();
    // 系统分享直达：取走预填的文本与来源，只填语录表单（一次性消费）
    const shared: SharedText = takeShareText();
    if (this.sheetType === 'quote' && shared.text.length > 0) {
      this.content = shared.text;
      if (shared.source.length > 0) {
        this.source = shared.source;
      }
    }
  }

  private pick(kind: string, value: string): void {
    if (kind === 'type') {
      this.entryType = value;
    } else if (kind === 'tag') {
      this.tag = value;
    } else if (kind === 'bucket') {
      this.bucket = value;
    } else if (kind === 'priority') {
      this.priority = value;
    } else if (kind === 'mood') {
      this.mood = value;
    } else if (kind === 'period') {
      this.period = value;
    } else if (kind === 'category') {
      this.growthTag = value;
      this.growthTagTouched = true;
    } else if (kind === 'rule_type') {
      this.ruleType = value;
    }
  }

  /** 切换某一天的选中状态；每月 / 每周各自记一份，切类型时来回不丢 */
  private toggleRuleDay(day: number): void {
    const isWeek: boolean = this.ruleType === '每周几';
    const source: number[] = isWeek ? this.ruleWeekDays : this.ruleMonthDays;
    const next: number[] = [];
    let found: boolean = false;
    for (let i: number = 0; i < source.length; i++) {
      if (source[i] === day) {
        found = true;
      } else {
        next.push(source[i]);
      }
    }
    if (!found) {
      next.push(day);
    }
    next.sort((a: number, b: number) => a - b);
    if (isWeek) {
      this.ruleWeekDays = next;
    } else {
      this.ruleMonthDays = next;
    }
    this.tip = '';
  }

  /** 切换全天事项的某个提醒时刻；一个都不选也可以（纯全天安排） */
  private toggleRuleTime(time: string): void {
    const next: string[] = [];
    let found: boolean = false;
    for (let i: number = 0; i < this.ruleTimes.length; i++) {
      if (this.ruleTimes[i] === time) {
        found = true;
      } else {
        next.push(this.ruleTimes[i]);
      }
    }
    if (!found) {
      next.push(time);
    }
    next.sort();
    this.ruleTimes = next;
  }

  private async save(): Promise<void> {
    // 提问卡没有「内容」框：逐问答完存成一条手记，不走下面按 content 的通用校验
    if (this.sheetType === 'framework') {
      await this.saveFramework();
      return;
    }
    const text: string = this.content.trim();
    // 结案时结论可以留空（只归档不写也成立），其余表单仍要求写点什么
    if (text.length === 0 && this.sheetType !== 'think_done') {
      this.tip = '先写点什么吧，一句话也算。';
      return;
    }

    // 编辑模式：改已有记录，提醒跟着重算（先取消再重发都在 BizReminder 内处理）
    if (this.editId.length > 0) {
      const ok: boolean = await this.saveEdit(text);
      if (!ok) {
        return;
      }
      bumpRevision();
      closeSheet();
      return;
    }

    if (this.sheetType === 'quote') {
      let type: EntryType = EntryType.Quote;
      if (this.entryType === '剪藏') {
        type = EntryType.Snippet;
      } else if (this.entryType === '手记') {
        type = EntryType.Note;
      }
      await addEntry(type, text,
        this.source.trim().length > 0 ? this.source.trim() : null,
        this.url.trim().length > 0 ? this.url.trim() : null,
        this.tag);
    } else if (this.sheetType === 'task') {
      const b: TodoBucket = this.bucket === '长期' ? TodoBucket.Later : TodoBucket.Today;
      let p: Priority = Priority.Mid;
      if (this.priority === '高') {
        p = Priority.High;
      } else if (this.priority === '低') {
        p = Priority.Low;
      }
      // 今天的待办截止时间由滚轮选，长期清单不设截止时间
      await addTodo(text, b, p, b === TodoBucket.Today ? atToday(this.taskDueHour, this.taskDueMinute) : null, null);
      refreshWidgets(getContext(this) as common.Context).catch(() => {
      });
      if (b === TodoBucket.Today) {
        // 汇总提醒随数据走（最迫近时刻 + 剩余数量）；通知失败不阻断写库，见 BizReminder 头注释
        syncTodoSummaryReminder(getContext(this) as common.Context).catch(() => {
        });
      } else {
        this.revealLater();
      }
    } else if (this.sheetType === 'think') {
      await addThought(text);
      // 存完切到待办页的「待思 · 在想的」，不管从哪个 tab 记下都能立刻看见新想法（项目规则：结果要看得见）
      switchTab(2);
      setThinkView('open');
      setTodoPane('think');
    } else if (this.sheetType === 'mood') {
      const idx: number = MOOD_LABELS.indexOf(this.mood);
      await addMood(today(), idx >= 0 ? idx + 1 : 3, text, null);
    } else if (this.sheetType === 'habit') {
      const period: HabitPeriod = this.period === '每周' ? HabitPeriod.Weekly : HabitPeriod.Daily;
      const remindAt: string = `${pad2(this.clockHour)}:${pad2(this.clockMinute)}`;
      const habitId: string = await addHabit(text, period, 7, remindAt);
      syncHabitReminder(getContext(this) as common.Context, habitId, text, period, remindAt).catch(() => {
      });
    } else if (this.sheetType === 'event') {
      if (!this.eventEndValid()) {
        return;
      }
      const date: string = this.planDate.length > 0 ? this.planDate : today();
      const startAt: number = atDay(date, this.clockHour, this.clockMinute);
      const endAt: number | null = this.eventHasEnd ? atDay(date, this.endHour, this.endMinute) : null;
      const eventId: string = await addEvent(text, date, startAt, endAt, 'local');
      publishEventReminder(getContext(this) as common.Context, eventId, text, startAt).catch(() => {
      });
    } else if (this.sheetType === 'growth') {
      const amount: GrowthAmount | null = parseAmount(text);
      await addGrowth(text, today(), categoryForDb(this.growthTag),
        amount === null ? null : amount.amount,
        amount === null ? null : amount.unit);
    } else if (this.sheetType === 'plan_rule') {
      const built: RulePayload | null = this.rulePayload();
      if (built === null) {
        return;
      }
      const ruleId: string = await addPlanRule(text, built.ruleType, built.days, built.allDay, built.remindAt,
        built.startDate, built.endDate);
      // AGC 未开通时这里会静默失败（见 BizReminder 头注释），开通后无需改调用方
      syncPlanRuleReminders(getContext(this) as common.Context,
        ruleId, text, built.ruleType, built.days, built.remindAt, built.startDate, built.endDate).catch(() => {
      });
    }

    bumpRevision();
    closeSheet();
  }

  /** 至少答了一问才算数：不要求每问都写，也不强迫非答不可 */
  private hasAnyAnswer(): boolean {
    for (let i: number = 0; i < this.answers.length; i++) {
      if (this.answers[i].trim().length > 0) {
        return true;
      }
    }
    return false;
  }

  /** 换框架：清空上一组回答，避免把 A 框架的答案带进 B 框架的问题里 */
  private pickFramework(id: string): void {
    if (this.fwId === id) {
      return;
    }
    this.fwId = id;
    this.answers = ['', '', '', ''];
    this.tip = '';
  }

  /**
   * 提问卡保存：拼成一条「手记」落进 entry 表（不建新表），出处记框架名。
   * 存完切到语录页「全部」，新写的手记就在最上面，看得见结果。
   */
  private async saveFramework(): Promise<void> {
    if (!this.hasAnyAnswer()) {
      this.tip = '试着答一两问，一句话也算。';
      // tip 在滚动区底部，四问一屏放不下时用户点了「存成手记」看不到拦截原因；
      // 和结束时间校验一样用 Toast 提示（AGENTS 3.x 表单校验提示别藏在滚动区里）
      this.getUIContext().getPromptAction().showToast({ message: this.tip, duration: 2200 });
      return;
    }
    const fw: FrameworkDef = frameworkOf(this.fwId);
    const body: string = buildFrameworkNote(fw, this.originText, this.answers);
    await addEntry(EntryType.Note, body, fw.name, null, '');
    bumpRevision();
    switchTab(1);
    setQuoteChip('全部');
    closeSheet();
  }

  /** 返回 false 表示校验没过、调用方不要关弹层（目前只有重复提醒会校验失败） */
  private async saveEdit(text: string): Promise<boolean> {
    const context: common.Context = getContext(this) as common.Context;
    if (this.sheetType === 'think_done') {
      // 结案：结论可空；归档后切到「想明白的」一栏，别让结案结果落进看不见的地方
      await archiveThought(this.editId, text);
      setThinkView('archived');
      setTodoPane('think');
      return true;
    }
    if (this.sheetType === 'task') {
      const b: TodoBucket = this.bucket === '长期' ? TodoBucket.Later : TodoBucket.Today;
      let p: Priority = Priority.Mid;
      if (this.priority === '高') {
        p = Priority.High;
      } else if (this.priority === '低') {
        p = Priority.Low;
      }
      await updateTodo(this.editId, text, b, p,
        b === TodoBucket.Today ? atToday(this.taskDueHour, this.taskDueMinute) : null);
      refreshWidgets(context).catch(() => {
      });
      syncTodoSummaryReminder(context).catch(() => {
      });
      if (b === TodoBucket.Later) {
        this.revealLater();
      }
    } else if (this.sheetType === 'habit') {
      const period: HabitPeriod = this.period === '每周' ? HabitPeriod.Weekly : HabitPeriod.Daily;
      const remindAt: string = `${pad2(this.clockHour)}:${pad2(this.clockMinute)}`;
      await updateHabit(this.editId, text, period, remindAt);
      syncHabitReminder(context, this.editId, text, period, remindAt).catch(() => {
      });
    } else if (this.sheetType === 'event') {
      if (!this.eventEndValid()) {
        return false;
      }
      const date: string = this.eventDateText().length > 0 ? this.eventDateText() : today();
      const startAt: number = atDay(date, this.clockHour, this.clockMinute);
      const endAt: number | null = this.eventHasEnd ? atDay(date, this.endHour, this.endMinute) : null;
      await updateEvent(this.editId, text, date, startAt, endAt);
      publishEventReminder(context, this.editId, text, startAt).catch(() => {
      });
    } else if (this.sheetType === 'plan_rule') {
      const built: RulePayload | null = this.rulePayload();
      if (built === null) {
        return false;
      }
      await updatePlanRule(this.editId, text, built.ruleType, built.days, built.allDay, built.remindAt,
        built.startDate, built.endDate);
      syncPlanRuleReminders(context,
        this.editId, text, built.ruleType, built.days, built.remindAt, built.startDate, built.endDate).catch(() => {
      });
    }
    return true;
  }

  /** 日程结束时刻必须晚于开始；本工程 event 是单日时间块，不支持跨天 */
  private eventEndValid(): boolean {
    if (!this.eventHasEnd) {
      return true;
    }
    if (this.endHour * 60 + this.endMinute <= this.clockHour * 60 + this.clockMinute) {
      this.tip = '结束时间要晚于开始时间。';
      // tip 在表单滚动区底部，双滚轮表单超出一屏时会被裁掉，用户点保存只会「没反应」。
      // Toast 在滚动区外，保证任何滚动位置都能立刻看到拦截原因（2026-12-11 真机验证发现）
      this.getUIContext().getPromptAction().showToast({ message: this.tip, duration: 2500 });
      return false;
    }
    return true;
  }

  /** 校验并组装规则字段；没选日期或时刻非法时给提示并返回 null */
  private rulePayload(): RulePayload | null {
    const isWeek: boolean = this.ruleType === '每周几';
    const days: number[] = isWeek ? this.ruleWeekDays : this.ruleMonthDays;
    if (days.length === 0) {
      this.tip = isWeek ? '选一下每周的哪几天' : '选一下每月的哪几天';
      return null;
    }
    let daysText: string = '';
    for (let i: number = 0; i < days.length; i++) {
      daysText += i === 0 ? `${days[i]}` : `,${days[i]}`;
    }
    let remindAt: string | null = null;
    if (this.ruleAllDay) {
      if (this.ruleTimes.length > 0) {
        remindAt = this.ruleTimes.join(',');
      }
    } else {
      remindAt = `${pad2(this.clockHour)}:${pad2(this.clockMinute)}`;
    }
    // 生效区间：开关关掉的一端写 null；两端都关 = 永久。'YYYY-MM-DD' 字典序即时间序
    const startDate: string | null = this.ruleHasStart && this.ruleStartDate.length > 0 ? this.ruleStartDate : null;
    const endDate: string | null = this.ruleHasEnd && this.ruleEndDate.length > 0 ? this.ruleEndDate : null;
    if (startDate !== null && endDate !== null && endDate < startDate) {
      this.tip = '结束日期不能早于开始日期。';
      this.getUIContext().getPromptAction().showToast({ message: this.tip, duration: 2500 });
      return null;
    }
    return {
      ruleType: isWeek ? PlanRuleType.WeekDays : PlanRuleType.MonthDays,
      days: daysText,
      allDay: this.ruleAllDay ? 1 : 0,
      remindAt: remindAt,
      startDate: startDate,
      endDate: endDate
    };
  }

  /** 表单里显示的日期：编辑用记录原日期，新建用计划页选中日（否则今天） */
  private eventDateText(): string {
    if (this.editEventDate.length > 0) {
      return this.editEventDate;
    }
    if (this.planDate.length > 0) {
      return this.planDate;
    }
    return today();
  }

  /**
   * 存进长期清单后立刻把待办页切到「长期」分段。
   * 长期任务不在「今日」列表里，弹层一关如果什么变化都看不到，很容易以为没建成；
   * 不在待办页时补一条提示，告诉用户记到哪儿去了。
   */
  private revealLater(): void {
    setTodoPane('later');
    const tab: number | undefined = AppStorage.get<number>(TAB_KEY);
    if (tab === undefined || tab !== 2) {
      // 静态 promptAction.showToast 已废弃，走 UIContext 上的实例方法；提示失败不影响保存
      try {
        this.getUIContext().getPromptAction().showToast({ message: '已放进「长期」清单', duration: 1800 });
      } catch (err) {
        // 提示失败就算了，数据已经写进库
      }
    }
  }

  /** 已经写了点东西：点遮罩关闭前要问一声，别让人白写 */
  private hasDraft(): boolean {
    return this.content.trim().length > 0 || this.source.trim().length > 0 || this.url.trim().length > 0 ||
      (this.sheetType === 'framework' && this.hasAnyAnswer());
  }

  private closeFromMask(): void {
    if (!this.hasDraft()) {
      closeSheet();
      return;
    }
    this.getUIContext().showAlertDialog({
      title: '这次还没保存',
      message: '关掉弹层，写下的内容就没有了。',
      autoCancel: true,
      alignment: DialogAlignment.Bottom,
      primaryButton: {
        value: '继续写',
        action: () => {
        }
      },
      secondaryButton: {
        value: '关掉',
        fontColor: C.cinnabar,
        action: () => closeSheet()
      }
    });
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // 遮罩
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#661B1917')
        .onClick(() => this.closeFromMask())

      Column() {
        Row()
          .width(34)
          .height(4)
          .borderRadius(2)
          .backgroundColor(C.paper3)
          .margin({ top: 2, bottom: 18 })

        // 表单加了时间滚轮后可能比一屏还高：只有内容区滚动，
        // 「取消 / 保存」固定在外层，任何表单都不用往下滑才能保存（2026-12-03）
        Scroll() {
          Column() {
            if (this.sheetType === 'more') {
              this.morePane()
            } else if (!this.editLoaded) {
              // 编辑回填完成前先不渲染表单，避免滚轮停在默认值上
              Column() {
                LoadingProgress()
                  .width(22)
                  .height(22)
                  .color(C.ink3)
              }
              .width('100%')
              .padding({ top: 34, bottom: 34 })
            } else {
              this.formPane()
            }
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxHeight: this.formMax })
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)

        // 快速记录（more）只是选类型，没有保存动作，不给按钮
        if (this.sheetType !== 'more' && this.editLoaded) {
          this.footerBar()
        }
      }
      .width('100%')
      // 宽屏版心：抽屉限宽居中贴底（Stack 对齐 Bottom），遮罩仍整屏
      .constraintSize({ maxWidth: S.sheetMax })
      .padding({ left: 22, right: 22, bottom: 26 })
      .borderRadius({ topLeft: 24, topRight: 24 })
      .backgroundColor(C.paper)
    }
    .width('100%')
    .height('100%')
    .zIndex(40)
    // 页面高度变化（含键盘弹出时的 RESIZE）→ 重算表单区上限
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      this.applyViewHeight(newArea.height as number);
    })
  }

  /** 固定底部按钮条：和内容区之间用一条细线分开，滚动时不会和表单糊在一起 */
  @Builder
  footerBar() {
    Row() {
      Button('取消')
        .layoutWeight(1)
        .fontSize(12)
        .fontColor(C.ink2)
        .backgroundColor(C.paper)
        .border({ width: 1, color: C.rule })
        .borderRadius(S.smallRadius)
        .padding({ top: 13, bottom: 13 })
        .onClick(() => closeSheet())

      Button(this.saveLabel())
        .layoutWeight(1)
        .fontSize(12)
        .fontColor(C.paper)
        .backgroundColor(C.ink)
        .borderRadius(S.smallRadius)
        .padding({ top: 13, bottom: 13 })
        .margin({ left: 10 })
        .onClick(() => this.save())
    }
    .width('100%')
    .padding({ top: 12 })
    .margin({ top: 6 })
    .border({ width: { top: 1 }, color: C.ruleSoft })
  }

  @Builder
  morePane() {
    Text('快速记录')
      .fontFamily(SERIF)
      .fontSize(19)
      .fontWeight(FontWeight.Bold)
      .fontColor(C.ink)
    Text('想到什么先记下来，之后再慢慢整理')
      .fontSize(10.5)
      .fontColor(C.ink3)
      .margin({ top: 6, bottom: 18 })

    Column() {
      Row() {
        this.quickItem('记一句话', '语录 · 摘抄 · 剪藏', 'quote')
        this.quickItem('加个待办', '今天做，还是长期', 'task')
      }
      .width('100%')
      Row() {
        this.quickItem('存个想法', '待思清单', 'think')
        this.quickItem('记下心情', '一句话就够', 'mood')
      }
      .width('100%')
      .margin({ top: 10 })
      Row() {
        this.quickItem('一点微光', '今天的小进步', 'growth')
        this.quickItem('新建习惯', '每天 / 每周', 'habit')
      }
      .width('100%')
      .margin({ top: 10 })
    }
    .width('100%')
  }

  @Builder
  quickItem(title: string, sub: string, target: string) {
    Column() {
      Text(title)
        .fontFamily(SERIF)
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(C.ink)
      Text(sub)
        .fontSize(10)
        .fontColor(C.ink3)
        .margin({ top: 6 })
    }
    .layoutWeight(1)
    .padding({ left: 14, right: 14, top: 16, bottom: 16 })
    .margin({ right: 10 })
    .borderRadius(14)
    .border({ width: 1, color: C.rule })
    .backgroundColor(C.paper2)
    .alignItems(HorizontalAlign.Start)
    .onClick(() => openSheet(target))
  }

  @Builder
  formPane() {
    Text(this.titleOf())
      .fontFamily(SERIF)
      .fontSize(19)
      .fontWeight(FontWeight.Bold)
      .fontColor(C.ink)
    Text(this.subOf())
      .fontSize(10.5)
      .fontColor(C.ink3)
      .margin({ top: 6, bottom: 18 })

    if (this.sheetType === 'growth') {
      this.fieldLabel('大概是（猜的，可不选）')
      this.miniChips({ options: GROWTH_CATEGORIES, current: this.growthTag, kind: 'category' })
    }

    if (this.sheetType === 'quote') {
      this.fieldLabel('类型')
      this.miniChips({ options: QUOTE_TYPES, current: this.entryType, kind: 'type' })
    }

    if (this.sheetType === 'task') {
      this.fieldLabel('什么时候')
      this.miniChips({ options: BUCKET_OPTIONS, current: this.bucket, kind: 'bucket' })
      this.fieldLabel('重要程度')
      this.miniChips({ options: PRIORITY_OPTIONS, current: this.priority, kind: 'priority' })
      // 长期清单不设截止时间，但占住和滚轮一样的地方：
      // 否则一点「长期」弹层高度就塌一截，看着像弹窗消失了（2026-12-03）
      this.fieldLabel(this.bucket === '今天' ? '几点前做完' : '截止时间')
      if (this.bucket === '今天') {
        this.timeWheel('task')
      } else {
        this.noDeadlineHint()
      }
    }

    if (this.sheetType === 'mood') {
      this.fieldLabel('心情')
      this.miniChips({ options: MOOD_LABELS, current: this.mood, kind: 'mood' })
    }

    if (this.sheetType === 'habit') {
      this.fieldLabel('频率')
      this.miniChips({ options: PERIOD_OPTIONS, current: this.period, kind: 'period' })
      if (this.period === '每周') {
        Text('每周习惯暂不发提醒')
          .fontSize(10)
          .fontColor(C.ink3)
          .margin({ top: 8 })
          .alignSelf(ItemAlign.Start)
      }
      this.fieldLabel('提醒时间')
      this.timeWheel('habit')
    }

    if (this.sheetType === 'event') {
      this.fieldLabel('时间')
      Text(this.eventDateText())
        .fontSize(10)
        .fontColor(C.ink3)
        .margin({ top: 6 })
        .alignSelf(ItemAlign.Start)
      this.timeWheel('event')
      Row() {
        Text('设置结束时间')
          .fontSize(12)
          .fontColor(this.eventHasEnd ? C.ink : C.ink3)
        Toggle({ type: ToggleType.Switch, isOn: this.eventHasEnd })
          .selectedColor(C.ink)
          .onChange((on: boolean) => {
            this.eventHasEnd = on;
            // 打开时默认给一小时后，避免用户一开就撞上「结束早于开始」
            if (on && this.endHour * 60 + this.endMinute <= this.clockHour * 60 + this.clockMinute) {
              this.endHour = this.clockHour >= 23 ? 23 : this.clockHour + 1;
              this.endMinute = this.clockMinute;
            }
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)
      .padding({ top: 2, bottom: 2 })
      // 用等高占位保住表单高度，避免开关切换时弹层突然长高（AGENTS 3.19）
      if (this.eventHasEnd) {
        this.timeWheel('eventEnd')
      } else {
        Text('不设结束时间，只标记开始时刻')
          .fontSize(10)
          .fontColor(C.ink3)
          .width('100%')
          .height(WHEEL_HEIGHT)
          .textAlign(TextAlign.Center)
      }
    }

    if (this.sheetType === 'plan_rule') {
      this.fieldLabel('重复方式')
      this.miniChips({ options: RULE_TYPE_OPTIONS, current: this.ruleType, kind: 'rule_type' })
      this.fieldLabel(this.ruleType === '每周几' ? '每周哪几天' : '每月哪几天')
      if (this.ruleType === '每周几') {
        this.dayChips({
          options: [1, 2, 3, 4, 5, 6, 7], selected: this.ruleWeekDays,
          kind: 'week', labels: WEEK_LABELS
        })
      } else {
        this.dayChips({
          options: MONTH_DAYS, selected: this.ruleMonthDays,
          kind: 'month', labels: []
        })
      }
      this.fieldLabel('提醒时间')
      Row() {
        Text('全天')
          .fontSize(12)
          .fontColor(this.ruleAllDay ? C.ink : C.ink3)
        Toggle({ type: ToggleType.Switch, isOn: this.ruleAllDay })
          .selectedColor(C.ink)
          .onChange((on: boolean) => {
            this.ruleAllDay = on;
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)
      .padding({ bottom: 4 })
      if (!this.ruleAllDay) {
        this.timeWheel('rule')
      } else {
        Text('提醒时刻（可多选，不选就只作全天安排）')
          .fontSize(10)
          .fontColor(C.ink3)
          .margin({ top: 6, bottom: 8 })
          .alignSelf(ItemAlign.Start)
        this.timeChips()
      }
      this.fieldLabel('生效区间')
      this.rangeDateRow('开始', 'start')
      this.rangeDateRow('结束', 'end')
      if (!this.ruleHasStart && !this.ruleHasEnd) {
        Text('两端都不设 = 永久重复')
          .fontSize(10)
          .fontColor(C.ink3)
          .width('100%')
          .height(WHEEL_HEIGHT)
          .textAlign(TextAlign.Center)
      }
    }

    if (this.sheetType === 'think_done') {
      this.fieldLabel('当时写的是')
      Text(this.originText)
        .width('100%')
        .fontFamily(SERIF)
        .fontSize(13.5)
        .lineHeight(24)
        .fontColor(C.ink2)
        .maxLines(4)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .backgroundColor(C.paper2)
        .borderRadius(S.smallRadius)
        .padding(12)
    }

    if (this.sheetType === 'framework') {
      this.frameworkPane()
    } else {
    this.fieldLabel(this.sheetType === 'habit' ? '习惯名称' :
      this.sheetType === 'event' ? '安排什么' :
        this.sheetType === 'plan_rule' ? '提醒做什么' :
        this.sheetType === 'task' ? '要做的事' :
          this.sheetType === 'think_done' ? '想明白了什么（可不写）' :
            this.sheetType === 'growth' ? '哪一点比昨天好' : '内容')

    if (this.sheetType === 'quote' || this.sheetType === 'think' || this.sheetType === 'think_done' ||
      this.sheetType === 'mood' || this.sheetType === 'growth') {
      TextArea({ placeholder: this.placeholderOf(), text: this.content })
        .width('100%')
        .height(76)
        .fontSize(13.5)
        .fontColor(C.ink)
        .placeholderColor(C.ink3)
        .backgroundColor(C.paper)
        .border({ width: { bottom: 1 }, color: C.rule })
        .onChange((value: string) => {
          this.content = value;
          this.tip = '';
          if (this.sheetType === 'growth') {
            if (!this.growthTagTouched) {
              this.growthTag = guessCategory(value);
            }
            const amount: GrowthAmount | null = parseAmount(value);
            if (amount === null) {
              this.amountHint = '';
            } else {
              this.amountHint = `识别到 ${amount.amount}${amount.unit}`;
            }
          }
        })
    } else {
      TextInput({ placeholder: this.placeholderOf(), text: this.content })
        .width('100%')
        .fontSize(13.5)
        .fontColor(C.ink)
        .placeholderColor(C.ink3)
        .backgroundColor(C.paper)
        .border({ width: { bottom: 1 }, color: C.rule })
        .padding({ top: 8, bottom: 10 })
        // 键盘弹出时底部按钮会被遮住，回车键直接当「保存」用，省得收起键盘再找按钮
        .enterKeyType(EnterKeyType.Done)
        .onSubmit(() => this.save())
        .onChange((value: string) => {
          this.content = value;
          this.tip = '';
        })
    }

    }

    if (this.sheetType === 'quote') {
      if (this.entryType === '剪藏') {
        this.fieldLabel('原文链接')
        TextInput({ placeholder: '粘贴链接', text: this.url })
          .width('100%')
          .fontSize(13.5)
          .fontColor(C.ink)
          .placeholderColor(C.ink3)
          .backgroundColor(C.paper)
          .border({ width: { bottom: 1 }, color: C.rule })
          .padding({ top: 8, bottom: 10 })
          .onChange((value: string) => {
            this.url = value;
          })
      } else {
        this.fieldLabel('出处')
        TextInput({ placeholder: '作者 / 书名，可留空', text: this.source })
          .width('100%')
          .fontSize(13.5)
          .fontColor(C.ink)
          .placeholderColor(C.ink3)
          .backgroundColor(C.paper)
          .border({ width: { bottom: 1 }, color: C.rule })
          .padding({ top: 8, bottom: 10 })
          .onChange((value: string) => {
            this.source = value;
          })
      }
      this.fieldLabel('标签')
      this.miniChips({ options: TAG_OPTIONS, current: this.tag, kind: 'tag' })
    }

    if (this.tip.length > 0) {
      Text(this.tip)
        .fontSize(11)
        .fontColor(C.cinnabar)
        .margin({ top: 12 })
    }

    if (this.sheetType === 'growth' && this.amountHint.length > 0) {
      Text(this.amountHint)
        .fontSize(10.5)
        .fontColor(C.ink3)
        .margin({ top: 10 })
        .alignSelf(ItemAlign.Start)
    }
  }

  /** 提问卡表单：回显原想法 → 选框架 → 场景与出处 → 逐问作答；答完存成手记 */
  @Builder
  frameworkPane() {
    this.fieldLabel('当时写的是')
    Text(this.originText.length > 0 ? this.originText : '（原想法已删除或为空）')
      .width('100%')
      .fontFamily(SERIF)
      .fontSize(13.5)
      .lineHeight(24)
      .fontColor(C.ink2)
      .maxLines(4)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .backgroundColor(C.paper2)
      .borderRadius(S.smallRadius)
      .padding(12)

    this.fieldLabel('选一个框架')
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(FRAMEWORKS, (fw: FrameworkDef) => {
        Text(fw.name)
          .fontSize(11)
          .fontColor(this.fwId === fw.id ? C.paper : C.ink2)
          .padding({ left: 12, right: 12, top: 7, bottom: 7 })
          .borderRadius(S.pill)
          .border({ width: 1, color: this.fwId === fw.id ? C.ink : C.rule })
          .backgroundColor(this.fwId === fw.id ? C.ink : C.paper)
          .margin({ right: 7, bottom: 7 })
          .onClick(() => this.pickFramework(fw.id))
      }, (fw: FrameworkDef) => `${fw.id}|${this.fwId === fw.id}`)
    }
    .width('100%')

    Text(frameworkOf(this.fwId).scene)
      .fontSize(11)
      .fontColor(C.ink2)
      .margin({ top: 2 })
      .alignSelf(ItemAlign.Start)
    Text(`—— ${frameworkOf(this.fwId).source}`)
      .fontSize(9.5)
      .fontColor(C.ink3)
      .margin({ top: 4 })
      .alignSelf(ItemAlign.Start)

    ForEach(frameworkOf(this.fwId).questions, (q: string, index: number) => {
      this.fieldLabel(`${index + 1}. ${q}`)
      TextArea({ placeholder: '写一两句就行，可留空', text: this.answers[index] })
        .width('100%')
        .height(62)
        .fontSize(13)
        .fontColor(C.ink)
        .placeholderColor(C.ink3)
        .backgroundColor(C.paper2)
        .borderRadius(S.smallRadius)
        .padding(10)
        .onChange((value: string) => {
          const next: string[] = this.answers.slice();
          next[index] = value;
          this.answers = next;
          this.tip = '';
        })
    }, (q: string, index: number) => `${this.fwId}|${index}`)
  }

  /** 长期待办的占位块：高度和滚轮一致，顺便说明为什么这里没有时间可选 */
  @Builder
  noDeadlineHint() {
    Column() {
      Text('先放进长期清单，不设截止时间')
        .fontSize(11)
        .fontColor(C.ink2)
      Text('哪天要做，再把它挪到今天')
        .fontSize(10)
        .fontColor(C.ink3)
        .margin({ top: 5 })
    }
    .width('100%')
    .height(WHEEL_HEIGHT)
    .justifyContent(FlexAlign.Center)
    .borderRadius(12)
    .backgroundColor(C.paper2)
  }

  @Builder
  fieldLabel(text: string) {
    Text(text)
      .fontSize(9.5)
      .fontColor(C.ink3)
      .letterSpacing(2)
      .margin({ top: 16, bottom: 7 })
      .alignSelf(ItemAlign.Start)
  }

  @Builder
  miniChips(group: ChipGroup) {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(group.options, (opt: string) => {
        Text(opt)
          .fontSize(10.5)
          .fontColor(group.current === opt ? C.paper : C.ink2)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .borderRadius(S.pill)
          .border({ width: 1, color: group.current === opt ? C.ink : C.rule })
          .backgroundColor(group.current === opt ? C.ink : C.paper)
          .margin({ right: 7, bottom: 7 })
          .onClick(() => this.pick(group.kind, opt))
      // 选中态 current 必须进 key，否则 ForEach 复用旧组件、高亮永远不变
      }, (opt: string) => `${group.kind}|${opt}|${group.current}`)
    }
    .width('100%')
  }

  /** 日期多选 chip：一组数字，选中态由 selected 数组决定，key 带选中状态才重画 */
  @Builder
  dayChips(group: DayChipGroup) {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(group.options, (opt: number) => {
        Text(group.kind === 'week' && opt >= 1 && opt <= 7 ? group.labels[opt - 1] : `${opt}`)
          .fontSize(11)
          .fontColor(group.selected.indexOf(opt) >= 0 ? C.paper : C.ink2)
          .width(group.kind === 'week' ? 38 : 34)
          .height(30)
          .textAlign(TextAlign.Center)
          .borderRadius(S.smallRadius)
          .border({ width: 1, color: group.selected.indexOf(opt) >= 0 ? C.ink : C.rule })
          .backgroundColor(group.selected.indexOf(opt) >= 0 ? C.ink : C.paper)
          .margin({ right: 7, bottom: 8 })
          .onClick(() => this.toggleRuleDay(opt))
      }, (opt: number) => `${group.kind}|${opt}|${group.selected.indexOf(opt) >= 0}`)
    }
    .width('100%')
  }

  /** 全天事项的提醒时刻多选 chip（key 带选中态，保证点击后重画） */
  @Builder
  timeChips() {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(RULE_TIME_OPTIONS, (opt: string) => {
        Text(opt)
          .fontSize(11)
          .fontColor(this.ruleTimes.indexOf(opt) >= 0 ? C.paper : C.ink2)
          .width(50)
          .height(30)
          .textAlign(TextAlign.Center)
          .borderRadius(S.smallRadius)
          .border({ width: 1, color: this.ruleTimes.indexOf(opt) >= 0 ? C.ink : C.rule })
          .backgroundColor(this.ruleTimes.indexOf(opt) >= 0 ? C.ink : C.paper)
          .margin({ right: 7, bottom: 8 })
          .onClick(() => this.toggleRuleTime(opt))
      }, (opt: string) => `${opt}|${this.ruleTimes.indexOf(opt) >= 0}`)
      // 已加入的自定义时刻（不在 8 个预设里）：选中态显示，点一下即可取消
      ForEach(this.customRuleTimes(), (opt: string) => {
        Text(opt)
          .fontSize(11)
          .fontColor(C.paper)
          .width(56)
          .height(30)
          .textAlign(TextAlign.Center)
          .borderRadius(S.smallRadius)
          .border({ width: 1, color: C.ink })
          .backgroundColor(C.ink)
          .margin({ right: 7, bottom: 8 })
          .onClick(() => this.toggleRuleTime(opt))
      }, (opt: string) => `custom-${opt}`)
      // 展开/收起自定义时刻滚轮
      Text(this.customTimeOn ? '× 收起' : '＋ 自定义')
        .fontSize(11)
        .fontColor(C.ink2)
        .width(70)
        .height(30)
        .textAlign(TextAlign.Center)
        .borderRadius(S.smallRadius)
        .border({ width: 1, color: C.rule })
        .backgroundColor(C.paper)
        .margin({ right: 7, bottom: 8 })
        .onClick(() => {
          this.customTimeOn = !this.customTimeOn;
        })
    }
    .width('100%')
    if (this.customTimeOn) {
      Row() {
        this.timeWheel('custom')
        Button('加入')
          .fontSize(12)
          .height(32)
          .margin({ left: 8 })
          .onClick(() => this.addCustomTime())
      }
      .width('100%')
      .margin({ top: 2 })
    }
  }

  /** 已选时刻里不属于预设的那些（自定义加入的），用于渲染 chip */
  private customRuleTimes(): string[] {
    const out: string[] = [];
    for (let i: number = 0; i < this.ruleTimes.length; i++) {
      if (RULE_TIME_OPTIONS.indexOf(this.ruleTimes[i]) < 0) {
        out.push(this.ruleTimes[i]);
      }
    }
    return out;
  }

  /** 把滚轮上的自定义时刻加入 ruleTimes；已存在就不重复加 */
  private addCustomTime(): void {
    const t: string = `${pad2(this.customHour)}:${pad2(this.customMinute)}`;
    if (this.ruleTimes.indexOf(t) < 0) {
      const next: string[] = this.ruleTimes.slice();
      next.push(t);
      next.sort();
      this.ruleTimes = next;
    }
    this.customTimeOn = false;
  }

  /** 生效区间的一行：标签 + 开关；打开显示日期滚轮，关闭显示占位（等高，弹层不跳变）。
   *  只传固定字面量 which，开关状态/日期在内部读 @State，避免按值传参不刷新（AGENTS 3.10） */
  @Builder
  rangeDateRow(label: string, which: string) {
    Row() {
      Text(label)
        .fontSize(12)
        .fontColor((which === 'start' ? this.ruleHasStart : this.ruleHasEnd) ? C.ink : C.ink3)
      Toggle({ type: ToggleType.Switch, isOn: which === 'start' ? this.ruleHasStart : this.ruleHasEnd })
        .selectedColor(C.ink)
        .onChange((on: boolean) => {
          if (which === 'start') {
            this.ruleHasStart = on;
            if (on && this.ruleStartDate.length === 0) {
              this.ruleStartDate = today();
            }
          } else {
            this.ruleHasEnd = on;
            if (on && this.ruleEndDate.length === 0) {
              this.ruleEndDate = today();
            }
          }
        })
    }
    .width('100%')
    .justifyContent(FlexAlign.SpaceBetween)
    .padding({ top: 2, bottom: 2 })
    if (which === 'start' ? this.ruleHasStart : this.ruleHasEnd) {
      this.dateWheel(which)
    } else {
      Text(`不设${label}日期`)
        .fontSize(10)
        .fontColor(C.ink3)
        .width('100%')
        .height(WHEEL_HEIGHT)
        .textAlign(TextAlign.Center)
    }
  }

  /** 系统日期滚轮：which = 'start' / 'end'，选中值写回 ruleStartDate / ruleEndDate */
  @Builder
  dateWheel(which: string) {
    DatePicker({
      selected: this.dateOf(which === 'start' ? this.ruleStartDate : this.ruleEndDate),
      start: new Date(2020, 0, 1),
      end: new Date(2040, 11, 31)
    })
      .height(WHEEL_HEIGHT)
      .backgroundColor(C.paper)
      .disappearTextStyle({ color: C.ink3, font: { size: 13 } })
      .textStyle({ color: C.ink2, font: { size: 14 } })
      .selectedTextStyle({ color: C.ink, font: { size: 16, weight: FontWeight.Bold } })
      .onChange((value: DatePickerResult) => {
        // DatePickerResult.month 是 0-based（SDK date_picker.d.ts 确认），且是可选字段
        const y: number = value.year ?? 2026;
        const m: number = (value.month ?? 0) + 1;
        const d: number = value.day ?? 1;
        const s: string = `${y}-${pad2(m)}-${pad2(d)}`;
        if (which === 'start') {
          this.ruleStartDate = s;
        } else {
          this.ruleEndDate = s;
        }
      })
  }

  /** 'YYYY-MM-DD' → Date；空串或非法给今天 */
  private dateOf(s: string): Date {
    if (s.length === 10) {
      const p: string[] = s.split('-');
      const y: number = Number(p[0]);
      const m: number = Number(p[1]);
      const d: number = Number(p[2]);
      if (y >= 2020 && y <= 2040 && m >= 1 && m <= 12 && d >= 1 && d <= 31) {
        return new Date(y, m - 1, d);
      }
    }
    const t: Date = new Date();
    return new Date(t.getFullYear(), t.getMonth(), t.getDate());
  }

  /** 系统时间滚轮。target 是静态字面量（'task'/'habit'/'event'/'eventEnd'/'rule'），按值传参不会失效 */
  @Builder
  timeWheel(target: string) {
    TimePicker({
      selected: target === 'task'
        ? new Date(2026, 0, 1, this.taskDueHour, this.taskDueMinute)
        : target === 'eventEnd'
          ? new Date(2026, 0, 1, this.endHour, this.endMinute)
          : target === 'custom'
            ? new Date(2026, 0, 1, this.customHour, this.customMinute)
            : new Date(2026, 0, 1, this.clockHour, this.clockMinute)
    })
      .useMilitaryTime(true)
      // custom 模式和「加入」按钮同处一行，滚轮让出宽度，否则按钮被挤出屏幕
      .width(target === 'custom' ? '78%' : '100%')
      .backgroundColor(C.paper)
      .disappearTextStyle({ color: C.ink3, font: { size: 13 } })
      .textStyle({ color: C.ink2, font: { size: 14 } })
      .selectedTextStyle({ color: C.ink, font: { size: 16, weight: FontWeight.Bold } })
      // 滚轮压到 150：常见的手机屏幕上整个「新建待办」表单能一屏放下，不必滚动
      .height(WHEEL_HEIGHT)
      .onChange((value: TimePickerResult) => {
        if (target === 'task') {
          this.taskDueHour = value.hour;
          this.taskDueMinute = value.minute;
        } else if (target === 'eventEnd') {
          this.endHour = value.hour;
          this.endMinute = value.minute;
        } else if (target === 'custom') {
          this.customHour = value.hour;
          this.customMinute = value.minute;
        } else {
          this.clockHour = value.hour;
          this.clockMinute = value.minute;
        }
      })
  }

  private titleOf(): string {
    if (this.editId.length > 0) {
      if (this.sheetType === 'task') {
        return '编辑待办';
      }
      if (this.sheetType === 'habit') {
        return '编辑习惯';
      }
      if (this.sheetType === 'event') {
        return '编辑安排';
      }
      if (this.sheetType === 'plan_rule') {
        return '编辑提醒';
      }
      if (this.sheetType === 'think_done') {
        return '想明白了';
      }
      if (this.sheetType === 'framework') {
        return '用框架想一想';
      }
    }
    if (this.sheetType === 'quote') {
      return '记下一点东西';
    }
    if (this.sheetType === 'task') {
      return '新建待办';
    }
    if (this.sheetType === 'think') {
      return '存个想法';
    }
    if (this.sheetType === 'mood') {
      return '记录此刻';
    }
    if (this.sheetType === 'habit') {
      return '新建习惯';
    }
    if (this.sheetType === 'growth') {
      return '记一点微光';
    }
    if (this.sheetType === 'plan_rule') {
      return '新建重复提醒';
    }
    return '加一段安排';
  }

  private subOf(): string {
    if (this.editId.length > 0) {
      if (this.sheetType === 'task') {
        return '改一改，截止时间也可以换';
      }
      if (this.sheetType === 'habit') {
        return '名称、频率、提醒时间都能改';
      }
      if (this.sheetType === 'event') {
        return '换到别的时间点';
      }
      if (this.sheetType === 'plan_rule') {
        return '重复的日子和提醒时间都能改';
      }
      if (this.sheetType === 'think_done') {
        return '写一句结论，或者直接归档；不写也可以';
      }
      if (this.sheetType === 'framework') {
        return '挑一个框架逐问问自己；答完存成一条手记，不评对错';
      }
    }
    if (this.sheetType === 'quote') {
      return '语录、灵感，或者从别处剪藏的一段';
    }
    if (this.sheetType === 'task') {
      return '记下来，就不必一直放在脑子里';
    }
    if (this.sheetType === 'think') {
      return '不急着想清楚，先放进待思，之后再来想';
    }
    if (this.sheetType === 'mood') {
      return '不用写得完整，一句话就够了';
    }
    if (this.sheetType === 'habit') {
      return '从小处开始，先坚持七天';
    }
    if (this.sheetType === 'growth') {
      return '不管多小的事都算，不选分类也能存';
    }
    if (this.sheetType === 'plan_rule') {
      return '定好日子，到点表里就会出现';
    }
    return '把这段时间留给它';
  }

  private saveLabel(): string {
    if (this.editId.length > 0) {
      if (this.sheetType === 'think_done') {
        return '结案';
      }
      if (this.sheetType === 'framework') {
        return '存成手记';
      }
      return this.sheetType === 'task' ? '改好' : '保存';
    }
    if (this.sheetType === 'task') {
      return '加上';
    }
    if (this.sheetType === 'think') {
      return '存下';
    }
    if (this.sheetType === 'mood' || this.sheetType === 'growth') {
      return '记下';
    }
    if (this.sheetType === 'habit') {
      return '创建';
    }
    return '保存';
  }

  private placeholderOf(): string {
    if (this.sheetType === 'quote') {
      return '写下一句话……';
    }
    if (this.sheetType === 'task') {
      return '比如：把评审材料的结论补完';
    }
    if (this.sheetType === 'think') {
      return '比如：阅读笔记要不要做成双链？';
    }
    if (this.sheetType === 'think_done') {
      return '一句话写下想明白了什么（可不写）';
    }
    if (this.sheetType === 'mood') {
      return '现在发生了什么？';
    }
    if (this.sheetType === 'habit') {
      return '比如：睡前读十页书';
    }
    if (this.sheetType === 'growth') {
      return '比如：中午没刷短视频，去走了二十分钟';
    }
    if (this.sheetType === 'plan_rule') {
      return '比如：整理这周的开销';
    }
    return '比如：产品评审会';
  }
}
