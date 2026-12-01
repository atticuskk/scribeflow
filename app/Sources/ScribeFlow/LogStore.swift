import Foundation
import Observation

/// 独立于主界面状态的日志仓库：每 0.25 秒批量写入，避免高频日志拖慢进度条和工作台渲染。
@MainActor
@Observable
final class LogStore {
    private(set) var lineCount = 0
    /// 每次有新日志或清空时递增，供原生 NSTextView 增量追加。
    private(set) var revision = 0
    private(set) var clearedRevision = 0

    @ObservationIgnored private var allLines: [String] = []
    @ObservationIgnored private var pending: [String] = []
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private let capacity: Int

    init(capacity: Int = 3000) {
        self.capacity = max(100, capacity)
    }

    var isEmpty: Bool { lineCount == 0 }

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
            allLines.removeFirst(allLines.count - capacity)
        }
        lineCount = allLines.count
        revision += 1
    }

    func clear() {
        flushScheduled = false
        pending.removeAll(keepingCapacity: true)
        allLines.removeAll(keepingCapacity: true)
        lineCount = 0
        clearedRevision += 1
        revision += 1
    }

    func snapshotText() -> String {
        allLines.joined(separator: "\n")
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
