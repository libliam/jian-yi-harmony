/**
 * 简忆 · 设置页内容
 *
 * 提醒 / 显示 / 隐私 / 数据四类设置集中在这里。底层能力分别来自
 * common/AppLock、common/DataExport、common/Reminder，本层只做状态与交互。
 */

import { common } from '@kit.AbilityKit';
import { C, S, SERIF } from '../common/Theme';
import { closeSettings } from '../common/Bus';
import {
  isLockEnabled, setLockEnabled, hasPin, setPin, hasBiometric
} from '../common/AppLock';
import { exportAllData, exportAnalysisData, exportReadingMarkdown, ExportResult } from '../common/DataExport';
import { readBackupStatus, BackupStatus } from '../common/BackupReminder';
import {
  pickBackupText, parseBackup, summarizeBackup, restoreBackup,
  BackupData, PickResult, BackupParse, RestoreResult, RESTORE_MERGE, RESTORE_OVERWRITE
} from '../common/DataImport';
import {
  isReviewEnabled, enableReview, disableReview, getReviewTime, setReviewTime, ReviewTime
} from '../common/Reminder';
import { isLandscapeEnabled, setLandscapeEnabled, applyOrientation } from '../common/ScreenOrient';
import {
  readAutoBackupState, bindBackupFile, disableAutoBackup, enableAutoBackup,
  runAutoBackup, restoreFromAutoBackupZip, AutoBackupState, AutoBackupResult
} from '../common/AutoBackup';

@Component
export struct SettingsView {
  @State lockOn: boolean = false;
  @State pinReady: boolean = false;
  @State bioReady: boolean = false;
  @State reviewOn: boolean = false;
  @State reviewHour: number = 20;
  @State reviewMinute: number = 30;
  /** 横屏显示开关：默认允许，关闭后锁定竖屏（见 common/ScreenOrient.ets） */
  @State landscapeOn: boolean = true;
  @State backupText: string = '';
  @State backupStale: boolean = false;
  @State autoBackupOn: boolean = false;
  @State autoBackupText: string = '';
  @State hint: string = '';
  @State hintError: boolean = false;
  // PIN 设置弹层：开启应用锁时必须先设密码，已开启时可修改
  @State pinSheet: boolean = false;
  @State pinChanging: boolean = false;
  @State pinFirst: string = '';
  @State pinSecond: string = '';
  @State pinError: string = '';
  // 每晚回顾时刻选择弹层
  @State timeSheet: boolean = false;
  @State pickHour: number = 20;
  @State pickMinute: number = 30;

  async aboutToAppear(): Promise<void> {
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      this.lockOn = await isLockEnabled(ctx);
      this.pinReady = await hasPin(ctx);
      this.bioReady = hasBiometric();
      this.reviewOn = await isReviewEnabled(ctx);
      const t: ReviewTime = await getReviewTime(ctx);
      this.reviewHour = t.hour;
      this.reviewMinute = t.minute;
      this.landscapeOn = await isLandscapeEnabled(ctx);
      await this.refreshBackupStatus(ctx);
      await this.refreshAutoBackupState(ctx);
    } catch (err) {
      // 读设置失败就保持默认关闭，不阻断页面
    }
  }

  private async refreshBackupStatus(ctx: common.Context): Promise<void> {
    const status: BackupStatus = await readBackupStatus(ctx);
    this.backupText = status.text;
    this.backupStale = status.stale;
  }

  private async refreshAutoBackupState(ctx: common.Context): Promise<void> {
    const state: AutoBackupState = await readAutoBackupState(ctx);
    this.autoBackupOn = state.enabled;
    this.autoBackupText = state.text;
  }

  private say(text: string, error: boolean): void {
    this.hint = text;
    this.hintError = error;
  }

  /** 应用锁：开启时先设 6 位密码，关闭时直接关 */
  private async toggleLock(on: boolean): Promise<void> {
    if (on) {
      this.pinChanging = false;
      this.pinFirst = '';
      this.pinSecond = '';
      this.pinError = '';
      this.lockOn = true; // 让开关视觉跟随，取消时再弹回 false
      this.pinSheet = true;
      return; // 等 submitPin 成功再落开关，避免开了锁却没密码
    }
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      await setLockEnabled(ctx, false);
      this.lockOn = false;
      this.say('应用锁已关闭。', false);
    } catch (err) {
      this.lockOn = true;
      this.say('设置失败，请重试。', true);
    }
  }

  /** 打开「修改解锁密码」弹层 */
  private openPinChange(): void {
    this.pinChanging = true;
    this.pinFirst = '';
    this.pinSecond = '';
    this.pinError = '';
    this.pinSheet = true;
  }

  private isSixDigits(s: string): boolean {
    if (s.length !== 6) {
      return false;
    }
    for (let i: number = 0; i < s.length; i++) {
      const code: number = s.charCodeAt(i);
      if (code < 48 || code > 57) {
        return false;
      }
    }
    return true;
  }

  private lockSubtitle(): string {
    const bio: string = this.bioReady ? '，也可用指纹 / 面容解锁' : '';
    if (this.lockOn) {
      return '回到简忆时需要输入 6 位密码' + bio;
    }
    return '打开简忆时需要输入 6 位密码' + bio;
  }

  /** 校验并保存 PIN；新设时顺带开启应用锁 */
  private async submitPin(): Promise<void> {
    if (!this.isSixDigits(this.pinFirst)) {
      this.pinError = '请输入 6 位数字';
      return;
    }
    if (this.pinFirst !== this.pinSecond) {
      this.pinError = '两次输入不一致';
      return;
    }
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      await setPin(ctx, this.pinFirst);
      this.pinReady = true;
      // 新设 PIN 时必须真正把锁开关写进 Preferences。
      // 不能用 !this.lockOn 判断：toggleLock 里为了开关视觉跟随已经把它置 true 了。
      if (!this.pinChanging) {
        await setLockEnabled(ctx, true);
        this.lockOn = true;
      }
      this.pinSheet = false;
      this.say(this.pinChanging ? '解锁密码已更新。' : '应用锁已开启。', false);
    } catch (err) {
      this.pinError = '保存失败，请重试';
    }
  }

  /** 每晚回顾提醒：权限被拒或代理提醒能力没开通时给出文字引导 */
  private async setReview(on: boolean): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      if (on) {
        const ok: boolean = await enableReview(ctx);
        this.reviewOn = ok;
        this.say(ok ? '' : '没能开启：若未弹出通知授权，请到系统设置允许通知；若已允许，则需先在 AGC 开通代理提醒能力并用新 Profile 重新签名', !ok);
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

  private pad2(n: number): string {
    return n < 10 ? `0${n}` : `${n}`;
  }

  /** 横屏开关：写偏好并立即把方向应用到窗口；关闭后立刻转回竖屏并锁住 */
  private async setLandscape(on: boolean): Promise<void> {
    this.landscapeOn = on;
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      await setLandscapeEnabled(ctx, on);
      await applyOrientation(ctx, on);
      this.say('', false);
      // 提示走 Toast：hint 在页面底部，刚拨完开关时不一定在屏内
      this.getUIContext().getPromptAction().showToast({
        message: on ? '已允许横屏：横过手机即可转横屏' : '已关闭横屏：固定竖屏',
        duration: 1800
      });
    } catch (err) {
      this.landscapeOn = !on;
      this.say('横屏设置没能保存，请重试', true);
    }
  }

  /** 打开每晚回顾时刻选择 */
  private openReviewTime(): void {
    this.pickHour = this.reviewHour;
    this.pickMinute = this.reviewMinute;
    this.timeSheet = true;
  }

  /** 保存自定义时刻；已开启时会自动取消旧提醒并按新时刻重发 */
  private async saveReviewTime(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const ok: boolean = await setReviewTime(ctx, this.pickHour, this.pickMinute);
      this.timeSheet = false;
      if (!ok) {
        this.reviewOn = false;
        this.say('没能重新安排提醒，请检查通知权限后重试', true);
        return;
      }
      this.reviewHour = this.pickHour;
      this.reviewMinute = this.pickMinute;
      this.reviewOn = await isReviewEnabled(ctx);
      this.say(`已设为每天 ${this.reviewHour}:${this.pad2(this.reviewMinute)} 提醒。`, false);
    } catch (err) {
      this.timeSheet = false;
      this.say('提醒时刻没能保存，请重试', true);
    }
  }

  /** 自动本地备份开关：开启首次要选文件并持久化授权；关闭只停后续写入 */
  private async toggleAutoBackup(on: boolean): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    try {
      if (on) {
        const res: AutoBackupResult = await enableAutoBackup(ctx);
        this.say(res.message, !res.ok);
      } else {
        await disableAutoBackup(ctx);
        this.say('自动备份已关闭。', false);
      }
    } catch (err) {
      this.say('自动备份设置没能保存，请重试。', true);
    }
    await this.refreshAutoBackupState(ctx);
  }

  /** 立即备份一次（沿用已授权文件；授权失效时引导重新选择） */
  private async runAutoBackupNow(): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    try {
      const res: AutoBackupResult = await runAutoBackup(ctx, true);
      this.say(res.message, !res.ok);
    } catch (err) {
      this.say('自动备份失败，请重试。', true);
    }
    await this.refreshAutoBackupState(ctx);
  }

  /** 重新选择备份文件并持久化授权 */
  private async rebindAutoBackup(): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    try {
      const res: AutoBackupResult = await bindBackupFile(ctx);
      this.say(res.message, !res.ok);
    } catch (err) {
      this.say('没能设置备份文件，请重试。', true);
    }
    await this.refreshAutoBackupState(ctx);
  }

  /** 卸载重装后，从自动备份 zip 恢复全部记录与电子书正文 */
  private async importAutoBackupZip(): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    try {
      const res: AutoBackupResult = await restoreFromAutoBackupZip(ctx);
      this.say(res.message, !res.ok);
    } catch (err) {
      this.say('恢复失败，请重试。', true);
    }
    await this.refreshAutoBackupState(ctx);
  }

  /** 全量数据备份（JSON） */
  private async exportBackup(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const result: ExportResult = await exportAllData(ctx);
      this.say(result.message, !result.ok);
      if (result.ok) {
        await this.refreshBackupStatus(ctx);
      }
    } catch (err) {
      this.say('导出失败，请重试。', true);
    }
  }

  /** 分析用导出：每张表一个 CSV + 一份 Markdown 总览 */
  private async exportAnalysis(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const result: ExportResult = await exportAnalysisData(ctx);
      this.say(result.message, !result.ok);
    } catch (err) {
      this.say('导出失败，请重试。', true);
    }
  }

  /** Markdown 阅读库：语录按分类、摘录按书分文件，可直接放进 Obsidian 等笔记库 */
  private async exportReadingVault(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const result: ExportResult = await exportReadingMarkdown(ctx);
      this.say(result.message, !result.ok);
    } catch (err) {
      this.say('导出失败，请重试。', true);
    }
  }

  /** 从备份恢复：选文件 → 校验 → 让用户选合并 / 覆盖 */
  private async importBackup(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const picked: PickResult = await pickBackupText(ctx);
      if (picked.cancelled) {
        return;
      }
      if (!picked.ok) {
        this.say(picked.message, true);
        return;
      }
      const parsed: BackupParse = parseBackup(picked.text);
      if (!parsed.ok || parsed.data === null) {
        this.say(parsed.message, true);
        return;
      }
      const data: BackupData = parsed.data;
      const summary: string = summarizeBackup(data);
      let index: number = -1;
      try {
        const choice = await this.getUIContext().getPromptAction().showDialog({
          title: '从备份恢复',
          message: `${summary}\n\n合并：保留现有数据，只补库里没有的记录。\n覆盖：清空当前全部数据后按备份完整还原。`,
          buttons: [
            { text: '取消', color: C.ink3 },
            { text: '合并', color: C.ink },
            { text: '覆盖', color: C.cinnabar }
          ]
        });
        index = choice.index;
      } catch (e) {
        return;
      }
      if (index === 1) {
        await this.runRestore(ctx, data, RESTORE_MERGE);
      } else if (index === 2) {
        this.confirmOverwrite(ctx, data);
      }
    } catch (err) {
      this.say('恢复失败，请重试。', true);
    }
  }

  /** 覆盖是不可撤销操作，再确认一次 */
  private confirmOverwrite(ctx: common.UIAbilityContext, data: BackupData): void {
    this.getUIContext().showAlertDialog({
      title: '覆盖当前全部数据？',
      message: '当前设备上的所有记录会被清空，然后按这份备份完整还原，无法撤销。',
      autoCancel: true,
      alignment: DialogAlignment.Bottom,
      primaryButton: { value: '再想想', action: () => {} },
      secondaryButton: {
        value: '清空并恢复',
        fontColor: C.cinnabar,
        action: () => {
          this.runRestore(ctx, data, RESTORE_OVERWRITE).catch(() => {});
        }
      }
    });
  }

  private async runRestore(ctx: common.UIAbilityContext, data: BackupData, mode: string): Promise<void> {
    this.say('正在恢复…', false);
    try {
      const result: RestoreResult = await restoreBackup(ctx, data, mode);
      if (!result.ok) {
        this.say(result.message, true);
        return;
      }
      const skipped: string = result.skipped > 0 ? `，跳过 ${result.skipped} 条（已存在或无效）` : '';
      this.say(`恢复完成：写入 ${result.inserted} 条${skipped}。`, false);
    } catch (err) {
      this.say('恢复失败，请重试。', true);
    }
  }

  private digitsOnly(s: string): string {
    let out: string = '';
    for (let i: number = 0; i < s.length && out.length < 6; i++) {
      const code: number = s.charCodeAt(i);
      if (code >= 48 && code <= 57) {
        out += s.charAt(i);
      }
    }
    return out;
  }

  /** PIN 设置 / 修改弹层：浮在设置页之上，取消时把开启开关弹回 */
  @Builder
  PinSheet() {
    Column() {
      Column() {
        Text(this.pinChanging ? '修改解锁密码' : '设置解锁密码')
          .fontSize(16)
          .fontFamily(SERIF)
          .fontColor(C.ink)
          .margin({ bottom: 8 })
        Text('回到简忆时需要输入这 6 位数字解锁，请记牢。忘记后无法找回，只能卸载重装（会清空本机数据），建议先导出备份。')
          .fontSize(11)
          .fontColor(C.ink3)
          .textAlign(TextAlign.Center)
          .margin({ bottom: 20 })

        TextInput({ placeholder: '6 位数字', text: this.pinFirst })
          .type(InputType.NUMBER_PASSWORD)
          .enableAutoFill(false)
          .maxLength(6)
          .fontSize(14)
          .fontColor(C.ink)
          .placeholderColor(C.ink3)
          .backgroundColor(C.paper)
          .border({ width: 1, color: C.rule })
          .borderRadius(S.smallRadius)
          .width('100%')
          .height(44)
          .onChange((v: string) => {
            this.pinFirst = this.digitsOnly(v);
            this.pinError = '';
          })

        TextInput({ placeholder: '再输入一次', text: this.pinSecond })
          .type(InputType.NUMBER_PASSWORD)
          .enableAutoFill(false)
          .maxLength(6)
          .fontSize(14)
          .fontColor(C.ink)
          .placeholderColor(C.ink3)
          .backgroundColor(C.paper)
          .border({ width: 1, color: C.rule })
          .borderRadius(S.smallRadius)
          .width('100%')
          .height(44)
          .margin({ top: 12 })
          .onChange((v: string) => {
            this.pinSecond = this.digitsOnly(v);
            this.pinError = '';
          })

        if (this.pinError.length > 0) {
          Text(this.pinError)
            .fontSize(11)
            .fontColor(C.cinnabar)
            .margin({ top: 10 })
        }

        Row() {
          Button('取消')
            .fontSize(13)
            .fontColor(C.ink2)
            .backgroundColor(C.paper3)
            .borderRadius(S.pill)
            .layoutWeight(1)
            .height(42)
            .margin({ right: 8 })
            .onClick(() => {
              this.pinSheet = false;
              if (!this.pinChanging) {
                this.lockOn = false;
              }
            })
          Button('确定')
            .fontSize(13)
            .fontColor(C.paper)
            .backgroundColor(C.ink)
            .borderRadius(S.pill)
            .layoutWeight(1)
            .height(42)
            .onClick(() => this.submitPin())
        }
        .margin({ top: 22 })
      }
      .width('86%')
      .constraintSize({ maxWidth: S.sheetMax })
      .padding(22)
      .borderRadius(S.cardRadius)
      .backgroundColor(C.paper2)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(C.mask)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /** 每晚回顾时刻弹层：选完即保存，已开启的提醒会自动改到新时刻 */
  @Builder
  ReviewTimeSheet() {
    Column() {
      Column() {
        Text('每晚回顾时刻')
          .fontSize(16)
          .fontFamily(SERIF)
          .fontColor(C.ink)
          .margin({ bottom: 8 })
        Text('到点由系统发出提醒，即使没打开简忆也会收到。')
          .fontSize(11)
          .fontColor(C.ink3)
          .textAlign(TextAlign.Center)
          .margin({ bottom: 16 })

        TimePicker({ selected: new Date(2026, 0, 1, this.pickHour, this.pickMinute) })
          .useMilitaryTime(true)
          .width('100%')
          .height(160)
          .backgroundColor(C.paper)
          .disappearTextStyle({ color: C.ink3, font: { size: 13 } })
          .textStyle({ color: C.ink2, font: { size: 14 } })
          .selectedTextStyle({ color: C.ink, font: { size: 16, weight: FontWeight.Bold } })
          .onChange((value: TimePickerResult) => {
            this.pickHour = value.hour;
            this.pickMinute = value.minute;
          })

        Row() {
          Button('取消')
            .fontSize(13)
            .fontColor(C.ink2)
            .backgroundColor(C.paper3)
            .borderRadius(S.pill)
            .layoutWeight(1)
            .height(42)
            .margin({ right: 8 })
            .onClick(() => {
              this.timeSheet = false;
            })
          Button('保存')
            .fontSize(13)
            .fontColor(C.paper)
            .backgroundColor(C.ink)
            .borderRadius(S.pill)
            .layoutWeight(1)
            .height(42)
            .onClick(() => this.saveReviewTime())
        }
        .margin({ top: 20 })
      }
      .width('86%')
      .constraintSize({ maxWidth: S.sheetMax })
      .padding(22)
      .borderRadius(S.cardRadius)
      .backgroundColor(C.paper2)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(C.mask)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  build() {
    Stack() {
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

        Text('提醒')
          .fontSize(10.5)
          .fontColor(C.ink3)
          .letterSpacing(2)
          .alignSelf(ItemAlign.Start)
          .margin({ bottom: 8 })

        Row() {
          Column() {
            Text('每晚回顾提醒')
              .fontSize(12)
              .fontColor(C.ink2)
            Text(`每天 ${this.reviewHour}:${this.pad2(this.reviewMinute)} 提醒你记一句、收个尾`)
              .fontSize(10.5)
              .fontColor(C.ink3)
              .margin({ top: 5 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: $$this.reviewOn })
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

        Row() {
          Column() {
            Text('回顾时刻')
              .fontSize(12)
              .fontColor(C.ink2)
            Text('改时刻后，已开启的提醒会自动重新安排')
              .fontSize(10.5)
              .fontColor(C.ink3)
              .margin({ top: 5 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Text(`${this.reviewHour}:${this.pad2(this.reviewMinute)}`)
            .fontSize(13)
            .fontColor(C.ink)
          Text('›')
            .fontSize(18)
            .fontColor(C.ink3)
        }
        .width('100%')
        .padding(14)
        .margin({ top: 8 })
        .borderRadius(14)
        .backgroundColor(C.paper2)
        .border({ width: 1, color: C.ruleSoft })
        .alignItems(VerticalAlign.Center)
        .onClick(() => this.openReviewTime())

        Text('显示')
          .fontSize(10.5)
          .fontColor(C.ink3)
          .letterSpacing(2)
          .alignSelf(ItemAlign.Start)
          .margin({ top: 24, bottom: 8 })

        Row() {
          Column() {
            Text('横屏显示')
              .fontSize(12)
              .fontColor(C.ink2)
            Text('允许横过来用；关闭后固定竖屏（受系统「自动旋转」开关控制）')
              .fontSize(10.5)
              .fontColor(C.ink3)
              .margin({ top: 5 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.landscapeOn })
            .selectedColor(C.cinnabar)
            .width(40)
            .height(22)
            .onChange((on: boolean) => {
              this.setLandscape(on).catch(() => this.say('横屏设置没能保存，请重试', true));
            })
        }
        .width('100%')
        .padding(14)
        .borderRadius(14)
        .backgroundColor(C.paper2)
        .border({ width: 1, color: C.ruleSoft })
        .alignItems(VerticalAlign.Center)

        Text('隐私')
          .fontSize(10.5)
          .fontColor(C.ink3)
          .letterSpacing(2)
          .alignSelf(ItemAlign.Start)
          .margin({ top: 20, bottom: 8 })

        Row() {
          Column() {
            Text('应用锁（6 位密码）')
              .fontSize(12)
              .fontColor(C.ink2)
            Text(this.lockSubtitle())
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

        if (this.lockOn && this.pinReady) {
          Row() {
            Text('修改解锁密码')
              .fontSize(12)
              .fontColor(C.ink2)
            Blank()
            Text('›')
              .fontSize(18)
              .fontColor(C.ink3)
          }
          .width('100%')
          .padding(14)
          .margin({ top: 8 })
          .borderRadius(14)
          .backgroundColor(C.paper2)
          .border({ width: 1, color: C.ruleSoft })
          .onClick(() => this.openPinChange())
        }

        Text('数据')
          .fontSize(10.5)
          .fontColor(C.ink3)
          .letterSpacing(2)
          .alignSelf(ItemAlign.Start)
          .margin({ top: 24, bottom: 8 })

        Row() {
          Column() {
            Text('数据只存在这台设备上，卸载简忆会清除沙箱数据。建议开启下方「自动本地备份」：每 7 天把全部记录和电子书正文打包到你选的文件，卸载重装后选这份文件即可恢复。手动导出的 JSON 不含电子书正文。')
              .fontSize(10.5)
              .fontColor(C.cinnabar)
              .lineHeight(18)
            Text('想防止小孩误卸载：在「设置 → 健康使用手机 → 孩子使用」设密码可限制卸载；应用锁只防打开，不防卸载。')
              .fontSize(10.5)
              .fontColor(C.ink3)
              .lineHeight(18)
              .margin({ top: 6 })
          }
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .borderRadius(12)
        .backgroundColor(C.cinnabarSoft)
        .margin({ bottom: 8 })

        Row() {
          Column() {
            Text('自动本地备份')
              .fontSize(12)
              .fontColor(C.ink2)
            Text(this.autoBackupText.length > 0 ? this.autoBackupText : '每 7 天把全部记录与电子书正文打包到你选的文件，卸载后仍可找回')
              .fontSize(10.5)
              .fontColor(C.ink3)
              .margin({ top: 5 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.autoBackupOn })
            .selectedColor(C.cinnabar)
            .width(40)
            .height(22)
            .onChange((on: boolean) => {
              this.toggleAutoBackup(on).catch(() => this.say('自动备份设置没能保存，请重试。', true));
            })
        }
        .width('100%')
        .padding(14)
        .borderRadius(14)
        .backgroundColor(C.paper2)
        .border({ width: 1, color: C.ruleSoft })
        .alignItems(VerticalAlign.Center)

        if (this.autoBackupOn) {
          Row() {
            Text('立即备份一次')
              .fontSize(11)
              .fontColor(C.cinnabar)
              .padding({ left: 10, right: 10, top: 6, bottom: 6 })
              .onClick(() => this.runAutoBackupNow())
            Text('更换备份文件')
              .fontSize(11)
              .fontColor(C.ink2)
              .padding({ left: 10, right: 10, top: 6, bottom: 6 })
              .onClick(() => this.rebindAutoBackup())
          }
          .width('100%')
          .justifyContent(FlexAlign.End)
          .margin({ top: 6 })
        }

        Row() {
          Column() {
            Text('导出全部数据备份')
              .fontSize(12)
              .fontColor(C.ink2)
            Text(this.backupText.length > 0 ? this.backupText : '全部记录打包成一个 JSON 文件，可用于换机或恢复')
              .fontSize(10.5)
              .fontColor(this.backupStale ? C.cinnabar : C.ink3)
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

        Row() {
          Column() {
            Text('导出分析数据')
              .fontSize(12)
              .fontColor(C.ink2)
            Text('每类记录一个 CSV 表格，加一份 Markdown 总览')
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
        .margin({ top: 8 })
        .borderRadius(14)
        .backgroundColor(C.paper2)
        .border({ width: 1, color: C.ruleSoft })
        .alignItems(VerticalAlign.Center)
        .onClick(() => this.exportAnalysis())

        Row() {
          Column() {
            Text('导出 Markdown 阅读库')
              .fontSize(12)
              .fontColor(C.ink2)
            Text('语录按分类、摘录按书，生成可直接放进笔记库的 Markdown 文件')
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
        .margin({ top: 8 })
        .borderRadius(14)
        .backgroundColor(C.paper2)
        .border({ width: 1, color: C.ruleSoft })
        .alignItems(VerticalAlign.Center)
        .onClick(() => {
          this.exportReadingVault().catch(() => this.say('导出失败，请重试。', true));
        })

        Row() {
          Column() {
            Text('从备份恢复')
              .fontSize(12)
              .fontColor(C.ink2)
            Text('选一个 JSON 备份，合并补齐或覆盖还原')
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
        .margin({ top: 8 })
        .borderRadius(14)
        .backgroundColor(C.paper2)
        .border({ width: 1, color: C.ruleSoft })
        .alignItems(VerticalAlign.Center)
        .onClick(() => {
          this.importBackup().catch(() => this.say('恢复失败，请重试。', true));
        })

        Row() {
          Column() {
            Text('从自动备份包恢复')
              .fontSize(12)
              .fontColor(C.ink2)
            Text('选一份简忆-自动备份.zip，一次还原全部记录与电子书正文')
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
        .margin({ top: 8 })
        .borderRadius(14)
        .backgroundColor(C.paper2)
        .border({ width: 1, color: C.ruleSoft })
        .alignItems(VerticalAlign.Center)
        .onClick(() => {
          this.importAutoBackupZip().catch(() => this.say('恢复失败，请重试。', true));
        })

        if (this.hint.length > 0) {
          Text(this.hint)
            .fontSize(10.5)
            .fontColor(this.hintError ? C.cinnabar : C.ink3)
            .margin({ top: 14 })
            .alignSelf(ItemAlign.Start)
        }

        Text('简忆 · 本地优先，数据只留在这台设备上')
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
    // 宽屏版心：设置内容限宽居中（根 Stack 默认居中）；两个弹层仍按整屏对齐
    .constraintSize({ maxWidth: S.contentMax })
    .scrollBar(BarState.Off)

      if (this.pinSheet) {
        this.PinSheet()
      }
      if (this.timeSheet) {
        this.ReviewTimeSheet()
      }
    }
    .width('100%')
    .height('100%')
  }
}
