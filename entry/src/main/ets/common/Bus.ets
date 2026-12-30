/**
 * 轻量状态总线
 *
 * 两层用途：
 * 1. dbRevision —— 任一页面写库后 bump，其他页面用 @StorageLink + @Watch 重拉数据
 * 2. ui* —— 跨页面参数与 UI 状态（tab、录入弹层、二级页类型、计划日期）
 *
 * 导航动作走系统页面栈：openSub / openSearch = pushUrl，closeSub / closeSearch = back。
 * 系统返回键与侧滑返回由系统逐层 pop，不再靠单页条件渲染覆盖层（见 AGENTS.md 第 4 节）。
 *
 * 全部走 AppStorage + UIContext，不引入第三方状态框架，页面之间不互相持有引用（项目规则 2）。
 */

import { router, Router, UIContext } from '@kit.ArkUI';

export const REV_KEY: string = 'dbRevision';

export const TAB_KEY: string = 'uiTab';
export const PANE_KEY: string = 'uiTodoPane';
/** 语录页当前分类：和待办分段一样记住上次选择，横滑切换也走这里 */
export const QUOTE_CHIP_KEY: string = 'uiQuoteChip';
export const SHEET_KEY: string = 'uiSheet';
export const EDIT_KEY: string = 'uiEditId';
export const SUB_KEY: string = 'uiSub';
export const QUOTE_KEY: string = 'uiQuoteId';
export const PLAN_DATE_KEY: string = 'uiPlanDate';
/** 待办页待思分段当前看哪一栏：open（在想的）/ archived（想明白的） */
export const THINK_VIEW_KEY: string = 'uiThinkView';
/** 语录页是否停在「摘录」入口（今日页点旧摘录时直接切过去） */
export const QUOTE_EXCERPT_KEY: string = 'uiQuoteExcerpt';
/** 外部入口（桌面「今日一句」卡片）要打开哪条语录：写 id 后切到语录页，语录页消费并清空 */
export const QUOTE_PENDING_KEY: string = 'uiQuotePending';
/**
 * 从摘录跳回原文的锚点，值为 "bookId|chapter|paraIndex"。
 * 拼成字符串而不是塞对象：AppStorage 存对象要额外处理序列化，
 * 三个短值一条字符串最省事，阅读页读完即清。
 */
export const EXCERPT_JUMP_KEY: string = 'uiExcerptJump';
/** 合上书收尾页要打开哪本书；由 openBookClose 写入后压页 */
export const CLOSE_BOOK_KEY: string = 'uiCloseBookId';
/** 目录页要打开哪本书、当时读到哪一章（高亮用） */
export const CATALOG_BOOK_KEY: string = 'uiCatalogBook';
export const CATALOG_CURRENT_KEY: string = 'uiCatalogCurrent';
/**
 * 目录页点某一条后跳回正文：写 spineIndex + domPos，再 back 回阅读页；
 * 阅读页 onPageShow 读到后消费并清成 -1 / ''。
 */
export const CATALOG_JUMP_SPINE_KEY: string = 'uiCatalogJumpSpine';
export const CATALOG_JUMP_DOM_KEY: string = 'uiCatalogJumpDom';
/** 主题聚合页参数：空串 = 主题列表，主题 id = 该主题下的句子；不清空是为了 pop 动画不闪白 */
export const THEME_KEY: string = 'uiThemeKey';

/**
 * 页面栈入口。
 * 静态 router.pushUrl 自 API 18 起废弃，本工程 compatibleSdkVersion 是 24，
 * 所以统一走官方推荐的 UIContext.getRouter()；router 在这里只用于 RouterOptions 类型。
 * 主页面在 onPageShow 里挂一次 UIContext，之后所有页面共用同一个上下文。
 */
let uiContext: UIContext | undefined = undefined;

export function attachUiContext(ctx: UIContext): void {
  uiContext = ctx;
}

function pushPage(url: string): void {
  if (uiContext === undefined) {
    return;
  }
  const options: router.RouterOptions = { url: url };
  uiContext.getRouter().pushUrl(options).catch(() => {
    // 跳转失败就留在当前页，不阻断用户操作
  });
}

function popPage(): void {
  if (uiContext === undefined) {
    return;
  }
  uiContext.getRouter().back();
}

/** 在 Index 启动时调用一次，保证所有 @StorageLink 的 key 都已存在 */
export function ensureUiState(): void {
  const rev: number | undefined = AppStorage.get<number>(REV_KEY);
  if (rev === undefined) {
    AppStorage.setOrCreate<number>(REV_KEY, 0);
  }
  AppStorage.setOrCreate<number>(TAB_KEY, 0);
  AppStorage.setOrCreate<string>(PANE_KEY, 'today');
  AppStorage.setOrCreate<string>(QUOTE_CHIP_KEY, '全部');
  AppStorage.setOrCreate<string>(SHEET_KEY, '');
  AppStorage.setOrCreate<string>(EDIT_KEY, '');
  AppStorage.setOrCreate<string>(SUB_KEY, '');
  AppStorage.setOrCreate<string>(QUOTE_KEY, '');
  AppStorage.setOrCreate<string>(PLAN_DATE_KEY, '');
  AppStorage.setOrCreate<string>(EXCERPT_JUMP_KEY, '');
  AppStorage.setOrCreate<string>(CLOSE_BOOK_KEY, '');
  AppStorage.setOrCreate<string>(CATALOG_BOOK_KEY, '');
  AppStorage.setOrCreate<number>(CATALOG_CURRENT_KEY, 0);
  AppStorage.setOrCreate<number>(CATALOG_JUMP_SPINE_KEY, -1);
  AppStorage.setOrCreate<string>(CATALOG_JUMP_DOM_KEY, '');
  AppStorage.setOrCreate<string>(THEME_KEY, '');
  AppStorage.setOrCreate<string>(THINK_VIEW_KEY, 'open');
  AppStorage.setOrCreate<boolean>(QUOTE_EXCERPT_KEY, false);
  AppStorage.setOrCreate<string>(QUOTE_PENDING_KEY, '');
}

export function bumpRevision(): void {
  let cur: number = 0;
  const got: number | undefined = AppStorage.get<number>(REV_KEY);
  if (got !== undefined) {
    cur = got;
  }
  AppStorage.setOrCreate<number>(REV_KEY, cur + 1);
}

export function switchTab(index: number): void {
  AppStorage.setOrCreate<number>(TAB_KEY, index);
}

export function setTodoPane(pane: string): void {
  AppStorage.setOrCreate<string>(PANE_KEY, pane);
}

/** 设置语录页分类；点 chip 和左右滑动都走这里 */
export function setQuoteChip(chip: string): void {
  AppStorage.setOrCreate<string>(QUOTE_CHIP_KEY, chip);
}

/** 待思分段切到「在想的 / 想明白的」；结案后自动落到「想明白的」，用户能看见结果 */
export function setThinkView(view: string): void {
  AppStorage.setOrCreate<string>(THINK_VIEW_KEY, view);
}

/** 点旧摘录：切到语录页并停在摘录入口 */
export function openQuoteExcerpts(): void {
  AppStorage.setOrCreate<boolean>(QUOTE_EXCERPT_KEY, true);
  switchTab(1);
}

/**
 * 外部入口（桌面「今日一句」卡片）点某条语录：写待打开 id 并切到语录页，
 * 由语录页挂载或监听标记后 push 详情；不在 Index 里直接 push 是为了避开
 * 「先 returnToHome 再 push」的页面栈时序。
 */
export function openQuoteFromOutside(id: string): void {
  AppStorage.setOrCreate<string>(QUOTE_PENDING_KEY, id);
  switchTab(1);
}

/**
 * 通知 / 桌面快捷方式带 sheet 拉起应用时，弹层只渲染在 Index 上。
 * 若用户当时停在设置 / 搜索 / 二级页 / 回顾 / 阅读，先把这些页弹回主页，
 * 否则弹层被压在下面，看起来像「点了没反应」。
 */
export function returnToHome(): void {
  if (uiContext === undefined) {
    return;
  }
  const stack = uiContext.getRouter();
  try {
    if (stack.getStackSize() > 1) {
      backToIndex(stack);
    }
  } catch (err) {
    // 回退失败不影响后面的弹层在首页打开
  }
}

function backToIndex(stack: Router): void {
  const options: router.RouterOptions = { url: 'pages/Index' };
  stack.back(options);
}

/** 搜索是独立页面，压入系统页面栈 */
export function openSearch(): void {
  pushPage('pages/SearchPage');
}

export function closeSearch(): void {
  popPage();
}

/** 微光回顾也是独立页面，系统返回键逐层 pop 回主页 / 搜索页 */
export function openGrowth(): void {
  pushPage('pages/GrowthPage');
}

export function closeGrowth(): void {
  popPage();
}

/** 设置页：独立页面压栈，系统返回键逐层 pop 回主页 */
export function openSettings(): void {
  pushPage('pages/SettingsPage');
}

export function closeSettings(): void {
  popPage();
}

/** sheet 类型：more / quote / task / think / mood / habit / event / plan_rule；空串表示关闭。新建入口，先清编辑目标 */
export function openSheet(type: string): void {
  AppStorage.setOrCreate<string>(EDIT_KEY, '');
  AppStorage.setOrCreate<string>(SHEET_KEY, type);
}

/**
 * 编辑模式打开录入弹层：EDIT_KEY 非空即编辑已有记录，空即新建。
 * 必须先写 EDIT_KEY 再写 SHEET_KEY，QuickSheet 挂载时才能读到。
 */
export function openEdit(kind: string, id: string): void {
  AppStorage.setOrCreate<string>(EDIT_KEY, id);
  AppStorage.setOrCreate<string>(SHEET_KEY, kind);
}

export function closeSheet(): void {
  AppStorage.setOrCreate<string>(SHEET_KEY, '');
  AppStorage.setOrCreate<string>(EDIT_KEY, '');
}

/**
 * 二级页：habits / mood / quote / reader。
 * 先把类型写进 AppStorage 当跨页面参数，再压入系统页面栈；
 * 不清空 SUB_KEY，避免返回时二级页在 pop 动画里闪成空白，下次 openSub 会覆盖。
 */
export function openSub(page: string): void {
  AppStorage.setOrCreate<string>(SUB_KEY, page);
  pushPage('pages/SubPage');
}

export function closeSub(): void {
  popPage();
}

/** 电子书阅读页：bookId 由调用方 setReaderBook 写入后跳转 */
export function openReaderPage(): void {
  pushPage('pages/ReaderPage');
}

/** 合上书收尾页：回看摘录、升格语录、写读后感、合上 */
export function openBookClose(bookId: string): void {
  AppStorage.setOrCreate<string>(CLOSE_BOOK_KEY, bookId);
  pushPage('pages/BookClosePage');
}

/** 独立目录页：从阅读页设置面板进入，返回键自然退回阅读页 */
export function openBookCatalog(bookId: string, currentChapter: number): void {
  AppStorage.setOrCreate<string>(CATALOG_BOOK_KEY, bookId);
  AppStorage.setOrCreate<number>(CATALOG_CURRENT_KEY, currentChapter);
  // 进目录页前清掉上一次的跳转信号，避免误跳
  AppStorage.setOrCreate<number>(CATALOG_JUMP_SPINE_KEY, -1);
  AppStorage.setOrCreate<string>(CATALOG_JUMP_DOM_KEY, '');
  pushPage('pages/BookCatalogPage');
}

/** 目录页点条目：写跳转目标，调用方随后 back 回阅读页 */
export function setCatalogJump(spineIndex: number, domPos: string): void {
  AppStorage.setOrCreate<number>(CATALOG_JUMP_SPINE_KEY, spineIndex);
  AppStorage.setOrCreate<string>(CATALOG_JUMP_DOM_KEY, domPos);
}

/** 主题聚合页（列表）：由语录页 / 搜索页进入，独立页面压入系统页面栈 */
export function openThemes(): void {
  AppStorage.setOrCreate<string>(THEME_KEY, '');
  pushPage('pages/ThemePage');
}

/** 某个主题下的句子：从主题列表再压一层 ThemePage，系统返回自然回列表 */
export function openTheme(id: string): void {
  AppStorage.setOrCreate<string>(THEME_KEY, id);
  pushPage('pages/ThemePage');
}

export function openQuote(id: string): void {
  AppStorage.setOrCreate<string>(QUOTE_KEY, id);
  openSub('quote');
}

/**
 * 从摘录跳回原文：先写锚点再压页面栈。
 * chapter / paraIndex 由摘录带出来，阅读页据此把书打开在那一段上。
 */
export function openExcerptSource(bookId: string, chapter: number, paraIndex: number): void {
  AppStorage.setOrCreate<string>(EXCERPT_JUMP_KEY, `${bookId}|${chapter}|${paraIndex}`);
  pushPage('pages/ReaderPage');
}

/** 阅读页读完锚点就清掉，避免下次正常打开书还跳回旧摘录位置 */
export function clearExcerptJump(): void {
  AppStorage.setOrCreate<string>(EXCERPT_JUMP_KEY, '');
}

/** 计划页选中的日期；新增日程要落到这一天，而不是永远落到今天 */
export function setPlanDate(date: string): void {
  AppStorage.setOrCreate<string>(PLAN_DATE_KEY, date);
}

/**
 * 锁屏页：独立页面压栈，系统返回键在 LockPage 内被吞掉。
 * lockShown 只防「一次回前台重复 push」，不做持久化；锁屏页卸载时清掉。
 */
let lockShown: boolean = false;

export function openLock(): void {
  if (lockShown) {
    return;
  }
  lockShown = true;
  pushPage('pages/LockPage');
}

export function onLockShown(): void {
  lockShown = true;
}

export function onLockGone(): void {
  lockShown = false;
}

/**
 * 任意页面回到前台时调用：应用已锁就把锁屏页压到当前页之上。
 * 二级页（设置 / 搜索 / 二级页 / 回顾 / 阅读）的 onPageShow 不会触发 Index.onPageShow，
 * 所以每页都要查一次，否则停在二级页时切后台再回来不会上锁。
 */
export function guardLock(): void {
  if (AppStorage.get<boolean>('appLocked') === true) {
    openLock();
  }
}
