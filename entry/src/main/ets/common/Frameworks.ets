/**
 * 思维框架提问卡（P1-5 · 第一批 3 个框架）
 *
 * 设计取舍见 docs/后续迭代规划.md 第 4 节：
 * - 不做资料库、不放原书段落 / 图表 / 封面 / 商标，只留「自己重写的问题」；
 * - 框架不是拿来读的，是回看与思考时的脚手架：答完直接存成一条手记；
 * - 每个框架一屏读完、3–5 问、可跳过，不落新表、不记录「用过哪个框架」。
 * 新增框架时只改本文件：把问题写成能自问的句子，并写清出处署名。
 */

export interface FrameworkDef {
  id: string;
  name: string;
  /** 出处署名（必须写，不能暗示官方 / 认证 / 课程） */
  source: string;
  /** 一句适用场景，放在问题上方 */
  scene: string;
  questions: string[];
}

export const FRAMEWORKS: FrameworkDef[] = [
  {
    id: 'feynman',
    name: '费曼四问',
    source: '源自费曼的学习观，后人整理为「费曼学习法」',
    scene: '学到一个新概念，试着用自己的话讲清楚',
    questions: [
      '如果讲给一个完全不懂的人听，我会怎么用一句话说清它？',
      '哪一步我会卡住、只能用术语糊过去？',
      '卡住的地方，回去查什么能补上？',
      '能不能举一个我自己生活里的例子？'
    ]
  },
  {
    id: 'grow',
    name: 'GROW 四问',
    source: '参考 Whitmore《Coaching for Performance》',
    scene: '面对一个想推进的目标，或者一件卡住的事',
    questions: [
      '这次我真正想要的结果是什么？',
      '现在实际是什么状况？哪些是事实、哪些是我的判断？',
      '我有哪几种做法？还有没有没想到的？',
      '下一步我愿意做的最小一件事是什么？什么时候做？'
    ]
  },
  {
    id: 'review',
    name: '复盘四问',
    source: '常见的复盘四问，无单一出处',
    scene: '一件事做完后，回头看看',
    questions: [
      '发生了什么？只写事实。',
      '哪件事做对了？为什么有效？',
      '哪件事本可以不同？',
      '下次再做，先改哪一条？'
    ]
  }
];

/** 按 id 取框架；找不到回退第一个，避免 AppStorage 里残留旧 id 时白屏 */
export function frameworkOf(id: string): FrameworkDef {
  for (let i: number = 0; i < FRAMEWORKS.length; i++) {
    if (FRAMEWORKS[i].id === id) {
      return FRAMEWORKS[i];
    }
  }
  return FRAMEWORKS[0];
}

/**
 * 把一个想法 + 各问的回答排成一条手记正文。
 * 版面朴素：先回显原想法，再逐问逐答，末尾一行出处；空回答的题直接略过。
 */
export function buildFrameworkNote(fw: FrameworkDef, thought: string, answers: string[]): string {
  const lines: string[] = [];
  lines.push(`用「${fw.name}」想一件事`);
  const origin: string = thought.trim();
  if (origin.length > 0) {
    lines.push(`当时写的是：${origin}`);
  }
  lines.push('');
  for (let i: number = 0; i < fw.questions.length; i++) {
    const ans: string = i < answers.length ? answers[i].trim() : '';
    if (ans.length === 0) {
      continue;
    }
    lines.push(`问：${fw.questions[i]}`);
    lines.push(`答：${ans}`);
    lines.push('');
  }
  lines.push(`—— ${fw.name} · ${fw.source}`);
  return lines.join('\n');
}
