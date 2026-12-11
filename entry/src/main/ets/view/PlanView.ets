/**
 * 计划页
 *
 * 周条 + 时间块，另加月历视图。数据来自 event（单日时段）和 plan_rule（重复提醒）。
 * 规则只存一行，展示时按日期展开——不落库，改一次规则所有日子跟着变。
 * 选中的日期通过 Bus 传给录入弹层，保证「在周三加一段安排」不会落到今天去。
 */

import { common } from '@kit.AbilityKit';
import { EventRow, PlanRuleRow } from '../db/Models';
import { listEventsByDate, listEventsInRange, removeEvent } from '../db/EventRepo';
import { listPlanRules, removePlanRule, ruleHits, parseRemindTimes } from '../db/PlanRuleRepo';
import { setPlanDate, openSheet, openEdit, bumpRevision } from '../common/Bus';
import { cancelEventReminder, cancelPlanRuleReminders } from '../common/BizReminder';
import { C, S, SERIF, SANS } from '../common/Theme';
import {
  DayCell, weekAround, monthGrid, shiftMonth, monthRange,
  today, formatTime
} from '../common/DateUtil';
import { PageHead } from './Parts';

interface PopupVisibleState {
  isVisible: boolean;
}

/** 时间块的入参：按引用传，选中日期变了「进行中」高亮才会跟着变（AGENTS.md 3.10） */
interface SlotItem {
  e: EventRow;
  focus: boolean;
}

/** 重复提醒在选中日的展开项 */
interface RuleHitItem {
  rule: PlanRuleRow;
  label: string;
}

@Component
export struct PlanView {
  @StorageLink('dbRevision') @Watch('onRev') revision: number = 0;
  @State week: DayCell[] = [];
  @State selected: string = '';
  @State events: EventRow[] = [];
  @State rangeEvents: EventRow[] = [];
  @State rules: PlanRuleRow[] = [];
  @State ruleHitsToday: RuleHitItem[] = [];
  @State viewMode: string = '周';
  @State monthAnchor: string = '';
  @State monthCells: DayCell[] = [];
  @State monthMarks: string[] = [];
  @State slotMenuShown: boolean = false;
  @State menuEvent: EventRow | null = null;
  @State menuRule: PlanRuleRow | null = null;
  @State menuX: number = 0;
  @State menuY: number = 0;

  async aboutToAppear(): Promise<void> {
    await this.load();
  }

  onRev(): void {
    this.load();
  }

  private async load(): Promise<void> {
    if (this.selected.length === 0) {
      this.selected = today();
    }
    if (this.monthAnchor.length === 0) {
      const parts: string[] = this.selected.split('-');
      this.monthAnchor = `${parts[0]}-${parts[1]}`;
    }
    this.week = weekAround(this.selected);
    setPlanDate(this.selected);
    this.events = await listEventsByDate(this.selected);
    this.rules = await listPlanRules();
    this.ruleHitsToday = this.expandForDate(this.selected);
    const range: string[] = monthRange(this.monthAnchor);
    this.rangeEvents = await listEventsInRange(range[0], range[1]);
    this.monthCells = monthGrid(Number(this.monthAnchor.split('-')[0]),
      Number(this.monthAnchor.split('-')[1]));
    this.monthMarks = this.expandForMonth(range[0], range[1]);
  }

  /** 某天命中的重复提醒；全天和指定时刻都展开，排序把有时刻的放前面 */
  private expandForDate(date: string): RuleHitItem[] {
    const out: RuleHitItem[] = [];
    for (let i: number = 0; i < this.rules.length; i++) {
      const r: PlanRuleRow = this.rules[i];
      if (ruleHits(r, date)) {
        const label: string = r.allDay === 1 || r.remindAt === null
          ? '全天'
          : r.remindAt;
        out.push({ rule: r, label: label });
      }
    }
    out.sort((a: RuleHitItem, b: RuleHitItem) => a.label.localeCompare(b.label));
    return out;
  }

  /** 本月有安排或有重复提醒的日子，给月历打点 */
  private expandForMonth(fromDate: string, toDate: string): string[] {
    const set: string[] = [];
    for (let i: number = 0; i < this.rangeEvents.length; i++) {
      const d: string = this.rangeEvents[i].date;
      if (set.indexOf(d) < 0) {
        set.push(d);
      }
    }
    for (let i: number = 0; i < this.rules.length; i++) {
      const r: PlanRuleRow = this.rules[i];
      const cursorParts: string[] = fromDate.split('-');
      const cursor: Date = new Date(Number(cursorParts[0]), Number(cursorParts[1]) - 1,
        Number(cursorParts[2]));
      const endParts: string[] = toDate.split('-');
      const end: number = new Date(Number(endParts[0]), Number(endParts[1]) - 1,
        Number(endParts[2])).getTime();
      while (cursor.getTime() <= end) {
        const y: number = cursor.getFullYear();
        const m: number = cursor.getMonth() + 1;
        const d: number = cursor.getDate();
        const ds: string = `${y}-${m < 10 ? '0' : ''}${m}-${d < 10 ? '0' : ''}${d}`;
        if (set.indexOf(ds) < 0 && ruleHits(r, ds)) {
          set.push(ds);
        }
        cursor.setDate(d + 1);
      }
    }
    return set;
  }

  private async pickDay(date: string): Promise<void> {
    if (date.length === 0) {
      return;
    }
    this.selected = date;
    const parts: string[] = date.split('-');
    const anchor: string = `${parts[0]}-${parts[1]}`;
    if (anchor !== this.monthAnchor) {
      this.monthAnchor = anchor;
      const range: string[] = monthRange(anchor);
      this.rangeEvents = await listEventsInRange(range[0], range[1]);
      this.monthCells = monthGrid(Number(parts[0]), Number(parts[1]));
      this.monthMarks = this.expandForMonth(range[0], range[1]);
    }
    this.week = weekAround(date);
    setPlanDate(date);
    this.events = await listEventsByDate(date);
    this.ruleHitsToday = this.expandForDate(date);
  }

  private async shiftViewMonth(delta: number): Promise<void> {
    this.monthAnchor = shiftMonth(this.monthAnchor, delta);
    const range: string[] = monthRange(this.monthAnchor);
    this.rangeEvents = await listEventsInRange(range[0], range[1]);
    this.monthCells = monthGrid(Number(this.monthAnchor.split('-')[0]),
      Number(this.monthAnchor.split('-')[1]));
    this.monthMarks = this.expandForMonth(range[0], range[1]);
  }

  private monthHeadText(): string {
    const parts: string[] = this.monthAnchor.split('-');
    return parts.length === 2 ? `${parts[0]} 年 ${Number(parts[1])} 月` : this.selected;
  }

  private monthText(): string {
    const parts: string[] = this.selected.split('-');
    return parts.length === 3 ? `${Number(parts[1])} 月` : '本月';
  }

  /** 长按菜单：编辑 / 删除，event 和 rule 共用一套气泡，按 menuX/Y 贴手指 */
  @Builder
  slotMenu() {
    Column() {
      Row() {
        Text('编辑')
          .fontSize(14)
          .fontFamily(SANS)
          .fontColor(C.ink)
      }
      .width('100%')
      .height(44)
      .justifyContent(FlexAlign.Center)
      .border({ width: { bottom: 1 }, color: C.ruleSoft })
      .onClick(() => {
        if (this.menuEvent !== null) {
          this.slotMenuShown = false;
          openEdit('event', (this.menuEvent as EventRow).id);
        } else if (this.menuRule !== null) {
          this.slotMenuShown = false;
          openEdit('plan_rule', (this.menuRule as PlanRuleRow).id);
        }
      })
      Row() {
        Text('删除')
          .fontSize(14)
          .fontFamily(SANS)
          .fontColor(C.cinnabar)
      }
      .width('100%')
      .height(44)
      .justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.slotMenuShown = false;
        if (this.menuEvent !== null) {
          this.confirmDeleteEvent(this.menuEvent as EventRow);
        } else if (this.menuRule !== null) {
          this.confirmDeleteRule(this.menuRule as PlanRuleRow);
        }
      })
    }
    .width(132)
    .backgroundColor(C.paper)
    .borderRadius(S.smallRadius)
    .border({ width: 1, color: C.ruleSoft })
  }

  private confirmDeleteEvent(e: EventRow): void {
    this.getUIContext().showAlertDialog({
      title: '删掉这段安排？',
      message: `「${e.title}」删掉就找不回来了。`,
      autoCancel: true,
      alignment: DialogAlignment.Bottom,
      primaryButton: { value: '再想想', action: () => {} },
      secondaryButton: {
        value: '删除',
        fontColor: C.cinnabar,
        action: () => {
          this.deleteEvent(e);
        }
      }
    });
  }

  private confirmDeleteRule(r: PlanRuleRow): void {
    this.getUIContext().showAlertDialog({
      title: '删掉这条提醒？',
      message: `「${r.title}」之后所有重复的日子都不会再提醒了。`,
      autoCancel: true,
      alignment: DialogAlignment.Bottom,
      primaryButton: { value: '再想想', action: () => {} },
      secondaryButton: {
        value: '删除',
        fontColor: C.cinnabar,
        action: () => {
          this.deleteRule(r);
        }
      }
    });
  }

  private async deleteEvent(e: EventRow): Promise<void> {
    await removeEvent(e.id);
    cancelEventReminder(getContext(this) as common.Context, e.id).catch(() => {
    });
    bumpRevision();
    await this.load();
  }

  private async deleteRule(r: PlanRuleRow): Promise<void> {
    await removePlanRule(r.id);
    cancelPlanRuleReminders(getContext(this) as common.Context, r.id).catch(() => {
    });
    bumpRevision();
    await this.load();
  }

  private hasEvent(date: string): boolean {
    return this.monthMarks.indexOf(date) >= 0;
  }

  private advice(): string {
    const total: number = this.events.length + this.ruleHitsToday.length;
    if (total === 0) {
      return '这一天还空着。挑一件最想专心做的事，给它留一段时间。';
    }
    return `${total} 件事排在今天。相邻两段之间记得留出空档，赶场最容易把一天耗掉。`;
  }

  build() {
    Column() {
      PageHead({ eyebrow: 'Plan', title: '计划', meta: this.monthText() })

      // 周 / 月切换
      Row() {
        ForEach(['周', '月'], (mode: string) => {
          Text(mode)
            .fontSize(11)
            .fontColor(this.viewMode === mode ? C.paper : C.ink2)
            .width(40)
            .height(26)
            .textAlign(TextAlign.Center)
            .borderRadius(S.pill)
            .backgroundColor(this.viewMode === mode ? C.ink : C.paper2)
            .onClick(() => {
              this.viewMode = mode;
            })
        }, (mode: string) => mode)
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
      .padding({ bottom: 6 })

      if (this.viewMode === '周') {
        this.weekStrip()
      } else {
        this.monthStrip()
      }

      Scroll() {
        Column() {
          if (this.events.length === 0 && this.ruleHitsToday.length === 0) {
            Column() {
              Text('这一天还没有排下安排。\n把最想专心做的那件事放进来吧。')
                .fontSize(11.5)
                .lineHeight(22)
                .fontColor(C.ink3)
                .textAlign(TextAlign.Center)
              Button('加一段安排')
                .fontSize(11)
                .fontColor(C.ink2)
                .backgroundColor(C.paper)
                .border({ width: 1, color: C.rule })
                .borderRadius(S.pill)
                .padding({ left: 18, right: 18, top: 9, bottom: 9 })
                .margin({ top: 14 })
                .onClick(() => openSheet('event'))
              Button('加重复提醒')
                .fontSize(11)
                .fontColor(C.ink2)
                .backgroundColor(C.paper)
                .border({ width: 1, color: C.rule })
                .borderRadius(S.pill)
                .padding({ left: 18, right: 18, top: 9, bottom: 9 })
                .margin({ top: 8 })
                .onClick(() => openSheet('plan_rule'))
            }
            .width('100%')
            .padding({ top: 26, bottom: 24 })
          } else {
            ForEach(this.events, (e: EventRow, index: number) => {
              this.slot({ e: e, focus: index === 0 && this.selected === today() })
            }, (e: EventRow) => `${e.id}|${e.title}|${e.startAt}|${e.endAt}`)

            ForEach(this.ruleHitsToday, (hit: RuleHitItem) => {
              this.ruleSlot(hit)
            }, (hit: RuleHitItem) =>
              `${hit.rule.id}|${hit.rule.title}|${hit.rule.days}|${hit.rule.allDay}|` +
              `${hit.rule.remindAt === null ? '' : hit.rule.remindAt}|` +
              `${hit.rule.startDate ?? ''}|${hit.rule.endDate ?? ''}|${hit.label}`)
          }

          Row() {
            Text('✦')
              .fontSize(11)
              .fontColor(C.cinnabar)
              .width(20)
              .height(20)
              .borderRadius(10)
              .backgroundColor(C.cinnabarSoft)
              .textAlign(TextAlign.Center)
              .margin({ right: 12 })
            Text() {
              Span('一点建议　').fontWeight(FontWeight.Bold).fontColor(C.ink)
              Span(this.advice()).fontColor(C.ink2)
            }
            .fontSize(11.5)
            .lineHeight(21)
            .layoutWeight(1)
          }
          .width('100%')
          .margin({ top: 8 })
          .padding(15)
          .borderRadius(14)
          .border({ width: 1, color: C.rule })
          .alignItems(VerticalAlign.Top)

          Row() {
            Button('＋　加一段安排')
              .fontSize(11.5)
              .fontColor(C.ink3)
              .backgroundColor(C.paper)
              .border({ width: 1, color: C.rule, style: BorderStyle.Dashed })
              .borderRadius(14)
              .layoutWeight(1)
              .padding({ top: 14, bottom: 14 })
              .margin({ right: 6 })
              .onClick(() => openSheet('event'))
            Button('＋　加重复提醒')
              .fontSize(11.5)
              .fontColor(C.ink3)
              .backgroundColor(C.paper)
              .border({ width: 1, color: C.rule, style: BorderStyle.Dashed })
              .borderRadius(14)
              .layoutWeight(1)
              .padding({ top: 14, bottom: 14 })
              .margin({ left: 6 })
              .onClick(() => openSheet('plan_rule'))
          }
          .width('100%')
          .margin({ top: 22 })
        }
        .width('100%')
        .padding({ bottom: S.contentBottom })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .padding({ left: S.pad, right: S.pad })
  }

  @Builder
  weekStrip() {
    Row() {
      ForEach(this.week, (cell: DayCell) => {
        Column() {
          Text(cell.dow)
            .fontSize(9.5)
            .fontColor(this.selected === cell.date ? C.paper2 : C.ink3)
          Text(cell.num)
            .fontFamily(SERIF)
            .fontSize(16)
            .fontColor(this.selected === cell.date ? C.paper : C.ink)
            .margin({ top: 6 })
          Row()
            .width(3)
            .height(3)
            .borderRadius(2)
            .backgroundColor(this.hasEvent(cell.date) ? C.cinnabar : C.paper2)
            .margin({ top: 5 })
        }
        .layoutWeight(1)
        .padding({ top: 8, bottom: 8 })
        .borderRadius(S.smallRadius)
        .backgroundColor(this.selected === cell.date ? C.ink : C.paper)
        .onClick(() => this.pickDay(cell.date))
      }, (cell: DayCell) => cell.date)
    }
    .width('100%')
    .padding({ top: 6, bottom: 18 })
  }

  @Builder
  monthStrip() {
    Column() {
      Row() {
        Text('‹')
          .fontSize(22)
          .fontColor(C.ink2)
          .width(40)
          .textAlign(TextAlign.Center)
          .onClick(() => this.shiftViewMonth(-1))
        Text(this.monthHeadText())
          .fontSize(12)
          .fontFamily(SERIF)
          .fontColor(C.ink)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
        Text('›')
          .fontSize(22)
          .fontColor(C.ink2)
          .width(40)
          .textAlign(TextAlign.Center)
          .onClick(() => this.shiftViewMonth(1))
      }
      .width('100%')
      .height(30)
      .alignItems(VerticalAlign.Center)

      Row() {
        ForEach(['一', '二', '三', '四', '五', '六', '日'], (d: string) => {
          Text(d)
            .fontSize(9.5)
            .fontColor(C.ink3)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
        }, (d: string) => d)
      }
      .width('100%')
      .padding({ top: 8, bottom: 4 })

      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.monthCells, (cell: DayCell) => {
          Column() {
            Text(cell.num)
              .fontSize(12)
              .fontFamily(SERIF)
              .fontColor(cell.date.length === 0 ? C.paper3 :
                (cell.date === this.selected ? C.paper : C.ink))
            Row()
              .width(3)
              .height(3)
              .borderRadius(2)
              .backgroundColor(this.hasEvent(cell.date) ? C.cinnabar :
                (cell.date === this.selected ? C.paper2 : C.paper3))
              .margin({ top: 3 })
          }
          .width('13.8%')
          .height(40)
          .justifyContent(FlexAlign.Center)
          .borderRadius(8)
          .backgroundColor(cell.date === this.selected ? C.ink :
            (cell.isToday ? C.paper2 : C.paper))
          .onClick(() => this.pickDay(cell.date))
        }, (cell: DayCell) => `${cell.date}|${cell.num}`)
      }
      .width('100%')
      .padding({ bottom: 12 })
    }
    .width('100%')
  }

  private slotTimeText(e: EventRow): string {
    const end: string = e.endAt === null ? '' : formatTime(e.endAt);
    return end.length > 0 ? `${formatTime(e.startAt)} – ${end}` : '时间待定';
  }

  @Builder
  slot(item: SlotItem) {
    Row() {
      Text(formatTime(item.e.startAt))
        .fontSize(11)
        .fontColor(C.ink3)
        .width(46)
        .margin({ top: 14 })

      Column() {
        Row()
          .width(7)
          .height(7)
          .borderRadius(4)
          .backgroundColor(item.focus ? C.cinnabar : C.paper)
          .border({ width: 1, color: item.focus ? C.cinnabar : C.ink3 })
          .margin({ top: 18 })
        Row()
          .width(1)
          .height(56)
          .backgroundColor(C.rule)
      }
      .width(7)
      .alignItems(HorizontalAlign.Center)

      Column() {
        Text(item.e.title)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(item.focus ? C.darkText : C.ink)
        Text(this.slotTimeText(item.e))
          .fontSize(10.5)
          .fontColor(item.focus ? C.darkSub : C.ink3)
          .margin({ top: 5 })
        if (item.focus) {
          Text('进行中')
            .fontSize(9.5)
            .fontColor('#D9B9A6')
            .margin({ top: 9 })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 15, right: 15, top: 13, bottom: 13 })
      .borderRadius(S.smallRadius)
      .backgroundColor(item.focus ? C.dark : C.paper2)
      .margin({ left: 14, bottom: 12 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .gesture(LongPressGesture()
      .onAction((event: GestureEvent) => {
        this.menuEvent = item.e;
        this.menuRule = null;
        if (event.fingerList.length > 0) {
          this.menuX = event.fingerList[0].localX;
          this.menuY = event.fingerList[0].localY;
        }
        this.slotMenuShown = true;
      }))
    .bindPopup(
      this.slotMenuShown && this.menuEvent !== null && this.menuEvent.id === item.e.id,
      {
        builder: this.slotMenu,
        placement: Placement.TopLeft,
        offset: { x: Math.min(this.menuX, 220), y: this.menuY },
        popupColor: C.paper,
        backgroundBlurStyle: BlurStyle.NONE,
        enableArrow: false,
        mask: false,
        autoCancel: true,
        onStateChange: (state: PopupVisibleState): void => {
          if (!state.isVisible) {
            this.slotMenuShown = false;
          }
        }
      })
  }

  /** 重复提醒展开项：全天或时刻 + 规则摘要 */
  @Builder
  ruleSlot(hit: RuleHitItem) {
    Row() {
      Text(hit.label)
        .fontSize(11)
        .fontColor(C.ink3)
        .width(46)
        .margin({ top: 14 })

      Column() {
        Row()
          .width(7)
          .height(7)
          .borderRadius(4)
          .backgroundColor(C.paper)
          .border({ width: 1, color: C.cinnabar })
          .margin({ top: 18 })
        Row()
          .width(1)
          .height(46)
          .backgroundColor(C.rule)
      }
      .width(7)
      .alignItems(HorizontalAlign.Center)

      Column() {
        Text(hit.rule.title)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(C.ink)
        Text(`${this.ruleSummary(hit.rule)}${this.ruleTimeSuffix(hit.rule)}${this.ruleRangeSuffix(hit.rule)}`)
          .fontSize(10.5)
          .fontColor(C.ink3)
          .margin({ top: 5 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 15, right: 15, top: 13, bottom: 13 })
      .borderRadius(S.smallRadius)
      .backgroundColor(C.paper2)
      .margin({ left: 14, bottom: 12 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .gesture(LongPressGesture()
      .onAction((event: GestureEvent) => {
        this.menuRule = hit.rule;
        this.menuEvent = null;
        if (event.fingerList.length > 0) {
          this.menuX = event.fingerList[0].localX;
          this.menuY = event.fingerList[0].localY;
        }
        this.slotMenuShown = true;
      }))
    .bindPopup(
      this.slotMenuShown && this.menuRule !== null && this.menuRule.id === hit.rule.id,
      {
        builder: this.slotMenu,
        placement: Placement.TopLeft,
        offset: { x: Math.min(this.menuX, 220), y: this.menuY },
        popupColor: C.paper,
        backgroundBlurStyle: BlurStyle.NONE,
        enableArrow: false,
        mask: false,
        autoCancel: true,
        onStateChange: (state: PopupVisibleState): void => {
          if (!state.isVisible) {
            this.slotMenuShown = false;
          }
        }
      })
  }

  /** 全天规则的多个提醒时刻，附在规则摘要后面，让「全天」也能看到几点会响 */
  private ruleTimeSuffix(r: PlanRuleRow): string {
    if (r.allDay !== 1) {
      return '';
    }
    const times: string[] = parseRemindTimes(r.remindAt);
    return times.length > 0 ? ` · 提醒 ${times.join(' / ')}` : '';
  }

  /** 生效区间后缀：两端都空不显示；只一端显示「起 YYYY-MM-DD」/「止 YYYY-MM-DD」 */
  private ruleRangeSuffix(r: PlanRuleRow): string {
    const s: string = r.startDate ?? '';
    const e: string = r.endDate ?? '';
    if (s.length === 0 && e.length === 0) {
      return '';
    }
    if (s.length > 0 && e.length > 0) {
      return ` · ${s} 至 ${e}`;
    }
    return s.length > 0 ? ` · 自 ${s}` : ` · 至 ${e}`;
  }

  private ruleSummary(r: PlanRuleRow): string {
    const nums: string[] = r.days.split(',');
    if (r.ruleType === 'week_days') {
      const names: string[] = ['一', '二', '三', '四', '五', '六', '日'];
      let text: string = '每周';
      for (let i: number = 0; i < nums.length; i++) {
        const n: number = Number(nums[i]);
        text += n >= 1 && n <= 7 ? names[n - 1] : '';
        if (i < nums.length - 1) {
          text += '、';
        }
      }
      return text;
    }
    return `每月 ${r.days.split(',').join('、')} 号`;
  }
}
