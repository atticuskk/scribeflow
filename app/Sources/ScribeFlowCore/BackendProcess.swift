import Foundation

/// 后端进程的输出：stdout 上的事件，stderr 上的日志，以及退出状态。
public enum BackendOutput: Equatable, Sendable {
    case event(BackendEvent)
    case log(String)
    case exited(Int32)
}

/// 运行一次 Python 后端并以 AsyncStream 交付输出。
///
/// 取消时先发送 SIGTERM，后端会停止 MinerU 并记录可续跑的进度；
/// 超过宽限时间仍未退出则强制结束。
public final class BackendProcess: @unchecked Sendable {
    private let process = Process()
    private let queue = DispatchQueue(label: "ScribeFlow.BackendProcess")
    private let killGrace: TimeInterval

    public init(runtime: BackendRuntime, command: BackendCommand, killGrace: TimeInterval = 20) {
        process.executableURL = runtime.python
        process.arguments = command.arguments
        process.environment = runtime.environment.merging(command.environment) { _, new in new }
        self.killGrace = killGrace
    }

    public var isRunning: Bool { process.isRunning }

    public func start() throws -> AsyncStream<BackendOutput> {
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        let (stream, continuation) = AsyncStream.makeStream(of: BackendOutput.self)
        let group = DispatchGroup()
        let queue = self.queue

        func pump(_ pipe: Pipe, _ transform: @escaping @Sendable (String) -> BackendOutput?) {
            group.enter()
            let buffer = BufferBox()
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                // 到达 EOF 后系统可能继续以空数据回调，必须立即解除并且只结束一次。
                if data.isEmpty { handle.readabilityHandler = nil }
                queue.async {
                    guard !buffer.finished else { return }
                    let lines = data.isEmpty ? buffer.value.finish() : buffer.value.append(data)
                    for line in lines {
                        if let output = transform(line) { continuation.yield(output) }
                    }
                    if data.isEmpty {
                        buffer.finished = true
                        group.leave()
                    }
                }
            }
        }

        pump(stdout) { line in
            if let event = BackendEvent.decode(line: line) { return .event(event) }
            return line.isEmpty ? nil : .log(line)
        }
        pump(stderr) { line in line.isEmpty ? nil : .log(line) }

        group.enter()
        process.terminationHandler = { _ in group.leave() }
        group.notify(queue: queue) { [process] in
            continuation.yield(.exited(process.terminationStatus))
            continuation.finish()
        }

        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            continuation.finish()
            throw error
        }
        return stream
    }

    public func cancel() {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        queue.asyncAfter(deadline: .now() + killGrace) { [process] in
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}

public enum BackendQueryError: LocalizedError, Sendable {
    case failed(String)
    case timedOut(TimeInterval)

    public var errorDescription: String? {
        switch self {
        case let .failed(message): return message
        case let .timedOut(seconds): return "后端查询超时（超过 \(Int(seconds)) 秒），请检查 PDF 文件是否过大或已损坏。"
        }
    }
}

private struct UtilityErrorEnvelope: Decodable {
    let error: String?
}

/// 执行短耗时 JSON 查询命令（`inspect` / `preview`），全程在后台线程运行，支持 Task 取消和超时自动终止子进程。
public enum BackendQuery {
    public static func runJSON<T: Decodable & Sendable>(
        _ command: BackendCommand,
        runtime: BackendRuntime,
        as type: T.Type,
        allowNonZeroExit: Bool = false,
        timeout: TimeInterval = 30
    ) async throws -> T {
        let controller = QueryProcessController()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let gate = ContinuationGate(continuation)
                DispatchQueue.global(qos: .userInitiated).async {
                    if controller.isCancelled || Task.isCancelled {
                        gate.resume(throwing: CancellationError())
                        return
                    }

                    let process = Process()
                    process.executableURL = runtime.python
                    process.arguments = command.arguments
                    process.environment = runtime.environment.merging(command.environment) { _, new in new }
                    let stdout = Pipe()
                    let stderr = Pipe()
                    process.standardOutput = stdout
                    process.standardError = stderr
                    process.standardInput = FileHandle.nullDevice

                    guard controller.attach(process) else {
                        gate.resume(throwing: CancellationError())
                        return
                    }

                    do {
                        try process.run()
                    } catch {
                        controller.detach()
                        gate.resume(throwing: error)
                        return
                    }

                    let timeoutWork = DispatchWorkItem {
                        controller.terminateNow()
                        gate.resume(throwing: BackendQueryError.timedOut(timeout))
                    }
                    if timeout > 0 {
                        DispatchQueue.global(qos: .utility).asyncAfter(
                            deadline: .now() + timeout,
                            execute: timeoutWork
                        )
                    }

                    // 并发读尽两个管道避免阻塞
                    let group = DispatchGroup()
                    let outBox = DataBox()
                    let errBox = DataBox()
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        outBox.data = stdout.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        errBox.data = stderr.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    process.waitUntilExit()
                    timeoutWork.cancel()
                    group.wait()
                    controller.detach()

                    if controller.isCancelled {
                        gate.resume(throwing: CancellationError())
                        return
                    }

                    let outData = outBox.data
                    let errText = String(decoding: errBox.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)

                    if process.terminationStatus != 0, !allowNonZeroExit {
                        if let envelope = try? JSONDecoder().decode(UtilityErrorEnvelope.self, from: outData),
                           let message = envelope.error, !message.isEmpty {
                            gate.resume(throwing: BackendQueryError.failed(message))
                        } else if !errText.isEmpty {
                            gate.resume(throwing: BackendQueryError.failed(errText))
                        } else {
                            gate.resume(throwing: BackendQueryError.failed("后端查询失败（退出码 \(process.terminationStatus)）。"))
                        }
                        return
                    }

                    do {
                        let decoded = try JSONDecoder().decode(T.self, from: outData)
                        gate.resume(returning: decoded)
                    } catch {
                        if let envelope = try? JSONDecoder().decode(UtilityErrorEnvelope.self, from: outData),
                           let message = envelope.error, !message.isEmpty {
                            gate.resume(throwing: BackendQueryError.failed(message))
                        } else {
                            let snippet = String(decoding: outData.prefix(200), as: UTF8.self)
                            gate.resume(
                                throwing: BackendQueryError.failed("解析后端响应失败：\(snippet.isEmpty ? errText : snippet)")
                            )
                        }
                    }
                }
            }
        } onCancel: {
            controller.cancel()
        }
    }
}

/// 线程安全管理单次查询子进程的取消与终止。
private final class QueryProcessController: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func attach(_ proc: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { return false }
        process = proc
        return true
    }

    func detach() {
        lock.lock()
        process = nil
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let proc = process
        lock.unlock()
        terminate(proc)
    }

    func terminateNow() {
        lock.lock()
        let proc = process
        lock.unlock()
        terminate(proc)
    }

    private func terminate(_ proc: Process?) {
        guard let proc, proc.isRunning else { return }
        proc.terminate()
        let pid = proc.processIdentifier
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            if proc.isRunning { kill(pid, SIGKILL) }
        }
    }
}

/// 保证 CheckedContinuation 仅被恢复一次（处理超时、取消与正常退出的竞态）。
private final class ContinuationGate<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
}

/// 只在串行队列上访问的行缓冲。
private final class BufferBox: @unchecked Sendable {
    var value = LineBuffer()
    var finished = false
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}
