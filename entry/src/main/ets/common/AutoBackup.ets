/**
 * 简忆 · 自动本地备份
 *
 * 平台事实：HarmonyOS 不允许应用拦截卸载，沙箱数据随卸载清除；但 API 24 起在 module.json5 的
 * metadata 配置 ohos.fileshare.supportPreservePersistentPermission 后，系统可保留持久化 URI 授权。
 * 所以这里做的不是「拦住卸载」，而是把一份包含全部数据库记录与电子书正文的 zip 留在沙箱之外：
 * 1. 用户选一次备份文件（DocumentViewPicker.save）并授予持久化读写权限（fileShare.persistPermission）；
 * 2. 之后每次打开 App 且距上次超过 7 天，静默把全量 JSON + files/books/ 打包成 zip 覆盖写入该文件；
 *    电子书以 __book__ 平铺前缀随包携带（zlib.zipFile 压缩目录不递归子目录），极速压缩级别兼顾体积与耗时；
 * 3. 卸载重装后按默认路径探测保留授权：命中则引导「直接恢复」并自动重新开启备份，
 *    未命中则退回设置页「从自动备份包恢复」手动选这份 zip，一次还原记录与电子书正文。
 *    全新空库绝不覆盖已有备份包，避免用户在恢复前把旧备份冲掉。
 *
 * 为什么打包成单文件而不是授权目录：手机端文件夹持久化授权能力不稳定，单文件授权在手机上确定可用，
 * 且 zip 里能一起带上 EPUB 正文，避开「书记录还在、正文解析失败」的老问题。
 * 权限：ohos.permission.FILE_ACCESS_PERSIST（API 12+ 为 normal，系统授权，无需弹窗或 AGC 审批）。
 */

import { common } from '@kit.AbilityKit';
import { fileIo, fileShare, picker } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { buildBackupJsonText } from './DataExport';
import { markBackupDone } from './BackupReminder';
import { parseBackup, restoreBackup, BackupData, RESTORE_OVERWRITE } from './DataImport';
import { bumpRevision } from './Bus';
import { db } from '../db/JianYiDb';

const DOMAIN: number = 0x0000;
const TAG: string = 'AutoBackup';
const PREF_NAME: string = 'jianyi_autobackup';
const KEY_ENABLED: string = 'enabled';
const KEY_URI: string = 'uri';
const KEY_LAST_AT: string = 'last_at';
const KEY_BOOK_COUNT: string = 'book_count';
const KEY_RESTORE_PROMPTED: string = 'restore_prompted';

/** 自动备份周期：7 天 */
export const AUTO_BACKUP_INTERVAL_MS: number = 7 * 24 * 60 * 60 * 1000;
const BACKUP_FILE_NAME: string = '简忆-自动备份.zip';
const JSON_ENTRY: string = 'jianyi-backup.json';
/** zlib.zipFile 压缩目录时不递归子目录，电子书正文以平铺前缀方式随包携带 */
const BOOK_PREFIX: string = '__book__';

export interface AutoBackupState {
  enabled: boolean;
  lastAt: number;
  bookCount: number;
  /** 副标题文案，直接给设置页显示 */
  text: string;
}

export interface AutoBackupResult {
  ok: boolean;
  message: string;
}

async function pref(context: common.Context): Promise<preferences.Preferences> {
  return preferences.getPreferences(context, { name: PREF_NAME });
}

function policyOf(uri: string): fileShare.PolicyInfo {
  return {
    uri: uri,
    operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
  };
}

function capabilitySupported(): boolean {
  return canIUse('SystemCapability.FileManagement.AppFileService.FolderAuthorization');
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

function formatDateTime(ms: number): string {
  if (ms <= 0) {
    return '';
  }
  const d: Date = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ` +
    `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

/** 递归清理沙箱临时目录；单项失败不影响其余，绝不向外抛 */
function cleanDir(path: string): void {
  try {
    if (!fileIo.accessSync(path)) {
      return;
    }
    const names: string[] = fileIo.listFileSync(path);
    for (const name of names) {
      const child: string = `${path}/${name}`;
      try {
        const stat: fileIo.Stat = fileIo.statSync(child);
        if (stat.isDirectory()) {
          cleanDir(child);
        } else {
          fileIo.unlinkSync(child);
        }
      } catch (err) {
        // 忽略单项清理失败
      }
    }
    fileIo.rmdirSync(path);
  } catch (err) {
    // 忽略整体清理失败
  }
}

/** 把 files/books/ 的正文文件以平铺前缀复制到暂存目录，返回复制成功数量 */
function copyBooks(filesDir: string, stageDir: string): number {
  const srcDir: string = `${filesDir}/books`;
  let count: number = 0;
  try {
    if (!fileIo.accessSync(srcDir)) {
      fileIo.mkdirSync(srcDir, true);
      return 0;
    }
    const names: string[] = fileIo.listFileSync(srcDir);
    for (const name of names) {
      const from: string = `${srcDir}/${name}`;
      try {
        if (!fileIo.statSync(from).isDirectory()) {
          fileIo.copyFileSync(from, `${stageDir}/${BOOK_PREFIX}${name}`);
          count++;
        }
      } catch (err) {
        // 单本失败不阻断其余
      }
    }
  } catch (err) {
    // 没有 books 目录属正常
  }
  return count;
}

/** 把解压出来的 __book__* 还原回沙箱 files/books/，返回恢复数量 */
function restoreBooks(filesDir: string, unpackDir: string): number {
  let count: number = 0;
  try {
    const names: string[] = fileIo.listFileSync(unpackDir);
    const targetDir: string = `${filesDir}/books`;
    let created: boolean = false;
    for (const name of names) {
      if (!name.startsWith(BOOK_PREFIX)) {
        continue;
      }
      try {
        if (!created) {
          fileIo.mkdirSync(targetDir, true);
          created = true;
        }
        const original: string = name.substring(BOOK_PREFIX.length);
        fileIo.copyFileSync(`${unpackDir}/${name}`, `${targetDir}/${original}`);
        count++;
      } catch (err) {
        // 单本失败不阻断其余
      }
    }
  } catch (err) {
    // 备份包里没有电子书属正常
  }
  return count;
}

/** 激活已持久化的 URI 权限；应用或设备重启后必须先激活才可使用 */
async function activate(uri: string): Promise<boolean> {
  try {
    await fileShare.activatePermission([policyOf(uri)]);
    return true;
  } catch (err) {
    hilog.warn(DOMAIN, TAG, 'activatePermission failed: %{public}s', JSON.stringify(err));
    return false;
  }
}

/** 读设置页要显示的状态（不触发激活与备份） */
export async function readAutoBackupState(context: common.Context): Promise<AutoBackupState> {
  const p: preferences.Preferences = await pref(context);
  const enabled: boolean = p.getSync(KEY_ENABLED, false) as boolean;
  const lastAt: number = p.getSync(KEY_LAST_AT, 0) as number;
  const bookCount: number = p.getSync(KEY_BOOK_COUNT, 0) as number;
  let text: string;
  if (!enabled) {
    text = '关闭时数据只留在手机沙箱里，卸载会全部清除';
  } else if (lastAt <= 0) {
    text = '已开启 · 还没有成功备份过，可点右侧立即备份';
  } else {
    text = `已开启 · 上次 ${formatDateTime(lastAt)}${bookCount > 0 ? `，含 ${bookCount} 本电子书` : ''}`;
  }
  return { enabled: enabled, lastAt: lastAt, bookCount: bookCount, text: text };
}

/**
 * 选择备份文件并开启自动备份：
 * 用户用系统保存面板选一次文件名与位置 → 持久化授权 → 立刻做一次完整备份。
 */
export async function bindBackupFile(context: common.UIAbilityContext): Promise<AutoBackupResult> {
  if (!capabilitySupported()) {
    return { ok: false, message: '当前系统不支持持久化文件授权，无法开启自动备份。' };
  }
  let uri: string = '';
  try {
    const options: picker.DocumentSaveOptions = { newFileNames: [BACKUP_FILE_NAME] };
    const savePicker = new picker.DocumentViewPicker(context);
    const uris: string[] = await savePicker.save(options);
    if (uris.length === 0) {
      return { ok: false, message: '没有选择保存位置。' };
    }
    uri = uris[0];
    await fileShare.persistPermission([policyOf(uri)]);
  } catch (err) {
    hilog.warn(DOMAIN, TAG, 'bindBackupFile failed: %{public}s', JSON.stringify(err));
    return { ok: false, message: '系统未授予持续写入权限，自动备份未开启。' };
  }
  const p: preferences.Preferences = await pref(context);
  p.putSync(KEY_URI, uri);
  p.putSync(KEY_ENABLED, true);
  await p.flush();
  const first: AutoBackupResult = await runAutoBackup(context, true);
  if (!first.ok) {
    return { ok: false, message: `已选中文件，但首次备份失败：${first.message}` };
  }
  return { ok: true, message: '自动备份已开启，每 7 天自动更新这份备份。' };
}

/** 默认备份文件可能的 URI 形式（中文原名与 URL 编码） */
const CANDIDATE_URIS: string[] = [
  'file://docs/storage/Users/currentUser/Download/简忆-自动备份.zip',
  'file://docs/storage/Users/currentUser/Download/%E7%AE%80%E5%BF%86-%E8%87%AA%E5%8A%A8%E5%A4%87%E4%BB%BD.zip'
];

/**
 * 尝试找回系统保留的持久化授权（API 24+ supportPreservePersistentPermission）。
 * 卸载后 Preferences 与 URI 字符串一并清除，但系统可能仍保留授权记录；
 * 按默认路径探测到有效授权且文件可读时，写回 Preferences 并启用自动备份，
 * 让重装后的恢复免去重选文件这一步。探测失败保持原有手动选文件流程。
 */
export async function tryRecoverPreservedUri(context: common.Context): Promise<boolean> {
  if (!capabilitySupported()) {
    return false;
  }
  for (const uri of CANDIDATE_URIS) {
    try {
      const checked: boolean[] = await fileShare.checkPersistentPermission([policyOf(uri)]);
      if (checked.length > 0 && checked[0] && await activate(uri)) {
        const f: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
        let size: number = 0;
        try {
          size = fileIo.statSync(f.fd).size;
        } finally {
          fileIo.closeSync(f);
        }
        if (size <= 0) {
          continue;
        }
        const p: preferences.Preferences = await pref(context);
        p.putSync(KEY_URI, uri);
        p.putSync(KEY_ENABLED, true);
        // 接管已有备份：先记一次时间，避免空库回前台时立刻把旧备份覆盖掉
        p.putSync(KEY_LAST_AT, Date.now());
        await p.flush();
        hilog.info(DOMAIN, TAG, 'recovered preserved backup uri: %{public}s', uri);
        return true;
      }
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'probe preserved uri failed: %{public}s', JSON.stringify(err));
    }
  }
  return false;
}

/** 已找回持久化授权时直接用该 URI 恢复；否则退回手动选择 */
export async function restoreFromPreservedZip(context: common.UIAbilityContext): Promise<AutoBackupResult> {
  const p: preferences.Preferences = await pref(context);
  const uri: string = p.getSync(KEY_URI, '') as string;
  if (uri.length === 0 || !capabilitySupported() || !(await activate(uri))) {
    return await restoreFromAutoBackupZip(context);
  }
  return restoreZipUri(context, uri);
}

/** 核心记录表是否全部为空 */
async function isFreshEmptyDb(): Promise<boolean> {
  const tables: string[] = ['entry', 'todo', 'book', 'thought', 'growth'];
  for (const table of tables) {
    const rs = await db().querySql(`SELECT COUNT(*) AS c FROM ${table}`);
    try {
      if (rs.goToNextRow() && rs.getLong(rs.getColumnIndex('c')) > 0) {
        return false;
      }
    } finally {
      rs.close();
    }
  }
  return true;
}

/** 空库且从未提示过：重装后引导一次「选自动备份包恢复」 */
export async function shouldPromptRestore(context: common.Context): Promise<boolean> {
  const p: preferences.Preferences = await pref(context);
  if (p.getSync(KEY_RESTORE_PROMPTED, false) as boolean) {
    return false;
  }
  return await isFreshEmptyDb();
}

/** 标记本次安装已提示过恢复引导（点哪个按钮都算，不反复打扰） */
export async function markRestorePrompted(context: common.Context): Promise<void> {
  const p: preferences.Preferences = await pref(context);
  p.putSync(KEY_RESTORE_PROMPTED, true);
  await p.flush();
}

/** 关闭自动备份（保留已选文件，方便重新开启） */
export async function disableAutoBackup(context: common.Context): Promise<void> {
  const p: preferences.Preferences = await pref(context);
  p.putSync(KEY_ENABLED, false);
  await p.flush();
}

/** 重新开启：沿用已授权文件并立即激活校验，失效则引导重新选文件 */
export async function enableAutoBackup(context: common.UIAbilityContext): Promise<AutoBackupResult> {
  const p: preferences.Preferences = await pref(context);
  const uri: string = p.getSync(KEY_URI, '') as string;
  if (uri.length === 0 || !capabilitySupported() || !(await activate(uri))) {
    return await bindBackupFile(context);
  }
  p.putSync(KEY_ENABLED, true);
  await p.flush();
  return await runAutoBackup(context, false);
}

/**
 * 执行一次自动备份。周期未到返回 ok=true 但不动文件；
 * 授权失效返回 ok=false，由设置页提示重新选择备份文件。
 */
export async function runAutoBackup(
  context: common.UIAbilityContext,
  force: boolean = false
): Promise<AutoBackupResult> {
  const p: preferences.Preferences = await pref(context);
  const enabled: boolean = p.getSync(KEY_ENABLED, false) as boolean;
  const uri: string = p.getSync(KEY_URI, '') as string;
  if (!enabled || uri.length === 0) {
    return { ok: false, message: '自动备份未开启。' };
  }
  const lastAt: number = p.getSync(KEY_LAST_AT, 0) as number;
  // 全新安装且尚未备份过：空库绝不覆盖公共目录里已有的备份包，先让用户恢复
  if (lastAt === 0 && await isFreshEmptyDb()) {
    return { ok: true, message: '还没有记录，已跳过备份以免覆盖旧备份包。' };
  }
  if (!force && lastAt > 0 && Date.now() - lastAt < AUTO_BACKUP_INTERVAL_MS) {
    return { ok: true, message: '还没到备份时间。' };
  }
  if (!capabilitySupported() || !(await activate(uri))) {
    return { ok: false, message: '备份文件的访问权限已失效，请重新选择备份文件。' };
  }

  const root: string = `${context.filesDir}/auto_backup`;
  const stage: string = `${root}/stage`;
  const zipPath: string = `${root}/jianyi-backup.zip`;
  cleanDir(root);
  try {
    fileIo.mkdirSync(stage, true);
    const json: string = await buildBackupJsonText();
    const jsonFile: fileIo.File = fileIo.openSync(
      `${stage}/${JSON_ENTRY}`,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC
    );
    try {
      fileIo.writeSync(jsonFile.fd, json);
    } finally {
      fileIo.closeSync(jsonFile);
    }
    const bookCount: number = copyBooks(context.filesDir, stage);
    hilog.info(DOMAIN, TAG, 'stage entries: %{public}s, books: %{public}d',
      JSON.stringify(fileIo.listFileSync(stage)), bookCount);
    await zlib.zipFile(stage, zipPath, { level: zlib.CompressLevel.COMPRESS_LEVEL_BEST_SPEED });

    const src: fileIo.File = fileIo.openSync(zipPath, fileIo.OpenMode.READ_ONLY);
    const dst: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      fileIo.copyFileSync(src.fd, dst.fd);
    } finally {
      fileIo.closeSync(src);
      fileIo.closeSync(dst);
    }

    const now: number = Date.now();
    p.putSync(KEY_LAST_AT, now);
    p.putSync(KEY_BOOK_COUNT, bookCount);
    await p.flush();
    await markBackupDone(context);
    cleanDir(root);
    return {
      ok: true,
      message: `自动备份完成${bookCount > 0 ? `，含 ${bookCount} 本电子书` : ''}。`
    };
  } catch (err) {
    hilog.warn(DOMAIN, TAG, 'runAutoBackup failed: %{public}s', JSON.stringify(err));
    cleanDir(root);
    return { ok: false, message: '自动备份写入失败，请检查备份文件是否被移动或删除。' };
  }
}

/** 应用回前台时静默检查周期；失败只记日志，绝不弹窗打扰 */
export async function tryPeriodicBackup(context: common.Context): Promise<void> {
  try {
    const p: preferences.Preferences = await pref(context);
    const enabled: boolean = p.getSync(KEY_ENABLED, false) as boolean;
    if (!enabled) {
      return;
    }
    const lastAt: number = p.getSync(KEY_LAST_AT, 0) as number;
    if (lastAt > 0 && Date.now() - lastAt < AUTO_BACKUP_INTERVAL_MS) {
      return;
    }
    await runAutoBackup(context as common.UIAbilityContext, false);
  } catch (err) {
    hilog.warn(DOMAIN, TAG, 'tryPeriodicBackup failed: %{public}s', JSON.stringify(err));
  }
}

/** 从简忆自动备份包（zip）恢复全部记录与电子书正文 */
export async function restoreFromAutoBackupZip(context: common.UIAbilityContext): Promise<AutoBackupResult> {
  let uris: string[];
  try {
    const options: picker.DocumentSelectOptions = {
      fileSuffixFilters: ['.zip'],
      maxSelectNumber: 1
    };
    const viewPicker = new picker.DocumentViewPicker(context);
    uris = await viewPicker.select(options);
  } catch (err) {
    return { ok: false, message: '没有选择备份文件。' };
  }
  if (uris.length === 0) {
    return { ok: false, message: '没有选择备份文件。' };
  }
  return restoreZipUri(context, uris[0]);
}

async function restoreZipUri(context: common.UIAbilityContext, uri: string): Promise<AutoBackupResult> {
  const root: string = `${context.filesDir}/auto_restore`;
  const tmpZip: string = `${root}/in.zip`;
  const unpack: string = `${root}/out`;
  cleanDir(root);
  try {
    fileIo.mkdirSync(root, true);
    fileIo.mkdirSync(unpack, true);
    const src: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    const dst: fileIo.File = fileIo.openSync(
      tmpZip,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC
    );
    try {
      fileIo.copyFileSync(src.fd, dst.fd);
    } finally {
      fileIo.closeSync(src);
      fileIo.closeSync(dst);
    }
    await zlib.decompressFile(tmpZip, unpack, {});
    hilog.info(DOMAIN, TAG, 'unpack entries: %{public}s',
      JSON.stringify(fileIo.listFileSync(unpack)));

    const jsonPath: string = `${unpack}/${JSON_ENTRY}`;
    if (!fileIo.accessSync(jsonPath)) {
      return { ok: false, message: '这不是简忆的自动备份包（缺少数据文件）。' };
    }
    const stat: fileIo.Stat = fileIo.statSync(jsonPath);
    const buf: ArrayBuffer = new ArrayBuffer(stat.size);
    const jsonFile: fileIo.File = fileIo.openSync(jsonPath, fileIo.OpenMode.READ_ONLY);
    try {
      fileIo.readSync(jsonFile.fd, buf);
    } finally {
      fileIo.closeSync(jsonFile);
    }
    const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
    const parsed = parseBackup(decoder.decodeWithStream(new Uint8Array(buf)));
    if (!parsed.ok || parsed.data === null) {
      return { ok: false, message: parsed.message };
    }
    const result = await restoreBackup(context, parsed.data as BackupData, RESTORE_OVERWRITE);
    if (!result.ok) {
      return { ok: false, message: result.message };
    }
    const bookCount: number = restoreBooks(context.filesDir, unpack);
    bumpRevision();
    cleanDir(root);
    return {
      ok: true,
      message: `已恢复 ${result.inserted} 条记录${bookCount > 0 ? `、${bookCount} 本电子书` : ''}。`
    };
  } catch (err) {
    hilog.warn(DOMAIN, TAG, 'restoreZipUri failed: %{public}s', JSON.stringify(err));
    cleanDir(root);
    return { ok: false, message: '恢复失败，请确认选的是简忆自动备份包。' };
  }
}
