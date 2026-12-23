/**
 * 简忆 · 备份提醒
 *
 * HarmonyOS 不允许应用拦截卸载，沙箱数据会随卸载清除（公共目录里导出过的文件才留得住）。
 * 这里只做两件事：记录最近一次全量备份的时间；判断是否久未备份，供设置页提示。
 * 存 Preferences（jianyi_meta），与提醒开关共用，卸载即清。
 */

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'BackupReminder';
const PREF_NAME: string = 'jianyi_meta';
const KEY_LAST_BACKUP: string = 'last_backup_at';
const DAY_MS: number = 24 * 60 * 60 * 1000;

/** 超过这个天数没备份就提醒（从未备份也提醒） */
export const BACKUP_STALE_DAYS: number = 30;

export interface BackupStatus {
  /** 上次全量备份时间（毫秒）；0 表示从未备份 */
  lastAt: number;
  /** 从未备份，或距上次备份已超过 BACKUP_STALE_DAYS 天 */
  stale: boolean;
  /** 设置页「导出全部数据备份」下的副标题 */
  text: string;
}

async function pref(context: common.Context): Promise<preferences.Preferences> {
  const opts: preferences.Options = { name: PREF_NAME };
  return preferences.getPreferences(context, opts);
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

function formatDateTime(ms: number): string {
  const d: Date = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ` +
    `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

/** 全量备份导出成功后调用：记下时间。失败只记日志，不影响导出结果 */
export async function markBackupDone(context: common.Context): Promise<void> {
  try {
    const p: preferences.Preferences = await pref(context);
    p.putSync(KEY_LAST_BACKUP, Date.now());
    await p.flush();
  } catch (err) {
    hilog.warn(DOMAIN, TAG, 'mark backup failed: %{public}s', JSON.stringify(err));
  }
}

/** 读上次备份时间与是否需要提醒 */
export async function readBackupStatus(context: common.Context): Promise<BackupStatus> {
  let lastAt: number = 0;
  try {
    const p: preferences.Preferences = await pref(context);
    lastAt = p.getSync(KEY_LAST_BACKUP, 0) as number;
  } catch (err) {
    lastAt = 0;
  }
  if (lastAt < 0) {
    lastAt = 0;
  }
  const now: number = Date.now();
  const stale: boolean = lastAt <= 0 || now - lastAt >= BACKUP_STALE_DAYS * DAY_MS;
  let text: string;
  if (lastAt <= 0) {
    text = '还没备份过 · 卸载或换机前请先导出一份';
  } else {
    text = `上次备份：${formatDateTime(lastAt)}`;
    if (stale) {
      text += `（已超过 ${BACKUP_STALE_DAYS} 天）`;
    }
  }
  return { lastAt: lastAt, stale: stale, text: text };
}
