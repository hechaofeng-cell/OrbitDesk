import Darwin
import Foundation

/// One invocation per instance. The worker owns the pipes and process. Only cancellation crosses threads.
public final class BoundedProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    public init() {}
    public func cancel() { lock.withLock { cancelled = true } }

    public func run(_ process: Process, input: Data = Data(), timeout: TimeInterval,
                    onText: ((String) -> Void)? = nil) throws -> (out: Data, err: Data) {
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        let writer = stdin.fileHandleForWriting
        let readers = [stdout.fileHandleForReading, stderr.fileHandleForReading]
        defer {
            try? writer.close()
            for handle in readers { try? handle.close() }
        }
        for handle in readers + [writer] {
            let fd = handle.fileDescriptor
            guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else {
                throw CoreError("无法配置子进程管道。")
            }
        }
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        if lock.withLock({ cancelled }) { throw CancellationError() }
        try process.run()
        defer {
            if process.isRunning {
                process.terminate()
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            process.waitUntilExit()
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var output = [Data(), Data()]
        var closed = [false, false]
        var offset = 0
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 32768)
        var inputClosed = false
        while true {
            if lock.withLock({ cancelled }) { throw CancellationError() }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CoreError("子进程运行超时。") }
            var progressed = false
            if !inputClosed {
                if offset < input.count {
                    let written = input.withUnsafeBytes {
                        Darwin.write(writer.fileDescriptor, $0.baseAddress!.advanced(by: offset), min(16384, input.count - offset))
                    }
                    if written > 0 { offset += written; progressed = true }
                    else if written < 0 && errno != EAGAIN && errno != EINTR { throw CoreError("子进程已停止接收输入。") }
                }
                if offset == input.count { try writer.close(); inputClosed = true }
            }
            for i in readers.indices where !closed[i] {
                let count = Darwin.read(readers[i].fileDescriptor, &buffer, buffer.count)
                if count == 0 { closed[i] = true; continue }
                if count < 0 {
                    if errno == EAGAIN || errno == EINTR { continue }
                    throw CoreError("无法读取子进程输出。")
                }
                progressed = true
                guard output[i].count + count <= (i == 0 ? 16 * 1024 * 1024 : 1024 * 1024) else {
                    throw CoreError("子进程输出超过容量限制，已停止。")
                }
                output[i].append(contentsOf: buffer.prefix(count))
                if i == 0, let onText {
                    pending.append(contentsOf: buffer.prefix(count))
                    if let text = String(data: pending, encoding: .utf8) {
                        onText(text)
                        pending.removeAll(keepingCapacity: true)
                    } else if pending.count > 65536 {
                        throw CoreError("插件输出不是 UTF-8 文本。")
                    }
                }
            }
            if closed.allSatisfy({ $0 }) && !process.isRunning { break }
            if !progressed { usleep(10000) }
        }
        if !pending.isEmpty { onText?(String(decoding: pending, as: UTF8.self)) }
        return (output[0], output[1])
    }
}
