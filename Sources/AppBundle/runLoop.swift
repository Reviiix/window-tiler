import Common
import Foundation

extension Thread {
    @discardableResult
    func runInLoopAsync(
        job: RunLoopJob,
        autoCheckCancelled: Bool = true,
        _ body: @Sendable @escaping (RunLoopJob) -> (),
    ) -> RunLoopJob {
        let action = RunLoopAction(job: job, autoCheckCancelled: autoCheckCancelled, body)
        // Alternative: CFRunLoopPerformBlock + CFRunLoopWakeUp
        action.perform(#selector(action.action), on: self, with: nil, waitUntilDone: false)
        return job
    }

    func runInLoop<T>(
        _ cm: CancellationMode,
        _ body: @Sendable @escaping (RunLoopJob) throws -> T,
    ) async throws -> T { // todo try to convert to typed throws
        try checkCancellation(cm)
        let job = RunLoopJob(cm)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                // It's unsafe to implicitly cancel because cont.resume should be invoked exactly once
                self.runInLoopAsync(job: job, autoCheckCancelled: false) { job in
                    do {
                        try job.checkCancellation()
                        cont.resume(returning: try body(job))
                    } catch {
                        if cm == .nonCancellable { die() }
                        cont.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            job.cancel()
        }
    }

    /// Frame animation patch: like `runInLoop`, but gives up and returns nil if the thread hasn't started the job within
    /// `seconds`, because it's still busy with earlier jobs (each one waiting up to a second on an app that doesn't
    /// answer). The job is then dropped without running. Cancelling also stops the wait at once for a job that hasn't
    /// started (`runInLoop` waits until the thread gets to it). A job that has started is waited for, as usual.
    func runInLoop<T>(
        _ cm: CancellationMode,
        ifStartedWithin seconds: TimeInterval,
        _ body: @Sendable @escaping (RunLoopJob) throws -> T,
    ) async throws -> T? {
        try checkCancellation(cm)
        let job = RunLoopJob(cm)
        let race = RunLoopJobRace<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                race.store(cont)
                self.runInLoopAsync(job: job, autoCheckCancelled: false) { job in
                    guard let cont = race.start() else { return }
                    do {
                        try job.checkCancellation()
                        cont.resume(returning: try body(job))
                    } catch {
                        if cm == .nonCancellable { die() }
                        cont.resume(throwing: error)
                    }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                    if race.giveUp(.deadline) { job.cancel() }
                }
            }
        } onCancel: {
            job.cancel()
            if cm == .cancellable { _ = race.giveUp(.cancelled) }
        }
    }
}

/// Frame animation patch: settles `runInLoop(_:ifStartedWithin:_:)` exactly once: either the job starts on its thread
/// (and resumes the continuation with its result), or it's given up on first (deadline or cancellation) and never runs.
private final class RunLoopJobRace<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T?, any Error>? = nil
    private var isStarted = false
    private var givenUp: GiveUpReason? = nil

    enum GiveUpReason {
        case deadline, cancelled

        func resume(_ cont: CheckedContinuation<T?, any Error>) {
            switch self {
                case .deadline: cont.resume(returning: nil)
                case .cancelled: cont.resume(throwing: CancellationError())
            }
        }
    }

    func store(_ cont: CheckedContinuation<T?, any Error>) {
        lock.lock()
        if let givenUp {
            lock.unlock()
            givenUp.resume(cont) // cancelled before the continuation existed
            return
        }
        self.cont = cont
        lock.unlock()
    }

    /// On the job's thread: the continuation to hand the result to, or nil if the job was given up on.
    func start() -> CheckedContinuation<T?, any Error>? {
        lock.withLock {
            if givenUp != nil { return nil }
            isStarted = true
            defer { cont = nil }
            return cont
        }
    }

    /// Whether the job was given up on now, so will never run (false once it has started, or was given up on already).
    func giveUp(_ reason: GiveUpReason) -> Bool {
        lock.lock()
        if isStarted || givenUp != nil {
            lock.unlock()
            return false
        }
        givenUp = reason
        let cont = cont
        self.cont = nil
        lock.unlock()
        if let cont { reason.resume(cont) }
        return true
    }
}

private final class RunLoopAction: NSObject, Sendable {
    private let _action: @Sendable (RunLoopJob) -> ()
    let job: RunLoopJob
    private let autoCheckCancelled: Bool
    private let _refreshSessionEvent: RefreshSessionEvent?
    init(job: RunLoopJob, autoCheckCancelled: Bool, _ action: @escaping @Sendable (RunLoopJob) -> ()) {
        self.job = job
        self.autoCheckCancelled = autoCheckCancelled
        _action = action
        _refreshSessionEvent = refreshSessionEvent
    }
    @objc func action() {
        if autoCheckCancelled && job.isCancelled { return }
        $refreshSessionEvent.withValue(_refreshSessionEvent) {
            _action(job)
        }
    }
}

final class RunLoopJob: Sendable, TilerAny {
    // Alternative 1. In #macos15, it's possible to use `Atomic<Bool>` from `Synchronization` module
    // Alternative 2. https://github.com/apple/swift-atomics/tree/main but I don't want to add one more dependency just for
    //                AtomicBool
    nonisolated(unsafe) private var _isCancelled: Int32 = 0
    var isCancelled: Bool { unsafe _isCancelled == 1 }
    func cancel() {
        if cm == .nonCancellable { return }
        while !isCancelled {
            unsafe OSAtomicCompareAndSwapInt(0, 1, &_isCancelled)
        }
    }

    let cm: CancellationMode
    public init(_ cm: CancellationMode) { self.cm = cm }

    static let cancelled: RunLoopJob = RunLoopJob(.cancellable).also { $0.cancel() }

    func checkCancellation() throws {
        if cm == .cancellable && isCancelled {
            throw CancellationError()
        }
    }
}
