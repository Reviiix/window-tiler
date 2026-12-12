import Foundation

// ---------- Frame animation patch: a log of what can't be seen from outside ----------
// Which windows were taken to have a minimum size, which were corrected and why, when a divider was moved or a shape
// rebuilt. Off unless the file ~/.aerospace-animated.log exists when AeroSpace starts; lines are appended to it:
//
//     touch ~/.aerospace-animated.log    (then restart AeroSpace; delete the file to turn it off again)

private let animatedLogFile: FileHandle? = {
    let path = NSHomeDirectory() + "/.aerospace-animated.log"
    guard FileManager.default.fileExists(atPath: path), let file = FileHandle(forWritingAtPath: path),
          (try? file.seekToEnd()) != nil
    else { return nil }
    return file
}()
private let animatedLogQueue = DispatchQueue(label: "aerospace.animated.log")
/// Only on the log queue. After a write that failed (a full disk), nothing more is written.
private nonisolated(unsafe) var hasAnimatedLogFailed = false
let isAnimatedLogOn = animatedLogFile != nil

/// From any thread. The message is only built when the log is on.
func logAnimated(_ message: @autoclosure () -> String) {
    guard let file = animatedLogFile else { return }
    let time = Date().timeIntervalSince1970
    let line = String(format: "%.3f ", time.truncatingRemainder(dividingBy: 100_000)) + message() + "\n"
    // (The older write(_:) raises an Objective-C exception on failure, which would take AeroSpace down with it.)
    animatedLogQueue.async {
        if hasAnimatedLogFailed { return }
        do { try file.write(contentsOf: Data(line.utf8)) } catch { hasAnimatedLogFailed = true }
    }
}
