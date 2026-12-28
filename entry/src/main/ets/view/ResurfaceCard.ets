/**
 * 今日页 · 旧句重遇
 *
 * 存下的句子不该只躺在库里等搜索。每天从「收藏的语录 / 所有语录 / 阅读摘录」里
 * 轮换一条旧句，让它在今天重新出现一次；点一下回到原文或摘录列表。
 *
 * 选池：收藏语录优先，没有收藏时用全部语录，再加全部摘录（都是有意识地留下的东西）。
 * 轮换按日期序号取模：同一天刷新不变、跨天换下一条；不建表、不记录展示历史。
 */

import { EntryRow, ExcerptRow } from '../db/Models';
import { listResurfaceQuotes } from '../db/EntryRepo';
import { listExcerpts } from '../db/ExcerptRepo';
import { bumpRevision, openQuote, openQuoteExcerpts } from '../common/Bus';
import { C, SERIF } from '../common/Theme';
import { today } from '../common/DateUtil';

interface ResurfaceItem {
  /** 'entry' 语录 / 'excerpt' 摘录 */
  kind: string;
  id: string;
  text: string;
  /** 出处：语录的 source 或摘录的书名 */
  attribution: string;
  createdAt: number;
}

@Component
export struct ResurfaceCard {
  @StorageLink('dbRevision') @Watch('onRev') revision: number = 0;
  @State item: ResurfaceItem | null = null;

  async aboutToAppear(): Promise<void> {
    await this.load();
  }

  onRev(): void {
    this.load();
  }

  private async load(): Promise<void> {
    const pool: ResurfaceItem[] = [];
    const quotes: EntryRow[] = await listResurfaceQuotes();
    for (const q of quotes) {
      pool.push({
        kind: 'entry',
        id: q.id,
        text: q.content,
        attribution: q.source === null ? '' : q.source,
        createdAt: q.createdAt
      });
    }
    const excerpts: ExcerptRow[] = await listExcerpts();
    for (const e of excerpts) {
      pool.push({
        kind: 'excerpt',
        id: e.id,
        text: e.quoteText,
        attribution: `《${e.bookTitle}》`,
        createdAt: e.createdAt
      });
    }
    if (pool.length === 0) {
      this.item = null;
      return;
    }
    pool.sort((a: ResurfaceItem, b: ResurfaceItem): number => a.createdAt - b.createdAt);
    const idx: number = this.dayOrdinal(today()) % pool.length;
    this.item = pool[idx];
  }

  /** 把 'YYYY-MM-DD' 换成自纪元起的整天数：同一天恒定，跨天 +1 */
  private dayOrdinal(day: string): number {
    const p: string[] = day.split('-');
    if (p.length !== 3) {
      return 0;
    }
    const ms: number = Date.UTC(Number(p[0]), Number(p[1]) - 1, Number(p[2]));
    const n: number = Math.floor(ms / 86400000);
    return n % 100000;
  }

  private itemText(): string {
    return this.item === null ? '' : this.item.text;
  }

  private itemKindLabel(): string {
    if (this.item === null) {
      return '';
    }
    return this.item.kind === 'excerpt' ? '摘录' : '语录';
  }

  private itemAttribution(): string {
    return this.item === null ? '' : this.item.attribution;
  }

  private open(): void {
    const it: ResurfaceItem | null = this.item;
    if (it === null) {
      return;
    }
    if (it.kind === 'excerpt') {
      openQuoteExcerpts();
    } else {
      openQuote(it.id);
    }
  }

  build() {
    Column() {
      if (this.item !== null) {
        this.card()
      }
    }
    .width('100%')
  }

  @Builder
  card() {
    Column() {
      Row() {
        Text('旧句重遇')
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor(C.ink2)
          .letterSpacing(2)
        Blank()
        Text(this.itemKindLabel())
          .fontSize(10)
          .fontColor(C.ink3)
      }
      .width('100%')

      Text(this.itemText())
        .fontFamily(SERIF)
        .fontSize(14.5)
        .lineHeight(27)
        .fontColor(C.ink)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 10 })

      Row() {
        Text(this.itemAttribution())
          .fontSize(10.5)
          .fontColor(C.ink3)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text('翻出来看看 →')
          .fontSize(10.5)
          .fontColor(C.cinnabar)
          .margin({ left: 10 })
      }
      .width('100%')
      .margin({ top: 12 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 18 })
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .borderRadius(16)
    .border({ width: 1, color: C.rule })
    .backgroundColor(C.paper2)
    .onClick(() => this.open())
  }
}
