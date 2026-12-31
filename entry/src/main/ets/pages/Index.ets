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
import { BusinessError, commonEventManager } from '@kit.BasicServicesKit';
import { privacyManager } from '@kit.AppGalleryKit';
import { display, promptAction, window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { initDb } from '../db/JianYiDb';
import { clearDemoDataIfNeeded, seedDemoDataIfEmpty, seedGrowthIfEmpty } from '../db/Seed';
import {
  ensureUiState, attachUiContext, bumpRevision,
  switchTab, openSheet, closeSheet, returnToHome,
  openQuoteExcerpts, openQuoteFromOutside
} from '../common/Bus';
import { takeNotifySheet, tabForNotifySheet, takeNotifyDaily } from '../common/NotifyLaunch';
import { isLockEnabled, isLocked, lock, repairLegacyLock, repairStuckLock } from '../common/AppLock';
import { openLock } from '../common/Bus';
import { runBookMaintenance } from '../common/BookImport';
import { C, S, SERIF } from '../common/Theme';
import {
  shouldPromptRestore, markRestorePrompted, restoreFromAutoBackupZip, restoreFromPreservedZip,
  tryRecoverPreservedUri, AutoBackupResult
} from '../common/AutoBackup';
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

/** 系统标准化隐私弹窗签署结果的公共事件（AGC 隐私托管） */
const PRIVACY_STATE_EVENT: string = 'usual.event.PRIVACY_STATE_CHANGED';

/**
 * 隐私声明（AGC 托管）是否已同意。全新安装时系统会先弹标准化隐私弹窗，
 * 未同意前不能弹自己的引导（会被盖住，而且白白用掉 prompted 标记）。
 * 未接入托管服务（调试包 / 未上架版本抛 1006700003）或查询失败时按可用处理，保持原有行为。
 */
function privacyAgreed(): boolean {
  try {
    const list: privacyManager.AppPrivacyResult[] = privacyManager.getAppPrivacyResult();
    for (const item of list) {
      if (item.type === privacyManager.AppPrivacyType.PRIVACY_AGREEMENT) {
        return item.result === privacyManager.AppPrivacyResultType.FULL_MODE_AGREED;
      }
    }
    return true;
  } catch (err) {
    return true;
  }
}

@Entry
@Component
struct Index {
  @StorageLink('uiTab') currentTab: number = 0;
  @StorageLink('uiSheet') sheetType: string = '';
  // 通知点击目标：@Watch 接应用已在前台时的热启动；冷启动走 aboutToAppear 后的 consumeNotify
  @StorageLink('uiNotifySheet') @Watch('onNotify') notifySheet: string = '';
  @State ready: boolean = false;
  @State error: string = '';
  /** 横屏等矮屏：底部 tab 收成一行紧凑条，避免固定 76vp 在 388vp 高的屏上占掉五分之一 */
  @State shortScreen: boolean = false;
  /** 宽屏版心两侧留白（vp）：让悬浮「＋」贴着版心右缘，而不是贴到屏幕边 */
  @State sideMargin: number = 0;
  private lastBackAt: number = 0;
  /** 等待隐私声明同意后再弹空库恢复引导：订阅与待办标记 */
  private privacySubscriber: commonEventManager.CommonEventSubscriber | undefined = undefined;
  private privacyPending: boolean = false;

  private tabH(): number {
    // 横屏 52vp：上 8vp 呼吸位（离顶部分隔线不挤）+ 内容 + 下 14vp 手势避让
    return this.shortScreen ? 52 : S.tabbarHeight;
  }

  private win: window.Window | undefined = undefined;
  private onWinResize = (_size: window.Size): void => {
    this.syncWindowHeight();
  };

  /** 按整屏高度判横屏矮屏，横屏切沉浸式全屏布局把底部手势避让区收回来 */
  private syncWindowHeight(): void {
    if (!this.win) {
      return;
    }
    try {
      const disp = display.getDefaultDisplaySync();
      const hPx: number = disp.height;
      if (hPx > 0) {
        const vp: number = this.getUIContext().px2vp(hPx);
        this.shortScreen = vp < 600;
        // 宽屏版心：屏宽超过 contentMax 时两侧留白 = (屏宽 - 版心) / 2，悬浮按钮跟着版心右缘走
        if (disp.width > 0) {
          const wVp: number = this.getUIContext().px2vp(disp.width);
          this.sideMargin = Math.max(0, (wVp - S.contentMax) / 2);
        }
        // 横屏走沉浸式全屏布局，把底部 30vp 手势避让区收回来给 tab 条；
        // 竖屏恢复避开安全区。tab 条自己留 14vp bottom padding 避开手势横条
        this.win.setWindowLayoutFullScreen(this.shortScreen).catch(() => {
          // 不支持时退回安全区内布局
        });
      }
    } catch (err) {
      // 取不到窗口尺寸就退回安全区内 100% 布局
    }
  }

  async aboutToAppear(): Promise<void> {
    ensureUiState();
    attachUiContext(this.getUIContext());
    const context: common.Context = getContext(this) as common.Context;
    try {
      this.win = await window.getLastWindow(context);
      this.syncWindowHeight();
      this.win.on('windowSizeChange', this.onWinResize);
    } catch (winErr) {
      // 窗口监听失败不影响主流程
    }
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
        await repairStuckLock(context);
      } catch (fixErr) {
        // 修复失败不阻断
      }
      // 冷启动应用锁：开关开着就先锁上，onPageShow 会据此压入锁屏页
      try {
        const lockEnabled: boolean = await isLockEnabled(context);
        hilog.info(0x0000, 'JianYiAuth', 'cold start lockEnabled=%{public}d', lockEnabled ? 1 : 0);
        if (lockEnabled) {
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
      // 卸载重装后的空库：只提示一次，引导选自动备份包恢复
      this.maybePromptRestore(context).catch(() => {});
      // 书架维护（后台、不阻塞启动）：清掉早期重复导入留下的空壳副本 + 给缺作者的 EPUB 补作者
      runBookMaintenance(context).then((changed: boolean) => {
        if (changed) {
          bumpRevision();
        }
      }).catch(() => {});
    } catch (err) {
      this.error = '数据库没能打开。请确认设备存储可用后重新进入。';
    }
  }

  /** 重装后空库引导一次：先探测 API 24 保留的持久化授权，命中则免重选直接恢复 */
  private async maybePromptRestore(context: common.Context): Promise<void> {
    // 系统隐私弹窗还没同意：先挂个等待，同意后再走恢复引导（AGENTS.md 11 节撞车教训）
    if (!privacyAgreed()) {
      this.privacyPending = true;
      this.watchPrivacyForRestore(context);
      return;
    }
    this.privacyPending = false;
    this.stopPrivacyWatch();
    let recovered: boolean = false;
    try {
      recovered = await tryRecoverPreservedUri(context);
    } catch (err) {
      // 探测失败退回手动选文件
    }
    const show: boolean = await shouldPromptRestore(context);
    if (!show) {
      return;
    }
    try {
      await markRestorePrompted(context);
    } catch (err) {
      // 标记失败不阻断引导
    }
    try {
      this.getUIContext().showAlertDialog({
        title: '找回之前的记录？',
        message: recovered
          ? '发现之前开启自动备份时留下的备份文件，点「直接恢复」就能连同电子书一起找回，无需重新选择。'
          : '简忆的数据只留在这台设备上。如果之前开过自动备份，选那份「简忆-自动备份.zip」就能连同电子书一起恢复。',
        alignment: DialogAlignment.Bottom,
        autoCancel: true,
        primaryButton: { value: '先开始用', action: () => {} },
        secondaryButton: {
          value: recovered ? '直接恢复' : '选备份恢复',
          action: () => {
            const task: Promise<AutoBackupResult> = recovered
              ? restoreFromPreservedZip(context as common.UIAbilityContext)
              : restoreFromAutoBackupZip(context as common.UIAbilityContext);
            task.then((res: AutoBackupResult) => {
              this.getUIContext().getPromptAction().showToast({ message: res.message });
              if (res.ok) {
                bumpRevision();
              }
            }).catch(() => {
              this.getUIContext().getPromptAction().showToast({ message: '恢复失败，请重试。' });
            });
          }
        }
      });
    } catch (err) {
      // 弹窗失败不阻断启动
    }
  }

  /** 订阅隐私签署结果事件；用户同意系统隐私弹窗后再补弹恢复引导 */
  private watchPrivacyForRestore(context: common.Context): void {
    if (this.privacySubscriber !== undefined) {
      return;
    }
    try {
      const info: commonEventManager.CommonEventSubscribeInfo = { events: [PRIVACY_STATE_EVENT] };
      commonEventManager.createSubscriber(info)
        .then((sub: commonEventManager.CommonEventSubscriber): void => {
          this.privacySubscriber = sub;
          commonEventManager.subscribe(sub, (err: BusinessError, data: commonEventManager.CommonEventData): void => {
            if (!privacyAgreed()) {
              return;
            }
            this.stopPrivacyWatch();
            if (this.privacyPending) {
              this.maybePromptRestore(context).catch((): void => {
              });
            }
          });
        })
        .catch((): void => {
        });
    } catch (err) {
      // 订阅失败不阻断启动
    }
  }

  private stopPrivacyWatch(): void {
    const sub: commonEventManager.CommonEventSubscriber | undefined = this.privacySubscriber;
    if (sub === undefined) {
      return;
    }
    this.privacySubscriber = undefined;
    try {
      commonEventManager.unsubscribe(sub, (): void => {
      });
    } catch (err) {
      // 忽略取消失败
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
    // 弹层只画在 Index 上：从快捷方式 / 通知拉起时若停在设置等二级页，先退回主页再开，别让弹层被压住
    returnToHome();
    if (sheet === 'daily') {
      this.openDailyFromWidget();
      return;
    }
    if (sheet === 'go_today' || sheet === 'go_reader') {
      // 小艺搜索「功能一步达」：只切到对应主 tab，不弹录入弹层
      switchTab(sheet === 'go_reader' ? 3 : 0);
      return;
    }
    switchTab(tabForNotifySheet(sheet));
    openSheet(sheet);
  }

  /** 桌面「今日一句」卡片点进来：切到语录页，再按卡片带的条目打开（摘录进摘录分段） */
  private openDailyFromWidget(): void {
    const raw: string = takeNotifyDaily();
    const sep: number = raw.indexOf('|');
    const kind: string = sep >= 0 ? raw.substring(0, sep) : '';
    const id: string = sep >= 0 ? raw.substring(sep + 1) : '';
    switchTab(1);
    if (id.length === 0) {
      // 当时没有句子可点：只落在语录页，用户能看到空态与入口
      return;
    }
    if (kind === 'excerpt') {
      openQuoteExcerpts();
    } else {
      openQuoteFromOutside(id);
    }
  }

  /**
   * 页面显示时挂载 UIContext 给导航总线（页面栈入口，见 common/Bus.ets），
   * 并从后台 / 桌面回到前台时重拉一次数据，各视图用 @Watch('dbRevision') 刷新。
   */
  aboutToDisappear(): void {
    this.stopPrivacyWatch();
    try {
      this.win?.off('windowSizeChange', this.onWinResize);
    } catch (err) {
      // 忽略
    }
  }

  onPageShow(): void {
    attachUiContext(this.getUIContext());
    if (this.ready) {
      bumpRevision();
      // 应用锁：从后台回来 / 冷启动锁定后压入锁屏页。
      // unlock() 已在认证成功时清掉标记，所以解锁 pop 回来不会再压。
      if (isLocked()) {
        openLock();
      }
      // 等隐私同意后再弹恢复引导：事件可能漏接，回前台时补一次
      if (this.privacyPending) {
        this.maybePromptRestore(getContext(this) as common.Context).catch((): void => {
        });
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
          // 宽屏版心：主内容列限宽居中，手机竖屏（≤600vp）取满不变
          .constraintSize({ maxWidth: S.contentMax })
          .layoutWeight(1)
        }

        this.tabbar()
      }
      .width('100%')
      .height('100%')
      // 子项按版心居中（主内容列已有 maxWidth，tabbar 外层仍通栏）
      .alignItems(HorizontalAlign.Center)
      // 用 background 而非 backgroundColor：纸色会延伸进状态栏 / 手势条避让区，内容仍留在安全区（背景沉浸）
      .background(C.paper)

      // 全局悬浮：快速记录。弹层打开时让位；搜索/二级页是独立页面，不在这一层
      if (this.ready && this.sheetType.length === 0) {
        Button() {
          Text('＋')
            .fontSize(this.shortScreen ? 20 : 24)
            .fontColor(C.paper)
            .fontWeight(FontWeight.Normal)
        }
        .width(this.shortScreen ? 42 : 50)
        .height(this.shortScreen ? 42 : 50)
        .borderRadius(this.shortScreen ? 21 : 25)
        .backgroundColor(C.ink)
        .shadow({ radius: 24, color: '#331B1917', offsetX: 0, offsetY: 10 })
        .margin({
          right: this.sideMargin + (this.shortScreen ? 16 : 22),
          bottom: this.tabH() + (this.shortScreen ? 12 : 22)
        })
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
    // 外层通栏（背景 / 顶线铺满），内层五个 tab 限宽居中，宽屏不摊到两头
    Row() {
      Row() {
      ForEach(TABS, (item: TabItem, index: number) => {
        Column() {
          if (this.shortScreen) {
            // 横屏矮屏：字标横排成一行，tab 条压到 52vp，上方留呼吸位、下方留手势区
            Row() {
              Text(item.mark)
                .fontFamily(SERIF)
                .fontSize(15)
                .fontColor(this.currentTab === index ? C.ink : C.ink3)
              Text(item.label)
                .fontSize(10)
                .fontColor(this.currentTab === index ? C.ink : C.ink3)
                .margin({ left: 5 })
            }
            .alignItems(VerticalAlign.Center)
          } else {
            Text(item.mark)
              .fontFamily(SERIF)
              .fontSize(17)
              .fontColor(this.currentTab === index ? C.ink : C.ink3)
            Text(item.label)
              .fontSize(9.5)
              .fontColor(this.currentTab === index ? C.ink : C.ink3)
              .margin({ top: 3 })
          }
          Row()
            .width(4)
            .height(4)
            .borderRadius(2)
            .backgroundColor(C.cinnabar)
            .margin({ top: this.shortScreen ? 3 : 5 })
            .opacity(this.currentTab === index ? 1 : 0)
        }
        .layoutWeight(1)
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .onClick(() => switchTab(index))
      }, (item: TabItem, index: number) => `${index}-${item.label}`)
      }
      .width('100%')
      // 高度写死 = 外条高 - 上下内边距，避免百分比在带 padding 的父容器里歧义
      .height(this.tabH() - (this.shortScreen ? 22 : 8))
      .constraintSize({ maxWidth: S.contentMax })
      .padding({ left: 12, right: 12 })
    }
    .width('100%')
    .height(this.tabH())
    .justifyContent(FlexAlign.Center)
    .padding({
      top: this.shortScreen ? 8 : 0,
      bottom: this.shortScreen ? 14 : 8
    })
    .backgroundColor(C.paper)
    .border({ width: { top: 1 }, color: C.ruleSoft })
    .zIndex(5)
  }
}
