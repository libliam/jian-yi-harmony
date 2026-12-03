# AGENTS.md · 简忆（JIAN YI）

> 给 AI 编码助手 / Agent 的项目速查与踩坑记录。
> **长期约定以 [`.trae/rules/project_rules.md`](./.trae/rules/project_rules.md) 为准**，本文件不重复规则，只写「怎么在这里干活」和「已经踩过的坑」。
> 背景资料：[`README.md`](./README.md)、[`.workbuddy/memory/`](./.workbuddy/memory/)。

---

## 0. 一句话

简忆是**要装到手机上的 HarmonyOS NEXT 原生应用**（ArkTS + ArkUI，Stage 模型），本地优先的个人心智工具：记下值得记住的句子、安排今天要做的事、读完手里的书、攒下一点一滴的成长。

## 1. 产品定位（最高优先级 · 用户 2026-11-12 明确）

- **是原生 App，不是网页，更不是 WebView 套壳。**
  `jianyi-prototype.html` 只是交互原型和设计事实来源，只允许用浏览器打开看效果。禁止把它塞进 `Web` 组件当运行时 UI，禁止为了让效果「像原型」而退回 HTML/CSS/JS。
- UI 必须是 ArkUI 声明式组件；持久化必须走 RelationalStore / Preferences。
  （当前工程没有一行 `Web` 组件，这一点本来是对的，别把它改坏。）
- **系统级操作必须按原生规范接**：系统返回键与侧滑返回、页面与 Ability 生命周期、前后台切换、状态栏与安全区、权限申请、通知、备份、桌面图标与启动窗口。
  凡涉及「用户在手机上的手势或系统行为」，不能只在界面画一个自绘按钮就算完成。
- 导航要有**真实页面栈**，让系统返回自然逐层回退。2026-11-13 已落地：搜索页与二级页是独立 `@Entry` 页面，进 router 系统页面栈；单页条件渲染覆盖层已退役。后续可迁移到官方更推荐的 `Navigation`，见第 4 节。
- 验收标准：断网可用、清后台再进数据还在、系统返回逐层退、切深浅色不闪黑、启动窗口不白屏 —— 行为像系统应用，而不是像浏览器标签页。
- 优先级（沿用 project_rules 1）：**能每天用 > 功能多**，单人本地使用，不做账号、不做社交。

## 2. 工程速查

| 项 | 值 |
|---|---|
| 平台 | HarmonyOS NEXT，`compatibleSdkVersion 6.1.1(24)`，`targetSdkVersion 26.0.1` |
| 编译 | DevEco Studio 5.0+；本机装有 DevEco Studio 26 + `devecocli`，Agent 可 `devecocli build` 真编译（2026-11-16 起可用，见 3.9 附注） |
| 入口 Ability | `entry/src/main/ets/entryability/EntryAbility.ets` → `loadContent('pages/Index')` |
| 页面注册 | `entry/src/main/resources/base/profile/main_pages.json`（4 个页面，Index 第一为启动页） |
| 主页面 | `entry/src/main/ets/pages/Index.ets`（页面栈底） |
| 独立页面 | `pages/SearchPage.ets`（搜索）、`pages/SubPage.ets`（习惯/心情/摘录/阅读）、`pages/GrowthPage.ets`（微光回顾） |
| 五个主视图 | `view/TodayView / QuoteView / TodoView / ReaderView / PlanView` |
| 全局弹层 | `view/QuickSheet`（录入），在 Index / SubPage / GrowthPage 各渲染一份，靠 `uiSheet` 控制 |
| 状态总线 | `common/Bus.ets`，AppStorage：`dbRevision` 与 `uiTab/uiTodoPane/uiSheet/uiSub/uiQuoteId/uiPlanDate`；`bumpRevision()` 是全局刷新总线，各视图 `@Watch('onRev')` 重拉；导航动作走 `UIContext.getRouter()` |
| 数据层 | `entry/src/main/ets/db/`，SQLite `databases/jianyi.db`，DB v2：9 张表 + 9 个仓库 + `Seed.ets` 示例数据 |
| 微光模块 | `db/GrowthRepo.ets` + `common/GrowthTag.ets`（本地推断）+ `common/GrowthAnalysis.ets`（现算统计）+ `view/GrowthCard.ets`（一步录入）+ `view/GrowthView.ets`（回顾），设计取舍见 3.6 |
| 通知提醒 | `common/Reminder.ets`（每晚回顾）+ `common/BizReminder.ets`（待办汇总 / 习惯 / 日程）+ `module.json5` 的 `PUBLISH_AGENT_REMINDER` 权限；reminderId 映射存 Preferences `jianyi_meta` |
| 应用图标 | `design/generate_icon.py` 生成；AppScope 与 entry **两套**分层资源 + `startIcon.png`，见 3.5 |
| 视觉常量 | `common/Theme.ets`（纸墨色板），页面与图标都禁止散落十六进制色值 |
| 参考留档 | `harmony-data/` 是设计参考，**不参与编译**；实际编译的是 `entry/src/main/ets/db/` |

三条贯穿全局的数据规则：UUID 主键、软删除（`deleted_at`）、派生数据查询时现算。

## 3. 已经踩过的坑

### 3.1 静态检查不能替代真编译（2026-11-12）

- 本机没有 HarmonyOS SDK（`DEVECO_SDK_HOME` / `hvigorw` 都没有），Agent 只做了括号平衡、相对导入、装饰器字面量、未使用导入的静态检查。
- 用户把工程放进 DevEco Studio 后遇到编译问题，**Studio 端修复后已在手机上看到应用预览**，随后提交为首轮完整编译版本。
- 教训：ArkTS 严格模式下，接口名一律以当前 SDK 的 `.d.ts` 为准；`@StorageLink` / `@Watch` 等装饰器参数用字符串字面量，不要用变量；写完必须明确告诉用户「未编译验证，请在 Studio 里跑一次」。

### 3.2 系统返回键一按就回桌面（诊断结论）

现象：在手机上按返回 / 侧滑返回，应用直接退到桌面，看起来像闪退。

根因（三点同时成立）：

1. `main_pages.json` 只注册了 `pages/Index` **一个页面**；
2. 五个主视图、全局搜索、快速录入弹层、四个二级页，全是 `Index` 内靠 AppStorage `ui*` 状态做的**条件渲染覆盖层**，不是页面 —— 没有页面路由，也没有 `Navigation` 栈；
3. 当时 `Index.ets` 没有 `onBackPress`，没人接管系统返回事件。

于是系统一看「页面栈只有一页、无历史可退」，直接把 UIAbility 送到后台（`onBackground`），屏幕就是桌面。**不是崩溃，进程还活着、本地数据没丢**，点图标回来状态仍在。切 tab 同样不进返回栈，所以按返回也不会回到上一个 tab。

**修法分两步（各算一次提交）**：

1. 2026-11-12：`Index` 加 `onBackPress(): boolean` 逐层消费返回（`录入弹层 → 搜索 → 二级页 → 回今日 → 二次退出`）+ 系统 Toast 提示，先让返回键可用。
2. 2026-11-13：把搜索与二级页拆成独立 `@Entry` 页面并注册，导航改为 push / back，由**系统页面栈**逐层 pop；`Index.onBackPress` 只负责录入弹层、回今日、二次退出。单页覆盖层正式退役。

**真机反馈（2026-11-13 晚）**：用户在手机上确认「返回分别返回到不同的地方，最终退出的时候也有提示」—— 逐层回退与二次退出 Toast 的行为目标已达成，「一按返回就回桌面」的问题解决。本次反馈只覆盖导航与返回；通知提醒、AGC 代理提醒、启动窗口观感未被提及，仍按 3.4 / 第 4 节保持「待真机验证」，不要顺手把整批改动标成已验证。

### 3.3 其他已验证的排错点

- `book.percent` 是 `REAL` 列，`RowUtil` 要走 `getDouble`；用 `getLong` 会把 0.40 读成 0。
- 首次启动示例数据用 Preferences 打标，用户删掉的记录不会在重启后复活；发布前置 `SEED_ENABLED = false`。
- 系统 Toast 若报接口名差异：`promptAction.showToast({...})` 与 `this.getUIContext().getPromptAction().showToast({...})` 二选一，按 SDK `.d.ts` 校正。
- **静态 `router.pushUrl` / `router.back` 自 API 18 起废弃**（官方推荐 `Navigation`）。本工程 API 24，统一改走 `UIContext.getRouter().pushUrl(...) / back()`；`import { router } from '@kit.ArkUI'` 现在只用来取 `router.RouterOptions` 类型。UIContext 由各 `@Entry` 页面的 `onPageShow` 挂到 `Bus.ets` 单例。
- 全局弹层 `QuickSheet` 不是页面：它在 Index 与 SubPage 各渲染一份，靠 `uiSheet` 显隐；SubPage 的 `onBackPress` 必须先关弹层（`return true`），再按一次才让系统 pop 页面。
- 二级页类型 `uiSub` / 摘录 id `uiQuoteId` 是跨页面参数，`openSub` 先写值再 push；**返回时不要提前清空**，否则 pop 动画里会闪成空白，下次打开会覆盖。
- 深色资源与 base 保持一致（纸色主题不随系统深浅模式翻转），避免启动窗口闪黑。

### 3.4 后台代理提醒：三道开关缺一不可（2026-11-13）

`reminderAgentManager.publishReminder` 运行时报 1700001 / 1700002，通常不是代码错，而是下面某一步没做：

1. `module.json5` 声明 `ohos.permission.PUBLISH_AGENT_REMINDER`（配 `$string:reminder_permission_reason`）；
2. 用户通知授权：`notificationManager.isNotificationEnabledSync()` 检查、`requestEnableNotification(context)` 弹窗。**用户拒绝后系统不会再弹窗**，只能文字引导去系统设置，别反复调用；
3. **AGC 项目设置 → 开放能力管理 → 勾选「代理提醒」→ 重新生成 Profile → 手动签名**。自动签名不带这个管控能力，权限不生效、配额为 0，表现就是 `publishReminder` 报 1700002。真机调试前一定要先确认这一步。

接口已核对（本工程 API 24）：`notificationManager` 从 `@kit.NotificationKit` 导入，`reminderAgentManager` 从 `@kit.BackgroundTasksKit` 导入；`ReminderRequestAlarm` 用 `hour/minute/daysOfWeek[1..7]` 做每日重复，`ReminderRequestCalendar` 用 `dateTime` 做一次性提醒；`publishReminder(req).then((id: number) => ...)` 返回 reminderId，**`cancelReminder(id)` 有 Promise 重载**（官方 V14 指南已确认，可直接 `await`）。
`actionButton` 在不同资料里有 `actionButton` / `actionButtons` 单复数差异，本项目暂不使用这个可选字段，避免卡在字段名上。
**通知失败绝不能阻断写库**，调用方 `.catch()` 记日志即可。

**业务提醒（2026-11-16 接入，`common/BizReminder.ets`）**：待办 / 习惯 / 日程三类已接代理提醒，设计取舍——

- **待办是「汇总提醒」不是每条一条**：今日待办默认截止当天 18:00（11-19 起录入弹层可用滚轮自选），按条发会在同一时刻弹一串通知。汇总只发一条（`todo_summary_reminder_id` 单 key）：最迫近的未来 `dueAt` 时刻 + 剩余数量，新增 / 勾选 / 取消勾选后重算，清空自动取消。调用点：`QuickSheet` 存今日待办后、`TodoView.toggle` 勾选后。
- **习惯是每日 ALARM**（`habit_rem_<habitId>`）：每天 `remindAt` 时刻响；**打卡后当日不会静音**（alarm 型做不到跳过单日，已知取舍）；**每周习惯不发**（表里没有「周几」字段）。
- **日程是一次性 CALENDAR**（`event_rem_<eventId>`）：`startAt` 时刻响，已过不发。
- **授权策略**：只在通知**已授权**时静默发布（`isNotificationEnabledSync`），写库路径绝不调 `requestEnableNotification` 弹窗——授权入口是设置页「每晚回顾提醒」开关（12-03 从今日页迁入，见 3.18）；被拒过就静默跳过。
- reminderId 映射存 Preferences `jianyi_meta`，不动表结构（P1 说的「字段已就绪」即指无需 DB v3）。
- **删除即取消（2026-11-19 已接）**：三个视图都有长按菜单（编辑 / 删除），删除前 `showAlertDialog` 确认；`TodoView.deleteRow` → `syncTodoSummaryReminder` 重算汇总，`SubPages.deleteHabit` → `cancelHabitReminder`，`PlanView.deleteEvent` → `cancelEventReminder`，均 fire-and-forget + `.catch()`。编辑走 `openEdit(kind, id)`（Bus `EDIT_KEY`），保存后提醒「先取消再重发」（BizReminder 内部处理，改期到过去旧提醒同样被取消）。
- **点击直达录入（2026-11-23 接入，`common/NotifyLaunch.ets`）**：四类提醒的 `ReminderRequest` 都带 `wantAgent`（`reminderAgentManager.WantAgent` 是 `{ pkgName, abilityName, parameters }` 纯数据对象，**不需要**异步的 `wantAgent.getWantAgent()`），`parameters.sheet` 分别是 task / habit / event / growth。点通知 → 系统拉起 EntryAbility：`onCreate`（冷启动）/ `onNewWant`（热启动）用 `sheetFromWant` 解析白名单 → `stashNotifySheet` 写 AppStorage `uiNotifySheet` → Index 的 `@StorageLink('uiNotifySheet') @Watch('onNotify')`（前台热启动）或 `aboutToAppear` 就绪后（冷启动）调 `consumeNotify()` → `takeNotifySheet` 取走并清空 → `switchTab(tabForNotifySheet)` + `openSheet`。**每次提醒发布都会重设 wantAgent**，所以 reminderId 重发后点击目标仍是最新类型。**真机未验**（同样卡 AGC 代理提醒能力）；验证时点通知应直接弹出对应录入弹层，不是只打开 App 首页。

**真机怎么验证（2026-11-13）**：代理提醒由系统到点发出，不在 App 内弹窗，光看界面看不出来。按顺序做：

1. 点主页右上角小齿轮进设置页（12-03 起开关在这里，不再在今日页），找到「每晚回顾提醒」打开开关。**开关能保持打开、且没出现「没能开启」红字 = `publishReminder` 返回了 reminderId**，说明权限 + AGC 能力 + 签名三道全通 —— 这一步已经排除绝大多数问题。
2. DevEco Studio 的 HiLog 过滤 `Reminder`：正常应无输出；`publish reminder failed: 1700002` = AGC「代理提醒」没开通或 Profile 没重签；`request notification failed` = 用户拒绝过授权，只能去「系统设置 → 应用 → 简忆 → 通知」手动打开。
3. 想看到通知真的弹出，三选一：等到 20:30；把手机系统时间调到 20:29 等一分多钟（需先关「自动确定时间」）；或临时把 `REVIEW_HOUR` / `REVIEW_MINUTE` 改成当前时刻 +2 分钟，重新编译安装一次，验完改回 `20` / `30`。
4. 打开开关后**把 App 从后台划掉**，到点仍应收到 —— 这一步才验证「系统代理」而不是 App 自己弹的。
5. 杀进程重进，开关应保持开启（Preferences `jianyi_meta` 持久化）。

### 3.10 @Builder 按值传参不刷新：chips 全部「只是看的」（2026-11-19 真机打回）

**现象**：录入弹层里所有单选 chips（类型 / 标签 / 今天长期 / 优先级 / 心情 / 频率 / 时间）点按毫无反应，像纯展示；写库正常、其它控件正常。3.7 修过 ForEach key（key 里带 `current`）并标了「已修未复验」——真机一验就打回：**ForEach key 和 @Builder 传参是两个独立的坑**，key 修对了 builder 也可能压根不重跑。

**根因**：`miniChips(options, current, kind)` 是 @Builder **按值传参**。ArkUI 规定：按值传参的 @Builder 内 UI 不随状态刷新——`pick()` 确实改了 `@State`，但 builder 的渲染闭包只认按引用传参（对象字面量）和内部直接 `this.xxx` 读取这两种依赖，三个独立参数一个都不建立。于是高亮永远停在初始值。

**修法（2026-11-19，`QuickSheet.ets`）**：改成单个对象字面量参数——`interface ChipGroup { options; current; kind }` + `this.miniChips({ options: ..., current: this.bucket, kind: 'bucket' })`，按引用传参后 builder 正常响应状态。

**判别口诀**：@Builder 里要用会变的状态，只有两条安全路——① builder 体内直接读 `this.xxx`（`TodoView.segButton` 的 `this.pane` 一直没坏，就是这个原因）；② 对象字面量按引用传参。独立参数只放**静态字面量**（`timeWheel('task')` 这种没问题），状态变量当独立参数传 = 必坏。

**排查顺序**：自绘控件点了没反应 → 先看它在不在 @Builder 里、状态是不是当参数传的 → 再查 ForEach key（3.7）→ 最后才怀疑数据层。

### 3.11 bindContextMenu 8+ 的 LongPress 重载真机不触发（2026-11-20 真机定位）

**现象**：待办 / 习惯 / 日程三处长按菜单在 Mate 60 Pro（API 26）真机上完全无反应——按住 1 秒以上不弹菜单，HiLog 无报错。写库、其它交互全部正常。

**排查过程（一次构建三信号定位）**：先在真机用 `uitest uiInput longClick` 精确注入排除落点因素（两轮 verify_ui 的触摸日志显示命中节点是 Scroll 而非行，证据不干净）；随后一个构建里放三个候选方案分别验证——① 8+ 老重载 + 规范 @Builder 引用：**失败**（连长按识别器都不注册）；② 显式 `LongPressGesture` + `bindContextMenu12` 的 isShown 受控形式：**成功**（原生菜单 + 编辑预填全通）；③ `LongPressGesture` + `bindPopup`：**成功**。菜单子窗机制本身没坏，坏的是 8+ 重载的长按触发。

**修法（2026-11-20，三视图统一）**：`LongPressGesture().onAction()` 记下长按的行（`this.menuTodo = item` + `this.todoMenuShown = true`），配 `.bindContextMenu(受控布尔表达式, this.rowMenu, { onDisappear: 复位 })`。要点：

- content 用**无参 @Builder 方法引用**，builder 体内读 `this.menuTodo`（3.10 安全路径①），`onDisappear` 里把 shown 复位 false。
- 受控表达式要带行 id 守卫：`this.todoMenuShown && this.menuTodo !== null && this.menuTodo.id === item.id`，多行互不串台。
- API 12+，不破 24 下限；`bindContextMenuByResponseType`（26+）别用。
- 规范引用形式不能带参数，所以「长按的是哪一行」必须靠手势回调写进 @State，菜单项 onClick 再读出来。

**真机调试工具箱（不烧 verify_ui 次数）**：`hdc shell uitest uiInput click/longClick/drag/keyEvent` 精确注入；`uitest dumpLayout -p` 拉节点树拿坐标与文本（比截图识别稳）；`uitest screenCap` + Pillow diff 判断界面是否变化；`devecocli device sqlite3 <设备db路径>` 直查真机库验证软删除。注意 `devecocli device app start` 需 `--ability EntryAbility`；锁屏要先 `device wake` + `device unlock`。

**菜单样式与位置对齐纸墨主题（2026-11-23）**：三处菜单经两轮调整，最终形态是 `bindPopup` + 自绘纸墨气泡，贴在手指按下处。
- **位置**：`bindContextMenu` 12+ 受控形式默认 `Placement.BottomLeft`（相对组件，不跟手指）；8+ 重载才是「显示在点击位置」但 API 26 真机长按不触发（见本节开头）。故改用 `LongPressGesture().onAction((event: GestureEvent) => ...)` 取 `event.fingerList[0].localX/localY` 存进 `@State menuX/menuY`，再 `.bindPopup(shown, { builder, placement: Placement.TopLeft, offset: { x: menuX, y: -menuY }, popupColor: C.paper, backgroundBlurStyle: BlurStyle.NONE, enableArrow: false, mask: false, autoCancel: true, onStateChange: ... })`，气泡向手指上方弹；靠近边缘系统自动调整。
- **外观**：弃用系统 `Menu`/`MenuItem`（`MenuItem` 没有 `fontColor`），builder 内自绘 `Column { Row('编辑') + Row('删除') }`，宽 132 / 行高 44 / 分隔线 `C.ruleSoft` / 纸底 `C.paper` / 圆角 `S.smallRadius` / 删除 `C.cinnabar`。onClick 里先置 shown=false 再执行编辑 / 删除。
- **ArkTS 坑**：① `GestureEvent` 没有 `localX/localY`，坐标在 `event.fingerList[0]`（`FingerInfo extends EventLocationInfo`）；② 回调参数不能写对象字面量类型 `(state: { isVisible: boolean })`，报 `arkts-no-obj-literals-as-types`，要定义 `interface PopupVisibleState { isVisible: boolean }`。
- `hvigorw assembleHap` 已通过；**真机待验**：气泡是否贴手指、offset 方向（若反向把 `-menuY` 改成 `menuY`）、编辑 / 删除回调与软删除是否仍正常。

### 3.12 ArkTS 编译错误速查：throw / 枚举大小写 / build 与 @Builder 作用域 / 签名密钥（2026-11-20 沉淀）

首批真编译集中暴露的几类错误与修法，再遇到直接按表处理：

- **`arkts-limited-throw`**：`throw` 只能抛 `Error` 型。`catch (err)` 里不能直接 `throw err`（err 是任意类型）；写 `const e = err as BusinessError; throw new Error(\`...：${e.message}\`)`，`BusinessError` 从 `@kit.BasicServicesKit` 导入。
- **枚举成员大小写以 SDK `.d.ts` 为准**：`TextAlign.Justify` ❌ → `TextAlign.JUSTIFY` ✅（10505001 报错时编译器会提示正确名，照抄即可）。
- **`build()` 与 `@Builder` 体内都禁止局部变量声明**（10905210 / 10905209，编译器实测拒绝，不是风格建议）：
  - 修法模式：**取值逻辑抽成私有普通方法**（普通方法内可以声明局部变量），UI 里调 `this.xxx()` 拿值；可空状态变量的收窄在方法内部完成（`SubPages.entryContent()` / `PlanView.slotTimeText()` / `ReaderView.currentPercent()` 模式）。
  - 别再写「@Builder 开头 `const e = this.entry` 收窄可空」——必被拒；也别指望 `if (this.x !== null)` 之后直接 `this.x.y` 的窄化能跨过 UI 转换。
  - `build()` 的整段条件内容抽成 `@Builder` 方法再调用（`ReaderView.readingCard()` 模式）。
- **编译错误是分批暴露的**：修完报出来的 4 条，重新 build 又冒出 2 条同类。同类错误一轮修完后，先 `arkts_check` 传**整个工程目录**扫一遍，把同类违反一次抓全，再 build；比「build → 修 → build」逐轮循环快。
- **签名配置是密钥，禁止入库**：`.sign/sign-config.json5` 含 `keyPassword` / `storePassword`。`.gitignore` 已加 `/.sign` 与 `/.cache`；该文件曾被暂存过，**提交前必须 `git status` 检查暂存区**，发现密钥文件用 `git rm --cached` 移出，文件保留本地（不影响 Studio 签名）。
- **PowerShell `Add-Content` 追加 `.gitignore` 的坑**：原文件末行没有换行符时，追加内容会拼进最后一行（出现过 `/.appanalyzer/.sign` 连成一行导致规则静默失效）。追加后逐行查看验证再提交。

### 3.13 桌面卡片与图标快捷方式（2026-11-23）

微光二期「随时随地」入口，两块独立系统能力，一次落地：

- **卡片 = FormExtensionAbility 三件套**：① `entryformability/EntryFormAbility.ets`（数据提供方，继承 `FormExtensionAbility`）；② `widget/pages/WidgetCard.ets`（卡片 UI）；③ `resources/base/profile/form_config.json`（描述卡片）。module.json5 里 `extensionAbilities` 加一项 `type: "form"`，`metadata.name = "ohos.extension.form"` / `resource = "$profile:form_config"`。
- **卡片 UI 是独立编译单元**，不能 import 任何业务模块（Theme.ets / Repo 都不行）。颜色只能 `$r('app.color.*')` 引用 color.json（与 Theme.ets 三处对应）；数据只能 `@LocalStorageProp('字段')` 读，由 `formBindingData.createFormBindingData({...})` 的 key 注入。
- **`onAddForm` 必须同步返回**：先返回占位数据，再异步 `initDb(context)` + 查库 + `formProvider.updateForm(formId, ...)` 刷新。formId 从 `want.parameters[formInfo.FormParam.IDENTITY_KEY]` 取。卡片进程与主进程是两套模块实例，要自己 initDb；查库失败保留占位等下次定时刷新，别让 Promise reject。
- **点击卡片/快捷方式都复用通知直达链路**：`FormLink({ action: 'router', abilityName: 'EntryAbility', params: { sheet: 'task' } })` 的 params 会透传到目标 `Want.parameters`；快捷方式 `shortcuts_config.json` 的 `wants[].parameters` 同理。两者带的 `sheet` 都被 `NotifyLaunch.sheetFromWant()` 解析 → `EntryAbility.onCreate/onNewWant` 暂存 → `Index` 消费打开录入弹层。四类 sheet 值：`task`/`habit`/`event`/`growth`。
- **快捷方式配置**：`resources/base/profile/shortcuts_config.json`（顶层 `shortcuts[]`，每项 `shortcutId`/`label`/`icon`/`wants[]`；`icon` 必须 `$media:` 引用，`parameters` 值必须是字符串）。挂在 EntryAbility 下：`metadata.name = "ohos.ability.shortcuts"` / `resource = "$profile:shortcuts_config"`。
- **卡片兼容性坑**：`Circle().fill()` 是 SDK 26+，工程兼容 SDK 24 会告警且旧机可能不显示；用通用属性 `Row().borderRadius().backgroundColor()` 画小圆点。`@Entry` 裸写（无 storage 参数）的告警是 ArkTS 卡片模板固有写法，框架自动注入 LocalStorage，可忽略。
- `hvigorw assembleHap` 已通过；**真机待验**：桌面能否添加「简忆·今日」卡片、数据是否刷新（今日待办三条 + 剩余件数）、点卡片直达待办录入、长按图标快捷方式「记一笔/加待办」是否弹出并直达。

### 3.14 电子书正文：Reader Kit 接入（2026-11-23）

- **Reader Kit 在 `sdk/default/hms` 下，不在 `openharmony` 目录**——它是华为私有 Kit（`@kit.ReaderKit`，since 5.0.4/API16，phone 支持，非 systemApi）。工程 `runtimeOS: HarmonyOS` 可直接 import，无需改 build 配置；探针文件 import 三种导出编译通过后再正式接入。查找接口时别只在 openharmony/ets 里搜，会误判「不支持」。
- **导出三件套**：`bookParser`（解析）、`ReadPageComponent`（阅读器 UI 组件）、`readerCore`（控制器）。
- **导入管线**：`picker.DocumentViewPicker.select()` 返回 `file://` URI，`bookParser.getDefaultHandler()` 要**真实沙箱路径**，必须先 `fileIo.openSync(uri, READ_ONLY)` 拿 `File` → `fileIo.copyFileSync(file.fd, destPath)` 复制到 `context.filesDir/books/`。注意新版 fs：`openSync` 返回 `File` 对象（不是 number），`copyFileSync` 第一个参数吃 `file.fd`（number）。
- **解析**：`handler.getBookInfo()` 取书名/作者，`handler.getSpineList()` 取章节列表，章节数存 book.totalPages；`addBook()` 入库。
- **阅读页是独立 `@Entry`（pages/ReaderPage）**，不是 SubPage 二级页——`ReadPageComponent` 要占满整页。bookId 经 `uiReaderBook` (AppStorage) 传入，`setReaderBook()` + `Bus.openReaderPage()` 跳转。
- **controller 装配时序**（在 `ReadPageComponent({ controller, readerCallback })` 的 `readerCallback` 里）：`ctrl.init(uiAbilityContext)` → `ctrl.registerBookParser(handler)` → `ctrl.setPageConfig(ReaderSetting)` → `ctrl.startPlay(spineIndex, domPos)`。`init` 返回 Promise，要 `.then()` 里按序做后面几步；加 `started` 防重入。
- **ReaderSetting 13 字段全必填**：fontName/fontSize/fontWeight/fontColor/fontPath/lineHeight/nightMode/themeColor/themeBgImg/flipMode(string，如 'horizontal')/scaledDensity/viewPortWidth/viewPortHeight。纸墨配色用 Theme.ets 的 C.ink/C.paper。
- **进度回写**：`ctrl.on('pageShow', cb)`，`PageDataInfo` 的 `resourceIndex`(章节) / `pageOffset` / `startDomPos` / `state`，state 要 `=== PageState.PAGE_ON_SHOW` 才算有效；用章节占比近似 percent，1.5s 节流后 `updateProgress()`。
- `hvigorw assembleHap` 已通过；**真机待验**：picker 选书→导入→书架出现、ReadPageComponent 正文渲染、翻页进度回写、重进续读。

### 3.15 数据导出：月度小结与全量备份（2026-11-23）

- **没有 ShareKit**：标准 SDK 无 `@kit.ShareKit`（那是华为新 Kit，本机没装）。导出走 `picker.DocumentViewPicker.save()` 让用户选保存位置，标准 SDK 可用，与导入用的 viewPicker.select 同一套。
- **流程**：内容写沙箱 `files/export/xxx` 临时文件 → `save({ newFileNames, fileSuffixChoices })` 拿目标 URI → `fileIo.openSync(两者)` + `copyFileSync(src.fd, dst.fd)`。
- **月度小结**：`common/DataExport.exportMonthlySummary()` 把 GrowthSummary 排成纯文本（分布/常提到的词/本月原文），挂在 GrowthView 顶部「导出小结」。
- **全量备份**：`exportAllData()` 用 `db().querySql('SELECT * FROM 表')` 导 9 张表成 JSON（导出是只读场景，在 common 层直接查，不经过 Repo）。入口在设置页「导出全部数据备份」（2026-12-03 从 GrowthView 底部迁入，见 3.18）。
- **ArkTS 坑**：① `querySql` 返回 `Promise<ResultSet>`，必须 await，queryAll 改成 async；② 对象字面量给 `Record<string, Object[]>` 会报 `arkts-no-untyped-obj-literals`，要定义显式 `interface BackupPayload`；③ `OpenMode` 的截断常量是 `TRUNC`（0o1000），**不是** `TRUNCATE`；④ `ResultSet.getColumnType()` 返回 Promise，同步取值用 `getColumnTypeSync()`。
- **系统云备份**：`EntryBackupAbility` 骨架本就能工作——系统备份框架自动备份整个应用沙箱（含 jianyi.db 与 WAL，恢复时 SQLite 自动重放），`onBackup/onRestore` 空实现无需强加 checkpoint（RdbStore 没公开该接口）。别为了「有代码」乱改。
- `hvigorw assembleHap` 已通过；**真机待验**：两个导出入口能拉起保存选择器、文件写对位置、内容完整。

### 3.16 隐私增强：数据库加密 + 应用锁（2026-11-23）

- **加密的正确开关是 `StoreConfig.encrypt?: boolean`，不是 securityLevel**。`securityLevel`（S1~S4）只是数据敏感度标记（影响备份/同步策略），真正的文件级 AES 加密靠 `encrypt: true`。之前 `securityLevel: S1` 是明文，**S4 不等于加密**。
- **加密状态库创建后不能直接改**（SDK 原文）。升级已有明文库必须走官方 `RdbStore.rekeyEx(cryptoParam)`（@since 22，工程 compatibleSdk 24 满足）。`cryptoParam.encryptionKey` 传空 `Uint8Array()` = 让 RDB 自动生成并托管密钥。
- **升级路径**（`db/JianYiDb.initDb`）：Preferences `jianyi_meta` 里的 `db_encrypted_v1` 标记判断是否已加密 → 未加密则 `encrypt:false` 打开旧库 → `rekeyEx()` 原地加密（**数据一行不丢，不重建库**）→ 以 `encrypt:true` + `SecurityLevel.S4` 重开 → 写标记。rekeyEx 失败则 catch 降级保持明文可用，绝不锁死用户数据；标记不写，下次启动重试。新装用户直接 `encrypt:true` 建库。
- **标记与库同生命周期**：都在应用沙箱、卸载一并清除，不存在「标记说加密、库是明文」错位。
- **应用锁**用 `@kit.UserAuthenticationKit` 的 `userAuth.getUserAuthInstance()` 拉系统原生人脸/指纹弹窗，不是自绘假锁。权限 `ohos.permission.ACCESS_BIOMETRIC`（normal 级，module.json5 声明 + string reason 即可，无需弹窗授权）。
- **接口坑**：① `getAvailableStatus()`（@since 9 签名）返回 **void**，靠抛异常（12500010 未录入等）表示不可用，不能当 number 用；② 一个 `UserAuthInstance` 只能用一次，每次认证新建；③ `on('result')` 成功码是 `UserAuthResultCode.SUCCESS`（12500000）；④ challenge 要真字节数组，`Uint8Array(16)` 填随机数，别拿 UUID 字符串强转。
- **锁的触发**：开关落 `jianyi_meta` 的 `app_lock_enabled`；「当前是否锁」落 `AppStorage('appLocked')`。Ability `onBackground`/`onForeground` 置锁，Index `aboutToAppear`（冷启动）+ `onPageShow`（回前台）看到锁就 `openLock()` push 独立 `pages/LockPage`。LockPage `onBackPress` 吞掉系统返回，认证成功 `unlock()` + `router.back()`。Bus 的 `lockShown` 防重复 push。开关在 GrowthView 底部，开启前用 `hasBiometric()` 探测设备已录入。
- `hvigorw assembleHap` 已通过；**真机待验**：老库升级后数据完好且能开、rekeyEx 是否在你机型生效、锁屏拦截返回键、指纹/面容解锁、回前台重新锁。
- **真机反馈（2026-12-03）**：点解锁没反应——认证面板弹出过，但成功后用静态 `router.back()`（API 18+ 废弃，真机不生效）跳转卡住 + `busy` 没复位按钮永久禁用。已改 `getUIContext().getRouter().back()`，见 3.17。

### 3.17 真机首轮验收四连修（2026-12-03）

真机跑起来后一轮反馈四个问题，全部定位修复 + 覆盖安装验证。详见 `.workbuddy/memory/2026-12-03.md`。

- **应用锁卡死**：`LockPage` 认证成功后静态 `router.back()` 不生效 → 改 `this.getUIContext().getRouter().back()`，先 `unlock()` 再 pop；成功回调加 `hilog`（TAG `JianYiAuth`）。SDK 核对：`on('result')` 的 `IAuthCallback` 是 `{ onResult(result) }` 对象形式（SDK 10+），原写法正确，`SUCCESS=12500000` 也对，问题不在回调签名。
- **锁死救急迁移**：用户设备已进不去、shell 无权改应用私有偏好（应用 uid ≠ shell）。`AppLock.repairLegacyLock()` 用 `lock_fix_v1` 标记在升级首次启动把旧 `app_lock_enabled` 强制关掉（数据不动），必须在 Index 读锁开关**之前**调用。真机已确认解锁。
- **长按菜单偏移**：`Placement.TopLeft` 已把气泡放组件上方，`offset.y` 再取负会越推越远。三视图统一改 `offset: { x: Math.min(menuX, 220), y: menuY }`。`FingerInfo.localX/localY` 是相对组件的 vp 坐标（`component/gesture.d.ts`），与 bindPopup offset 同坐标系。
- **阅读器二次进入黑屏**：`ReaderPage` 没释放书资源 → `aboutToDisappear()` 里 `controller.off('pageShow')` + `releaseBook()` + `started=false`（release 未 startPlay 时可能抛错，try/catch）。SDK 确认 `setPageConfig(ReaderSetting)` 可运行时改排版：加了字号 ±（12–30）、夜间模式切换，无需重启 startPlay。`book.filePath` 为空时给友好提示，不让 handlerFor 抛异常。
- **示例数据全清**：`Seed.SEED_ENABLED=false` + `clearDemoDataIfNeeded()`（`demo_cleared_v1` 标记一次性清理）。8 张软删除表写 `deleted_at`；`habit_record` 无 `deleted_at`（硬删表）单独 `DELETE FROM`。坑：`throw err` 触发 arkts-limited-throw，要 `throw new Error(...)`。
- **hdc 路径 / 安装**：本机 hdc 在 `sdk/default/openharmony/toolchains/hdc.exe`。Git Bash 下 `file send` 把 Windows 绝对路径拼到 cwd 后失败，改用 PowerShell 调 hdc。覆盖安装保留数据：`file send → bm install -p /data/local/tmp/xxx.hap → aa start -b <bundle> -a EntryAbility`。真机确认三标记生效 + 界面停在今日页 + 示例数据清空。

### 3.18 独立设置页（2026-12-03）

用户反馈设置类功能散落不友好，收进独立设置页。主页右上角悬浮小齿轮（全局可达）→ `openSettings()` 压入系统页面栈，系统返回键逐层退回主页。

- **归属**：应用锁、全量备份、每晚提醒三项集中到 `view/SettingsView.ets` + `pages/SettingsPage.ets`（独立 @Entry）；今日页 reminderCard、回顾页底部应用锁/备份 UI 已删。月度「导出小结」留在回顾页顶部（依赖该页统计上下文）。
- **齿轮实现**：Index 里全屏 `Row` + `Blank` 顶右对齐 + `hitTestBehavior(Transparent)`（不挡下层点击），按钮 `margin { right: S.pad, top: 10 }`。⚙ 特殊字符不进 uitest 无障碍文本树，真机验证只能用坐标点。
- **设置项复用现成能力**：`AppLock.isLockEnabled/setLockEnabled/hasBiometric`、`DataExport.exportAllData`、`Reminder.isReviewEnabled/enableReview/disableReview`——设置页只做状态展示 + 失败回滚，不重写底层逻辑。
- **坑**：大段替换 UI 时误重复插入 Refresh 收尾块导致 build 提前闭合，Read 复核括号后删除残留。**教训：大段 Edit 后必须 Read 复核收尾括号结构。**
- 编译 BUILD SUCCESSFUL；覆盖安装 + 真机点齿轮打开设置页 + 系统返回退回主页，均验证通过。

### 3.5 应用图标：分层资源与两处引用（2026-11-13）

HarmonyOS 的桌面图标是**分层资源**，不是一张图：

- `background.png`：1024×1024 **RGB 纯色不透明**，无文字、无透明像素、无手动圆角、无内边距。
- `foreground.png`：1024×1024 RGBA，只保留核心图形，其余区域 100% 透明。当前图形边界 `(259,221)-(765,803)`（简牍方案），中心 `(512,512)`，居中留足安全区。
- 系统会自动套圆形 / 圆角方形遮罩并裁切，**不要自己给资源裁圆角**。智能穿戴另有 152×152 单层规范，本工程暂未适配。
- `startIcon.png`（152×152，启动窗口中央）是**独立资源**，也要一起换；`startWindowBackground = #F6F2E9` 与图标底色相同，启动不闪色。

工程里 `AppScope/resources/base/media/` 与 `entry/src/main/resources/base/media/` **各有一套**同名文件，各自被 `layered_image.json` 引用；`app.json5` 和 `module.json5` 的 `icon` 都写 `$media:layered_image`。**module.json5 的 icon 优先级高于 app.json5**，只换一套会出现「桌面是新图标、应用列表还是旧图标」，上架审核也会以「未配置前景图/背景图」驳回。生成脚本已保证两套哈希一致。

设计落地在 `design/generate_icon.py`（Pillow，仅构建期依赖，不进 App），色值抄自 `Theme.ets` / `color.json`；三个方案一条命令切换，运行后同时刷新两套工程资源、`startIcon.png`、`design/icon-preview.png`、`design/icon-full.png`：

```bash
python design/generate_icon.py                  # slips 简牍·三简一绳（当前落地，用户 11-13 选定）
python design/generate_icon.py --scheme seal   # seal  朱印·白文「简」
python design/generate_icon.py --scheme page   # page  墨页·一页记录
```

2026-11-13 用户看过三方案预览后选定「**简牍**」为落地方案，脚本默认值已同步改为 `slips`；无参数重跑不会退回朱印。`make_preview()` 的底部尺寸样例跟着 `--scheme` 走，不会出现「卡片是 A 方案、效果展示是 B 方案」。

朱印方案的「简」字用 `STZHONGS.TTF`（华文中宋）：宋体横细竖粗最接近白文印，且比普通宋体耐缩小；脚本内置多平台字体 fallback。**换机器重新生成时若命中不同字体，字形会变**，`design/icon-full.png` 必须一起更新；简牍 / 墨页是纯几何图形，不受字体影响。图标资源是 PNG，不参与 ArkTS 编译，也不受「本机无 SDK」限制。

### 3.6 微光模块：结构后置，别把成本转嫁给录入（2026-11-13）

- 「多小的事都算」与「以后能分析」天然冲突。解法：**录入只收一句话**，维度与数值由 `common/GrowthTag.ets` 本地推断，用户不选也能存（未分类落 NULL），回顾页还能补标；统计全部由 `common/GrowthAnalysis.ets` 现算，不落库。
- 不做评分、目标、断签提醒、排行榜，也不写「你进步了 X%」这类评判。App 只把证据摆整齐，判断留给本人。
- 数据库从 v1 升到 v2：`JianYiDb.ets` 追加 `DDL_V2` 并在 `migrate()` 里按 `current < 2` 执行，**不要改建表语句**；REAL 可空列必须 `getDouble`（已加 `RowUtil.realOrNull`），用 `getLong` 会把小数读成 0。
- 示例数据用**独立标记** `growth_seeded_v1`：老用户升级只补微光，不会因为动 `demo_seeded_v1` 而重复灌入语录 / 待办。
- 回顾页是第 4 个 `@Entry` 页面；搜索结果点「微光」时不 pop 搜索页、直接 push 回顾页，返回时回到刚才的搜索结果，符合系统页面栈语义。
- 二期（未做）：桌面服务卡片 / 长按图标快捷方式实现真正的「随时随地」、通知点击直达录入、数值累计展示。这些都是**系统能力**，别用自绘按钮糊弄过去。

### 3.7 ForEach 的 key 必须带上展示字段与交互状态（2026-11-16 真机反馈）

**现象**：微光回顾页点维度标签没反应，补标选了新维度后那一行还显示旧标签。写库是成功的（`updateGrowthCategory` 正常），`load()` 也重拉了数据，HiLog 一条错都没有。

**根因**：`ForEach(arr, itemBuilder, keyGenerator)` 非首次渲染时**只按 key 判断能否复用组件**。原实现 key 只有不变的 `row.id` / `group.date`：

- key 相同 → 复用旧组件 → itemBuilder 不重跑 → `if (this.editingId === row.id)` 不重新求值，补标面板压根不展开；
- 改了 `category` 但 id 不变 → 复用旧组件 → 标签文本还是闭包里旧 `row` 的值。

这就是华为开发者博客描述的「数据改了、列表不刷新，而且一条报错都不产生」。`@State` 只观察第一层也救不了：即使 `groups` 整个换成新数组，key 没变照样复用。**界面没变但库里变了，先查 ForEach 第三个参数，别去改数据层。**

**第一版修法（不够，当天被真机否掉）**：加了 `@State listVersion` 并把它拼进 keyGenerator。用户反馈「切换标签不是实时变，要返回重进才看到」——**keyGenerator 里读组件状态变量不建立可靠依赖**，框架未必重算 key；只有返回重进触发首次渲染才拿到新数据。

**正解：keyGenerator 必须是纯函数，只读 item 自身字段；把变化信息编进数据源对象。**

- `GrowthView` 用 `GrowthItem { row, viewKey }` / `GrowthDayGroup { date, items, viewKey }` 包装数据。`itemKey = ${id}|${categoryLabel(category)}|${updatedAt}|${展开状态}` —— 补标会写 `updated_at`，所以维度一改 key 必变；`group.viewKey` 再汇总组内所有行，任一行变化整组换 key → 外层重建 → 内层拿到新数据。
- `load()` 缓存 `allRows`；点标签时 `this.groups = this.makeGroups(this.allRows)` **同步重算 viewKey、不读库**，展开/收起立即生效。
- 维度分布 / 热力 / 补标选项的 key 全部改成纯 item 字段（`name|count`、`index|count`、`line.join(',')`），不再引用任何 `this.*`。
- 补标选项给当前维度加深色高亮；`QuickSheet.miniChips` 的 key 从 `kind + opt` 改成 `${kind}|${opt}|${current}`，录入弹层 chips 选中态才会变。

**两条官方约束**：keyGenerator 是纯函数，**不要读组件状态变量、更不能改变组件状态**；itemGenerator 与 keyGenerator 是否声明 `index` 必须一致，否则框架会在返回值后自动拼 index。本项目几处 ForEach 两边对称。key 里不要塞与渲染无关的字段，会导致每帧重建。

**排查顺序**：界面没变但库里变了 → 先查 ForEach 第三个参数是不是纯函数、有没有带展示字段，别去改数据层；确认数据没重拉，再查 `dbRevision` 总线。

### 3.8 页面刷新机制：自动总线 + 原生下拉手势

- **全局自动刷新**：任何写库成功后调 `bumpRevision()`（`common/Bus.ets`），各视图的 `@StorageLink('dbRevision') @Watch('onRev')` 自动重拉数据；`Index.onPageShow` 回前台也会 bump 一次。**正常情况下用户不需要手动刷新**。
- **显式刷新**：回顾页用 ArkUI 原生 `Refresh` 组件包住 `Scroll`，`@State refreshing` 走 `$$` 双向绑定，`onRefreshing` 里 `load()` 结束后复位（成功/失败都要复位，否则刷新头收不回去）。这是系统手势，不是自绘按钮。
- 下拉刷新目前只在 `GrowthView` 落地；其它视图根组件结构不一（TodayView 是 `Scroll`，其余多为 `List` / 自定义容器），推广时逐个套，别一次性批量替换。

### 3.9 状态栏与安全区：组件级背景沉浸（2026-11-16）

**问题**：窗口默认非沉浸式，状态栏 / 手势条避让区由系统上色，与纸色页面割裂；且窗口默认底色在系统深色模式下是 `#FF1A1A1A`，页面转场 / 首帧可能闪黑（违反「切深浅色不闪黑」验收标准）。

**方案**（官方最佳实践「组件设置背景沉浸」，全工程 4 个页面根组件 + EntryAbility 各改一处，零手动避让计算）：

- 页面根组件用 `.background(C.paper)` 而非 `.backgroundColor(C.paper)`——`background()` 的 ResourceColor 重载自 API 20 起支持，且背景会**自动延伸进状态栏 / 手势条避让区**，内容仍留在安全区内，刘海 / 手势条 / 折叠屏 / 横竖屏全部自动适配。前提是组件与安全区边界重合（4 个页面根都是 100%×100%，满足）。**别顺手把它改回 `backgroundColor`**，那会退回「避让区系统上色」的割裂效果。
- `EntryAbility.onWindowStageCreate` 里 `getMainWindowSync()` 后：`setWindowBackgroundColor(C.paper)`（堵深色模式转场闪黑）+ `setWindowSystemBarProperties({ statusBarContentColor: C.ink, navigationBarContentColor: C.ink })`（状态栏时间 / 电量图标墨色压在纸底上可读）。
- **签名核对过本机 SDK `.d.ts`**：`setWindowBackgroundColor` 是同步 `void`（不能 `.catch`），`setWindowSystemBarProperties` 返回 `Promise<void>`。

**没选窗口级全屏（`setWindowLayoutFullScreen` + 手动 `getWindowAvoidArea` 避让）的原因**：纯色背景页面两种方案视觉效果完全一致，组件级改动小、无 inset 插值、无 `avoidAreaChange` 监听，风险低得多。以后若要「内容滚动到状态栏底下」的效果再升级。

**真机验证清单**：状态栏时间 / 电量呈墨色且底色为纸色无缝；底部手势条区域纸色、tab 标签不被遮挡；系统切深色模式后启动 / 页面转场不闪黑；录入弹层（QuickSheet）键盘弹出正常。`devecocli build` 已通过，效果待真机确认。

**3.1 附注（2026-11-16，2026-11-23 修订）**：本机 Agent 环境已装 DevEco Studio 26.0，3.1「本机无法真编译」的说法已过时；但「接口名以 SDK `.d.ts` 为准」的教训仍然有效。**当前可用的编译命令**：`devecocli` 与 `arkts_check` 已不在 Agent 的 PATH 里，改用 DevEco 自带 hvigor，且两个环境变量必须临时注入，否则报 `Invalid value of 'DEVECO_SDK_HOME'`：

```powershell
$env:DEVECO_SDK_HOME = 'D:\Program Files\Huawei\DevEco Studio\sdk'
$env:DEVECO_HOME = 'D:\Program Files\Huawei\DevEco Studio'
& 'D:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat' assembleHap --mode module -p product=default --no-daemon
```

实测 BUILD SUCCESSFUL（约 47s）；警告均为存量（`Function may throw exceptions`、`getContext` / `showToast` 弃用）。

## 4. 系统能力清单（当前状态）

| 能力 | 状态 | 说明 |
|---|---|---|
| 系统返回键 / 侧滑返回 | ✅ 已接，行为已真机确认 | 搜索页 / 二级页由系统页面栈自动 pop；`Index.onBackPress` 管录入弹层、回今日、二次退出 Toast；11-13 真机确认逐层返回与退出提示 |
| 数据安全：数据库加密 | 🟡 已实现，待真机验证 | `StoreConfig.encrypt:true` + `SecurityLevel.S4`；老库走 `rekeyEx()` 原地加密不丢数据，失败降级保可用；见 3.16 |
| 应用锁（指纹 / 面容） | 🟡 已修卡死，待复验解锁 | 系统 `userAuth` 原生认证 + 独立 LockPage 吞返回键；12-03 修复静态 router.back 卡死 + 一次性迁移解锁，见 3.17；重新开启后指纹/面容解锁待复验 |
| 真实页面栈与系统转场 | ✅ 已做并真机确认（router） | 6 个 `@Entry` 页面（Index / Search / Sub / Growth / Reader / Lock / Settings）+ `main_pages.json`；`UIContext.getRouter()` push / back |
| 前后台 / 页面生命周期 | 🟡 部分 | `EntryAbility` 有 onForeground/onBackground、onCreate 预热 DB；三个页面 `onPageShow` 挂 UIContext，Index 回来刷新数据 |
| 本地持久化 | ✅ | RelationalStore + Preferences，断网可用 |
| 页面数据刷新 | ✅ 全局自动；下拉刷新部分 | 写库 → `bumpRevision()` → 各视图 `@Watch('onRev')` 重拉；回顾页另有原生 `Refresh` 下拉手势，其它页面待推广，见 3.8 |
| 迁移 Navigation / NavPathStack | ⬜ 待做 | router 体系官方已不推荐；`Navigation` 支持分栏、路由拦截、引用传参 |
| 状态栏 / 安全区 / 沉浸式 | 🟡 已做（组件级背景沉浸），待真机验证 | 4 个页面根 `.background(C.paper)` + EntryAbility 窗口底色 / 状态栏墨色图标，见 3.9 |
| 通知提醒 | 🟡 已实现（每晚回顾 + 业务提醒 + 点击直达录入），待真机验证 | `Reminder.ets`：每晚 20:30 代理提醒 + 设置页开关（12-03 从今日页迁入，见 3.18）；`BizReminder.ets`：待办汇总 / 习惯每日 / 日程一次性；`NotifyLaunch.ets` 点通知直达对应录入弹层，见 3.4；真机前需 AGC 开通能力 |
| 桌面图标 / 启动窗口 | ✅ 已做，真机已确认 | 分层图标两层 1024² + `startIcon` 152²，纸墨风三方案可切换；11-13 用户确认桌面图标已变成简牍方案，见 3.5 |
| 电子书正文 | 🟡 黑屏/设置菜单已修，待复验 | picker 导入本地书→解析入库→ReadPageComponent 渲染→进度回写；12-03 加 releaseBook 修二次进入黑屏 + 字号/夜间设置面板，见 3.17。真机导入能看正文，修复项待复验 |
| 云备份与导出 | 🟡 已实现导出，待真机验证 | 系统云备份走 `EntryBackupAbility` 骨架（框架自动备份沙箱，空实现即可）；主动导出走 `common/DataExport.ets`（月度小结 txt 在回顾页顶部 + 全量 JSON 在设置页，见 3.15 / 3.18） |
| 独立设置页 | ✅ 已做并真机确认 | 主页右上角小齿轮 → SettingsPage，收拢应用锁 / 全量备份 / 每晚提醒三项；原散落位置移除。见 3.18 |
| 微光 · 随手记与回顾 | 🟡 真机已能运行，补标待复验 | `growth` 表 + 今日页一步录入 + 独立回顾页 + 搜索接入；11-16 用户真机确认 DB v2 迁移、页面跳转、录入都正常，仅回顾页补标无反应（ForEach key，见 3.7，已修未复验）。设计取舍见 3.6 |
| 桌面服务卡片 / 图标快捷方式 | 🟡 已实现，待真机验证 | 「简忆·今日」2*2 卡片显示今日待办三条 + 剩余件数，点卡片直达待办录入；图标长按「记一笔 / 加待办」直达录入。见 3.13 |

**下一步优先级**：P1、P2 代码均已于 11-23 落地待真机验（通知直达、桌面卡片/快捷方式、Reader Kit 正文、月度小结导出、全量备份导出）；同日新增隐私增强（数据库加密 + 应用锁，待真机验，见 3.16）。P3 迁移 `Navigation` + `NavPathStack`（router 已真机验证，只是 API 现代化，不急，按 project_rules 7 单独一轮）。云同步（本地为主 + 增量同步到你服务器）是后续独立大块，用户有现成服务器但选型未定。
（11-23 更正：**日程日期选择早已落地**——`PlanView.load()` / `pickDay()` 都调 `setPlanDate()`，`QuickSheet.save()` 的 event 分支读 `uiPlanDate`，周条点哪天日程就落到哪天。此前「`uiPlanDate` 无人写入、日程恒为今天」的记录是过时的，不要再按它开工。）
（11-12 定的 P0「真实页面栈」已于 11-13 用 router 方案落地，**11-13 晚真机确认行为达标**；迁移 `Navigation` 因此只是 API 现代化，不再紧急，别在功能还没铺完时急着动它。按 project_rules 7「一次提交只做一件事」留作单独一轮。）

## 5. 给 Agent 的工作准则

1. **改文件前先重新 Read**。用户会在 DevEco Studio 里手动修代码（已经发生过一次），不要拿记忆里的旧内容去 `Edit`；`old_string` 一律以磁盘现状为准。改完顺手看 `git status` 确认没碰到用户自己的工作。
2. 不引入第三方 UI 框架、npm 运行时依赖，不引入 WebView 承载业务 UI（project_rules 2 + 本文第 1 节）。
3. 做交互前先问一句：**这是系统能力还是界面自绘？** 系统能力优先用 Kit / 生命周期 / 路由栈，别习惯性画个按钮了事。
4. 本机可用 `arkts_check` + `devecocli build` 编译验证（见 3.1 附注）；改完先 `arkts_check` 再 `devecocli build`。静态自检仍要看：相对导入路径、装饰器参数为字面量、无未使用导入、可空类型处理、新增页面是否同步 `main_pages.json`。
5. 改数据层遵守 `DB_VERSION + 1` 与 `migrate()`，禁止改建表语句；页面里不出现 SQL。
6. 原型与代码不一致时以 `jianyi-prototype.html` 为准并同步代码（project_rules 6），但**原型只是设计参考，不是运行时**。
7. 完成实质工作后把结论追加到 `.workbuddy/memory/YYYY-MM-DD.md`；用户表达的长期偏好另写 `.workbuddy/memory/MEMORY.md`。**不要删除 `.workbuddy/` 目录**。
8. 提交信息沿用 `feat: / fix: / refactor: / docs:`，一次提交只做一件事。
9. **提交后直接推送远程**（用户 2026-11-13 明确）：commit 完紧接着 `git push origin main`，不要只留本地提交等用户来问。远端 `https://github.com/libliam/jian-yi-harmony.git`，分支 `main`。推送前确认 `.sign` / `local.properties` / build 产物已被 `.gitignore` 排除；若因网络或凭据失败，如实报告，不要擅自换协议或 force push。
10. **真机验证纪律**（2026-11-20 沉淀）：破坏性操作（删除 / 编辑保存）一律用**自建临时数据**走完整闭环——UI 变化 + `devecocli device sqlite3` 查库双重确认，不留「只验了一半」的状态；用户真实数据只验只读路径（如只验菜单弹出，不点删除）。自动化验证前先确认**注入工具本身有效**（如在桌面空地长按能弹壁纸面板），证据不干净（如命中节点是 Scroll 而非行）不下结论。
11. **疑难交互定位法**（2026-11-20 沉淀）：优先「**一个构建放多个候选方案**」分别落地到不同视图 / 分支条件，装一次包对照验证多组信号，比「改一版 → 装 → 验 → 再改」循环快数倍（3.11 的三信号实验即此法）。日常真机验证优先用 `uitest` 注入 + `dumpLayout`（3.11 工具箱，不烧 verify_ui 预算、坐标精确），verify_ui 留给收尾整体确认。
