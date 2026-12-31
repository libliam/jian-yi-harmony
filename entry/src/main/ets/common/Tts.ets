/**
 * 朗读：把语录 / 摘录用系统语音（CoreSpeechKit textToSpeech）读出来。
 *
 * - 只保留一个引擎实例复用（设备上全部应用合计最多 3 个）；离线模式（online: 1），断网可用；
 * - 正在读的条目 id 写 AppStorage 'ttsSpeakingId'，页面用 @StorageLink 显示「停止」；
 * - 点同一条 = 停；点别条 = 停掉当前改读这条；
 * - 引擎创建失败 / 不支持时返回 false，由调用方提示，不抛错到界面。
 */

import { textToSpeech } from '@kit.CoreSpeechKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'JianYiTts';

/** 正在朗读的条目 id（空 = 没在读）；页面用 @StorageLink('ttsSpeakingId') 监听 */
export const TTS_SPEAKING_KEY: string = 'ttsSpeakingId';

let engine: textToSpeech.TextToSpeechEngine | null = null;
let engineCreating: Promise<textToSpeech.TextToSpeechEngine | null> | null = null;
let activeItemId: string = '';
let activeRequestId: string = '';
let seq: number = 0;

function clearActive(): void {
  activeItemId = '';
  activeRequestId = '';
  AppStorage.setOrCreate(TTS_SPEAKING_KEY, '');
}

function finishIfActive(requestId: string): void {
  if (requestId === activeRequestId) {
    clearActive();
  }
}

const listener: textToSpeech.SpeakListener = {
  onStart: (requestId: string, response: textToSpeech.StartResponse): void => {
  },
  onComplete: (requestId: string, response: textToSpeech.CompleteResponse): void => {
    // type 0 = 合成完毕（音频还在播），type 1 = 播放完毕；只在真正播完时才清状态，
    // 否则长句朗读到一半按钮就跳回「朗读」，再点会叠出一条新语音（真机 2026-12-31 踩到）
    if (response.type === 1) {
      finishIfActive(requestId);
    }
  },
  onStop: (requestId: string, response: textToSpeech.StopResponse): void => {
    finishIfActive(requestId);
  },
  onError: (requestId: string, errorCode: number, errorMessage: string): void => {
    if (requestId === activeRequestId) {
      hilog.warn(DOMAIN, TAG, 'speak error %{public}d: %{public}s', errorCode, errorMessage);
      clearActive();
    }
  }
};

async function ensureEngine(): Promise<textToSpeech.TextToSpeechEngine | null> {
  if (engine !== null) {
    return engine;
  }
  if (engineCreating !== null) {
    return engineCreating;
  }
  engineCreating = textToSpeech.createEngine({
    language: 'zh-CN',
    person: 13,
    online: 1,
    extraParams: {
      'style': 'interaction-broadcast',
      'locate': 'CN',
      'name': 'JianYiTts'
    }
  }).then((eng: textToSpeech.TextToSpeechEngine): textToSpeech.TextToSpeechEngine | null => {
    eng.setListener(listener);
    engine = eng;
    engineCreating = null;
    return eng;
  }).catch((err: BusinessError): textToSpeech.TextToSpeechEngine | null => {
    hilog.error(DOMAIN, TAG, 'createEngine failed: %{public}s', JSON.stringify(err));
    engineCreating = null;
    return null;
  });
  return engineCreating;
}

/** 点同一条 = 停；点别条 = 停掉当前改读这条。返回 false 表示设备不支持朗读 */
export async function toggleSpeak(itemId: string, text: string): Promise<boolean> {
  if (activeItemId.length > 0 && activeItemId === itemId) {
    stopSpeak();
    return true;
  }
  stopSpeak();
  const body: string = text.trim();
  if (body.length === 0) {
    return true;
  }
  const eng: textToSpeech.TextToSpeechEngine | null = await ensureEngine();
  if (eng === null) {
    return false;
  }
  seq++;
  const requestId: string = `jy${Date.now()}${seq}`;
  activeItemId = itemId;
  activeRequestId = requestId;
  AppStorage.setOrCreate(TTS_SPEAKING_KEY, itemId);
  try {
    // 接口上限 10000 字，这里按 9000 截断，避免超长文本报错
    eng.speak(body.length > 9000 ? body.substring(0, 9000) : body, { requestId: requestId });
  } catch (err) {
    hilog.error(DOMAIN, TAG, 'speak failed: %{public}s', JSON.stringify(err as BusinessError));
    clearActive();
    return false;
  }
  return true;
}

/** 主动停止（离开页面 / 退到后台）；没有在朗读时什么都不做 */
export function stopSpeak(): void {
  const req: string = activeRequestId;
  clearActive();
  if (engine !== null && req.length > 0) {
    try {
      engine.stop();
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'stop failed: %{public}s', JSON.stringify(err as BusinessError));
    }
  }
}

/** 应用销毁时释放引擎 */
export function releaseTts(): void {
  stopSpeak();
  if (engine !== null) {
    try {
      engine.shutdown();
    } catch (err) {
      // 忽略
    }
    engine = null;
  }
}
