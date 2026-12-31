/**
 * 阅读页
 *
 * 书架与阅读进度已经落到 book 表；正文解析属于路线图第 6 步（Reader Kit）。
 * 仓库层不碰文件系统（项目规则 4），所以这里也不做导入文件。
 */

import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { BookRow } from '../db/Models';
import { listBooks, currentReading, removeBook } from '../db/BookRepo';
import { bumpRevision, openBookClose, openReaderPage } from '../common/Bus';
import { setReaderBook } from '../pages/ReaderPage';
import { importLocalBook, reimportBookFile, bookFileExists } from '../common/BookImport';
import { C, S, SERIF, SANS } from '../common/Theme';
import { formatShortDate } from '../common/DateUtil';
import { PageHead } from './Parts';

const COVERS: string[] = ['#3E5647', '#8C4A34', '#3C4657', '#B08A4A', '#5A5B6B'];

interface PopupVisibleState {
  isVisible: boolean;
}

@Component
export struct ReaderView {
  @StorageLink('dbRevision') @Watch('onRev') revision: number = 0;
  @State books: BookRow[] = [];
  @State current: BookRow | null = null;
  /** 读到末尾（percent=1）但还没合上收尾的第一本，顶部提示去合上 */
  @State pendingBook: BookRow | null = null;
  @State hint: string = '';
  /** 正文文件已不在沙箱的书（卸载 / 清数据丢掉副本，备份也不含正文） */
  @State missingIds: string[] = [];
  /** 书架卡片长按菜单 */
  @State menuBook: BookRow | null = null;
  @State bookMenuShown: boolean = false;
  @State bookMenuX: number = 0;
  @State bookMenuY: number = 0;
  /** 书架内搜索：按书名 / 作者即时过滤，不落库、不离开本页 */
  @State query: string = '';

  async aboutToAppear(): Promise<void> {
    await this.load();
  }

  onRev(): void {
    this.load();
  }

  private async load(): Promise<void> {
    this.books = await listBooks();
    this.current = await currentReading();
    let pending: BookRow | null = null;
    const miss: string[] = [];
    for (const b of this.books) {
      if (pending === null && b.finishedAt === null && b.percent >= 1) {
        pending = b;
      }
      if (!bookFileExists(b)) {
        miss.push(b.id);
      }
    }
    this.pendingBook = pending;
    this.missingIds = miss;
  }

  private isMissing(id: string): boolean {
    return this.missingIds.indexOf(id) >= 0;
  }

  /** 长按书架卡片：目前只给「移出书架」，免得失效旧书一直占位 */
  private confirmRemoveBook(item: BookRow): void {
    this.getUIContext().showAlertDialog({
      title: '移出书架？',
      message: `《${item.title}》会从书架移除，它的阅读进度、阅读目的和目录标记也一并清掉。手机里的原始电子书文件不受影响。`,
      autoCancel: true,
      alignment: DialogAlignment.Bottom,
      primaryButton: {
        value: '再想想',
        action: () => {
        }
      },
      secondaryButton: {
        value: '移出',
        fontColor: C.cinnabar,
        action: () => {
          this.doRemoveBook(item);
        }
      }
    });
  }

  private async doRemoveBook(item: BookRow): Promise<void> {
    try {
      const filePath: string | null = await removeBook(item.id);
      if (filePath !== null && filePath.length > 0) {
        try {
          fileIo.unlinkSync(filePath);
        } catch (e) {
          // 沙箱副本已经不在了（正文丢失的情况）就忽略
        }
      }
      this.bookMenuShown = false;
      this.hint = `已移出书架：《${item.title}》`;
      bumpRevision();
      await this.load();
    } catch (e) {
      this.hint = '移出失败，请重试。';
    }
  }

  @Builder
  bookRowMenu() {
    Column() {
      Row() {
        Text('移出书架')
          .fontSize(14)
          .fontFamily(SANS)
          .fontColor(C.cinnabar)
      }
      .width('100%')
      .height(44)
      .justifyContent(FlexAlign.Center)
      .onClick(() => {
        const item: BookRow | null = this.menuBook;
        if (item !== null) {
          this.bookMenuShown = false;
          this.confirmRemoveBook(item);
        }
      })
    }
    .width(132)
    .backgroundColor(C.paper)
    .borderRadius(S.smallRadius)
    .border({ width: 1, color: C.ruleSoft })
  }

  private readingCount(): number {
    let n: number = 0;
    for (const b of this.books) {
      if (b.percent > 0 && b.percent < 1) {
        n++;
      }
    }
    return n;
  }

  private coverColor(index: number): string {
    return COVERS[index % COVERS.length];
  }

  private hasQuery(): boolean {
    return this.query.trim().length > 0;
  }

  /** 当前关键字下的书（空关键字 = 全部）；按书名 / 作者做大小写不敏感的字面包含匹配 */
  private filteredBooks(): BookRow[] {
    const q: string = this.query.trim().toLowerCase();
    if (q.length === 0) {
      return this.books;
    }
    const out: BookRow[] = [];
    for (const b of this.books) {
      const title: string = b.title.toLowerCase();
      const author: string = b.author === null ? '' : b.author.toLowerCase();
      if (title.indexOf(q) >= 0 || author.indexOf(q) >= 0) {
        out.push(b);
      }
    }
    return out;
  }

  /** 搜索后仍按书在书架里的原始位置取封面颜色，过滤时颜色不跳（按 id 查，别用 indexOf 比对象引用） */
  private coverOf(b: BookRow): string {
    let at: number = -1;
    for (let k: number = 0; k < this.books.length; k++) {
      if (this.books[k].id === b.id) {
        at = k;
        break;
      }
    }
    return this.coverColor((at < 0 ? 0 : at) + 1);
  }

  private percentText(b: BookRow): string {
    // 正文文件不在了（卸载 / 清数据会删掉沙箱副本，备份也不含正文）：直接说明，别让用户点进去报解析失败
    if (this.isMissing(b.id)) {
      return b.finishedAt !== null ? `已合上 · ${formatShortDate(b.finishedAt)} · 点此重新导入` : '正文已丢失 · 点此重新导入';
    }
    if (b.finishedAt !== null) {
      return `已合上 · ${formatShortDate(b.finishedAt)}`;
    }
    if (b.percent <= 0) {
      return '未开始';
    }
    if (b.percent >= 1) {
      return '已读完 · 待合上';
    }
    return `已读 ${Math.round(b.percent * 100)}%`;
  }

  /** 顶部「读完了，合上书」提示卡：只对读到末尾、还没收尾的那一本 */
  @Builder
  pendingCloseCard() {
    if (this.pendingBook !== null) {
      Row() {
        Column() {
          Text('读完了')
            .fontSize(10)
            .fontColor(C.cinnabar)
            .letterSpacing(2)
          Text(`《${(this.pendingBook as BookRow).title}》已读到末尾。回看摘录，收下值得的，合上这本书。`)
            .fontSize(11.5)
            .lineHeight(21)
            .fontColor(C.ink2)
            .margin({ top: 6 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Text('去合上 ›')
          .fontSize(11.5)
          .fontColor(C.cinnabar)
          .margin({ left: 12 })
      }
      .width('100%')
      .padding(16)
      .borderRadius(S.cardRadius)
      .backgroundColor(C.paper2)
      .border({ width: 1, color: C.ruleSoft })
      .margin({ bottom: 22 })
      .onClick(() => {
        const b: BookRow | null = this.pendingBook;
        if (b !== null) {
          openBookClose(b.id);
        }
      })
    }
  }

  private currentTitle(): string {
    const c: BookRow | null = this.current;
    return c === null ? '' : c.title;
  }

  private currentAuthor(): string {
    const c: BookRow | null = this.current;
    return c !== null && c.author !== null && c.author.length > 0 ? c.author : '佚名';
  }

  private currentPercent(): number {
    const c: BookRow | null = this.current;
    return c === null ? 0 : c.percent;
  }

  private currentTotalPages(): number {
    const c: BookRow | null = this.current;
    return c === null ? 0 : c.totalPages;
  }

  /** 打开某本书：正文丢了的书先让用户选一本电子书补回来，覆盖原记录后再进阅读页 */
  private openBook(b: BookRow): void {
    if (this.isMissing(b.id)) {
      this.reimportBook(b).catch(() => {
        this.hint = '导入失败，请确认文件格式后重试。';
      });
      return;
    }
    setReaderBook(b.id);
    openReaderPage();
  }

  /** 给「正文已丢失」的书重新补正文：选同一本电子书 → 换上正文（保留进度 / 目的 / 摘录）→ 进阅读页 */
  private async reimportBook(b: BookRow): Promise<void> {
    this.hint = '';
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const result = await reimportBookFile(ctx, b.id);
      if (result === null) {
        this.hint = '没有重新导入：可能取消了选择，或这份文件暂时读不了（支持 epub / txt / pdf / mobi）。';
        return;
      }
      bumpRevision();
      await this.load();
      setReaderBook(b.id);
      openReaderPage();
    } catch (err) {
      this.hint = '导入失败，请确认文件格式后重试。';
    }
  }

  /** 导入本地电子书：picker → 复制到沙箱 → 解析入库 → 刷新书架 */
  private async importBook(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const result = await importLocalBook(ctx);
      if (result === null) {
        this.hint = '没有导入书，或这本的格式暂时读不了（支持 epub / txt / pdf / mobi）。';
        return;
      }
      this.hint = result.existing
        ? `《${result.title}》已经在书架里了，已更新正文`
        : `已加入书架：《${result.title}》`;
      bumpRevision();
      await this.load();
    } catch (err) {
      this.hint = '导入失败，请确认文件格式后重试。';
    }
  }

  @Builder
  readingCard() {
    if (this.current !== null) {
      Row() {
        Column() {
          Text(this.currentTitle())
            .fontFamily(SERIF)
            .fontSize(12)
            .fontColor(C.white)
            .maxLines(4)
            .textAlign(TextAlign.Center)
        }
        .width(78)
        .height(112)
        .borderRadius(4)
        .backgroundColor(this.coverColor(0))
        .justifyContent(FlexAlign.Center)

        Column() {
          Text('继续阅读')
            .fontSize(10)
            .fontColor(C.cinnabar)
            .letterSpacing(2)
          Text(this.currentTitle())
            .fontFamily(SERIF)
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(C.ink)
            .margin({ top: 7 })
          Text(this.currentAuthor())
            .fontSize(11)
            .fontColor(C.ink3)
            .margin({ top: 4 })

          Row() {
            Row()
              .width(`${Math.round(this.currentPercent() * 100)}%`)
              .height(2)
              .backgroundColor(C.cinnabar)
          }
          .width('100%')
          .height(2)
          .borderRadius(2)
          .backgroundColor(C.paper3)
          .margin({ top: 14 })

          Row() {
            Text(`第 ${Math.round(this.currentPercent() * this.currentTotalPages())} 页 / ${this.currentTotalPages()}`)
              .fontSize(10)
              .fontColor(C.ink3)
            Blank()
            Text(`${Math.round(this.currentPercent() * 100)}%`)
              .fontSize(10)
              .fontColor(C.ink3)
          }
          .width('100%')
          .margin({ top: 8 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 18 })
      }
      .width('100%')
      .padding(18)
      .borderRadius(S.cardRadius)
      .backgroundColor(C.paper2)
      .margin({ bottom: 26 })
      .onClick(() => {
        const c: BookRow | null = this.current;
        if (c !== null) {
          this.openBook(c as BookRow);
        }
      })
    }
  }

  build() {
    Column() {
      PageHead({ eyebrow: 'Reading', title: '阅读', meta: `${this.readingCount()} 在读` })

      Scroll() {
        Column() {
          // 搜索书架时把「继续阅读」与「读完了」收起来，先让结果露出来
          if (!this.hasQuery()) {
            this.readingCard()
            this.pendingCloseCard()
          }

          Row() {
            Text('我的书架')
              .fontSize(12)
              .fontWeight(FontWeight.Bold)
              .fontColor(C.ink2)
              .letterSpacing(2)
            Blank()
            Text(this.hasQuery() ? `${this.filteredBooks().length} / ${this.books.length} 本` : `${this.books.length} 本`)
              .fontSize(10.5)
              .fontColor(C.ink3)
          }
          .width('100%')
          .margin({ bottom: 14 })

          if (this.books.length > 0) {
            // 书架内搜索：只过滤当前书架，不走全局搜索页
            Row() {
              Text('搜')
                .fontSize(12)
                .fontColor(C.ink3)
                .margin({ right: 9 })
              TextInput({ placeholder: '搜书名 / 作者', text: this.query })
                .layoutWeight(1)
                .height(26)
                .fontSize(12.5)
                .fontColor(C.ink)
                .placeholderColor(C.ink3)
                .backgroundColor(C.paper2)
                .padding({ left: 0, right: 0, top: 0, bottom: 0 })
                .onChange((value: string) => {
                  this.query = value;
                })
              if (this.query.length > 0) {
                Text('×')
                  .fontSize(16)
                  .fontColor(C.ink3)
                  .padding({ left: 8, right: 2, top: 4, bottom: 4 })
                  .onClick(() => {
                    this.query = '';
                  })
              }
            }
            .width('100%')
            .padding({ left: 12, right: 10, top: 8, bottom: 8 })
            .borderRadius(S.smallRadius)
            .backgroundColor(C.paper2)
            .margin({ bottom: 16 })
            .alignItems(VerticalAlign.Center)
          }

          if (this.books.length === 0) {
            Column() {
              Text('书架还空着。\n导入一本本地电子书，就能在这里续读。')
                .fontSize(11.5)
                .lineHeight(22)
                .fontColor(C.ink3)
                .textAlign(TextAlign.Center)
              Button('导入第一本书')
                .fontSize(11)
                .fontColor(C.ink2)
                .backgroundColor(C.paper)
                .border({ width: 1, color: C.rule })
                .borderRadius(S.pill)
                .padding({ left: 18, right: 18, top: 9, bottom: 9 })
                .margin({ top: 18 })
                .onClick(() => this.importBook())
            }
            .width('100%')
            .padding({ top: 30, bottom: 30 })
          } else if (this.filteredBooks().length === 0) {
            Column() {
              Text('没找到')
                .fontSize(12)
                .fontColor(C.ink3)
              Text(`书架上没有和「${this.query.trim()}」有关的书。`)
                .fontSize(11.5)
                .lineHeight(22)
                .fontColor(C.ink3)
                .textAlign(TextAlign.Center)
                .margin({ top: 10 })
              Button('清空搜索')
                .fontSize(11)
                .fontColor(C.ink2)
                .backgroundColor(C.paper)
                .border({ width: 1, color: C.rule })
                .borderRadius(S.pill)
                .padding({ left: 18, right: 18, top: 9, bottom: 9 })
                .margin({ top: 16 })
                .onClick(() => {
                  this.query = '';
                })
            }
            .width('100%')
            .padding({ top: 20, bottom: 24 })
          } else {
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
              ForEach(this.filteredBooks(), (b: BookRow) => {
                Row() {
                  Column() {
                    Text(b.title)
                      .fontFamily(SERIF)
                      .fontSize(10)
                      .fontColor(C.white)
                      .maxLines(4)
                      .textAlign(TextAlign.Center)
                  }
                  .width(52)
                  .height(74)
                  .borderRadius(3)
                  .backgroundColor(this.coverOf(b))
                  .justifyContent(FlexAlign.Center)

                  Column() {
                    Text(b.title)
                      .fontFamily(SERIF)
                      .fontSize(13)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(C.ink)
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(b.author ? b.author : '佚名')
                      .fontSize(9.5)
                      .fontColor(C.ink3)
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .margin({ top: 5 })
                    Text(this.percentText(b))
                      .fontSize(9.5)
                      .fontColor(this.isMissing(b.id) ? C.cinnabar : C.sage)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .margin({ top: 7 })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  .padding({ left: 12 })
                }
                .width('48%')
                .margin({ bottom: 14 })
                .alignItems(VerticalAlign.Top)
                .onClick(() => this.openBook(b))
                .gesture(LongPressGesture()
                  .onAction((event: GestureEvent) => {
                    this.menuBook = b;
                    if (event.fingerList.length > 0) {
                      this.bookMenuX = event.fingerList[0].localX;
                      this.bookMenuY = event.fingerList[0].localY;
                    }
                    this.bookMenuShown = true;
                  }))
                .bindPopup(this.bookMenuShown && this.menuBook !== null && this.menuBook.id === b.id,
                  {
                    builder: this.bookRowMenu,
                    placement: Placement.TopLeft,
                    offset: { x: Math.min(this.bookMenuX, 220), y: this.bookMenuY },
                    popupColor: C.paper,
                    backgroundBlurStyle: BlurStyle.NONE,
                    enableArrow: false,
                    mask: false,
                    autoCancel: true,
                    onStateChange: (state: PopupVisibleState): void => {
                      if (!state.isVisible) {
                        this.bookMenuShown = false;
                      }
                    }
                  })
              // key 带上进度：读完几页回到书架，进度条才会动（AGENTS.md 3.7）
              }, (b: BookRow) => `${b.id}|${b.title}|${b.author}|${b.percent}|${b.lastChapter}|${b.finishedAt}|${this.isMissing(b.id) ? 'm' : ''}`)
            }
            .width('100%')
          }

          Button('＋　导入本地电子书')
            .fontSize(12)
            .fontColor(C.ink3)
            .backgroundColor(C.paper)
            .border({ width: 1, color: C.rule, style: BorderStyle.Dashed })
            .borderRadius(14)
            .width('100%')
            .padding({ top: 14, bottom: 14 })
            .margin({ top: 4 })
            .onClick(() => this.importBook())

          if (this.hint.length > 0) {
            Text(this.hint)
              .fontSize(10.5)
              .lineHeight(20)
              .fontColor(C.cinnabar)
              .margin({ top: 12 })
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
  }
}
