# 变更记录

## 0.3.0（厚书防卡顿、章节工作台、纯离线精简桌面端与质量稳定性升级）

**正确性与数据安全修复**
- 修复中断后切换性能档位续跑时因复用旧分段文件导致静默丢页的缺陷：打开续跑工作区时自动清理未完成段残留文件，分段 PDF 写入改为默认原子覆写。
- 修复按低一级标题（如 H2）切章时，书中途出现高一级标题（如 H1「第二编」）被错挂到上一章末尾的问题：无正文分隔标题并入下一章开头，带编前导言正文时独立成章。
- 修复 MinerU HTTP 轮询遇到 `cancelled` / `error` 等非 `failed` 终态时未及时报错的问题；为 `JsonLinesSink` 加线程锁防止并发事件交错。
- 桌面端移除不可见的旧版 `chapterLevel` 偏好读取；前置探测新增断点 OCR 参数差异比对与一键“沿用上次参数继续”，明确展示试转页码范围并修复 `workspaceConflict` 主按钮状态；`BackendQuery` 支持任务取消与 30 秒超时自动终止子进程。

**离线清洗质量、渲染与章节工作台**
- 新增确定性「书籍编号标题层级归一化」规则（`NormalizeHeadingLevels`，支持编/篇/章/节/一、/1.1 等模式，不破坏已有清晰层级的文档，CLI `--no-heading-normalize` 与工作台可一键开关）。
- 新增 `DemoteHeading` 块级操作：章节工作台「标题层级校对」支持将误标标题降格为普通正文（`0`）或删除误标块（`-1`），严格不改写正文、完整记入审计，并可在列表中随时还原。
- 清洗规则增强：`DropPageNumbers` 结合页眉/页脚边缘坐标识别纯数字与罗马页码；新增 `DropRepeatedMarginals` 兜底跨 ≥3 页重复的漏网页眉/页脚；`MergeCrossPageSentences` 支持跨 3 页以上链式合并及数字/英文/书名号边界；收紧广告规则降低教材术语误删风险。
- 渲染与输出增强：代码块动态围栏、图片路径特殊字符转义，并自动生成带相对链接与页码跨度的 `TOC.md` 章节目录索引。
- 章节工作台冷启动改为单次 `--use-saved` 预览请求、新增应用成功提示条与单章直开按钮，精确比对 `workbenchDirty` 状态。

**厚书性能、防休眠与原生 macOS 体验**
- 转换期间自动启用 `ProcessInfo.beginActivity` 防止 macOS 自动休眠，并在后台完成或出错时通过 Dock 提醒。
- 新增当前步骤/分段实时已耗时计时器与首次运行模型下载状态检测；原生 `NSTextView` 日志弹窗升级为真正的增量追加，不再打断文字选择与 `⌘F` 搜索。
- 支持一次拖入或选择多本 PDF 进行顺序批量转换队列，并在 `Info.plist` 注册 PDF 文档类型支持 Finder「打开方式 → ScribeFlow」和拖到 Dock 图标打开。

**厚书性能与资源治理**
- 新增性能档位（`quiet` 省心后台 / `balanced` 均衡 / `turbo` 全速），按本机内存与核心数自动配置分段大小、`MINERU_PROCESSING_WINDOW_SIZE`、`MINERU_VIRTUAL_VRAM_SIZE`、CPU 线程上限与进程 `nice` 降级，默认 `quiet` 保护 16 GB Mac 桌面流畅度。
- MinerU 共享服务默认改为进程内 `httpx` 直连 `/tasks` 异步接口：仅回传 `content_list` 与图片，消除每段启动 `mineru.cli.client` 子进程和可视化调试框 `ProcessPoolExecutor` 开销；自动将服务端临时任务保留时间从 24 小时降至 30 秒，并忽略系统代理避免影响本机回环通信。
- 新增段边界进程组 RSS 内存巡检：长书运行期间若 MinerU 内存超阈值，在下一段开始前优雅重启服务释放内存。
- 单会话复用 `PdfSession` 切分分段 PDF，不再每段重解析整本原文件；支持 `--page-range` 试转指定页码范围、默认 `method=auto` 及 `--no-formula` / `--no-table` 降负开关；默认不再冗余保存原始 OCR 产物目录（不影响重新生成）。
- 工作区升级至 Schema v2，按已完成页区间保存断点：中途切换性能档位（改变每段页数）不再报工作区冲突，已完成页面 100% 保留。
- AI 清洗改为有界并发执行（默认 4 路并发）并实时上报 `ai_progress` 进度事件；转换事件附带单段耗时、OCR 内存与预计剩余时间（ETA）。

**交互式章节工作台与纯离线桌面端**
- 后端新增只读查询命令 `inspect`（PDF/目录/断点前置探测）、`preview`（100ms 内实时预览章节切分、标题清单与清洗审计）与 `test-ai`（供 CLI 使用）；`reprocess` 支持 `--overrides-json` 承载工作台单条标题层级微调（归入 `Origin.USER` 审计，严格不改写正文）。
- 桌面端拆分独立 `LogStore` 并使用原生 AppKit `NSTextView` 弹窗展示日志，彻底解耦日志流与主界面渲染；文件选择面板全部改为异步非阻塞。
- 桌面端重构为“最近书籍侧边栏 + 转换页（前置状态感知条 + 性能档位/语言/试转范围）+ 交互式章节工作台（带数量徽标的层级切换、章节目录预览与单条标题校对）”。
- 移除 macOS 桌面端内置的 API Key、钥匙串与在线 AI 服务配置，桌面应用回归纯粹的离线零配置转换与章节切分工具。

**稳定性与日志优化（先前已合入）**
- 退出应用时先停止正在运行的转换并等待后端退出，不再把后端和 MinerU 留在后台占用内存；进度会保存，下次可续跑。
- 应用被强制结束或崩溃时，后端发现界面已退出会自行取消并清理 MinerU 进程。
- 界面已退出时，后端写进度事件不再因管道断开而报错，保证清理流程完整执行。
- MinerU 进度条的每次重绘不再各记一行日志：每个进度条只保留开始、完成和每 10 秒一次的中间进度，日志文件和界面刷新量大幅减少。

## 0.2.0

整体重构。与 0.1.x 不兼容：包名、命令、环境变量、输出目录结构、应用 Bundle ID 都已变化。

**后端**
- 包名 `pdf_to_md` → `scribeflow`；`pdf2md` 和 `gui_backend` 合并为 `scribeflow convert` / `scribeflow reprocess`。
- 新增 `reprocess`：复用已有 OCR 结果重新清洗和生成 Markdown。
- 整本书只启动一个 MinerU 服务并复用模型；服务崩溃时自动重启并重试该分段；正常结束时按 MinerU 的方式关闭服务，取消时连同 MinerU 进程一起结束。
- 续跑改为自动：同一输出位置的未完成任务再次转换即继续；`--fresh` 重新开始。
- 清洗统一为块级操作 + 校验 + 审计；审计中记录被拒绝的操作。
- 新规则：合并被分页截断的中文句子（可关闭）；英文续行可连续合并多行。
- 修复：公式被重复包裹 `$$`；图表、代码块、参考文献列表、图片/表格脚注丢失；空白页导致整次转换失败（现在只给出警告）。
- `--overwrite` 只会替换 ScribeFlow 生成的目录。
- AI 响应按内容缓存，失败后续跑或重新生成不重复请求。
- 环境变量改为 `SCRIBEFLOW_AI_MODEL` / `SCRIBEFLOW_AI_API_KEY` / `SCRIBEFLOW_AI_BASE_URL`（仍兼容 `OPENAI_*`）；不再读取 `.env`。
- MinerU 移到可选依赖 `scribeflow[ocr]`。

**桌面应用**
- 改为 SwiftPM 包，核心逻辑独立成 `ScribeFlowCore` 并有单元测试。
- 新增设置窗口、按错误类型给出恢复操作、一键重新生成、完成后的空白页警告。
- 输出位置默认为 PDF 所在文件夹。
- Bundle ID 改为 `io.github.scribeflow.app`，可执行文件改为 `ScribeFlow`；API 密钥需要在设置中重新填写一次。

**工程**
- pytest（含伪造 MinerU 的端到端测试）、ruff、mypy --strict、GitHub Actions（Python + macOS）；Swift 测试使用 swift-testing，无需完整 Xcode。
- 打包脚本按 `uv.lock` 安装运行时依赖，不再复制开发用 `.venv`；版本号只来自 `pyproject.toml`。
- 文档精简为 README、INSTALL、docs/architecture.md 和本文件。

## 0.1.x

初始版本：MinerU 分段 OCR、确定性清洗、可选 AI 清洗、SwiftUI 桌面应用。
