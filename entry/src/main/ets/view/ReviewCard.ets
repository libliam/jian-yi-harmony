/**
 * 今日页 · 今天回看
 *
 * 收藏的语录、已结案的待思会按 3 / 7 / 21 天排期回到今天：每次最多 3 条，
 * 先只露首句与出处，点开看全文，看过了才顺延到下一档。
 * 不打卡、不断签、不惩罚——错过就留在卡里，想起来了再看。
 */

import { DueReview, listDueReviews, advanceReview } from '../db/ReviewRepo';
import { C, SERIF } from '../common/Theme';

@Component
export struct ReviewCard {
  @StorageLink('dbRevision') @Watch('onRev') revision: number = 0;
  @State items: DueReview[] = [];
  /** 当前展开全文的那条；一次只展开一条，避免卡片太长 */
  @State openedId: string = '';

  async aboutToAppear(): Promise<void> {
    await this.load();
  }

  onRev(): void {
    this.load();
  }

  private async load(): Promise<void> {
    const rows: DueReview[] = await listDueReviews(Date.now(), 3);
    this.items = rows;
    let stillThere: boolean = false;
    for (const r of rows) {
      if (r.reviewId === this.openedId) {
        stillThere = true;
      }
    }
    if (!stillThere) {
      this.openedId = '';
    }
  }

  private kindLabel(item: DueReview): string {
    if (item.sourceType === 'thought') {
      return '想明白的';
    }
    if (item.entryType === 'snippet') {
      return '剪藏';
    }
    if (item.entryType === 'note') {
      return '手记';
    }
    return '语录';
  }

  private metaText(item: DueReview): string {
    const kind: string = this.kindLabel(item);
    if (item.sourceType === 'entry' && item.extra.length > 0) {
      return `${kind} · ${item.extra}`;
    }
    return kind;
  }

  private isOpened(item: DueReview): boolean {
    return this.openedId === item.reviewId;
  }

  private toggle(item: DueReview): void {
    this.openedId = this.openedId === item.reviewId ? '' : item.reviewId;
  }

  /** 点下去之后会顺延到哪一档，直接写在按钮上 */
  private seenLabel(item: DueReview): string {
    if (item.level === 0) {
      return '看过了 · 7 天后再看';
    }
    if (item.level === 1) {
      return '看过了 · 21 天后再看';
    }
    return '看过了 · 这轮走完';
  }

  private async seen(item: DueReview): Promise<void> {
    await advanceReview(item.reviewId);
    await this.load();
  }

  build() {
    Column() {
      if (this.items.length > 0) {
        this.card()
      }
    }
    .width('100%')
  }

  @Builder
  card() {
    Column() {
      Row() {
        Text('今天回看')
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor(C.ink2)
          .letterSpacing(2)
        Blank()
        Text(`${this.items.length} 条 · 不急，翻一翻`)
          .fontSize(10)
          .fontColor(C.ink3)
      }
      .width('100%')

      ForEach(this.items, (item: DueReview) => {
        Column() {
          Row() {
            Row()
              .width(6)
              .height(6)
              .borderRadius(3)
              .backgroundColor(C.sage)
              .margin({ top: 9, right: 10 })
            Column() {
              Text(item.content)
                .fontFamily(SERIF)
                .fontSize(14)
                .lineHeight(25)
                .fontColor(C.ink)
                .maxLines(this.isOpened(item) ? 20 : 2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
              Row() {
                Text(this.metaText(item))
                  .fontSize(10)
                  .fontColor(C.ink3)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                Text(this.isOpened(item) ? '收起' : '点开看全文')
                  .fontSize(10)
                  .fontColor(C.ink3)
                  .margin({ left: 8 })
              }
              .width('100%')
              .margin({ top: 4 })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
          .onClick(() => this.toggle(item))

          if (this.isOpened(item)) {
            Column() {
              if (item.sourceType === 'thought') {
                Column() {
                  Text(item.extra.length > 0 ? item.extra : '结案时没写结论。')
                    .fontSize(12.5)
                    .lineHeight(22)
                    .fontColor(item.extra.length > 0 ? C.ink : C.ink3)
                    .width('100%')
                }
                .width('100%')
                .padding({ left: 12, right: 12, top: 9, bottom: 9 })
                .borderRadius(10)
                .backgroundColor(C.paper)
              }
              Row() {
                Blank()
                Text(this.seenLabel(item))
                  .fontSize(10.5)
                  .fontColor(C.cinnabar)
                  .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                  .border({ width: 1, color: C.cinnabar })
                  .borderRadius(100)
                  .onClick(() => this.seen(item))
              }
              .width('100%')
              .margin({ top: 10 })
            }
            .width('100%')
            .padding({ left: 16 })
            .margin({ top: 8 })
          }
        }
        .width('100%')
        .padding({ top: 12, bottom: 12 })
        .border({ width: { bottom: 1 }, color: C.ruleSoft })
      }, (item: DueReview) => `${item.reviewId}|${item.level}|${this.openedId === item.reviewId}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 18 })
    .padding({ left: 16, right: 16, top: 14, bottom: 10 })
    .borderRadius(16)
    .border({ width: 1, color: C.rule })
    .backgroundColor(C.paper2)
  }
}
