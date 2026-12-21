import Foundation
import Testing
@testable import Rastro

/// The subprocess layer Git runs on: explicit environment, no stdin, bounded output, timeouts and
/// cancellation that actually stop the child.
struct ProcessRunnerTests {
    private func run(_ path: String, _ arguments: [String] = [], environment: [String: String] = [:],
                     limit: Int = 1024 * 1024, timeout: Duration = .seconds(5)) async throws(ProcessRunError) -> ProcessOutput {
        try await ProcessRunner.run(executable: URL(filePath: path), arguments: arguments, environment: environment,
                                    outputLimit: limit, timeout: timeout)
    }

    @Test func capturesOutputErrorsAndExitStatus() async throws {
        let output = try await run("/bin/sh", ["-c", "printf out; printf err >&2; exit 3"])
        #expect(String(decoding: output.stdout, as: UTF8.self) == "out")
        #expect(output.stderr == "err")
        #expect(output.exitStatus == 3)
        #expect(!output.isTruncated)
    }

    @Test func passesOnlyTheGivenEnvironment() async throws {
        let output = try await run("/usr/bin/env", environment: ["ONLY": "this"])
        #expect(String(decoding: output.stdout, as: UTF8.self) == "ONLY=this\n")
    }

    @Test func childReadsNothingFromStdin() async throws {
        let start = ContinuousClock.now
        let output = try await run("/bin/cat")
        #expect(output.stdout.isEmpty)
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func stopsAtTheOutputLimit() async throws {
        let output = try await run("/usr/bin/yes", limit: 1000)
        #expect(output.isTruncated)
        #expect(output.stdout.count == 1000)
    }

    @Test func timesOut() async {
        let start = ContinuousClock.now
        await #expect(throws: ProcessRunError.timedOut) {
            try await run("/bin/sleep", ["10"], timeout: .milliseconds(200))
        }
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test func cancellationStopsTheChild() async {
        let start = ContinuousClock.now
        let task = Task { try await run("/bin/sleep", ["10"]) }
        try? await Task.sleep(for: .milliseconds(150))
        task.cancel()
        let result = await task.result
        #expect(throws: ProcessRunError.cancelled) { try result.get() }
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test @MainActor func cancellationDuringLaunchStopsTheChild() async {
        let launchEntered = Locked(false)
        let resumeLaunch = DispatchSemaphore(value: 0)
        let task = Task {
            try await ProcessRunner.run(executable: URL(filePath: "/bin/sleep"), arguments: ["10"], environment: [:],
                                        outputLimit: 1024, timeout: .seconds(5)) { process in
                launchEntered.withLock { $0 = true }
                guard resumeLaunch.wait(timeout: .now() + 5) == .success else { throw CancellationError() }
                try process.run()
            }
        }
        #expect(await waitUntil { launchEntered.withLock { $0 } })
        let start = ContinuousClock.now
        task.cancel()
        resumeLaunch.signal()
        let result = await task.result
        #expect(throws: ProcessRunError.cancelled) { try result.get() }
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test func reportsAMissingExecutable() async {
        await #expect {
            try await run("/nonexistent/tool")
        } throws: { error in
            if case .launchFailed = error as? ProcessRunError { return true }
            return false
        }
    }
}
