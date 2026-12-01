import Foundation
import Testing
@testable import ScribeFlowCore

struct ConversionProgressTests {
    @Test func progressFollowsEventsWithTelemetryAndAI() {
        var progress = ConversionProgress()
        progress.begin(message: "正在启动")
        progress.apply(.started(Started(input: "a", output: "b", pageCount: 40, segmentCount: 3, resumed: true, version: 1)))
        #expect(progress.message == "继续上次未完成的任务")
        progress.apply(.segment(SegmentProgress(index: 1, count: 3, startPage: 1, endPage: 16, state: .skipped)))
        #expect(progress.completedPages == 16)
        progress.apply(.segment(SegmentProgress(index: 2, count: 3, startPage: 17, endPage: 32, state: .running)))
        #expect(progress.message == "正在识别第 2/3 段（第 17–32 页）")
        #expect(abs((progress.fraction ?? 0) - 0.30) < 0.001)
        progress.apply(
            .segment(
                SegmentProgress(
                    index: 2, count: 3, startPage: 17, endPage: 32, state: .done,
                    seconds: 32.0, rssMB: 3072, etaSeconds: 120.0
                )
            )
        )
        #expect(progress.completedPages == 32)
        #expect(progress.rssMB == 3072)
        #expect(progress.etaText == "约 2 分钟")
        #expect(abs((progress.pagesPerMinute ?? 0) - 30.0) < 0.1)

        progress.apply(.aiProgress(AIProgress(done: 5, total: 10)))
        #expect(progress.message == "AI 清洗格式（5/10 组）")
        #expect(abs((progress.fraction ?? 0) - 0.95) < 0.001)

        progress.apply(.stage(.render, message: "正在生成 Markdown"))
        #expect(progress.fraction == 0.97)
        let result = Completed(output: "o", document: "d", markdownFiles: 3, chapters: 2, log: "l", warnings: [])
        progress.apply(.completed(result))
        #expect(progress.phase == .succeeded(result))
        #expect(!progress.isActive)
        progress.processExited(status: 0)
        #expect(progress.phase == .succeeded(result))
    }

    @Test func reprocessAIProgressUsesFullBar() {
        var progress = ConversionProgress()
        progress.begin(message: "正在重新生成")
        progress.apply(.started(Started(input: "a", output: "b", pageCount: 100, segmentCount: 0, resumed: true, version: 1)))
        progress.apply(.aiProgress(AIProgress(done: 4, total: 8)))
        #expect(abs((progress.fraction ?? 0) - 0.5) < 0.001)
    }

    @Test func unexpectedExitBecomesFailure() {
        var progress = ConversionProgress()
        progress.begin(message: "x")
        progress.processExited(status: 9)
        guard case let .failed(failure) = progress.phase else { Issue.record("expected failure"); return }
        #expect(failure.errorCode == .internal)
    }

    @Test func cancellingWithoutEventBecomesCancelled() {
        var progress = ConversionProgress()
        progress.begin(message: "x")
        progress.beginCancelling()
        #expect(progress.phase == .cancelling)
        progress.processExited(status: 15)
        guard case let .failed(failure) = progress.phase else { Issue.record("expected failure"); return }
        #expect(failure.errorCode == .cancelled)
    }
}
