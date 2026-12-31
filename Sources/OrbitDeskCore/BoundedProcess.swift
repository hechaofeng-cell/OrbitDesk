import Darwin
import Foundation

extension FileHandle {
    func protectPipeWrites() throws {
        guard fcntl(fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw CoreError("无法配置子进程输入管道。")
        }
    }
}

/// One invocation per instance. The worker owns the pipes and process. Only cancellation crosses threads.
public final class BoundedProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    public init() {}
    public func cancel() { lock.withLock { cancelled = true } }

    public func run(_ process: Process, input: Data = Data(), timeout: TimeInterval, outputLimit: Int = 16 * 1024 * 1024,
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
        try writer.protectPipeWrites()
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
                    else if written < 0 && errno == EPIPE { try writer.close(); inputClosed = true }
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
                guard output[i].count + count <= (i == 0 ? outputLimit : 1024 * 1024) else {
                    throw CoreError("子进程输出超过容量限制，已停止。")
                }
                output[i].append(contentsOf: buffer.prefix(count))
                if i == 0, let onText {
                    pending.append(contentsOf: buffer.prefix(count))
                    // A UTF-8 scalar can straddle two reads by at most three bytes.
                    var decoded = false
                    for tail in 0...min(3, pending.count) {
                        if let text = String(data: pending.dropLast(tail), encoding: .utf8) {
                            if !text.isEmpty { onText(text) }
                            pending = Data(pending.suffix(tail))
                            decoded = true
                            break
                        }
                    }
                    guard decoded else { throw CoreError("插件输出不是 UTF-8 文本。") }
                }
            }
            if closed.allSatisfy({ $0 }) && !process.isRunning { break }
            if !progressed { usleep(10000) }
        }
        guard pending.isEmpty else { throw CoreError("插件输出不是 UTF-8 文本。") }
        return (output[0], output[1])
    }
}
