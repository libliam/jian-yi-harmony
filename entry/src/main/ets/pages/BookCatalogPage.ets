/**
 * 简忆 · 目录（独立 @Entry 页面）
 *
 * 从阅读页设置面板第一行进入，压入系统页面栈：系统返回键 / 侧滑返回自然回阅读页。
 * 这里做三件事：
 * 1. 浏览全书目录（层级缩进），快速看清这本书的骨架；没有目录的书给明确空态。
 * 2. 标重点：点条目右侧 ☆/★ 把想先读的章节标出来，重点另存一栏（toc_mark 表），下次还在。
 * 3. 快速跳转：点任意一条，把书脊位置写进 AppStorage 并 back，阅读页 onPageShow 消费后跳过去。
 *
 * 页码说明：EPUB 是重排版，没有固定页码；沿用书架的约定，用书脊序号（第 N 页，共 M 页）表示位置。
 * 目录数据优先取阅读页刚构建好的快照（BookCatalog session），不重复开解析器；取不到才自行解析。
 * 配色跟随阅读设置的夜间模式，避免夜里从正文进目录被闪一下白。
 */

import { common } from '@kit.AbilityKit';
import { BookRow, TocMarkRow } from '../db/Models';
import { getBook } from '../db/BookRepo';
import { listTocMarks, setTocMark } from '../db/TocMarkRepo';
import {
  CatalogEntry, CatalogSession, getCatalogSession, loadBookCatalog
} from '../common/BookCatalog';
import {
  attachUiContext, CATALOG_BOOK_KEY, CATALOG_CURRENT_KEY, guardLock, setCatalogJump
} from '../common/Bus';
import { loadReaderPrefs } from '../common/ReaderPrefs';
import { C, S, SERIF } from '../common/Theme';

interface FilterChip {
  key: string;
  label: string;
  active: boolean;
}

@Entry
@Component
struct BookCatalogPage {
  @State loading: boolean = true;
  @State missing: boolean = false;
  @State bookTitle: string = '';
  @State bookAuthor: string = '';
  @State catalog: CatalogEntry[] = [];
  /** 已标重点的目录项 key（未删除），与 toc_mark 表同步 */
  @State markedKeys: string[] = [];
  /** 书脊总数（页码上限） */
  @State totalPages: number = 0;
  @State currentChapter: number = 0;
  /** 'all' 全部 / 'marked' 只看重点 */
  @State filter: string = 'all';
  @State nightMode: boolean = false;
  @State hint: string = '';
  private bookId: string = '';
  /** 防连点：标注写库或跳转进行中 */
  private busy: boolean = false;

  async aboutToAppear(): Promise<void> {
    this.bookId = AppStorage.get<string>(CATALOG_BOOK_KEY) ?? '';
    this.currentChapter = AppStorage.get<number>(CATALOG_CURRENT_KEY) ?? 0;
    if (this.bookId.length === 0) {
      this.loading = false;
      this.missing = true;
      return;
    }
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      const prefs = await loadReaderPrefs(ctx);
      this.nightMode = prefs.night;
    } catch (err) {
      // 读不到阅读设置就用纸色，不影响目录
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

      let entries: CatalogEntry[] = [];
      const snap: CatalogSession | null = getCatalogSession();
      if (snap !== null && snap.bookId === book.id) {
        entries = snap.entries;
        this.currentChapter = snap.currentChapter;
        this.totalPages = snap.totalPages;
      } else {
        entries = await loadBookCatalog(book);
        this.totalPages = book.totalPages;
      }
      if (this.totalPages <= 0) {
        let maxSpine: number = -1;
        for (const e of entries) {
          if (e.spineIndex > maxSpine) {
            maxSpine = e.spineIndex;
          }
        }
        this.totalPages = maxSpine + 1;
      }
      this.catalog = entries;

      const marks: TocMarkRow[] = await listTocMarks(book.id);
      const keys: string[] = [];
      for (const m of marks) {
        keys.push(m.entryKey);
      }
      this.markedKeys = keys;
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

  private isMarked(item: CatalogEntry): boolean {
    return this.markedKeys.indexOf(item.key) >= 0;
  }

  private isCurrent(item: CatalogEntry): boolean {
    return item.spineIndex >= 0 && item.spineIndex === this.currentChapter;
  }

  private rowColor(item: CatalogEntry): string {
    if (this.isCurrent(item)) {
      return C.cinnabar;
    }
    if (item.spineIndex < 0) {
      return this.nightMode ? C.darkSub : C.ink3;
    }
    return this.nightMode ? C.darkText : C.ink;
  }

  /** 当前分段要展示的目录：全部或只看重点（保持目录原顺序） */
  private visibleList(): CatalogEntry[] {
    if (this.filter !== 'marked') {
      return this.catalog;
    }
    const out: CatalogEntry[] = [];
    for (const e of this.catalog) {
      if (this.isMarked(e)) {
        out.push(e);
      }
    }
    return out;
  }

  private markCountText(): string {
    return `重点 ${this.markedKeys.length}`;
  }

  /** 点条目：写跳转目标后返回阅读页（阅读页 onPageShow 消费并跳章） */
  private jump(item: CatalogEntry): void {
    if (item.spineIndex < 0) {
      this.hint = '这一条在正文里定位不到，换一条试试。';
      return;
    }
    if (this.busy) {
      return;
    }
    this.busy = true;
    setCatalogJump(item.spineIndex, item.domPos);
    this.getUIContext().getRouter().back();
  }

  private async toggleMark(item: CatalogEntry): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    const wasMarked: boolean = this.isMarked(item);
    try {
      await setTocMark(this.bookId, item.key, item.spineIndex, item.name, !wasMarked);
      const next: string[] = [];
      for (const k of this.markedKeys) {
        if (k !== item.key) {
          next.push(k);
        }
      }
      if (!wasMarked) {
        next.push(item.key);
      }
      this.markedKeys = next;
      this.hint = '';
    } catch (err) {
      this.hint = '没能记住这个标注，请再点一次。';
    }
    this.busy = false;
  }

  @Builder
  filterChip(c: FilterChip) {
    Text(c.label)
      .fontSize(11.5)
      .fontColor(c.active
        ? (this.nightMode ? '#1C1B19' : C.paper)
        : (this.nightMode ? C.darkSub : C.ink2))
      .backgroundColor(c.active ? (this.nightMode ? C.darkText : C.ink) : Color.Transparent)
      .border({
        width: 1,
        color: c.active ? Color.Transparent : (this.nightMode ? '#3A362E' : C.rule)
      })
      .padding({ left: 14, right: 14, top: 8, bottom: 8 })
      .borderRadius(S.pill)
      .onClick(() => {
        this.filter = c.key;
      })
  }

  @Builder
  catalogRow(item: CatalogEntry) {
    Row() {
      Column() {
        Text(item.name)
          .fontSize(item.level > 0 ? 12.5 : 13.5)
          .fontWeight(this.isCurrent(item) ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.rowColor(item))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .padding({ left: item.level > 0 ? Math.min(item.level * 14, 42) : 0 })
      .onClick(() => this.jump(item))

      if (item.spineIndex >= 0) {
        Text(`第 ${item.spineIndex + 1} 页`)
          .fontSize(10)
          .fontColor(this.nightMode ? C.darkSub : C.ink3)
          .margin({ left: 8 })
          .onClick(() => this.jump(item))
      }

      // 星标按钮：视觉 18，热区 44（AGENTS 交互约定）
      Text(this.isMarked(item) ? '★' : '☆')
        .fontSize(18)
        .fontColor(this.isMarked(item)
          ? C.cinnabar
          : (this.nightMode ? C.darkSub : C.ink3))
        .width(44)
        .height(44)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.toggleMark(item);
        })
    }
    .width('100%')
    .padding({ top: 2, bottom: 2 })
    .alignItems(VerticalAlign.Center)
    .border({ width: { bottom: 1 }, color: this.nightMode ? '#3A362E' : C.ruleSoft })
  }

  build() {
    Stack() {
    Column() {
      Row() {
        Text('‹ 返回')
          .fontSize(12.5)
          .fontColor(this.nightMode ? C.darkSub : C.ink2)
          .onClick(() => this.back())
        Blank()
        Text('目录')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.nightMode ? C.darkText : C.ink)
        Blank()
      }
      .width('100%')
      .padding({ top: 14, bottom: 10 })

      if (this.loading) {
        Column() {
          Text('正在翻目录…')
            .fontSize(12)
            .fontColor(this.nightMode ? C.darkSub : C.ink3)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.missing) {
        Column() {
          Text('这本书不在书架上了。')
            .fontSize(12)
            .fontColor(this.nightMode ? C.darkSub : C.ink3)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        Column() {
          Text(this.bookTitle)
            .fontFamily(SERIF)
            .fontSize(23)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.nightMode ? C.darkText : C.ink)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          Text(this.totalPages > 0
            ? `${this.bookAuthor} · 共 ${this.totalPages} 页 · 当前第 ${this.currentChapter + 1} 页`
            : `${this.bookAuthor} · 当前第 ${this.currentChapter + 1} 页`)
            .fontSize(11)
            .fontColor(this.nightMode ? C.darkSub : C.ink3)
            .width('100%')
            .margin({ top: 8 })

          Row() {
            this.filterChip({ key: 'all', label: `全部 ${this.catalog.length}`, active: this.filter === 'all' })
            this.filterChip({ key: 'marked', label: this.markCountText(), active: this.filter === 'marked' })
          }
          .width('100%')
          .margin({ top: 16 })

          if (this.catalog.length > 0) {
            Text('点一条回到正文对应位置；点右侧 ☆ 标出重点，下次打开还在。')
              .fontSize(10.5)
              .lineHeight(19)
              .fontColor(this.nightMode ? C.darkSub : C.ink3)
              .width('100%')
              .margin({ top: 12 })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        if (this.catalog.length === 0) {
          Column() {
            Text('这本书没有目录')
              .fontFamily(SERIF)
              .fontSize(15)
              .fontColor(this.nightMode ? C.darkText : C.ink)
            Text('可以直接在正文里从头读起。')
              .fontSize(11.5)
              .lineHeight(21)
              .fontColor(this.nightMode ? C.darkSub : C.ink3)
              .margin({ top: 8 })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.visibleList().length === 0) {
          Column() {
            Text('还没有重点目录')
              .fontFamily(SERIF)
              .fontSize(15)
              .fontColor(this.nightMode ? C.darkText : C.ink)
            Text('回到「全部」，点目录右侧的 ☆ 把想先读的章节标出来。')
              .fontSize(11.5)
              .lineHeight(21)
              .fontColor(this.nightMode ? C.darkSub : C.ink3)
              .textAlign(TextAlign.Center)
              .margin({ top: 8 })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .padding({ left: 20, right: 20 })
        } else {
          List() {
            ForEach(this.visibleList(), (item: CatalogEntry) => {
              ListItem() {
                this.catalogRow(item)
              }
            }, (item: CatalogEntry) =>
              `${item.key}|${this.isMarked(item) ? '1' : '0'}|${this.isCurrent(item) ? '1' : '0'}`)
          }
          .width('100%')
          .layoutWeight(1)
          .margin({ top: 6 })
          .scrollBar(BarState.Off)
        }

        if (this.hint.length > 0) {
          Text(this.hint)
            .fontSize(10.5)
            .lineHeight(20)
            .fontColor(C.cinnabar)
            .width('100%')
            .margin({ top: 8, bottom: 6 })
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
    // background 而非 backgroundColor：背景色延伸进状态栏 / 手势条避让区
    .background(this.nightMode ? '#1C1B19' : C.paper)
  }
}
