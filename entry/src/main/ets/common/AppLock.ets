/**
 * 简忆 · 应用锁
 *
 * 解锁方式：6 位数字密码（主）+ 系统原生指纹 / 面容（辅助，设备支持时）。
 * 生物识别只作为额外入口，密码永远可用；识别失败 / 未录入直接退回密码。
 *
 * 两块状态：
 * - 开关「是否启用应用锁」落 Preferences，重启仍在；
 * - 「当前是否已锁」落 AppStorage('appLocked')，页面与 Ability 共享同一份，
 *   LockPage 校验成功后清掉，Index 才可交互。
 *
 * 触发时机（遵循系统生命周期，不用自绘按钮糊弄）：
 * - Ability 退回后台 → 立即置锁；
 * - Ability 回前台 / 冷启动 → 若开关开着，页面停在 LockPage；
 * - 系统返回键在 LockPage 被吞掉，校验成功前退不出去。
 */

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { userAuth } from '@kit.UserAuthenticationKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';

const TAG: string = 'JianYiAuth';

const PREF_NAME: string = 'jianyi_meta';
const LOCK_ENABLED_KEY: string = 'app_lock_enabled';
/** 一次性修复标记：旧实现认证回调失效导致锁死，升级后先关锁让用户进来 */
const LOCK_FIX_KEY: string = 'lock_fix_v1';
/** 一次性救急标记：只有生物识别一条路，识别失败就进不去；升级后关锁让用户进来设 PIN */
const STUCK_FIX_KEY: string = 'lock_fix_v2';
/** 解锁密码：只存 SHA-256(salt:PIN)，绝不存明文 */
const PIN_HASH_KEY: string = 'app_lock_pin_hash';
const PIN_SALT_KEY: string = 'app_lock_pin_salt';
const PIN_FAIL_KEY: string = 'app_lock_pin_fail';
const PIN_LOCK_UNTIL_KEY: string = 'app_lock_pin_lock_until';
const PIN_MAX_FAIL: number = 5;
const PIN_LOCK_MS: number = 60 * 1000;

/** 应用锁是否已开启（Preferences，跨重启） */
export async function isLockEnabled(context: common.Context): Promise<boolean> {
  const opts: preferences.Options = { name: PREF_NAME };
  const p: preferences.Preferences = await preferences.getPreferences(context, opts);
  return p.getSync(LOCK_ENABLED_KEY, false) === true;
}

/**
 * 一次性修复：旧版认证回调写法在真机上失效，用户开了锁后进不去。
 * 升级首次启动把开关关掉（数据不动），让用户能进来；写标记后不再执行。
 * 必须在 Index 读锁开关之前调用。
 */
export async function repairLegacyLock(context: common.Context): Promise<void> {
  const opts: preferences.Options = { name: PREF_NAME };
  const p: preferences.Preferences = await preferences.getPreferences(context, opts);
  const fixDone: boolean = p.getSync(LOCK_FIX_KEY, false) === true;
  const enabled: boolean = p.getSync(LOCK_ENABLED_KEY, false) === true;
  hilog.info(0x0000, TAG, 'repairLegacyLock fixDone=%{public}d enabled=%{public}d',
    fixDone ? 1 : 0, enabled ? 1 : 0);
  if (fixDone) {
    return;
  }
  if (enabled) {
    await p.put(LOCK_ENABLED_KEY, false);
    await p.flush();
    hilog.info(0x0000, TAG, 'legacy lock disabled for upgrade');
  }
  await p.put(LOCK_FIX_KEY, true);
  await p.flush();
}

/**
 * 一次性救急：旧版应用锁只有生物识别一条路，识别失败就完全进不去。
 * 升级首次启动把锁关掉（数据 / PIN 都不动），让用户进来设置 PIN 后再开。
 * 必须在 Index 读锁开关之前调用；标记落盘后不再执行。
 */
export async function repairStuckLock(context: common.Context): Promise<void> {
  const opts: preferences.Options = { name: PREF_NAME };
  const p: preferences.Preferences = await preferences.getPreferences(context, opts);
  const fixDone: boolean = p.getSync(STUCK_FIX_KEY, false) === true;
  const enabled: boolean = p.getSync(LOCK_ENABLED_KEY, false) === true;
  hilog.info(0x0000, TAG, 'repairStuckLock fixDone=%{public}d enabled=%{public}d',
    fixDone ? 1 : 0, enabled ? 1 : 0);
  if (fixDone) {
    return;
  }
  if (enabled) {
    await p.put(LOCK_ENABLED_KEY, false);
    unlock();
    hilog.info(0x0000, TAG, 'stuck lock disabled for upgrade');
  }
  await p.put(STUCK_FIX_KEY, true);
  await p.flush();
}

/** 开启 / 关闭应用锁。关闭时顺带解锁，避免下次进来卡在锁屏 */
export async function setLockEnabled(context: common.Context, enabled: boolean): Promise<void> {
  const opts: preferences.Options = { name: PREF_NAME };
  const p: preferences.Preferences = await preferences.getPreferences(context, opts);
  await p.put(LOCK_ENABLED_KEY, enabled);
  await p.flush();
  if (!enabled) {
    unlock();
  }
}

/** 当前是否处于锁定状态（AppStorage，页面与 Ability 共享） */
export function isLocked(): boolean {
  return AppStorage.get<boolean>('appLocked') === true;
}

export function lock(): void {
  AppStorage.setOrCreate<boolean>('appLocked', true);
}

export function unlock(): void {
  AppStorage.setOrCreate<boolean>('appLocked', false);
}

// ---------------------------------------------------------------------------
// 系统生物识别（指纹 / 人脸）
//
// 2026-12-23 修：旧实现把 FACE + FINGERPRINT 一起写进 authType，只要其中一种
// 没录入（常见：只录了指纹没录人脸），系统会直接返回 12500010「未录入」，
// 认证面板根本不弹。现在先逐个探测，只把真正可用的类型传给系统。
// ---------------------------------------------------------------------------

/** 当前认证实例：必须由模块级变量持有，避免局部变量被回收后收不到回调 */
let activeInstance: userAuth.UserAuthInstance | null = null;

/**
 * 探测某一安全等级下某一种生物识别是否可用。
 * 注意：getAvailableStatus 返回 void，不可用时抛异常（12500010 未录入等），
 * 所以「调用不抛异常」即代表该方式可用。
 */
function probeOne(type: userAuth.UserAuthType, atl: userAuth.AuthTrustLevel): boolean {
  try {
    userAuth.getAvailableStatus(type, atl);
    return true;
  } catch (err) {
    return false;
  }
}

interface AuthPlan {
  types: userAuth.UserAuthType[];
  atl: userAuth.AuthTrustLevel;
}

/**
 * 只选一种生物识别类型（优先指纹，其次人脸），优先 ATL2，不可用再退 ATL1。
 *
 * 2026-12-23 真机日志：`CheckAuthWidgetParam: only face+finger not support`。
 * 系统统一认证控件不支持纯「人脸+指纹」组合（只支持单类型，或带锁屏口令的组合），
 * 传 [FACE, FINGERPRINT] 会被直接拒绝、回调 401，面板根本不弹。
 */
function planAuth(): AuthPlan | null {
  const atl2: userAuth.AuthTrustLevel = userAuth.AuthTrustLevel.ATL2;
  if (probeOne(userAuth.UserAuthType.FINGERPRINT, atl2)) {
    return { types: [userAuth.UserAuthType.FINGERPRINT], atl: atl2 };
  }
  if (probeOne(userAuth.UserAuthType.FACE, atl2)) {
    return { types: [userAuth.UserAuthType.FACE], atl: atl2 };
  }
  const atl1: userAuth.AuthTrustLevel = userAuth.AuthTrustLevel.ATL1;
  if (probeOne(userAuth.UserAuthType.FINGERPRINT, atl1)) {
    return { types: [userAuth.UserAuthType.FINGERPRINT], atl: atl1 };
  }
  if (probeOne(userAuth.UserAuthType.FACE, atl1)) {
    return { types: [userAuth.UserAuthType.FACE], atl: atl1 };
  }
  return null;
}

/** 设备当前是否至少有一种可用的生物识别方式 */
export function hasBiometric(): boolean {
  return planAuth() !== null;
}

/**
 * 拉起系统生物识别。认证结果通过回调返回：
 * - SUCCESS：调用方应 unlock() 并离开锁屏页；
 * - 其它：保持锁定，可重试或改用密码。
 *
 * 每次调用都新建 instance（系统规定一个 instance 只能用一次），
 * 并先取消上一个未结束的实例。
 */
export function authenticate(
  uiContext: common.Context,
  onSuccess: () => void,
  onFail: (code: number) => void
): void {
  const plan: AuthPlan | null = planAuth();
  if (plan === null) {
    hilog.info(0x0000, TAG, 'no biometric available');
    onFail(12500010);
    return;
  }
  try {
    if (activeInstance !== null) {
      try {
        activeInstance.cancel();
      } catch (e) {
        // 旧实例已结束，忽略
      }
      activeInstance = null;
    }
    const challenge: Uint8Array = new Uint8Array(16);
    for (let i: number = 0; i < challenge.length; i++) {
      challenge[i] = Math.floor(Math.random() * 256);
    }
    const authParam: userAuth.AuthParam = {
      challenge: challenge,
      authType: plan.types,
      authTrustLevel: plan.atl
    };
    const widgetParam: userAuth.WidgetParam = { title: '简忆 · 解锁' };
    const instance: userAuth.UserAuthInstance = userAuth.getUserAuthInstance(authParam, widgetParam);
    activeInstance = instance;
    const callback: userAuth.IAuthCallback = {
      onResult(result: userAuth.UserAuthResult): void {
        hilog.info(0x0000, TAG, 'onResult code=%{public}d', result.result);
        if (activeInstance === instance) {
          activeInstance = null;
        }
        if (result.result === userAuth.UserAuthResultCode.SUCCESS) {
          onSuccess();
        } else {
          onFail(result.result);
        }
      }
    };
    instance.on('result', callback);
    instance.start();
    hilog.info(0x0000, TAG, 'auth started types=%{public}s atl=%{public}d',
      plan.types.join(','), plan.atl as number);
  } catch (err) {
    const e = err as BusinessError;
    hilog.error(0x0000, TAG, 'auth error code=%{public}d msg=%{public}s', e.code, e.message);
    activeInstance = null;
    onFail(e.code);
  }
}

// ---------------------------------------------------------------------------
// 解锁密码（PIN）
//
// 密码不明文保存：Preferences 里只存 SHA-256(salt + ':' + PIN)，salt 随机生成。
// 连续失败 5 次锁定 60 秒，避免被穷举。
// ---------------------------------------------------------------------------

function getPrefs(context: common.Context): Promise<preferences.Preferences> {
  const opts: preferences.Options = { name: PREF_NAME };
  return preferences.getPreferences(context, opts);
}

function bytesToHex(bytes: Uint8Array): string {
  let out: string = '';
  for (let i: number = 0; i < bytes.length; i++) {
    const v: number = bytes[i];
    out += v < 16 ? '0' + v.toString(16) : v.toString(16);
  }
  return out;
}

function randomHex(byteCount: number): string {
  const bytes: Uint8Array = new Uint8Array(byteCount);
  for (let i: number = 0; i < byteCount; i++) {
    bytes[i] = Math.floor(Math.random() * 256);
  }
  return bytesToHex(bytes);
}

async function sha256Hex(text: string): Promise<string> {
  const bytes: Uint8Array = new Uint8Array(text.length);
  for (let i: number = 0; i < text.length; i++) {
    bytes[i] = text.charCodeAt(i) & 0xff;
  }
  const md: cryptoFramework.Md = cryptoFramework.createMd('SHA256');
  const input: cryptoFramework.DataBlob = { data: bytes };
  await md.update(input);
  const digest: cryptoFramework.DataBlob = await md.digest();
  return bytesToHex(digest.data);
}

/** 是否已经设置过解锁密码 */
export async function hasPin(context: common.Context): Promise<boolean> {
  const p: preferences.Preferences = await getPrefs(context);
  return (p.getSync(PIN_HASH_KEY, '') as string).length > 0;
}

/** 设置 / 修改解锁密码。调用方负责校验 6 位数字 */
export async function setPin(context: common.Context, pin: string): Promise<void> {
  const p: preferences.Preferences = await getPrefs(context);
  const salt: string = randomHex(16);
  await p.put(PIN_SALT_KEY, salt);
  await p.put(PIN_HASH_KEY, await sha256Hex(salt + ':' + pin));
  await p.put(PIN_FAIL_KEY, 0);
  await p.put(PIN_LOCK_UNTIL_KEY, 0);
  await p.flush();
  hilog.info(0x0000, TAG, 'pin set');
}

/** 清除密码（关闭应用锁时可选调用；保留也行，下次开直接能用） */
export async function clearPin(context: common.Context): Promise<void> {
  const p: preferences.Preferences = await getPrefs(context);
  await p.put(PIN_HASH_KEY, '');
  await p.put(PIN_SALT_KEY, '');
  await p.put(PIN_FAIL_KEY, 0);
  await p.put(PIN_LOCK_UNTIL_KEY, 0);
  await p.flush();
}

/** 密码校验：成功清零失败计数；失败累加，达到阈值锁定 60 秒 */
export async function verifyPin(context: common.Context, pin: string): Promise<boolean> {
  const p: preferences.Preferences = await getPrefs(context);
  const until: number = p.getSync(PIN_LOCK_UNTIL_KEY, 0) as number;
  if (Date.now() < until) {
    return false;
  }
  if (until > 0) {
    // 上次锁定已过期，给新一轮 5 次机会，避免一旦触发就永远锁着
    await p.put(PIN_LOCK_UNTIL_KEY, 0);
    await p.put(PIN_FAIL_KEY, 0);
    await p.flush();
  }
  const stored: string = p.getSync(PIN_HASH_KEY, '') as string;
  const salt: string = p.getSync(PIN_SALT_KEY, '') as string;
  if (stored.length === 0) {
    return false;
  }
  const got: string = await sha256Hex(salt + ':' + pin);
  if (got === stored) {
    await p.put(PIN_FAIL_KEY, 0);
    await p.put(PIN_LOCK_UNTIL_KEY, 0);
    await p.flush();
    return true;
  }
  const fails: number = (p.getSync(PIN_FAIL_KEY, 0) as number) + 1;
  await p.put(PIN_FAIL_KEY, fails);
  if (fails >= PIN_MAX_FAIL) {
    await p.put(PIN_LOCK_UNTIL_KEY, Date.now() + PIN_LOCK_MS);
  }
  await p.flush();
  hilog.info(0x0000, TAG, 'pin mismatch, fails=%{public}d', fails);
  return false;
}

/** 密码锁定剩余秒数（0 表示没锁定），给锁屏页提示用 */
export async function pinLockSeconds(context: common.Context): Promise<number> {
  const p: preferences.Preferences = await getPrefs(context);
  const until: number = p.getSync(PIN_LOCK_UNTIL_KEY, 0) as number;
  if (until <= Date.now()) {
    return 0;
  }
  return Math.ceil((until - Date.now()) / 1000);
}
