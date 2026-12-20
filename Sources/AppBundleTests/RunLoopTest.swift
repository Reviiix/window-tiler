@testable import AppBundle
import Common
import Foundation
import Testing

/// Frame animation patch: `Thread.runInLoop(_:ifStartedWithin:_:)`, which a complete refresh uses so as not to wait
/// behind an app's thread that's stuck on earlier questions the app isn't answering.
@Suite(.serializedGlobally)
struct RunLoopTest {
    @Test func freeThreadRunsTheJob() async throws {
        let thread = startRunLoopThread()
        let result = try await thread.runInLoop(.cancellable, ifStartedWithin: 1) { _ in 42 }
        #expect(result == 42)
    }

    @Test func busyThreadIsGivenUpOnAndTheJobNeverRuns() async throws {
        let thread = startRunLoopThread()
        block(thread, for: 0.5)
        let ran = Flag()
        let start = CFAbsoluteTimeGetCurrent()
        let result = try await thread.runInLoop(.cancellable, ifStartedWithin: 0.1) { _ in ran.set(); return true }
        #expect(result == nil)
        #expect(CFAbsoluteTimeGetCurrent() - start < 0.4)
        try await Task.sleep(for: .milliseconds(600)) // the thread is free again by now
        #expect(!ran.isSet)
    }

    @Test func startedJobIsWaitedFor() async throws {
        let thread = startRunLoopThread()
        let result = try await thread.runInLoop(.cancellable, ifStartedWithin: 0.1) { _ in
            Thread.sleep(forTimeInterval: 0.3)
            return "done"
        }
        #expect(result == "done")
    }

    @Test func cancellingAQueuedJobStopsTheWaitAtOnce() async throws {
        let thread = startRunLoopThread()
        block(thread, for: 0.5)
        let ran = Flag()
        let start = CFAbsoluteTimeGetCurrent()
        let task = Task { try await thread.runInLoop(.cancellable, ifStartedWithin: 5) { _ in ran.set() } }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(CFAbsoluteTimeGetCurrent() - start < 0.4)
        try await Task.sleep(for: .milliseconds(600))
        #expect(!ran.isSet)
    }
}

private func startRunLoopThread() -> Thread {
    let thread = Thread {
        RunLoop.current.add(NSMachPort(), forMode: .default) // keeps the run loop running with nothing else to do
        RunLoop.current.run()
    }
    thread.start()
    return thread
}

/// Keeps `thread` busy, like an earlier question to an app that doesn't answer.
private func block(_ thread: Thread, for seconds: TimeInterval) {
    thread.runInLoopAsync(job: RunLoopJob(.cancellable)) { _ in Thread.sleep(forTimeInterval: seconds) }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
