import AppKit
import Common

/// See: MacosNativeFullscreenCommand. Problem ID-B6E178F2
struct MacosNativeMinimizeCommand: Command {
    let args: MacosNativeMinimizeCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        // resolveTargetOrReportError on already minimized windows will always fail
        // It would be easier if minimized windows were part of the workspace in tree hierarchy
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let window = target.windowOrNil else {
            return .fail(io.err(noWindowIsFocused))
        }
        guard let newState: Bool = try? await !window.isMacosMinimized(.nonCancellable) else { return .fail(io.err(bugPrompt())) }
        window.asMacWindow().setNativeMinimized(newState)
        if newState { // minimize
            // Frame animation patch: as for a window minimised with its yellow button (normalizeLayoutReason): where
            // it was is remembered, so it comes back to the same screen and slot, tiled if it was tiled.
            if let parent = window.windowParentCases, case .standard = window.layoutReason {
                if parent.kind == .tilingContainer, let workspace = window.nodeWorkspace {
                    autolayoutRememberSlot(of: window, on: workspace)
                }
                window.layoutReason = .macos(prevParentKind: parent.kind)
            }
            window.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            return .succ
        } else { // unminimize
            return .fail(io.err("The command is uncapable of unminimizing windows yet. Sorry")) // dead code. should never be possible, see the comment above
        }
    }
}
