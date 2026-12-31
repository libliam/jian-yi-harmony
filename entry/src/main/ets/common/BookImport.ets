/**
 * 简忆 · 电子书导入与解析
 *
 * 系统文件选择器选本地书 → 复制到应用沙箱 files/books/ → bookParser 解析书名/作者/章节 → 入库。
 * 仓库层不碰文件系统（项目规则 4），文件操作集中在这里，业务模块可用 @kit.ReaderKit / @kit.CoreFileKit。
 *
 * bookParser.getDefaultHandler 需要真实沙箱路径（不是 file:// URI），所以必须先复制。
 * 支持格式以 Reader Kit 为准（epub / txt 等），这里用 fileSuffixFilters 限定常见电子书后缀。
 */

import { picker, fileIo } from '@kit.CoreFileKit';
import { bookParser } from '@kit.ReaderKit';
import { common } from '@kit.AbilityKit';
import { BusinessError, zlib } from '@kit.BasicServicesKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { addBook, listBooks, removeBook, replaceBookFile, updateBookAuthor } from '../db/BookRepo';
import { BookRow } from '../db/Models';

const BOOKS_DIR: string = 'books';
const SUFFIXES: string[] = ['.epub', '.txt', '.pdf', '.mobi'];

export interface ImportResult {
  bookId: string;
  title: string;
  author: string | null;
  chapters: number;
  /** true = 书架上已有同一本：没有新增记录，只把正文与元信息换到原记录上 */
  existing: boolean;
}

/** 选文件 → 复制进沙箱 → 解析出来的书目信息（还没入库） */
interface PreparedBook {
  dest: string;
  title: string;
  author: string | null;
  format: string;
  chapters: number;
}

/**
 * 让用户选一本本地书并复制进沙箱、解析元信息。
 * 返回 null 表示用户取消或格式读不了。
 */
async function pickAndPrepare(context: common.UIAbilityContext): Promise<PreparedBook | null> {
  const options: picker.DocumentSelectOptions = {
    fileSuffixFilters: SUFFIXES,
    maxSelectNumber: 1
  };
  let uris: string[];
  try {
    const viewPicker = new picker.DocumentViewPicker(context);
    uris = await viewPicker.select(options);
  } catch (err) {
    return null; // 用户取消
  }
  if (uris.length === 0) {
    return null;
  }

  const uri: string = uris[0];
  const dir: string = `${context.filesDir}/${BOOKS_DIR}`;
  try {
    fileIo.mkdirSync(dir, true);
  } catch (err) {
    // 目录已存在，忽略
  }

  // 目标文件名：时间戳 + 原后缀，避免重名覆盖
  const suffix: string = extractSuffix(uri);
  const dest: string = `${dir}/book_${Date.now()}${suffix}`;
  let srcFile: fileIo.File | null = null;
  try {
    srcFile = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    fileIo.copyFileSync(srcFile.fd, dest);
  } catch (err) {
    if (srcFile !== null) {
      fileIo.closeSync(srcFile);
    }
    return null;
  }
  fileIo.closeSync(srcFile);

  // 用沙箱路径解析元信息
  try {
    const handler: bookParser.BookParserHandler = await bookParser.getDefaultHandler(dest);
    const info: bookParser.BookInfo = handler.getBookInfo();
    const spines: bookParser.SpineItem[] = handler.getSpineList();
    const title: string = info.bookTitle.length > 0 ? info.bookTitle : stripSuffix(uri);
    let author: string | null = info.bookCreator !== undefined && info.bookCreator.length > 0
      ? info.bookCreator : null;
    // Reader Kit 的 bookCreator 对部分 EPUB 返回空（OPF 里 dc:creator 带 opf:role 等属性时），
    // 自己解包读 OPF 的 dc:creator 兜底；读不到就当没有作者，不阻断导入
    if ((author === null || author.trim().length === 0) && suffix === '.epub') {
      author = await readEpubCreator(dest, context.cacheDir);
    }
    const format: string = suffix.replace('.', '').toUpperCase();
    return { dest: dest, title: title, author: author, format: format, chapters: spines.length };
  } catch (err) {
    // 解析失败：文件已复制进沙箱，但没入库，留着无害（下次导入会用新时间戳）
    return null;
  }
}

/**
 * 选一本本地书并入库。返回 null 表示用户取消或解析失败。
 * 书架上已有同一本（书名一致、作者一致或任一方缺失）时不新增记录：
 * 沿用原记录（进度 / 阅读目的 / 合上时间 / 摘录都在），只把正文与元信息换上去；
 * 原来作者缺失而这次解析到了，顺便补上作者。
 * context 用 UIAbilityContext.filesDir 定位沙箱目录。
 */
export async function importLocalBook(context: common.UIAbilityContext): Promise<ImportResult | null> {
  const prepared: PreparedBook | null = await pickAndPrepare(context);
  if (prepared === null) {
    return null;
  }
  try {
    const hit: BookRow | null = await findSameBook(prepared.title, prepared.author);
    if (hit !== null) {
      const author: string | null = prepared.author !== null && prepared.author.trim().length > 0
        ? prepared.author : hit.author;
      await replaceBookFile(hit.id, prepared.title, author, prepared.dest, prepared.format,
        prepared.chapters);
      dropOldFile(hit.filePath, prepared.dest);
      return {
        bookId: hit.id, title: prepared.title, author: author, chapters: prepared.chapters, existing: true
      };
    }
    const id: string = await addBook(prepared.title, prepared.author, prepared.dest, prepared.format, null,
      prepared.chapters);
    return {
      bookId: id, title: prepared.title, author: prepared.author, chapters: prepared.chapters, existing: false
    };
  } catch (err) {
    return null;
  }
}

/**
 * 给「正文已丢失」的书重新补正文：选同一本电子书，换上正文文件，
 * 覆盖原来的书目信息，但沿用同一条书架记录（进度、阅读目的、合上时间、摘录都在）。
 */
export async function reimportBookFile(context: common.UIAbilityContext,
  bookId: string): Promise<ImportResult | null> {
  const prepared: PreparedBook | null = await pickAndPrepare(context);
  if (prepared === null) {
    return null;
  }
  try {
    await replaceBookFile(bookId, prepared.title, prepared.author, prepared.dest, prepared.format,
      prepared.chapters);
    return {
      bookId: bookId, title: prepared.title, author: prepared.author, chapters: prepared.chapters, existing: true
    };
  } catch (err) {
    return null;
  }
}

/** 正文文件是否还在沙箱里：卸载重装 / 清除数据会删掉它，而备份 JSON 里不带电子书正文 */
export function bookFileExists(book: BookRow): boolean {
  if (book.filePath === null || book.filePath.length === 0) {
    return false;
  }
  try {
    return fileIo.accessSync(book.filePath);
  } catch (err) {
    return false;
  }
}

/** 获取某本书的解析器（阅读页用）；路径取不到返回 null */
export async function handlerFor(book: BookRow): Promise<bookParser.BookParserHandler | null> {
  if (book.filePath === null || book.filePath.length === 0) {
    return null;
  }
  try {
    return await bookParser.getDefaultHandler(book.filePath);
  } catch (err) {
    const e: BusinessError = err as BusinessError;
    return null;
  }
}

function extractSuffix(uri: string): string {
  const clean: string = uri.split('?')[0];
  const dot: number = clean.lastIndexOf('.');
  return dot >= 0 ? clean.substring(dot).toLowerCase() : '.epub';
}

function stripSuffix(uri: string): string {
  const clean: string = uri.split('?')[0];
  const slash: number = clean.lastIndexOf('/');
  const name: string = slash >= 0 ? clean.substring(slash + 1) : clean;
  const dot: number = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

/** 规范化用于比对的文字：去首尾空白、忽略大小写 */
function normKey(s: string | null): string {
  return (s === null ? '' : s).trim().toLowerCase();
}

/**
 * 书架上是否已有同一本：书名一致，作者一致或任一方缺失（旧记录作者为空也算，
 * 这样作者缺失的旧书重新导入时既不算新书，又能顺手把作者补上）。
 */
async function findSameBook(title: string, author: string | null): Promise<BookRow | null> {
  const t: string = normKey(title);
  if (t.length === 0) {
    return null;
  }
  const a: string = normKey(author);
  const books: BookRow[] = await listBooks();
  for (const b of books) {
    if (normKey(b.title) !== t) {
      continue;
    }
    const ba: string = normKey(b.author);
    if (ba === a || ba.length === 0 || a.length === 0) {
      return b;
    }
  }
  return null;
}

/** 重复导入替换正文后，删掉这条记录原先的沙箱文件；失败忽略（旧正文可能早已丢失） */
function dropOldFile(oldPath: string | null, newPath: string): void {
  if (oldPath === null || oldPath.length === 0 || oldPath === newPath) {
    return;
  }
  try {
    fileIo.unlinkSync(oldPath);
  } catch (err) {
    // 忽略
  }
}

/** 两条记录是否是同一本书：书名一致，作者一致或任一方缺失（与导入去重同一套规则） */
function sameBookPair(a: BookRow, b: BookRow): boolean {
  const at: string = normKey(a.title);
  if (at.length === 0 || at !== normKey(b.title)) {
    return false;
  }
  const aa: string = normKey(a.author);
  const ba: string = normKey(b.author);
  return aa === ba || aa.length === 0 || ba.length === 0;
}

/** 这本书是否已经有阅读痕迹（进度 / 阅读目的 / 合上时间）——有痕迹的副本不自动删 */
function hasReadingState(b: BookRow): boolean {
  return b.percent > 0 || b.lastChapter > 0 || b.lastOffset > 0 || b.finishedAt !== null ||
    (b.purpose !== null && b.purpose.trim().length > 0);
}

/**
 * 清理早期版本重复导入留下的副本（启动时后台跑，幂等）：
 * 同名同本的记录只保留一条代表（有阅读痕迹的优先，其次最近更新）；
 * 被淘汰的副本只在它是「空壳」（没有任何阅读痕迹）时才软删记录并删沙箱文件，
 * 有痕迹的副本不自动删，留给用户自己决定。返回清掉的空壳数。
 */
async function dedupeDuplicateBooks(): Promise<number> {
  let books: BookRow[] = [];
  try {
    books = await listBooks(); // 已按 updated_at DESC
  } catch (err) {
    return 0;
  }
  const keep: BookRow[] = [];
  const drop: BookRow[] = [];
  for (const b of books) {
    let mate: BookRow | null = null;
    for (const k of keep) {
      if (sameBookPair(k, b)) {
        mate = k;
        break;
      }
    }
    if (mate === null) {
      keep.push(b);
      continue;
    }
    if (hasReadingState(b) && !hasReadingState(mate)) {
      const at: number = keep.indexOf(mate);
      if (at >= 0) {
        keep.splice(at, 1, b);
      }
      drop.push(mate);
    } else {
      drop.push(b);
    }
  }
  let removed: number = 0;
  for (const d of drop) {
    if (hasReadingState(d)) {
      continue;
    }
    try {
      await removeBook(d.id);
      removed++;
    } catch (err) {
      continue;
    }
    if (d.filePath !== null && d.filePath.length > 0) {
      try {
        fileIo.unlinkSync(d.filePath);
      } catch (err) {
        // 沙箱副本已不在就忽略
      }
    }
  }
  return removed;
}

/** 给缺少作者的 EPUB 补作者（早期导入时 Reader Kit 没解析出来）；返回补上的本数 */
async function backfillMissingAuthors(context: common.Context): Promise<number> {
  let books: BookRow[] = [];
  try {
    books = await listBooks();
  } catch (err) {
    return 0;
  }
  // 试过且没解析出作者的书记下来，别每次启动都把整本 EPUB 解压一遍
  let prefs: preferences.Preferences | null = null;
  let checked: string[] = [];
  try {
    const opts: preferences.Options = { name: 'jianyi_meta' };
    prefs = await preferences.getPreferences(context, opts);
    const raw: preferences.ValueType = prefs.getSync('book_author_checked', '');
    if (typeof raw === 'string' && raw.length > 0) {
      checked = raw.split(',');
    }
  } catch (err) {
    prefs = null;
  }
  let fixed: number = 0;
  let grew: boolean = false;
  for (const b of books) {
    if (b.author !== null && b.author.trim().length > 0) {
      continue;
    }
    if (b.format === null || b.format.toUpperCase() !== 'EPUB') {
      continue;
    }
    if (checked.indexOf(b.id) >= 0) {
      continue;
    }
    if (b.filePath === null || !bookFileExists(b)) {
      continue;
    }
    const author: string | null = await readEpubCreator(b.filePath, context.cacheDir);
    checked.push(b.id);
    grew = true;
    if (author === null || author.length === 0) {
      continue;
    }
    try {
      await updateBookAuthor(b.id, author);
      fixed++;
    } catch (err) {
      // 忽略单本失败
    }
  }
  if (grew && prefs !== null) {
    try {
      await prefs.put('book_author_checked', checked.join(','));
      await prefs.flush();
    } catch (err) {
      // 缓存写失败无妨，下次再试
    }
  }
  return fixed;
}

/**
 * 启动后的书架维护（后台跑，不阻塞启动；任何异常都不外抛）：
 * 先清掉重复导入留下的空壳副本，再给缺作者的 EPUB 补作者。返回是否改动了数据。
 */
export async function runBookMaintenance(context: common.Context): Promise<boolean> {
  let changed: boolean = false;
  try {
    if (await dedupeDuplicateBooks() > 0) {
      changed = true;
    }
  } catch (err) {
    // 去重失败不影响补作者
  }
  try {
    if (await backfillMissingAuthors(context) > 0) {
      changed = true;
    }
  } catch (err) {
    // 忽略
  }
  return changed;
}

/** 递归删除目录（容错，不抛错） */
function removeTree(path: string): void {
  try {
    if (!fileIo.accessSync(path)) {
      return;
    }
    const names: string[] = fileIo.listFileSync(path);
    for (const name of names) {
      const child: string = `${path}/${name}`;
      try {
        if (fileIo.statSync(child).isDirectory()) {
          removeTree(child);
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

/** 读一个 UTF-8 文本文件（元数据 XML 都很小；读失败返回空串） */
function readUtf8(path: string): string {
  try {
    const stat: fileIo.Stat = fileIo.statSync(path);
    if (stat.size <= 0 || stat.size > 8 * 1024 * 1024) {
      return '';
    }
    const buf: ArrayBuffer = new ArrayBuffer(stat.size);
    const f: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      fileIo.readSync(f.fd, buf);
    } finally {
      fileIo.closeSync(f);
    }
    const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
    return decoder.decodeWithStream(new Uint8Array(buf));
  } catch (err) {
    return '';
  }
}

/** 在解压目录里递归找第一个 .opf（container.xml 缺失时兜底） */
function findOpf(dir: string): string {
  try {
    const names: string[] = fileIo.listFileSync(dir);
    for (const name of names) {
      const child: string = `${dir}/${name}`;
      let isDir: boolean = false;
      try {
        isDir = fileIo.statSync(child).isDirectory();
      } catch (err) {
        continue;
      }
      if (isDir) {
        const found: string = findOpf(child);
        if (found.length > 0) {
          return found;
        }
      } else if (name.toLowerCase().endsWith('.opf')) {
        return child;
      }
    }
  } catch (err) {
    // 忽略
  }
  return '';
}

/** 解几个常见 XML 实体（作者名里的 & < > 引号） */
function decodeEntities(s: string): string {
  return s
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&amp;/g, '&');
}

/**
 * 从 EPUB 的 OPF 元数据里读作者（dc:creator）。
 * 整本解到 cacheDir 下的临时目录（zlib.decompressFile 要求 .zip 后缀，先拷一份 in.zip），
 * 读 META-INF/container.xml → rootfile → OPF 里第一个 dc:creator；
 * 任何一步失败返回 null，绝不阻断导入。
 */
async function readEpubCreator(epubPath: string, cacheDir: string): Promise<string | null> {
  const root: string = `${cacheDir}/epub_meta`;
  const tmpZip: string = `${root}/in.zip`;
  const out: string = `${root}/out`;
  try {
    removeTree(root);
    fileIo.mkdirSync(out, true);
    fileIo.copyFileSync(epubPath, tmpZip);

    await zlib.decompressFile(tmpZip, out, {});

    let opfPath: string = '';
    const container: string = readUtf8(`${out}/META-INF/container.xml`);
    if (container.length > 0) {
      const m: RegExpMatchArray | null = container.match(/full-path\s*=\s*["']([^"']+)["']/i);
      if (m !== null && m.length > 1) {
        opfPath = `${out}/${m[1]}`;
      }
    }
    if (opfPath.length === 0 || !fileIo.accessSync(opfPath)) {
      opfPath = findOpf(out);
    }
    if (opfPath.length === 0) {
      return null;
    }
    const opf: string = readUtf8(opfPath);
    const c: RegExpMatchArray | null = opf.match(/<dc:creator[^>]*>([\s\S]*?)<\/dc:creator>/i);
    if (c === null || c.length < 2) {
      return null;
    }
    const author: string = decodeEntities(c[1]).replace(/\s+/g, ' ').trim();
    return author.length > 0 ? author : null;
  } catch (err) {
    return null;
  } finally {
    removeTree(root);
  }
}
