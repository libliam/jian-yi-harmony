/**
 * 简忆 · EPUB 章节 XHTML 轻量解析（自绘上下滚动阅读用）
 *
 * Reader Kit 的公开分页组件只支持仿真 / 横滑，上下滚动得自己排。
 * 以前「上下」是把标签全剥掉只留纯文本，标题、加粗、斜体、引用、图片都丢了；
 * 这里把整章解析成「块 + 行内样式段」：
 *   - 块：段落 / 标题 h1–h6 / 引用 blockquote / 列表项 li / 分隔线 hr / 图片 img
 *   - 行内：b/strong、i/em、u、s/strike/del、sub/sup/small、span 的 class 与 style
 *   - 同时解析 <style> 里的简单 CSS 规则（标签 / .class / #id，以及 text-align、
 *     text-indent、font-size、font-weight、font-style、text-decoration）
 * 复杂版式（多栏、浮动、表格布局）不还原，目标是常见电子书读起来像原书。
 *
 * 不依赖 DOM，纯字符串扫描，ArkTS 严格模式可直接编译。
 */

export interface TextRun {
  text: string;
  bold: boolean;
  italic: boolean;
  underline: boolean;
  strike: boolean;
  /** 相对段落基础字号的倍数（1 = 不变），用于 span 的小字 / 大字 */
  size: number;
  /** 非空表示这是一个行内图片（标题前的小图标等），此时 text 为空 */
  imageSrc?: string;
  imgWidth?: number;
  imgWidthUnit?: string;
  imgHeight?: number;
  imgHeightUnit?: string;
}

export interface RichBlock {
  /** 'p' | 'h' | 'quote' | 'li' | 'hr' | 'image' */
  kind: string;
  runs: TextRun[];
  /** 与 runs 文本逐字对应的纯文本，摘录按下标切片要用 */
  text: string;
  /** 0 非标题，1–6 对应 h1–h6 */
  heading: number;
  /** '' 未指定，其余为 left / center / right / justify */
  align: string;
  /** 首行缩进（em），0 表示不缩进 */
  indent: number;
  /** 段落基础字号倍数（标题、CSS 指定的大字号一起算进来） */
  size: number;
  /** kind === 'image' 时：图片地址与声明的宽高（unit: '' 未指定 / 'vp' / 'pct' / 'em'） */
  imageSrc: string;
  imgWidth: number;
  imgWidthUnit: string;
  imgHeight: number;
  imgHeightUnit: string;
  /** CSS margin-top / margin-bottom（em）；-1 表示未指定 */
  marginTop: number;
  marginBottom: number;
  /** 与前一块折叠后的段前间距（em，按基础字号折算），渲染时乘以正文字号 */
  spaceBefore: number;
}

interface StyleSpec {
  bold: boolean;
  italic: boolean;
  underline: boolean;
  strike: boolean;
  size: number;
  sizeSet: boolean;
  align: string;
  indent: number;
  hidden: boolean;
  /** 原始 width/height 声明（只对 img/image 有意义；'auto' 归一为 ''） */
  imgW: string;
  imgH: string;
  marginTop: number;
  marginBottom: number;
}

interface BlockFrame {
  tag: string;
  spec: StyleSpec;
  heading: number;
  quote: boolean;
  list: boolean;
}

interface InlineFrame {
  tag: string;
  spec: StyleSpec;
}

interface TagToken {
  name: string;
  closing: boolean;
  selfClosing: boolean;
  attrs: string;
}

const HEADING_TAGS: string[] = ['h1', 'h2', 'h3', 'h4', 'h5', 'h6'];
const BLOCK_TAGS: string[] = [
  'p', 'div', 'section', 'article', 'header', 'footer', 'main', 'aside',
  'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'li', 'ul', 'ol', 'blockquote',
  'pre', 'figure', 'figcaption', 'table', 'tbody', 'thead', 'tfoot', 'tr', 'td', 'th',
  'body', 'center', 'dl', 'dt', 'dd'
];
const INLINE_TAGS: string[] = [
  'b', 'strong', 'i', 'em', 'u', 's', 'strike', 'del', 'span', 'a', 'sub', 'sup',
  'small', 'big', 'font', 'code', 'kbd', 'mark', 'q', 'cite', 'abbr', 'time'
];
const VOID_TAGS: string[] = [
  'br', 'hr', 'img', 'meta', 'link', 'input', 'area', 'base', 'col', 'embed',
  'param', 'source', 'track', 'wbr'
];

function emptySpec(): StyleSpec {
  const s: StyleSpec = {
    bold: false,
    italic: false,
    underline: false,
    strike: false,
    size: 1,
    sizeSet: false,
    align: '',
    indent: -1,
    hidden: false,
    imgW: '',
    imgH: '',
    marginTop: -1,
    marginBottom: -1
  };
  return s;
}

function clampSize(v: number): number {
  if (v < 0.7) {
    return 0.7;
  }
  if (v > 2.8) {
    return 2.8;
  }
  return v;
}

function mergeStyle(base: StyleSpec, add: StyleSpec): StyleSpec {
  const s: StyleSpec = {
    bold: base.bold || add.bold,
    italic: base.italic || add.italic,
    underline: base.underline || add.underline,
    strike: base.strike || add.strike,
    size: clampSize(base.size * add.size),
    sizeSet: base.sizeSet || add.sizeSet,
    align: add.align.length > 0 ? add.align : base.align,
    indent: add.indent >= 0 ? add.indent : base.indent,
    hidden: base.hidden || add.hidden,
    imgW: add.imgW.length > 0 ? add.imgW : base.imgW,
    imgH: add.imgH.length > 0 ? add.imgH : base.imgH,
    marginTop: add.marginTop >= 0 ? add.marginTop : base.marginTop,
    marginBottom: add.marginBottom >= 0 ? add.marginBottom : base.marginBottom
  };
  return s;
}

function hasStyle(s: StyleSpec): boolean {
  return s.bold || s.italic || s.underline || s.strike || s.sizeSet || s.align.length > 0
    || s.indent >= 0 || s.hidden || s.imgW.length > 0 || s.imgH.length > 0
    || s.marginTop >= 0 || s.marginBottom >= 0;
}

// ---------- CSS ----------

function parseFontSize(raw: string): number {
  const v: string = raw.trim().toLowerCase();
  if (v.length === 0) {
    return 0;
  }
  if (v === 'xx-small') {
    return 0.65;
  }
  if (v === 'x-small') {
    return 0.75;
  }
  if (v === 'small') {
    return 0.85;
  }
  if (v === 'medium') {
    return 1;
  }
  if (v === 'large') {
    return 1.2;
  }
  if (v === 'x-large') {
    return 1.45;
  }
  if (v === 'xx-large') {
    return 1.75;
  }
  if (v === 'smaller') {
    return 0.85;
  }
  if (v === 'larger') {
    return 1.2;
  }
  if (v.endsWith('%')) {
    const p: number = parseFloat(v.substring(0, v.length - 1));
    return isNaN(p) ? 0 : clampSize(p / 100);
  }
  if (v.endsWith('rem') || v.endsWith('em')) {
    const cut: number = v.endsWith('rem') ? 3 : 2;
    const e: number = parseFloat(v.substring(0, v.length - cut));
    return isNaN(e) ? 0 : clampSize(e);
  }
  if (v.endsWith('px')) {
    const px: number = parseFloat(v.substring(0, v.length - 2));
    return isNaN(px) ? 0 : clampSize(px / 16);
  }
  if (v.endsWith('pt')) {
    const pt: number = parseFloat(v.substring(0, v.length - 2));
    return isNaN(pt) ? 0 : clampSize(pt / 12);
  }
  return 0;
}

function parseIndent(raw: string): number {
  const v: string = raw.trim().toLowerCase();
  if (v.length === 0) {
    return -1;
  }
  if (v === '0' || v === '0px' || v === '0em') {
    return 0;
  }
  let n: number = 0;
  if (v.endsWith('rem') || v.endsWith('em')) {
    const cut: number = v.endsWith('rem') ? 3 : 2;
    n = parseFloat(v.substring(0, v.length - cut));
  } else if (v.endsWith('px')) {
    n = parseFloat(v.substring(0, v.length - 2)) / 16;
  } else if (v.endsWith('pt')) {
    n = parseFloat(v.substring(0, v.length - 2)) / 12;
  } else if (v.endsWith('%')) {
    n = parseFloat(v.substring(0, v.length - 1)) / 5;
  } else {
    return -1;
  }
  if (isNaN(n) || n < 0) {
    return 0;
  }
  if (n > 5) {
    return 5;
  }
  return n;
}

function normalizeAlign(raw: string): string {
  const v: string = raw.trim().toLowerCase();
  if (v === 'left' || v === 'start') {
    return 'left';
  }
  if (v === 'right' || v === 'end') {
    return 'right';
  }
  if (v === 'center') {
    return 'center';
  }
  if (v === 'justify' || v === 'justify-all') {
    return 'justify';
  }
  return '';
}

/** CSS 长度值（em 相对元素字号；px/pt 归一为 vp；% 保留百分比；auto / 非法返回 0） */
interface CssLen {
  value: number;
  unit: string;
}

function parseCssLength(raw: string): CssLen {
  let v: string = raw.trim().toLowerCase();
  const bang: number = v.indexOf('!important');
  if (bang >= 0) {
    v = v.substring(0, bang).trim();
  }
  if (v.length === 0 || v === 'auto' || v === 'none') {
    const none: CssLen = { value: 0, unit: '' };
    return none;
  }
  let n: number = 0;
  let unit: string = '';
  if (v.endsWith('rem') || v.endsWith('em')) {
    const cut: number = v.endsWith('rem') ? 3 : 2;
    n = parseFloat(v.substring(0, v.length - cut));
    unit = 'em';
  } else if (v.endsWith('px')) {
    n = parseFloat(v.substring(0, v.length - 2));
    unit = 'vp';
  } else if (v.endsWith('pt')) {
    n = parseFloat(v.substring(0, v.length - 2)) * 1.333;
    unit = 'vp';
  } else if (v.endsWith('%')) {
    n = parseFloat(v.substring(0, v.length - 1));
    unit = 'pct';
  } else {
    // HTML 里 width="24" 这种无单位写法按 CSS px 处理
    n = parseFloat(v);
    unit = 'vp';
  }
  if (isNaN(n) || n < 0) {
    const bad: CssLen = { value: 0, unit: '' };
    return bad;
  }
  const out: CssLen = { value: n, unit: unit };
  return out;
}

/** margin 简写：1~4 个值（上 右 下 左），只取上 / 下；-1 表示未指定 */
function parseMarginValue(raw: string): number {
  const v: string = raw.trim().toLowerCase();
  if (v.length === 0 || v === 'auto') {
    return -1;
  }
  if (v.endsWith('rem') || v.endsWith('em')) {
    const cut: number = v.endsWith('rem') ? 3 : 2;
    const n: number = parseFloat(v.substring(0, v.length - cut));
    return isNaN(n) ? -1 : Math.max(0, Math.min(5, n));
  }
  if (v.endsWith('px')) {
    const n: number = parseFloat(v.substring(0, v.length - 2)) / 16;
    return isNaN(n) ? -1 : Math.max(0, Math.min(5, n));
  }
  if (v.endsWith('pt')) {
    const n: number = parseFloat(v.substring(0, v.length - 2)) / 12;
    return isNaN(n) ? -1 : Math.max(0, Math.min(5, n));
  }
  if (v === '0') {
    return 0;
  }
  return -1;
}

function applyMarginShorthand(spec: StyleSpec, raw: string): void {
  const parts: string[] = raw.trim().toLowerCase().split(/\s+/);
  if (parts.length === 0 || parts[0].length === 0) {
    return;
  }
  // CSS margin 简写：1 值四边相同；2 值「上下 / 左右」；3 值「上 / 左右 / 下」；4 值「上 / 右 / 下 / 左」
  const top: number = parseMarginValue(parts[0]);
  let bottom: number = top;
  if (parts.length === 3) {
    bottom = parseMarginValue(parts[2]);
  } else if (parts.length >= 4) {
    bottom = parseMarginValue(parts[2]);
  }
  if (top >= 0) {
    spec.marginTop = top;
  }
  if (bottom >= 0) {
    spec.marginBottom = bottom;
  }
}

/** 解析一段 CSS 声明（style 属性或规则体里的内容） */
function parseDeclarations(text: string): StyleSpec {
  const spec: StyleSpec = emptySpec();
  const parts: string[] = text.split(';');
  for (let i = 0; i < parts.length; i++) {
    const part: string = parts[i];
    const colon: number = part.indexOf(':');
    if (colon < 0) {
      continue;
    }
    let prop: string = part.substring(0, colon).trim().toLowerCase();
    let val: string = part.substring(colon + 1).trim().toLowerCase();
    const bang: number = val.indexOf('!important');
    if (bang >= 0) {
      val = val.substring(0, bang).trim();
    }
    if (prop === 'font-weight') {
      if (val === 'bold' || val === 'bolder') {
        spec.bold = true;
      } else {
        const n: number = parseInt(val, 10);
        if (!isNaN(n) && n >= 600) {
          spec.bold = true;
        }
      }
    } else if (prop === 'font-style') {
      if (val === 'italic' || val === 'oblique') {
        spec.italic = true;
      }
    } else if (prop === 'text-decoration' || prop === 'text-decoration-line') {
      if (val.indexOf('underline') >= 0) {
        spec.underline = true;
      }
      if (val.indexOf('line-through') >= 0) {
        spec.strike = true;
      }
    } else if (prop === 'font-size') {
      const sz: number = parseFontSize(val);
      if (sz > 0) {
        spec.size = sz;
        spec.sizeSet = true;
      }
    } else if (prop === 'text-align') {
      const al: string = normalizeAlign(val);
      if (al.length > 0) {
        spec.align = al;
      }
    } else if (prop === 'text-indent') {
      const ind: number = parseIndent(val);
      if (ind >= 0) {
        spec.indent = ind;
      }
    } else if (prop === 'display') {
      if (val === 'none') {
        spec.hidden = true;
      }
    } else if (prop === 'width' || prop === 'height') {
      // 只对图片生效（在 <img> 解析处取用）；auto 视为未指定
      if (val.length > 0 && val !== 'auto') {
        if (prop === 'width') {
          spec.imgW = val;
        } else {
          spec.imgH = val;
        }
      }
    } else if (prop === 'margin') {
      applyMarginShorthand(spec, val);
    } else if (prop === 'margin-top') {
      const mt: number = parseMarginValue(val);
      if (mt >= 0) {
        spec.marginTop = mt;
      }
    } else if (prop === 'margin-bottom') {
      const mb: number = parseMarginValue(val);
      if (mb >= 0) {
        spec.marginBottom = mb;
      }
    }
  }
  return spec;
}

class CssSheet {
  private tagRules: Map<string, StyleSpec> = new Map();
  private classRules: Map<string, StyleSpec> = new Map();
  private idRules: Map<string, StyleSpec> = new Map();

  addSelector(selector: string, spec: StyleSpec): void {
    const sel: string = selector.trim();
    if (sel.length === 0 || !hasStyle(spec)) {
      return;
    }
    // 伪类、后代、兄弟、属性选择器先跳过，避免把局部样式套到整章
    if (sel.indexOf(':') >= 0 || sel.indexOf(' ') >= 0 || sel.indexOf('>') >= 0
      || sel.indexOf('+') >= 0 || sel.indexOf('~') >= 0 || sel.indexOf('[') >= 0
      || sel.indexOf('*') >= 0) {
      return;
    }
    if (sel.startsWith('#')) {
      if (sel.length > 1 && sel.indexOf('.') < 0) {
        this.put(this.idRules, sel.substring(1), spec);
      }
      return;
    }
    const dot: number = sel.indexOf('.');
    if (dot < 0) {
      if (this.isSimpleTag(sel)) {
        this.put(this.tagRules, sel.toLowerCase(), spec);
      }
      return;
    }
    if (dot > 0 && !this.isSimpleTag(sel.substring(0, dot))) {
      return;
    }
    const rest: string = sel.substring(dot + 1);
    const cls: string = rest.indexOf('.') >= 0 ? rest.substring(0, rest.indexOf('.')) : rest;
    if (cls.length > 0) {
      this.put(this.classRules, cls, spec);
    }
  }

  private isSimpleTag(s: string): boolean {
    if (s.length === 0) {
      return false;
    }
    for (let i = 0; i < s.length; i++) {
      const c: string = s.charAt(i);
      const code: number = c.charCodeAt(0);
      const isLower: boolean = code >= 97 && code <= 122;
      const isUpper: boolean = code >= 65 && code <= 90;
      const isDigit: boolean = code >= 48 && code <= 57;
      if (!isLower && !isUpper && !(isDigit && i > 0)) {
        return false;
      }
    }
    return true;
  }

  private put(map: Map<string, StyleSpec>, key: string, spec: StyleSpec): void {
    const old: StyleSpec | undefined = map.get(key);
    if (old === undefined) {
      map.set(key, spec);
    } else {
      map.set(key, mergeStyle(old, spec));
    }
  }

  /** 合并 标签规则 → class 规则 → id 规则 → 内联 style */
  resolve(tag: string, cls: string, id: string, inlineStyle: string): StyleSpec {
    let spec: StyleSpec = emptySpec();
    const byTag: StyleSpec | undefined = this.tagRules.get(tag);
    if (byTag !== undefined) {
      spec = mergeStyle(spec, byTag);
    }
    if (cls.length > 0) {
      const names: string[] = cls.split(/\s+/);
      for (let i = 0; i < names.length; i++) {
        const byCls: StyleSpec | undefined = this.classRules.get(names[i]);
        if (byCls !== undefined) {
          spec = mergeStyle(spec, byCls);
        }
      }
    }
    if (id.length > 0) {
      const byId: StyleSpec | undefined = this.idRules.get(id);
      if (byId !== undefined) {
        spec = mergeStyle(spec, byId);
      }
    }
    if (inlineStyle.length > 0) {
      spec = mergeStyle(spec, parseDeclarations(inlineStyle));
    }
    return spec;
  }
}

function parseCss(css: string, sheet: CssSheet): void {
  const clean: string = css.replace(/\/\*[\s\S]*?\*\//g, '');
  let pos: number = 0;
  while (pos < clean.length) {
    const brace: number = clean.indexOf('{', pos);
    if (brace < 0) {
      break;
    }
    const end: number = clean.indexOf('}', brace);
    if (end < 0) {
      break;
    }
    const selectorText: string = clean.substring(pos, brace).trim();
    const decl: string = clean.substring(brace + 1, end);
    pos = end + 1;
    if (selectorText.length === 0 || selectorText.startsWith('@')) {
      continue;
    }
    const spec: StyleSpec = parseDeclarations(decl);
    if (!hasStyle(spec)) {
      continue;
    }
    const selectors: string[] = selectorText.split(',');
    for (let i = 0; i < selectors.length; i++) {
      sheet.addSelector(selectors[i], spec);
    }
  }
}

// ---------- 文本与标签 ----------

function decodeEntities(input: string): string {
  if (input.indexOf('&') < 0) {
    return input;
  }
  let out: string = '';
  let last: number = 0;
  const re: RegExp = /&#(x?)([0-9a-fA-F]+);/g;
  let m: RegExpExecArray | null = re.exec(input);
  while (m !== null) {
    out += input.substring(last, m.index);
    const code: number = parseInt(m[2], m[1] === 'x' ? 16 : 10);
    if (!isNaN(code) && code > 0 && code <= 0x10ffff) {
      try {
        out += String.fromCodePoint(code);
      } catch (e) {
        out += ' ';
      }
    }
    last = re.lastIndex;
    m = re.exec(input);
  }
  out += input.substring(last);

  out = out.replace(/&nbsp;/gi, ' ');
  out = out.replace(/&lt;/gi, '<');
  out = out.replace(/&gt;/gi, '>');
  out = out.replace(/&quot;/gi, '"');
  out = out.replace(/&apos;/gi, '\'');
  out = out.replace(/&mdash;/gi, '—');
  out = out.replace(/&ndash;/gi, '–');
  out = out.replace(/&hellip;/gi, '…');
  out = out.replace(/&ldquo;/gi, '“');
  out = out.replace(/&rdquo;/gi, '”');
  out = out.replace(/&lsquo;/gi, '‘');
  out = out.replace(/&rsquo;/gi, '’');
  out = out.replace(/&middot;/gi, '·');
  out = out.replace(/&amp;/gi, '&');
  return out;
}

function getAttr(attrs: string, want: string): string {
  if (attrs.length === 0) {
    return '';
  }
  const re: RegExp = /([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))/g;
  let m: RegExpExecArray | null = re.exec(attrs);
  while (m !== null) {
    if (m[1].toLowerCase() === want) {
      let v: string = '';
      if (m[2] !== undefined) {
        v = m[2];
      } else if (m[3] !== undefined) {
        v = m[3];
      } else if (m[4] !== undefined) {
        v = m[4];
      }
      return decodeEntities(v);
    }
    m = re.exec(attrs);
  }
  return '';
}

function parseTag(raw: string): TagToken | null {
  let s: string = raw.trim();
  if (s.length === 0 || s.startsWith('!') || s.startsWith('?')) {
    return null;
  }
  let closing: boolean = false;
  if (s.startsWith('/')) {
    closing = true;
    s = s.substring(1).trim();
  }
  let selfClosing: boolean = false;
  if (s.endsWith('/')) {
    selfClosing = true;
    s = s.substring(0, s.length - 1).trim();
  }
  let nameEnd: number = 0;
  while (nameEnd < s.length) {
    const c: string = s.charAt(nameEnd);
    if (c === ' ' || c === '\t' || c === '\n' || c === '\r' || c === '\f') {
      break;
    }
    nameEnd++;
  }
  if (nameEnd === 0) {
    return null;
  }
  const token: TagToken = {
    name: s.substring(0, nameEnd).toLowerCase(),
    closing: closing,
    selfClosing: selfClosing,
    attrs: s.substring(nameEnd)
  };
  return token;
}

function findTagEnd(html: string, start: number): number {
  let quote: string = '';
  for (let i = start + 1; i < html.length; i++) {
    const c: string = html.charAt(i);
    if (quote.length > 0) {
      if (c === quote) {
        quote = '';
      }
    } else if (c === '"' || c === '\'') {
      quote = c;
    } else if (c === '>') {
      return i;
    }
  }
  return -1;
}

function headingLevel(tag: string): number {
  for (let i = 0; i < HEADING_TAGS.length; i++) {
    if (HEADING_TAGS[i] === tag) {
      return i + 1;
    }
  }
  return 0;
}

function isBlockTag(tag: string): boolean {
  return BLOCK_TAGS.indexOf(tag) >= 0;
}

function isInlineTag(tag: string): boolean {
  return INLINE_TAGS.indexOf(tag) >= 0;
}

function isVoidTag(tag: string): boolean {
  return VOID_TAGS.indexOf(tag) >= 0;
}

function defaultHeadingSize(level: number): number {
  if (level <= 1) {
    return 1.65;
  }
  if (level === 2) {
    return 1.45;
  }
  if (level === 3) {
    return 1.28;
  }
  if (level === 4) {
    return 1.15;
  }
  if (level === 5) {
    return 1.05;
  }
  return 1;
}

// ---------- 主解析 ----------

/** 没有写 margin 时的兜底段间距（em）：保持改造前「段间 0.6em、标题更松」的观感 */
function defaultMarginTop(kind: string): number {
  if (kind === 'h') {
    return 0.5;
  }
  if (kind === 'image' || kind === 'hr') {
    return 0.6;
  }
  return 0;
}

function defaultMarginBottom(kind: string): number {
  if (kind === 'p' || kind === 'quote' || kind === 'li') {
    return 0.6;
  }
  if (kind === 'h') {
    return 0.6;
  }
  return 0.6;
}

export function parseChapterHtml(html: string, extraCss: string = ''): RichBlock[] {
  const sheet: CssSheet = new CssSheet();
  // 外部样式表（<link href="...css">）由调用方取好传进来，先于章内 <style> 解析，
  // 这样章内 <style> 的规则可以覆盖它（与浏览器顺序一致）
  if (extraCss.length > 0) {
    parseCss(extraCss, sheet);
  }
  const styleRe: RegExp = /<style[^>]*>([\s\S]*?)<\/style>/gi;
  let sm: RegExpExecArray | null = styleRe.exec(html);
  while (sm !== null) {
    parseCss(sm[1], sheet);
    sm = styleRe.exec(html);
  }

  let src: string = html.replace(/<!--[\s\S]*?-->/g, '');
  src = src.replace(/<head[\s\S]*?<\/head>/gi, '');
  src = src.replace(/<(script|style|title)[^>]*>[\s\S]*?<\/\1>/gi, '');

  const blocks: RichBlock[] = [];
  const blockStack: BlockFrame[] = [];
  const inlineStack: InlineFrame[] = [];
  let runs: TextRun[] = [];
  let skipTag: string = '';

  const effectiveBlock = (): StyleSpec => {
    let s: StyleSpec = emptySpec();
    for (let i = 0; i < blockStack.length; i++) {
      s = mergeStyle(s, blockStack[i].spec);
    }
    return s;
  };

  const effectiveInline = (): StyleSpec => {
    let s: StyleSpec = emptySpec();
    for (let i = 0; i < inlineStack.length; i++) {
      s = mergeStyle(s, inlineStack[i].spec);
    }
    return s;
  };

  const pushInline = (tag: string, spec: StyleSpec): void => {
    const frame: InlineFrame = { tag: tag, spec: spec };
    inlineStack.push(frame);
  };

  const popInline = (tag: string): void => {
    for (let i = inlineStack.length - 1; i >= 0; i--) {
      if (inlineStack[i].tag === tag) {
        inlineStack.splice(i, 1);
        return;
      }
    }
  };

  const flush = (): void => {
    if (runs.length === 0) {
      return;
    }
    const eff: StyleSpec = effectiveBlock();
    let heading: number = 0;
    let quote: boolean = false;
    let list: boolean = false;
    for (let i = 0; i < blockStack.length; i++) {
      const f: BlockFrame = blockStack[i];
      if (f.heading > 0) {
        heading = f.heading;
      }
      if (f.quote) {
        quote = true;
      }
      if (f.list) {
        list = true;
      }
    }
    if (eff.hidden) {
      runs = [];
      return;
    }

    // 把块级样式并进每段文字，标题统一加粗
    const out: TextRun[] = [];
    for (let i = 0; i < runs.length; i++) {
      const r: TextRun = runs[i];
      const nr: TextRun = {
        text: r.text,
        bold: r.bold || eff.bold || heading > 0,
        italic: r.italic || eff.italic,
        underline: r.underline || eff.underline,
        strike: r.strike || eff.strike,
        size: r.size
      };
      // 行内图片（标题前的小图标等）原样带下去，text 为空，不参与摘录下标
      if (r.imageSrc !== undefined && r.imageSrc.length > 0) {
        nr.imageSrc = r.imageSrc;
        if (r.imgWidth !== undefined) {
          nr.imgWidth = r.imgWidth;
        }
        if (r.imgWidthUnit !== undefined) {
          nr.imgWidthUnit = r.imgWidthUnit;
        }
        if (r.imgHeight !== undefined) {
          nr.imgHeight = r.imgHeight;
        }
        if (r.imgHeightUnit !== undefined) {
          nr.imgHeightUnit = r.imgHeightUnit;
        }
      }
      out.push(nr);
    }

    // 去首尾空白（跨多个 run 的情况也要处理）；行内图片是内容，不能当空白删掉
    while (out.length > 0) {
      const first: TextRun = out[0];
      if (first.imageSrc !== undefined && first.imageSrc.length > 0) {
        break;
      }
      const trimmed: string = first.text.replace(/^\s+/, '');
      if (trimmed.length === 0) {
        out.shift();
      } else {
        first.text = trimmed;
        break;
      }
    }
    while (out.length > 0) {
      const lastRun: TextRun = out[out.length - 1];
      if (lastRun.imageSrc !== undefined && lastRun.imageSrc.length > 0) {
        break;
      }
      const trimmed: string = lastRun.text.replace(/\s+$/, '');
      if (trimmed.length === 0) {
        out.pop();
      } else {
        lastRun.text = trimmed;
        break;
      }
    }
    if (out.length === 0) {
      runs = [];
      return;
    }

    let text: string = '';
    for (let i = 0; i < out.length; i++) {
      text += out[i].text;
    }
    if (text.length === 0) {
      // 这一段只有图片、没有文字：作为块级图片输出（独立插图 / 封面等）
      for (let i = 0; i < out.length; i++) {
        const ir: TextRun = out[i];
        if (ir.imageSrc === undefined || ir.imageSrc.length === 0) {
          continue;
        }
        const imgBlock: RichBlock = {
          kind: 'image', runs: [], text: '', heading: 0,
          align: eff.align.length > 0 ? eff.align : 'center', indent: 0,
          size: eff.size > 0 ? eff.size : 1,
          imageSrc: ir.imageSrc,
          imgWidth: ir.imgWidth !== undefined ? ir.imgWidth : 0,
          imgWidthUnit: ir.imgWidthUnit !== undefined ? ir.imgWidthUnit : '',
          imgHeight: ir.imgHeight !== undefined ? ir.imgHeight : 0,
          imgHeightUnit: ir.imgHeightUnit !== undefined ? ir.imgHeightUnit : '',
          marginTop: eff.marginTop,
          marginBottom: eff.marginBottom,
          spaceBefore: 0
        };
        blocks.push(imgBlock);
      }
      runs = [];
      return;
    }

    const kind: string = heading > 0 ? 'h' : (list ? 'li' : (quote ? 'quote' : 'p'));
    let align: string = eff.align;
    if (align.length === 0) {
      if (heading > 0) {
        align = heading <= 2 ? 'center' : 'left';
      } else {
        align = 'justify';
      }
    }
    let baseSize: number = eff.size;
    if (heading > 0 && !eff.sizeSet) {
      baseSize = defaultHeadingSize(heading);
    }
    let indent: number = eff.indent >= 0 ? eff.indent : 0;
    if (heading > 0 || list) {
      indent = 0;
    }

    // 列表项前面给一个圆点（按纯文本算进 text，摘录下标才对得上）
    if (list && text.indexOf('· ') !== 0) {
      const bullet: TextRun = {
        text: '· ',
        bold: eff.bold,
        italic: false,
        underline: false,
        strike: false,
        size: 1
      };
      out.unshift(bullet);
      text = '· ' + text;
    }

    const block: RichBlock = {
      kind: kind,
      runs: out,
      text: text,
      heading: heading,
      align: align,
      indent: indent,
      size: baseSize,
      imageSrc: '',
      imgWidth: 0,
      imgWidthUnit: '',
      imgHeight: 0,
      imgHeightUnit: '',
      marginTop: eff.marginTop,
      marginBottom: eff.marginBottom,
      spaceBefore: 0
    };
    blocks.push(block);
    runs = [];
  };

  const appendText = (raw: string): void => {
    const decoded: string = decodeEntities(raw);
    const normalized: string = decoded.replace(/[\t\r\n ]+/g, ' ');
    if (normalized.length === 0) {
      return;
    }
    const inline: StyleSpec = effectiveInline();
    const size: number = inline.sizeSet ? inline.size : 1;
    if (runs.length > 0) {
      const prev: TextRun = runs[runs.length - 1];
      if ((prev.imageSrc === undefined || prev.imageSrc.length === 0)
        && prev.bold === inline.bold && prev.italic === inline.italic
        && prev.underline === inline.underline && prev.strike === inline.strike
        && Math.abs(prev.size - size) < 0.001) {
        prev.text += normalized;
        return;
      }
    }
    const run: TextRun = {
      text: normalized,
      bold: inline.bold,
      italic: inline.italic,
      underline: inline.underline,
      strike: inline.strike,
      size: size
    };
    runs.push(run);
  };

  /** <br> 是段内换行：追加 \n（Text 里能正常换行，摘录下标也把它当一个字符） */
  const appendBreak = (): void => {
    if (runs.length === 0) {
      return;
    }
    const inline: StyleSpec = effectiveInline();
    const size: number = inline.sizeSet ? inline.size : 1;
    const br: TextRun = {
      text: '\n',
      bold: inline.bold,
      italic: inline.italic,
      underline: inline.underline,
      strike: inline.strike,
      size: size
    };
    runs.push(br);
  };

  const pushBlockFrame = (tag: string, attrs: string): void => {
    const cls: string = getAttr(attrs, 'class');
    const id: string = getAttr(attrs, 'id');
    const style: string = getAttr(attrs, 'style');
    const spec: StyleSpec = sheet.resolve(tag, cls, id, style);
    if (tag === 'center') {
      spec.align = 'center';
    }
    const frame: BlockFrame = {
      tag: tag,
      spec: spec,
      heading: headingLevel(tag),
      quote: tag === 'blockquote',
      list: tag === 'li'
    };
    blockStack.push(frame);
  };

  const popBlockFrame = (tag: string): void => {
    for (let i = blockStack.length - 1; i >= 0; i--) {
      if (blockStack[i].tag === tag) {
        blockStack.splice(i, 1);
        return;
      }
    }
  };

  const pushInlineFrame = (tag: string, attrs: string): void => {
    const cls: string = getAttr(attrs, 'class');
    const id: string = getAttr(attrs, 'id');
    const style: string = getAttr(attrs, 'style');
    const spec: StyleSpec = sheet.resolve(tag, cls, id, style);
    if (tag === 'b' || tag === 'strong') {
      spec.bold = true;
    } else if (tag === 'i' || tag === 'em' || tag === 'cite') {
      spec.italic = true;
    } else if (tag === 'u') {
      spec.underline = true;
    } else if (tag === 's' || tag === 'strike' || tag === 'del') {
      spec.strike = true;
    } else if (tag === 'sub' || tag === 'sup' || tag === 'small') {
      if (!spec.sizeSet) {
        spec.size = 0.75;
        spec.sizeSet = true;
      }
    } else if (tag === 'big') {
      if (!spec.sizeSet) {
        spec.size = 1.2;
        spec.sizeSet = true;
      }
    }
    pushInline(tag, spec);
  };

  let pos: number = 0;
  while (pos < src.length) {
    const lt: number = src.indexOf('<', pos);
    if (lt < 0) {
      if (skipTag.length === 0) {
        appendText(src.substring(pos));
      }
      break;
    }
    if (lt > pos && skipTag.length === 0) {
      appendText(src.substring(pos, lt));
    }
    const gt: number = findTagEnd(src, lt);
    if (gt < 0) {
      break;
    }
    const token: TagToken | null = parseTag(src.substring(lt + 1, gt));
    pos = gt + 1;
    if (token === null) {
      continue;
    }
    if (skipTag.length > 0) {
      if (token.closing && token.name === skipTag) {
        skipTag = '';
      }
      continue;
    }
    if (token.name === 'script' || token.name === 'style' || token.name === 'title') {
      if (!token.closing) {
        skipTag = token.name;
      }
      continue;
    }

    if (token.name === 'br') {
      appendBreak();
      continue;
    }
    if (token.name === 'hr') {
      flush();
      inlineStack.length = 0;
      const effHr: StyleSpec = effectiveBlock();
      const hr: RichBlock = {
        kind: 'hr', runs: [], text: '', heading: 0, align: effHr.align, indent: 0, size: 1,
        imageSrc: '', imgWidth: 0, imgWidthUnit: '', imgHeight: 0, imgHeightUnit: '',
        marginTop: effHr.marginTop, marginBottom: effHr.marginBottom, spaceBefore: 0
      };
      blocks.push(hr);
      continue;
    }
    if (token.name === 'img' || token.name === 'image') {
      // 不立刻 flush：图片可能和文字在同一块里（标题前的小图标、行内表情等），
      // 先当成待定的行内图片放进 runs；如果这一块到结束都没文字，flush 会把它降级成块级插图。
      let imgSrc: string = getAttr(token.attrs, 'src');
      if (imgSrc.length === 0) {
        imgSrc = getAttr(token.attrs, 'xlink:href');
      }
      if (imgSrc.length === 0) {
        imgSrc = getAttr(token.attrs, 'href');
      }
      if (imgSrc.length > 0) {
        const cls: string = getAttr(token.attrs, 'class');
        const id: string = getAttr(token.attrs, 'id');
        const style: string = getAttr(token.attrs, 'style');
        const spec: StyleSpec = sheet.resolve(token.name, cls, id, style);
        let rawW: string = spec.imgW;
        let rawH: string = spec.imgH;
        if (rawW.length === 0) {
          rawW = getAttr(token.attrs, 'width');
        }
        if (rawH.length === 0) {
          rawH = getAttr(token.attrs, 'height');
        }
        const pw: CssLen = parseCssLength(rawW);
        const ph: CssLen = parseCssLength(rawH);
        const imgRun: TextRun = {
          text: '',
          bold: false,
          italic: false,
          underline: false,
          strike: false,
          size: 1,
          imageSrc: imgSrc,
          imgWidth: pw.value,
          imgWidthUnit: pw.unit,
          imgHeight: ph.value,
          imgHeightUnit: ph.unit
        };
        runs.push(imgRun);
      }
      continue;
    }
    if (isVoidTag(token.name)) {
      continue;
    }

    if (isBlockTag(token.name)) {
      flush();
      inlineStack.length = 0;
      if (token.closing) {
        popBlockFrame(token.name);
      } else if (!token.selfClosing) {
        pushBlockFrame(token.name, token.attrs);
      }
      continue;
    }

    if (isInlineTag(token.name)) {
      if (token.closing) {
        popInline(token.name);
      } else if (!token.selfClosing) {
        pushInlineFrame(token.name, token.attrs);
      }
      continue;
    }
    // 其它未知标签（ruby、rt、svg 等）：内容照常按文本走，标签本身忽略
  }
  flush();
  // 段间距按相邻两块折叠（取 max），用上一块的 margin-bottom 与本块的 margin-top 算；
  // 没写 margin 的块给保底值，CSS 里写了 margin 的（外部样式表现在会加载）优先按 CSS 来
  for (let i = 0; i < blocks.length; i++) {
    const b: RichBlock = blocks[i];
    const mt: number = b.marginTop >= 0 ? b.marginTop : defaultMarginTop(b.kind);
    if (i === 0) {
      b.spaceBefore = 0;
    } else {
      const prev: RichBlock = blocks[i - 1];
      const prevMb: number = prev.marginBottom >= 0 ? prev.marginBottom : defaultMarginBottom(prev.kind);
      b.spaceBefore = Math.max(prevMb * prev.size, mt * b.size);
    }
  }
  return blocks;
}

// ---------- 图片路径 ----------

function normalizePath(raw: string): string {
  const segs: string[] = raw.split('/');
  const stack: string[] = [];
  for (let i = 0; i < segs.length; i++) {
    const seg: string = segs[i];
    if (seg.length === 0 || seg === '.') {
      continue;
    }
    if (seg === '..') {
      if (stack.length > 0 && stack[stack.length - 1] !== '..') {
        stack.pop();
      } else {
        stack.push(seg);
      }
    } else {
      stack.push(seg);
    }
  }
  return stack.join('/');
}

/**
 * 给 EPUB 里的图片 src 生成几个候选资源路径：
 * 相对章节所在目录的规范路径、原始 src、文件名、解码后的规范路径。
 * 不同解析器对 getResourceContent 的路径基准不完全一致，逐个试即可。
 */
export function resolveImagePaths(chapterHref: string, src: string): string[] {
  const out: string[] = [];
  const cleanSrc: string = src.split('#')[0].split('?')[0];
  if (cleanSrc.length === 0) {
    return out;
  }
  const baseHref: string = chapterHref.split('#')[0].split('?')[0];
  const slash: number = baseHref.lastIndexOf('/');
  const dir: string = slash >= 0 ? baseHref.substring(0, slash + 1) : '';
  const combined: string = cleanSrc.startsWith('/')
    ? cleanSrc.substring(1)
    : `${dir}${cleanSrc}`;
  const norm: string = normalizePath(combined);
  const rawNorm: string = normalizePath(cleanSrc);
  const lastSlash: number = norm.lastIndexOf('/');
  const baseName: string = lastSlash >= 0 ? norm.substring(lastSlash + 1) : norm;

  const add = (p: string): void => {
    if (p.length > 0 && out.indexOf(p) < 0) {
      out.push(p);
    }
  };
  add(norm);
  add(rawNorm);
  add(cleanSrc.startsWith('/') ? cleanSrc.substring(1) : cleanSrc);
  add(baseName);
  try {
    add(decodeURIComponent(norm));
  } catch (e) {
    // 非法转义就跳过解码候选
  }
  return out;
}
