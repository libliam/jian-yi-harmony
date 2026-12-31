/**
 * 简忆 · 桌面卡片 UI（2*2）
 *
 * ArkTS 卡片是独立编译单元：不能 import 业务模块（Theme.ets 等），
 * 颜色一律用 $r('app.color.*') 资源引用，与 Theme.ets / color.json 三处对应。
 * 数据由 EntryFormAbility 注入，用 @LocalStorageProp 按字段名读取。
 *
 * 两种点击：
 * - 勾选圈：FormLink(message, params.todoId) → EntryFormAbility.onFormEvent
 *   在卡片进程内写库并 updateForm 刷新，免开 App；
 * - 抬头 / 待办文字 / 底部：FormLink(router) 带 sheet=task 直达待办录入。
 * 本卡片是静态卡片（form_config.json isDynamic=false），只能使用 FormLink，
 * 普通 onClick / postCardAction 在静态卡片里不生效。
 */

@Entry
@Component
struct WidgetCard {
  @LocalStorageProp('heading') heading: string = '简忆 · 今日';
  @LocalStorageProp('line1') line1: string = '';
  @LocalStorageProp('line2') line2: string = '';
  @LocalStorageProp('line3') line3: string = '';
  @LocalStorageProp('id1') id1: string = '';
  @LocalStorageProp('id2') id2: string = '';
  @LocalStorageProp('id3') id3: string = '';
  @LocalStorageProp('undone') undone: string = '';

  build() {
    Column() {
      // 抬头：朱砂点 + 标题
      FormLink({
        action: 'router',
        abilityName: 'EntryAbility',
        moduleName: 'entry',
        params: { 'sheet': 'task' }
      }) {
        Row() {
          Row()
            .width(7)
            .height(7)
            .borderRadius(4)
            .backgroundColor($r('app.color.cinnabar'))
          Text(this.heading)
            .fontSize(13)
            .fontColor($r('app.color.ink'))
            .margin({ left: 6 })
        }
        .width('100%')
      }

      // 今日前三件未完成的事，每行左侧可直接勾选（视觉圆 16，点击热区 28×20）
      Column() {
        if (this.line1.length > 0) {
          Row() {
            FormLink({
              action: 'message',
              abilityName: 'EntryAbility',
              moduleName: 'entry',
              params: { 'todoId': this.id1 }
            }) {
              Row() {
                Row()
                  .width(16)
                  .height(16)
                  .borderRadius(8)
                  .border({ width: 1, color: $r('app.color.ink_3') })
              }
              .width(28)
              .height(20)
              .justifyContent(FlexAlign.Center)
            }

            FormLink({
              action: 'router',
              abilityName: 'EntryAbility',
              moduleName: 'entry',
              params: { 'sheet': 'task' }
            }) {
              Text(this.line1)
                .fontSize(12)
                .fontColor($r('app.color.ink'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
            }
            .layoutWeight(1)
          }
          .width('100%')
          .height(24)
          .alignItems(VerticalAlign.Center)
        }

        if (this.line2.length > 0) {
          Row() {
            FormLink({
              action: 'message',
              abilityName: 'EntryAbility',
              moduleName: 'entry',
              params: { 'todoId': this.id2 }
            }) {
              Row() {
                Row()
                  .width(16)
                  .height(16)
                  .borderRadius(8)
                  .border({ width: 1, color: $r('app.color.ink_3') })
              }
              .width(28)
              .height(20)
              .justifyContent(FlexAlign.Center)
            }

            FormLink({
              action: 'router',
              abilityName: 'EntryAbility',
              moduleName: 'entry',
              params: { 'sheet': 'task' }
            }) {
              Text(this.line2)
                .fontSize(12)
                .fontColor($r('app.color.ink_2'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
            }
            .layoutWeight(1)
          }
          .width('100%')
          .height(24)
          .alignItems(VerticalAlign.Center)
        }

        if (this.line3.length > 0) {
          Row() {
            FormLink({
              action: 'message',
              abilityName: 'EntryAbility',
              moduleName: 'entry',
              params: { 'todoId': this.id3 }
            }) {
              Row() {
                Row()
                  .width(16)
                  .height(16)
                  .borderRadius(8)
                  .border({ width: 1, color: $r('app.color.ink_3') })
              }
              .width(28)
              .height(20)
              .justifyContent(FlexAlign.Center)
            }

            FormLink({
              action: 'router',
              abilityName: 'EntryAbility',
              moduleName: 'entry',
              params: { 'sheet': 'task' }
            }) {
              Text(this.line3)
                .fontSize(12)
                .fontColor($r('app.color.ink_2'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
            }
            .layoutWeight(1)
          }
          .width('100%')
          .height(24)
          .alignItems(VerticalAlign.Center)
        }
      }
      .width('100%')
      .margin({ top: 8 })
      .alignItems(HorizontalAlign.Start)

      // 底部状态：还有几件 / 点一下记新事
      FormLink({
        action: 'router',
        abilityName: 'EntryAbility',
        moduleName: 'entry',
        params: { 'sheet': 'task' }
      }) {
        Row() {
          Text(this.undone)
            .fontSize(11)
            .fontColor($r('app.color.cinnabar'))
          Text('点一下记新事')
            .fontSize(11)
            .fontColor($r('app.color.ink_3'))
        }
        .width('100%')
        .justifyContent(FlexAlign.SpaceBetween)
      }
      .margin({ top: 'auto' })
    }
    .width('100%')
    .height('100%')
    .padding(12)
    .backgroundColor($r('app.color.paper'))
  }
}
