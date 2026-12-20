import Foundation

/// Frame animation patch: how long a complete refresh waits for one app.
///
/// A complete refresh asks every app for its windows and lays out every screen only once they've all answered, so one
/// busy app (a Unity editor compiling or importing) held up layout everywhere: it doesn't answer, and every refresh
/// waited the full second for it, or longer when its thread was still stuck on earlier questions. An app that has let
/// a refresh's question time out in the last few seconds is now asked briefly instead. If it doesn't answer, its
/// windows are taken to be as they were (as after any timeout). If it does, it's back to normal. Only a full-length wait
/// that times out restarts the clock, so a busy app still gets the full second every few seconds and can't be left out
/// for good by an answer that's just slow. The question every session starts with, the frontmost app's focused window,
/// is asked the same way (MacApp.getFocusedWindow).
///
/// Opens, closes, minimising and mouse drags of the busy app's own windows don't go through here: they refresh that
/// app alone and wait for it as long as it takes (see refreshObs and MacApp.refreshWindowsNow).
enum RefreshPatience: Equatable {
    case full, brief

    /// For this long after an app let a full-length question time out, it's asked briefly.
    static let busyFor: CFAbsoluteTime = 10

    static func forApp(lastNoAnswer: CFAbsoluteTime?, now: CFAbsoluteTime) -> RefreshPatience {
        guard let lastNoAnswer else { return .full }
        return now - lastNoAnswer < busyFor ? .brief : .full
    }

    /// Accessibility timeout for listing the app's windows; nil for the usual one (axMessagingTimeout).
    var listTimeout: Float? {
        switch self {
            case .full: nil
            case .brief: 0.15
        }
    }

    /// How long the app's thread has to start on the refresh, before it's taken to be stuck on earlier questions. A
    /// question to an app that doesn't answer takes axMessagingTimeout (1 s), so waiting longer than that on a thread
    /// is waiting on a queue of them.
    var startWithin: TimeInterval {
        switch self {
            case .full: 1
            case .brief: 0.2
        }
    }
}
