import AppKit
import Common
import Foundation

nonisolated(unsafe) var _experimentalNativeTabs: Bool? = nil
var experimentalNativeTabs: Bool { unsafe _experimentalNativeTabs == true }

/// How long an app gets to answer an accessibility question (macOS's default is 6 s).
let axMessagingTimeout: Float = 1

@MainActor public func initAppBundle() {
    Task.startUnstructured {
        initTerminationHandler()
        unsafe _isCli = false
        unsafe _isUnitTest = false
        initServerArgs()
        await waitForAccessibilityPermission_nonCancellable()
        // The default is 6 seconds. Change it to 1 second
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), axMessagingTimeout)
        if isDebug {
            await toggleReleaseServerIfDebug(.off)
            interceptTermination(SIGINT)
            interceptTermination(SIGKILL)
        }

        await bootstrapConfig_nonCancellable()
        _ = await reloadConfig_nonCancellable()
        unsafe _experimentalNativeTabs = config.experimentalNativeTabs

        noteWindowsOpenAtLaunch() // frame animation patch: before anything below can start a refresh session
        startUnixSocketServer()
        GlobalObserver.initObserver()
        initRunningAppsObserver() // frame animation patch
        initDockBadges() // frame animation patch
        initDockCommandClick() // frame animation patch
        initCloseButtonTap() // frame animation patch
        Workspace.garbageCollectUnusedWorkspaces() // init workspaces
        for monitor in Monitor.all {
            _ = monitor.getWorkspacesContainerOrCreate().children.filterIsInstance(of: Workspace.self)
                .min()?
                .focusWorkspace()
        }
        await runHeavyCompleteRefreshSession(
            .startup,
            // It's important for the first initialization to be non cancellable
            // to make sure that isStartup propagates to all places
            assumeCancellable: false,
            layoutWorkspaces: false,
        )
        try await runLightSession(.startup, .forceRun) {
            smartLayoutAtStartup()
            _ = await config.afterStartupCommand.run(.defaultEnv, .emptyStdin)
        }
    }
}

@MainActor private func bootstrapConfig_nonCancellable() async {
    let result = await reloadConfig_nonCancellable(forceConfigUrl: defaultConfigUrl)
    let msg = """
        Can't load default config. Your installation is probably corrupted.
        Please don't modify \(defaultConfigUrl.description.singleQuoted)

        \(result.stdout)
        """
    check(result.isOk, msg)
}

@MainActor
private func smartLayoutAtStartup() {
    let workspace = globalFocus.workspace
    let root = workspace.rootTilingContainer
    switch root.children.count <= 3 {
        case true: root.layout = .tiles
        case false: root.layout = .accordion
    }
}

var isStartup: Bool { refreshSessionEvent?.isStartup == true }

/// Frame animation patch: the native ids of the windows that were open when Window Tiler started (see
/// MacWindow.getOrRegister). The startup refresh isn't the only session that registers windows: a click, an app
/// activating or an AX notification during it starts another, and whichever gets to a window first registers it.
/// An id is dropped once its window is registered: if that window is later collected and comes back, it's placed like
/// any other. A minute after launch they're all dropped.
@MainActor var nativeIdsOfWindowsOpenAtLaunch: Set<UInt32> = []

@MainActor private func noteWindowsOpenAtLaunch() {
    // Only the windows showing. A minimised one (or one on another Space, or of a hidden app) that its app didn't list
    // at startup is registered when it comes back, which can be hours later: it was left wherever macOS put it, the
    // screen it was minimised on, when a window coming back from the Dock goes to the Dock's screen.
    let list = (CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]) ?? []
    nativeIdsOfWindowsOpenAtLaunch = list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }.toSet()
    // And only while starting up: one that turns up later is placed like any other.
    Task.startUnstructured { @MainActor in
        try await Task.sleep(for: .seconds(60))
        nativeIdsOfWindowsOpenAtLaunch = []
    }
}

struct ServerArgs: Sendable {
    var configLocation: String? = nil
    var isReadOnly: Bool = false
}

private let serverHelp = """
    USAGE: \(CommandLine.arguments.first ?? "Window Tiler.app/Contents/MacOS/WindowTiler") [<options>]

    OPTIONS:
      -h, --help              Print help
      -v, --version           Print Window Tiler.app version
      --config-path <path>    Config path. It will take priority over ~/.window-tiler.toml
                              and ${XDG_CONFIG_HOME}/window-tiler/window-tiler.toml
      --read-only             Disable window management.
                              Useful if you want to use only debug-windows or other query commands.
    """

nonisolated(unsafe) private var _serverArgs = ServerArgs()
var serverArgs: ServerArgs { unsafe _serverArgs }
private func initServerArgs() {
    let args = CommandLine.arguments.slice(1...) ?? []
    if args.contains(where: { $0 == "-h" || $0 == "--help" }) {
        exit(EXIT_CODE_ZERO, out: serverHelp)
    }
    var index = 0
    while index < args.count {
        let current = args[index]
        index += 1
        switch current {
            case "--version", "-v":
                exit(EXIT_CODE_ZERO, out: "\(windowTilerAppVersion) \(gitHash)")
            case "--config-path":
                switch args.getOrNil(atIndex: index) {
                    case let arg?: unsafe _serverArgs.configLocation = arg
                    case nil: exit(EXIT_CODE_TWO, err: "Missing <path> in --config-path flag")
                }
                index += 1
            case "--read-only": // todo rename to '--disabled' and unite with disabled feature
                unsafe _serverArgs.isReadOnly = true
            case "-NSDocumentRevisionsDebugMode" where isDebug:
                // Skip Xcode CLI args.
                // Usually it's '-NSDocumentRevisionsDebugMode NO'/'-NSDocumentRevisionsDebugMode YES'
                while args.getOrNil(atIndex: index)?.starts(with: "-") == false { index += 1 }
            default:
                exit(EXIT_CODE_TWO, err: "Unrecognized flag \(args.first.orDie().singleQuoted)")
        }
    }
    if let path = serverArgs.configLocation, !FileManager.default.fileExists(atPath: path) {
        exit(EXIT_CODE_TWO, err: "\(path) doesn't exist")
    }
}
