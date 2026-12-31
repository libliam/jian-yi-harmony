import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window, KeyboardAvoidMode } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { systemShare } from '@kit.ShareKit';
import { initDb } from '../db/JianYiDb';
import { C } from '../common/Theme';
import {
  sheetFromWant, stashNotifySheet, dailyKindFromWant, dailyIdFromWant, stashNotifyDaily,
  stashShareText
} from '../common/NotifyLaunch';
import { isLockEnabled, lock } from '../common/AppLock';
import { syncOrientation } from '../common/ScreenOrient';
import { tryPeriodicBackup } from '../common/AutoBackup';
import { releaseTts, stopSpeak } from '../common/Tts';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  /** 通知 / 快捷方式 / 桌面卡片拉起：解析 Want 并暂存点击意图 */
  private consumeWant(want: Want): void {
    const sheet: string = sheetFromWant(want);
    // 桌面「今日一句」卡片：额外带上具体要打开哪一条。
    // 必须先写目标再写 sheet：应用热启动时 sheet 一写进 AppStorage 就会同步触发
    // Index 的 @Watch 消费，顺序反了会先消费到空目标（真机 2026-12-30 踩到）。
    if (sheet === 'daily') {
      stashNotifyDaily(dailyKindFromWant(want), dailyIdFromWant(want));
    }
    stashNotifySheet(sheet);
  }

  /** 系统分享直达：取文本与标题（作为来源），预填语录录入弹层 */
  private consumeShareWant(want: Want): void {
    if (want.action !== 'ohos.want.action.sendData') {
      return;
    }
    systemShare.getSharedData(want).then((data: systemShare.SharedData) => {
      const records: systemShare.SharedRecord[] = data.getRecords();
      for (const record of records) {
        const text: string = (record.content === undefined ? '' : record.content).trim();
        if (text.length === 0) {
          continue;
        }
        const title: string = record.title === undefined ? '' : record.title.trim();
        const desc: string = record.description === undefined ? '' : record.description.trim();
        // 分享文本未填 title 时系统会把 content 当 title，避免把正文重复填进「来源」
        const source: string = title.length > 0 && title !== text ? title : desc;
        stashShareText(text, source);
        stashNotifySheet('quote');
        break;
      }
    }).catch((err: BusinessError) => {
      hilog.error(DOMAIN, 'testTag', 'Failed to getSharedData: %{public}s', JSON.stringify(err));
    });
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
    // 点通知冷启动：先把目标录入类型暂存，Index 数据就绪后消费（见 NotifyLaunch.ets）
    this.consumeWant(want);
    this.consumeShareWant(want);
    // 提前预热数据库连接。Index 里还会 await 一次，initDb 用同一个 Promise 保证只建表一次。
    initDb(this.context).catch(() => {
      hilog.error(DOMAIN, 'testTag', '%{public}s', 'Failed to init jianyi.db');
    });
  }

  /** 点通知热启动：Ability 已在前台/后台实例复用，Want 走这里而不是 onCreate */
  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onNewWant');
    this.consumeWant(want);
    this.consumeShareWant(want);
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
    releaseTts();
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });

    // 窗口底色 = 纸色。默认底色深色模式下是 #FF1A1A1A，会造成页面转场 / 首帧闪黑（验收标准：切深浅色不闪黑）。
    // 状态栏时间 / 电量图标用墨色，压在纸色背景上可读。
    try {
      const win: window.Window = windowStage.getMainWindowSync();
      win.setWindowBackgroundColor(C.paper);
      const barProps: window.SystemBarProperties = {
        statusBarContentColor: C.ink,
        navigationBarContentColor: C.ink
      };
      win.setWindowSystemBarProperties(barProps).catch((err: BusinessError) => {
        hilog.error(DOMAIN, 'testTag', 'Failed to set system bar props: %{public}s', JSON.stringify(err));
      });
      // 键盘避让用 RESIZE（默认 OFFSET 会把整页往上顶，底部弹层的按钮被推到键盘后面）。
      // RESIZE 是页面高度随键盘收缩，弹层贴底就自然落在键盘上方；弹层自己的表单区高度也在
      // onAreaChange 里跟着缩（见 QuickSheet.measureFormMax）。
      win.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);

      // 横屏开关：module.json5 放行了横屏，这里按保存的偏好收口（关掉横屏 = 锁竖屏）。
      // 不 await：不挡启动，失败只记日志。
      syncOrientation(this.context).catch((err: BusinessError) => {
        hilog.error(DOMAIN, 'testTag', 'Failed to sync orientation: %{public}s', JSON.stringify(err));
      });
    } catch (err) {
      const e = err as BusinessError;
      hilog.error(DOMAIN, 'testTag', 'Failed to setup window: %{public}s', JSON.stringify(e));
    }

    try {
      // 简忆是固定纸墨浅色主题：锁 LIGHT，避免系统深色模式下 TextInput/TextArea 的
      // placeholder、光标、Picker 等系统默认色翻成白色，压在浅色纸底上看不清。
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
  }

  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
    // 应用锁开启时，回到前台要重新验证。Index.onPageShow 看到 appLocked 会压入锁屏页。
    // 冷启动的首帧由 Index.aboutToAppear 处理，这里只管「从后台回来」。
    isLockEnabled(this.context).then((enabled: boolean) => {
      if (enabled) {
        lock();
      }
    }).catch(() => {
      // 读开关失败就保持当前状态，不因应用锁影响主流程
    });
    // 自动本地备份：回到前台时静默检查 7 天周期，失败只记日志，不弹窗不阻断
    tryPeriodicBackup(this.context).catch(() => {});
  }

  onBackground(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
    // 退到后台停止朗读（不做后台播放，避免被系统掐断或占着音频焦点）
    stopSpeak();
    // 退到后台立即置锁。用 fire-and-forget + catch，不阻塞生命周期。
    isLockEnabled(this.context).then((enabled: boolean) => {
      if (enabled) {
        lock();
      }
    }).catch(() => {
      // 同上
    });
  }
}