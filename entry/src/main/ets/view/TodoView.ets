/**
 * 待办页 · 路线图第 2 步
 *
 * 列表 + 新增 + 勾选，全部走 RelationalStore，用来验证数据层确实跑通。
 * 三个分段与原型一致：今日 / 长期 / 待思。
 */

import { common } from '@kit.AbilityKit';
import { TodoRow, ThoughtRow, TodoBucket, ThoughtStatus } from '../db/Models';
import { listTodos, setTodoDone, removeTodo, countTodos, TodoStat } from '../db/TodoRepo';
import { listThoughts, bumpThought, removeThought, reopenThought } from '../db/ThoughtRepo';
import { bumpRevision, setTodoPane, openSheet, openEdit } from '../common/Bus';
import { syncTodoSummaryReminder } from '../common/BizReminder';
import { refreshWidgets } from '../common/WidgetBridge';
import { C, S, SERIF, SANS, priorityColor, priorityLabel } from '../common/Theme';
import { dueLabel, isOverdue, formatShortDate } from '../common/DateUtil';
import { PageHead, EmptyState } from './Parts';

interface PopupVisibleState {
  isVisible: boolean;
}

/**
 * 分段按钮与统计块必须按引用传参（对象字面量）。
 * @Builder 按值传参时，参数在首次渲染就被捕获，数字永远停在挂载时的 0，
 * 后面的 load() 把数据拉回来了也刷不动。见 AGENTS.md 3.10 / 3.19。
 */
interface SegItem {
  label: string;
  count: number;
  key: string;
}

interface StatItem {
  value: string;
  label: string;
}

/** 组标题也按引用传参：切换分段时「今天 / 长期 · 有空再做」才会跟着变 */
interface LabelItem {
  text: string;
}

/** 分段顺序，左右滑动按这个顺序走 */
const PANE_ORDER: string[] = ['today', 'later', 'think'];
/** 横向滑动超过这个距离才翻页，避免手一抖就换段 */
const SWIPE_MIN: number = 56;
/** 勾选圈的直径与热区边长：热区明显大于视觉尺寸，单手握持也好按 */
const DOT_SIZE: number = 22;
const DOT_HIT: number = 44;

@Component
export struct TodoView {
  @StorageLink('dbRevision') @Watch('onRev') revision: number = 0;
  @StorageLink('uiTodoPane') pane: string = 'today';
  /** 待思分段里看哪一栏：open 在想的 / archived 想明白的；结案后由 QuickSheet 切到 archived */
  @StorageLink('uiThinkView') thinkView: string = 'open';
  @State todayList: TodoRow[] = [];
  @State laterList: TodoRow[] = [];
  @State thoughts: ThoughtRow[] = [];
  @State archivedThoughts: ThoughtRow[] = [];
  @State todayStat: TodoStat = { total: 0, done: 0, overdue: 0 };
  @State laterStat: TodoStat = { total: 0, done: 0, overdue: 0 };
  @State menuTodo: TodoRow | null = null;
  @State todoMenuShown: boolean = false;
  @State menuX: number = 0;
  @State menuY: number = 0;
  @State menuThought: ThoughtRow | null = null;
  @State thoughtMenuShown: boolean = false;
  @State thoughtMenuX: number = 0;
  @State thoughtMenuY: number = 0;
  /** 翻页时内容沿滑动方向轻推一下再回弹，切换有方向感 */
  @State paneOffset: number = 0;
  private listScroller: Scroller = new Scroller();

  async aboutToAppear(): Promise<void> {
    await this.load();
  }

  onRev(): void {
    this.load();
  }

  /** 切分段：点标签和左右滑动都走这里，统一把列表滚回顶部 */
  private goPane(key: string): void {
    if (key === this.pane) {
      return;
    }
    setTodoPane(key);
    this.resetScroll();
  }

  /** step = 1 往后一段，-1 往前一段；到头就不动，不循环 */
  private swipePane(step: number): void {
    const cur: number = PANE_ORDER.indexOf(this.pane);
    const next: number = (cur < 0 ? 0 : cur) + step;
    if (next < 0 || next >= PANE_ORDER.length) {
      return;
    }
    // 先按方向轻推，再在动画里归位；即便首帧被合并，也只是少了这点位移，不影响切换
    this.paneOffset = step > 0 ? 26 : -26;
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
      this.paneOffset = 0;
    });
    setTodoPane(PANE_ORDER[next]);
    this.resetScroll();
  }

  private resetScroll(): void {
    try {
      this.listScroller.scrollEdge(Edge.Top);
    } catch (err) {
      // 列表还没挂上时调用会抛，忽略即可
    }
  }

  private async load(): Promise<void> {
    this.todayList = await listTodos(TodoBucket.Today, true);
    this.laterList = await listTodos(TodoBucket.Later, true);
    this.thoughts = await listThoughts(ThoughtStatus.Open);
    this.archivedThoughts = await listThoughts(ThoughtStatus.Archived);
    // 结案的都删光了就别停在空栏里
    if (this.thinkView === 'archived' && this.archivedThoughts.length === 0) {
      this.thinkView = 'open';
    }
    this.todayStat = await countTodos(TodoBucket.Today);
    this.laterStat = await countTodos(TodoBucket.Later);
  }

  private visibleTodos(): TodoRow[] {
    return this.pane === 'later' ? this.laterList : this.todayList;
  }

  /** 三个统计块跟着分段走；之前写死 todayStat，看「长期」时数字永远停在今日的 0 */
  private curStat(): TodoStat {
    return this.pane === 'later' ? this.laterStat : this.todayStat;
  }

  private async toggle(item: TodoRow): Promise<void> {
    await setTodoDone(item.id, item.done === 0);
    bumpRevision();
    await this.load();
    refreshWidgets(getContext(this) as common.Context).catch(() => {
    });
    if (item.bucket === TodoBucket.Today) {
      // 勾完 / 取消勾选都重算汇总提醒（清空自动取消）；通知失败不阻断写库
      syncTodoSummaryReminder(getContext(this) as common.Context).catch(() => {
      });
    }
  }

  /** 点一下记一次「想过」要确认：待思是随手放下的念头，误点不该改它的计数 */
  private confirmThink(item: ThoughtRow): void {
    this.getUIContext().showAlertDialog({
      title: '记一次想过？',
      message: `「${item.content}」\n已经记了 ${item.thinkCount} 次。`,
      autoCancel: true,
      alignment: DialogAlignment.Bottom,
      primaryButton: {
        value: '算了',
        action: () => {
        }
      },
      secondaryButton: {
        value: '记一次',
        action: () => {
          this.think(item.id);
        }
      }
    });
  }

  private async think(id: string): Promise<void> {
    await bumpThought(id);
    await this.load();
  }

  /** 结案结论：空串表示没写 */
  private conclusionOf(item: ThoughtRow): string {
    return item.conclusion === null ? '' : item.conclusion;
  }

  /** 长按菜单按当前记录的状态分流：已结案给「放回待思」，在想的给「想明白了」 */
  private menuThoughtArchived(): boolean {
    const item: ThoughtRow | null = this.menuThought;
    return item !== null && item.status === ThoughtStatus.Archived;
  }

  private async reopen(item: ThoughtRow): Promise<void> {
    await reopenThought(item.id);
    this.thinkView = 'open';
    bumpRevision();
    await this.load();
  }

  private confirmThoughtDelete(item: ThoughtRow): void {
    this.getUIContext().showAlertDialog({
      title: '删除这条待思？',
      message: `「${item.content}」删掉就找不回来了。`,
      autoCancel: true,
      alignment: DialogAlignment.Bottom,
      primaryButton: {
        value: '再想想',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: C.cinnabar,
        action: () => {
          this.deleteThought(item);
        }
      }
    });
  }

  private async deleteThought(item: ThoughtRow): Promise<void> {
    await removeThought(item.id);
    bumpRevision();
    await this.load();
  }

  build() {
    Column() {
      PageHead({ eyebrow: 'Tasks', title: '待办' })

      // 分段
      Row() {
        this.segButton({ label: '今日', count: this.todayStat.total, key: 'today' })
        this.segButton({ label: '长期', count: this.laterStat.total, key: 'later' })
        this.segButton({ label: '待思', count: this.thoughts.length, key: 'think' })
      }
      .width('100%')
      .padding(3)
      .borderRadius(10)
      .backgroundColor(C.paper2)
      .margin({ bottom: 8 })

      Scroll(this.listScroller) {
        Column() {
          if (this.pane === 'think') {
            this.thinkPane()
          } else {
            this.todoPane()
          }
        }
        .width('100%')
        .padding({ bottom: S.contentBottom })
        .translate({ x: this.paneOffset })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      // 左右滑动切换分段（今日 → 长期 → 待思）。只认横向，竖向滚动不受影响
      .gesture(
        PanGesture({ direction: PanDirection.Horizontal, distance: 14 })
          .onActionEnd((event: GestureEvent) => {
            if (event.offsetX <= -SWIPE_MIN) {
              this.swipePane(1);
            } else if (event.offsetX >= SWIPE_MIN) {
              this.swipePane(-1);
            }
          })
      )
    }
    .width('100%')
    .height('100%')
    .padding({ left: S.pad, right: S.pad })
  }

  @Builder
  segButton(item: SegItem) {
    Text(`${item.label} ${item.count}`)
      .fontSize(11.5)
      .fontColor(this.pane === item.key ? C.ink : C.ink3)
      .fontWeight(this.pane === item.key ? FontWeight.Bold : FontWeight.Normal)
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .padding({ top: 8, bottom: 8 })
      .borderRadius(8)
      .backgroundColor(this.pane === item.key ? C.paper : C.paper2)
      .onClick(() => this.goPane(item.key))
  }

  @Builder
  todoPane() {
    // 统计数字查询时现算，不落库（项目规则 3）
    Row() {
      this.statBox({ value: `${this.curStat().total}`, label: '本段待办' })
      this.statBox({ value: `${this.curStat().done}`, label: '已完成' })
      this.statBox({ value: `${this.curStat().overdue}`, label: '已顺延' })
    }
    .width('100%')
    .padding({ top: 2, bottom: 20 })

    this.groupLabel({ text: this.pane === 'today' ? '今天' : '长期 · 有空再做' })

    if (this.visibleTodos().length === 0) {
      EmptyState({
        mark: '○',
        text: '这一段还没有事情。\n先记下一件，就不必一直放在脑子里。',
        action: '加个待办',
        sheet: 'task'
      })
    } else {
      ForEach(this.visibleTodos(), (item: TodoRow) => {
        this.taskRow(item)
        // key 必须带上渲染用到的字段：done 一变 key 就变，行才会重画。
        // 只写 item.id 时勾选了也「没反应」，切 tab 才看到已完成（AGENTS.md 3.7）
      }, (item: TodoRow) => `${item.id}|${item.done}|${item.title}|${item.priority}|${item.dueAt}`)
    }

    Button(`＋　${this.pane === 'today' ? '加一件今天要做的事' : '往长期清单里加一件'}`)
      .fontSize(12)
      .fontColor(C.ink3)
      .backgroundColor(C.paper)
      .border({ width: 1, color: C.rule, style: BorderStyle.Dashed })
      .borderRadius(14)
      .width('100%')
      .padding({ top: 14, bottom: 14 })
      .margin({ top: 14 })
      .onClick(() => this.openTaskSheet())
  }

  @Builder
  thinkPane() {
    // 有结案记录才出现「在想的 / 想明白的」切换，没结案时不占地方
    if (this.archivedThoughts.length > 0) {
      Row() {
        Text(`在想的 ${this.thoughts.length}`)
          .fontSize(11)
          .fontColor(this.thinkView === 'open' ? C.ink : C.ink3)
          .fontWeight(this.thinkView === 'open' ? FontWeight.Bold : FontWeight.Normal)
          .textAlign(TextAlign.Center)
          .layoutWeight(1)
          .padding({ top: 8, bottom: 8 })
          .borderRadius(8)
          .backgroundColor(this.thinkView === 'open' ? C.paper : C.paper2)
          .onClick(() => {
            this.thinkView = 'open';
          })
        Text(`想明白的 ${this.archivedThoughts.length}`)
          .fontSize(11)
          .fontColor(this.thinkView === 'archived' ? C.ink : C.ink3)
          .fontWeight(this.thinkView === 'archived' ? FontWeight.Bold : FontWeight.Normal)
          .textAlign(TextAlign.Center)
          .layoutWeight(1)
          .padding({ top: 8, bottom: 8 })
          .borderRadius(8)
          .backgroundColor(this.thinkView === 'archived' ? C.paper : C.paper2)
          .onClick(() => {
            this.thinkView = 'archived';
          })
      }
      .width('100%')
      .padding(3)
      .borderRadius(10)
      .backgroundColor(C.paper2)
      .margin({ top: 14, bottom: 2 })
    }

    if (this.thinkView === 'archived' && this.archivedThoughts.length > 0) {
      this.archivedThinkPane()
    } else {
      this.openThinkPane()
    }
  }

  /** 在想的：点一下算「又想了想」，长按可结案或删除 */
  @Builder
  openThinkPane() {
    Row() {
      Text('待思 · 想到了先放着')
        .fontSize(10.5)
        .fontColor(C.ink3)
        .letterSpacing(2)
      Blank()
      if (this.thoughts.length > 0) {
        Text('点一下记一次 · 长按可结案')
          .fontSize(9.5)
          .fontColor(C.ink3)
      }
    }
    .width('100%')
    .margin({ top: 22, bottom: 6 })

    if (this.thoughts.length === 0) {
      EmptyState({
        mark: '·',
        text: '还没有搁着的念头。\n不急着想清楚，先放进待思吧。',
        action: '存一个想法',
        sheet: 'think'
      })
    } else {
      ForEach(this.thoughts, (item: ThoughtRow) => {
        Row() {
          Row()
            .width(6)
            .height(6)
            .borderRadius(3)
            .backgroundColor(C.cinnabarSoft)
            .border({ width: 1, color: C.cinnabar })
            .margin({ top: 8, right: 12 })
          Column() {
            Text(item.content)
              .fontFamily(SERIF)
              .fontSize(14.5)
              .lineHeight(27)
              .fontColor(C.ink)
            Text(`记于 ${formatShortDate(item.createdAt)} · 已想 ${item.thinkCount} 次`)
              .fontSize(9.5)
              .fontColor(C.ink3)
              .margin({ top: 8 })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding({ top: 16, bottom: 16 })
        .border({ width: { bottom: 1 }, color: C.ruleSoft })
        .alignItems(VerticalAlign.Top)
        .onClick(() => this.confirmThink(item))
        .gesture(LongPressGesture()
          .onAction((event: GestureEvent) => {
            this.menuThought = item;
            if (event.fingerList.length > 0) {
              this.thoughtMenuX = event.fingerList[0].localX;
              this.thoughtMenuY = event.fingerList[0].localY;
            }
            this.thoughtMenuShown = true;
          }))
        .bindPopup(
          this.thoughtMenuShown && this.menuThought !== null && this.menuThought.id === item.id,
          {
            builder: this.thoughtRowMenu,
            placement: Placement.TopLeft,
            offset: { x: Math.min(this.thoughtMenuX, 220), y: this.thoughtMenuY },
            popupColor: C.paper,
            backgroundBlurStyle: BlurStyle.NONE,
            enableArrow: false,
            mask: false,
            autoCancel: true,
            onStateChange: (state: PopupVisibleState): void => {
              if (!state.isVisible) {
                this.thoughtMenuShown = false;
              }
            }
          })
      // 「已想 N 次」会在本页被点出来，key 得带上 thinkCount 才会刷新
      }, (item: ThoughtRow) => `${item.id}|${item.thinkCount}|${item.content}`)
    }

    Button('＋　存一个想法')
      .fontSize(12)
      .fontColor(C.ink3)
      .backgroundColor(C.paper)
      .border({ width: 1, color: C.rule, style: BorderStyle.Dashed })
      .borderRadius(14)
      .width('100%')
      .padding({ top: 14, bottom: 14 })
      .margin({ top: 22 })
      .onClick(() => this.openTaskSheet())
  }

  /** 想明白的：原想法 + 结案时写下的结论，长按可放回待思或删除 */
  @Builder
  archivedThinkPane() {
    this.groupLabel({ text: '想明白的 · 结案留在这里' })

    ForEach(this.archivedThoughts, (item: ThoughtRow) => {
      Column() {
        Text(item.content)
          .fontFamily(SERIF)
          .fontSize(14.5)
          .lineHeight(27)
          .fontColor(C.ink)
          .width('100%')
        if (this.conclusionOf(item).length > 0) {
          Column() {
            Text('想明白了')
              .fontSize(9.5)
              .fontColor(C.sage)
              .letterSpacing(1)
            Text(this.conclusionOf(item))
              .fontSize(13)
              .lineHeight(22)
              .fontColor(C.ink)
              .margin({ top: 4 })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 12, right: 12, top: 10, bottom: 10 })
          .borderRadius(10)
          .backgroundColor(C.paper2)
          .margin({ top: 10 })
        }
        Text(`记于 ${formatShortDate(item.createdAt)} · 结案 ${formatShortDate(item.updatedAt)}`)
          .fontSize(9.5)
          .fontColor(C.ink3)
          .margin({ top: 8 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ top: 16, bottom: 16 })
      .border({ width: { bottom: 1 }, color: C.ruleSoft })
      .gesture(LongPressGesture()
        .onAction((event: GestureEvent) => {
          this.menuThought = item;
          if (event.fingerList.length > 0) {
            this.thoughtMenuX = event.fingerList[0].localX;
            this.thoughtMenuY = event.fingerList[0].localY;
          }
          this.thoughtMenuShown = true;
        }))
      .bindPopup(
        this.thoughtMenuShown && this.menuThought !== null && this.menuThought.id === item.id,
        {
          builder: this.thoughtRowMenu,
          placement: Placement.TopLeft,
          offset: { x: Math.min(this.thoughtMenuX, 220), y: this.thoughtMenuY },
          popupColor: C.paper,
          backgroundBlurStyle: BlurStyle.NONE,
          enableArrow: false,
          mask: false,
          autoCancel: true,
          onStateChange: (state: PopupVisibleState): void => {
            if (!state.isVisible) {
              this.thoughtMenuShown = false;
            }
          }
        })
    }, (item: ThoughtRow) => `${item.id}|${item.content}|${item.conclusion ?? ''}|${item.updatedAt}`)
  }

  /** 待思的长按气泡：无参 @Builder，读 this.menuThought；已结案的给「放回待思」 */
  @Builder
  thoughtRowMenu() {
    Column() {
      if (this.menuThoughtArchived()) {
        Row() {
          Text('放回待思')
            .fontSize(14)
            .fontFamily(SANS)
            .fontColor(C.ink)
        }
        .width('100%')
        .height(44)
        .justifyContent(FlexAlign.Center)
        .border({ width: { bottom: 1 }, color: C.ruleSoft })
        .onClick(() => {
          const item: ThoughtRow | null = this.menuThought;
          if (item !== null) {
            this.thoughtMenuShown = false;
            this.reopen(item);
          }
        })
      } else {
        // 提问卡入口：拿这个想法当引子，挑一个框架逐问问自己（P1-5，只挂待思）
        Row() {
          Text('用框架想一想')
            .fontSize(14)
            .fontFamily(SANS)
            .fontColor(C.ink)
        }
        .width('100%')
        .height(44)
        .justifyContent(FlexAlign.Center)
        .border({ width: { bottom: 1 }, color: C.ruleSoft })
        .onClick(() => {
          const item: ThoughtRow | null = this.menuThought;
          if (item !== null) {
            this.thoughtMenuShown = false;
            openEdit('framework', item.id);
          }
        })
        Row() {
          Text('想明白了')
            .fontSize(14)
            .fontFamily(SANS)
            .fontColor(C.ink)
        }
        .width('100%')
        .height(44)
        .justifyContent(FlexAlign.Center)
        .border({ width: { bottom: 1 }, color: C.ruleSoft })
        .onClick(() => {
          const item: ThoughtRow | null = this.menuThought;
          if (item !== null) {
            this.thoughtMenuShown = false;
            openEdit('think_done', item.id);
          }
        })
      }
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
        const item: ThoughtRow | null = this.menuThought;
        if (item !== null) {
          this.thoughtMenuShown = false;
          this.confirmThoughtDelete(item);
        }
      })
    }
    .width(132)
    .backgroundColor(C.paper)
    .borderRadius(S.smallRadius)
    .border({ width: 1, color: C.ruleSoft })
  }

  @Builder
  taskRow(item: TodoRow) {
    Row() {
      Row() {
        if (item.done === 1) {
          Text('✓').fontSize(12).fontColor(C.paper)
        }
      }
      .width(DOT_SIZE)
      .height(DOT_SIZE)
      .borderRadius(DOT_SIZE / 2)
      .border({ width: 1.4, color: item.done === 1 ? C.sage : C.ink3 })
      .backgroundColor(item.done === 1 ? C.sage : C.paper)
      .justifyContent(FlexAlign.Center)
      .margin({ top: 0, right: 12 })
      // 视觉上仍是小圆圈，热区放大到 44×44：单手握持时不用瞄准，也不会吃掉右边的标题
      .responseRegion({
        x: -(DOT_HIT - DOT_SIZE) / 2 - 4,
        y: -(DOT_HIT - DOT_SIZE) / 2,
        width: DOT_HIT,
        height: DOT_HIT
      })
      .onClick(() => this.toggle(item))

      Column() {
        Text(item.title)
          .fontSize(13.5)
          .lineHeight(21)
          .fontColor(item.done === 1 ? C.ink3 : C.ink)
          .decoration({
            type: item.done === 1 ? TextDecorationType.LineThrough : TextDecorationType.None,
            color: C.ink3
          })
        Row() {
          Row()
            .width(5)
            .height(5)
            .borderRadius(3)
            .backgroundColor(priorityColor(item.priority))
            .margin({ right: 8 })
          Text(`${dueLabel(item.dueAt)} · ${priorityLabel(item.priority)}优先`)
            .fontSize(10.5)
            .fontColor(C.ink3)
          if (isOverdue(item.dueAt) && item.done === 0) {
            Text('已顺延')
              .fontSize(9.5)
              .fontColor(C.cinnabar)
              .border({ width: 1, color: C.rule })
              .borderRadius(3)
              .padding({ left: 5, right: 5, top: 1, bottom: 1 })
              .margin({ left: 8 })
          }
        }
        .margin({ top: 5 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ top: 14, bottom: 14 })
    .border({ width: { bottom: 1 }, color: C.ruleSoft })
    .alignItems(VerticalAlign.Top)
    // 长按记下行与手指在行内的坐标，气泡贴在手指处（AGENTS.md 3.11）
    .gesture(LongPressGesture()
      .onAction((event: GestureEvent) => {
        this.menuTodo = item;
        if (event.fingerList.length > 0) {
          this.menuX = event.fingerList[0].localX;
          this.menuY = event.fingerList[0].localY;
        }
        this.todoMenuShown = true;
      }))
    .bindPopup(
      this.todoMenuShown && this.menuTodo !== null && this.menuTodo.id === item.id,
      {
        builder: this.rowMenu,
        placement: Placement.TopLeft,
        offset: { x: Math.min(this.menuX, 220), y: this.menuY },
        popupColor: C.paper,
        backgroundBlurStyle: BlurStyle.NONE,
        enableArrow: false,
        mask: false,
        autoCancel: true,
        onStateChange: (state: PopupVisibleState): void => {
          if (!state.isVisible) {
            this.todoMenuShown = false;
          }
        }
      })
  }

  /** 长按行的纸墨气泡菜单：无参 @Builder，读 this.menuTodo */
  @Builder
  rowMenu() {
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
        const item: TodoRow | null = this.menuTodo;
        if (item !== null) {
          this.todoMenuShown = false;
          openEdit('task', item.id);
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
        const item: TodoRow | null = this.menuTodo;
        if (item !== null) {
          this.todoMenuShown = false;
          this.confirmDelete(item);
        }
      })
    }
    .width(132)
    .backgroundColor(C.paper)
    .borderRadius(S.smallRadius)
    .border({ width: 1, color: C.ruleSoft })
  }

  private confirmDelete(item: TodoRow): void {
    this.getUIContext().showAlertDialog({
      title: '删除这条待办？',
      message: `「${item.title}」删掉就找不回来了。`,
      autoCancel: true,
      alignment: DialogAlignment.Bottom,
      primaryButton: {
        value: '再想想',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: C.cinnabar,
        action: () => {
          this.deleteRow(item);
        }
      }
    });
  }

  private async deleteRow(item: TodoRow): Promise<void> {
    await removeTodo(item.id);
    bumpRevision();
    await this.load();
    refreshWidgets(getContext(this) as common.Context).catch(() => {
    });
    if (item.bucket === TodoBucket.Today) {
      // 删了今日待办，汇总提醒重算；通知失败不阻断写库
      syncTodoSummaryReminder(getContext(this) as common.Context).catch(() => {
      });
    }
  }

  @Builder
  statBox(item: StatItem) {
    Column() {
      Text(item.value)
        .fontFamily(SERIF)
        .fontSize(21)
        .fontWeight(FontWeight.Bold)
        .fontColor(C.ink)
      Text(item.label)
        .fontSize(11)
        .fontColor(C.ink3)
        .margin({ top: 3 })
    }
    .alignItems(HorizontalAlign.Start)
    .margin({ right: 22 })
  }

  @Builder
  groupLabel(item: LabelItem) {
    Row() {
      Text(item.text)
        .fontSize(10.5)
        .fontColor(C.ink3)
        .letterSpacing(2)
      Row()
        .height(1)
        .backgroundColor(C.ruleSoft)
        .layoutWeight(1)
        .margin({ left: 10 })
    }
    .width('100%')
    .margin({ top: 22, bottom: 6 })
  }

  /** 待思段走「存个想法」，其余走「新建待办」 */
  private openTaskSheet(): void {
    openSheet(this.pane === 'think' ? 'think' : 'task');
  }
}
