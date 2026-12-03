/**
 * 简忆 · 主页面（页面栈底）
 *
 * 五个主视图用条件渲染切换（不用 Tabs 自带 bar），底部标签栏自绘，
 * 这样才能和原型那套纸墨风格对上。tab 与录入弹层状态放 AppStorage，见 common/Bus.ets。
 *
 * 搜索与二级页已经是独立的 @Entry 页面，由 router 压入系统页面栈；
 * 系统返回键 / 侧滑返回会逐层 pop 回这里，最后一层由 onBackPress 做二次退出确认。
 * 这里只保留一个全局录入弹层 QuickSheet。
 */

import { common } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { initDb } from '../db/JianYiDb';
import { clearDemoDataIfNeeded, seedDemoDataIfEmpty, seedGrowthIfEmpty } from '../db/Seed';
import {
  ensureUiState, attachUiContext, bumpRevision,
  switchTab, openSheet, closeSheet
} from '../common/Bus';
import { takeNotifySheet, tabForNotifySheet } from '../common/NotifyLaunch';
import { isLockEnabled, isLocked, lock, repairLegacyLock } from '../common/AppLock';
import { openLock, openSettings } from '../common/Bus';
import { C, S, SERIF } from '../common/Theme';
import { TodayView } from '../view/TodayView';
import { QuoteView } from '../view/QuoteView';
import { TodoView } from '../view/TodoView';
import { ReaderView } from '../view/ReaderView';
import { PlanView } from '../view/PlanView';
import { QuickSheet } from '../view/QuickSheet';

interface TabItem {
  mark: string;
  label: string;
}

const TABS: TabItem[] = [
  { mark: '日', label: '今日' },
  { mark: '句', label: '语录' },
  { mark: '办', label: '待办' },
  { mark: '书', label: '阅读' },
  { mark: '划', label: '计划' }
];

@Entry
@Component
struct Index {
  @StorageLink('uiTab') currentTab: number = 0;
  @StorageLink('uiSheet') sheetType: string = '';
  // 通知点击目标：@Watch 接应用已在前台时的热启动；冷启动走 aboutToAppear 后的 consumeNotify
  @StorageLink('uiNotifySheet') @Watch('onNotify') notifySheet: string = '';
  @State ready: boolean = false;
  @State error: string = '';
  private lastBackAt: number = 0;

  async aboutToAppear(): Promise<void> {
    ensureUiState();
    attachUiContext(this.getUIContext());
    const context: common.Context = getContext(this) as common.Context;
    try {
      await initDb(context);
      // 一次性清掉开发期示例数据（老设备曾灌过），只清一次；失败不影响主流程
      try {
        await clearDemoDataIfNeeded(context);
      } catch (clearErr) {
        // 清理失败不阻断应用
      }
      // 示例数据已全面关闭（Seed.SEED_ENABLED=false），保留调用以兼容开关切换
      try {
        await seedDemoDataIfEmpty(context);
      } catch (seedErr) {
        // 示例数据可有可无，不阻断应用
      }
      try {
        await seedGrowthIfEmpty(context);
      } catch (growthErr) {
        // 同上
      }
      // 一次性修复旧版锁死问题：升级后先把旧锁关掉，用户进来后可重新开启
      try {
        await repairLegacyLock(context);
      } catch (fixErr) {
        // 修复失败不阻断
      }
      // 冷启动应用锁：开关开着就先锁上，onPageShow 会据此压入锁屏页
      try {
        if (await isLockEnabled(context)) {
          lock();
          // 冷启动时 onPageShow 可能已先跑完（当时 ready=false），这里补一次压栈。
          // openLock 内部有 lockShown 去重，若 onPageShow 已压过不会重复。
          openLock();
        }
      } catch (lockErr) {
        // 读锁开关失败不影响主流程
      }
      this.ready = true;
      // 冷启动点通知进来：数据就绪后再打开目标录入弹层
      this.consumeNotify();
    } catch (err) {
      this.error = '数据库没能打开。请确认设备存储可用后重新进入。';
    }
  }

  /** 应用已在前台时点通知，Want 经 onNewWant 落到 uiNotifySheet，由 @Watch 接住 */
  onNotify(): void {
    this.consumeNotify();
  }

  /** 取走通知点击意图，切到对应 tab 并打开录入弹层；取不到就什么都不做 */
  private consumeNotify(): void {
    if (!this.ready) {
      return;
    }
    const sheet: string = takeNotifySheet();
    if (sheet.length === 0) {
      return;
    }
    switchTab(tabForNotifySheet(sheet));
    openSheet(sheet);
  }

  /**
   * 页面显示时挂载 UIContext 给导航总线（页面栈入口，见 common/Bus.ets），
   * 并从后台 / 桌面回到前台时重拉一次数据，各视图用 @Watch('dbRevision') 刷新。
   */
  onPageShow(): void {
    attachUiContext(this.getUIContext());
    if (this.ready) {
      bumpRevision();
      // 应用锁：从后台回来 / 冷启动锁定后压入锁屏页。
      // unlock() 已在认证成功时清掉标记，所以解锁 pop 回来不会再压。
      if (isLocked()) {
        openLock();
      }
    }
  }

  /**
   * 主页面这一层的系统返回键与侧滑返回。
   * 更上层的搜索页 / 二级页由 router 页面栈自动 pop，不会走到这里。
   * 剩下按用户可见层级处理：录入弹层 → 回今日 → 二次确认退出。
   * 返回 true = 自己消费；返回 false = 交给系统，应用退到后台。
   */
  onBackPress(): boolean {
    if (this.sheetType.length > 0) {
      closeSheet();
      return true;
    }
    if (this.currentTab !== 0) {
      switchTab(0);
      return true;
    }
    const now: number = Date.now();
    if (now - this.lastBackAt < 2000) {
      return false;
    }
    this.lastBackAt = now;
    promptAction.showToast({ message: '再按一次返回，退出简忆', duration: 2000 });
    return true;
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Column() {
        if (!this.ready) {
          Column() {
            Text(this.error.length > 0 ? this.error : '正在打开简忆…')
              .fontSize(13)
              .fontColor(C.ink3)
              .textAlign(TextAlign.Center)
              .padding(30)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Stack({ alignContent: Alignment.TopStart }) {
            if (this.currentTab === 0) {
              TodayView()
            } else if (this.currentTab === 1) {
              QuoteView()
            } else if (this.currentTab === 2) {
              TodoView()
            } else if (this.currentTab === 3) {
              ReaderView()
            } else {
              PlanView()
            }
          }
          .width('100%')
          .layoutWeight(1)
        }

        this.tabbar()
      }
      .width('100%')
      .height('100%')
      // 用 background 而非 backgroundColor：纸色会延伸进状态栏 / 手势条避让区，内容仍留在安全区（背景沉浸）
      .background(C.paper)

      // 设置入口：右上角小齿轮，全局可达。弹层打开时让位
      if (this.ready && this.sheetType.length === 0) {
        Row() {
          Blank()
          Button() {
            Text('⚙')
              .fontSize(17)
              .fontColor(C.ink2)
          }
          .width(38)
          .height(38)
          .borderRadius(19)
          .backgroundColor(C.paper2)
          .border({ width: 1, color: C.rule })
          .margin({ right: S.pad, top: 10 })
          .onClick(() => openSettings())
        }
        .width('100%')
        .height('100%')
        .alignItems(VerticalAlign.Top)
        .hitTestBehavior(HitTestMode.Transparent)
        .zIndex(9)
      }

      // 全局悬浮：快速记录。弹层打开时让位；搜索/二级页是独立页面，不在这一层
      if (this.ready && this.sheetType.length === 0) {
        Button() {
          Text('＋')
            .fontSize(24)
            .fontColor(C.paper)
            .fontWeight(FontWeight.Normal)
        }
        .width(50)
        .height(50)
        .borderRadius(25)
        .backgroundColor(C.ink)
        .shadow({ radius: 24, color: '#331B1917', offsetX: 0, offsetY: 10 })
        .margin({ right: 22, bottom: S.tabbarHeight + 22 })
        .zIndex(10)
        .onClick(() => openSheet('more'))
      }

      if (this.sheetType.length > 0) {
        QuickSheet()
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  tabbar() {
    Row() {
      ForEach(TABS, (item: TabItem, index: number) => {
        Column() {
          Text(item.mark)
            .fontFamily(SERIF)
            .fontSize(17)
            .fontColor(this.currentTab === index ? C.ink : C.ink3)
          Text(item.label)
            .fontSize(9.5)
            .fontColor(this.currentTab === index ? C.ink : C.ink3)
            .margin({ top: 3 })
          Row()
            .width(4)
            .height(4)
            .borderRadius(2)
            .backgroundColor(C.cinnabar)
            .margin({ top: 5 })
            .opacity(this.currentTab === index ? 1 : 0)
        }
        .layoutWeight(1)
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .onClick(() => switchTab(index))
      }, (item: TabItem, index: number) => `${index}-${item.label}`)
    }
    .width('100%')
    .height(S.tabbarHeight)
    .padding({ left: 12, right: 12, bottom: 8 })
    .backgroundColor(C.paper)
    .border({ width: { top: 1 }, color: C.ruleSoft })
    .zIndex(5)
  }
}
