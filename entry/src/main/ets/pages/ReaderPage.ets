/**
 * 简忆 · 电子书阅读页（独立 @Entry，系统返回键逐层回退）
 *
 * 用 Reader Kit 的 ReadPageComponent 渲染正文：
 * 组件 readerCallback 拿到 controller → init(context) → registerBookParser(handler)
 * → setPageConfig(纸墨主题) → startPlay(spineIndex, domPos) 续读。
 * pageShow 回调记录当前章节 / DOM 位置，节流回写 book 表（进度用章节占比近似）。
 *
 * 两条容易踩的排版规则：
 * 1. viewPortWidth/Height 必须下发**真实像素**。写死 720×1280 时，阅读器按
 *    「真实宽度 / 视口宽度」把整页再放大一次（1260/720 ≈ 1.75），字号 18 会渲成约 110px，
 *    表现为「一进去字特别大、一屏只有六七个字」。视口给真实像素后比例是 1，fontSize 与 vp 等效。
 * 2. flipMode 的取值是字符串 '0'（仿真）/ '1'（横滑），写 'horizontal' 之类的词是不生效的。
 *
 * 「上下滑动」不在 Reader Kit 的公开能力里（官方只有仿真 / 横滑两种），所以由本页自带的
 * 滚动阅读视图实现：按章取 spine 内容 → common/BookHtml.ets 解析成「块 + 样式段」
 * （标题 / 段落 / 引用 / 列表 / 分隔线 / 插图，保留加粗、斜体、缩进、对齐等常见格式）
 * → 段落级 List 渲染。纯文本读数偏差大、图片丢失的老做法已废弃。
 *
 * 为什么按段落而不是按章切 List：摘录要能「跳回原文那一段」。
 * 章级 List 只能滚到章首，用户还得自己找；段落级可以直接滚到那一段并高亮。
 *
 * 长按选中文字也只在自绘的段落 Text 上能做（原生分页组件不暴露选中内容），
 * 选中后弹「摘录」→ 原文 + 感悟存一条，语录页的「摘录」分段统一管理。
 *
 * 交互：顶部只留返回 + 书名；点正文**中间三分之一高度**弹出设置面板（目录 / 阅读目的 / 字号 / 行距 / 翻页 / 底色）。
 * 设置落 Preferences，退出重进保持（common/ReaderPrefs.ets）。
 * 目录在独立页面 pages/BookCatalogPage（可标重点、看页码、跳章），设置面板第一行进入。
 * 每本书的阅读目的存 book.purpose：进书时先弹出目的卡提醒一次，设置面板里随时可改。
 */

import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { ReadPageComponent, readerCore } from '@kit.ReaderKit';
import { bookParser } from '@kit.ReaderKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { C, S, SERIF } from '../common/Theme';
import {
  attachUiContext, bumpRevision, clearExcerptJump, EXCERPT_JUMP_KEY, guardLock,
  openBookClose, openBookCatalog, CATALOG_JUMP_SPINE_KEY, CATALOG_JUMP_DOM_KEY
} from '../common/Bus';
import { handlerFor, bookFileExists } from '../common/BookImport';
import { parseChapterHtml, resolveImagePaths, RichBlock, TextRun } from '../common/BookHtml';
import { CatalogEntry, catalogFromHandler, setCatalogSession } from '../common/BookCatalog';
import { getBook, setBookPurpose, updateProgress } from '../db/BookRepo';
import { BookRow } from '../db/Models';
import { addExcerpt } from '../db/ExcerptRepo';
import {
  ReaderPrefs, loadReaderPrefs, saveReaderPrefs,
  FONT_MIN, FONT_MAX, FLIP_SIM, FLIP_SLIDE, FLIP_SCROLL,
  LINE_TIGHT, LINE_NORMAL, LINE_LOOSE,
  INSET_NONE, INSET_MEDIUM, INSET_LARGE
} from '../common/ReaderPrefs';

const READER_BOOK_KEY: string = 'uiReaderBook';
const TAG: string = 'ReaderPage';
/** 中间这条用于「点一下开设置」：只占屏幕高度的中间三分之一，上下仍留给阅读器翻页 */
const CENTER_HEIGHT: string = '34%';
const CENTER_WIDTH: string = '100%';
/** 滚动列表顶部那块「前面还有 N 章」的占位块 key，chapter = -1 */
const HEAD_KEY: string = 'head';

/**
 * 设置面板里的选项与数值块必须按引用传参（对象字面量）。
 * @Builder 按值传参时参数在首次渲染就被捕获，点了选项样式不会变（AGENTS.md 3.10）。
 */
interface ChipItem {
  label: string;
  active: boolean;
  onTap: () => void;
}

interface FontRowItem {
  size: number;
  night: boolean;
  canMinus: boolean;
  canPlus: boolean;
}

interface ImgSize {
  /** 原始像素宽 / 高 */
  w: number;
  h: number;
}

interface LineRowItem {
  line: number;
  night: boolean;
}

/**
 * 滚动阅读的一个段落。
 * 章还没取正文时，每章先放一个占位块（paraIndex = -1, loaded = false），
 * 取到正文后把它换成该章的全部段落块 —— 这样列表高度是渐进长出来的，
 * 不会等整本书解析完才显示。
 */
interface ParaBlock {
  /** 'c{chapter}-{paraIndex}'；占位块是 'c{chapter}-load' */
  key: string;
  chapter: number;
  /** 章内段落序号；-1 表示占位 */
  paraIndex: number;
  /** 纯文本（与 runs 拼接一致），摘录按它切选中原文 */
  text: string;
  loaded: boolean;
  /** 是不是本章第一段：段前多留一点空，视觉上当小节分隔 */
  chapterStart: boolean;
  /** 富文本：段落 / 标题 / 引用 / 列表项 / 分隔线 / 图片 */
  kind: string;
  runs: TextRun[];
  heading: number;
  align: string;
  /** 首行缩进（em） */
  indent: number;
  /** 段落基础字号倍数（标题 / CSS font-size） */
  size: number;
  imageSrc: string;
  /** 图片状态：0 非图片 / 1 加载中 / 2 就绪 / 3 失败 */
  imgState: number;
  /** 图片宽高比，Image 占位用 */
  aspect: number;
  /** 图片的原始像素宽度（判断小图标 / 装饰图用） */
  imgNatW: number;
  /** 图片声明的宽高（来自 HTML width/height 属性或 CSS） */
  imgWidth: number;
  imgWidthUnit: string;
  imgHeight: number;
  imgHeightUnit: string;
  /** 与前一块折叠后的段前间距（em，按基础字号折算） */
  spaceBefore: number;
}

/** 供列表页设置要打开的书 */
export function setReaderBook(id: string): void {
  AppStorage.setOrCreate<string>(READER_BOOK_KEY, id);
}

/** 占位 / 兜底块：富文本字段给默认值 */
function plainBlock(key: string, chapter: number, paraIndex: number, text: string,
  loaded: boolean, chapterStart: boolean): ParaBlock {
  const b: ParaBlock = {
    key: key, chapter: chapter, paraIndex: paraIndex, text: text, loaded: loaded,
    chapterStart: chapterStart, kind: 'p', runs: [], heading: 0, align: 'justify',
    indent: 0, size: 1, imageSrc: '', imgState: 0, aspect: 0, imgNatW: 0,
    imgWidth: 0, imgWidthUnit: '', imgHeight: 0, imgHeightUnit: '', spaceBefore: 0
  };
  return b;
}

@Entry
@Component
struct ReaderPage {
  @State title: string = '阅读';
  @State author: string = '';
  @State loadError: string = '';
  @State ready: boolean = false;
  @State fontSize: number = 16;
  @State lineHeight: number = LINE_NORMAL;
  @State flipMode: string = FLIP_SLIDE;
  @State nightMode: boolean = false;
  /** 页边距：原生分页把正文上下让给页眉页脚，裁剪量见 ReaderPrefs 说明 */
  @State pageInset: number = INSET_MEDIUM;
  @State settingShown: boolean = false;
  /** 本书阅读目的（book.purpose），空表示还没写 */
  @State purpose: string = '';
  /** 进书时的目的提醒卡：每次新打开这本书弹一次，改完 / 关闭后本次不再出现 */
  @State purposeIntroShown: boolean = false;
  /** 阅读目的编辑弹层 */
  @State purposeShown: boolean = false;
  @State purposeDraft: string = '';
  @State purposeBusy: boolean = false;
  /** 目录：构建一次供设置面板显示节数，并作为目录页的快照来源 */
  @State catalog: CatalogEntry[] = [];
  /** 排版视口（真实像素），由正文区的实际尺寸换算，比例才能是 1 */
  @State viewW: number = 0;
  @State viewH: number = 0;
  /** 当前章节：分页模式由 pageShow 更新，滚动模式由 onScrollIndex 更新，目录据此高亮 */
  @State currentChapter: number = 0;
  /** 滚动阅读的段落列表与就绪状态 */
  @State blocks: ParaBlock[] = [];
  @State scrollReady: boolean = false;
  /**
   * List 的初始下标。切到滚动模式时第 start 章的第一段下标恰好等于 start
   * （前面 0..start-1 各只占一个占位块），所以这里直接给章节号。
   * 用 initialIndex 而不是 scrollToIndex：后者在列表首次布局完成前会静默失败。
   */
  @State scrollInitial: number = 0;
  /** 本次滚动阅读的起始章，用来判断「用户到底有没有动过」，没动就不覆盖进度 */
  private enterChapter: number = -1;
  /** 滚动列表从哪一章开始铺（之前的章合并成顶部一块提示） */
  private startChapter: number = 0;
  /** 总章数，进度按章节占比算 */
  @State spineTotal: number = 0;
  /** 从摘录跳回来时要定位的段：定位完成后高亮，离开页面即失效 */
  @State highlightKey: string = '';
  private scrollScroller: Scroller = new Scroller();
  private loadingChapters: Set<number> = new Set();
  /** 滚动阅读里已解码的插图，key 是段落块 key（行内图是「块key#第几段」）；退出 / 重建列表时释放 */
  private images: Map<string, image.PixelMap> = new Map();
  private imageLoading: Set<string> = new Set();
  /** 行内图片的原始尺寸与加载失败标记（不放进 @State，靠替换 blocks 触发重画） */
  private inlineSizes: Map<string, ImgSize> = new Map();
  private brokenInline: Set<string> = new Set();

  // ---------- 摘录 ----------
  @State excerptShown: boolean = false;
  /** 面板里展示的原文、所在位置、感悟草稿 */
  @State excerptQuote: string = '';
  @State excerptNote: string = '';
  @State excerptChapter: number = 0;
  @State excerptPara: number = 0;
  /** 刚选中的那段；面板打开前先放这里，复制也读它 */
  private pendingQuote: string = '';
  private pendingChapter: number = 0;
  private pendingPara: number = 0;
  /**
   * 菜单显示期间不接受新的选择变化。
   *
   * 点菜单项时手指会落回正文，`onTextSelectionChange` 会把选中范围重置成点击位置
   * 附近的一两个字。那不是用户的新意图，用这个开关挡住。
   */
  private menuVisible: boolean = false;
  /**
   * 每段落一个 TextController，只为了能主动关掉选择菜单。
   * bindSelectionMenu 弹的是独立浮层，点完我们的菜单项它自己不会收，
   * 会跟摘录面板叠在一起；closeSelectionMenu 是唯一能从代码里收回来的口子。
   */
  private textCtrls: Map<string, TextController> = new Map<string, TextController>();
  /** 正文当前是否有选中 —— 用来区分「点空白取消选择」和「点正文叫设置」 */
  private hasSelection: boolean = false;
  /** 上次选中变化的时间戳，同上，判断这次点击是不是在取消选择 */
  private lastSelAt: number = 0;
  /** 正文按下时的位置与时间，用来在 onTouch 里自己判断「这是一次点击」 */
  private downAt: number = 0;
  private downX: number = 0;
  private downY: number = 0;
  private controller: readerCore.ReaderComponentController =
    new readerCore.ReaderComponentController();
  private handler: bookParser.BookParserHandler | null = null;
  private book: BookRow | null = null;
  private started: boolean = false;
  private lastSaveAt: number = 0;
  /** 上次写进库的章节，用来判断「章节真的变了」而不是同章内翻页 */
  private lastChapterSaved: number = -1;
  /**
   * 从摘录跳回时会临时切到上下滑动（只有它能定位到具体段落），
   * 这个标记保证这次临时选择不被写进设置 —— 否则用户的翻页方式被悄悄改掉。
   */
  private jumpedFromExcerpt: boolean = false;
  private restoreFlip: string = FLIP_SLIDE;

  async aboutToAppear(): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
    // 先读设置：排版参数要在第一次 setPageConfig 之前就位，否则会先按默认值排一遍再跳变
    try {
      const prefs: ReaderPrefs = await loadReaderPrefs(context);
      this.fontSize = prefs.fontSize;
      this.lineHeight = prefs.lineHeight;
      this.flipMode = prefs.flipMode;
      this.nightMode = prefs.night;
      this.pageInset = prefs.pageInset;
    } catch (err) {
      // 读设置失败就用默认值，不影响打开书
    }

    // 摘录跳回：锚点是 "bookId|chapter|paraIndex"。读完立刻清掉，
    // 否则下次正常打开书还会被拉回旧摘录的位置。
    let jumpBook: string = '';
    let jumpChapter: number = -1;
    let jumpPara: number = -1;
    const anchor: string = AppStorage.get<string>(EXCERPT_JUMP_KEY) ?? '';
    if (anchor.length > 0) {
      const parts: string[] = anchor.split('|');
      if (parts.length === 3) {
        jumpBook = parts[0];
        jumpChapter = Number(parts[1]);
        jumpPara = Number(parts[2]);
      }
      clearExcerptJump();
    }

    const id: string = jumpBook.length > 0
      ? jumpBook
      : (AppStorage.get<string>(READER_BOOK_KEY) ?? '');
    if (id.length === 0) {
      this.loadError = '没有指定要读的书。';
      return;
    }
    try {
      this.book = await getBook(id);
      if (this.book === null) {
        this.loadError = '这本书不在书架上了。';
        return;
      }
      this.title = this.book.title;
      this.author = this.book.author ?? '佚名';
      const savedPurpose: string | null = (this.book as BookRow).purpose;
      this.purpose = savedPurpose !== null ? savedPurpose : '';
      // 每次新打开一本书，先想起为什么读它；从摘录跳回原文时不拦（直奔那一段）
      if (this.purpose.length > 0 && jumpChapter < 0) {
        this.purposeIntroShown = true;
      }
      // 回原文只能精确到段，而「精确滚到某一段」只有自绘的滚动阅读做得到，
      // 所以这一次临时用上下滑动打开；不改持久化设置，退出后仍是你自己的翻页方式。
      if (jumpChapter >= 0) {
        this.restoreFlip = this.flipMode;
        this.jumpedFromExcerpt = true;
        this.flipMode = FLIP_SCROLL;
        this.currentChapter = jumpChapter;
      } else {
        this.currentChapter = this.book.lastChapter;
      }
      // 示例书 / 无正文文件的记录：给明确提示，不让阅读器抛异常
      if (this.book.filePath === null || this.book.filePath.length === 0) {
        this.loadError = '这本书没有正文文件。请导入本地电子书后阅读。';
        return;
      }
      // 正文是导入时复制到应用沙箱的；卸载重装 / 清除数据会删掉它，备份 JSON 也不含正文
      if (!bookFileExists(this.book)) {
        this.loadError = '这本书的正文文件已经不在这台设备上了（卸载重装或清除数据会删掉导入的电子书）。回到书架点一下这本书，选一次电子书重新导入，进度和摘录都会接着用。';
        return;
      }
      this.handler = await handlerFor(this.book);
      if (this.handler === null) {
        this.loadError = '正文解析失败：文件可能已损坏或格式不支持。';
        return;
      }
      this.buildCatalog();
      this.ready = true;
      // 上次就是上下滚动：直接按老位置铺开，不用等阅读器组件
      if (this.isScrollMode()) {
        await this.prepareScroll(jumpChapter, jumpPara);
      }
    } catch (err) {
      this.loadError = '打开失败，请重试。';
    }
  }

  onPageShow(): void {
    attachUiContext(this.getUIContext());
    guardLock();
    // 从目录页点某一条回来：消费跳转信号，跳到那一章（之后清掉，避免下次误跳）
    const jumpSpine: number = AppStorage.get<number>(CATALOG_JUMP_SPINE_KEY) ?? -1;
    if (jumpSpine >= 0 && this.ready) {
      const jumpDom: string = AppStorage.get<string>(CATALOG_JUMP_DOM_KEY) ?? '';
      AppStorage.setOrCreate<number>(CATALOG_JUMP_SPINE_KEY, -1);
      AppStorage.setOrCreate<string>(CATALOG_JUMP_DOM_KEY, '');
      this.jumpToChapter(jumpSpine, jumpDom);
    }
  }

  /** 系统返回键：先关弹层，没弹层才让系统 pop 回上一页 */
  onBackPress(): boolean {
    if (this.excerptShown) {
      this.excerptShown = false;
      return true;
    }
    if (this.purposeShown) {
      this.purposeShown = false;
      return true;
    }
    if (this.purposeIntroShown) {
      this.purposeIntroShown = false;
      return true;
    }
    if (this.settingShown) {
      this.settingShown = false;
      return true;
    }
    return false;
  }

  /** 退出阅读页必须释放 Reader Kit 占用的书资源，否则二次进入会黑屏 */
  aboutToDisappear(): void {
    this.releaseImages();
    // 滚动模式的进度只在 onScrollIndex 里节流写，退出前补一次；
    // 但如果用户压根没动过（还停在进页面那一章），就别写 —— 否则会把别的模式留下的进度改小
    if (this.book !== null && this.isScrollMode() && this.spineTotal > 0
      && this.enterChapter >= 0 && this.currentChapter !== this.enterChapter) {
      const percent: number = Math.min(1, (this.currentChapter + 1) / this.spineTotal);
      updateProgress((this.book as BookRow).id, this.currentChapter, 0, percent).catch(() => {
        // 退出时写失败不阻断返回
      });
    }
    this.controller.off('pageShow');
    try {
      this.controller.releaseBook();
    } catch (e) {
      // 未 startsPlay 时 release 可能抛错，忽略即可
    }
    this.started = false;
  }

  private isScrollMode(): boolean {
    return this.flipMode === FLIP_SCROLL;
  }

  /** 正文区尺寸变化 → 换算成像素视口重新下发；首次量到尺寸前不下发，避免按 720 那套旧值排一遍 */
  private onReaderArea(width: number, height: number): void {
    if (width <= 0 || height <= 0) {
      return;
    }
    let wPx: number = 0;
    let hPx: number = 0;
    try {
      wPx = Math.round(this.getUIContext().vp2px(width));
      hPx = Math.round(this.getUIContext().vp2px(height));
    } catch (err) {
      return;
    }
    if (Math.abs(wPx - this.viewW) < 2 && Math.abs(hPx - this.viewH) < 2) {
      return;
    }
    this.viewW = wPx;
    this.viewH = hPx;
    if (this.started) {
      this.applySetting();
    }
  }

  /** 设置变更实时下发给阅读器，无需重启 startPlay；滚动模式自绘，不需要下发 */
  private applySetting(): void {
    if (!this.started || this.isScrollMode()) {
      return;
    }
    try {
      this.controller.setPageConfig(this.pageConfig());
    } catch (e) {
      hilog.warn(0x0000, TAG, 'setPageConfig failed');
    }
  }

  /**
   * 弹层内容的最大高度（vp）：横屏等矮屏下面板不能被顶出屏幕，
   * 超出的部分内部滚动、主操作按钮始终可见。
   */
  private sheetMaxH(): number {
    if (this.viewH <= 0) {
      return 420;
    }
    try {
      return Math.max(160, Math.round(this.getUIContext().px2vp(this.viewH)) - 48);
    } catch (err) {
      return 420;
    }
  }

  /** 阅读组件高度：比正文区高 2×inset，多出来的上下两段用来放被顶出去的页眉页脚 */
  private readerHeight(): string {
    if (this.pageInset === INSET_NONE) {
      return '100%';
    }
    return `calc(100% + ${this.pageInset * 2}vp)`;
  }

  /** 页边距换算成像素：视口高度要用 px，组件尺寸用 vp，两处都从这里取 */
  private insetPx(): number {
    if (this.pageInset === INSET_NONE) {
      return 0;
    }
    try {
      return Math.round(this.getUIContext().vp2px(this.pageInset)) * 2;
    } catch (err) {
      return 0;
    }
  }

  /** 纸墨主题排版，颜色与 Theme.ets / color.json 三处对应 */
  private pageConfig(): readerCore.ReaderSetting {
    const config: readerCore.ReaderSetting = {
      fontName: 'serif',
      fontSize: this.fontSize,
      fontWeight: 400,
      fontColor: this.nightMode ? '#D8D2C4' : C.ink,
      fontPath: '',
      lineHeight: this.lineHeight,
      nightMode: this.nightMode,
      themeColor: this.nightMode ? '#1C1B19' : C.paper,
      themeBgImg: '',
      // 滚动模式是自绘的，这里回退成横滑，避免把自有标识发给 Reader Kit
      flipMode: this.isScrollMode() ? FLIP_SLIDE : this.flipMode,
      scaledDensity: 1,
      viewPortWidth: this.viewW > 0 ? this.viewW : 1080,
      // 组件被加高了 2×inset（把页眉页脚顶出可视区），视口同步加高，
      // 这样「组件像素 / 视口像素」仍是 1，字号与行距不会被拉伸。
      viewPortHeight: this.viewH > 0 ? this.viewH + this.insetPx() : 1920
    };
    return config;
  }

  /** ReadPageComponent 初始化完成后的回调：装配控制器并续读 */
  private onReaderReady = (err: BusinessError, ctrl: readerCore.ReaderComponentController): void => {
    if (err !== undefined && err.code !== 0) {
      this.loadError = '阅读器初始化失败。';
      return;
    }
    // 滚动模式下也要初始化：组件常驻，切回分页要能立刻用，不能等到重建才 init
    if (this.started || this.handler === null || this.book === null) {
      return;
    }
    this.started = true;
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    try {
      // init 是异步的，但回调链里按序调用即可；Reader Kit 内部保证顺序
      ctrl.init(ctx).then(() => {
        ctrl.registerBookParser(this.handler as bookParser.BookParserHandler);
        ctrl.setPageConfig(this.pageConfig());
        // 从滚动模式切回来时，用当前章而不是入库时的旧章节
        ctrl.startPlay(this.currentChapter, '');
        this.registerProgress(ctrl);
      }).catch(() => {
        this.started = false;
        this.loadError = '阅读器启动失败。';
      });
    } catch (e) {
      this.started = false;
      this.loadError = '阅读器启动失败。';
    }
  };

  /** pageShow 回调节流写进度：章节 index + DOM 位置，章节占比近似 percent */
  private registerProgress(ctrl: readerCore.ReaderComponentController): void {
    const total: number = this.handler === null ? 0 : (this.handler as bookParser.BookParserHandler).getSpineList().length;
    ctrl.off('pageShow');
    ctrl.on('pageShow', (info: readerCore.PageDataInfo): void => {
      if (info.state !== readerCore.PageState.PAGE_ON_SHOW || this.book === null) {
        return;
      }
      if (this.isScrollMode()) {
        return; // 滚动模式下页码由 onScrollIndex 维护，别被隐藏的阅读器改回去
      }
      this.currentChapter = info.resourceIndex;
      const now: number = Date.now();
      const chapter: number = info.resourceIndex;
      // 章节一变就写，只对「同一章内翻页」节流。
      // 以前一刀切节流 1.5s，退出得快时最后那个章节根本没落库，
      // 结果 book.last_chapter 一直是 0，别的模式只能从书首重新找位置。
      if (chapter !== this.lastChapterSaved) {
        this.lastChapterSaved = chapter;
        this.lastSaveAt = now;
        const percent: number = total > 0 ? Math.min(1, (chapter + 1) / total) : (this.book as BookRow).percent;
        updateProgress((this.book as BookRow).id, chapter, info.pageOffset, percent).catch(() => {
          // 进度写失败不影响阅读
        });
        return;
      }
      if (now - this.lastSaveAt < 1500) {
        return; // 同一章内连续翻页，节流
      }
      this.lastSaveAt = now;
      const percentNow: number = total > 0 ? Math.min(1, (chapter + 1) / total) : (this.book as BookRow).percent;
      updateProgress((this.book as BookRow).id, chapter, info.pageOffset, percentNow).catch(() => {
        // 进度写失败不影响阅读
      });
    });
  }

  // ---------- 目录 ----------

  /** 目录解析统一走 common/BookCatalog（与独立目录页共用同一套映射规则） */
  private buildCatalog(): void {
    if (this.handler === null) {
      return;
    }
    this.catalog = catalogFromHandler(this.handler);
  }

  /** 打开独立目录页：把当前目录与位置放进 session，目录页不用再开解析器 */
  private openCatalog(): void {
    if (this.book === null) {
      return;
    }
    const book: BookRow = this.book as BookRow;
    const total: number = book.totalPages > 0 ? book.totalPages : this.spineTotal;
    setCatalogSession({
      bookId: book.id,
      entries: this.catalog,
      currentChapter: this.currentChapter,
      totalPages: total
    });
    this.settingShown = false;
    openBookCatalog(book.id, this.currentChapter);
  }

  /** 目录页点条目回来后的跳章（分页走 startPlay，滚动走段落列表定位） */
  private jumpToChapter(spineIndex: number, domPos: string): void {
    if (spineIndex < 0) {
      return;
    }
    this.currentChapter = spineIndex;
    if (this.isScrollMode()) {
      if (spineIndex < this.startChapter) {
        // 目标章在列表上方（没铺出来），只能重建列表从那一章开始
        this.prepareScroll(-1, -1);
        this.saveScrollProgress(spineIndex);
        return;
      }
      // 先滚到该章的占位处（位置对），再让它在原地展开成段落，比等解析完再跳更跟手
      this.loadChapter(spineIndex);
      this.scrollToBlock(spineIndex, 0);
      this.saveScrollProgress(spineIndex);
      return;
    }
    if (!this.started) {
      return;
    }
    try {
      // startPlay 可用于跳转到指定位置；失败就停在当前页，不打断阅读
      this.controller.startPlay(spineIndex, domPos).catch(() => {
      });
    } catch (e) {
      hilog.warn(0x0000, TAG, 'startPlay for catalog jump failed');
    }
  }

  // ---------- 阅读目的 ----------

  /** 打开编辑弹层：关掉其它面板，避免目的弹层和设置卡叠在一起 */
  private openPurposeEdit(): void {
    this.purposeDraft = this.purpose;
    this.settingShown = false;
    this.purposeIntroShown = false;
    this.purposeShown = true;
  }

  /** 保存阅读目的（留空 = 清空）；存到 book.purpose，不阻断任何阅读操作 */
  private async savePurpose(): Promise<void> {
    if (this.purposeBusy || this.book === null) {
      return;
    }
    this.purposeBusy = true;
    const text: string = this.purposeDraft.trim();
    try {
      await setBookPurpose((this.book as BookRow).id, text.length > 0 ? text : null);
      this.purpose = text;
      this.purposeShown = false;
      bumpRevision();
      this.getUIContext().getPromptAction().showToast({
        message: text.length > 0 ? '已记下阅读目的' : '已清空阅读目的',
        duration: 1600
      });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({
        message: '保存失败，请重试',
        duration: 1600
      });
    }
    this.purposeBusy = false;
  }

  // ---------- 上下滚动阅读（段落级） ----------

  /**
   * 切到滚动模式：**不能 releaseBook**。
   * 释放后解析器内部的章节读取会一直挂起（页面表现为无限加载圈），
   * 所以这里让 ReadPageComponent 只是隐藏（visibility），controller 与解析器保持可用。
   */
  private enterScrollMode(): void {
    this.prepareScroll(this.currentChapter, -1);
  }

  /** 切回分页：收起滚动列表，并让阅读器跳到滚动时停留的章节 */
  private leaveScrollMode(): void {
    this.scrollReady = false;
    this.blocks = [];
    this.releaseImages();
    this.highlightKey = '';
    if (this.started) {
      try {
        this.controller.startPlay(this.currentChapter, '').catch(() => {
        });
      } catch (e) {
        // 跳章失败就停在原页，不打断阅读
      }
    }
  }

  /**
   * 建占位块（每章一个）→ 先加载目标章 → 其余章滚到附近再取。
   *
   * focusChapter >= 0 表示这次是「从摘录回原文」，要定位到那一段并高亮；
   * focusChapter < 0 是普通进入，停在当前章开头。
   */
  private async prepareScroll(focusChapter: number, focusPara: number): Promise<void> {
    if (this.handler === null) {
      return;
    }
    const total: number = this.handler.getSpineList().length;
    this.spineTotal = total;
    if (total === 0) {
      this.loadError = '这本书没有可阅读的章节。';
      return;
    }
    let start: number = focusChapter >= 0 ? focusChapter : this.currentChapter;
    if (start < 0) {
      start = 0;
    }
    // 旧版本可能把 last_chapter 留成 0（章节变了才写库是后来才改的）。
    // 这种时候用 percent 推一个近似章节，总比让人从封面重新翻一遍强。
    // 只在「首次进入」兜底：目录主动跳到第 0 章时不该被拽走。
    if (start === 0 && focusChapter < 0 && this.enterChapter < 0 && this.book !== null && total > 1) {
      const done: number = (this.book as BookRow).percent;
      if (done > 0.02) {
        const guess: number = Math.floor(done * total);
        if (guess > 0) {
          start = Math.min(total - 1, guess);
        }
      }
    }
    if (start >= total) {
      start = total - 1;
    }
    this.startChapter = start;
    this.currentChapter = start;
    this.enterChapter = start;
    // 必须在给 blocks 赋值之前设好：List 是这时候创建的，initialIndex 只在这时生效
    this.scrollInitial = start > 0 ? 1 : 0;

    /**
     * 只从当前章往后铺，前面所有章合并成一块提示。
     *
     * 为什么不给前面每一章都留占位块：占位块只有 90 高，真实章节动辄几千像素，
     * 按下标定位会算出一个严重偏小的偏移量，结果永远停在书的开头（踩过）。
     * 从当前章开始铺，initialIndex 指向的就是真正的当前位置，不依赖任何高度估算。
     */
    const shells: ParaBlock[] = [];
    if (start > 0) {
      shells.push(plainBlock(HEAD_KEY, -1, -1, '', false, false));
    }
    for (let i = start; i < total; i++) {
      shells.push(plainBlock(`c${i}-load`, i, -1, '', false, i > start));
    }
    this.releaseImages();
    this.blocks = shells;
    this.loadingChapters.clear();
    // 先让列表就位（每章显示自己的占位），再异步填正文，避免整页只有一个加载圈
    this.scrollReady = true;

    await this.loadChapter(start);
    if (focusChapter >= 0) {
      this.highlightKey = `c${focusChapter}-${focusPara}`;
    }
    // List 刚挂载时布局还没完成，此刻 scrollToIndex 会**静默失败**。
    // 正常进入靠 initialIndex 已经到位，这里主要是给「回原文」补一次精确定位。
    setTimeout(() => {
      if (focusChapter >= 0) {
        this.scrollToBlock(focusChapter, focusPara);
      }
    }, 90);
    if (focusChapter < 0 && start + 1 < total) {
      this.loadChapter(start + 1);
    }
  }

  /** 找某章占位块的下标；-1 表示该章已经展开成段落块了 */
  private shellIndex(chapter: number): number {
    const key: string = `c${chapter}-load`;
    for (let i = 0; i < this.blocks.length; i++) {
      if (this.blocks[i].key === key) {
        return i;
      }
    }
    return -1;
  }

  private async loadChapter(index: number): Promise<void> {
    if (this.handler === null || index < 0 || index >= this.spineTotal) {
      return;
    }
    // 没有占位块 = 这章已经展开过了（或正在展开），直接跳过
    if (this.shellIndex(index) < 0 || this.loadingChapters.has(index)) {
      return;
    }
    this.loadingChapters.add(index);
    try {
      const html: string = await (this.handler as bookParser.BookParserHandler).getSpineItemContent(index);
      // 外链样式表里通常写着段落缩进 / 段间距 / 标题字号 / 图片宽高，得一起读进来才像原书
      const extraCss: string = this.collectLinkedCss(index, html);
      const rich: RichBlock[] = parseChapterHtml(html, extraCss);
      const fresh: ParaBlock[] = [];
      let textIdx: number = 0;
      for (let j = 0; j < rich.length; j++) {
        const rb: RichBlock = rich[j];
        const isText: boolean = rb.kind !== 'image' && rb.kind !== 'hr';
        // 只有文字块占段落序号：旧版 htmlToText 本来就跳过图片 / 分隔线，
        // 这样升级前存的摘录锚点（chapter + paraIndex）仍指向原来那一段
        const paraIdx: number = isText ? textIdx : -1;
        if (isText) {
          textIdx++;
        }
        const blk: ParaBlock = {
          key: isText ? `c${index}-${paraIdx}` : `c${index}-x${j}`,
          chapter: index,
          paraIndex: paraIdx,
          text: rb.text,
          loaded: true,
          chapterStart: j === 0 && index > 0,
          kind: rb.kind,
          runs: rb.runs,
          heading: rb.heading,
          align: rb.align,
          indent: rb.indent,
          size: rb.size,
          imageSrc: rb.imageSrc,
          imgState: rb.kind === 'image' ? 1 : 0,
          aspect: 0,
          imgNatW: 0,
          imgWidth: rb.imgWidth,
          imgWidthUnit: rb.imgWidthUnit,
          imgHeight: rb.imgHeight,
          imgHeightUnit: rb.imgHeightUnit,
          spaceBefore: rb.spaceBefore
        };
        fresh.push(blk);
      }
      if (fresh.length === 0) {
        fresh.push(plainBlock(`c${index}-0`, index, 0, '（本章没有可显示的文字）', true, index > 0));
      }
      if (this.shellIndex(index) >= 0) {
        this.replaceShell(index, fresh);
        for (let j = 0; j < fresh.length; j++) {
          const blk: ParaBlock = fresh[j];
          if (blk.kind === 'image') {
            this.loadChapterImage(blk.key, index, blk.imageSrc);
          }
          // 段落里的行内图片（标题前的小图标等）
          for (let r = 0; r < blk.runs.length; r++) {
            const src: string | undefined = blk.runs[r].imageSrc;
            if (src !== undefined && src.length > 0) {
              this.loadInlineImage(`${blk.key}#${r}`, index, src);
            }
          }
        }
      }
    } catch (e) {
      this.replaceShell(index, [
        plainBlock(`c${index}-0`, index, 0, '（本章内容读取失败）', true, index > 0)
      ]);
    } finally {
      this.loadingChapters.delete(index);
    }
  }

  /** 本章对应的书脊 href（拼资源相对路径用） */
  private spineHrefFor(chapter: number): string {
    if (this.handler === null) {
      return '';
    }
    try {
      const spines: bookParser.SpineItem[] = (this.handler as bookParser.BookParserHandler).getSpineList();
      for (let i = 0; i < spines.length; i++) {
        if (spines[i].index === chapter) {
          return spines[i].href;
        }
      }
    } catch (e) {
      // 取不到就当空，候选路径里还有按文件名兜底的
    }
    return '';
  }

  /** 从 EPUB 里取一个资源（图 / CSS），按候选路径逐个试，取不到返回 null */
  private readResource(chapter: number, path: string): ArrayBuffer | null {
    if (this.handler === null) {
      return null;
    }
    const handler: bookParser.BookParserHandler = this.handler as bookParser.BookParserHandler;
    const candidates: string[] = resolveImagePaths(this.spineHrefFor(chapter), path);
    for (let i = 0; i < candidates.length; i++) {
      try {
        const buf: ArrayBuffer = handler.getResourceContent(chapter, candidates[i]);
        if (buf !== undefined && buf !== null && buf.byteLength > 0) {
          return buf;
        }
      } catch (e) {
        // 路径不对就试下一个候选
      }
    }
    return null;
  }

  /** 取本章 <link rel="stylesheet"> 指向的 CSS 文本（chapters 常把版式写在外部样式表里） */
  private collectLinkedCss(chapter: number, html: string): string {
    if (this.handler === null) {
      return '';
    }
    let out: string = '';
    const re: RegExp = /<link\b[^>]*>/gi;
    let m: RegExpExecArray | null = re.exec(html);
    while (m !== null) {
      const tag: string = m[0];
      if (/stylesheet/i.test(tag) || /\.css["']/i.test(tag)) {
        const hm: RegExpExecArray | null = /href\s*=\s*(?:"([^"]*)"|'([^']*)')/i.exec(tag);
        if (hm !== null) {
          const href: string = hm[1] !== undefined ? hm[1] : (hm[2] !== undefined ? hm[2] : '');
          if (href.length > 0) {
            const buf: ArrayBuffer | null = this.readResource(chapter, href);
            if (buf !== null) {
              try {
                const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
                out += decoder.decodeWithStream(new Uint8Array(buf)) + '\n';
              } catch (e) {
                // 单个 CSS 解码失败不影响其它样式
              }
            }
          }
        }
      }
      m = re.exec(html);
    }
    return out;
  }

  // ---------- 滚动阅读的插图 ----------

  /** 列表重建 / 退出页面时释放已解码的图，避免多章图片常驻内存 */
  private releaseImages(): void {
    this.imageLoading.clear();
    this.images.forEach((pm: image.PixelMap) => {
      pm.release().catch(() => {
      });
    });
    this.images.clear();
    this.inlineSizes.clear();
    this.brokenInline.clear();
  }

  /** 复制一个段落块（只换引用不改原对象，@State 数组才会触发重画） */
  private cloneBlock(b: ParaBlock): ParaBlock {
    const nb: ParaBlock = {
      key: b.key, chapter: b.chapter, paraIndex: b.paraIndex, text: b.text, loaded: b.loaded,
      chapterStart: b.chapterStart, kind: b.kind, runs: b.runs, heading: b.heading,
      align: b.align, indent: b.indent, size: b.size, imageSrc: b.imageSrc,
      imgState: b.imgState, aspect: b.aspect, imgNatW: b.imgNatW,
      imgWidth: b.imgWidth, imgWidthUnit: b.imgWidthUnit,
      imgHeight: b.imgHeight, imgHeightUnit: b.imgHeightUnit,
      spaceBefore: b.spaceBefore
    };
    return nb;
  }

  /**
   * 从 EPUB 里取章节插图并解码成 PixelMap。
   * 取不到就标记失败（显示一行小字），不影响正文阅读。
   */
  private loadChapterImage(key: string, chapter: number, src: string): void {
    if (this.handler === null || this.imageLoading.has(key) || this.images.has(key)) {
      return;
    }
    this.imageLoading.add(key);
    const data: ArrayBuffer | null = this.readResource(chapter, src);
    if (data === null) {
      this.imageLoading.delete(key);
      this.setImageState(key, 3, 0, 0);
      return;
    }
    try {
      const source: image.ImageSource = image.createImageSource(data);
      source.createPixelMap().then((pm: image.PixelMap) => {
        let exists: boolean = false;
        for (let i = 0; i < this.blocks.length; i++) {
          if (this.blocks[i].key === key && this.blocks[i].kind === 'image') {
            exists = true;
            break;
          }
        }
        this.imageLoading.delete(key);
        if (!exists) {
          pm.release().catch(() => {
          });
          return;
        }
        let aspect: number = 0;
        let natW: number = 0;
        try {
          const info: image.ImageInfo = pm.getImageInfoSync();
          natW = info.size.width;
          if (info.size.height > 0) {
            aspect = info.size.width / info.size.height;
          }
        } catch (e) {
          aspect = 0;
        }
        this.images.set(key, pm);
        this.setImageState(key, 2, aspect, natW);
      }).catch(() => {
        this.imageLoading.delete(key);
        this.setImageState(key, 3, 0, 0);
      });
    } catch (e) {
      this.imageLoading.delete(key);
      this.setImageState(key, 3, 0, 0);
    }
  }

  /**
   * 段落里的行内图片（标题前的小图标等）：解码后放进 images，按 key「块key#run下标」取用。
   * 不放进 Paragraph 的 imgState，而是替换该块对象触发 Text 重画。
   */
  private loadInlineImage(key: string, chapter: number, src: string): void {
    if (this.handler === null || this.imageLoading.has(key) || this.images.has(key)
      || this.brokenInline.has(key)) {
      return;
    }
    const sharp: number = key.lastIndexOf('#');
    const blockKey: string = sharp > 0 ? key.substring(0, sharp) : key;
    this.imageLoading.add(key);
    const data: ArrayBuffer | null = this.readResource(chapter, src);
    if (data === null) {
      this.imageLoading.delete(key);
      this.brokenInline.add(key);
      this.touchInlineBlock(blockKey);
      return;
    }
    try {
      const source: image.ImageSource = image.createImageSource(data);
      source.createPixelMap().then((pm: image.PixelMap) => {
        let exists: boolean = false;
        for (let i = 0; i < this.blocks.length; i++) {
          if (this.blocks[i].key === blockKey && this.blockHasInlineImage(this.blocks[i])) {
            exists = true;
            break;
          }
        }
        this.imageLoading.delete(key);
        if (!exists) {
          pm.release().catch(() => {
          });
          return;
        }
        let natW: number = 0;
        let natH: number = 0;
        try {
          const info: image.ImageInfo = pm.getImageInfoSync();
          natW = info.size.width;
          natH = info.size.height;
        } catch (e) {
          natW = 0;
          natH = 0;
        }
        this.images.set(key, pm);
        const size: ImgSize = { w: natW, h: natH };
        this.inlineSizes.set(key, size);
        this.touchInlineBlock(blockKey);
      }).catch(() => {
        this.imageLoading.delete(key);
        this.brokenInline.add(key);
        this.touchInlineBlock(blockKey);
      });
    } catch (e) {
      this.imageLoading.delete(key);
      this.brokenInline.add(key);
      this.touchInlineBlock(blockKey);
    }
  }

  private blockHasInlineImage(b: ParaBlock): boolean {
    for (let i = 0; i < b.runs.length; i++) {
      const s: string | undefined = b.runs[i].imageSrc;
      if (s !== undefined && s.length > 0) {
        return true;
      }
    }
    return false;
  }

  /** 行内图片的加载状态签名：0 加载中 / 1 就绪 / 3 失败，拼进 ForEach key 触发重画 */
  private inlineStateSig(b: ParaBlock): string {
    let sig: string = '';
    for (let i = 0; i < b.runs.length; i++) {
      const s: string | undefined = b.runs[i].imageSrc;
      if (s === undefined || s.length === 0) {
        continue;
      }
      const k: string = `${b.key}#${i}`;
      sig += this.images.has(k) ? '1' : (this.brokenInline.has(k) ? '3' : '0');
    }
    return sig;
  }

  /** 行内图片加载完后替换所在块对象，让这段 Text 重建 */
  private touchInlineBlock(blockKey: string): void {
    for (let i = 0; i < this.blocks.length; i++) {
      if (this.blocks[i].key === blockKey) {
        const nb: ParaBlock = this.cloneBlock(this.blocks[i]);
        this.blocks = this.blocks.slice(0, i).concat([nb], this.blocks.slice(i + 1));
        return;
      }
    }
  }

  /** 更新图片块状态并替换该块对象，ForEach key 里带状态才会只重画这一块 */
  private setImageState(key: string, state: number, aspect: number, natW: number): void {
    for (let i = 0; i < this.blocks.length; i++) {
      const b: ParaBlock = this.blocks[i];
      if (b.key === key && b.kind === 'image') {
        const nb: ParaBlock = this.cloneBlock(b);
        nb.imgState = state;
        nb.aspect = aspect > 0 ? aspect : b.aspect;
        nb.imgNatW = natW > 0 ? natW : b.imgNatW;
        this.blocks = this.blocks.slice(0, i).concat([nb], this.blocks.slice(i + 1));
        return;
      }
    }
  }

  /**
   * 用段落块替换该章的占位块。
   * 异步取正文期间列表可能已经变过（别的章先展开了），所以下标要重新找一次，
   * 不能沿用发起请求时记下的位置。
   */
  private replaceShell(chapter: number, fresh: ParaBlock[]): void {
    const pos: number = this.shellIndex(chapter);
    if (pos < 0) {
      return;
    }
    const merged: ParaBlock[] = this.blocks.slice(0, pos).concat(fresh, this.blocks.slice(pos + 1));
    this.blocks = merged;
  }

  /** 按「段落块下标范围」补齐附近还没展开的章 */
  private ensureLoaded(from: number, to: number): void {
    if (this.blocks.length === 0) {
      return;
    }
    const lo: number = from < 0 ? 0 : from;
    const hi: number = to >= this.blocks.length ? this.blocks.length - 1 : to;
    const need: number[] = [];
    for (let i = lo; i <= hi; i++) {
      const b: ParaBlock = this.blocks[i];
      if (b.chapter >= 0 && !b.loaded && need.indexOf(b.chapter) < 0) {
        need.push(b.chapter);
      }
    }
    for (let i = 0; i < need.length; i++) {
      this.loadChapter(need[i]);
    }
  }

  /** 滚到指定章的第 paraIndex 段；段还没铺开就退到该章占位处（至少是那一章） */
  private scrollToBlock(chapter: number, paraIndex: number): void {
    let at: number = -1;
    let align: ScrollAlign = ScrollAlign.CENTER;
    const want: string = paraIndex >= 0 ? `c${chapter}-${paraIndex}` : `c${chapter}-load`;
    for (let i = 0; i < this.blocks.length; i++) {
      if (this.blocks[i].key === want) {
        at = i;
        break;
      }
    }
    if (at < 0) {
      // 目标段不存在（段落切分跟存摘录时不一致等），退到该章开头
      const shell: string = `c${chapter}-load`;
      for (let i = 0; i < this.blocks.length; i++) {
        if (this.blocks[i].key === shell) {
          at = i;
          align = ScrollAlign.START;
          break;
        }
      }
    }
    if (at < 0) {
      return;
    }
    try {
      this.scrollScroller.scrollToIndex(at, true, align);
    } catch (e) {
      // 列表还没建好就忽略，下次打开仍在原处
    }
  }

  /** 滚动到可视范围变化：记住当前章、补齐附近章节、节流存进度 */
  private onScrollAt(first: number, last: number): void {
    if (!this.scrollReady || this.blocks.length === 0) {
      return;
    }
    // 上下各多取几屏，滑起来不用停下来等
    this.ensureLoaded(first - 8, last + 14);
    const b: ParaBlock = this.blocks[first];
    if (b !== undefined && b.chapter >= 0) {
      this.currentChapter = b.chapter;
      this.saveScrollProgress(b.chapter);
    }
  }

  private saveScrollProgress(chapter: number): void {
    if (this.book === null) {
      return;
    }
    const percent: number = this.spineTotal > 0
      ? Math.min(1, (chapter + 1) / this.spineTotal)
      : 0;
    const now: number = Date.now();
    if (now - this.lastSaveAt < 1500) {
      return;
    }
    this.lastSaveAt = now;
    updateProgress((this.book as BookRow).id, chapter, 0, percent).catch(() => {
      // 进度写失败不影响阅读
    });
  }

  private persist(): void {
    const prefs: ReaderPrefs = {
      fontSize: this.fontSize,
      lineHeight: this.lineHeight,
      // 跳转临时用过上下滑动的话，写回用户原本的选择
      flipMode: this.jumpedFromExcerpt ? this.restoreFlip : this.flipMode,
      night: this.nightMode,
      pageInset: this.pageInset
    };
    this.jumpedFromExcerpt = false;
    saveReaderPrefs(getContext(this) as common.Context, prefs).catch(() => {
      // 存设置失败只影响下次是否记得，不打断阅读
    });
  }

  private changeFont(step: number): void {
    const next: number = Math.min(FONT_MAX, Math.max(FONT_MIN, this.fontSize + step));
    if (next === this.fontSize) {
      return;
    }
    this.fontSize = next;
    this.applySetting();
    this.persist();
  }

  private setLine(line: number): void {
    if (Math.abs(this.lineHeight - line) < 0.01) {
      return;
    }
    this.lineHeight = line;
    this.applySetting();
    this.persist();
  }

  private setFlip(mode: string): void {
    if (this.flipMode === mode) {
      return;
    }
    // 用户自己选了翻页方式，这次选择就是真实意愿，之后照常写进设置
    this.jumpedFromExcerpt = false;
    const wasScroll: boolean = this.isScrollMode();
    this.flipMode = mode;
    const nowScroll: boolean = this.isScrollMode();
    if (nowScroll && !wasScroll) {
      this.enterScrollMode();
    } else if (!nowScroll && wasScroll) {
      this.leaveScrollMode();
    } else {
      this.applySetting();
    }
    this.persist();
  }

  private setNight(on: boolean): void {
    if (this.nightMode === on) {
      return;
    }
    this.nightMode = on;
    this.applySetting();
    this.persist();
  }

  /** 页边距：改动后视口与组件高度一起变，需要重新下发配置并重排 */
  private setInset(inset: number): void {
    if (this.pageInset === inset) {
      return;
    }
    this.pageInset = inset;
    this.applySetting();
    this.persist();
  }

  /** 设置面板里的「合上书」：收起面板，压入收尾页；没收尾就返回时进度仍按当前阅读位置 */
  private openCloseBook(): void {
    if (this.book === null) {
      return;
    }
    this.settingShown = false;
    openBookClose((this.book as BookRow).id);
  }

  private flipPage(next: boolean): void {
    if (!this.started) {
      return;
    }
    try {
      this.controller.flipPage(next);
    } catch (e) {
      // 翻页失败就停在当前页，不打断阅读
    }
  }

  // ---------- 摘录 ----------

  /**
   * 选中范围变化。Text 给的 start/end 是段落文本里的码元下标，
   * 直接 substring 就是选中原文；方向不固定（可能从后往前拖），所以先归正。
   */
  private onTextSelected(b: ParaBlock, start: number, end: number): void {
    this.lastSelAt = Date.now();
    // 菜单开着的时候，手指点菜单会被当成「在正文上重新选择」，把范围缩成一个字。
    // 那不是用户的新意图，直接忽略。
    if (this.menuVisible) {
      return;
    }
    if (start === end) {
      this.hasSelection = false;
      return;
    }
    const picked: string = this.sliceText(b.text, start, end);
    if (picked.length === 0) {
      this.hasSelection = false;
      return;
    }
    this.hasSelection = true;
    this.pendingQuote = picked;
    this.pendingChapter = b.chapter;
    this.pendingPara = b.paraIndex;
  }

  /** 按块 key 拿（或建）该段落的 TextController */
  private textCtrlFor(key: string): TextController {
    let ctrl: TextController | undefined = this.textCtrls.get(key);
    if (ctrl === undefined) {
      ctrl = new TextController();
      this.textCtrls.set(key, ctrl);
    }
    return ctrl;
  }

  /**
   * 收起正文的选择菜单和选中高亮。
   *
   * 我们点的是自定义菜单项，框架不会像系统「复制」那样自己收面板，
   * 不收就会和摘录面板叠在一起。顺带把选中范围清掉，否则关掉面板后正文还留着一条色块。
   */
  private dismissSelection(): void {
    const ctrl: TextController | undefined =
      this.textCtrls.get(`c${this.pendingChapter}-${this.pendingPara}`);
    this.menuVisible = false;
    this.hasSelection = false;
    if (ctrl === undefined) {
      return;
    }
    try {
      ctrl.closeSelectionMenu();
      ctrl.setTextSelection(0, 0);
    } catch (e) {
      // 控制器已经跟组件解绑（段落被回收）时调这些会抛，忽略即可
    }
  }

  /**
   * 滚动模式下点正文叫出设置面板。
   *
   * 以前这里铺了一层透明的「中间三分之一」接收点击，结果那一块把长按也吃掉了 ——
   * 手指落在屏幕中间根本选不中文字。改成正文自己接点击，长按就还归 Text 的选中。
   */
  private tapBody(): void {
    // 刚点了一下取消选中：这一下是「收手」，别再顺手把设置弹出来
    if (this.hasSelection || this.menuVisible) {
      return;
    }
    if (Date.now() - this.lastSelAt < 300) {
      return;
    }
    this.settingShown = !this.settingShown;
  }

  /**
   * 正文的按下 / 抬起。
   *
   * Text 设了 copyOption 之后 onClick 根本收不到 —— 点击被选字逻辑吃掉了，
   * 实测点文字没反应、点段落间隙才弹面板。只能从 onTouch 里自己认：
   * 按住时间短、几乎没位移，就当点了一下。长按选中和拖选择手柄都不满足这两个条件。
   */
  private onBodyTouch(event: TouchEvent): void {
    const list: TouchObject[] = event.touches;
    const x: number = list.length > 0 ? list[0].windowX : 0;
    const y: number = list.length > 0 ? list[0].windowY : 0;
    if (event.type === TouchType.Down) {
      this.downAt = Date.now();
      this.downX = x;
      this.downY = y;
      return;
    }
    if (event.type !== TouchType.Up) {
      return;
    }
    const held: number = Date.now() - this.downAt;
    const moved: number = Math.abs(x - this.downX) + Math.abs(y - this.downY);
    if (held < 280 && moved < 14) {
      this.tapBody();
    }
  }

  /**
   * 分页模式中间区域的触摸分派：左右滑翻页、上滑叫设置、按住不动提示不能摘录。
   *
   * 点一下有意什么都不做 —— 横向滑到一半抬手会被算成点击，之前就是它把设置面板
   * 在翻页途中弹出来的（用户 2026-12-03 反馈），所以这里换成明确的手势动作。
   */
  private onCenterTouch(event: TouchEvent): void {
    const src: TouchObject[] =
      event.changedTouches.length > 0 ? event.changedTouches : event.touches;
    const x: number = src.length > 0 ? src[0].windowX : 0;
    const y: number = src.length > 0 ? src[0].windowY : 0;
    if (event.type === TouchType.Down) {
      this.downAt = Date.now();
      this.downX = x;
      this.downY = y;
      return;
    }
    if (event.type !== TouchType.Up) {
      return;
    }
    const held: number = Date.now() - this.downAt;
    const dx: number = x - this.downX;
    const dy: number = y - this.downY;
    const moved: number = Math.abs(dx) + Math.abs(dy);
    // 按住不动：说明想知道为什么选不中字，给一句解释
    if (held >= 450 && moved < 14) {
      this.tipNoExcerpt();
      return;
    }
    // 竖着划优先判：上滑（dy 为负）才叫设置，下划不管，别跟翻页的下意识动作打架
    if (Math.abs(dy) > Math.abs(dx)) {
      if (dy <= -40) {
        this.settingShown = true;
      }
      return;
    }
    if (Math.abs(dx) < 40) {
      return;
    }
    this.flipPage(dx < 0);
  }

  /** 分页模式（仿真 / 横滑）长按正文：原生组件不给选中内容，只能指个路 */  private tipNoExcerpt(): void {
    const label: string = this.flipMode === FLIP_SIM ? '仿真' : '横滑';
    this.getUIContext().getPromptAction().showToast({
      message: `${label}翻页不支持摘录 · 把翻页方式改成「上下」，长按正文就能选`,
      duration: 2600
    });
  }

  /** 选择菜单的选项：只用来标记菜单打开/关闭，见 menuVisible 的注释 */
  private selectionMenuOptions(): SelectionMenuOptions {
    const options: SelectionMenuOptions = {
      onAppear: (start: number, end: number): void => {
        this.menuVisible = true;
      },
      onDisappear: (): void => {
        this.menuVisible = false;
      }
    };
    return options;
  }

  /** 归正方向后切一段文本；越界会被 substr 自己截住 */
  private sliceText(text: string, start: number, end: number): string {
    const lo: number = start < end ? start : end;
    const hi: number = start < end ? end : start;
    if (lo < 0 || hi <= lo || lo >= text.length) {
      return '';
    }
    const cut: string = hi > text.length ? text.substring(lo) : text.substring(lo, hi);
    return cut.trim();
  }

  private blockText(chapter: number, paraIndex: number): string {
    const key: string = `c${chapter}-${paraIndex}`;
    for (let i = 0; i < this.blocks.length; i++) {
      if (this.blocks[i].key === key) {
        return this.blocks[i].text;
      }
    }
    return '';
  }

  /**
   * 打开摘录面板。
   *
   * 原文默认取**整段**，不是 ArkUI 报的选中范围 —— 实测跨行选择时它只给回一个碎片
   * （视觉框住十几个字，回调只有「信号」两个字），照它存会把摘录弄成半截。
   * 整段至少是完整的一句话，用户真只想留其中一句，可以在面板里直接改。
   */
  private openExcerpt(): void {
    const chapter: number = this.pendingChapter;
    const para: number = this.pendingPara;
    const text: string = this.blockText(chapter, para);
    // 先把系统选择菜单和选中高亮收掉，否则面板跟菜单位置一上一下叠着，看着像两个弹层打架
    this.dismissSelection();
    if (text.length === 0) {
      return;
    }
    this.excerptQuote = text;
    this.excerptChapter = chapter;
    this.excerptPara = para;
    this.excerptNote = '';
    this.excerptShown = true;
  }

  private copySelection(): void {
    const text: string = this.pendingQuote;
    this.dismissSelection();
    if (text.length === 0) {
      return;
    }
    try {
      const data: pasteboard.PasteData =
        pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).catch(() => {
        // 写剪贴板失败不提示，用户还能直接摘录
      });
    } catch (e) {
      hilog.warn(0x0000, TAG, 'copy selection failed');
    }
  }

  private async saveExcerpt(): Promise<void> {
    if (this.book === null || this.excerptQuote.length === 0) {
      return;
    }
    const book: BookRow = this.book as BookRow;
    try {
      await addExcerpt({
        bookId: book.id,
        bookTitle: book.title,
        chapter: this.excerptChapter,
        paraIndex: this.excerptPara,
        quoteText: this.excerptQuote,
        note: this.excerptNote
      });
      this.excerptShown = false;
      // 这条已经落库，清掉待摘值，避免下次长按失败时误用上一条
      this.pendingQuote = '';
      // 语录页靠这个信号重拉列表，否则切过去还是旧数据
      bumpRevision();
      this.getUIContext().getPromptAction().showToast({
        message: '已收藏到「语录 · 摘录」',
        duration: 1800
      });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({
        message: '保存失败，请重试',
        duration: 1800
      });
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        this.headerBar()

        Stack({ alignContent: Alignment.Center }) {
          if (this.loadError.length > 0) {
            Column() {
              Text(this.loadError)
                .fontSize(12)
                .fontColor(C.cinnabar)
                .textAlign(TextAlign.Center)
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            .padding(30)
          } else if (this.ready) {
            // 组件常驻、只切 visibility：销毁会连带 controller / 解析器失效，切回分页要重新 init
            // 加高 2×inset 并上移 inset：Reader Kit 原生分页在上下预留了页眉页脚，
            // 这样把那两块空白顶到可视区外，正文填满整块。视口同步加高（见 pageConfig），字号比例不变。
            ReadPageComponent({
              controller: this.controller,
              readerCallback: this.onReaderReady
            })
              .width('100%')
              .height(this.readerHeight())
              .offset({ y: -this.pageInset })
              .visibility(this.isScrollMode() ? Visibility.None : Visibility.Visible)

            if (this.isScrollMode()) {
              this.scrollReader()
            }
          } else {
            Column() {
              Text('正在打开正文…')
                .fontSize(12)
                .fontColor(C.ink3)
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
          }

          // 分页模式的中间三分之一（上下两条仍归阅读器点击翻页）。
          // 只做两件事：左右滑翻页、上滑叫设置。
          // 点击不再叫设置 —— 横向滑到一半抬手会被当成点击，变成「想翻页却弹出面板」，
          // 这个误触没法靠调阈值消掉，索性换成一个明确的手势（用户 2026-12-03 要求）。
          if (this.ready && this.loadError.length === 0 && !this.isScrollMode()) {
            Text(' ')
              .width(CENTER_WIDTH)
              .height(CENTER_HEIGHT)
              .fontSize(1)
              .onTouch((event: TouchEvent) => this.onCenterTouch(event))
          }
        }
        .width('100%')
        .layoutWeight(1)
        // 裁掉被顶出可视区的页眉页脚，否则加高上移的组件会盖到标题栏 / 底部
        .clip(true)
        .onAreaChange((oldArea: Area, newArea: Area) => {
          const w: number = Number(newArea.width);
          const h: number = Number(newArea.height);
          this.onReaderArea(w, h);
        })
      }
      .width('100%')
      // 宽屏阅读版心：正文列（含顶部栏、分页 / 上下滚动）限宽居中，两侧留白由根 Stack 的纸色铺满。
      // 内层正文 Stack 的 onAreaChange 跟着拿到新版心宽度 → pageConfig.viewPortWidth 自动重算分页。
      .constraintSize({ maxWidth: S.readerMax })
      .height('100%')
      .background(this.nightMode ? '#1C1B19' : C.paper)

      if (this.settingShown) {
        // 遮罩：点空白关闭
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(this.nightMode ? '#55111010' : '#331B1917')
          .onClick(() => {
            this.settingShown = false;
          })

        this.settingPanel()
      }

      // 读前提醒：每次新打开这本书、且设过阅读目的时弹一次，点「开始读」收起
      if (this.purposeIntroShown) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(this.nightMode ? '#55111010' : '#331B1917')
          .onClick(() => {
            this.purposeIntroShown = false;
          })

        this.purposeIntroPanel()
      }

      if (this.purposeShown) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(this.nightMode ? '#66111010' : '#441B1917')
          .onClick(() => {
            this.purposeShown = false;
          })

        this.purposePanel()
      }

      // 摘录面板压在最上层：它可能在设置面板开着时长按正文触发
      if (this.excerptShown) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(this.nightMode ? '#66111010' : '#441B1917')
          .onClick(() => {
            this.excerptShown = false;
          })

        this.excerptPanel()
      }
    }
    .width('100%')
    .height('100%')
    // 宽屏时正文列两侧的留白也铺纸色 / 夜间底色
    .background(this.nightMode ? '#1C1B19' : C.paper)
  }

  @Builder
  headerBar() {
    Row() {
      Text('‹')
        .fontSize(26)
        .fontColor(this.nightMode ? C.darkText : C.ink)
        .width(40)
        .onClick(() => this.getUIContext().getRouter().back())
      Column() {
        Text(this.title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.nightMode ? C.darkText : C.ink)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.author)
          .fontSize(10)
          .fontColor(this.nightMode ? C.darkSub : C.ink3)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Center)
      .padding({ right: 40 })
    }
    .width('100%')
    .height(56)
    .padding({ left: 8, right: 8 })
  }

  /** 正文默认字色：引用段略淡一档，其余用正文墨色 */
  private paragraphColor(b: ParaBlock): string {
    if (b.kind === 'quote') {
      return this.nightMode ? '#CFC8B8' : C.ink2;
    }
    return this.nightMode ? '#D8D2C4' : C.ink;
  }

  private paragraphAlign(b: ParaBlock): TextAlign {
    if (b.align === 'center') {
      return TextAlign.Center;
    }
    if (b.align === 'right') {
      return TextAlign.End;
    }
    if (b.align === 'left') {
      return TextAlign.Start;
    }
    return TextAlign.JUSTIFY;
  }

  /** 块级图片按原文对齐（居中 / 左 / 右） */
  private imageAlign(b: ParaBlock): HorizontalAlign {
    if (b.align === 'left' || b.align === 'start') {
      return HorizontalAlign.Start;
    }
    if (b.align === 'right' || b.align === 'end') {
      return HorizontalAlign.End;
    }
    return HorizontalAlign.Center;
  }

  /** CSS 长度换算成 vp；pct / 未指定返回 0（由调用方决定兜底） */
  private lenToVpNum(value: number, unit: string, fontBase: number): number {
    if (value <= 0) {
      return 0;
    }
    if (unit === 'vp') {
      return value;
    }
    if (unit === 'em') {
      return value * fontBase;
    }
    return 0;
  }

  /** 正文区可用宽度（vp）；还没量到尺寸时给一个大数，不做无谓裁剪 */
  private contentWidthVp(): number {
    if (this.viewW > 0) {
      try {
        return Math.max(120, this.getUIContext().px2vp(this.viewW) - 44);
      } catch (e) {
        return 100000;
      }
    }
    return 100000;
  }

  /**
   * 块级插图的显示宽度。
   * - CSS/属性写了百分比就按百分比；
   * - 写了固定宽高就按声明值（受正文宽度约束）；
   * - 都没写：原始像素很小（≤280 的装饰图 / 小图标）按原始尺寸，其余铺满正文宽度。
   */
  private blockImageWidth(b: ParaBlock): string | number {
    if (b.imgWidthUnit === 'pct' && b.imgWidth > 0) {
      return `${Math.max(5, Math.min(100, b.imgWidth))}%`;
    }
    const base: number = this.fontSize * b.size;
    let w: number = 0;
    if (b.imgWidth > 0) {
      w = this.lenToVpNum(b.imgWidth, b.imgWidthUnit, base);
    } else if (b.imgHeight > 0) {
      const h: number = this.lenToVpNum(b.imgHeight, b.imgHeightUnit, base);
      if (h > 0 && b.aspect > 0) {
        w = h * b.aspect;
      }
    }
    if (w <= 0) {
      const natW: number = b.imgNatW;
      const natH: number = natW > 0 && b.aspect > 0 ? natW / b.aspect : 0;
      if (natW > 0 && natW <= 280 && natH > 0 && natH <= 280) {
        w = natW;
      } else {
        return '100%';
      }
    }
    const maxW: number = this.contentWidthVp();
    if (w > maxW) {
      w = maxW;
    }
    return Math.max(8, Math.round(w * 10) / 10);
  }

  private inlineImageKey(b: ParaBlock, idx: number): string {
    return `${b.key}#${idx}`;
  }

  private inlineImageW(b: ParaBlock, r: TextRun, idx: number): number {
    const key: string = this.inlineImageKey(b, idx);
    const sz: ImgSize | undefined = this.inlineSizes.get(key);
    const aspect: number = sz !== undefined && sz.h > 0 ? sz.w / sz.h : 1;
    const base: number = this.fontSize * b.size;
    const wDecl: number = this.lenToVpNum(r.imgWidth !== undefined ? r.imgWidth : 0,
      r.imgWidthUnit !== undefined ? r.imgWidthUnit : '', base);
    const hDecl: number = this.lenToVpNum(r.imgHeight !== undefined ? r.imgHeight : 0,
      r.imgHeightUnit !== undefined ? r.imgHeightUnit : '', base);
    let w: number = 0;
    if (wDecl > 0) {
      w = wDecl;
    } else if (hDecl > 0) {
      w = hDecl * aspect;
    } else if (sz !== undefined && sz.w > 0) {
      w = sz.w;
    } else {
      w = Math.round(base * 0.9);
    }
    const maxW: number = this.contentWidthVp();
    if (w > maxW) {
      w = maxW;
    }
    return Math.max(4, Math.round(w * 10) / 10);
  }

  private inlineImageH(b: ParaBlock, r: TextRun, idx: number): number {
    const key: string = this.inlineImageKey(b, idx);
    const sz: ImgSize | undefined = this.inlineSizes.get(key);
    const aspect: number = sz !== undefined && sz.h > 0 ? sz.w / sz.h : 1;
    const base: number = this.fontSize * b.size;
    const hDecl: number = this.lenToVpNum(r.imgHeight !== undefined ? r.imgHeight : 0,
      r.imgHeightUnit !== undefined ? r.imgHeightUnit : '', base);
    if (hDecl > 0) {
      return Math.max(4, Math.round(hDecl * 10) / 10);
    }
    return Math.max(4, Math.round((this.inlineImageW(b, r, idx) / (aspect > 0 ? aspect : 1)) * 10) / 10);
  }

  /**
   * 富文本里的一段：普通文字渲染 Span；行内图片（标题前的小图标等）渲染 ImageSpan。
   * 行内图未加载完 / 加载失败时什么都不画（不占字符下标，摘录切片不受影响）。
   */
  @Builder
  runSpan(b: ParaBlock, r: TextRun, idx: number) {
    if (r.imageSrc !== undefined && r.imageSrc.length > 0) {
      if (this.images.get(this.inlineImageKey(b, idx)) !== undefined) {
        ImageSpan(this.images.get(this.inlineImageKey(b, idx)) as image.PixelMap)
          .width(this.inlineImageW(b, r, idx))
          .height(this.inlineImageH(b, r, idx))
          .verticalAlign(ImageSpanAlignment.CENTER)
          .objectFit(ImageFit.Contain)
      }
    } else {
      Span(r.text)
        .fontWeight(r.bold ? FontWeight.Bold : FontWeight.Normal)
        .fontStyle(r.italic ? FontStyle.Italic : FontStyle.Normal)
        .fontSize(Math.max(10, this.fontSize * b.size * r.size))
        .fontColor(this.paragraphColor(b))
        .decoration({
          type: r.strike ? TextDecorationType.LineThrough
            : (r.underline ? TextDecorationType.Underline : TextDecorationType.None),
          color: this.paragraphColor(b)
        })
    }
  }

  /** 上下滚动阅读：段落级 List，滚到附近才取正文；字号 / 行距 / 底色与分页模式一致 */
  @Builder
  scrollReader() {
    if (this.scrollReady) {
      List({ scroller: this.scrollScroller, initialIndex: this.scrollInitial }) {
        ForEach(this.blocks, (b: ParaBlock) => {
          ListItem() {
            this.paragraphBlock(b)
          }
        // key 里带上高亮标记 / 图片与行内图状态：只有变化的那一块重画，
        // 其它段落 key 不变、不重建，滚动位置也就不会丢（AGENTS 3.10 的同源问题）
        }, (b: ParaBlock) => `${b.key}${b.key === this.highlightKey ? '|hl' : ''}${b.kind === 'image' ? '|i' + b.imgState : ''}${this.blockHasInlineImage(b) ? '|v' + this.inlineStateSig(b) : ''}`)
      }
      .width('100%')
      .height('100%')
      .padding({ bottom: 24 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .cachedCount(8)
      .onScrollIndex((first: number, last: number) => {
        this.onScrollAt(first, last);
      })
    } else {
      Column() {
        LoadingProgress()
          .width(22)
          .height(22)
          .color(this.nightMode ? C.darkSub : C.ink3)
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    }
  }

  @Builder
  paragraphBlock(b: ParaBlock) {
    Column() {
      if (b.chapter < 0) {
        // 顶部提示块：滚动阅读从进页面那一章开始铺，前面的章用目录回看
        Text(`前面还有 ${this.startChapter} 章 · 用目录可以跳过去`)
          .fontSize(11)
          .fontColor(this.nightMode ? C.darkSub : C.ink3)
          .textAlign(TextAlign.Center)
          .width('100%')
      } else if (b.loaded) {
        if (b.kind === 'hr') {
          Divider()
            .strokeWidth(1)
            .color(this.nightMode ? '#3A362E' : C.rule)
            .opacity(0.7)
        } else if (b.kind === 'image') {
          if (b.imgState === 2) {
            // 不再一律铺满屏宽：按 HTML/CSS 声明的宽高显示；小的装饰图保持小尺寸（居中）
            Image(this.images.get(b.key) as image.PixelMap)
              .width(this.blockImageWidth(b))
              .aspectRatio(b.aspect > 0 ? b.aspect : 1.6)
              .objectFit(ImageFit.Contain)
              .borderRadius(4)
          } else if (b.imgState === 3) {
            Text('（图片未能加载）')
              .fontSize(11)
              .fontColor(this.nightMode ? C.darkSub : C.ink3)
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 10, bottom: 10 })
          } else {
            Row() {
              LoadingProgress()
                .width(16)
                .height(16)
                .color(this.nightMode ? C.darkSub : C.ink3)
            }
            .width('100%')
            .height(44)
            .justifyContent(FlexAlign.Center)
          }
        } else {
          this.richParagraph(b)
        }
      } else {
        Row() {
          LoadingProgress()
            .width(16)
            .height(16)
            .color(this.nightMode ? C.darkSub : C.ink3)
        }
        .width('100%')
        .height(90)
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .alignItems(b.kind === 'image' ? this.imageAlign(b) : HorizontalAlign.Center)
    .padding({
      left: b.kind === 'quote' ? 26 : 20,
      right: 20,
      // 章首多留一点空分开上一章；其余按解析出的段前间距（CSS margin 折叠后的值）
      top: b.chapterStart ? 26 : this.fontSize * b.spaceBefore,
      bottom: 0
    })
    .border({
      width: { left: b.kind === 'quote' ? 2 : 0 },
      color: this.nightMode ? '#3A362E' : C.rule
    })
    // 段落间隙（padding）落在 Column 上，也要能点出设置，不然正文里点空白没反应
    .onClick(() => this.tapBody())
  }

  /**
   * 富文本段落：整段一个 Text，里面按样式切 Span。
   * 这样长按选中、onTextSelectionChange 给的 start/end 仍然按整段文本下标算，
   * 摘录切片与旧版完全一致（b.text 与所有 Span 文本拼接逐字对应）。
   */
  @Builder
  richParagraph(b: ParaBlock) {
    // controller 是为了能主动收起选择菜单（见 dismissSelection）
    Text('', { controller: this.textCtrlFor(b.key) }) {
      ForEach(b.runs, (r: TextRun, idx: number) => {
        this.runSpan(b, r, idx)
      }, (r: TextRun, idx: number) => `${b.key}-r${idx}`)
    }
    .fontSize(this.fontSize * b.size)
    .fontFamily(SERIF)
    .lineHeight(this.fontSize * b.size * this.lineHeight)
    .fontColor(this.paragraphColor(b))
    .width('100%')
    .textAlign(this.paragraphAlign(b))
    .textIndent(b.indent > 0 ? this.fontSize * b.size * b.indent : 0)
    // 可长按选中 —— 整个应用里只有这里能拿到「选中了哪几个字」，
    // 原生分页组件不暴露选中内容，所以摘录入口只能放在滚动阅读里。
    .copyOption(CopyOptions.LocalDevice)
    .selectedBackgroundColor(this.nightMode ? '#4A4034' : '#E8DCC0')
    .onTextSelectionChange((start: number, end: number) => {
      this.onTextSelected(b, start, end);
    })
    .bindSelectionMenu(TextSpanType.TEXT, this.excerptMenu, TextResponseType.LONG_PRESS,
      this.selectionMenuOptions())
    // 点正文叫设置。onClick 在设了 copyOption 的 Text 上不触发，只能走 onTouch 自己判断。
    .onTouch((event: TouchEvent) => this.onBodyTouch(event))
    .backgroundColor(b.key === this.highlightKey
      ? (this.nightMode ? '#3A3226' : '#F5EBD3')
      : Color.Transparent)
    .borderRadius(4)
    .padding({ left: 4, right: 4 })
  }

  /** 长按选中文字后弹出的菜单：摘录 / 复制。不用系统默认菜单，是为了让「摘录」在第一位 */
  @Builder
  excerptMenu() {
    Row() {
      Text('摘录这一段')
        .fontSize(13)
        .fontColor(this.nightMode ? C.darkText : C.ink)
        .padding({ left: 18, right: 18, top: 10, bottom: 10 })
        .onClick(() => this.openExcerpt())
      Row()
        .width(1)
        .height(15)
        .backgroundColor(this.nightMode ? '#3A362E' : C.rule)
      Text('复制')
        .fontSize(13)
        .fontColor(this.nightMode ? C.darkSub : C.ink2)
        .padding({ left: 18, right: 18, top: 10, bottom: 10 })
        .onClick(() => this.copySelection())
    }
    .backgroundColor(this.nightMode ? '#26241F' : C.paper)
    .borderRadius(10)
    .border({ width: 1, color: this.nightMode ? '#3A362E' : C.rule })
  }

  /** 底部设置卡：目录 / 字号 / 行距 / 翻页方式 / 底色，样式跟应用其它弹层一致 */
  @Builder
  settingPanel() {
    Scroll() {
      Column() {
      Row() {
        Text('目录')
          .fontSize(12)
          .fontColor(this.nightMode ? C.darkSub : C.ink2)
        Row() {
          Text(this.catalog.length > 0 ? `${this.catalog.length} 节` : '暂无目录')
            .fontSize(11)
            .fontColor(this.nightMode ? C.darkSub : C.ink3)
          Text('›')
            .fontSize(15)
            .fontColor(this.nightMode ? C.darkSub : C.ink3)
            .margin({ left: 6 })
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.End)
        // 这一行整行都要能点：实测只点左侧「目录」两个字才有反应，
        // 手指落在右边「26 节 ›」时会落空，所以给这半个 Row 也挂上同一个动作
        .onClick(() => {
          this.openCatalog();
        })
      }
      .width('100%')
      .height(44)
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.openCatalog();
      })

      // 阅读目的：设过就显示摘要，没设给入口；每次进书还会先弹一次提醒卡
      Row() {
        Text('阅读目的')
          .fontSize(12)
          .fontColor(this.nightMode ? C.darkSub : C.ink2)
        Text(this.purpose.length > 0 ? `${this.purpose.replace(/\s+/g, ' ')}` : '还没写')
          .fontSize(11)
          .fontColor(this.nightMode ? C.darkSub : C.ink3)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.End)
          .layoutWeight(1)
          .margin({ left: 16, right: 6 })
        Text('›')
          .fontSize(15)
          .fontColor(this.nightMode ? C.darkSub : C.ink3)
      }
      .width('100%')
      .height(44)
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.openPurposeEdit();
      })

      this.fontRow({
        size: this.fontSize,
        night: this.nightMode,
        canMinus: this.fontSize > FONT_MIN,
        canPlus: this.fontSize < FONT_MAX
      })

      Row() {
        Text('行距')
          .fontSize(12)
          .fontColor(this.nightMode ? C.darkSub : C.ink2)
          .width(48)
        this.optionChip({
          label: '紧凑',
          active: Math.abs(this.lineHeight - LINE_TIGHT) < 0.01,
          onTap: () => this.setLine(LINE_TIGHT)
        })
        this.optionChip({
          label: '标准',
          active: Math.abs(this.lineHeight - LINE_NORMAL) < 0.01,
          onTap: () => this.setLine(LINE_NORMAL)
        })
        this.optionChip({
          label: '宽松',
          active: Math.abs(this.lineHeight - LINE_LOOSE) < 0.01,
          onTap: () => this.setLine(LINE_LOOSE)
        })
      }
      .width('100%')
      .height(44)
      .alignItems(VerticalAlign.Center)

      Row() {
        Text('页边距')
          .fontSize(12)
          .fontColor(this.nightMode ? C.darkSub : C.ink2)
          .width(48)
        this.optionChip({ label: '标准', active: this.pageInset === INSET_NONE, onTap: () => this.setInset(INSET_NONE) })
        this.optionChip({ label: '紧凑', active: this.pageInset === INSET_MEDIUM, onTap: () => this.setInset(INSET_MEDIUM) })
        this.optionChip({ label: '满版', active: this.pageInset === INSET_LARGE, onTap: () => this.setInset(INSET_LARGE) })
      }
      .width('100%')
      .height(44)
      .alignItems(VerticalAlign.Center)

      Row() {
        Text('翻页')
          .fontSize(12)
          .fontColor(this.nightMode ? C.darkSub : C.ink2)
          .width(48)
        this.optionChip({ label: '仿真', active: this.flipMode === FLIP_SIM, onTap: () => this.setFlip(FLIP_SIM) })
        this.optionChip({ label: '横滑', active: this.flipMode === FLIP_SLIDE, onTap: () => this.setFlip(FLIP_SLIDE) })
        this.optionChip({ label: '上下', active: this.isScrollMode(), onTap: () => this.setFlip(FLIP_SCROLL) })
      }
      .width('100%')
      .height(44)
      .alignItems(VerticalAlign.Center)

      Row() {
        Text('底色')
          .fontSize(12)
          .fontColor(this.nightMode ? C.darkSub : C.ink2)
          .width(48)
        this.optionChip({ label: '日间', active: !this.nightMode, onTap: () => this.setNight(false) })
        this.optionChip({ label: '夜间', active: this.nightMode, onTap: () => this.setNight(true) })
      }
      .width('100%')
      .height(44)
      .alignItems(VerticalAlign.Center)

      // 读完了：进收尾页回看摘录、收语录、写读后感，最后在那页点「合上」
      Row() {
        Text('读完了')
          .fontSize(12)
          .fontColor(this.nightMode ? C.darkSub : C.ink2)
        Blank()
        Text('合上书 ›')
          .fontSize(12)
          .fontColor(C.cinnabar)
      }
      .width('100%')
      .height(48)
      .alignItems(VerticalAlign.Center)
      .border({ width: { top: 1 }, color: this.nightMode ? '#3A362E' : C.ruleSoft })
      .margin({ top: 4 })
      .onClick(() => this.openCloseBook())
      }
      .width('100%')
    }
    .width('88%')
    .constraintSize({ maxWidth: S.sheetMax, maxHeight: this.sheetMaxH() })
    .padding({ left: 18, right: 18, top: 8, bottom: 8 })
    .borderRadius(S.cardRadius)
    .backgroundColor(this.nightMode ? '#26241F' : C.paper)
    .border({ width: 1, color: this.nightMode ? '#3A362E' : C.rule })
    .shadow({ radius: 20, color: '#221B1917', offsetX: 0, offsetY: 8 })
    .margin({ bottom: 28 })
    .scrollBar(BarState.Off)
    // 面板内部的点击不要冒到遮罩上
    .onClick(() => {
    })
  }

  /** 读前目的卡：每次新打开这本书弹一次，先想起为什么读它，再点「开始读」进正文 */
  @Builder
  purposeIntroPanel() {
    Column() {
      Text('读前 · 阅读目的')
        .fontSize(10)
        .letterSpacing(2)
        .fontColor(C.cinnabar)
        .width('100%')
      Text(`《${this.title}》`)
        .fontFamily(SERIF)
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.nightMode ? C.darkText : C.ink)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 8 })
      Scroll() {
        Text(this.purpose)
          .fontFamily(SERIF)
          .fontSize(14.5)
          .lineHeight(28)
          .fontColor(this.nightMode ? '#D8D2C4' : C.ink2)
          .width('100%')
      }
      .width('100%')
      .constraintSize({ maxHeight: Math.min(200, Math.max(80, this.sheetMaxH() - 170)) })
      .margin({ top: 14 })
      .scrollBar(BarState.Off)

      Row() {
        Text('修改')
          .fontSize(12)
          .fontColor(this.nightMode ? C.darkSub : C.ink3)
          .padding({ top: 10, bottom: 10, right: 16 })
          .onClick(() => this.openPurposeEdit())
        Blank()
        Button('开始读')
          .fontSize(12.5)
          .fontColor(this.nightMode ? '#1C1B19' : C.paper)
          .backgroundColor(this.nightMode ? C.darkText : C.ink)
          .borderRadius(S.pill)
          .padding({ left: 26, right: 26, top: 12, bottom: 12 })
          .onClick(() => {
            this.purposeIntroShown = false;
          })
      }
      .width('100%')
      .margin({ top: 16 })
      .alignItems(VerticalAlign.Center)
    }
    .width('88%')
    .constraintSize({ maxWidth: S.sheetMax })
    .padding({ left: 20, right: 20, top: 20, bottom: 16 })
    .borderRadius(S.cardRadius)
    .backgroundColor(this.nightMode ? '#26241F' : C.paper)
    .border({ width: 1, color: this.nightMode ? '#3A362E' : C.rule })
    .shadow({ radius: 20, color: '#221B1917', offsetX: 0, offsetY: 8 })
    .margin({ bottom: 28 })
    .onClick(() => {
    })
  }

  /** 阅读目的编辑弹层：多行输入，留空保存即清空 */
  @Builder
  purposePanel() {
    Column() {
      Row() {
        Text('阅读目的')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.nightMode ? C.darkText : C.ink)
        Blank()
        Text('×')
          .fontSize(18)
          .fontColor(this.nightMode ? C.darkSub : C.ink3)
          .width(40)
          .textAlign(TextAlign.End)
          .onClick(() => {
            this.purposeShown = false;
          })
      }
      .width('100%')
      .height(44)

      Text(`每次翻开《${this.title}》前，先想起为什么读它。`)
        .fontSize(11.5)
        .lineHeight(20)
        .fontColor(this.nightMode ? C.darkSub : C.ink3)
        .width('100%')

      TextArea({ placeholder: '比如：想弄明白作者是怎样一步步论证的……', text: this.purposeDraft })
        .width('100%')
        .height(this.sheetMaxH() < 340 ? 72 : 118)
        .fontSize(13)
        .fontColor(this.nightMode ? C.darkText : C.ink)
        .placeholderColor(this.nightMode ? C.darkSub : C.ink3)
        .backgroundColor(this.nightMode ? '#1E1C18' : C.paper2)
        .borderRadius(S.smallRadius)
        .padding(12)
        .margin({ top: 12 })
        .onChange((value: string) => {
          this.purposeDraft = value;
        })

      Button(this.purposeDraft.trim().length > 0 ? '保存' : '清空阅读目的')
        .width('100%')
        .fontSize(12.5)
        .fontColor(this.nightMode ? '#1C1B19' : C.paper)
        .backgroundColor(this.nightMode ? C.darkText : C.ink)
        .borderRadius(S.smallRadius)
        .padding({ top: 13, bottom: 13 })
        .margin({ top: 12 })
        .enabled(this.purposeDraft.trim().length > 0 || this.purpose.length > 0)
        .opacity(this.purposeDraft.trim().length > 0 || this.purpose.length > 0 ? 1 : 0.4)
        .onClick(() => {
          this.savePurpose();
        })
    }
    .width('88%')
    .constraintSize({ maxWidth: S.sheetMax })
    .padding({ left: 18, right: 18, top: 10, bottom: 16 })
    .borderRadius(S.cardRadius)
    .backgroundColor(this.nightMode ? '#26241F' : C.paper)
    .border({ width: 1, color: this.nightMode ? '#3A362E' : C.rule })
    .shadow({ radius: 20, color: '#221B1917', offsetX: 0, offsetY: 8 })
    .margin({ bottom: 28 })
    .onClick(() => {
    })
  }

  /**
   * 摘录面板：选中的原文 + 一句感悟。
   * 原文区可滚（长段摘录不会把面板撑出屏幕），按钮固定在滚动区外（AGENTS 3.19）。
   */
  @Builder
  excerptPanel() {
    Column() {
      Row() {
        Text('摘录')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.nightMode ? C.darkText : C.ink)
        Blank()
        Text('×')
          .fontSize(18)
          .fontColor(this.nightMode ? C.darkSub : C.ink3)
          .width(40)
          .textAlign(TextAlign.End)
          .onClick(() => {
            this.excerptShown = false;
          })
      }
      .width('100%')
      .height(46)

      Scroll() {
        Column() {
          TextArea({ text: this.excerptQuote })
            .fontFamily(SERIF)
            .fontSize(14)
            .lineHeight(25)
            .fontColor(this.nightMode ? '#D8D2C4' : C.ink2)
            .textAlign(TextAlign.Start)
            .backgroundColor(Color.Transparent)
            .width('100%')
            .constraintSize({ minHeight: 44, maxHeight: 150 })
            .padding({ left: 12, right: 4, top: 4, bottom: 4 })
            .border({ width: { left: 2 }, color: C.cinnabar })
            // 原文可改：只想要其中一句时直接删掉多余的，不用回正文重新选
            .onChange((value: string) => {
              this.excerptQuote = value;
            })

          TextArea({ placeholder: '写点想法（可不填）', text: this.excerptNote })
            .width('100%')
            .fontSize(13)
            .fontColor(this.nightMode ? C.darkText : C.ink)
            .placeholderColor(this.nightMode ? C.darkSub : C.ink3)
            .backgroundColor(this.nightMode ? '#1F1D1A' : C.paper2)
            .borderRadius(10)
            .height(96)
            .padding(12)
            .margin({ top: 14 })
            .onChange((value: string) => {
              this.excerptNote = value;
            })
        }
        .width('100%')
      }
      .width('100%')
      .constraintSize({ maxHeight: Math.min(250, Math.max(90, this.sheetMaxH() - 128)) })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)

      Row() {
        Button('取消')
          .layoutWeight(1)
          .fontSize(12)
          .fontColor(this.nightMode ? C.darkSub : C.ink2)
          .backgroundColor(this.nightMode ? '#26241F' : C.paper)
          .border({ width: 1, color: this.nightMode ? '#3A362E' : C.rule })
          .borderRadius(S.smallRadius)
          .padding({ top: 13, bottom: 13 })
          .onClick(() => {
            this.excerptShown = false;
          })

        Button('收藏')
          .layoutWeight(1)
          .fontSize(12)
          .fontColor(C.paper)
          .backgroundColor(this.nightMode ? C.darkText : C.ink)
          .borderRadius(S.smallRadius)
          .padding({ top: 13, bottom: 13 })
          .margin({ left: 10 })
          .onClick(() => this.saveExcerpt())
      }
      .width('100%')
      .margin({ top: 16 })
    }
    .width('88%')
    .constraintSize({ maxWidth: S.sheetMax })
    .padding({ left: 18, right: 18, top: 8, bottom: 16 })
    .borderRadius(S.cardRadius)
    .backgroundColor(this.nightMode ? '#26241F' : C.paper)
    .border({ width: 1, color: this.nightMode ? '#3A362E' : C.rule })
    .shadow({ radius: 20, color: '#221B1917', offsetX: 0, offsetY: 8 })
    .margin({ bottom: 28 })
    // 面板内部的点击不要冒到遮罩上
    .onClick(() => {
    })
  }

  @Builder
  fontRow(item: FontRowItem) {
    Row() {
      Text('字号')
        .fontSize(12)
        .fontColor(item.night ? C.darkSub : C.ink2)
        .width(48)
      Text('A−')
        .fontSize(15)
        .fontColor(item.canMinus ? (item.night ? C.darkText : C.ink) : (item.night ? C.darkSub : C.paper3))
        .width(44)
        .height(40)
        .textAlign(TextAlign.Center)
        .onClick(() => this.changeFont(-1))
      Text(`${item.size}`)
        .fontSize(13)
        .fontColor(item.night ? C.darkText : C.ink)
        .width(32)
        .textAlign(TextAlign.Center)
      Text('A＋')
        .fontSize(18)
        .fontColor(item.canPlus ? (item.night ? C.darkText : C.ink) : (item.night ? C.darkSub : C.paper3))
        .width(44)
        .height(40)
        .textAlign(TextAlign.Center)
        .onClick(() => this.changeFont(1))
    }
    .width('100%')
    .height(44)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  optionChip(item: ChipItem) {
    Text(item.label)
      .fontSize(12)
      .fontColor(item.active ? (this.nightMode ? C.dark : C.paper) : (this.nightMode ? C.darkSub : C.ink2))
      .textAlign(TextAlign.Center)
      .height(30)
      .padding({ left: 14, right: 14 })
      .borderRadius(S.pill)
      .backgroundColor(item.active ? (this.nightMode ? C.darkText : C.ink) : (this.nightMode ? '#33302A' : C.paper2))
      .margin({ right: 8 })
      .onClick(() => item.onTap())
  }
}
