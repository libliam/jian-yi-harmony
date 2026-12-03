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
import { addThought } from '../db/ThoughtRepo';
import { addMood } from '../db/MoodRepo';
import { addHabit, getHabit, updateHabit } from '../db/HabitRepo';
import { addEvent, getEvent, updateEvent } from '../db/EventRepo';
import { addGrowth } from '../db/GrowthRepo';
import { EntryType, TodoRow, HabitRow, EventRow, TodoBucket, Priority, HabitPeriod } from '../db/Models';
import { syncTodoSummaryReminder, syncHabitReminder, publishEventReminder } from '../common/BizReminder';
import {
  GROWTH_CATEGORIES, GROWTH_UNCATEGORIZED, guessCategory, parseAmount,
  categoryForDb, GrowthAmount
} from '../common/GrowthTag';
import { bumpRevision, closeSheet, openSheet, setTodoPane, TAB_KEY } from '../common/Bus';
import { C, S, SERIF, MOOD_LABELS } from '../common/Theme';
import { today, atToday, atDay } from '../common/DateUtil';

const QUOTE_TYPES: string[] = ['语录', '剪藏', '手记'];
const TAG_OPTIONS: string[] = ['哲思', '写作', '生活', '工作'];
const BUCKET_OPTIONS: string[] = ['今天', '长期'];
const PRIORITY_OPTIONS: string[] = ['低', '中', '高'];
const PERIOD_OPTIONS: string[] = ['每天', '每周'];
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
  @State growthTag: string = GROWTH_UNCATEGORIZED;
  @State growthTagTouched: boolean = false;
  @State amountHint: string = '';
  /** 编辑模式：弹层挂载后先异步取记录回填，取完才渲染表单，滚轮才能停在回填值上 */
  @State editLoaded: boolean = true;
  /** 编辑日程时记录原日期；空串 = 新建 */
  @State editEventDate: string = '';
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
    if (budget < 220) {
      budget = 220;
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
    this.taskDueHour = 18;
    this.taskDueMinute = 0;
    this.clockHour = 9;
    this.clockMinute = 30;
    this.growthTag = GROWTH_UNCATEGORIZED;
    this.growthTagTouched = false;
    this.amountHint = '';
    this.editEventDate = '';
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
    }
  }

  private async save(): Promise<void> {
    const text: string = this.content.trim();
    if (text.length === 0) {
      this.tip = '先写点什么吧，一句话也算。';
      return;
    }

    // 编辑模式：改已有记录，提醒跟着重算（先取消再重发都在 BizReminder 内处理）
    if (this.editId.length > 0) {
      await this.saveEdit(text);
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
      if (b === TodoBucket.Today) {
        // 汇总提醒随数据走（最迫近时刻 + 剩余数量）；通知失败不阻断写库，见 BizReminder 头注释
        syncTodoSummaryReminder(getContext(this) as common.Context).catch(() => {
        });
      } else {
        this.revealLater();
      }
    } else if (this.sheetType === 'think') {
      await addThought(text);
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
      const date: string = this.planDate.length > 0 ? this.planDate : today();
      const startAt: number = atDay(date, this.clockHour, this.clockMinute);
      const eventId: string = await addEvent(text, date, startAt, null, 'local');
      publishEventReminder(getContext(this) as common.Context, eventId, text, startAt).catch(() => {
      });
    } else if (this.sheetType === 'growth') {
      const amount: GrowthAmount | null = parseAmount(text);
      await addGrowth(text, today(), categoryForDb(this.growthTag),
        amount === null ? null : amount.amount,
        amount === null ? null : amount.unit);
    }

    bumpRevision();
    closeSheet();
  }

  private async saveEdit(text: string): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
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
      const date: string = this.eventDateText().length > 0 ? this.eventDateText() : today();
      const startAt: number = atDay(date, this.clockHour, this.clockMinute);
      await updateEvent(this.editId, text, date, startAt);
      publishEventReminder(context, this.editId, text, startAt).catch(() => {
      });
    }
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
    return this.content.trim().length > 0 || this.source.trim().length > 0 || this.url.trim().length > 0;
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
    }

    this.fieldLabel(this.sheetType === 'habit' ? '习惯名称' :
      this.sheetType === 'event' ? '安排什么' :
        this.sheetType === 'task' ? '要做的事' :
          this.sheetType === 'growth' ? '哪一点比昨天好' : '内容')

    if (this.sheetType === 'quote' || this.sheetType === 'think' ||
      this.sheetType === 'mood' || this.sheetType === 'growth') {
      TextArea({ placeholder: this.placeholderOf(), text: this.content })
        .width('100%')
        .height(76)
        .fontSize(13.5)
        .fontColor(C.ink)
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

    if (this.sheetType === 'quote') {
      if (this.entryType === '剪藏') {
        this.fieldLabel('原文链接')
        TextInput({ placeholder: '粘贴链接', text: this.url })
          .width('100%')
          .fontSize(13.5)
          .fontColor(C.ink)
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

  /** 系统时间滚轮。target 是静态字面量（'task'/'habit'/'event'），按值传参不会失效 */
  @Builder
  timeWheel(target: string) {
    TimePicker({
      selected: target === 'task'
        ? new Date(2026, 0, 1, this.taskDueHour, this.taskDueMinute)
        : new Date(2026, 0, 1, this.clockHour, this.clockMinute)
    })
      .useMilitaryTime(true)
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
    return '把这段时间留给它';
  }

  private saveLabel(): string {
    if (this.editId.length > 0) {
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
    if (this.sheetType === 'mood') {
      return '现在发生了什么？';
    }
    if (this.sheetType === 'habit') {
      return '比如：睡前读十页书';
    }
    if (this.sheetType === 'growth') {
      return '比如：中午没刷短视频，去走了二十分钟';
    }
    return '比如：产品评审会';
  }
}
