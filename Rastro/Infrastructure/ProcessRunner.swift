import Darwin
import Foundation

/// What a finished subprocess produced.
struct ProcessOutput: Sendable {
    var stdout: Data
    var stderr: String
    var exitStatus: Int32
    /// True when stdout reached the caller's limit and the process was stopped early.
    var isTruncated: Bool
}

enum ProcessRunError: Error, Equatable, Sendable {
    case launchFailed(String)
    case timedOut
    case cancelled
}

/// Runs one program directly, never through a shell. The child gets exactly the arguments and
/// environment given (nothing is inherited), reads stdin from /dev/null, and is stopped when the
/// timeout passes, when stdout exceeds its limit, or when the calling task is cancelled.
///
/// The blocking work happens on a GCD thread, so the Swift concurrency pool is never held while a
/// child runs.
enum ProcessRunner {
    static let stderrLimit = 64 * 1024
    /// How long a child gets to exit after SIGTERM before it is killed.
    static let killDelay: DispatchTimeInterval = .milliseconds(500)

    static func run(
        executable: URL,
        arguments: [String],
        directory: URL? = nil,
        environment: [String: String],
        outputLimit: Int,
        timeout: Duration,
        launch: @escaping @Sendable (Process) throws -> Void = { try $0.run() }
    ) async throws(ProcessRunError) -> ProcessOutput {
        let handle = ProcessHandle()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<ProcessOutput, ProcessRunError>, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: runBlocking(
                        handle: handle, executable: executable, arguments: arguments, directory: directory,
                        environment: environment, outputLimit: outputLimit, timeout: timeout, launch: launch
                    ))
                }
            }
        } onCancel: {
            handle.stop(.cancelled)
        }
        return try result.get()
    }

    private static func runBlocking(
        handle: ProcessHandle,
        executable: URL,
        arguments: [String],
        directory: URL?,
        environment: [String: String],
        outputLimit: Int,
        timeout: Duration,
        launch: (Process) throws -> Void
    ) -> Result<ProcessOutput, ProcessRunError> {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.qualityOfService = .utility
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            handle.markExited()
            exited.signal()
        }

        guard handle.attach(process) else { return .failure(.cancelled) }
        do {
            try launch(process)
        } catch {
            handle.markExited()
            if handle.stopReason == .cancelled { return .failure(.cancelled) }
            return .failure(.launchFailed(error.localizedDescription))
        }
        // Cancellation can arrive after attachment but before the process is running.
        handle.stopIfRequested()

        // Drain stderr concurrently (keeping only the first part) so the child never blocks on it.
        let stderrBox = DataBox()
        let stderrDone = DispatchGroup()
        stderrDone.enter()
        let stderrHandle = stderrPipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            stderrBox.data = readAll(stderrHandle.fileDescriptor, keeping: stderrLimit)
            stderrDone.leave()
        }

        let timer = DispatchWorkItem { handle.stop(.timedOut) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout.timeInterval, execute: timer)

        var stdout = Data()
        var isTruncated = false
        let fd = stdoutPipe.fileHandleForReading.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                let room = outputLimit - stdout.count
                if count > room {
                    stdout.append(contentsOf: buffer[0..<max(room, 0)])
                    isTruncated = true
                    handle.stop(.outputLimit)
                    break
                }
                stdout.append(contentsOf: buffer[0..<count])
            } else if count == 0 || errno != EINTR {
                break
            }
        }
        // Closing our end makes any further writes by the child fail instead of blocking.
        try? stdoutPipe.fileHandleForReading.close()
        exited.wait()
        timer.cancel()
        stderrDone.wait()

        switch handle.stopReason {
        case .cancelled?: return .failure(.cancelled)
        case .timedOut?: return .failure(.timedOut)
        case .outputLimit?, nil:
            let stderr = String(decoding: stderrBox.data, as: UTF8.self)
            return .success(ProcessOutput(stdout: stdout, stderr: stderr, exitStatus: process.terminationStatus, isTruncated: isTruncated))
        }
    }

    /// Reads to end of file, keeping at most `limit` bytes.
    private static func readAll(_ fd: Int32, keeping limit: Int) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                let room = limit - data.count
                if room > 0 { data.append(contentsOf: buffer[0..<min(count, room)]) }
            } else if count == 0 || errno != EINTR {
                return data
            }
        }
    }
}

/// Shared between the reading thread, the timer and the cancellation handler.
private final class ProcessHandle: @unchecked Sendable {
    enum StopReason { case cancelled, timedOut, outputLimit }

    private let lock = NSLock()
    private var process: Process?
    private var reason: StopReason?
    private var hasExited = false
    private var sentTermination = false

    var stopReason: StopReason? { lock.withLock { reason } }

    /// Returns false when the run was cancelled before it started.
    func attach(_ process: Process) -> Bool {
        lock.withLock {
            guard reason == nil else { return false }
            self.process = process
            return true
        }
    }

    func markExited() {
        lock.withLock { hasExited = true }
    }

    /// Asks the child to stop with SIGTERM, then kills it if it is still running shortly after.
    func stop(_ stopReason: StopReason) {
        lock.withLock { if reason == nil { reason = stopReason } }
        stopIfRequested()
    }

    func stopIfRequested() {
        let pid: pid_t? = lock.withLock {
            guard reason != nil, let process, !hasExited, !sentTermination, process.isRunning else { return nil }
            sentTermination = true
            return process.processIdentifier
        }
        guard let pid else { return }
        kill(pid, SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + ProcessRunner.killDelay) { [self] in
            let stillRunning = lock.withLock { !hasExited }
            if stillRunning { kill(pid, SIGKILL) }
        }
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}

private extension Duration {
    var timeInterval: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}
