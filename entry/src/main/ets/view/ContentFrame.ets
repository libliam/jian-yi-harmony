import { S } from '../common/Theme';

/**
 * 宽屏版心：页面背景照旧由外层铺满，内容列限宽居中。
 *
 * 手机竖屏（宽 ≤ maxWidth）时，内层 width('100%') 取满，表现与原来的全宽布局一致（零影响）；
 * 折叠屏展开 / 平板 / 横屏等宽屏下内容不再被拉成整行，每行字数保持在可读范围。
 */
@Component
export struct ContentFrame {
  maxWidth: number = S.contentMax;
  @BuilderParam content: () => void = this.empty;

  @Builder
  empty() {
  }

  build() {
    Row() {
      Column() {
        this.content()
      }
      .width('100%')
      .height('100%')
      .constraintSize({ maxWidth: this.maxWidth })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Top)
  }
}
