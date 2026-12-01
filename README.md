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
| **章节预览工作台** | 转换完成后在应用内直接看到各层级标题数量、章节目录预览（含页码跨度、字数与摘要），并可单条校对误标层级的标题，秒级应用重新生成，不再靠猜 |
| **零门槛 AI 清洗** | 内置 DeepSeek / OpenAI / 智谱 GLM / 硅基流动 / 通义千问 / 本地 Ollama 预设，密钥自动存钥匙串并支持一键“测试连接”；分块并发清洗带进度与内容哈希缓存 |
| **严格保真输出** | 输出完整文档、章节文件、图片及 `manifest.json` / `audit.json` / `blocks.jsonl` / 日志；任何规则、AI 或手动标题微调都不会改写正文 |

## 使用桌面应用

1. **拖入 PDF**：窗口自动探测总页数、扫描/文字类型及已有进度（若已有未完成进度可直接“继续转换”，若已有结果可直接“调整章节”，不再先报错再补救）。
2. **选择档位并开始**：默认“省心后台”档位兼顾电脑流畅；可按需切换识别语言、关闭纯文科书的公式识别，或先“试转前 10 页”。转换期间实时展示页数进度、速度、预计剩余时间（ETA）与内存占用。
3. **在章节工作台所见即所得微调**：完成后自动进入章节工作台——点击各层级标题徽标实时预览章节切分效果，也可在“标题层级校对”中微调个别错标标题或一键运行 AI 清洗，满意后点击“应用预览并更新 Markdown”。

最近处理过的厚书会保留在左侧栏，随时一键继续转换或重新打开章节工作台。详细安装与打包见 [INSTALL.md](INSTALL.md)。

## 命令行

```bash
uv sync --extra ocr                                    # 安装 ScribeFlow 与 MinerU
uv run scribeflow convert 书.pdf -o 书-Markdown         # 默认省心后台档位（quiet）
uv run scribeflow convert 书.pdf -o 书-Markdown --page-range 1-10 --no-formula
uv run scribeflow inspect 书.pdf -o 书-Markdown         # 查看页数、类型与续跑状态（JSON）
uv run scribeflow preview 书-Markdown --chapter-level 2 # 预览章节切分与标题清单（JSON）
uv run scribeflow reprocess 书-Markdown --chapter-level 2
uv run scribeflow test-ai --ai-model deepseek-chat --ai-base-url https://api.deepseek.com/v1
```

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
| `--overrides-json FILE` | 从 JSON 文件加载用户手动标题层级微调（`block_id -> 1..6`） |
| `--ai --ai-model M [--ai-base-url URL] [--ai-concurrency N]` | 启用并发 AI 清洗；密钥来自 `SCRIBEFLOW_AI_API_KEY` 或 `OPENAI_API_KEY` |
| `--keep-ocr-output` | 在输出目录中额外保留 MinerU 原始结果（默认不保留以省磁盘） |
| `--legacy-client` / `--no-shared-server` | 回退到 `mineru` CLI 子进程或每段独立服务模式 |
| `--events jsonl` | 向 stdout 输出 JSON Lines 进度事件（桌面应用使用） |

`MINERU_TASK_RESULT_TIMEOUT_SECONDS`、`MINERU_PROCESSING_WINDOW_SIZE`、`MINERU_VIRTUAL_VRAM_SIZE` 等 MinerU 环境变量仍可手动覆盖。

## 输出结构

```text
书-Markdown/
├── document.md            完整文档
├── chapters/              001-第一章-总则.md …
├── assets/                图片（按 OCR 分段分目录）
└── .scribeflow/
    ├── manifest.json      输入、参数、章节、统计、警告
    ├── audit.json         每一项删除/合并/层级调整（含规则/AI/人工来源）及被拒绝记录
    ├── blocks.jsonl       OCR 得到的全部内容块（工作台预览与重新生成的依据）
    └── logs/              每次转换、重新生成的日志
```

转换过程中，进度保存在输出位置旁边的 `.<输出名>.scribeflow-work/`，成功发布后自动删除。

## 保真与隐私

- 正文只来自 OCR 内容块；规则、AI 和工作台手动标题微调都没有“替换文本”的能力。
- AI 默认关闭。开启后，内容块会发送到你配置的服务（或本地 Ollama），请只处理你有权发送的内容。
- API 密钥在应用中自动加密保存于 macOS 钥匙串，在命令行中只从环境变量读取；不会写入日志、事件或 manifest。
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
