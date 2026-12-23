/**
 * 简忆 · 锁屏页（独立 @Entry，走系统页面栈）
 *
 * 两条解锁路径：
 * - 系统原生人脸 / 指纹（AppLock.authenticate）；
 * - 6 位数字密码（AppLock.verifyPin），生物识别失败时的退路。
 * 忘记密码可在系统生物识别验证后重设，避免两条路同时断掉。
 *
 * 系统返回键 / 侧滑返回被 onBackPress 吞掉，认证成功前退不到主界面；
 * 密码输入态下返回键只退回生物识别入口，不解锁。
 *
 * 纸墨风格，色值从 Theme 取（项目规则 5）。
 */

import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  authenticate, unlock, hasPin, setPin, verifyPin, pinLockSeconds
} from '../common/AppLock';
import { onLockGone, onLockShown } from '../common/Bus';
import { C, S, SERIF } from '../common/Theme';

@Entry
@Component
struct LockPage {
  @State hint: string = '轻触下方按钮，用指纹或面容解锁简忆';
  @State busy: boolean = false;
  @State pinReady: boolean = false;
  @State pinMode: boolean = false;
  @State pinReset: boolean = false;
  @State pinValue: string = '';
  @State pinConfirm: string = '';

  aboutToAppear(): void {
    onLockShown();
    const ctx: common.Context = getContext(this) as common.Context;
    hasPin(ctx).then((ok: boolean) => {
      this.pinReady = ok;
    }).catch(() => {
      // 读不到就只留生物识别入口，不阻断
    });
    pinLockSeconds(ctx).then((s: number) => {
      if (s > 0) {
        this.hint = `密码输错太多，${s} 秒后再试`;
      }
    }).catch(() => {
      // 同上
    });
  }

  aboutToDisappear(): void {
    onLockGone();
  }

  /** 吞掉系统返回键：锁屏状态下不能靠返回绕过去 */
  onBackPress(): boolean {
    if (this.pinMode) {
      this.pinMode = false;
      this.pinReset = false;
      this.pinValue = '';
      this.pinConfirm = '';
      this.hint = '轻触下方按钮，用指纹或面容解锁简忆';
    }
    return true;
  }

  /** 两条路径共用的成功出口：先清锁标记，再 pop 锁屏页 */
  private succeeded(): void {
    hilog.info(0x0000, 'JianYiAuth', 'unlock success, pop lock page');
    unlock();
    this.getUIContext().getRouter().back();
  }

  /** 系统原生人脸 / 指纹 */
  private doUnlock(): void {
    if (this.busy) {
      return;
    }
    this.busy = true;
    const ctx: common.Context = getContext(this) as common.Context;
    authenticate(
      ctx,
      () => {
        this.busy = false;
        this.succeeded();
      },
      (code: number) => {
        this.busy = false;
        if (code === 12500003) {
          this.hint = '已取消解锁，再试一次';
        } else if (code === 12500009) {
          this.hint = '验证次数过多已锁定，请稍后再试';
        } else if (code === 12500010) {
          this.hint = '还没有录入指纹或面容，可以用密码解锁';
        } else {
          this.hint = '没能识别，请用指纹或面容再试一次';
        }
      }
    );
  }

  /** 键盘输入时过滤非数字，最多 6 位 */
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

  /** 密码解锁 */
  private async doPin(): Promise<void> {
    if (this.busy || !this.pinReady || this.pinReset) {
      return;
    }
    if (this.pinValue.length !== 6) {
      this.hint = '请输入 6 位数字';
      return;
    }
    this.busy = true;
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      const secs: number = await pinLockSeconds(ctx);
      if (secs > 0) {
        this.hint = `密码输错太多，${secs} 秒后再试`;
        return;
      }
      const ok: boolean = await verifyPin(ctx, this.pinValue);
      this.pinValue = '';
      if (ok) {
        this.succeeded();
        return;
      }
      const left: number = await pinLockSeconds(ctx);
      this.hint = left > 0 ? `密码输错太多，${left} 秒后再试` : '密码不对，再试一次';
    } catch (err) {
      this.hint = '验证失败，请重试';
    } finally {
      this.busy = false;
    }
  }

  /** 忘记密码：先用系统生物识别证明是机主，再重设 PIN */
  private startReset(): void {
    if (this.busy) {
      return;
    }
    this.busy = true;
    const ctx: common.Context = getContext(this) as common.Context;
    authenticate(
      ctx,
      () => {
        this.busy = false;
        this.pinReset = true;
        this.pinMode = true;
        this.pinValue = '';
        this.pinConfirm = '';
        this.hint = '验证通过，请设置新的 6 位密码';
      },
      () => {
        this.busy = false;
        this.hint = '指纹 / 面容也没能验证，暂时无法重置密码';
      }
    );
  }

  /** 保存重设的 PIN，并直接解锁 */
  private async doResetPin(): Promise<void> {
    if (this.busy) {
      return;
    }
    if (this.pinValue.length !== 6) {
      this.hint = '请输入 6 位数字';
      return;
    }
    if (this.pinValue !== this.pinConfirm) {
      this.hint = '两次输入不一致';
      return;
    }
    this.busy = true;
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      await setPin(ctx, this.pinValue);
      this.pinValue = '';
      this.pinConfirm = '';
      this.succeeded();
    } catch (err) {
      this.hint = '保存失败，请重试';
      this.busy = false;
    }
  }

  private leavePinMode(): void {
    this.pinMode = false;
    this.pinReset = false;
    this.pinValue = '';
    this.pinConfirm = '';
    this.hint = '轻触下方按钮，用指纹或面容解锁简忆';
  }

  build() {
    Column() {
      Column() {
        Text('简')
          .fontSize(46)
          .fontFamily(SERIF)
          .fontColor(C.paper)
          .width(72)
          .height(72)
          .textAlign(TextAlign.Center)
          .backgroundColor(C.ink)
          .borderRadius(S.cardRadius)
          .margin({ bottom: 34 })

        Text('简忆已上锁')
          .fontSize(22)
          .fontFamily(SERIF)
          .fontColor(C.ink)
          .margin({ bottom: 10 })

        Text('你的记录只属于你。')
          .fontSize(13)
          .fontColor(C.ink3)
          .margin({ bottom: this.pinMode ? 32 : 54 })

        Text(this.hint)
          .fontSize(12)
          .fontColor(C.ink2)
          .textAlign(TextAlign.Center)
          .margin({ bottom: 22 })
          .padding({ left: 32, right: 32 })

        if (!this.pinMode) {
          Button('指纹 / 面容解锁')
            .fontSize(15)
            .fontColor(C.paper)
            .backgroundColor(C.ink)
            .borderRadius(S.pill)
            .width(220)
            .height(46)
            .enabled(!this.busy)
            .onClick(() => this.doUnlock())

          if (this.pinReady) {
            Text('用密码解锁')
              .fontSize(13)
              .fontColor(C.ink2)
              .height(44)
              .padding({ left: 20, right: 20 })
              .margin({ top: 10 })
              .onClick(() => {
                this.pinMode = true;
                this.pinReset = false;
                this.pinValue = '';
                this.hint = '请输入 6 位解锁密码';
              })

            Text('忘记密码？')
              .fontSize(11)
              .fontColor(C.ink3)
              .height(44)
              .padding({ left: 20, right: 20 })
              .onClick(() => this.startReset())
          } else {
            Text('还没有设置解锁密码，可在「设置」里添加')
              .fontSize(11)
              .fontColor(C.ink3)
              .textAlign(TextAlign.Center)
              .margin({ top: 18 })
              .padding({ left: 32, right: 32 })
          }
        } else {
          TextInput({ placeholder: this.pinReset ? '新的 6 位数字' : '6 位数字密码', text: this.pinValue })
            .fontSize(15)
            .fontColor(C.ink)
            .placeholderColor(C.ink3)
            .backgroundColor(C.paper2)
            .border({ width: 1, color: C.rule })
            .borderRadius(S.smallRadius)
            .width(220)
            .height(46)
            .textAlign(TextAlign.Center)
            .onChange((v: string) => {
              this.pinValue = this.digitsOnly(v);
            })

          if (this.pinReset) {
            TextInput({ placeholder: '再输入一次', text: this.pinConfirm })
              .fontSize(15)
              .fontColor(C.ink)
              .placeholderColor(C.ink3)
              .backgroundColor(C.paper2)
              .border({ width: 1, color: C.rule })
              .borderRadius(S.smallRadius)
              .width(220)
              .height(46)
              .textAlign(TextAlign.Center)
              .margin({ top: 12 })
              .onChange((v: string) => {
                this.pinConfirm = this.digitsOnly(v);
              })
          }

          Row() {
            Button('返回')
              .fontSize(13)
              .fontColor(C.ink2)
              .backgroundColor(C.paper2)
              .borderRadius(S.pill)
              .layoutWeight(1)
              .height(42)
              .margin({ right: 8 })
              .onClick(() => this.leavePinMode())
            Button(this.pinReset ? '保存并解锁' : '解锁')
              .fontSize(13)
              .fontColor(C.paper)
              .backgroundColor(C.ink)
              .borderRadius(S.pill)
              .layoutWeight(1)
              .height(42)
              .enabled(!this.busy)
              .onClick(() => {
                if (this.pinReset) {
                  this.doResetPin();
                } else {
                  this.doPin();
                }
              })
          }
          .width(220)
          .margin({ top: 22 })
        }
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(C.paper)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }
}
