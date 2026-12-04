/**
 * 简忆 · 阅读设置（字号 / 行距 / 翻页方式 / 底色 / 页边距）
 *
 * 落 Preferences（jianyi_reader），退出阅读页、重启应用都保持。
 * 之前这几项只存在页面 @State 里，页面一销毁就回默认值 —— 用户设完字号退出去再进来又变大。
 *
 * 字号单位说明：Reader Kit 的 ReaderSetting.fontSize 与 viewPortWidth/Height 同属一套像素坐标，
 * 排版时会按「真实宽度 / 视口宽度」再放大一次。本工程把视口下成真实像素（见 ReaderPage.onArea），
 * 比例变成 1，fontSize 的数值就与 vp 等效：16 ≈ 系统默认正文大小。
 *
 * 翻页方式：Reader Kit 官方只认 '0'（仿真）/ '1'（横滑），没有上下滚动。
 * 所以「上下」由本工程自带的滚动阅读视图实现，用 FLIP_SCROLL 这个自有标识区分，
 * 切换时不再把该值下发给 setPageConfig。
 */

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';

const PREF_NAME: string = 'jianyi_reader';
const FONT_KEY: string = 'reader_font_size';
const LINE_KEY: string = 'reader_line_height';
const FLIP_KEY: string = 'reader_flip_mode';
const NIGHT_KEY: string = 'reader_night';
const INSET_KEY: string = 'reader_page_inset';

/** 字号区间（vp 等效值），12 起不至于看不清，26 封顶避免一屏只剩几行 */
export const FONT_MIN: number = 12;
export const FONT_MAX: number = 26;
/** 默认字号：与系统默认正文一致，不再一进去就特别大 */
export const FONT_DEFAULT: number = 16;

/** ReaderSetting.flipMode：'0' 仿真翻页，'1' 横滑翻页（官方取值为字符串数字） */
export const FLIP_SIM: string = '0';
export const FLIP_SLIDE: string = '1';
/** 自有标识：上下滚动阅读，由本工程自绘，不下发给 Reader Kit */
export const FLIP_SCROLL: string = 'scroll';
/** 默认横滑：手机上更顺手，也是用户此前想要的效果 */
export const FLIP_DEFAULT: string = FLIP_SLIDE;

/** 行距档位（倍数）：标准 1.8 接近纸书，紧凑/宽松各留一档 */
export const LINE_TIGHT: number = 1.5;
export const LINE_NORMAL: number = 1.8;
export const LINE_LOOSE: number = 2.2;
export const LINE_DEFAULT: number = LINE_NORMAL;

/**
 * 页边距（vp）：Reader Kit 原生分页组件在正文上下预留了页眉页脚，
 * 只能靠「组件加高 + 上移 + 父容器裁切」把这块空白顶出可视区。
 * 这里是每边裁掉的量：0 不裁（保留系统页眉页脚），24/48 逐步填满。
 * 只作用于仿真/横滑的原生分页；自绘的上下滚动本来就没有页眉页脚，不受影响。
 */
export const INSET_NONE: number = 0;
export const INSET_MEDIUM: number = 24;
export const INSET_LARGE: number = 48;
export const INSET_DEFAULT: number = INSET_MEDIUM;

export interface ReaderPrefs {
  fontSize: number;
  lineHeight: number;
  flipMode: string;
  night: boolean;
  pageInset: number;
}

export function defaultReaderPrefs(): ReaderPrefs {
  const p: ReaderPrefs = {
    fontSize: FONT_DEFAULT,
    lineHeight: LINE_DEFAULT,
    flipMode: FLIP_DEFAULT,
    night: false,
    pageInset: INSET_DEFAULT
  };
  return p;
}

/** 行距取值收敛到三档，避免 Preferences 里留下手工改坏的数值 */
function normalizeLine(value: number): number {
  if (Math.abs(value - LINE_TIGHT) < 0.05) {
    return LINE_TIGHT;
  }
  if (Math.abs(value - LINE_LOOSE) < 0.05) {
    return LINE_LOOSE;
  }
  return LINE_NORMAL;
}

/** 页边距取值收敛到三档，避免 Preferences 里留下手工改坏的数值 */
function normalizeInset(value: number): number {
  if (Math.abs(value - INSET_NONE) < 0.5) {
    return INSET_NONE;
  }
  if (Math.abs(value - INSET_LARGE) < 0.5) {
    return INSET_LARGE;
  }
  return INSET_MEDIUM;
}

/** 读设置；读不到（首次使用 / Preferences 异常）一律回默认值，不让阅读页打不开 */
export async function loadReaderPrefs(context: common.Context): Promise<ReaderPrefs> {
  const result: ReaderPrefs = defaultReaderPrefs();
  try {
    const opts: preferences.Options = { name: PREF_NAME };
    const p: preferences.Preferences = await preferences.getPreferences(context, opts);
    const font: preferences.ValueType = p.getSync(FONT_KEY, FONT_DEFAULT);
    if (typeof font === 'number') {
      result.fontSize = Math.min(FONT_MAX, Math.max(FONT_MIN, font));
    }
    const line: preferences.ValueType = p.getSync(LINE_KEY, LINE_DEFAULT);
    if (typeof line === 'number') {
      result.lineHeight = normalizeLine(line);
    }
    const flip: preferences.ValueType = p.getSync(FLIP_KEY, FLIP_DEFAULT);
    if (typeof flip === 'string' && (flip === FLIP_SIM || flip === FLIP_SLIDE || flip === FLIP_SCROLL)) {
      result.flipMode = flip;
    }
    result.night = p.getSync(NIGHT_KEY, false) === true;
    const inset: preferences.ValueType = p.getSync(INSET_KEY, INSET_DEFAULT);
    if (typeof inset === 'number') {
      result.pageInset = normalizeInset(inset);
    }
  } catch (err) {
    return result;
  }
  return result;
}

/** 写设置；失败只影响下次是否记得，不阻断阅读 */
export async function saveReaderPrefs(context: common.Context, prefs: ReaderPrefs): Promise<void> {
  const opts: preferences.Options = { name: PREF_NAME };
  const p: preferences.Preferences = await preferences.getPreferences(context, opts);
  await p.put(FONT_KEY, prefs.fontSize);
  await p.put(LINE_KEY, prefs.lineHeight);
  await p.put(FLIP_KEY, prefs.flipMode);
  await p.put(NIGHT_KEY, prefs.night);
  await p.put(INSET_KEY, prefs.pageInset);
  await p.flush();
}
