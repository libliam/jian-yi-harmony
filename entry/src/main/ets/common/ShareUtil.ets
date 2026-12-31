/**
 * 单条内容的系统分享：走系统分享面板发一条纯文本。
 * 用户取消 / 面板打不开都只记日志，不抛错打扰界面。
 */

import { common } from '@kit.AbilityKit';
import { systemShare } from '@kit.ShareKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'JianYiShare';

export async function shareText(ctx: common.UIAbilityContext, content: string, title: string): Promise<void> {
  try {
    const record: systemShare.SharedRecord = {
      utd: 'general.text',
      content: content,
      title: title
    };
    const data: systemShare.SharedData = new systemShare.SharedData(record);
    const controller: systemShare.ShareController = new systemShare.ShareController(data);
    await controller.show(ctx, {
      selectionMode: systemShare.SelectionMode.SINGLE,
      previewMode: systemShare.SharePreviewMode.DEFAULT
    });
  } catch (err) {
    hilog.warn(DOMAIN, TAG, 'shareText failed: %{public}s', JSON.stringify(err as BusinessError));
  }
}
