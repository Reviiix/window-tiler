import AppKit
import Common

struct EnableCommand: Command {
    let args: EnableCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        let prevState = TrayMenuModel.shared.isEnabled
        let newState: Bool = switch args.targetState.val {
            case .on: true
            case .off: false
            case .toggle: !TrayMenuModel.shared.isEnabled
        }
        if newState == prevState {
            switch args.failIfNoop {
                case true: return .fail
                case false:
                    let msg = newState
                        ? "Already enabled. Tip: use --fail-if-noop to exit with non-zero code"
                        : "Already disabled. Tip: use --fail-if-noop to exit with non-zero code"
                    return .succ(io.err(msg))
            }
        }

        TrayMenuModel.shared.isEnabled = newState
        setDockCommandClickOn(newState) // frame animation patch
        if newState {
            for workspace in Workspace.all {
                for window in workspace.allLeafWindowsRecursive where window.isFloating {
                    window.lastFloatingSize = (try? await window.getAxSize(.nonCancellable)) ?? window.lastFloatingSize
                }
            }
            await activateMode_nonCancellable(mainModeId)
        } else {
            await activateMode_nonCancellable(nil)
            handWindowsBackToMacos() // frame animation patch
        }
        return .succ
    }
}

/// Frame animation patch: disabled, the windows are left to macOS as if Window Tiler weren't running. Slides and the
/// late checks after them stop where they are (they'd otherwise go on writing frames for a second or two, and retry a
/// window that refused its tile now and then for good), and windows of workspaces that aren't showing, which are kept
/// tucked into a screen corner, are put back on their screen.
@MainActor
private func handWindowsBackToMacos() {
    for window in MacWindow.allWindows {
        window.macApp.stopFrameAnimation(window.windowId)
        if window.isHiddenInCorner { window.unhideFromCorner(evenIfTiled: true) }
    }
}
