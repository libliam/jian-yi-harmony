/**
 * 语录页 · 路线图第 3 步
 *
 * 分类筛选、收藏、点开详情、记一句 / 剪藏，全部落到 entry 表。
 * tags 的规范化在 EntryRepo 里做，页面只负责展示。
 *
 * 分类只按「标签」一个维度：全部 / 哲思 / 写作 / 生活 / 工作 / 未分类。
 * 「类型」（语录 / 剪藏 / 手记）是录入时的另一个维度，只决定卡片长什么样（剪藏卡带链接），
 * 不再当筛选项，所以 chip 条里没有「剪藏」。
 *
 * 2026-12-03 起的「摘录」：阅读页长按选中收藏的原文 + 感悟，存在另一张表里。
 * 它自带「回原文那一段」的锚点，和语录不是一回事 —— 2026-12-04 起从分类 chip 里拿出来，
 * 做成 chip 条右侧的固定入口，避免和标签维度混在一起。摘录卡片可补写感悟、删掉、
 * 或点「原文 ↗」跳回书里那一段。
 */

import { EntryRow, EntryType, ExcerptRow } from '../db/Models';
import {
  listEntriesByChip, toggleFavorite, countEntries, displayTags
} from '../db/EntryRepo';
import { listExcerpts, countExcerpts, removeExcerpt, updateExcerptNote } from '../db/ExcerptRepo';
import {
  bumpRevision, openSheet, openQuote, openExcerptSource, switchTab,
  QUOTE_CHIP_KEY, setQuoteChip
} from '../common/Bus';
import { C, S, SERIF } from '../common/Theme';
import { formatDotDate } from '../common/DateUtil';
import { PageHead, EmptyState } from './Parts';

/** 分类只按标签一个维度；「摘录」是右侧固定入口，不在这排里；「剪藏」是类型不是分类 */
const QUOTE_CHIPS: string[] = ['全部', '哲思', '写作', '生活', '工作', '未分类'];
/** 底部 tab 里「阅读」的下标，摘录空态指路用 */
const TAB_READER: number = 3;
/** 左右滑动超过这个距离才换分类，避免手一抖就切走（和待办页一致） */
const SWIPE_MIN: number = 56;

@Component
export struct QuoteView {
  @StorageLink('dbRevision') @Watch('onRev') revision: number = 0;
  @State entries: EntryRow[] = [];
  @State excerpts: ExcerptRow[] = [];
  @State total: number = 0;
  @State excerptCount: number = 0;
  /** 记住上次看的分类，横滑和点 chip 都改它 */
  @StorageLink(QUOTE_CHIP_KEY) chip: string = '全部';
  /** 摘录是独立入口，不占分类位；打开时列表显示摘录 */
  @State excerptMode: boolean = false;
  /** 切换时内容沿滑动方向轻推一下再回弹，给方向感 */
  @State paneOffset: number = 0;
  /** chip 条滚到当前选中项；列表切分类后回顶 */
  private chipScroller: Scroller = new Scroller();
  private listScroller: Scroller = new Scroller();

  // 补写 / 修改摘录感悟的浮层：editingId 非空即打开
  @State editingId: string = '';
  @State noteDraft: string = '';

  async aboutToAppear(): Promise<void> {
    await this.load();
    // 记住的分类可能不在首屏，chip 条初始就滚到它
    this.followChip();
  }

  onRev(): void {
    this.load();
  }

  private async load(): Promise<void> {
    this.total = await countEntries();
    this.excerptCount = await countExcerpts();
    if (this.excerptMode) {
      this.excerpts = await listExcerpts();
      this.entries = [];
    } else {
      this.entries = await listEntriesByChip(this.chip);
      this.excerpts = [];
    }
  }

  /** 点 chip 和左右滑动共用的切换入口：写持久化、重拉数据、chip 条跟随、列表回顶 */
  private async goChip(chip: string, step: number = 0): Promise<void> {
    if (chip === this.chip && !this.excerptMode) {
      return;
    }
    // 先按方向轻推，再在动画里归位；首帧被合并也不影响切换本身
    if (step !== 0) {
      this.paneOffset = step > 0 ? 26 : -26;
      this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
        this.paneOffset = 0;
      });
    }
    // 从摘录入口切回任一分类：退出摘录模式
    this.excerptMode = false;
    setQuoteChip(chip);
    await this.load();
    this.followChip();
    this.resetScroll();
  }

  private async pickChip(chip: string): Promise<void> {
    await this.goChip(chip);
  }

  /** 摘录入口：独立开关，不影响记住的分类；再点一次回语录 */
  private async toggleExcerpt(): Promise<void> {
    this.excerptMode = !this.excerptMode;
    await this.load();
    this.resetScroll();
  }

  /** step = 1 往后一类，-1 往前一类；到头就不动，不循环 */
  private swipeChip(step: number): void {
    // 摘录是独立入口，不在分类序列里，横滑不生效
    if (this.excerptMode) {
      return;
    }
    const cur: number = QUOTE_CHIPS.indexOf(this.chip);
    const next: number = (cur < 0 ? 0 : cur) + step;
    if (next < 0 || next >= QUOTE_CHIPS.length) {
      return;
    }
    this.goChip(QUOTE_CHIPS[next], step);
  }

  /** chip 条把选中项滚到可见；组件还没挂上时 scrollToIndex 会抛，忽略即可 */
  private followChip(): void {
    try {
      this.chipScroller.scrollToIndex(QUOTE_CHIPS.indexOf(this.chip), true, ScrollAlign.CENTER);
    } catch (err) {
      // 首次布局前调用会抛，忽略
    }
  }

  private resetScroll(): void {
    try {
      this.listScroller.scrollEdge(Edge.Top);
    } catch (err) {
      // 列表还没挂上时调用会抛，忽略即可
    }
  }

  private async star(item: EntryRow): Promise<void> {
    await toggleFavorite(item.id, item.favorite === 0);
    bumpRevision();
    await this.load();
  }

  /** 摘录的感悟就地补写：编辑器只改 note，原文和定位锚点不动 */
  private startEdit(item: ExcerptRow): void {
    this.editingId = item.id;
    this.noteDraft = item.note ?? '';
  }

  private async saveNote(): Promise<void> {
    if (this.editingId.length === 0) {
      return;
    }
    await updateExcerptNote(this.editingId, this.noteDraft);
    this.editingId = '';
    bumpRevision();
    await this.load();
  }

  private async confirmRemove(item: ExcerptRow): Promise<void> {
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '删除这条摘录？',
        message: '原文和感悟会一起删掉，书的正文不受影响。',
        buttons: [
          { text: '取消', color: C.ink3 },
          { text: '删除', color: C.cinnabar }
        ]
      });
      if (result.index !== 1) {
        return;
      }
    } catch (e) {
      return;
    }
    await removeExcerpt(item.id);
    bumpRevision();
    await this.load();
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        PageHead({
          eyebrow: 'Memory',
          title: '语录',
          meta: this.excerptMode
            ? `${this.excerpts.length} 条 · 摘自书`
            : `${this.total} 句 · 已记`
        })

        Row() {
          Scroll(this.chipScroller) {
            Row() {
              ForEach(QUOTE_CHIPS, (chip: string) => {
                Text(chip)
                  .fontSize(11.5)
                  .fontColor(this.chip === chip && !this.excerptMode ? C.paper : C.ink2)
                  .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                  .borderRadius(S.pill)
                  .border({ width: 1, color: this.chip === chip && !this.excerptMode ? C.ink : C.rule })
                  .backgroundColor(this.chip === chip && !this.excerptMode ? C.ink : C.paper)
                  .margin({ right: 8 })
                  .onClick(() => this.pickChip(chip))
              }, (chip: string) => chip)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .layoutWeight(1)

          // 摘录是独立入口，固定在右侧不参与横滑；朱砂色区别于标签维度
          Text(`摘录 ${this.excerptCount}`)
            .fontSize(11.5)
            .fontColor(this.excerptMode ? C.paper : C.cinnabar)
            .padding({ left: 12, right: 12, top: 7, bottom: 7 })
            .borderRadius(S.pill)
            .border({ width: 1, color: C.cinnabar })
            .backgroundColor(this.excerptMode ? C.cinnabar : C.paper)
            .margin({ left: 4 })
            .onClick(() => this.toggleExcerpt())
        }
        .width('100%')
        .padding({ bottom: 18 })

        Scroll(this.listScroller) {
          Column() {
            if (this.excerptMode) {
              this.excerptList()
            } else if (this.entries.length === 0) {
              EmptyState({
                mark: '“',
                text: '这个分类下还没有句子。\n遇到打动你的话，就记下来吧。',
                action: '记一句',
                sheet: 'quote'
              })
            } else {
              ForEach(this.entries, (item: EntryRow) => {
                if (item.type === EntryType.Snippet) {
                  this.snippetCard(item)
                } else {
                  this.quoteCard(item)
                }
                // key 要带 favorite / content：点☆收藏、编辑正文后这一行才会重画（AGENTS.md 3.7）
              }, (item: EntryRow) =>
                `${item.id}|${item.favorite}|${item.content}|${item.source}|${item.url}|${item.tags}`)
            }

            if (!this.excerptMode) {
              Button('＋　记下一句话 / 粘贴一条剪藏')
                .fontSize(12)
                .fontColor(C.ink3)
                .backgroundColor(C.paper)
                .border({ width: 1, color: C.rule, style: BorderStyle.Dashed })
                .borderRadius(14)
                .width('100%')
                .padding({ top: 14, bottom: 14 })
                .margin({ top: 6 })
                .onClick(() => openSheet('quote'))
            }
          }
          .width('100%')
          .padding({ bottom: S.contentBottom })
          .translate({ x: this.paneOffset })
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        // 左右滑动切换标签分类（全部 → 哲思 → 写作 …）。只认横向，竖向滚动不受影响
        .gesture(
          PanGesture({ direction: PanDirection.Horizontal, distance: 14 })
            .onActionEnd((event: GestureEvent) => {
              if (event.offsetX <= -SWIPE_MIN) {
                this.swipeChip(1);
              } else if (event.offsetX >= SWIPE_MIN) {
                this.swipeChip(-1);
              }
            })
        )
      }
      .width('100%')
      .height('100%')
      .padding({ left: S.pad, right: S.pad })

      if (this.editingId.length > 0) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('#441B1917')
          .onClick(() => {
            this.editingId = '';
          })

        this.notePanel()
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 摘录分段：空态要说清楚「怎么产生摘录」，别只写暂无 */
  @Builder
  excerptList() {
    if (this.excerpts.length === 0) {
      Column() {
        Text('“')
          .fontFamily(SERIF)
          .fontSize(32)
          .fontColor(C.ink3)
          .opacity(0.5)
        Text('还没有摘录。\n阅读时把翻页方式切成「上下」，长按选中一句，\n就能收藏到这里。')
          .fontSize(11.5)
          .lineHeight(22)
          .fontColor(C.ink3)
          .textAlign(TextAlign.Center)
          .margin({ top: 14 })
        Button('去书架')
          .fontSize(11)
          .fontColor(C.ink2)
          .backgroundColor(C.paper)
          .border({ width: 1, color: C.rule })
          .borderRadius(S.pill)
          .padding({ left: 18, right: 18, top: 9, bottom: 9 })
          .margin({ top: 18 })
          .onClick(() => switchTab(TAB_READER))
      }
      .width('100%')
      .padding({ top: 40, bottom: 34 })
    } else {
      ForEach(this.excerpts, (item: ExcerptRow) => {
        this.excerptCard(item)
        // key 带上 note / quoteText：改完感悟这张卡才会重画
      }, (item: ExcerptRow) => `${item.id}|${item.note}|${item.updatedAt}`)
    }
  }

  @Builder
  excerptCard(item: ExcerptRow) {
    Column() {
      Row() {
        Text(item.bookTitle)
          .fontFamily(SERIF)
          .fontSize(11)
          .fontColor(C.ink3)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(formatDotDate(item.createdAt))
          .fontSize(9.5)
          .fontColor(C.ink3)
          .margin({ left: 10 })
      }
      .width('100%')

      Text(item.quoteText)
        .fontFamily(SERIF)
        .fontSize(15)
        .lineHeight(29)
        .fontColor(C.ink)
        .textAlign(TextAlign.JUSTIFY)
        .maxLines(8)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .padding({ left: 12, right: 6 })
        .border({ width: { left: 2 }, color: C.cinnabar })
        .margin({ top: 12 })

      if (item.note !== null && item.note.length > 0) {
        Text(item.note)
          .fontSize(12)
          .lineHeight(22)
          .fontColor(C.ink2)
          .width('100%')
          .padding({ left: 12 })
          .border({ width: { left: 2 }, color: C.rule })
          .margin({ top: 12 })
      }

      Row() {
        Text('原文 ↗')
          .fontSize(10.5)
          .fontColor(C.cinnabar)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .onClick(() => openExcerptSource(item.bookId, item.chapter, item.paraIndex))
        Blank()
        Text(item.note === null || item.note.length === 0 ? '补一句' : '改一句')
          .fontSize(10.5)
          .fontColor(C.ink3)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .onClick(() => this.startEdit(item))
        Text('删除')
          .fontSize(10.5)
          .fontColor(C.ink3)
          .padding({ left: 12, right: 8, top: 8, bottom: 8 })
          .onClick(() => this.confirmRemove(item))
      }
      .width('100%')
      .margin({ top: 6 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding({ top: 18, bottom: 14 })
    .border({ width: { top: 1 }, color: C.rule })
    .alignItems(HorizontalAlign.Start)
  }

  /** 补写感悟的浮层：和录入弹层同一套纸墨样式 */
  @Builder
  notePanel() {
    Column() {
      Text('写一句想法')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(C.ink)
        .alignSelf(ItemAlign.Start)

      TextArea({ placeholder: '这句话让你想到什么', text: this.noteDraft })
        .width('100%')
        .fontSize(13)
        .fontColor(C.ink)
        .placeholderColor(C.ink3)
        .backgroundColor(C.paper2)
        .borderRadius(10)
        .height(110)
        .padding(12)
        .margin({ top: 14 })
        .onChange((value: string) => {
          this.noteDraft = value;
        })

      Row() {
        Button('取消')
          .layoutWeight(1)
          .fontSize(12)
          .fontColor(C.ink2)
          .backgroundColor(C.paper)
          .border({ width: 1, color: C.rule })
          .borderRadius(S.smallRadius)
          .padding({ top: 13, bottom: 13 })
          .onClick(() => {
            this.editingId = '';
          })

        Button('存下')
          .layoutWeight(1)
          .fontSize(12)
          .fontColor(C.paper)
          .backgroundColor(C.ink)
          .borderRadius(S.smallRadius)
          .padding({ top: 13, bottom: 13 })
          .margin({ left: 10 })
          .onClick(() => this.saveNote())
      }
      .width('100%')
      .margin({ top: 16 })
    }
    .width('88%')
    .padding({ left: 18, right: 18, top: 18, bottom: 16 })
    .borderRadius(S.cardRadius)
    .backgroundColor(C.paper)
    .border({ width: 1, color: C.rule })
    .shadow({ radius: 20, color: '#221B1917', offsetX: 0, offsetY: 8 })
    .margin({ bottom: 28 })
    .onClick(() => {
    })
  }

  @Builder
  quoteCard(item: EntryRow) {
    Column() {
      Text('“')
        .fontFamily(SERIF)
        .fontSize(30)
        .fontColor(C.cinnabar)
        .opacity(0.5)
        .height(30)
        .alignSelf(ItemAlign.Start)

      Text(item.content)
        .fontFamily(SERIF)
        .fontSize(16.5)
        .lineHeight(32)
        .fontColor(C.ink)
        .textAlign(TextAlign.JUSTIFY)
        .margin({ top: 2 })

      Row() {
        Text(item.source ? item.source : displayTags(item.tags))
          .fontSize(11)
          .fontColor(C.ink3)
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Row() {
          Text(item.favorite === 1 ? '★' : '☆')
            .fontSize(12)
            .fontColor(item.favorite === 1 ? C.cinnabar : C.ink3)
          Text('收藏')
            .fontSize(10.5)
            .fontColor(item.favorite === 1 ? C.cinnabar : C.ink3)
            .margin({ left: 4 })
        }
        .onClick(() => this.star(item))
      }
      .width('100%')
      .margin({ top: 12 })
    }
    .width('100%')
    .padding({ top: 20, bottom: 22 })
    .border({ width: { top: 1 }, color: C.rule })
    .alignItems(HorizontalAlign.Start)
    .onClick(() => openQuote(item.id))
  }

  @Builder
  snippetCard(item: EntryRow) {
    Column() {
      Row() {
        Text('剪藏')
          .fontSize(9.5)
          .fontColor(C.ink2)
          .border({ width: 1, color: C.rule })
          .borderRadius(3)
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        Text(formatDotDate(item.createdAt))
          .fontSize(9.5)
          .fontColor(C.ink3)
          .margin({ left: 8 })
      }
      .width('100%')

      Text(item.source ? item.source : '网页剪藏')
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(C.ink)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 10 })

      Text(item.content)
        .fontSize(12)
        .lineHeight(23)
        .fontColor(C.ink2)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 8 })

      if (item.url !== null) {
        Text('阅读原文 →')
          .fontSize(10)
          .fontColor(C.cinnabar)
          .margin({ top: 11 })
      }
    }
    .width('100%')
    .padding({ top: 18, bottom: 20 })
    .border({ width: { top: 1 }, color: C.rule })
    .alignItems(HorizontalAlign.Start)
    .onClick(() => openQuote(item.id))
  }
}
