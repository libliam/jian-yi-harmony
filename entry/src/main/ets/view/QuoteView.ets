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
 * 它自带「回原文那一段」的锚点，和语录不是一回事 —— 2026-12-29 起按用户反馈放回同一条 chip 条：
 * 固定排在「全部」后面，用朱砂色区分（不再单拎在右侧，避免视觉割裂 / 压住下面的内容）。
 * 摘录卡片可补写感悟、删掉、或点「原文 ↗」跳回书里那一段。
 */

import { common } from '@kit.AbilityKit';
import { EntryRow, EntryType, ExcerptRow } from '../db/Models';
import {
  listEntriesByChip, toggleFavorite, countEntries, displayTags
} from '../db/EntryRepo';
import { listExcerpts, countExcerpts, removeExcerpt, updateExcerptNote } from '../db/ExcerptRepo';
import {
  bumpRevision, openSheet, openQuote, openExcerptSource, switchTab,
  QUOTE_CHIP_KEY, QUOTE_EXCERPT_KEY, QUOTE_PENDING_KEY, setQuoteChip, openThemes
} from '../common/Bus';
import { C, S, SERIF } from '../common/Theme';
import { formatDotDate } from '../common/DateUtil';
import { stopSpeak, toggleSpeak } from '../common/Tts';
import { shareText } from '../common/ShareUtil';
import { PageHead, EmptyState } from './Parts';

/** 分类只按标签一个维度；「剪藏」是类型不是分类 */
const CHIP_ALL: string = '全部';
/** 摘录入口固定排在「全部」后面，跟标签共用一条 chip 条（2026-12-29） */
const CHIP_EXCERPT: string = '摘录';
const TAG_CHIPS: string[] = ['哲思', '写作', '生活', '工作', '未分类'];
/** 底部 tab 里「阅读」的下标，摘录空态指路用 */
const TAB_READER: number = 3;

@Component
export struct QuoteView {
  @StorageLink('dbRevision') @Watch('onRev') revision: number = 0;
  @State entries: EntryRow[] = [];
  @State excerpts: ExcerptRow[] = [];
  @State total: number = 0;
  @State excerptCount: number = 0;
  /** 记住上次看的分类，点 chip 切；2026-12-11 去掉横滑，分类多时标签看不全 */
  @StorageLink(QUOTE_CHIP_KEY) chip: string = '全部';
  /** 摘录是独立入口，不占分类位；打开时列表显示摘录。今日页点旧摘录时由一次性标记切过来 */
  @State excerptMode: boolean = false;
  /** 外部入口的一次性标记：今日页点旧摘录 / 桌面「今日一句」点某条语录 */
  @StorageLink(QUOTE_EXCERPT_KEY) @Watch('onEntryFlags') excerptFlag: boolean = false;
  @StorageLink(QUOTE_PENDING_KEY) @Watch('onEntryFlags') quotePending: string = '';
  /** chip 条滚到当前选中项；列表切分类后回顶 */
  private chipScroller: Scroller = new Scroller();
  private listScroller: Scroller = new Scroller();

  /** 正在朗读的条目 id（common/Tts 写 AppStorage）；摘录卡片据此显示「■ 停」 */
  @StorageLink('ttsSpeakingId') speakingId: string = '';

  // 补写 / 修改摘录感悟的浮层：editingId 非空即打开
  @State editingId: string = '';
  @State noteDraft: string = '';

  aboutToDisappear(): void {
    // 切走 tab / 页面销毁时别让声音跟过去
    stopSpeak();
  }

  async aboutToAppear(): Promise<void> {
    // 从今日页点旧摘录进来：一次性切到摘录入口；标记取完就清，下一次普通切到语录页仍默认看语录
    if (this.excerptFlag) {
      this.excerptFlag = false;
      this.excerptMode = true;
    }
    await this.load();
    // 记住的分类可能不在首屏，chip 条初始就滚到它
    this.followChip();
    this.consumePendingQuote();
  }

  /** 语录页已挂载时（停在 tab 1）收到外部入口标记：就地切换 / 打开详情 */
  onEntryFlags(): void {
    if (this.excerptFlag) {
      this.excerptFlag = false;
      if (!this.excerptMode) {
        this.excerptMode = true;
        this.load();
        this.followChip();
        this.resetScroll();
      }
    }
    this.consumePendingQuote();
  }

  /** 桌面「今日一句」要打开的语录：取走 id 清掉标记，再压详情页 */
  private consumePendingQuote(): void {
    if (this.quotePending.length > 0) {
      const id: string = this.quotePending;
      this.quotePending = '';
      openQuote(id);
    }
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

  /**
   * 切换 chip：写持久化、重拉数据、chip 条跟随、列表回顶。
   * 「摘录」与标签共用一套单选语义：点摘录只是切到摘录列表，不改记住的分类；
   * 点任一标签 / 全部就退出摘录模式。再点当前已选的 chip 不做任何事。
   */
  private async goChip(chip: string): Promise<void> {
    stopSpeak();
    if (chip === CHIP_EXCERPT) {
      if (this.excerptMode) {
        return;
      }
      this.excerptMode = true;
      await this.load();
      this.followChip();
      this.resetScroll();
      return;
    }
    if (chip === this.chip && !this.excerptMode) {
      return;
    }
    // 从摘录切回任一分类：退出摘录模式
    this.excerptMode = false;
    setQuoteChip(chip);
    await this.load();
    this.followChip();
    this.resetScroll();
  }

  private async pickChip(chip: string): Promise<void> {
    await this.goChip(chip);
  }

  /** chip 条把选中项滚到可见；组件还没挂上时 scrollToIndex 会抛，忽略即可 */
  private followChip(): void {
    let index: number = 0;
    if (this.excerptMode) {
      index = 1;
    } else if (this.chip !== CHIP_ALL) {
      const tagIndex: number = TAG_CHIPS.indexOf(this.chip);
      index = tagIndex >= 0 ? tagIndex + 2 : 0;
    }
    try {
      this.chipScroller.scrollToIndex(index, true, ScrollAlign.CENTER);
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
    // 删掉的这条如果正在朗读，先把声音停掉
    if (this.speakingId === item.id) {
      stopSpeak();
    }
    await removeExcerpt(item.id);
    bumpRevision();
    await this.load();
  }

  /** 朗读一条摘录：读原文，不读感悟（感悟是自己写的，听原文才是回看） */
  private async speakExcerpt(item: ExcerptRow): Promise<void> {
    const ok: boolean = await toggleSpeak(item.id, item.quoteText);
    if (!ok) {
      this.getUIContext().getPromptAction().showToast({ message: '这台设备暂时无法朗读', duration: 1800 });
    }
  }

  /** 分享一条摘录：原文 + 出处 + 感悟（有的话） */
  private shareExcerpt(item: ExcerptRow): void {
    let body: string = `${item.quoteText}\n—— ${item.bookTitle}`;
    if (item.note !== null && item.note.length > 0) {
      body = `${body}\n\n${item.note}`;
    }
    shareText(getContext(this) as common.UIAbilityContext, body, '简忆 · 摘录').catch((): void => {
    });
  }

  /**
   * chip 条里的一颗：accent=true 是「摘录」入口（朱砂色），其余是标签分类。
   * 选中态必须在 builder 体内直接读 this.excerptMode / this.chip，不能用值参传 active：
   * @Builder 按值传参不建立状态依赖，切换分类时 chip 样式会停在旧态（真机 2026-12-29 踩到）。
   */
  @Builder
  chipPill(tag: string, accent: boolean) {
    // 摘录条数也在 builder 体内读 this.excerptCount，否则按值传 label 会停在初次渲染的「摘录 0」
    Text(accent ? `摘录 ${this.excerptCount}` : tag)
      .fontSize(11.5)
      .fontColor((accent ? this.excerptMode : (!this.excerptMode && this.chip === tag))
        ? C.paper : (accent ? C.cinnabar : C.ink2))
      .padding({ left: 13, right: 13, top: 6, bottom: 6 })
      .borderRadius(S.pill)
      .border({
        width: 1,
        color: accent ? C.cinnabar : ((!this.excerptMode && this.chip === tag) ? C.ink : C.rule)
      })
      .backgroundColor((accent ? this.excerptMode : (!this.excerptMode && this.chip === tag))
        ? (accent ? C.cinnabar : C.ink) : C.paper)
      .margin({ right: 6 })
      .onClick(() => {
        this.pickChip(accent ? CHIP_EXCERPT : tag);
      })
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

        // 全部 / 摘录 / 各标签同一条 chip 条：摘录紧挨「全部」，用朱砂色区分
        Row() {
          Scroll(this.chipScroller) {
            Row() {
              this.chipPill(CHIP_ALL, false)
              this.chipPill('', true)
              ForEach(TAG_CHIPS, (chip: string) => {
                this.chipPill(chip, false)
              }, (chip: string) => chip)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .layoutWeight(1)
          // 主题聚合入口：固定在 chip 条右侧不随滚动，独立页面（不占分类位）
          Text('主题 ›')
            .fontSize(11.5)
            .fontColor(C.cinnabar)
            .padding({ left: 10, right: 2, top: 6, bottom: 6 })
            .onClick(() => openThemes())
        }
        .width('100%')
        .padding({ bottom: 10 })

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
                .padding({ top: 11, bottom: 11 })
                .margin({ top: 2 })
                .onClick(() => openSheet('quote'))
            }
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
      .padding({ top: 24, bottom: 24 })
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
        .lineHeight(26)
        .fontColor(C.ink)
        .textAlign(TextAlign.JUSTIFY)
        .maxLines(8)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .padding({ left: 12, right: 6 })
        .border({ width: { left: 2 }, color: C.cinnabar })
        .margin({ top: 8 })

      if (item.note !== null && item.note.length > 0) {
        Text(item.note)
          .fontSize(12)
          .lineHeight(20)
          .fontColor(C.ink2)
          .width('100%')
          .padding({ left: 12 })
          .border({ width: { left: 2 }, color: C.rule })
          .margin({ top: 8 })
      }

      Row() {
        Text('原文 ↗')
          .fontSize(10.5)
          .fontColor(C.cinnabar)
          .padding({ left: 12, right: 8, top: 8, bottom: 8 })
          .onClick(() => {
            // 跳回书里那一段：别让朗读声跟着进阅读页
            stopSpeak();
            openExcerptSource(item.bookId, item.chapter, item.paraIndex);
          })
        Text(this.speakingId === item.id ? '■ 停' : '朗读')
          .fontSize(10.5)
          .fontColor(this.speakingId === item.id ? C.cinnabar : C.ink3)
          .padding({ left: 8, right: 8, top: 8, bottom: 8 })
          .onClick(() => {
            this.speakExcerpt(item).catch((): void => {
            });
          })
        Blank()
        Text('分享')
          .fontSize(10.5)
          .fontColor(C.ink3)
          .padding({ left: 8, right: 8, top: 8, bottom: 8 })
          .onClick(() => this.shareExcerpt(item))
        Text(item.note === null || item.note.length === 0 ? '补一句' : '改一句')
          .fontSize(10.5)
          .fontColor(C.ink3)
          .padding({ left: 8, right: 8, top: 8, bottom: 8 })
          .onClick(() => this.startEdit(item))
        Text('删除')
          .fontSize(10.5)
          .fontColor(C.ink3)
          .padding({ left: 8, right: 8, top: 8, bottom: 8 })
          .onClick(() => this.confirmRemove(item))
      }
      .width('100%')
      .margin({ top: 2 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding({ top: 13, bottom: 10 })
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
        .fontSize(24)
        .fontColor(C.cinnabar)
        .opacity(0.5)
        .height(22)
        .alignSelf(ItemAlign.Start)

      Text(item.content)
        .fontFamily(SERIF)
        .fontSize(15.5)
        .lineHeight(29)
        .fontColor(C.ink)
        .textAlign(TextAlign.JUSTIFY)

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
      .margin({ top: 8 })
    }
    .width('100%')
    .padding({ top: 13, bottom: 15 })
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
        .margin({ top: 8 })

      Text(item.content)
        .fontSize(12)
        .lineHeight(21)
        .fontColor(C.ink2)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 6 })

      if (item.url !== null) {
        Text('阅读原文 →')
          .fontSize(10)
          .fontColor(C.cinnabar)
          .margin({ top: 8 })
      }
    }
    .width('100%')
    .padding({ top: 13, bottom: 15 })
    .border({ width: { top: 1 }, color: C.rule })
    .alignItems(HorizontalAlign.Start)
    .onClick(() => openQuote(item.id))
  }
}
