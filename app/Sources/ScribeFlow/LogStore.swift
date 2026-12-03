import Foundation
import Observation

/// 独立于主界面状态的日志仓库：每 0.25 秒批量写入，并支持向原生 NSTextView 增量追加，
/// 避免高频日志拖慢渲染或打断日志弹窗内的文字选中与搜索。
@MainActor
@Observable
final class LogStore {
    private(set) var lineCount = 0
    /// 每次有新日志或清空时递增，供原生 NSTextView 增量追加。
    private(set) var revision = 0
    /// 仅在清空或超容量裁剪时递增，通知视图做全量同步。
    private(set) var fullResetRevision = 0

    @ObservationIgnored private var allLines: [String] = []
    @ObservationIgnored private var pending: [String] = []
    @ObservationIgnored private var baseIndex = 0
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private let capacity: Int

    init(capacity: Int = 3000) {
        self.capacity = max(100, capacity)
    }

    var isEmpty: Bool { lineCount == 0 }
    var endCursor: Int { baseIndex + allLines.count }

    func append(_ line: String) {
        pending.append(line)
        scheduleFlush()
    }

    func flushNow() {
        flushScheduled = false
        guard !pending.isEmpty else { return }
        allLines.append(contentsOf: pending)
        pending.removeAll(keepingCapacity: true)
        if allLines.count > capacity {
            let dropped = allLines.count - capacity
            allLines.removeFirst(dropped)
            baseIndex += dropped
            fullResetRevision += 1
        }
        lineCount = allLines.count
        revision += 1
    }

    func clear() {
        flushScheduled = false
        pending.removeAll(keepingCapacity: true)
        allLines.removeAll(keepingCapacity: true)
        baseIndex = 0
        lineCount = 0
        fullResetRevision += 1
        revision += 1
    }

    func snapshotText() -> String {
        allLines.joined(separator: "\n")
    }

    /// 返回自 `cursor` 之后新增的日志行，供 NSTextView 增量追加。
    func lines(since cursor: Int) -> (lines: [String], nextCursor: Int) {
        let end = endCursor
        guard cursor >= baseIndex, cursor < end else {
            return ([], end)
        }
        let startIdx = cursor - baseIndex
        return (Array(allLines[startIdx...]), end)
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            self?.flushNow()
        }
    }
}
