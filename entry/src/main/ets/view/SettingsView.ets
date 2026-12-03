/**
 * 简忆 · 设置页内容
 *
 * 隐私 / 数据 / 提醒三类设置集中在这里。底层能力分别来自
 * common/AppLock、common/DataExport、common/Reminder，本层只做状态与交互。
 */

import { common } from '@kit.AbilityKit';
import { C, S } from '../common/Theme';
import { closeSettings } from '../common/Bus';
import { isLockEnabled, setLockEnabled, hasBiometric } from '../common/AppLock';
import { exportAllData, ExportResult } from '../common/DataExport';
import {
  isReviewEnabled, enableReview, disableReview, REVIEW_HOUR, REVIEW_MINUTE
} from '../common/Reminder';

@Component
export struct SettingsView {
  @State lockOn: boolean = false;
  @State biometricReady: boolean = false;
  @State reviewOn: boolean = false;
  @State hint: string = '';
  @State hintError: boolean = false;

  async aboutToAppear(): Promise<void> {
    this.biometricReady = hasBiometric();
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      this.lockOn = await isLockEnabled(ctx);
      this.reviewOn = await isReviewEnabled(ctx);
    } catch (err) {
      // 读设置失败就保持默认关闭，不阻断页面
    }
  }

  private say(text: string, error: boolean): void {
    this.hint = text;
    this.hintError = error;
  }

  /** 应用锁：开启前先确认设备录入了人脸 / 指纹，避免开了却解不开 */
  private async toggleLock(on: boolean): Promise<void> {
    if (on && !this.biometricReady) {
      this.lockOn = false;
      this.say('请先在系统设置里录入指纹或面容，再开启应用锁。', true);
      return;
    }
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      await setLockEnabled(ctx, on);
      this.lockOn = on;
      this.say(on ? '应用锁已开启，每次回到简忆都要验证。' : '应用锁已关闭。', false);
    } catch (err) {
      this.lockOn = !on;
      this.say('设置失败，请重试。', true);
    }
  }

  /** 每晚回顾提醒：权限被拒或代理提醒能力没开通时给出文字引导 */
  private async setReview(on: boolean): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      if (on) {
        const ok: boolean = await enableReview(ctx);
        this.reviewOn = ok;
        this.say(ok ? '' : '没能开启：请允许通知，并确认已开通代理提醒能力', !ok);
      } else {
        await disableReview(ctx);
        this.reviewOn = false;
        this.say('', false);
      }
    } catch (err) {
      this.reviewOn = !on;
      this.say('提醒设置没能保存，稍后再试', true);
    }
  }

  /** 全量数据备份（JSON） */
  private async exportBackup(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const result: ExportResult = await exportAllData(ctx);
      this.say(result.message, !result.ok);
    } catch (err) {
      this.say('导出失败，请重试。', true);
    }
  }

  build() {
    Scroll() {
      Column() {
        Row() {
          Text('‹ 返回')
            .fontSize(12.5)
            .fontColor(C.ink2)
            .onClick(() => closeSettings())
          Blank()
          Text('设置')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(C.ink)
          Blank()
        }
        .width('100%')
        .padding({ top: 14, bottom: 22 })

        Text('隐私')
          .fontSize(10.5)
          .fontColor(C.ink3)
          .letterSpacing(2)
          .alignSelf(ItemAlign.Start)
          .margin({ bottom: 8 })

        Row() {
          Column() {
            Text('应用锁（指纹 / 面容）')
              .fontSize(12)
              .fontColor(C.ink2)
            Text(this.biometricReady ? '回到简忆时需要验证身份' : '请先在系统设置里录入指纹或面容')
              .fontSize(10.5)
              .fontColor(C.ink3)
              .margin({ top: 5 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.lockOn })
            .selectedColor(C.cinnabar)
            .width(40)
            .height(22)
            .onChange((on: boolean) => {
              this.toggleLock(on).catch(() => this.say('设置失败，请重试。', true));
            })
        }
        .width('100%')
        .padding(14)
        .borderRadius(14)
        .backgroundColor(C.paper2)
        .border({ width: 1, color: C.ruleSoft })
        .alignItems(VerticalAlign.Center)

        Text('数据')
          .fontSize(10.5)
          .fontColor(C.ink3)
          .letterSpacing(2)
          .alignSelf(ItemAlign.Start)
          .margin({ top: 24, bottom: 8 })

        Row() {
          Column() {
            Text('导出全部数据备份')
              .fontSize(12)
              .fontColor(C.ink2)
            Text('把所有记录打包成一个 JSON 文件')
              .fontSize(10.5)
              .fontColor(C.ink3)
              .margin({ top: 5 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Text('›')
            .fontSize(18)
            .fontColor(C.ink3)
        }
        .width('100%')
        .padding(14)
        .borderRadius(14)
        .backgroundColor(C.paper2)
        .border({ width: 1, color: C.ruleSoft })
        .alignItems(VerticalAlign.Center)
        .onClick(() => this.exportBackup())

        Text('提醒')
          .fontSize(10.5)
          .fontColor(C.ink3)
          .letterSpacing(2)
          .alignSelf(ItemAlign.Start)
          .margin({ top: 24, bottom: 8 })

        Row() {
          Column() {
            Text('每晚回顾提醒')
              .fontSize(12)
              .fontColor(C.ink2)
            Text(`每天 ${REVIEW_HOUR}:${REVIEW_MINUTE} 提醒你记一句、收个尾`)
              .fontSize(10.5)
              .fontColor(C.ink3)
              .margin({ top: 5 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.reviewOn })
            .selectedColor(C.cinnabar)
            .width(40)
            .height(22)
            .onChange((on: boolean) => {
              this.setReview(on).catch(() => this.say('提醒设置没能保存，稍后再试', true));
            })
        }
        .width('100%')
        .padding(14)
        .borderRadius(14)
        .backgroundColor(C.paper2)
        .border({ width: 1, color: C.ruleSoft })
        .alignItems(VerticalAlign.Center)

        if (this.hint.length > 0) {
          Text(this.hint)
            .fontSize(10.5)
            .fontColor(this.hintError ? C.cinnabar : C.ink3)
            .margin({ top: 14 })
            .alignSelf(ItemAlign.Start)
        }

        Text('简忆 · 数据都留在这台设备上')
          .fontSize(10.5)
          .fontColor(C.ink3)
          .margin({ top: 40 })
          .alignSelf(ItemAlign.Start)
      }
      .width('100%')
      .padding({ left: S.pad, right: S.pad, bottom: S.contentBottom })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
  }
}
