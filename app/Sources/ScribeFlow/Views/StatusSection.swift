import ScribeFlowCore
import SwiftUI

struct StatusSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.progress.phase {
        case .idle:
            EmptyView()
        case .running, .cancelling:
            RunningView(progress: model.progress)
        case let .succeeded(result):
            SuccessBanner(result: result)
        case let .failed(failure):
            FailureView(failure: failure)
        }
    }
}

struct RunningView: View {
    @Environment(AppModel.self) private var model
    let progress: ConversionProgress

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(progress.message).font(.headline)
                    Spacer()
                    if let fraction = progress.fraction {
                        Text("\(Int((fraction * 100).rounded()))%")
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                if let fraction = progress.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }

                HStack(spacing: 14) {
                    if progress.pageCount > 0 && progress.segmentCount > 0 {
                        Text("已完成 \(progress.completedPages)/\(progress.pageCount) 页（\(progress.finishedSegments)/\(progress.segmentCount) 段）")
                    } else if progress.aiTotal > 0 {
                        Text("AI 清洗 \(progress.aiDone)/\(progress.aiTotal) 组")
                    }
                    if let started = model.currentStepStartedAt {
                        TimelineView(.periodic(from: started, by: 1)) { context in
                            let elapsed = max(0, Int(context.date.timeIntervalSince(started)))
                            if elapsed >= 2 {
                                Label("当前步骤 \(formatElapsed(elapsed))", systemImage: "timer")
                                    .monospacedDigit()
                            }
                        }
                    }
                    if let speed = progress.pagesPerMinute {
                        Text(String(format: "约 %.1f 页/分", speed))
                    }
                    if let eta = progress.etaText {
                        Label("预计剩余 \(eta)", systemImage: "clock")
                    }
                    if let rss = progress.rssMB, rss > 0 {
                        Label(String(format: "OCR 内存 %.1f GB", Double(rss) / 1024.0), systemImage: "memorychip")
                    }
                    if progress.resumed {
                        Label("续跑", systemImage: "arrow.clockwise").foregroundStyle(.blue)
                    }
                    Spacer()
                    Button("查看日志") { model.showLogSheet = true }
                        .buttonStyle(.link)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(6)
        } label: {
            Label("正在处理", systemImage: "gearshape.2")
        }
    }

    private func formatElapsed(_ seconds: Int) -> String {
        let mins = seconds / 60
        let secs = seconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

private struct SuccessBanner: View {
    @Environment(AppModel.self) private var model
    let result: Completed

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Label("已生成 \(result.markdownFiles) 个 Markdown 文件（\(result.chapters) 个章节）", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.headline)
                ForEach(result.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                HStack {
                    Button("进入章节工作台预览与微调") {
                        model.openWorkbench(for: URL(fileURLWithPath: result.output, isDirectory: true))
                    }
                    .buttonStyle(.borderedProminent)
                    Button("打开文件夹") { model.open(path: result.output) }
                    Button("打开完整文档") { model.open(path: result.document) }
                    Button("查看日志") { model.open(path: result.log) }
                }
            }
            .padding(6)
        } label: {
            Label("完成", systemImage: "flag.checkered")
        }
    }
}

struct FailureView: View {
    @Environment(AppModel.self) private var model
    let failure: Failure

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Label(failure.message, systemImage: failure.errorCode == .cancelled ? "stop.circle" : "xmark.octagon.fill")
                    .foregroundStyle(failure.errorCode == .cancelled ? Color.secondary : Color.red)
                    .textSelection(.enabled)
                if let hint {
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    recoveryButtons
                    Spacer()
                    if let log = failure.log {
                        Button("查看完整日志") { model.open(path: log) }
                    } else {
                        Button("查看运行日志") { model.showLogSheet = true }
                    }
                }
            }
            .padding(6)
        } label: {
            Label(failure.errorCode == .cancelled ? "已停止" : "转换失败", systemImage: "exclamationmark.bubble")
        }
    }

    private var hint: String? {
        switch failure.errorCode {
        case .ocrServer:
            return "OCR 服务通常因内存不足退出。可切换到“省心后台”档位或关闭公式识别后继续，已完成页面不会重做。"
        case .ocrTimeout:
            return "单段处理时间过长。可切换到“省心后台”档位后继续转换，已完成页面会自动保留。"
        case .ocrUnavailable:
            return "应用内置的 MinerU 无法启动，请重新安装 ScribeFlow。"
        default:
            return failure.resumable ? "已完成的页面已保存，继续转换会自动跳过（即使切换性能档位也不丢进度）。" : nil
        }
    }

    @ViewBuilder
    private var recoveryButtons: some View {
        switch failure.errorCode {
        case .outputExists:
            Button("替换已有结果") { model.retry { $0.overwrite = true } }
                .buttonStyle(.borderedProminent)
        case .workspaceConflict:
            Button("放弃旧进度，重新开始") { model.retry { $0.fresh = true } }
                .buttonStyle(.borderedProminent)
        default:
            if failure.resumable {
                Button("继续转换") { model.retry() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
