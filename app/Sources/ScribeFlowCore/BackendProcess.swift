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

    public var errorDescription: String? {
        switch self {
        case let .failed(message): return message
        }
    }
}

private struct UtilityErrorEnvelope: Decodable {
    let error: String?
}

/// 执行短耗时 JSON 查询命令（`inspect` / `preview` / `test-ai`），全程在后台线程运行，不阻塞主线程。
public enum BackendQuery {
    public static func runJSON<T: Decodable & Sendable>(
        _ command: BackendCommand,
        runtime: BackendRuntime,
        as type: T.Type,
        allowNonZeroExit: Bool = false
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = runtime.python
                process.arguments = command.arguments
                process.environment = runtime.environment.merging(command.environment) { _, new in new }
                let stdout = Pipe()
                let stderr = Pipe()
                process.standardOutput = stdout
                process.standardError = stderr
                process.standardInput = FileHandle.nullDevice

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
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
                group.wait()

                let outData = outBox.data
                let errText = String(decoding: errBox.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)

                if process.terminationStatus != 0, !allowNonZeroExit {
                    if let envelope = try? JSONDecoder().decode(UtilityErrorEnvelope.self, from: outData),
                       let message = envelope.error, !message.isEmpty {
                        continuation.resume(throwing: BackendQueryError.failed(message))
                    } else if !errText.isEmpty {
                        continuation.resume(throwing: BackendQueryError.failed(errText))
                    } else {
                        continuation.resume(throwing: BackendQueryError.failed("后端查询失败（退出码 \(process.terminationStatus)）。"))
                    }
                    return
                }

                do {
                    let decoded = try JSONDecoder().decode(T.self, from: outData)
                    continuation.resume(returning: decoded)
                } catch {
                    if let envelope = try? JSONDecoder().decode(UtilityErrorEnvelope.self, from: outData),
                       let message = envelope.error, !message.isEmpty {
                        continuation.resume(throwing: BackendQueryError.failed(message))
                    } else {
                        let snippet = String(decoding: outData.prefix(200), as: UTF8.self)
                        continuation.resume(
                            throwing: BackendQueryError.failed("解析后端响应失败：\(snippet.isEmpty ? errText : snippet)")
                        )
                    }
                }
            }
        }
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
