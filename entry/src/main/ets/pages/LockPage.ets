/**
 * 简忆 · 锁屏页（独立 @Entry，走系统页面栈）
 *
 * 解锁方式：系统原生指纹 / 面容为主，6 位数字密码为辅。
 * - 进入锁屏页时若设备支持生物识别，自动拉起系统认证面板，不用手动点；
 * - 密码输入框默认收起，需要点「使用密码解锁」才展开；
 * - 生物识别多次未成功 / 不支持 / 不可用时，自动露出密码输入；
 * - 识别失败或取消后，可重试生物识别，也可随时改用密码。
 *
 * 没有「忘记密码」重置入口：本地无账号体系，无法安全地证明是机主，密码只能记牢。
 * 系统返回键 / 侧滑返回被 onBackPress 吞掉，校验成功前退不到主界面。
 * 纸墨风格，色值从 Theme 取（项目规则 5）。
 */

import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  authenticate, unlock, hasBiometric, hasPin, verifyPin, pinLockSeconds
} from '../common/AppLock';
import { onLockGone, onLockShown } from '../common/Bus';
import { C, S, SERIF } from '../common/Theme';

/** 生物识别连续未成功的次数阈值，达到后自动露出密码输入 */
const BIO_FAILS_TO_PIN: number = 2;

@Entry
@Component
struct LockPage {
  @State hint: string = '请验证指纹或面容';
  @State busy: boolean = false;
  @State pinReady: boolean = true;
  @State bioReady: boolean = false;
  /** false = 生物识别主界面；true = 密码输入界面 */
  @State pinMode: boolean = false;
  @State bioFails: number = 0;
  @State pinValue: string = '';
  /** 横屏等矮屏：收紧纵向留白，保证标题、按钮与「忘记密码」一屏放得下 */
  @State shortScreen: boolean = false;
  private autoTimer: number = -1;
  private leaving: boolean = false;

  aboutToAppear(): void {
    onLockShown();
    this.bioReady = hasBiometric();
    const ctx: common.Context = getContext(this) as common.Context;
    hasPin(ctx).then((ok: boolean) => {
      this.pinReady = ok;
      if (!ok && this.pinMode) {
        this.hint = '还没有设置解锁密码，请到「设置」里重新开启应用锁';
      }
    }).catch(() => {
      // 读不到就保持默认，允许尝试输入
    });
    pinLockSeconds(ctx).then((s: number) => {
      if (s > 0) {
        this.pinMode = true;
        this.hint = `密码输错太多，${s} 秒后再试`;
      }
    }).catch(() => {
      // 同上
    });

    if (this.bioReady) {
      // 进页面即自动拉起系统认证面板；稍等一下让页面转场完成，面板浮在锁屏页之上
      this.hint = '请验证指纹或面容';
      this.autoTimer = setTimeout(() => {
        this.autoTimer = -1;
        if (!this.leaving && !this.pinMode) {
          this.doBio();
        }
      }, 350);
    } else {
      // 设备不支持 / 未录入生物识别，直接露出密码输入
      this.pinMode = true;
      this.hint = '请输入 6 位解锁密码';
    }
  }

  aboutToDisappear(): void {
    this.leaving = true;
    if (this.autoTimer !== -1) {
      clearTimeout(this.autoTimer);
      this.autoTimer = -1;
    }
    onLockGone();
  }

  /** 吞掉系统返回键：锁屏状态下不能靠返回绕过去 */
  onBackPress(): boolean {
    return true;
  }

  /** 校验成功：先清锁标记，再 pop 锁屏页 */
  private succeeded(): void {
    hilog.info(0x0000, 'JianYiAuth', 'unlock success, pop lock page');
    unlock();
    this.getUIContext().getRouter().back();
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

  /** 系统原生指纹 / 面容解锁（主入口，进页面自动拉起） */
  private doBio(): void {
    if (this.busy || !this.bioReady) {
      return;
    }
    this.busy = true;
    this.hint = '请验证指纹或面容';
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
          // 用户主动取消面板：留在生物识别界面，可重试或改用密码
          this.hint = '已取消验证，可重新验证或改用密码';
          return;
        }
        if (code === 12500009 || code === 12500010 || code === 401) {
          // 被系统锁定 / 未录入 / 参数不可用：直接转密码输入
          this.pinMode = true;
          this.hint = code === 12500010
            ? '还没有录入指纹或面容，请用密码解锁'
            : '暂时无法使用指纹或面容，请用密码解锁';
          return;
        }
        this.bioFails += 1;
        if (this.bioFails >= BIO_FAILS_TO_PIN) {
          this.pinMode = true;
          this.hint = '多次未能识别，请用密码解锁';
        } else {
          this.hint = '没能识别，请再试一次，或改用密码';
        }
      }
    );
  }

  /** 用户主动要求输入密码 */
  private switchToPin(): void {
    this.pinMode = true;
    this.hint = '请输入 6 位解锁密码';
  }

  /** 从密码界面切回生物识别，并立即重新拉起认证 */
  private switchToBio(): void {
    this.bioFails = 0;
    this.pinMode = false;
    this.hint = '请验证指纹或面容';
    this.doBio();
  }

  /** 密码解锁 */
  private async doPin(): Promise<void> {
    if (this.busy || !this.pinReady) {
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

  build() {
    Column() {
      Column() {
        Text('简')
          .fontSize(this.shortScreen ? 32 : 46)
          .fontFamily(SERIF)
          .fontColor(C.paper)
          .width(this.shortScreen ? 52 : 72)
          .height(this.shortScreen ? 52 : 72)
          .textAlign(TextAlign.Center)
          .backgroundColor(C.ink)
          .borderRadius(S.cardRadius)
          .margin({ bottom: this.shortScreen ? 12 : 34 })

        Text('简忆已上锁')
          .fontSize(22)
          .fontFamily(SERIF)
          .fontColor(C.ink)
          .margin({ bottom: this.shortScreen ? 6 : 10 })

        Text('你的记录只属于你。')
          .fontSize(13)
          .fontColor(C.ink3)
          .margin({ bottom: this.shortScreen ? 12 : 32 })

        Text(this.hint)
          .fontSize(12)
          .fontColor(C.ink2)
          .textAlign(TextAlign.Center)
          .margin({ bottom: this.shortScreen ? 10 : 22 })
          .padding({ left: 32, right: 32 })

        if (this.pinMode) {
          // 密码为辅：生物识别失败多 / 不支持 / 用户主动切换时才露出
          TextInput({ placeholder: '6 位数字密码', text: this.pinValue })
            .type(InputType.NUMBER_PASSWORD)
            .enableAutoFill(false)
            .maxLength(6)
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
            .onSubmit(() => {
              this.doPin();
            })

          Button('解锁')
            .fontSize(13)
            .fontColor(C.paper)
            .backgroundColor(C.ink)
            .borderRadius(S.pill)
            .width(220)
            .height(42)
            .margin({ top: this.shortScreen ? 12 : 22 })
            .enabled(!this.busy && this.pinReady)
            .onClick(() => {
              this.doPin();
            })

          if (this.bioReady) {
            Button('改用指纹 / 面容解锁')
              .fontSize(13)
              .fontColor(C.ink2)
              .backgroundColor(C.paper2)
              .border({ width: 1, color: C.rule })
              .borderRadius(S.pill)
              .width(220)
              .height(42)
              .margin({ top: this.shortScreen ? 8 : 12 })
              .enabled(!this.busy)
              .onClick(() => {
                this.switchToBio();
              })
          }
        } else {
          // 生物识别为主：自动拉起失败 / 取消后，在这里点一下重试
          Button(this.bioFails > 0 ? '再试一次指纹 / 面容' : '验证指纹 / 面容')
            .fontSize(13)
            .fontColor(C.paper)
            .backgroundColor(C.ink)
            .borderRadius(S.pill)
            .width(220)
            .height(42)
            .enabled(!this.busy)
            .onClick(() => {
              this.doBio();
            })

          Button('使用密码解锁')
            .fontSize(13)
            .fontColor(C.ink2)
            .backgroundColor(C.paper2)
            .border({ width: 1, color: C.rule })
            .borderRadius(S.pill)
            .width(220)
            .height(42)
            .margin({ top: this.shortScreen ? 8 : 12 })
            .enabled(!this.busy)
            .onClick(() => {
              this.switchToPin();
            })
        }

        Text('忘记密码？只能卸载重装，本机数据会清空；如之前导出过备份，重装后可恢复。')
          .fontSize(10.5)
          .fontColor(C.ink3)
          .textAlign(TextAlign.Center)
          .margin({ top: this.shortScreen ? 8 : 18 })
          .padding({ left: 36, right: 36 })
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(C.paper)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .padding({ top: this.shortScreen ? 8 : 0, bottom: this.shortScreen ? 8 : 0 })
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      const h: number = Number(newArea.height);
      if (h > 0) {
        this.shortScreen = h < 600;
      }
    })
  }
}
