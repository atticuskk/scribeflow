import Foundation

/// 由后端事件驱动的转换状态。纯值类型，便于测试。
public struct ConversionProgress: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case running
        case cancelling
        case succeeded(Completed)
        case failed(Failure)
    }

    public var phase: Phase = .idle
    public var stage: PipelineStage?
    public var message = ""
    public var pageCount = 0
    public var segmentCount = 0
    public var finishedSegments = 0
    public var completedPages = 0
    public var resumed = false
    public var rssMB: Int?
    public var etaSeconds: Double?
    public var aiDone = 0
    public var aiTotal = 0
    public var diagnostics: [String: [String: String]] = [:]

    private var measuredPages = 0
    private var measuredSeconds = 0.0

    public init() {}

    public var isActive: Bool {
        phase == .running || phase == .cancelling
    }

    /// 平均识别速度（页/分钟），仅按本次实际执行完的分段计算。
    public var pagesPerMinute: Double? {
        guard measuredPages > 0, measuredSeconds > 0.2 else { return nil }
        return Double(measuredPages) / (measuredSeconds / 60.0)
    }

    /// 人类可读的剩余时间提示。
    public var etaText: String? {
        guard let eta = etaSeconds, eta >= 1 else { return nil }
        let totalMinutes = Int((eta / 60.0).rounded())
        if eta < 60 {
            return "约 \(Int(eta.rounded())) 秒"
        }
        if totalMinutes < 60 {
            return "约 \(totalMinutes) 分钟"
        }
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        return mins > 0 ? "约 \(hours) 小时 \(mins) 分钟" : "约 \(hours) 小时"
    }

    /// 进度百分比。reprocess（segmentCount == 0）且在 AI 阶段时直接按 AI 分组进度计算。
    public var fraction: Double? {
        if stage == .ai, aiTotal > 0 {
            if segmentCount == 0 {
                return Double(aiDone) / Double(aiTotal)
            }
            return 0.92 + 0.06 * (Double(aiDone) / Double(aiTotal))
        }
        guard segmentCount > 0 else { return nil }
        let ocr = Double(finishedSegments) / Double(segmentCount)
        switch stage {
        case .clean?: return 0.92
        case .ai?: return 0.94
        case .render?: return 0.97
        case .publish?: return 0.99
        default: return min(ocr * 0.90, 0.90)
        }
    }

    public mutating func begin(message: String) {
        self = ConversionProgress()
        phase = .running
        self.message = message
    }

    public mutating func beginCancelling() {
        if phase == .running {
            phase = .cancelling
            message = "正在停止并保存进度…"
        }
    }

    public mutating func apply(_ event: BackendEvent) {
        switch event {
        case let .started(started):
            pageCount = started.pageCount
            segmentCount = started.segmentCount
            resumed = started.resumed
            if started.resumed { message = "继续上次未完成的任务" }
        case let .stage(stage, text):
            self.stage = stage
            message = text
            if stage != .ocr { etaSeconds = nil }
        case let .segment(segment):
            stage = .ocr
            segmentCount = segment.count
            let pagesInSegment = max(0, segment.endPage - segment.startPage + 1)
            switch segment.state {
            case .running:
                message = "正在识别第 \(segment.index)/\(segment.count) 段（第 \(segment.startPage)–\(segment.endPage) 页）"
            case .skipped:
                finishedSegments = min(finishedSegments + 1, segment.count)
                completedPages = min(completedPages + pagesInSegment, pageCount > 0 ? pageCount : completedPages + pagesInSegment)
            case .done:
                finishedSegments = min(finishedSegments + 1, segment.count)
                completedPages = min(completedPages + pagesInSegment, pageCount > 0 ? pageCount : completedPages + pagesInSegment)
                if let sec = segment.seconds {
                    measuredPages += pagesInSegment
                    measuredSeconds += sec
                }
                if let rss = segment.rssMB { rssMB = rss }
                if let eta = segment.etaSeconds { etaSeconds = eta }
            }
        case let .aiProgress(ai):
            stage = .ai
            aiDone = ai.done
            aiTotal = ai.total
            message = "AI 清洗格式（\(ai.done)/\(ai.total) 组）"
        case let .diagnostics(section, values):
            diagnostics[section] = values
        case let .completed(result):
            phase = .succeeded(result)
            message = "已完成"
            etaSeconds = nil
        case let .failed(failure):
            phase = .failed(failure)
            message = failure.errorCode == .cancelled ? "已停止" : "转换失败"
            etaSeconds = nil
        }
    }

    /// 进程退出但没有收到结束事件时，补一个失败状态。
    public mutating func processExited(status: Int32) {
        guard isActive else { return }
        if phase == .cancelling {
            apply(.failed(Failure(code: "cancelled", message: "任务已取消。", resumable: true, log: nil)))
        } else {
            apply(.failed(Failure(
                code: "internal",
                message: "后端异常退出（代码 \(status)）。请查看日志。",
                resumable: false,
                log: nil
            )))
        }
    }
}
