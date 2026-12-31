/**
 * 简忆 · 意图框架执行器（小艺搜索「功能一步达」）
 *
 * insight_intent.json 注册 JumpFunctionPage / ToolsDomain，pageId 与卡片/通知直达共用一套目标：
 * quote / task / think / growth → 打开对应录入弹层；today / reader → 切到今日 / 阅读 tab。
 * 不在这里 loadContent（EntryAbility.onWindowStageCreate 已经加载 pages/Index，同一 Ability 重复
 * loadContent 会被系统拒绝）；沿用通知直达通道写 NotifyLaunch，Index 就绪或在前台时消费。
 */

import { insightIntent, InsightIntentExecutor } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { stashNotifySheet } from '../common/NotifyLaunch';

const JUMP_FUNCTION_PAGE: string = 'JumpFunctionPage';

function makeResult(code: number, message: string): insightIntent.ExecuteResult {
  const result: Record<string, Object> = { 'message': message };
  const data: insightIntent.ExecuteResult = { code: code, result: result };
  return data;
}

export default class JianYiIntentExecutor extends InsightIntentExecutor {
  onExecuteInUIAbilityForegroundMode(name: string, param: Record<string, Object>,
    pageLoader: window.WindowStage): Promise<insightIntent.ExecuteResult> {
    if (name !== JUMP_FUNCTION_PAGE) {
      return Promise.resolve(makeResult(-1, 'unknown intent'));
    }
    let pageId: string = '';
    if (param !== undefined && param !== null) {
      const raw: Object | undefined = param['pageId'];
      if (raw !== undefined) {
        pageId = String(raw);
      }
    }
    let target: string = '';
    if (pageId === 'quote' || pageId === 'task' || pageId === 'think' || pageId === 'growth') {
      // 录入弹层：与通知 / 快捷方式同一目标值（见 NotifyLaunch.SHEETS）
      target = pageId;
    } else if (pageId === 'today') {
      target = 'go_today';
    } else if (pageId === 'reader') {
      target = 'go_reader';
    }
    if (target.length === 0) {
      return Promise.resolve(makeResult(-1, 'unknown pageId'));
    }
    stashNotifySheet(target);
    return Promise.resolve(makeResult(0, 'Intent execute success'));
  }
}
