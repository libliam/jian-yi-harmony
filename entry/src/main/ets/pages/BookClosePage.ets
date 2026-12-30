/**
 * 简忆 · 合上书（阅读收尾页）
 *
 * 独立的 @Entry 页面，压入 router 系统页面栈：系统返回键 / 侧滑返回逐层 pop。
 *
 * 读完一本书不再只是进度条走到头：把这本书的摘录摊开回看一遍，
 * 值得记的收进语录，想说的写成一条手记，最后点「合上这本书」。
 * 只在本页收尾，不改书的内容；点「合上」才写 book.finished_at 并把进度补到 100%。
 */

import { BookRow, EntryRow, EntryType, ExcerptRow } from '../db/Models';
import { getBook, finishBook } from '../db/BookRepo';
import { listExcerptsByBook } from '../db/ExcerptRepo';
import { addEntry, listQuotesBySource } from '../db/EntryRepo';
import { attachUiContext, bumpRevision, CLOSE_BOOK_KEY, guardLock, returnToHome } from '../common/Bus';
import { C, S, SERIF } from '../common/Theme';
import { formatDotDate } from '../common/DateUtil';

/** 页面上的一条摘录：带「是否已收进语录」的展示态，改它要整组换新数组才会重画 */
interface CloseExcerpt {
  excerpt: ExcerptRow;
  promoted: boolean;
}

/** 摘录升格后写进 entry 的正文：原文唯一；摘录有感悟时另起一行一并收下 */
function promotedContent(ex: ExcerptRow): string {
  const note: string | null = ex.note;
  if (note !== null && note.length > 0) {
    return `${ex.quoteText}\n\n${note}`;
  }
  return ex.quoteText;
}

/** 已经收下过？按「正文等于原文，或以原文开头另起感悟」判断（摘录表没有存 entryId） */
function alreadyPromoted(quotes: EntryRow[], ex: ExcerptRow): boolean {
  for (const q of quotes) {
    if (q.content === ex.quoteText || q.content.startsWith(`${ex.quoteText}\n`)) {
      return true;
    }
  }
  return false;
}

@Entry
@Component
struct BookClosePage {
  @State loading: boolean = true;
  @State missing: boolean = false;
  @State bookTitle: string = '';
  @State bookAuthor: string = '';
  /** 语录出处，统一成「作者《书名》」 */
  @State bookSource: string = '';
  @State finishedAt: number | null = null;
  @State items: CloseExcerpt[] = [];
  @State reflection: string = '';
  @State busy: boolean = false;
  @State hint: string = '';
  private bookId: string = '';

  async aboutToAppear(): Promise<void> {
    this.bookId = AppStorage.get<string>(CLOSE_BOOK_KEY) ?? '';
    if (this.bookId.length === 0) {
      this.loading = false;
      this.missing = true;
      return;
    }
    try {
      const book: BookRow | null = await getBook(this.bookId);
      if (book === null) {
        this.loading = false;
        this.missing = true;
        return;
      }
      this.bookTitle = book.title;
      const author: string = book.author !== null ? book.author.trim() : '';
      this.bookAuthor = author.length > 0 ? author : '佚名';
      this.bookSource = author.length > 0 ? `${author}《${book.title}》` : `《${book.title}》`;
      this.finishedAt = book.finishedAt;

      const excerpts: ExcerptRow[] = await listExcerptsByBook(book.id);
      const quotes: EntryRow[] = await listQuotesBySource(this.bookSource);
      const items: CloseExcerpt[] = [];
      for (const ex of excerpts) {
        items.push({ excerpt: ex, promoted: alreadyPromoted(quotes, ex) });
      }
      this.items = items;
      this.loading = false;
    } catch (err) {
      this.loading = false;
      this.missing = true;
    }
  }

  onPageShow(): void {
    attachUiContext(this.getUIContext());
    guardLock();
  }

  private back(): void {
    this.getUIContext().getRouter().back();
  }

  private toast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message: message, duration: 1800 });
  }

  /** 收进语录：正文 = 原文（有感悟另起一行），出处 = 《书名》 */
  private async promote(excerptId: string): Promise<void> {
    if (this.busy) {
      return;
    }
    let target: CloseExcerpt | null = null;
    for (const it of this.items) {
      if (it.excerpt.id === excerptId) {
        target = it;
        break;
      }
    }
    if (target === null || target.promoted) {
      return;
    }
    this.busy = true;
    try {
      await addEntry(EntryType.Quote, promotedContent(target.excerpt), this.bookSource, null, '');
      const next: CloseExcerpt[] = [];
      for (const it of this.items) {
        if (it.excerpt.id === excerptId) {
          next.push({ excerpt: it.excerpt, promoted: true });
        } else {
          next.push(it);
        }
      }
      this.items = next;
      bumpRevision();
      this.hint = '已收进语录，在「语录 · 全部」里能看到。';
    } catch (err) {
      this.hint = '保存失败，请重试。';
    }
    this.busy = false;
  }

  /** 读后感存成手记（entry type=note），出处同上；写第二条也可以 */
  private async saveReflection(): Promise<void> {
    if (this.busy) {
      return;
    }
    const text: string = this.reflection.trim();
    if (text.length === 0) {
      this.hint = '先写一句读后感吧，一句话也算。';
      return;
    }
    this.busy = true;
    try {
      await addEntry(EntryType.Note, text, this.bookSource, null, '');
      this.reflection = '';
      bumpRevision();
      this.hint = '读后感已存成手记，在「语录 · 全部」里。';
      // 清空输入框会再触发一次 onChange 把 hint 冲掉（真机实测页内提示不出现），补一条 Toast 确保看得见
      this.toast(this.hint);
    } catch (err) {
      this.hint = '保存失败，请重试。';
    }
    this.busy = false;
  }

  /** 合上：第一次写 finished_at 与 100%；已经合上时按钮只是返回书架 */
  private async finish(): Promise<void> {
    if (this.busy) {
      return;
    }
    if (this.finishedAt !== null) {
      // 文案是「回书架」：直接退回 Index 的阅读页，别只弹回阅读页
      returnToHome();
      return;
    }
    this.busy = true;
    try {
      await finishBook(this.bookId);
      this.finishedAt = Date.now();
      bumpRevision();
      this.toast(`已合上《${this.bookTitle}》`);
      this.back();
    } catch (err) {
      this.hint = '没能记下，请再试一次。';
    }
    this.busy = false;
  }

  private finishedLabel(): string {
    if (this.finishedAt === null) {
      return '';
    }
    return `已于 ${formatDotDate(this.finishedAt)} 合上`;
  }

  @Builder
  excerptCard(item: CloseExcerpt) {
    Column() {
      Text(item.excerpt.quoteText)
        .fontFamily(SERIF)
        .fontSize(14.5)
        .lineHeight(27)
        .fontColor(C.ink)
        .width('100%')
      if (item.excerpt.note !== null && item.excerpt.note.length > 0) {
        Text(item.excerpt.note)
          .fontSize(12.5)
          .lineHeight(22)
          .fontColor(C.ink2)
          .width('100%')
          .margin({ top: 8 })
      }
      Row() {
        Text(item.promoted ? '已收下' : '值得记？')
          .fontSize(10)
          .fontColor(C.ink3)
        Blank()
        Text(item.promoted ? '已收进语录' : '收为语录')
          .fontSize(11)
          .fontColor(item.promoted ? C.ink3 : C.cinnabar)
          .padding({ left: 14, right: 14, top: 7, bottom: 7 })
          .borderRadius(S.pill)
          .border({ width: 1, color: item.promoted ? C.ruleSoft : C.cinnabar })
          .onClick(() => {
            if (!item.promoted) {
              this.promote(item.excerpt.id);
            }
          })
      }
      .width('100%')
      .margin({ top: 12 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(14)
    .borderRadius(S.smallRadius)
    .backgroundColor(C.paper2)
    .border({ width: 1, color: C.ruleSoft })
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Stack() {
    Column() {
      Row() {
        Text('‹ 返回')
          .fontSize(12.5)
          .fontColor(C.ink2)
          .onClick(() => this.back())
        Blank()
        Text('合上书')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(C.ink)
        Blank()
      }
      .width('100%')
      .padding({ top: 14, bottom: 10 })

      if (this.loading) {
        Column() {
          Text('正在翻看这本书…')
            .fontSize(12)
            .fontColor(C.ink3)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.missing) {
        Column() {
          Text('这本书不在书架上了。')
            .fontSize(12)
            .fontColor(C.ink3)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        Scroll() {
          Column() {
            Text(this.bookTitle)
              .fontFamily(SERIF)
              .fontSize(26)
              .fontWeight(FontWeight.Bold)
              .fontColor(C.ink)
              .width('100%')
            Text(this.finishedAt === null ? `${this.bookAuthor} · 读完了` : `${this.bookAuthor} · ${this.finishedLabel()}`)
              .fontSize(11)
              .fontColor(C.ink3)
              .width('100%')
              .margin({ top: 8 })

            Text(this.finishedAt === null
              ? '回头看看这本书里留下的句子。\n值得记的收进语录，想说的写一句读后感。不写也不算没读完。'
              : '这本书已经合上。想补收一句、补写几句，随时都可以。')
              .fontSize(12)
              .lineHeight(23)
              .fontColor(C.ink2)
              .width('100%')
              .margin({ top: 14 })

            Row() {
              Text(`这本书的摘录 · ${this.items.length} 条`)
                .fontSize(11)
                .fontColor(C.ink3)
                .letterSpacing(1)
            }
            .width('100%')
            .margin({ top: 28, bottom: 12 })

            if (this.items.length === 0) {
              Text('读的时候没有留摘录，也不要紧。\n写一句读后感，也算给这本书收个尾。')
                .fontSize(12)
                .lineHeight(23)
                .fontColor(C.ink3)
                .width('100%')
                .padding({ top: 6, bottom: 6 })
            } else {
              ForEach(this.items, (item: CloseExcerpt) => {
                Column() {
                  this.excerptCard(item)
                }
                .width('100%')
                .margin({ bottom: 12 })
                // key 带上 promoted：收下后这张卡才会重画成「已收进语录」
              }, (item: CloseExcerpt) => `${item.excerpt.id}|${item.promoted}`)
            }

            Row() {
              Text('写一句读后感')
                .fontSize(11)
                .fontColor(C.ink3)
                .letterSpacing(1)
            }
            .width('100%')
            .margin({ top: 20, bottom: 12 })

            TextArea({ placeholder: '读完这本书，最想留下的一句话。', text: this.reflection })
              .width('100%')
              .fontSize(13)
              .fontColor(C.ink)
              .placeholderColor(C.ink3)
              .backgroundColor(C.paper2)
              .borderRadius(S.smallRadius)
              .height(112)
              .padding(12)
              .onChange((value: string) => {
                this.reflection = value;
                this.hint = '';
              })

            Button(this.reflection.trim().length > 0 ? '存成手记' : '写一句再存')
              .width('100%')
              .fontSize(12)
              .fontColor(this.reflection.trim().length > 0 ? C.paper : C.ink3)
              .backgroundColor(this.reflection.trim().length > 0 ? C.ink : C.paper2)
              .borderRadius(S.smallRadius)
              .padding({ top: 13, bottom: 13 })
              .margin({ top: 12 })
              .onClick(() => this.saveReflection())

            if (this.hint.length > 0) {
              Text(this.hint)
                .fontSize(10.5)
                .lineHeight(20)
                .fontColor(C.cinnabar)
                .width('100%')
                .margin({ top: 12 })
            }
          }
          .width('100%')
          .padding({ bottom: 10 })
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)

        // 主操作固定在滚动区外：摘录再多也随时能合上
        Button(this.finishedAt === null ? '合上这本书' : '回书架')
          .width('100%')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(C.paper)
          .backgroundColor(this.finishedAt === null ? C.ink : C.sage)
          .borderRadius(S.pill)
          .padding({ top: 15, bottom: 15 })
          .margin({ top: 8, bottom: 18 })
          .onClick(() => this.finish())

        if (this.finishedAt === null) {
          Text('合上后记为读完，书仍留在书架，随时可重读、再看摘录。')
            .fontSize(9.5)
            .fontColor(C.ink3)
            .width('100%')
            .textAlign(TextAlign.Center)
            .margin({ bottom: 14 })
        }
      }
    }
    .width('100%')
    .height('100%')
    // 宽屏版心：内容列限宽居中，背景仍整屏铺满（根 Stack 默认居中）
    .constraintSize({ maxWidth: S.contentMax })
    .padding({ left: S.pad, right: S.pad })
    }
    .width('100%')
    .height('100%')
    // background 而非 backgroundColor：纸色延伸进状态栏 / 手势条避让区
    .background(C.paper)
  }
}
