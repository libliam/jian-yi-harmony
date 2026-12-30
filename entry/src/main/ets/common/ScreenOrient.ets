/**
 * 简忆 · 屏幕方向（横屏开关）
 *
 * 默认允许横屏：窗口跟随系统传感器旋转（AUTO_ROTATION_RESTRICTED，受控制中心「自动旋转」开关控制，
 * 用户系统里关了自动旋转时仍保持竖屏——这是系统级约定，不绕过）。
 * 用户在设置页「显示 · 横屏显示」关掉后，窗口锁定竖屏；偏好存 Preferences（jianyi_display），重启后仍生效。
 *
 * module.json5 里 EntryAbility 的 orientation 为 auto_rotation_restricted（放行横屏），
 * 冷启动时由 EntryAbility.onWindowStageCreate 调 syncOrientation 立刻按偏好收口（关了就锁竖屏）。
 */

import { common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';

const PREF_NAME: string = 'jianyi_display';
const LANDSCAPE_KEY: string = 'allow_landscape';
const DOMAIN: number = 0x0000;

/** 读横屏开关；没存过（首次使用 / 读取失败）按允许横屏 */
export async function isLandscapeEnabled(context: common.Context): Promise<boolean> {
  try {
    const opts: preferences.Options = { name: PREF_NAME };
    const p: preferences.Preferences = await preferences.getPreferences(context, opts);
    const v: preferences.ValueType = p.getSync(LANDSCAPE_KEY, true);
    return v !== false;
  } catch (err) {
    return true;
  }
}

/** 写横屏开关；写失败抛给调用方提示，不静默失败 */
export async function setLandscapeEnabled(context: common.Context, on: boolean): Promise<void> {
  const opts: preferences.Options = { name: PREF_NAME };
  const p: preferences.Preferences = await preferences.getPreferences(context, opts);
  await p.put(LANDSCAPE_KEY, on);
  await p.flush();
}

/** 把横屏开关落到窗口：允许 = 跟随系统自动旋转开关；关闭 = 锁定竖屏（已在横屏时会转回竖屏） */
export async function applyOrientation(context: common.Context, allow: boolean): Promise<void> {
  try {
    const win: window.Window = await window.getLastWindow(context);
    await win.setPreferredOrientation(
      allow ? window.Orientation.AUTO_ROTATION_RESTRICTED : window.Orientation.PORTRAIT);
  } catch (err) {
    hilog.error(DOMAIN, 'ScreenOrient', 'apply orientation failed: %{public}s', JSON.stringify(err));
  }
}

/** 读偏好并立即应用（冷启动用）；返回当前是否允许横屏 */
export async function syncOrientation(context: common.Context): Promise<boolean> {
  const on: boolean = await isLandscapeEnabled(context);
  await applyOrientation(context, on);
  return on;
}
