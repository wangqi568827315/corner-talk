# CornerTalk · Windows 11 版

CornerTalk 是藏在桌面一角的个人 AI 助手：右下角一枚悬浮图标，点一下或按全局热键，桌面弹出圆角气泡窗口，
所有对话只保存在本机。本目录是 **Windows 11 专属实现**：功能参考 macOS 原版的设计思路
（见仓库 `.docs/corner_talk.md`），但**不再追求与 macOS 行为一一对应**，只按 Windows 的使用习惯优化
（例如允许删除任意模型、自动选用已配置好密钥的模型、提示条内“去配置”而不强制跳转设置页）。

> 说明：`win/` 与 macOS 仓库独立，不修改任何 Swift 源码；Windows 版新增能力无需反向同步到 macOS。

## 直接运行

免安装目录已生成在 `out/CornerTalk-win32-x64/`，双击 `CornerTalk.exe` 即可（也可用压缩包 `out/CornerTalk-win32-x64.zip` 拷贝到其他 Windows 11 机器解压运行）。

> 最新构建另存在 `out/CornerTalk-win32-x64-v6/`（压缩包 `CornerTalk-win32-x64-v6.zip`）：**长时间挂机稳定性加固**（窗口收起时不再重发全量快照、流式期间改推增量补丁、弹窗期间不自动收起、残留拖动会话与图标可聚焦状态自愈、SQL 语句缓存）。`v5` 修复图标解锁后单击失效并加上右键菜单，`v4` 支持任意 OpenAI 协议服务商（含远程明文 HTTP）。旧目录仍在运行时请先退出旧版再启动新版，各目录共用同一份 `%APPDATA%\CornerTalk` 数据。

- 启动后桌面工作区右下角（任务栏上方）出现悬浮图标，不占任务栏；托盘也有图标。
- 点击图标或按 `Alt + Space` 唤起气泡窗口；未固定时点击别处自动收起，生成会在后台继续。
- **在悬浮图标上点右键**会弹出与托盘相同的菜单：打开 CornerTalk / 新建对话 / 设置… / 退出 CornerTalk（解锁后拖动图标不会误触发切换）。
- 第一次发送公网服务商的请求前会询问一次同意；API Key 在「设置 → 服务商」中填写，使用 Windows DPAPI 加密保存。
- 「设置 → 服务商」保存配置后可点击「检测可用模型」，从服务商 `/models` 返回的列表中一键添加模型；「设置 → 模型」编辑弹窗里的「获取列表」也可直接点选填入 model ID。
- 「设置 → 模型」可编辑任意模型的名称、所属服务商、思考/识图开关，也可**直接删除**自定义或内置模型：历史对话与回复全部保留，引用它的对话自动迁移到其他可用模型；只剩最后一个模型时拒绝删除。
- 保存或添加模型、保存密钥后，默认模型和当前空白对话会自动切换到已配置好密钥（或本机服务）的模型，避免新对话仍落在未配置的内置 DeepSeek 上。
- 模型不可用时不再只显示「暂无可用模型」：模型菜单会列出**每个模型不可用的原因**（服务商已停用 / 模型已停用 / 未配置 API Key / 服务商已不存在），并给出「启用服务商 / 启用模型 / 去配置」一键修复；顶部模型按钮与提示条也会说明原因。
- **联网搜索与阅读链接**（DeepSeek 官方接口的全部模型，不限 flash）：聊天输入框的「联网」开关**默认开启**（工具本身不计费，只计模型 Token），开启后请求会声明 `deepseek_web_search` 与 `deepseek_read_url` 服务端工具，模型自行判断是否搜索；回答上方展示搜索/打开网页/阅读链接步骤，下方列出参考来源，工具块与引用会落库并在后续轮次原样回传（`signature` 用于还原阅读过的网页）。
  - 开关始终可见：服务商不是 DeepSeek 官方接口、或该模型曾被服务端拒绝过工具时，按钮显示为虚线划线并写明原因，点击只解释不静默改状态。
  - 若服务商以 HTTP 400/422 拒绝工具，会自动去掉 `tools` 重发一次（保证仍能拿到回答），并把该模型记入 `webSearchRejectedModels`，之后不再白等失败请求。
- 缺少 Key 或模型停用时，聊天输入区上方给出提示条与「去配置 / 管理模型」按钮，不再强制把窗口切到设置页。
- 未发送的草稿文字与草稿图片会保留，退出或重启后自动恢复。
- **任意 OpenAI 协议服务商**：「设置 → 服务商 → 添加自定义服务商」可填任意 Base URL（形如 `https://host/v1` 或 `http://内网IP:端口/v1`）。
  - 地址会先做规范化（清掉首尾空白、零宽字符、全角 `：` `／`）再校验，并按原因报错：含空格、含账号密码、含查询参数/片段、协议不是 http/https、无法解析，各有各的提示，不再一律显示「必须是有效的 HTTPS 地址」。
  - **远程明文 HTTP**（非 `localhost` / `127.0.0.1` / `::1` 的 `http://`）现在允许添加，但必须先确认风险：新增服务商弹窗里需勾选确认，编辑、测试连接、检测模型、发送前也会弹确认；同意记录按「服务商 ID + 地址 + `|insecure`」单独保存，改地址会重新询问。
  - 首次向公网/明文服务商发送时仍会询问一次「同意并发送」，取消则不产生任何消息，草稿保留。

## 开发与构建

```bash
cd win
npm install            # 若 Electron 二进制下载失败：ELECTRON_MIRROR=https://npmmirror.com/mirrors/electron/ node node_modules/electron/install.js
npm start              # 开发模式运行（注意：环境中不能设置 ELECTRON_RUN_AS_NODE=1）
npm test               # 78 项单元测试（node:sqlite + 纯 Node 依赖注入，不访问真实网络）
npm run package        # 重新生成 out/CornerTalk-win32-x64 免安装目录（已裁剪多余语言包与 dxcompiler.dll）
npm run package -- CornerTalk-win32-x64-v3     # 可选：另存到别的目录名（旧版本仍在运行时用）
npm run make-icon      # 由 resources/AppIcon.png 重新生成多尺寸 AppIcon.ico
```

技术栈：**Electron 45**（Chromium 156 / Node 24.24）+ **node:sqlite**（SQLite 3.53，含 FTS5 trigram 全文索引）
+ **markdown-it 15**。渲染层不直接访问 Node 能力，全部通过 `preload.js` 暴露的 `window.cornerTalk` 调用。

## Windows 适配说明（对照 macOS 原版）

| 能力 | macOS 原版 | Windows 11 版 |
| --- | --- | --- |
| 悬浮图标 | 无边框 NSPanel 贴在屏幕右下 | 透明无边框窗口停靠在工作区（`workArea`）右下角，位于任务栏上方；支持拖动、锁定与恢复默认位置 |
| 聊天窗口 | 圆角面板、投影、八方向自绘缩放 | 透明窗口 + 16px 投影留白；渲染层八方向命中区，主进程按 `WindowPlacement.resizedFrame` 计算并限幅到工作区 |
| 点击外部收起 | 全局鼠标监听 | 窗口 `blur` 事件（图钉固定、弹窗打开、生成询问时不收起） |
| 全局热键 | Carbon RegisterEventHotKey（默认 ⌥Space） | `globalShortcut`（默认 `Alt + Space`，可选 `Ctrl+Alt` / `Ctrl+Shift` × Space/K/J/Enter），注册失败会在设置中提示 |
| 托盘 | 菜单栏图标 | 系统托盘图标（切换聊天 / 设置 / 退出），左键单击切换聊天 |
| API Key | Keychain | **DPAPI**（`safeStorage.encryptStringAsync`），密文存于 `userData/secrets.json`，不进 SQLite 与日志 |
| 数据库 | GRDB + FTS5 trigram | `node:sqlite`，保留相同迁移链 `initial_schema → v2_enhancements → v3_web_search → v4_web_search_default_on`、FTS5 触发器与 v1 旧库升级 |
| 模型管理 | 历史引用仅允许停用 | **可删除任意模型**：会话/消息迁移到其他可用模型（消息保留 `actualModel` 供历史展示），默认模型由接替者继任 |
| 图片附件 | ImageIO 缩放 / 判断透明通道 | `nativeImage`，最长边 ≤ 1600，带透明存 PNG、否则 JPEG 0.82 |
| 系统服务（带入选中文本） | NSServices | 命令行 `CornerTalk.exe --send "文本"`、`--new`、`--toggle`，或协议 `cornertalk://send?text=…`，由单实例锁转交已运行实例 |
| 登录时启动 | SMAppService | `app.setLoginItemSettings`（仅打包后的 `CornerTalk.exe` 可用，开发模式会置灰并说明） |
| 主题 | 极光玻璃 / 暖纸奶油 / 午夜石墨 | 三套配色与明暗模式一一对应；极光跟随系统深浅色 |
| Markdown 渲染 | MarkdownUI | markdown-it（`html: false`，不自动加载远程图片，代码块带复制按钮） |
| 应用内快捷键 | ⌘N/⌘\/⌘F/⌘M/⌘K/⇧⌘P/⌘, | Ctrl+N / Ctrl+\ / Ctrl+F / Ctrl+M / Ctrl+K / Ctrl+Shift+P / Ctrl+,（Esc 逐级关闭浮层） |

## 目录结构

```
win/
├─ main.js                  主进程入口：单实例锁、DPAPI、剪贴板/对话框适配、启动参数与协议
├─ preload.js               contextBridge 暴露 window.cornerTalk（命令、状态订阅、图标/缩放 IPC、Markdown 渲染、主题）
├─ src/shared/              纯逻辑、与 Electron 无关、可在 Node 中直接测试
│  ├─ sse.js                按字节 SSE 解析（BOM/CRLF/多 data 行/上限保护）
│  ├─ chat-client.js        OpenAI 兼容客户端：地址校验、请求体、状态码映射、流式读取、首字节/空闲/总时长超时
│  ├─ context.js            上下文构建：最后一条分隔线之后、最多 20 轮、24000 字符、多模态编码
│  ├─ placement.js          窗口几何：图标/聊天窗口定位、钳制、八方向缩放、面板↔窗口换算
│  ├─ themes.js             三套主题配色
│  ├─ markdown-exporter.js  Markdown 导出
│  ├─ records.js            记录工厂与默认服务商/模型/指令
│  └─ errors.js             错误码与中文提示
├─ src/main/                主进程模块
│  ├─ state.js              AppState：全部业务规则（对应 app_state.swift）
│  ├─ store.js              SQLite 存储、迁移、FTS5 检索、会话/消息/服务商/模型/指令 CRUD
│  ├─ secrets.js            DPAPI 密钥存储（codec 可注入）
│  ├─ prefs.js              preferences.json
│  ├─ attachments.js        图片附件落盘与 data URI
│  ├─ windows.js            WindowCoordinator：图标/聊天/设置窗口、托盘、热键、拖拽与缩放 IPC
│  └─ commands.js           `cmd` IPC 路由表（ui:* / settings:*）
├─ src/renderer/            渲染层（无框架，原生 DOM）
│  ├─ chat.*                聊天窗口：侧栏、顶栏、模型栏、欢迎页、消息流、输入区、弹窗、快捷键、缩放层
│  ├─ settings.*            设置中心：服务商 / 模型 / 指令 / 外观 / 通用
│  └─ icon.*                悬浮图标
├─ resources/               AppIcon.png、AppIcon.ico
├─ scripts/                 make-icon.js（生成 ico）、package-portable.js（免安装打包）
└─ test/                    node --test 单元测试
```

## 数据与隐私

所有数据位于 `%APPDATA%\CornerTalk\`（`app.getPath('userData')`）：

- `chat.sqlite`：会话、消息、服务商、模型、快捷指令；`messages_fts` 为 FTS5 trigram 全文索引
- `secrets.json`：仅保存 DPAPI 密文（Base64），不保存明文 Key
- `preferences.json`：主题、字号、快捷键、图标位置、窗口尺寸、已同意发送的地址（明文 HTTP 单独带 `|insecure` 标记）
- `attachments/`：图片附件，消息里只记录元数据（id、文件名、MIME、宽高）

聊天内容只在本机处理；只有点击发送时，才会把上下文 POST 到所选服务商的 `/chat/completions`（本机 Ollama / LM Studio 可免 Key、免询问）。
远程明文 HTTP 会让 API Key 与对话内容以明文在网络上传输，因此保存、测试、检测与发送前都必须由你显式确认。

## 打包体积

`npm run package` 只复制 Windows 11 需要的运行文件：

- 语言包只保留 `zh-CN.pak` 与 `en-US.pak`（Chromium 其余 53 个语言包约 47 MB）；
- 移除仅用于 WebGPU/D3D12 的 `dxcompiler.dll`（约 25 MB，2D 界面不需要）；
- 应用代码与 `markdown-it` 生产依赖合计约 4 MB。

裁剪后免安装目录约 **289 MB**（压缩包约 132 MB，体积主要来自 Electron 运行时 `CornerTalk.exe` 本身）。

## 测试覆盖（`npm test`，78 项）

- **SSE**：1–12 字节任意分块、BOM、CRLF、注释、多 data 行、usage/finish_reason、坏 JSON、非法 UTF-8、单行上限、DeepSeek 联网工具事件（`server_tool_event` / 最终 `server_tool_calls` / `annotations`）
- **ChatClient**：地址规范化与分原因校验（远程 HTTP 允许但标记 `insecure`；空格 / 账号密码 / 查询串 / 协议 / 无法解析各自报错）、请求体字段（`stream_options` 仅 DeepSeek、`thinking` 仅支持思考的模型、本机免 `Authorization`、多模态 parts）、状态码映射、流式事件、异常 EOF、首字节/空闲/总时长超时、取消、测试连接、可用模型列表（`/models` 地址、鉴权头、去重排序、错误映射）
- **ContextBuilder**：20 轮 / 24000 字符裁剪、失败/停止/中断不进入上下文、分隔线、`inputTooLong`
- **ChatStore**：迁移链（含 v3 联网列、v4 联网默认开启）、草稿、中断恢复、重试原地替换、FTS5 与 LIKE 回退、置顶排序、v1 旧库升级并回填索引、附件级联清理、服务商/模型/指令规则、联网开关与工具块/引用落库
- **AppState**：启动建档、发送落库与标题截断、思考开关、服务商同意、远程明文 HTTP 的保存/测试/检测/发送确认（未确认报 `insecureURL`，确认后记录带 `|insecure`）、缺 Key 提示与提示条动作、本机免 Key、Vision 校验、停止、失败重试、编辑重发、分隔线、剪贴板/服务文本、导出、偏好校验、设置校验、检测可用模型（输入框 Key 优先/已保存 Key 兜底/本机免 Key/缺 Key 与非法地址报错）、删除模型（历史迁移/默认继任/忙碌与最后一个模型保护）、默认模型与当前空白对话自动切到可用模型、草稿图片退出保留并在重启后恢复、模型不可用原因与一键启用服务商/模型、联网搜索（请求声明工具、累积工具块与引用、下一轮原样回传、V4 Pro 亦可声明、非 DeepSeek 服务商不可开启、400/422 自动去掉 tools 重发并记住该模型、已有会话升级后默认打开开关）
- **WindowPlacement**：图标定位/钳制、侧栏展开尺寸、八方向命中与缩放限幅、面板/窗口换算
- **应用菜单**（`src/shared/app-menu.js`）：托盘与悬浮图标右键菜单共用的条目、顺序与动作绑定
- **长时运行**：窗口全部收起时不构造全量快照只推图标状态、流式期间只推增量补丁不重发全量快照（补丁体积明显小于快照）、已同意发送的地址记录去重并封顶 64 条、SQL 语句缓存不随重复操作增长且关闭时清空
- **其他**：DPAPI 密钥存取与错误、Prefs、附件存储（假 `nativeImage`）、主题、Markdown 导出、错误文案、`.ico` 完整性

## 已验证与未验证

已在真实 Windows 环境通过 CDP 驱动应用验证：

- 悬浮图标、欢迎页、带 Markdown/代码块/表格/图片附件/深度思考/分隔线的会话、失败消息（重试按钮）、侧栏展开（窗口从 460 自适应到 640）、模型菜单、导出菜单
- 设置中心五个页面；打包后的 `CornerTalk.exe`（`app.isPackaged = true`）在裁剪掉多余语言包与 `dxcompiler.dll` 后可正常启动、渲染，登录启动开关可用
- 完整业务走查（本地模拟 OpenAI 服务）：无 Key 发送提示与「去配置」、新增自定义服务商、检测并添加模型、默认模型自动切换、编辑模型、删除模型（含删除有历史记录的模型并验证历史保留/回退）、解除引用后删除自定义服务商、草稿图片退出重启恢复
- 新构建冒烟（CDP）：模型菜单按模型显示不可用原因与修复按钮、「联网」开关可切换且状态回写、渲染层无异常
- 新构建冒烟（CDP）：「联网」开关默认开启、可来回切换且状态回写、渲染层无异常
- 远程明文 HTTP 端到端（CDP + 本地模拟 OpenAI 服务）：未勾选风险确认时「添加」按钮禁用 → 勾选后可添加服务商 → 检测到 `deepseek-v3, qwen-plus` → 添加模型 → 发送前弹同意（含明文风险提示）→ 取消则 0 条消息且草稿保留 → 同意后回答成功 → 同一服务商再次发送不再弹窗；`preferences.json` 记录 `custom-…|http://…:8765/v1|insecure`
- 全部单元测试通过（78 项）；走查过程中渲染层与控制台无错误
- 悬浮图标（**真实系统级鼠标输入**，非 CDP 注入；v5 构建）：锁定状态单击可来回切换；**解锁状态单击同样可切换**（旧版此处必现失效）；解锁状态拖动只移动图标、不切换聊天；右键弹出「打开 CornerTalk / 新建对话 / 设置… / 退出 CornerTalk」，逐项实测：打开后聊天窗口保持显示（不再闪一下就收起）、设置… 打开设置窗口、退出… 干净退出进程
- **长时间挂机稳定性**（v6 构建，本地模拟 OpenAI 服务 + Win32 窗口观察）：
  - 窗口收起后后台生成：聊天窗口收到的全量快照 **0 次 / 0 字节**（旧版每 40ms 一帧），只有图标收到 2 次共 168 字节
  - 窗口可见时生成：全量快照从 **144 帧 / 1.24 MB** 降到 **6 帧 / 38 KB**，其余走流式增量补丁（41 帧 / 32 KB）；补丁带序号，过期帧会被丢弃
  - 重新打开窗口后补发快照，消息与界面完整（末条 259 字符）
  - 发送确认弹窗打开期间点击桌面：窗口**不再自动收起**、弹窗保持在场（旧版会连同弹窗一起消失，导致发送流程永久挂起）
  - 拖动会话丢失结束事件后超过 20 秒再点击图标：正常切换聊天（旧版会被当成拖动收尾而「点不动」）
  - 图标右键菜单被 Esc 打断后 8 秒内自动恢复「不可聚焦」；打开聊天、点击图标时也会立即复位
  - 40 轮「发送 → 收起 → 打开」压力：进程总内存 537.6 MB → 566.6 MB（+5.4%，增速递减，无线性泄漏）

受自动化条件所限，以下交互仍需在真实桌面上手动确认：聊天窗口八方向拖拽缩放、点击外部收起与图钉固定、全局热键注册与冲突提示、托盘菜单点击、登录时启动与 `cornertalk://` 协议唤起、多显示器/高 DPI 混合缩放、中文输入法组合输入、真实服务商的流式对话。
