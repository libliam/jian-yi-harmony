/**
 * 简忆 · 设置页
 *
 * 独立的 @Entry 页面，压入 router 系统页面栈：系统返回键 / 侧滑返回逐层 pop 回主页。
 * 应用锁、全量备份、每晚提醒三项设置集中在这里，不再散落在今日页与回顾页。
 */

import { C } from '../common/Theme';
import { attachUiContext, guardLock } from '../common/Bus';
import { SettingsView } from '../view/SettingsView';

@Entry
@Component
struct SettingsPage {
  onPageShow(): void {
    attachUiContext(this.getUIContext());
    guardLock();
  }

  build() {
    Column() {
      SettingsView()
    }
    .width('100%')
    .height('100%')
    // background 而非 backgroundColor：纸色延伸进状态栏 / 手势条避让区（背景沉浸）
    .background(C.paper)
  }
}
