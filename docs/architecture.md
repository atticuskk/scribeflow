# 架构

## 总览

```mermaid
flowchart LR
    GUI["SwiftUI 桌面端<br/>转换页 + 批量队列 + 章节工作台"] -- "convert / reprocess --events jsonl" --> CLI[scribeflow CLI]
    GUI -- "inspect / preview (JSON)" --> CLI
    CLI --> C[converter / preview]
    C --> W["workspace<br/>按页区间灵活断点"]
    C --> O["ocr.MinerUEngine<br/>PerformanceProfile 资源治理"]
    O -- "常驻 mineru-api + HTTP 直连 /tasks" --> M[(MinerU)]
    O --> B[Block 序列]
    B --> R[cleaning 规则]
    R --> A["AiPlanner（可选，有界并发）"]
    A --> U["UserHeadingOverrides（可选）"]
    U --> S[structure 章节]
    S --> MD[render Markdown]
    MD --> P[原子发布]
```

设计上贯穿全部代码的两条保真约束保持不变：

1. **Block 是唯一的文档表示。** OCR 引擎产出 Block，之后的清洗、预览、结构分析、渲染只消费 Block。换 OCR 引擎只需实现 `OcrEngine` 协议。
2. **正文不可改写。** 确定性规则、AI 规划器与用户在工作台的标题微调都只能提议 `Drop` / `DemoteHeading` / `Merge` / `SetLevel` 四类块级操作，由 `apply_operations` 统一校验、执行并写入 `audit.json`（标记 `rule` / `ai` / `user` 来源）。

## Python 模块

| 模块 | 职责 |
|---|---|
| `domain.py` | `Block`、`Kind` |
| `ocr/profile.py` | `PerformanceMode`（`quiet` / `balanced` / `turbo`），按本机内存与 CPU 核心数生成分段页数、显存预算、线程上限、`nice` 降级与段边界内存回收阈值 |
| `ocr/engine.py` | `OcrEngine` 协议、`OcrSettings`（含公式/表格开关、直连模式、性能档位）、`SegmentJob` |
| `ocr/mineru.py` | MinerU 适配器：常驻 `mineru-api` 生命周期、默认进程内 `httpx` 直连 `/tasks` 异步接口、段边界 RSS 巡检平滑重启、崩溃自动重试、CLI 回退模式 |
| `ocr/mineru_format.py` | MinerU `content_list` → Block，复制图片 |
| `ocr/process.py` | 子进程在独立进程组中运行，支持 `os.setpriority` 降优先级、进程组 RSS 统计、取消整组终止与 tqdm 重绘过滤 |
| `pdf.py` | 单会话复用的 `PdfSession`、快速文字层抽样探测 `probe`、页码范围解析 `parse_page_range` |
| `cleaning/operations.py` | 块级操作类型（`Drop` / `DemoteHeading` / `Merge` / `SetLevel`，含 `Origin.RULE` / `AI` / `USER`）、统一校验执行与审计 |
| `cleaning/rules.py` | 确定性规则（页眉页脚页码、跨页重复页眉/页脚、广告、英文续行、链式跨页中文断句、书籍编号标题层级归一化） |
| `cleaning/ai.py` | 并发 `AiPlanner`（`ThreadPoolExecutor` + 线程安全 `JsonCache` + 分块进度回调）与连通性测试 `test_connection` |
| `structure.py` / `render.py` | 章节切分（含中途高一级标题归属处理）、Markdown 渲染（动态围栏、链接转义）与 `TOC.md` 目录索引 |
| `workspace.py` | Schema v2 灵活断点工作区：按已完成页区间保存，切换性能档位或扩大页码范围时保留已完成页并仅重切剩余页 |
| `converter.py` | `convert`、`reprocess` 与共用清洗管线 `run_cleaning_pipeline`、原子发布 |
| `preview.py` | 只读无副作用前置探测 `inspect_target` 与实时章节切分预览 `preview_output` |
| `events.py` | 进度事件（含段耗时/RSS/ETA 与 `ai_progress`）及 JSON Lines 输出 |
| `cli.py` | `convert` / `reprocess` / `inspect` / `preview` / `test-ai` 入口、SIGTERM 取消与父进程守护 |

### MinerU 集成与厚书防卡顿机制

1. **进程内 HTTP 直连**：启动常驻 `mineru-api`（`MINERU_API_SHUTDOWN_ON_STDIN_EOF=1`、`MINERU_API_TASK_RETENTION_SECONDS=30`、`MINERU_API_TASK_CLEANUP_INTERVAL_SECONDS=15`、`MINERU_API_MAX_CONCURRENT_REQUESTS=1`、`MINERU_API_ENABLE_FASTAPI_DOCS=0`），通过 `httpx.Client(trust_env=False)` 直接调用 `POST /tasks` → `GET /tasks/{id}` → `GET /tasks/{id}/result`。默认仅请求 `content_list` 和 `images/`，不再每段启动 `mineru.cli.client` 子进程，也避免了其默认开启的调试框可视化 `ProcessPoolExecutor`。
2. **资源节流与段边界内存回收**：默认 `quiet`（省心后台）档位对 `mineru-api` 进程组执行 `nice +10` 降级，并设置 `OMP/OPENBLAS/MKL/VECLIB` 线程上限、`MINERU_PROCESSING_WINDOW_SIZE` 和 `MINERU_VIRTUAL_VRAM_SIZE`。每完成一段后通过 `group_rss_bytes` 检查服务进程组 RSS；若超过档位阈值，在下一段开始前优雅重启服务释放内存。
3. **PDF 会话复用与按页断点**：整次任务复用单个 `PdfSession` 切片，避免每段重新解析整本数百 MB PDF。断点按已完成页区间保存，中途切换性能档位（改变每段页数）不会作废旧进度。
4. **回退与清理**：传入 `--no-shared-server` 或 `--legacy-client` 可回退到旧 CLI 子进程模式；崩溃重启、取消清理与父进程退出守护保持不变。

## 事件与查询协议

流式任务（`convert` / `reprocess --events jsonl`）每行输出一个 JSON 对象：

| event | 字段 |
|---|---|
| `stage` | `stage`（prepare / ocr / clean / ai / render / publish）、`message` |
| `started` | `input`、`output`、`page_count`、`segment_count`、`resumed`、`version` |
| `segment` | `index`、`count`、`start_page`、`end_page`、`state`（running / done / skipped），完成时附带可选 `seconds`、`rss_mb`、`eta_seconds` |
| `ai_progress` | `done`、`total` |
| `diagnostics` | `section`（ocr / ai）、`values`（字符串字典） |
| `completed` | `output`、`document`、`markdown_files`、`chapters`、`log`、`warnings` |
| `failed` | `code`、`message`、`resumable`、`log` |

短耗时查询命令直接向 stdout 输出单个 JSON 对象：
- `scribeflow inspect <pdf> [-o <dir>]`：返回页数、文件大小、文字层判定及输出/断点状态。
- `scribeflow preview <output_dir> [--chapter-level N] [--overrides-json path] [--use-cached-ai]`：返回各层级标题计数、章节目录预览、标题清单与清洗审计摘要。
- `scribeflow test-ai --ai-model M [--ai-base-url URL]`：测试配置连通性并返回延迟、JSON 模式支持及中文错误诊断。

协议样例位于 [`app/Tests/ScribeFlowCoreTests/Resources/events.jsonl`](../app/Tests/ScribeFlowCoreTests/Resources/events.jsonl)，由 Python（`tests/test_events.py`）和 Swift（`BackendEventTests`）共同校验。

## macOS 应用

`app/` 为 SwiftPM 包：

- `ScribeFlowCore`（仅依赖 Foundation）：事件解码、`BackendModels`（性能档位、探测/预览模型）、`BackendCommand`、`BackendProcess`（流式任务）、`BackendQuery`（后台线程 JSON 短查询）、`ConversionProgress`（含速度/ETA/内存状态机）。
- `ScribeFlow`（SwiftUI + AppKit，完全离线、无 API Key 或钥匙串依赖）：
  - `LogStore` 从 `AppModel` 彻底分离，日志区在独立弹窗中使用原生 AppKit `NSTextView`（`NativeLogView`）增量展示，平时零渲染开销。
  - `ContentView` 采用双栏结构：左侧 `RecentStore` 管理最近书籍，主区在“转换 PDF（含前置状态感知条与性能档位）”与“章节工作台（`ChapterWorkbenchView`）”间无缝切换。
  - 所有文件选择面板均采用非阻塞异步 `NSOpenPanel.begin`。

## 测试

- `tests/test_cli.py`：以子进程运行真实 CLI，用支持 `/tasks` 异步 HTTP 接口的伪造 `mineru-api` 与 `mineru` 覆盖 HTTP 直连、资源治理环境变量与 `nice`、RSS 段边界平滑重启、崩溃重试、断点续跑、`inspect`/`preview`/`test-ai`、SIGTERM 与 GUI 强杀清理。
- `tests/test_preview_and_profile.py`：覆盖 16 GB 性能档位适配、页码范围、切换分段大小的灵活续跑、预览与人工标题覆盖、并发 AI 清洗与连通性测试。
- `tests/test_converter.py`：包含 6 页样例书黄金快照校验。
- `app/Tests/ScribeFlowCoreTests`：覆盖共享事件样例、新命令构造、进度/ETA/AI 状态机、`InspectResult` / `PreviewResult` 解码与进程生命周期。
