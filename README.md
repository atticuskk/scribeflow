# ScribeFlow

把**扫描版 PDF** 转成**按章节拆分的 Markdown**。OCR 在本机用 [MinerU](https://github.com/opendatalab/MinerU) 完成，随后的清洗只做“删除 / 合并 / 调整标题层级”三类块级操作，**不改写正文**，每一处改动都有审计记录。

- macOS 桌面应用（Apple Silicon）：拖入 PDF → 后台平稳转换 → 在章节工作台所见即所得切分章节
- 命令行：`scribeflow convert` / `reprocess` / `inspect` / `preview` / `test-ai`
- 专为数百页厚书优化：性能档位后台限流、HTTP 直连 MinerU 省内存、按页灵活续跑、试转前 10 页

## 核心特性

| | |
|---|---|
| **厚书资源治理** | 内置「省心后台 / 均衡 / 全速」档位，自动限制线程与显存预算、降低进程优先级（`nice`）、每段后巡检 RSS 并在段边界平滑重启服务，16 GB Mac 边转边办公也不卡顿 |
| **HTTP 直连 MinerU** | 整本书复用单个 `mineru-api`，通过进程内 HTTP 直连 `/tasks` 仅取回 `content_list` 与图片，跳过每段子进程冷启与调试框渲染，并自动清理服务端临时产物 |
| **按页灵活续跑** | 每段完成即持久化；中途停止或切换性能档位（改变每段页数）都不会丢失已完成页面；支持指定页码范围（如先试转 `1-10` 页） |
| **章节预览工作台** | 转换完成后在应用内直接看到各层级标题数量、章节目录预览（含页码跨度、字数、摘要与一键打开单章），支持按书籍编号智能推断标题层级，并可单条调整层级、降格为正文或删除误标标题，秒级应用重新生成 |
| **厚书长任务护航** | 转换期间自动防止 macOS 系统休眠并在后台完成时通过 Dock 提醒；支持一次拖入多本 PDF 顺序批量转换及 Finder 右键「打开方式 → ScribeFlow」 |
| **完全离线零配置** | macOS 桌面端彻底移除在线 API Key 与钥匙串依赖，零配置即可本地完成 OCR、确定性规则清洗与交互式章节微调（命令行仍可选 `--ai`） |
| **严格保真输出** | 输出完整文档、`TOC.md` 章节目录索引、章节文件、图片及 `manifest.json` / `audit.json` / `blocks.jsonl` / 日志；任何规则、AI 或人工标题微调都不会改写正文 |

## 使用桌面应用

1. **拖入 PDF（支持多选排队）**：窗口自动探测总页数、扫描/文字类型及已有进度（若已有未完成进度且 OCR 参数不一致也会前置提示；若已有结果可直接“调整章节”）；也可从 Finder 右键「打开方式 → ScribeFlow」直接载入。
2. **选择档位并开始**：默认“省心后台”档位兼顾电脑流畅；可按需切换识别语言、关闭纯文科书的公式识别，或先“试转前 10 页”。转换期间自动防休眠，实时展示页数进度、当前段耗时、速度、预计剩余时间（ETA）与内存占用。
3. **在章节工作台所见即所得微调**：完成后自动进入章节工作台——点击各层级标题徽标实时预览章节切分效果，可开关“智能推断标题层级”，或在“标题层级校对”中单条调整层级、降格为正文或删除误标标题，满意后点击“应用预览并更新 Markdown”。

最近处理过的厚书会保留在左侧栏，随时一键继续转换或重新打开章节工作台。详细安装与打包见 [INSTALL.md](INSTALL.md)。

## 命令行

```bash
uv sync --extra ocr                                                # 安装 ScribeFlow 与 MinerU
uv run --extra ocr scribeflow convert 书.pdf -o 书-Markdown         # 默认省心后台档位（quiet）
uv run --extra ocr scribeflow convert 书.pdf -o 书-Markdown --page-range 1-10 --no-formula
uv run --no-sync scribeflow inspect 书.pdf -o 书-Markdown           # 查看页数、类型与续跑状态（JSON）
uv run --no-sync scribeflow preview 书-Markdown --use-saved         # 按已保存配置预览章节切分（JSON）
uv run --no-sync scribeflow reprocess 书-Markdown --chapter-level 2
uv run --no-sync scribeflow test-ai --ai-model deepseek-chat --ai-base-url https://api.deepseek.com/v1
```

> 提示：使用 `uv run` 运行 OCR 时请加上 `--extra ocr` 或 `--no-sync`（或直接运行 `.venv/bin/scribeflow`），避免普通 `uv run` 在默认同步时移除 `ocr` 扩展依赖。

常用参数：

| 参数 | 作用 |
|---|---|
| `--profile quiet\|balanced\|turbo` | 资源治理档位，默认 `quiet`（省心后台） |
| `--segment-pages N` | 显式覆盖每段页数（默认随档位自动选择：8 / 12 / 16） |
| `--page-range 1-10` | 仅转换指定 1-based 页码范围 |
| `--method auto\|ocr\|txt` | 解析方式，默认 `auto`（文字页快速提取，扫描页走 OCR） |
| `--no-formula` / `--no-table` | 关闭公式或表格模型（纯文科/法学厚书显著省内存提速） |
| `--rss-recycle-mb N` | MinerU 服务段边界内存重启阈值（MB），0 关闭 |
| `--overwrite` / `--fresh` | 替换 ScribeFlow 生成的旧目录 / 放弃未完成进度重新开始 |
| `--chapter-level 1-6` | 在第几级标题处切分章节，默认自动 |
| `--no-heading-normalize` | 关闭按书籍编号结构（编/章/节/一、）自动归一化标题层级 |
| `--overrides-json FILE` | 从 JSON 文件加载用户手动标题微调（`block_id -> 1..6` 调级、`0` 降格为正文、`-1` 删除） |
| `--ai --ai-model M [--ai-base-url URL] [--ai-concurrency N]` | 启用并发 AI 清洗；密钥来自 `SCRIBEFLOW_AI_API_KEY` 或 `OPENAI_API_KEY` |
| `--keep-ocr-output` | 在输出目录中额外保留 MinerU 原始结果（默认不保留以省磁盘） |
| `--legacy-client` / `--no-shared-server` | 回退到 `mineru` CLI 子进程或每段独立服务模式 |
| `--events jsonl` | 向 stdout 输出 JSON Lines 进度事件（桌面应用使用） |

`MINERU_TASK_RESULT_TIMEOUT_SECONDS`、`MINERU_PROCESSING_WINDOW_SIZE`、`MINERU_VIRTUAL_VRAM_SIZE` 等 MinerU 环境变量仍可手动覆盖。

## 输出结构

```text
书-Markdown/
├── document.md            完整文档
├── TOC.md                 章节目录索引（带相对链接与页码跨度）
├── chapters/              001-第一章-总则.md …
├── assets/                图片（按 OCR 分段分目录）
└── .scribeflow/
    ├── manifest.json      输入、参数、章节、统计、警告
    ├── audit.json         每一项删除/降格/合并/层级调整（含规则/AI/人工来源）及被拒绝记录
    ├── blocks.jsonl       OCR 得到的全部内容块（工作台预览与重新生成的依据）
    └── logs/              每次转换、重新生成的日志
```

转换过程中，进度保存在输出位置旁边的 `.<输出名>.scribeflow-work/`，成功发布后自动删除。

## 保真与隐私

- 正文只来自 OCR 内容块；规则、AI 和工作台手动标题微调都没有“替换文本”的能力。
- macOS 桌面端全程离线运行，不收集也不接入任何在线 API 密钥。
- 命令行可选 `--ai` 默认关闭；启用后密钥仅从环境变量读取，不会写入日志、事件或 manifest。
- 本工具不授予你处理任何第三方 PDF 的权利。基于 MinerU 对外提供服务时，请遵守 MinerU 许可证的标注要求。

## 开发

架构、事件协议和测试方式见 [docs/architecture.md](docs/architecture.md)，变更记录见 [CHANGELOG.md](CHANGELOG.md)。

```bash
uv sync                    # 开发环境（不含 MinerU）
uv run pytest              # 含模拟 mineru-api HTTP 服务与 CLI 端到端测试
uv run ruff check . && uv run mypy
cd app && swift test       # macOS 应用核心逻辑测试
```

## 许可

MIT，见 [LICENSE](LICENSE)。依赖许可见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
