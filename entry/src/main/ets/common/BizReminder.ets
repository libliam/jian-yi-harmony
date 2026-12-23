/**
 * 简忆 · 业务提醒（待办 / 习惯 / 日程）
 *
 * 与「每晚回顾提醒」（Reminder.ets）同一套系统代理能力，三道开关同样缺一不可：
 * module.json5 权限 + 通知授权 + AGC「代理提醒」能力，见 AGENTS.md 3.4。
 *
 * 设计取舍：
 * 1. 待办是「汇总提醒」而不是每条一条——快速录入给今日待办的截止时间默认都是当天 18:00，
 *    按条提醒会在同一时刻弹一串通知。汇总只发一条：最迫近的截止时刻 + 剩余数量，清空即取消。
 * 2. 只在通知「已授权」时静默发布（isNotificationEnabledSync），写库路径绝不弹授权窗；
 *    授权入口是今日页「每晚回顾提醒」开关。用户拒绝过授权，这里就静默跳过，不反复打扰。
 * 3. 习惯是每日 ALARM：打卡后当日不会静音（alarm 型做不到跳过单日）；每周习惯没有「周几」字段，不发。
 * 4. 通知失败绝不阻断写库：异常在本模块内部消化，只记日志；调用方再 .catch() 兜底即可。
 * 5. 删除即取消：removeHabit / removeEvent 后必须调 cancelHabitReminder / cancelEventReminder；
 *    编辑走「先取消再重发」，时间改到过去时旧提醒同样被取消。
 *
 * reminderId 映射落在 Preferences（jianyi_meta），与 DB 行不绑表结构：
 * todo_summary_reminder_id（汇总单条）/ habit_rem_<habitId> / event_rem_<eventId> /
 * rule_rem_<ruleId>（逗号分隔的多条 reminderId，取消时逐条拆分）。
 */

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { notificationManager } from '@kit.NotificationKit';
import { reminderAgentManager } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { sheetWantAgent } from './NotifyLaunch';
import { listTodos } from '../db/TodoRepo';
import { TodoRow, TodoBucket, HabitPeriod, PlanRuleType } from '../db/Models';
import { parseRemindTimes } from '../db/PlanRuleRepo';

const DOMAIN: number = 0x0000;
const TAG: string = 'BizReminder';
const PREF_NAME: string = 'jianyi_meta';
const KEY_TODO_SUMMARY: string = 'todo_summary_reminder_id';
const TODO_NOTIFICATION_ID: number = 2001;

function logError(action: string, err: BusinessError): void {
  hilog.error(DOMAIN, TAG, '%{public}s failed: %{public}d %{public}s', action, err.code, err.message);
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

/** 授权入口只在今日页开关那里；这里只查状态，绝不发起授权弹窗 */
function notificationEnabled(): boolean {
  try {
    return notificationManager.isNotificationEnabledSync();
  } catch (err) {
    logError('check notification', err as BusinessError);
    return false;
  }
}

async function pref(context: common.Context): Promise<preferences.Preferences> {
  const opts: preferences.Options = { name: PREF_NAME };
  return preferences.getPreferences(context, opts);
}

async function cancelQuietly(reminderId: number): Promise<void> {
  if (reminderId < 0) {
    return;
  }
  try {
    await reminderAgentManager.cancelReminder(reminderId);
  } catch (err) {
    logError('cancelReminder', err as BusinessError);
  }
}

/** 'HH:mm' → [hour, minute]；解析失败或越界返回 null */
function parseHM(text: string): number[] | null {
  const parts: string[] = text.split(':');
  if (parts.length !== 2) {
    return null;
  }
  const hour: number = Number(parts[0]);
  const minute: number = Number(parts[1]);
  if (Number.isNaN(hour) || Number.isNaN(minute) || hour < 0 || hour > 23 || minute < 0 || minute > 59) {
    return null;
  }
  return [hour, minute];
}

/** 用业务 id 派生稳定的 notificationId（2002 起），避免不同提醒在通知面板互相顶掉 */
function notificationIdOf(key: string, salt: number): number {
  let hash: number = salt;
  for (let i = 0; i < key.length; i++) {
    hash = (hash * 31 + key.charCodeAt(i)) % 1000000007;
  }
  return 2002 + hash % 20000;
}

/** 取消逗号分隔的 reminderId 串（单条 id 也兼容）；非法项跳过。函数永不抛错。 */
async function cancelIdsText(text: string): Promise<void> {
  if (text.length === 0) {
    return;
  }
  const ids: string[] = text.split(',');
  for (let i: number = 0; i < ids.length; i++) {
    const id: number = Number(ids[i]);
    if (Number.isFinite(id)) {
      await cancelQuietly(id);
    }
  }
}

/** 删除习惯 / 日程 / 重复规则时按 Preferences key 取消对应提醒。函数永不抛错。 */
async function cancelByKey(context: common.Context, key: string): Promise<void> {
  try {
    const p: preferences.Preferences = await pref(context);
    const stored: preferences.ValueType = p.getSync(key, '');
    const text: string = stored === null || stored === undefined ? '' : String(stored);
    await cancelIdsText(text);
    await p.delete(key);
    await p.flush();
  } catch (err) {
    logError('cancelReminder by key', err as BusinessError);
  }
}

/** 删除习惯时取消其每日提醒（删除 UI 落地后由视图调用）。函数永不抛错。 */
export async function cancelHabitReminder(context: common.Context, habitId: string): Promise<void> {
  await cancelByKey(context, `habit_rem_${habitId}`);
}

/** 删除日程时取消其一次性提醒。函数永不抛错。 */
export async function cancelEventReminder(context: common.Context, eventId: string): Promise<void> {
  await cancelByKey(context, `event_rem_${eventId}`);
}

/**
 * 待办汇总提醒。新增 / 勾选 / 取消勾选今日待办后都调它：
 * 还有未完成且有未来截止时间的待办 → 在最迫近的截止时刻发一条；清空 → 自动取消。
 * 函数永不抛错。
 */
export async function syncTodoSummaryReminder(context: common.Context): Promise<void> {
  if (!notificationEnabled()) {
    return;
  }
  try {
    const undone: TodoRow[] = await listTodos(TodoBucket.Today, false);
    const now: number = Date.now();
    let earliest: number | null = null;
    for (let i = 0; i < undone.length; i++) {
      const due: number | null = undone[i].dueAt;
      if (due !== null && due > now && (earliest === null || due < earliest)) {
        earliest = due;
      }
    }

    const p: preferences.Preferences = await pref(context);
    const stored: preferences.ValueType = p.getSync(KEY_TODO_SUMMARY, -1);
    const oldId: number = Number(stored);

    if (earliest === null) {
      await cancelQuietly(oldId);
      await p.delete(KEY_TODO_SUMMARY);
      await p.flush();
      return;
    }

    // 先取消旧的再发布，刷新时刻与数量，避免叠多条
    await cancelQuietly(oldId);
    const d: Date = new Date(earliest);
    const dateTime: reminderAgentManager.LocalDateTime = {
      year: d.getFullYear(),
      month: d.getMonth() + 1,
      day: d.getDate(),
      hour: d.getHours(),
      minute: d.getMinutes(),
      second: 0
    };
    const req: reminderAgentManager.ReminderRequestCalendar = {
      reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_CALENDAR,
      dateTime: dateTime,
      title: '今天还有事没做完',
      content: `还有 ${undone.length} 件今天的事，回头看看吧。`,
      expiredContent: '今天的待办还没清完',
      notificationId: TODO_NOTIFICATION_ID,
      // 点通知直达待办录入（task）
      wantAgent: sheetWantAgent('task')
    };
    const id: number = await reminderAgentManager.publishReminder(req);
    await p.put(KEY_TODO_SUMMARY, id);
    await p.flush();
  } catch (err) {
    logError('syncTodoSummaryReminder', err as BusinessError);
  }
}

/**
 * 习惯每日提醒。remindAt 为空、period 非每天（每周没有「周几」字段）、通知未授权 → 不发，
 * 并顺手清掉可能存在的旧提醒。重复调用会先取消旧的。函数永不抛错。
 */
export async function syncHabitReminder(
  context: common.Context,
  habitId: string,
  name: string,
  period: HabitPeriod,
  remindAt: string
): Promise<void> {
  const key: string = `habit_rem_${habitId}`;
  const hm: number[] | null = remindAt.length > 0 ? parseHM(remindAt) : null;
  const enabled: boolean = hm !== null && period === HabitPeriod.Daily && notificationEnabled();

  try {
    const p: preferences.Preferences = await pref(context);
    const stored: preferences.ValueType = p.getSync(key, -1);
    await cancelQuietly(Number(stored));

    if (!enabled || hm === null) {
      await p.delete(key);
      await p.flush();
      return;
    }

    const req: reminderAgentManager.ReminderRequestAlarm = {
      reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_ALARM,
      hour: hm[0],
      minute: hm[1],
      daysOfWeek: [1, 2, 3, 4, 5, 6, 7],
      title: name,
      content: '到打卡时间了，点开记一下。',
      expiredContent: '还没打卡',
      notificationId: notificationIdOf(habitId, 11),
      // 点通知直达习惯录入（habit）
      wantAgent: sheetWantAgent('habit')
    };
    const id: number = await reminderAgentManager.publishReminder(req);
    await p.put(key, id);
    await p.flush();
  } catch (err) {
    logError('syncHabitReminder', err as BusinessError);
  }
}

/**
 * 日程开始提醒（一次性 CALENDAR）。startAt 已过或通知未授权 → 不发。
 * 同一日程重复调用会先取消旧的。函数永不抛错。
 */
export async function publishEventReminder(
  context: common.Context,
  eventId: string,
  title: string,
  startAt: number
): Promise<void> {
  const key: string = `event_rem_${eventId}`;
  try {
    // 先取消旧的再决定是否重发：编辑把时间改到过去 / 通知被关时，旧提醒也必须取消
    const p: preferences.Preferences = await pref(context);
    const stored: preferences.ValueType = p.getSync(key, -1);
    await cancelQuietly(Number(stored));
    await p.delete(key);
    await p.flush();

    if (startAt <= Date.now() || !notificationEnabled()) {
      return;
    }

    const d: Date = new Date(startAt);
    const dateTime: reminderAgentManager.LocalDateTime = {
      year: d.getFullYear(),
      month: d.getMonth() + 1,
      day: d.getDate(),
      hour: d.getHours(),
      minute: d.getMinutes(),
      second: 0
    };
    const req: reminderAgentManager.ReminderRequestCalendar = {
      reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_CALENDAR,
      dateTime: dateTime,
      title: title,
      content: '安排的时间到了。',
      expiredContent: '这段安排开始了',
      notificationId: notificationIdOf(eventId, 23),
      // 点通知直达日程录入（event）
      wantAgent: sheetWantAgent('event')
    };
    const id: number = await reminderAgentManager.publishReminder(req);
    await p.put(key, id);
    await p.flush();
  } catch (err) {
    logError('publishEventReminder', err as BusinessError);
  }
}

/**
 * 重复提醒的系统通知（为 AGC 代理提醒预留，保存 / 编辑规则时调用）。
 *
 * 一条规则展开成未来 14 天的命中日，每个命中日的每个提醒时刻各发一条 CALENDAR：
 * 全天规则用 remindAt 里的多个时刻（09:00,12:00,18:00），非全天只有一个。
 * 发布的 reminderId 以逗号串存进 rule_rem_<ruleId>，编辑 / 删除时逐条取消。
 * 失败在本函数内部消化、绝不阻断写库。
 */
export async function syncPlanRuleReminders(
  context: common.Context,
  ruleId: string,
  title: string,
  ruleType: PlanRuleType,
  days: string,
  remindAt: string | null,
  startDate: string | null = null,
  endDate: string | null = null
): Promise<void> {
  const key: string = `rule_rem_${ruleId}`;
  try {
    const p: preferences.Preferences = await pref(context);
    const stored: preferences.ValueType = p.getSync(key, '');
    const oldText: string = stored === null || stored === undefined ? '' : String(stored);
    await cancelIdsText(oldText);
    await p.delete(key);
    await p.flush();

    const times: string[] = parseRemindTimes(remindAt);
    if (times.length === 0 || !notificationEnabled()) {
      return;
    }
    const dayKeys: number[] = [];
    const raw: string[] = days.split(',');
    for (let i: number = 0; i < raw.length; i++) {
      const n: number = Number(raw[i]);
      if (!Number.isNaN(n) && n >= 1 && n <= 31) {
        dayKeys.push(n);
      }
    }
    if (dayKeys.length === 0) {
      return;
    }

    const published: number[] = [];
    const start: Date = new Date();
    start.setHours(0, 0, 0, 0);
    const now: number = Date.now();
    for (let offset: number = 0; offset < 14; offset++) {
      const d: Date = new Date(start.getTime());
      d.setDate(start.getDate() + offset);
      // 生效区间过滤：空端不限；'YYYY-MM-DD' 字典序即时间序（和 ruleHits 一致）
      const ds: string = `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
      if (startDate !== null && startDate.length > 0 && ds < startDate) {
        continue;
      }
      if (endDate !== null && endDate.length > 0 && ds > endDate) {
        continue;
      }
      const wd: number = d.getDay();
      const keyOfDay: number = ruleType === PlanRuleType.MonthDays
        ? d.getDate() : (wd === 0 ? 7 : wd);
      if (dayKeys.indexOf(keyOfDay) < 0) {
        continue;
      }
      for (let t: number = 0; t < times.length; t++) {
        const hm: number[] | null = parseHM(times[t]);
        if (hm === null) {
          continue;
        }
        const fire: Date = new Date(d.getFullYear(), d.getMonth(), d.getDate(), hm[0], hm[1], 0, 0);
        if (fire.getTime() <= now) {
          continue;
        }
        const dateTime: reminderAgentManager.LocalDateTime = {
          year: fire.getFullYear(),
          month: fire.getMonth() + 1,
          day: fire.getDate(),
          hour: fire.getHours(),
          minute: fire.getMinutes(),
          second: 0
        };
        const req: reminderAgentManager.ReminderRequestCalendar = {
          reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_CALENDAR,
          dateTime: dateTime,
          title: title,
          content: '今天的重复提醒',
          expiredContent: title,
          notificationId: notificationIdOf(`${ruleId}|${times[t]}|${offset}`, 37)
        };
        const id: number = await reminderAgentManager.publishReminder(req);
        published.push(id);
      }
    }
    if (published.length > 0) {
      await p.put(key, published.join(','));
      await p.flush();
    }
  } catch (err) {
    logError('syncPlanRuleReminders', err as BusinessError);
  }
}

/** 删除重复提醒规则时取消它的全部系统通知。函数永不抛错。 */
export async function cancelPlanRuleReminders(context: common.Context, ruleId: string): Promise<void> {
  await cancelByKey(context, `rule_rem_${ruleId}`);
}
