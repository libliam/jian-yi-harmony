/**
 * 简忆 · 主题聚合页（独立 @Entry 页面）
 *
 * 把「存下来的句子」按本地主题词表（common/Themes.ets）聚成一组一组：
 * 列表页看「关于专注的 5 句」这类主题卡，点进去看这个主题下的全部语录 / 手记 / 摘录。
 * 本地匹配、不接模型、不改库、不新增底 tab。
 *
 * 导航：列表与主题详情复用同一个页面，靠 Bus.THEME_KEY 区分（空串=列表，主题 id=详情）；
 * 点主题卡再压一层自己，系统返回逐层回退到列表 → 来处（语录页 / 搜索页）。
 */

import { ThemeGroup, ThemeItem, listThemeGroups, listThemeItems } from '../db/ThemeRepo';
import { ThemeDef, themeOf } from '../common/Themes';
import {
  attachUiContext, guardLock, openSheet, openQuote, openExcerptSource,
  openTheme, returnToHome, switchTab, THEME_KEY
} from '../common/Bus';
import { C, S, SERIF } from '../common/Theme';
import { ContentFrame } from '../view/ContentFrame';

@Entry
@Component
struct ThemePage {
  @StorageLink('dbRevision') @Watch('onRev') revision: number = 0;
  /** 空串 = 主题列表；主题 id = 该主题下的句子 */
  @State themeId: string = '';
  @State themeName: string = '';
  @State groups: ThemeGroup[] = [];
  @State items: ThemeItem[] = [];
  @State loading: boolean = true;

  async aboutToAppear(): Promise<void> {
    this.themeId = AppStorage.get<string>(THEME_KEY) ?? '';
    await this.load();
  }

  onRev(): void {
    this.load();
  }

  onPageShow(): void {
    attachUiContext(this.getUIContext());
    guardLock();
  }

  private async load(): Promise<void> {
    if (this.themeId.length === 0) {
      this.themeName = '';
      this.items = [];
      this.groups = await listThemeGroups();
    } else {
      const def: ThemeDef | null = themeOf(this.themeId);
      this.themeName = def === null ? '主题' : def.name;
      this.groups = [];
      this.items = await listThemeItems(this.themeId);
    }
    this.loading = false;
  }

  private back(): void {
    this.getUIContext().getRouter().back();
  }

  private openItem(item: ThemeItem): void {
    if (item.kind === 'excerpt') {
      openExcerptSource(item.bookId, item.chapter, item.paraIndex);
    } else {
      openQuote(item.id);
    }
  }

  /** 空态「记一句」：先回主页再弹录入，弹层只渲染在主页 / 二级页上 */
  private goQuickNote(): void {
    returnToHome();
    switchTab(1);
    openSheet('quote');
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      ContentFrame() {
        Column() {
          // 顶部返回条：左返回、中标题
          Row() {
            Text('‹ 返回')
              .fontSize(12.5)
              .fontColor(C.ink2)
              .padding({ top: 8, bottom: 8, right: 10 })
              .onClick(() => this.back())
            Blank()
            Text(this.themeId.length === 0 ? '主题' : this.themeName)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(C.ink)
            Blank()
            // 与左侧等宽的占位，让标题真居中
            Text('‹ 返回')
              .fontSize(12.5)
              .fontColor(C.ink2)
              .opacity(0)
              .padding({ top: 8, bottom: 8, right: 10 })
          }
          .width('100%')
          .padding({ top: 10, bottom: 4 })

          if (this.loading) {
            Column() {
              Text('正在翻找…')
                .fontSize(12)
                .fontColor(C.ink3)
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          } else if (this.themeId.length === 0) {
            this.listView()
          } else {
            this.detailView()
          }
        }
        .width('100%')
        .height('100%')
        .padding({ left: S.pad, right: S.pad })
      }
    }
    .width('100%')
    .height('100%')
    // 纸色铺满（含状态栏 / 手势条避让区）
    .background(C.paper)
  }

  @Builder
  listView() {
    Scroll() {
      Column() {
        Text('按主题看看')
          .fontFamily(SERIF)
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor(C.ink)
          .width('100%')
          .margin({ top: 4 })
        Text('你记下的句子与摘录里，常常藏着反复出现的话题。\n按本地词表聚成一组，只在设备里匹配，不联网。')
          .fontSize(11)
          .lineHeight(20)
          .fontColor(C.ink3)
          .width('100%')
          .margin({ top: 8, bottom: 14 })

        if (this.groups.length === 0) {
          Column() {
            Text('“')
              .fontFamily(SERIF)
              .fontSize(32)
              .fontColor(C.ink3)
              .opacity(0.5)
            Text('还没有凑成组的主题。\n多记几句、写几条摘录，\n相同的话题会自己聚到一起。')
              .fontSize(11.5)
              .lineHeight(22)
              .fontColor(C.ink3)
              .textAlign(TextAlign.Center)
              .margin({ top: 12 })
            Button('记一句')
              .fontSize(11)
              .fontColor(C.ink2)
              .backgroundColor(C.paper)
              .border({ width: 1, color: C.rule })
              .borderRadius(S.pill)
              .padding({ left: 18, right: 18, top: 9, bottom: 9 })
              .margin({ top: 18 })
              .onClick(() => this.goQuickNote())
          }
          .width('100%')
          .padding({ top: 34, bottom: 30 })
        } else {
          ForEach(this.groups, (g: ThemeGroup) => {
            Column() {
              Row() {
                Text(`关于「${g.name}」`)
                  .fontFamily(SERIF)
                  .fontSize(17)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(C.ink)
                Blank()
                Text(`${g.count} 句`)
                  .fontSize(11)
                  .fontColor(C.cinnabar)
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)

              Text(g.sample)
                .fontFamily(SERIF)
                .fontSize(12.5)
                .lineHeight(22)
                .fontColor(C.ink2)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
                .margin({ top: 9 })

              Row() {
                Text(g.excerptCount > 0
                  ? `语录 ${g.quoteCount} · 摘录 ${g.excerptCount}`
                  : `语录 ${g.quoteCount}`)
                  .fontSize(10)
                  .fontColor(C.ink3)
                Blank()
                Text('看看 →')
                  .fontSize(10.5)
                  .fontColor(C.cinnabar)
              }
              .width('100%')
              .margin({ top: 10 })
              .alignItems(VerticalAlign.Center)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 13 })
            .margin({ bottom: 10 })
            .borderRadius(16)
            .border({ width: 1, color: C.rule })
            .backgroundColor(C.paper2)
            .onClick(() => {
              // 二次压栈：独立页面实例，系统返回自然回列表
              openTheme(g.id);
            })
          }, (g: ThemeGroup) => `${g.id}|${g.count}`)
        }

        Text('主题按字面词匹配，同一条句子可以同时属于几个主题。')
          .fontSize(10)
          .lineHeight(18)
          .fontColor(C.ink3)
          .width('100%')
          .margin({ top: 8, bottom: 28 })
      }
      .width('100%')
    }
    .width('100%')
    .layoutWeight(1)
    // Scroll 默认把不足一屏的内容垂直居中；主题内容短，要贴顶，否则大标题悬在半空
    .align(Alignment.TopStart)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }

  @Builder
  detailView() {
    Scroll() {
      Column() {
        Text(`关于「${this.themeName}」`)
          .fontFamily(SERIF)
          .fontSize(25)
          .fontWeight(FontWeight.Bold)
          .fontColor(C.ink)
          .width('100%')
          .margin({ top: 4 })
        Text(this.items.length > 0
          ? `共 ${this.items.length} 句 · 点语录 / 手记看详情，点摘录回到书里原文`
          : '这个主题下暂时没有句子。')
          .fontSize(11)
          .lineHeight(20)
          .fontColor(C.ink3)
          .width('100%')
          .margin({ top: 8, bottom: 10 })

        if (this.items.length > 0) {
          ForEach(this.items, (item: ThemeItem) => {
            Column() {
              Row() {
                Text(item.badge)
                  .fontSize(9)
                  .fontColor(C.ink2)
                  .border({ width: 1, color: C.rule })
                  .borderRadius(3)
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                Text(item.attribution.length > 0 ? item.attribution : '未记出处')
                  .fontSize(10.5)
                  .fontColor(C.ink3)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                  .margin({ left: 8 })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)

              Text(item.text)
                .fontFamily(SERIF)
                .fontSize(15)
                .lineHeight(27)
                .fontColor(C.ink)
                .textAlign(TextAlign.JUSTIFY)
                .maxLines(6)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
                .margin({ top: 8 })

              if (item.note.length > 0) {
                Text(item.note)
                  .fontSize(12)
                  .lineHeight(20)
                  .fontColor(C.ink2)
                  .width('100%')
                  .padding({ left: 12 })
                  .border({ width: { left: 2 }, color: C.rule })
                  .margin({ top: 8 })
                  .maxLines(3)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }

              Row() {
                Blank()
                Text(item.kind === 'excerpt' ? '原文 ↗' : '查看 ›')
                  .fontSize(10.5)
                  .fontColor(C.cinnabar)
                  .padding({ top: 8, bottom: 2, left: 10 })
              }
              .width('100%')
            }
            .width('100%')
            .padding({ top: 13, bottom: 12 })
            .border({ width: { top: 1 }, color: C.rule })
            .alignItems(HorizontalAlign.Start)
            .onClick(() => this.openItem(item))
          }, (item: ThemeItem) => `${item.kind}|${item.id}|${item.createdAt}`)
        }

        Blank().height(28)
      }
      .width('100%')
    }
    .width('100%')
    .layoutWeight(1)
    .align(Alignment.TopStart)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }
}
