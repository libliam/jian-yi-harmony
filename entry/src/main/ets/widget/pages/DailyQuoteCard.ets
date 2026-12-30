/**
 * 简忆 · 桌面卡片 UI「今日一句」（2*2）
 *
 * ArkTS 卡片是独立编译单元：不能 import 业务模块（Theme.ets 等），
 * 颜色一律用 $r('app.color.*') 资源引用，与 Theme.ets / color.json 三处对应。
 * 数据由 EntryFormAbility 注入，用 @LocalStorageProp 按字段名读取；
 * 选句与今日页「旧句重遇」同源（同一选池、同一日期取模），同一天看到的是同一句。
 * 整卡包一层 FormLink(router)，params 透传到 want.parameters：
 * sheet=daily + dailyKind/dailyId，点卡片直达对应语录详情 / 摘录原文。
 */

@Entry
@Component
struct DailyQuoteCard {
  @LocalStorageProp('dailyHeading') dailyHeading: string = '简忆 · 今日一句';
  @LocalStorageProp('dailyText') dailyText: string = '';
  @LocalStorageProp('dailyAttribution') dailyAttribution: string = '';
  @LocalStorageProp('dailyLabel') dailyLabel: string = '';
  @LocalStorageProp('dailyKind') dailyKind: string = '';
  @LocalStorageProp('dailyId') dailyId: string = '';

  build() {
    FormLink({
      action: 'router',
      abilityName: 'EntryAbility',
      moduleName: 'entry',
      params: {
        'sheet': 'daily',
        'dailyKind': this.dailyKind,
        'dailyId': this.dailyId
      }
    }) {
      Column() {
        // 抬头：朱砂点 + 标题 + 右侧类型
        Row() {
          Row()
            .width(7)
            .height(7)
            .borderRadius(4)
            .backgroundColor($r('app.color.cinnabar'))
          Text(this.dailyHeading)
            .fontSize(13)
            .fontColor($r('app.color.ink'))
            .margin({ left: 6 })
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.dailyLabel.length > 0) {
            Text(this.dailyLabel)
              .fontSize(10)
              .fontColor($r('app.color.ink_3'))
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        // 今日那句
        Text(this.dailyText)
          .fontFamily('serif')
          .fontSize(14)
          .lineHeight(22)
          .fontColor($r('app.color.ink'))
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 10 })

        // 底部：出处 + 入口提示
        Row() {
          Text(this.dailyAttribution)
            .fontSize(10.5)
            .fontColor($r('app.color.ink_3'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text('翻出来看看 →')
            .fontSize(10.5)
            .fontColor($r('app.color.cinnabar'))
            .margin({ left: 6 })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 'auto' })
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(12)
      .backgroundColor($r('app.color.paper'))
    }
  }
}
